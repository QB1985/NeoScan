-- game.lua : what the client is doing - the open menu (is the map up?), where you are, your target
--
-- The menu-name pointer is the one XIUI and HXUI use (thanks to Velyn for the signature).
local game = {};

local pGameMenu = ashita.memory.find('FFXiMain.dll', 0, '8B480C85C974??8B510885D274??3B05', 16, 0);

-- The open menu's internal name, e.g. "menu    map0    " - '' when nothing is open
function game.menu_name()
    if (pGameMenu == nil or pGameMenu == 0) then return ''; end
    local name = '';
    pcall(function ()
        local sub = ashita.memory.read_uint32(pGameMenu);
        if (sub == 0) then return; end
        local val = ashita.memory.read_uint32(sub);
        if (val == 0) then return; end
        local head = ashita.memory.read_uint32(val + 4);
        if (head == 0) then return; end
        name = (ashita.memory.read_string(head + 0x46, 16) or ''):gsub('%z', '');
    end);
    return name;
end

-- The map (any of its menus), or the game's own wide scan list
function game.map_open()
    local n = game.menu_name():lower();
    if (n == '') then return false; end
    return n:find('map', 1, true) ~= nil or n:find('scan', 1, true) ~= nil;
end

function game.zone()
    local ok, z = pcall(function () return AshitaCore:GetMemoryManager():GetParty():GetMemberZone(0); end);
    return (ok and z) or 0;
end

function game.zone_name(zid)
    local n = nil;
    pcall(function () n = AshitaCore:GetResourceManager():GetString('zones.names', zid); end);
    return (n ~= nil and n ~= '') and n or ('Zone ' .. tostring(zid));
end

function game.logged_in()
    local ok, r = pcall(function ()
        local mm = AshitaCore:GetMemoryManager();
        return mm:GetPlayer():GetLoginStatus() == 2 and mm:GetParty():GetMemberIsActive(0) > 0;
    end);
    return ok and r;
end

-- x (east), y (north) of the player, or nil
function game.pos()
    local p = GetPlayerEntity();
    if (p == nil) then return nil; end
    return p.Movement.LocalPosition.X, p.Movement.LocalPosition.Y;
end

-- Your height (the game's: smaller is higher)
function game.height()
    local p = GetPlayerEntity();
    if (p == nil) then return nil; end
    return p.Movement.LocalPosition.Z;
end

-- Something at height z, against you: 0 on your level, 1 above, -1 below, nil (unknown, or the filter's off)
-- (only where the zone has floors: more than one map. A one-map zone's hills aren't floors - a habitat or mob
-- up a slope isn't on another level)
local floors_of = {};
local function has_floors()
    local zone = game.zone();
    if (zone == nil) then return false; end
    local v = floors_of[zone];
    if (v == nil) then
        local ok, n = pcall(function () return #require('core.mapdata').entries(zone); end);
        v = ok and n > 1;
        if (ok and n > 0) then floors_of[zone] = v; end     -- (the map table not read yet: asked again later)
    end
    return v;
end

function game.level(z)
    if (z == nil) then return nil; end
    local config = require('configs.config');
    if (config.get('level_mode') == 'off') then return nil; end
    if (not has_floors()) then return 0; end
    local h = game.height();
    if (h == nil) then return nil; end
    local R = tonumber(config.get('level_range')) or 8;
    local dz = z - h;
    if (math.abs(dz) <= R) then return 0; end
    return (dz < 0) and 1 or -1;        -- (smaller is higher)
end

-- The index of what you have targeted (the sub target while picking one), or 0
function game.target_index()
    local ok, idx = pcall(function ()
        local t = AshitaCore:GetMemoryManager():GetTarget();
        return t:GetTargetIndex(t:GetIsSubTargetActive());
    end);
    return (ok and idx) or 0;
end

function game.entity_name(idx)
    local ok, n = pcall(function () return AshitaCore:GetMemoryManager():GetEntity():GetName(idx); end);
    if (not ok or n == nil) then return nil; end
    n = n:gsub('%z.*$', ''):gsub('^[^%w]+(%w)', '%1');      -- (without an event's symbol before the name)
    return n ~= '' and n or nil;
end

-- Where party members out of range are: the game's own map asks the server (0x0D2) and it answers with
-- one 0x0A0 per member in the zone - { id, zone, x, height, north }. NeoScan asks the same way.
game.member_pos = {};       -- [server id] = { x, y, zone, t }

-- (The request carries your zone number: the server ignores it otherwise. NeoScan used to try to learn it
-- from the game, which picked up the wrong packet; that's no longer used, and partymap.lua can go.)
local our_ask_t = -100;

function game.on_packet_out(e) end      -- (no longer needed: kept so the hookup in neoscan.lua stays harmless)

function game.on_party_map(e)
    local d = e.data_modified or e.data;
    local id = struct.unpack('L', d, 0x04 + 0x01);
    local zone = struct.unpack('H', d, 0x08 + 0x01);
    local x = struct.unpack('f', d, 0x0C + 0x01);
    local n = struct.unpack('f', d, 0x14 + 0x01);
    if (id ~= nil and x ~= nil and n ~= nil) then
        game.member_pos[id] = { x = x, y = n, zone = zone, t = os.clock() };
    end
end

local ask_t = -100;
-- Ask now and then (every `every` seconds), only when someone in the party here is out of range
function game.party_tick(every)
    if (os.clock() - ask_t < every) then return; end
    local mm = AshitaCore:GetMemoryManager();
    local party, ent = mm:GetParty(), mm:GetEntity();
    local zone = party:GetMemberZone(0);
    local need = false;
    for i = 1, 17 do
        if (party:GetMemberIsActive(i) ~= 0 and party:GetMemberZone(i) == zone) then
            local idx = party:GetMemberTargetIndex(i);
            if (idx == nil or idx <= 0 or bit.band(ent:GetRenderFlags0(idx), 0x200) ~= 0x200) then need = true; break; end
        end
    end
    if (not need) then return; end
    ask_t = os.clock();
    our_ask_t = os.clock();
    -- 0x0D2 (map group): { header, ZoneNo (uint32) } - the server answers only when the zone is yours
    local z = zone or 0;
    AshitaCore:GetPacketManager():AddOutgoingPacket(0xD2, { 0xD2, 0x04, 0x00, 0x00,
        bit.band(z, 0xFF), bit.band(bit.rshift(z, 8), 0xFF), bit.band(bit.rshift(z, 16), 0xFF), bit.band(bit.rshift(z, 24), 0xFF) });
end

-- Party (1-5) and alliance (6-17) members in this zone, at any distance: { { name, x, y, ally, hpp, idx, far, stale }, ... }
--   far   - out of drawing range (the place the server last gave);  stale - that place is getting old
local member_seen = {};     -- [name] = { x, y, t } (when their place last changed)
function game.party()
    local out = {};
    pcall(function ()
        local mm = AshitaCore:GetMemoryManager();
        local party, ent = mm:GetParty(), mm:GetEntity();
        local zone = party:GetMemberZone(0);
        local now = os.clock();
        for i = 1, 17 do
            if (party:GetMemberIsActive(i) ~= 0 and party:GetMemberZone(i) == zone) then
                local idx = party:GetMemberTargetIndex(i);
                local name = party:GetMemberName(i);
                local sid = party:GetMemberServerId(i);
                local mp = game.member_pos[sid];
                local seen = idx ~= nil and idx > 0 and idx < 2304 and bit.band(ent:GetRenderFlags0(idx), 0x200) == 0x200;
                if (not seen and mp ~= nil and mp.zone == zone and now - mp.t < 45) then
                    -- out of range: where the server last said
                    out[#out + 1] = { name = name, x = mp.x, y = mp.y, ally = i >= 6, hpp = party:GetMemberHPPercent(i), idx = idx,
                        far = true, stale = (now - mp.t) > 15 };
                elseif (idx ~= nil and idx > 0 and idx < 2304) then
                    local x, y = ent:GetLocalPositionX(idx), ent:GetLocalPositionY(idx);
                    local en = (ent:GetName(idx) or ''):gsub('%z.*$', '');
                    -- (the slot has to be theirs, with a place)
                    if ((x ~= 0 or y ~= 0) and (en == nil or en == '' or en == name)) then
                        local far = bit.band(ent:GetRenderFlags0(idx), 0x200) ~= 0x200;
                        local ms = member_seen[name];
                        if (ms == nil or math.abs(ms.x - x) > 0.05 or math.abs(ms.y - y) > 0.05) then
                            ms = { x = x, y = y, t = now };
                            member_seen[name] = ms;
                        end
                        out[#out + 1] = { name = name, x = x, y = y, ally = i >= 6, hpp = party:GetMemberHPPercent(i), idx = idx,
                            far = far, stale = far and (now - ms.t) > 60 };
                    end
                end
            end
        end
    end);
    return out;
end

function game.player_name()
    local ok, n = pcall(function () return AshitaCore:GetMemoryManager():GetParty():GetMemberName(0); end);
    return ok and n or nil;
end

function game.compass(dx, dy)
    local a = math.deg(math.atan2(dy, dx));                          -- 0 = east, 90 = north
    local dirs = { 'E', 'NE', 'N', 'NW', 'W', 'SW', 'S', 'SE' };
    return dirs[math.floor(((a + 22.5) % 360) / 45) + 1];
end

function game.ago(sec)
    sec = math.max(0, math.floor(sec or 0));
    if (sec < 60) then return sec .. 's'; end
    if (sec < 3600) then return math.floor(sec / 60) .. 'm'; end
    return string.format('%dh%02dm', math.floor(sec / 3600), math.floor((sec % 3600) / 60));
end

----------------------------------------------------------------------------------------------------
-- Vana'diel's day, time and weather (the time from the clock as YunaUI works it out; the weather
-- from the zone-in packet 0x00A and the weather-change packet 0x057)
----------------------------------------------------------------------------------------------------
game.VDAYS = {
    { 'Firesday', { 1.0, 0.36, 0.28 } }, { 'Earthsday', { 0.86, 0.68, 0.30 } }, { 'Watersday', { 0.32, 0.62, 1.0 } },
    { 'Windsday', { 0.40, 0.92, 0.50 } }, { 'Iceday', { 0.62, 0.92, 1.0 } }, { 'Lightningday', { 0.78, 0.48, 1.0 } },
    { 'Lightsday', { 1.0, 0.97, 0.88 } }, { 'Darksday', { 0.50, 0.40, 0.72 } },
};
local WX = {
    [0] = { 'Clear' }, [1] = { 'Sunshine' }, [2] = { 'Clouds' }, [3] = { 'Fog' },
    [4] = { 'Hot spell', 1 }, [5] = { 'Heat wave', 1 }, [6] = { 'Rain', 3 }, [7] = { 'Squall', 3 },
    [8] = { 'Dust storm', 2 }, [9] = { 'Sandstorm', 2 }, [10] = { 'Wind', 4 }, [11] = { 'Gales', 4 },
    [12] = { 'Snow', 5 }, [13] = { 'Blizzard', 5 }, [14] = { 'Thunder', 6 }, [15] = { 'Thunderstorm', 6 },
    [16] = { 'Auroras', 7 }, [17] = { 'Stellar glare', 7 }, [18] = { 'Gloom', 8 }, [19] = { 'Darkness', 8 },
};
game.weather = nil;      -- the weather's number, once a packet has told us

function game.on_weather_packet(e)
    local off = (e.id == 0x057) and 0x08 or ((e.id == 0x00A) and 0x68 or nil);
    if (off == nil or e.data == nil or #e.data < off + 2) then return; end
    local w = e.data:byte(off + 1) + e.data:byte(off + 2) * 256;
    if (w >= 0 and w <= 19) then game.weather = w; end
end

-- { day = name, day_c = colour, h = hour, m = minute, wx = weather name or nil, wx_c = its colour or nil }
function game.vana()
    local vt = (os.time() - 1009810800) * 25;
    local d = game.VDAYS[math.floor(vt / 86400) % 8 + 1];
    local out = { day = d[1], day_c = d[2], h = math.floor(vt / 3600) % 24, m = math.floor(vt / 60) % 60 };
    local w = game.weather and WX[game.weather];
    if (w ~= nil) then
        out.wx = w[1];
        out.wx_c = w[2] and game.VDAYS[w[2]][2] or { 0.80, 0.80, 0.86 };
    end
    return out;
end

return game;
