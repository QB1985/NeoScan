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
    if (not zd.same_mob(idx, ent:GetName(idx), name)) then return true; end     -- (gone; the slot is someone else's)
    local ok, st = pcall(function () return ent:GetStatus(idx); end);
    if (not ok) then st = 0; end
    return ent:GetHPPercent(idx) == 0 or st == 2 or st == 3;
end

-- Tracked HELM points that are up: those seen up now (s == 'active'), or the ones probably still there
local function helm_up(want)
    local out = {};
    for _, p in ipairs(helm.points()) do
        local ty = helm.BY_NAME[p.t];
        if (ty ~= nil and helm.ticked(ty)) then
            local s = helm.state(p);
            if (s == want) then out[#out + 1] = { p = p, ty = ty }; end
        end
    end
    return out;
end
local function helm_hot(p)
    local ty = helm.BY_NAME[p.t];
    local s = helm.state(p);
    return ty ~= nil and helm.ticked(ty) and (s == 'active' or s == 'stale');
end

-- An incursion's bonus target, while it's on (until it's done or runs out): the name, lower case, and whether
-- the server gave it a place to go to
local function bonus()
    local ok, inc = pcall(require, 'core.incursion');
    if (not ok or not inc.bonus_first()) then return nil, false; end
    return inc.bonus.who:lower(), inc.bonus.grid ~= nil;
end

-- The nearest of the bonus target's name: in view first, else where wide scan saw one lately
local function nearest_bonus(px, py, who)
    local best, bd = nil, math.huge;
    local now = os.clock();
    for i, m in pairs(scan.live) do
        if (m.name:lower() == who and (hunt.dead[i] == nil or now - hunt.dead[i] > scan.DEAD_HOLD)) then
            local d = (m.x - px) ^ 2 + (m.y - py) ^ 2;
            if (d < bd) then best, bd = { i = i, n = m.name, x = m.x, y = m.y, live = true }, d; end
        end
    end
    if (best ~= nil) then return best; end
    local keep = (tonumber(config.get('scan_keep')) or 10) * 60;
    local t = os.time();
    for i, r in pairs(scan.results) do
        if (r.name ~= nil and r.x ~= nil and r.name:lower() == who and t - (r.t or 0) <= keep
                and (hunt.dead[i] == nil or now - hunt.dead[i] > scan.DEAD_HOLD)) then
            local d = (r.x - px) ^ 2 + (r.y - py) ^ 2;
            if (d < bd) then best, bd = { i = i, n = r.name, x = r.x, y = r.y, live = false }, d; end
        end
    end
    return best;
end

-- The nearest tracked mob or HELM point: in view first, else one wide scan saw lately (or a point that's
-- probably still up). An incursion's bonus target comes first while it's on: hold = true when there's none
-- in sight but the server said where it is (so its guide leads, not another target)
-- Someone outside your party / alliance has it claimed (it's theirs to fight)
local function ours()
    local ids = {};
    pcall(function ()
        local party = AshitaCore:GetMemoryManager():GetParty();
        for i = 0, 17 do
            local sid = party:GetMemberServerId(i);
            if (sid ~= nil and sid ~= 0) then ids[sid] = true; end
        end
    end);
    return ids;
end
local function claimed_by_other(i, ids)
    local c = 0;
    pcall(function () c = AshitaCore:GetMemoryManager():GetEntity():GetClaimStatus(i) or 0; end);
    c = bit.band(c, 0xFFFFFFFF);
    return c ~= 0 and not ids[c];
end

-- Fighting it now: it's your target, or you / your party have it claimed
local function engaged(i)
    if (i == nil) then return false; end
    local t = 0;
    pcall(function () t = AshitaCore:GetMemoryManager():GetTarget():GetTargetIndex(0) or 0; end);
    if (t == i) then return true; end
    local c = 0;
    pcall(function () c = AshitaCore:GetMemoryManager():GetEntity():GetClaimStatus(i) or 0; end);
    return c ~= 0 and ours()[bit.band(c, 0xFFFFFFFF)] == true;
end

local function nearest(px, py)
    local bw, placed = bonus();
    if (bw ~= nil) then
        local b = nearest_bonus(px, py, bw);
        if (b ~= nil) then return b; end
        if (placed) then return nil, true; end
    end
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
    local mine = ours();
    for i, m in pairs(scan.live) do
        -- (not one someone else is fighting)
        if ((hunt.dead[i] == nil or now - hunt.dead[i] > scan.DEAD_HOLD) and not claimed_by_other(i, mine)) then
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
                and (hunt.dead[i] == nil or now - hunt.dead[i] > scan.DEAD_HOLD)) then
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

    -- an incursion's bonus target is on: anything else we're on gives way to it
    local bw = bonus();
    if (bw ~= nil and hunt.name ~= nil and hunt.name:lower() ~= bw) then
        local m, hold = nearest(px, py);
        if ((m ~= nil and m.n:lower() == bw) or hold) then hunt.idx, hunt.hp, hunt.name = nil, nil, nil; end
    end

    -- about once a second: one clearly closer than the one we're on (10 yalms nearer and under two thirds as far)
    -- takes over - unless you're fighting the one we're on (your target, or claimed by you / your party)
    if ((hunt.idx ~= nil or hunt.hp ~= nil) and hunt.x ~= nil and now - (hunt.recheck_t or 0) >= 1.0) then
        hunt.recheck_t = now;
        if (not engaged(hunt.idx)) then
            local cx, cy = hunt.x, hunt.y;
            if (hunt.idx ~= nil and hunt.live) then
                pcall(function () cx, cy = ent:GetLocalPositionX(hunt.idx), ent:GetLocalPositionY(hunt.idx); end);
            end
            local dc = math.sqrt((cx - px) ^ 2 + (cy - py) ^ 2);
            local m = nearest(px, py);
            if (m ~= nil and not (m.i ~= nil and m.i == hunt.idx) and not (m.hp ~= nil and m.hp == hunt.hp)) then
                local dm = math.sqrt((m.x - px) ^ 2 + (m.y - py) ^ 2);
                if (dm < dc - 10 and dm < dc * 0.67) then hunt.idx, hunt.hp, hunt.name = nil, nil, nil; end
            end
        end
    end
    -- the one we're on, now claimed by someone else (not yours to fight): moves on
    if (hunt.idx ~= nil and hunt.live and not engaged(hunt.idx) and claimed_by_other(hunt.idx, ours())) then
        hunt.idx, hunt.name = nil, nil;
    end

    -- the one we're on: down, gone, or still there
    if (hunt.idx ~= nil) then
        local down = is_down(ent, hunt.idx, hunt.name);
        if (down == true or not zd.tracked(hunt.idx, hunt.name)) then
            if (down == true) then hunt.dead[hunt.idx] = now; pcall(scan.mark_dead, hunt.idx); end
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
        local m, hold = nearest(px, py);
        if (m == nil and hold) then
            -- the bonus target isn't in sight yet: its own guide leads (the place the server named)
            hunt.why = 'Heading for the incursion\'s bonus target.';
            if (hpin(zd.zone) ~= nil) then drop_pin(); end
            local g = pins.guided(zd.zone);
            if (g == nil or not (g.inc and g.bonus)) then
                pcall(function () require('core.incursion').guide_bonus(zd.zone); end);
            end
            hunt.displaced = nil;
            return;
        end
        if (m == nil) then
            hunt.why = 'No tracked targets in sight. Tick some, or wide scan.';
            local hp = hpin(zd.zone);
            if (hp ~= nil) then drop_pin(); end
            -- nothing to go to: the line goes back to the incursion's guide (the rallying point, or the boss the
            -- server named - which may not have spawned yet, so it isn't a target to go to)
            if (pins.guide == nil) then
                local d = hunt.displaced;
                local dp = d and pins.get(d.zone, d.id);
                -- (not back to a bonus target that's over)
                if (dp ~= nil and dp.bonus and bonus() == nil) then dp = nil; end
                if (d ~= nil and d.zone == zd.zone and dp ~= nil) then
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
