-- lights.lua : Abyssea's visitant lights, for the lines under the minimap.
-- The exact values come from the game's own readout (resting with /heal, the Conflux Surveyor, anything else):
--   "Visitant Light Intensity Pearlescent: 120 / Ebon: 0 Golden: 40 / Silvery: 30"
--   "Azure: 64 / Ruby: 0 / Amber: 32"
-- Between readouts each gain is added from the chat by its strength (so shown as about, "~"):
--   "Name's body emits a faint / a mild / a strong / an intense ... pearlescent light!"
-- Kept per character in lights.lua, since the lights stay with you between visits.
require('common');
local zd = require('core.zonedata');
local game = require('core.game');

local lights = { rev = 0 };

-- In the order the game reads them out
lights.ORDER = { 'pearl', 'ebon', 'golden', 'silvery', 'azure', 'ruby', 'amber' };
lights.NAMES = { pearl = 'Pearl', ebon = 'Ebon', golden = 'Golden', silvery = 'Silvery', azure = 'Azure', ruby = 'Ruby', amber = 'Amber' };
lights.COLORS = {
    pearl   = { 0.96, 0.95, 0.88 },
    ebon    = { 0.62, 0.55, 0.78 },
    golden  = { 1.00, 0.82, 0.30 },
    silvery = { 0.78, 0.82, 0.88 },
    azure   = { 0.38, 0.66, 1.00 },
    ruby    = { 1.00, 0.36, 0.42 },
    amber   = { 1.00, 0.62, 0.22 },
};
lights.CAPS = { pearl = 230, golden = 200, silvery = 200, ebon = 200, azure = 255, ruby = 255, amber = 255 };

local WORDS = { pearlescent = 'pearl', pearl = 'pearl', ebon = 'ebon', golden = 'golden', gold = 'golden',
    silvery = 'silvery', silver = 'silvery', azure = 'azure', ruby = 'ruby', amber = 'amber' };
-- a gain's strength -> about how much (the game only says how strong)
local STRENGTH = { faint = 8, mild = 16, strong = 32, intense = 64 };

-- The Abyssea zones (Konschtat, Tahrongi, La Theine, Attohwa, Misareaux, Vunkerl, Altepa, Uleguerand, Grauberg)
local ZONES = { [15] = true, [45] = true, [132] = true, [215] = true, [216] = true, [217] = true, [218] = true,
    [253] = true, [254] = true };
function lights.zone(zid)
    if (ZONES[zid]) then return true; end
    return (game.zone_name(zid) or ''):find('^Abyssea') ~= nil;
end

----------------------------------------------------------------------------------------------------
-- Saving: { [character] = { pearl = { n = 120, about = false }, ... } }
----------------------------------------------------------------------------------------------------
local DB = nil;
local function file() return zd.root() .. 'lights.lua'; end
local function load()
    if (DB ~= nil) then return DB; end
    local ok, res = pcall(function () return loadfile(file())(); end);
    DB = (ok and type(res) == 'table') and res or {};
    return DB;
end
local function save()
    pcall(zd.write_file, file(), '-- NeoScan: your Abyssea lights, per character\n', DB);
end

-- This character's lights: { pearl = { n, about }, ... } (a light not seen yet is missing)
function lights.get()
    local me = game.player_name();
    if (me == nil or me == '') then return nil; end
    local db = load();
    db[me] = db[me] or {};
    return db[me], me;
end

local function clean(s)
    s = s:gsub('[\30\31\127].', ''):gsub('[%z\1-\31]', '');
    return (s:gsub('^%s+', ''):gsub('%s+$', ''));
end

-- Lines that name a light, kept in lights_chat.txt (for matching the server's wording)
local function log_line(s)
    local f = io.open(zd.root() .. 'lights_chat.txt', 'a');
    if (f ~= nil) then f:write(os.date('%Y-%m-%d %H:%M:%S  '), s, '\n'); f:close(); end
end

local function line(s)
    local ls0 = s:lower();
    for w in ls0:gmatch('%a+') do if (WORDS[w] ~= nil) then log_line(s); break; end end
    local L, me = lights.get();
    if (L == nil) then return; end
    local ls = s:lower();

    -- the readout: two or more "Name: number" of the lights on one line
    local found = {};
    local n = 0;
    -- each light's name, then its number: "Pearlescent: 120", "Pearlescent light: 120", "Gold 40", "Ruby - 0"
    for pos, w, e in ls:gmatch('()(%a+)()') do
        local k = WORDS[w];
        if (k ~= nil) then
            local rest = ls:sub(e);
            local v = rest:match('^%s*light%s*[:=%-]?%s*(%d+)') or rest:match('^%s*[:=%-]?%s*(%d+)');
            if (v ~= nil) then found[k] = tonumber(v); n = n + 1; end
        end
    end
    -- (one alone counts when the line starts with it, or is the readout's first line)
    local first = WORDS[(ls:match('^(%a+)') or '')];
    if (n >= 2 or (n == 1 and (first ~= nil or ls:find('intensity', 1, true)))) then
        for k, v in pairs(found) do L[k] = { n = v, about = false }; end
        lights.rev = lights.rev + 1;
        save();
        return;
    end

    -- a gain: "Name's body emits a faint pearlescent light!" (only your own)
    local who, str, w = ls:match("^(.-)'s body emits an? (%a+) (%a+) light");
    if (who ~= nil and who == me:lower()) then
        local k = WORDS[w];
        if (k == nil) then return; end
        local add = STRENGTH[str] or 128;
        local cur = L[k];
        L[k] = { n = math.min(lights.CAPS[k] or 255, ((cur and cur.n) or 0) + add), about = true, unknown = (cur == nil) or cur.unknown };
        lights.rev = lights.rev + 1;
        save();
    end
end

function lights.on_text(e)
    if (e == nil or e.message == nil) then return; end
    if (not lights.zone(zd.zone)) then return; end
    for part in e.message:gmatch('[^\r\n\7]+') do
        local s = clean(part);
        -- not what people say ("Name : ...", "(Name) ...", "<Name> ...")
        -- ("Azure: 64 / ..." is the readout's second line, not someone called Azure)
        local first = (s:match('^(%a+)') or ''):lower();
        if (s ~= '' and (WORDS[first] ~= nil or not s:find('^%[?%d*%]?<?[%w_]+>? ?: ')) and not s:find('^%(%a+%)')
                and (s:lower():find('light', 1, true) or s:find('%a%s*[:=%-]?%s*%d'))) then
            line(s);
        end
    end
end

-- "123", "~123" (added up from the chat since the last readout), or "?" (never read out)
function lights.text(k)
    local L = lights.get();
    local v = L and L[k];
    if (v == nil) then return '?'; end
    if (v.unknown) then return '?+' .. v.n; end
    return (v.about and '~' or '') .. tostring(v.n);
end

function lights.clear()
    local L, me = lights.get();
    if (me ~= nil) then load()[me] = {}; save(); lights.rev = lights.rev + 1; end
end

return lights;
