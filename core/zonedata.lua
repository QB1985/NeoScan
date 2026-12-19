-- zonedata.lua : who lives in this zone
--
-- Three sources, merged into one list of names:
--   * the zone's NPC list from the game's own DAT files (every mob and NPC placed in the zone, with its
--     target index) - the same file filterscan reads;
--   * MobDB's data folder, when MobDB is installed: which names are notorious monsters, levels, aggro;
--   * custom mobs: names you add yourself, plus names wide scan finds that are not in the DAT
--     (mobs a custom server spawns on its own, in the dynamic index range).
--
-- What you set per zone - custom mobs, placeholders, NM marks, scan and track ticks - is shared by every
-- character and saved in config\addons\neoscan\zones.lua.
local chat = require('chat');
local dats = require('ffxi.dats');

local zd = {
    zone    = 0,
    sub     = 0,
    rev     = 0,          -- goes up whenever the list would look different
    npcs    = {},         -- { { idx, name }, ... } from the DAT
    by_idx  = {},         -- idx -> name (DAT)
    by_name = {},         -- name -> { idx, ... } (DAT)
    mobdb   = nil,        -- name -> { nm =, lo =, hi =, aggro =, link = } or nil when MobDB has no file
    seen    = {},         -- name -> { [idx] = true } indices wide scan / the client showed this visit
    dat_ok  = false,
};

local DB = {};            -- [zoneId] = per-zone table (see ztable)
local dirty, last_save = false, 0;
local SAVE_DELAY = 3;

local function say(s) print(chat.header('NeoScan'):append(chat.message(s))); end

----------------------------------------------------------------------------------------------------
-- Files
----------------------------------------------------------------------------------------------------
function zd.root()
    local r = AshitaCore:GetInstallPath():gsub('[\\/]+$', '');
    return r .. '\\config\\addons\\neoscan\\';
end
local function db_file() return zd.root() .. 'zones.lua'; end

-- A small Lua writer: tables with string / number keys, sorted so the file stays tidy between saves
local function ser(v, ind)
    local t = type(v);
    if t == 'string' then return string.format('%q', v); end
    if t == 'number' then
        if v == math.floor(v) then return string.format('%d', v); end
        return string.format('%.3f', v);
    end
    if t == 'boolean' then return v and 'true' or 'false'; end
    if t ~= 'table' then return 'nil'; end
    ind = ind or '';
    local keys = {};
    for k, _ in pairs(v) do keys[#keys + 1] = k; end
    if #keys == 0 then return '{}'; end
    table.sort(keys, function (a, b)
        if type(a) == type(b) then return a < b; end
        return type(a) == 'number';
    end);
    local inner = ind .. '    ';
    local out = { '{\n' };
    for _, k in ipairs(keys) do
        local ks = (type(k) == 'number') and ('[' .. k .. ']') or ('[' .. string.format('%q', k) .. ']');
        out[#out + 1] = inner .. ks .. ' = ' .. ser(v[k], inner) .. ',\n';
    end
    out[#out + 1] = ind .. '}';
    return table.concat(out);
end
zd.ser = ser;

function zd.write_file(path, header, value)
    local dir = zd.root();
    if (not ashita.fs.exists(dir)) then ashita.fs.create_dir(dir); end
    local f = io.open(path, 'w+');
    if (f == nil) then return false; end
    f:write(header, 'return ', ser(value), ';\n');
    f:close();
    return true;
end

function zd.load_all()
    DB = {};
    local f = db_file();
    if (not ashita.fs.exists(f)) then return; end
    local ok, res = pcall(function () return loadfile(f)(); end);
    if (ok and type(res) == 'table') then
        DB = res;
    else
        say('Could not read zones.lua; starting with an empty list. (The file was left as it was.)');
        zd.no_save = true;                                           -- don't overwrite what we couldn't read
    end
end

function zd.save()
    if (zd.no_save) then return; end
    zd.write_file(db_file(), '-- NeoScan: custom mobs, placeholders, NM marks, scan and track ticks. [zoneId] = { ... }\n', DB);
    dirty = false;
    last_save = os.clock();
end

function zd.tick()
    if (dirty and os.clock() - last_save > SAVE_DELAY) then zd.save(); end
end

local function changed()
    dirty = true;
    zd.rev = zd.rev + 1;
end

-- The per-zone table, with every part present
local PARTS = { 'custom', 'ph', 'ph_name', 'nm', 'notnm', 'scan', 'track', 'track_idx', 'types', 'color', 'killed' };
local function ztable(zid)
    zid = zid or zd.zone;
    local z = DB[zid];
    if (z == nil) then z = {}; DB[zid] = z; end
    for _, k in ipairs(PARTS) do if (type(z[k]) ~= 'table') then z[k] = {}; end end
    return z;
end
zd.z = ztable;

----------------------------------------------------------------------------------------------------
-- The DAT and MobDB
----------------------------------------------------------------------------------------------------
local function clean(name)
    if (name == nil) then return ''; end
    name = name:gsub('%z.*$', ''):gsub('^%s+', ''):gsub('%s+$', '');
    -- (a symbol the server puts before a name - an event's marker, say "?Aw'aern" - isn't part of it)
    name = name:gsub('^[^%w]+(%w)', '%1');
    return name;
end
zd.clean = clean;

-- Door and trigger objects are named like "_6t0"; skip those and anything unreadable
local function real_name(n)
    if (n == '' or n:sub(1, 1) == '_') then return false; end
    if (not n:find('%a')) then return false; end
    if (n:find('[%c\128-\255]')) then return false; end
    return true;
end

local function load_dat(zid, sub)
    zd.npcs, zd.by_idx, zd.by_name, zd.dat_ok = {}, {}, {}, false;
    local file = nil;
    pcall(function () file = dats.get_zone_npclist(zid, sub or 0); end);
    if (file == nil or file:len() == 0) then return; end
    local f = io.open(file, 'rb');
    if (f == nil) then return; end
    local size = f:seek('end');
    f:seek('set', 0);
    if (size == 0 or (size % 0x20) ~= 0) then f:close(); return; end
    for _ = 0, (size / 0x20) - 1 do
        local data = f:read(0x20);
        local name, id = struct.unpack('c28L', data);
        local idx = bit.band(id, 0x0FFF);
        name = clean(name);
        if (real_name(name)) then
            zd.npcs[#zd.npcs + 1] = { idx, name };
            zd.by_idx[idx] = name;
            local l = zd.by_name[name];
            if (l == nil) then l = {}; zd.by_name[name] = l; end
            l[#l + 1] = idx;
        end
    end
    f:close();
    zd.dat_ok = true;
end

local function load_mobdb(zid)
    zd.mobdb = nil;
    local here = addon.path:gsub('[\\/]+$', '');
    local install = AshitaCore:GetInstallPath():gsub('[\\/]+$', '');
    local cands = {
        here .. '\\..\\mobdb\\data\\' .. zid .. '.lua',
        install .. '\\addons\\mobdb\\data\\' .. zid .. '.lua',
        install .. '\\addons\\ashita\\mobdb\\data\\' .. zid .. '.lua',
    };
    for _, p in ipairs(cands) do
        local ok, ex = pcall(ashita.fs.exists, p);
        if (ok and ex) then
            local ok2, res = pcall(function () return loadfile(p)(); end);
            if (ok2 and type(res) == 'table' and type(res.Names) == 'table') then
                local m = {};
                for k, v in pairs(res.Names) do
                    local n = clean(tostring(v.Name or k):gsub('%s*%[.-%]%s*$', ''));  -- "Bull [Herd1]" -> "Bull"
                    local e = m[n];
                    if (e == nil) then
                        e = { nm = v.Notorious == true, lo = v.MinLevel, hi = v.MaxLevel, aggro = v.Aggro == true, link = v.Link == true };
                        m[n] = e;
                    else
                        e.nm = e.nm or (v.Notorious == true);
                        if (v.MinLevel and (e.lo == nil or v.MinLevel < e.lo)) then e.lo = v.MinLevel; end
                        if (v.MaxLevel and (e.hi == nil or v.MaxLevel > e.hi)) then e.hi = v.MaxLevel; end
                    end
                end
                zd.mobdb = m;
                return;
            end
        end
    end
end

function zd.set_zone(zid, sub)
    if (zid == nil or zid == 0) then return; end
    -- leaving a zone: its ticks (track & scan, single spawns too) go, unless that's switched off
    local was = zd.zone;
    if (was ~= nil and was ~= 0 and was ~= zid and DB ~= nil and DB[was] ~= nil
            and require('configs.config').get('clear_on_zone') ~= false) then
        local z = DB[was];
        if (next(z.scan or {}) ~= nil or next(z.track or {}) ~= nil or next(z.track_idx or {}) ~= nil) then
            z.scan, z.track, z.track_idx = {}, {}, {};
            dirty = true;
        end
    end
    zd.extra, zd.extra_idx = {}, {};
    if (dirty) then zd.save(); end
    zd.zone, zd.sub = zid, sub or 0;
    zd.seen = {};
    load_dat(zid, sub);
    load_mobdb(zid);
    ztable(zid);
    changed();
    dirty = false;
end

function zd.name_of(idx)
    return zd.by_idx[idx];
end

-- Is the entity in slot idx (its name in memory: ename) the one called name? Either its name in memory or the
-- zone file's name for that slot will do: the server may name a mob differently from the zone file (custom
-- content), and wide scan goes by the zone file's.
function zd.same_mob(idx, ename, name)
    if (name == nil) then return false; end
    ename = clean(ename);
    return ename == name or zd.by_idx[idx] == name;
end

----------------------------------------------------------------------------------------------------
-- Marks
----------------------------------------------------------------------------------------------------
function zd.is_nm(name)
    local z = ztable();
    if (z.nm[name]) then return true; end
    if (z.notnm[name]) then return false; end
    local m = zd.mobdb and zd.mobdb[name];
    return m ~= nil and m.nm == true;
end

-- A mob's own marker colour ({ r, g, b }, 0..1), or nil for its kind's colour
function zd.color(name)
    if (name == nil) then return nil; end
    local c = ztable().color[name];
    if (type(c) == 'table' and #c >= 3) then return c; end
    return nil;
end

function zd.set_color(name, c)
    if (name == nil) then return; end
    local z = ztable();
    if (c == nil) then z.color[name] = nil;
    else z.color[name] = { math.floor(c[1] * 1000 + 0.5) / 1000, math.floor(c[2] * 1000 + 0.5) / 1000, math.floor(c[3] * 1000 + 0.5) / 1000 }; end
    changed();
end

function zd.set_nm(name, on)
    local z = ztable();
    local m = zd.mobdb and zd.mobdb[name];
    local db_nm = m ~= nil and m.nm == true;
    z.nm[name], z.notnm[name] = nil, nil;
    if (on and not db_nm) then z.nm[name] = true; end
    if ((not on) and db_nm) then z.notnm[name] = true; end
    changed();
end

-- The NM a spawn is a placeholder for: that index's own mark first, then the whole name's
function zd.ph_of(idx, name)
    local z = ztable();
    local e = idx and z.ph[idx];
    if (e ~= nil and (name == nil or e.n == nil or e.n == name)) then return e.nm; end
    if (name ~= nil) then return z.ph_name[name]; end
    return nil;
end

-- When a spawn was last seen defeated (os.time), kept with the zone's lists so it lasts between sessions
function zd.note_killed(idx)
    if (idx == nil) then return; end
    ztable().killed[idx] = os.time();
    dirty = true;
end
function zd.killed_at(idx)
    return idx and ztable().killed[idx];
end

-- A placeholder's respawn countdown: 5 minutes from its last defeat, then due for an hour (or until it's up)
zd.PH_RESPAWN = 5 * 60;
-- (text, due, seconds left) - nil when there's nothing to show
function zd.respawn_text(t)
    if (t == nil) then return nil; end
    local s = os.time() - t;
    if (s < 0 or s >= zd.PH_RESPAWN + 3600) then return nil; end
    local left = zd.PH_RESPAWN - s;
    if (left <= 0) then return 'Due', true, left; end
    return string.format('%d:%02d', math.floor(left / 60), left % 60), false, left;
end
-- The tracked placeholders in this zone with a countdown or due: { idx, name, nm, text, due, left }, soonest
-- first (live: idx -> anything, the ones up and in view - no timer)
function zd.ph_timers(live)
    local z = ztable();
    local out = {};
    for idx, t in pairs(z.killed) do
        local name = zd.by_idx[idx];
        local nm = zd.ph_of(idx, name);
        if (nm ~= nil and (live == nil or live[idx] == nil) and (zd.is_track_idx(idx) or (name ~= nil and zd.is_track(name)))) then
            local txt, due, left = zd.respawn_text(t);
            if (txt ~= nil) then out[#out + 1] = { idx = idx, name = name, nm = nm, text = txt, due = due, left = left }; end
        end
    end
    table.sort(out, function (a, b) return a.left < b.left; end);
    return out;
end

function zd.set_ph_idx(idx, name, nm)
    local z = ztable();
    if (nm == nil or nm == '') then z.ph[idx] = nil; else z.ph[idx] = { nm = nm, n = name }; end
    changed();
end

function zd.set_ph_name(name, nm)
    local z = ztable();
    if (nm == nil or nm == '') then z.ph_name[name] = nil; else z.ph_name[name] = nm; end
    changed();
end

-- Every NM this zone knows of (MobDB, your own marks, and whatever placeholders point at)
function zd.nm_list()
    local set = {};
    if (zd.mobdb) then for n, m in pairs(zd.mobdb) do if (m.nm) then set[n] = true; end end end
    local z = ztable();
    for n, _ in pairs(z.nm) do set[n] = true; end
    for n, _ in pairs(z.notnm) do set[n] = nil; end
    for _, e in pairs(z.ph) do if (e.nm) then set[e.nm] = true; end end
    for _, nm in pairs(z.ph_name) do set[nm] = true; end
    local out = {};
    for n, _ in pairs(set) do out[#out + 1] = n; end
    table.sort(out);
    return out;
end

function zd.is_scan(name) return ztable().scan[name] == true; end
function zd.toggle_scan(name)
    local z = ztable();
    z.scan[name] = (not z.scan[name]) or nil;
    changed();
end
function zd.set_scan(name, on)
    ztable().scan[name] = on and true or nil;
    changed();
end

function zd.is_track(name) return ztable().track[name] == true; end
function zd.toggle_track(name)
    local z = ztable();
    z.track[name] = (not z.track[name]) or nil;
    changed();
end

function zd.set_track(name, on)
    ztable().track[name] = on and true or nil;
    changed();
end

-- Something in the zone's table was changed from outside (it gets saved)
function zd.touch() changed(); end


function zd.is_track_idx(idx) return ztable().track_idx[idx] ~= nil; end
function zd.toggle_track_idx(idx, name)
    local z = ztable();
    if (z.track_idx[idx] ~= nil) then z.track_idx[idx] = nil; else z.track_idx[idx] = name or true; end
    changed();
end

-- Names tracked for now without a tick (an incursion's targets): [name] = true, or 'boss'. Not saved.
zd.extra = {};
zd.extra_idx = {};      -- single spawns tracked for now (Nyzul Isle's specified enemy): [idx] = true

-- Is this spawn tracked (its own pin, its whole name, or for now)?
function zd.tracked(idx, name)
    local z = ztable();
    if (idx ~= nil and (z.track_idx[idx] ~= nil or zd.extra_idx[idx] ~= nil)) then return true; end
    return name ~= nil and (z.track[name] == true or zd.extra[name] ~= nil);
end

-- Clear this zone's ticks: which = 'scan', 'track' (names and single spawns), or nil for both
function zd.clear_ticks(which)
    local z = ztable();
    if (which == nil or which == 'scan') then z.scan = {}; end
    if (which == nil or which == 'track') then z.track = {}; z.track_idx = {}; end
    changed();
end

----------------------------------------------------------------------------------------------------
-- Custom mobs and what scans saw
----------------------------------------------------------------------------------------------------
function zd.is_custom(name) return ztable().custom[name] ~= nil; end

function zd.add_custom(name, auto)
    name = clean(name);
    if (name == '') then return false; end
    local z = ztable();
    if (z.custom[name] ~= nil) then return false; end
    if (auto and zd.by_name[name] ~= nil) then return false; end      -- (already in the zone file)
    z.custom[name] = { auto = auto and true or nil, added = os.time() };
    changed();
    return true;
end

function zd.remove_custom(name)
    local z = ztable();
    if (z.custom[name] == nil) then return false; end
    z.custom[name] = nil;
    changed();
    return true;
end

-- A spawn the client or a scan told us about. Returns true if it became a new custom mob.
function zd.note_seen(idx, name, typ, auto_custom)
    if (name == nil or name == '') then return false; end
    local s = zd.seen[name];
    if (s == nil) then s = {}; zd.seen[name] = s; end
    local fresh = not s[idx];
    s[idx] = true;
    local z = ztable();
    if (typ ~= nil and z.types[name] ~= typ) then z.types[name] = typ; dirty = true; end
    local added = false;
    if (auto_custom and zd.by_name[name] == nil and z.custom[name] == nil) then
        added = zd.add_custom(name, true);
    end
    if (fresh and not added and zd.by_name[name] == nil) then zd.rev = zd.rev + 1; end
    return added;
end

----------------------------------------------------------------------------------------------------
-- The list the panel draws
----------------------------------------------------------------------------------------------------
local cache = { rev = -1, mode = nil, rows = nil };

-- Is this name something you can fight? (MobDB knows it, a scan said so, or it's a custom mob)
local function is_mob(name, z)
    if (zd.mobdb ~= nil and zd.mobdb[name] ~= nil) then return true; end
    if (z.custom[name] ~= nil) then return true; end
    local t = z.types[name];
    return t ~= nil and t >= 2;
end

function zd.has_mobdb() return zd.mobdb ~= nil; end

function zd.rows(mode)
    if (cache.rev == zd.rev and cache.mode == mode and cache.rows ~= nil) then return cache.rows; end
    local z = ztable();
    local names = {};
    for n, _ in pairs(zd.by_name) do names[n] = true; end
    for n, _ in pairs(z.custom) do names[n] = true; end
    for n, _ in pairs(zd.seen) do names[n] = true; end
    local rows = {};
    local filter_mobs = (mode == 'mobs') and (zd.mobdb ~= nil);       -- (no MobDB file: nothing to sort by)
    for n, _ in pairs(names) do
        if (not filter_mobs or is_mob(n, z)) then
            local idxs, have = {}, {};
            for _, i in ipairs(zd.by_name[n] or {}) do idxs[#idxs + 1] = i; have[i] = true; end
            for i, _ in pairs(zd.seen[n] or {}) do if (not have[i]) then idxs[#idxs + 1] = i; have[i] = true; end end
            for i, e in pairs(z.ph) do if (e.n == n and not have[i]) then idxs[#idxs + 1] = i; have[i] = true; end end
            table.sort(idxs);
            local m = zd.mobdb and zd.mobdb[n];
            local phs = 0;
            for _, i in ipairs(idxs) do if (z.ph[i] ~= nil and (z.ph[i].n == nil or z.ph[i].n == n)) then phs = phs + 1; end end
            local lv = nil;
            if (m and m.lo) then lv = (m.hi and m.hi ~= m.lo) and (m.lo .. '-' .. m.hi) or tostring(m.lo); end
            rows[#rows + 1] = {
                name   = n,
                lname  = n:lower(),
                idxs   = idxs,
                custom = z.custom[n] ~= nil,
                auto   = z.custom[n] ~= nil and z.custom[n].auto == true,
                in_dat = zd.by_name[n] ~= nil,
                nm     = zd.is_nm(n),
                ph     = z.ph_name[n],                                 -- the whole name is a placeholder
                phs    = phs,                                          -- this many single spawns are
                lv     = lv,
                aggro  = m and m.aggro,
                mob    = is_mob(n, z),
            };
        end
    end
    -- NMs first, then names with placeholders, then the rest, each by name
    local function rank(r)
        if (r.nm) then return 0; end
        if (r.ph or r.phs > 0) then return 1; end
        return 2;
    end
    table.sort(rows, function (a, b)
        local ra, rb = rank(a), rank(b);
        if (ra ~= rb) then return ra < rb; end
        return a.lname < b.lname;
    end);
    cache.rev, cache.mode, cache.rows = zd.rev, mode, rows;
    return rows;
end

return zd;
