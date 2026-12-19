-- minimap.lua : the minimap (from NeoHelm) - a wireframe map round you with the zone's map lines,
-- tracked HELM points (circles), tracked mobs (diamonds), party and alliance members, and a pulse
-- when a wide scan goes out. A button in its corner opens the big map.
--
-- The visual style follows YunaUI by YunasXI (GPL-3.0); its fonts and pictures are used from
-- its install when it is there.
local imgui  = require('imgui');
local config = require('configs.config');
local theme  = require('ui.theme');
local colors = require('core.colors');
local zd     = require('core.zonedata');
local scan   = require('core.scan');
local helm   = require('core.helm');
local pins   = require('core.pins');
local incursion = require('core.incursion');
local regime = require('core.regime');
local timer  = require('core.timer');
local lights = require('core.lights');
local members = require('core.members');
local nyzul  = require('core.nyzul');
local game   = require('core.game');
local md     = require('core.mapdata');
local marks  = require('ui.marks');

local U, RGBA = marks.U, marks.RGBA;
local minimap = { on_expand = nil };

local function cfg(k) return config.get(k); end

minimap.LINE_COLS = {
    { 'pink',   'Pink',   { 1.00, 0.55, 0.78 } },
    { 'white',  'White',  { 1.00, 1.00, 1.00 } },
    { 'cyan',   'Cyan',   { 0.55, 0.85, 1.00 } },
    { 'violet', 'Violet', { 0.70, 0.55, 1.00 } },
    { 'gold',   'Gold',   { 1.00, 0.84, 0.45 } },
};
minimap.GROUNDS = { { 'fade', 'Soft fade' }, { 'dark', 'Dark disc' }, { 'none', 'None' } };
local ACC   = { 0.74, 0.66, 0.95 };
local MUTED = { 0.545, 0.576, 0.667 };
local PBG   = { 0.068, 0.066, 0.088 };

-- The minimap's accent (range rings, your arrow)
function minimap.line_col() return minimap.LINE_COLS[1][3]; end

-- For /nscan map info and the Map tab: the map you're on, its floor, and whether the game's map table was found
function minimap.zmap_info()
    local p = GetPlayerEntity();
    local e, fl = nil, nil;
    if (p ~= nil) then e, fl = md.current(helm.zone, p.Movement.LocalPosition.X, p.Movement.LocalPosition.Y, p.Movement.LocalPosition.Z); end
    return e, fl, md.table_ok();
end
function minimap.refind() md.refind(); end

----------------------------------------------------------------------------------------------------
-- The zone map drawn inside the map's shape (round or square), clipped to the picture
----------------------------------------------------------------------------------------------------
local function clip_poly(poly, axis, val, keep_ge)
    local out = {};
    local n = #poly;
    for i = 1, n do
        local a, b = poly[i], poly[i % n + 1];
        local ina = keep_ge and (a[axis] >= val) or (not keep_ge and a[axis] <= val);
        local inb = keep_ge and (b[axis] >= val) or (not keep_ge and b[axis] <= val);
        if (ina) then out[#out + 1] = a; end
        if (ina ~= inb) then
            local t = (val - a[axis]) / (b[axis] - a[axis]);
            out[#out + 1] = { a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t, a[3] + (b[3] - a[3]) * t, a[4] + (b[4] - a[4]) * t };
        end
    end
    return out;
end

local function draw_tex_shape(dl, tex, cx, cy, R, s2uv, color)
    local shape = {};
    if (cfg('map_square')) then
        shape = { { { -R, -R }, { R, -R }, { R, R } }, { { -R, -R }, { R, R }, { -R, R } } };
    else
        local N = 48;
        for i = 0, N - 1 do
            local a0, a1 = i / N * math.pi * 2, (i + 1) / N * math.pi * 2;
            shape[#shape + 1] = { { 0, 0 }, { math.cos(a0) * R, math.sin(a0) * R }, { math.cos(a1) * R, math.sin(a1) * R } };
        end
    end
    for _, tri in ipairs(shape) do
        local poly = {};
        for _, p in ipairs(tri) do
            local u, v = s2uv(p[1], p[2]);
            poly[#poly + 1] = { p[1], p[2], u, v };
        end
        poly = clip_poly(poly, 3, 0, true);
        if (#poly >= 3) then poly = clip_poly(poly, 3, 1, false); end
        if (#poly >= 3) then poly = clip_poly(poly, 4, 0, true); end
        if (#poly >= 3) then poly = clip_poly(poly, 4, 1, false); end
        if (#poly >= 3) then
            local p0 = poly[1];
            for i = 2, #poly - 1 do
                local p1, p2 = poly[i], poly[i + 1];
                dl:AddImageQuad(tex.ptr,
                    { cx + p0[1], cy + p0[2] }, { cx + p0[1], cy + p0[2] }, { cx + p1[1], cy + p1[2] }, { cx + p2[1], cy + p2[2] },
                    { p0[3], p0[4] }, { p0[3], p0[4] }, { p1[3], p1[4] }, { p2[3], p2[4] }, color);
            end
        end
    end
end

----------------------------------------------------------------------------------------------------
-- What gets drawn (shared with the big map)
----------------------------------------------------------------------------------------------------
-- Tracked mobs: live ones, then wide-scan sightings not in view (within the keep time)
-- A pin's tooltip lines
function minimap.pin_lines(p, d)
    local l = { p.name, ('%dy away'):fmt(math.floor(d or 0)) };
    local g = pins.guided(zd.zone);
    if (g ~= nil and g.id == p.id) then
        l[#l + 1] = (pins.path ~= nil) and 'Guiding you here (walkable path)' or ('Guiding you here (straight line' .. (pins.path_why and (': ' .. pins.path_why) or '') .. ')');
    end
    return l;
end

function minimap.tracked_mobs()
    local out, live = {}, {};
    for i, m in pairs(scan.live) do
        live[i] = true;
        out[#out + 1] = { i = i, n = m.name, x = m.x, y = m.y, z = m.z, live = true };
    end
    local keep = (tonumber(cfg('scan_keep')) or 10) * 60;
    local now = os.time();
    for i, r in pairs(scan.results) do
        if (not live[i] and r.name ~= nil and r.x ~= nil and now - (r.t or 0) <= keep and zd.tracked(i, r.name)
                and helm.type_of(r.name) == nil) then
            local hz = scan.heights[i];
            out[#out + 1] = { i = i, n = r.name, x = r.x, y = r.y, live = false, t = r.t, z = (hz and hz.name == r.name) and hz.z or nil };
        end
    end
    -- above / below you: dimmed, or left out (settings: Above and below you)
    local hide = cfg('level_mode') == 'hide';
    local kept = {};
    for _, m in ipairs(out) do
        m.ph = zd.ph_of(m.i, m.n);
        m.k = zd.is_nm(m.n) and 'nm' or (m.ph and 'ph' or 'track');
        m.lv = game.level(m.z);
        if (not (hide and m.lv ~= nil and m.lv ~= 0)) then kept[#kept + 1] = m; end
    end
    return kept;
end

-- HELM points ticked in this zone's list that are up (seen now, or probably still there): { p, x, y, z, ty, s, rt, c, live }
function minimap.tracked_helm()
    local out = {};
    for _, p in ipairs(helm.points()) do
        local ty = helm.BY_NAME[p.t];
        if (ty ~= nil and helm.ticked(ty)) then
            local s, rt = helm.state(p);
            if (s == 'active' or s == 'stale') then
                out[#out + 1] = { p = p, x = p.x, y = p.y, z = (p.z ~= nil and p.z ~= 0) and p.z or nil, ty = ty, s = s, rt = rt,
                    c = ty.color, live = (s == 'active') };
            end
        end
    end
    return out;
end

function minimap.mob_lines(m, d, px, py)
    local lines = { ('%s  %03X'):fmt(m.n or '?', m.i or 0) };
    if (m.k == 'nm') then lines[#lines + 1] = 'Notorious monster'; end
    if (m.ph) then lines[#lines + 1] = 'Placeholder for ' .. m.ph; end
    lines[#lines + 1] = ('%dy %s'):fmt(math.floor(d), game.compass(m.x - px, m.y - py));
    lines[#lines + 1] = m.live and 'In view' or ('Where wide scan saw it %s ago'):fmt(game.ago(os.time() - (m.t or os.time())));
    return lines;
end

function minimap.helm_lines(p, s, rt, d)
    local now = os.time();
    local lines = { p.t, ('%.1f, %.1f  -  %dy away'):fmt(p.x, p.y, math.floor(d)) };
    if (s == 'active') then lines[#lines + 1] = 'Up now';
    elseif (s == 'stale') then lines[#lines + 1] = ('Probably up (confirmed %s ago)'):fmt(game.ago(now - rt.at));
    elseif (s == 'gone') then lines[#lines + 1] = ('Not here (checked %s ago)'):fmt(game.ago(now - rt.at));
    else lines[#lines + 1] = 'Not checked this visit'; end
    lines[#lines + 1] = ('Seen up %d time(s)'):fmt(p.n or 1);
    return lines;
end

----------------------------------------------------------------------------------------------------
-- The window
----------------------------------------------------------------------------------------------------
local function dist2(ax, ay, bx, by) local dx, dy = ax - bx, ay - by; return dx * dx + dy * dy; end

function minimap.draw()
    if (not cfg('map_visible') or not game.logged_in()) then return; end
    local pe = GetPlayerEntity();
    if (pe == nil or helm.zone == 0) then return; end
    local px, py, pz = pe.Movement.LocalPosition.X, pe.Movement.LocalPosition.Y, pe.Movement.LocalPosition.Z;
    local heading = pe.Heading;
    local raw = config.raw();

    local S = math.max(0.4, math.min(3, tonumber(cfg('map_scale')) or 1));
    local size = (tonumber(cfg('map_size')) or 220) * S;
    local range = tonumber(cfg('map_range')) or 60;
    local R = size / 2 - 8 * S;
    local inc_on = incursion.on and incursion.zone == zd.zone;
    local R0 = regime.load();
    local reg_on = R0.status == 'active' and R0.area == zd.zone and #R0.targets > 0;
    local tm_on = cfg('map_timer') ~= false and timer.left() ~= nil;
    local li_on = cfg('map_lights') ~= false and lights.zone(zd.zone);
    local li_rows = li_on and (minimap._li_rows or 2) or 0;
    -- tracked placeholders' respawn countdowns (from their last defeat), soonest first - at most 4 lines
    local pht = (cfg('map_ph_timers') ~= false) and zd.ph_timers(scan.live) or {};
    local nyl = nyzul.lines();      -- Nyzul Isle: the floor, its objective, the gears' rules
    if (#pht > 4) then for k = #pht, 5, -1 do pht[k] = nil; end end
    local below = ((tm_on and 18 or 0) + li_rows * 18 + #pht * 18 + #nyl * 18 + (cfg('map_title') and 24 or 0) + (cfg('map_grid') and 18 or 0) + (cfg('map_vana') and 18 or 0) + (cfg('map_readout') and 18 or 0)
        + (inc_on and 18 or 0) + ((inc_on and incursion.bonus ~= nil) and 18 or 0) + (reg_on and 18 * #R0.targets or 0)) * S;
    local locked = cfg('map_locked') == true;

    -- the text above the map instead (setting): the window starts that far above the map, so map_x / map_y
    -- stay the map's own corner and the map doesn't move as lines come and go
    local up = cfg('map_text_top') == true;
    local gap = up and math.max(6, size * 0.05) or 0;     -- clear of the soft fade's edge
    local lift = up and (below + gap) or 0;
    local dragging = minimap._hov and imgui.IsMouseDown(0);
    local place = minimap._place or (not dragging and minimap._lift ~= lift);
    minimap._lift = lift;
    imgui.SetNextWindowPos({ tonumber(cfg('map_x')) or 100, (tonumber(cfg('map_y')) or 300) - lift },
        place and ImGuiCond_Always or ImGuiCond_FirstUseEver);
    minimap._place = false;
    imgui.SetNextWindowSize({ size, size + below + 4 + gap });
    imgui.PushStyleVar(ImGuiStyleVar_WindowPadding, { 0, 0 });
    imgui.PushStyleVar(ImGuiStyleVar_WindowBorderSize, 0);
    local flags = bit.bor(ImGuiWindowFlags_NoDecoration, ImGuiWindowFlags_NoBackground, ImGuiWindowFlags_NoFocusOnAppearing,
        ImGuiWindowFlags_NoNav, ImGuiWindowFlags_NoSavedSettings, ImGuiWindowFlags_NoBringToFrontOnFocus);
    if (locked) then flags = bit.bor(flags, ImGuiWindowFlags_NoMove, ImGuiWindowFlags_NoInputs); end

    if (imgui.Begin('NeoScan##minimap', true, flags)) then
        local pushed = marks.push_font(marks.FONTS.map, 14);
        imgui.SetWindowFontScale(S);
        local wx, wy = imgui.GetWindowPos();
        if (wx ~= raw.map_x or wy + lift ~= raw.map_y) then
            raw.map_x, raw.map_y = wx, wy + lift;
            minimap._dirty = true;
        end
        local hovered = imgui.IsWindowHovered();
        minimap._hov = hovered;
        if (not locked and hovered) then
            local ok, io = pcall(imgui.GetIO);
            if (ok and io ~= nil and io.MouseWheel ~= nil and io.MouseWheel ~= 0) then
                raw.map_range = math.max(15, math.min(300, range - io.MouseWheel * 5));
                range = raw.map_range;
                minimap._dirty = true;
            end
        end

        local dl = imgui.GetWindowDrawList();
        local ox, top = imgui.GetCursorScreenPos();
        local oy = top + lift;
        local cx, cy = ox + size / 2, oy + size / 2;
        local scale = R / range;
        local t = os.clock();
        local lc = minimap.line_col();
        local now = os.time();

        local rot = cfg('map_rotate') and (math.pi / 2 + heading) or 0;
        local cr, sr = math.cos(rot), math.sin(rot);
        local function w2s(wx_, wy_)
            local dx, dy = wx_ - px, wy_ - py;
            return (dx * cr - dy * sr) * scale, -(dx * sr + dy * cr) * scale;
        end
        local function s2w(sx_, sy_)        -- (offsets from the middle back to east / north)
            local a, b = sx_ / scale, -sy_ / scale;
            return px + a * cr + b * sr, py - a * sr + b * cr;
        end
        local function clamp_to_edge(sx, sy, r_)
            local m = cfg('map_square') and math.max(math.abs(sx), math.abs(sy)) or math.sqrt(sx * sx + sy * sy);
            if (m <= r_) then return sx, sy, false; end
            return sx * r_ / m, sy * r_ / m, true;
        end

        -- ground
        local ground = cfg('map_ground') or 'fade';
        if (ground == 'fade') then
            local ft = marks.pic('images\\map_fade.png');
            if (ft ~= nil) then
                local g = size * 0.04;
                dl:AddImage(ft.ptr, { ox - g, oy - g }, { ox + size + g, oy + size + g }, { 0, 0 }, { 1, 1 }, RGBA(1, 1, 1, 1));
            else
                ground = 'dark';
            end
        end
        if (ground == 'dark') then
            local bg = U(PBG, tonumber(cfg('map_opacity')) or 0.55);
            if (cfg('map_square')) then
                dl:AddRectFilled({ cx - R, cy - R }, { cx + R, cy + R }, bg, 8);
                dl:AddRect({ cx - R, cy - R }, { cx + R, cy + R }, RGBA(1, 1, 1, 0.10), 8, 15, 1);
            else
                dl:AddCircleFilled({ cx, cy }, R, bg, 64);
                dl:AddCircle({ cx, cy }, R, RGBA(1, 1, 1, 0.10), 64, 1);
            end
        end
        if (cfg('map_square')) then
            dl:AddRect({ cx - R / 2, cy - R / 2 }, { cx + R / 2, cy + R / 2 }, U(lc, 0.08), 0, 0, 1);
        else
            dl:AddCircle({ cx, cy }, R / 2, U(lc, 0.08), 48, 1);
        end

        -- zone map: the in-game map picture (the same as the big map's), when there is one
        if (cfg('zonemap')) then
            local e = md.current(helm.zone, px, py, pz);
            local k = e and math.abs(e.scale) / 5 or 0;
            local function s2uv(sx, sy)
                local rx, ry = sx / scale, -sy / scale;
                local wx_ = px + rx * cr + ry * sr;
                local wy_ = py - rx * sr + ry * cr;
                return (wx_ * k - e.ox) / 512, (-wy_ * k - e.oy) / 512;
            end
            local game = (e ~= nil) and md.game_pic(e) or nil;
            if (game ~= nil) then
                local flip = (game.bottom_up == true) ~= (cfg('map_flip') == true);
                local function s2uv_g(sx, sy)
                    local u, v = s2uv(sx, sy);
                    if (flip) then v = 1 - v; end
                    return u, v;
                end
                draw_tex_shape(dl, game, cx, cy, R - 1, s2uv_g, RGBA(1, 1, 1, tonumber(cfg('minimap_bg_alpha')) or 0.92));
            end
        end

        -- Nyzul Isle (no map in the game): the floor's walls, doors, your path, the rune and lamps
        if (nyzul.on) then
            pcall(nyzul.draw, dl, { w2s = function (x_, y_) local a, b = w2s(x_, y_); return cx + a, cy + b; end,
                scale = scale, clip = { cx, cy, R - 1, cfg('map_square') == true }, S = S });
        end

        -- a wide scan just went out: a ring sweeps out from you
        local pulse = scan.pulse_t and (t - scan.pulse_t) or 99;
        if (pulse < 1.6) then
            for k = 0, 1 do
                local f = (pulse - k * 0.25) / 1.2;
                if (f > 0 and f < 1) then
                    local a = (1 - f) * 0.85;
                    dl:AddCircle({ cx, cy }, R * f, U(theme.NEON2, a), 64, 3 * S);
                    dl:AddCircle({ cx, cy }, math.max(1, R * f - 4 * S), U(theme.NEON, a * 0.4), 64, 2 * S);
                end
            end
        end

        -- north
        local nx, ny = -math.sin(rot) * (R - 10 * S), -math.cos(rot) * (R - 10 * S);
        local nw, nh = imgui.CalcTextSize('N');
        marks.otext(dl, cx + nx - nw / 2, cy + ny - nh / 2, 'N', ACC, 0.95);

        local mx, my = imgui.GetMousePos();
        local hover, hoverd = nil, 64 * S * S;
        local nearest, nearestd = nil, math.huge;

        -- HELM points of the tracked types (circles)
        for _, p in ipairs(helm.points()) do
            local ty = helm.BY_NAME[p.t];
            if (ty ~= nil and helm.tracked(ty)) then
                local s, rt = helm.state(p);
                local hot = (s == 'active' or s == 'stale');
                if (hot or cfg('map_show_gone')) then
                    local sx, sy = w2s(p.x, p.y);
                    local ex, ey, outside = clamp_to_edge(sx, sy, R - 4 * S);
                    local X, Y_ = cx + ex, cy + ey;
                    local c = ty.color;
                    local d = math.sqrt(dist2(p.x, p.y, px, py));
                    if (hot and d < nearestd) then nearest, nearestd = { kind = 'helm', p = p, rt = rt, c = c }, d; end
                    if (outside) then
                        if (hot) then marks.edge_arrow(dl, X, Y_, ex, ey, c, (s == 'active') and (0.70 + 0.30 * math.sin(t * 5)) or 0.5, true, d, S); end
                    else
                        marks.helm(dl, X, Y_, S, c, s, t);
                        if (cfg('map_labels')) then marks.otext(dl, X + 7 * S, Y_ - 8 * S, ty.short, c, hot and 0.95 or 0.5); end
                        local hd = dist2(mx, my, X, Y_);
                        if (hd < hoverd) then hover, hoverd = { kind = 'helm', p = p, s = s, rt = rt, d = d, c = c }, hd; end
                    end
                end
            end
        end

        -- party and alliance
        if (cfg('map_party')) then
            for _, m in ipairs(game.party()) do
                local sx, sy = w2s(m.x, m.y);
                local ex, ey, outside = clamp_to_edge(sx, sy, R - 4 * S);
                local X, Y_ = cx + ex, cy + ey;
                local c = members.color(m);
                if (members.tracked(m.name) and not outside) then
                    local ph = (t * 1.2) % 1;
                    dl:AddCircle({ X, Y_ }, 7 * S + ph * 6 * S, marks.U(c, 0.75 * (1 - ph)), 20, 1.4);
                end
                if (outside) then
                    marks.edge_arrow(dl, X, Y_, ex, ey, c, 0.7, false, nil, S * 0.8);
                else
                    marks.member(dl, X, Y_, S * 0.85, c);
                    if (cfg('minimap_names')) then marks.otext(dl, X + 7 * S, Y_ - 7 * S, m.name or '', c, 0.9); end
                    local hd = dist2(mx, my, X, Y_);
                    if (hd < hoverd) then hover, hoverd = { kind = 'member', m = m, c = c, d = math.sqrt(dist2(m.x, m.y, px, py)) }, hd; end
                end
            end
        end

        -- tracked mobs (diamonds)
        local keep = math.max(60, (tonumber(cfg('scan_keep')) or 10) * 60);
        local mob_near, mob_neard = nil, math.huge;
        for _, m in ipairs(minimap.tracked_mobs()) do
            local c = colors.mob(m.k, m.n);
            local sx, sy = w2s(m.x, m.y);
            local ex, ey, outside = clamp_to_edge(sx, sy, R - 4 * S);
            local X, Y_ = cx + ex, cy + ey;
            local d = math.sqrt(dist2(m.x, m.y, px, py));
            local age = m.live and 0 or (now - (m.t or now));
            local a = m.live and 1 or math.max(0.30, 0.85 - 0.55 * age / keep);
            local other = m.lv ~= nil and m.lv ~= 0;
            if (other) then a = a * 0.35; end
            local special = (m.k == 'nm' or m.k == 'ph');
            if (m.live and not other) then
                local rank = special and 0 or 1;
                if (mob_near == nil or rank < mob_near.rank or (rank == mob_near.rank and d < mob_neard)) then
                    mob_near, mob_neard = { kind = 'mob', m = m, c = c, rank = rank }, d;
                end
            end
            if (outside) then
                marks.edge_arrow(dl, X, Y_, ex, ey, c, m.live and (special and (0.70 + 0.30 * math.sin(t * 6)) or 0.9) or a * 0.8, m.live, d, S);
            else
                marks.mob(dl, X, Y_, S, c, a, m.live, special and not other, t);
                if (other) then marks.level(dl, X + 6 * S, Y_ - 6 * S, m.lv, S, c); end
                if (cfg('minimap_names')) then marks.otext(dl, X + 8 * S, Y_ - 8 * S, m.n or '', c, a); end
            end
            local hd = dist2(mx, my, X, Y_);
            if (hd < hoverd) then hover, hoverd = { kind = 'mob', m = m, d = d, c = c }, hd; end
        end
        if (mob_near ~= nil) then nearest, nearestd = mob_near, mob_neard; end

        -- your pins (their icons; an arrow on the edge when off the map), and the path to the guided one
        local guided = pins.guided(zd.zone);
        local my_e = md.current(helm.zone, px, py, pz);
        local my_floor = (my_e ~= nil and #md.entries(helm.zone) > 1) and my_e.floor or nil;
        if (guided ~= nil and pins.path ~= nil) then
            local P = (config.get('guide_smooth') ~= false) and pins.smooth_path() or pins.path;
            local pts = { { px, py } };
            for i = 2, #P do pts[#pts + 1] = { P[i][1], P[i][2] }; end
            local R2 = (R - 3 * S) ^ 2;
            for i = 1, #pts - 1 do
                local a, b = pts[i], pts[i + 1];
                local seg = math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2);
                local n = math.max(1, math.floor(seg / 2));
                local prev = nil;
                for k = 0, n do
                    local f = k / n;
                    local X, Y_ = w2s(a[1] + (b[1] - a[1]) * f, a[2] + (b[2] - a[2]) * f);
                    local inside_ = X * X + Y_ * Y_ <= R2;
                    local q = { cx + X, cy + Y_ };
                    if (inside_ and prev ~= nil) then dl:AddLine(prev, q, marks.U(guided.c, 0.85), 2 * S); end
                    prev = inside_ and q or nil;
                end
            end
        end
        -- (the incursion's own markers are drawn below: its guide pin isn't drawn over one of them)
        local function near_inc(x, y)
            if (incursion.here(zd.zone) == nil) then return false; end
            for _, ip in ipairs(incursion.points(zd.zone)) do
                if (ip.x ~= nil and dist2(ip.x, ip.y, x, y) < 2.5 * 2.5) then return true; end
            end
            return false;
        end
        for _, pn in ipairs(pins.zone(zd.zone)) do
          local g = guided ~= nil and guided.id == pn.id;
          if (not (pn.inc and not g) and (g or pins.on_floor(pn, zd.zone, my_floor))) then
            local bare = pins.hidden(pn, zd.zone, near_inc);
            local sx, sy = w2s(pn.x, pn.y);
            local ex, ey, outside = clamp_to_edge(sx, sy, R - 4 * S);
            local X, Y_ = cx + ex, cy + ey;
            local d = math.sqrt(dist2(pn.x, pn.y, px, py));
            if (outside) then
                if (g) then marks.edge_arrow(dl, X, Y_, ex, ey, pn.c, 0.75 + 0.25 * math.sin(t * 5), true, d, S); end
            else
                if (g) then dl:AddCircle({ X, Y_ }, 9 * S + ((t * 1.2) % 1) * 6 * S, marks.U(pn.c, 0.7 * (1 - (t * 1.2) % 1)), 20, 1.5); end
                if (not bare) then
                    marks.icon(dl, pins.icon_of(pn), X, Y_, 6 * S, pn.c, 1);
                    if (cfg('minimap_names')) then marks.otext(dl, X + 8 * S, Y_ - 8 * S, pn.name, pn.c, 0.95); end
                    local hd = dist2(mx, my, X, Y_);
                    if (hd < hoverd) then hover, hoverd = { kind = 'pin', p = pn, d = d, c = pn.c }, hd; end
                end
            end
          end
        end

        -- incursion places: the current phase's (all of them when none is going on); drag one to move it
        if (incursion.here(zd.zone) ~= nil) then
            local my_e2 = md.current(helm.zone, px, py, pz);
            local fl2 = (my_e2 ~= nil and #md.entries(helm.zone) > 1) and my_e2.floor or nil;
            local on_ = incursion.on and incursion.zone == zd.zone;
            local mxs, mys = imgui.GetMousePos();
            for _, ip in ipairs(incursion.points(zd.zone)) do
                if (ip.x ~= nil and (not on_ or ip.phase == incursion.phase or (ip.kind == 'rally' and ip.phase == incursion.phase + 1))
                    and (fl2 == nil or ip.floor == nil or ip.floor == fl2)) then
                    local sx, sy = w2s(ip.x, ip.y);
                    local ex, ey, outside = clamp_to_edge(sx, sy, R - 4 * S);
                    if (not outside) then
                        local X, Y_ = cx + ex, cy + ey;
                        local col = { 1.0, 0.55, 0.20 };
                        local dragging = minimap._ipdrag ~= nil and minimap._ipdrag.key == ip.key;
                        marks.icon(dl, ip.kind == 'boss' and 'alert' or 'flag', X, Y_, 5.5 * S, col, dragging and 0.35 or 1);
                        if (not locked) then
                            local bc = imgui.GetCursorScreenPos and { imgui.GetCursorScreenPos() } or nil;
                            imgui.SetCursorScreenPos({ X - 8 * S, Y_ - 8 * S });
                            imgui.InvisibleButton('##ns_mm_ip_' .. ip.key, { 16 * S, 16 * S });
                            if (imgui.IsItemActive() and imgui.IsMouseDragging ~= nil and imgui.IsMouseDragging(0, 2)) then
                                minimap._ipdrag = { key = ip.key, kind = ip.kind };
                            end
                            if (imgui.IsItemHovered() and minimap._ipdrag == nil) then
                                hover, hoverd = { kind = 'incpt', p = ip, c = col }, 0;
                            end
                            if (bc ~= nil) then imgui.SetCursorScreenPos({ bc[1], bc[2] }); end
                        end
                    end
                end
            end
            -- being dragged: show it under the mouse; let go to set it there
            local dg = minimap._ipdrag;
            if (dg ~= nil) then
                if (imgui.IsMouseDown(0)) then
                    marks.icon(dl, dg.kind == 'boss' and 'alert' or 'flag', mxs, mys, 6.5 * S, { 1.0, 0.55, 0.20 }, 1);
                    hover = nil;
                else
                    local wx, wy = s2w(mxs - cx, mys - cy);
                    incursion.set_spot(zd.zone, dg.key, wx, wy, nil, fl2 or (my_e2 and my_e2.floor) or nil);
                    local g = pins.guided(zd.zone);
                    if (g ~= nil and g.inc and incursion.on) then incursion.guide_to(zd.zone, dg.key, true); end
                    minimap._ipdrag = nil;
                end
            end
        end

        -- you
        local ah = cfg('map_rotate') and (-math.pi / 2) or heading;
        marks.player(dl, cx, cy, math.cos(ah), math.sin(ah), S, lc);

        -- the big map button, top right, while the mouse is over the map
        if (not locked and (hovered or minimap._btn_hov)) then
            local bd = math.floor(20 * S);
            local c, h = theme.icon_button('##ns_mm_expand', ox + size - bd - 2, oy + 2, 'expand', bd);
            minimap._btn_hov = h;
            if (h) then theme.tip('Open the big map'); hover = nil; end
            if (c and minimap.on_expand) then minimap.on_expand(); end
        else
            minimap._btn_hov = false;
        end

        -- under the map: the zone's name on a hairline, then the nearest tracked thing
        local yb = up and (top + 1) or (oy + size + 2);
        if (cfg('map_title')) then
            local name = game.zone_name(helm.zone);
            local tw, th = imgui.CalcTextSize(name);
            marks.otext(dl, cx - tw / 2, yb + 2, name, { 0.95, 0.95, 0.97 }, 0.95);
            marks.hairline(dl, cx - math.min(size / 2 - 10, tw / 2 + 50), cx + math.min(size / 2 - 10, tw / 2 + 50), yb + th + 5, lc, 0.55);
            yb = yb + 24 * S;
        end
        -- where you are on the in-game map's grid, e.g. (K-9), and which map when the zone has several
        if (cfg('map_grid')) then
            local e = md.current(helm.zone, px, py, pz);
            local g = md.grid(e, px, py);
            local text = g and ('(' .. g .. ')') or '(-)';
            if (e ~= nil and #md.entries(helm.zone) > 1) then text = text .. '  Map ' .. md.map_no(helm.zone, e.floor); end
            local tw = imgui.CalcTextSize(text);
            marks.otext(dl, cx - tw / 2, yb, text, ACC, g and 0.95 or 0.5);
            yb = yb + 18 * S;
        end
        -- an incursion going on: its phase and count
        if (inc_on) then
            local want = incursion.need_now();
            local ph = (incursion.here(zd.zone) or { phases = {} }).phases[incursion.phase] or {};
            local txt = incursion.boss_up and ('Incursion P%d: boss %s'):fmt(incursion.phase, ph.boss or '?')
                or ('Incursion P%d: %d/%s'):fmt(incursion.phase, incursion.killed, want and tostring(want) or '?');
            local tw2 = imgui.CalcTextSize(txt);
            marks.otext(dl, cx - tw2 / 2, yb, txt, { 1.0, 0.62, 0.30 }, 1);
            yb = yb + 18 * S;
            -- its bonus objective, with the time left
            local left = incursion.bonus_left();
            if (left ~= nil) then
                local b = incursion.bonus;
                local bt = ('Bonus: %s  %d:%02d'):fmt(incursion.bonus_label(b), math.floor(left / 60), left % 60);
                local tw4 = imgui.CalcTextSize(bt);
                marks.otext(dl, cx - tw4 / 2, yb, bt, { 1.0, 0.85, 0.25 }, 1);
                yb = yb + 18 * S;
            end
        end
        -- time remaining in an instance / event (from the chat), counting down; red in the last 5 minutes
        if (tm_on) then
            local txt, left = timer.text();
            if (txt ~= nil) then
                local twt = imgui.CalcTextSize(txt);
                local col = (left <= 300) and { 1.0, 0.45, 0.45 } or { 0.85, 0.75, 1.0 };
                marks.otext(dl, cx - twt / 2, yb, txt, col, (left <= 60 and math.floor(os.clock() * 2) % 2 == 0) and 0.55 or 1);
                yb = yb + 18 * S;
            end
        end
        -- Nyzul Isle: the floor and its objective (green once it's done), what to do, the gears' rules
        for _, ln in ipairs(nyl) do
            local txt = theme.fit(ln[1], size - 6 * S);
            local twn = imgui.CalcTextSize(txt);
            marks.otext(dl, cx - twn / 2, yb, txt, ln[2], 1);
            yb = yb + 18 * S;
        end
        -- placeholders' respawn countdowns: "Leaping Lizzy PH  3:12", then "Due" in green
        for _, p in ipairs(pht) do
            local lab = (p.nm or '?') .. ' PH  ';
            local w1, w2 = imgui.CalcTextSize(lab), imgui.CalcTextSize(p.text);
            local x0 = cx - (w1 + w2) / 2;
            marks.otext(dl, x0, yb, lab, colors.ph(), 0.95);
            marks.otext(dl, x0 + w1, yb, p.text, p.due and { 0.45, 0.95, 0.55 } or { 0.98, 0.80, 0.55 }, 1);
            yb = yb + 18 * S;
        end
        -- Abyssea's lights: just the numbers, each in its light's colour, between dim bars ("120 | 0 | 40 | ...", in
        -- the game's order: pearl, ebon, golden, silvery, azure, ruby, amber), wrapped to the map's width if need be
        -- (the rows counted here size the space for the next frame)
        if (li_on) then
            local sep = ' | ';
            local sw = imgui.CalcTextSize(sep);
            local items = {};
            for _, k in ipairs(lights.ORDER) do
                local val = lights.text(k);
                items[#items + 1] = { k = k, val = val, w = imgui.CalcTextSize(val) };
            end
            local rows, row, rw, maxw = {}, {}, 0, size - 8 * S;
            for _, it in ipairs(items) do
                local add = (#row > 0 and sw or 0) + it.w;
                if (#row > 0 and rw + add > maxw) then rows[#rows + 1] = { row, rw }; row, rw = {}, 0; add = it.w; end
                row[#row + 1] = it; rw = rw + add;
            end
            if (#row > 0) then rows[#rows + 1] = { row, rw }; end
            local tipl = nil;
            for _, r in ipairs(rows) do
                local x = cx - r[2] / 2;
                for n, it in ipairs(r[1]) do
                    if (n > 1) then
                        marks.otext(dl, x, yb, sep, { 0.6, 0.6, 0.66 }, 0.6);
                        x = x + sw;
                    end
                    marks.otext(dl, x, yb, it.val, lights.COLORS[it.k], 1);
                    -- (hovered: which light it is)
                    if (mx ~= nil and mx >= x and mx <= x + it.w and my >= yb and my <= yb + 16 * S) then tipl = it.k; end
                    x = x + it.w;
                end
                yb = yb + 18 * S;
            end
            if (tipl ~= nil and hovered) then
                theme.tip(('%s light: %s'):fmt(lights.NAMES[tipl], lights.text(tipl)));
            end
            if (minimap._li_rows ~= #rows) then minimap._li_rows = #rows; end
        end
        -- a training regime here: each target and its count (a met quota in green, dimmed)
        if (reg_on) then
            for _, t in ipairs(R0.targets) do
                local done = (t.count or 0) >= (t.total or 0);
                local nm = t.family and (t.family:gsub('^%l', string.upper) .. ' family') or t.raw;
                local txt = ('%s  %d/%d'):fmt(nm, t.count or 0, t.total or 0);
                local tw3 = imgui.CalcTextSize(txt);
                marks.otext(dl, cx - tw3 / 2, yb, txt, done and { 0.45, 0.90, 0.55 } or { 0.45, 0.85, 1.0 }, done and 0.6 or 1);
                yb = yb + 18 * S;
            end
        end
        -- Vana'diel's day (a dot in its element's colour), time, and the weather when known
        if (cfg('map_vana')) then
            local v = game.vana();
            local t1 = ('%s  %02d:%02d'):fmt(v.day, v.h, v.m);
            local t2 = v.wx and ('   ' .. v.wx) or '';
            local w1 = imgui.CalcTextSize(t1);
            local w2 = (t2 ~= '') and imgui.CalcTextSize(t2) or 0;
            local dot = 10 * S;
            local x = cx - (dot + w1 + w2) / 2;
            local lh = imgui.GetTextLineHeight();
            dl:AddCircleFilled({ x + 4 * S, yb + lh / 2 + 1 }, 3.6 * S, marks.U(v.day_c, 0.95), 12);
            marks.otext(dl, x + dot, yb, t1, { 0.93, 0.92, 0.88 }, 0.95);
            if (t2 ~= '') then marks.otext(dl, x + dot + w1, yb, t2, v.wx_c, 0.95); end
            yb = yb + 18 * S;
        end
        if (cfg('map_readout')) then
            local sp = marks.push_font(marks.FONTS.small, 12);
            imgui.SetWindowFontScale(S);
            local text, c, a;
            if (nearest ~= nil and nearest.kind == 'mob') then
                local m = nearest.m;
                text = ('%s%s  %dy %s'):fmt(m.n, m.k == 'nm' and ' (NM)' or (m.ph and (' (PH ' .. m.ph .. ')') or ''),
                    math.floor(nearestd), game.compass(m.x - px, m.y - py));
                c, a = nearest.c, 0.95;
            elseif (nearest ~= nil) then
                local p, rt = nearest.p, nearest.rt;
                text = ('%s  %dy %s%s'):fmt(p.t, math.floor(nearestd), game.compass(p.x - px, p.y - py),
                    (rt and rt.s == 'stale') and ('  (seen %s ago)'):fmt(game.ago(now - rt.at)) or '');
                c, a = nearest.c, 0.95;
            else
                text = 'Nothing tracked in view';
                c, a = MUTED, 0.9;
            end
            local tw = imgui.CalcTextSize(text);
            marks.otext(dl, cx - tw / 2, yb, text, c, a);
            if (sp) then imgui.PopFont(); end
        end

        imgui.SetCursorScreenPos({ ox, top });
        imgui.Dummy({ size, size + below + gap });

        if (hover ~= nil and not locked and hovered) then
            if (hover.kind == 'helm') then marks.tip(minimap.helm_lines(hover.p, hover.s, hover.rt, hover.d), hover.c);
            elseif (hover.kind == 'pin') then marks.tip(minimap.pin_lines(hover.p, hover.d), hover.c);
            elseif (hover.kind == 'incpt') then
                marks.tip({ hover.p.label, (hover.p.own and 'Your spot' or (hover.p.grid and (hover.p.grid .. ', map ' .. (hover.p.map or 1)) or '')),
                    'Drag it to move it' }, hover.c);
            elseif (hover.kind == 'member') then
                marks.tip({ hover.m.name or '?', (hover.m.ally and 'Alliance' or 'Party') .. ('  -  %d%% HP'):fmt(hover.m.hpp or 0),
                    ('%dy away'):fmt(math.floor(hover.d)) }, hover.c);
            else marks.tip(minimap.mob_lines(hover.m, hover.d, px, py), hover.c); end
        end

        imgui.SetWindowFontScale(1);
        if (pushed) then imgui.PopFont(); end
    end
    imgui.End();
    imgui.PopStyleVar(2);

    if (minimap._dirty and not imgui.IsMouseDown(0)) then minimap._dirty = false; config.save(); end
end

-- After a reset: put it back where the settings say
function minimap.replace() minimap._place = true; end

return minimap;
