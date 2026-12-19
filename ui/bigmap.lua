-- bigmap.lua : the big map - a window with the zone's in-game map as the background and everything
-- NeoScan knows on top: you, your party and alliance, tracked mobs (live and from the last scan),
-- tracked HELM points, everything the last scan found, and a mob's habitat.
--
-- Opened from the minimap's corner button, the controller button set in Settings, or /nscan bigmap.
-- Drag to pan, mouse wheel to zoom. The controller's buttons are in the legend in its corner.
local imgui   = require('imgui');
local config  = require('configs.config');
local theme   = require('ui.theme');
local colors  = require('core.colors');
local zd      = require('core.zonedata');
local scan    = require('core.scan');
local helm    = require('core.helm');
local pins    = require('core.pins');
local incursion = require('core.incursion');
local regime  = require('core.regime');
local hunt    = require('core.hunt');
local follow  = require('core.follow');
local game    = require('core.game');
local md      = require('core.mapdata');
local habitat = require('core.habitat');
local marks   = require('ui.marks');
local canvas  = require('ui.mapcanvas');
local members = require('core.members');
local nyzul   = require('core.nyzul');
local minimap = require('ui.minimap');
local panel   = require('ui.panel');
local C, u32, tip = theme.C, theme.u32, theme.tip;

local bigmap = {
    open   = false,
    view   = nil,
    follow = true,      -- keep you in the middle
    floor  = nil,       -- a floor picked by hand (nil = the one you're on)
    zone   = nil,
    pick   = nil,       -- a zone picked by hand to look at (nil = the one you're in)
    hab    = nil,       -- the habitat picked on another zone's map
    zbuf   = { '' },    -- the zone picker's search
    held   = {},        -- controller buttons held (set by core\pad.lua)
    last_t = os.clock(),
};

-- Look at another zone's map (nil = back to your own)
function bigmap.show_zone(zid)
    if (zid == helm.zone) then zid = nil; end
    bigmap.pick, bigmap.hab = zid, nil;
end

-- The zone picker: every zone the game has a map for, and every zone with saved habitats
local zone_list, zone_list_n = nil, 0;
local function zones()
    local hz = habitat.zones();
    if (zone_list ~= nil and zone_list_n == #hz) then return zone_list; end
    local seen, out = {}, {};
    for _, z in ipairs(md.zones()) do if (not seen[z]) then seen[z] = true; out[#out + 1] = z; end end
    for _, z in ipairs(hz) do if (not seen[z]) then seen[z] = true; out[#out + 1] = z; end end
    local named = {};
    for _, z in ipairs(out) do
        local n = game.zone_name(z);
        if (not n:match('^Zone %d+$')) then named[#named + 1] = { z = z, n = n }; end
    end
    table.sort(named, function (a, b) return a.n < b.n; end);
    zone_list, zone_list_n = named, #hz;
    return named;
end

local function zone_popup(here)
    if (not imgui.BeginPopup('##ns_bm_zones')) then return; end
    imgui.PushItemWidth(260);
    if (imgui.IsWindowAppearing ~= nil and imgui.IsWindowAppearing()) then imgui.SetKeyboardFocusHere(0); end
    imgui.InputText('##ns_bm_zsearch', bigmap.zbuf, 48, ImGuiInputTextFlags_None or 0);
    imgui.PopItemWidth();
    local q = tostring(bigmap.zbuf[1] or ''):lower();
    if (imgui.Selectable('Your zone: ' .. game.zone_name(here), bigmap.pick == nil)) then bigmap.show_zone(nil); imgui.CloseCurrentPopup(); end
    imgui.Separator();
    imgui.BeginChild('##ns_bm_zlist', { 260, 320 }, false);
    local hz = {};
    for _, z in ipairs(habitat.zones()) do hz[z] = #habitat.names(z); end
    for _, it in ipairs(zones()) do
        if (q == '' or it.n:lower():find(q, 1, true)) then
            local label = it.n .. ((hz[it.z] and hz[it.z] > 0) and ('   (%d habitat%s)'):fmt(hz[it.z], hz[it.z] == 1 and '' or 's') or '');
            if (imgui.Selectable(label .. '##z' .. it.z, (bigmap.pick or here) == it.z)) then
                bigmap.show_zone(it.z);
                imgui.CloseCurrentPopup();
            end
        end
    end
    imgui.EndChild();
    imgui.EndPopup();
end

function bigmap.toggle()
    bigmap.open = not bigmap.open;
    bigmap.auto = false;
    if (bigmap.open) then bigmap.follow = true; end
end

-- Controller presses while the map is open: 'zoom_in', 'zoom_out', 'center', 'close'
-- Controller: which part has it - 'top' (the row of toggles over the map), 'map' (D-pad pans), 'side' (the
-- controls over the list: scan, tabs, search tools, and everything on the other tabs) or 'list' (the mob list).
--   LB: list / side -> map -> top.   RB: top -> map -> list.   Up from the list's first row: side; down from
--   the side's last control: list.  In top / side the D-pad moves along, A presses, B goes back to the map.
bigmap.focus = 'map';
bigmap.pad_t = -100;     -- when the controller was last used on the big map (the focus outline shows a while)

local DIRS = { [0] = 'up', [1] = 'down', [2] = 'left', [3] = 'right' };
function bigmap.dpad_press(b)
    bigmap.pad_t = os.clock();
    bigmap.pad_used = true;
    local d = DIRS[b];
    -- a menu open over the map (X): the D-pad moves through it
    if (bigmap.popup_open) then
        theme.pb_move(d);       -- (by place: down from the colours goes to the icons)
        return;
    end
    if (panel.pad.menu ~= nil) then panel.pad_input(d); return; end
    if (bigmap.focus == 'top') then
        if (d == 'down') then bigmap.focus = 'map';
        elseif (d == 'left') then theme.pb_input('prev');
        elseif (d == 'right') then theme.pb_input('next'); end
    elseif (bigmap.focus == 'side') then
        if (d == 'left' or d == 'up') then theme.pb_input('prev');
        elseif (not theme.pb_input('next') and d == 'down' and config.get('bigmap_tab') == 'mobs') then
            bigmap.focus = 'list';
            panel.pad.i, panel.pad.scroll = 1, true;
        end
    elseif (bigmap.focus == 'map' and (d == 'left' or d == 'right')) then
        -- left / right: the previous / next pin set (the tabs over the map)
        local n, a = #pins.sets(), pins.active();
        local to = a + ((d == 'right') and 1 or -1);
        if (to >= 1 and to <= n) then
            pins.set_active(to);
            print(('[NeoScan] Pin set: %s (%d of %d)'):fmt(pins.sets()[to].name, to, n));
        end
    elseif (bigmap.focus == 'list') then
        if (d == 'up' and panel.pad.i <= 1) then
            bigmap.focus = 'side';
            theme.pb.i, theme.pb.scroll = math.max(1, theme.pb.n.side or 1), true;
        else
            panel.pad_input(d);
        end
    end
end

function bigmap.input(action)
    if (not bigmap.open) then return false; end
    bigmap.pad_t = os.clock();
    bigmap.pad_used = true;
    local v = bigmap.view;
    -- a menu open over the map: A chooses, B shuts it
    if (bigmap.popup_open and (action == 'a' or action == 'b' or action == 'x')) then
        if (action == 'a') then theme.pb_input('a'); else bigmap._close_popup = true; end
        return true;
    end
    if (action == 'close') then bigmap.open = false;
    elseif (action == 'center' or action == 'y') then bigmap.follow = true;
    elseif (action == 'rb') then
        panel.pad.menu = nil;
        if (bigmap.focus == 'top') then
            bigmap.focus = 'map';
        else
            bigmap.focus = 'list';
            bigmap.show_zone(nil);
            config.set('bigmap_side', true);
            config.set('bigmap_tab', 'mobs');
        end
    elseif (action == 'lb') then
        panel.pad.menu = nil;
        if (bigmap.focus == 'map') then
            bigmap.focus = 'top';
            theme.pb.i = 1;
        elseif (bigmap.focus ~= 'top') then
            bigmap.focus = 'map';
        end
    elseif (action == 'b') then
        if (panel.pad.menu ~= nil) then panel.pad_input('b');
        elseif (bigmap.focus ~= 'map') then bigmap.focus = 'map';
        else bigmap.open = false; end
    elseif (action == 'a' or action == 'x') then
        if (panel.pad.menu ~= nil or bigmap.focus == 'list') then panel.pad_input(action);
        elseif ((bigmap.focus == 'top' or bigmap.focus == 'side') and action == 'a') then theme.pb_input('a');
        elseif (bigmap.focus == 'side' and action == 'x') then theme.pb.xfire = true;      -- (a right click on it)
        elseif (bigmap.focus == 'map') then
            -- at the crosshair: A as a left click, X as a right click (done while the map is drawn). A held
            -- on a pin picks it up (the right stick carries it, letting go puts it down); a tap acts on release.
            bigmap.aim = true;
            if (action == 'a') then bigmap.a_down, bigmap.a_held, bigmap.a_pick = os.clock(), true, nil;
            else bigmap._pad_x = true; end
        end
    elseif (action == 'a_up') then
        bigmap.a_held = false;
        if (bigmap.a_dragging) then bigmap.a_dragging = false;       -- (it was carried: put down where the map is drawn)
        elseif (bigmap.a_down ~= nil and bigmap.focus == 'map' and not bigmap.popup_open) then bigmap._pad_a = true; end
        bigmap.a_down = nil;
    elseif (v ~= nil and action == 'zoom_in') then v.zoom = math.min(40, v.zoom * 1.25);
    elseif (v ~= nil and action == 'zoom_out') then v.zoom = math.max(0.15, v.zoom / 1.25);
    else return false; end
    return true;
end

-- The menus that open over the map (a right click, or X): the controller moves through them (D-pad), A
-- chooses, B shuts them. Each is a group of the controller's cursor while it's open.
local function popup_begin()
    if (not bigmap.popup_open) then theme.pb.i = 1; end      -- (just opened: the first item)
    bigmap._popup_now = true;
    theme.pb_begin('popup');
    if (bigmap._close_popup) then bigmap._close_popup = nil; imgui.CloseCurrentPopup(); end
end
local function popup_end() theme.pb_end(); end
-- The same, for a menu opened from inside the side list (whose own count goes on after it)
local function popup_begin_in()
    local P = theme.pb;
    local saved = { P.group, P.k, P.rect_now };
    popup_begin();
    return saved;
end
local function popup_end_in(saved)
    theme.pb_end();
    local P = theme.pb;
    P.group, P.k, P.rect_now = saved[1], saved[2], saved[3];
end
-- A menu line the controller can choose too
local function pmenu(label, enabled)
    local x, y = imgui.GetCursorScreenPos();
    local c = imgui.MenuItem(label, nil, false, enabled ~= false);
    local ww = imgui.GetWindowWidth();
    if (type(ww) ~= 'number') then ww = 220; end
    if (theme.pb_item(x - 2, y - 1, x + ww - 14, y + imgui.GetTextLineHeight() + 3) and enabled ~= false) then
        c = true;
        imgui.CloseCurrentPopup();
    end
    return c;
end

local function dist2(ax, ay, bx, by) local dx, dy = ax - bx, ay - by; return dx * dx + dy * dy; end

local function toggle_pill(id, label, key, x, y, hint)
    local on = config.get(key) == true;
    local c, h = theme.pill(id, label, on, x, y);
    if (h and hint) then tip(hint); end
    if (c) then config.set(key, not on); end
    return theme.pill_w(label);
end

function bigmap.draw()
    panel.pad.on = false;
    -- (a menu opened from the side list has closed: back to the row it was opened on)
    if (not bigmap.popup_open and bigmap._ret_i ~= nil) then theme.pb.i = bigmap._ret_i; bigmap._ret_i = nil; end
    theme.pb.active = (bigmap.open and (bigmap.focus == 'top' or bigmap.focus == 'side')) and bigmap.focus or nil;
    if (bigmap.open and bigmap.popup_open) then theme.pb.active = 'popup'; end
    bigmap._popup_now = false;
    if (not bigmap.open or not game.logged_in()) then
        bigmap.focus = 'map';
        panel.pad.menu = nil;
        return;
    end
    local pe = GetPlayerEntity();
    if (pe == nil or helm.zone == 0) then return; end
    local px, py, pz = pe.Movement.LocalPosition.X, pe.Movement.LocalPosition.Y, pe.Movement.LocalPosition.Z;
    local here = helm.zone;
    if (bigmap.pick == here) then bigmap.pick = nil; end
    local zone = bigmap.pick or here;
    local away = zone ~= here;
    if (bigmap.zone ~= zone) then bigmap.zone, bigmap.view, bigmap.floor, bigmap.follow = zone, nil, nil, not away; end

    local entries = md.entries(zone);
    local auto_e = nil;
    if (away) then
        if (bigmap.floor == nil and entries[1] ~= nil) then bigmap.floor = entries[1].floor; end
    else
        auto_e = md.current(zone, px, py, pz);
    end
    local e = (bigmap.floor ~= nil) and md.entry(zone, bigmap.floor) or auto_e;
    local cfg = config.raw();
    local t = os.clock();
    local dt = math.min(0.1, t - bigmap.last_t);
    bigmap.last_t = t;

    local nc, nv = theme.push(1, nil, { 14, 12 });
    imgui.SetNextWindowPos({ tonumber(cfg.bigmap_x) or 300, tonumber(cfg.bigmap_y) or 120 }, bigmap._place and ImGuiCond_Always or ImGuiCond_FirstUseEver);
    imgui.SetNextWindowSizeConstraints({ config.get('bigmap_side') and 720 or 360, 320 }, { 3000, 3000 });
    if (bigmap._place or not bigmap._sized) then
        imgui.SetNextWindowSize({ tonumber(cfg.bigmap_w) or 760, tonumber(cfg.bigmap_h) or 760 }, ImGuiCond_Always);
        bigmap._sized = true;
    end
    bigmap._place = false;
    local close = false;
    if (imgui.Begin('NeoScan Map##neoscan_bigmap', { true }, theme.WIN_FLAGS_RESIZE)) then
        local ok, err = pcall(function ()
            local dl = imgui.GetWindowDrawList();
            local W = math.floor(theme.avail());
            local x0, y0 = imgui.GetCursorScreenPos();

            -- header: title, zone (and floor), toggles, close
            local tw_, th = theme.title(dl, x0, y0, 'NEOSCAN', 3, 1.15);
            local zn = game.zone_name(zone) .. ((#entries > 1 and e ~= nil) and ('  -  Map ' .. md.map_no(zone, e.floor)) or '');
            dl:AddText({ x0 + tw_ + 12, y0 + th - imgui.GetTextLineHeight() - 1 }, u32(away and C.text or C.muted), theme.fit(zn, W * 0.4));
            theme.pb.skip = true;       -- (close and settings aren't on the controller's row: B closes)
            local c, h = theme.icon_button('##ns_bm_close', x0 + W - 18, y0 + (th - 18) / 2, 'close');
            if (h) then tip('Close the big map'); end
            if (c) then close = true; end
            imgui.SetCursorScreenPos({ x0, y0 });
            imgui.Dummy({ W, th + 2 });

            -- a row of toggles, and the floors when the zone has more than one map
            local rx, ry = imgui.GetCursorScreenPos();
            bigmap._toprow = { rx, ry, rx + W, ry + theme.pill_h() };
            theme.pb.skip = false;
            theme.pb_begin('top');
            local zl = away and 'Back' or 'Zone';
            -- (picking a zone needs typing: not on the controller's row, but Back is)
            theme.pb.skip = not away;
            local zc, zh = theme.pill('##ns_bm_zone', zl, away, rx, ry);
            theme.pb.skip = false;
            if (zh) then tip(away and ('Back to your own zone (' .. game.zone_name(here) .. ')\nRight click to pick another zone') or 'Look at another zone\'s map and its saved habitats'); end
            if (zc) then
                if (away) then bigmap.show_zone(nil); else bigmap.zbuf[1] = ''; imgui.OpenPopup('##ns_bm_zones'); end
            end
            if (away and zh and imgui.IsMouseClicked(1)) then bigmap.zbuf[1] = ''; imgui.OpenPopup('##ns_bm_zones'); end
            zone_popup(here);
            local xx = rx + theme.pill_w(zl) + 6;
            if (not away) then
                local fc, fh = theme.pill('##ns_bm_follow', 'Follow', bigmap.follow, xx, ry);
                if (fh) then tip('Keep yourself in the middle (Y on a controller)'); end
                if (fc) then bigmap.follow = not bigmap.follow; end
                xx = xx + theme.pill_w('Follow') + 6;
            end
            xx = xx + toggle_pill('##ns_bm_names', 'Names', 'bigmap_names', xx, ry, 'Names next to party members and tracked mobs') + 6;
            xx = xx + toggle_pill('##ns_bm_party', 'Party', 'map_party', xx, ry, 'Party and alliance members in the zone, at any distance') + 6;
            xx = xx + toggle_pill('##ns_bm_scan', 'Scan', 'bigmap_scan', xx, ry, 'Everything the last wide scan found (small dots)') + 6;
            xx = xx + toggle_pill('##ns_bm_hab', 'Habitat', 'bigmap_habitat', xx, ry,
                'Where each mob has been seen: every area faintly, the one picked in\nthe Habitats list strongly') + 6;
            xx = xx + toggle_pill('##ns_bm_side', 'List', 'bigmap_side', xx, ry, 'The wide scan button, the zone\'s mobs and the scan results, beside the map') + 6;
            if (not away) then
                xx = xx + toggle_pill('##ns_bm_hunt', 'Nearest', 'hunt_on', xx, ry,
                    'Guide me to the nearest target: the line on the ground goes to the nearest\ntracked mob and follows it; when it\'s defeated, on to the next nearest' ..
                    (hunt.name and ('\n\nNow: ' .. hunt.name .. (hunt.live and '' or ' (where it was last seen)')) or (hunt.why and ('\n\n' .. hunt.why) or ''))) + 6;
            end
            theme.pb.skip = true;
            local gc, gh = theme.icon_button('##ns_bm_gear', x0 + W - 18 - 26, y0 + (th - 18) / 2, 'gear');
            theme.pb.skip = false;
            if (gh) then tip('Settings  (/nscan config)'); end
            if (gc) then config.toggle('show_panel'); end
            if (#entries > 1) then
                local opts = away and {} or { { -1, 'Auto' } };
                for i, en in ipairs(entries) do opts[#opts + 1] = { en.floor, tostring(i) }; end    -- (as the game numbers its maps)
                local sw = theme.segmented_w(opts);
                imgui.SetCursorScreenPos({ math.max(xx + 6, rx + W - sw), ry });
                local pk = theme.segmented('##ns_bm_floor', opts, bigmap.floor or -1);
                if (pk ~= nil) then bigmap.floor = (pk >= 0) and pk or nil; bigmap.view = nil; end
            end
            theme.pb_end();
            imgui.SetCursorScreenPos({ rx, ry + theme.pill_h() + 8 });
            imgui.Dummy({ W, 0 });

            -- the map
            local cx0, cy0 = imgui.GetCursorScreenPos();
            local _, ah = theme.avail();
            local side = config.get('bigmap_side') and math.max(320, math.min(W - 300, tonumber(config.get('bigmap_side_w')) or 380)) or 0;
            local w, h_ = W - (side > 0 and (side + 12) or 0), math.max(120, ah);
            if (bigmap.view == nil) then
                bigmap.view = canvas.fit(e, w, h_);
                bigmap.view.zoom = bigmap.view.zoom * 1.6;
            end
            local view = bigmap.view;
            if (bigmap._goto ~= nil) then view.cx, view.cy = bigmap._goto[1], bigmap._goto[2]; bigmap._goto = nil; bigmap.follow = false; end

            -- the pin sets' tabs, top left over the map: their buttons first, so they get the clicks, not the map
            bigmap.set_tabs_input(cx0, cy0, w);
            imgui.SetCursorScreenPos({ cx0, cy0 });
            -- input: drag pans, wheel zooms round the mouse, the controller's D-pad pans
            imgui.InvisibleButton('##ns_bm_canvas', { w, h_ });
            local hov, act = imgui.IsItemHovered(), imgui.IsItemActive();
            local mx, my = imgui.GetMousePos();
            -- the controller's crosshair (the right stick moves it; against an edge, the map moves instead).
            -- While it's in use it's the pointer: what's under it gets the tooltip, and A / X act there.
            local ret = bigmap.ret;
            if (ret == nil) then ret = { 0.5, 0.5 }; bigmap.ret = ret; end
            local stx, sty = tonumber(bigmap.stick_x) or 0, tonumber(bigmap.stick_y) or 0;
            if (bigmap.focus == 'map' and not bigmap.popup_open and (stx ~= 0 or sty ~= 0)) then
                bigmap.aim, bigmap.pad_used = true, true;
                bigmap._aim_from = { mx, my };          -- (where the mouse was: moving it from there gives it back)
                bigmap.pad_t = os.clock();
                local sp = 700 * dt;
                local nx = ret[1] * w + sp * (math.abs(stx) ^ 1.7) * (stx < 0 and -1 or 1);
                local ny = ret[2] * h_ - sp * (math.abs(sty) ^ 1.7) * (sty < 0 and -1 or 1);
                local m = 14;
                if (nx < m) then view.cx = view.cx - (m - nx) / view.zoom; nx = m; bigmap.follow = false; end
                if (nx > w - m) then view.cx = view.cx + (nx - (w - m)) / view.zoom; nx = w - m; bigmap.follow = false; end
                if (ny < m) then view.cy = view.cy + (m - ny) / view.zoom; ny = m; bigmap.follow = false; end
                if (ny > h_ - m) then view.cy = view.cy - (ny - (h_ - m)) / view.zoom; ny = h_ - m; bigmap.follow = false; end
                ret[1], ret[2] = nx / w, ny / h_;
            end
            -- the mouse used again (moved a little from where it was, however slowly, or a click or the wheel
            -- over the map): it's the pointer again
            if (bigmap.aim) then
                local a = bigmap._aim_from;
                if (a == nil) then a = { mx, my }; bigmap._aim_from = a; end
                local moved = math.abs(mx - a[1]) > 4 or math.abs(my - a[2]) > 4;
                local okio, io = pcall(imgui.GetIO);
                local wheel = okio and io ~= nil and io.MouseWheel ~= nil and io.MouseWheel ~= 0;
                local click = hov and (imgui.IsMouseClicked(0) or imgui.IsMouseClicked(1));
                -- (an A / X press stands in for a click at the crosshair: that's not the mouse)
                if (moved or ((click or wheel) and not bigmap._pad_x and bigmap.a_down == nil)) then
                    bigmap.aim, bigmap._aim_from = false, nil;
                end
            end
            bigmap._lastm = { mx, my };
            local aiming = bigmap.aim and bigmap.focus == 'map' and config.get('pad_on');
            local mhov = hov;       -- (the real mouse over the map: for real clicks)
            if (aiming) then mx, my = cx0 + ret[1] * w, cy0 + ret[2] * h_; hov = true; end
            if (act and bigmap.dragpt == nil) then
                if (bigmap.drag ~= nil) then
                    local dx, dy = mx - bigmap.drag[1], my - bigmap.drag[2];
                    if (dx ~= 0 or dy ~= 0) then
                        view.cx = view.cx - dx / view.zoom;
                        view.cy = view.cy + dy / view.zoom;
                        bigmap.follow = false;
                    end
                end
                bigmap.drag = { mx, my };
            else
                bigmap.drag = nil;
            end
            if (hov) then
                local okk, io = pcall(imgui.GetIO);
                if (okk and io ~= nil and io.MouseWheel ~= nil and io.MouseWheel ~= 0) then
                    canvas.zoom_at(view, cx0, cy0, w, h_, mx, my, io.MouseWheel > 0 and 1.2 or (1 / 1.2));
                end
            end
            local hd = bigmap.held;
            local pan = 420 * dt / view.zoom;
            if (bigmap.focus == 'list' or panel.pad.menu ~= nil) then
                -- held up / down in the list: repeat after a moment
                local now_ = os.clock();
                for _, b in ipairs({ 0, 1 }) do
                    local t0 = hd[b];
                    if (type(t0) == 'number' and now_ - t0 > 0.4) then
                        bigmap._rep = bigmap._rep or {};
                        if (now_ - (bigmap._rep[b] or 0) > 0.07) then bigmap._rep[b] = now_; panel.pad_input(DIRS[b]); end
                    end
                end
            elseif (bigmap.focus == 'map' and not bigmap.popup_open and (hd[0] or hd[1])) then
                -- D-pad up / down zoom in / out (up to 3x a second), round the crosshair; left / right do nothing
                -- (the crosshair against an edge pans)
                local zt_ = (hd[0] and 1 or 0) - (hd[1] and 1 or 0);
                if (zt_ ~= 0) then
                    local f = 3 ^ (zt_ * dt);
                    if (view.zoom * f > 40) then f = 40 / view.zoom; elseif (view.zoom * f < 0.15) then f = 0.15 / view.zoom; end
                    if (aiming) then canvas.zoom_at(view, cx0, cy0, w, h_, mx, my, f); else view.zoom = view.zoom * f; end
                end
            end
            if (away) then bigmap.follow = false; end
            if (bigmap.follow) then view.cx, view.cy = px, py; end

            local w2s, s2w = canvas.draw(dl, cx0, cy0, w, h_, e,
                view, {});
            -- Nyzul Isle (no map in the game): the floor's walls, doors, your path, the rune and lamps
            if (nyzul.on and zone == nyzul.ZONE) then pcall(nyzul.draw, dl, { w2s = w2s, scale = view.zoom, S = 1.2 }); end
            local hover, hoverd = nil, 100;
            local snaps = {};           -- (pins and incursion spots on screen: the crosshair settles on a near one)
            local function near(sx, sy, what)
                local d = dist2(mx, my, sx, sy);
                if (hov and d < hoverd) then hover, hoverd = what, d; end
                if (what.kind == 'pin' or what.kind == 'incpt') then snaps[#snaps + 1] = { sx, sy, d }; end
            end
            local names = config.get('bigmap_names') == true;

            -- habitats: with the Habitat button on, every mob's area in this zone faintly and the picked one
            -- strongly (picked in the Habitats list beside the map)
            bigmap._hab_here = nil;
            if (config.get('bigmap_habitat')) then
                bigmap._hab_zone = zone;
                local sel = bigmap.hab_sel(away);
                local hn = habitat.names(zone);
                -- an area against your level (here, not when looking at another zone): on another floor it's
                -- dimmed or left out; on more than one, only the part on yours is drawn
                local hide_other = config.get('level_mode') == 'hide';
                local function hab(n, fill, line, pts, dots)
                    local shape, f = habitat.shape(zone, n), 1;
                    if (not away) then
                        local st, _, part = habitat.level(zone, n);
                        if (st == 'other') then
                            if (hide_other) then return; end
                            f = 0.3;
                        elseif (st == 'mixed') then
                            shape = part;
                        end
                    end
                    canvas.area(dl, w2s, shape, pts, marks.hue(n), fill * f, line * f, dots);
                end
                for _, n in ipairs(hn) do
                    -- (with one picked, only it is shown)
                    if (sel == nil) then hab(n, 0.10, 0.45, nil, false); end
                end
                local rec = sel and habitat.get(zone, sel);
                if (rec ~= nil) then hab(sel, 0.24, 0.9, rec.pts, true); end
                if (hov) then
                    local wx, wy = s2w(mx, my);
                    local here_n = {};
                    for _, n in ipairs(hn) do
                        if ((sel == nil or n == sel) and habitat.inside(zone, n, wx, wy)) then here_n[#here_n + 1] = n; end
                    end
                    if (#here_n > 0) then bigmap._hab_here = here_n; end
                end
            end

            -- everything the last scan found
            if (not away and config.get('bigmap_scan')) then
                for i, r in pairs(scan.results) do
                    if (r.id == scan.scan_id and r.x ~= nil and not zd.tracked(i, r.name)) then
                        local sx, sy = w2s(r.x, r.y);
                        local isnm, ph = r.name and zd.is_nm(r.name), zd.ph_of(i, r.name);
                        local col = isnm and colors.kind('nm') or (ph and colors.ph() or { 0.85, 0.82, 0.92, 1 });
                        dl:AddCircleFilled({ sx, sy }, 3.2, marks.RGBA(0, 0, 0, 0.7), 10);
                        dl:AddCircleFilled({ sx, sy }, 2.3, marks.U(col, 0.85), 10);
                        near(sx, sy, { kind = 'scan', r = r, ph = ph, nm = isnm, c = col });
                    end
                end
            end

            -- tracked HELM points
            for _, p in ipairs(away and {} or helm.points()) do
                local ty = helm.BY_NAME[p.t];
                if (ty ~= nil and helm.tracked(ty)) then
                    local s, rt = helm.state(p);
                    if (s == 'active' or s == 'stale' or config.get('map_show_gone')) then
                        local sx, sy = w2s(p.x, p.y);
                        marks.helm(dl, sx, sy, 1, ty.color, s, t);
                        near(sx, sy, { kind = 'helm', p = p, s = s, rt = rt, c = ty.color, d = math.sqrt(dist2(p.x, p.y, px, py)) });
                    end
                end
            end

            -- tracked mobs
            local keep = math.max(60, (tonumber(config.get('scan_keep')) or 10) * 60);
            for _, m in ipairs(away and {} or minimap.tracked_mobs()) do
                local col = colors.mob(m.k, m.n);
                local sx, sy = w2s(m.x, m.y);
                local a = m.live and 1 or math.max(0.30, 0.85 - 0.55 * (os.time() - (m.t or 0)) / keep);
                local other = m.lv ~= nil and m.lv ~= 0;
                if (other) then a = a * 0.35; end
                marks.mob(dl, sx, sy, 1.15, col, a, m.live, m.k ~= 'track' and not other, t);
                if (other) then marks.level(dl, sx + 7, sy - 7, m.lv, 1.1, col); end
                if (names) then marks.otext(dl, sx + 10, sy - 8, (m.n or '') .. (other and (m.lv > 0 and '  (above)' or '  (below)') or ''), col, a); end
                near(sx, sy, { kind = 'mob', m = m, c = col, d = math.sqrt(dist2(m.x, m.y, px, py)) });
            end

            -- your pins
            local guided = pins.guided(zone);
            local efl = (#entries > 1 and e ~= nil) and e.floor or nil;
            -- (the incursion's own markers are drawn below: its guide pin isn't drawn over one of them)
            local inc_shown = incursion.here(zone) ~= nil and (config.get('bigmap_tab') == 'inc' or (incursion.on and incursion.zone == zone));
            local function near_inc(x, y)
                if (not inc_shown) then return false; end
                for _, ip in ipairs(incursion.points(zone)) do
                    if (ip.x ~= nil and dist2(ip.x, ip.y, x, y) < 2.5 * 2.5) then return true; end
                end
                return false;
            end
            for _, pn in ipairs(pins.zone(zone)) do
              local gp = guided ~= nil and guided.id == pn.id;
              if (not (pn.inc and not gp) and (pins.on_floor(pn, zone, efl) or gp)) then
                local sx, sy = w2s(pn.x, pn.y);
                local bare = pins.hidden(pn, zone, near_inc);       -- (just its ring and line: the marker is the incursion's)
                if (guided ~= nil and guided.id == pn.id) then
                    local ph = (t * 1.2) % 1;
                    dl:AddCircle({ sx, sy }, 11 + ph * 8, marks.U(pn.c, 0.75 * (1 - ph)), 24, 1.6);
                    if (not away) then
                        -- the walkable path when there is one, else straight
                        local P = (config.get('guide_smooth') ~= false) and pins.smooth_path() or pins.path;
                        local prev = { w2s(px, py) };
                        if (P ~= nil and #P >= 2) then
                            for i = 2, #P do
                                local q = { w2s(P[i][1], P[i][2]) };
                                dl:AddLine(prev, q, marks.U({ 0, 0, 0 }, 0.5), 4.5);
                                dl:AddLine(prev, q, marks.U(pn.c, 0.9), 2.5);
                                prev = q;
                            end
                        else
                            dl:AddLine(prev, { sx, sy }, marks.U(pn.c, 0.55), 2);
                        end
                    end
                end
                if (not bare) then
                    marks.icon(dl, pins.icon_of(pn), sx, sy, 8, pn.c, 1);
                    if (names or bigmap.pin_names ~= false) then marks.otext(dl, sx + 11, sy - 9, pn.name, pn.c, 0.95); end
                    near(sx, sy, { kind = 'pin', p = pn, c = pn.c, d = math.sqrt(dist2(pn.x, pn.y, px, py)) });
                end
              end
            end

            -- incursion places (while the Incursion tab is open or one is going on)
            if (incursion.here(zone) ~= nil and (config.get('bigmap_tab') == 'inc' or (incursion.on and incursion.zone == zone))) then
                local efl2 = (#entries > 1 and e ~= nil) and e.floor or nil;
                for _, ip in ipairs(incursion.points(zone)) do
                    if (ip.x ~= nil and (efl2 == nil or ip.floor == nil or ip.floor == efl2)) then
                        local sx, sy = w2s(ip.x, ip.y);
                        local cur_ph = incursion.on and ip.phase == incursion.phase;
                        local col = cur_ph and { 1.0, 0.55, 0.20 } or { 0.85, 0.75, 0.60 };
                        marks.icon(dl, ip.kind == 'boss' and 'alert' or 'flag', sx, sy, cur_ph and 8 or 6, col, cur_ph and 1 or 0.7);
                        local lab = (ip.kind == 'boss') and ('P' .. ip.phase .. ' boss') or ((ip.kind == 'start') and 'Start' or ('P' .. ip.phase .. ' rally'));
                        marks.otext(dl, sx + 10, sy - 8, lab, col, cur_ph and 1 or 0.75);
                        near(sx, sy, { kind = 'incpt', p = ip, c = col });
                    end
                end
            end

            -- party and alliance
            if (not away and config.get('map_party')) then
                for _, m in ipairs(game.party()) do
                    local col = members.color(m);
                    -- (a place that hasn't changed for a while, far away: last known, dimmed)
                    if (m.stale) then col = { col[1] * 0.55, col[2] * 0.55, col[3] * 0.55, 1 }; end
                    local sx, sy = w2s(m.x, m.y);
                    -- (one you track: a ring that pulses)
                    if (members.tracked(m.name)) then
                        local ph = (os.clock() * 1.2) % 1;
                        dl:AddCircle({ sx, sy }, 9 + ph * 7, marks.U(col, 0.75 * (1 - ph)), 20, 1.6);
                    end
                    marks.member(dl, sx, sy, 1.1, col);
                    if (names) then marks.otext(dl, sx + 9, sy - 8, (m.name or '') .. (m.stale and ' (last seen)' or ''), col, 0.95); end
                    near(sx, sy, { kind = 'member', m = m, c = col, d = math.sqrt(dist2(m.x, m.y, px, py)) });
                end
            end

            -- you (only on your own floor's map)
            if (not away and e == auto_e) then
                local sx, sy = w2s(px, py);
                marks.player(dl, sx, sy, math.cos(pe.Heading), math.sin(pe.Heading), 1.3, minimap.line_col());
                if (names) then marks.otext(dl, sx + 11, sy - 9, game.player_name() or '', { 1, 1, 1 }, 0.95); end
            end

            -- the corner: where the mouse is, and how to move about
            local lh = imgui.GetTextLineHeight();
            if (hov) then
                local wx, wy = s2w(mx, my);
                local g = e and md.grid(e, wx, wy);
                local where = away and ('%.0f, %.0f%s'):fmt(wx, wy, g and ('   (' .. g .. ')') or '')
                    or ('%.0f, %.0f   %dy from you'):fmt(wx, wy, math.floor(math.sqrt(dist2(wx, wy, px, py))));
                marks.otext(dl, cx0 + 8, cy0 + h_ - lh - 6, where, { 1, 1, 1 }, 0.85);
            end
            if (e == nil or md.game_pic(e) == nil) then
                local why = (e == nil) and md.why(zone, nil) or (md.diag[e.zone .. '_' .. e.floor] or md.why(zone, e));
                marks.otext(dl, cx0 + 8, cy0 + 8, theme.fit('No in-game map: ' .. why, w - 16), C.muted, 0.9);
            end
            canvas.done(dl);
            dl:AddRect({ cx0, cy0 }, { cx0 + w, cy0 + h_ }, u32({ 1, 1, 1, 0.10 }), 6, C.rall, 1);

            -- left-drag a pin or an incursion place to move it (dropped where you let go)
            local movable = hover ~= nil and ((hover.kind == 'pin' and not hover.p.hunt and not hover.p.member) or hover.kind == 'incpt');
            if (mhov and imgui.IsMouseClicked(0) and movable) then
                bigmap.dragpt = { kind = hover.kind, p = hover.p, c = hover.c };
            end
            -- the controller: A held on one for a moment picks it up (what was under the crosshair when A went down)
            if (bigmap.a_held and bigmap.a_pick == nil) then
                bigmap.a_pick = movable and { kind = hover.kind, p = hover.p, c = hover.c } or false;
            end
            if (bigmap.a_held and bigmap.a_pick and bigmap.dragpt == nil and os.clock() - (bigmap.a_down or os.clock()) >= 0.35) then
                local ap = bigmap.a_pick;
                bigmap.dragpt = { kind = ap.kind, p = ap.p, c = ap.c, pad = true };
                bigmap.a_dragging = true;
            end
            if (bigmap.dragpt ~= nil) then
                local dp = bigmap.dragpt;
                local wx, wy = s2w(mx, my);
                if ((not dp.pad and imgui.IsMouseDown(0)) or (dp.pad and bigmap.a_held)) then
                    -- where it would go
                    dl:AddLine({ mx, my - 14 }, { mx, my + 14 }, marks.U({ 1, 1, 1 }, 0.35), 1);
                    dl:AddLine({ mx - 14, my }, { mx + 14, my }, marks.U({ 1, 1, 1 }, 0.35), 1);
                    local ic = (dp.kind == 'pin') and dp.p.icon or ((dp.p.kind == 'boss') and 'alert' or 'flag');
                    marks.icon(dl, ic, mx, my, 9, dp.c or { 1, 0.55, 0.2 }, 0.9);
                    local g = e and md.grid(e, wx, wy);
                    marks.otext(dl, mx + 12, my + 6, g or '', { 1, 1, 1 }, 0.9);
                    hover = nil;
                else
                    local fl = e and e.floor or nil;
                    if (dp.kind == 'pin') then
                        dp.p.x, dp.p.y, dp.p.z, dp.p.floor = math.floor(wx * 10 + 0.5) / 10, math.floor(wy * 10 + 0.5) / 10, nil, fl;
                        pins.touch();
                    else
                        incursion.set_spot(zone, dp.p.key, wx, wy, nil, fl);
                        -- guiding there already: follow it
                        local g = pins.guided(zone);
                        if (g ~= nil and g.inc and incursion.on) then incursion.guide_to(zone, dp.p.key, true); end
                    end
                    bigmap.dragpt = nil;
                end
            end

            -- right click: on a pin, edit it; anywhere else, drop a pin there
            -- the crosshair on a pin set's tab: A shows the set (+ adds one), X opens its menu
            local tab_at = aiming and bigmap.set_tab_at(mx, my) or nil;
            if (tab_at ~= nil and (bigmap._pad_a or bigmap._pad_x)) then
                if (bigmap._pad_a) then bigmap.set_tab_click(tab_at); else bigmap.set_tab_menu(tab_at, mx, my); end
                bigmap._pad_a, bigmap._pad_x = nil, nil;
            end
            -- A at the crosshair: guide to the pin / party member / incursion point under it, else a pin there
            if (bigmap._pad_a) then
                bigmap._pad_a = nil;
                if (hover ~= nil and hover.kind == 'pin') then
                    local gp = pins.guided(zone);
                    local on = gp ~= nil and gp.id == hover.p.id;
                    if (not away) then pins.set_guide(on and nil or zone, (not on) and hover.p.id or nil); end
                elseif (hover ~= nil and hover.kind == 'member' and not away) then
                    if (follow.name == hover.m.name) then follow.set(nil); else follow.set(hover.m.name); end
                elseif (hover ~= nil and hover.kind == 'incpt' and not away) then
                    incursion.guide_to(zone, hover.p.key);
                else
                    local wx, wy = s2w(mx, my);
                    pins.add(zone, wx, wy, nil, nil, e and e.floor or nil);
                    print(('[NeoScan] Pin dropped at %.0f, %.0f. (X on it to name it, change it, or be guided to it.)'):fmt(wx, wy));
                end
            end
            local rclick = (mhov and imgui.IsMouseClicked(1)) or bigmap._pad_x;
            -- (opened with X: at the crosshair; with the mouse: where it is)
            if (bigmap._pad_x) then bigmap._popup_at = { mx, my };
            elseif (mhov and imgui.IsMouseClicked(1)) then bigmap._popup_at = nil; end
            bigmap._pad_x = nil;
            if (rclick) then
                if (hover ~= nil and hover.kind == 'pin' and not hover.p.member and not hover.p.hunt) then
                    bigmap.edit_pin(zone, hover.p.id);
                elseif (hover ~= nil and hover.kind == 'member' and not away) then
                    bigmap._member = hover.m.name;
                    imgui.OpenPopup('##ns_bm_member');
                else
                    local wx, wy = s2w(mx, my);
                    bigmap._drop = { zone = zone, x = wx, y = wy, floor = e and e.floor or nil };
                    imgui.OpenPopup('##ns_bm_drop');
                end
            end
            bigmap.popup_pos();
            if (imgui.BeginPopup('##ns_bm_drop')) then
                popup_begin();
                local dp = bigmap._drop;
                if (dp ~= nil) then
                    imgui.TextColored(C.muted, ('%.0f, %.0f'):fmt(dp.x, dp.y));
                    imgui.Separator();
                    if (pmenu('Drop a pin here')) then
                        local pn = pins.add(dp.zone, dp.x, dp.y, nil, nil, dp.floor);
                        bigmap._open_edit = { dp.zone, pn.id };
                    end
                    if (pmenu('Drop a pin here and guide me to it', dp.zone == helm.zone)) then
                        local pn = pins.add(dp.zone, dp.x, dp.y, nil, nil, dp.floor);
                        pins.set_guide(dp.zone, pn.id);
                    end
                end
                popup_end();
                imgui.EndPopup();
            end
            -- (a pin just dropped from that menu: its editor, now the menu has shut)
            if (bigmap._open_edit ~= nil) then
                local oe = bigmap._open_edit;
                bigmap._open_edit = nil;
                bigmap.edit_pin(oe[1], oe[2]);
            end
            bigmap.popup_pos();
            if (imgui.BeginPopup('##ns_bm_member')) then
                popup_begin();
                local who = bigmap._member;
                if (who ~= nil) then
                    imgui.TextColored(C.muted, who);
                    imgui.Separator();
                    if (follow.name == who) then
                        if (pmenu('Stop guiding me to them')) then follow.set(nil); end
                    elseif (pmenu('Guide me to them')) then
                        follow.set(who);
                    end
                end
                popup_end();
                imgui.EndPopup();
            end
            bigmap.draw_pin_editor();

            -- the pin sets' tabs (drawn over the map) and the menu a right click (or X) on one opens
            bigmap.set_tabs_draw(dl);
            if (bigmap._open_set_menu) then bigmap._open_set_menu = nil; imgui.OpenPopup('##ns_pinset'); end
            bigmap.popup_pos();
            if (imgui.BeginPopup('##ns_pinset')) then
                popup_begin();
                local si = bigmap._set_edit;
                local st = si and pins.sets()[si];
                if (st ~= nil) then
                    imgui.TextColored(C.muted, 'Name');
                    imgui.PushItemWidth(180);
                    if (imgui.InputText('##ns_pinset_name', bigmap.sbuf, 24)) then
                        local n = tostring(bigmap.sbuf[1] or ''):gsub('^%s+', ''):gsub('%s+$', '');
                        if (n ~= '') then pins.rename_set(si, n); end
                    end
                    imgui.PopItemWidth();
                    imgui.Spacing();
                    imgui.TextColored(C.muted, 'Colour');
                    local pdl = imgui.GetWindowDrawList();
                    for i, c in ipairs(pins.SET_COLORS) do
                        if (i > 1) then imgui.SameLine(); end
                        local x, y = imgui.GetCursorScreenPos();
                        local pick = imgui.InvisibleButton('##ns_pinset_c' .. i, { 22, 22 });
                        if (theme.pb_item(x, y, x + 22, y + 22)) then pick = true; end
                        if (pick) then pins.color_set(si, c); end
                        local same = math.abs(st.c[1] - c[1]) < 0.01 and math.abs(st.c[2] - c[2]) < 0.01 and math.abs(st.c[3] - c[3]) < 0.01;
                        pdl:AddCircleFilled({ x + 11, y + 11 }, 8.5, marks.U(c, 1), 20);
                        if (same or imgui.IsItemHovered()) then pdl:AddCircle({ x + 11, y + 11 }, 10.5, marks.U({ 1, 1, 1 }, same and 1 or 0.5), 20, 2); end
                    end
                    imgui.Spacing();
                    imgui.Separator();
                    if (pins.active() ~= si and pmenu('Show this set')) then pins.set_active(si); end
                    if (#pins.sets() > 1 and pmenu('Delete this set (and its pins)')) then pins.remove_set(si); end
                end
                popup_end();
                imgui.EndPopup();
            end

            -- the crosshair, while the controller points
            if (aiming) then
                local rc = u32({ 1, 1, 1, 0.95 });
                local sh = u32({ 0, 0, 0, 0.7 });
                local r = 9;
                for _, col in ipairs({ { sh, 3.5 }, { rc, 1.6 } }) do
                    dl:AddCircle({ mx, my }, r, col[1], 24, col[2]);
                    dl:AddLine({ mx - r - 6, my }, { mx - r + 3, my }, col[1], col[2]);
                    dl:AddLine({ mx + r - 3, my }, { mx + r + 6, my }, col[1], col[2]);
                    dl:AddLine({ mx, my - r - 6 }, { mx, my - r + 3 }, col[1], col[2]);
                    dl:AddLine({ mx, my + r - 3 }, { mx, my + r + 6 }, col[1], col[2]);
                end
                dl:AddCircleFilled({ mx, my }, 1.8, u32(theme.NEON2), 8);
            end
            -- what the controller's buttons do, in a corner of the map (once you've used it here)
            if (config.get('pad_on') and bigmap.pad_used and config.get('pad_legend') ~= false) then
                bigmap.draw_legend(dl, cx0 + 8, cy0 + h_ - 8, w - 20);
            end

            -- the controller's crosshair, let go near a pin or an incursion spot (within about 22 px): it glides onto it
            -- (not while carrying one, and the stick moves it straight off again)
            if (aiming and stx == 0 and sty == 0 and not (bigmap.dragpt ~= nil and bigmap.dragpt.pad)) then
                local best = nil;
                for _, c in ipairs(snaps) do if (c[3] < 22 * 22 and (best == nil or c[3] < best[3])) then best = c; end end
                if (best ~= nil and best[3] > 0.25) then
                    local k = math.min(1, dt * 14);
                    local nx, ny = mx + (best[1] - mx) * k, my + (best[2] - my) * k;
                    if (dist2(nx, ny, best[1], best[2]) < 0.5) then nx, ny = best[1], best[2]; end
                    ret[1], ret[2] = (nx - cx0) / w, (ny - cy0) / h_;
                end
            end

            -- the tooltip for whatever is under the mouse (or the controller's crosshair, beside it)
            marks.tip_at = aiming and { mx, my } or nil;
            if (hover == nil and nyzul.on and zone == nyzul.ZONE and hov) then
                local nl = nyzul.hover(w2s, mx, my, 144);
                if (nl ~= nil) then marks.tip(nl, { 0.3, 0.9, 1.0, 1 }); end
            end
            if (hover == nil and bigmap._hab_here ~= nil) then
                marks.tip(bigmap._hab_here, marks.hue(bigmap._hab_here[1]));
            elseif (hover ~= nil) then
                if (hover.kind == 'helm') then marks.tip(minimap.helm_lines(hover.p, hover.s, hover.rt, hover.d), hover.c);
                elseif (hover.kind == 'incpt') then
                    local ip = hover.p;
                    marks.tip({ ip.label, ip.grid and ('%s, map %d%s'):fmt(ip.grid, ip.map or 1, ip.own and '  (your spot)' or '') or (ip.own and '(your spot)' or ''),
                        'Drag it to move it.  Guide to it from the Incursion tab' }, hover.c);
                elseif (hover.kind == 'pin') then
                    local l = minimap.pin_lines(hover.p, hover.d);
                    local gp = pins.guided(zone);
                    if (gp ~= nil and gp.id == hover.p.id and not away) then
                        if (pins.path ~= nil) then
                            local len = 0;
                            local P = pins.path;
                            for i = 2, #P do len = len + math.sqrt((P[i][1] - P[i - 1][1]) ^ 2 + (P[i][2] - P[i - 1][2]) ^ 2); end
                            l[#l + 1] = ('Walking: about %dy'):fmt(math.floor(len));
                        elseif (pins.path_why ~= nil) then
                            l[#l + 1] = 'Straight line: ' .. pins.path_why;
                        end
                    end
                    if (away) then l[2] = ('%.0f, %.0f'):fmt(hover.p.x, hover.p.y); end
                    l[#l + 1] = 'Drag to move it, right-click to change it';
                    marks.tip(l, hover.c);
                elseif (hover.kind == 'mob') then marks.tip(minimap.mob_lines(hover.m, hover.d, px, py), hover.c);
                elseif (hover.kind == 'member') then
                    marks.tip({ hover.m.name or '?', (hover.m.ally and 'Alliance' or 'Party') .. ('  -  %d%% HP'):fmt(hover.m.hpp or 0),
                        ('%dy away'):fmt(math.floor(hover.d)),
                        (follow.name == hover.m.name) and 'Guiding you to them (right-click to stop)' or 'Right-click: guide me to them' }, hover.c);
                else
                    local r = hover.r;
                    local lines = { ('%s  %03X'):fmt(r.name or '?', r.idx) };
                    if (hover.nm) then lines[#lines + 1] = 'Notorious monster'; end
                    if (hover.ph) then lines[#lines + 1] = 'Placeholder for ' .. hover.ph; end
                    if (r.lvl and r.lvl > 0) then lines[#lines + 1] = 'Level ' .. r.lvl; end
                    lines[#lines + 1] = ('Scanned %s ago'):fmt(game.ago(os.time() - (r.t or 0)));
                    marks.tip(lines, hover.c);
                end
            end
            marks.tip_at = nil;

            -- the sidebar: wide scan, then the zone's mobs or the last scan's results
            if (side > 0) then
                imgui.SetCursorScreenPos({ cx0 + w + 12, cy0 });
                imgui.PushStyleColor(ImGuiCol_ChildBg, { 0, 0, 0, 0 });
                imgui.BeginChild('##ns_bm_side', { side, h_ }, false, ImGuiWindowFlags_NoScrollbar);
                local row_w = theme.ROW_W;
                local SW = math.floor(theme.avail());
                theme.ROW_W = SW;
                theme.pb_begin('side');
                if (away) then
                    bigmap.draw_habitats(zone, SW, true);
                    imgui.Spacing();
                    bigmap.draw_pins(zone, SW, true, px, py);
                    theme.pb_end();
                    theme.ROW_W = row_w;
                    imgui.EndChild();
                    imgui.PopStyleColor(1);
                    return;
                end
                panel.draw_scan_bar(SW);
                local tabs = { { 'mobs', 'Mobs', 'Everything in this zone: tick to scan for it or track it, right click for placeholders' },
                               { 'results', 'Results', 'What the last wide scan found, nearest first' },
                               { 'habitat', 'Habitats', 'Where each mob in this zone has been seen' },
                               { 'pins', 'Pins', 'Places you marked: right-click the map to drop one' },
                               { 'regime', 'Regime', 'Your training regime (Field Manual / Grounds Tome): area, status, targets, last rewards' } };
                -- short names so they fit
                tabs[2][2], tabs[3][2] = 'Scan', 'Habitat';
                local has_inc = incursion.here(zone) ~= nil;
                if (has_inc) then
                    tabs[#tabs + 1] = { 'inc', 'Inc.', 'This zone\'s Crystal Warrior Incursion: phases, kills, bosses, guiding' };
                end
                local cur = config.get('bigmap_tab');
                if (cur ~= 'results' and cur ~= 'habitat' and cur ~= 'pins' and cur ~= 'regime' and not (cur == 'inc' and has_inc)) then cur = 'mobs'; end
                local pk = theme.segmented('##ns_bm_tabs', tabs, cur);
                if (pk ~= nil and pk ~= cur) then config.set('bigmap_tab', pk); cur = pk; end
                panel.pad.on = (bigmap.focus == 'list' and cur == 'mobs');
                if (cur == 'results') then panel.draw_results(SW);
                elseif (cur == 'habitat') then bigmap.draw_habitats(zone, SW, false);
                elseif (cur == 'pins') then bigmap.draw_pins(zone, SW, false, px, py);
                elseif (cur == 'inc') then bigmap.draw_incursion(zone, SW, px, py, pz);
                elseif (cur == 'regime') then bigmap.draw_regime(SW);
                else panel.draw_mobs(SW); end
                theme.pb_end();      -- (the Mobs tab ends it over its list)
                theme.ROW_W = row_w;
                imgui.EndChild();
                imgui.PopStyleColor(1);
            end
            if (side <= 0 and (bigmap.focus == 'list' or bigmap.focus == 'side')) then bigmap.focus = 'map'; end
            -- which side the controller is on: a neon outline for a few seconds after a button
            if (os.clock() - bigmap.pad_t < 4) then
                local fa = math.min(1, (4 - (os.clock() - bigmap.pad_t)) / 1.0);
                local wdl = imgui.GetWindowDrawList();
                local c = u32({ theme.NEON2[1], theme.NEON2[2], theme.NEON2[3], 0.7 * fa });
                if ((bigmap.focus == 'list' or bigmap.focus == 'side') and side > 0) then
                    wdl:AddRect({ cx0 + w + 6, cy0 - 4 }, { cx0 + w + 12 + side + 4, cy0 + h_ + 4 }, c, 8, 0, 2);
                elseif (bigmap.focus == 'top' and bigmap._toprow ~= nil) then
                    local r = bigmap._toprow;
                    wdl:AddRect({ r[1] - 6, r[2] - 5 }, { r[3] + 4, r[4] + 5 }, c, 8, 0, 2);
                else
                    wdl:AddRect({ cx0 - 2, cy0 - 2 }, { cx0 + w + 2, cy0 + h_ + 2 }, c, 8, 0, 2);
                end
            end
        end);
        if (not ok) then
            imgui.TextColored(C.bad, 'Big map error (see the chat log)');
            if (not bigmap._err) then bigmap._err = true; print('[NeoScan] big map error: ' .. tostring(err)); end
        end
        theme.remember_pos('bigmap_x', 'bigmap_y');
        local ww, wh = imgui.GetWindowSize();
        if (type(ww) == 'table') then ww, wh = ww.x or ww[1], ww.y or ww[2]; end
        if (type(ww) == 'number' and (math.abs(ww - (tonumber(cfg.bigmap_w) or 0)) > 0.5 or math.abs(wh - (tonumber(cfg.bigmap_h) or 0)) > 0.5)) then
            cfg.bigmap_w, cfg.bigmap_h = ww, wh;
            bigmap._dirty = true;
        end
        if (bigmap._dirty and not imgui.IsMouseDown(0)) then bigmap._dirty = false; config.save(); end
    end
    imgui.End();
    theme.pop(nc, nv);
    bigmap.popup_open = bigmap.open and bigmap._popup_now or false;
    if (close) then bigmap.open = false; end
end

function bigmap.replace() bigmap._place = true; end

----------------------------------------------------------------------------------------------------
-- The controller legend: Xbox-style buttons (A green, B red, X blue, Y yellow; shoulders and triggers
-- as small rounded keys; the D-pad and the right stick drawn), for what the part that has the
-- controller does. Drawn from its bottom-left corner (x, y).
----------------------------------------------------------------------------------------------------
local XB = { a = { 0.36, 0.75, 0.25 }, b = { 0.86, 0.26, 0.24 }, x = { 0.20, 0.50, 0.92 }, y = { 0.95, 0.76, 0.15 } };
local function face(dl, x, y, k)
    local r = 8;
    dl:AddCircleFilled({ x + r, y }, r, u32({ XB[k][1], XB[k][2], XB[k][3], 1 }), 20);
    local L = k:upper();
    local tw_ = imgui.CalcTextSize(L);
    dl:AddText({ x + r - tw_ / 2, y - imgui.GetTextLineHeight() / 2 }, u32({ 1, 1, 1, 1 }), L);
    return r * 2;
end
local function key(dl, x, y, L)
    imgui.SetWindowFontScale(0.8);
    local tw_ = imgui.CalcTextSize(L);
    local lh = imgui.GetTextLineHeight();
    local w_ = tw_ + 8;
    dl:AddRectFilled({ x, y - 8 }, { x + w_, y + 8 }, u32({ 0.22, 0.22, 0.26, 1 }), 5);
    dl:AddRect({ x, y - 8 }, { x + w_, y + 8 }, u32({ 1, 1, 1, 0.35 }), 5, 0, 1);
    dl:AddText({ x + 4, y - lh / 2 }, u32({ 1, 1, 1, 0.95 }), L);
    imgui.SetWindowFontScale(1);
    return w_;
end
local function dpad(dl, x, y)
    local c = u32({ 0.85, 0.85, 0.90, 1 });
    dl:AddRectFilled({ x + 5, y - 8 }, { x + 11, y + 8 }, c, 1.5);
    dl:AddRectFilled({ x, y - 3 }, { x + 16, y + 3 }, c, 1.5);
    return 16;
end
local function stick(dl, x, y, L)
    dl:AddCircleFilled({ x + 8, y }, 8, u32({ 0.22, 0.22, 0.26, 1 }), 20);
    dl:AddCircle({ x + 8, y }, 8, u32({ 1, 1, 1, 0.5 }), 20, 1.2);
    imgui.SetWindowFontScale(0.75);
    local tw_ = imgui.CalcTextSize(L);
    dl:AddText({ x + 8 - tw_ / 2, y - imgui.GetTextLineHeight() / 2 }, u32({ 1, 1, 1, 0.95 }), L);
    imgui.SetWindowFontScale(1);
    return 16;
end

function bigmap.draw_legend(dl, x0, y0, maxw)
    local items;
    if (bigmap.popup_open) then
        items = { { { 'dpad' }, 'Move' }, { { 'a' }, 'Choose' }, { { 'b' }, 'Back' } };
    elseif (bigmap.focus == 'map') then
        items = {
            { { 'stick', 'R' }, 'Point (edge: pan)' }, { { 'a' }, 'Pin / guide (hold: move)' }, { { 'x' }, 'Options' },
            { { 'dpad' }, 'Zoom (up / down)  Pin set (left / right)' }, { { 'y' }, 'Centre' },
            { { 'key', 'LB' }, 'Toggles' }, { { 'key', 'RB' }, 'Mob list' }, { { 'b' }, 'Close' },
        };
    elseif (bigmap.focus == 'list') then
        items = { { { 'dpad' }, 'Move' }, { { 'a' }, 'Tick' }, { { 'x' }, 'Menu' }, { { 'key', 'LB' }, 'Map' }, { { 'b' }, 'Back' } };
    else
        items = { { { 'dpad' }, 'Move' }, { { 'a' }, 'Press' }, { { 'key', bigmap.focus == 'top' and 'RB' or 'LB' }, 'Map' }, { { 'b' }, 'Back' } };
    end
    -- measure each item, put them on as many lines as the map's width needs, then draw them (lines stacked
    -- up from the corner, each on its own dark strip)
    local lh = imgui.GetTextLineHeight();
    local function width_of(it)
        local tot = 0;
        for k = 1, #it - 1 do
            local g = it[k];
            if (g[1] == 'key') then imgui.SetWindowFontScale(0.8); tot = tot + imgui.CalcTextSize(g[2]) + 8 + 3; imgui.SetWindowFontScale(1);
            else tot = tot + 16 + 3; end
        end
        return tot + imgui.CalcTextSize(it[#it]) + 14;
    end
    maxw = maxw or 2000;
    local lines, cur, cw = {}, {}, 0;
    for _, it in ipairs(items) do
        local iw = width_of(it);
        if (#cur > 0 and cw + iw > maxw) then lines[#lines + 1] = { items = cur, w = cw }; cur, cw = {}, 0; end
        cur[#cur + 1] = it;
        cw = cw + iw;
    end
    if (#cur > 0) then lines[#lines + 1] = { items = cur, w = cw }; end
    local LH = 28;
    for li, ln in ipairs(lines) do
        local yc = y0 - 12 - (#lines - li) * LH;
        dl:AddRectFilled({ x0 - 4, yc - 13 }, { x0 + ln.w + 2, yc + 13 }, u32({ 0.04, 0.03, 0.07, 0.78 }), 7);
        local x = x0 + 2;
        for _, it in ipairs(ln.items) do
            for k = 1, #it - 1 do
                local g = it[k];
                if (g[1] == 'key') then x = x + key(dl, x, yc, g[2]) + 3;
                elseif (g[1] == 'dpad') then x = x + dpad(dl, x, yc) + 3;
                elseif (g[1] == 'stick') then x = x + stick(dl, x, yc, g[2]) + 3;
                else x = x + face(dl, x, yc, g[1]) + 3; end
            end
            local L = it[#it];
            dl:AddText({ x + 1, yc - lh / 2 }, u32({ 0.93, 0.90, 1.00, 0.95 }), L);
            x = x + imgui.CalcTextSize(L) + 14;
        end
    end
end

-- "Show its habitat" in the mob list: open the big map on its Habitats list with that mob picked
panel.show_habitat = function (name)
    bigmap.show_zone(nil);
    habitat.selected = name;
    config.set('bigmap_habitat', true);
    config.set('bigmap_side', true);
    config.set('bigmap_tab', 'habitat');
    bigmap.open, bigmap.auto = true, false;
end

-- The pin editor (a popup): name, colour, icon, guide, remove
bigmap.pbuf = { '' };
function bigmap.edit_pin(zone, id)
    local p = pins.get(zone, id);
    if (p == nil) then return; end
    bigmap._edit = { zone = zone, id = id };
    bigmap.pbuf[1] = p.name;
    bigmap.cbuf = { p.c[1], p.c[2], p.c[3] };
    imgui.OpenPopup('##ns_pin_edit');
end

----------------------------------------------------------------------------------------------------
-- Pin sets: tabs along the map's top left - one a set ("1", "2"...), then "+". Click one to show its
-- pins; "+" adds a set; right-click one for its name, colour, or to delete it.
----------------------------------------------------------------------------------------------------
bigmap.sbuf = { '' };
local TAB_H = 20;
local function tab_list()
    local out = {};
    for i, st in ipairs(pins.sets()) do out[#out + 1] = { i = i, label = st.name, c = st.c }; end
    out[#out + 1] = { i = 0, label = '+' };
    return out;
end

function bigmap.set_tabs_input(x0, y0, w)
    local x = x0 + 6;
    local y = y0 + 6;
    bigmap._tabs = {};
    for _, t in ipairs(tab_list()) do
        local tw_ = math.max(22, imgui.CalcTextSize(t.label) + ((t.i > 0) and 22 or 12));
        if (x + tw_ > x0 + w * 0.6) then break; end
        imgui.SetCursorScreenPos({ x, y });
        local clicked = imgui.InvisibleButton('##ns_pinset_tab' .. t.i, { tw_, TAB_H });
        local hv = imgui.IsItemHovered();
        if (clicked) then bigmap.set_tab_click(t); end
        if (hv and imgui.IsMouseClicked(1) and t.i > 0) then bigmap._popup_at = nil; bigmap.set_tab_menu(t); end
        if (hv) then tip((t.i == 0) and 'A new pin set: pins you drop go in it' or (('Pin set "%s": click to show its pins, right-click to name / colour it'):fmt(t.label))); end
        bigmap._tabs[#bigmap._tabs + 1] = { t = t, x = x, y = y, w = tw_, hv = hv };
        x = x + tw_ + 3;
    end
end

function bigmap.set_tab_click(t)
    if (t.i == 0) then pins.add_set(); else pins.set_active(t.i); end
end

function bigmap.set_tab_menu(t, ax, ay)
    if (t.i == 0) then return; end
    bigmap._set_edit = t.i;
    bigmap.sbuf[1] = t.label;
    if (ax ~= nil) then bigmap._popup_at = { ax, ay }; end
    bigmap._open_set_menu = true;       -- (opened where the menu is drawn: popups only open in their own scope)
end

function bigmap.set_tab_at(x, y)
    for _, tb in ipairs(bigmap._tabs or {}) do
        if (x >= tb.x and x <= tb.x + tb.w and y >= tb.y and y <= tb.y + TAB_H) then return tb.t; end
    end
    return nil;
end

function bigmap.set_tabs_draw(dl)
    local act = pins.active();
    for _, tb in ipairs(bigmap._tabs or {}) do
        local t, x, y, w_ = tb.t, tb.x, tb.y, tb.w;
        local on = t.i == act;
        local c = t.c or { 0.93, 0.90, 1.0 };
        dl:AddRectFilled({ x, y }, { x + w_, y + TAB_H }, u32({ 0.05, 0.04, 0.09, on and 0.92 or 0.72 }), 6);
        if (on) then
            dl:AddRect({ x, y }, { x + w_, y + TAB_H }, u32({ c[1], c[2], c[3], 0.95 }), 6, 0, 1.6);
        elseif (tb.hv) then
            dl:AddRect({ x, y }, { x + w_, y + TAB_H }, u32({ 1, 1, 1, 0.35 }), 6, 0, 1);
        end
        local lh = imgui.GetTextLineHeight();
        if (t.i > 0) then
            dl:AddCircleFilled({ x + 9, y + TAB_H / 2 }, 4, u32({ c[1], c[2], c[3], on and 1 or 0.7 }), 12);
            dl:AddText({ x + 17, y + (TAB_H - lh) / 2 }, u32({ 1, 1, 1, on and 1 or 0.7 }), t.label);
        else
            local tw_ = imgui.CalcTextSize('+');
            dl:AddText({ x + (w_ - tw_) / 2, y + (TAB_H - lh) / 2 }, u32({ 1, 1, 1, tb.hv and 1 or 0.7 }), '+');
        end
    end
end

-- A menu opened with the controller's X opens beside the crosshair (not wherever the mouse is)
function bigmap.popup_pos()
    local at = bigmap._popup_at;
    if (at ~= nil) then pcall(imgui.SetNextWindowPos, { at[1] + 14, at[2] + 10 }, ImGuiCond_Appearing or 8); end
end

function bigmap.draw_pin_editor()
    bigmap.popup_pos();
    if (not imgui.BeginPopup('##ns_pin_edit')) then return; end
    local ed = bigmap._edit;
    local p = ed and pins.get(ed.zone, ed.id);
    if (p == nil) then imgui.CloseCurrentPopup(); imgui.EndPopup(); return; end
    popup_begin();
    local dl = imgui.GetWindowDrawList();
    imgui.TextColored(C.muted, 'Name');
    imgui.PushItemWidth(240);
    if (imgui.IsWindowAppearing ~= nil and imgui.IsWindowAppearing()) then imgui.SetKeyboardFocusHere(0); end
    if (imgui.InputText('##ns_pin_name', bigmap.pbuf, 40)) then
        local n = tostring(bigmap.pbuf[1] or ''):gsub('^%s+', ''):gsub('%s+$', '');
        if (n ~= '') then p.name = n; pins.touch(); end
    end
    imgui.PopItemWidth();

    imgui.Spacing();
    imgui.TextColored(C.muted, 'Colour');
    for i, c in ipairs(pins.COLORS) do
        if (i > 1) then imgui.SameLine(); end
        local x, y = imgui.GetCursorScreenPos();
        local pick = imgui.InvisibleButton('##ns_pin_c' .. i, { 22, 22 });
        if (theme.pb_item(x, y, x + 22, y + 22)) then pick = true; end
        if (pick) then
            p.c = { c[1], c[2], c[3] };
            bigmap.cbuf = { c[1], c[2], c[3] };
            pins.touch();
        end
        local same = math.abs(p.c[1] - c[1]) < 0.01 and math.abs(p.c[2] - c[2]) < 0.01 and math.abs(p.c[3] - c[3]) < 0.01;
        dl:AddCircleFilled({ x + 11, y + 11 }, 8.5, marks.U(c, 1), 20);
        if (same or imgui.IsItemHovered()) then dl:AddCircle({ x + 11, y + 11 }, 10.5, marks.U({ 1, 1, 1 }, same and 1 or 0.5), 20, 2); end
    end
    imgui.PushItemWidth(240);
    local okc, ch = pcall(imgui.ColorEdit3, 'Any colour##ns_pin_ce', bigmap.cbuf);
    imgui.PopItemWidth();
    if (okc and ch) then p.c = { bigmap.cbuf[1], bigmap.cbuf[2], bigmap.cbuf[3] }; pins.touch(); end

    imgui.Spacing();
    imgui.TextColored(C.muted, 'Icon');
    for i, k in ipairs(pins.ICONS) do
        if (i > 1) then imgui.SameLine(); end
        local x, y = imgui.GetCursorScreenPos();
        local pick = imgui.InvisibleButton('##ns_pin_i' .. i, { 26, 26 });
        if (theme.pb_item(x, y, x + 26, y + 26)) then pick = true; end
        if (pick) then p.icon = k; pins.touch(); end
        local hv = imgui.IsItemHovered();
        if (p.icon == k or hv) then
            dl:AddRectFilled({ x, y }, { x + 26, y + 26 }, marks.U({ 1, 1, 1 }, p.icon == k and 0.16 or 0.07), 6);
        end
        marks.icon(dl, k, x + 13, y + 13, 8, p.c, 1);
        if (hv) then tip(pins.ICON_NAMES[k] or k); end
    end

    imgui.Spacing();
    imgui.Separator();
    local here = ed.zone == helm.zone;
    local g = pins.guided(ed.zone);
    local guiding = g ~= nil and g.id == p.id;
    if (pmenu(guiding and 'Stop guiding me here' or 'Guide me here (a line on the ground)', here)) then
        pins.set_guide(guiding and nil or ed.zone, (not guiding) and p.id or nil);
    end
    if (pmenu('Remove this pin')) then
        pins.remove(ed.zone, p.id);
        imgui.CloseCurrentPopup();
    end
    popup_end();
    imgui.EndPopup();
end

-- The pins in a zone, beside the map: click one to look at it, right-click (or the pencil) to change it
function bigmap.draw_pins(zone, W, away, px, py)
    local list = pins.zone(zone);
    local set_ = pins.sets()[pins.active()];
    theme.section(('Pins in %s%s'):fmt(game.zone_name(zone), (#pins.sets() > 1 and set_) and ('  (set ' .. set_.name .. ')') or ''), W);
    if (not away) then
        local c, h = theme.pill('##ns_pin_here', 'Drop a pin where I stand', false);
        if (h) then tip('Or right-click anywhere on the map. /nscan pin [name] does the same.'); end
        if (c) then
            local pe = GetPlayerEntity();
            if (pe ~= nil) then
                local L = pe.Movement.LocalPosition;
                local pn = pins.add(zone, L.X, L.Y, L.Z, nil, pins.map_at(zone, L.X, L.Y, L.Z));
                bigmap.edit_pin(zone, pn.id);
            end
        end
        imgui.Spacing();
        -- your party and alliance here: guide to one (the line follows them)
        local mem = game.party();
        if (#mem > 0) then
            for _, m in ipairs(mem) do
                local on = follow.name == m.name;
                local col = m.ally and { 0.80, 0.70, 1.0, 1 } or { 0.45, 0.75, 1.0, 1 };
                local d = (px ~= nil) and math.sqrt((m.x - px) ^ 2 + (m.y - py) ^ 2) or 0;
                imgui.AlignTextToFramePadding();
                imgui.TextColored(col, theme.fit(m.name, W - 150));
                imgui.SameLine();
                imgui.TextColored(C.muted, ('%dy%s'):fmt(math.floor(d), m.stale and ' (last seen)' or ''));
                imgui.SameLine(W - theme.pill_w(on and 'Stop' or 'Guide') - 4);
                local c, h = theme.pill('##ns_follow_' .. m.name, on and 'Stop' or 'Guide', on);
                if (h) then tip(on and 'Stop guiding to them' or ('A line on the ground to %s, following them'):fmt(m.name)); end
                if (c) then if (on) then follow.set(nil); else follow.set(m.name); end end
            end
            imgui.Spacing();
        end
    end
    if (#list == 0) then
        imgui.TextColored(C.muted, 'No pins here yet. Right-click the map to drop one.');
        return;
    end
    local g = pins.guided(zone);
    local lh = imgui.GetTextLineHeight();
    for _, p in ipairs(list) do
        local x, y = imgui.GetCursorScreenPos();
        local dl = imgui.GetWindowDrawList();
        local rowh = lh + 8;
        imgui.InvisibleButton('##ns_pin_row' .. p.id, { W - 34, rowh });
        local hv = imgui.IsItemHovered();
        if (hv) then dl:AddRectFilled({ x, y }, { x + W - 34, y + rowh }, marks.U({ 1, 1, 1 }, 0.05), 6); end
        if (imgui.IsItemClicked(0)) then
            -- go to its map, then to it
            local pf = pins.floor_of(p, zone);
            if (pf ~= nil and #md.entries(zone) > 1 and md.entry(zone, pf) ~= nil) then bigmap.floor = pf; bigmap.view = nil; end
            bigmap._goto = { p.x, p.y };
            bigmap.follow = false;
        end
        if (imgui.IsItemClicked(1)) then bigmap.edit_pin(zone, p.id); end
        marks.icon(dl, pins.icon_of(p), x + 11, y + rowh / 2, 7, p.c, 1);
        local gd = g ~= nil and g.id == p.id;
        local dist = away and '' or ('   %dy'):fmt(math.floor(math.sqrt((p.x - px) ^ 2 + (p.y - py) ^ 2)));
        local pfl = (#md.entries(zone) > 1) and pins.floor_of(p, zone) or nil;
        dl:AddText({ x + 26, y + 4 }, marks.U(gd and p.c or C.text, 1), theme.fit(p.name .. (pfl and ('  (map ' .. pfl .. ')') or ''), W - 34 - 26 - 60));
        dl:AddText({ x + W - 34 - 58, y + 4 }, marks.U(C.muted, 1), dist);
        if (hv) then tip(('%s  (%.0f, %.0f)\nClick: show it on the map.  Right-click: change it.'):fmt(p.name, p.x, p.y)); end
        -- the guide toggle
        if (not away) then
            local gc, gh = theme.icon_button('##ns_pin_g' .. p.id, x + W - 26, y + (rowh - 20) / 2, 'up', 20);
            if (gd) then dl:AddCircle({ x + W - 16, y + rowh / 2 }, 11, marks.U(p.c, 0.9), 20, 2); end
            if (gh) then tip(gd and 'Stop guiding me there' or 'Guide me there: a line on the ground'); end
            if (gc) then pins.set_guide(gd and nil or zone, (not gd) and p.id or nil); end
        end
        imgui.SetCursorScreenPos({ x, y + rowh + 2 });
    end
    imgui.Spacing();
    local cl = bigmap._pin_clear and os.clock() - bigmap._pin_clear < 3;
    local c, h = theme.pill('##ns_pin_clear', cl and 'Click again to remove them all' or 'Remove every pin here', cl);
    if (c) then
        if (cl) then pins.clear(zone); bigmap._pin_clear = nil; else bigmap._pin_clear = os.clock(); end
    end
    bigmap.draw_pin_editor();
end

-- The Incursion tab: what's going on, every phase, and guiding
local function bar(dl, x, y, w, h, f, c)
    dl:AddRectFilled({ x, y }, { x + w, y + h }, u32({ 1, 1, 1, 0.08 }), h / 2);
    if (f > 0) then dl:AddRectFilled({ x, y }, { x + w * math.min(1, f), y + h }, u32({ c[1], c[2], c[3], 0.9 }), h / 2); end
end

-- The Regime tab: the training regime from a Field Manual or Grounds Tome
local REG_C = { 0.45, 0.85, 1.0, 1.0 };
local REG_STATUS = { active = 'Active', done = 'Complete', canceled = 'Canceled', none = 'None' };
function bigmap.draw_regime(W)
    local R = regime.load();
    local dl = imgui.GetWindowDrawList();
    theme.section('Training regime', W);
    if (R.status == 'none' and R.rewards == nil) then
        imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
        imgui.TextColored(C.muted, 'None yet. Pick a page at a Field Manual or a Grounds Tome: its targets are ticked here (track & scan) in the training area while it lasts.');
        imgui.TextColored(C.muted, 'Already on one? Choose "Review training regime" at the book and NeoScan picks it up.');
        imgui.PopTextWrapPos();
    else
        local st = REG_STATUS[R.status] or R.status;
        local sc = (R.status == 'active') and REG_C or C.muted;
        imgui.TextColored(sc, st);
        imgui.SameLine();
        imgui.TextColored(C.muted, ('%s%s'):fmt(R.kind and (R.kind .. '  -  ') or '', R.clears and R.clears > 0 and ('cleared %d time%s'):fmt(R.clears, R.clears == 1 and '' or 's') or 'not cleared yet'));
        if (R.area_name ~= nil) then
            local here = (R.area == zd.zone);
            imgui.Text('Training area: ' .. R.area_name);
            imgui.SameLine();
            imgui.TextColored(here and C.good or C.muted, here and '(you\'re here)' or '(not here)');
        end
        if (#R.targets > 0) then
            local a, b = regime.progress();
            local x, y = imgui.GetCursorScreenPos();
            bar(dl, x, y + 4, W - 8, 8, (b > 0) and a / b or 0, REG_C);
            imgui.Dummy({ W - 8, 16 });
            local names = nil;
            for i, t in ipairs(R.targets) do
                local done = (t.count or 0) >= (t.total or 0);
                imgui.TextColored(done and C.good or C.text, ('%d / %d'):fmt(t.count or 0, t.total or 0));
                imgui.SameLine(64);
                imgui.Text(theme.fit(t.raw, W - 72));
                if (R.area == zd.zone) then
                    local ok, list = pcall(regime.names_for, t);
                    if (ok and list ~= nil and (t.family ~= nil or (list[1] ~= nil and list[1]:lower() ~= t.raw:lower()))) then
                        imgui.SetCursorPosX(imgui.GetCursorPosX() + 64);
                        imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 72);
                        imgui.TextColored(C.muted, (#list > 0) and table.concat(list, ', ') or 'no names in this zone fit yet: each one that counts is learned');
                        imgui.PopTextWrapPos();
                    end
                end
            end
        end
        imgui.Spacing();
        if (R.status == 'active') then
            local c1, h1 = theme.pill('##ns_reg_tick', 'Tick them again', false);
            if (h1) then tip('Tick every target again, even the ones you unticked yourself'); end
            if (c1) then regime.retick(); end
            imgui.SameLine();
        end
        local c2, h2 = theme.pill('##ns_reg_forget', 'Forget it', false);
        if (h2) then tip('Forget this regime here and untick its targets\n(it stays registered with the book; cancel it there)'); end
        if (c2) then regime.forget(); end
    end

    -- the last rewards
    local function amount(what, n)
        imgui.TextColored(REG_C, theme.commas and theme.commas(n) or tostring(n));
        imgui.SameLine(80);
        imgui.Text(regime.REWARD_NAMES[what] or what);
    end
    imgui.Spacing();
    theme.section('Last gained', W);
    if (R.rewards == nil) then
        imgui.TextColored(C.muted, 'Nothing yet: finish the regime once.');
    else
        imgui.TextColored(C.muted, ('%s ago'):fmt(game.ago(os.time() - (R.rewards.at or os.time()))));
        local list = R.rewards.list or {};
        if (#list == 0) then
            imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
            imgui.TextColored(C.muted, 'No rewards read from the chat. The lines around it are kept in regime_chat.txt.');
            imgui.PopTextWrapPos();
        end
        for _, r in ipairs(list) do
            if (r.n ~= nil) then
                amount(r.what, r.n);
                if (r.total ~= nil) then imgui.SameLine(); imgui.TextColored(C.muted, ('(total %s)'):fmt(theme.commas and theme.commas(r.total) or r.total)); end
            else
                imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
                imgui.Text(r.text or '');
                imgui.PopTextWrapPos();
            end
        end
    end

    -- this session's totals
    imgui.Spacing();
    theme.section('This session', W);
    local S = regime.session;
    imgui.TextColored(C.muted, ('%d clear%s in %s'):fmt(S.clears, S.clears == 1 and '' or 's', game.ago(os.time() - S.since)));
    imgui.SameLine();
    local cr, hr = theme.pill('##ns_reg_sreset', 'Reset', false);
    if (hr) then tip('Start the session\'s totals over'); end
    if (cr) then regime.reset_session(); end
    local any = false;
    for _, k in ipairs(regime.REWARD_ORDER) do
        if ((S.sum[k] or 0) > 0) then amount(k, S.sum[k]); any = true; end
    end
    if (not any) then imgui.TextColored(C.muted, 'Nothing gained yet.'); end

    -- prowess in this zone
    local P = regime.prowess;
    local plist = (P.zone == zd.zone) and P.list or {};
    local act = (P.zone == zd.zone) and P.active or nil;
    if (#plist > 0 or (act ~= nil and next(act) ~= nil)) then
        imgui.Spacing();
        theme.section('Prowess in ' .. game.zone_name(zd.zone), W);
        imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
        for _, p in ipairs(plist) do
            imgui.Text(p.text .. ((p.n or 1) > 1 and ('  (x%d)'):fmt(p.n) or ''));
        end
        if (act ~= nil and next(act) ~= nil) then
            local names = {};
            for _, n in pairs(act) do names[#names + 1] = n; end
            imgui.TextColored(C.good, ('Active now: %d effect%s (%s)'):fmt(#names, #names == 1 and '' or 's', table.concat(names, ', ')));
        end
        imgui.PopTextWrapPos();
    end
    imgui.Spacing();
    theme.row_switch('##ns_reg_tr', 'Tick the regime\'s targets', 'reg_track',
        'In the training area, tick the targets (track & scan) while the regime lasts,\nand untick them when it\'s complete or canceled.');
end

function bigmap.draw_incursion(zone, W, px, py, pz)
    local d = incursion.here(zone);
    if (d == nil) then return; end
    local ORANGE = { 1.0, 0.55, 0.20 };
    theme.section(('%s incursion'):fmt(d.name), W);
    imgui.TextColored(C.muted, ('%s  -  %s players  -  level cap %s'):fmt(d.tier, d.players, d.cap));
    if (d.note) then imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8); imgui.TextColored(C.muted, d.note); imgui.PopTextWrapPos(); end
    imgui.Spacing();

    -- what's going on
    local dl = imgui.GetWindowDrawList();
    local on = incursion.on and incursion.zone == zone;
    if (on) then
        local ph = d.phases[incursion.phase] or {};
        local want = incursion.need_now();
        imgui.TextColored(ORANGE, ('Phase %d of %d%s'):fmt(incursion.phase, #d.phases, ph.cap and ('  (cap %d)'):fmt(ph.cap) or ''));
        if (incursion.boss_up) then
            imgui.Text(('Kills done - boss: %s'):fmt(ph.boss or '?'));
        else
            imgui.Text(('Kills: %d / %s%s'):fmt(incursion.killed, want and tostring(want) or '?', incursion.counted and '' or '  (counted from the chat)'));
        end
        local x, y = imgui.GetCursorScreenPos();
        bar(dl, x, y + 2, W - 8, 8, incursion.boss_up and 1 or ((want and want > 0) and incursion.killed / want or 0), ORANGE);
        imgui.Dummy({ W - 8, 14 });
        local c1 = theme.pill('##ns_inc_m', '-1 kill', false); imgui.SameLine();
        if (c1) then incursion.add_kills(-1); end
        local c2 = theme.pill('##ns_inc_p', '+1 kill', false); imgui.SameLine();
        if (c2) then incursion.add_kills(1); end
        local c3, h3 = theme.pill('##ns_inc_n', 'Phase done', false); imgui.SameLine();
        if (h3) then tip('The boss is down: on to the next phase'); end
        if (c3) then incursion.phase_done(); end
        local c4 = theme.pill('##ns_inc_s', 'Stop', false);
        if (c4) then incursion.stop(); end
        -- the bonus objective, while it lasts
        local YEL = { 1.0, 0.85, 0.25, 1.0 };
        local left = incursion.bonus_left();
        if (left ~= nil) then
            local b = incursion.bonus;
            imgui.Spacing();
            imgui.TextColored(YEL, 'Bonus objective');
            imgui.SameLine();
            imgui.TextColored(C.muted, ('%d:%02d left'):fmt(math.floor(left / 60), left % 60));
            if (b.text ~= nil) then imgui.Text(b.text);
            elseif (b.need ~= nil) then
                imgui.Text(('Defeat %d %s'):fmt(b.need, b.who or '?'));
                imgui.SameLine();
                imgui.TextColored((b.got or 0) >= b.need and C.good or YEL, ('%d/%d'):fmt(b.got or 0, b.need));
            else
                imgui.Text(('Defeat %s%s'):fmt(b.who or '?', b.grid and ('  at %s%s'):fmt(b.grid, b.map and (', map ' .. b.map) or '') or ''));
            end
            if (b.grid ~= nil) then
                imgui.SameLine();
                local cg, hg = theme.pill('##ns_inc_bonus_g', 'Guide', false);
                if (hg) then tip('A line on the ground to its square'); end
                if (cg) then incursion.guide_bonus(zone); end
            end
        elseif (incursion.bonus_last ~= nil and os.time() - incursion.bonus_last.t < 600) then
            imgui.Spacing();
            imgui.TextColored(incursion.bonus_last.ok and C.good or C.muted, ('Bonus objective: %s %s'):fmt(incursion.bonus_last.who, incursion.bonus_last.ok and 'defeated' or 'missed'));
        end
    else
        imgui.TextColored(C.muted, 'Not going. It starts by itself when the chat says the incursion has begun.');
        local c, h = theme.pill('##ns_inc_go', 'Start tracking now', false);
        if (h) then tip('Phase 1, nothing killed yet'); end
        if (c) then incursion.begin(zone); end
    end
    if (incursion.last_line) then
        imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
        imgui.TextColored(C.muted, 'Last: ' .. incursion.last_line);
        imgui.PopTextWrapPos();
    end
    imgui.Spacing();
    theme.row_switch('##ns_inc_tr', 'Track this phase\'s monsters and boss', 'inc_track',
        'Show the current phase\'s targets on the maps, compass and over them, like\ntracked mobs (the boss only, once the kills are done). Nothing is ticked.');
    theme.row_switch('##ns_inc_ag', 'Guide to the next rallying point', 'inc_autoguide',
        'When a phase is done, guide you (the line on the ground) to where the\nnext one starts: its rallying point, a Rallying Point in sight, or its boss.');
    theme.row_switch('##ns_inc_gbo', 'Bonus target first', 'inc_guide_bonus', 'When a phase gives a bonus objective, its target is the one to go for\n(guided to the place the server names; Nearest picks it over the rest)\nuntil it\'s done or its time runs out.');
    theme.row_switch('##ns_inc_gb', 'Guide to the boss when the kills are done', 'inc_guide_boss', 'When a phase\'s kills are done, guide you to its boss.');
    theme.row_switch('##ns_inc_sk', 'Say the count after each kill', 'inc_say_kills', 'A chat line like "Phase 2: 12/20" (when the server gives no count of its own).');

    -- the phases
    imgui.Spacing();
    theme.section('Phases', W);
    local pts = {};
    for _, ip in ipairs(incursion.points(zone)) do pts[ip.key] = ip; end
    local function place_row(key, text)
        local ip = pts[key];
        if (ip == nil) then return; end
        local known = ip.x ~= nil;
        -- the name on its line (wrapped to the panel), its buttons on the next
        imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
        imgui.TextColored(known and C.text or C.muted, '   ' .. text .. (ip.grid and ('  ' .. ip.grid) or '') .. (ip.own and '  (your spot)' or ''));
        imgui.PopTextWrapPos();
        imgui.SetCursorPosX(imgui.GetCursorPosX() + 18);
        -- which map it's on: press for the next one (the same grid square there); drag it on the map after
        local maps = md.entries(zone);
        if (#maps > 1) then
            local fl = ip.floor or (maps[ip.map or 1] or maps[1]).floor;
            local cm, hm = theme.pill('##ns_inc_map_' .. key, ('Map %s'):fmt(tostring(md.map_no(zone, fl))), false);
            if (hm) then tip('The map it\'s on (the game\'s map number, as the big map\'s floor buttons show it).\nPress for the next map: it goes to the same grid square there.\nThen drag it on the map if it needs moving; right-click "Here" to undo.'); end
            if (cm) then
                local nxt = maps[1];
                for i, en in ipairs(maps) do if (en.floor == fl) then nxt = maps[i % #maps + 1]; break; end end
                if (incursion.move_to_map(zone, key, nxt.floor)) then
                    bigmap.floor = nxt.floor;
                    bigmap.view = nil;
                    bigmap.follow = false;
                end
            end
            imgui.SameLine();
        end
        if (known) then
            local c, h = theme.pill('##ns_inc_g_' .. key, 'Guide', false);
            if (h) then tip('A line on the ground to it'); end
            if (c) then incursion.guide_to(zone, key); end
            imgui.SameLine();
        end
        local c2, h2 = theme.pill('##ns_inc_set_' .. key, 'Here', ip.own == true);
        if (h2) then tip(ip.own and 'Your spot for this. Click to move it to where you stand;\nright-click to go back to the map grid\'s spot.' or 'Set this place to where you stand (for when the grid square is off)'); end
        if (c2) then
            local pe = GetPlayerEntity();
            if (pe ~= nil) then
                local L = pe.Movement.LocalPosition;
                incursion.set_spot(zone, key, L.X, L.Y, L.Z, pins.map_at(zone, L.X, L.Y, L.Z));
            end
        end
        if (imgui.IsItemClicked(1) and ip.own) then incursion.clear_spot(zone, key); end
    end
    place_row('start', 'Start (rallying point)');
    for i, ph in ipairs(d.phases) do
        imgui.Spacing();
        local cur = on and incursion.phase == i;
        imgui.TextColored(cur and ORANGE or C.text, ('Phase %d%s'):fmt(i, ph.cap and ('  -  cap %d'):fmt(ph.cap) or ''));
        -- (the phase you're on: what the server named, when it has)
        local mobs, kill = ph.mobs, ph.kill;
        if (cur and incursion.obj_list ~= nil) then mobs, kill = incursion.obj_list.mobs, incursion.obj_list.need or kill; end
        if (kill or (mobs and #mobs > 0)) then
            imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
            imgui.TextColored(C.muted, ('   Kill %s %s'):fmt(kill and tostring(kill) or '?', (mobs and #mobs > 0) and table.concat(mobs, ' / ') or 'enemies'));
            imgui.PopTextWrapPos();
        end
        if (ph.rally) then place_row('p' .. i .. 'rally', 'Rallying point'); end
        if (ph.boss) then
            if (ph.at or pts['p' .. i .. 'boss'].own) then place_row('p' .. i .. 'boss', 'Boss: ' .. ph.boss);
            else
                imgui.TextColored(C.muted, '   Boss: ' .. ph.boss .. '  (place unknown)');
                imgui.SameLine();
                local c2, h2 = theme.pill('##ns_inc_set_p' .. i .. 'boss', 'Here', false);
                if (h2) then tip('Set the boss\'s place to where you stand'); end
                if (c2) then
                    local pe = GetPlayerEntity();
                    if (pe ~= nil) then local L = pe.Movement.LocalPosition; incursion.set_spot(zone, 'p' .. i .. 'boss', L.X, L.Y, L.Z, pins.map_at(zone, L.X, L.Y, L.Z)); end
                end
            end
        else
            imgui.TextColored(C.muted, '   (not known yet)');
        end
        if (ph.opt) then
            imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
            imgui.TextColored(C.muted, '   Optional (10 min): ' .. ph.opt);
            imgui.PopTextWrapPos();
        end
    end
    imgui.Spacing();
    imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
    imgui.TextColored(C.muted, 'From bg-wiki\'s CatsEyeXI Crystal Warrior Incursions page. Places are the page\'s grid squares; "Here" sets one to where you stand.');
    imgui.PopTextWrapPos();
end

-- The picked habitat: habitat.selected on your own zone's map, bigmap.hab on another zone's
function bigmap.hab_sel(away)
    local sel = away and bigmap.hab or habitat.selected;
    -- (one picked in another zone, or since forgotten, picks nothing here: every area shows)
    if (sel ~= nil and habitat.get(bigmap._hab_zone or 0, sel) == nil) then return nil; end
    return sel;
end

-- The habitats saved for a zone, beside the map: click one to pick it (again to un-pick)
function bigmap.draw_habitats(zone, W, away)
    bigmap._hab_zone = zone;
    local names = habitat.names(zone);
    theme.section('Habitats in ' .. game.zone_name(zone), W);
    if (#names == 0) then
        imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
        imgui.TextColored(C.muted, 'None saved for this zone yet.');
        imgui.TextColored(C.muted, 'Habitats are learned while you are in a zone.');
        imgui.PopTextWrapPos();
        return;
    end
    imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
    if (not config.get('bigmap_habitat')) then
        imgui.TextColored(C.muted, 'The Habitat button is off: click a name to switch it on.');
    else
        imgui.TextColored(C.muted, 'All are shown faintly. Click one to show only it; click it again for all.');
    end
    imgui.PopTextWrapPos();
    imgui.Spacing();
    local sel = bigmap.hab_sel(away);
    imgui.BeginChild('##ns_bm_hablist', { W, 0 }, false);
    for _, n in ipairs(names) do
        local rec = habitat.get(zone, n);
        local col = marks.hue(n);
        local x, y = imgui.GetCursorScreenPos();
        local dl = imgui.GetWindowDrawList();
        local lh = imgui.GetTextLineHeight();
        -- the picked one: an arrow, and set in a little
        local ind = 0;
        if (sel == n) then
            ind = 14;
            dl:AddText({ x + 1, y }, u32(theme.NEON2), '>');
        end
        dl:AddCircleFilled({ x + ind + 6, y + lh / 2 + 1 }, 4.5, marks.U(col, 0.95), 12);
        imgui.SetCursorScreenPos({ x + ind + 16, y });
        local clicked = imgui.Selectable(n .. '##nsbh_' .. n, sel == n);
        -- (the controller: down from the tabs goes through the names, A picks, X is the right click)
        if (theme.pb_item(x, y - 1, x + W - 10, y + lh + 2)) then clicked = true; end
        if (theme.pb_x()) then
            bigmap._forget = n;
            bigmap._ret_i = theme.pb.i;
            bigmap._hab_menu_at = { x + 40, y + lh };
            imgui.OpenPopup('##ns_bm_habctx');
        end
        if (clicked) then
            local pick = (sel ~= n) and n or nil;
            if (away) then bigmap.hab = pick; else habitat.selected = pick; end
            if (pick ~= nil and not config.get('bigmap_habitat')) then config.set('bigmap_habitat', true); end
        end
        if (imgui.IsItemHovered() and rec and rec.last) then
            tip(('%s\nlast seen %s ago\nRight click to forget it'):fmt(n, game.ago(os.time() - rec.last)));
        end
        if (imgui.IsItemClicked(1)) then
            bigmap._forget, bigmap._hab_menu_at = n, nil;
            if (bigmap.focus == 'side') then bigmap._ret_i = theme.pb.i; end
            imgui.OpenPopup('##ns_bm_habctx');
        end
    end
    if (bigmap._hab_menu_at ~= nil) then
        pcall(imgui.SetNextWindowPos, { bigmap._hab_menu_at[1], bigmap._hab_menu_at[2] }, ImGuiCond_Appearing or 8);
    end
    if (imgui.BeginPopup('##ns_bm_habctx')) then
        local saved = popup_begin_in();
        local n = bigmap._forget or '?';
        imgui.TextColored(C.muted, n);
        imgui.Separator();
        if (pmenu('Forget where it has been seen here')) then
            habitat.forget(zone, n);
            if (habitat.selected == n) then habitat.selected = nil; end
            if (bigmap.hab == n) then bigmap.hab = nil; end
        end
        if (pmenu('Forget every habitat in this zone')) then
            habitat.forget(zone, nil);
            habitat.selected, bigmap.hab = nil, nil;
        end
        popup_end_in(saved);
        imgui.EndPopup();
    end
    imgui.EndChild();
end

return bigmap;
