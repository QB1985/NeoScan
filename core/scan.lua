-- scan.lua : wide scan - asking for one, reading what comes back, filtering the game's own list
-- (filterscan's job), and watching for tracked mobs (the minimap draws them).
local chat     = require('chat');
local config   = require('configs.config');
local zd       = require('core.zonedata');
local game     = require('core.game');
local helm     = require('core.helm');
local habitat  = require('core.habitat');
local sound    = require('core.sound');

local scan = {
    results  = {},      -- idx -> { idx, name, lvl, typ, x, y, t, id } from wide scan (this zone)
    live     = {},      -- idx -> { name, x, y, z } tracked mobs the client can see right now
    heights  = {},      -- idx -> { name, z } the height each was last seen at (this zone)
    dead     = {},      -- idx -> os.time() it was seen defeated (its scan spot is dropped; a later scan brings it back)
    scan_id  = 0,       -- goes up with every scan
    busy     = false,   -- a scan is coming in
    started  = 0,       -- os.clock() the scan was asked for
    last_in  = 0,       -- os.clock() of the last entry
    last_t   = nil,     -- os.time() of the last finished scan
    count    = 0,       -- entries in the last scan
    shown    = 0,       -- of those, how many the game's list was allowed to show
    found    = {},      -- tracked spawns the last scan found
};

local ENT_LAST   = 0x8FF;
local LIVE_EVERY = 0.25;

local function say(s) print(chat.header('NeoScan'):append(chat.message(s))); end

----------------------------------------------------------------------------------------------------
-- The filter (what the game's wide scan list may show)
----------------------------------------------------------------------------------------------------
local function terms()
    local out = {};
    for t in tostring(config.get('filter_text') or ''):gmatch('[^,]+') do
        t = t:lower():gsub('^%s+', ''):gsub('%s+$', '');
        if (t ~= '') then out[#out + 1] = t; end
    end
    return out;
end

-- Is any filter set at all?
function scan.filter_on()
    if (#terms() > 0) then return true; end
    local z = zd.z();
    if (next(z.scan) ~= nil) then return true; end
    return false;
end

-- Does this spawn get through the filter?
function scan.matches(idx, name)
    local z = zd.z();
    local n = (name or ''):lower();
    if (name ~= nil and z.scan[name]) then return true; end
    if (config.get('tracked_pass') and zd.tracked(idx, name)) then return true; end
    for _, t in ipairs(terms()) do
        if (n ~= '' and n:find(t, 1, true)) then return true; end
        if (tostring(idx) == t) then return true; end
        local h = t:match('^0x(%x+)$') or t:match('^(%x%x%x)$');
        if (h ~= nil and tonumber(h, 16) == idx) then return true; end
    end
    return false;
end

----------------------------------------------------------------------------------------------------
-- Asking for a scan
----------------------------------------------------------------------------------------------------
scan.COOLDOWN = 10;      -- seconds between scans NeoScan sends (panel, controller, command, auto)

-- Seconds until another scan may be sent (0 = now)
function scan.wait()
    return math.max(0, scan.COOLDOWN - (os.clock() - (scan.sent_at or -999)));
end

-- The request: the game's own, copied the first time you use its Wide Scan (see on_packet_out),
-- else the standard one - 0x0F4, two dwords: id, size (in dwords, shifted), sync, then flag 1 = "send the list".
local DEFAULT_REQ = { 0xF4, 0x04, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00 };
local function request_bytes()
    local hex = config.get('scan_packet');
    if (type(hex) == 'string' and #hex >= 16 and #hex % 2 == 0) then
        local out = {};
        for i = 1, #hex, 2 do out[#out + 1] = tonumber(hex:sub(i, i + 1), 16) or 0; end
        if (out[1] == 0xF4) then
            out[3], out[4] = 0, 0;                                   -- (the sync: Ashita fills it in)
            return out, true;
        end
    end
    return DEFAULT_REQ, false;
end
function scan.request_text()
    local b, copied = request_bytes();
    local h = {};
    for _, v in ipairs(b) do h[#h + 1] = ('%02X'):fmt(v); end
    return table.concat(h, ' ') .. (copied and '  (copied from the game)' or '  (standard)');
end

-- Returns true, or false and why ('busy' or the seconds left)
function scan.request()
    if (scan.busy and os.clock() - scan.started < 4) then return false, 'busy'; end
    local w = scan.wait();
    if (w > 0) then return false, w; end
    scan.sent_at = os.clock();
    scan.pulse_t = os.clock();
    local bytes = request_bytes();
    AshitaCore:GetPacketManager():AddOutgoingPacket(0xF4, bytes);
    scan.ours = true;
    scan.answered = false;
    scan.busy = true;
    scan.started = os.clock();
    scan.last_in = os.clock();
    scan.scan_id = scan.scan_id + 1;
    scan.count, scan.shown, scan.found = 0, 0, {};
    return true;
end

local function finish()
    if (not scan.busy) then return; end
    scan.busy = false;
    -- our request got no answer at all: say so, rather than nothing happening
    if (scan.ours and scan.count == 0 and not scan.answered) then
        scan.ours = false;
        say('The server did not answer the wide scan. Your job may not have Wide Scan, or it can\'t be used in this zone.'
            .. ((config.get('scan_packet') or '') == '' and ' If the game\'s own Wide Scan works, use it once: NeoScan copies its request.' or ''));
        return;
    end
    scan.ours = false;
    scan.last_t = os.time();
    if (config.get('announce_scan') and #scan.found > 0) then
        local px, py = game.pos();
        table.sort(scan.found, function (a, b) return (a.d or 0) < (b.d or 0); end);
        local parts = {};
        for i, r in ipairs(scan.found) do
            if (i > 6) then parts[#parts + 1] = ('+%d more'):fmt(#scan.found - 6); break; end
            local tag = r.nm and ' (NM)' or (r.ph and (' (PH ' .. r.ph .. ')') or '');
            parts[#parts + 1] = ('%s%s %dy %s'):fmt(r.name, tag, math.floor(r.d or 0), r.dir or '');
        end
        say(('Wide scan found %d tracked: %s'):fmt(#scan.found, table.concat(parts, ', ')));
    end
end

----------------------------------------------------------------------------------------------------
-- Packets
----------------------------------------------------------------------------------------------------
local function clean_name(s)
    if (s == nil) then return nil; end
    s = s:gsub('%z.*$', ''):gsub('^%s+', ''):gsub('%s+$', ''):gsub('^[^%w]+(%w)', '%1');
    if (s == '' or s:find('[%c\128-\255]')) then return nil; end
    return s;
end

function scan.on_packet_in(e)
    if (e.id == 0x00A) then                                           -- zoned in
        if (struct.unpack('b', e.data_modified, 0x80 + 0x01) == 1) then return; end   -- (mog house)
        local zid = struct.unpack('H', e.data_modified, 0x30 + 0x01);
        local sub = struct.unpack('H', e.data_modified, 0x9E + 0x01);
        scan.results, scan.live, scan.found, scan.heights, scan.dead = {}, {}, {}, {}, {};
        scan.busy, scan.count, scan.shown, scan.last_t = false, 0, 0, nil;
        zd.set_zone(zid, sub);
        return;
    end

    if (e.id == 0x0F6) then                                           -- the scan's start / end
        scan.answered = true;
        if (#e.data_modified < 0x08) then return; end
        local st = struct.unpack('L', e.data_modified, 0x04 + 0x01);
        scan.last_state = st;
        if (st == 2) then finish(); end
        return;
    end

    if (e.id ~= 0x0F4) then return; end

    local d = e.data_modified;
    local idx = struct.unpack('H', d, 0x04 + 0x01);
    local lvl = struct.unpack('b', d, 0x06 + 0x01);
    local typ = struct.unpack('B', d, 0x07 + 0x01);
    local dx  = struct.unpack('h', d, 0x08 + 0x01);
    local dy  = struct.unpack('h', d, 0x0A + 0x01);
    local pname = (#d >= 0x0C + 1) and clean_name(d:sub(0x0C + 1, math.min(#d, 0x0C + 16))) or nil;
    local name = zd.name_of(idx) or pname or game.entity_name(idx);

    scan.answered = true;
    -- an entry that arrives without our asking still counts as a scan (the game's own Wide Scan)
    if (not scan.busy) then
        scan.busy = true;
        scan.started = os.clock();
        scan.pulse_t = os.clock();
        scan.scan_id = scan.scan_id + 1;
        scan.count, scan.shown, scan.found = 0, 0, {};
    end
    scan.last_in = os.clock();
    scan.count = scan.count + 1;

    -- one seen defeated lately: the server's wide scan still lists a body until it fades (several seconds, up to
    -- about half a minute), so a scan then isn't it up again - it's left off until it's been gone a while (a mob
    -- back up in view clears this at once)
    if (scan.dead[idx] ~= nil and os.time() - scan.dead[idx] < scan.DEAD_HOLD) then return; end
    local px, py = game.pos();
    local r = scan.results[idx];
    if (r == nil) then r = { idx = idx }; scan.results[idx] = r; end
    scan.dead[idx] = nil;       -- (in a scan again, after the body's had time to fade: up again)
    r.name, r.lvl, r.typ, r.t, r.id = name, lvl, typ, os.time(), scan.scan_id;
    r.dx, r.dy = dx, dy;
    if (px ~= nil) then r.x, r.y = px + dx, py + dy; end

    -- habitat: a mob the scan found (one MobDB knows, or one already seen as a monster)
    if (name ~= nil and r.x ~= nil and config.get('habitat_on') and helm.type_of(name) == nil
            and ((zd.mobdb ~= nil and zd.mobdb[name] ~= nil) or habitat.get(zd.zone, name) ~= nil or zd.is_custom(name))) then
        habitat.mark(zd.zone, name, r.x, r.y);
    end

    if (name ~= nil) then
        if (zd.note_seen(idx, name, typ, config.get('auto_custom'))) then
            say(('New custom mob for this zone: %s (%03X, found by wide scan)'):fmt(name, idx));
        end
        if (zd.tracked(idx, name) and helm.type_of(name) == nil) then
            local d2 = math.sqrt(dx * dx + dy * dy);
            scan.found[#scan.found + 1] = { name = name, idx = idx, d = d2, dir = game.compass(dx, dy),
                nm = zd.is_nm(name), ph = zd.ph_of(idx, name) };
        end
    end

    -- filterscan: hide what doesn't match from the game's list
    if (config.get('filter_game') and scan.filter_on()) then
        if (not scan.matches(idx, name)) then
            e.blocked = true;
            return;
        end
    end
    scan.shown = scan.shown + 1;
end

-- The game's own Wide Scan request going out: keep a copy, so NeoScan sends exactly what the game does
function scan.on_packet_out(e)
    if (e.id ~= 0x0F4 or e.injected) then return; end
    local d = e.data_modified or e.data;
    if (d == nil or #d < 8) then return; end
    local n = math.min(#d, e.size or #d, 32);
    local h = {};
    for i = 1, n do h[#h + 1] = ('%02X'):fmt(d:byte(i)); end
    local hex = table.concat(h);
    if (hex ~= config.get('scan_packet')) then
        config.set('scan_packet', hex);
        say('Copied the game\'s Wide Scan request; the WIDE SCAN button and controller now send the same.');
    end
end

----------------------------------------------------------------------------------------------------
-- Live watch: tracked mobs that come into the client's view
----------------------------------------------------------------------------------------------------
local live_t = 0;
function scan.tick()
    local now = os.clock();
    if (scan.busy and now - scan.last_in > 2.0) then finish(); end

    if (now - live_t >= LIVE_EVERY) then
        live_t = now;
        local ok, ent = pcall(function () return AshitaCore:GetMemoryManager():GetEntity(); end);
        local z = zd.z();
        local any = next(z.track) ~= nil or next(z.track_idx) ~= nil or next(zd.extra) ~= nil or next(zd.extra_idx) ~= nil;
        local live = {};
        if (ok and ent ~= nil and any) then
            local px, py = game.pos();
            for i = 0, ENT_LAST do
                if (bit.band(ent:GetRenderFlags0(i), 0x200) == 0x200 and bit.band(ent:GetSpawnFlags(i), 0x01) == 0
                        and ent:GetHPPercent(i) > 0) then
                    local name = zd.clean(ent:GetName(i));
                    -- (named differently from the zone file - custom content: the zone file's name, when that's the
                    -- tracked one, so it matches the list and wide scan)
                    local fname = zd.name_of(i);
                    if (fname ~= nil and fname ~= name and not zd.tracked(i, name) and zd.tracked(i, fname)) then name = fname; end
                    if (name ~= '' and zd.tracked(i, name) and helm.type_of(name) == nil) then
                        local x, y = ent:GetLocalPositionX(i), ent:GetLocalPositionY(i);
                        local h = ent:GetLocalPositionZ(i);
                        live[i] = { name = name, x = x, y = y, z = h };
                        scan.heights[i] = { name = name, z = h };      -- (remembered for when it's out of view)
                        if (scan.live[i] == nil) then
                            sound.for_mob(zd.is_nm(name), zd.ph_of(i, name));
                        end
                        -- (an incursion's ordinary targets come and go too often to announce; its boss is)
                        local extra = zd.extra[name];
                        local quiet = extra == true and not zd.is_track(name) and not zd.is_track_idx(i);
                        if (scan.live[i] == nil and config.get('announce') and px ~= nil and not quiet) then
                            local nm, ph = zd.is_nm(name), zd.ph_of(i, name);
                            local d = math.sqrt((x - px) ^ 2 + (y - py) ^ 2);
                            local what = nm and 'NM up' or (ph and ('Placeholder for ' .. ph) or ((extra == 'boss') and 'Incursion boss' or ((extra == 'bonus') and 'Incursion bonus target' or 'Tracked')));
                            say(('%s: %s (%03X) %dy %s'):fmt(what, name, i, math.floor(d), game.compass(x - px, y - py)));
                        end
                        zd.note_seen(i, name, nil, false);
                    end
                end
            end
        end
        -- tracked ones in view a moment ago and not now: defeated (HP 0, or the dead / despawning status), or gone from
        -- well inside view (a defeated mob's body goes; one walking away fades at the edge) - their scan spots go too,
        -- rather than lingering on the maps until they're stale
        if (ok and ent ~= nil) then
            local px, py = game.pos();
            for i, m in pairs(scan.live) do
                if (live[i] == nil) then
                    local gone = false;
                    pcall(function ()
                        if (bit.band(ent:GetRenderFlags0(i), 0x200) == 0x200) then
                            local st = ent:GetStatus(i);
                            gone = ent:GetHPPercent(i) == 0 or st == 2 or st == 3 or not zd.same_mob(i, ent:GetName(i), m.name);
                        elseif (px ~= nil) then
                            gone = ((m.x - px) ^ 2 + (m.y - py) ^ 2) < 38 * 38;
                        end
                    end);
                    if (gone) then scan.mark_dead(i); end
                end
            end
        end
        -- (one marked defeated that's in view and up again: respawned)
        for i in pairs(live) do scan.dead[i] = nil; end
        scan.live = live;
    end
end

scan.DEAD_HOLD = 45;        -- seconds a defeated mob's scan sightings are ignored (its body is still listed)

-- A tracked mob seen defeated: its last scan spot is dropped
function scan.mark_dead(i)
    if (scan.dead[i] == nil) then pcall(zd.note_killed, i); end     -- (for the placeholder timer: since defeated)
    scan.results[i] = nil;
    scan.dead[i] = os.time();
end

-- The chat says one was defeated ("Name defeats the Crawler.", "The Crawler falls to the ground."): when it's
-- one wide scan saw that isn't in view, the nearest of that name is taken as the one
local DEFEAT = { '^.- defeats? the (.-)%.$', '^.- defeats? (.-)%.$', '^the (.-) falls to the ground%.$', '^(.-) falls to the ground%.$',
    '^the (.-) was defeated', '^(.-) was defeated' };
function scan.on_text(e)
    if (e == nil or e.message == nil) then return; end
    for part in e.message:gmatch('[^\r\n\7]+') do
        local s = part:gsub('[\30\31\127].', ''):gsub('[%z\1-\31]', ''):gsub('^%s+', ''):gsub('%s+$', '');
        local ls = s:lower();
        if (ls:find('defeat', 1, true) or ls:find('falls to the ground', 1, true)) then
            local who = nil;
            for _, pat in ipairs(DEFEAT) do who = ls:match(pat); if (who ~= nil) then break; end end
            if (who ~= nil) then who = who:gsub('^[^%w]+(%w)', '%1'); end    -- (an event's symbol before the name)
            if (who ~= nil and who ~= '') then
                local px, py = game.pos();
                local best, bd = nil, math.huge;
                for i, r in pairs(scan.results) do
                    if (scan.live[i] == nil and r.name ~= nil and r.name:lower() == who and r.x ~= nil) then
                        local d = (px ~= nil) and ((r.x - px) ^ 2 + (r.y - py) ^ 2) or 0;
                        if (d < bd) then best, bd = i, d; end
                    end
                end
                if (best ~= nil) then scan.mark_dead(best); end
            end
        end
    end
end

-- /nscan debug: how the last scan's positions line up with what the client can see
function scan.debug()
    local ent = AshitaCore:GetMemoryManager():GetEntity();
    local n = 0;
    for i, r in pairs(scan.results) do
        if (r.id == scan.scan_id and bit.band(ent:GetRenderFlags0(i), 0x200) == 0x200 and r.x ~= nil) then
            n = n + 1;
            if (n <= 8) then
                say(('0x%03X %s  scan %.1f, %.1f   client %.1f, %.1f   (offset %d, %d, lv %d, type %d)'):fmt(
                    i, tostring(r.name), r.x, r.y, ent:GetLocalPositionX(i), ent:GetLocalPositionY(i), r.dx or 0, r.dy or 0, r.lvl or 0, r.typ or 0));
            end
        end
    end
    say(('%d entries in the last scan, %d of them in view. Last 0x0F6 state: %s. Menu: "%s"'):fmt(
        scan.count, n, tostring(scan.last_state), game.menu_name()));
    say('Wide scan request: ' .. scan.request_text());
end

return scan;
