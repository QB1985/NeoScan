-- pad.lua : controller shortcuts (XInput, through Ashita's xinput_button event as ubermap uses it)
--
-- Two shortcuts, each one button or two held together, set in Settings with "Set":
--   big map  - open / close the big map          (not set to begin with)
--   scan     - wide scan                         (L3 + R3 to begin with; once every 10 seconds)
-- The press that completes a shortcut is kept from the game. While the big map is open:
--   right stick - moves a crosshair over the map (the controller's mouse pointer)
--   A           - at the crosshair: a pin there, or guide to the pin / party member / incursion point under it
--   X           - at the crosshair: its options (as a right click); in the mob list, a row's menu
--   D-pad       - up / down zoom in / out (round the crosshair); in lists and menus it moves.  The crosshair
--                 pushed against the map's edge pans it.
--   LB / RB     - the row of toggles over the map / the mob list beside it;  Y re-centres;  B backs out / closes
-- All kept from the game (the right stick doesn't reach it while the map is open; the triggers are left alone).
local chat   = require('chat');
local ffi    = require('ffi');
local config = require('configs.config');

-- XINPUT_STATE (own names, so another addon's cdef of the same struct doesn't clash)
pcall(ffi.cdef, [[
    typedef struct { uint16_t wButtons; uint8_t bLeftTrigger; uint8_t bRightTrigger;
                     int16_t sThumbLX; int16_t sThumbLY; int16_t sThumbRX; int16_t sThumbRY; } neoscan_xpad_t;
    typedef struct { uint32_t dwPacketNumber; neoscan_xpad_t Gamepad; } neoscan_xstate_t;
    uint32_t __stdcall XInputGetState(uint32_t dwUserIndex, neoscan_xstate_t* pState);
    int __stdcall SetEnvironmentVariableA(const char* lpName, const char* lpValue);
]]);

-- The controller asked directly (XInputGetState): other addons (a macro bar) may hide the triggers in
-- what the game's read passes on, so the triggers are read here, as the pad has them
local XIN, XST = nil, nil;
for _, dll in ipairs({ 'xinput1_4', 'xinput1_3', 'xinput9_1_0' }) do
    local ok, x = pcall(ffi.load, dll);
    if (ok and x ~= nil) then XIN = x; break; end
end
pcall(function () XST = ffi.new('neoscan_xstate_t'); end);

local pad = {
    held     = {},       -- button index -> true while down
    learning = nil,      -- 'map' or 'scan' while waiting for a shortcut
    got      = {},       -- buttons pressed while learning
    on_map   = nil,      -- set by neoscan.lua
    on_scan  = nil,
    bigmap   = nil,      -- the big map module (for its keys while open)
};

pad.NAMES = {
    [0] = 'D-pad up', [1] = 'D-pad down', [2] = 'D-pad left', [3] = 'D-pad right',
    [4] = 'Start', [5] = 'Back', [6] = 'L3', [7] = 'R3', [8] = 'LB', [9] = 'RB',
    [12] = 'A', [13] = 'B', [14] = 'X', [15] = 'Y', [16] = 'LT', [17] = 'RT',
};

-- The triggers, as Ashita reports them among the buttons (macro-bar addons like YunaUI listen to these)
local TRIGGERS = { [16] = 'l', [17] = 'r' };

local function say(s) print(chat.header('NeoScan'):append(chat.message(s))); end

function pad.name(b) return pad.NAMES[b] or ('Button ' .. tostring(b)); end

-- "L3 + R3", "Back", or "Not set"
function pad.combo_text(which)
    local a, b = tonumber(config.get('pad_' .. which .. '1')) or -1, tonumber(config.get('pad_' .. which .. '2')) or -1;
    if (a < 0) then return 'Not set'; end
    if (b < 0) then return pad.name(a); end
    return pad.name(a) .. ' + ' .. pad.name(b);
end

-- Setting a shortcut: the buttons pressed are collected, and the shortcut is set a moment after the
-- last press (or when they are all let go). Nothing pressed within 8 seconds: nothing changes.
local LEARN_SETTLE  = 0.6;
local LEARN_TIMEOUT = 8;

function pad.learn(which)
    pad.learning, pad.got = which, {};
    pad.learn_t, pad.learn_last = os.clock(), nil;
    say(('Press the button (or two buttons together) for %s...  (/nscan pad cancel to stop)'):fmt(which == 'map' and 'the big map' or 'wide scan'));
end

function pad.cancel()
    if (pad.learning ~= nil) then say('Controller shortcut not changed.'); end
    pad.learning, pad.got, pad.learn_last = nil, {}, nil;
    pad.held = {};
end

local function finish_learning()
    local w = pad.learning;
    config.set('pad_' .. w .. '1', pad.got[1]);
    config.set('pad_' .. w .. '2', pad.got[2] or -1);
    pad.learning, pad.got, pad.learn_last = nil, {}, nil;
    say(('%s: %s'):fmt(w == 'map' and 'Big map' or 'Wide scan', pad.combo_text(w)));
end

-- The big map open: told to the whole game process (NEOSCAN_BIGMAP=1), so another addon (YunaUI's macro
-- bar) can leave the controller's triggers to it
local told = nil;
local function tell_open(on)
    if (told == on) then return; end
    told = on;
    pcall(function () ffi.C.SetEnvironmentVariableA('NEOSCAN_BIGMAP', on and '1' or nil); end);
end

-- Once a frame
function pad.tick()
    local bm = pad.bigmap;
    -- (the triggers aren't the big map's any more: macro bars keep them, so NEOSCAN_BIGMAP isn't raised)
    tell_open(false);
    if (pad.learning == nil) then return; end
    local now = os.clock();
    if (#pad.got > 0 and pad.learn_last ~= nil and now - pad.learn_last >= LEARN_SETTLE) then
        finish_learning();
    elseif (#pad.got == 0 and now - (pad.learn_t or now) > LEARN_TIMEOUT) then
        pad.cancel();
    end
end

function pad.clear(which)
    config.set('pad_' .. which .. '1', -1);
    config.set('pad_' .. which .. '2', -1);
end

-- Did this press complete the shortcut?
local function fires(which, b)
    local a, c = tonumber(config.get('pad_' .. which .. '1')) or -1, tonumber(config.get('pad_' .. which .. '2')) or -1;
    if (a < 0) then return false; end
    if (c < 0) then return b == a; end
    return (b == a and pad.held[c]) or (b == c and pad.held[a]);
end

-- (LB: the map, RB: the mob list beside it; A ticks, X opens a row's menu, B backs out, Y re-centres)
local BIGMAP_KEYS = { [8] = 'lb', [9] = 'rb', [12] = 'a', [13] = 'b', [14] = 'x', [15] = 'y' };

-- The xinput_button event
function pad.on_button(e)
    local b = e.button;
    -- Ashita sends 1 for a press; anything else is a release (as ubermap reads it). (A trigger may come
    -- with how far it's pulled: anything above 0 is down.)
    local down = (e.state == 1) or (e.state == true) or (TRIGGERS[b] ~= nil and type(e.state) == 'number' and e.state > 0);
    if (pad.debug) then say(('button %s (%s) state %s'):fmt(tostring(b), pad.name(b), tostring(e.state))); end
    if (type(b) ~= 'number') then return; end
    pad.held[b] = down or nil;

    -- setting a shortcut: up to two buttons; set a moment after the last press
    if (pad.learning ~= nil) then
        if (down) then
            local dup = false;
            for _, g in ipairs(pad.got) do if (g == b) then dup = true; end end
            if (not dup and #pad.got < 2) then pad.got[#pad.got + 1] = b; end
            pad.learn_last = os.clock();
        elseif (#pad.got > 0 and next(pad.held) == nil) then
            finish_learning();
        end
        e.blocked = true;
        return;
    end

    if (down and config.get('pad_on')) then
        if (fires('map', b)) then
            if (pad.on_map) then pad.on_map(); end
            e.blocked = true;
            return;
        end
        if (fires('scan', b)) then
            if (pad.on_scan) then pad.on_scan(); end
            e.blocked = true;
            return;
        end
    end

    -- the big map's own buttons while it is open
    local bm = pad.bigmap;
    -- the triggers zoom it (and are kept from the game and from macro bars while it's open)
    if (TRIGGERS[b] ~= nil) then return; end       -- (the triggers aren't the big map's: left to the game and macro bars)
    if (bm ~= nil and bm.open and config.get('pad_on')) then
        if (b <= 3) then
            -- the D-pad: held for panning the map; the big map turns presses into moves in the list
            if (down and not bm.held[b]) then bm.held[b] = os.clock(); bm.dpad_press(b); elseif (not down) then bm.held[b] = nil; end
            e.blocked = true;
            return;
        end
        local act = BIGMAP_KEYS[b];
        if (act ~= nil) then
            if (down) then bm.input(act);
            elseif (act == 'a') then bm.input('a_up'); end      -- (A held on a pin picks it up: letting go puts it down)
            e.blocked = true;
        end
    elseif (bm ~= nil) then
        bm.held[0], bm.held[1], bm.held[2], bm.held[3] = nil, nil, nil, nil;
    end
end

-- The xinput_state event: while the big map is open the right stick moves its crosshair and the
-- triggers zoom; the game gets neither then (the camera stays put, the trigger macros don't open)
local DEAD, TDEAD = 7000, 30;
local function axis(v)
    if (v > DEAD) then return (v - DEAD) / (32767 - DEAD); end
    if (v < -DEAD) then return (v + DEAD) / (32768 - DEAD); end
    return 0;
end
local function trig(t) return (t > TDEAD) and ((t - TDEAD) / (255 - TDEAD)) or 0; end
function pad.on_state(e)
    local bm = pad.bigmap;
    if (bm == nil) then return; end
    if (not bm.open or not config.get('pad_on') or e.state == nil) then
        bm.stick_x, bm.stick_y, bm.trig_l, bm.trig_r = 0, 0, 0, 0;
        return;
    end
    local st = ffi.cast('neoscan_xstate_t*', e.state);
    bm.stick_x, bm.stick_y = axis(st.Gamepad.sThumbRX), axis(st.Gamepad.sThumbRY);
    bm.trig_l, bm.trig_r = trig(st.Gamepad.bLeftTrigger), trig(st.Gamepad.bRightTrigger);
    if (e.state_modified ~= nil) then
        local m = ffi.cast('neoscan_xstate_t*', e.state_modified);
        m.Gamepad.sThumbRX = 0;
        m.Gamepad.sThumbRY = 0;
    end
end

return pad;
