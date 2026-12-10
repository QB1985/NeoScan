-- marks.lua : markers shared by the minimap, the big map and the compass
-- (dots, diamonds, edge arrows, outlined text, the player arrow, YunaUI's pictures and fonts)
local imgui = require('imgui');
local theme = require('ui.theme');
local md    = require('core.mapdata');

local marks = {};

function marks.U(c, a) return imgui.GetColorU32({ c[1], c[2], c[3], a or c[4] or 1 }); end
function marks.RGBA(r, g, b, a) return imgui.GetColorU32({ r, g, b, a }); end
local U, RGBA = marks.U, marks.RGBA;

----------------------------------------------------------------------------------------------------
-- Pictures and fonts: NeoScan's own folder first, then YunaUI's install
----------------------------------------------------------------------------------------------------
local roots = nil;
function marks.asset(rel)
    if (roots == nil) then
        local here = addon.path:gsub('[\\/]+$', '');
        roots = { here, here .. '\\..\\yunaui', here .. '\\..\\..\\vanacore\\yunaui' };
    end
    for _, r in ipairs(roots) do
        local p = r .. '\\' .. rel;
        local f = io.open(p, 'rb');
        if (f ~= nil) then f:close(); return p; end
    end
    return nil;
end

local PICS = {};
function marks.pic(rel)
    if (PICS[rel] ~= nil) then return PICS[rel] or nil; end
    PICS[rel] = false;
    local p = marks.asset(rel);
    if (p ~= nil) then PICS[rel] = md.load_tex(p) or false; end
    return PICS[rel] or nil;
end

marks.FONTS = {};
function marks.push_font(f, size)
    if (f == nil) then return false; end
    local ok, ls = pcall(function () return f.LegacySize; end);
    if (ok and ls ~= nil) then return (pcall(imgui.PushFont, f, size)); end
    return (pcall(imgui.PushFont, f));
end

function marks.load_fonts()
    local win = (os.getenv('WINDIR') or 'C:\\Windows') .. '\\Fonts\\';
    local function add(path, px)
        if (path == nil) then return nil; end
        local f = io.open(path, 'rb');
        if (f == nil) then return nil; end
        f:close();
        local ok, ft = pcall(imgui.AddFontFromFileTTF, path, px);
        return (ok and ft) or nil;
    end
    local adv = marks.asset('fonts\\texgyreadventor-regular.otf') or marks.asset('fonts\\TeXGyreAdventor-Regular.otf');
    marks.FONTS.map   = add(adv, 14) or add(win .. 'GOTHIC.TTF', 14);
    marks.FONTS.small = add(adv, 12) or add(win .. 'GOTHIC.TTF', 12) or marks.FONTS.map;
end

----------------------------------------------------------------------------------------------------
-- Drawing
----------------------------------------------------------------------------------------------------
-- Text with a dark outline all round
function marks.otext(dl, x, y, str, c, a)
    a = a or 1;
    local k = RGBA(0, 0, 0, 0.8 * a);
    dl:AddText({ x + 1, y + 1 }, k, str); dl:AddText({ x - 1, y + 1 }, k, str);
    dl:AddText({ x + 1, y - 1 }, k, str); dl:AddText({ x - 1, y - 1 }, k, str);
    dl:AddText({ x, y }, U(c, a), str);
end

function marks.hairline(dl, x0, x1, y, c, a)
    local mid = (x0 + x1) / 2;
    local clear, full = U(c, 0), U(c, a);
    dl:AddRectFilledMultiColor({ x0, y }, { mid, y + 1 }, clear, full, full, clear);
    dl:AddRectFilledMultiColor({ mid, y }, { x1, y + 1 }, full, clear, clear, full);
end

function marks.dot(dl, X, Y_, r, c, a)
    dl:AddCircleFilled({ X, Y_ }, r + 1.2, RGBA(0, 0, 0, 0.85 * a), 12);
    dl:AddCircleFilled({ X, Y_ }, r, U(c, a), 12);
end

-- Diamonds, from triangles and lines (every ImGui build has those)
function marks.quad_line(dl, r, X, Y_, col, th)
    local p = { { X, Y_ - r }, { X + r, Y_ }, { X, Y_ + r }, { X - r, Y_ } };
    for k = 1, 4 do dl:AddLine(p[k], p[k % 4 + 1], col, th); end
end
function marks.quad_fill(dl, r, X, Y_, col)
    dl:AddTriangleFilled({ X, Y_ - r }, { X + r, Y_ }, { X - r, Y_ }, col);
    dl:AddTriangleFilled({ X - r, Y_ }, { X + r, Y_ }, { X, Y_ + r }, col);
end
function marks.diamond(dl, X, Y_, r, c, a, filled)
    if (filled) then
        marks.quad_fill(dl, r + 1.5, X, Y_, RGBA(0, 0, 0, 0.85 * a));
        marks.quad_fill(dl, r, X, Y_, U(c, a));
    else
        marks.quad_line(dl, r, X, Y_, RGBA(0, 0, 0, 0.7 * a), 3);
        marks.quad_line(dl, r, X, Y_, U(c, a), 1.6);
    end
end

-- A tracked mob: live = filled with a white edge (a pulsing ring for NMs and placeholders), else hollow
function marks.mob(dl, X, Y_, s, c, a, live, special, t)
    if (live) then
        if (special) then
            local ph = (t * 1.3) % 1;
            dl:AddCircle({ X, Y_ }, (6 + ph * 12) * s, U(c, 0.8 * (1 - ph)), 24, 2);
        end
        marks.diamond(dl, X, Y_, 5 * s, c, 1, true);
        marks.quad_line(dl, 8 * s, X, Y_, RGBA(1, 1, 1, 0.85), 1.3);
    else
        marks.diamond(dl, X, Y_, 4.5 * s, c, a, false);
    end
end

-- A HELM point by state
function marks.helm(dl, X, Y_, s, c, state, t)
    if (state == 'active') then
        local ph = (t * 1.1) % 1;
        dl:AddCircle({ X, Y_ }, (5 + ph * 11) * s, U(c, 0.75 * (1 - ph)), 24, 2);
        marks.dot(dl, X, Y_, 3.6 * s, c, 1);
        dl:AddCircle({ X, Y_ }, 7.1 * s, RGBA(1, 1, 1, 0.95), 16, 1.6);
    elseif (state == 'stale') then
        marks.dot(dl, X, Y_, 3.2 * s, c, 0.6);
        dl:AddCircle({ X, Y_ }, 6 * s, U(c, 0.5), 16, 1.2);
    elseif (state == 'gone') then
        marks.dot(dl, X, Y_, 2.2 * s, c, 0.35);
    else
        dl:AddCircle({ X, Y_ }, 3 * s, RGBA(0, 0, 0, 0.6), 12, 2.5);
        dl:AddCircle({ X, Y_ }, 3 * s, U(c, 0.7), 12, 1.2);
    end
end

-- A party / alliance member: a ringed dot
function marks.member(dl, X, Y_, s, c)
    dl:AddCircleFilled({ X, Y_ }, 4.6 * s, RGBA(0, 0, 0, 0.85), 16);
    dl:AddCircleFilled({ X, Y_ }, 3.6 * s, U(c, 1), 16);
    dl:AddCircle({ X, Y_ }, 6 * s, RGBA(1, 1, 1, 0.7), 16, 1.2);
end

-- An arrow on an edge pointing at something off the map, with its distance
function marks.edge_arrow(dl, X, Y_, ex, ey, c, a, filled, dist, s)
    s = s or 1;
    local len = math.sqrt(ex * ex + ey * ey);
    if (len == 0) then return; end
    local ux, uy = ex / len, ey / len;
    local tipx, tipy = X + ux * 3 * s, Y_ + uy * 3 * s;
    local bx, by = X - ux * 7.5 * s, Y_ - uy * 7.5 * s;
    local p1, p2, p3 = { tipx, tipy }, { bx - uy * 5.2 * s, by + ux * 5.2 * s }, { bx + uy * 5.2 * s, by - ux * 5.2 * s };
    if (filled) then
        dl:AddTriangleFilled(p1, p2, p3, U(c, a));
        dl:AddTriangle(p1, p2, p3, RGBA(0, 0, 0, 0.8 * a), 1);
    else
        dl:AddTriangle(p1, p2, p3, U(c, a), 1.4);
    end
    if (dist ~= nil) then
        local lbl = ('%d'):fmt(math.floor(dist));
        local lw, lh = imgui.CalcTextSize(lbl);
        marks.otext(dl, X - ux * 20 * s - lw / 2, Y_ - uy * 20 * s - lh / 2, lbl, c, a);
    end
end

-- The player: YunaUI's arrow picture in the line colour, or a pink arrow with a white edge.
-- (fx, fy) is the facing on screen.
function marks.player(dl, cx, cy, fx, fy, s, col)
    s = s or 1;
    local t = marks.pic('images\\map_arrow.png');
    if (t ~= nil) then
        local h = 9.5 * s;
        local rx, ry = -fy, fx;
        local ok = pcall(function ()
            dl:AddImageQuad(t.ptr,
                { cx + (fx - rx) * h, cy + (fy - ry) * h }, { cx + (fx + rx) * h, cy + (fy + ry) * h },
                { cx + (-fx + rx) * h, cy + (-fy + ry) * h }, { cx + (-fx - rx) * h, cy + (-fy - ry) * h },
                { 0, 0 }, { 1, 0 }, { 1, 1 }, { 0, 1 }, U(col or { 1, 0.55, 0.78 }, 1));
        end);
        if (ok) then return; end
    end
    local k = 7 * s;
    local tip_ = { cx + fx * k, cy + fy * k };
    local l = { cx - fx * k * 0.7 - fy * k * 0.65, cy - fy * k * 0.7 + fx * k * 0.65 };
    local r = { cx - fx * k * 0.7 + fy * k * 0.65, cy - fy * k * 0.7 - fx * k * 0.65 };
    local back = { cx - fx * k * 0.35, cy - fy * k * 0.35 };
    local pk = RGBA(1.0, 0.36, 0.62, 1);
    dl:AddTriangleFilled(tip_, r, back, pk);
    dl:AddTriangleFilled(tip_, back, l, pk);
    local wc = RGBA(1, 1, 1, 1);
    dl:AddLine(tip_, l, wc, 1.2); dl:AddLine(l, back, wc, 1.2); dl:AddLine(back, r, wc, 1.2); dl:AddLine(r, tip_, wc, 1.2);
end

-- A tooltip: the first line in the marker's colour, the rest softer
-- marks.tip_at = { x, y }: show the next tooltips there (the big map's controller crosshair) instead of at the mouse
marks.tip_at = nil;
function marks.tip(lines, first_col)
    if (marks.tip_at ~= nil) then imgui.SetNextWindowPos({ marks.tip_at[1] + 18, marks.tip_at[2] + 18 }, ImGuiCond_Always); end
    if (not theme.begin_tip()) then imgui.SetTooltip(theme.safe(table.concat(lines, '\n'))); return; end
    for i, l in ipairs(lines) do
        local c = (i == 1) and (first_col or { 1, 1, 1 }) or { 0.80, 0.79, 0.88, 0.85 };
        imgui.TextColored({ c[1], c[2], c[3], c[4] or 1 }, theme.safe(l));
    end
    theme.end_tip();
end

-- A colour from a name (habitat areas): the same name always gets the same hue
function marks.hue(name)
    -- the same colour as the mob's markers (its own, or its zone colour)
    if (name ~= nil) then
        local okc, c = pcall(function ()
            local own = require('core.zonedata').color(name);
            if (own ~= nil) then return { own[1], own[2], own[3], 1 }; end
            return require('core.colors').auto(name);
        end);
        if (okc and c ~= nil) then return c; end
    end
    local h = 0;
    for i = 1, #name do h = (h * 31 + name:byte(i)) % 360; end
    local s, v = 0.62, 1.0;
    local c = v * s;
    local hp = h / 60;
    local x = c * (1 - math.abs(hp % 2 - 1));
    local r, g, b = 0, 0, 0;
    if (hp < 1) then r, g = c, x elseif (hp < 2) then r, g = x, c elseif (hp < 3) then g, b = c, x
    elseif (hp < 4) then g, b = x, c elseif (hp < 5) then r, b = x, c else r, b = c, x end
    local m = v - c;
    return { r + m, g + m, b + m, 1 };
end

-- A pin's icon, centred on x, y, about r across the middle: 'star', 'flag', 'diamond', 'circle',
-- 'triangle', 'cross', 'house', 'alert'. A dark outline first so it reads on any map.
local function icon_shape(dl, kind, x, y, r, col, grow)
    local g = grow or 0;
    if (kind == 'star') then
        local pts = {};
        for i = 0, 9 do
            local ang = -math.pi / 2 + i * math.pi / 5;
            local rr = ((i % 2 == 0) and r or r * 0.45) + g;
            pts[#pts + 1] = { x + math.cos(ang) * rr, y + math.sin(ang) * rr };
        end
        -- a star as five triangles round a pentagon (convex pieces)
        for i = 0, 4 do
            local a, b, c = pts[i * 2 + 1], pts[(i * 2 + 1) % 10 + 1], pts[(i * 2 + 9) % 10 + 1];
            dl:AddTriangleFilled(a, b, c, col);
        end
        dl:AddTriangleFilled(pts[2], pts[4], pts[6], col);
        dl:AddTriangleFilled(pts[2], pts[6], pts[8], col);
        dl:AddTriangleFilled(pts[2], pts[8], pts[10], col);
    elseif (kind == 'flag') then
        dl:AddRectFilled({ x - r * 0.55 - g, y - r - g }, { x - r * 0.30 + g, y + r + g }, col);
        dl:AddTriangleFilled({ x - r * 0.35 - g, y - r - g * 1.5 }, { x + r + g * 2, y - r * 0.45 }, { x - r * 0.35 - g, y + r * 0.1 + g * 1.5 }, col);
    elseif (kind == 'diamond') then
        local rr = r + g;
        dl:AddQuadFilled({ x, y - rr }, { x + rr * 0.8, y }, { x, y + rr }, { x - rr * 0.8, y }, col);
    elseif (kind == 'circle') then
        dl:AddCircleFilled({ x, y }, r * 0.8 + g, col, 20);
    elseif (kind == 'triangle') then
        local rr = r + g;
        dl:AddTriangleFilled({ x, y - rr }, { x + rr * 0.95, y + rr * 0.75 }, { x - rr * 0.95, y + rr * 0.75 }, col);
    elseif (kind == 'cross') then
        local t = r * 0.32 + g;
        dl:AddRectFilled({ x - r - g, y - t }, { x + r + g, y + t }, col);
        dl:AddRectFilled({ x - t, y - r - g }, { x + t, y + r + g }, col);
    elseif (kind == 'house') then
        dl:AddTriangleFilled({ x, y - r - g }, { x + r + g, y - r * 0.05 }, { x - r - g, y - r * 0.05 }, col);
        dl:AddRectFilled({ x - r * 0.7 - g, y - r * 0.1 }, { x + r * 0.7 + g, y + r + g }, col);
    else -- 'alert': a ring with an exclamation mark
        dl:AddCircleFilled({ x, y }, r + g, col, 20);
    end
end

function marks.icon(dl, kind, x, y, r, c, a)
    a = a or 1;
    icon_shape(dl, kind, x, y, r, RGBA(0, 0, 0, 0.85 * a), 1.6);
    icon_shape(dl, kind, x, y, r, U(c, a), 0);
    if (kind == 'alert') then
        local k = RGBA(0.05, 0.05, 0.08, a);
        dl:AddRectFilled({ x - r * 0.13, y - r * 0.6 }, { x + r * 0.13, y + r * 0.15 }, k);
        dl:AddCircleFilled({ x, y + r * 0.45 }, r * 0.15, k, 8);
    elseif (kind == 'circle') then
        dl:AddCircleFilled({ x, y }, r * 0.28, RGBA(0.05, 0.05, 0.08, 0.8 * a), 12);
    end
end

-- A small arrow by a marker: above you (pointing up) or below (down)
function marks.level(dl, x, y, lv, s, c)
    s = s or 1;
    local r = 3.4 * s;
    local col = marks.U(c or { 1, 1, 1 }, 0.95);
    local sh = marks.RGBA(0, 0, 0, 0.75);
    if (lv > 0) then
        dl:AddTriangleFilled({ x - r - 1, y + r * 0.6 + 1 }, { x + r + 1, y + r * 0.6 + 1 }, { x, y - r - 1 }, sh);
        dl:AddTriangleFilled({ x - r, y + r * 0.6 }, { x + r, y + r * 0.6 }, { x, y - r }, col);
    else
        dl:AddTriangleFilled({ x - r - 1, y - r * 0.6 - 1 }, { x + r + 1, y - r * 0.6 - 1 }, { x, y + r + 1 }, sh);
        dl:AddTriangleFilled({ x - r, y - r * 0.6 }, { x + r, y - r * 0.6 }, { x, y + r }, col);
    end
end

----------------------------------------------------------------------------------------------------
-- The marker over a tracked mob's head: its shape (Settings > Over the game > Marker shape)
----------------------------------------------------------------------------------------------------
marks.SHAPES = {
    { 'arrow',    'Arrow' },
    { 'chevron',  'Chevron' },
    { 'diamond',  'Diamond' },
    { 'circle',   'Circle' },
    { 'square',   'Square' },
    { 'star',     'Star' },
    { 'triangle', 'Triangle' },
    { 'cross',    'Cross' },
};

-- Each shape's outline around its centre, for a size of 1 (about 8 px at size 1.0); drawn as a fan from the
-- centre, so a shape only needs to be seen whole from its middle (the star and the cross are)
local SHAPE_PTS = {};
do
    SHAPE_PTS.arrow    = { { -1, -0.85 }, { 1, -0.85 }, { 0, 0.9 } };
    SHAPE_PTS.chevron  = { { -1, -0.9 }, { 0, 0.05 }, { 1, -0.9 }, { 1, -0.2 }, { 0, 0.9 }, { -1, -0.2 } };
    SHAPE_PTS.diamond  = { { 0, -1 }, { 0.8, 0 }, { 0, 1 }, { -0.8, 0 } };
    SHAPE_PTS.square   = { { -0.75, -0.75 }, { 0.75, -0.75 }, { 0.75, 0.75 }, { -0.75, 0.75 } };
    SHAPE_PTS.triangle = { { 0, -0.95 }, { 1, 0.8 }, { -1, 0.8 } };
    SHAPE_PTS.cross    = { { -0.3, -1 }, { 0.3, -1 }, { 0.3, -0.3 }, { 1, -0.3 }, { 1, 0.3 }, { 0.3, 0.3 }, { 0.3, 1 },
                           { -0.3, 1 }, { -0.3, 0.3 }, { -1, 0.3 }, { -1, -0.3 }, { -0.3, -0.3 } };
    local st = {};
    for k = 0, 9 do
        local a = -math.pi / 2 + k * math.pi / 5;
        local r = (k % 2 == 0) and 1.05 or 0.45;
        st[#st + 1] = { math.cos(a) * r, math.sin(a) * r };
    end
    SHAPE_PTS.star = st;
end

-- The marker's shape at x, y: a dark edge, its colour, then a white rim. r = half its size in pixels.
-- (the chevron's middle isn't inside it: it's drawn as two bars)
function marks.target_shape(dl, shape, x, y, r, c, a)
    a = a or 1;
    local fill, rim, dark = U(c, 0.95 * a), RGBA(1, 1, 1, 0.9 * a), RGBA(0, 0, 0, 0.8 * a);
    if (shape == 'circle') then
        dl:AddCircleFilled({ x, y }, r * 0.85 + 1.5, dark, 20);
        dl:AddCircleFilled({ x, y }, r * 0.85, fill, 20);
        dl:AddCircle({ x, y }, r * 0.85, rim, 20, 1.4);
        return;
    end
    local P = SHAPE_PTS[shape] or SHAPE_PTS.arrow;
    local function at(p, grow) return { x + p[1] * (r + grow), y + p[2] * (r + grow) }; end
    local function fan(grow, col)
        if (shape == 'chevron') then
            -- two bars: left (pts 1,2,5,6) and right (2,3,4,5)
            local q = {};
            for i, p in ipairs(P) do q[i] = at(p, grow); end
            dl:AddTriangleFilled(q[1], q[2], q[5], col); dl:AddTriangleFilled(q[1], q[5], q[6], col);
            dl:AddTriangleFilled(q[2], q[3], q[4], col); dl:AddTriangleFilled(q[2], q[4], q[5], col);
            return;
        end
        local c0 = { x, y };
        for i = 1, #P do dl:AddTriangleFilled(c0, at(P[i], grow), at(P[i % #P + 1], grow), col); end
    end
    fan(1.6, dark);
    fan(0, fill);
    for i = 1, #P do dl:AddLine(at(P[i], 0), at(P[i % #P + 1], 0), rim, 1.4); end
end

return marks;
