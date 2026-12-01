-- mapdata.lua : the zone maps - which map and floor you're on, and their pictures
--
-- The game's own map table says, per zone and floor, how world positions land on the 512 x 512 map
-- picture and which DAT file holds that picture:
--   mx = x * |scale| / 5 - ox,   my = -y * |scale| / 5 - oy        (x east, y north)
-- (The map-table / floor lookup follows YunaUI by YunasXI, GPL-3.0; the approach comes from boussole
-- by loonsies.)
--
-- Pictures, per map:
--   game  - the in-game map itself, decoded from its DAT file (the big map's background)
--   lines - YunaUI's mapsimg line art (<zone>_<floor>_l.png), and names (_n.png)
local ffi    = require('ffi');
local d3d    = require('d3d8');
local config = require('configs.config');

local md = {};

pcall(ffi.cdef, 'typedef int32_t (__thiscall* NEOSCAN_FloorFn)(void* pThis, float X, float Y, float Z);');

----------------------------------------------------------------------------------------------------
-- Textures
----------------------------------------------------------------------------------------------------
-- A texture from bytes in memory (a Lua string, or cdata with its length)
function md.tex_from_mem(data, len)
    local t = nil;
    pcall(function ()
        local ptr = ffi.new('IDirect3DTexture8*[1]');
        if (ffi.C.D3DXCreateTextureFromFileInMemoryEx(d3d.get_device(), data, len or #data, 0xFFFFFFFF, 0xFFFFFFFF, 1, 0,
                ffi.C.D3DFMT_A8R8G8B8, ffi.C.D3DPOOL_MANAGED, ffi.C.D3DX_DEFAULT, ffi.C.D3DX_DEFAULT, 0, nil, nil, ptr) == ffi.C.S_OK) then
            local tx = d3d.gc_safe_release(ffi.cast('IDirect3DTexture8*', ptr[0]));
            t = { tex = tx, ptr = tonumber(ffi.cast('uint32_t', tx)) };
        end
    end);
    return t;
end

function md.load_tex(path)
    local f = io.open(path, 'rb');
    if (f == nil) then return nil; end
    local data = f:read('*a');
    f:close();
    return md.tex_from_mem(data);
end

----------------------------------------------------------------------------------------------------
-- YunaUI's mapsimg folder
----------------------------------------------------------------------------------------------------
function md.dir()
    if (md._dir ~= nil) then return md._dir or nil; end
    local here = addon.path:gsub('[\\/]+$', '');
    local cands = {};
    local own = config.get('zonemap_dir');
    if (own ~= nil and own ~= '') then cands[#cands + 1] = (own:gsub('[\\/]+$', '')); end
    cands[#cands + 1] = here .. '\\mapsimg';
    cands[#cands + 1] = here .. '\\..\\yunaui\\mapsimg';
    cands[#cands + 1] = here .. '\\..\\..\\vanacore\\yunaui\\mapsimg';
    md._dir = false;
    for _, d in ipairs(cands) do
        local ok, r = pcall(ashita.fs.exists, d);
        if (ok and r) then md._dir = d .. '\\'; break; end
    end
    return md._dir or nil;
end

function md.refind() md._dir = nil; md.cache = {}; end

----------------------------------------------------------------------------------------------------
-- The game's map table and floor check
----------------------------------------------------------------------------------------------------
local function table_ptr()
    if (md._tp == nil) then
        md._tp = 0;
        pcall(function ()
            local at = ashita.memory.find('FFXiMain.dll', 0, '8A0D????????5333C05684C95774??8A5424188B7424148B7C2410B9', 0, 0);
            if (at ~= 0) then md._tp = ashita.memory.read_uint32(at + 0x1C); end
        end);
    end
    return md._tp;
end
md.table_ok = function () return table_ptr() ~= 0; end

-- The floor the game puts this position on (0 when it can't say)
function md.floor_at(x, y, z)
    if (md._ffn == nil) then
        md._ffn = false;
        pcall(function ()
            local fa = ashita.memory.find('FFXiMain.dll', 0, '8B542408568D4424108BF18B4C2410508B44240C', 0, 0);
            local ta = ashita.memory.find('FFXiMain.dll', 0, '8B7424148B4424108B7C240C8B0D', 0x0E, 0);
            if (fa ~= 0 and ta ~= 0) then md._ffn, md._fthis = ffi.cast('NEOSCAN_FloorFn', fa), ta; end
        end);
    end
    if (not md._ffn) then return 0; end
    local ok, f = pcall(function ()
        local this = ashita.memory.read_uint32(ashita.memory.read_uint32(md._fthis));
        if (this == 0) then return 0; end
        return md._ffn(ffi.cast('void*', this), x, z, y);           -- the game wants height second
    end);
    return (ok and tonumber(f)) or 0;
end

-- Every map the zone has: { { floor =, scale =, ox =, oy =, dat = }, ... }
local entries_cache = {};
function md.entries(zone)
    if (entries_cache[zone] ~= nil) then return entries_cache[zone]; end
    local tp = table_ptr();
    local out = {};
    if (tp ~= 0) then
        pcall(function ()
            -- the table can have empty rows partway through: only a run of them ends it
            local empty = 0;
            for i = 0, 2999 do
                local b = tp + i * 0x0E;
                local z = ashita.memory.read_uint16(b);
                local dat = ashita.memory.read_uint16(b + 8);
                if (z == 0 and dat == 0) then
                    empty = empty + 1;
                    if (empty >= 16 and i > 10) then md.table_rows = i - empty + 1; break; end
                else
                    empty = 0;
                end
                local s = ashita.memory.read_uint8(b + 5);
                local fl = ashita.memory.read_uint8(b + 2);
                if (z == zone and s ~= 0 and fl < 64) then                -- (rows that only look like this zone have no scale)
                    out[#out + 1] = { zone = zone, floor = ashita.memory.read_uint8(b + 2), scale = (s >= 0x80) and (s - 0x100) or s,
                        ox = ashita.memory.read_int16(b + 0x0A), oy = ashita.memory.read_int16(b + 0x0C), dat = dat };
                end
            end
        end);
    end
    entries_cache[zone] = out;
    return out;
end

-- Every zone the game has a map for: { zid, ... } (read once from the map table)
function md.zones()
    if (md._zones ~= nil) then return md._zones; end
    local tp = table_ptr();
    local seen, out = {}, {};
    if (tp ~= 0) then
        pcall(function ()
            local empty = 0;
            for i = 0, 2999 do
                local b = tp + i * 0x0E;
                local z = ashita.memory.read_uint16(b);
                local dat = ashita.memory.read_uint16(b + 8);
                if (z == 0 and dat == 0) then
                    empty = empty + 1;
                    if (empty >= 16 and i > 10) then break; end
                else
                    empty = 0;
                    local s = ashita.memory.read_uint8(b + 5);
                    local fl = ashita.memory.read_uint8(b + 2);
                    if (z > 0 and z < 1024 and s ~= 0 and fl < 64 and not seen[z]) then seen[z] = true; out[#out + 1] = z; end
                end
            end
        end);
    end
    if (#out > 0) then md._zones = out; end
    return out;
end

-- /nscan map table: the raw rows for a zone, and how long the table is
function md.table_dump(zone)
    local out = {};
    local tp = table_ptr();
    if (tp == 0) then return { 'map table not found' }; end
    md.entries(zone);
    local rows, n = 0, 0;
    pcall(function ()
        local empty = 0;
        for i = 0, 2999 do
            local b = tp + i * 0x0E;
            local z = ashita.memory.read_uint16(b);
            local dat = ashita.memory.read_uint16(b + 8);
            if (z == 0 and dat == 0) then empty = empty + 1; if (empty >= 16 and i > 10) then rows = i - empty + 1; break; end else empty = 0; end
            if (z == zone and n < 12) then
                n = n + 1;
                local h = {};
                for k = 0, 13 do h[#h + 1] = ('%02X'):fmt(ashita.memory.read_uint8(b + k)); end
                out[#out + 1] = ('row %d: %s'):fmt(i, table.concat(h, ' '));
            end
        end
    end);
    table.insert(out, 1, ('map table: %d rows, %d for zone %d'):fmt(rows, n, zone));
    return out;
end

function md.entry(zone, floor)
    local list = md.entries(zone);
    for _, e in ipairs(list) do if (e.floor == floor) then return e; end end
    return list[1];
end

-- World <-> map picture (0..1 across the picture)
function md.to_uv(e, x, y)
    local k = math.abs(e.scale) / 5;
    return (x * k - e.ox) / 512, (-y * k - e.oy) / 512;
end
function md.from_uv(e, u, v)
    local k = math.abs(e.scale) / 5;
    if (k == 0) then return 0, 0; end
    return (u * 512 + e.ox) / k, -(v * 512 + e.oy) / k;
end

----------------------------------------------------------------------------------------------------
-- The in-game map picture, from its DAT
--
-- A DAT is a run of chunks: 16-byte header (4-char name; then type = low 7 bits and length in
-- 16-byte units = the rest, header included), then the data. An image chunk (type 0x20) starts with a
-- flag byte, 16 bytes of name, and a BITMAPINFOHEADER; then, by flag:
--   0xA1  DXT: a FourCC ("DXT1" / "DXT3" / "DXT5", stored reversed), its size, one more dword, then the blocks
--   0x91  8-bit: a 256-colour BGRA palette, then one byte per pixel
--   0xB1  32-bit BGRA
-- The picture is rebuilt as a DDS (or 32-bit) image in memory for D3DX.
----------------------------------------------------------------------------------------------------
local function rd32(s, o) local a, b, c, d = s:byte(o + 1, o + 4); return a + b * 256 + c * 65536 + d * 16777216; end
local function rd16(s, o) local a, b = s:byte(o + 1, o + 2); return a + b * 256; end
local function s32(v) if (v >= 0x80000000) then return v - 0x100000000; end return v; end

local function dds(w, h, fourcc, payload, plen)
    local total = 128 + plen;
    local buf = ffi.new('uint8_t[?]', total);
    local h32 = ffi.cast('uint32_t*', buf);
    h32[0] = 0x20534444;                                                -- "DDS "
    h32[1] = 124;
    if (fourcc ~= nil) then
        h32[2] = bit.bor(0x1, 0x2, 0x4, 0x1000, 0x80000);               -- caps, height, width, pixel format, linear size
        h32[5] = plen;
    else
        h32[2] = bit.bor(0x1, 0x2, 0x4, 0x1000, 0x8);                   -- ... pitch
        h32[5] = w * 4;
    end
    h32[3], h32[4] = h, w;
    h32[19] = 32;                                                       -- pixel format size
    if (fourcc ~= nil) then
        h32[20] = 0x4;                                                  -- DDPF_FOURCC
        h32[21] = fourcc:byte(1) + fourcc:byte(2) * 256 + fourcc:byte(3) * 65536 + fourcc:byte(4) * 16777216;
    else
        h32[20] = bit.bor(0x40, 0x1);                                   -- RGB + alpha
        h32[22] = 32;
        h32[23], h32[24], h32[25], h32[26] = 0x00FF0000, 0x0000FF00, 0x000000FF, 0xFF000000;
    end
    h32[27] = 0x1000;                                                   -- DDSCAPS_TEXTURE
    ffi.copy(buf + 128, payload, plen);
    return buf, total;
end

-- A 32-bit BMP in memory (rows bottom-up, as FFXI keeps them): the format D3DX takes most surely
local function bmp32(w, h, pix)
    local size = w * h * 4;
    local total = 54 + size;
    local buf = ffi.new('uint8_t[?]', total);
    local function w16(o, v) buf[o] = bit.band(v, 0xFF); buf[o + 1] = bit.band(bit.rshift(v, 8), 0xFF); end
    local function w32(o, v) for k = 0, 3 do buf[o + k] = bit.band(bit.rshift(v, 8 * k), 0xFF); end end
    buf[0], buf[1] = 0x42, 0x4D;                                        -- "BM"
    w32(2, total); w32(10, 54);
    w32(14, 40); w32(18, w); w32(22, h); w16(26, 1); w16(28, 32);       -- positive height: bottom-up rows
    w32(30, 0); w32(34, size); w32(38, 2835); w32(42, 2835);
    ffi.copy(buf + 54, pix, size);
    return buf, total;
end

-- Half the size (2 x 2 average), for a GPU that won't take the full picture
local function halve(w, h, pix)
    local nw, nh = math.floor(w / 2), math.floor(h / 2);
    local out = ffi.new('uint32_t[?]', nw * nh);
    for y = 0, nh - 1 do
        local r0, r1 = (y * 2) * w, (y * 2 + 1) * w;
        for x = 0, nw - 1 do
            local a, b, c, d = pix[r0 + x * 2], pix[r0 + x * 2 + 1], pix[r1 + x * 2], pix[r1 + x * 2 + 1];
            local v = 0;
            for sh = 0, 16, 8 do
                local sum = bit.band(bit.rshift(a, sh), 0xFF) + bit.band(bit.rshift(b, sh), 0xFF)
                          + bit.band(bit.rshift(c, sh), 0xFF) + bit.band(bit.rshift(d, sh), 0xFF);
                v = bit.bor(v, bit.lshift(bit.rshift(sum, 2), sh));
            end
            out[y * nw + x] = bit.bor(v, 0xFF000000);
        end
    end
    return nw, nh, out;
end

-- An uncompressed picture (uint32 BGRA, rows bottom-up) as a texture; halved and retried if refused
local function upload32(w, h, pix, info)
    local buf, tl = bmp32(w, h, pix);
    local t = md.tex_from_mem(buf, tl);
    local note = '';
    while (t == nil and w > 512) do
        w, h, pix = halve(w, h, pix);
        buf, tl = bmp32(w, h, pix);
        t = md.tex_from_mem(buf, tl);
        note = (' (shown at %dx%d)'):fmt(w, h);
    end
    if (t ~= nil) then t.bottom_up = false; return t, info .. note; end
    return nil, info .. ': D3DX refused it';
end

-- Returns a texture (or nil) and a line saying what happened
local function decode_dat(path)
    local f = io.open(path, 'rb');
    if (f == nil) then return nil, 'cannot open ' .. tostring(path); end
    local s = f:read('*a');
    f:close();
    local n = #s;
    local off, seen = 0, {};
    while (off + 16 <= n) do
        local packed = rd32(s, off + 4);
        local typ = bit.band(packed, 0x7F);
        local len = bit.rshift(packed, 7) * 16;
        if (len < 16) then break; end
        seen[#seen + 1] = ('%02X'):fmt(typ);
        if (typ == 0x20) then
            local d = off + 16;
            local flag = s:byte(d + 1);
            local hdr = d + 17;
            local w, h = math.abs(s32(rd32(s, hdr + 4))), math.abs(s32(rd32(s, hdr + 8)));
            local bits = rd16(s, hdr + 14);
            local body = hdr + 40;
            local cend = math.min(n, off + len);
            local info = ('flag %02X %dx%d %d-bit'):fmt(flag or 0, w, h, bits);
            if (w >= 64 and h >= 64 and w <= 4096 and h <= 4096) then
                if (flag == 0xA1) then
                    local cc = s:sub(body + 1, body + 4);
                    if (cc:sub(1, 3) == 'TXD' or cc:sub(2, 4) == 'TXD') then cc = cc:reverse(); end
                    local size = (cc == 'DXT1') and (w * h / 2) or (w * h);
                    for _, skip in ipairs({ 12, 16, 8, 4, 20 }) do
                        local st = body + skip;
                        if (st + size <= cend) then
                            local px = ffi.new('uint8_t[?]', size);
                            ffi.copy(px, ffi.cast('const uint8_t*', s) + st, size);
                            if (cc == 'DXT3') then
                                -- FFXI's alpha tops out at half: if so, double it so the map is solid
                                local mx = 0;
                                for b = 0, size - 1, 16 do
                                    for k = 0, 7 do
                                        local v = px[b + k];
                                        local lo, hi = bit.band(v, 0x0F), bit.rshift(v, 4);
                                        if (lo > mx) then mx = lo; end
                                        if (hi > mx) then mx = hi; end
                                    end
                                end
                                if (mx > 0 and mx <= 8) then
                                    for b = 0, size - 1, 16 do
                                        for k = 0, 7 do
                                            local v = px[b + k];
                                            local lo, hi = math.min(15, bit.band(v, 0x0F) * 2), math.min(15, bit.rshift(v, 4) * 2);
                                            px[b + k] = lo + hi * 16;
                                        end
                                    end
                                end
                            end
                            local buf, tl = dds(w, h, cc, px, size);
                            local t = md.tex_from_mem(buf, tl);
                            if (t ~= nil) then t.bottom_up = false; return t, info .. ' ' .. cc .. ' +' .. skip; end
                        end
                    end
                    return nil, info .. ' ' .. cc .. ': data does not fit the chunk';
                elseif (flag == 0x91 or bits == 8) then
                    -- the palette usually follows a 4-byte count (0x0A 0 0 0) after the header; read from
                    -- the header's end instead and every colour is its neighbour's: speckled, wrong colours
                    local pal = body;
                    if (rd32(s, body) <= 0xFFFF and body + 4 + 1024 + w * h <= cend) then pal = body + 4; end
                    local px = pal + 1024;
                    if (px + w * h > cend) then return nil, info .. ': palette data does not fit'; end
                    local out = ffi.new('uint32_t[?]', w * h);
                    local p = {};
                    for i = 0, 255 do p[i] = rd32(s, pal + i * 4); end
                    local src = ffi.cast('const uint8_t*', s) + px;
                    -- the game draws maps with their alpha over a dark backdrop (that's what tones the
                    -- parchment and hides the grain): do the same, and keep the result solid
                    local used = {};
                    for i = 0, w * h - 1, 7 do used[src[i]] = true; end
                    local amax = 0;
                    for i, _ in pairs(used) do local a = bit.rshift(p[i], 24); if (a > amax) then amax = a; end end
                    for i = 0, 255 do p[i] = md.over_dark(p[i], amax); end
                    for i = 0, w * h - 1 do out[i] = p[src[i]]; end
                    return upload32(w, h, out, info);
                elseif (flag == 0xB1 or bits == 32) then
                    if (body + w * h * 4 > cend) then return nil, info .. ': pixel data does not fit'; end
                    local out = ffi.new('uint32_t[?]', w * h);
                    ffi.copy(out, ffi.cast('const uint8_t*', s) + body, w * h * 4);
                    local amax = 0;
                    for i = 0, w * h - 1, 13 do local a = bit.rshift(out[i], 24); if (a > amax) then amax = a; end end
                    for i = 0, w * h - 1 do out[i] = md.over_dark(out[i], amax); end
                    return upload32(w, h, out, info);
                end
            end
            -- not a usable picture: keep looking
        end
        off = off + len;
    end
    return nil, 'no map picture found (chunks: ' .. table.concat(seen, ' ', 1, math.min(#seen, 24)) .. ')';
end

----------------------------------------------------------------------------------------------------
-- Pictures per map, loaded once
----------------------------------------------------------------------------------------------------
md.cache = {};
md.diag = {};       -- key -> what happened loading the game picture (for /nscan map dat)

function md.pics(e)
    if (e == nil) then return nil; end
    local key = e.zone .. '_' .. e.floor;
    local c = md.cache[key];
    if (c ~= nil) then return c; end
    c = {};
    md.cache[key] = c;
    local dir = md.dir();
    if (dir ~= nil) then
        local base = ('%s%d_%d'):fmt(dir, e.zone, e.floor);
        c.lines = md.load_tex(base .. '_l.png');
        c.names = md.load_tex(base .. '_n.png');
    end
    return c;
end

----------------------------------------------------------------------------------------------------
-- Which DAT holds which map: every map picture names itself inside ("menumap m_100_00" = zone 100,
-- map 0). The map folders are read once - XIPivot's overlays first, in their order (so an HD map pack
-- wins), then the game's own - and the result is kept in config\addons\neoscan\mapindex.lua.
----------------------------------------------------------------------------------------------------
local MAP_DIRS = { 'ROM/17', 'ROM/18', 'ROM/169', 'ROM/242', 'ROM/254', 'ROM/258', 'ROM/267', 'ROM/282', 'ROM/283', 'ROM/284',
    'ROM/285', 'ROM/292', 'ROM/293', 'ROM/302', 'ROM/307', 'ROM/311', 'ROM/318', 'ROM/333', 'ROM/337', 'ROM/342',
    'ROM2/16', 'ROM2/17', 'ROM3/3', 'ROM3/4', 'ROM4/3', 'ROM4/4', 'ROM4/5', 'ROM5/5' };

local function install() return AshitaCore:GetInstallPath():gsub('[\\/]+$', ''); end
local function index_path() return install() .. '\\config\\addons\\neoscan\\mapindex.lua'; end

-- XIPivot's overlay folders, highest priority first. pivot.ini is looked for in this install, a
-- folder set in the Map tab, and a plain "Ashita" folder beside this one (where map packs often live
-- when the game is started from another launcher).
local function pivot_ini()
    local here = install();
    local cands = {};
    local own = config.get('pivot_ini');
    if (type(own) == 'string' and own ~= '') then cands[#cands + 1] = own; end
    cands[#cands + 1] = here .. '\\config\\pivot\\pivot.ini';
    cands[#cands + 1] = here .. '\\..\\Ashita\\config\\pivot\\pivot.ini';
    cands[#cands + 1] = here .. '\\..\\..\\Ashita\\config\\pivot\\pivot.ini';
    for _, c in ipairs(cands) do
        local f = io.open(c, 'r');
        if (f ~= nil) then return f, c; end
    end
    return nil;
end
local function pivot_roots()
    local out = {};
    local f, where = pivot_ini();
    md.pivot_where = where;
    if (f == nil) then return out; end
    local root, ov, sect = nil, {}, '';
    for line in f:lines() do
        line = line:gsub('\r', '');
        local sc = line:match('^%s*%[(.-)%]');
        if (sc ~= nil) then sect = sc:lower();
        else
            local k, v = line:match('^%s*([^=]-)%s*=%s*(.-)%s*$');
            if (k ~= nil) then
                if (sect == 'settings' and k:lower() == 'root_path') then root = v; end
                if (sect == 'overlays' and tonumber(k) ~= nil) then ov[#ov + 1] = { tonumber(k), v }; end
            end
        end
    end
    f:close();
    if (root == nil) then return out; end
    table.sort(ov, function (a, b) return a[1] < b[1]; end);
    for _, o in ipairs(ov) do out[#out + 1] = (root:gsub('[\\/]+$', '')) .. '\\' .. o[2]; end
    return out;
end

-- The DAT files in a folder (names like 24.dat), as numbers
local function dat_files(dir)
    local out = {};
    local ok, list = pcall(ashita.fs.get_directory, dir .. '\\');
    if (ok and type(list) == 'table') then
        for _, n in pairs(list) do
            if (type(n) == 'string') then
                local num = n:match('^(%d+)%.[dD][aA][tT]$');
                if (num ~= nil) then out[#out + 1] = { tonumber(num), n }; end
            end
        end
    end
    if (#out == 0) then                                                 -- (no listing: just try the names)
        for i = 0, 127 do
            for _, ext in ipairs({ '.DAT', '.dat' }) do
                local fh = io.open(dir .. '\\' .. i .. ext, 'rb');
                if (fh ~= nil) then fh:close(); out[#out + 1] = { i, i .. ext }; break; end
            end
        end
    end
    return out;
end

-- "zone_map" from a DAT's first bytes, or nil when it isn't a map
local function map_key(path)
    local f = io.open(path, 'rb');
    if (f == nil) then return nil; end
    local head = f:read(4096) or '';
    f:close();
    -- the picture's width, from its image chunk (to pick between packs of different sizes)
    local w = nil;
    pcall(function ()
        local off = 0;
        while (off + 16 <= #head) do
            local packed = rd32(head, off + 4);
            local typ = bit.band(packed, 0x7F);
            local len = bit.rshift(packed, 7) * 16;
            if (len < 16) then break; end
            if (typ == 0x20) then
                local hdr = off + 16 + 17;
                if (hdr + 8 <= #head) then w = math.abs(s32(rd32(head, hdr + 4))); end
                break;
            end
            off = off + len;
        end
    end);
    -- the picture's name: "menumap m_ZZZ_FF" in the game's own maps; map packs also use "ex_data m_ZZZ_FF",
    -- "ex2_datam_ZZZ_FF", "ex3_datam_ZZZ_FF" and so on
    local z, m = head:match('m_(%d+)_(%d+)');
    if (z == nil) then return nil; end
    return tonumber(z) .. '_' .. tonumber(m), w;
end

local IDX = nil;
local INDEX_VERSION = 6;          -- (an index saved by an older NeoScan is read again)
md.index_info = nil;

-- One pixel (0xAARRGGBB) laid over the game's dark map backdrop, solid. FFXI's alpha usually tops out
-- at 0x80 (= fully drawn); amax is the picture's highest, which says which scale it uses. A picture
-- with no alpha at all is drawn as it is.
local BG = { 0x1C, 0x1A, 0x17 };
function md.over_dark(c, amax)
    if (amax == nil or amax == 0) then return bit.bor(c, 0xFF000000); end
    local a = bit.rshift(c, 24) / ((amax <= 0x80) and 0x80 or 0xFF);
    if (a >= 1) then return bit.bor(c, 0xFF000000); end
    local r = bit.band(bit.rshift(c, 16), 0xFF);
    local g = bit.band(bit.rshift(c, 8), 0xFF);
    local b = bit.band(c, 0xFF);
    r = math.floor(r * a + BG[1] * (1 - a) + 0.5);
    g = math.floor(g * a + BG[2] * (1 - a) + 0.5);
    b = math.floor(b * a + BG[3] * (1 - a) + 0.5);
    return bit.bor(0xFF000000, bit.lshift(r, 16), bit.lshift(g, 8), b);
end

-- A DAT's picture width (its first image chunk), or nil
local function dat_width(path)
    local f = io.open(path, 'rb');
    if (f == nil) then return nil; end
    local head = f:read(4096) or '';
    f:close();
    local w = nil;
    pcall(function ()
        local off = 0;
        while (off + 16 <= #head) do
            local packed = rd32(head, off + 4);
            local typ = bit.band(packed, 0x7F);
            local len = bit.rshift(packed, 7) * 16;
            if (len < 16) then break; end
            if (typ == 0x20) then
                local hdr = off + 16 + 17;
                if (hdr + 8 <= #head) then w = math.abs(s32(rd32(head, hdr + 4))); end
                break;
            end
            off = off + len;
        end
    end);
    return w;
end

-- The largest map picture to use (Settings, Map pictures): packs often have several sizes of the
-- same map, and the biggest (2048) don't always come out whole
local function max_size()
    return tonumber(require('configs.config').get('map_max')) or 1024;
end
local IDX_MAX = nil;

function md.index(rebuild)
    if (IDX ~= nil and IDX_MAX ~= max_size()) then rebuild = true; end
    if (IDX ~= nil and not rebuild) then return IDX; end
    local want = max_size();
    if (not rebuild) then
        local ok, res = pcall(function () return loadfile(index_path())(); end);
        if (ok and type(res) == 'table' and type(res.maps) == 'table' and res.version == INDEX_VERSION and res.max == want) then
            IDX, IDX_MAX = res.maps, want;
            md.index_info = res.info;
            return IDX;
        end
    end
    IDX, IDX_MAX = {}, want;
    local pick = {};      -- key -> { path, width, from an overlay }
    -- keep the first found (overlays in pivot.ini's order, then the game), unless another fits the size
    -- limit better: the biggest at or under it, else the smallest. A size that couldn't be read loses.
    local function consider(key, path, w, ov)
        local ww = w or math.huge;
        local cur = pick[key];
        local better = cur == nil;
        if (not better) then
            local cw = cur[2];
            if (cw > want) then better = ww < cw;
            else better = ww <= want and ww > cw; end
        end
        if (better) then pick[key] = { path, ww, ov }; end
    end
    local roots, n_files, n_hd = {}, 0, 0;
    for _, r in ipairs(pivot_roots()) do roots[#roots + 1] = { r, true }; end
    pcall(function () roots[#roots + 1] = { (require('ffxi.dats').path or ''):gsub('[\\/]+$', ''), false }; end);
    for _, r in ipairs(roots) do
        for _, rel in ipairs(MAP_DIRS) do
            local dir = r[1] .. '\\' .. rel:gsub('/', '\\');
            for _, fe in ipairs(dat_files(dir)) do
                local path = dir .. '\\' .. fe[2];
                local key, w = map_key(path);
                if (key ~= nil) then
                    consider(key, path, w, r[2]);
                    -- a game file: XIPivot hands the game (and NeoScan) the first overlay that has the same
                    -- file, whatever its size. Look at every overlay's copy and offer each one.
                    if (not r[2]) then
                        local relp = rel:gsub('/', '\\') .. '\\' .. fe[2];
                        for _, o in ipairs(roots) do
                            if (o[2]) then
                                local op = o[1] .. '\\' .. relp;
                                local f2 = io.open(op, 'rb');
                                if (f2 ~= nil) then
                                    f2:close();
                                    local _, w2 = map_key(op);
                                    consider(key, op, w2 or dat_width(op), true);
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    for k, v in pairs(pick) do
        IDX[k] = v[1];
        n_files = n_files + 1;
        if (v[3]) then n_hd = n_hd + 1; end
    end
    md.index_info = ('%d maps up to %dpx, %d from XIPivot overlays (%s), built %s'):fmt(n_files, want, n_hd, md.pivot_where or 'no pivot.ini found', os.date('%Y-%m-%d %H:%M'));
    pcall(function ()
        local dir = install() .. '\\config\\addons\\neoscan\\';
        if (not ashita.fs.exists(dir)) then ashita.fs.create_dir(dir); end
        local f = io.open(index_path(), 'w+');
        if (f == nil) then return; end
        f:write('-- NeoScan: which DAT holds each zone map ("zone_map"). /nscan map index rebuilds it.\nreturn {\n');
        f:write(('    version = %d,\n    max = %d,\n    info = %q,\n    maps = {\n'):fmt(INDEX_VERSION, want, md.index_info));
        local keys = {};
        for k in pairs(IDX) do keys[#keys + 1] = k; end
        table.sort(keys);
        for _, k in ipairs(keys) do f:write(('        [%q] = %q,\n'):fmt(k, IDX[k])); end
        f:write('    },\n};\n');
        f:close();
    end);
    md.cache = {};
    return IDX;
end

-- The zone's map pictures in the index, by map number: { { n =, path = }, ... }
function md.zone_files(zone)
    local out = {};
    for k, v in pairs(md.index()) do
        local z, n = k:match('^(%d+)_(%d+)$');
        if (tonumber(z) == zone) then out[#out + 1] = { n = tonumber(n), path = v }; end
    end
    table.sort(out, function (a, b) return a.n < b.n; end);
    return out;
end

-- The DAT for a map entry: its own map number; else the one in the same place in the zone's list
-- (the map table and the pictures counted differently); else the zone's only picture
function md.map_file(e)
    local p = md.index()[e.zone .. '_' .. e.floor];
    if (p ~= nil) then return p; end
    local files = md.zone_files(e.zone);
    if (#files == 0) then return nil; end
    local ents = {};
    for _, en in ipairs(md.entries(e.zone)) do ents[#ents + 1] = en; end
    table.sort(ents, function (a, b) return a.floor < b.floor; end);
    for i, en in ipairs(ents) do
        if (en == e and files[i] ~= nil) then return files[i].path; end
    end
    if (#files == 1) then return files[1].path; end
    return nil;
end

-- Why there is no map for this zone / floor, in a few words (for the big map and /nscan map dat)
function md.why(zone, e)
    local ents = md.entries(zone);
    local files = md.zone_files(zone);
    if (not md.table_ok()) then return 'the game\'s map table was not found'; end
    if (#ents == 0) then
        return ('the game\'s map table has no entry for zone %d (%d map picture(s) found for it)'):fmt(zone, #files);
    end
    if (#files == 0) then return ('no map picture found for zone %d'):fmt(zone); end
    local fl = {};
    for _, en in ipairs(ents) do fl[#fl + 1] = tostring(en.floor); end
    local fn = {};
    for _, f in ipairs(files) do fn[#fn + 1] = tostring(f.n); end
    return ('zone %d: map table floors %s, pictures %s%s'):fmt(zone, table.concat(fl, ','), table.concat(fn, ','),
        e and (', on floor ' .. e.floor) or '');
end

-- The in-game picture: loaded on first ask (only the big map and the habitat tab ask)
function md.game_pic(e)
    local c = md.pics(e);
    if (c == nil) then return nil; end
    if (c.game == nil) then
        c.game = false;
        local key = e.zone .. '_' .. e.floor;
        local ok, err = pcall(function ()
            local path = md.map_file(e);
            if (path == nil) then md.diag[key] = 'no map DAT: ' .. md.why(e.zone, e); return; end
            local t, info = decode_dat(path);
            md.diag[key] = ('%s: %s'):fmt(path, info or '?');
            if (t ~= nil) then c.game = t; end
        end);
        if (not ok) then md.diag[key] = 'error: ' .. tostring(err); end
    end
    return c.game or nil;
end

-- The in-game map's grid square for a position, e.g. "K-9" (nil off the grid or without a map).
-- The 512-pixel picture has a 16-pixel border and 15 x 15 squares of 32 pixels: A-O across, 1-15 down.
function md.grid(e, x, y)
    if (e == nil or e.scale == 0) then return nil; end
    local u, v = md.to_uv(e, x, y);
    local mx, my = u * 512, v * 512;
    local col = math.floor((mx - 16) / 32);
    local row = math.floor((my - 16) / 32) + 1;
    if (col < 0 or col > 14 or row < 1 or row > 15) then return nil, mx, my; end
    return string.char(65 + col) .. '-' .. row, mx, my;
end

----------------------------------------------------------------------------------------------------
-- Where the player is (map entry), re-checked a couple of times a second
----------------------------------------------------------------------------------------------------
local cur = { zone = -1, floor = -1, entry = nil, t = 0 };
function md.current(zone, x, y, z)
    local now = os.clock();
    if (zone == cur.zone and now - cur.t < 0.5) then return cur.entry, cur.floor; end
    cur.t = now;
    local fl = md.floor_at(x, y, z);
    if (zone ~= cur.zone or fl ~= cur.floor) then
        cur.zone, cur.floor = zone, fl;
        cur.entry = md.entry(zone, fl);
    end
    return cur.entry, cur.floor;
end

return md;
