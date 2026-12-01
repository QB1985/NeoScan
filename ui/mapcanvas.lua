-- mapcanvas.lua : a zone map in a rectangle - the in-game map picture (or YunaUI's line art) with a
-- view that can be panned and zoomed. Used by the big map.
--
-- view = { cx =, cy = (the world point in the middle), zoom = (pixels per yalm) }
local imgui  = require('imgui');
local config = require('configs.config');
local md     = require('core.mapdata');
local marks  = require('ui.marks');

local canvas = {};
local U, RGBA = marks.U, marks.RGBA;

-- How many yalms the whole 512-pixel map picture covers
function canvas.extent(e)
    local k = e and math.abs(e.scale) / 5 or 0;
    if (k <= 0) then return 600; end
    return 512 / k;
end

-- A view that shows the whole map in a w x h rectangle
function canvas.fit(e, w, h)
    if (e == nil) then return { cx = 0, cy = 0, zoom = math.min(w, h) / 600 }; end
    local x0, y0 = md.from_uv(e, 0, 0);
    local x1, y1 = md.from_uv(e, 1, 1);
    return { cx = (x0 + x1) / 2, cy = (y0 + y1) / 2, zoom = math.min(w, h) / canvas.extent(e) };
end

-- World -> screen and back for a rectangle and view
function canvas.xf(x0, y0, w, h, view)
    local mx, my = x0 + w / 2, y0 + h / 2;
    local z = view.zoom;
    local function w2s(x, y) return mx + (x - view.cx) * z, my - (y - view.cy) * z; end
    local function s2w(sx, sy) return view.cx + (sx - mx) / z, view.cy - (sy - my) / z; end
    return w2s, s2w;
end

-- Zoom by a factor round a screen point (the mouse), keeping that point still
function canvas.zoom_at(view, x0, y0, w, h, sx, sy, f)
    local _, s2w = canvas.xf(x0, y0, w, h, view);
    local wx, wy = s2w(sx, sy);
    view.zoom = math.max(0.15, math.min(40, view.zoom * f));
    local mx, my = x0 + w / 2, y0 + h / 2;
    view.cx = wx - (sx - mx) / view.zoom;
    view.cy = wy + (sy - my) / view.zoom;
end

-- Draws the map in the rectangle (clipped). opts: { bg = 'game'|'lines', lines = bool, names = bool, line_col = {} }
-- Returns w2s, s2w, and whether the in-game picture was used.
function canvas.draw(dl, x0, y0, w, h, e, view, opts)
    opts = opts or {};
    local w2s, s2w = canvas.xf(x0, y0, w, h, view);
    dl:PushClipRect({ x0, y0 }, { x0 + w, y0 + h }, true);

    local game = nil;
    if (e ~= nil and opts.bg ~= 'lines') then game = md.game_pic(e); end
    -- backdrop: parchment under the in-game map, dark violet under line art
    if (game ~= nil) then
        dl:AddRectFilled({ x0, y0 }, { x0 + w, y0 + h }, RGBA(0.20, 0.17, 0.12, 1));
    else
        dl:AddRectFilled({ x0, y0 }, { x0 + w, y0 + h }, RGBA(0.055, 0.052, 0.072, 0.96));
        -- a faint grid every 50 yalms so an empty map still reads as a map
        local gx0, gy1 = s2w(x0, y0);
        local gx1, gy0 = s2w(x0 + w, y0 + h);
        local step = 50;
        if (view.zoom * step >= 14) then
            for gx = math.floor(gx0 / step) * step, gx1, step do
                local sx = w2s(gx, 0);
                dl:AddLine({ sx, y0 }, { sx, y0 + h }, RGBA(1, 1, 1, 0.035), 1);
            end
            for gy = math.floor(gy0 / step) * step, gy1, step do
                local _, sy = w2s(0, gy);
                dl:AddLine({ x0, sy }, { x0 + w, sy }, RGBA(1, 1, 1, 0.035), 1);
            end
        end
    end

    if (e ~= nil) then
        local ax, ay = md.from_uv(e, 0, 0);
        local bx, by = md.from_uv(e, 1, 1);
        local p0x, p0y = w2s(ax, ay);
        local p1x, p1y = w2s(bx, by);
        if (game ~= nil) then
            local flip = (game.bottom_up == true) ~= (config.get('map_flip') == true);
            local uv0, uv1 = flip and { 0, 1 } or { 0, 0 }, flip and { 1, 0 } or { 1, 1 };
            dl:AddImage(game.ptr, { p0x, p0y }, { p1x, p1y }, uv0, uv1, RGBA(1, 1, 1, 1));
        end
        local pics = md.pics(e);
        local lc = opts.line_col or { 1, 0.55, 0.78 };
        if (pics ~= nil and pics.lines ~= nil and (game == nil or opts.lines)) then
            local a = (game == nil) and 0.75 or 0.55;
            dl:AddImage(pics.lines.ptr, { p0x + 1, p0y + 1 }, { p1x + 1, p1y + 1 }, { 0, 0 }, { 1, 1 }, RGBA(0, 0, 0, a * 0.8));
            dl:AddImage(pics.lines.ptr, { p0x, p0y }, { p1x, p1y }, { 0, 0 }, { 1, 1 }, U(lc, a));
            if (opts.names and pics.names ~= nil and game == nil) then
                dl:AddImage(pics.names.ptr, { p0x, p0y }, { p1x, p1y }, { 0, 0 }, { 1, 1 }, RGBA(lc[1] * 0.75, lc[2] * 0.75, lc[3] * 0.75, a));
            end
        end
    end
    return w2s, s2w, game ~= nil;
end

function canvas.done(dl) dl:PopClipRect(); end

-- A habitat (see habitat.shape): the triangles filled, the outline drawn, close marks that make no
-- triangle joined by a thinner line, and the marks themselves when asked
function canvas.area(dl, w2s, shape, pts, c, fill_a, line_a, dots)
    -- rounded: the spline outline, and its fill when it could be cut up (else the usual fill under it)
    local sm = shape and shape.smooth;
    if (sm ~= nil and require('configs.config').get('habitat_round') ~= false) then
        local fc = U(c, fill_a);
        for _, t in ipairs(sm.tris or shape.tris) do
            local ax, ay = w2s(t[1][1], t[1][2]);
            local bx, by = w2s(t[2][1], t[2][2]);
            local cx, cy = w2s(t[3][1], t[3][2]);
            dl:AddTriangleFilled({ ax, ay }, { bx, by }, { cx, cy }, fc);
        end
        local lc = U(c, line_a);
        for _, C in ipairs(sm.loops) do
            local n = #C;
            local px, py = w2s(C[n][1], C[n][2]);
            for i = 1, n do
                local x, y = w2s(C[i][1], C[i][2]);
                dl:AddLine({ px, py }, { x, y }, lc, 2);
                px, py = x, y;
            end
        end
        local lc2 = U(c, line_a * 0.7);
        for _, e in ipairs(shape.lines) do
            local ax, ay = w2s(e[1][1], e[1][2]);
            local bx, by = w2s(e[2][1], e[2][2]);
            dl:AddLine({ ax, ay }, { bx, by }, lc2, 1.4);
        end
        shape = nil;    -- (drawn)
    end
    if (shape ~= nil) then
        local fc = U(c, fill_a);
        for _, t in ipairs(shape.tris) do
            local ax, ay = w2s(t[1][1], t[1][2]);
            local bx, by = w2s(t[2][1], t[2][2]);
            local cx, cy = w2s(t[3][1], t[3][2]);
            dl:AddTriangleFilled({ ax, ay }, { bx, by }, { cx, cy }, fc);
        end
        local lc = U(c, line_a);
        for _, e in ipairs(shape.edges) do
            local ax, ay = w2s(e[1][1], e[1][2]);
            local bx, by = w2s(e[2][1], e[2][2]);
            dl:AddLine({ ax, ay }, { bx, by }, lc, 2);
        end
        local lc2 = U(c, line_a * 0.7);
        for _, e in ipairs(shape.lines) do
            local ax, ay = w2s(e[1][1], e[1][2]);
            local bx, by = w2s(e[2][1], e[2][2]);
            dl:AddLine({ ax, ay }, { bx, by }, lc2, 1.4);
        end
    end
    if (dots and pts ~= nil) then
        for _, p in ipairs(pts) do
            local x, y = w2s(p[1], p[2]);
            dl:AddCircleFilled({ x, y }, 2.6, RGBA(0, 0, 0, 0.7), 8);
            dl:AddCircleFilled({ x, y }, 1.8, U(c, 0.95), 8);
        end
    end
end

return canvas;
