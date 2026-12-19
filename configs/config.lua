-- config.lua : NeoScan settings (saved per character by Ashita's settings module)
--
-- The mob lists themselves (custom mobs, placeholders, ticks) are not here: they are shared by every
-- character and live in config\addons\neoscan\zones.lua (see core\zonedata.lua).
local default_settings = T{
    -- the panel
    show_panel   = false;      -- shown by hand (/nscan); it also opens with the map, see with_map
    with_map     = true;       -- show the panel while the game's map (or widescan list) is open
    win_x        = 60;
    win_y        = 120;
    win_w        = 440;
    win_h        = 600;
    tab          = 'settings'; -- the settings window's tab: 'habitat', 'map' or 'settings'
    list_mode    = 'mobs';     -- zone list: 'mobs' (things you can fight) or 'all' (every name in the zone file)
    bg_opacity   = 0.94;

    -- wide scan
    auto_scan    = false;      -- run a wide scan each time the map opens
    filter_game  = true;       -- the game's own wide scan list only shows what is ticked (like filterscan)
    tracked_pass = true;       -- tracked mobs always get through that filter
    filter_text  = '';         -- extra filter words, comma separated (part of a name, an index, or a hex index)
    scan_packet  = '';         -- the game's own Wide Scan request, copied the first time it is used (hex)
    results_only = false;      -- the Results tab shows only what matches the filter
    auto_custom  = true;       -- names wide scan finds that are not in the zone file become custom mobs

    -- placeholders and NMs
    nm_style     = 'ember';    -- the flowing effect on NM names
    ph_color     = 'gold';     -- placeholders' colour

    -- telling you about things
    announce     = true;       -- a chat line when a tracked mob comes into view
    announce_scan = true;      -- a chat line after a scan that found tracked mobs
    mob_colors   = true;       -- each mob its own colour on the maps, compass and markers (else NM / PH / tracked colours)
    chime_ph     = true;       -- a chime when a tracked placeholder comes into view
    chime_nm     = true;       -- a different chime when a tracked NM comes into view
    chime_volume = 0.8;

    -- the minimap (from NeoHelm)
    map_visible  = true;
    map_locked   = false;
    map_x        = 100;
    map_y        = 300;
    map_size     = 220;        -- pixels, map diameter / side
    map_range    = 60;         -- yalms from centre to edge
    map_rotate   = false;      -- false = north-up, true = player-facing-up
    map_square   = false;      -- false = round map, true = square
    map_ground   = 'fade';     -- backdrop: 'fade' (YunaUI's soft fade), 'dark', 'none'
    map_opacity  = 0.55;       -- 'dark' backdrop darkness
    map_title    = true;       -- zone name under the map
    map_grid     = true;       -- your square on the in-game map's grid, e.g. (K-9), under the zone name
    map_readout  = true;       -- "nearest" line under the map
    map_text_top = false;      -- the "under the minimap" lines above the map instead
    nyzul_map    = true;       -- Nyzul Isle: draw the floor (walls, doors, your path, rune, lamps)
    nyzul_track  = true;       -- ...and track the objective's targets
    nyzul_rune_guide = true;   -- ...and guide you back to the Rune of Transfer once the objective's done
    nyzul_lines  = true;       -- ...and its floor / objective under the minimap
    nyzul_wall_alpha = 0.75;
    nyzul_trail_alpha = 0.55;
    map_ph_timers = true;      -- under the minimap: tracked placeholders' respawn countdowns
    map_lights   = true;       -- under the minimap in Abyssea: your lights
    map_timer    = true;       -- under the minimap: "Time remaining" when an instance or event says how long you have
    map_vana     = true;       -- Vana'diel's day, time and weather under the map
    zonemap      = true;       -- the zone's in-game map under the minimap's markers
    map_max      = 1024;       -- the largest map picture to use (1024 or 2048); smaller packs are used when there's a choice
    minimap_bg_alpha = 0.92;   -- how solid the in-game map is on the minimap
    pivot_ini    = '';         -- XIPivot's pivot.ini, if it isn't found on its own (for HD map packs)
    scan_keep    = 10;         -- minutes a wide-scan sighting of a tracked mob stays on the map
    map_scale    = 1.0;        -- the whole minimap bigger or smaller (0.5 to 2.5)
    map_party    = true;       -- party and alliance members on the maps
    minimap_names = false;     -- names next to party members and tracked mobs on the minimap

    -- the big map
    bigmap_x     = 300;
    bigmap_y     = 120;
    bigmap_w     = 760;
    bigmap_h     = 760;
    bigmap_side  = true;       -- the sidebar: wide scan, the zone's mobs, the scan results
    bigmap_side_w = 380;
    bigmap_tab   = 'mobs';     -- the sidebar's tab: 'mobs' or 'results'
    bigmap_names = true;       -- names next to party members and tracked mobs
    bigmap_scan  = true;       -- everything the last scan found, as small dots
    bigmap_habitat = true;     -- the habitat picked in the Habitat tab
    map_flip     = false;      -- turn the in-game map picture upside down (if it comes out wrong)

    -- habitats
    habitat_on   = true;       -- mark where each mob is seen
    habitat_edge = 30;         -- yalms: the longest line in a habitat's area (marks further apart aren't joined)

    -- over the game
    marks_on     = true;       -- a marker over tracked mobs' nameplates
    mark_size    = 1.0;
    mark_shape   = 'arrow';    -- the marker's shape: arrow, chevron, diamond, circle, square, star, triangle, cross
    mark_lift    = -0.3;
    clear_on_zone = true;      -- leaving a zone clears its ticks (track & scan)
    inc_track    = true;       -- incursions: track the current phase's monsters and boss (without ticking them)
    inc_autoguide = true;      -- incursions: when a phase is done, guide to the next rallying point
    inc_guide_bonus = true;    -- incursions: a bonus target is the target (and guided to) until it's done or runs out
    inc_guide_boss = true;     -- incursions: when the kills are done, guide to the phase's boss
    inc_say_kills = true;      -- incursions: a chat line with the count after each kill (when the server doesn't give one)
    inc_log      = true;       -- incursions: keep the incursion lines from the chat in incursion_chat.txt
    reg_track    = true;       -- training regimes: tick the regime's targets (track & scan) in its training area
    reg_log      = true;       -- training regimes: keep the regime lines from the chat in regime_chat.txt
    hunt_on      = false;      -- the big map's "Nearest": guide to the nearest tracked target, then the next
    pin_marks    = true;       -- an icon over your pins on screen (in range)
    pin_labels   = true;       -- ...with its name and how far (off: just the symbol)
    pin_range    = 150;        -- yalms: pins this close show on screen and on the compass
    pin_guide    = true;       -- the line on the ground to the pin you're guided to
    guide_alpha  = 64;         -- the guide line's opacity, in %
    habitat_round = true;
    level_mode   = 'dim';      -- mobs and habitats above / below you on the maps: 'dim', 'hide' or 'off'
    level_range  = 8;          -- yalms up or down that still count as your level      -- habitat areas drawn with rounded (spline) outlines
    pad_legend   = true;       -- the big map: what the controller's buttons do, in a corner (once you've used it)
    guide_icon   = 'own';      -- the guided target's symbol: 'own' (the pin's own) or one of pins.ICONS
    guide_smooth = true;       -- the guide line curves through the path's corners (else straight lines between them)
    guide_len    = 120;        -- yalms of guide line drawn ahead of you       -- yalms above the mob's body (was mark_height; the new name starts it lower)
    compass_on   = true;       -- the horizontal compass along the top
    compass_width = 520;
    compass_x    = 0;          -- pixels left / right of the middle
    compass_y    = 18;         -- pixels from the top
    compass_locked = true;     -- the compass stays put (unlock: its padlock, shown when the mouse is over it, then drag it)
    compass_fov  = 180;        -- degrees the band covers
    compass_range = 200;       -- yalms at which a dot is at its smallest
    compass_mirror = false;    -- if east and west come out swapped
    overlay_hide_menus = true; -- hide the overlay while the game's map is open

    -- controller
    pad_on       = true;
    pad_map1     = -1;         -- the big map's button(s): -1 = not set
    pad_map2     = -1;
    pad_scan1    = 6;          -- wide scan: L3 + R3
    pad_scan2    = 7;

    -- HELM points (from NeoHelm)
    obs_range    = 45;         -- yalms within which the client is trusted to see a point
    map_show_gone = true;      -- draw tracked points that aren't up
    map_labels   = false;      -- H/L/M/E/C letters next to points
    helm_announce = true;      -- chat line when a new point is recorded
    helm_harvesting = false;   -- tracked in every zone (otherwise: tick TRACK in a zone's list)
    helm_logging    = false;
    helm_mining     = false;
    helm_excavation = false;
    helm_clamming   = false;
    member_colors = T{};       -- party / alliance members: your colour for each (by name)
    member_track = T{};        -- ...and the ones you track (compass, a marker over them, a ring on the maps)
    keybinds     = T{};        -- keyboard shortcuts: { [action] = { dik = scan code, ctrl, shift, alt } } (Settings > Keyboard shortcuts)
    helm_aliases = T{};        -- extra NPC names: { { n = 'lower-case name', k = 'mining' }, ... }
};

local POSITION_KEYS = { 'win_x', 'win_y', 'win_w', 'win_h', 'map_x', 'map_y', 'bigmap_x', 'bigmap_y', 'bigmap_w', 'bigmap_h', 'compass_x', 'compass_y' };

local settings = require('settings');
local config_data = settings.load(default_settings);

local listeners = {};

settings.register('settings', 'neoscan_settings_update', function (s)
    if (s ~= nil) then
        config_data = s;
    end
    settings.save();
    for _, fn in ipairs(listeners) do pcall(fn); end
end);

local config = { defaults = default_settings };

local function copy(v)
    if type(v) ~= 'table' then return v; end
    local t = {};
    for k, x in pairs(v) do t[k] = copy(x); end
    return t;
end

function config.get(key)
    local v = config_data[key];
    if v == nil then return default_settings[key]; end
    return v;
end

function config.set(key, value)
    config_data[key] = value;
    settings.save();
    for _, fn in ipairs(listeners) do pcall(fn, key); end
end

function config.toggle(key)
    local v = config.get(key);
    if type(v) == 'boolean' then
        config.set(key, not v);
        return config_data[key];
    end
    return nil;
end

function config.save()
    settings.save();
end

function config.raw()
    return config_data;
end

-- Called after a reset, a reload, or a config.set (with the key)
function config.on_change(fn)
    listeners[#listeners + 1] = fn;
end

-- what = 'position' or 'all'
function config.reset(what)
    local keys = {};
    if what == 'position' then
        keys = POSITION_KEYS;
    else
        for k, _ in pairs(default_settings) do keys[#keys + 1] = k; end
    end
    for _, k in ipairs(keys) do config_data[k] = copy(default_settings[k]); end
    settings.save();
    for _, fn in ipairs(listeners) do pcall(fn, 'reset'); end
end

return config;
