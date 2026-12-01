-- hunt.lua : "Guide me to the nearest target" - the guide line goes to the nearest tracked mob, follows it
-- as it moves, and moves on to the next nearest as soon as it's defeated (even before it leaves the lists).
-- It uses a pin of its own (not saved) that sits on the mob.
require('common');
local config = require('configs.config');
local zd     = require('core.zonedata');
local pins   = require('core.pins');
local scan   = require('core.scan');
local helm   = require('core.helm');

local hunt = {
    idx = nil, name = nil,  -- the mob being guided to
    hp = nil,               -- or the HELM point (a tracked one that's up)
    live = false,           -- in view (else where wide scan last saw it)
    lost_t = nil,           -- when it went out of view
    dead = {},              -- [idx] = os.clock() of its defeat (skipped for a while)
    why = nil,              -- what's going on, for the big map
    was_on = false,
};

hunt.say = function (msg) print('[NeoScan] ' .. msg); end

local function hpin(zid)
    for _, p in ipairs(pins.zone(zid)) do if (p.hunt) then return p; end end
    return nil;
end

local function drop_pin()
    for _, zid in ipairs(pins.zones()) do
        local l = pins.zone(zid);
        for i = #l, 1, -1 do if (l[i].hunt) then table.remove(l, i); end end
    end
    if (pins.guide ~= nil and pins.get(pins.guide.zone, pins.guide.id) == nil) then pins.guide = nil; end
    pins.touch();
end
hunt.drop_pin = drop_pin;

local function ent_mgr()
    local ok, ent = pcall(function () return AshitaCore:GetMemoryManager():GetEntity(); end);
    return ok and ent or nil;
end

-- Is the mob at idx (still that name) down? true / false / nil (can't tell: out of view)
local function is_down(ent, idx, name)
    if (bit.band(ent:GetRenderFlags0(idx), 0x200) ~= 0x200) then return nil; end
    if (zd.clean(ent:GetName(idx)) ~= name) then return true; end           -- (gone; the slot is someone else's)
    local ok, st = pcall(function () return ent:GetStatus(idx); end);
    if (not ok) then st = 0; end
    return ent:GetHPPercent(idx) == 0 or st == 2 or st == 3;
end

-- Tracked HELM points that are up: those seen up now (s == 'active'), or the ones probably still there
local function helm_up(want)
    local out = {};
    for _, p in ipairs(helm.points()) do
        local ty = helm.BY_NAME[p.t];
        if (ty ~= nil and helm.tracked(ty)) then
            local s = helm.state(p);
            if (s == want) then out[#out + 1] = { p = p, ty = ty }; end
        end
    end
    return out;
end
local function helm_hot(p)
    local ty = helm.BY_NAME[p.t];
    local s = helm.state(p);
    return ty ~= nil and helm.tracked(ty) and (s == 'active' or s == 'stale');
end

-- The nearest tracked mob or HELM point: in view first, else one wide scan saw lately (or a point that's
-- probably still up)
local function nearest(px, py)
    local best, bd = nil, math.huge;
    local now = os.clock();
    local function helm_pick(want)
        for _, h in ipairs(helm_up(want)) do
            local d = (h.p.x - px) ^ 2 + (h.p.y - py) ^ 2;
            if (d < bd) then
                best, bd = { hp = h.p, n = h.ty.name, x = h.p.x, y = h.p.y, z = (h.p.z ~= 0) and h.p.z or nil, live = (want == 'active') }, d;
            end
        end
    end
    for i, m in pairs(scan.live) do
        if (hunt.dead[i] == nil or now - hunt.dead[i] > 30) then
            local d = (m.x - px) ^ 2 + (m.y - py) ^ 2;
            if (d < bd) then best, bd = { i = i, n = m.name, x = m.x, y = m.y, live = true }, d; end
        end
    end
    helm_pick('active');
    if (best ~= nil) then return best; end
    local keep = (tonumber(config.get('scan_keep')) or 10) * 60;
    local t = os.time();
    for i, r in pairs(scan.results) do
        if (r.name ~= nil and r.x ~= nil and t - (r.t or 0) <= keep and zd.tracked(i, r.name)
                and (hunt.dead[i] == nil or now - hunt.dead[i] > 30)) then
            local d = (r.x - px) ^ 2 + (r.y - py) ^ 2;
            if (d < bd) then best, bd = { i = i, n = r.name, x = r.x, y = r.y, live = false }, d; end
        end
    end
    helm_pick('stale');
    return best;
end

local last_t = 0;
function hunt.tick()
    local on = config.get('hunt_on') == true;
    if (not on) then
        if (hunt.was_on) then
            hunt.was_on = false;
            hunt.idx, hunt.name, hunt.why, hunt.hp = nil, nil, nil, nil;
            local g = pins.guided(zd.zone);
            if (g ~= nil and g.hunt) then pins.set_guide(nil, nil); end
            drop_pin();
        end
        return;
    end
    local now = os.clock();
    if (now - last_t < 0.2) then return; end
    last_t = now;
    local pe = GetPlayerEntity();
    local ent = ent_mgr();
    if (pe == nil or ent == nil) then return; end
    local px, py = pe.Movement.LocalPosition.X, pe.Movement.LocalPosition.Y;

    -- you picked one of your pins to be guided to: this lets go. (The incursion's own guiding - a new
    -- phase's rallying point, its boss - doesn't: Nearest stays on, and takes the line back as soon as
    -- there's a tracked target to go to; with none in sight, the incursion's guide is left to lead.)
    local g = pins.guide;
    if (hunt.was_on and g ~= nil) then
        local gp = pins.get(g.zone, g.id);
        if (gp ~= nil and not gp.hunt and not gp.inc and not gp.member) then
            config.set('hunt_on', false);
            hunt.say('Stopped guiding to the nearest target (you picked another guide).');
            return;
        end
    end
    hunt.was_on = true;

    -- a HELM point we're on: gathered (or no longer ticked) lets go
    if (hunt.hp ~= nil) then
        if (not helm_hot(hunt.hp)) then
            hunt.hp, hunt.name = nil, nil;
        else
            hunt.live = helm.state(hunt.hp) == 'active';
            -- a mob or point seen up now beats one that's only probably still there
            if (not hunt.live) then
                local m = nearest(px, py);
                if (m ~= nil and m.live) then hunt.hp, hunt.name = nil, nil; end
            end
        end
    end

    -- the one we're on: down, gone, or still there
    if (hunt.idx ~= nil) then
        local down = is_down(ent, hunt.idx, hunt.name);
        if (down == true or not zd.tracked(hunt.idx, hunt.name)) then
            if (down == true) then hunt.dead[hunt.idx] = now; end
            hunt.idx, hunt.name = nil, nil;
        elseif (down == false) then
            hunt.live, hunt.lost_t = true, nil;
            hunt.x, hunt.y, hunt.z = ent:GetLocalPositionX(hunt.idx), ent:GetLocalPositionY(hunt.idx), ent:GetLocalPositionZ(hunt.idx);
        else
            -- out of view: keep heading where it was for a while; once there (or after a while), look again
            hunt.live = false;
            hunt.lost_t = hunt.lost_t or now;
            local close = hunt.x ~= nil and ((hunt.x - px) ^ 2 + (hunt.y - py) ^ 2) < 6 * 6;
            if (now - hunt.lost_t > 45 or close) then hunt.idx, hunt.name = nil, nil; end
            -- one in view beats one out of view
            if (hunt.idx ~= nil and next(scan.live) ~= nil) then hunt.idx, hunt.name = nil, nil; end
        end
    end

    if (hunt.idx == nil and hunt.hp == nil) then
        local m = nearest(px, py);
        if (m == nil) then
            hunt.why = 'No tracked targets in sight. Tick some, or wide scan.';
            local hp = hpin(zd.zone);
            if (hp ~= nil) then drop_pin(); end
            -- nothing to go to: the line goes back to the incursion's guide (the rallying point, or the boss the
            -- server named - which may not have spawned yet, so it isn't a target to go to)
            if (pins.guide == nil) then
                local d = hunt.displaced;
                if (d ~= nil and d.zone == zd.zone and pins.get(d.zone, d.id) ~= nil) then
                    pins.set_guide(d.zone, d.id);
                else
                    pcall(function ()
                        local inc = require('core.incursion');
                        if (inc.on and inc.zone == zd.zone and inc.objective_at ~= nil and config.get('inc_guide_boss') ~= false) then
                            inc.guide_objective(zd.zone);
                        end
                    end);
                end
                hunt.displaced = nil;
            end
            return;
        end
        hunt.idx, hunt.hp, hunt.name, hunt.live, hunt.lost_t = m.i, m.hp, m.n, m.live, nil;
        if (m.hp ~= nil) then
            hunt.x, hunt.y, hunt.z = m.x, m.y, m.z;
        else
            hunt.x, hunt.y, hunt.z = m.x, m.y, m.live and ent:GetLocalPositionZ(m.i) or nil;
        end
    end
    hunt.why = nil;

    -- the pin on it (moved when it has wandered off a little, so the path isn't worked out every frame)
    local p = hpin(zd.zone);
    local c;
    if (hunt.hp ~= nil) then
        local ty = helm.BY_NAME[hunt.hp.t];
        c = ty and ty.color;
    else
        c = require('core.colors').mob(zd.is_nm(hunt.name) and 'nm' or (zd.ph_of(hunt.idx, hunt.name) and 'ph' or 'track'), hunt.name);
    end
    local key = hunt.hp or hunt.idx;
    if (p == nil) then
        p = pins.add(zd.zone, hunt.x, hunt.y, hunt.z, hunt.name);
        p.hunt, p.icon = true, 'cross';
        p.moved = 0;
    end
    local far = (p.x - hunt.x) ^ 2 + (p.y - hunt.y) ^ 2;
    if (p.mob ~= key or (far > 3 * 3 and now - (p.moved or 0) > 1.0)) then
        p.x, p.y = math.floor(hunt.x * 10 + 0.5) / 10, math.floor(hunt.y * 10 + 0.5) / 10;
        p.z = hunt.z and (math.floor(hunt.z * 10 + 0.5) / 10) or nil;
        p.floor = nil;
        p.moved, p.mob = now, key;
        p.name = ('Target: %s'):fmt(hunt.name);
        if (type(c) == 'table') then p.c = { c[1], c[2], c[3] }; end
        pins.touch();
    end
    if (pins.guide == nil or pins.guide.zone ~= zd.zone or pins.guide.id ~= p.id) then
        -- (taking the line from the incursion's guide: remembered, to hand it back when there's nothing to go to)
        local g = pins.guide and pins.get(pins.guide.zone, pins.guide.id);
        if (g ~= nil and g.inc) then hunt.displaced = { zone = pins.guide.zone, id = pins.guide.id }; end
        pins.set_guide(zd.zone, p.id);
    end
end

-- Zoning: start over in the new zone
function hunt.on_zone()
    hunt.idx, hunt.name, hunt.dead, hunt.hp = nil, nil, {}, nil;
    drop_pin();
end

return hunt;
