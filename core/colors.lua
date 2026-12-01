-- colors.lua : how NMs, placeholders and tracked mobs look (the panel, the maps and the overlay share it)
--
-- NMs get a flowing two-colour effect; placeholders one solid colour.
local config = require('configs.config');

local colors = {};

-- { key, name, colour one, colour two } - NM names flow between the two
colors.NM_STYLES = {
    { 'ember',  'Ember',  { 1.00, 0.58, 0.22, 1 }, { 1.00, 0.30, 0.58, 1 } },
    { 'toxic',  'Toxic',  { 0.50, 1.00, 0.42, 1 }, { 0.25, 0.85, 0.95, 1 } },
    { 'frost',  'Frost',  { 0.55, 0.90, 1.00, 1 }, { 0.72, 0.52, 1.00, 1 } },
    { 'gilded', 'Gilded', { 1.00, 0.84, 0.36, 1 }, { 1.00, 0.98, 0.86, 1 } },
    { 'blood',  'Blood',  { 1.00, 0.28, 0.28, 1 }, { 0.80, 0.12, 0.50, 1 } },
};

-- { key, name, colour } - placeholders
colors.PH_COLORS = {
    { 'gold', 'Gold', { 1.00, 0.84, 0.38, 1 } },
    { 'red',  'Red',  { 1.00, 0.40, 0.40, 1 } },
    { 'pink', 'Pink', { 1.00, 0.45, 0.75, 1 } },
    { 'cyan', 'Cyan', { 0.45, 0.90, 1.00, 1 } },
};

colors.TRACK  = { 0.55, 1.00, 0.80, 1 };   -- a tracked mob that is neither NM nor placeholder
colors.CUSTOM = { 0.78, 0.70, 1.00, 1 };   -- custom mobs' names
colors.NPC    = { 0.62, 0.64, 0.72, 1 };   -- names that aren't mobs ("All" list)
colors.PARTY  = { 0.45, 0.80, 1.00, 1 };   -- party members on the maps
colors.ALLY   = { 0.62, 0.62, 1.00, 1 };   -- alliance members

-- The NM effect's two colours
function colors.nm()
    local k = config.get('nm_style');
    for _, s in ipairs(colors.NM_STYLES) do if (s[1] == k) then return s[3], s[4]; end end
    return colors.NM_STYLES[1][3], colors.NM_STYLES[1][4];
end

-- The placeholder colour
function colors.ph()
    local k = config.get('ph_color');
    for _, s in ipairs(colors.PH_COLORS) do if (s[1] == k) then return s[3]; end end
    return colors.PH_COLORS[1][3];
end

-- A marker's colour by kind ('nm', 'ph' or 'track'); NMs use the effect's first colour
function colors.kind(k)
    if (k == 'nm') then local c1 = colors.nm(); return c1; end
    if (k == 'ph') then return colors.ph(); end
    return colors.TRACK;
end

local function hsv(h, s, v)
    local c = v * s;
    local hp = (h % 1) * 6;
    local x = c * (1 - math.abs(hp % 2 - 1));
    local r, g, b = 0, 0, 0;
    if (hp < 1) then r, g = c, x elseif (hp < 2) then r, g = x, c elseif (hp < 3) then g, b = c, x
    elseif (hp < 4) then g, b = x, c elseif (hp < 5) then r, b = x, c else r, b = c, x end
    local m = v - c;
    return { r + m, g + m, b + m, 1 };
end

-- Every name in the zone gets its own colour: the names in alphabetical order, each one a golden-ratio
-- step round the colour wheel from the last (so neighbours never look alike). A name the zone doesn't
-- list (another zone's habitat, say) gets one from its letters.
local auto = { zone = nil, rev = nil, idx = {} };
function colors.auto(name)
    if (name == nil) then return { 1, 1, 1, 1 }; end
    local zd = require('core.zonedata');
    if (auto.zone ~= zd.zone or auto.rev ~= zd.rev) then
        local names, seen = {}, {};
        for n, _ in pairs(zd.by_name or {}) do if (not seen[n]) then seen[n] = true; names[#names + 1] = n; end end
        local ok, z = pcall(zd.z);
        if (ok and z and z.custom) then
            for n, _ in pairs(z.custom) do if (not seen[n]) then seen[n] = true; names[#names + 1] = n; end end
        end
        table.sort(names);
        auto.idx = {};
        for i, n in ipairs(names) do auto.idx[n] = i; end
        auto.zone, auto.rev = zd.zone, zd.rev;
    end
    local i = auto.idx[name];
    if (i == nil) then
        local h = 0;
        for k = 1, #name do h = (h * 31 + name:byte(k)) % 9973; end
        i = h;
    end
    local h = (0.07 + i * 0.6180339887) % 1;
    local v = (i % 3 == 0) and 0.86 or 1.0;              -- a little variety in brightness too
    return hsv(h, 0.62, v);
end

-- A tracked mob's marker colour: its own if one was picked for it, else (with "a colour for each mob"
-- on) its zone colour, else its kind's (NM / placeholder / tracked)
function colors.mob(k, name)
    local ok, c = pcall(function () return require('core.zonedata').color(name); end);
    if (ok and c ~= nil) then return { c[1], c[2], c[3], 1 }; end
    local ok2, on = pcall(function () return require('configs.config').get('mob_colors'); end);
    if (name ~= nil and (not ok2 or on ~= false)) then return colors.auto(name); end
    return colors.kind(k);
end

-- Options for theme.row_pick
function colors.nm_opts()
    local o = {};
    for _, s in ipairs(colors.NM_STYLES) do o[#o + 1] = { s[1], s[2] }; end
    return o;
end
function colors.ph_opts()
    local o = {};
    for _, s in ipairs(colors.PH_COLORS) do o[#o + 1] = { s[1], s[2] }; end
    return o;
end

-- The colour flowing along an NM's name: character i, now
function colors.flow(i, c1, c2, t)
    local u = 0.5 + 0.5 * math.sin((t or os.clock()) * 2.4 - i * 0.55);
    return { c1[1] + (c2[1] - c1[1]) * u, c1[2] + (c2[2] - c1[2]) * u, c1[3] + (c2[3] - c1[3]) * u, 1 };
end

return colors;
