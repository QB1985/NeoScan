-- habitat.lua : where each mob lives
--
-- Every mob the client sees (and every one a wide scan finds) leaves a mark where it stood. Marks
-- closer together than GRID yalms count once. The marks are joined into triangles whose sides are no
-- longer than the "Longest edge" setting (30 yalms to begin with); those filled in are the mob's
-- habitat - the area it has been seen in - with separate camps kept apart.
--
-- Only the outline is kept: each time a mark grows the area, the marks left inside it are forgotten,
-- and a mark that falls inside the area is not kept at all. The outline (edges between the kept
-- marks) remembers what is filled in, so the area never shrinks when the inside marks go.
--
-- Saved in config\addons\neoscan\habitat.lua, shared by every character, for every zone:
--   [zoneId] = { ["Mob Name"] = { pts = { { x, y }, ... }, edges = { { i, j }, ... }, first =, last = }, ... }
local zd     = require('core.zonedata');
local game   = require('core.game');
local config = require('configs.config');

local habitat = {};

local GRID       = 4;       -- yalms: marks closer than this are one mark
local MAX_PTS    = 400;     -- per mob per zone
local LIVE_EVERY = 1.0;     -- seconds between looks at the client's entity list
local SAVE_EVERY = 30;
local ENT_LAST   = 0x8FF;

local db = {};
local grid = {};            -- grid[zid][name][cellkey] = true
local hulls = {};           -- hulls[zid][name] = { n = #pts, hull = { ... } }
local dirty, last_save, last_live = false, 0, 0;
habitat.rev = 0;

local function file() return zd.root() .. 'habitat.lua'; end

local function zone_db(zid)
    local z = db[zid];
    if (z == nil) then z = {}; db[zid] = z; end
    return z;
end

local function cell(x, y) return math.floor(x / GRID) .. ',' .. math.floor(y / GRID); end

local function build_grid(zid, name, rec)
    grid[zid] = grid[zid] or {};
    local g = {};
    for _, p in ipairs(rec.pts) do g[cell(p[1], p[2])] = true; end
    grid[zid][name] = g;
    return g;
end

----------------------------------------------------------------------------------------------------
-- The file. Each mob's marks are written as short strings (p = "x,y,h;x,y,h;...", e = "a,b;a,b;...",
-- zs = "h,h,...") and each zone in a function of its own: a plain table of tables runs into Lua's limit
-- of 65536 constants in one chunk once there are enough habitats, and then the file can't be read back.
----------------------------------------------------------------------------------------------------
local function num(v)
    if (v == math.floor(v)) then return tostring(math.floor(v)); end
    return (('%.1f'):fmt(v):gsub('%.0$', ''));
end

local function encode(rec)
    local out = {};
    local ps = {};
    for i, p in ipairs(rec.pts or {}) do
        ps[i] = num(p[1]) .. ',' .. num(p[2]) .. (p[3] ~= nil and (',' .. num(p[3])) or '');
    end
    out.p = table.concat(ps, ';');
    if (rec.edges ~= nil) then
        local es = {};
        for i, e in ipairs(rec.edges) do es[i] = e[1] .. ',' .. e[2]; end
        out.e = table.concat(es, ';');
    end
    if (rec.zs ~= nil) then
        local zs = {};
        for i, z in ipairs(rec.zs) do zs[i] = num(z); end
        out.zs = table.concat(zs, ',');
    end
    for k, v in pairs(rec) do
        if (k ~= 'pts' and k ~= 'edges' and k ~= 'zs' and (type(v) == 'number' or type(v) == 'string' or type(v) == 'boolean')) then out[k] = v; end
    end
    return out;
end

local function decode(rec)
    if (type(rec) ~= 'table' or type(rec.p) ~= 'string') then return rec; end
    local r = {};
    for k, v in pairs(rec) do if (k ~= 'p' and k ~= 'e' and k ~= 'zs') then r[k] = v; end end
    r.pts = {};
    for a in rec.p:gmatch('[^;]+') do
        local x, y, h = a:match('^([^,]+),([^,]+),?([^,]*)$');
        if (x ~= nil) then r.pts[#r.pts + 1] = { tonumber(x), tonumber(y), tonumber(h) }; end
    end
    if (type(rec.e) == 'string') then
        r.edges = {};
        for a, b in rec.e:gmatch('(%d+),(%d+)') do r.edges[#r.edges + 1] = { tonumber(a), tonumber(b) }; end
    end
    if (type(rec.zs) == 'string') then
        r.zs = {};
        for h in rec.zs:gmatch('[^,]+') do r.zs[#r.zs + 1] = tonumber(h); end
    end
    return r;
end

local function write_db(path)
    local f = io.open(path, 'w+');
    if (f == nil) then return false; end
    f:write('-- NeoScan habitats: where each mob has been seen, for every zone.\n');
    f:write('-- p = "x,y,h;..." (the outline\'s marks), e = "a,b;..." (its edges), zs = the heights seen at\n');
    f:write('local H = {};\n');
    local zones = {};
    for zid in pairs(db) do if (type(zid) == 'number') then zones[#zones + 1] = zid; end end
    table.sort(zones);
    for _, zid in ipairs(zones) do
        local names = {};
        for n in pairs(db[zid]) do names[#names + 1] = n; end
        table.sort(names);
        if (#names > 0) then
            f:write(('H[%d] = (function () return {\n'):fmt(zid));
            for _, n in ipairs(names) do
                local e = encode(db[zid][n]);
                local keys = {};
                for k in pairs(e) do keys[#keys + 1] = k; end
                table.sort(keys);
                local parts = {};
                for _, k in ipairs(keys) do
                    local v = e[k];
                    parts[#parts + 1] = ('%s = %s'):fmt(k, type(v) == 'string' and ('%q'):fmt(v) or tostring(v));
                end
                f:write(('    [%q] = { %s },\n'):fmt(n, table.concat(parts, ', ')));
            end
            f:write('} end)();\n');
        end
    end
    f:write('return H;\n');
    f:close();
    return true;
end

function habitat.load()
    db, grid, hulls = {}, {}, {};
    local f = file();
    -- (a save cut short leaves the last good copy as habitat.lua.bak: used when habitat.lua can't be read)
    for _, path in ipairs({ f, f .. '.bak' }) do
        if (ashita.fs.exists(path)) then
            local ok, res = pcall(function () return loadfile(path)(); end);
            if (ok and type(res) == 'table') then
                for zid, z in pairs(res) do
                    if (type(z) == 'table') then
                        for n, rec in pairs(z) do z[n] = decode(rec); end
                    end
                end
                db = res;
                if (path ~= f) then print('[NeoScan] habitat.lua could not be read; using the backup copy.'); end
                return;
            end
        end
    end
    if (ashita.fs.exists(f)) then
        habitat.no_save = true;                       -- don't overwrite what couldn't be read
        print('[NeoScan] Could not read habitat.lua: habitats are not saved this session (the file was left as it was).');
    end
end

-- Kept for good: written whole to a new file, the old one kept as .bak, then swapped in
function habitat.save()
    if (habitat.no_save) then return; end
    local f = file();
    local tmp = f .. '.new';
    if (not write_db(tmp)) then return; end
    if (ashita.fs.exists(f)) then
        os.remove(f .. '.bak');
        os.rename(f, f .. '.bak');
    end
    if (not os.rename(tmp, f)) then
        -- (couldn't swap: write it in place)
        write_db(f);
        os.remove(tmp);
    end
    dirty = false;
    last_save = os.clock();
end

-- Saved now if anything's new (on zoning, so nothing waits on the timer)
function habitat.flush()
    if (dirty) then habitat.save(); end
end

-- Forget every habitat, in every zone
function habitat.forget_all()
    db, grid, hulls = {}, {}, {};
    habitat.selected = nil;
    dirty = true;
    habitat.rev = habitat.rev + 1;
    habitat.save();
end

-- Triangles between a set of points (Delaunay, Bowyer-Watson): { { i, j, k }, ... } by point number
local function delaunay(pts)
    local n = #pts;
    if (n < 3) then return {}; end
    local minx, miny, maxx, maxy = math.huge, math.huge, -math.huge, -math.huge;
    for _, p in ipairs(pts) do
        minx, maxx = math.min(minx, p[1]), math.max(maxx, p[1]);
        miny, maxy = math.min(miny, p[2]), math.max(maxy, p[2]);
    end
    local d = math.max(maxx - minx, maxy - miny, 1) * 20;
    local mx, my = (minx + maxx) / 2, (miny + maxy) / 2;
    local P = {};
    for i, p in ipairs(pts) do P[i] = { p[1], p[2] }; end
    P[n + 1], P[n + 2], P[n + 3] = { mx - d, my - d }, { mx + d, my - d }, { mx, my + d };
    local function circ(t)
        local a, b, c = P[t[1]], P[t[2]], P[t[3]];
        local D = 2 * (a[1] * (b[2] - c[2]) + b[1] * (c[2] - a[2]) + c[1] * (a[2] - b[2]));
        if (math.abs(D) < 1e-9) then t.cx, t.cy, t.r2 = 0, 0, math.huge; return; end
        local a2, b2, c2 = a[1] ^ 2 + a[2] ^ 2, b[1] ^ 2 + b[2] ^ 2, c[1] ^ 2 + c[2] ^ 2;
        t.cx = (a2 * (b[2] - c[2]) + b2 * (c[2] - a[2]) + c2 * (a[2] - b[2])) / D;
        t.cy = (a2 * (c[1] - b[1]) + b2 * (a[1] - c[1]) + c2 * (b[1] - a[1])) / D;
        t.r2 = (a[1] - t.cx) ^ 2 + (a[2] - t.cy) ^ 2;
    end
    local first = { n + 1, n + 2, n + 3 };
    circ(first);
    local tris = { first };
    for i = 1, n do
        local p = P[i];
        local bad, keep = {}, {};
        for _, t in ipairs(tris) do
            if ((p[1] - t.cx) ^ 2 + (p[2] - t.cy) ^ 2 < t.r2) then bad[#bad + 1] = t; else keep[#keep + 1] = t; end
        end
        -- the hole's edge: edges of the bad triangles that only one of them has
        local count, edges = {}, {};
        for _, t in ipairs(bad) do
            for k = 1, 3 do
                local u, v = t[k], t[k % 3 + 1];
                local key = (u < v) and (u .. '_' .. v) or (v .. '_' .. u);
                if (count[key] == nil) then count[key] = 0; edges[#edges + 1] = { u, v, key }; end
                count[key] = count[key] + 1;
            end
        end
        for _, e in ipairs(edges) do
            if (count[e[3]] == 1) then
                local t = { e[1], e[2], i };
                circ(t);
                keep[#keep + 1] = t;
            end
        end
        tris = keep;
    end
    local out = {};
    for _, t in ipairs(tris) do
        if (t[1] <= n and t[2] <= n and t[3] <= n) then out[#out + 1] = { t[1], t[2], t[3] }; end
    end
    return out;
end


local function key(u, v) return (u < v) and (u .. '_' .. v) or (v .. '_' .. u); end

-- Is x, y inside the outline? (even-odd: count the outline edges a ray to the right crosses)
local function in_edges(pts, edges, x, y)
    if (edges == nil or #edges == 0) then return false; end
    local inside = false;
    for _, e in ipairs(edges) do
        local a, b = pts[e[1]], pts[e[2]];
        if (a ~= nil and b ~= nil and ((a[2] > y) ~= (b[2] > y))) then
            local xi = a[1] + (y - a[2]) * (b[1] - a[1]) / (b[2] - a[2]);
            if (x < xi) then inside = not inside; end
        end
    end
    return inside;
end

-- Is a triangle wholly in the outline? Its middle, and a point just inside each side.
local function tri_in(pts, edges, t)
    local A, B, C = pts[t[1]], pts[t[2]], pts[t[3]];
    local gx, gy = (A[1] + B[1] + C[1]) / 3, (A[2] + B[2] + C[2]) / 3;
    if (not in_edges(pts, edges, gx, gy)) then return false; end
    for _, s in ipairs({ { A, B }, { B, C }, { C, A } }) do
        local mx, my = (s[1][1] + s[2][1]) / 2, (s[1][2] + s[2][2]) / 2;
        if (not in_edges(pts, edges, mx + (gx - mx) * 0.1, my + (gy - my) * 0.1)) then return false; end
    end
    return true;
end

-- Rebuild a mob's outline from its marks: triangles with all sides short enough, plus those already
-- inside the old outline; then forget every mark that is not on the new outline (and isn't on its own).
local function consolidate(rec, maxl)
    local pts = rec.pts;
    if (#pts < 3) then rec.edges = {}; return; end
    local m2 = maxl * maxl;
    local function short(i, j) return (pts[i][1] - pts[j][1]) ^ 2 + (pts[i][2] - pts[j][2]) ^ 2 <= m2; end
    local old = rec.edges;
    local uses, in_tri, pairs_ = {}, {}, {};
    for _, t in ipairs(delaunay(pts)) do
        if ((short(t[1], t[2]) and short(t[2], t[3]) and short(t[3], t[1])) or tri_in(pts, old, t)) then
            for k = 1, 3 do
                local u, v = t[k], t[k % 3 + 1];
                local kk = key(u, v);
                uses[kk] = (uses[kk] or 0) + 1;
                pairs_[kk] = { u, v };
                in_tri[t[k]] = true;
            end
        end
    end
    local keep = {};
    local bound = {};
    for kk, n in pairs(uses) do
        if (n == 1) then
            local e = pairs_[kk];
            bound[#bound + 1] = e;
            keep[e[1]], keep[e[2]] = true, true;
        end
    end
    for i = 1, #pts do if (not in_tri[i]) then keep[i] = true; end end
    local map, np = {}, {};
    for i = 1, #pts do
        if (keep[i]) then np[#np + 1] = pts[i]; map[i] = #np; end
    end
    local ne = {};
    for _, e in ipairs(bound) do ne[#ne + 1] = { map[e[1]], map[e[2]] }; end
    rec.pts, rec.edges = np, ne;
end

local function maxl() return tonumber(config.get('habitat_edge')) or 30; end
local ver = setmetatable({}, { __mode = 'k' });     -- rec -> changes, for the shape cache

-- The heights a mob is seen at, kept with its area (a few, a yalm apart): for telling floors apart
local function note_height(rec, h)
    if (h == nil) then return; end
    rec.zs = rec.zs or {};
    local hv = math.floor(h + 0.5);
    for _, v in ipairs(rec.zs) do if (math.abs(v - hv) < 1) then return; end end
    if (#rec.zs >= 48) then return; end
    rec.zs[#rec.zs + 1] = hv;
    dirty = true;
end

-- A mob seen at x, y (h: its height, when known). Returns true if it was a new mark.
function habitat.mark(zid, name, x, y, h)
    if (zid == nil or zid == 0 or name == nil or name == '' or x == nil) then return false; end
    local z = zone_db(zid);
    local rec = z[name];
    if (rec == nil) then rec = { pts = {}, edges = {}, first = os.time() }; z[name] = rec; end
    note_height(rec, h);
    if (rec.edges == nil) then consolidate(rec, maxl()); build_grid(zid, name, rec); ver[rec] = (ver[rec] or 0) + 1; dirty = true; end
    local g = (grid[zid] and grid[zid][name]) or build_grid(zid, name, rec);
    local k = cell(x, y);
    if (g[k]) then return false; end
    -- inside the area already: nothing new to learn
    if (in_edges(rec.pts, rec.edges, x, y)) then g[k] = true; return false; end
    if (#rec.pts >= MAX_PTS) then return false; end
    rec.pts[#rec.pts + 1] = { math.floor(x * 10 + 0.5) / 10, math.floor(y * 10 + 0.5) / 10, h and math.floor(h + 0.5) or nil };
    consolidate(rec, maxl());
    build_grid(zid, name, rec);
    grid[zid][name][k] = true;
    ver[rec] = (ver[rec] or 0) + 1;
    rec.last = os.time();
    dirty = true;
    habitat.rev = habitat.rev + 1;
    return true;
end

-- Every saved zone with habitats in it: { zid, ... }
function habitat.zones()
    local out = {};
    for zid, z in pairs(db) do
        for _, rec in pairs(z) do
            if (rec.pts and #rec.pts > 0) then out[#out + 1] = zid; break; end
        end
    end
    table.sort(out);
    return out;
end

function habitat.get(zid, name)
    local z = db[zid];
    return z and z[name] or nil;
end

-- Names with a habitat in this zone, by name
function habitat.names(zid)
    local out = {};
    for n, rec in pairs(db[zid] or {}) do
        if (rec.pts and #rec.pts > 0) then out[#out + 1] = n; end
    end
    table.sort(out);
    return out;
end

function habitat.forget(zid, name)
    local z = db[zid];
    if (z == nil) then return; end
    if (name == nil) then db[zid] = nil; grid[zid] = nil; hulls[zid] = nil;
    else z[name] = nil; if (grid[zid]) then grid[zid][name] = nil; end if (hulls[zid]) then hulls[zid][name] = nil; end end
    dirty = true;
    habitat.rev = habitat.rev + 1;
    habitat.save();
end

-- A mob's area, to draw:
--   { tris = { { p1, p2, p3 }, ... }, edges = { { p, q }, ... } (the outline), lines = { { p, q }, ... } }
-- tris fill the outline; lines join lone marks that are close but not part of the area.
function habitat.shape(zid, name)
    local rec = habitat.get(zid, name);
    if (rec == nil or #rec.pts == 0) then return nil; end
    if (rec.edges == nil) then consolidate(rec, maxl()); dirty = true; ver[rec] = (ver[rec] or 0) + 1; end
    local ml = maxl();
    hulls[zid] = hulls[zid] or {};
    local c = hulls[zid][name];
    local v = ver[rec] or 0;
    if (c ~= nil and c.v == v and c.rec == rec and c.m == ml) then return c.shape; end
    local pts, ed = rec.pts, rec.edges;
    local m2 = ml * ml;
    local function short(i, j) return (pts[i][1] - pts[j][1]) ^ 2 + (pts[i][2] - pts[j][2]) ^ 2 <= m2; end
    local on = {};
    for _, e in ipairs(ed) do on[e[1]], on[e[2]] = true, true; end
    local tris, used, all = {}, {}, {};
    for _, t in ipairs(delaunay(pts)) do
        local inn = tri_in(pts, ed, t);
        for k = 1, 3 do
            local u, w = t[k], t[k % 3 + 1];
            all[key(u, w)] = { u, w };
            if (inn) then used[key(u, w)] = true; end
        end
        if (inn) then tris[#tris + 1] = { pts[t[1]], pts[t[2]], pts[t[3]] }; end
    end
    local edges, lines = {}, {};
    for _, e in ipairs(ed) do
        if (pts[e[1]] and pts[e[2]]) then edges[#edges + 1] = { pts[e[1]], pts[e[2]] }; end
    end
    for kk, e in pairs(all) do
        if (not used[kk] and short(e[1], e[2]) and (not on[e[1]] or not on[e[2]])) then lines[#lines + 1] = { pts[e[1]], pts[e[2]] }; end
    end
    if (#pts == 2 and short(1, 2)) then lines[#lines + 1] = { pts[1], pts[2] }; end
    local shape = { tris = tris, edges = edges, lines = lines };
    local ok, sm = pcall(habitat.rounded, pts, ed);
    if (ok) then shape.smooth = sm; end
    hulls[zid][name] = { v = v, rec = rec, m = ml, shape = shape };
    return shape;
end

----------------------------------------------------------------------------------------------------
-- Rounded outlines: the outline's edges chained into closed loops, a spline through each loop's points
-- (closed centripetal Catmull-Rom: through every point, no loops or overshoot), and the rounded loops
-- cut into triangles to fill. { loops = { { {x,y}, ... }, ... }, tris = { ... } or nil (nil: fill as before) }
----------------------------------------------------------------------------------------------------
local function chain(pts, ed)
    local adj = {};
    for i, e in ipairs(ed) do
        adj[e[1]] = adj[e[1]] or {}; adj[e[2]] = adj[e[2]] or {};
        table.insert(adj[e[1]], i); table.insert(adj[e[2]], i);
    end
    local used, loops = {}, {};
    for i, e in ipairs(ed) do
        if (not used[i]) then
            used[i] = true;
            local start, cur = e[1], e[2];
            local loop = { start };
            local guard = 0;
            while (cur ~= start and guard < #ed + 2) do
                guard = guard + 1;
                loop[#loop + 1] = cur;
                local nxt = nil;
                for _, j in ipairs(adj[cur] or {}) do
                    if (not used[j]) then nxt = j; break; end
                end
                if (nxt == nil) then break; end
                used[nxt] = true;
                local f = ed[nxt];
                cur = (f[1] == cur) and f[2] or f[1];
            end
            if (cur == start and #loop >= 3) then
                local L = {};
                for k, ix in ipairs(loop) do L[k] = { pts[ix][1], pts[ix][2] }; end
                loops[#loops + 1] = L;
            end
        end
    end
    return loops;
end

local function spline_loop(P)
    local n = #P;
    local out = {};
    local function knot(a, b) return math.max(1e-4, math.sqrt(math.sqrt((b[1] - a[1]) ^ 2 + (b[2] - a[2]) ^ 2))); end
    for i = 1, n do
        local p0, p1, p2, p3 = P[(i - 2) % n + 1], P[i], P[i % n + 1], P[(i + 1) % n + 1];
        local t0 = 0;
        local t1 = t0 + knot(p0, p1);
        local t2 = t1 + knot(p1, p2);
        local t3 = t2 + knot(p2, p3);
        local len = math.sqrt((p2[1] - p1[1]) ^ 2 + (p2[2] - p1[2]) ^ 2);
        local k = math.max(2, math.min(10, math.ceil(len / 3)));
        for j = 0, k - 1 do
            local t = t1 + (t2 - t1) * (j / k);
            local pt = {};
            for c = 1, 2 do
                local A1 = (t1 - t) / (t1 - t0) * p0[c] + (t - t0) / (t1 - t0) * p1[c];
                local A2 = (t2 - t) / (t2 - t1) * p1[c] + (t - t1) / (t2 - t1) * p2[c];
                local A3 = (t3 - t) / (t3 - t2) * p2[c] + (t - t2) / (t3 - t2) * p3[c];
                local B1 = (t2 - t) / (t2 - t0) * A1 + (t - t0) / (t2 - t0) * A2;
                local B2 = (t3 - t) / (t3 - t1) * A2 + (t - t1) / (t3 - t1) * A3;
                pt[c] = (t2 - t) / (t2 - t1) * B1 + (t - t1) / (t2 - t1) * B2;
            end
            out[#out + 1] = pt;
        end
    end
    return out;
end

local function area2(P)
    local a = 0;
    for i = 1, #P do local p, q = P[i], P[i % #P + 1]; a = a + p[1] * q[2] - q[1] * p[2]; end
    return a;
end

local function inside_poly(P, x, y)
    local c = false;
    local j = #P;
    for i = 1, #P do
        local xi, yi, xj, yj = P[i][1], P[i][2], P[j][1], P[j][2];
        if (((yi > y) ~= (yj > y)) and (x < (xj - xi) * (y - yi) / (yj - yi) + xi)) then c = not c; end
        j = i;
    end
    return c;
end

-- Ear clipping (a simple polygon, counter-clockwise) -> triangles, or nil when it can't (it crosses itself)
local function ears(P)
    local n = #P;
    if (n < 3) then return nil; end
    local idx = {};
    for i = 1, n do idx[i] = i; end
    local out = {};
    local function cross(a, b, c) return (b[1] - a[1]) * (c[2] - a[2]) - (b[2] - a[2]) * (c[1] - a[1]); end
    local function in_tri(p, a, b, c)
        return cross(a, b, p) >= 0 and cross(b, c, p) >= 0 and cross(c, a, p) >= 0;
    end
    local guard = 0;
    while (#idx > 3) do
        guard = guard + 1;
        if (guard > n * n + 10) then return nil; end
        local found = false;
        local m = #idx;
        for i = 1, m do
            local ia, ib, ic = idx[(i - 2) % m + 1], idx[i], idx[i % m + 1];
            local a, b, c = P[ia], P[ib], P[ic];
            if (cross(a, b, c) > 1e-9) then
                local clear = true;
                for _, ix in ipairs(idx) do
                    if (ix ~= ia and ix ~= ib and ix ~= ic and in_tri(P[ix], a, b, c)) then clear = false; break; end
                end
                if (clear) then
                    out[#out + 1] = { a, b, c };
                    table.remove(idx, i);
                    found = true;
                    break;
                end
            end
        end
        if (not found) then return nil; end
    end
    out[#out + 1] = { P[idx[1]], P[idx[2]], P[idx[3]] };
    return out;
end

function habitat.rounded(pts, ed)
    if (ed == nil or #ed < 3) then return nil; end
    local loops = chain(pts, ed);
    if (#loops == 0) then return nil; end
    local curves = {};
    for i, L in ipairs(loops) do curves[i] = spline_loop(L); end
    -- a loop inside another is a hole: then fill as before (the triangles know about holes)
    local holes = false;
    for i, L in ipairs(loops) do
        for j, M in ipairs(loops) do
            if (i ~= j and inside_poly(M, L[1][1], L[1][2])) then holes = true; end
        end
    end
    local tris = nil;
    if (not holes) then
        tris = {};
        for _, C in ipairs(curves) do
            local Q = C;
            if (area2(Q) < 0) then
                Q = {};
                for k = #C, 1, -1 do Q[#Q + 1] = C[k]; end
            end
            local t = ears(Q);
            if (t == nil) then tris = nil; break; end
            for _, tr in ipairs(t) do tris[#tris + 1] = tr; end
        end
    end
    return { loops = curves, tris = tris };
end

-- A mob's area against your level: 'same' (or unknown), 'other' (only seen above / below you: lv says
-- which), or 'mixed' (on more than one floor: shape is the part on yours, its marks by their heights)
function habitat.level(zid, name)
    local rec = habitat.get(zid, name);
    if (rec == nil or rec.zs == nil or #rec.zs == 0) then return 'same'; end
    local game = require('core.game');
    local same, up, down = false, false, false;
    for _, v in ipairs(rec.zs) do
        local lv = game.level(v);
        if (lv == nil) then return 'same'; end
        if (lv == 0) then same = true; elseif (lv > 0) then up = true; else down = true; end
    end
    if (same and not up and not down) then return 'same'; end
    if (not same) then return 'other', (up and not down) and 1 or ((down and not up) and -1 or 0); end
    -- some on your level, some not: keep the triangles whose known marks are on yours
    local sh = habitat.shape(zid, name);
    if (sh == nil) then return 'same'; end
    local function ok(p) return p[3] == nil or game.level(p[3]) == 0; end
    local part = { tris = {}, edges = {}, lines = {} };
    for _, t in ipairs(sh.tris) do if (ok(t[1]) and ok(t[2]) and ok(t[3])) then part.tris[#part.tris + 1] = t; end end
    for _, e in ipairs(sh.edges) do if (ok(e[1]) and ok(e[2])) then part.edges[#part.edges + 1] = e; end end
    for _, e in ipairs(sh.lines) do if (ok(e[1]) and ok(e[2])) then part.lines[#part.lines + 1] = e; end end
    return 'mixed', 0, part;
end

-- Is a world point inside a mob's area?
function habitat.inside(zid, name, x, y)
    local rec = habitat.get(zid, name);
    if (rec == nil) then return false; end
    if (rec.edges == nil) then habitat.shape(zid, name); end
    return in_edges(rec.pts, rec.edges, x, y);
end

-- Look at every mob the client can see now and then (monsters only: no players, NPCs, HELM points)
function habitat.tick(is_helm)
    local now = os.clock();
    if (dirty and now - last_save > SAVE_EVERY) then habitat.save(); end
    if (not config.get('habitat_on') or now - last_live < LIVE_EVERY) then return; end
    last_live = now;
    local zid = game.zone();
    if (zid == 0) then return; end
    pcall(function ()
        local ent = AshitaCore:GetMemoryManager():GetEntity();
        for i = 0, ENT_LAST do
            local sf = ent:GetSpawnFlags(i);
            if (bit.band(sf, 0x10) == 0x10 and bit.band(ent:GetRenderFlags0(i), 0x200) == 0x200 and ent:GetHPPercent(i) > 0) then
                -- (the zone file's name for the slot, as wide scan and the list use, when the server names it otherwise)
                local name = zd.name_of(i) or zd.clean(ent:GetName(i));
                if (name ~= '' and not (is_helm and is_helm(name))) then
                    habitat.mark(zid, name, ent:GetLocalPositionX(i), ent:GetLocalPositionY(i), ent:GetLocalPositionZ(i));
                end
            end
        end
    end);
end

return habitat;
