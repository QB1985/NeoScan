-- keys.lua : keyboard shortcuts for NeoScan's common commands (Settings > Keyboard shortcuts).
-- Read from the game's keyboard (DirectInput scan codes, as YunaUI's own key binding does). A bound key is the
-- shortcut's alone: the game doesn't see it, down to its release. Nothing happens while you're typing (the chat
-- line or a text box).
require('common');
local ffi    = require('ffi');
local imgui  = require('imgui');
local config = require('configs.config');

local keys = {
    listen = nil,       -- the action whose key is being picked (the next key pressed), or nil
    held = nil,         -- the scan code of a shortcut held down now (kept from the game until it's let go)
};

-- The shortcuts: { action, label, the command it runs, a hint }
keys.ACTIONS = {
    { 'bigmap',  'Big map',              '/nscan bigmap',        'Open or close the big map.' },
    { 'scan',    'Wide scan',            '/nscan scan',          'Wide scan now.' },
    { 'minimap', 'Minimap',              '/nscan map',           'Show or hide the minimap.' },
    { 'hunt',    'Nearest',              '/nscan hunt',          'Guide to the nearest tracked target, on or off.' },
    { 'pin',     'Drop a pin',           '/nscan pin',           'Drop a pin where you stand.' },
    { 'guide',   'Stop the guide line',  '/nscan pin guide off', 'Stop guiding (the line on the ground).' },
    { 'compass', 'Compass',              '/nscan compass',       'Show or hide the compass.' },
    { 'marks',   'Markers',              '/nscan marks',         'Markers over tracked mobs on or off.' },
    { 'config',  'Settings',             '/nscan config',        'Open or close the settings window.' },
};

-- Key names by DirectInput scan code
keys.NAME = { [0x01] = 'Esc', [0x0E] = 'Backspace', [0x0F] = 'Tab', [0x1C] = 'Enter', [0x39] = 'Space', [0x29] = '`', [0x0C] = '-', [0x0D] = '=',
    [0x1A] = '[', [0x1B] = ']', [0x2B] = '\\', [0x27] = ';', [0x28] = "'", [0x33] = ',', [0x34] = '.', [0x35] = '/', [0xD2] = 'Insert', [0xD3] = 'Delete',
    [0xC7] = 'Home', [0xCF] = 'End', [0xC9] = 'Page Up', [0xD1] = 'Page Down', [0xC5] = 'Pause', [0x46] = 'Scroll Lock', [0xC8] = 'Up', [0xD0] = 'Down',
    [0xCB] = 'Left', [0xCD] = 'Right', [0x37] = 'Num *', [0x4A] = 'Num -', [0x4E] = 'Num +', [0xB5] = 'Num /', [0x9C] = 'Num Enter', [0x53] = 'Num .',
    [0x52] = 'Num 0', [0x4F] = 'Num 1', [0x50] = 'Num 2', [0x51] = 'Num 3', [0x4B] = 'Num 4', [0x4C] = 'Num 5', [0x4D] = 'Num 6', [0x47] = 'Num 7',
    [0x48] = 'Num 8', [0x49] = 'Num 9', [0x3A] = 'Caps Lock' };
do
    local rows = { { 0x10, 'QWERTYUIOP' }, { 0x1E, 'ASDFGHJKL' }, { 0x2C, 'ZXCVBNM' } };
    for _, r in ipairs(rows) do for i = 1, #r[2] do keys.NAME[r[1] + i - 1] = r[2]:sub(i, i); end end
    for i = 1, 9 do keys.NAME[0x01 + i] = tostring(i); end
    keys.NAME[0x0B] = '0';
    for i = 1, 10 do keys.NAME[0x3A + i] = 'F' .. i; end
    keys.NAME[0x57], keys.NAME[0x58] = 'F11', 'F12';
end

-- Ctrl, Shift, Alt (left and right): never a shortcut's key alone, only held with one
local MOD = { [0x1D] = 'ctrl', [0x9D] = 'ctrl', [0x2A] = 'shift', [0x36] = 'shift', [0x38] = 'alt', [0xB8] = 'alt' };
local down = {};        -- [scan code] = true while held (for Ctrl / Shift / Alt)
local function mods()
    return {
        ctrl = (down[0x1D] or down[0x9D]) and true or nil,
        shift = (down[0x2A] or down[0x36]) and true or nil,
        alt = (down[0x38] or down[0xB8]) and true or nil,
    };
end

-- The saved shortcuts: { [action] = { dik, ctrl, shift, alt } }
local function binds()
    local b = config.get('keybinds');
    if (type(b) ~= 'table') then b = {}; end
    return b;
end

function keys.get(action) return binds()[action]; end

function keys.text(K)
    if (type(K) ~= 'table' or K.dik == nil) then return nil; end
    local t = {};
    if (K.ctrl) then t[#t + 1] = 'Ctrl'; end
    if (K.alt) then t[#t + 1] = 'Alt'; end
    if (K.shift) then t[#t + 1] = 'Shift'; end
    t[#t + 1] = keys.NAME[K.dik] or ('Key %02X'):fmt(K.dik);
    return table.concat(t, ' + ');
end

local function set(action, K)
    local b = {};
    for k, v in pairs(binds()) do b[k] = v; end
    -- (one key, one shortcut: the same key taken from another action)
    if (K ~= nil) then
        for k, v in pairs(b) do
            if (k ~= action and v.dik == K.dik and (v.ctrl == true) == (K.ctrl == true) and (v.alt == true) == (K.alt == true)
                    and (v.shift == true) == (K.shift == true)) then
                b[k] = nil;
            end
        end
    end
    b[action] = K;
    config.set('keybinds', b);
end

function keys.clear(action) set(action, nil); if (keys.listen == action) then keys.listen = nil; end end
function keys.learn(action) keys.listen = action; end
function keys.cancel() keys.listen = nil; end

-- Typing: the game's chat line is open, or a text box (NeoScan's or another addon's) has the keyboard
local function typing()
    local t = false;
    pcall(function () local o = AshitaCore:GetChatManager():IsInputOpen(); t = (o == 0x11 or o == 1); end);
    if (not t) then pcall(function () if (imgui.GetIO().WantTextInput) then t = true; end end); end
    return t;
end

local function run(action)
    for _, a in ipairs(keys.ACTIONS) do
        if (a[1] == action) then
            pcall(function () AshitaCore:GetChatManager():QueueCommand(1, a[3]); end);
            return;
        end
    end
end

-- Each key (key_data): true = keep it from the game
function keys.on_key(k, is_down)
    if (MOD[k]) then down[k] = is_down or nil; return false; end
    -- picking a key: the next one pressed (with any Ctrl / Shift / Alt); Esc stops, Backspace / Delete clears
    if (keys.listen ~= nil) then
        if (not is_down) then return true; end
        local action = keys.listen;
        keys.listen = nil;
        if (k == 0x01) then return true; end
        if (k == 0x0E or k == 0xD3) then set(action, nil); keys.held = k; return true; end
        local m = mods();
        set(action, { dik = k, ctrl = m.ctrl, shift = m.shift, alt = m.alt });
        keys.held = k;
        return true;
    end
    if (not is_down) then
        if (keys.held == k) then keys.held = nil; return true; end
        return false;
    end
    if (keys.held == k) then return true; end                -- (held: once per press)
    if (typing()) then return false; end
    local m = mods();
    for action, K in pairs(binds()) do
        if (type(K) == 'table' and K.dik == k and (K.ctrl == true) == (m.ctrl == true) and (K.alt == true) == (m.alt == true)
                and (K.shift == true) == (m.shift == true)) then
            keys.held = k;
            run(action);
            return true;
        end
    end
    return false;
end

-- The game also reads held keys from the keyboard state: a shortcut's key is hidden there too, down to its release
function keys.on_state(data)
    if (keys.held == nil and keys.listen == nil) then return; end
    local ks = ffi.cast('uint8_t*', data);
    if (keys.held ~= nil) then
        if (ks[keys.held] == 0) then keys.held = nil; else ks[keys.held] = 0; end
    end
end

return keys;
