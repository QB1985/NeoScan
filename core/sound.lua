-- sound.lua : the spawn chimes. Plays a WAV from memory through winmm (as YunaUI does),
-- so the volume can be scaled without touching the file.
local ffi    = require('ffi');
local config = require('configs.config');

pcall(ffi.cdef, 'int __stdcall PlaySoundA(const char* pszSound, void* hmod, uint32_t fdwSound);');

local sound = { files = {}, keep = nil, last = {} };

local winmm = nil;
pcall(function() winmm = ffi.load('winmm'); end);

local SND_ASYNC, SND_NODEFAULT, SND_MEMORY = 0x0001, 0x0002, 0x0004;
local GAP = 1.5;    -- the same chime no more often than this (several spawns at once)

local NAMES = { nm = 'nm.wav', ph = 'ph.wav' };

local function load(kind)
    if (sound.files[kind] ~= nil) then return sound.files[kind]; end
    local f = io.open(addon.path .. 'sounds\\' .. NAMES[kind], 'rb');
    if (f == nil) then sound.files[kind] = false; return false; end
    local data = f:read('*a');
    f:close();
    sound.files[kind] = data;
    return data;
end

-- kind: 'nm' or 'ph'. force: play even when switched off (the test buttons)
function sound.play(kind, force)
    if (winmm == nil or NAMES[kind] == nil) then return false; end
    if (not force and not config.get('chime_' .. kind)) then return false; end
    local now = os.clock();
    if (not force and sound.last[kind] ~= nil and now - sound.last[kind] < GAP) then return false; end
    sound.last[kind] = now;

    local data = load(kind);
    if (not data or #data <= 44) then return false; end
    local vol = math.max(0, math.min(1, tonumber(config.get('chime_volume')) or 0.8));
    local buf = ffi.new('uint8_t[?]', #data);
    ffi.copy(buf, data, #data);
    if (vol < 0.999) then
        -- 16-bit PCM after the 44 byte header
        local s = ffi.cast('int16_t*', buf + 44);
        local len = #data - 44;
        if (data:sub(37, 40) == 'data') then
            local a, b, c, d = data:byte(41, 44);
            len = math.min(len, a + b * 256 + c * 65536 + d * 16777216);
        end
        for i = 0, math.floor(len / 2) - 1 do
            s[i] = math.floor(s[i] * vol);
        end
    end
    sound.keep = buf;   -- winmm reads it while it plays: keep it alive
    return pcall(winmm.PlaySoundA, ffi.cast('const char*', buf), nil, SND_ASYNC + SND_NODEFAULT + SND_MEMORY);
end

-- Which chime fits a mob: NM beats placeholder
function sound.for_mob(nm, ph)
    if (nm) then return sound.play('nm'); end
    if (ph) then return sound.play('ph'); end
    return false;
end

return sound;
