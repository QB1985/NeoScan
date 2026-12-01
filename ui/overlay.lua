-- overlay.lua : things drawn over the game itself
--   * a marker over each tracked mob in view (over its nameplate), in its kind's colour
--   * a horizontal compass along the top of the screen with a dot for each tracked mob, bigger the
--     closer it is
--
-- World-to-screen uses the game's own view and projection matrices and the actor positions and bone
-- offsets the way targetlines does (ffi / d3d8). Which way is "up" and "north" in the game's 3D space
-- is worked out from your own character every couple of seconds, so nothing is assumed about the
-- game's axes. The compass faces where the camera looks (the view matrix); without that, where you face.
local imgui  = require('imgui');
local ffi    = require('ffi');
local d3d    = require('d3d8');
local config = require('configs.config');
local theme  = require('ui.theme');
local colors = require('core.colors');
local game   = require('core.game');
local marks  = require('ui.marks');
local members = require('core.members');
local minimap = require('ui.minimap');
local pins   = require('core.pins');
local zd     = require('core.zonedata');

local overlay = {};
local U, RGBA = marks.U, marks.RGBA;

----------------------------------------------------------------------------------------------------
-- The camera: view x projection, read once a frame into plain numbers
----------------------------------------------------------------------------------------------------
local M = nil;                -- { 16 numbers of view*proj }, plus the view's third column (forward)
local VW, VH = 1920, 1080;
local cal = { ok = false, t = -10, up = 2, up_sign = -1, ns = 3, ns_sign = 1, ew_sign = 1, h_sign = 1, actor = 0 };   -- (FFXI: y is height, smaller is higher)

local function read_matrices()
    M = nil;
    pcall(function ()
        local dev = d3d.get_device();
        local _, vp = dev:GetViewport();
        VW, VH = vp.Width, vp.Height;
        local _, v = dev:GetTransform(ffi.C.D3DTS_VIEW);
        local _, p = dev:GetTransform(ffi.C.D3DTS_PROJECTION);
        local a = { v._11, v._12, v._13, v._14, v._21, v._22, v._23, v._24, v._31, v._32, v._33, v._34, v._41, v._42, v._43, v._44 };
        local b = { p._11, p._12, p._13, p._14, p._21, p._22, p._23, p._24, p._31, p._32, p._33, p._34, p._41, p._42, p._43, p._44 };
        local m = {};
        for r = 0, 3 do
            for c = 1, 4 do
                m[r * 4 + c] = a[r * 4 + 1] * b[c] + a[r * 4 + 2] * b[4 + c] + a[r * 4 + 3] * b[8 + c] + a[r * 4 + 4] * b[12 + c];
            end
        end
        m.fwd = { v._13, v._23, v._33 };
        M = m;
    end);
end

-- A point in the game's 3D space -> screen x, y (nil when behind the camera)
local function proj(x, y, z)
    if (M == nil) then return nil; end
    local w = x * M[4] + y * M[8] + z * M[12] + M[16];
    if (w <= 0.05) then return nil; end
    local cx = (x * M[1] + y * M[5] + z * M[9] + M[13]) / w;
    local cy = (x * M[2] + y * M[6] + z * M[10] + M[14]) / w;
    return (cx + 1) * 0.5 * VW, (1 - cy) * 0.5 * VH;
end

-- An actor's position in the game's 3D (Direct3D) space, and a body point (bone 2, as targetlines uses).
-- Direct3D's order is x = +0x678, y = +0x67C (height), z = +0x680: targetlines reads them the same way
-- and hands them to the matrices as (x, +0x67C, +0x680).
local function actor_pos(actor)
    return { ashita.memory.read_float(actor + 0x678), ashita.memory.read_float(actor + 0x67C), ashita.memory.read_float(actor + 0x680) };
end
local function actor_bone(actor, bone)
    local p = actor_pos(actor);
    local ok, r = pcall(function ()
        local sk = ashita.memory.read_uint32(ashita.memory.read_uint32(ashita.memory.read_uint32(actor + 0x6B8) + 0x0C));
        if (sk == 0) then return nil; end
        local n = ashita.memory.read_uint16(sk + 0x32);
        local gen = sk + 0x30 + 0x04 + 0x1E * n + 4;
        return { p[1] + ashita.memory.read_float(gen + bone * 0x1A + 0x0E),
                 p[2] + ashita.memory.read_float(gen + bone * 0x1A + 0x0E + 0x4),
                 p[3] + ashita.memory.read_float(gen + bone * 0x1A + 0x0E + 0x8) };
    end);
    if (ok and r ~= nil and r[1] == r[1]) then return r; end
    return p;
end

-- Which 3D axis is up (and which way), and which is north, from your own character
local function calibrate()
    local now = os.clock();
    if (now - cal.t < 2) then return; end
    cal.t = now;
    pcall(function ()
        local mm = AshitaCore:GetMemoryManager();
        local idx = mm:GetParty():GetMemberTargetIndex(0);
        local ent = mm:GetEntity();
        local actor = ent:GetActorPointer(idx);
        if (actor == 0 or M == nil) then return; end
        local p = actor_pos(actor);
        local sx, sy = proj(p[1], p[2], p[3]);
        if (sx == nil) then return; end
        local best, bu, bs = 0, nil, nil;
        for _, ax in ipairs({ 2, 3 }) do
            for _, sg in ipairs({ 1, -1 }) do
                local q = { p[1], p[2], p[3] };
                q[ax] = q[ax] + sg;
                local _, qy = proj(q[1], q[2], q[3]);
                if (qy ~= nil and qy - sy < best) then best, bu, bs = qy - sy, ax, sg; end
            end
        end
        if (bu == nil) then return; end
        cal.up, cal.up_sign = bu, bs;
        cal.ns = (bu == 2) and 3 or 2;
        -- which way the 3D axes run against the game's east / north (your own position, both ways)
        local north = ent:GetLocalPositionY(idx);
        local v = p[cal.ns];
        cal.ns_sign = (math.abs(v - north) <= math.abs(v + north)) and 1 or -1;
        local east = ent:GetLocalPositionX(idx);
        cal.ew_sign = (math.abs(p[1] - east) <= math.abs(p[1] + east)) and 1 or -1;
        local hz = ent:GetLocalPositionZ(idx);
        cal.h_sign = (math.abs(p[cal.up] - hz) <= math.abs(p[cal.up] + hz)) and 1 or -1;
        cal.actor = actor;
        cal.ok = true;
    end);
end

-- Which way the camera faces, as an angle (0 = east, pi/2 = north); falls back to where you face.
-- Measured, not assumed: of the directions round you on the ground, the one that lands in the middle
-- of the screen (in front of the camera) is where the camera looks. That direction is then turned
-- into east / north with the axis signs worked out from your own position.
-- The camera itself: where it is and the point it looks at (the pointer XICamera and fancycompass read:
-- a signature in FFXiMain.dll, +0x10 -> the camera; +0x44 / +0x4C its x and north-south, +0x50 / +0x58
-- the look-at point's). The look-at point sits on your character, which says which way the axes run.
local CAM = { addr = nil };
local function cam_facing()
    if (CAM.addr == nil) then
        CAM.addr = 0;
        pcall(function ()
            local sig = ashita.memory.find('FFXiMain.dll', 0, '83C40485C974118B116A01FF5218C705', 0, 0);
            if (sig ~= 0) then CAM.addr = ashita.memory.read_uint32(sig + 0x10); end
        end);
    end
    if (CAM.addr == 0) then return nil; end
    local ok, a = pcall(function ()
        local b = ashita.memory.read_uint32(CAM.addr);
        if (b == 0) then return nil; end
        local cx, cn = ashita.memory.read_float(b + 0x44), ashita.memory.read_float(b + 0x4C);
        local fx, fn = ashita.memory.read_float(b + 0x50), ashita.memory.read_float(b + 0x58);
        if (cx ~= cx or fx ~= fx or math.abs(cx) > 20000 or math.abs(fx) > 20000) then return nil; end
        local pe = GetPlayerEntity();
        if (pe == nil) then return nil; end
        local X, Y = pe.Movement.LocalPosition.X, pe.Movement.LocalPosition.Y;
        local sx = (math.abs(fx - X) <= math.abs(fx + X)) and 1 or -1;
        local sy = (math.abs(fn - Y) <= math.abs(fn + Y)) and 1 or -1;
        if ((fx * sx - X) ^ 2 + (fn * sy - Y) ^ 2 > 400) then return nil; end   -- (not looking at you: not this camera)
        local east, north = (fx - cx) * sx, (fn - cn) * sy;
        if (math.abs(east) + math.abs(north) < 1e-3) then return nil; end
        CAM.sx, CAM.sy = sx, sy;
        return math.atan2(north, east);
    end);
    return ok and a or nil;
end

local face_cache = { t = -1, a = 0, last = nil, src = 'none' };
function overlay.facing()
    local now = os.clock();
    if (now == face_cache.t) then return face_cache.a; end
    local a = cam_facing();
    if (a ~= nil) then
        face_cache.src = 'camera';
        if (config.get('compass_mirror')) then a = math.pi - a; end
        face_cache.t, face_cache.a, face_cache.last = now, a, a;
        return a;
    end
    if (now == face_cache.t) then return face_cache.a; end
    local a = nil;
    if (cal.ok and M ~= nil and cal.actor ~= 0) then
        local ok, res = pcall(function ()
            local P = actor_pos(cal.actor);
            local mid = VW / 2;
            local function err(th)
                local q = { P[1], P[2], P[3] };
                q[1] = q[1] + 20 * math.cos(th);
                q[cal.ns] = q[cal.ns] + 20 * math.sin(th);
                local sx = proj(q[1], q[2], q[3]);
                if (sx == nil) then return math.huge; end
                return math.abs(sx - mid);
            end
            local best, be = nil, math.huge;
            for k = 0, 47 do
                local th = k * math.pi * 2 / 48;
                local e = err(th);
                if (e < be) then best, be = th, e; end
            end
            if (best == nil or be == math.huge) then return nil; end
            local step = math.pi * 2 / 48;
            for _ = 1, 3 do                                            -- (narrow it down)
                local l, r = err(best - step / 2), err(best + step / 2);
                if (l < be and l <= r) then best, be = best - step / 2, l; elseif (r < be) then best, be = best + step / 2, r; end
                step = step / 2;
            end
            return math.atan2(math.sin(best) * cal.ns_sign, math.cos(best) * cal.ew_sign);
        end);
        if (ok) then a = res; end
    end
    if (a ~= nil) then face_cache.src = 'view';
    else
        -- no camera reading this frame: hold the last direction (never your character's facing)
        face_cache.src = 'held';
        face_cache.t = now;
        return face_cache.last or 0;
    end
    if (config.get('compass_mirror')) then a = math.pi - a; end
    face_cache.last = a;
    face_cache.t, face_cache.a = now, a;
    return a;
end

----------------------------------------------------------------------------------------------------
-- Drawing
----------------------------------------------------------------------------------------------------
local function begin_full(id)
    local ok, io = pcall(imgui.GetIO);
    local dw, dh = VW, VH;
    if (ok and io ~= nil and io.DisplaySize ~= nil) then
        dw = io.DisplaySize.x or io.DisplaySize[1] or dw;
        dh = io.DisplaySize.y or io.DisplaySize[2] or dh;
    end
    imgui.SetNextWindowPos({ 0, 0 });
    imgui.SetNextWindowSize({ dw, dh });
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 });
    imgui.PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0);
    local flags = bit.bor(ImGuiWindowFlags_NoDecoration, ImGuiWindowFlags_NoBackground, ImGuiWindowFlags_NoInputs,
        ImGuiWindowFlags_NoFocusOnAppearing, ImGuiWindowFlags_NoNav, ImGuiWindowFlags_NoSavedSettings,
        ImGuiWindowFlags_NoBringToFrontOnFocus);
    local open = imgui.Begin(id, true, flags);
    return open, dw, dh;
end
local function end_full()
    imgui.End();
    imgui.PopStyleVar(2);
end

-- Markers over tracked mobs in view
local function draw_marks(dl, mobs, t)
    local S = tonumber(config.get('mark_size')) or 1;
    local lift = tonumber(config.get('mark_lift')) or -0.3;
    local ent = AshitaCore:GetMemoryManager():GetEntity();
    for _, m in ipairs(mobs) do
        if (m.live) then
            local actor = ent:GetActorPointer(m.i);
            if (actor ~= nil and actor ~= 0) then
                local b = actor_bone(actor, 2);
                b[cal.up] = b[cal.up] + cal.up_sign * lift;
                local sx, sy = proj(b[1], b[2], b[3]);
                if (sx ~= nil and sx > -50 and sx < VW + 50 and sy > -50 and sy < VH + 50) then
                    local c = m.c or colors.mob(m.k, m.n);
                    local bob = math.sin(t * 3 + m.i) * 2.5 * S;
                    local y = sy - 6 * S + bob;
                    -- a soft glow, then a down-pointing marker with a white edge
                    dl:AddCircleFilled({ sx, y }, 13 * S, U(c, 0.16), 24);
                    local p1, p2, p3 = { sx - 8 * S, y - 7 * S }, { sx + 8 * S, y - 7 * S }, { sx, y + 7 * S };
                    dl:AddTriangleFilled({ p1[1] - 1.5, p1[2] - 1.5 }, { p2[1] + 1.5, p2[2] - 1.5 }, { p3[1], p3[2] + 2 }, RGBA(0, 0, 0, 0.8));
                    dl:AddTriangleFilled(p1, p2, p3, U(c, 0.95));
                    dl:AddLine(p1, p2, RGBA(1, 1, 1, 0.9), 1.4); dl:AddLine(p2, p3, RGBA(1, 1, 1, 0.9), 1.4); dl:AddLine(p3, p1, RGBA(1, 1, 1, 0.9), 1.4);
                    if (m.k ~= 'track') then
                        local tag = (m.k == 'nm') and 'NM' or 'PH';
                        local tw, th = imgui.CalcTextSize(tag);
                        marks.otext(dl, sx - tw / 2, y - 9 * S - th, tag, c, 1);
                    end
                end
            end
        end
    end
end

----------------------------------------------------------------------------------------------------
-- Pins: an icon over each one in range, and the guide line on the ground to the guided one
----------------------------------------------------------------------------------------------------
-- A spot in the game's 3D space from east, north and the 3D height
local function w3(x, y, h)
    local v = { 0, 0, 0 };
    v[1] = x * cal.ew_sign;
    v[cal.ns] = y * cal.ns_sign;
    v[cal.up] = h;
    return v;
end

-- Your feet: the 3D height under you
local function my_height()
    local mm = AshitaCore:GetMemoryManager();
    local actor = mm:GetEntity():GetActorPointer(mm:GetParty():GetMemberTargetIndex(0));
    if (actor == nil or actor == 0) then return nil; end
    return actor_pos(actor)[cal.up];
end

-- A pin's 3D height: its own when it was dropped where someone stood, else yours
local function pin_height(p, h0)
    if (p.z ~= nil) then return p.z * cal.h_sign; end
    return h0;
end

-- Tracked HELM points that are up: a bobbing marker in the point's colour with its letter (M, L, H...),
-- over the spot it was recorded at (dimmer when it's only probably still there)
local function draw_helm(dl, px, py, t)
    if (not cal.ok) then return; end
    local h0 = my_height();
    if (h0 == nil) then return; end
    local range = tonumber(config.get('pin_range')) or 150;
    local S = tonumber(config.get('mark_size')) or 1;
    for k, hp in ipairs(minimap.tracked_helm()) do
        local dx, dy = hp.x - px, hp.y - py;
        local d = math.sqrt(dx * dx + dy * dy);
        if (d <= range) then
            local hg = hp.z and (hp.z * cal.h_sign) or h0;
            local v = w3(hp.x, hp.y, hg + cal.up_sign * 1.6);
            local sx, sy = proj(v[1], v[2], v[3]);
            if (sx ~= nil and sx > -50 and sx < VW + 50 and sy > -50 and sy < VH + 50) then
                local c = hp.c;
                local a = hp.live and 1 or 0.6;
                local y = sy + math.sin(t * 3 + k) * 2.5 * S;
                dl:AddCircleFilled({ sx, y }, 13 * S, U(c, 0.16 * a), 24);
                -- a diamond with a white edge
                local r = 8 * S;
                local p1, p2, p3, p4 = { sx, y - r }, { sx + r, y }, { sx, y + r }, { sx - r, y };
                dl:AddQuadFilled({ p1[1], p1[2] - 1.5 }, { p2[1] + 1.5, p2[2] }, { p3[1], p3[2] + 1.5 }, { p4[1] - 1.5, p4[2] }, RGBA(0, 0, 0, 0.8 * a));
                dl:AddQuadFilled(p1, p2, p3, p4, U(c, 0.95 * a));
                local wc = RGBA(1, 1, 1, 0.9 * a);
                dl:AddLine(p1, p2, wc, 1.4); dl:AddLine(p2, p3, wc, 1.4); dl:AddLine(p3, p4, wc, 1.4); dl:AddLine(p4, p1, wc, 1.4);
                local tw, th = imgui.CalcTextSize(hp.ty.short);
                marks.otext(dl, sx - tw / 2, y - th / 2, hp.ty.short, { 0.05, 0.05, 0.08 }, a);
                local label = ('%s  %dy'):fmt(hp.ty.name, math.floor(d));
                local lw, lh = imgui.CalcTextSize(label);
                marks.otext(dl, sx - lw / 2, y - r - 4 * S - lh, label, c, a);
            end
        end
    end
end

local function draw_pins(dl, px, py, t)
    if (not cal.ok) then return; end
    local h0 = my_height();
    if (h0 == nil) then return; end
    local range = tonumber(config.get('pin_range')) or 150;
    local S = tonumber(config.get('mark_size')) or 1;
    local g = pins.guided(zd.zone);

    -- the guide line: along the walkable path to the pin when the zone has a navigation mesh (it follows
    -- the ground), else straight towards it at your height
    if (g ~= nil and config.get('pin_guide') ~= false) then
        local reach = tonumber(config.get('guide_len')) or 120;
        local opacity = math.max(0, math.min(1, (tonumber(config.get('guide_alpha')) or 64) / 100));
        -- the line under the dots goes with them: as it was at the default (64%), solid at 100%
        local lscale = opacity / 0.64;
        local hp = pin_height(g, h0);
        -- the corners, in east / north / 3D height, starting where you stand now
        local P = {};
        if (pins.path ~= nil and #pins.path >= 2) then
            P[1] = { px, py, h0 };
            -- skip corners you've already gone past (the path was worked out a moment ago)
            local first = 2;
            local p1, p2 = pins.path[1], pins.path[2];
            if (p2 ~= nil) then
                local vx, vy = p2[1] - p1[1], p2[2] - p1[2];
                local l2 = vx * vx + vy * vy;
                if (l2 > 0 and ((px - p1[1]) * vx + (py - p1[2]) * vy) / l2 >= 1) then first = 3; end
            end
            for i = first, #pins.path do
                local q = pins.path[i];
                P[#P + 1] = { q[1], q[2], q[3] * cal.h_sign };
            end
        else
            P[1] = { px, py, h0 };
            P[2] = { g.x, g.y, hp };
        end
        -- a smooth curve through the corners, not straight lines between them
        if (config.get('guide_smooth') ~= false) then P = pins.smooth(P, 0.75); end
        local c = g.c;
        local walked = 0;
        local prev = nil;
        for i = 1, #P - 1 do
            local A, B = P[i], P[i + 1];
            local seg = math.sqrt((B[1] - A[1]) ^ 2 + (B[2] - A[2]) ^ 2);
            if (seg > 0.01) then
                local ux, uy = (B[1] - A[1]) / seg, (B[2] - A[2]) / seg;
                local s_ = (i == 1) and math.min(1.2, seg) or 0;
                while (s_ <= seg and walked + s_ <= reach) do
                    local f = s_ / seg;
                    local hx = A[3] + (B[3] - A[3]) * f;
                    local v = w3(A[1] + ux * s_, A[2] + uy * s_, hx);
                    local x, y = proj(v[1], v[2], v[3]);
                    local dist = walked + s_;
                    local fade = 1 - math.max(0, (dist - reach * 0.6) / (reach * 0.4));
                    if (x ~= nil and prev ~= nil and x > -300 and x < VW + 300 and y > -300 and y < VH + 300) then
                        local wdt = math.max(1.5, 7 - dist * 0.08);
                        dl:AddLine(prev, { x, y }, RGBA(0, 0, 0, math.min(1, 0.45 * lscale) * fade), wdt + 3);
                        dl:AddLine(prev, { x, y }, U(c, math.min(1, 0.85 * lscale) * fade), wdt);
                    end
                    prev = (x ~= nil) and { x, y } or nil;
                    s_ = s_ + 0.75;
                end
                walked = walked + seg;
                if (walked > reach) then break; end
                -- end the segment exactly on its corner
                local v = w3(B[1], B[2], B[3]);
                local x, y = proj(v[1], v[2], v[3]);
                if (x ~= nil and prev ~= nil) then
                    local fade = 1 - math.max(0, (walked - reach * 0.6) / (reach * 0.4));
                    local wdt = math.max(1.5, 7 - walked * 0.08);
                    dl:AddLine(prev, { x, y }, RGBA(0, 0, 0, math.min(1, 0.45 * lscale) * fade), wdt + 3);
                    dl:AddLine(prev, { x, y }, U(c, math.min(1, 0.85 * lscale) * fade), wdt);
                end
                prev = (x ~= nil) and { x, y } or nil;
            end
        end
        -- dots gliding along the line: placed by distance along the path itself (not on the line's
        -- sample points), so they move smoothly; faded in near you and out towards the far end.
        local SPACING, SPEED = 6, 2.5;
        local cum = { 0 };
        for i = 2, #P do
            cum[i] = cum[i - 1] + math.sqrt((P[i][1] - P[i - 1][1]) ^ 2 + (P[i][2] - P[i - 1][2]) ^ 2);
        end
        local full = cum[#P] or 0;
        local total = math.min(full, reach);
        -- spaced by distance from the pin, so they stay put on the ground as you walk (only time moves them)
        local ds = {};
        local r_ = (SPACING - (t * SPEED) % SPACING) % SPACING;
        while (r_ <= full) do
            local d_ = full - r_;
            if (d_ <= total) then ds[#ds + 1] = d_; end
            r_ = r_ + SPACING;
        end
        table.sort(ds);
        local seg_i = 2;
        for _, dist in ipairs(ds) do
            while (seg_i < #P and cum[seg_i] < dist) do seg_i = seg_i + 1; end
            local A, B = P[seg_i - 1], P[seg_i];
            local len = cum[seg_i] - cum[seg_i - 1];
            local f = (len > 0) and ((dist - cum[seg_i - 1]) / len) or 0;
            local x0, y0 = A[1] + (B[1] - A[1]) * f, A[2] + (B[2] - A[2]) * f;
            local h = A[3] + (B[3] - A[3]) * f;
            local near = math.max(0, math.min(1, (dist - 2) / 6));                 -- 0 at 2 yalms, full by 8
            local far = 1 - math.max(0, (dist - reach * 0.6) / (reach * 0.4));
            local a = opacity * near * far;
            if (a > 0.01) then
                local c3 = w3(x0, y0, h);
                local sx, sy = proj(c3[1], c3[2], c3[3]);
                if (sx ~= nil and sx > -50 and sx < VW + 50 and sy > -50 and sy < VH + 50) then
                    -- the dot's size on screen: a 1/16-yalm radius, seen from where it is
                    local len2 = math.max(1e-6, math.sqrt((B[1] - A[1]) ^ 2 + (B[2] - A[2]) ^ 2));
                    local e3 = w3(x0 - (B[2] - A[2]) / len2 * 0.0625, y0 + (B[1] - A[1]) / len2 * 0.0625, h);
                    local ex, ey = proj(e3[1], e3[2], e3[3]);
                    local r = (ex ~= nil) and math.sqrt((ex - sx) ^ 2 + (ey - sy) ^ 2) or 0.75;
                    r = math.max(0.75, math.min(3.5, r));
                    dl:AddCircleFilled({ sx, sy }, r, RGBA(1, 1, 1, a), 16);
                end
            end
        end
    end

    -- an icon over each pin in range, with its name and how far
    if (config.get('pin_marks') == false) then return; end
    for _, p in ipairs(pins.zone(zd.zone)) do
        local dx, dy = p.x - px, p.y - py;
        local d = math.sqrt(dx * dx + dy * dy);
        if ((d <= range or (g ~= nil and g.id == p.id)) and not pins.hidden(p, zd.zone)) then
            local h = pin_height(p, h0) + cal.up_sign * 2.2;
            local v = w3(p.x, p.y, h);
            local sx, sy = proj(v[1], v[2], v[3]);
            if (sx ~= nil and sx > -40 and sx < VW + 40 and sy > -40 and sy < VH + 40) then
                local bob = math.sin(t * 2.5 + p.id) * 2 * S;
                local y = sy + bob;
                -- a post down to the ground
                local gv = w3(p.x, p.y, pin_height(p, h0));
                local gx, gy = proj(gv[1], gv[2], gv[3]);
                if (gx ~= nil) then
                    dl:AddLine({ sx, y + 9 * S }, { gx, gy }, U(p.c, 0.45), 2);
                    dl:AddCircleFilled({ gx, gy }, 3, U(p.c, 0.6), 12);
                end
                dl:AddCircleFilled({ sx, y }, 15 * S, U(p.c, 0.14), 24);
                marks.icon(dl, pins.icon_of(p), sx, y, 10 * S, p.c, 1);
                if (config.get('pin_labels') ~= false) then
                    local label = ('%s  %dy'):fmt(p.name, math.floor(d));
                    local tw, th = imgui.CalcTextSize(label);
                    marks.otext(dl, sx - tw / 2, y - 14 * S - th, label, p.c, 1);
                end
            end
        end
    end
end

-- The horizontal compass
local CARD = { [0] = 'E', [45] = 'NE', [90] = 'N', [135] = 'NW', [180] = 'W', [225] = 'SW', [270] = 'S', [315] = 'SE' };
-- Where the compass sits (its top left), with any drag in progress
overlay.cdrag = nil;        -- { dx, dy } while it's being dragged
function overlay.compass_rect(dw)
    local W = tonumber(config.get('compass_width')) or 520;
    local d = overlay.cdrag or { 0, 0 };
    local x0 = math.floor((dw - W) / 2 + (tonumber(config.get('compass_x')) or 0) + d[1]);
    local y0 = (tonumber(config.get('compass_y')) or 18) + d[2];
    return x0, y0, W, 30;
end

-- A small padlock: shut (locked) or with its shackle open
local function padlock(dl, x, y, shut, col)
    local c = marks.U(col, 1);
    local sh = RGBA(0, 0, 0, 0.7);
    -- the shackle: a half circle over the body (lifted and swung to the right when open)
    local cx, cy, r = x + 8, y + 7, 3.6;
    if (not shut) then cx, cy = x + 11, y + 4.5; end
    local pts = {};
    for k = 0, 10 do
        local a = math.pi + math.pi * (k / 10);
        pts[#pts + 1] = { cx + r * math.cos(a), cy + r * math.sin(a) };
    end
    for pass = 1, 2 do
        local col_, th = (pass == 1) and sh or c, (pass == 1) and 3.4 or 1.7;
        for k = 1, #pts - 1 do dl:AddLine(pts[k], pts[k + 1], col_, th); end
        dl:AddLine({ cx - r, cy }, { cx - r, cy + 2.5 }, col_, th);
        if (shut) then dl:AddLine({ cx + r, cy }, { cx + r, cy + 2.5 }, col_, th); end
    end
    dl:AddRectFilled({ x + 2, y + 8 }, { x + 14, y + 16 }, sh, 2);
    dl:AddRectFilled({ x + 3, y + 9 }, { x + 13, y + 15 }, c, 2);
    dl:AddCircleFilled({ x + 8, y + 12 }, 1.3, sh, 8);
end

-- The compass's handle: while the mouse is over it, a padlock in its corner (click: lock / unlock), and
-- unlocked, the band itself can be dragged. Locked, only the padlock takes the mouse - the rest of the
-- band lets clicks through to the game.
function overlay.compass_handle(dw)
    local x0, y0, W, H = overlay.compass_rect(dw);
    local mx, my = imgui.GetMousePos();
    local over = mx >= x0 - 4 and mx <= x0 + W + 4 and my >= y0 - 4 and my <= y0 + H + 4;
    local dragging = overlay.cdrag ~= nil;
    if (not over and not dragging) then return; end
    local locked = config.get('compass_locked') ~= false;
    local ix, iy = x0 + W - 22, y0 + (H - 16) / 2;     -- (the padlock, at the band's right end)
    local wx, wy, ww, wh = x0, y0, W, H;
    if (locked) then wx, wy, ww, wh = ix - 3, iy - 3, 22, 22; end
    imgui.SetNextWindowPos({ wx, wy });
    imgui.SetNextWindowSize({ ww, wh });
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 });
    imgui.PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0);
    local flags = bit.bor(ImGuiWindowFlags_NoDecoration, ImGuiWindowFlags_NoBackground, ImGuiWindowFlags_NoFocusOnAppearing,
        ImGuiWindowFlags_NoNav, ImGuiWindowFlags_NoSavedSettings, ImGuiWindowFlags_NoMove);
    if (imgui.Begin('##ns_compass_grip', true, flags)) then
        local dl = imgui.GetWindowDrawList();
        -- unlocked: the band is a handle (the padlock's corner left out)
        if (not locked) then
            imgui.SetCursorScreenPos({ x0, y0 });
            imgui.InvisibleButton('##ns_compass_drag', { W - 26, H });
            if (imgui.IsItemActivated()) then overlay._cstart = { mx, my }; end
            if (imgui.IsItemActive() and overlay._cstart ~= nil) then
                overlay.cdrag = { mx - overlay._cstart[1], my - overlay._cstart[2] };
            elseif (overlay.cdrag ~= nil) then
                -- let go: kept
                local d = overlay.cdrag;
                overlay.cdrag, overlay._cstart = nil, nil;
                config.set('compass_x', (tonumber(config.get('compass_x')) or 0) + d[1]);
                config.set('compass_y', math.max(0, (tonumber(config.get('compass_y')) or 18) + d[2]));
            end
            dl:AddRect({ x0 - 2, y0 - 2 }, { x0 + W + 2, y0 + H + 2 }, RGBA(1, 0.42, 0.72, (imgui.IsItemHovered() or imgui.IsItemActive()) and 0.55 or 0.3), 6, 0, 1.2);
        end
        imgui.SetCursorScreenPos({ ix, iy });
        local cl = imgui.InvisibleButton('##ns_compass_lock', { 16, 16 });
        local hv = imgui.IsItemHovered();
        dl:AddRectFilled({ ix - 3, iy - 3 }, { ix + 19, iy + 19 }, RGBA(0.05, 0.04, 0.09, hv and 0.9 or 0.7), 5);
        padlock(dl, ix, iy, locked, hv and { 1, 1, 1 } or { 0.85, 0.80, 0.95 });
        if (hv) then theme.tip(locked and 'Locked in place: click to unlock and drag the compass' or 'Drag the compass where you like; click to lock it in place'); end
        if (cl) then config.set('compass_locked', not locked); end
    end
    imgui.End();
    imgui.PopStyleVar(2);
end

local function draw_compass(dl, dw, mobs, px, py, t)
    local W = tonumber(config.get('compass_width')) or 520;
    local H = 30;
    local x0, y0 = overlay.compass_rect(dw);
    local fov = math.rad(tonumber(config.get('compass_fov')) or 180);
    local face = overlay.facing();
    local mid = x0 + W / 2;
    local function rel(a)                                  -- a world angle -> offset from facing, -pi..pi (+ = right)
        local d = face - a;
        d = (d + math.pi) % (2 * math.pi) - math.pi;
        return d;
    end
    local function xpos(r) return mid + r / (fov / 2) * (W / 2); end

    -- the band: dark in the middle, fading out at the ends
    local bg = RGBA(0.05, 0.045, 0.07, 0.72);
    local clear = RGBA(0.05, 0.045, 0.07, 0);
    dl:AddRectFilledMultiColor({ x0, y0 }, { mid, y0 + H }, clear, bg, bg, clear);
    dl:AddRectFilledMultiColor({ mid, y0 }, { x0 + W, y0 + H }, bg, clear, clear, bg);
    marks.hairline(dl, x0, x0 + W, y0 + H, { 1, 0.42, 0.72 }, 0.55);

    -- ticks every 15 degrees, letters every 45
    for deg = 0, 345, 15 do
        local r = rel(math.rad(deg));
        if (math.abs(r) <= fov / 2) then
            local x = xpos(r);
            local fade = 1 - (math.abs(r) / (fov / 2)) ^ 2;
            local lbl = CARD[deg];
            if (lbl ~= nil) then
                local tw, th = imgui.CalcTextSize(lbl);
                local col = (lbl == 'N') and { 1, 0.45, 0.62 } or { 0.93, 0.92, 0.98 };
                marks.otext(dl, x - tw / 2, y0 + (H - th) / 2 - 2, lbl, col, 0.95 * fade);
            else
                dl:AddLine({ x, y0 + H - 9 }, { x, y0 + H - 3 }, RGBA(1, 1, 1, 0.45 * fade), 1);
            end
        end
    end
    -- the middle
    dl:AddTriangleFilled({ mid - 5, y0 + H + 7 }, { mid + 5, y0 + H + 7 }, { mid, y0 + H + 1 }, U(theme.NEON2, 0.95));

    -- tracked mobs: closer = bigger; off the band's ends = a half-faded dot on the end
    local range = tonumber(config.get('compass_range')) or 200;
    local hover = nil;
    local okm, mxs, mys = pcall(imgui.GetMousePos);
    for _, m in ipairs(mobs) do
        local dx, dy = m.x - px, m.y - py;
        local d = math.sqrt(dx * dx + dy * dy);
        local r = rel(math.atan2(dy, dx));
        local off = math.abs(r) > fov / 2;
        if (off) then r = (r > 0 and 1 or -1) * fov / 2; end
        local x = xpos(r);
        local f = math.max(0, math.min(1, d / range));
        local rad = 9 - 7.5 * f;                                    -- 9 px close, 1.5 px at the dot range
        local c = m.c or colors.mob(m.k, m.n);
        local a = (m.live and 1 or 0.65) * (off and 0.5 or 1);
        local y = y0 + H / 2;
        if (m.live and m.k ~= 'track') then
            local ph = (t * 1.3) % 1;
            dl:AddCircle({ x, y }, rad + ph * 8, U(c, 0.7 * (1 - ph) * a), 20, 1.6);
        end
        dl:AddCircleFilled({ x, y }, rad + 1.4, RGBA(0, 0, 0, 0.8 * a), 16);
        if (m.live) then dl:AddCircleFilled({ x, y }, rad, U(c, a), 16);
        else dl:AddCircle({ x, y }, math.max(1.2, rad - 0.5), U(c, a), 16, math.min(2, rad * 0.9)); end
        if (okm and mxs ~= nil and math.abs(mxs - x) < math.max(rad, 4) + 3 and math.abs(mys - y) < math.max(rad, 4) + 3) then
            hover = { m = m, d = d, c = c };
        end
    end
    -- tracked HELM points that are up: a diamond in their colour
    for _, hp in ipairs(minimap.tracked_helm()) do
        local dx, dy = hp.x - px, hp.y - py;
        local d = math.sqrt(dx * dx + dy * dy);
        if (d <= range) then
            local r = rel(math.atan2(dy, dx));
            local off = math.abs(r) > fov / 2;
            if (off) then r = (r > 0 and 1 or -1) * fov / 2; end
            local x = xpos(r);
            local y = y0 + H / 2;
            local f = math.max(0, math.min(1, d / range));
            local rad = 8 - 5.5 * f;
            local a = (hp.live and 1 or 0.65) * (off and 0.5 or 1);
            dl:AddQuadFilled({ x, y - rad - 1.4 }, { x + rad + 1.4, y }, { x, y + rad + 1.4 }, { x - rad - 1.4, y }, RGBA(0, 0, 0, 0.8 * a));
            dl:AddQuadFilled({ x, y - rad }, { x + rad, y }, { x, y + rad }, { x - rad, y }, U(hp.c, a));
            if (okm and mxs ~= nil and math.abs(mxs - x) < rad + 3 and math.abs(mys - y) < rad + 3) then
                hover = { helm = hp, d = d, c = hp.c };
            end
        end
    end
    -- pins: their icons on the band (the guided one pulses)
    local g = pins.guided(zd.zone);
    for _, p in ipairs(pins.zone(zd.zone)) do
        local dx, dy = p.x - px, p.y - py;
        local d = math.sqrt(dx * dx + dy * dy);
        local gd = g ~= nil and g.id == p.id;
        if ((d <= range or gd) and not pins.hidden(p, zd.zone)) then
            local r = rel(math.atan2(dy, dx));
            local off = math.abs(r) > fov / 2;
            if (off) then r = (r > 0 and 1 or -1) * fov / 2; end
            local x = xpos(r);
            local y = y0 + H / 2;
            local f = math.max(0, math.min(1, d / range));
            local rad = 8 - 4 * f;
            local a = off and 0.55 or 1;
            if (gd) then
                local ph = (t * 1.3) % 1;
                dl:AddCircle({ x, y }, rad + 2 + ph * 8, U(p.c, 0.75 * (1 - ph) * a), 20, 1.6);
            end
            marks.icon(dl, pins.icon_of(p), x, y, rad, p.c, a);
            if (okm and mxs ~= nil and math.abs(mxs - x) < rad + 4 and math.abs(mys - y) < rad + 4) then
                hover = { pin = p, d = d, c = p.c };
            end
        end
    end
    return hover, x0, y0, W, H;
end

function overlay.draw()
    if (not game.logged_in()) then return; end
    local want_marks = config.get('marks_on') == true;
    local want_comp = config.get('compass_on') == true;
    if (not want_marks and not want_comp and #pins.zone(zd.zone) == 0) then return; end
    local pe = GetPlayerEntity();
    if (pe == nil) then return; end
    if (config.get('overlay_hide_menus') and game.map_open()) then return; end
    read_matrices();
    calibrate();
    local px, py = pe.Movement.LocalPosition.X, pe.Movement.LocalPosition.Y;
    local mobs = minimap.tracked_mobs();
    -- (party members you track: the same markers and compass dots, in their colours)
    for _, m in ipairs(members.tracked_list()) do mobs[#mobs + 1] = m; end
    local t = os.clock();

    local open, dw = begin_full('NeoScan##overlay');
    if (open) then
        local dl = imgui.GetWindowDrawList();
        if (want_marks and #mobs > 0) then
            local ok, err = pcall(draw_marks, dl, mobs, t);
            if (not ok and not overlay._merr) then overlay._merr = true; print('[NeoScan] marker error: ' .. tostring(err)); end
        end
        if (want_marks) then
            local ok, err = pcall(draw_helm, dl, px, py, t);
            if (not ok and not overlay._herr) then overlay._herr = true; print('[NeoScan] HELM marker error: ' .. tostring(err)); end
        end
        do
            local ok, err = pcall(draw_pins, dl, px, py, t);
            if (not ok and not overlay._perr) then overlay._perr = true; print('[NeoScan] pin error: ' .. tostring(err)); end
        end
        if (want_comp) then
            local ok, hover = pcall(draw_compass, dl, dw, mobs, px, py, t);
            overlay.compass_hover = ok and hover or nil;
        end
    end
    end_full();

    -- its padlock (and, unlocked, its drag handle) while the mouse is over it
    if (want_comp) then
        local ok, err = pcall(overlay.compass_handle, dw);
        if (not ok and not overlay._cherr) then overlay._cherr = true; print('[NeoScan] compass handle error: ' .. tostring(err)); end
    end
    -- the compass's tooltip needs a window that takes the mouse: a small one over the band
    if (want_comp and overlay.compass_hover ~= nil) then
        local hv = overlay.compass_hover;
        if (hv.pin ~= nil) then marks.tip(minimap.pin_lines(hv.pin, hv.d), hv.c);
        elseif (hv.helm ~= nil) then marks.tip(minimap.helm_lines(hv.helm.p, hv.helm.s, hv.helm.rt, hv.d), hv.c);
        elseif (hv.m.member ~= nil) then
            local mm = hv.m.member;
            marks.tip({ mm.name or '?', (mm.ally and 'Alliance' or 'Party') .. ' member' .. (mm.far and ' (last known place)' or ''),
                ('%dy %s'):fmt(math.floor(hv.d), game.compass(hv.m.x - px, hv.m.y - py)) }, hv.c);
        else marks.tip(minimap.mob_lines(hv.m, hv.d, px, py), hv.c); end
    end
end

-- /nscan compass debug
function overlay.debug()
    read_matrices();
    cal.t = -10;
    calibrate();
    local pe = GetPlayerEntity();
    local f = overlay.facing();
    print(('[NeoScan] compass from: %s; camera faces %.0f deg, you face %.0f deg (0 = east, 90 = north); camera pointer %s'):fmt(
        face_cache.src, math.deg(f) % 360, pe and (math.deg(-pe.Heading) % 360) or 0, (CAM.addr or 0) ~= 0 and 'found' or 'NOT found'));
end

return overlay;
