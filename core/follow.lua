-- follow.lua : guide to a party (or alliance) member - the guide line goes to them and follows them, at any
-- distance in the zone (where the server says they are). A pin of its own rides on them (not saved).
-- It stops when you pick one of your pins to be guided to, switch Nearest on, or they leave the zone.
require('common');
local config = require('configs.config');
local zd     = require('core.zonedata');
local pins   = require('core.pins');
local game   = require('core.game');

local follow = {
    name = nil,     -- who
    lost_t = nil,   -- since when they're not to be found in the zone
};
follow.say = function (msg) print('[NeoScan] ' .. msg); end

local function mpin(zid)
    for _, p in ipairs(pins.zone(zid)) do if (p.member) then return p; end end
    return nil;
end

local function drop_pin()
    for _, zid in ipairs(pins.zones()) do
        local l = pins.zone(zid);
        for i = #l, 1, -1 do if (l[i].member) then table.remove(l, i); end end
    end
    if (pins.guide ~= nil and pins.get(pins.guide.zone, pins.guide.id) == nil) then pins.guide = nil; end
    pins.touch();
end

-- Guide to `name` (nil: stop)
function follow.set(name, quiet)
    if (name == nil) then
        if (follow.name ~= nil and not quiet) then follow.say(('Stopped guiding to %s.'):fmt(follow.name)); end
        follow.name, follow.lost_t = nil, nil;
        local g = pins.guided(zd.zone);
        if (g ~= nil and g.member) then pins.set_guide(nil, nil); end
        drop_pin();
        return;
    end
    -- (one guide at a time: Nearest goes off)
    if (config.get('hunt_on')) then config.set('hunt_on', false); end
    follow.name, follow.lost_t = name, nil;
    drop_pin();
    if (not quiet) then follow.say(('Guiding you to %s.'):fmt(name)); end
end

-- The party member named, as game.party() gives them (nil when not in the zone)
local function find(name)
    for _, m in ipairs(game.party()) do if (m.name == name) then return m; end end
    return nil;
end

local last_t = 0;
function follow.tick()
    if (follow.name == nil) then return; end
    local now = os.clock();
    if (now - last_t < 0.25) then return; end
    last_t = now;

    -- Nearest switched on, or you picked one of your pins: this lets go
    if (config.get('hunt_on')) then follow.set(nil, true); return; end
    local g = pins.guide;
    if (g ~= nil) then
        local gp = pins.get(g.zone, g.id);
        if (gp ~= nil and not gp.member and not gp.hunt and not gp.inc) then follow.set(nil); return; end
    end

    local m = find(follow.name);
    if (m == nil) then
        -- not here (zoned, or not heard from yet): wait a little before giving up
        follow.lost_t = follow.lost_t or now;
        if (mpin(zd.zone) ~= nil) then drop_pin(); end
        if (now - follow.lost_t > 30) then
            follow.say(('%s isn\'t in this zone: stopped guiding to them.'):fmt(follow.name));
            follow.set(nil, true);
        end
        return;
    end
    follow.lost_t = nil;

    local p = mpin(zd.zone);
    if (p == nil) then
        p = pins.add(zd.zone, m.x, m.y, nil, m.name);
        p.member, p.icon, p.moved = true, 'diamond', 0;
    end
    local col = m.ally and { 0.80, 0.70, 1.0 } or { 0.45, 0.75, 1.0 };
    local far = (p.x - m.x) ^ 2 + (p.y - m.y) ^ 2;
    if (far > 3 * 3 and now - (p.moved or 0) > 1.0) or p.name ~= ('Party: ' .. m.name) then
        p.x, p.y = math.floor(m.x * 10 + 0.5) / 10, math.floor(m.y * 10 + 0.5) / 10;
        -- their height, when they're in view (else the line keeps to yours)
        p.z = nil;
        if (m.idx ~= nil and not m.far) then
            pcall(function () p.z = math.floor(AshitaCore:GetMemoryManager():GetEntity():GetLocalPositionZ(m.idx) * 10 + 0.5) / 10; end);
        end
        p.floor = nil;
        p.moved = now;
        p.name, p.c = 'Party: ' .. m.name, col;
        pins.touch();
    end
    if (pins.guide == nil or pins.guide.zone ~= zd.zone or pins.guide.id ~= p.id) then pins.set_guide(zd.zone, p.id); end
end

-- Zoning: their pin goes; it comes back in the new zone if they're there
function follow.on_zone()
    drop_pin();
    follow.lost_t = nil;
end

return follow;
