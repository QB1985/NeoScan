--[[
* NeoScan - filterscan with a face.
*
* A panel that comes up with the game's map: run a wide scan, pick which of the zone's mobs the game's
* wide scan list shows (filterscan's job), mark placeholders for NMs, add mobs the zone file doesn't
* know about, and tick mobs and HELM points to track - tracked ones show on the minimap (which used to
* be NeoHelm: it records gathering points as you pass them).
*
* Commands: /nscan help
*
* Copyright (c) 2026 QB1985
* AGPL-3.0 (see LICENSE). Built on filterscan by atom0s (Ashita, GPL-3.0) and NeoHelm; see NOTICE.
--]]

addon.name    = 'NeoScan';
addon.author  = 'KS1985 (wide scan filter from filterscan by atom0s)';
addon.version = '1.21.1';
addon.desc    = 'Wide scan with a panel and a minimap: filter the list, mark NM placeholders, track mobs and HELM points.';
addon.link    = '';

require('common');
local chat   = require('chat');

local config = require('configs.config');
local game   = require('core.game');
local zd     = require('core.zonedata');
local scan   = require('core.scan');
local helm   = require('core.helm');
local habitat = require('core.habitat');
local md     = require('core.mapdata');
local pad    = require('core.pad');
local pins   = require('core.pins');
local incursion = require('core.incursion');
local regime = require('core.regime');
local timer  = require('core.timer');
local lights = require('core.lights');
local keys   = require('core.keys');
local nyzul  = require('core.nyzul');
local hunt   = require('core.hunt');
local follow = require('core.follow');
local marks  = require('ui.marks');
local panel  = require('ui.panel');
local minimap = require('ui.minimap');
local bigmap = require('ui.bigmap');
local overlay = require('ui.overlay');

local function say(s) print(chat.header(addon.name):append(chat.message(s))); end
incursion.say = say;
game.say = say;
regime.say = say;
hunt.say = say;
follow.say = say;

-- One wide scan, from anywhere (panel, controller, command, auto): at most once every 10 seconds
local function do_scan(quiet)
    local ok, why = scan.request();
    if (not ok and not quiet) then
        if (type(why) == 'number') then say(('Wide scan again in %ds.'):fmt(math.ceil(why)));
        else say('A scan is already coming in.'); end
    end
    return ok;
end

minimap.on_expand = function () bigmap.toggle(); end
panel.on_bigmap   = function () bigmap.toggle(); end
pad.on_map        = function () bigmap.pad_used = true; bigmap.toggle(); end
pad.on_scan       = function () do_scan(false); end
pad.bigmap        = bigmap;


config.on_change(function (key)
    if (key == 'reset' or key == nil) then panel.replace(); minimap.replace(); bigmap.replace(); end
    if (key == 'reset' or key == nil) then md.refind(); end
end);

----------------------------------------------------------------------------------------------------
-- Events
----------------------------------------------------------------------------------------------------
ashita.events.register('load', 'neoscan_load_cb', function ()
    zd.load_all();
    helm.load();
    habitat.load();
    marks.load_fonts();
    if (game.logged_in()) then
        zd.set_zone(game.zone(), 0);
    end
end);

ashita.events.register('unload', 'neoscan_unload_cb', function ()
    zd.save();
    helm.save();
    habitat.save();
    pins.save();
    config.save();
end);

-- Keyboard shortcuts (Settings > Keyboard shortcuts)
ashita.events.register('key_data', 'neoscan_key_cb', function (e)
    local ok, blk = pcall(keys.on_key, e.key, e.down);
    if (ok and blk) then e.blocked = true; end
end);
ashita.events.register('key_state', 'neoscan_key_state_cb', function (e)
    pcall(keys.on_state, e.data_raw);
end);

ashita.events.register('xinput_state', 'neoscan_xstate_cb', function (e)
    local ok, err = pcall(pad.on_state, e);
    if (not ok and not pad._serr) then pad._serr = true; say('controller error: ' .. tostring(err)); end
end);

ashita.events.register('xinput_button', 'neoscan_xinput_cb', function (e)
    local ok, err = pcall(pad.on_button, e);
    if (not ok and not pad._err) then pad._err = true; say('controller error: ' .. tostring(err)); end
end);

ashita.events.register('packet_out', 'neoscan_packet_out_cb', function (e)
    pcall(game.on_packet_out, e);
    if (e.id ~= 0x0F4) then return; end
    pcall(scan.on_packet_out, e);
end);

ashita.events.register('packet_in', 'neoscan_packet_in_cb', function (e)
    if (e.id == 0x057 or e.id == 0x00A) then pcall(game.on_weather_packet, e); end
    if (e.id == 0x0A0) then pcall(game.on_party_map, e); return; end
    if (e.id ~= 0x00A and e.id ~= 0x00B and e.id ~= 0x0F4 and e.id ~= 0x0F6) then return; end
    if (e.id == 0x00B) then return; end
    local ok, err = pcall(scan.on_packet_in, e);
    if (not ok and not scan._perr) then scan._perr = true; say('packet error: ' .. tostring(err)); end
end);

local map_was = false;
local mismatch_at = nil;
ashita.events.register('text_in', 'neoscan_text_in_cb', function (e)
    local ok, err = pcall(incursion.on_text, e);
    if (not ok and not incursion._err) then incursion._err = true; say('incursion error: ' .. tostring(err)); end
    pcall(timer.on_text, e);
    pcall(nyzul.on_text, e);
    pcall(lights.on_text, e);
    pcall(scan.on_text, e);
    local ok2, err2 = pcall(regime.on_text, e);
    if (not ok2 and not regime._err) then regime._err = true; say('training regime error: ' .. tostring(err2)); end
end);

local zone_was = nil;

ashita.events.register('d3d_present', 'neoscan_present_cb', function ()
    if (not game.logged_in()) then return; end
    -- logged in after loading (or the zone packet was missed for a while): load the zone we're in
    local gz = game.zone();
    if (gz ~= 0 and zd.zone ~= gz) then
        mismatch_at = mismatch_at or os.clock();
        if (zd.zone == 0 or os.clock() - mismatch_at > 5) then
            zd.set_zone(gz, 0);
            scan.results, scan.live = {}, {};
            mismatch_at = nil;
        end
    else
        mismatch_at = nil;
    end
    -- the map just opened: wide scan if asked to
    local map = game.map_open();
    if (map and not map_was) then
        if (config.get('auto_scan')) then do_scan(true); end
        -- the big map comes up with the game's map, and goes with it (unless opened by hand)
        if (config.get('with_map') and not bigmap.open) then bigmap.open = true; bigmap.auto = true; bigmap.follow = true; end
    elseif (not map and map_was and bigmap.auto) then
        bigmap.open, bigmap.auto = false, false;
    end
    map_was = map;

    pad.tick();
    scan.tick();
    helm.tick();
    habitat.tick(helm.type_of);
    zd.tick();
    pins.tick();
    if (incursion.on and zd.zone ~= incursion.zone) then incursion.on_zone(zd.zone); end
    pcall(incursion.sync_track);
    do local ok, err = pcall(nyzul.tick); if (not ok and not nyzul._terr) then nyzul._terr = true; say('Nyzul error: ' .. tostring(err)); end end
    if (zd.zone ~= zone_was) then
        if (zone_was ~= nil) then pcall(hunt.on_zone); pcall(follow.on_zone); pcall(habitat.flush); habitat.selected = nil; pcall(lights.on_zone, zone_was, zd.zone); end
        zone_was = zd.zone;
        pcall(regime.on_zone, zd.zone);
    end
    do local ok, err = pcall(regime.tick); if (not ok and not regime._terr) then regime._terr = true; say('training regime error: ' .. tostring(err)); end end
    -- party members out of range: ask where they are (more often while the big map is open)
    if (config.get('map_party') and (bigmap.open or config.get('map_visible'))) then pcall(game.party_tick, bigmap.open and 3 or 8); end
    do local ok, err = pcall(follow.tick); if (not ok and not follow._err) then follow._err = true; say('party guide error: ' .. tostring(err)); end end
    do local ok, err = pcall(hunt.tick); if (not ok and not hunt._err) then hunt._err = true; say('nearest-target guide error: ' .. tostring(err)); end end
    pcall(pins.update_path);
    overlay.draw();
    minimap.draw();
    bigmap.draw();
    panel.draw();
end);

----------------------------------------------------------------------------------------------------
-- Commands
----------------------------------------------------------------------------------------------------
-- The names in this zone matching part of a name (an exact match wins)
local function find_names(text)
    text = (text or ''):lower():gsub('^%s+', ''):gsub('%s+$', ''):gsub('"', '');
    if (text == '') then return {}; end
    local exact, part = {}, {};
    for _, r in ipairs(zd.rows('all')) do
        if (r.lname == text) then exact[#exact + 1] = r.name;
        elseif (r.lname:find(text, 1, true)) then part[#part + 1] = r.name; end
    end
    return (#exact > 0) and exact or part;
end

local HELP = {
    { '/nscan',                 'Show or hide the big map, with the mob list and scan results (it also opens with the game\'s map).' },
    { '/nscan config',          'The settings window (map and minimap, settings).' },
    { '/nscan scan',            'Wide scan now.' },
    { '/nscan map',             'Show or hide the minimap. Also: map lock, map rotate, map zonemap, map range <y>, map size <px>, map scale <0.5-2.5>, map info, map grid, map dat, map table, map index (re-read the map DATs).' },

    { '/nscan pad',             'Controller shortcuts. pad cancel: stop setting one; pad reset: back to normal; pad debug: print button events.' },
    { '/nscan compass',         'Show or hide the compass. compass debug: what it reads; compass mirror: if east and west come out swapped.' },
    { '/nscan marks',           'Markers over tracked mobs on or off.' },
    { '/nscan pin [name]',      'Drop a pin where you stand (right-click the big map to drop one anywhere).' },
    { '/nscan regime [clear|tick]', 'The training regime from a Field Manual or Grounds Tome: its targets and last rewards; clear forgets it, tick ticks its targets again.' },
    { '/nscan follow <name|off>', 'Guide to a party or alliance member in the zone (the line follows them), or stop.' },
    { '/nscan hunt [on|off]',   'Guide to the nearest tracked target, then the next nearest as each one is defeated (the big map\'s Nearest).' },
    { '/nscan inc [start|stop|phase N|next|kill N|guide]', 'Incursion tracking by hand (it normally follows the chat): start, stop, set the phase, the phase is done, add kills, guide to the next place.' },
    { '/nscan nav',             'Is there a navigation mesh here, are you on it, and the path to the guided pin.' },
    { '/nscan pin guide [name]', 'A line on the ground to a pin (the nearest when no name); "/nscan pin guide off" stops it.' },
    { '/nscan habitat forget <name>', 'Forget where a mob has been seen in this zone (habitat forget zone: all of them).' },
    { '/nscan helm list',       'HELM points known in this zone.' },
    { '/nscan helm forget',     'Delete the recorded point nearest you (helm forget zone: every point here).' },
    { '/nscan helm alias <type> <name>', 'Count NPCs with another name as a HELM type (custom servers). helm alias list / clear.' },
    { '/nscan helm debug',      'Gathering-point NPCs (and look-alikes) the client sees right now.' },
    { '/nscan filter <a,b,..>', 'Filter words as in filterscan: part of a name, an index or a hex index. Alone: clear them.' },
    { '/nscan track <name>',    'Track a mob in this zone (part of its name).' },
    { '/nscan untrack <name>',  'Stop tracking it.' },
    { '/nscan add <name>',      'Add a custom mob to this zone.' },
    { '/nscan remove <name>',   'Remove a custom mob.' },
    { '/nscan ph <NM name>',    'Your target is a placeholder for that NM. Alone: clear it.' },
    { '/nscan nm',              'Mark your target\'s name as an NM (again to unmark).' },
    { '/nscan debug',           'Scan positions against what the client sees, and the open menu\'s name.' },
    { '/nscan reset pos|all',   'Put the panel back, or every setting back to normal.' },
};

ashita.events.register('command', 'neoscan_command_cb', function (e)
    local args = e.command:args();
    if (#args == 0) then return; end
    local cmd = args[1]:lower();
    if (cmd ~= '/nscan' and cmd ~= '/neoscan') then return; end
    e.blocked = true;

    local sub = (args[2] or ''):lower();
    local rest = table.concat(args, ' ', 3);

    if (sub == '' or sub == 'toggle') then
        bigmap.toggle(); bigmap.auto = false;
    elseif (sub == 'show') then
        bigmap.open, bigmap.auto = true, false;
    elseif (sub == 'hide') then
        bigmap.open, bigmap.auto = false, false;
    elseif (sub == 'config' or sub == 'settings') then
        config.toggle('show_panel');
        if (config.get('tab') == 'mobs' or config.get('tab') == 'results') then config.set('tab', 'settings'); end
    elseif (sub == 'map' or sub == 'minimap') then
        local w = (args[3] or ''):lower();
        local n = tonumber(args[4] or '');
        if (w == '') then
            config.toggle('map_visible');
        elseif (w == 'lock') then
            config.toggle('map_locked');
            say(config.get('map_locked') and 'Minimap locked (click-through).' or 'Minimap unlocked (drag to move, wheel to zoom).');
        elseif (w == 'rotate') then
            config.toggle('map_rotate');
            say(config.get('map_rotate') and 'The minimap turns with you.' or 'The minimap is north-up.');
        elseif (w == 'zonemap') then
            config.toggle('zonemap');
            say(config.get('zonemap') and 'Zone map on.' or 'Zone map off.');
        elseif (w == 'range' and n) then
            config.set('map_range', math.max(15, math.min(300, n)));
        elseif (w == 'size' and n) then
            config.set('map_size', math.max(120, math.min(500, n)));
        elseif (w == 'scale' and n) then
            config.set('map_scale', math.max(0.5, math.min(2.5, n > 5 and n / 100 or n)));
        elseif (w == 'grid') then
            local p = GetPlayerEntity();
            if (p == nil) then return; end
            local X, Y = p.Movement.LocalPosition.X, p.Movement.LocalPosition.Y;
            local en = md.current(helm.zone, X, Y, p.Movement.LocalPosition.Z);
            local g, mx, my = md.grid(en, X, Y);
            say(('You: %.1f, %.1f  ->  map pixel %s, %s  ->  (%s)'):fmt(X, Y, mx and ('%.0f'):fmt(mx) or '?', my and ('%.0f'):fmt(my) or '?', g or '-'));
        elseif (w == 'dat') then
            local p = GetPlayerEntity();
            if (p == nil) then return; end
            local en = md.current(helm.zone, p.Movement.LocalPosition.X, p.Movement.LocalPosition.Y, p.Movement.LocalPosition.Z);
            if (en == nil) then say('No map: ' .. md.why(helm.zone, nil)); say('Map index: ' .. (md.index_info or 'none')); return; end
            md.game_pic(en);
            say(md.why(helm.zone, en));
            say(('Zone %d, map %d, scale %d, offset %d, %d'):fmt(en.zone, en.floor, en.scale, en.ox, en.oy));
            say(md.diag[en.zone .. '_' .. en.floor] or 'not loaded yet');
            say('Map index: ' .. (md.index_info or 'none'));
        elseif (w == 'table') then
            for _, l in ipairs(md.table_dump(helm.zone)) do say(l); end
        elseif (w == 'index') then
            say('Reading the map DATs (XIPivot overlays first, then the game)...');
            md.index(true);
            say('Map index: ' .. (md.index_info or '?'));
        elseif (w == 'info') then
            local entry, floor, tbl = minimap.zmap_info();
            say(('Zone %d, floor %s, map %s, table %s'):fmt(helm.zone, tostring(floor), entry and tostring(entry.floor) or 'none', tbl and 'found' or 'NOT found'));
        else
            say('Use /nscan map [lock | rotate | zonemap | range <yalms> | size <px> | info].');
        end
    elseif (sub == 'helm') then
        local w = (args[3] or ''):lower();
        if (w == '' or w == 'list') then helm.list();
        elseif (w == 'forget') then
            if ((args[4] or ''):lower() == 'zone') then helm.forget_zone(); else helm.forget_nearest(); end
        elseif (w == 'alias') then helm.alias((args[4] or ''):lower(), table.concat(args, ' ', 5));
        elseif (w == 'debug') then helm.debug();
        elseif (w == 'save') then helm.save(); say('HELM points saved.');
        else say('Use /nscan helm [list | forget | forget zone | alias <type> <name> | debug].'); end
    elseif (sub == 'scan') then
        do_scan(false);
    elseif (sub == 'pad') then
        local w = (args[3] or ''):lower();
        if (w == 'cancel' or w == 'reset') then
            pad.cancel();
            if (w == 'reset') then
                config.set('pad_map1', -1); config.set('pad_map2', -1);
                config.set('pad_scan1', 6); config.set('pad_scan2', 7);
                say('Controller shortcuts back to normal: wide scan L3 + R3, big map not set.');
            end
        elseif (w == 'debug') then
            pad.debug = not pad.debug;
            say(pad.debug and 'Printing every controller button event (/nscan pad debug again to stop).' or 'Stopped printing controller events.');
        else
            say(('Big map: %s.  Wide scan: %s.  /nscan pad cancel | reset | debug'):fmt(pad.combo_text('map'), pad.combo_text('scan')));
        end
    elseif (sub == 'bigmap' or sub == 'big') then
        bigmap.toggle();
    elseif (sub == 'compass') then
        local w = (args[3] or ''):lower();
        if (w == 'debug') then overlay.debug();
        elseif (w == 'mirror' or w == 'flip') then config.toggle('compass_mirror'); say(config.get('compass_mirror') and 'Compass east and west swapped.' or 'Compass back to normal.');
        else config.toggle('compass_on'); end
    elseif (sub == 'marks') then
        config.toggle('marks_on');
        say(config.get('marks_on') and 'Markers over tracked mobs on.' or 'Markers over tracked mobs off.');
    elseif (sub == 'inc' or sub == 'incursion') then
        local w = (args[3] or ''):lower();
        local d = incursion.here(zd.zone);
        if (d == nil) then say('No incursion data for this zone.'); return; end
        if (w == 'start') then incursion.begin(zd.zone); if (config.get('inc_autoguide')) then incursion.guide_to(zd.zone, 'start'); end
        elseif (w == 'stop') then incursion.stop(); say('Incursion tracking stopped.');
        elseif (w == 'phase') then incursion.set_phase(tonumber(args[4]) or 1); say(('Now on phase %d.'):fmt(incursion.phase));
        elseif (w == 'next') then incursion.phase_done();
        elseif (w == 'kill') then incursion.add_kills(tonumber(args[4]) or 1); say(('Phase %d: %d/%s'):fmt(incursion.phase, incursion.killed, tostring(incursion.need_now() or '?')));
        elseif (w == 'guide') then incursion.guide_next();
        else
            say(('%s incursion: %s'):fmt(d.name, incursion.on and ('phase %d, %d/%s'):fmt(incursion.phase, incursion.killed, tostring(incursion.need_now() or '?')) or 'not going'));
        end
    elseif (sub == 'regime' or sub == 'fov' or sub == 'gov' or sub == 'training') then
        local w = (args[3] or ''):lower();
        if (w == 'clear' or w == 'forget') then regime.forget(); say('Training regime forgotten (its ticks removed).');
        elseif (w == 'tick') then regime.retick(); say('Ticking the training regime\'s targets again.');
        else
            local R = regime.load();
            if (R.status == 'none') then say('No training regime. Pick a page at a Field Manual or Grounds Tome.'); return; end
            local parts = {};
            for _, t in ipairs(R.targets) do parts[#parts + 1] = ('%d/%d %s'):fmt(t.count or 0, t.total or 0, t.raw); end
            say(('Training regime (%s) in %s: %s.  %s'):fmt(R.status, R.area_name or '?', table.concat(parts, ', '),
                R.rewards and ('Last rewards: ' .. regime.reward_text()) or ''));
        end
    elseif (sub == 'follow' or sub == 'guideto') then
        local who = table.concat(args, ' ', 3);
        if (who == '' or who:lower() == 'off' or who:lower() == 'stop') then follow.set(nil); return; end
        -- a party member by (the start of) their name
        local hit = nil;
        for _, m in ipairs(game.party()) do
            if (m.name:lower() == who:lower()) then hit = m.name; break; end
            if (hit == nil and m.name:lower():find(who:lower(), 1, true) == 1) then hit = m.name; end
        end
        if (hit == nil) then say(('No party member "%s" in this zone.'):fmt(who)); return; end
        follow.set(hit);
    elseif (sub == 'hunt' or sub == 'nearest') then
        local w = (args[3] or ''):lower();
        local on = (w == 'on') or (w ~= 'off' and not config.get('hunt_on'));
        config.set('hunt_on', on);
        say(on and 'Guiding you to the nearest tracked target.' or 'Stopped guiding to the nearest target.');
    elseif (sub == 'nav') then
        local nav = require('core.nav');
        local m = nav.load(zd.zone);
        if (not m) then say('Navigation: ' .. (nav.why or 'none')); return; end
        local pe = GetPlayerEntity();
        local ok = pe and nav.calibrate(m, pe.Movement.LocalPosition.X, pe.Movement.LocalPosition.Y, pe.Movement.LocalPosition.Z);
        say(('Navigation mesh for %s: %d polygons. %s'):fmt(game.zone_name(zd.zone), m.np,
            ok and ('You are on it (north %s, height %s).'):fmt(nav.sign.n > 0 and '+' or '-', nav.sign.h > 0 and '+' or '-') or 'You are not on it here.'));
        if (pins.guided(zd.zone) ~= nil) then
            say(pins.path and ('Path to the guided pin: %d corners.'):fmt(#pins.path) or ('No path to the guided pin: ' .. tostring(pins.path_why)));
        end
    elseif (sub == 'pin' or sub == 'pins') then
        local w = (args[3] or ''):lower();
        local list = pins.zone(zd.zone);
        if (w == 'guide') then
            local what = table.concat(args, ' ', 4);
            if (what:lower() == 'off' or what:lower() == 'stop') then pins.set_guide(nil); say('Guide line off.'); return; end
            local pe = GetPlayerEntity();
            local px, py = pe and pe.Movement.LocalPosition.X or 0, pe and pe.Movement.LocalPosition.Y or 0;
            local best, bd = nil, math.huge;
            for _, p in ipairs(list) do
                if (what == '' or p.name:lower():find(what:lower(), 1, true)) then
                    local d = (p.x - px) ^ 2 + (p.y - py) ^ 2;
                    if (d < bd) then best, bd = p, d; end
                end
            end
            if (best == nil) then say(what == '' and 'No pins in this zone.' or ('No pin here matches "' .. what .. '".')); return; end
            pins.set_guide(zd.zone, best.id);
            say(('Guiding you to %s (%dy).'):fmt(best.name, math.floor(math.sqrt(bd))));
        elseif (w == 'list') then
            if (#list == 0) then say('No pins in this zone.'); return; end
            for _, p in ipairs(list) do say(('%s  (%.0f, %.0f)'):fmt(p.name, p.x, p.y)); end
        elseif (w == 'clear') then
            pins.clear(zd.zone);
            say('Removed every pin in this zone.');
        else
            local pe = GetPlayerEntity();
            if (pe == nil) then return; end
            local name = table.concat(args, ' ', 3);
            local L = pe.Movement.LocalPosition;
            local p = pins.add(zd.zone, L.X, L.Y, L.Z, name, pins.map_at(zd.zone, L.X, L.Y, L.Z));
            say(('Dropped %s here. Right-click it on the big map to rename, recolour or guide to it.'):fmt(p.name));
        end
    elseif (sub == 'habitat') then
        local w = (args[3] or ''):lower();
        if (w == 'forget') then
            local what = table.concat(args, ' ', 4);
            if (what:lower() == 'zone') then habitat.forget(zd.zone, nil); say('Forgot every habitat in this zone.');
            else
                local names = find_names(what);
                local done = {};
                for _, n in ipairs(names) do if (habitat.get(zd.zone, n) ~= nil) then habitat.forget(zd.zone, n); done[#done + 1] = n; end end
                say(#done > 0 and ('Forgot the habitat of: ' .. table.concat(done, ', ')) or ('No habitat matches "' .. what .. '" here.'));
            end
        else
            local n = #habitat.names(zd.zone);
            say(('%d mob(s) with a habitat in %s. The big map\'s Habitats list shows them.'):fmt(n, game.zone_name(zd.zone)));
        end
    elseif (sub == 'filter') then
        -- everything after "filter", as typed (commas and all)
        local f = e.command:gsub('^%S+%s+%S+', ''):gsub('^%s+', ''):gsub('%s+$', '');
        config.set('filter_text', f);
        panel.fbuf = nil;
        say('Filter words: ' .. (f == '' and '(none)' or f));
    elseif (sub == 'track' or sub == 'untrack') then
        local names = find_names(rest);
        if (#names == 0) then say('Nothing in ' .. game.zone_name(zd.zone) .. ' matches "' .. rest .. '".'); return; end
        if (#names > 6) then say(('%d names match "%s"; be more exact.'):fmt(#names, rest)); return; end
        for _, n in ipairs(names) do
            if ((sub == 'track') ~= zd.is_track(n)) then zd.toggle_track(n); end
        end
        say((sub == 'track' and 'Tracking: ' or 'Stopped tracking: ') .. table.concat(names, ', '));
    elseif (sub == 'add') then
        local n = zd.clean(rest:gsub('"', ''));
        if (n == '') then say('Usage: /nscan add <name>'); return; end
        say(zd.add_custom(n, false) and ('Added ' .. n .. '.') or (n .. ' is already in this zone\'s list.'));
    elseif (sub == 'remove') then
        local n = zd.clean(rest:gsub('"', ''));
        say(zd.remove_custom(n) and ('Removed ' .. n .. '.') or (n .. ' is not a custom mob here.'));
    elseif (sub == 'ph') then
        local idx = game.target_index();
        local name = (idx ~= 0) and (zd.name_of(idx) or game.entity_name(idx)) or nil;
        if (name == nil) then say('Target the placeholder first.'); return; end
        local nm = zd.clean(rest:gsub('"', ''));
        if (nm == '') then
            zd.set_ph_idx(idx, name, nil);
            say(('%s (0x%03X) is no longer a placeholder.'):fmt(name, idx));
        else
            -- a known NM's proper spelling, if part of it was typed
            for _, k in ipairs(zd.nm_list()) do if (k:lower() == nm:lower() or k:lower():find(nm:lower(), 1, true)) then nm = k; break; end end
            zd.set_ph_idx(idx, name, nm);
            say(('%s (0x%03X) is a placeholder for %s.'):fmt(name, idx, nm));
        end
    elseif (sub == 'nm') then
        local idx = game.target_index();
        local name = (idx ~= 0) and (zd.name_of(idx) or game.entity_name(idx)) or nil;
        if (name == nil) then say('Target the NM first.'); return; end
        local on = not zd.is_nm(name);
        zd.set_nm(name, on);
        say(name .. (on and ' is marked as an NM.' or ' is no longer marked as an NM.'));
    elseif (sub == 'debug') then
        scan.debug();
    elseif (sub == 'reset') then
        local what = (args[3] or ''):lower();
        if (what == 'pos' or what == 'position') then config.reset('position'); say('The panel is back in its first place.');
        elseif (what == 'all') then config.reset('all'); say('Every setting is back to normal. (Your mob lists are untouched.)');
        else say('Use /nscan reset pos or /nscan reset all.'); end
    else
        for _, h in ipairs(HELP) do
            print(chat.header(addon.name):append(chat.color1(6, h[1])):append(' - '):append(chat.message(h[2])));
        end
    end
end);
