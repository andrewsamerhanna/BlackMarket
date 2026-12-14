-- Load test for Black Market's sync on one busy realm/faction.
-- Runs hundreds of copies of the addon against a fake network that models
-- WoW: Forever's limits, and reports channel load, per-player traffic and
-- how complete each player's view of the market is.
--
--   lua5.1 tests/scale.lua [online] [minutes] [cap] [rate] [window]
--     online   players online at once (default 200)
--     minutes  simulated time after warm-up (default 60)
--     cap      players per channel before joins fail (default 0 = no cap)
--     rate     channel messages the server accepts per window, all senders
--              together (default 0 = no limit)
--     window   seconds for rate (default 10)
--   SEED=n lua5.1 tests/scale.lua ...   another random run (default seed 7)
--
-- Forever's real cap and channel rate aren't published. Run with no limits
-- to see demand, then with guesses to see what breaks. The per-prefix
-- throttle (10 burst, 1 per second, not whispers) is the documented one.
--
-- The fake client (fake WoW API) is borrowed from tests/sim.lua so the two
-- stay in step; this file only swaps in a faster clock and a stricter network.
local ROOT = (arg and arg[0] or "tests/scale.lua"):gsub("tests[/\\]scale%.lua$", "")
local ONLINE = tonumber(arg[1]) or 200
local MINUTES = tonumber(arg[2]) or 60
local CAP = tonumber(arg[3]) or 0
local CH_RATE = tonumber(arg[4]) or 0
local CH_WINDOW = tonumber(arg[5]) or 10
local WARMUP = 20 * 60
local SESSION_MIN = 60          -- average session length, minutes
local POOL = ONLINE * 3         -- players who use the addon on this realm/faction
local SELLER_SHARE = 0.4
local CHANGE_EVERY = 15 * 60    -- average seconds between a seller's listing changes
local FILES = { "Util.lua", "Core.lua", "Categories.lua", "Store.lua", "Comm.lua", "Sync.lua", "Inventory.lua",
  "AHScan.lua", "Inquiries.lua", "Presence.lua", "Deliveries.lua", "Negotiations.lua", "MailDelivery.lua",
  "RecipeData.lua", "Recipes.lua", "Minimap.lua" }

math.randomseed(tonumber(os.getenv("SEED") or "") or 7)

----------------------------------------------------------------------
-- Shared state the borrowed client code sees as globals
----------------------------------------------------------------------
local S = setmetatable({}, { __index = _G })
S.clock = 0
S.SERVER_EPOCH = 1800000000
S.clients, S.channels = {}, {}
S.net = { sent = 0, bytes = 0, byDist = {}, channelBlocked = false, maxLen = 0 }
S.LATENCY = 0.05

-- Binary heap of timers (sim.lua scans a list, too slow for hundreds of clients).
local heap, seqNo = {}, 0
local function less(a, b) return a.at < b.at or (a.at == b.at and a.no < b.no) end
local function push(t)
  seqNo = seqNo + 1
  t.no = seqNo
  heap[#heap + 1] = t
  local i = #heap
  while i > 1 do
    local p = math.floor(i / 2)
    if less(heap[i], heap[p]) then heap[i], heap[p] = heap[p], heap[i] i = p else break end
  end
end
local function pop()
  local top = heap[1]
  local last = table.remove(heap)
  if #heap > 0 then
    heap[1] = last
    local i, n = 1, #heap
    while true do
      local l, r, m = i * 2, i * 2 + 1, i
      if l <= n and less(heap[l], heap[m]) then m = l end
      if r <= n and less(heap[r], heap[m]) then m = r end
      if m == i then break end
      heap[i], heap[m] = heap[m], heap[i]
      i = m
    end
  end
  return top
end
function S.schedule(at, fn, owner)
  push({ at = at, fn = fn, owner = owner, session = owner and owner.session })
end
local function advance(seconds)
  local stop = S.clock + seconds
  while heap[1] and heap[1].at <= stop do
    local t = pop()
    S.clock = math.max(S.clock, t.at)
    if not t.owner or (t.owner.online and t.owner.session == t.session) then t.fn() end
  end
  S.clock = stop
end

----------------------------------------------------------------------
-- Borrow Client from sim.lua
----------------------------------------------------------------------
local src = assert(io.open(ROOT .. "tests/sim.lua")):read("*a")
local a = assert(src:find("local Client = {}", 1, true), "sim.lua: Client not found")
local b = assert(src:find("-- Assertions", a, true), "sim.lua: Assertions header not found")
local body = src:sub(a, b - 1):gsub("%-+%s*$", "")
-- sim.lua reads the clock as a local; here it lives in S, behind a getter.
local Client
do
  body = body:gsub("([^%w_%.])clock([^%w_])", "%1S_clock()%2")
  local chunk = assert(loadstring(body .. "\nreturn Client", "sim-client"))
  S.S_clock = function() return S.clock end
  S.deliver = function(to, prefix, text, dist, from)
    S.schedule(S.clock + S.LATENCY, function() to:fire("CHAT_MSG_ADDON", prefix, text, dist, from) end, to)
  end
  setfenv(chunk, S)
  Client = chunk()
end

----------------------------------------------------------------------
-- Network with Forever's limits, and counters
----------------------------------------------------------------------
local stats = {
  chSent = {},        -- [channel] = frames accepted
  chRefused = 0, prefixThrottled = 0, joinRefused = 0, bumps = 0,
  byType = {},        -- [type letter] = frames on CHANNEL
  wByType = {},       -- [type letter] = whisper frames
  recv = {},          -- [name] = frames received this session window
  wSent = {},         -- [name] = whispers sent
}
local chWindow = {}   -- [channel] = { timestamps }
local function frameType(text)
  local tag = text:sub(1, 1)
  if tag == "S" then return text:sub(2, 2) end
  if tag == "F" then return text:sub(4, 4) end
  return "+" -- continuation frame
end

local cachedChunks = {}
local function loadAddon(file)
  if not cachedChunks[file] then cachedChunks[file] = assert(loadfile(ROOT .. file)) end
  return cachedChunks[file]
end

function Client:login()
  local clients = S.clients
  clients[self.name] = self
  self.session = (self.session or 0) + 1
  self.eventFrame, self.onEvent = nil, nil
  local env = self:buildEnv()
  self:limitNetwork(env)
  env.BlackMarketDB = self.savedDB
  local ns = {}
  for _, file in ipairs(FILES) do
    local fn = loadAddon(file)
    setfenv(fn, env)
    fn("BlackMarket", ns)
  end
  self.env, self.BM = env, ns
  self.online = true
  self.loginAt = S.clock
  self:fire("ADDON_LOADED", "BlackMarket")
  self:fire("PLAYER_LOGIN")
  local me = self
  ns:On("LISTING_CHANGED", function(l) me:seen(l) end)
  -- Count "a peer holds us at a higher seq" bumps; each one makes everyone re-pull us.
  local bump = ns.Sync.OwnSeqBehind
  ns.Sync.OwnSeqBehind = function(...) stats.bumps = stats.bumps + 1 return bump(...) end
end

function Client:logout()
  self.savedDB = self.env.BlackMarketDB
  self.online = false
  for _, ch in pairs(S.channels) do
    if ch[self.name] then ch[self.name] = nil ch.n = ch.n - 1 end
  end
end

-- When this client first held each (seller, n, seq) a seller published.
local published = {}   -- [seller#n#seq] = time posted
local lags = {}
function Client:seen(l)
  local k = l.seller .. "#" .. l.n .. "#" .. l.seq
  local t = published[k]
  if t and l.seller ~= self.name and self.loginAt < t then lags[#lags + 1] = S.clock - t end
end

function Client:limitNetwork(env)
  local c = self
  local R = env.Enum.SendAddonMessageResult
  local tokens, last = 10, S.clock
  env.JoinTemporaryChannel = function(name)
    local ch = S.channels[name]
    if not ch then ch = { n = 0 } S.channels[name] = ch end
    if ch[c.name] then return end
    if CAP > 0 and ch.n >= CAP then stats.joinRefused = stats.joinRefused + 1 return end
    ch[c.name] = true
    ch.n = ch.n + 1
  end
  env.GetChannelName = function(name)
    local ch = S.channels[name]
    if ch and ch[c.name] then return 5, name end
    return 0
  end
  env.C_ChatInfo.SendAddonMessage = function(prefix, text, dist, target)
    assert(#text <= 255)
    if dist ~= "WHISPER" then
      tokens = math.min(10, tokens + (S.clock - last))
      last = S.clock
      if tokens < 1 then stats.prefixThrottled = stats.prefixThrottled + 1 return R.AddonMessageThrottle end
      tokens = tokens - 1
    end
    local ty = frameType(text)
    if dist == "CHANNEL" then
      local chName
      for name, ch in pairs(S.channels) do if ch[c.name] then chName = name end end
      if not chName then return R.InvalidChannel end
      if CH_RATE > 0 then
        local w = chWindow[chName] or {}
        chWindow[chName] = w
        while w[1] and w[1] <= S.clock - CH_WINDOW do table.remove(w, 1) end
        if #w >= CH_RATE then stats.chRefused = stats.chRefused + 1 return R.ChannelThrottle end
        w[#w + 1] = S.clock
      end
      stats.chSent[chName] = (stats.chSent[chName] or 0) + 1
      stats.byType[ty] = (stats.byType[ty] or 0) + 1
      -- One timer for the whole fan-out keeps the heap small.
      local to = {}
      for n in pairs(S.channels[chName]) do
        local o = S.clients[n]
        if n ~= "n" and o and o.online then
          stats.recv[n] = (stats.recv[n] or 0) + 1
          to[#to + 1] = { o, o.session }
        end
      end
      local from = c.name
      S.schedule(S.clock + S.LATENCY, function()
        for _, r in ipairs(to) do
          local o = r[1]
          if o.online and o.session == r[2] then o:fire("CHAT_MSG_ADDON", prefix, text, dist, from) end
        end
      end)
    elseif dist == "WHISPER" then
      stats.wByType[ty] = (stats.wByType[ty] or 0) + 1
      stats.wSent[c.name] = (stats.wSent[c.name] or 0) + 1
      local o = S.clients[target]
      if o and o.online then
        stats.recv[target] = (stats.recv[target] or 0) + 1
        S.deliver(o, prefix, text, dist, c.name)
      end
    elseif dist == "GUILD" then
      -- nobody shares a guild in this test
    end
    return R.Success
  end
end

----------------------------------------------------------------------
-- Population
----------------------------------------------------------------------
local pool, online, offline = {}, {}, {}
for i = 1, POOL do
  local c = Client.new(string.format("P%04d Sim", i))
  c.seller = i <= POOL * SELLER_SHARE
  if c.seller then -- hold plenty, so listings never shrink to what's in bags
    c.bags = {}
    for id = 2300, 2399 do c.bags[id] = 1000 end
  end
  pool[i] = c
  offline[#offline + 1] = c
end

local function takeRandom(list)
  local i = math.random(#list)
  local c = list[i]
  list[i] = list[#list]
  list[#list] = nil
  return c
end

local function note(c, l)
  if l then published[l.seller .. "#" .. l.n .. "#" .. l.seq] = S.clock end
end

local function sellerAct(c)
  local Store = c.BM.Store
  local mine = Store:ListingsFor(c.name)
  local r = math.random()
  if #mine < 3 or (r < 0.5 and #mine < 10) then
    note(c, Store:Post(2300 + math.random(0, 99), math.random(1, 20), math.random(100, 50000), "S"))
  elseif r < 0.75 then
    local l = mine[math.random(#mine)]
    Store:Remove(l.n, "sold")
    note(c, Store:GetSeller(c.name).listings[l.n])
  else
    local l = mine[math.random(#mine)]
    Store:Update(l.n, l.count, math.max(1, math.floor(l.price * 0.9)), l.note, l.side, nil)
    note(c, Store:GetSeller(c.name).listings[l.n])
  end
end

local function login(c)
  c:login()
  online[#online + 1] = c
  if c.seller and not c.seeded then
    c.seeded = true -- a seller arrives with a few listings already up
    for _ = 1, math.random(3, 8) do -- not timed: the channel isn't joined yet
      c.BM.Store:Post(2300 + math.random(0, 99), math.random(1, 20), math.random(100, 50000), "S")
    end
  end
  if c.seller then
    local me = c
    local function act()
      if not me.online then return end
      sellerAct(me)
      S.schedule(S.clock - CHANGE_EVERY * math.log(1 - math.random()), act, me)
    end
    S.schedule(S.clock + 60 + math.random() * CHANGE_EVERY, act, c)
  end
end

-- Churn: each minute, players log out with chance 1/SESSION_MIN and the
-- same number log in, so about ONLINE stay online.
local function churn()
  local leaving = 0
  for i = #online, 1, -1 do
    if math.random() < 1 / SESSION_MIN then
      local c = online[i]
      online[i] = online[#online]
      online[#online] = nil
      c:logout()
      offline[#offline + 1] = c
      leaving = leaving + 1
    end
  end
  for _ = 1, leaving do login(takeRandom(offline)) end
end

----------------------------------------------------------------------
-- Run
----------------------------------------------------------------------
local t0 = os.clock()
print(string.format("Black Market load test: %d online (%d users), %d min, channel cap %s, channel rate %s",
  ONLINE, POOL, MINUTES, CAP > 0 and CAP or "none", CH_RATE > 0 and (CH_RATE .. "/" .. CH_WINDOW .. "s") or "none"))

-- Day one: everyone logs in over the warm-up, so the realm starts populated
-- with every seller's listings somewhere.
for i = 1, POOL do
  local c = pool[i]
  S.schedule(math.random() * WARMUP * 0.5, function()
    if not c.online then
      for j, o in ipairs(offline) do if o == c then table.remove(offline, j) break end end
      login(c)
    end
  end)
end
advance(WARMUP * 0.6)
-- Thin down to ONLINE.
while #online > ONLINE do
  local c = takeRandom(online)
  c:logout()
  offline[#offline + 1] = c
end
advance(WARMUP * 0.4)

-- Measurement window.
stats.chSent, stats.byType, stats.wByType, stats.recv, stats.wSent = {}, {}, {}, {}, {}
stats.chRefused, stats.prefixThrottled, stats.bumps = 0, 0, 0
lags = {}
for m = 1, MINUTES do
  churn()
  advance(60)
end

----------------------------------------------------------------------
-- Report
----------------------------------------------------------------------
local function pct(list, p)
  if #list == 0 then return 0 end
  table.sort(list)
  return list[math.max(1, math.ceil(#list * p))]
end

-- Truth: every live listing any seller holds for themselves.
local truth, truthN = {}, 0
for _, c in ipairs(pool) do
  local db = c.online and c.env.BlackMarketDB or c.savedDB
  local s = db and db.sellers and db.sellers[c.name]
  if s then
    for n, l in pairs(s.listings) do
      if not l.deleted then truth[c.name .. "#" .. n] = l.seq truthN = truthN + 1 end
    end
  end
end

-- Reachable: the seller is online, or some online player holds the current version.
local reach, reachN = {}, 0
for _, c in ipairs(online) do
  for name, s in pairs(c.env.BlackMarketDB.sellers) do
    for n, l in pairs(s.listings) do
      local k = name .. "#" .. n
      if truth[k] == l.seq and not l.deleted and not reach[k] then reach[k] = true reachN = reachN + 1 end
    end
  end
end

local cover, stale, held, settled = {}, {}, {}, 0
for _, c in ipairs(online) do
  if S.clock - c.loginAt >= 15 * 60 then
    settled = settled + 1
    local have, wrong, total = 0, 0, 0
    for name, s in pairs(c.env.BlackMarketDB.sellers) do
      for n, l in pairs(s.listings) do
        total = total + 1
        local k = name .. "#" .. n
        if truth[k] and not l.deleted then
          if l.seq == truth[k] then have = have + 1 else wrong = wrong + 1 end
        elseif not truth[k] and not l.deleted then
          wrong = wrong + 1
        end
      end
    end
    cover[#cover + 1] = have / math.max(1, reachN)
    stale[#stale + 1] = wrong
    held[#held + 1] = total
  end
end

local chTotal, chLines = 0, {}
for name, n in pairs(stats.chSent) do
  chTotal = chTotal + n
  local members = S.channels[name] and S.channels[name].n or 0
  chLines[#chLines + 1] = string.format("%s %d members, %.1f msgs/min", name, members, n / MINUTES)
end
table.sort(chLines)
local noChannel = 0
for _, c in ipairs(online) do
  if c.BM.Comm.channelState ~= "ok" then noChannel = noChannel + 1 end
end

local function typeLine(t)
  local keys, out = {}, {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(x, y) return t[x] > t[y] end)
  for _, k in ipairs(keys) do out[#out + 1] = string.format("%s %.1f", k, t[k] / MINUTES) end
  return table.concat(out, ", ")
end

local recv, wsent = {}, {}
for _, c in ipairs(online) do
  recv[#recv + 1] = (stats.recv[c.name] or 0) / MINUTES
  wsent[#wsent + 1] = (stats.wSent[c.name] or 0) / MINUTES
end
local wTotal = 0
for _, n in pairs(stats.wSent) do wTotal = wTotal + n end

print(string.format("Online now %d, no working channel %d. Live listings on the realm: %d, of which %d held by someone online.",
  #online, noChannel, truthN, reachN))
for _, l in ipairs(chLines) do print("  " .. l) end
print(string.format("Channel frames/min, all channels: %.1f (refused %d, prefix-throttled %d, joins refused %d)",
  chTotal / MINUTES, stats.chRefused, stats.prefixThrottled, stats.joinRefused))
print("  by type: " .. typeLine(stats.byType))
print(string.format("Own-seq bumps (a peer said we're behind): %d", stats.bumps))
print(string.format("Whisper frames/min, realm total: %.1f", wTotal / MINUTES))
print("  by type: " .. typeLine(stats.wByType))
print(string.format("Frames received per player per min: median %.1f, p95 %.1f, max %.1f",
  pct(recv, 0.5), pct(recv, 0.95), pct(recv, 1)))
print(string.format("Whispers sent per player per min: median %.1f, p95 %.1f, max %.1f",
  pct(wsent, 0.5), pct(wsent, 0.95), pct(wsent, 1)))
print(string.format("Coverage (players online 15+ min, n=%d): median %.0f%%, p10 %.0f%%, min %.0f%%",
  settled, pct(cover, 0.5) * 100, pct(cover, 0.1) * 100, pct(cover, 0) * 100))
print(string.format("Stale or extra listings held: median %d, p90 %d. Listings cached: median %d, max %d",
  pct(stale, 0.5), pct(stale, 0.9), pct(held, 0.5), pct(held, 1)))
print(string.format("Change seen by others after: median %.1fs, p90 %.1fs, p99 %.1fs (%d sightings)",
  pct(lags, 0.5), pct(lags, 0.9), pct(lags, 0.99), #lags))
print(string.format("(%.0f s CPU)", os.clock() - t0))
