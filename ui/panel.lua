-- panel.lua : the NeoScan window - wide scan button, the zone's HELM points and mobs (scan / track ticks,
-- placeholders, custom mobs), the last scan's results, the minimap's settings and the rest.
-- YunaUI style, like the other Neo addons.
local imgui  = require('imgui');
local config = require('configs.config');
local theme  = require('ui.theme');
local colors = require('core.colors');
local zd     = require('core.zonedata');
local scan   = require('core.scan');
local game   = require('core.game');
local helm   = require('core.helm');
local minimap = require('ui.minimap');
local habitat = require('core.habitat');
local md      = require('core.mapdata');
local canvas  = require('ui.mapcanvas');
local marks   = require('ui.marks');
local pad     = require('core.pad');
local keys    = require('core.keys');
local members = require('core.members');
local follow  = require('core.follow');
local C, u32, tip, tw = theme.C, theme.u32, theme.tip, theme.tw;

local panel = {
    dismissed = false,     -- closed while the map was up: stays closed until the map closes
    expanded  = {},        -- name -> true (its spawns are shown)
    search    = { '' },
    add_buf   = { '' },
    other_nm  = { '' },
    fbuf      = nil,       -- the filter text box
    ctx       = nil,       -- what the right-click menu is for: { kind = 'name'|'idx', name =, idx = }
    hctx      = nil,       -- the HELM point the other right-click menu is for
    hview     = nil,       -- the Habitat tab's map view
    hall      = false,     -- the Habitat tab shows every mob's area
    on_bigmap = nil,       -- set by neoscan.lua: opens / closes the big map
    confirm   = { what = nil, until_t = 0 },
};

local COMMANDS = {
    { '/nscan',                 'show or hide the big map with the mob list (/neoscan too)' },
    { '/nscan config',          'show or hide these settings' },
    { '/nscan map',             'show or hide the minimap' },
    { '/nscan bigmap',          'open or close the big map' },
    { '/nscan pad cancel|reset|debug', 'stop setting a shortcut / shortcuts back to normal / print button events' },
    { '/nscan compass',         'show or hide the compass (compass debug: its readings)' },
    { '/nscan habitat forget <name>', 'forget a mob\'s habitat in this zone' },
    { '/nscan map lock|rotate', 'lock the minimap (click-through) / turn it with you' },
    { '/nscan helm list',       'HELM points known in this zone' },
    { '/nscan helm forget',     'delete the nearest recorded point (forget zone: all here)' },
    { '/nscan helm alias <type> <name>', 'count NPCs with another name as a HELM type (custom servers)' },
    { '/nscan scan',            'wide scan now' },
    { '/nscan filter <a,b,..>', 'filter words, like filterscan (/nscan filter alone clears them)' },
    { '/nscan track <name>',    'track a mob in this zone (part of its name)' },
    { '/nscan untrack <name>',  'stop tracking it' },
    { '/nscan add <name>',      'add a custom mob to this zone' },
    { '/nscan ph <NM name>',    'your target is a placeholder for that NM (/nscan ph alone clears it)' },
    { '/nscan nm',              'mark your target\'s name as an NM (again to unmark)' },
    { '/nscan debug',           'scan positions against what the client sees, and the open menu' },
    { '/nscan reset pos|all',   'put the panel back / reset every setting' },
};

local function say(s) print('[NeoScan] ' .. s); end

----------------------------------------------------------------------------------------------------
-- When it shows
----------------------------------------------------------------------------------------------------
-- The panel is the settings window now: open when asked (/nscan config, the big map's gear)
function panel.visible()
    if (not game.logged_in()) then return false; end
    return config.get('show_panel') == true, false;
end

----------------------------------------------------------------------------------------------------
-- Names
----------------------------------------------------------------------------------------------------
-- Text whose colour flows between two colours, one character at a time
local function flow(dl, x, y, s, c1, c2)
    local cx, t = x, os.clock();
    for i = 1, #s do
        local ch = s:sub(i, i);
        dl:AddText({ cx, y }, u32(colors.flow(i, c1, c2, t)), ch);
        cx = cx + tw(ch);
    end
    return cx - x;
end

-- A mob's name in its look: NMs flowing between the effect's two colours with a small NM tag,
-- placeholders in their colour with "(PH NM)" after them, custom mobs lavender, NPCs grey.
-- Returns the width used.
local function label(dl, x, y, name, info, maxw)
    local c1, c2 = colors.nm();
    local pc = colors.ph();
    local suffix = info.ph and ('  (PH ' .. info.ph .. ')') or nil;
    local chipw = info.nm and (theme.chip_w('NM') + 6) or 0;
    local nmax = maxw - chipw;
    if (suffix) then nmax = math.max(50, nmax - math.min(tw(suffix), maxw * 0.55)); end
    local shown = theme.fit(name, nmax);
    local w;
    if (info.nm) then
        w = flow(dl, x, y, shown, c1, c2);
    elseif (info.ph) then
        dl:AddText({ x, y }, u32({ pc[1], pc[2], pc[3], 0.82 + 0.18 * math.sin(os.clock() * 3) }), shown);
        w = tw(shown);
    else
        local col = info.custom and colors.CUSTOM or ((info.mob == false) and colors.NPC or C.text);
        if (info.dim) then col = { col[1], col[2], col[3], 0.55 }; end
        dl:AddText({ x, y }, u32(col), shown);
        w = tw(shown);
    end
    local cx = x + w;
    if (info.nm) then cx = cx + 6; cx = cx + theme.chip(dl, cx, y - 1, 'NM', c1, 0.18); end
    if (suffix and x + maxw - cx > 20) then
        local s = theme.fit(suffix, x + maxw - cx);
        dl:AddText({ cx, y }, u32({ pc[1], pc[2], pc[3], 0.80 }), s);
        cx = cx + tw(s);
    end
    return cx - x;
end

-- The NMs a name's single spawns are placeholders for, as one string
local function row_ph(row)
    if (row.ph) then return row.ph; end
    if (row.phs == 0) then return nil; end
    local z, set, list = zd.z(), {}, {};
    for _, i in ipairs(row.idxs) do
        local e = z.ph[i];
        if (e ~= nil and (e.n == nil or e.n == row.name) and not set[e.nm]) then set[e.nm] = true; list[#list + 1] = e.nm; end
    end
    return #list > 0 and table.concat(list, ' / ') or nil;
end

local function where(idx)
    local live = scan.live[idx];
    local r = scan.results[idx];
    local px, py = game.pos();
    if (live ~= nil and px ~= nil) then
        local d = math.sqrt((live.x - px) ^ 2 + (live.y - py) ^ 2);
        return ('in view  %dy %s'):fmt(math.floor(d), game.compass(live.x - px, live.y - py)), true;
    end
    if (r ~= nil and r.x ~= nil and px ~= nil) then
        local d = math.sqrt((r.x - px) ^ 2 + (r.y - py) ^ 2);
        return ('%dy %s  %s ago'):fmt(math.floor(d), game.compass(r.x - px, r.y - py), game.ago(os.time() - (r.t or 0))), false;
    end
    return nil, false;
end

----------------------------------------------------------------------------------------------------
-- The right-click menu
----------------------------------------------------------------------------------------------------
local function push_popup()
    local pv = 0;
    for _, v in ipairs({ { ImGuiStyleVar_WindowPadding, { 10, 8 } }, { ImGuiStyleVar_ItemSpacing, { 6, 6 } },
                         { ImGuiStyleVar_PopupRounding, 8 }, { ImGuiStyleVar_PopupBorderSize, 1 } }) do
        if (v[1] ~= nil) then imgui.PushStyleVar(v[1], v[2]); pv = pv + 1; end
    end
    imgui.PushStyleColor(ImGuiCol_PopupBg, { 0.055, 0.050, 0.075, 0.98 });
    imgui.PushStyleColor(ImGuiCol_Border, { 1, 1, 1, 0.10 });
    imgui.PushStyleColor(ImGuiCol_Header, { theme.NEON[1] * 0.42, theme.NEON[2] * 0.42, theme.NEON[3] * 0.42, 1 });
    imgui.PushStyleColor(ImGuiCol_HeaderHovered, { 1, 1, 1, 0.08 });
    imgui.PushStyleColor(ImGuiCol_HeaderActive, { 1, 1, 1, 0.16 });
    imgui.PushStyleColor(ImGuiCol_CheckMark, { theme.NEON2[1], theme.NEON2[2], theme.NEON2[3], 1 });
    return pv;
end
local function pop_popup(pv)
    imgui.PopStyleColor(6);
    if (pv > 0) then imgui.PopStyleVar(pv); end
end

-- "Placeholder for..." submenu. set(nm or nil) does the marking.
----------------------------------------------------------------------------------------------------
-- Controller in the mob list (the big map's sidebar): a cursor on a row and a column (WATCH, COLOR,
-- NAME), A ticks / unticks (next colour on COLOR, opens the spawns on NAME), X opens the row's menu; in the menu the
-- D-pad moves, A picks and B closes. Fed by the big map (bigmap.input).
----------------------------------------------------------------------------------------------------
panel.pad = { on = false, i = 1, col = 1, act = nil, scroll = false, n = 0, k = 0, menu = nil };

local COLW = 30;      -- the colour column's width (set from its head's width each frame)

function panel.pad_input(act)
    local P = panel.pad;
    local M = P.menu;
    if (M ~= nil) then
        local n = math.max(1, M.n or 1);
        if (act == 'up') then M.i = (M.i <= 1) and n or (M.i - 1);
        elseif (act == 'down') then M.i = (M.i >= n) and 1 or (M.i + 1);
        elseif (act == 'a') then M.act = 'a';
        elseif (act == 'b' or act == 'x') then M.act = 'close';
        else return false; end
        return true;
    end
    if (act == 'up') then P.i = math.max(1, P.i - 1); P.scroll = true;
    elseif (act == 'down') then P.i = math.min(math.max(1, P.n), P.i + 1); P.scroll = true;
    elseif (act == 'left') then P.col = math.max(1, P.col - 1);
    elseif (act == 'right') then P.col = math.min(3, P.col + 1);
    elseif (act == 'a' or act == 'x') then P.act = act;
    else return false; end
    return true;
end

-- A neon outline: where the controller's cursor is
local function pad_box(dl, x1, y1, x2, y2)
    dl:AddRect({ x1, y1 }, { x2, y2 }, u32({ theme.NEON2[1], theme.NEON2[2], theme.NEON2[3], 0.55 + 0.35 * math.abs(math.sin(os.clock() * 4)) }), 5, 0, 2);
end

-- Is this list row the controller's? (counts the rows as they are drawn; scrolls to it after a move)
local function pad_row()
    local P = panel.pad;
    P.k = P.k + 1;
    if (not P.on or P.k ~= P.i or P.menu ~= nil) then return false; end
    if (P.scroll) then pcall(imgui.SetScrollHereY, 0.5); P.scroll = false; end
    return true;
end

-- A menu item the mouse or the controller can pick
local function mi(label, short, sel)
    local r = imgui.MenuItem(label, short, sel);
    local M = panel.pad.menu;
    if (M ~= nil) then
        M.k = M.k + 1;
        if (M.k == M.i) then
            local ok, x1, y1 = pcall(imgui.GetItemRectMin);
            local ok2, x2, y2 = pcall(imgui.GetItemRectMax);
            if (ok and ok2 and type(x1) == 'number' and type(x2) == 'number') then
                pad_box(imgui.GetWindowDrawList(), x1 - 2, y1 - 1, x2 + 2, y2 + 1);
            end
            if (M.act == 'a') then
                M.act = nil;
                M.done = true;
                r = true;
            end
        end
    end
    return r;
end

local function ph_menu(cur, set)
    if (panel.pad.menu ~= nil) then
        -- with the controller: the NMs in the menu itself
        imgui.TextColored(C.muted, 'Placeholder for:');
        local list = zd.nm_list();
        if (#list == 0) then imgui.TextColored(C.muted, '  (no NMs known in this zone yet)'); end
        for _, nm in ipairs(list) do
            if (mi('   ' .. nm, nil, cur == nm)) then set(nm); end
        end
        return;
    end
    if (imgui.BeginMenu('Placeholder for...')) then
        local list = zd.nm_list();
        if (#list == 0) then
            imgui.TextColored(C.muted, 'No NMs known in this zone yet.');
        end
        for _, nm in ipairs(list) do
            if (imgui.MenuItem(nm, nil, cur == nm)) then set(nm); end
        end
        imgui.Separator();
        imgui.TextColored(C.muted, 'Another NM:');
        theme.input('##ns_other_nm', panel.other_nm, 48, 200, 'NM name');
        imgui.SameLine();
        if (theme.button('##ns_other_set', 'Set', { w = 54 })) then
            local nm = zd.clean(panel.other_nm[1] or '');
            if (nm ~= '') then set(nm); panel.other_nm[1] = ''; imgui.CloseCurrentPopup(); end
        end
        imgui.EndMenu();
    end
end

-- "Marker colour" in a mob's right-click menu: a few swatches, a picker, and back to the default
local SWATCHES = {
    { 1.00, 0.30, 0.30 }, { 1.00, 0.60, 0.15 }, { 1.00, 0.90, 0.20 }, { 0.45, 0.95, 0.35 }, { 0.20, 0.90, 0.85 },
    { 0.30, 0.60, 1.00 }, { 0.65, 0.45, 1.00 }, { 1.00, 0.40, 0.85 }, { 1.00, 1.00, 1.00 }, { 0.60, 0.60, 0.65 },
};
-- The next swatch after a mob's own colour (or the first): the controller steps through them
local function next_swatch(name)
    local own = zd.color(name);
    local nxt = 1;
    if (own ~= nil) then
        for i, c in ipairs(SWATCHES) do
            if (math.abs(own[1] - c[1]) < 0.01 and math.abs(own[2] - c[2]) < 0.01 and math.abs(own[3] - c[3]) < 0.01) then nxt = i % #SWATCHES + 1; end
        end
    end
    zd.set_color(name, SWATCHES[nxt]);
end

-- (acc: for something other than a mob - { get = function () -> own colour, set = function (c), def = default colour })
local function color_menu(name, acc)
    local getc = acc and acc.get or function () return zd.color(name); end
    local setc = acc and acc.set or function (c) setc(c); end
    local defc = acc and acc.def or colors.kind(zd.is_nm(name) and 'nm' or 'track');
    local own = getc();
    if (panel.pad.menu ~= nil) then
        -- with the controller: step through the swatches, or back to the default
        local nxt = 1;
        if (own ~= nil) then
            for i, c in ipairs(SWATCHES) do
                if (math.abs(own[1] - c[1]) < 0.01 and math.abs(own[2] - c[2]) < 0.01 and math.abs(own[3] - c[3]) < 0.01) then nxt = i % #SWATCHES + 1; end
            end
        end
        local x, y = imgui.GetCursorScreenPos();
        local lh = imgui.GetTextLineHeight();
        if (mi('     Marker colour: next')) then setc(SWATCHES[nxt]); panel.pad.menu.done = false; end
        local cur = own or defc;
        imgui.GetWindowDrawList():AddCircleFilled({ x + 9, y + lh / 2 + 1 }, 5.5, u32({ cur[1], cur[2], cur[3], 1 }), 16);
        if (own ~= nil and mi('     Use the default colour')) then setc(nil); end
        return;
    end
    if (not imgui.BeginMenu('Marker colour')) then return; end
    imgui.TextColored(C.muted, own and 'Its own colour on the maps, compass and markers.' or (acc and 'Using the default colour.' or 'Using the NM / placeholder / tracked colour.'));
    local dl = imgui.GetWindowDrawList();
    for i, c in ipairs(SWATCHES) do
        if (i > 1 and (i - 1) % 5 ~= 0) then imgui.SameLine(); end
        local x, y = imgui.GetCursorScreenPos();
        if (imgui.InvisibleButton('##ns_sw' .. i, { 22, 22 })) then setc(c); end
        local hov = imgui.IsItemHovered();
        local same = own and math.abs(own[1] - c[1]) < 0.01 and math.abs(own[2] - c[2]) < 0.01 and math.abs(own[3] - c[3]) < 0.01;
        dl:AddCircleFilled({ x + 11, y + 11 }, 9, u32({ c[1], c[2], c[3], 1 }), 20);
        if (same or hov) then dl:AddCircle({ x + 11, y + 11 }, 10.5, u32({ 1, 1, 1, same and 1 or 0.5 }), 20, 2); end
    end
    panel.cbuf = panel.cbuf or { 1, 1, 1 };
    if (imgui.IsWindowAppearing ~= nil and imgui.IsWindowAppearing()) then
        local cur = own or defc;
        panel.cbuf[1], panel.cbuf[2], panel.cbuf[3] = cur[1], cur[2], cur[3];
    end
    imgui.PushItemWidth(220);
    local okc, changed = pcall(imgui.ColorEdit3, 'Any colour##ns_ce', panel.cbuf);
    imgui.PopItemWidth();
    if (okc and changed) then setc(panel.cbuf); end
    if (own ~= nil) then
        imgui.Separator();
        if (imgui.MenuItem('Use the default colour')) then setc(nil); end
    end
    imgui.EndMenu();
end

local function draw_ctx()
    local pv = push_popup();
    local M = panel.pad.menu;
    if (panel.ctx_at ~= nil) then pcall(imgui.SetNextWindowPos, panel.ctx_at, ImGuiCond_Appearing or 8); end
    if (imgui.BeginPopup('##ns_ctx')) then
        if (M ~= nil) then
            M.k = 0;
            if (M.act == 'close') then imgui.CloseCurrentPopup(); panel.pad.menu = nil; M = nil; end
        end
        local c = panel.ctx;
        if (c ~= nil) then
            local dl = imgui.GetWindowDrawList();
            local x, y = imgui.GetCursorScreenPos();
            local nm = zd.is_nm(c.name);
            if (c.kind == 'helmpt') then
                local p = c.m;
                local ty = p and helm.BY_NAME[p.t];
                imgui.TextColored(ty and ty.color or C.text, theme.safe(p and ('%s  %.1f, %.1f'):fmt(p.t, p.x, p.y) or '?'));
                imgui.Separator();
                if (p ~= nil and mi('Forget this point')) then helm.forget(p); end
            elseif (c.kind == 'member') then
                local m = c.m or { name = c.name };
                local head = c.name .. ((m.ally and '  (alliance)') or '  (party)');
                imgui.TextColored(members.color(m), theme.safe(head));
                imgui.Separator();
                if (mi('Track ' .. c.name, nil, members.tracked(c.name))) then members.set_track(c.name, not members.tracked(c.name)); end
                local following = follow.name == c.name;
                if (mi(following and 'Stop guiding' or ('Guide to ' .. c.name))) then if (following) then follow.set(nil); else follow.set(c.name); end; end
                imgui.Separator();
                color_menu(c.name, { get = function () return members.own_color(c.name); end,
                    set = function (v) members.set_color(c.name, v); end, def = m.ally and colors.ALLY or colors.PARTY });
            elseif (c.kind == 'idx') then
                local head = ('%s  %03X'):fmt(c.name, c.idx);
                label(dl, x, y, head, { nm = nm, ph = zd.ph_of(c.idx, c.name), custom = zd.is_custom(c.name) }, 360);
                imgui.Dummy({ math.min(360, tw(head) + 120), imgui.GetTextLineHeight() });
                imgui.Separator();
                if (mi('Track this spawn', nil, zd.is_track_idx(c.idx))) then zd.toggle_track_idx(c.idx, c.name); end
                local own = zd.z().ph[c.idx];
                ph_menu(own and own.nm, function (v) zd.set_ph_idx(c.idx, c.name, v); end);
                if (own ~= nil and mi('Not a placeholder')) then zd.set_ph_idx(c.idx, c.name, nil); end
                local whole = zd.z().ph_name[c.name];
                if (whole ~= nil) then imgui.TextColored(C.muted, theme.safe('(every ' .. c.name .. ' is marked for ' .. whole .. ')')); end
                imgui.Separator();
                color_menu(c.name);
            else
                label(dl, x, y, c.name, { nm = nm, ph = zd.z().ph_name[c.name], custom = zd.is_custom(c.name) }, 360);
                imgui.Dummy({ math.min(360, tw(c.name) + 120), imgui.GetTextLineHeight() });
                imgui.Separator();
                if (mi('Track every ' .. c.name, nil, zd.is_track(c.name))) then zd.toggle_track(c.name); end
                if (mi('Show in wide scan', nil, zd.is_scan(c.name))) then zd.toggle_scan(c.name); end
                imgui.Separator();
                local whole = zd.z().ph_name[c.name];
                ph_menu(whole, function (v) zd.set_ph_name(c.name, v); end);
                if (whole ~= nil and mi('Not a placeholder')) then zd.set_ph_name(c.name, nil); end
                if (mi(nm and 'Not an NM' or 'Mark as an NM')) then zd.set_nm(c.name, not nm); end
                color_menu(c.name);
                if (habitat.get(zd.zone, c.name) ~= nil and mi('Show its habitat')) then
                    if (panel.show_habitat) then panel.show_habitat(c.name); end
                end
                if (zd.is_custom(c.name)) then
                    imgui.Separator();
                    if (mi('Remove custom mob')) then
                        zd.remove_custom(c.name);
                        if (zd.z().track[c.name]) then zd.toggle_track(c.name); end
                    end
                end
            end
        end
        if (M ~= nil) then
            M.n = M.k;
            if (M.done) then imgui.CloseCurrentPopup(); panel.pad.menu = nil; end
        end
        imgui.EndPopup();
    elseif (M ~= nil and M.opened ~= true) then
        M.opened = true;                     -- (the frame it was asked for: not drawn yet)
    elseif (M ~= nil) then
        panel.pad.menu = nil;                -- closed with the mouse
    end
    pop_popup(pv);
end

local function open_ctx(kind, name, idx, by_pad, m)
    panel.ctx = { kind = kind, name = name, idx = idx, m = m };
    -- (opened with the controller: at the row it's on - the cursor's still at the row's start - not at the mouse)
    panel.ctx_at = nil;
    if (by_pad) then
        local x, y = imgui.GetCursorScreenPos();
        panel.ctx_at = { x + 40, y + imgui.GetTextLineHeight() + 8 };
    end
    imgui.OpenPopup('##ns_ctx');
    panel.pad.menu = by_pad and { i = 1, n = 1, k = 0, act = nil } or nil;
end

----------------------------------------------------------------------------------------------------
-- Zone mobs tab
----------------------------------------------------------------------------------------------------
local function name_tip(row)
    local lines = { row.name };
    if (row.nm) then lines[#lines + 1] = 'Notorious monster'; end
    local ph = row_ph(row);
    if (row.ph) then lines[#lines + 1] = 'Every spawn is a placeholder for ' .. row.ph;
    elseif (ph) then lines[#lines + 1] = ('%d spawn(s) are placeholders for %s'):fmt(row.phs, ph); end
    if (row.lv) then lines[#lines + 1] = 'Level ' .. row.lv .. (row.aggro and '  -  aggressive' or ''); end
    if (row.custom) then lines[#lines + 1] = row.auto and 'Custom mob (found by wide scan, not in the zone file)' or 'Custom mob (added by you)'; end
    if (#row.idxs > 0) then
        local hx = {};
        for k, i in ipairs(row.idxs) do
            if (k > 8) then hx[#hx + 1] = '...'; break; end
            hx[#hx + 1] = ('%03X'):fmt(i);
        end
        lines[#lines + 1] = ('%d spawn(s): %s'):fmt(#row.idxs, table.concat(hx, ' '));
    end
    lines[#lines + 1] = '';
    lines[#lines + 1] = (#row.idxs > 0 and 'Click: show each spawn.  ' or '') .. 'Right click: track, placeholder, NM...';
    tip(table.concat(lines, '\n'));
end

-- What you have targeted in the game (<t>): { idx, name } for this frame's list, and its mark on a row
panel.tgt = { idx = 0, name = nil };
local function read_target()
    local idx = 0;
    pcall(function () idx = AshitaCore:GetMemoryManager():GetTarget():GetTargetIndex(0) or 0; end);
    panel.tgt.idx = idx;
    panel.tgt.name = (idx > 0) and zd.clean(game.entity_name(idx) or '') or nil;
end
local TGT_C = { 1.00, 0.84, 0.36, 1 };
local function target_mark(dl, x0, y0, x1, y1)
    dl:AddRectFilled({ x0, y0 }, { x1, y1 }, u32({ TGT_C[1], TGT_C[2], TGT_C[3], 0.10 }), 5);
    dl:AddRect({ x0, y0 }, { x1, y1 }, u32({ TGT_C[1], TGT_C[2], TGT_C[3], 0.75 }), 5, 0, 1.4);
    dl:AddRectFilled({ x0, y0 + 3 }, { x0 + 3, y1 - 3 }, u32(TGT_C), 2);
end
-- Is a row (a name and its spawns) what you have targeted?
local function row_is_target(name, idxs)
    local t = panel.tgt;
    if (t.idx == 0) then return false; end
    for _, i in ipairs(idxs or {}) do if (i == t.idx) then return true; end end
    return t.name ~= nil and t.name == name and (idxs == nil or #idxs == 0);
end

-- A placeholder's respawn timer: 5 minutes counting down from when it was last defeated ("4:12"), then "Due"
-- (green) - for an hour after, or until it's seen up again; nil if there's nothing to show
local function since_text(t) return zd.respawn_text(t); end
-- The latest defeat among a row's placeholder spawns
local function row_since(row)
    local z, best = zd.z(), nil;
    for _, i in ipairs(row.idxs) do
        local e = z.ph[i];
        if ((row.ph ~= nil or (e ~= nil and (e.n == nil or e.n == row.name))) and (zd.is_track(row.name) or zd.is_track_idx(i))) then
            local k = zd.killed_at(i);
            if (scan.live[i] ~= nil) then k = nil; end          -- (up again: no timer)
            if (k ~= nil and (best == nil or k > best)) then best = k; end
        end
    end
    return best;
end
local TIMER_C = { 0.98, 0.80, 0.55, 1 };
local DUE_C = { 0.45, 0.95, 0.55, 1 };

local function draw_idx_rows(dl, row, x, lw, lh, rh, cbw, hit)
    local z = zd.z();
    for _, i in ipairs(row.idxs) do
      if (hit == nil or hit[i]) then                 -- (an ID search shows only the spawns it found)
        local rx, ry = imgui.GetCursorScreenPos();
        local ix = rx + 26;
        if (panel.tgt.idx == i) then target_mark(dl, rx + 20, ry, rx + lw, ry + rh - 2); end
        local padme = pad_row();
        if (padme) then
            local P = panel.pad;
            pad_box(dl, rx + 20, ry, rx + lw, ry + rh - 2);
            if (P.act == 'a') then zd.toggle_track_idx(i, row.name);
            elseif (P.act == 'x') then open_ctx('idx', row.name, i, true); end
            P.act = nil;
        end
        -- the spawn's own track tick
        local tc, th = theme.checkbox('##ns_ti_' .. i, '', zd.is_track_idx(i), ix, ry + 3);
        if (tc) then zd.toggle_track_idx(i, row.name); end
        if (th) then tip(zd.is_track_idx(i) and 'This spawn is tracked. Click to stop.' or 'Track just this spawn (the minimap shows it).'); end
        local hx = ('%03X'):fmt(i);
        dl:AddText({ ix + cbw, ry + 3 }, u32(hit and theme.NEON2 or C.muted), hx);
        local nx = ix + cbw + tw('000') + 12;
        local e = z.ph[i];
        local own = (e ~= nil and (e.n == nil or e.n == row.name)) and e.nm or nil;
        local ph = own or row.ph;
        local wtext, live = where(i);
        local ww = wtext and (tw(wtext) + 8) or 0;
        -- a ticked placeholder: how long since it was last defeated, after its NM's name
        local since, due = nil, false;
        if (ph and (zd.is_track_idx(i) or zd.is_track(row.name)) and not live) then since, due = since_text(zd.killed_at(i)); end
        local sw = since and (tw(since) + 10) or 0;
        if (ph) then
            local s = theme.fit('PH ' .. ph, rx + lw - ww - nx - 4 - sw);
            dl:AddText({ nx, ry + 3 }, u32(colors.ph()), s);
            if (since) then dl:AddText({ nx + tw(s) + 8, ry + 3 }, u32(due and DUE_C or TIMER_C), since); end
        else
            dl:AddText({ nx, ry + 3 }, u32({ 1, 1, 1, 0.18 }), '-');
        end
        if (wtext) then
            dl:AddText({ rx + lw - ww + 4, ry + 3 }, u32(live and colors.TRACK or C.muted), wtext);
        end
        imgui.SetCursorScreenPos({ nx, ry });
        imgui.InvisibleButton('##ns_ir_' .. i, { math.max(10, rx + lw - nx), rh - 2 });
        if (imgui.IsItemHovered()) then
            dl:AddRectFilled({ rx + 20, ry }, { rx + lw, ry + rh - 2 }, u32({ 1, 1, 1, 0.035 }), 5);
            local t = { ('%s  %03X  (%d)'):fmt(row.name, i, i) };
            if (own) then t[#t + 1] = 'Placeholder for ' .. own; elseif (row.ph) then t[#t + 1] = 'Placeholder for ' .. row.ph .. ' (whole name)'; end
            if (wtext) then t[#t + 1] = live and 'In view now' or ('Last wide scan: ' .. wtext); end
            local kt, kd = since_text(zd.killed_at(i));
            if (kt) then t[#t + 1] = kd and 'Respawn due (5 minutes since defeated)' or ('Respawns in ' .. kt); end
            t[#t + 1] = '';
            t[#t + 1] = 'Right click: track, placeholder...';
            tip(table.concat(t, '\n'));
        end
        if (imgui.IsItemClicked(1)) then open_ctx('idx', row.name, i); end
        imgui.SetCursorScreenPos({ rx, ry });
        imgui.Dummy({ lw, rh - 2 });
      end
    end
end

-- A group's name over its rows: spaced capitals in a colour, a faint line on to the edge
local function group_head(dl, text, col, lw)
    local lh = imgui.GetTextLineHeight();
    local gx, gy = imgui.GetCursorScreenPos();
    imgui.SetWindowFontScale(0.85);
    local nw = theme.spaced(dl, gx + 2, gy + 2, text, u32(col), 2);
    imgui.SetWindowFontScale(1);
    dl:AddLine({ gx + nw + 12, gy + 2 + lh * 0.42 }, { gx + lw - 4, gy + 2 + lh * 0.42 }, u32({ col[1], col[2], col[3], 0.15 }), 1);
    imgui.Dummy({ lw, lh * 0.85 + 4 });
end

local STATE_TEXT = { active = 'Up now', stale = 'Probably up', gone = 'Not here', unknown = 'Not checked' };


-- The HELM rows: one per gathering type this zone has, ticked to track like a mob
-- The search box's text as its comma-separated parts (trimmed, lower case, empty ones dropped)
function panel.terms(q)
    local out = {};
    for t in tostring(q or ''):lower():gmatch('[^,]+') do
        t = t:gsub('^%s+', ''):gsub('%s+$', '');
        if (t ~= '') then out[#out + 1] = t; end
    end
    return out;
end

local function draw_helm_rows(dl, q, x0, lw, lh, rh, cbw)
    local counts = helm.counts();
    local rows = {};
    for _, ty in ipairs(helm.TYPES) do
        local c = counts[ty.key];
        local here = c.known > 0 or zd.by_name[ty.name] ~= nil or zd.is_track(ty.name);
        local hit = (q == '');
        if (not hit) then
            for _, t in ipairs(panel.terms(q)) do
                if (ty.name:lower():find(t, 1, true) or ('helm'):find(t, 1, true)) then hit = true; break; end
            end
        end
        if (here and hit) then
            rows[#rows + 1] = { ty = ty, c = c };
        end
    end
    if (#rows == 0) then return 0; end
    group_head(dl, 'HELM POINTS', C.acc, lw);
    local px, py = game.pos();
    for _, r in ipairs(rows) do
        local ty, c = r.ty, r.c;
        local x, y = imgui.GetCursorScreenPos();
        -- one tick: track & scan (HELM points tracked in every zone stay tracked)
        local every = helm.everywhere(ty);
        local sc, tr = zd.is_scan(ty.name), helm.tracked(ty);
        local both = sc and tr;
        local open0 = panel.expanded['helm:' .. ty.key] == true;
        -- (the controller: the tick, then the name - A opens the points' list, X the menu)
        local pad_tick = false;
        if (pad_row()) then
            local P = panel.pad;
            if (P.col == 1) then pad_box(dl, x - 1, y + 1, x + 2 + lh + 3, y + 4 + lh + 3);
            else pad_box(dl, x + 2 + cbw + COLW + 2, y + 1, x + lw, y + rh - 1); end
            if (P.act == 'a') then
                if (P.col == 1) then pad_tick = true;
                elseif (c.known > 0) then panel.expanded['helm:' .. ty.key] = (not open0) or nil; end
            elseif (P.act == 'x') then
                open_ctx('name', ty.name, nil, true);
            end
            P.act = nil;
        end
        local c1, h1 = theme.checkbox('##ns_hts_' .. ty.key, '', both, x + 2, y + 4);
        if (pad_tick) then c1 = true; end
        if (c1) then
            zd.set_scan(ty.name, not both);
            if (not every) then zd.set_track(ty.name, not both); end
        end
        if (not both and (sc or tr)) then dl:AddCircleFilled({ x + 2 + lh / 2, y + 4 + lh / 2 }, 3, u32(theme.NEON2), 12); end
        if (h1) then
            tip((both and 'Tracked and in wide scan. Click to stop both.' or 'Track these and show them in wide scan.')
                .. (every and '\n(Tracked in every zone: the Map tab.)' or '') .. '\nRight-click the name for just one of them.');
        end

        local nx = x + 2 + cbw + COLW + 6;
        local open = panel.expanded['helm:' .. ty.key] == true;
        if (c.known > 0) then theme.chevron(dl, nx + 4, y + 4 + lh / 2, 3.5, open, u32({ 0.85, 0.83, 0.95, 0.6 }), 1.4); end
        nx = nx + 14;
        imgui.SetCursorScreenPos({ nx - 14, y });
        imgui.InvisibleButton('##ns_hnm_' .. ty.key, { math.max(10, x + lw - nx + 14), rh });
        local hov = imgui.IsItemHovered();
        if (hov) then dl:AddRectFilled({ nx - 16, y + 1 }, { x + lw, y + rh - 1 }, u32({ 1, 1, 1, 0.04 }), 6); end
        if (imgui.IsItemClicked(0) and c.known > 0) then panel.expanded['helm:' .. ty.key] = (not open) or nil; end
        if (imgui.IsItemClicked(1)) then open_ctx('name', ty.name, nil, false); end
        dl:AddCircleFilled({ nx + 4, y + 4 + lh / 2 }, 4.2, u32({ 0, 0, 0, 0.8 }), 12);
        dl:AddCircleFilled({ nx + 4, y + 4 + lh / 2 }, 3.4, u32(ty.color), 12);
        dl:AddText({ nx + 14, y + 4 }, u32(ty.color), ty.name);
        local cnt = (c.known > 0) and ('%d up / %d'):fmt(c.up, c.known) or 'none recorded';
        dl:AddText({ x + lw - 14 - tw(cnt), y + 4 }, u32(c.up > 0 and C.text or C.muted), cnt);
        if (hov) then
            tip(('%s\n%d recorded here, %d up or probably up.\n%s\n\n%s'):fmt(ty.name, c.known, c.up,
                on and 'Shown on the minimap.' or 'Not shown on the minimap (tick TRACK).',
                c.known > 0 and 'Click: list the points.' or 'Points are recorded as you walk past them.'));
        end
        imgui.SetCursorScreenPos({ x, y });
        imgui.Dummy({ lw, rh });

        if (open) then
            local list = {};
            for _, p in ipairs(helm.points()) do
                if (p.t == ty.name) then
                    local d = (px ~= nil) and math.sqrt((p.x - px) ^ 2 + (p.y - py) ^ 2) or 0;
                    list[#list + 1] = { p = p, d = d };
                end
            end
            table.sort(list, function (a, b) return a.d < b.d; end);
            for k, e in ipairs(list) do
                local p = e.p;
                local rx, ry = imgui.GetCursorScreenPos();
                if (pad_row()) then
                    local P = panel.pad;
                    pad_box(dl, rx + 20, ry, rx + lw, ry + rh - 2);
                    if (P.act == 'a' or P.act == 'x') then open_ctx('helmpt', p.t, nil, true, p); end
                    P.act = nil;
                end
                local s, rt = helm.state(p);
                local hot = (s == 'active' or s == 'stale');
                local ix = rx + 26 + cbw;
                dl:AddCircleFilled({ ix - 10, ry + 3 + lh / 2 }, hot and 3.4 or 2.4, u32({ ty.color[1], ty.color[2], ty.color[3], hot and 1 or 0.4 }), 12);
                local st = STATE_TEXT[s] or s;
                if (s == 'stale' and rt) then st = st .. ' (' .. game.ago(os.time() - rt.at) .. ')'; end
                dl:AddText({ ix, ry + 3 }, u32(s == 'active' and ty.color or (hot and C.text or C.muted)), st);
                local wt = (px ~= nil) and ('%dy %s'):fmt(math.floor(e.d), game.compass(p.x - px, p.y - py)) or '';
                dl:AddText({ rx + lw - 6 - tw(wt), ry + 3 }, u32(C.muted), wt);
                imgui.SetCursorScreenPos({ rx + 20, ry });
                imgui.InvisibleButton('##ns_hp_' .. ty.key .. k, { math.max(10, lw - 20), rh - 2 });
                if (imgui.IsItemHovered()) then
                    dl:AddRectFilled({ rx + 20, ry }, { rx + lw, ry + rh - 2 }, u32({ 1, 1, 1, 0.035 }), 5);
                    tip(('%s  %.1f, %.1f\nSeen up %d time(s), first %s ago\n\nRight click: forget it'):fmt(p.t, p.x, p.y, p.n or 1,
                        game.ago(os.time() - (p.first or os.time()))));
                end
                if (imgui.IsItemClicked(1)) then open_ctx('helmpt', p.t, nil, false, p); end
                imgui.SetCursorScreenPos({ rx, ry });
                imgui.Dummy({ lw, rh - 2 });
            end
        end
    end
    return #rows;
end

-- Party and alliance members in this zone, above the HELM points and mobs: tick = track (compass, a marker over
-- them, a ring on the maps), the dot = their colour, the name = guide to them (right click / X: the menu)
local function draw_party_rows(dl, q, lw, lh, rh, cbw)
    local list = game.party();
    local terms = panel.terms(q);
    local rows = {};
    for _, m in ipairs(list) do
        local hit = #terms == 0;
        for _, t in ipairs(terms) do if ((m.name or ''):lower():find(t, 1, true)) then hit = true; break; end end
        if (hit and m.name ~= nil and m.name ~= '') then rows[#rows + 1] = m; end
    end
    if (#rows == 0) then return 0; end
    group_head(dl, ('PARTY (%d)'):fmt(#rows), colors.PARTY, lw);
    local px, py = game.pos();
    for _, m in ipairs(rows) do
        local x, y = imgui.GetCursorScreenPos();
        if (panel.tgt.idx ~= 0 and m.idx == panel.tgt.idx) then target_mark(dl, x - 1, y, x + lw, y + rh - 1); end
        local tr = members.tracked(m.name);
        local following = follow.name == m.name;
        local mc = members.color(m);
        if (pad_row()) then
            local P = panel.pad;
            if (P.col == 1) then pad_box(dl, x - 1, y + 1, x + 2 + lh + 3, y + 4 + lh + 3);
            elseif (P.col == 2) then
                local ccx = x + 2 + cbw + COLW / 2 - 4;
                pad_box(dl, ccx - 10, y + 1, ccx + 10, y + rh - 1);
            else pad_box(dl, x + 2 + cbw + COLW + 2, y + 1, x + lw, y + rh - 1); end
            if (P.act == 'a') then
                if (P.col == 1) then members.set_track(m.name, not tr);
                elseif (P.col == 2) then
                    local own, nxt = members.own_color(m.name), 1;
                    if (own ~= nil) then
                        for i, c in ipairs(SWATCHES) do
                            if (math.abs(own[1] - c[1]) < 0.01 and math.abs(own[2] - c[2]) < 0.01 and math.abs(own[3] - c[3]) < 0.01) then nxt = i % #SWATCHES + 1; end
                        end
                    end
                    members.set_color(m.name, SWATCHES[nxt]);
                else if (following) then follow.set(nil); else follow.set(m.name); end; end
            elseif (P.act == 'x') then
                open_ctx('member', m.name, nil, true, m);
            end
            P.act = nil;
        end
        -- tick: track
        local c1, h1 = theme.checkbox('##ns_pm_' .. m.name, '', tr, x + 2, y + 4);
        if (c1) then members.set_track(m.name, not tr); end
        if (h1) then tip(tr and 'Tracked: on the compass, a marker over them on screen, a ring on the maps. Click to stop.'
            or 'Track them: the compass, a marker over them on screen, a ring on the maps.'); end
        -- colour
        local ccx, ccy = x + 2 + cbw + COLW / 2 - 4, y + 4 + lh / 2;
        imgui.SetCursorScreenPos({ ccx - 9, y + 1 });
        imgui.InvisibleButton('##ns_pmc_' .. m.name, { 18, rh - 2 });
        local chov = imgui.IsItemHovered();
        dl:AddCircleFilled({ ccx, ccy }, chov and 6.5 or 5.5, u32({ mc[1], mc[2], mc[3], 1 }), 16);
        if (members.own_color(m.name) ~= nil) then dl:AddCircle({ ccx, ccy }, 8, u32({ 1, 1, 1, 0.55 }), 16, 1.2); end
        if (chov) then tip('Their colour on the maps, compass and markers. Click to change.'); end
        if (imgui.IsItemClicked(0) or imgui.IsItemClicked(1)) then open_ctx('member', m.name, nil, false, m); end
        -- name: click guides to them (again: stops), right click the menu
        local nx = x + 2 + cbw + COLW + 6;
        imgui.SetCursorScreenPos({ nx, y });
        imgui.InvisibleButton('##ns_pmn_' .. m.name, { math.max(10, x + lw - nx), rh });
        local hov = imgui.IsItemHovered();
        if (hov or following) then dl:AddRectFilled({ nx - 2, y + 1 }, { x + lw, y + rh - 1 }, u32({ 1, 1, 1, following and 0.06 or 0.04 }), 6); end
        dl:AddText({ nx, y + 4 }, u32(mc), m.name);
        local info;
        if (following) then info = 'Guiding';
        elseif (px ~= nil) then info = ('%dy %s'):fmt(math.floor(math.sqrt((m.x - px) ^ 2 + (m.y - py) ^ 2)), game.compass(m.x - px, m.y - py)); end
        if (info ~= nil) then dl:AddText({ x + lw - 6 - tw(info), y + 4 }, u32(following and theme.NEON2 or C.muted), info); end
        if (hov) then
            tip(('%s  (%s)\n%s%s\n\nClick: %s\nRight click: the menu'):fmt(m.name, m.ally and 'alliance' or 'party',
                m.far and 'Out of view: where the server last said' or 'In view', m.stale and ' (a while ago)' or '',
                following and 'stop guiding' or 'guide to them'));
        end
        if (imgui.IsItemClicked(0)) then if (following) then follow.set(nil); else follow.set(m.name); end; end
        if (imgui.IsItemClicked(1)) then open_ctx('member', m.name, nil, false, m); end
        imgui.SetCursorScreenPos({ x, y });
        imgui.Dummy({ lw, rh });
    end
    return #rows;
end

local function tab_mobs(W)
    read_target();
    -- search + Mobs / All
    local opts = { { 'mobs', 'Mobs', 'Only things you can fight (needs MobDB\'s data; without it, everything)' },
                   { 'all', 'All', 'Every name in the zone file, NPCs too' } };
    local sw = theme.segmented_w(opts);
    local sx, sy = imgui.GetCursorScreenPos();
    -- "Clear": every tick in this zone; for a few seconds after, "Undo" puts them back
    local undo = panel.undo;
    if (undo ~= nil and (os.time() - undo.t > 8 or undo.zone ~= zd.zone)) then panel.undo = nil; undo = nil; end
    local cl = undo and 'Undo' or 'Clear';
    local cw = math.max(theme.pill_w('Clear'), theme.pill_w('Undo'));
    theme.input('##ns_search', panel.search, 48, W - sw - cw - 14, 'Search names or IDs (1A3), commas for more', true);
    local ih = theme.pill_h() + 4;
    local cc, ch = theme.pill('##ns_clear', cl, undo ~= nil, sx + W - sw - cw - 6, sy + (ih - theme.pill_h()) / 2);
    if (ch) then tip(undo and 'Put the ticks back.' or 'Untick everything (track & scan) in this zone.'); end
    if (cc) then
        local z = zd.z();
        if (undo ~= nil) then
            z.scan, z.track, z.track_idx = undo.scan, undo.track, undo.track_idx;
            zd.touch();
            panel.undo = nil;
        else
            local n = 0;
            for _ in pairs(z.scan) do n = n + 1; end
            for _ in pairs(z.track) do n = n + 1; end
            for _ in pairs(z.track_idx) do n = n + 1; end
            panel.undo = { t = os.time(), zone = zd.zone, scan = z.scan, track = z.track, track_idx = z.track_idx };
            zd.clear_ticks();
            say(n > 0 and 'Cleared every tick in this zone. (Undo for a few seconds.)' or 'Nothing was ticked in this zone.');
        end
    end
    imgui.SetCursorScreenPos({ sx + W - sw, sy + (ih - theme.pill_h()) / 2 });
    local m = theme.segmented('##ns_mode', opts, config.get('list_mode'));
    if (m ~= nil) then config.set('list_mode', m); end
    imgui.SetCursorScreenPos({ sx, sy + ih + 6 });
    imgui.Dummy({ W, 0 });

    local q = (panel.search[1] or ''):lower();
    local terms = panel.terms(q);
    if (#terms == 0) then q = ''; end
    local rows = zd.rows(config.get('list_mode'));
    local shown = {};
    -- several searches at once, comma separated ("crab, 1A3, bat"): a row shows when any of them finds it.
    -- A spawn's hex ID finds it too: "1A3", "0x1a", or any hex with a digit in it
    local hexes = {};
    for _, t in ipairs(terms) do
        local hex = nil;
        if (t:match('^0x%x*$')) then hex = t:sub(3);
        elseif (t:match('^%x+$') and t:find('%d')) then hex = t; end
        if (hex ~= nil and hex ~= '') then hexes[#hexes + 1] = hex; end
    end
    local hits = {};
    for _, r in ipairs(rows) do
        if (helm.type_of(r.name) == nil) then
            local h = nil;
            for _, hex in ipairs(hexes) do
                for _, i in ipairs(r.idxs) do
                    if (('%03x'):fmt(i):find(hex, 1, true)) then h = h or {}; h[i] = true; end
                end
            end
            local found = (q == '') or h ~= nil;
            if (not found) then
                for _, t in ipairs(terms) do
                    if (r.lname:find(t, 1, true) or (r.ph and r.ph:lower():find(t, 1, true))) then found = true; break; end
                end
            end
            if (found) then
                shown[#shown + 1] = r;
                hits[r.name] = h;
            end
        end
    end

    -- (the controls over the list end here for the controller: down from the last one goes into the list)
    if (theme.pb.group == 'side') then theme.pb_end(); end
    -- column heads
    local lh = imgui.GetTextLineHeight();
    -- the tick columns are as wide as their heads (small type) or the tick box, whichever is wider
    local cbw = math.max(lh + 8, math.ceil(tw('WATCH') * 0.85) + 8);
    local dl = imgui.GetWindowDrawList();
    local hx, hy = imgui.GetCursorScreenPos();
    local hc = u32({ C.muted[1], C.muted[2], C.muted[3], 0.8 });
    imgui.SetWindowFontScale(0.85);
    dl:AddText({ hx + 2, hy }, hc, 'WATCH');
    COLW = math.max(lh + 8, math.ceil(tw('COLOR') * 0.85) + 8);
    dl:AddText({ hx + 2 + cbw, hy }, hc, 'COLOR');
    dl:AddText({ hx + 2 + cbw + COLW + 6, hy }, hc, 'NAME');
    dl:AddText({ hx + W - 32 - tw('LV') * 0.85, hy }, hc, 'LV');
    dl:AddText({ hx + W - 26, hy }, hc, '#');
    local fh = imgui.GetTextLineHeight();
    imgui.SetWindowFontScale(1);
    imgui.Dummy({ W, fh });

    -- the list, leaving room for the custom-mob row under it
    local _, ah = theme.avail();
    local foot = theme.pill_h() + 14;
    local pv = theme.begin_list('##ns_mobs', W, math.max(80, ah - foot));
    local ldl = imgui.GetWindowDrawList();
    local lw = math.floor(theme.avail());
    local rh = lh + 8;
    panel.pad.k = 0;
    local np = draw_party_rows(ldl, q, lw, lh, rh, cbw);
    local nh = draw_helm_rows(ldl, q, nil, lw, lh, rh, cbw);
    if (np > 0 or nh > 0 or #shown > 0) then
        group_head(ldl, ('MOBS (%d)'):fmt(#shown), { 1.0, 0.42, 0.72, 1 }, lw);
    end
    -- "all": at the top of the tick column, ticks (track & scan) every mob the list shows now - only the
    -- ones the search leaves, when there is one - or unticks them when they're all ticked. Undo for a few seconds.
    if (#shown > 1) then
        local all = true;
        for _, row in ipairs(shown) do
            if (not (zd.is_scan(row.name) and zd.is_track(row.name))) then all = false; break; end
        end
        local x, y = imgui.GetCursorScreenPos();
        local lbl = (q ~= '') and ('all %d shown'):fmt(#shown) or 'all';
        local ca, ha = theme.checkbox('##ns_tick_all', lbl, all, x + 2, y + 2);
        if (ha) then
            tip(all and ('Untick these %d (track & scan).'):fmt(#shown)
                or ('Tick these %d (track & scan)%s.'):fmt(#shown, (q ~= '') and ': only the ones your search shows' or ''));
        end
        if (ca) then
            local z = zd.z();
            local function copy(t) local o = {}; for k, v in pairs(t or {}) do o[k] = v; end return o; end
            panel.undo = { t = os.time(), zone = zd.zone, scan = copy(z.scan), track = copy(z.track), track_idx = copy(z.track_idx) };
            for _, row in ipairs(shown) do
                zd.set_track(row.name, not all);
                zd.set_scan(row.name, not all);
            end
            say(('%s %d mob%s. (Undo for a few seconds.)'):fmt(all and 'Unticked' or 'Ticked', #shown, #shown == 1 and '' or 's'));
        end
        imgui.SetCursorScreenPos({ x, y + rh - 2 });
        imgui.Dummy({ 1, 1 });
    end
    if (#shown == 0) then
        imgui.TextColored(C.muted, theme.safe(zd.dat_ok and (q ~= '' and 'Nothing matches.' or 'No names here.')
            or 'No zone file for this zone. Add custom mobs below, or wide scan.'));
    end
    for _, row in ipairs(shown) do
        local x, y = imgui.GetCursorScreenPos();
        if (row_is_target(row.name, row.idxs)) then target_mark(ldl, x - 1, y, x + lw, y + rh - 1); end
        if (pad_row()) then
            local P = panel.pad;
            if (P.col == 1) then pad_box(ldl, x - 1, y + 1, x + 2 + lh + 3, y + 4 + lh + 3);
            elseif (P.col == 2) then
                local ccx = x + 2 + cbw + COLW / 2 - 4;
                pad_box(ldl, ccx - 10, y + 1, ccx + 10, y + rh - 1);
            else pad_box(ldl, x + 2 + cbw + COLW + 2, y + 1, x + lw, y + rh - 1); end
            if (P.act == 'a') then
                if (P.col == 1) then
                    local both = zd.is_scan(row.name) and zd.is_track(row.name);
                    zd.set_scan(row.name, not both); zd.set_track(row.name, not both);
                elseif (P.col == 2) then next_swatch(row.name);
                elseif (#row.idxs > 0) then panel.expanded[row.name] = (not panel.expanded[row.name]) or nil; end
            elseif (P.act == 'x') then
                open_ctx('name', row.name, nil, true);
            end
            P.act = nil;
        end
        -- one tick: track & scan (a dot when only one of them is on, or only some spawns are tracked)
        local sc, tr = zd.is_scan(row.name), zd.is_track(row.name);
        local both = sc and tr;
        local c1, h1 = theme.checkbox('##ns_ts_' .. row.name, '', both, x + 2, y + 4);
        if (c1) then zd.set_scan(row.name, not both); zd.set_track(row.name, not both); end
        if (h1) then
            tip(both and 'Tracked and in wide scan. Click to stop both.'
                or ((sc or tr) and ((sc and 'In wide scan' or 'Tracked') .. ' only. Click for both.') or 'Track these (maps, compass, markers) and show them in wide scan.')
                .. '\nRight-click the name for just one of them.');
        end
        if (not both) then
            local some = sc or tr;
            if (not some) then for _, i in ipairs(row.idxs) do if (zd.is_track_idx(i)) then some = true; break; end end end
            if (some) then ldl:AddCircleFilled({ x + 2 + lh / 2, y + 4 + lh / 2 }, 3, u32(theme.NEON2), 12); end
        end

        -- its colour (on the maps, compass and markers); click for the menu with Marker colour in it
        do
            local kind = row.nm and 'nm' or (row_ph(row) and 'ph' or 'track');
            local mc = colors.mob(kind, row.name);
            local ccx, ccy = x + 2 + cbw + COLW / 2 - 4, y + 4 + lh / 2;
            imgui.SetCursorScreenPos({ ccx - 9, y + 1 });
            imgui.InvisibleButton('##ns_col_' .. row.name, { 18, rh - 2 });
            local chov = imgui.IsItemHovered();
            ldl:AddCircleFilled({ ccx, ccy }, chov and 6.5 or 5.5, u32({ mc[1], mc[2], mc[3], 1 }), 16);
            if (zd.color(row.name) ~= nil) then ldl:AddCircle({ ccx, ccy }, 8, u32({ 1, 1, 1, 0.55 }), 16, 1.2); end
            if (chov) then tip(zd.color(row.name) and 'Your colour for it. Click to change.' or 'Its colour on the maps, compass and markers. Click to change.'); end
            if (imgui.IsItemClicked(0) or imgui.IsItemClicked(1)) then open_ctx('name', row.name); end
        end

        -- name (click: show spawns, right click: the menu)
        local nx = x + 2 + cbw + COLW + 6;
        local hit = hits[row.name];
        local open = panel.expanded[row.name] == true or hit ~= nil;    -- (an ID search opens the rows it found)
        if (#row.idxs > 0) then theme.chevron(ldl, nx + 4, y + 4 + lh / 2, 3.5, open, u32({ 0.85, 0.83, 0.95, 0.6 }), 1.4); end
        nx = nx + 14;
        local right = 92;
        -- a ticked placeholder: how long since one of its spawns was last defeated
        local since, due = nil, false;
        if (row_ph(row)) then since, due = since_text(row_since(row)); end
        if (since) then right = right + tw(since) + 10; end
        imgui.SetCursorScreenPos({ nx - 14, y });
        imgui.InvisibleButton('##ns_nm_' .. row.name, { math.max(10, x + lw - right - nx + 14), rh });
        local hov = imgui.IsItemHovered();
        if (hov) then ldl:AddRectFilled({ nx - 16, y + 1 }, { x + lw, y + rh - 1 }, u32({ 1, 1, 1, 0.04 }), 6); end
        if (imgui.IsItemClicked(0) and #row.idxs > 0) then panel.expanded[row.name] = (not open) or nil; end
        if (imgui.IsItemClicked(1)) then open_ctx('name', row.name); end
        label(ldl, nx, y + 4, row.name, { nm = row.nm, ph = row_ph(row), custom = row.custom, mob = row.mob }, x + lw - right - nx);
        if (row.lv) then ldl:AddText({ x + lw - 32 - tw(row.lv), y + 4 }, u32(C.muted), row.lv); end   -- (right-aligned, clear of the count)
        if (since) then ldl:AddText({ x + lw - 92 - tw(since), y + 4 }, u32(due and DUE_C or TIMER_C), since); end
        local cnt = tostring(#row.idxs);
        ldl:AddText({ x + lw - 14 - tw(cnt), y + 4 }, u32({ C.muted[1], C.muted[2], C.muted[3], #row.idxs > 0 and 1 or 0.35 }), cnt);
        if (hov) then name_tip(row); end
        imgui.SetCursorScreenPos({ x, y });
        imgui.Dummy({ lw, rh });

        if (open) then draw_idx_rows(ldl, row, x, lw, lh, rh, cbw, hit); end
    end
    panel.pad.n = panel.pad.k;
    if (panel.pad.i > panel.pad.n) then panel.pad.i = math.max(1, panel.pad.n); end
    if (panel.pad.on and panel.pad.n == 0) then panel.pad.act = nil; end
    draw_ctx();
    theme.end_list(pv);

    -- add a custom mob (typed, or your target)
    local fx, fy = imgui.GetCursorScreenPos();
    local tbw, abw = theme.pill_w('Target') + 6, theme.pill_w('Add') + 6;
    theme.input('##ns_add', panel.add_buf, 48, W - tbw - abw - 16, 'Add a custom mob');
    local by = fy + 2;
    local ac, ahv = theme.pill('##ns_add_btn', 'Add', false, fx + W - tbw - abw - 6, by);
    if (ahv) then tip('Add the typed name to this zone\'s list.'); end
    local tc, thv = theme.pill('##ns_tgt_btn', 'Target', false, fx + W - tbw, by);
    if (thv) then tip('Add the name of what you have targeted.'); end
    local name = nil;
    if (ac) then name = zd.clean(panel.add_buf[1] or ''); end
    if (tc) then name = game.entity_name(game.target_index()); end
    if (name ~= nil and name ~= '') then
        if (zd.add_custom(name, false)) then say('Added ' .. name .. ' to ' .. game.zone_name(zd.zone) .. '.');
        else say(name .. ' is already in this zone\'s list.'); end
        panel.add_buf[1] = '';
        panel.search[1] = '';
    end
    imgui.SetCursorScreenPos({ fx, fy + theme.pill_h() + 8 });
    imgui.Dummy({ W, 0 });
end

----------------------------------------------------------------------------------------------------
-- Results tab
----------------------------------------------------------------------------------------------------
local function tab_results(W)
    theme.row_switch('##ns_ronly', 'Only what the filter lets through', 'results_only',
        'Off: everything the last scan found.\nOn: only the ticked names, filter words and tracked mobs.');
    local px, py = game.pos();
    local list = {};
    for i, r in pairs(scan.results) do
        if (r.id == scan.scan_id and (not config.get('results_only') or scan.matches(i, r.name))) then
            local d = 0;
            if (px ~= nil and r.x ~= nil) then d = math.sqrt((r.x - px) ^ 2 + (r.y - py) ^ 2); end
            list[#list + 1] = { r = r, d = d };
        end
    end
    table.sort(list, function (a, b) return a.d < b.d; end);

    local lh = imgui.GetTextLineHeight();
    if (#list == 0) then
        imgui.TextColored(C.muted, theme.safe(scan.scan_id == 0 and 'No wide scan yet in this zone. Press WIDE SCAN above,\nor use the game\'s own Wide Scan.'
            or 'Nothing to show from the last scan.'));
        return;
    end
    local _, ah = theme.avail();
    local pv = theme.begin_list('##ns_res', W, math.max(80, ah));
    local dl = imgui.GetWindowDrawList();
    local lw = math.floor(theme.avail());
    local rh = lh + 8;
    local cbw = lh + 8;
    for _, e in ipairs(list) do
        local r = e.r;
        local x, y = imgui.GetCursorScreenPos();
        local name = r.name or ('%03X'):fmt(r.idx);
        local tracked = zd.tracked(r.idx, r.name);
        local c, h = theme.checkbox('##ns_rt_' .. r.idx, '', zd.is_track_idx(r.idx) or (r.name and zd.is_track(r.name)), x + 2, y + 4);
        if (c) then
            if (zd.is_track_idx(r.idx)) then zd.toggle_track_idx(r.idx, r.name);
            elseif (r.name and zd.is_track(r.name)) then zd.toggle_track(r.name);
            else zd.toggle_track_idx(r.idx, r.name); end
        end
        if (h) then
            tip(zd.is_track_idx(r.idx) and 'This spawn is tracked. Click to stop.'
                or (tracked and ('Every ' .. tostring(r.name) .. ' is tracked. Click to stop tracking the name.') or 'Track this spawn.'));
        end
        local right = 150;
        local info = { nm = r.name and zd.is_nm(r.name), ph = zd.ph_of(r.idx, r.name), custom = r.name and zd.is_custom(r.name) };
        local nx = x + 2 + cbw;
        imgui.SetCursorScreenPos({ nx, y });
        imgui.InvisibleButton('##ns_rn_' .. r.idx, { math.max(10, lw - cbw - 4), rh });
        local hov = imgui.IsItemHovered();
        if (hov) then dl:AddRectFilled({ nx - 4, y + 1 }, { x + lw, y + rh - 1 }, u32({ 1, 1, 1, 0.04 }), 6); end
        if (imgui.IsItemClicked(1) and r.name) then open_ctx('idx', r.name, r.idx); end
        label(dl, nx, y + 4, name, info, lw - cbw - right);
        local lv = (r.lvl and r.lvl > 0) and ('Lv' .. r.lvl) or '';
        dl:AddText({ x + lw - right + 6, y + 4 }, u32(C.muted), lv);
        local dtext = r.x and ('%dy %s'):fmt(math.floor(e.d), game.compass(r.x - (px or 0), r.y - (py or 0))) or '?';
        dl:AddText({ x + lw - 8 - tw(dtext), y + 4 }, u32(tracked and colors.TRACK or C.text), dtext);
        if (hov) then
            tip(('%s  %03X  (%d)\n%s%s\n\nRight click: track, placeholder...'):fmt(name, r.idx, r.idx,
                lv ~= '' and (lv .. '  -  ') or '', 'scanned ' .. game.ago(os.time() - (r.t or 0)) .. ' ago'));
        end
        imgui.SetCursorScreenPos({ x, y });
        imgui.Dummy({ lw, rh });
    end
    draw_ctx();
    theme.end_list(pv);
end

----------------------------------------------------------------------------------------------------
-- Settings tab
----------------------------------------------------------------------------------------------------
local function pct(v) return string.format('%d%%', math.floor(v * 100 + 0.5)); end

local function armed_button(id, text, what, hint_, w, action)
    local now = os.clock();
    if (panel.confirm.what and now > panel.confirm.until_t) then panel.confirm.what = nil; end
    local armed = panel.confirm.what == what;
    local c, h = theme.button(id, armed and 'Sure?' or text, { w = w, lit = armed, spaced = true });
    if (h) then tip(hint_ .. (armed and '\n\nClick again to do it.' or '\n\nClick twice.')); end
    if (c) then
        if (armed) then panel.confirm.what = nil; action();
        else panel.confirm.what, panel.confirm.until_t = what, now + 4; end
    end
end

local function tab_settings(W)
    local row_w = theme.ROW_W;
    theme.ROW_W = W;

    local dl = imgui.GetWindowDrawList();
    local lh = imgui.GetTextLineHeight();
    local fold = function (label, key, closed) return theme.fold(label, key, W, closed); end

    if (fold('Panel', 'panel')) then
        theme.row_switch('##ns_wm', 'Big map opens with the game\'s map', 'with_map', 'The big map (with the mob list and scan results) comes up\nwhile the game\'s map (or its Wide Scan list) is open, and goes with it.');
        theme.row_slider('##ns_bg', 'Background', 'bg_opacity', 0.3, 1.0, 0.02, pct, 'How solid the panel is.');

    end

    if (fold('Wide scan', 'scan')) then
        theme.row_switch('##ns_as', 'Scan when the map opens', 'auto_scan', 'Runs a wide scan each time the map comes up.');
        theme.row_switch('##ns_fg', 'Filter the game\'s list', 'filter_game',
            'The game\'s own Wide Scan list only shows the names ticked\nunder SCAN and the filter words below (filterscan\'s job).\nWith nothing ticked it shows everything.');
        theme.row_switch('##ns_tp', 'Tracked mobs always get through', 'tracked_pass', 'Tracked mobs show in the game\'s list even when not ticked under SCAN.');
        theme.row_switch('##ns_ac', 'Keep names scans find', 'auto_custom',
            'Names wide scan finds that are not in the zone file\n(mobs a custom server spawns itself) become custom mobs.');
        imgui.AlignTextToFramePadding();
        imgui.TextColored(C.text, 'Filter words');
        if (imgui.IsItemHovered()) then tip('Extra filter, comma separated, as in filterscan:\npart of a name, an index (268) or a hex index (10C).'); end
        if (panel.fbuf == nil) then panel.fbuf = { config.get('filter_text') or '' }; end
        local active = theme.input('##ns_ft', panel.fbuf, 128, W, 'e.g.  crab, 10C');
        if (not active and (panel.fbuf[1] or '') ~= (config.get('filter_text') or '')) then config.set('filter_text', panel.fbuf[1] or ''); end

        theme.row_slider('##ns_skp', 'Keep scan spots', 'scan_keep', 1, 30, 1, '%d min',
            'How long a wide scan sighting of a tracked mob stays on the maps\n(hollow diamond) once it is out of view.');
    end

    if (fold('Ticks', 'ticks')) then
        theme.row_switch('##ns_coz', 'Clear ticks when you leave a zone', 'clear_on_zone',
            'Zoning out unticks everything you were tracking or scanning for\nthere, so every zone starts fresh. Pins and habitats stay.');
        local bw = math.floor((W - 8) / 2);
        local bx, by = imgui.GetCursorScreenPos();
        armed_button('##ns_clr_scan', 'Clear scan ticks', 'scan', 'Untick every name under SCAN in this zone.', bw, function () zd.clear_ticks('scan'); end);
        imgui.SetCursorScreenPos({ bx + bw + 8, by });
        armed_button('##ns_clr_track', 'Clear tracking', 'track', 'Stop tracking everything in this zone.', bw, function () zd.clear_ticks('track'); end);
        imgui.SetCursorScreenPos({ bx, by + theme.pill_h() + 8 });
        imgui.Dummy({ W, 0 });

    end

    if (fold('Names and colours', 'colours')) then
        theme.row_pick('##ns_nms', 'NM effect', 'nm_style', colors.nm_opts(), 'NM names flow between two colours.');
        theme.row_pick('##ns_phc', 'Placeholder colour', 'ph_color', colors.ph_opts(), 'How placeholder names look.');
        theme.row_switch('##ns_mcol', 'A colour for each mob', 'mob_colors', 'Each mob in the zone gets its own colour on the maps, compass\nand markers. Off: NM, placeholder and tracked colours.\nRight-click a mob, Marker colour, to pick one yourself.');
        local x, y = imgui.GetCursorScreenPos();
        imgui.TextColored(C.muted, 'Looks like:');
        local lx = x + tw('Looks like:') + 12;
        local w1 = label(dl, lx, y, 'Bloodtear Baldurf', { nm = true }, W);
        label(dl, lx + w1 + 16, y, 'Forest Hare', { ph = 'Jaggedy-Eared Jack' }, W - w1 - 16 - (lx - x));
        imgui.SetCursorScreenPos({ x, y + lh + 6 });
        imgui.Dummy({ W, 0 });

    end

    if (fold('Telling you', 'alerts')) then
        theme.row_switch('##ns_an', 'When a tracked mob comes into view', 'announce', 'A chat line with where it is.');
        theme.row_switch('##ns_ans', 'After a scan that found tracked mobs', 'announce_scan', 'A chat line listing them with distance and direction.');
        theme.row_switch('##ns_chp', 'Chime for a placeholder', 'chime_ph', 'Two soft notes when a tracked placeholder comes into view.');
        theme.row_switch('##ns_chn', 'Chime for an NM', 'chime_nm', 'A brighter rising chime when a tracked NM comes into view.');
        if (config.get('chime_ph') or config.get('chime_nm')) then
            theme.row_slider('##ns_chv', 'Chime volume', 'chime_volume', 0, 1, 0.05, pct);
        end
        imgui.AlignTextToFramePadding(); imgui.TextDisabled('Hear them:'); imgui.SameLine();
        if (imgui.SmallButton('Placeholder##ns_chpt')) then require('core.sound').play('ph', true); end
        imgui.SameLine();
        if (imgui.SmallButton('NM##ns_chnt')) then require('core.sound').play('nm', true); end

    end

    if (fold('Over the game', 'overlay')) then
        theme.row_switch('##ns_mk', 'Markers over tracked mobs', 'marks_on', 'A marker over the nameplate of each tracked mob in view,\nin its colour, tagged NM or PH.');
        if (config.get('marks_on')) then
            -- the marker's shape: a row of the shapes themselves, the chosen one lit
            imgui.AlignTextToFramePadding();
            imgui.TextColored(C.text, 'Marker shape');
            do
                local cur = config.get('mark_shape') or 'arrow';
                local n = #marks.SHAPES;
                local bs = math.min(30, math.floor((W - 8) / n) - 4);
                local sx0, sy0 = imgui.GetCursorScreenPos();
                local sdl = imgui.GetWindowDrawList();
                for k, sh in ipairs(marks.SHAPES) do
                    local bx = sx0 + (k - 1) * (bs + 4);
                    imgui.SetCursorScreenPos({ bx, sy0 });
                    local hit = imgui.InvisibleButton('##ns_mksh_' .. sh[1], { bs, bs });
                    local hov = imgui.IsItemHovered();
                    local on = sh[1] == cur;
                    sdl:AddRectFilled({ bx, sy0 }, { bx + bs, sy0 + bs }, u32(on and { theme.NEON2[1], theme.NEON2[2], theme.NEON2[3], 0.22 }
                        or (hov and { 1, 1, 1, 0.08 } or { 1, 1, 1, 0.03 })), 6);
                    if (on) then sdl:AddRect({ bx, sy0 }, { bx + bs, sy0 + bs }, u32({ theme.NEON2[1], theme.NEON2[2], theme.NEON2[3], 0.8 }), 6, 0, 1.4); end
                    marks.target_shape(sdl, sh[1], bx + bs / 2, sy0 + bs / 2, bs * 0.3, colors.TRACK, 1);
                    if (hov) then tip(sh[2]); end
                    if (hit or theme.pb_item(bx, sy0, bx + bs, sy0 + bs)) then config.set('mark_shape', sh[1]); end
                end
                imgui.SetCursorScreenPos({ sx0, sy0 + bs + 6 });
                imgui.Dummy({ W, 0 });
            end
            theme.row_slider('##ns_mks', 'Marker size', 'mark_size', 0.5, 2.5, 0.05, pct);
            theme.row_slider('##ns_mkh', 'Marker height', 'mark_lift', -3, 3, 0.1, '%.1f y', 'Raise or lower the marker (yalms). Double click for the normal height.');
        end
        theme.row_switch('##ns_ohm', 'Hide all of it while the map is open', 'overlay_hide_menus',
            'Markers, pins on screen, the guide line and the compass\ngo while the game\'s map (or a menu over it) is open.');
    end

    if (fold('Pins and guide line', 'guide')) then
        theme.row_switch('##ns_pnm', 'Pins on screen', 'pin_marks', 'Your pins\' icons over the game, with their names and how far,\nwhen they are in range. Drop pins by right-clicking the big map.');
        if (config.get('pin_marks') ~= false) then
            theme.row_switch('##ns_pnl', 'Pin names on screen', 'pin_labels', 'The name and distance over each pin on screen.\nOff: just the symbol.');
        end
        theme.row_slider('##ns_pnr', 'Pin range', 'pin_range', 25, 400, 5, '%d y', 'Pins this close show on screen and on the compass.');
        theme.row_switch('##ns_png', 'Guide line', 'pin_guide', 'A line on the ground from you to the pin you\'re guided to\n(the arrow button by a pin in the big map\'s Pins list).');
        if (config.get('pin_guide')) then
            theme.row_slider('##ns_pngl', 'Guide line length', 'guide_len', 20, 300, 5, '%d y', 'How far ahead of you the line is drawn.');
            theme.row_switch('##ns_pngs', 'Smooth guide line', 'guide_smooth', 'Curve the guide line through the path\'s corners\ninstead of straight lines between them.');
            theme.row_slider('##ns_pnga', 'Guide line opacity', 'guide_alpha', 5, 100, 1, '%d%%', 'How solid the dots of the guide line are.\nDouble-click for the default (64%).');
        end
        -- the guided target's symbol (on screen, the compass and the maps)
        do
            local pins = require('core.pins');
            local cur = config.get('guide_icon') or 'own';
            imgui.TextColored(C.muted, 'Guided target\'s symbol');
            local dl = imgui.GetWindowDrawList();
            local opts = { 'own' };
            for _, k in ipairs(pins.ICONS) do opts[#opts + 1] = k; end
            for i, k in ipairs(opts) do
                if (i > 1) then imgui.SameLine(); end
                local x, y = imgui.GetCursorScreenPos();
                if (imgui.InvisibleButton('##ns_gicon' .. i, { 26, 26 })) then config.set('guide_icon', k); end
                local hv = imgui.IsItemHovered();
                if (cur == k or hv) then dl:AddRectFilled({ x, y }, { x + 26, y + 26 }, marks.U({ 1, 1, 1 }, cur == k and 0.16 or 0.07), 6); end
                if (cur == k) then dl:AddRect({ x, y }, { x + 26, y + 26 }, marks.U(theme.NEON2, 0.9), 6, 0, 1.5); end
                if (k == 'own') then
                    local tw = imgui.CalcTextSize('Own');
                    dl:AddText({ x + 13 - tw / 2, y + 13 - imgui.GetTextLineHeight() / 2 }, marks.U({ 1, 1, 1 }, 0.85), 'Own');
                else
                    marks.icon(dl, k, x + 13, y + 13, 8, theme.NEON2, 1);
                end
                if (hv) then theme.tip(k == 'own' and 'Each pin\'s own symbol (the Nearest target uses a cross)' or (pins.ICON_NAMES[k] or k)); end
            end
        end
    end

    if (fold('Compass', 'compass')) then
        theme.row_switch('##ns_cp', 'Compass along the top', 'compass_on',
            'A strip with N / E / S / W where the camera faces, and a dot for each\ntracked mob: bigger the closer it is, hollow when only scanned.');
        if (config.get('compass_on')) then
            theme.row_switch('##ns_cplk', 'Lock the compass in place', 'compass_locked', 'Off: drag the compass anywhere on screen.\n(Or use the padlock that shows when the mouse is over it.)');
            theme.row_slider('##ns_cpw', 'Compass width', 'compass_width', 240, 1400, 10, '%d px');
            theme.row_slider('##ns_cpy', 'From the top', 'compass_y', 0, 1200, 2, '%d px');
            theme.row_slider('##ns_cpx', 'Left / right', 'compass_x', -1000, 1000, 5, '%d px');
            theme.row_slider('##ns_cpf', 'Field of view', 'compass_fov', 90, 360, 5, '%d deg', 'How many degrees the strip spans.');
            theme.row_slider('##ns_cpr', 'Dot range', 'compass_range', 50, 600, 10, '%d y', 'At this distance (and beyond) dots are their smallest.');
        end
    end

    if (fold('Habitats', 'habitats')) then
        theme.row_slider('##ns_hedge', 'Longest edge', 'habitat_edge', 10, 100, 1, '%d y',
            'Marks further apart than this are not joined: separate camps\nstay separate and gaps stay open. Smaller = tighter areas.');
        theme.row_switch('##ns_hrd', 'Rounded outlines', 'habitat_round', 'Draw the areas with smooth, curved edges\ninstead of straight lines between the marks.');
        theme.row_switch('##ns_hon', 'Mark where mobs are seen', 'habitat_on', 'Every mob in view (and every one a scan finds) leaves a mark\nwhere it stood; the big map\'s Habitats list draws the areas.');
        imgui.TextColored(C.muted, 'Habitats are kept for good, in every zone, until you reset them.');
        local bw = math.floor((W - 8) / 2);
        local bx, by = imgui.GetCursorScreenPos();
        armed_button('##ns_hab_rz', 'Reset this zone', 'hab_zone', 'Forget every habitat in ' .. game.zone_name(zd.zone) .. '.', bw,
            function () habitat.forget(zd.zone, nil); say('Forgot every habitat in ' .. game.zone_name(zd.zone) .. '.'); end);
        imgui.SetCursorScreenPos({ bx + bw + 8, by });
        armed_button('##ns_hab_ra', 'Reset all habitats', 'hab_all', 'Forget every habitat in every zone.', bw,
            function () habitat.forget_all(); say('Forgot every habitat in every zone.'); end);
        imgui.SetCursorScreenPos({ bx, by + theme.pill_h() + 8 });
        imgui.Dummy({ W, 0 });

    end

    if (fold('Nyzul Isle', 'nyzul')) then
        theme.row_switch('##ns_nzm', 'Draw the floor', 'nyzul_map', 'Nyzul Isle has no map in the game: its walls, doors (blue until\nthe game says; open ones go), your path, the Rune of Transfer\nand lamps on the minimap and big map.');
        if (config.get('nyzul_map') ~= false) then
            theme.row_slider('##ns_nzw', 'Walls', 'nyzul_wall_alpha', 0.1, 1.0, 0.05, pct);
            theme.row_slider('##ns_nzt', 'Your path', 'nyzul_trail_alpha', 0.0, 1.0, 0.05, pct);
        end
        theme.row_switch('##ns_nzk', 'Track the objective\'s targets', 'nyzul_track', 'Like an incursion: the mobs the floor\'s objective needs are tracked\n(every enemy, the leader, the family, or the specified enemy once a\n/check says Impossible to gauge) until it\'s complete.');
        theme.row_switch('##ns_nzr', 'Guide to the rune when complete', 'nyzul_rune_guide', 'Once the floor\'s objective is complete, the guide line leads you back\nto the Rune of Transfer (stop it and it stays off until the next floor).');
        theme.row_switch('##ns_nzl', 'Floor and objective under the minimap', 'nyzul_lines', 'The floor, its objective (green once done), what to do next,\nthe Archaic Gears\' rule, penalties and restrictions.');
    end

    if (fold('Controller', 'pad')) then
        theme.row_switch('##ns_pad', 'Use the controller', 'pad_on', 'Controller shortcuts, and the big map while it is open:\nright stick points (a crosshair; at the edge it pans), A pins / guides (hold: move),\nX options, D-pad up / down zoom, LB / RB toggles / mob list, Y centres, B backs out.');
        theme.row_switch('##ns_padl', 'Button legend on the big map', 'pad_legend', 'What the controller\'s buttons do, in a corner of the big map\n(once you\'ve used the controller there).');
        for _, which in ipairs({ { 'map', 'Big map' }, { 'scan', 'Wide scan' } }) do
            local rx, ry = imgui.GetCursorScreenPos();
            imgui.AlignTextToFramePadding();
            imgui.TextColored(C.text, which[2]);
            local learning = pad.learning == which[1];
            local txt = learning and 'Press...' or pad.combo_text(which[1]);
            dl:AddText({ rx + W * 0.32, ry + (imgui.GetFrameHeight() - lh) / 2 }, u32(learning and theme.NEON2 or C.acc), txt);
            local sw2, cw2 = theme.pill_w('Set'), theme.pill_w('Clear');
            local c1, h1 = theme.pill('##ns_pset_' .. which[1], 'Set', learning, rx + W - sw2 - cw2 - 6, ry);
            if (h1) then tip(learning and 'Click again to stop.' or 'Click, then press one button (or two together) on the controller.\nIt is set a moment after you press; nothing within 8 seconds leaves it as it was.'); end
            if (c1) then if (learning) then pad.cancel(); else pad.learn(which[1]); end end
            local c2, h2 = theme.pill('##ns_pclr_' .. which[1], 'Clear', false, rx + W - cw2, ry);
            if (h2) then tip('No controller shortcut for this.'); end
            if (c2) then pad.clear(which[1]); end
            imgui.SetCursorScreenPos({ rx, ry + math.max(imgui.GetFrameHeight(), theme.pill_h()) + 8 });
            imgui.Dummy({ W, 0 });
        end

    end

    if (fold('Keyboard shortcuts', 'keys')) then
        imgui.PushTextWrapPos(imgui.GetCursorPosX() + W - 8);
        imgui.TextColored(C.muted, 'Click Set, then press a key (Ctrl, Alt or Shift with it if you like). Esc cancels; Backspace clears it. Shortcuts do nothing while you type in the chat.');
        imgui.PopTextWrapPos();
        imgui.Spacing();
        for _, a in ipairs(keys.ACTIONS) do
            local rx, ry = imgui.GetCursorScreenPos();
            local fh = math.max(imgui.GetFrameHeight(), theme.pill_h());
            dl:AddText({ rx, ry + (fh - lh) / 2 }, u32(C.text), a[2]);
            local learning = keys.listen == a[1];
            local cur = keys.text(keys.get(a[1]));
            local txt = learning and 'Press a key...' or (cur or 'Not set');
            dl:AddText({ rx + W * 0.40, ry + (fh - lh) / 2 }, u32(learning and theme.NEON2 or (cur and C.acc or C.muted)), txt);
            local sw2, cw2 = theme.pill_w('Set'), theme.pill_w('Clear');
            local c1, h1 = theme.pill('##ns_kset_' .. a[1], 'Set', learning, rx + W - sw2 - cw2 - 6, ry);
            if (h1) then tip(a[4] .. '\n\n' .. (learning and 'Press the key now (Esc: cancel). Click again to stop.' or 'Click, then press the key for it.')); end
            if (c1) then if (learning) then keys.cancel(); else keys.learn(a[1]); end end
            local c2, h2 = theme.pill('##ns_kclr_' .. a[1], 'Clear', false, rx + W - cw2, ry);
            if (h2) then tip('No key for this.'); end
            if (c2) then keys.clear(a[1]); end
            imgui.SetCursorScreenPos({ rx, ry + fh + 8 });
            imgui.Dummy({ W, 0 });
        end
    end

    if (fold('Commands', 'commands', true)) then
        local colw = 0;
        for _, c in ipairs(COMMANDS) do colw = math.max(colw, tw(c[1])); end
        colw = colw + 14;
        local x0, y0 = imgui.GetCursorScreenPos();
        local yc = y0;
        for _, c in ipairs(COMMANDS) do
            dl:AddText({ x0, yc }, u32(C.acc), c[1]);
            local lines = theme.wrap(c[2], math.max(80, W - colw));
            for k, l in ipairs(lines) do dl:AddText({ x0 + colw, yc + (k - 1) * lh }, u32(C.muted), l); end
            yc = yc + #lines * lh + 3;
        end
        imgui.SetCursorScreenPos({ x0, y0 });
        imgui.Dummy({ W, yc - y0 + 6 });

    end
    theme.ROW_W = row_w;
end

----------------------------------------------------------------------------------------------------
-- Map tab (the minimap, from NeoHelm)
----------------------------------------------------------------------------------------------------
local function hint(s)
    imgui.PushTextWrapPos(imgui.GetCursorPosX() + theme.ROW_W);
    imgui.TextColored(C.muted, theme.safe(s));
    imgui.PopTextWrapPos();
end

local function tab_map(W)
    local row_w = theme.ROW_W;
    theme.ROW_W = W;
    local function yalms(v) return string.format('%d y', v); end

    local fold = function (label, key, closed) return theme.fold(label, key, W, closed); end

    if (fold('Minimap', 'minimap')) then
        theme.row_switch('##ns_mv', 'Show the minimap', 'map_visible', '/nscan map does the same.');
        theme.row_slider('##ns_msc', 'Scale', 'map_scale', 0.5, 2.5, 0.05, pct, 'The whole minimap bigger or smaller:\nthe map, its markers and its text.');
        theme.row_slider('##ns_msz', 'Size', 'map_size', 120, 500, 10, '%d px', 'How much of the screen the map itself takes (before scale).');
        theme.row_slider('##ns_mrg', 'Range', 'map_range', 15, 300, 5, yalms, 'Yalms from the middle to the edge.\nThe mouse wheel over the map zooms too.');
        theme.row_pick('##ns_mgr', 'Backdrop', 'map_ground', minimap.GROUNDS, 'Soft fade, a dark disc, or nothing behind the minimap.');
        if (config.get('map_ground') == 'dark') then theme.row_slider('##ns_mop', 'Darkness', 'map_opacity', 0, 1, 0.05, pct); end
        theme.row_switch('##ns_mrot', 'Turn with you', 'map_rotate', 'Off: north is always up.');
        theme.row_switch('##ns_msq', 'Square map', 'map_square');
        theme.row_switch('##ns_mlk', 'Lock in place', 'map_locked', 'Clicks pass through the map; no dragging, zooming or tooltips.');
    end

    if (fold('Under the minimap', 'mm_text')) then
        theme.row_switch('##ns_mtt', 'Above the map instead', 'map_text_top', 'These lines go above the minimap instead of under it.\nThe map stays where it is; the lines grow upwards from it.');
        theme.row_switch('##ns_mti', 'Zone name', 'map_title');
        theme.row_switch('##ns_mgd', 'Map grid square', 'map_grid', 'Your square on the in-game map\'s grid, e.g. (K-9), under the zone name.');
        theme.row_switch('##ns_mvt', 'Day, time and weather', 'map_vana', 'Vana\'diel\'s day and time, and the weather (once it has\nchanged or you have zoned since loading), under the map.');
        theme.row_switch('##ns_mph', 'Placeholder timers', 'map_ph_timers', 'Tracked placeholders\' respawn countdowns (5 minutes from\ntheir last defeat, then Due), soonest first, up to 4.');
        theme.row_switch('##ns_mtm', 'Time remaining', 'map_timer', 'When an instance or event says in the chat how long you have\n("You have 82 minutes remaining...", "Time remaining: 25 minutes",\n"expelled from Dynamis in..."), a countdown under the map.\nIt goes when you leave that zone.');
        theme.row_switch('##ns_mli', 'Abyssea lights', 'map_lights', 'In Abyssea, your lights as numbers in their colours, between bars:\npearlescent | ebon | golden | silvery | azure | ruby | amber. Exact after the game reads them out (resting\nwith /heal, or the Conflux Surveyor); gains since then are added\nfrom the chat by their strength and marked ~. ? is a light not read out yet.');
        theme.row_switch('##ns_mro', 'Nearest line', 'map_readout', 'Under the map: the nearest tracked mob in view\n(NMs and placeholders first), else the nearest HELM point that is up.');
    end

    if (fold('Minimap markers', 'mm_marks')) then
        theme.row_switch('##ns_mpt', 'Party and alliance', 'map_party', 'Party (blue) and alliance (lavender) members in the zone, on both maps.');
        theme.row_switch('##ns_mnm', 'Names on the minimap', 'minimap_names', 'Names next to party members and tracked mobs.');
    end

    if (fold('Above and below you', 'levels')) then
        theme.row_pick('##ns_lvm', 'On other floors', 'level_mode', { { 'dim', 'Dim them' }, { 'hide', 'Hide them' }, { 'off', 'Show all' } },
            'Tracked mobs and habitats above or below you on the maps (in zones with\nfloors: more than one map - not hills): dimmed with a small up / down\narrow, or left out.\nMobs are judged by where they were last seen up close (wide scan\ndoesn\'t give heights), habitats by the heights their mobs were seen at.');
        if (config.get('level_mode') ~= 'off') then
            theme.row_slider('##ns_lvr', 'Your level', 'level_range', 3, 30, 1, '%d y',
                'How far up or down still counts as your floor (yalms).\nSmaller tells close floors apart; bigger keeps slopes and stairs together.');
        end
    end

    if (fold('Big map', 'bigmap')) then
        local bx, by = imgui.GetCursorScreenPos();
        if (theme.button('##ns_open_bm', 'Open the big map', { w = W, spaced = true, lit = true })) then
            if (panel.on_bigmap) then panel.on_bigmap(); end
        end
        imgui.SetCursorScreenPos({ bx, by + theme.pill_h() + 8 });
        imgui.Dummy({ W, 0 });
        hint(('Also: the button in the minimap\'s corner, /nscan bigmap, or the controller (%s).'):fmt(pad.combo_text('map')));
        theme.row_switch('##ns_bmn', 'Names on the big map', 'bigmap_names', 'Names next to you, party members and tracked mobs.');
        theme.row_switch('##ns_bms', 'Everything the last scan found', 'bigmap_scan', 'Small dots for every mob the last wide scan found.');
        theme.row_switch('##ns_bmh', 'Habitats', 'bigmap_habitat', 'Every mob\'s area faintly, and the one picked in the\nbig map\'s Habitats list strongly.');
    end

    if (fold('Map pictures', 'pictures')) then
        theme.row_pick('##ns_mmax', 'Largest picture', 'map_max', { { 1024, 'Up to 1024' }, { 2048, 'Up to 2048' } },
            'When your map packs have the same map in more than one size, use the biggest\nup to this. Up to 1024 avoids the 2048 pictures, which can come out patchy.\n(Changing it looks through the map packs again: a short pause.)');
        theme.row_switch('##ns_bmf', 'Turn the in-game map over', 'map_flip', 'If the in-game map picture comes out upside down.\n(/nscan map dat shows what was read.)');
        theme.row_switch('##ns_zm', 'Zone map on the minimap', 'zonemap', 'The zone\'s in-game map under the minimap\'s markers\n(the same picture as the big map; your XIPivot HD maps when installed).');
        if (config.get('zonemap')) then
            theme.row_slider('##ns_zmba', 'Map opacity', 'minimap_bg_alpha', 0.2, 1, 0.02, pct);
            local entry = minimap.zmap_info();
            if (entry == nil) then hint('No in-game map for where you are.'); end
        end
    end

    if (fold('HELM points', 'helm')) then
        hint('Tick TRACK on a HELM row in Zone mobs to show that kind on the minimap in that zone, or switch it on here for every zone.');
        for _, ty in ipairs(helm.TYPES) do
            theme.row_switch('##ns_he_' .. ty.key, ty.name .. ' everywhere', 'helm_' .. ty.key, 'Show ' .. ty.name .. 's on the minimap in every zone.');
        end
        theme.row_slider('##ns_obs', 'Sight range', 'obs_range', 20, 60, 1, yalms,
            'Within this distance the client would see a point if it were up,\nso a missing one counts as used.');
        theme.row_switch('##ns_mgo', 'Show points not up', 'map_show_gone');
        theme.row_switch('##ns_mlb', 'Letters by points', 'map_labels', 'H, L, M, E or C next to each point.');
        theme.row_switch('##ns_han', 'Tell me about new points', 'helm_announce');
        hint(('%d point(s) recorded in %s.'):fmt(#helm.points(), game.zone_name(helm.zone)));
    end
    theme.ROW_W = row_w;
end

----------------------------------------------------------------------------------------------------
-- The window
----------------------------------------------------------------------------------------------------
local TABS = {
    { 'map',      'Map',       'The minimap and the big map: size, zone map, HELM points' },
    { 'settings', 'Settings',  'How NeoScan behaves' },
};
local TAB_DRAW = { mobs = tab_mobs, results = tab_results, map = tab_map, settings = tab_settings };

local function scan_bar(W)
    local dl = imgui.GetWindowDrawList();
    local lh = imgui.GetTextLineHeight();
    local x, y = imgui.GetCursorScreenPos();
    local bh = theme.pill_h() + 10;
    local bw = 132;
    local busy = scan.busy;
    local wait = scan.wait();
    local blabel = busy and 'Scanning' or (wait > 0 and ('Wait %ds'):fmt(math.ceil(wait)) or 'Wide scan');
    local clicked, hov = theme.button('##ns_scan', blabel, { w = bw, h = bh, lit = not busy and wait <= 0, spaced = true, disabled = wait > 0 and not busy });
    if (hov) then tip(('Ask the server for a wide scan, as the game\'s own Wide Scan does.\nNeeds a job that has Wide Scan. Once every %d seconds.\nController: %s'):fmt(scan.COOLDOWN, pad.combo_text('scan'))); end
    if (clicked) then scan.request(); end

    -- what the last scan did
    local tx = x + bw + 12;
    local l1, l2;
    if (busy) then
        l1 = ('Scanning...  %d so far'):fmt(scan.count);
    elseif (scan.last_t ~= nil) then
        l1 = ('Last scan %s ago'):fmt(game.ago(os.time() - scan.last_t));
    else
        l1 = 'No scan yet in this zone';
    end
    local z = zd.z();
    local n_ticks = 0;
    for _ in pairs(z.scan) do n_ticks = n_ticks + 1; end
    if (scan.count > 0) then
        l2 = (config.get('filter_game') and scan.filter_on()) and ('%d found, %d shown in game'):fmt(scan.count, scan.shown) or ('%d found'):fmt(scan.count);
    else
        l2 = (config.get('filter_game') and scan.filter_on()) and ('Filter: %d name(s)%s'):fmt(n_ticks,
            (config.get('filter_text') or '') ~= '' and ' + words' or '') or 'No filter: the game shows everything';
    end
    -- (the text stops short of the filter switch; "Filter" sits under the switch)
    local fx = x + W - 52;
    local room = fx - 10 - tx;
    dl:AddText({ tx, y + bh / 2 - lh }, u32(busy and theme.NEON2 or C.text), theme.fit(l1, room));
    dl:AddText({ tx, y + bh / 2 }, u32(C.muted), theme.fit(l2, room));

    -- the filter switch
    imgui.SetCursorScreenPos({ fx, y + (bh - 26) / 2 - 7 });
    local on = config.get('filter_game') == true;
    if (theme.switch('##ns_fsw', on)) then config.set('filter_game', not on); end
    if (imgui.IsItemHovered()) then tip(on and 'The game\'s Wide Scan list is filtered. Click to show everything.'
        or 'The game\'s Wide Scan list shows everything. Click to filter it.'); end
    local fl = 'Filter';
    imgui.SetWindowFontScale(0.85);
    local flw, flh = tw(fl), imgui.GetTextLineHeight();
    dl:AddText({ fx + (52 - flw) / 2, y + (bh - 26) / 2 - 7 + 26 + 1 }, u32(on and C.text or C.muted), fl);
    imgui.SetWindowFontScale(1);

    imgui.SetCursorScreenPos({ x, y + bh + 6 });
    imgui.Dummy({ W, 0 });
end

function panel.draw()
    local vis, by_map = panel.visible();
    if (not vis) then return; end
    local cfg = config.raw();
    local nc, nv = theme.push(tonumber(config.get('bg_opacity')) or 0.94, nil, { 16, 14 });
    local cond = panel._place and ImGuiCond_Always or ImGuiCond_FirstUseEver;
    imgui.SetNextWindowPos({ tonumber(cfg.win_x) or 60, tonumber(cfg.win_y) or 120 }, cond);
    imgui.SetNextWindowSizeConstraints({ 380, 320 }, { 1400, 1600 });
    if (panel._place or not panel._sized) then
        imgui.SetNextWindowSize({ tonumber(cfg.win_w) or 440, tonumber(cfg.win_h) or 600 }, ImGuiCond_Always);
        panel._sized = true;
    end
    panel._place = false;
    local close = false;
    if (imgui.Begin('NeoScan##neoscan', { true }, theme.WIN_FLAGS_RESIZE)) then
        local ok, err = pcall(function ()
            local dl = imgui.GetWindowDrawList();
            local W = math.floor(theme.avail());
            local x0, y0 = imgui.GetCursorScreenPos();
            local tw_, th = theme.title(dl, x0, y0, 'NEOSCAN', 3, 1.3);
            local zn = game.zone_name(zd.zone);
            dl:AddText({ x0 + tw_ + 12, y0 + th - imgui.GetTextLineHeight() - 1 }, u32(C.muted), theme.fit(zn, W - tw_ - 50));
            local c, h = theme.icon_button('##ns_close', x0 + W - 18, y0 + (th - 18) / 2, 'close');
            if (h) then tip(by_map and 'Close (until the map closes)' or 'Close  (/nscan opens it again)'); end
            if (c) then close = true; end
            imgui.SetCursorScreenPos({ x0, y0 });
            imgui.Dummy({ W, th + 2 });


            local tab = config.get('tab');
            if (TAB_DRAW[tab] == nil or tab == 'mobs' or tab == 'results' or tab == 'habitat') then tab = 'settings'; end
            local picked = theme.segmented('##ns_tabs', TABS, tab);
            if (picked and picked ~= tab) then config.set('tab', picked); tab = picked; end

            local _, ah = theme.avail();
            imgui.PushStyleColor(ImGuiCol_ChildBg, { 0, 0, 0, 0 });
            local scrolls = (tab == 'settings' or tab == 'map');
            imgui.BeginChild('##ns_body', { W, math.max(60, ah) }, false, scrolls and 0 or ImGuiWindowFlags_NoScrollbar);
            local iw = math.floor(theme.avail()) - (scrolls and 14 or 0);
            TAB_DRAW[tab](math.max(280, iw));
            imgui.EndChild();
            imgui.PopStyleColor(1);
        end);
        if (not ok) then
            imgui.TextColored(C.bad, 'NeoScan error (see the chat log)');
            if (not panel._err) then panel._err = true; say('panel error: ' .. tostring(err)); end
        end
        theme.remember_pos('win_x', 'win_y');
        local ww, wh = imgui.GetWindowSize();
        if (type(ww) == 'table') then ww, wh = ww.x or ww[1], ww.y or ww[2]; end
        if (type(ww) == 'number' and type(wh) == 'number'
                and (math.abs(ww - (tonumber(cfg.win_w) or 0)) > 0.5 or math.abs(wh - (tonumber(cfg.win_h) or 0)) > 0.5)) then
            cfg.win_w, cfg.win_h = ww, wh;
            panel._dirty = true;
        end
        if (panel._dirty and not imgui.IsMouseDown(0)) then panel._dirty = false; config.save(); end
    end
    imgui.End();
    theme.pop(nc, nv);
    if (close) then
        if (by_map) then panel.dismissed = true; end
        if (config.get('show_panel')) then config.set('show_panel', false); end
    end
end

-- After a reset: put the panel back where the settings say
function panel.replace() panel._place = true; panel.fbuf = nil; end

-- The big map's sidebar draws these (the wide scan bar, the zone's mobs, the scan's results)
panel.draw_scan_bar = function (W) scan_bar(W); end
panel.draw_mobs     = function (W) tab_mobs(W); end
panel.draw_results  = function (W) tab_results(W); end

return panel;
