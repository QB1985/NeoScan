-- nav.lua : walkable paths, from the zone's navigation mesh.
--
-- The meshes are LandSandBoat's (github.com/LandSandBoat/xiNavmeshes, GPL-2.0, made with Recast), turned
-- into a small polygon graph per zone by NeoScan's tools: config\addons\neoscan\navmesh\<zoneId>.nsn
--
--   'NSNV', version 3, vertex count, polygon count, polygon-vertex count, link count, scale, index size
--   vertices   int16 x, y, z  (/ scale)           (the mesh's space: x = east, y = -height, z = -north)
--   polygons   index arrays: where each polygon's vertices start (+1 at the end), the vertex list,
--              where each polygon's links start (+1)
--   links      { uint32 to; int16 a[3]; int16 b[3] }   the edge crossed into the next polygon (a = left)
--
-- A path: the polygons under you and under the end (A* over the polygons, through the middle of the
-- edges between them), then pulled tight round the corners (the funnel, as Detour does it).
local ffi = require('ffi');
local zd  = require('core.zonedata');

pcall(ffi.cdef, [[
    typedef struct { char magic[4]; uint32_t version, nv, np, npv, nl; float scale; uint32_t iw; } nsn_head_t;
    typedef struct { uint32_t to; int16_t a[3]; int16_t b[3]; } nsn_link_t;
]]);

local nav = {
    zone = nil,     -- the zone loaded
    mesh = nil,     -- nil: none loaded; false: none for this zone
    why = nil,      -- why there isn't one
    sign = nil,     -- { n = north's sign, h = height's sign } worked out from where you stand
};

local CELL = 8;     -- yalms: the grid that finds the polygon under a point

function nav.dir() return zd.root() .. 'navmesh\\'; end

-- Load a zone's mesh (once); false when there isn't one
function nav.load(zid)
    if (nav.zone == zid and nav.mesh ~= nil) then return nav.mesh; end
    nav.zone, nav.mesh, nav.sign, nav.why = zid, false, nil, nil;
    local f = io.open(nav.dir() .. tostring(zid) .. '.nsn', 'rb');
    if (f == nil) then nav.why = 'no navigation mesh for this zone (' .. nav.dir() .. zid .. '.nsn)'; return false; end
    local data = f:read('*a');
    f:close();
    if (data == nil or #data < 32 or data:sub(1, 4) ~= 'NSNV') then nav.why = 'the navigation mesh file is not one NeoScan can read'; return false; end

    local buf = ffi.new('uint8_t[?]', #data);
    ffi.copy(buf, data, #data);
    local h = ffi.cast('nsn_head_t*', buf);
    if (h.version ~= 3) then nav.why = 'the navigation mesh is an older version'; return false; end
    local nv, np, npv, nl = tonumber(h.nv), tonumber(h.np), tonumber(h.npv), tonumber(h.nl);
    local scale, iw = tonumber(h.scale), tonumber(h.iw);
    local o = 32;
    local V = ffi.cast('int16_t*', buf + o); o = o + nv * 6;
    o = math.floor((o + 3) / 4) * 4;
    local ity = (iw == 2) and 'uint16_t*' or 'uint32_t*';
    local PVS = ffi.cast(ity, buf + o); o = o + (np + 1) * iw;
    local PV  = ffi.cast(ity, buf + o); o = o + npv * iw;
    local LST = ffi.cast(ity, buf + o); o = o + (np + 1) * iw;
    o = math.floor((o + 3) / 4) * 4;
    local L = ffi.cast('nsn_link_t*', buf + o);
    if (o + nl * 16 ~= #data) then nav.why = 'the navigation mesh file looks damaged'; return false; end

    local inv = 1 / scale;
    -- each polygon's middle (x, y, z) and the grid of polygons by where they lie
    local C = ffi.new('float[?]', np * 3);
    local grid = {};
    for i = 0, np - 1 do
        local s, e = PVS[i], PVS[i + 1];
        local sx, sy, sz = 0, 0, 0;
        local x0, x1, z0, z1 = 1e9, -1e9, 1e9, -1e9;
        for k = s, e - 1 do
            local v = PV[k];
            local x, y, z = V[v * 3] * inv, V[v * 3 + 1] * inv, V[v * 3 + 2] * inv;
            sx, sy, sz = sx + x, sy + y, sz + z;
            if (x < x0) then x0 = x; end
            if (x > x1) then x1 = x; end
            if (z < z0) then z0 = z; end
            if (z > z1) then z1 = z; end
        end
        local n = e - s;
        C[i * 3], C[i * 3 + 1], C[i * 3 + 2] = sx / n, sy / n, sz / n;
        for gx = math.floor(x0 / CELL), math.floor(x1 / CELL) do
            for gz = math.floor(z0 / CELL), math.floor(z1 / CELL) do
                local key = gx * 4096 + gz;
                local cell = grid[key];
                if (cell == nil) then cell = {}; grid[key] = cell; end
                cell[#cell + 1] = i;
            end
        end
    end

    nav.mesh = {
        buf = buf, V = V, PVS = PVS, PV = PV, LST = LST, L = L, C = C, np = np, inv = inv, grid = grid,
        -- A* scratch (stamped, so nothing needs clearing between searches)
        g = ffi.new('double[?]', np), from = ffi.new('int32_t[?]', np), via = ffi.new('int32_t[?]', np),
        stamp = ffi.new('uint32_t[?]', np), closed = ffi.new('uint32_t[?]', np), run = 0,
    };
    return nav.mesh;
end

-- Is (x, z) inside polygon i (seen from above)?
local function inside(m, i, x, z)
    local s, e = m.PVS[i], m.PVS[i + 1];
    local V, PV, inv = m.V, m.PV, m.inv;
    local c = false;
    local j = e - 1;
    for k = s, e - 1 do
        local a, b = PV[k], PV[j];
        local az, bz = V[a * 3 + 2] * inv, V[b * 3 + 2] * inv;
        if ((az > z) ~= (bz > z)) then
            local ax, bx = V[a * 3] * inv, V[b * 3] * inv;
            if (x < ax + (z - az) * (bx - ax) / (bz - az)) then c = not c; end
        end
        j = k;
    end
    return c;
end

-- The polygon under a point in the mesh's space (y: the height to match, or nil for any). Within
-- `reach` yalms of height; when none is under it, the nearest polygon middle close by.
function nav.find(m, x, y, z, reach)
    reach = reach or 6;
    local key = math.floor(x / CELL) * 4096 + math.floor(z / CELL);
    local cell = m.grid[key];
    local best, bd = nil, math.huge;
    if (cell ~= nil) then
        for _, i in ipairs(cell) do
            if (inside(m, i, x, z)) then
                local d = (y == nil) and 0 or math.abs(m.C[i * 3 + 1] - y);
                if (d < bd) then best, bd = i, d; end
            end
        end
    end
    if (best ~= nil and (y == nil or bd <= reach)) then return best, 0; end
    -- nothing right under it: the nearest polygon middle in the cells round about
    local gx, gz = math.floor(x / CELL), math.floor(z / CELL);
    best, bd = nil, math.huge;
    for dx = -1, 1 do
        for dz = -1, 1 do
            local c2 = m.grid[(gx + dx) * 4096 + (gz + dz)];
            if (c2 ~= nil) then
                for _, i in ipairs(c2) do
                    local cx, cy, cz = m.C[i * 3], m.C[i * 3 + 1], m.C[i * 3 + 2];
                    local d = (cx - x) ^ 2 + (cz - z) ^ 2 + ((y ~= nil) and (cy - y) ^ 2 or 0);
                    if (d < bd) then best, bd = i, d; end
                end
            end
        end
    end
    if (best ~= nil and bd <= (CELL * 1.5) ^ 2) then return best, math.sqrt(bd); end
    return nil;
end

-- The game's east / north / height into the mesh's space, with the signs worked out from where you stand
function nav.to_mesh(x, y, h)
    local s = nav.sign or { n = -1, h = -1 };
    return x, h * s.h, y * s.n;
end
function nav.from_mesh(mx, my, mz)
    local s = nav.sign or { n = -1, h = -1 };
    return mx, mz * s.n, my * s.h;     -- east, north, height
end

-- Which way north and height run in the mesh: try each until where you stand lands on the mesh.
-- (LandSandBoat's own conversion is x, -y, -z, so that's tried first.)
function nav.calibrate(m, x, y, h)
    if (nav.sign ~= nil) then return true; end
    for _, s in ipairs({ { n = -1, h = -1 }, { n = -1, h = 1 }, { n = 1, h = -1 }, { n = 1, h = 1 } }) do
        local mx, my, mz = x, h * s.h, y * s.n;
        local key = math.floor(mx / CELL) * 4096 + math.floor(mz / CELL);
        local cell = m.grid[key];
        if (cell ~= nil) then
            for _, i in ipairs(cell) do
                if (inside(m, i, mx, mz) and math.abs(m.C[i * 3 + 1] - my) < 4) then
                    nav.sign = s;
                    return true;
                end
            end
        end
    end
    return false;
end

-- A* over the polygons: from a to b; returns the list of link indices crossed, or nil
local function astar(m, a, b)
    m.run = m.run + 1;
    local run = m.run;
    local C, LST, L, inv = m.C, m.LST, m.L, m.inv;
    local g, from, via, stamp, closed = m.g, m.from, m.via, m.stamp, m.closed;
    local bx, by, bz = C[b * 3], C[b * 3 + 1], C[b * 3 + 2];
    local function hcost(i)
        local dx, dy, dz = C[i * 3] - bx, C[i * 3 + 1] - by, C[i * 3 + 2] - bz;
        return math.sqrt(dx * dx + dy * dy + dz * dz);
    end
    -- a binary heap of { f, polygon }
    local hf, hi, hn = {}, {}, 0;
    local function push(f, i)
        hn = hn + 1;
        local k = hn;
        while (k > 1) do
            local p = math.floor(k / 2);
            if (hf[p] <= f) then break; end
            hf[k], hi[k] = hf[p], hi[p];
            k = p;
        end
        hf[k], hi[k] = f, i;
    end
    local function pop()
        local rf, ri = hf[1], hi[1];
        local lf, li = hf[hn], hi[hn];
        hf[hn], hi[hn] = nil, nil;
        hn = hn - 1;
        if (hn > 0) then
            local k = 1;
            while (true) do
                local c = k * 2;
                if (c > hn) then break; end
                if (c < hn and hf[c + 1] < hf[c]) then c = c + 1; end
                if (hf[c] >= lf) then break; end
                hf[k], hi[k] = hf[c], hi[c];
                k = c;
            end
            hf[k], hi[k] = lf, li;
        end
        return rf, ri;
    end

    stamp[a], g[a], from[a], via[a] = run, 0, -1, -1;
    push(hcost(a), a);
    local expanded = 0;
    while (hn > 0) do
        local _, u = pop();
        if (u == b) then break; end
        if (closed[u] ~= run) then
            closed[u] = run;
            expanded = expanded + 1;
            if (expanded > 200000) then return nil; end
            local ux, uy, uz = C[u * 3], C[u * 3 + 1], C[u * 3 + 2];
            for k = LST[u], LST[u + 1] - 1 do
                local l = L[k];
                local v = l.to;
                if (closed[v] ~= run) then
                    local mx = (l.a[0] + l.b[0]) * 0.5 * inv;
                    local my = (l.a[1] + l.b[1]) * 0.5 * inv;
                    local mz = (l.a[2] + l.b[2]) * 0.5 * inv;
                    local d1 = math.sqrt((mx - ux) ^ 2 + (my - uy) ^ 2 + (mz - uz) ^ 2);
                    local d2 = math.sqrt((C[v * 3] - mx) ^ 2 + (C[v * 3 + 1] - my) ^ 2 + (C[v * 3 + 2] - mz) ^ 2);
                    local ng = g[u] + d1 + d2;
                    if (stamp[v] ~= run or ng < g[v]) then
                        stamp[v], g[v], from[v], via[v] = run, ng, u, k;
                        push(ng + hcost(v), v);
                    end
                end
            end
        end
    end
    if (stamp[b] ~= run) then return nil; end
    local ks = {};
    local p = b;
    while (p ~= a) do
        ks[#ks + 1] = via[p];
        p = from[p];
        if (#ks > 100000) then return nil; end
    end
    -- reverse
    local n = #ks;
    for i = 1, math.floor(n / 2) do ks[i], ks[n - i + 1] = ks[n - i + 1], ks[i]; end
    return ks;
end

-- The funnel: pull the corridor of edges tight into corners (2D, as Detour does it; heights come along)
local function tri(a, b, c) return (c[1] - a[1]) * (b[3] - a[3]) - (b[1] - a[1]) * (c[3] - a[3]); end
local function same(a, b) return a[1] == b[1] and a[2] == b[2] and a[3] == b[3]; end

local function funnel(start, goal, ports)
    ports[#ports + 1] = { goal, goal };
    local pts = { start };
    local apex, left, right = start, start, start;
    local li, ri = 0, 0;
    local i = 1;
    local guard = 0;
    while (i <= #ports) do
        guard = guard + 1;
        if (guard > 20000) then break; end
        local l, r = ports[i][1], ports[i][2];
        local restart = false;
        if (tri(apex, right, r) <= 0) then
            if (same(apex, right) or tri(apex, left, r) > 0) then
                right, ri = r, i;
            else
                apex = left;
                pts[#pts + 1] = apex;
                left, right = apex, apex;
                local ap = li;
                li, ri = ap, ap;
                i = ap + 1;
                restart = true;
            end
        end
        if (not restart and tri(apex, left, l) >= 0) then
            if (same(apex, left) or tri(apex, right, l) < 0) then
                left, li = l, i;
            else
                apex = right;
                pts[#pts + 1] = apex;
                left, right = apex, apex;
                local ap = ri;
                li, ri = ap, ap;
                i = ap + 1;
                restart = true;
            end
        end
        if (not restart) then i = i + 1; end
    end
    if (not same(pts[#pts], goal)) then pts[#pts + 1] = goal; end
    return pts;
end

-- A walkable path from (x, y, h) to (tx, ty, th) in the game's east / north / height (th may be nil:
-- the floor nearest your height). Returns a list of { east, north, height } corners, or nil and why.
function nav.path(zid, x, y, h, tx, ty, th)
    local m = nav.load(zid);
    if (not m) then return nil, nav.why; end
    if (not nav.calibrate(m, x, y, h)) then return nil, 'you are not on the navigation mesh here'; end
    local sx, sy, sz = nav.to_mesh(x, y, h);
    local a = nav.find(m, sx, sy, sz);
    if (a == nil) then return nil, 'you are not on the navigation mesh here'; end
    local ex, ey, ez = nav.to_mesh(tx, ty, th or h);
    local b = nav.find(m, ex, (th ~= nil) and ey or nil, ez, th and 8 or nil);
    if (b == nil) then return nil, 'the pin is not on the navigation mesh'; end
    -- the goal's height: the polygon's when the pin has none
    if (th == nil) then ey = m.C[b * 3 + 1]; end
    local ks = (a == b) and {} or astar(m, a, b);
    if (ks == nil) then return nil, 'no way to walk there was found'; end
    local ports = {};
    local inv = m.inv;
    for _, k in ipairs(ks) do
        local l = m.L[k];
        ports[#ports + 1] = { { l.a[0] * inv, l.a[1] * inv, l.a[2] * inv }, { l.b[0] * inv, l.b[1] * inv, l.b[2] * inv } };
    end
    local pts = funnel({ sx, sy, sz }, { ex, ey, ez }, ports);
    local out = {};
    for _, p in ipairs(pts) do
        local e_, n_, h_ = nav.from_mesh(p[1], p[2], p[3]);
        out[#out + 1] = { e_, n_, h_ };
    end
    return out;
end

-- Is there a mesh for this zone? (loads it)
function nav.available(zid)
    return nav.load(zid) ~= false;
end

return nav;
