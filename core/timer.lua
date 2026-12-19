-- timer.lua : "Time remaining" under the minimap, for instances and events that tell you in the chat how
-- long you have. Every such line resets it; it counts down on its own between them, and goes when you
-- leave the zone it was set in (or a minute after it runs out).
--   "You have 82 minutes remaining inside this Incursion."
--   "Time remaining: 25 minutes"            (Limbus, Salvage, Assault...)
--   "You will be expelled from Dynamis in 10 minutes."
--   "Your visitant status will wear off in 30 minutes."   (Abyssea)
--   "You have 3 minutes left."  /  "Time left: 1 minute 30 seconds"
require('common');
local zd = require('core.zonedata');

local timer = {
    ends = nil,     -- os.clock() when it runs out
    what = nil,     -- 'Incursion', 'Dynamis'... or nil
    zone = nil,     -- the zone it was set in
};

local UNITS = { hour = 3600, hours = 3600, hr = 3600, hrs = 3600, minute = 60, minutes = 60, min = 60, mins = 60,
    second = 1, seconds = 1, sec = 1, secs = 1 };

-- "1 hour 20 minutes 5 seconds" (the part after the number words) -> seconds, or nil
local function amount(s)
    local total, any = 0, false;
    for n, u in s:gmatch('(%d+)%s*(%a+)') do
        local k = UNITS[u:lower()];
        if (k ~= nil) then total, any = total + tonumber(n) * k, true; end
    end
    return any and total or nil;
end

-- The words that make a line a time limit (and not, say, a bonus objective's "Expires in")
local CUES = {
    'remaining inside', 'time remaining', 'time left', 'minutes? left', 'seconds? left', 'minutes? remaining',
    'seconds? remaining', 'expelled', 'will be removed', 'will be teleported', 'warped out', 'visitant status',
    'time limit',
};

local CONTEXT = {
    { 'incursion', 'Incursion' }, { 'dynamis', 'Dynamis' }, { 'visitant', 'Abyssea' }, { 'limbus', 'Limbus' },
    { 'salvage', 'Salvage' }, { 'assault', 'Assault' }, { 'nyzul', 'Nyzul Isle' }, { 'einherjar', 'Einherjar' },
    { 'battlefield', 'Battlefield' }, { 'odyssey', 'Odyssey' }, { 'sortie', 'Sortie' },
};

local function clean(s)
    s = s:gsub('[\30\31\127].', ''):gsub('[%z\1-\31]', '');
    return (s:gsub('^%s+', ''):gsub('%s+$', ''));
end

function timer.on_text(e)
    if (e == nil or e.message == nil) then return; end
    for part in e.message:gmatch('[^\r\n\7]+') do
        local s = clean(part);
        local ls = s:lower();
        -- not what people say ("Name : ...", "(Name) ...", "<Name> ..."), not NeoScan's own lines
        if (s ~= '' and not s:find('^%[?%d*%]?<?[%w_]+>? ?:') and not s:find('^%(%a+%)') and not ls:find('neoscan', 1, true)
                and not ls:find('bonus objective', 1, true)) then
            local cue = false;
            for _, c in ipairs(CUES) do if (ls:find(c)) then cue = true; break; end end
            -- an extension ("...extended by 10 minutes", "10 more minutes", "10 minutes added"): added to what's
            -- left, not the new total (nothing to add to: wait for a line that gives the time left)
            local ext = ls:find('extended by', 1, true) or ls:find('extend', 1, true) and ls:find(' by ', 1, true)
                or ls:find('%d+%s*more%s+%a+') or ls:find('added', 1, true) or ls:find('increased by', 1, true)
                or ls:find('gain[s]?%s+%d+%s*min');
            if (ext and (cue or ls:find('extend', 1, true) or ls:find('visitant', 1, true))) then
                local secs = amount(ls:match('by (.*)$') or ls);
                if (secs ~= nil and timer.ends ~= nil and timer.zone == zd.zone) then
                    timer.ends = math.max(timer.ends, os.clock()) + secs;
                end
                cue = false;
            end
            -- a cut ("Time limit has been reduced by 5 minutes." - Nyzul Isle's penalties): taken off what's left
            if (ls:find('reduced by', 1, true)) then
                local secs = amount(ls:match('reduced by (.*)$') or '');
                if (secs ~= nil and timer.ends ~= nil and timer.zone == zd.zone) then timer.ends = timer.ends - secs; end
                cue = false;
            end
            -- Nyzul Isle's start: "You have 30 minutes (Earth time) to complete this mission."
            if (not cue and ls:find('%(earth time%)') and ls:find('to complete', 1, true)) then cue = true; end
            if (cue) then
                local secs = amount(ls);
                if (secs ~= nil) then
                    local what = nil;
                    for _, c in ipairs(CONTEXT) do if (ls:find(c[1], 1, true)) then what = c[2]; break; end end
                    timer.ends = os.clock() + secs;
                    timer.what = what or (timer.zone == zd.zone and timer.what or nil);
                    timer.zone = zd.zone;
                end
            end
        end
    end
end

-- Seconds left (nil when there's no timer)
function timer.left()
    if (timer.ends == nil) then return nil; end
    if (timer.zone ~= zd.zone) then timer.ends, timer.what = nil, nil; return nil; end
    local left = timer.ends - os.clock();
    if (left < -60) then timer.ends, timer.what = nil, nil; return nil; end
    return math.max(0, left);
end

-- "1:23:45" / "23:45"
function timer.text()
    local left = timer.left();
    if (left == nil) then return nil; end
    local t = math.floor(left);
    local h, m, sec = math.floor(t / 3600), math.floor((t % 3600) / 60), t % 60;
    local clock = (h > 0) and ('%d:%02d:%02d'):fmt(h, m, sec) or ('%d:%02d'):fmt(m, sec);
    return ('Time remaining%s: %s'):fmt(timer.what and (' (' .. timer.what .. ')') or '', clock), left;
end

function timer.clear() timer.ends, timer.what = nil, nil; end

return timer;
