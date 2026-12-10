-- helm.lua : HELM gathering points (from NeoHelm)
--
-- Every Harvesting / Logging / Mining / Excavation / Clamming point the client sees is recorded in a
-- per-zone database, so the minimap can show where they are even when they're out of range.
--
-- Point states (this visit):
--   active   - the point's NPC is spawned right now (the client can see it).
--   stale    - it was up the last time you were in range; you've since walked out of the client's
--              NPC range, so it is *probably* still up.
--   gone     - you were in range and it was not there (used / moved).
--   unknown  - recorded on an earlier visit, not checked yet this visit.
--
-- A type is shown on the minimap when it is tracked: ticked under TRACK in this zone's list (like a
-- mob), or switched on for every zone in the Map tab.
local chat   = require('chat');
local config = require('configs.config');
local zd     = require('core.zonedata');
local game   = require('core.game');

local helm = {};

helm.TYPES = {
    { key = 'harvesting', name = 'Harvesting Point', color = { 0.40, 0.95, 0.40, 1 }, short = 'H' },
    { key = 'logging',    name = 'Logging Point',    color = { 0.95, 0.65, 0.25, 1 }, short = 'L' },
    { key = 'mining',     name = 'Mining Point',     color = { 0.55, 0.75, 1.00, 1 }, short = 'M' },
    { key = 'excavation', name = 'Excavation Point', color = { 0.95, 0.50, 0.80, 1 }, short = 'E' },
    { key = 'clamming',   name = 'Clamming Point',   color = { 0.40, 0.95, 0.95, 1 }, short = 'C' },
};
helm.BY_NAME, helm.BY_KEY = {}, {};
for _, t in ipairs(helm.TYPES) do helm.BY_NAME[t.name] = t; helm.BY_KEY[t.key] = t; end

local ENT_LAST      = 0x8FF;
local MERGE_RADIUS  = 1.5;    -- yalms: a sighting this close to a known spot is that spot
local SCAN_INTERVAL = 0.20;
local SAVE_INTERVAL = 15;

local db = {};                -- db[zoneId] = { { t =, x =, y =, z =, n =, first =, last = }, ... }
local dirty, last_save, last_scan = false, 0, 0;
helm.zone = 0;
helm.rt   = {};               -- rt[point] = { s = 'active'|'stale'|'gone'|'unknown', at = os.time() }
helm.live = {};

local function say(s) print(chat.header('NeoScan'):append(chat.message(s))); end

----------------------------------------------------------------------------------------------------
-- Names
----------------------------------------------------------------------------------------------------
local function lname(name)
    if (name == nil) then return nil; end
    return (name:gsub('%z.*$', ''):gsub('^%s+', ''):gsub('%s+$', ''):lower());
end
helm.lname = lname;

-- What kind of gathering point a name is, or nil. Forgiving: case, stray spaces, "Mining Point #2",
-- and any extra names added with /nscan helm alias.
function helm.type_of(name)
    local n = lname(name);
    if (n == nil or n == '') then return nil; end
    for _, a in ipairs(config.get('helm_aliases') or {}) do
        if (a.n == n) then return helm.BY_KEY[a.k]; end
    end
    for _, t in ipairs(helm.TYPES) do
        local tn = t.name:lower();
        if (n == tn or n:find(tn, 1, true)) then return t; end
    end
    -- shortened names (custom points on some servers: "Excav. Point", "Harv. Point", "Log Point"...): a "...point"
    -- whose first word starts the way one of the kinds does
    if (n:find('point', 1, true)) then
        local w = n:match('^(%a+)');
        if (w ~= nil and #w >= 3) then
            for _, t in ipairs(helm.TYPES) do
                local tw = t.name:lower():match('^(%a+)');
                if (tw:sub(1, #w) == w) then return t; end
            end
        end
    end
    return nil;
end

-- Is this type shown on the minimap here?
function helm.tracked(ty)
    if (type(ty) == 'string') then ty = helm.BY_KEY[ty] or helm.BY_NAME[ty]; end
    if (ty == nil) then return false; end
    return config.get('helm_' .. ty.key) == true or zd.is_track(ty.name);
end

-- Ticked in this zone's list: what gets the on-screen markers and the Nearest guide. (Showing a kind on
-- the minimap in every zone doesn't make it a target by itself: with that on, the list's tick only
-- switches wide scan, so a kind counts once it's tracked and ticked for either here.)
function helm.ticked(ty)
    if (type(ty) == 'string') then ty = helm.BY_KEY[ty] or helm.BY_NAME[ty]; end
    if (ty == nil or not helm.tracked(ty)) then return false; end
    return zd.is_track(ty.name) or zd.is_scan(ty.name);
end

function helm.everywhere(ty) return config.get('helm_' .. ty.key) == true; end

----------------------------------------------------------------------------------------------------
-- The database (config\addons\neoscan\points.lua; NeoHelm's is brought over the first time)
----------------------------------------------------------------------------------------------------
local function file() return zd.root() .. 'points.lua'; end
local function old_file()
    return AshitaCore:GetInstallPath():gsub('[\\/]+$', '') .. '\\config\\addons\\neohelm\\points.lua';
end

local function read(path)
    local ok, res = pcall(function () return loadfile(path)(); end);
    if (ok and type(res) == 'table') then return res; end
    return nil;
end

function helm.load()
    db = {};
    if (ashita.fs.exists(file())) then
        local r = read(file());
        if (r ~= nil) then db = r; else say('Could not read points.lua; HELM points start empty this session.'); helm.no_save = true; end
        return;
    end
    if (ashita.fs.exists(old_file())) then
        local r = read(old_file());
        if (r ~= nil) then
            db = r;
            local n = 0;
            for _, pts in pairs(db) do n = n + #pts; end
            dirty = true;
            helm.save();
            say(('Brought over %d HELM point(s) from NeoHelm.'):fmt(n));
        end
    end
end

function helm.save()
    if (helm.no_save) then return; end
    local dir = zd.root();
    if (not ashita.fs.exists(dir)) then ashita.fs.create_dir(dir); end
    local f = io.open(file(), 'w+');
    if (f == nil) then return; end
    f:write('-- NeoScan recorded HELM gathering points. [zoneId] = { points }\nreturn {\n');
    local zones = {};
    for zid in pairs(db) do zones[#zones + 1] = zid; end
    table.sort(zones);
    for _, zid in ipairs(zones) do
        f:write(('    [%d] = {\n'):fmt(zid));
        for _, p in ipairs(db[zid]) do
            f:write(('        { t = %q, x = %.2f, y = %.2f, z = %.2f, n = %d, first = %d, last = %d },\n')
                :fmt(p.t, p.x, p.y, p.z or 0, p.n or 1, p.first or 0, p.last or 0));
        end
        f:write('    },\n');
    end
    f:write('};\n');
    f:close();
    dirty = false;
    last_save = os.clock();
end

function helm.points(zid)
    zid = zid or helm.zone;
    if (db[zid] == nil) then db[zid] = {}; end
    return db[zid];
end

function helm.state(p)
    local rt = helm.rt[p];
    return rt and rt.s or 'unknown', rt;
end

-- { [key] = { known =, up = } } for this zone
function helm.counts()
    local c = {};
    for _, t in ipairs(helm.TYPES) do c[t.key] = { known = 0, up = 0 }; end
    for _, p in ipairs(helm.points()) do
        local t = helm.BY_NAME[p.t];
        if (t ~= nil) then
            c[t.key].known = c[t.key].known + 1;
            local s = helm.state(p);
            if (s == 'active' or s == 'stale') then c[t.key].up = c[t.key].up + 1; end
        end
    end
    return c;
end

----------------------------------------------------------------------------------------------------
-- Scanning the client's entity list
----------------------------------------------------------------------------------------------------
local function dist2(ax, ay, bx, by) local dx, dy = ax - bx, ay - by; return dx * dx + dy * dy; end

local function scan()
    local ok, ent = pcall(function () return AshitaCore:GetMemoryManager():GetEntity(); end);
    local zid = game.zone();
    if (not ok or ent == nil or zid == 0) then return; end
    if (zid ~= helm.zone) then
        if (dirty) then helm.save(); end
        helm.zone = zid;
        helm.rt = {};
    end
    local px, py = game.pos();
    if (px == nil) then return; end
    local pts = helm.points(zid);
    local now = os.time();

    -- 1) live gathering-point NPCs
    local live = {};
    for i = 0, ENT_LAST do
        if (bit.band(ent:GetRenderFlags0(i), 0x200) == 0x200 and bit.band(ent:GetSpawnFlags(i), 0x01) == 0) then
            local ty = helm.type_of(ent:GetName(i));
            if (ty ~= nil) then
                live[#live + 1] = { t = ty.name, idx = i, x = ent:GetLocalPositionX(i), y = ent:GetLocalPositionY(i), z = ent:GetLocalPositionZ(i) };
            end
        end
    end
    helm.live = live;

    -- 2) match them to recorded points, or record new ones
    local matched = {};
    local r2 = MERGE_RADIUS * MERGE_RADIUS;
    for _, l in ipairs(live) do
        local best, bestd = nil, r2;
        for _, p in ipairs(pts) do
            if (p.t == l.t) then
                local d = dist2(p.x, p.y, l.x, l.y);
                if (d <= bestd) then best, bestd = p, d; end
            end
        end
        if (best == nil) then
            best = { t = l.t, x = l.x, y = l.y, z = l.z, n = 1, first = now, last = now };
            pts[#pts + 1] = best;
            dirty = true;
            if (config.get('helm_announce')) then
                local cnt = 0;
                for _, p in ipairs(pts) do if (p.t == l.t) then cnt = cnt + 1; end end
                say(('New %s recorded (%d known in this zone).'):fmt(l.t, cnt));
            end
        else
            local rt = helm.rt[best];
            if (rt == nil or rt.s ~= 'active') then
                best.n = (best.n or 0) + 1;
                best.last = now;
                dirty = true;
            end
        end
        matched[best] = true;
        local rt = helm.rt[best];
        if (rt == nil or rt.s ~= 'active') then helm.rt[best] = { s = 'active', at = now }; else rt.at = now; end
    end

    -- 3) everything else: gone (if we'd be able to see it) or stale
    local obs = tonumber(config.get('obs_range')) or 45;
    local obs2 = obs * obs;
    for _, p in ipairs(pts) do
        if (not matched[p]) then
            local rt = helm.rt[p];
            if (dist2(p.x, p.y, px, py) <= obs2) then
                if (rt == nil or rt.s ~= 'gone') then helm.rt[p] = { s = 'gone', at = now }; end
            elseif (rt ~= nil and rt.s == 'active') then
                rt.s = 'stale';
            end
        end
    end
end

function helm.tick()
    local now = os.clock();
    if (now - last_scan >= SCAN_INTERVAL) then last_scan = now; scan(); end
    if (dirty and now - last_save >= SAVE_INTERVAL) then helm.save(); end
end

----------------------------------------------------------------------------------------------------
-- Commands
----------------------------------------------------------------------------------------------------
function helm.forget_nearest()
    local pts = helm.points();
    local px, py = game.pos();
    if (px == nil) then return; end
    local bi, bd = nil, math.huge;
    for i, p in ipairs(pts) do
        local d = dist2(p.x, p.y, px, py);
        if (d < bd) then bi, bd = i, d; end
    end
    if (bi == nil) then say('No recorded HELM points in this zone.'); return; end
    local p = table.remove(pts, bi);
    helm.rt[p] = nil;
    helm.save();
    say(('Forgot %s at %.1f, %.1f (%dy away).'):fmt(p.t, p.x, p.y, math.floor(math.sqrt(bd))));
end

function helm.forget(p)
    local pts = helm.points();
    for i, q in ipairs(pts) do
        if (q == p) then table.remove(pts, i); helm.rt[p] = nil; helm.save(); return true; end
    end
    return false;
end

function helm.forget_zone()
    db[helm.zone] = {};
    helm.rt = {};
    helm.save();
    say('Cleared every recorded HELM point in this zone.');
end

function helm.list()
    local c = helm.counts();
    say(('%s: %d recorded HELM point(s).'):fmt(game.zone_name(helm.zone), #helm.points()));
    for _, t in ipairs(helm.TYPES) do
        if (c[t.key].known > 0) then
            say(('  %s: %d known, %d up%s'):fmt(t.name, c[t.key].known, c[t.key].up, helm.tracked(t) and '' or '  (not tracked)'));
        end
    end
end

-- /nscan helm alias <type> <name> | list | clear
function helm.alias(what, name)
    local list = config.get('helm_aliases') or T{};
    if (what == '' or what == 'list') then
        if (#list == 0) then say('No extra names. Add one: /nscan helm alias mining Ore Vein'); end
        for _, a in ipairs(list) do say(('  "%s" -> %s'):fmt(a.n, helm.BY_KEY[a.k] and helm.BY_KEY[a.k].name or a.k)); end
    elseif (what == 'clear') then
        config.set('helm_aliases', T{});
        say('Extra names cleared.');
    elseif (helm.BY_KEY[what] ~= nil and name ~= nil and name ~= '') then
        local nm = lname(name:gsub('"', ''));
        local nl = T{};
        for _, a in ipairs(list) do nl[#nl + 1] = a; end
        nl[#nl + 1] = { n = nm, k = what };
        config.set('helm_aliases', nl);
        say(('NPCs named "%s" now count as %s.'):fmt(nm, helm.BY_KEY[what].name));
    else
        say('Usage: /nscan helm alias <harvesting|logging|mining|excavation|clamming> <npc name>');
    end
end

-- Gathering-point NPCs (and look-alikes) the client sees right now
function helm.debug()
    local ent = AshitaCore:GetMemoryManager():GetEntity();
    local words = { 'point', 'mining', 'harvest', 'logging', 'excavat', 'clamm', 'ore', 'vein', 'deposit', 'node', 'rock' };
    local n = 0;
    for i = 0, ENT_LAST do
        local name = ent:GetName(i);
        local cn = lname(name);
        if (cn ~= nil and cn ~= '' and bit.band(ent:GetSpawnFlags(i), 0x01) == 0) then
            local ty = helm.type_of(name);
            local look = ty ~= nil;
            if (not look) then for _, w in ipairs(words) do if (cn:find(w, 1, true)) then look = true; break; end end end
            if (look) then
                n = n + 1;
                say(('[0x%03X] "%s" -> %s  flags0=%08X spawn=%02X  pos=%.1f, %.1f'):fmt(i, name, ty and ty.name or 'NOT a known type',
                    ent:GetRenderFlags0(i), ent:GetSpawnFlags(i), ent:GetLocalPositionX(i), ent:GetLocalPositionY(i)));
            end
        end
    end
    say(('%d candidate NPC(s) in memory.'):fmt(n));
end

return helm;
