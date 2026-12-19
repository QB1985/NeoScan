-- pins.lua : places you mark yourself - a spot on the map with a name, a colour and an icon.
-- They're kept in sets (the big map's tabs: "1", "2"...), one set showing at a time. Saved in
-- config\addons\neoscan\pins.lua:
--   { active = n, sets = { { name = '1', c = { r, g, b }, pins = { [zoneId] = { { id, name, x, y, z, c, icon, floor }, ... } } }, ... } }
-- (an older file - just [zoneId] = { ... } - becomes set "1")
local zd = require('core.zonedata');

local pins = {
    guide = nil,        -- the pin being guided to: { zone = zid, id = n } (a line on the ground leads there)
    rev = 0,
};

pins.ICONS = { 'star', 'flag', 'diamond', 'circle', 'triangle', 'cross', 'house', 'alert' };
pins.ICON_NAMES = { star = 'Star', flag = 'Flag', diamond = 'Diamond', circle = 'Circle', triangle = 'Triangle',
                    cross = 'Cross', house = 'House', alert = 'Alert' };

-- The symbol a pin is drawn with: the guided one can have one of your choosing (settings: "Guided target"),
-- else its own
function pins.icon_of(p)
    local k = require('configs.config').get('guide_icon');
    if (k ~= nil and k ~= 'own' and pins.guide ~= nil and pins.guide.id == p.id and pins.guide.zone == zd.zone) then return k; end
    return p.icon;
end

-- colours handed out to new pins in turn
pins.COLORS = {
    { 1.00, 0.85, 0.25 }, { 0.30, 0.90, 1.00 }, { 1.00, 0.45, 0.75 }, { 0.50, 1.00, 0.45 },
    { 1.00, 0.55, 0.20 }, { 0.70, 0.55, 1.00 }, { 1.00, 1.00, 1.00 }, { 1.00, 0.35, 0.35 },
};

local DB = nil;          -- the set showing: its pins, [zoneId] = { ... }
local SETS = nil;        -- every set: { { name, c, pins }, ... }
local ACTIVE = 1;
local dirty, last_save = false, 0;
pins.SET_COLORS = {
    { 0.70, 0.55, 1.00 }, { 0.30, 0.90, 1.00 }, { 1.00, 0.45, 0.75 }, { 0.50, 1.00, 0.45 },
    { 1.00, 0.85, 0.25 }, { 1.00, 0.55, 0.20 }, { 1.00, 0.35, 0.35 }, { 1.00, 1.00, 1.00 },
};

local function file() return zd.root() .. 'pins.lua'; end

local function clean_zones(t)
    local out = {};
    for zid, list in pairs(t or {}) do
        if (type(list) == 'table') then
            for i = #list, 1, -1 do if (type(list[i]) ~= 'table' or list[i].hunt or list[i].member or list[i].nyz) then table.remove(list, i); end end
            out[tonumber(zid) or zid] = list;
        end
    end
    return out;
end

local function load()
    if (DB ~= nil) then return DB; end
    SETS, ACTIVE = {}, 1;
    local ok, res = pcall(function () return loadfile(file())(); end);
    if (ok and type(res) == 'table') then
        if (type(res.sets) == 'table') then
            for i, st in ipairs(res.sets) do
                SETS[i] = { name = tostring(st.name or i), c = st.c or pins.SET_COLORS[((i - 1) % #pins.SET_COLORS) + 1], pins = clean_zones(st.pins) };
            end
            ACTIVE = tonumber(res.active) or 1;
        else
            SETS[1] = { name = '1', c = pins.SET_COLORS[1], pins = clean_zones(res) };      -- (an older file: set "1")
        end
    end
    if (#SETS == 0) then SETS[1] = { name = '1', c = pins.SET_COLORS[1], pins = {} }; end
    if (SETS[ACTIVE] == nil) then ACTIVE = 1; end
    DB = SETS[ACTIVE].pins;
    return DB;
end

local function changed()
    dirty = true;
    pins.rev = pins.rev + 1;
end

function pins.save()
    if (DB == nil) then return; end
    -- (the nearest-target, party and Nyzul rune guides' pins aren't kept)
    local out = { active = ACTIVE, sets = {} };
    for i, st in ipairs(SETS) do
        local zones = {};
        for zid, l in pairs(st.pins) do
            local k = {};
            for _, p in ipairs(l) do if (not p.hunt and not p.member and not p.nyz) then k[#k + 1] = p; end end
            if (#k > 0) then zones[zid] = k; end
        end
        out.sets[i] = { name = st.name, c = st.c, pins = zones };
    end
    zd.write_file(file(), '-- NeoScan: your pins, in sets (the big map\'s tabs)\n', out);
    dirty = false;
    last_save = os.clock();
end

----------------------------------------------------------------------------------------------------
-- Sets (the big map's tabs)
----------------------------------------------------------------------------------------------------
function pins.sets() load(); return SETS; end
function pins.active() load(); return ACTIVE; end

-- Show set i: its pins take the maps. NeoScan's own moving pins (Nearest, a party member, the incursion's
-- guide) come along, so what you're being guided to stays.
function pins.set_active(i)
    load();
    if (SETS[i] == nil or i == ACTIVE) then return; end
    local old, new = SETS[ACTIVE].pins, SETS[i].pins;
    for zid, l in pairs(old) do
        for k = #l, 1, -1 do
            local p = l[k];
            if (p.hunt or p.member or p.inc) then
                table.remove(l, k);
                new[zid] = new[zid] or {};
                local nl = new[zid];
                local used = false;
                for _, q in ipairs(nl) do if (q.id == p.id) then used = true; end end
                if (used) then
                    local id = 1;
                    for _, q in ipairs(nl) do if (q.id >= id) then id = q.id + 1; end end
                    if (pins.guide and pins.guide.zone == zid and pins.guide.id == p.id) then pins.guide.id = id; end
                    p.id = id;
                end
                nl[#nl + 1] = p;
            end
        end
    end
    ACTIVE = i;
    DB = new;
    -- (guided to a pin of the other set: that guide goes)
    if (pins.guide ~= nil and pins.get(pins.guide.zone, pins.guide.id) == nil) then pins.guide = nil; end
    pins.path, pins.path_key = nil, nil;
    changed();
end

-- A new set, named with the next number; shown. Returns its index.
function pins.add_set()
    load();
    local n = #SETS + 1;
    local name = tostring(n);
    local taken = {};
    for _, st in ipairs(SETS) do taken[st.name] = true; end
    while (taken[name]) do n = n + 1; name = tostring(n); end
    SETS[#SETS + 1] = { name = name, c = pins.SET_COLORS[((#SETS) % #pins.SET_COLORS) + 1], pins = {} };
    pins.set_active(#SETS);
    changed();
    return #SETS;
end

function pins.rename_set(i, name)
    load();
    if (SETS[i] ~= nil and name ~= nil and name ~= '') then SETS[i].name = name; changed(); end
end

function pins.color_set(i, c)
    load();
    if (SETS[i] ~= nil and c ~= nil) then SETS[i].c = { c[1], c[2], c[3] }; changed(); end
end

-- Remove set i and its pins (not the last one)
function pins.remove_set(i)
    load();
    if (#SETS <= 1 or SETS[i] == nil) then return false; end
    if (i == ACTIVE) then pins.set_active((i > 1) and (i - 1) or 2); end
    table.remove(SETS, i);
    if (ACTIVE > i) then ACTIVE = ACTIVE - 1; end
    DB = SETS[ACTIVE].pins;
    changed();
    return true;
end

function pins.tick()
    if (dirty and os.clock() - last_save > 2) then pins.save(); end
end

-- The pins in a zone (a list; don't change it directly)
function pins.zone(zid)
    load();
    zid = zid or zd.zone;
    local l = DB[zid];
    if (l == nil) then l = {}; DB[zid] = l; end
    return l;
end

function pins.get(zid, id)
    for _, p in ipairs(pins.zone(zid)) do if (p.id == id) then return p; end end
    return nil;
end

-- Zones with pins: { zid, ... }
function pins.zones()
    load();
    local out = {};
    for zid, l in pairs(DB) do if (type(l) == 'table' and #l > 0) then out[#out + 1] = zid; end end
    table.sort(out);
    return out;
end

-- A new pin at x, y (z: the height, when known). Returns it.
-- floor: which of the zone's maps it's on (the map table's floor number), when known
function pins.add(zid, x, y, z, name, floor)
    local l = pins.zone(zid);
    local id = 1;
    for _, p in ipairs(l) do if (p.id >= id) then id = p.id + 1; end end
    local c = pins.COLORS[(#l % #pins.COLORS) + 1];
    local p = {
        id = id,
        name = (name ~= nil and name ~= '') and name or ('Pin ' .. id),
        x = math.floor(x * 10 + 0.5) / 10, y = math.floor(y * 10 + 0.5) / 10,
        z = z and (math.floor(z * 10 + 0.5) / 10) or nil,
        c = { c[1], c[2], c[3] },
        icon = 'star',
        floor = floor,
    };
    l[#l + 1] = p;
    changed();
    return p;
end

function pins.remove(zid, id)
    local l = pins.zone(zid);
    for i, p in ipairs(l) do
        if (p.id == id) then
            table.remove(l, i);
            if (pins.guide and pins.guide.zone == zid and pins.guide.id == id) then pins.guide = nil; end
            changed();
            return true;
        end
    end
    return false;
end

function pins.clear(zid)
    load();
    DB[zid or zd.zone] = {};
    if (pins.guide and pins.guide.zone == (zid or zd.zone)) then pins.guide = nil; end
    changed();
end

-- The zone map (its floor number, as the map table has it) for a spot in your zone
function pins.map_at(zid, x, y, z)
    local md = require('core.mapdata');
    local e = md.entry(zid, md.floor_at(x, y, z));
    return e and e.floor or nil;
end

-- Which of the zone's maps a pin is on. Pins dropped where someone stood (they have a height) and with
-- no floor yet get it from the game, when you're in their zone.
function pins.floor_of(p, zid)
    if (p.floor == nil and p.z ~= nil and zid == zd.zone) then
        local ok, f = pcall(function () return pins.map_at(zid, p.x, p.y, p.z); end);
        if (ok and f ~= nil) then p.floor = f; changed(); end
    end
    return p.floor;
end

-- Is a pin on the map with this floor number? (unknown floors show on every map)
function pins.on_floor(p, zid, floor)
    local f = pins.floor_of(p, zid);
    return f == nil or floor == nil or f == floor;
end

-- After changing a pin's name, colour or icon
function pins.touch() changed(); end

-- The pin being guided to, when it's in this zone
-- Is this pin left off the maps and the screen? The incursion's pin only shows while it's the one being guided
-- to (when Nearest has taken the line, it's put by for later), and on the maps not over the incursion's own
-- marker for the same place (near: a function(x, y) -> true when such a marker is drawn there).
function pins.hidden(p, zid, near)
    if (not p.inc) then return false; end
    local g = pins.guided(zid);
    if (g == nil or g.id ~= p.id) then return true; end
    return near ~= nil and near(p.x, p.y) == true;
end

function pins.guided(zid)
    local g = pins.guide;
    if (g == nil or g.zone ~= (zid or zd.zone)) then return nil; end
    return pins.get(g.zone, g.id);
end

function pins.set_guide(zid, id)
    if (id == nil) then pins.guide = nil; else pins.guide = { zone = zid, id = id }; end
end

----------------------------------------------------------------------------------------------------
-- The walkable path to the guided pin (core\nav.lua), worked out again as you move
--   pins.path = { { east, north, height }, ... } from you to the pin, or nil (then pins.path_why says why)
----------------------------------------------------------------------------------------------------
pins.path, pins.path_why, pins.path_key = nil, nil, nil;
local last = { t = -10, x = nil, y = nil };

-- A path's corners -> a smooth curve through them (centripetal Catmull-Rom: it passes through every corner,
-- without loops or overshoot), a point every `step` yalms. P = { { east, north, height }, ... }
function pins.smooth(P, step)
    step = step or 0.75;
    local n = #P;
    if (n < 3) then return P; end
    local out = { { P[1][1], P[1][2], P[1][3] } };
    local function knot(a, b)
        local d = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2 + ((b[3] or 0) - (a[3] or 0)) ^ 2 * 0.25);
        return math.max(1e-4, math.sqrt(d));      -- (alpha 0.5: centripetal)
    end
    for i = 1, n - 1 do
        local p1, p2 = P[i], P[i + 1];
        -- the ends: mirror a point past them so the curve leaves / arrives straight
        local p0 = P[i - 1] or { 2 * p1[1] - p2[1], 2 * p1[2] - p2[2], 2 * (p1[3] or 0) - (p2[3] or 0) };
        local p3 = P[i + 2] or { 2 * p2[1] - p1[1], 2 * p2[2] - p1[2], 2 * (p2[3] or 0) - (p1[3] or 0) };
        local t0 = 0;
        local t1 = t0 + knot(p0, p1);
        local t2 = t1 + knot(p1, p2);
        local t3 = t2 + knot(p2, p3);
        local seg = math.sqrt((p2[1] - p1[1]) ^ 2 + (p2[2] - p1[2]) ^ 2);
        local k = math.max(1, math.ceil(seg / step));
        for j = 1, k do
            local t = t1 + (t2 - t1) * (j / k);
            local pt = {};
            for c = 1, 3 do
                local a0, a1, a2, a3 = p0[c] or 0, p1[c] or 0, p2[c] or 0, p3[c] or 0;
                local A1 = (t1 - t) / (t1 - t0) * a0 + (t - t0) / (t1 - t0) * a1;
                local A2 = (t2 - t) / (t2 - t1) * a1 + (t - t1) / (t2 - t1) * a2;
                local A3 = (t3 - t) / (t3 - t2) * a2 + (t - t2) / (t3 - t2) * a3;
                local B1 = (t2 - t) / (t2 - t0) * A1 + (t - t0) / (t2 - t0) * A2;
                local B2 = (t3 - t) / (t3 - t1) * A2 + (t - t1) / (t3 - t1) * A3;
                pt[c] = (t2 - t) / (t2 - t1) * B1 + (t - t1) / (t2 - t1) * B2;
            end
            out[#out + 1] = pt;
        end
    end
    return out;
end

-- The guided path made smooth, for the maps (worked out again only when the path changes)
local smooth_src, smooth_out = nil, nil;
function pins.smooth_path()
    if (pins.path == nil) then return nil; end
    if (smooth_src ~= pins.path) then smooth_src, smooth_out = pins.path, pins.smooth(pins.path, 1.0); end
    return smooth_out;
end

function pins.update_path()
    local g = pins.guided(zd.zone);
    if (g == nil) then pins.path, pins.path_why, pins.path_key = nil, nil, nil; return; end
    local pe = GetPlayerEntity();
    if (pe == nil) then return; end
    local x, y, h = pe.Movement.LocalPosition.X, pe.Movement.LocalPosition.Y, pe.Movement.LocalPosition.Z;
    local key = ('%d:%d:%.1f:%.1f'):fmt(zd.zone or 0, g.id, g.x, g.y);
    local now = os.clock();
    local moved = (last.x == nil) and math.huge or math.sqrt((x - last.x) ^ 2 + (y - last.y) ^ 2);
    if (key == pins.path_key and (now - last.t < 1.0 or moved < 1.5)) then return; end
    if (key == pins.path_key and pins.path == nil and now - last.t < 5) then return; end   -- (failed: try again now and then)
    last.t, last.x, last.y = now, x, y;
    pins.path_key = key;
    local ok, res, why = pcall(function () return require('core.nav').path(zd.zone, x, y, h, g.x, g.y, g.z); end);
    if (ok and res ~= nil) then
        pins.path, pins.path_why = res, nil;
    else
        pins.path, pins.path_why = nil, ok and why or tostring(res);
    end
end

return pins;
