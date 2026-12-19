-- nyzul.lua : Nyzul Isle (Investigation and Uncharted Area Survey).
-- The game has no map of it, so NeoScan draws one as you go: the floor's walls (Nyzul uses six layouts, found
-- from where you stand), its doors (blue until the game says whether they're open), the path you've walked, and
-- the Rune of Transfer and lamps once you've been near them.
-- The floor's objective is read from the chat, and the mobs it needs are tracked like an incursion's:
--   "Objective: Eliminate all enemies."          every mob on the floor
--   "Objective: Eliminate the enemy leader."      the leader (by name)
--   "Objective: Eliminate specified enemies."     one family (narrowed down when you /check one: impossible)
--   "Objective: Eliminate specified enemy."       one mob of a common kind that checks impossible to gauge
--   "Objective: Activate all lamps."              the lamps (lettered A, B, C... the same for everyone)
-- Learnt from NyzulMap by fencedin (GPLv3): its layouts (Sylph.Ketsui's maps, ApRadar's positions) and its lists of
-- leaders, families and ordinary Nyzul mobs.
require('common');
local imgui  = require('imgui');
local chat   = require('chat');
local config = require('configs.config');
local zd     = require('core.zonedata');
local game   = require('core.game');
local pins   = require('core.pins');

local nyz = {
    ZONE = 77,
    on = false,
    floor = nil, floor_t = 0,           -- the floor number, and when a message last gave it
    objective = nil,                    -- the objective as the game says it
    kind = nil,                         -- 'all' | 'leader' | 'family' | 'single' | 'lamps' | 'free'
    done = false,                       -- objective complete (the rune works)
    gear = nil,                         -- 'avoid' (don't be seen) / 'keep' (don't destroy) Archaic Gears
    restricted = {},                    -- 'Summon magic', 'Job abilities'... until lifted
    pathos = {},                        -- the gears' penalties this floor
    family = nil,                       -- the family that checked impossible
    target_idx = {},                    -- [idx] = true: the specified enemy
    names = {},                         -- [name] = { [idx] = true }: mobs seen this floor
    nm = {},                            -- [idx] = true: checked impossible to gauge
    trail = {}, start = nil,            -- your path this floor, and where you arrived
    markers = {},                       -- [key] = { kind = 'rune' | 'lamp', x, y, letter, gone }
    doors = {},                         -- [door key] = 'open' | 'closed'
    lamp_mode = nil,                    -- 'order' | 'all'
    lobby = false,                      -- the start room (the next floor's lamps can show through)
    rev = 0,
};

local function say(s) print(chat.header('NeoScan'):append(chat.message(s))); end
local function cfg(k) return config.get(k); end

----------------------------------------------------------------------------------------------------
-- What NyzulMap (from BG Wiki and its own logs) knows about the floors' targets
----------------------------------------------------------------------------------------------------
local LEADERS = {};
for _, n in ipairs({
    'long-gunned chariot', 'long-horned chariot', 'battledressed chariot', 'shielded chariot',
    'anise custard', 'caraway custard', 'cumin custard', 'ginger custard', 'nutmeg custard', 'vanilla custard',
    'mokka', 'mokke', 'mokku', 'eriri samariri', 'oriri samariri', 'uriri samariri',
    'vile ineef', 'vile wahdaha', 'vile yabeewa', 'gem heister roorooroon', 'quick draw sasaroon', 'stealth bomber gagaroon',
    'adamantoise', 'behemoth', 'fafnir', 'cerberus', 'hydra', 'khimaira',
    -- Uncharted Area Survey
    'scutum chariot', 'bellum chariot', 'pistolium chariot', 'cornum chariot', 'groaty custard', 'caramel custard',
    'cardamom custard', 'nukku', 'nokko', 'nekke', 'uroro samaroro', 'iroro samaroro', 'aroro samaroro',
    'abject awiija', 'abject farzahd', 'abject kharoub', 'nerve render yiyiroon', 'eye piercer fafaroon', 'mad miner boboroon',
    'stealthlord haraal ja', 'dabargar the stoic', 'stheno', 'lord vryko', 'dvali jonah',
}) do LEADERS[n] = true; end

-- "Specified enemies" families (the whole family counts; both Qiqirn kinds are one)
local FAMILIES = {
    ['heraldic imp'] = 'heraldic imp', ['psycheflayer'] = 'psycheflayer', ['poroggo gent'] = 'poroggo gent',
    ['ebony pudding'] = 'ebony pudding', ['racing chariot'] = 'racing chariot',
    ['qiqirn treasure hunter'] = 'qiqirn', ['qiqirn archaeologist'] = 'qiqirn',
};

-- Ordinary Nyzul mobs: on "specified enemy" floors the target is one of these that checks impossible to gauge
-- (floor NMs check impossible too, but their names are their own)
local NORMAL = {};
for _, n in ipairs({ 'ameretat', 'bhoot', 'black pudding', 'bouncing ball', 'bull bugard', 'carmine eruca', 'dahak',
    'death cap', 'deinonychus', 'draugar', 'eastern shadow', "friar's lantern", 'garm', 'greatclaw', 'imp',
    'killing weapon', 'kulshedra', 'leshy', 'lesser colibri', 'magic flagon', 'manticore', 'marid', 'marsh murre',
    'mousse', 'ominous weapon', 'peryton', 'psycheflayer', 'puk', 'puktrap', 'sand lizard', 'spinner', 'stygian pugil',
    'sweeping cluster', 'tainted flesh', 'thousand eyes', 'wajaom tiger', 'wamoura', 'wamouracampa', 'wild karakul',
    'wivre', 'wyvern', 'ziz' }) do NORMAL[n] = true; end

----------------------------------------------------------------------------------------------------
-- The six layouts (each in its own part of the zone)
----------------------------------------------------------------------------------------------------
local LAYOUTS = nil;
local function layouts()
    if (LAYOUTS == nil) then
        local here = addon.path:gsub('[\\/]+$', '');
        local ok, t = pcall(dofile, here .. '\\data\\nyzul_layouts.lua');
        LAYOUTS = (ok and type(t) == 'table') and t or false;
    end
    return LAYOUTS or nil;
end
function nyz.layout(x, y)
    local L = layouts();
    if (L == nil or x == nil) then return nil; end
    for i = 0, 5 do
        local l = L[i];
        if (l ~= nil and x >= l.area[1] and x <= l.area[3] and y >= l.area[2] and y <= l.area[4]) then return l; end
    end
    return nil;
end

----------------------------------------------------------------------------------------------------
-- A new floor
----------------------------------------------------------------------------------------------------
----------------------------------------------------------------------------------------------------
-- Guiding back to the Rune of Transfer once the objective's done: a pin of its own on the rune (marked as an
-- incursion-style guide pin, so Nearest and the party guide leave it be; not saved). Guided to once per floor:
-- stop it and it stays stopped until the next floor.
----------------------------------------------------------------------------------------------------
local rune_done = false;        -- this floor's rune guide has been started
local function drop_rune_pin()
    local g = pins.guided(nyz.ZONE);
    if (g ~= nil and g.nyz) then pins.set_guide(nil, nil); end
    local l = pins.zone(nyz.ZONE);
    local any = false;
    for i = #l, 1, -1 do if (l[i].nyz) then table.remove(l, i); any = true; end end
    if (any) then pins.touch(); end
end

local function rune_guide()
    if (rune_done or not nyz.done or nyz.kind == nil or nyz.kind == 'free' or nyz.lobby) then return; end
    if (cfg('nyzul_rune_guide') == false) then return; end
    local rm = nil;
    for _, m in pairs(nyz.markers) do if (m.kind == 'rune') then rm = m; break; end end
    if (rm == nil) then return; end            -- (not seen yet: tried again until it is)
    rune_done = true;
    local pn = nil;
    for _, q in ipairs(pins.zone(nyz.ZONE)) do if (q.nyz) then pn = q; break; end end
    if (pn == nil) then
        pn = pins.add(nyz.ZONE, rm.x, rm.y, nil, 'Rune of Transfer');
        pn.inc, pn.nyz = true, true;
    end
    pn.x, pn.y, pn.name = rm.x, rm.y, 'Rune of Transfer';
    pn.c, pn.icon = { 0.45, 0.95, 0.55 }, 'diamond';
    pins.touch();
    pins.set_guide(nyz.ZONE, pn.id);
    say('Objective complete: guiding you back to the Rune of Transfer.');
end

local stale_runes = {};
local function new_floor(why)
    -- runes still where they were are the old floor's
    stale_runes = {};
    for key, m in pairs(nyz.markers) do
        if (m.kind == 'rune') then stale_runes[tonumber(key:match('(%d+)$'))] = { m.x, m.y }; end
    end
    -- counted up when no message has said which floor it is
    if (why == 'jump' and nyz.floor ~= nil and os.time() - nyz.floor_t > 15) then nyz.floor = nyz.floor + 1; end
    -- (the new floor's objective may have come just before the jump itself: kept)
    local keep = why == 'jump' and nyz.obj_t ~= nil and os.time() - nyz.obj_t <= 5 and not nyz.done;
    if (not keep) then nyz.objective, nyz.kind, nyz.gear = nil, nil, nil; end
    nyz.done, nyz.family = false, nil;
    nyz.pathos, nyz.target_idx, nyz.names, nyz.nm = {}, {}, {}, {};
    nyz.trail, nyz.start, nyz.markers, nyz.doors, nyz.lamp_mode = {}, nil, {}, {}, nil;
    nyz.arrived_t, nyz.floor_start = os.time(), os.time();
    nyz.lobby = false;
    rune_done = false;
    drop_rune_pin();
    nyz.rev = nyz.rev + 1;
end

----------------------------------------------------------------------------------------------------
-- The chat
----------------------------------------------------------------------------------------------------
local function clean(s)
    s = s:gsub('[\30\31\127].', ''):gsub('[%z\1-\31]', ' ');
    return (s:gsub('^%s+', ''):gsub('%s+$', ''));
end

local function target_index()
    local t = 0;
    pcall(function () t = AshitaCore:GetMemoryManager():GetTarget():GetTargetIndex(0) or 0; end);
    return t;
end

local function same_name_seen(lname, idx)
    for i in pairs(nyz.names[lname] or {}) do if (i ~= idx) then return true; end end
    return false;
end

-- Your /check on your target: impossible to gauge picks the family, or the specified enemy
local function on_check(s)
    local imp = s:find('impossible to gauge', 1, true) ~= nil;
    if (not imp and not s:find('seems to be', 1, true)) then return; end
    local ti = target_index();
    if (ti == 0) then return; end
    local name = game.entity_name(ti) or '';
    if (name == '' or not s:find(name, 1, true)) then return; end
    local ln = name:lower();
    if (not imp or ln:find('^archaic')) then return; end
    nyz.nm[ti] = true;
    if (nyz.kind == 'family' and FAMILIES[ln] and nyz.family == nil) then
        nyz.family = FAMILIES[ln];
        say('Nyzul: the target family is ' .. nyz.family .. '.');
        nyz.rev = nyz.rev + 1;
    elseif (nyz.kind == 'single' and not FAMILIES[ln] and not LEADERS[ln]) then
        if (NORMAL[ln] or same_name_seen(ln, ti)) then
            nyz.target_idx[ti] = true;
            say(('Nyzul: target found - %s (%03X).'):fmt(name, ti));
            nyz.rev = nyz.rev + 1;
        else
            say(('Nyzul: %s checks impossible but no other %s seen yet - probably a floor NM, not the target.'):fmt(name, name));
        end
    end
end

local function line(s)
    local l = s:lower();
    on_check(s);
    -- the floor ("Welcome to Floor 23.", "Floor 23 objective complete.", "Commencing transfer to Floor 24...")
    local f = l:match('welcome to floor%s+(%d+)') or l:match('commencing transfer to floor%s+(%d+)') or l:match('floor%s+(%d+) objective complete');
    if (f ~= nil) then nyz.floor, nyz.floor_t = tonumber(f), os.time(); nyz.rev = nyz.rev + 1; end
    if (l:find('welcome to floor', 1, true)) then nyz.arrived_t, nyz.lobby = os.time(), false; end
    if (l:find('commencing nyzul isle', 1, true)) then nyz.lobby = true; nyz.restricted = {}; end
    -- the objective
    if (l:match('^objective:')) then
        nyz.objective = s:gsub('^[Oo]bjective:%s*', ''):gsub('%.$', '');
        if (l:find('enemy leader', 1, true)) then nyz.kind = 'leader';
        elseif (l:find('specified enemies', 1, true)) then nyz.kind = 'family';
        elseif (l:find('specified enemy', 1, true)) then nyz.kind = 'single';
        elseif (l:find('all enemies', 1, true)) then nyz.kind = 'all';
        elseif (l:find('lamp', 1, true)) then nyz.kind = 'lamps';
        else nyz.kind = 'other'; end
        nyz.done = false;
        nyz.obj_t = os.time();
        nyz.rev = nyz.rev + 1;
    end
    if (l:find('objective complete', 1, true)) then nyz.done = true; nyz.rev = nyz.rev + 1; end
    -- the Archaic Gears' rule, and what they cost
    if (l:find('avoid discovery by archaic gears', 1, true)) then nyz.gear = 'avoid'; nyz.rev = nyz.rev + 1;
    elseif (l:find('do not destroy archaic gears', 1, true)) then nyz.gear = 'keep'; nyz.rev = nyz.rev + 1; end
    if (nyz.gear ~= nil) then
        local mins = l:match('time limit has been reduced by (%d+) minute');
        if (mins ~= nil) then nyz.pathos[#nyz.pathos + 1] = '-' .. mins .. ' min'; end
        if (l:find('potential token reward reduced', 1, true)) then nyz.pathos[#nyz.pathos + 1] = 'reward down'; end
    end
    -- restrictions, until "... restriction has been removed."
    local function rkey(t) return (t:lower():gsub('ies$', 'y'):gsub('s$', '')); end
    local what = s:match('^([%a ]-) is restricted%.') or s:match('^([%a ]-) are restricted%.');
    if (what ~= nil and what ~= '') then
        local known = false;
        for _, r in ipairs(nyz.restricted) do if (rkey(r) == rkey(what)) then known = true; end end
        if (not known) then nyz.restricted[#nyz.restricted + 1] = what; end
        if (nyz.gear ~= nil) then nyz.pathos[#nyz.pathos + 1] = what .. ' restricted'; end
        nyz.rev = nyz.rev + 1;
    end
    local gone = s:match('^([%a ]-) restriction has been removed');
    if (gone ~= nil) then
        for i = #nyz.restricted, 1, -1 do if (rkey(nyz.restricted[i]) == rkey(gone)) then table.remove(nyz.restricted, i); end end
        nyz.rev = nyz.rev + 1;
    end
    -- lamps
    if (l:find('activated in a specific order', 1, true)) then nyz.lamp_mode = 'order';
    elseif (l:find('activated at the same time', 1, true)) then nyz.lamp_mode = 'all'; end
    if (l:find('certification code', 1, true)) then nyz.lamp_mode = 'code'; end
end

function nyz.on_text(e)
    if (zd.zone ~= nyz.ZONE or e == nil or e.message == nil) then return; end
    for part in e.message:gmatch('[^\r\n\7]+') do
        local s = clean(part);
        if (s ~= '') then pcall(line, s); end
    end
end

----------------------------------------------------------------------------------------------------
-- Each moment: your path, what's around, and the floor's targets for tracking
----------------------------------------------------------------------------------------------------
local last_t, scan_t, last_pos = 0, 0, nil;

local function door_key(L, x, y)
    local best, bd = nil, 3;
    for _, set in ipairs({ { 'd', L.doors }, { 'p', L.passages } }) do
        local t = set[2];
        if (t ~= nil) then
            for k = 1, #t, 4 do
                local dx = math.max(t[k] - x, 0, x - t[k + 2]);
                local dy = math.max(t[k + 1] - y, 0, y - t[k + 3]);
                local d = math.sqrt(dx * dx + dy * dy);
                if (d <= bd) then best, bd = set[1] .. k, d; end
            end
        end
    end
    return best;
end

local function scan_around(px, py, pz)
    local ok, ent = pcall(function () return AshitaCore:GetMemoryManager():GetEntity(); end);
    if (not ok or ent == nil) then return; end
    local L = nyz.layout(px, py);
    local seen = {};
    for i = 1, 0x8FF do
        if (bit.band(ent:GetRenderFlags0(i), 0x200) == 0x200) then
            local raw = ent:GetName(i);
            local name = raw and zd.clean(raw) or '';
            local x, y, z = ent:GetLocalPositionX(i), ent:GetLocalPositionY(i), ent:GetLocalPositionZ(i);
            local here = name ~= '' and (x ~= 0 or y ~= 0) and (pz == nil or z == nil or math.abs(z - pz) <= 8);
            if (here) then
                local ln = name:lower();
                local sf = ent:GetSpawnFlags(i);
                if (bit.band(sf, 0x10) ~= 0) then
                    -- a mob: remembered by name for this floor
                    if (ent:GetHPPercent(i) > 0) then
                        nyz.names[ln] = nyz.names[ln] or {};
                        if (not nyz.names[ln][i]) then nyz.names[ln][i] = true; nyz.rev = nyz.rev + 1; end
                        nyz.names[ln]._name = name;
                    end
                elseif (bit.band(sf, 0x01) == 0) then
                    -- an NPC: the rune, a lamp, a door
                    local kind = nil;
                    if (ln:find('rune of transfer', 1, true)) then kind = 'rune';
                    elseif (ln:find('lamp', 1, true)) then kind = 'lamp'; end
                    if (kind == 'rune') then
                        local st = stale_runes[i];
                        if (st ~= nil and math.abs(st[1] - x) < 1 and math.abs(st[2] - y) < 1) then kind = nil; end
                        -- (only the one near where you arrived: a spare one is parked elsewhere)
                        if (kind ~= nil and nyz.start ~= nil and math.sqrt((nyz.start[1] - x) ^ 2 + (nyz.start[2] - y) ^ 2) > 15) then kind = nil; end
                    end
                    if (kind == 'lamp' and nyz.lobby) then kind = nil; end
                    if (kind ~= nil) then
                        local key = kind .. ':' .. i;
                        local m = nyz.markers[key];
                        if (m == nil) then
                            m = { kind = kind };
                            -- lamps are always 724, 725... so 724 = A, the same letter for the whole party
                            if (kind == 'lamp' and i >= 724 and i < 750) then m.letter = string.char(65 + i - 724); end
                            nyz.markers[key] = m;
                            nyz.rev = nyz.rev + 1;
                        end
                        m.x, m.y, m.gone = x, y, false;
                        seen[key] = true;
                    elseif (raw:sub(1, 1) == '_' and L ~= nil and not nyz.lobby and os.time() - (nyz.floor_start or 0) >= 2) then
                        -- a door: status 8 = no barrier on this floor, 9 = barrier
                        local st = ent:GetStatus(i);
                        if (st == 8 or st == 9) then
                            local k = door_key(L, x, y);
                            if (k ~= nil) then nyz.doors[k] = (st == 8) and 'open' or 'closed'; end
                        end
                    end
                end
            end
        end
    end
    -- near one that isn't there any more: gone
    for key, m in pairs(nyz.markers) do
        if (not seen[key] and not m.gone and math.sqrt((m.x - px) ^ 2 + (m.y - py) ^ 2) < 20) then m.gone = true; end
    end
end

-- The floor's targets, tracked while the objective lasts (as an incursion's are): zd.extra by name, zd.extra_idx
-- for the one specified enemy
local synced = nil;
function nyz.sync_track()
    local ex, exi = {}, {};
    local key = 'off';
    if (nyz.on and not nyz.done and cfg('nyzul_track') ~= false and nyz.kind ~= nil) then
        key = nyz.kind .. ':' .. tostring(nyz.family) .. ':' .. nyz.rev;
        for ln, t in pairs(nyz.names) do
            local name = t._name or ln;
            local hit = false;
            if (nyz.kind == 'all') then hit = not ln:find('^archaic');
            elseif (nyz.kind == 'leader') then hit = LEADERS[ln] == true;
            elseif (nyz.kind == 'family') then hit = FAMILIES[ln] ~= nil and (nyz.family == nil or FAMILIES[ln] == nyz.family); end
            if (hit) then ex[name] = (nyz.kind == 'leader') and 'boss' or true; end
        end
        if (nyz.kind == 'single') then for i in pairs(nyz.target_idx) do exi[i] = true; end end
    end
    if (key == synced and zd.extra == nyz._ex) then return; end
    synced = key;
    if (key == 'off' and nyz._ex == nil) then return; end      -- (not ours to clear)
    if (key == 'off') then ex, nyz._ex = {}, nil; else nyz._ex = ex; end
    zd.extra, zd.extra_idx = ex, exi;
end

function nyz.tick()
    local here = zd.zone == nyz.ZONE;
    if (here ~= nyz.on) then
        nyz.on = here;
        if (here) then new_floor('zone'); nyz.floor = nil; nyz.restricted = {}; end
        nyz.rev = nyz.rev + 1;
    end
    if (not here) then
        if (nyz._ex ~= nil) then nyz.sync_track(); end
        if (rune_done) then rune_done = false; drop_rune_pin(); end
        return;
    end
    local now = os.clock();
    if (now - last_t < 0.2) then return; end
    last_t = now;
    local px, py = game.pos();
    if (px == nil) then return; end
    local pz = game.height and game.height() or nil;
    -- a jump (a rune's transfer): a new floor
    if (last_pos ~= nil and math.sqrt((px - last_pos[1]) ^ 2 + (py - last_pos[2]) ^ 2) > 30) then new_floor('jump'); end
    last_pos = { px, py };
    if (nyz.start == nil) then nyz.start = { px, py }; end
    -- your path: a point every yalm
    local tr = nyz.trail;
    local lp = tr[#tr];
    if (lp == nil or (px - lp[1]) ^ 2 + (py - lp[2]) ^ 2 >= 1) then
        tr[#tr + 1] = { px, py };
        if (#tr > 6000) then table.remove(tr, 1); end
    end
    -- no objective a while after arriving: a free floor
    if (nyz.kind == nil and nyz.arrived_t ~= nil and os.time() - nyz.arrived_t > 6 and nyz.floor ~= nil and not nyz.lobby) then
        nyz.kind, nyz.objective, nyz.done = 'free', 'Free floor', true;
        nyz.rev = nyz.rev + 1;
    end
    if (now - scan_t >= 0.5) then
        scan_t = now;
        pcall(scan_around, px, py, pz);
    end
    nyz.sync_track();
    rune_guide();
end

----------------------------------------------------------------------------------------------------
-- The lines under the minimap
----------------------------------------------------------------------------------------------------
local GREEN, GOLD, RED, VIOLET, WHITE = { 0.45, 0.95, 0.55 }, { 1.0, 0.85, 0.35 }, { 1.0, 0.45, 0.45 }, { 0.80, 0.60, 1.0 }, { 0.92, 0.92, 0.95 };
function nyz.lines()
    if (not nyz.on or cfg('nyzul_lines') == false) then return {}; end
    local out = {};
    local head = (nyz.floor and ('Floor ' .. nyz.floor) or 'Nyzul Isle');
    if (nyz.objective ~= nil) then head = head .. ':  ' .. nyz.objective; end
    out[#out + 1] = { head, nyz.done and GREEN or WHITE };
    if (nyz.done and nyz.kind ~= 'free') then out[#out + 1] = { 'Objective complete - the rune is ready', GREEN };
    elseif (nyz.kind == 'single' and next(nyz.target_idx) == nil) then
        out[#out + 1] = { '/check ordinary mobs: the target checks Impossible to gauge', GOLD };
    elseif (nyz.kind == 'family' and nyz.family == nil) then
        out[#out + 1] = { '/check one: the family that checks Impossible is the target', GOLD };
    elseif (nyz.kind == 'family') then
        out[#out + 1] = { 'Target family: ' .. nyz.family, GOLD };
    elseif (nyz.kind == 'lamps') then
        local n = 0;
        for _, m in pairs(nyz.markers) do if (m.kind == 'lamp') then n = n + 1; end end
        local how = (nyz.lamp_mode == 'order') and 'in a specific order' or ((nyz.lamp_mode == 'all') and 'at the same time'
            or ((nyz.lamp_mode == 'code') and 'everyone in the party must use it' or nil));
        out[#out + 1] = { ('Lamps found: %d%s'):fmt(n, how and ('  (' .. how .. ')') or ''), GOLD };
    end
    if (nyz.gear == 'avoid') then out[#out + 1] = { 'Archaic Gears: avoid being seen', VIOLET };
    elseif (nyz.gear == 'keep') then out[#out + 1] = { 'Archaic Gears: do not destroy them', VIOLET }; end
    if (#nyz.pathos > 0) then out[#out + 1] = { 'Penalties: ' .. table.concat(nyz.pathos, ', '), RED }; end
    if (#nyz.restricted > 0) then out[#out + 1] = { 'Restricted: ' .. table.concat(nyz.restricted, ', '), RED }; end
    return out;
end

----------------------------------------------------------------------------------------------------
-- Drawing the floor: on the big map (straight onto the canvas) and the minimap (clipped to its shape)
----------------------------------------------------------------------------------------------------
local function U(c, a) return imgui.GetColorU32({ c[1], c[2], c[3], (c[4] or 1) * (a or 1) }); end
local WALL_C, DOOR_C, TRAIL_C = { 0.62, 0.66, 0.78 }, { 0.35, 0.60, 1.0 }, { 0.55, 0.85, 1.0 };
local RUNE_C, LAMP_C = { 0.30, 0.90, 1.0 }, { 1.0, 0.90, 0.20 };

-- Each wall rectangle as its middle line and thickness: { ax, ay, bx, by, thick }
local seg_cache = {};
local function segs(rects, key)
    if (seg_cache[key] ~= nil) then return seg_cache[key]; end
    local out = {};
    for k = 1, #rects, 4 do
        local x1, y1, x2, y2 = rects[k], rects[k + 1], rects[k + 2], rects[k + 3];
        local w, h = math.abs(x2 - x1), math.abs(y2 - y1);
        if (w >= h) then
            local my = (y1 + y2) / 2;
            out[#out + 1] = { math.min(x1, x2), my, math.max(x1, x2), my, math.max(h, 0.6) };
        else
            local mx = (x1 + x2) / 2;
            out[#out + 1] = { mx, math.min(y1, y2), mx, math.max(y1, y2), math.max(w, 0.6) };
        end
    end
    seg_cache[key] = out;
    return out;
end

-- The part of a screen segment inside the minimap's shape (a circle of radius r round 0,0, or a square), or nil
local function clip(ax, ay, bx, by, r, square)
    local dx, dy = bx - ax, by - ay;
    local t0, t1 = 0, 1;
    if (square) then
        for _, pq in ipairs({ { -dx, ax + r }, { dx, r - ax }, { -dy, ay + r }, { dy, r - ay } }) do
            local p, q = pq[1], pq[2];
            if (p == 0) then
                if (q < 0) then return nil; end
            else
                local t = q / p;
                if (p < 0) then if (t > t1) then return nil; elseif (t > t0) then t0 = t; end
                else if (t < t0) then return nil; elseif (t < t1) then t1 = t; end end
            end
        end
    else
        local a = dx * dx + dy * dy;
        if (a < 1e-6) then return ((ax * ax + ay * ay) <= r * r) and { ax, ay, bx, by } or nil; end
        local b = 2 * (ax * dx + ay * dy);
        local c = ax * ax + ay * ay - r * r;
        local disc = b * b - 4 * a * c;
        if (disc < 0) then return nil; end
        local sq = math.sqrt(disc);
        local u0, u1 = (-b - sq) / (2 * a), (-b + sq) / (2 * a);
        t0, t1 = math.max(0, u0), math.min(1, u1);
        if (t0 > t1) then return nil; end
    end
    return { ax + dx * t0, ay + dy * t0, ax + dx * t1, ay + dy * t1 };
end

-- opts: { w2s = function (x, y) -> sx, sy, scale = pixels per yalm, clip = { cx, cy, r, square } or nil, S = size }
function nyz.draw(dl, opts)
    if (not nyz.on or cfg('nyzul_map') == false) then return; end
    local px, py = game.pos();
    if (px == nil) then return; end
    local L = nyz.layout(px, py);
    local w2s, sc = opts.w2s, opts.scale;
    local C = opts.clip;
    local S = opts.S or 1;
    local function seg(ax, ay, bx, by, col, th)
        local sax, say_ = w2s(ax, ay);
        local sbx, sby = w2s(bx, by);
        if (C ~= nil) then
            local c = clip(sax - C[1], say_ - C[2], sbx - C[1], sby - C[2], C[3], C[4]);
            if (c == nil) then return; end
            sax, say_, sbx, sby = c[1] + C[1], c[2] + C[2], c[3] + C[1], c[4] + C[2];
        end
        dl:AddLine({ sax, say_ }, { sbx, sby }, col, th);
    end
    -- walls, then doors (blue until the game says; open ones go, closed ones turn to wall)
    if (L ~= nil) then
        local wa = tonumber(cfg('nyzul_wall_alpha')) or 0.75;
        for _, s in ipairs(segs(L.walls, L.name)) do seg(s[1], s[2], s[3], s[4], U(WALL_C, wa), math.max(1, s[5] * sc)); end
        for _, set in ipairs({ { 'd', L.doors }, { 'p', L.passages } }) do
            local t = set[2] or {};
            local ss = segs(t, L.name .. set[1]);
            for n, s in ipairs(ss) do
                local st = nyz.doors[set[1] .. (n * 4 - 3)];
                if (st ~= 'open') then
                    local col = (st == 'closed') and U(WALL_C, wa) or U(DOOR_C, 0.85);
                    seg(s[1], s[2], s[3], s[4], col, math.max(1.5, s[5] * sc));
                end
            end
        end
    end
    -- your path
    local tr = nyz.trail;
    local tc = U(TRAIL_C, tonumber(cfg('nyzul_trail_alpha')) or 0.55);
    for k = 2, #tr do seg(tr[k - 1][1], tr[k - 1][2], tr[k][1], tr[k][2], tc, 1.6 * S); end
    -- where you arrived, the rune, the lamps
    local function inside(sx, sy)
        if (C == nil) then return true; end
        local dx, dy = sx - C[1], sy - C[2];
        if (C[4]) then return math.abs(dx) <= C[3] and math.abs(dy) <= C[3]; end
        return dx * dx + dy * dy <= C[3] * C[3];
    end
    if (nyz.start ~= nil) then
        local sx, sy = w2s(nyz.start[1], nyz.start[2]);
        if (inside(sx, sy)) then dl:AddCircle({ sx, sy }, 5 * S, U({ 0.3, 1.0, 0.4 }, 0.9), 16, 1.6); end
    end
    for _, m in pairs(nyz.markers) do
        local sx, sy = w2s(m.x, m.y);
        if (inside(sx, sy)) then
            local a = m.gone and 0.35 or 1;
            if (m.kind == 'rune') then
                local r = 6 * S;
                dl:AddQuadFilled({ sx, sy - r }, { sx + r, sy }, { sx, sy + r }, { sx - r, sy }, U(RUNE_C, 0.9 * a));
                if (nyz.done) then dl:AddCircle({ sx, sy }, r + 4 + ((os.clock() * 1.2) % 1) * 6, U({ 0.45, 0.95, 0.55 }, 0.8 * a), 20, 1.6); end
            else
                dl:AddCircleFilled({ sx, sy }, 5 * S, U(LAMP_C, 0.9 * a), 16);
                if (m.letter ~= nil) then
                    local tw, th = imgui.CalcTextSize(m.letter);
                    dl:AddText({ sx + 6 * S, sy - th / 2 }, U(LAMP_C, a), m.letter);
                end
            end
        end
    end
end

-- What a marker on the maps is, for a tooltip
function nyz.hover(w2s, mx, my, maxd)
    if (not nyz.on) then return nil; end
    local best, bd = nil, maxd or 100;
    for _, m in pairs(nyz.markers) do
        local sx, sy = w2s(m.x, m.y);
        local d = (sx - mx) ^ 2 + (sy - my) ^ 2;
        if (d < bd) then best, bd = m, d; end
    end
    if (best == nil) then return nil; end
    if (best.kind == 'rune') then return { 'Rune of Transfer', nyz.done and 'Ready (objective complete)' or 'Not ready yet' }; end
    return { 'Lamp' .. (best.letter and (' ' .. best.letter) or ''), best.gone and 'Out of view' or 'Here' };
end

return nyz;
