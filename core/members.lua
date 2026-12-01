-- members.lua : party and alliance members in the list - their own colours, and tracking them (the compass and a
-- marker over them on screen, like a tracked mob). Kept by name, for every zone.
require('common');
local config = require('configs.config');
local colors = require('core.colors');
local game   = require('core.game');

local members = {};

local function tbl(key)
    local t = config.get(key);
    return (type(t) == 'table') and t or {};
end
local function put(key, name, v)
    local t = {};
    for k, x in pairs(tbl(key)) do t[k] = x; end
    t[name] = v;
    config.set(key, t);
end

-- Your colour for them, or nil
function members.own_color(name)
    local c = tbl('member_colors')[name];
    if (type(c) == 'table' and c[1] ~= nil) then return { c[1], c[2], c[3], 1 }; end
    return nil;
end
-- Their colour on the maps, compass and markers: yours, else party blue / alliance violet
function members.color(m)
    return members.own_color(m.name) or (m.ally and colors.ALLY or colors.PARTY);
end
function members.set_color(name, c)
    put('member_colors', name, c and { c[1], c[2], c[3] } or nil);
end

function members.tracked(name) return tbl('member_track')[name] == true; end
function members.set_track(name, on) put('member_track', name, on and true or nil); end

-- Tracked members in this zone, as the overlay draws tracked mobs: { i, n, x, y, live, k, c, member }
function members.tracked_list()
    local out = {};
    if (next(tbl('member_track')) == nil) then return out; end
    for _, m in ipairs(game.party()) do
        if (members.tracked(m.name)) then
            out[#out + 1] = { i = m.idx or 0, n = m.name, x = m.x, y = m.y, live = not m.far, k = 'track',
                c = members.color(m), member = m };
        end
    end
    return out;
end

return members;
