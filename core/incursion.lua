-- incursion.lua : CatsEyeXI Crystal Warrior Incursions.
--
-- The phases, kill counts, bosses and where they are come from bg-wiki's CatsEyeXI page
-- (https://www.bg-wiki.com/ffxi/CatsEyeXI_Content/Crystal_Warrior_Incursions). Places are grid
-- squares on a zone map ('G-6', map #1); they're turned into a spot on the map from the map's own
-- grid. A spot you set yourself ("Set to where I stand") is kept and used instead.
--
-- What's going on in an incursion is read from the chat:
--   * the server's own lines: the incursion beginning, "Phase N", counts like "12/20", completion
--   * kills: "<someone> defeats the Orcish Fodder." / "The Orcish Fodder falls to the ground."
--     of the phase's monsters (counted when the server gives no count), and of its boss (phase done)
-- Lines that mention an incursion, a phase, a rallying point or an objective are written to
-- config\addons\neoscan\incursion_chat.txt, so the exact wording can be checked.
local zd     = require('core.zonedata');
local config = require('configs.config');
local pins   = require('core.pins');

local inc = {
    on = false,         -- an incursion going on
    zone = nil,
    phase = 1,
    killed = 0,
    need = nil,         -- kills wanted this phase (nil: from the table)
    counted = false,    -- the count came from the server (true) or from our own kill counting
    boss_up = false,    -- the phase's kills are done: its boss is next
    done = false,       -- the last boss is down
    started = nil,
    last_line = nil,    -- the last incursion line seen
    rev = 0,
};

-- [zone id] = { name, tier, players, cap, start = { 'F-8', map }, phases = { { cap, kill, mobs, boss, at = { grid, map }, rally = { grid, map }, opt } } }
inc.DATA = {
    [141] = { name = 'Fort Ghelsba', tier = 'Tier 1', players = '1-6', cap = '8-16', start = { 'F-8', 1 }, phases = {
        { cap = 8,  kill = 20, mobs = { 'Orcish Fodder', 'Orcish Grappler', 'Orcish Mesmerizer' }, boss = 'Orcish Martial', at = { 'G-6', 1 } },
        { cap = 10, kill = 20, mobs = { 'Orcish Fodder', 'Orcish Grappler', 'Orcish Mesmerizer' }, boss = 'Orcish Axesmith', at = { 'I-7', 1 },
          opt = 'Secret chest; Orcish Torcher (G-9/H-9); 2 Orcish Flamethrower' },
        { cap = 12, kill = 15, mobs = { 'Orcish Grunt', 'Orcish Neckchopper', 'Orcish Stonechucker' }, boss = 'Orcish Sieger', at = { 'I-9', 1 },
          opt = 'Secret chest; Sentinel Lizard (I-10); 3 Sentry Lizard' },
        { cap = 16, kill = 15, mobs = { 'Orcish Grunt', 'Orcish Neckchopper', 'Orcish Stonechucker' }, boss = 'Orcish Ironlord', at = { 'I-8', 1 },
          opt = 'Secret chest; Bronze Bat (H-8)' },
    } },
    [143] = { name = 'Palborough Mines', tier = 'Tier 1', players = '1-6', cap = '8-16', start = { 'I-8', 1 }, phases = {
        { cap = 8,  kill = 20, mobs = { 'Young Quadav', 'Amber Quadav', 'Amethyst Quadav' }, boss = 'Granite Quadav', at = { 'J-6', 2 } },
        { cap = 10, kill = 20, mobs = { 'Greater Quadav', 'Veteran Quadav', 'Onyx Quadav' }, boss = 'Quartz Quadav', at = { 'I-8', 2 },
          opt = 'Secret chest; Death Hare; 5 Pit Hare (F/G/H/I-6, map 2)' },
        { cap = 12, kill = 15, mobs = { 'Greater Quadav', 'Veteran Quadav', 'Onyx Quadav' }, boss = 'Obsidian Quadav', at = { 'J-8', 3 },
          opt = 'Secret chest; Brass Beetle (I-7, map 3)' },
        { cap = 16, kill = 15, mobs = { 'Old Quadav', 'Copper Quadav', 'Brass Quadav' }, boss = 'Marble Quadav', at = { 'G-8', 3 },
          opt = 'Secret chest (H-8 by the boat); Mine Stinger (G-7/8); 2 Scimitar Scorpion (J-6, G-7/8)' },
    } },
    [145] = { name = 'Giddeus', tier = 'Tier 1', players = '1-6', cap = '8-16', start = { 'H-5', 1 }, phases = {
        { cap = 8,  kill = 20, mobs = { 'Yagudo Initiate', 'Yagudo Scribe', 'Yagudo Acolyte' }, boss = 'Yagudo Scout', at = { 'J-9', 1 } },
        { cap = 10, kill = nil, mobs = {}, boss = 'Yagudo Sparrer', at = { 'F-6', 2 },
          opt = 'Secret chest; Venomous Bee (K-11); 5 Giddeus Pugil (F-4, H-4)' },
        { cap = 12, kill = 15, mobs = { 'Yagudo Persecutor', 'Yagudo Piper', 'Yagudo Mendicant' }, boss = 'Yagudo Conjurer', at = { 'J-11', 1 },
          opt = 'Secret chest; ??? Pugil (G-10); 5 Earth Eater' },
        { cap = 16, kill = 15, mobs = { 'Yagudo Votary', 'Yagudo Priest', 'Yagudo Theologist' }, boss = 'Yagudo Seer', at = { 'H-14', 1 },
          opt = 'Secret chest; Dust Eater (H-12); 5 Digger Wasp' },
    } },
    [193] = { name = 'Ordelle\'s Caves', tier = 'Tier 1 (caves)', players = '1-3', cap = '15-30', start = { 'H-3', 2 }, phases = {
        { cap = 15, kill = 10, mobs = { 'Stink Bat', 'Stag Crab' }, boss = 'Crusty Carl', at = { 'F-3', 2 } },
        { cap = 18, kill = 10, mobs = { 'Goblin Ambusher', 'Goblin Butcher', 'Goblin Tinkerer' }, boss = 'Goblin Marauder', at = { 'I-7', 1 } },
        { cap = 20, kill = 10, mobs = { 'Stalking Sapling', 'Hognosed Bat', 'Fly Agaric' }, boss = 'Frogotten Mold', at = { 'G-8', 1 } },
        { cap = 22, kill = 10, mobs = { 'Goblin Leecher', 'Goblin Mugger', 'Goblin Gambler' }, boss = 'Clubsnout Oxlix', at = { 'G-9', 1 } },
        { cap = 24, kill = 10, mobs = { 'Dung Beetle', 'Vorpal Bunny' }, boss = 'Bigshell Billy', at = { 'I-9', 1 } },
        { cap = 26, kill = 10, mobs = { 'Poison Leech', 'Jelly' }, boss = 'Jolly Jelly', at = { 'H-8', 1 } },
        { cap = 28, kill = 10, mobs = { 'Targe Beetle' }, boss = 'Terrortooth', at = { 'H-12', 1, 15 } },     -- (map 15, as NeoScan numbers them)
        { cap = 30, kill = 10, mobs = { 'Goblin Shaman', 'Goblin Furrier', 'Goblin Smithy' }, boss = 'Charming Clairy', at = { 'H-11', 3 } },
    } },
    [191] = { name = 'Dangruf Wadi', tier = 'Tier 1 (caves)', players = '1-3', cap = '15-30', start = { 'E-10', 1 },
      note = 'Start on the ledge at E-10: pass the secret area, drop down south, then head north. Boss places aren\'t known yet.', phases = {
        { cap = 15, kill = 10, mobs = { 'Rock Lizard', 'Hoarder Hare', 'Wadi Crab' }, boss = 'Geyser King' },
        { cap = 18, kill = 10, mobs = { 'Goblin Ambusher', 'Goblin Butcher', 'Goblin Tinkerer' }, boss = 'Goblin Looter' },
        { cap = 20, kill = 10, mobs = { 'Witchetty Grub', 'Couloir Leech', 'Stone Eater' }, boss = 'Tunnel Grub' },
        { cap = 22, kill = 10, mobs = { 'Steam Lizard', 'Goblin Fisher', 'Goblin Brigand' }, boss = 'Scalehide' },
        { cap = 24, kill = 10, mobs = { 'Goblin Headsman', 'Goblin Healer', 'Goblin Conjurer' }, boss = 'Goblin Sapper' },
        { cap = 26, kill = 10, mobs = { 'Fume Lizard', 'Wadi Crab' }, boss = 'Thermal Pincer' },
        { cap = 28, kill = 10, mobs = { 'Goblin Bladesmith', 'Goblin Bushwhacker' }, boss = 'Goblin Foreman' },
        { cap = 30, kill = 10, mobs = { 'Goblin Bushwhacker', 'Goblin Conjurer', 'Fume Lizard', 'Steam Lizard' }, boss = 'Wadi Wyrm' },
    } },
    [198] = { name = 'Maze of Shakhrami', tier = 'Tier 1 (caves)', players = '1-3', cap = '15-30', start = { 'C-9', 1 }, phases = {
        { cap = 15, kill = 10, mobs = { 'Goblin Ambusher', 'Goblin Butcher', 'Goblin Tinkerer', 'Stink Bat', 'Maze Maker' }, boss = 'Scarlet Swarm', at = { 'D-8', 1 } },
        { cap = 18, kill = 10, mobs = { 'Combat Crawler', 'Carnivorous Crawler' }, boss = 'Jade Crawler', at = { 'G-7', 1 } },
        { cap = 20, kill = 10, mobs = { 'Maze Scorpion', 'Carnivorous Crawler' }, boss = 'Shell Reaper', at = { 'H-5', 2 } },
        { cap = 22, kill = 10, mobs = { 'Goblin Mugger', 'Goblin Leecher', 'Goblin Gambler' }, boss = 'Goblin Pillager', at = { 'J-8', 2 } },
        { cap = 24, kill = 10, mobs = { 'Wight', 'Ghoul', 'Carnivorous Crawler' }, boss = 'Marrow Wendigo', at = { 'J-9', 1 } },
        { cap = 26, kill = 10, mobs = { 'Crypterpillar', 'Bleeder Leech', 'Warren Bat', 'Chaser Bat' }, boss = 'Toxic Jelly', at = { 'J-8', 1 } },
        { cap = 28, kill = 10, mobs = { 'Crypterpillar', 'Bleeder Leech', 'Warren Bat', 'Chaser Bat' }, boss = 'Sapphire Leech', at = { 'J-6', 1 } },
        { cap = 30, kill = 10, mobs = { 'Wight' }, boss = 'Crypt Watcher', at = { 'F-8', 2 } },
    } },
    [149] = { name = 'Davoi', tier = 'Tier 2', players = '1-6', cap = '20-50', start = { 'J-8', 1 }, phases = {
        { cap = 20, kill = 15, mobs = { 'Orcish Fighter', 'Orcish Serjeant', 'Orcish Cursemaker' }, boss = 'Orcish Marcher', at = { 'K-7', 1 } },
        { cap = 30, kill = 20, mobs = { 'Orcish Beastrider', 'Orcish Nightraider', 'Orcish Impaler', 'Orcish Brawlerzer' }, boss = 'Orcish Spearman', at = { 'J-11', 1 },
          opt = 'Secret chest; Battle Lizard (L-9)' },
        { cap = 40, kill = 15, mobs = { 'Orcish Footsoldier', 'Orcish Bowshooter', 'Orcish Trooper', 'Orcish Gladiator' }, boss = 'Orcish Savager', at = { 'H-10', 1 },
          opt = 'Secret chest; River Morbol (I-9)' },
        { cap = 50, kill = 10, mobs = { 'Orcish Veteran', 'Orcish Predator', 'Orcish Warchief', 'Orcish Zerker' }, boss = 'Orcish Watcher', at = { 'H-9', 1 },
          opt = 'Secret chest; Orcish Warcat (F-10); 5 Geezard (E/F/G-9/10)' },
    } },
    [147] = { name = 'Beadeaux', tier = 'Tier 2', players = '1-6', cap = '20-50', start = { 'G-7', 1 }, phases = {
        { cap = 20, kill = 15, mobs = {}, boss = 'Flint Quadav', at = { 'F-7', 2 } },
        { cap = 30, kill = 20, mobs = {}, boss = 'Opal Quadav', at = { 'H-10', 1 }, opt = 'Secret chest' },
        { cap = 40, kill = 15, mobs = {}, boss = 'Aged Quadav', at = { 'L-7', 1 }, opt = 'Secret chest' },
        { cap = 50, kill = 10, mobs = {}, boss = 'Bismuth Quadav', at = { 'K-7', 1 }, opt = 'Secret chest' },
    } },
    [151] = { name = 'Castle Oztroja', tier = 'Tier 2', players = '1-6', cap = '20-50', start = { 'G-9', 1 }, phases = {
        { cap = 20, kill = 15, mobs = { 'Yagudo Votary', 'Yagudo Priest', 'Yagudo Theologist' }, boss = 'Yagudo Bouncer', at = { 'I-9', 1 } },
        { cap = 30, kill = 20, mobs = { 'Yagudo Herald', 'Yagudo Interrogator', 'Yagudo Oracle', 'Yagudo Drummer' }, boss = 'Yagudo Diviner', at = { 'G-9', 2 }, opt = 'Secret chest' },
        { cap = 40, kill = 15, mobs = { 'Yagudo Conquistador', 'Yagudo Lutenist', 'Yagudo Prior', 'Yagudo Zealot' }, boss = 'Yagudo Whistler', at = { 'H-8', 6 }, opt = 'Secret chest' },
        { cap = 50, kill = 10, mobs = { 'Yagudo Chanter', 'Yagudo Abbot', 'Yagudo Sentinel', 'Yagudo Inquisitor' }, boss = 'Yagudo Keeper', at = { 'I-11', 3 },
          opt = 'Secret chest; Yagudo Sucker (H-9, map 3)' },
    } },
    [54] = { name = 'Arrapago Reef', tier = 'Tier 3 (Imperial)', players = 'party', cap = '75', phases = {
        { kill = 15, mobs = {}, boss = 'Serpent Queen' },
        { kill = 15, mobs = {}, boss = 'Lamia Warchief', rally = { 'H-7', 1 } },
        { kill = 15, mobs = {}, boss = 'Lamia Sultana', rally = { 'G-8', 1 } },
        { kill = 10, mobs = {}, boss = 'Chimeric Fiend', rally = { 'I-8', 1 } },
        { kill = 10, mobs = {}, boss = 'Medusa', rally = { 'H-8', 1 } },
    } },
    [62] = { name = 'Halvung', tier = 'Tier 3 (Imperial)', players = 'party', cap = '75', phases = {
        { kill = 15, mobs = {}, boss = 'Troll Warlord' },
        { kill = 15, mobs = {}, boss = 'Troll Champion', rally = { 'I-6', 1 } },
        { kill = 15, mobs = {}, boss = 'Troll Tyrant', rally = { 'K-8', 1 } },
        { kill = 10, mobs = {}, boss = 'Infernaljaw', rally = { 'I-9', 1 } },
        { kill = 10, mobs = {}, boss = 'Gurfurlur', rally = { 'G-9', 1 } },
    } },
    [65] = { name = 'Mamook', tier = 'Tier 3 (Imperial)', players = 'party', cap = '75', phases = {
        { boss = nil }, { boss = nil }, { boss = nil }, { boss = nil }, { boss = 'Gulool Ja Ja' },
    } },
};

function inc.here(zid) return inc.DATA[zid or zd.zone]; end

----------------------------------------------------------------------------------------------------
-- Places: a grid square on one of the zone's maps -> a spot. Spots you set yourself win.
----------------------------------------------------------------------------------------------------
local SPOTS = nil;     -- [zid] = { ['p2boss'] = { x, y, z }, ... }
local function spots_file() return zd.root() .. 'incursion.lua'; end
local function spots()
    if (SPOTS ~= nil) then return SPOTS; end
    SPOTS = {};
    local ok, res = pcall(function () return loadfile(spots_file())(); end);
    if (ok and type(res) == 'table' and type(res.spots) == 'table') then
        for k, v in pairs(res.spots) do SPOTS[tonumber(k) or k] = v; end
    end
    return SPOTS;
end
local function save_spots()
    zd.write_file(spots_file(), '-- NeoScan: incursion places you set yourself\n', { spots = spots() });
end

-- The zone's maps in the order the game numbers them (Map #1, #2, ...)
local function nth_map(zid, n)
    local md = require('core.mapdata');
    local list = md.entries(zid);
    return list[n or 1] or list[1];
end
inc.nth_map = nth_map;

-- A grid square ('G-6') on map #n (or on the map NeoScan numbers floor, when given) -> east, north, floor
function inc.grid_spot(zid, grid, n, floor)
    if (grid == nil) then return nil; end
    local col, row = grid:match('^(%a)%-(%d+)');
    if (col == nil) then return nil; end
    local e = nil;
    if (floor ~= nil) then e = require('core.mapdata').entry(zid, floor); end
    e = e or nth_map(zid, n);
    if (e == nil or e.scale == 0) then return nil; end
    local c = col:upper():byte() - 65;
    local mx = 16 + c * 32 + 16;
    local my = 16 + (tonumber(row) - 1) * 32 + 16;
    local x, y = require('core.mapdata').from_uv(e, mx / 512, my / 512);
    return x, y, e.floor;
end

-- Every place in a zone's incursion: { key, label, kind ('start'|'rally'|'boss'), phase, grid, map, x, y, z, floor, own }
function inc.points(zid)
    local d = inc.DATA[zid];
    if (d == nil) then return {}; end
    local out = {};
    local own = spots()[zid] or {};
    local function add(key, label, kind, ph, where)
        local o = own[key];
        local p = { key = key, label = label, kind = kind, phase = ph };
        if (where ~= nil) then p.grid, p.map = where[1], where[2]; end
        if (o ~= nil) then
            p.x, p.y, p.z, p.floor, p.own = o[1], o[2], o[3], o[4], true;
        elseif (where ~= nil) then
            p.x, p.y, p.floor = inc.grid_spot(zid, where[1], where[2], where[3]);
        end
        out[#out + 1] = p;
    end
    add('start', 'Start: rallying point', 'start', 1, d.start);
    for i, ph in ipairs(d.phases) do
        if (ph.rally ~= nil) then add('p' .. i .. 'rally', ('Phase %d rallying point'):fmt(i), 'rally', i, ph.rally); end
        if (ph.boss ~= nil) then
            -- the boss the server has named for this phase, where it says (unless that's the page's square
            -- already, which may carry a map fix): one place for the marker and the guide alike
            local where = ph.at;
            local o = inc.objective_at;
            if (inc.on and inc.zone == zid and inc.phase == i and o ~= nil and o.grid ~= nil
                    and not (where ~= nil and where[1] == o.grid and (o.map == nil or o.map == where[2]))) then
                where = { o.grid, o.map or (where and where[2]) or 1 };
            end
            add('p' .. i .. 'boss', ('Phase %d boss: %s'):fmt(i, ph.boss), 'boss', i, where);
        end
    end
    return out;
end

function inc.point(zid, key)
    for _, p in ipairs(inc.points(zid)) do if (p.key == key) then return p; end end
    return nil;
end

-- "Set to where I stand": keep this spot for the place
function inc.set_spot(zid, key, x, y, z, floor)
    local s = spots();
    s[zid] = s[zid] or {};
    s[zid][key] = { math.floor(x * 10 + 0.5) / 10, math.floor(y * 10 + 0.5) / 10, z and (math.floor(z * 10 + 0.5) / 10) or nil, floor };
    save_spots();
    inc.rev = inc.rev + 1;
end
-- Put a place on another map (floor): the same grid square there, or the same spot when there's no square
function inc.move_to_map(zid, key, floor)
    local p = nil;
    for _, q in ipairs(inc.points(zid)) do if (q.key == key) then p = q; break; end end
    if (p == nil) then return false; end
    local x, y = nil, nil;
    if (p.grid ~= nil) then x, y = inc.grid_spot(zid, p.grid, nil, floor); end
    if (x == nil) then x, y = p.x, p.y; end
    if (x == nil) then return false; end
    inc.set_spot(zid, key, x, y, nil, floor);
    return true;
end

function inc.clear_spot(zid, key)
    local s = spots();
    if (s[zid] ~= nil) then s[zid][key] = nil; save_spots(); end
    inc.rev = inc.rev + 1;
end

----------------------------------------------------------------------------------------------------
-- Guiding: one pin (marked as the incursion's) that the guide line follows
----------------------------------------------------------------------------------------------------
function inc.guide_to(zid, key, quiet)
    local p = inc.point(zid, key);
    if (p == nil or p.x == nil) then
        if (not quiet) then inc.say('No spot known for that yet: stand there and use "Set to where I stand".'); end
        return false;
    end
    -- the incursion pin: reused, moved to the new place
    local list = pins.zone(zid);
    local pn = nil;
    for _, q in ipairs(list) do if (q.inc) then pn = q; break; end end
    if (pn == nil) then
        pn = pins.add(zid, p.x, p.y, p.z, p.label, p.floor);
        pn.inc = true;
    end
    pn.x, pn.y, pn.z, pn.floor, pn.name = p.x, p.y, p.z, p.floor, 'Incursion: ' .. p.label;
    pn.c, pn.icon, pn.bonus = { 1.0, 0.55, 0.20 }, (p.kind == 'boss') and 'alert' or 'flag', nil;
    pins.touch();
    pins.set_guide(zid, pn.id);
    if (not quiet) then inc.say(('Guiding you to %s%s.'):fmt(p.label, p.grid and (' (' .. p.grid .. ', map ' .. (p.map or 1) .. ')') or '')); end
    return true;
end

-- Guide to the server's last "Defeat X at (grid)" objective (your own spot for the boss wins)
-- The bonus objective: seconds left (nil when there's none)
function inc.bonus_left()
    local b = inc.bonus;
    if (b == nil) then return nil; end
    local left = b.until_t - os.time();
    if (left <= 0) then inc.bonus_last = { who = b.who, ok = false, t = os.time() }; inc.bonus = nil; inc.rev = inc.rev + 1; return nil; end
    return left;
end

-- A guide to the bonus objective's square (on the map it names, else the one you're on)
-- The bonus objective while it's on (not done, not run out), or nil
function inc.bonus_active()
    local b = inc.bonus;
    if (b == nil or not inc.on or inc.zone ~= zd.zone) then return nil; end
    if (b.until_t ~= nil and os.time() > b.until_t) then return nil; end
    if (b.need ~= nil and (b.got or 0) >= b.need) then return nil; end
    return b;
end

-- The bonus is the target until it's done or runs out (setting): nothing else takes the incursion's line meanwhile
function inc.bonus_first()
    local b = inc.bonus_active();
    return b ~= nil and b.who ~= nil and config.get('inc_guide_bonus') ~= false;
end

function inc.guide_bonus(zid)
    local b = inc.bonus;
    if (b == nil or b.grid == nil) then return false; end
    local n = b.map;
    if (n == nil) then
        local pe = GetPlayerEntity();
        local md = require('core.mapdata');
        if (pe ~= nil) then
            local L = pe.Movement.LocalPosition;
            local e = md.current(zid, L.X, L.Y, L.Z);
            for i, en in ipairs(md.entries(zid)) do if (e ~= nil and en.floor == e.floor) then n = i; end end
        end
    end
    local x, y, fl = inc.grid_spot(zid, b.grid, n or 1);
    if (x == nil) then return false; end
    local pn = nil;
    for _, q in ipairs(pins.zone(zid)) do if (q.inc) then pn = q; break; end end
    if (pn == nil) then pn = pins.add(zid, x, y, nil, b.who, fl); pn.inc = true; end
    pn.x, pn.y, pn.z, pn.floor, pn.bonus = x, y, nil, fl, true;
    pn.name, pn.c, pn.icon = ('Bonus: %s (%s)'):fmt(b.who, b.grid), { 1.0, 0.85, 0.25 }, 'star';
    pins.touch();
    pins.set_guide(zid, pn.id);
    inc.say(('Guiding you to the bonus target, %s at %s.'):fmt(b.who, b.grid));
    return true;
end

function inc.guide_objective(zid)
    local o = inc.objective_at;
    if (o == nil) then return false; end
    local key = 'p' .. inc.phase .. 'boss';
    local own = (spots()[zid] or {})[key];
    local pt = inc.point(zid, key);
    local x, y, z, fl;
    if (own ~= nil) then
        x, y, z, fl = own[1], own[2], own[3], own[4];
    elseif (pt ~= nil and pt.x ~= nil) then
        -- (the same place the map's boss marker shows)
        x, y, z, fl = pt.x, pt.y, pt.z, pt.floor;
    else
        local n = o.map;
        if (n == nil) then
            -- the map you're on
            local pe = GetPlayerEntity();
            local md = require('core.mapdata');
            if (pe ~= nil) then
                local L = pe.Movement.LocalPosition;
                local e = md.current(zid, L.X, L.Y, L.Z);
                for i, en in ipairs(md.entries(zid)) do if (e ~= nil and en.floor == e.floor) then n = i; end end
            end
        end
        x, y, fl = inc.grid_spot(zid, o.grid, n or 1);
    end
    if (x == nil) then return false; end
    local pn = nil;
    for _, q in ipairs(pins.zone(zid)) do if (q.inc) then pn = q; break; end end
    if (pn == nil) then pn = pins.add(zid, x, y, z, o.who, fl); pn.inc = true; end
    pn.x, pn.y, pn.z, pn.floor = x, y, z, fl;
    pn.name, pn.c, pn.icon, pn.bonus = ('Incursion: %s (%s)'):fmt(o.who, o.grid), { 1.0, 0.55, 0.20 }, 'alert', nil;
    pins.touch();
    pins.set_guide(zid, pn.id);
    inc.say(('Guiding you to %s at %s.'):fmt(o.who, o.grid));
    return true;
end

-- The next place after a phase: its rallying point when known, else a "Rallying Point" the client can
-- see, else the next phase's boss
function inc.guide_next()
    local d = inc.DATA[inc.zone];
    if (d == nil) then return; end
    -- (a bonus target with a place: it's the target until it's done or runs out)
    if (inc.bonus_first() and inc.bonus.grid ~= nil and inc.guide_bonus(inc.zone)) then return; end
    local ph = d.phases[inc.phase];
    if (ph == nil) then return; end
    if (ph.rally ~= nil and inc.guide_to(inc.zone, 'p' .. inc.phase .. 'rally', true)) then
        inc.say(('Phase %d: guiding you to its rallying point.'):fmt(inc.phase));
        return;
    end
    local rp = inc.find_entity('Rallying Point');
    if (rp ~= nil) then
        local list = pins.zone(inc.zone);
        local pn = nil;
        for _, q in ipairs(list) do if (q.inc) then pn = q; break; end end
        if (pn == nil) then pn = pins.add(inc.zone, rp.x, rp.y, rp.z, 'Rallying Point'); pn.inc = true; end
        pn.x, pn.y, pn.z, pn.name, pn.floor = rp.x, rp.y, rp.z, ('Incursion: phase %d rallying point'):fmt(inc.phase), pins.map_at(inc.zone, rp.x, rp.y, rp.z);
        pn.c, pn.icon, pn.bonus = { 1.0, 0.55, 0.20 }, 'flag', nil;
        pins.touch();
        pins.set_guide(inc.zone, pn.id);
        inc.say(('Phase %d: guiding you to the Rallying Point.'):fmt(inc.phase));
        return;
    end
    -- no rallying point: the phase starts with its monsters, so no guiding to its boss yet (that comes with
    -- the server's "Defeat <boss> at (J-9)" once the kills are done). The last guide (the old boss) goes.
    local g = pins.guided(inc.zone);
    if (g ~= nil and g.inc) then pins.set_guide(nil, nil); end
end

-- The nearest thing the client can see whose name has `what` in it: { x, y, z, name } or nil
function inc.find_entity(what)
    local best, bd = nil, math.huge;
    pcall(function ()
        local ent = AshitaCore:GetMemoryManager():GetEntity();
        local pe = GetPlayerEntity();
        local px, py = pe and pe.Movement.LocalPosition.X or 0, pe and pe.Movement.LocalPosition.Y or 0;
        for i = 0, 2303 do
            local n = ent:GetName(i);
            if (n ~= nil and n ~= '' and n:lower():find(what:lower(), 1, true) and bit.band(ent:GetRenderFlags0(i), 0x200) == 0x200) then
                local x, y = ent:GetLocalPositionX(i), ent:GetLocalPositionY(i);
                local d = (x - px) ^ 2 + (y - py) ^ 2;
                if (d < bd) then best, bd = { x = x, y = y, z = ent:GetLocalPositionZ(i), name = n }, d; end
            end
        end
    end);
    return best;
end

----------------------------------------------------------------------------------------------------
-- State
----------------------------------------------------------------------------------------------------
inc.say = function (msg) print('[NeoScan] ' .. msg); end    -- (neoscan.lua gives its own)

-- The monsters the server named for the phase ("New Objective: Defeat 20 enemies (A, B, C)"): they beat the
-- page's list, which can be off by a phase. Kept until a boss objective replaces it (the line can come just
-- before the "Phase #2" line, so a phase change doesn't clear it).
inc.obj_list = nil;     -- { mobs = { ... }, need = 20 }
inc.bonus = nil;        -- { who, grid, map, until_t }: the bonus objective while it lasts

function inc.phase_mobs()
    if (inc.obj_list ~= nil) then return inc.obj_list.mobs; end
    local d = inc.DATA[inc.zone];
    local ph = d and d.phases[inc.phase];
    return ph and ph.mobs or {};
end

local function need()
    if (inc.need ~= nil) then return inc.need; end
    if (inc.obj_list ~= nil and inc.obj_list.need ~= nil) then return inc.obj_list.need; end
    local d = inc.DATA[inc.zone];
    local ph = d and d.phases[inc.phase];
    return ph and ph.kill or nil;
end
inc.need_now = need;

function inc.begin(zid)
    inc.obj_list, inc.bonus = nil, nil;
    if (inc.DATA[zid] == nil) then return false; end
    inc.on, inc.zone, inc.phase, inc.killed, inc.need, inc.counted = true, zid, 1, 0, nil, false;
    inc.boss_up, inc.done, inc.started = false, false, os.time();
    inc.rev = inc.rev + 1;
    inc.say(('Incursion begun: %s. Phase 1 - kill %s.'):fmt(inc.DATA[zid].name, need() and tostring(need()) or '?'));
    return true;
end

function inc.stop()
    inc.on = false;
    inc.obj_list, inc.bonus = nil, nil;
    inc.rev = inc.rev + 1;
    -- the incursion pin goes
    if (inc.zone ~= nil) then
        for _, q in ipairs(pins.zone(inc.zone)) do if (q.inc) then pins.remove(inc.zone, q.id); break; end end
    end
end

-- A phase's kills are done: the boss is next
local function kills_done()
    if (inc.boss_up) then return; end
    inc.boss_up = true;
    inc.rev = inc.rev + 1;
    local d = inc.DATA[inc.zone];
    local ph = d and d.phases[inc.phase];
    inc.say(('Phase %d: kills done%s.'):fmt(inc.phase, (ph and ph.boss) and (' - the boss is ' .. ph.boss .. ((ph.at and (' (' .. ph.at[1] .. ', map ' .. ph.at[2] .. ')')) or '')) or ''));
    if (config.get('inc_guide_boss') and ph and ph.boss and not inc.bonus_first()) then inc.guide_to(inc.zone, 'p' .. inc.phase .. 'boss', true); end
end

-- The phase's boss is down: on to the next phase (or done)
function inc.phase_done()
    local d = inc.DATA[inc.zone];
    if (d == nil) then return; end
    inc.say(('Phase %d complete.'):fmt(inc.phase));
    if (inc.phase >= #d.phases) then
        inc.done = true;
        inc.say(('%s incursion complete!'):fmt(d.name));
        inc.stop();
        return;
    end
    inc.phase = inc.phase + 1;
    inc.killed, inc.need, inc.counted, inc.boss_up, inc.objective, inc.objective_at = 0, nil, false, false, nil, nil;
    inc.rev = inc.rev + 1;
    inc.say(('Phase %d - kill %s.'):fmt(inc.phase, need() and tostring(need()) or '?'));
    if (config.get('inc_autoguide')) then inc.guide_next(); end
end

function inc.set_phase(n)
    local d = inc.DATA[inc.zone or zd.zone];
    if (d == nil) then return; end
    if (not inc.on) then inc.on, inc.zone, inc.started = true, zd.zone, os.time(); end
    inc.phase = math.max(1, math.min(#d.phases, n));
    inc.killed, inc.need, inc.counted, inc.boss_up, inc.objective, inc.objective_at = 0, nil, false, false, nil, nil;
    inc.rev = inc.rev + 1;
end

function inc.add_kills(n)
    inc.killed = math.max(0, inc.killed + n);
    inc.rev = inc.rev + 1;
    local want = need();
    if (want ~= nil and inc.killed >= want) then kills_done(); end
end

----------------------------------------------------------------------------------------------------
-- Reading the chat
----------------------------------------------------------------------------------------------------
local function clean(s)
    s = s:gsub('[\30\31\127].', ''):gsub('[%z\1-\8\11-\31]', '');
    return (s:gsub('^%s+', ''):gsub('%s+$', ''));
end

local KEYWORDS = { 'incursion', 'phase', 'rallying', 'rally point', 'objective', 'beastman banner', 'level cap', 'level restriction' };
-- (the server's own lines look like:  Incursion [Maze of Shakhrami] Phase #5 3/10
--                                    New Objective: Defeat Marrow Wendigo at (J-9)!)

local function log_line(s)
    if (not config.get('inc_log')) then return; end
    local f = io.open(zd.root() .. 'incursion_chat.txt', 'a');
    if (f ~= nil) then f:write(os.date('%Y-%m-%d %H:%M:%S  '), s, '\n'); f:close(); end
end

local function is_phase_mob(name)
    local d = inc.DATA[inc.zone];
    local ph = d and d.phases[inc.phase];
    if (ph == nil) then return false, false; end
    local ln = name:lower();
    if (ph.boss ~= nil and ln == ph.boss:lower()) then return false, true; end
    if (inc.objective_at ~= nil and ln == inc.objective_at.who:lower()) then return false, true; end
    local list = inc.phase_mobs();
    for _, m in ipairs(list) do if (ln == m:lower()) then return true, false; end end
    -- no list for this phase (the page doesn't give one): any monster counts
    return (#list == 0), false;
end

function inc.on_text(e)
    if (e == nil or e.message == nil) then return; end
    local s = clean(e.message);
    if (s == '' or s:lower():find('neoscan', 1, true)) then return; end     -- (not our own lines)
    local ls = s:lower();
    local zid = zd.zone;
    local here = inc.DATA[zid] ~= nil;

    -- incursion lines from the server
    local hit = false;
    for _, k in ipairs(KEYWORDS) do if (ls:find(k, 1, true)) then hit = true; break; end end
    if (hit and here) then
        log_line(s);
        inc.last_line = s;
        -- Bonus objectives - every line about one is handled here, and nothing else reads it (its "3/5" isn't the phase's):
        --   "Bonus Objective: Defeat Venomous Bee at (K-11) (Map #1)! (Expires in 10 Minutes)"   one mob, where
        --   "Bonus Objective: Defeat 5 War Lizard! (Expires in 10 Minutes)"                       a count of them
        --   "Bonus Objective: Find the hidden chest! (Expires in 10 Minutes)"                     something else
        --   "Incursion [Davoi] Bonus Objective: War Lizard 3/5"                                   progress
        --   "Incursion [Davoi] Bonus Objective Complete!"                                         done
        if (ls:find('bonus objective', 1, true)) then
            if (inc.on) then inc.on_bonus(s, ls, zid); end
            return;
        end
        -- beginning
        if (ls:find('incursion', 1, true) and (ls:find('begun', 1, true) or ls:find('begins', 1, true) or ls:find('started', 1, true)
            or ls:find('commence', 1, true) or ls:find('has begun', 1, true) or ls:find('underway', 1, true))) then
            if (not inc.on or inc.zone ~= zid) then inc.begin(zid); end
        end
        -- completion of the whole thing
        if (inc.on and ls:find('incursion', 1, true) and (ls:find('complete', 1, true) or ls:find('victory', 1, true) or ls:find('cleared', 1, true))
            and not ls:find('phase', 1, true)) then
            inc.done = true;
            inc.say(('%s incursion complete!'):fmt(inc.DATA[zid].name));
            inc.stop();
            return;
        end
        -- "Phase N"
        local pn = tonumber(ls:match('phase%s*#?%s*(%d+)'));
        if (pn ~= nil) then
            if (not inc.on or inc.zone ~= zid) then
                -- picked up partway through (loaded mid-incursion, or the start line was missed): go straight to this phase
                inc.on, inc.zone, inc.started, inc.done = true, zid, os.time(), false;
                inc.phase, inc.killed, inc.need, inc.counted, inc.boss_up = pn, 0, nil, false, false;
                inc.rev = inc.rev + 1;
                inc.say(('Incursion in %s: phase %d.'):fmt(inc.DATA[zid].name, pn));
            end
            if (pn ~= inc.phase) then
                local was = inc.phase;
                inc.phase = math.max(1, math.min(#inc.DATA[zid].phases, pn));
                inc.killed, inc.need, inc.counted, inc.boss_up, inc.objective, inc.objective_at = 0, nil, false, false, nil, nil;
                inc.rev = inc.rev + 1;
                if (pn > was and config.get('inc_autoguide')) then inc.guide_next(); end
            end
        end
        -- "New Objective: Defeat 20 enemies (Yagudo Persecutor, Yagudo Piper, Yagudo Mendicant)"
        local kn, klist = s:match('[Nn]ew [Oo]bjective:%s*[Dd]efeat (%d+) enem%a*%s*%((.-)%)');
        if (kn ~= nil and inc.on) then
            local mobs = {};
            for m in klist:gmatch('[^,]+') do
                m = m:gsub('^%s+', ''):gsub('%s+$', '');
                if (m ~= '') then mobs[#mobs + 1] = m; end
            end
            inc.obj_list = { mobs = mobs, need = tonumber(kn) };
            inc.boss_up, inc.objective_at = false, nil;
            -- a kill objective: whatever guide was on a boss lets go
            local g = pins.guided(zid);
            if (g ~= nil and g.inc) then pins.set_guide(nil, nil); end
            if (not inc.counted) then inc.need = tonumber(kn); end
            inc.rev = inc.rev + 1;
        end
        -- "New Objective: Defeat Marrow Wendigo at (J-9) (Map #1)!"
        local obj = s:match('[Nn]ew [Oo]bjective:%s*(.-)%s*!?$');
        if (obj ~= nil and inc.on) then
            inc.objective = obj;
            inc.rev = inc.rev + 1;
            local who, grid = obj:match('^[Dd]efeat (.-) at %((%a%-%d+)%)');
            if (who ~= nil) then
                local d = inc.DATA[zid];
                local ph = d.phases[inc.phase];
                inc.obj_list = nil;     -- (the kills are done: it's the boss now)
                -- the boss the server names, where it says; on the map it says, or the page's, else the one you're on
                local mapn = tonumber(obj:match('%([Mm]ap #(%d+)%)'));
                if (mapn == nil and ph ~= nil and ph.at ~= nil and ph.boss ~= nil and ph.boss:lower() == who:lower()) then mapn = ph.at[2]; end
                if (ph ~= nil and ph.boss == nil) then ph.boss = who; end
                inc.boss_up = true;
                inc.objective_at = { who = who, grid = grid, map = mapn };
                -- (after the bonus, when one's on: guided there once it's done or runs out)
                if (config.get('inc_guide_boss') and not inc.bonus_first()) then inc.guide_objective(zid); end
            end
        end
        -- "12/20" or "12 / 20"
        local a, b = ls:match('(%d+)%s*/%s*(%d+)');
        if (a ~= nil and inc.on) then
            inc.killed, inc.need, inc.counted = tonumber(a), tonumber(b), true;
            inc.rev = inc.rev + 1;
            if (inc.killed >= inc.need) then kills_done(); end
        end
    end

    -- kills of the phase's monsters and its boss
    if (inc.on and inc.zone == zid) then
        local who = s:match('defeats the (.-)%.$') or s:match('^The (.-) falls to the ground%.$') or s:match('^(.-) falls to the ground%.$');
        if (who ~= nil) then
            local mob, boss = is_phase_mob(who);
            if (boss) then
                inc.phase_done();
            elseif (mob and not inc.counted and not inc.boss_up) then
                inc.add_kills(1);
                local want = need();
                if (config.get('inc_say_kills') and want ~= nil and inc.killed < want) then
                    inc.say(('Phase %d: %d/%d'):fmt(inc.phase, inc.killed, want));
                end
            end
        end
    end
end

-- A bonus objective line (see on_text)
local function bonus_end(zid, ok)
    local b = inc.bonus;
    if (b == nil) then return; end
    inc.bonus_last = { who = inc.bonus_label(b, true), ok = ok, t = os.time() };
    local g = pins.guided(zid);
    local was = g ~= nil and g.inc and g.bonus;
    if (was) then pins.set_guide(nil, nil); end
    inc.bonus = nil;
    inc.rev = inc.rev + 1;
    -- the line goes on to what's next: the boss, if the server has named it (Nearest, when on, finds the rest)
    if (was and inc.on and inc.zone == zid) then
        if (inc.objective_at ~= nil and config.get('inc_guide_boss')) then inc.guide_objective(zid); end
    end
end

function inc.on_bonus(s, ls, zid)
    local body = s:match('[Bb]onus [Oo]bjective%s*:?%s*(.-)%s*$') or '';
    local mins = tonumber(s:match('[Ee]xpires in (%d+) [Mm]in'));
    if (mins ~= nil) then
        -- a new one (it replaces any before it)
        local what = body:gsub('%s*%(%s*[Ee]xpires in.-%)', ''):gsub('%s*!%s*$', ''):gsub('%s+$', '');
        local b = { until_t = os.time() + mins * 60, got = 0 };
        local who, grid = what:match('^[Dd]efeat (.-) at %((%a%-%d+)%)');
        if (who ~= nil) then
            b.who, b.grid, b.map = who, grid, tonumber(what:match('%([Mm]ap #(%d+)%)'));
        else
            local n, who2 = what:match('^[Dd]efeat (%d+) (.+)$');
            if (n ~= nil) then
                b.who, b.need = who2, tonumber(n);
            else
                b.text = what;      -- ("Find the hidden chest")
            end
        end
        inc.bonus = b;
        inc.rev = inc.rev + 1;
        -- it's the target from now until it's done or runs out: guided to its place, when it has one
        if (b.who ~= nil and b.grid ~= nil and config.get('inc_guide_bonus') ~= false) then inc.guide_bonus(zid); end
        return;
    end
    -- done, failed, or ran out
    if (ls:find('complete', 1, true)) then bonus_end(zid, true); return; end
    if (ls:find('fail', 1, true) or ls:find('expired', 1, true) or ls:find('time', 1, true)) then bonus_end(zid, false); return; end
    -- progress: "War Lizard 3/5"
    local who, a, n = body:match('^(.-)%s+(%d+)%s*/%s*(%d+)');
    if (a ~= nil) then
        if (inc.bonus == nil) then inc.bonus = { who = who, until_t = os.time() + 600 }; end
        inc.bonus.who = inc.bonus.who or who;
        inc.bonus.got, inc.bonus.need = tonumber(a), tonumber(n);
        inc.rev = inc.rev + 1;
    end
end

-- How a bonus objective reads: "War Lizard 3/5", "Venomous Bee (K-11)", "Find the hidden chest"
function inc.bonus_label(b, short)
    b = b or inc.bonus;
    if (b == nil) then return ''; end
    if (b.text ~= nil) then return b.text; end
    if (b.need ~= nil) then
        if (short) then return ('%d %s'):fmt(b.need, b.who or '?'); end
        return ('%s %d/%d'):fmt(b.who or '?', b.got or 0, b.need);
    end
    return (b.who or '?') .. ((b.grid and not short) and (' (' .. b.grid .. ')') or '');
end

-- Leaving the zone ends it (the incursion stays in its own zone)
-- The current phase's monsters and its boss are tracked while it lasts (minimap, big map, compass,
-- markers over them), without ticking anything in the list
local synced = nil;
function inc.sync_track()
    local key = 'off';
    if (inc.on and inc.zone == zd.zone and config.get('inc_track') ~= false) then
        local ph = (inc.DATA[inc.zone] or { phases = {} }).phases[inc.phase] or {};
        if (inc.bonus ~= nil and os.time() > inc.bonus.until_t) then bonus_end(inc.zone, false); end
        key = ('%d:%d:%s:%s:%s:%s:%s'):fmt(inc.zone, inc.phase, tostring(inc.boss_up), tostring(ph.boss), tostring(inc.objective_at and inc.objective_at.who),
            table.concat(inc.phase_mobs(), ','), tostring(inc.bonus and inc.bonus.who));
        if (inc.bonus ~= nil and inc.bonus.need ~= nil and (inc.bonus.got or 0) >= inc.bonus.need) then key = key .. ':got'; end
    end
    -- (zoning replaces zd.extra; while there's no incursion, zd.extra may be someone else's - Nyzul Isle's)
    if (key == synced and (key == 'off' or zd.extra == inc._ex)) then return; end
    synced = key;
    local ex = {};
    if (key ~= 'off') then
        local ph = inc.DATA[inc.zone].phases[inc.phase] or {};
        if (not inc.boss_up) then for _, m in ipairs(inc.phase_mobs()) do ex[m] = true; end end
        -- the page's boss only once the kills are done, or while the server hasn't named the phase's monsters
        if (ph.boss ~= nil and (inc.boss_up or inc.obj_list == nil)) then ex[ph.boss] = 'boss'; end
        if (inc.bonus ~= nil and inc.bonus.who ~= nil) then ex[inc.bonus.who] = 'bonus'; end
        if (inc.objective_at ~= nil) then ex[inc.objective_at.who] = 'boss'; end
    end
    zd.extra = ex;
    inc._ex = ex;
end

-- Is this name one of the incursion's current targets?
function inc.is_target(name) return name ~= nil and zd.extra[name] ~= nil; end

function inc.on_zone(zid)
    if (inc.on and zid ~= inc.zone) then inc.on = false; inc.rev = inc.rev + 1; end
end

return inc;
