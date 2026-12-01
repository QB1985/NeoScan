-- regime.lua : training regimes from a Field Manual or a Grounds Tome (Fields / Grounds of Valor).
-- Everything comes from the chat, the way the book prints it:
--   picking a page lists it:      "4 Beach Bunny."  "6 members of the mandragora family."
--   taking it:                    "New training regime registered!"
--   reviewing it:                 "0/4 Carrion Crows."  ...  "Training area: East Sarutabaruta."  "End of list."
--   a kill that counts:           "You defeated a designated target. (Progress: 1/4)"
--   done:                         "You have successfully completed the training regime."  (then the rewards)
--   repeating:                    "Your current training regime will begin anew!"
--   cancelled:                    "Training regime canceled."
-- The targets are ticked (track & scan) in the training area while the regime lasts, and unticked after.
-- Saved in config\addons\neoscan\regime.lua.
require('common');
local config = require('configs.config');
local zd     = require('core.zonedata');
local game   = require('core.game');

local reg = {
    R = nil,            -- the regime (see blank())
    pending = nil,      -- the last page the book listed: { { raw, total, family }, ... }
    rev = 0,
};

reg.say = function (msg) print('[NeoScan] ' .. msg); end    -- (neoscan.lua gives its own)

local function blank()
    return {
        status   = 'none',  -- 'active', 'done' (finished, not repeating), 'canceled', 'none'
        kind     = nil,     -- 'Field Manual' or 'Grounds Tome'
        area     = nil,     -- the training area's zone id
        area_name = nil,
        targets  = {},      -- { raw = 'Carrion Crows', total = 4, count = 0, family = 'mandragora' or nil, learned = { name = true } }
        started  = nil,
        clears   = 0,       -- times completed since it was registered
        rewards  = nil,     -- the last completion's: { at = os.time(), list = { { what = 'exp', n = 450, text = '...' }, ... } }
        added    = {},      -- names NeoScan ticked for it: [name] = true
        refused  = {},      -- names you unticked yourself while it lasted: left alone
        paused   = {},      -- names unticked because their quota is met: ticked again when the regime resets
    };
end

----------------------------------------------------------------------------------------------------
-- Saving
----------------------------------------------------------------------------------------------------
local function file() return zd.root() .. 'regime.lua'; end
local dirty, last_save = false, 0;

function reg.load()
    if (reg.R ~= nil) then return reg.R; end
    local ok, res = pcall(function () return loadfile(file())(); end);
    reg.R = blank();
    if (ok and type(res) == 'table') then
        for k, v in pairs(res) do reg.R[k] = v; end
    end
    -- (lists kept by 1.11.3 and older ran on into the loot after: keep the rewards' own lines)
    local rw = reg.R.rewards;
    if (rw ~= nil and type(rw.list) == 'table') then
        for i, r in ipairs(rw.list) do
            if (r.n == nil and not tostring(r.text or ''):lower():find('effect of', 1, true)) then
                for j = #rw.list, i, -1 do table.remove(rw.list, j); end
                break;
            end
        end
    end
    return reg.R;
end

local function changed()
    dirty = true;
    reg.rev = reg.rev + 1;
end

local function save()
    zd.write_file(file(), '-- NeoScan: the training regime you are on\n', reg.R);
    dirty = false;
    last_save = os.clock();
end

----------------------------------------------------------------------------------------------------
-- Names: what the book writes ("Carrion Crows", "members of the bat family") -> the zone's mob names
----------------------------------------------------------------------------------------------------
-- Families, by words in their members' names (a member's name has one of these as a whole word)
reg.FAMILIES = {
    antica = { 'antica' },               bat = { 'bat', 'bats' },
    bee = { 'bee', 'wasp', 'hornet', 'stinger', 'yellowjacket', 'bumblebee' },
    beetle = { 'beetle', 'scarab' },     bomb = { 'bomb', 'grenade', 'djinn', 'explosure', 'cluster' },
    crab = { 'crab', 'snipper', 'cutter', 'ironshell', 'claw', 'crabs' },
    crawler = { 'crawler', 'caterpillar', 'eruca', 'larva' },
    demon = { 'demon' },                 doll = { 'doll', 'groundskeeper' },
    elemental = { 'elemental' },
    ['evil weapon'] = { 'weapon', 'sword', 'dagger', 'sabre', 'rapier', 'claymore', 'lance', 'blade' },
    ghost = { 'ghost', 'phantom', 'specter', 'spectre', 'wraith', 'apparition', 'poltergeist', 'spirit' },
    ghoul = { 'ghoul', 'ghast' },        gigas = { 'gigas', 'giant' },
    goblin = { 'goblin', 'moblin', 'bugbear' },  golem = { 'golem' },
    hound = { 'hound', 'jackal', 'dog' },        leech = { 'leech', 'bloodsucker' },
    lizard = { 'lizard', 'eft' },        mandragora = { 'mandragora', 'korrigan', 'pygmaioi', 'lycopodium', 'sprout', 'mandrake' },
    orc = { 'orc', 'orcish' },           pugil = { 'pugil', 'jagil' },
    quadav = { 'quadav' },               rabbit = { 'rabbit', 'bunny', 'hare', 'lapinion' },
    sabotender = { 'sabotender', 'cactuar' },    sahagin = { 'sahagin' },
    shadow = { 'shadow', 'stalker', 'fallen' },  sheep = { 'sheep', 'ram' },
    skeleton = { 'skeleton', 'bones', 'skull', 'bone' },
    slime = { 'slime', 'clot', 'ooze', 'jelly', 'pudding' },
    spider = { 'spider', 'recluse', 'tarantula' },  tonberry = { 'tonberry' },
    worm = { 'worm', 'helminth' },       yagudo = { 'yagudo' },
};

-- "Carrion Crows" -> the forms a mob name could have
local function singulars(s)
    local l = s:lower();
    local out = { l };
    local function add(v) if (v ~= l) then out[#out + 1] = v; end end
    add((l:gsub('ies$', 'y')));
    add((l:gsub('ves$', 'f')));
    add((l:gsub('men$', 'man')));
    add((l:gsub('es$', '')));
    add((l:gsub('s$', '')));
    return out;
end

local function has_word(name, w)
    local l = ' ' .. name:lower():gsub('[^%a]', ' ') .. ' ';
    return l:find(' ' .. w .. ' ', 1, true) ~= nil;
end

-- The zone's monster names (you have to be in it)
local function zone_names()
    local out = {};
    local ok, rows = pcall(zd.rows, 'mobs');
    if (ok and rows ~= nil) then for _, r in ipairs(rows) do if (r.mob ~= false) then out[#out + 1] = r.name; end end end
    return out;
end

-- One target's names in this zone
function reg.names_for(t, names)
    names = names or zone_names();
    local out, have = {}, {};
    local function put(n) if (not have[n]) then have[n] = true; out[#out + 1] = n; end end
    for n, _ in pairs(t.learned or {}) do put(n); end
    if (t.family ~= nil) then
        local words = reg.FAMILIES[t.family] or {};
        local fw = singulars(t.family);
        for _, n in ipairs(names) do
            local hit = false;
            for _, w in ipairs(words) do if (has_word(n, w)) then hit = true; break; end end
            if (not hit) then for _, w in ipairs(fw) do if (has_word(n, w)) then hit = true; break; end end end
            if (hit) then put(n); end
        end
    else
        local forms = singulars(t.raw);
        local found = false;
        for _, n in ipairs(names) do
            local ln = n:lower();
            for _, f in ipairs(forms) do if (ln == f) then put(n); found = true; break; end end
        end
        if (not found) then
            -- not in the list (yet): the book's name, made singular when there's more than one
            local guess = t.raw;
            if ((t.total or 1) > 1) then
                guess = guess:gsub('ies$', 'y');
                if (guess == t.raw) then guess = guess:gsub('([^s])s$', '%1'); end
            end
            put(guess);
        end
    end
    return out;
end

----------------------------------------------------------------------------------------------------
-- Ticking the targets in the training area
----------------------------------------------------------------------------------------------------
local applied = nil;

function reg.untick()
    local R = reg.load();
    if (R.area ~= nil) then
        local z = zd.z(R.area);
        for n, _ in pairs(R.added) do z.track[n] = nil; z.scan[n] = nil; end
        zd.touch();
    end
    R.added, R.refused, R.paused = {}, {}, {};
    applied = nil;
    changed();
end

-- (run now and then: ticks what's missing, notices what you unticked)
local function apply()
    local R = reg.load();
    if (R.status ~= 'active' or R.area == nil or zd.zone ~= R.area or config.get('reg_track') == false) then return; end
    if (reg.finished) then return; end          -- (just completed: wait for "begin anew" or the end)
    R.paused = R.paused or {};
    local names = zone_names();
    local key = ('%d:%d:%d'):fmt(zd.zone, reg.rev, #names);
    -- what you unticked yourself stays unticked
    for n, _ in pairs(R.added) do
        if (not zd.is_track(n)) then R.added[n] = nil; R.refused[n] = true; dirty = true; end
    end
    if (key == applied) then return; end
    applied = key;
    -- names still wanted (a target short of its quota), and names whose every target is done
    local want, met = {}, {};
    for _, t in ipairs(R.targets) do
        local done = (t.count or 0) >= (t.total or 0);
        for _, n in ipairs(reg.names_for(t, names)) do
            if (done) then met[n] = true; else want[n] = true; end
        end
    end
    -- quota met: untick (yours too), to be ticked again when the regime resets
    for n, _ in pairs(met) do
        if (not want[n] and zd.is_track(n)) then
            zd.set_track(n, false);
            zd.set_scan(n, false);
            R.added[n] = nil;
            R.paused[n] = true;
            dirty = true;
        end
    end
    for n, _ in pairs(want) do
        if (not zd.is_track(n) and (R.paused[n] or not R.refused[n])) then
            zd.set_track(n, true);
            zd.set_scan(n, true);
            R.added[n] = true;
            R.paused[n] = nil;
            dirty = true;
        end
    end
end

function reg.tick()
    local R = reg.load();
    pcall(reg.watch_buffs);
    -- the rewards come just after "completed"; when no "begin anew" follows, it's over
    if (reg.reward_until ~= nil and os.clock() > reg.reward_until) then
        reg.reward_until = nil;
        if (R.status == 'active' and reg.finished) then
            R.status = 'done';
            reg.untick();
            local got = reg.reward_text();
            reg.say('Training regime complete' .. ((got ~= '') and (': ' .. got) or '.'));
        end
        reg.finished = false;
        changed();
    end
    pcall(apply);
    if (dirty and os.clock() - last_save > 2) then save(); end
end

----------------------------------------------------------------------------------------------------
-- The chat
----------------------------------------------------------------------------------------------------
local function clean(s)
    s = s:gsub('[\30\31\127].', ''):gsub('[%z\1-\31]', '');
    return (s:gsub('^%s+', ''):gsub('%s+$', ''));
end

local function log_line(s)
    if (config.get('reg_log') == false) then return; end
    local f = io.open(zd.root() .. 'regime_chat.txt', 'a');
    if (f ~= nil) then f:write(os.date('%Y-%m-%d %H:%M:%S  '), s, '\n'); f:close(); end
end

-- A Field Manual or Grounds Tome close by: its name, or nil
local function book_near()
    local best = nil;
    pcall(function ()
        local ent = AshitaCore:GetMemoryManager():GetEntity();
        local pe = GetPlayerEntity();
        if (pe == nil) then return; end
        local px, py = pe.Movement.LocalPosition.X, pe.Movement.LocalPosition.Y;
        for i = 0, 2303 do
            if (bit.band(ent:GetRenderFlags0(i), 0x200) == 0x200) then
                local n = zd.clean(ent:GetName(i));
                if (n == 'Field Manual' or n == 'Grounds Tome') then
                    local d = (ent:GetLocalPositionX(i) - px) ^ 2 + (ent:GetLocalPositionY(i) - py) ^ 2;
                    if (d < 15 * 15) then best = n; return; end
                end
            end
        end
    end);
    return best;
end

local function target_of(raw, total, count)
    local fam = raw:lower():match('members? of the (.-) family');
    return { raw = fam and ('Members of the ' .. fam .. ' family') or raw, total = total, count = count or 0, family = fam, learned = {} };
end

local function zone_by_name(name)
    local l = name:lower();
    for z = 0, 300 do
        local n = game.zone_name(z);
        if (n ~= nil and n:lower() == l) then return z; end
    end
    return nil;
end

local function start(list, book)
    local R = reg.load();
    reg.untick();
    local keep = R.rewards;
    reg.R = blank();
    R = reg.R;
    R.status, R.kind, R.started, R.rewards = 'active', book or R.kind, os.time(), keep;
    R.area, R.area_name = zd.zone, game.zone_name(zd.zone);
    for _, t in ipairs(list) do R.targets[#R.targets + 1] = t; end
    changed();
    local parts = {};
    for _, t in ipairs(R.targets) do parts[#parts + 1] = ('%d %s'):fmt(t.total, t.raw); end
    reg.say(('Training regime: %s. Ticked for you in %s.'):fmt(table.concat(parts, ', '), R.area_name));
end

-- The rewards' words
local REWARDS = {
    { 'exp',   'gains? ([%d,]+) experience points?' },
    { 'exp',   'gains? ([%d,]+) exp%f[%A]' },
    { 'cp',    'gains? ([%d,]+) capacity points?' },
    { 'lp',    'gains? ([%d,]+) limit points?' },
    { 'gil',   'obtains? ([%d,]+) gil' },
    { 'gil',   'receives? ([%d,]+) gil' },
    { 'tabs',  'obtains? ([%d,]+) tabs' },
    { 'tabs',  'receives? ([%d,]+) tabs' },
    { 'conq',  'obtains? ([%d,]+) conquest points?' },
    { 'conq',  'receives? ([%d,]+) conquest points?' },
};
reg.REWARD_NAMES = { exp = 'EXP', cp = 'CP', lp = 'LP', gil = 'gil', tabs = 'tabs', conq = 'conquest points' };
reg.REWARD_ORDER = { 'exp', 'cp', 'lp', 'gil', 'tabs', 'conq' };

-- This session's totals (since NeoScan was loaded, or since you reset them)
reg.session = { since = os.time(), clears = 0, sum = {} };
function reg.reset_session() reg.session = { since = os.time(), clears = 0, sum = {} }; end

-- Prowess gained in the zone you're in (cleared when you change zones): { zone, list = { { text, t } } }
reg.prowess = { zone = nil, list = {} };
local function add_prowess(text)
    local P = reg.prowess;
    if (P.zone ~= zd.zone) then reg.prowess = { zone = zd.zone, list = {} }; P = reg.prowess; end
    for _, p in ipairs(P.list) do if (p.text == text) then p.t, p.n = os.time(), (p.n or 1) + 1; return; end end
    P.list[#P.list + 1] = { text = text, t = os.time(), n = 1 };
end

-- The last few lines, for the log around a completion (to see how a server words its rewards)
local recent = {};
local function remember(s)
    recent[#recent + 1] = { s = s, t = os.clock() };
    if (#recent > 8) then table.remove(recent, 1); end
end

function reg.reward_text()
    local R = reg.load();
    if (R.rewards == nil) then return ''; end
    local out = {};
    for _, r in ipairs(R.rewards.list or {}) do
        if (r.n ~= nil) then out[#out + 1] = ('%d %s'):fmt(r.n, reg.REWARD_NAMES[r.what] or r.what);
        else out[#out + 1] = r.text; end
    end
    return table.concat(out, ', ');
end

local function on_line(s, ctx)
    local R = reg.load();
    local ls = s:lower();

    -- a page the book lists: "4 Beach Bunny." (only at a book)
    local n, what = s:match('^(%d+) (.+)%.$');
    if (n ~= nil and ctx:book()) then
        if (not ctx.opts) then ctx.opts = true; reg.pending = {}; end
        reg.pending[#reg.pending + 1] = target_of(what, tonumber(n), 0);
        reg.pending_book = ctx:book();
        log_line(s);
        return;
    end
    -- the review: "0/4 Carrion Crows."  "Training area: East Sarutabaruta."  "End of list."
    local a, b, what2 = s:match('^(%d+)/(%d+) (.+)%.$');
    if (a ~= nil and ctx:book()) then
        if (not ctx.rev) then ctx.rev = true; reg.review = {}; end
        reg.review[#reg.review + 1] = target_of(what2, tonumber(b), tonumber(a));
        log_line(s);
        return;
    end
    local area = s:match('^Training area: (.+)%.$');
    if (area ~= nil) then
        reg.review_area = area;
        log_line(s);
        return;
    end
    if (ls:find('end of list', 1, true) and reg.review ~= nil) then
        log_line(s);
        -- the review is what the server has: take it (the same regime keeps its counts and rewards)
        local same = (R.status == 'active' and #R.targets == #reg.review);
        if (same) then
            for i, t in ipairs(reg.review) do if (R.targets[i].raw:lower() ~= t.raw:lower() or R.targets[i].total ~= t.total) then same = false; end end
        end
        if (not same) then start(reg.review, ctx:book()); R = reg.R; end
        for i, t in ipairs(reg.review) do R.targets[i].count = t.count; end
        if (reg.review_area ~= nil) then
            R.area_name = reg.review_area;
            R.area = zone_by_name(reg.review_area) or R.area;
        end
        R.status = 'active';
        reg.review, reg.review_area = nil, nil;
        applied = nil;
        changed();
        return;
    end

    if (ls:find('new training regime registered', 1, true)) then
        log_line(s);
        if (reg.pending ~= nil and #reg.pending > 0) then
            start(reg.pending, reg.pending_book or ctx:book());
        else
            reg.say('New training regime: review it at the book ("Review training regime") so NeoScan can read its targets.');
        end
        reg.pending = nil;
        return;
    end
    if (ls:find('^training regime cancel')) then
        log_line(s);
        if (R.status == 'active') then
            R.status = 'canceled';
            reg.untick();
            changed();
        end
        return;
    end

    -- kills: "Tenzen defeats the Beach Bunny."
    local killed = s:match('defeats the (.-)%.$') or s:match('defeats (.-)%.$');
    if (killed ~= nil) then reg.last_kill = { name = killed, t = os.clock() }; end

    -- "You defeated a designated target. (Progress: 1/4)"
    local pa, pb = s:match('designated target%.?%s*%(Progress: (%d+)/(%d+)%)');
    if (pa ~= nil and R.status == 'active') then
        log_line(s);
        pa, pb = tonumber(pa), tonumber(pb);
        local lk = (reg.last_kill ~= nil and os.clock() - reg.last_kill.t < 20) and reg.last_kill.name or nil;
        local hit = nil;
        if (lk ~= nil) then
            local names = (zd.zone == R.area) and zone_names() or nil;
            for _, t in ipairs(R.targets) do
                if (t.total == pb) then
                    for _, nm in ipairs(reg.names_for(t, names)) do if (nm:lower() == lk:lower()) then hit = t; break; end end
                end
                if (hit) then break; end
            end
        end
        if (hit == nil) then for _, t in ipairs(R.targets) do if (t.total == pb and t.count == pa - 1) then hit = t; break; end end end
        if (hit == nil) then for _, t in ipairs(R.targets) do if (t.total == pb) then hit = t; break; end end end
        if (hit ~= nil) then
            hit.count = pa;
            -- a family's member that counted: tick it from now on
            if (lk ~= nil and hit.family ~= nil) then
                hit.learned = hit.learned or {};
                if (not hit.learned[lk]) then hit.learned[lk] = true; applied = nil; end
            end
        end
        changed();
        return;
    end

    if (ls:find('successfully completed the training regime', 1, true)) then
        -- (the lines just before it go in the log too: to see how this server words its rewards)
        for _, r in ipairs(recent) do
            if (os.clock() - r.t < 3 and r.s ~= s) then log_line('  (before) ' .. r.s); end
        end
        log_line(s);
        R.clears = (R.clears or 0) + 1;
        R.rewards = { at = os.time(), list = {} };
        for _, t in ipairs(R.targets) do t.count = 0; end
        reg.reward_until = os.clock() + 8;
        reg.capture_until = os.clock() + 8;
        reg.finished = true;
        reg.collecting = true;
        reg.got = {};
        reg.session.clears = reg.session.clears + 1;
        changed();
        return;
    end
    if (ls:find('will begin anew', 1, true) or ls:find('begin anew', 1, true)) then
        log_line(s);
        reg.finished = false;
        -- (rewards can still follow this line: still listening)
        if (R.status ~= 'active' and #R.targets > 0) then R.status = 'active'; applied = nil; end
        for _, t in ipairs(R.targets) do t.count = 0; end
        changed();
        return;
    end

    -- the rewards: the lines right after "completed" (gil, tabs, EXP...), before or after "begin anew".
    -- One of each kind; the first other line ends them (what follows is the kill's own EXP and loot).
    local in_window = reg.reward_until ~= nil and os.clock() <= reg.reward_until;
    if (reg.collecting and in_window and R.rewards ~= nil) then
        local list = R.rewards.list;
        for _, rw in ipairs(REWARDS) do
            local v = ls:match(rw[2]);
            if (v ~= nil) then
                if (reg.got[rw[1]]) then reg.collecting = false; return; end     -- (a second EXP: the kill's own)
                reg.got[rw[1]] = true;
                local n = tonumber((v:gsub(',', '')));
                local tot = ls:match('total:?%s*([%d,]+)');
                list[#list + 1] = { what = rw[1], n = n, total = tot and tonumber((tot:gsub(',', ''))) or nil, text = s };
                reg.session.sum[rw[1]] = (reg.session.sum[rw[1]] or 0) + (n or 0);
                changed();
                return;
            end
        end
        -- a bonus effect from the regime (Prowess and the like)
        if (ls:find('prowess', 1, true) or (ls:find('effect of', 1, true) and not ls:find('wears off', 1, true))) then
            list[#list + 1] = { what = 'other', text = (s:gsub('%.$', '')) };
            changed();
            return;
        end
        reg.collecting = false;
    end
end

function reg.on_text(e)
    if (e == nil or e.message == nil) then return; end
    local raw = e.message;
    if (raw:lower():find('neoscan', 1, true)) then return; end
    -- one message can hold many lines (the book's lists come as one, broken by \7)
    -- (the book is looked for once, and only when a line could be one of its lists)
    local ctx = { book = function (c) if (c.bk == nil) then c.bk = book_near() or false; end return c.bk or nil; end };
    for part in raw:gmatch('[^\r\n\7]+') do
        local s = clean(part);
        if (s ~= '') then
            local ls = s:lower();
            -- Prowess, whenever it comes (Grounds of Valor gives it in its dungeons)
            if (ls:find('prowess', 1, true) and not ls:find('wears off', 1, true)) then
                add_prowess((s:gsub('%.$', '')));
                log_line(s);
            end
            -- every line for a few seconds after a completion goes in the log
            local cap = reg.capture_until ~= nil and os.clock() <= reg.capture_until;
            on_line(s, ctx);
            if (cap and not ls:find('training regime', 1, true) and not ls:find('prowess', 1, true)) then log_line('  (after) ' .. s); end
            remember(s);
        end
    end
end

-- Prowess shown as an effect on you (named Prowess), in case the server doesn't say so in the chat
local prow_t = 0;
function reg.watch_buffs()
    if (os.clock() - prow_t < 2) then return; end
    prow_t = os.clock();
    local ok, buffs = pcall(function () return AshitaCore:GetMemoryManager():GetPlayer():GetBuffs(); end);
    if (not ok or buffs == nil) then return; end
    local rm = AshitaCore:GetResourceManager();
    if (reg.prowess.zone == zd.zone) then reg.prowess.active = {}; end
    for i = 0, 31 do
        local id = buffs[i] or buffs[i + 1];
        if (id ~= nil and id > 0 and id ~= 255 and id ~= -1) then
            local name = rm:GetString('buffs.names', id);
            if (name ~= nil and name:lower():find('prowess', 1, true)) then
                local P = reg.prowess;
                if (P.zone ~= zd.zone) then reg.prowess = { zone = zd.zone, list = {} }; P = reg.prowess; end
                P.active = P.active or {};
                P.active[id] = name;
                P.seen = P.seen or {};
                P.seen[id] = name;
            end
        end
    end
end

-- Entering the training area: its targets get ticked again (leaving clears ticks)
function reg.on_zone(zid)
    applied = nil;
    -- ticks cleared on leaving the area weren't unticked by you: forget them, so they're ticked again
    local R = reg.load();
    if (R.area ~= nil) then
        local z = zd.z(R.area);
        for n, _ in pairs(R.added) do if (z.track[n] == nil) then R.added[n] = nil; end end
    end
end

function reg.forget()
    reg.untick();
    local keep = reg.load().rewards;
    reg.R = blank();
    reg.R.rewards = keep;
    changed();
    save();
end

-- Tick them again (after unticking some yourself)
function reg.retick()
    local R = reg.load();
    R.refused = {};
    applied = nil;
    changed();
end

function reg.progress()
    local R = reg.load();
    local a, b = 0, 0;
    for _, t in ipairs(R.targets) do a = a + math.min(t.count or 0, t.total or 0); b = b + (t.total or 0); end
    return a, b;
end

return reg;
