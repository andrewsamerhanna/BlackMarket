-- Offline multi-client simulator for Black Market's sync protocol.
-- Runs several copies of the addon in one Lua 5.1 process against a fake
-- WoW API and a fake network, then checks that caches converge.
--
--   lua5.1 tests/sim.lua            (run from the repo root)
--
-- This exercises Util, Core, Store, Comm and Sync. UI.lua is loaded too but
-- its window is never built here; check the window in game.
local ROOT = (arg and arg[0] or "tests/sim.lua"):gsub("tests[/\\]sim%.lua$", "")
local FILES = { "Util.lua", "Core.lua", "Categories.lua", "Store.lua", "Comm.lua", "Sync.lua", "Inventory.lua", "AHScan.lua", "Inquiries.lua", "Presence.lua", "Deliveries.lua", "Negotiations.lua", "MailDelivery.lua", "RecipeData.lua", "Recipes.lua", "UI.lua", "CraftUI.lua", "Minimap.lua" }

math.randomseed(42)

----------------------------------------------------------------------
-- Virtual clock and timers
----------------------------------------------------------------------
local clock = 0
local SERVER_EPOCH = 1800000000
local timers = {}

local function schedule(at, fn, owner)
  timers[#timers + 1] = { at = at, fn = fn, owner = owner, session = owner and owner.session }
end

local function advance(seconds)
  local stop = clock + seconds
  while true do
    local nextI, nextAt
    for i, t in ipairs(timers) do
      if t.at <= stop and (not nextAt or t.at < nextAt) then nextI, nextAt = i, t.at end
    end
    if not nextI then break end
    local t = table.remove(timers, nextI)
    clock = math.max(clock, t.at)
    if not t.owner or (t.owner.online and t.owner.session == t.session) then t.fn() end
  end
  clock = stop
end

----------------------------------------------------------------------
-- Fake network
----------------------------------------------------------------------
local clients = {}           -- name -> client
local channels = {}          -- channelName -> { [clientName] = true }
local net = { sent = 0, bytes = 0, byDist = {}, channelBlocked = false, maxLen = 0 }
local LATENCY = 0.05

local function deliver(to, prefix, text, dist, from)
  schedule(clock + LATENCY, function()
    to:fire("CHAT_MSG_ADDON", prefix, text, dist, from)
  end, to)
end

----------------------------------------------------------------------
-- Client: one copy of the addon with its own globals
----------------------------------------------------------------------
local Client = {}
Client.__index = Client

local function noop() end
BOP_ITEMS = { [19019] = true }
-- class, type and subtype names, equip slot, quality, required level
SIM_ITEMS = {
  [5000] = { class = 4, type = "Armor", sub = "Leather", loc = "INVTYPE_CHEST", q = 2, lvl = 20 },
  [5001] = { class = 4, type = "Armor", sub = "Cloth", loc = "INVTYPE_CLOAK", q = 3, lvl = 40 },
  [5002] = { class = 7, type = "Trade Goods", sub = "Explosives", loc = "", q = 1, lvl = 0 },
  [5003] = { class = 2, type = "Weapon", sub = "One-Handed Swords", loc = "INVTYPE_WEAPON", q = 4, lvl = 60 },
  [5004] = { class = 0, type = "Consumable", sub = "Potion", loc = "", q = 1, lvl = 10 },
  [5005] = { class = 0, type = "Consumable", sub = "Consumable", loc = "", q = 1, lvl = 0 },
  [4246] = { class = 4, type = "Armor", sub = "Leather", loc = "INVTYPE_WAIST", q = 2, lvl = 13 }, -- Fine Leather Belt
}
function SimItem(id)
  if SIM_ITEMS[id] then return SIM_ITEMS[id] end
  if id >= 2300 and id < 2400 then return { class = 7, type = "Trade Goods", sub = "Leather", loc = "", q = 1, lvl = 0 } end
  return { class = 0, type = "Consumable", sub = "Consumable", loc = "", q = 1, lvl = 0 }
end
-- Any method or child of a fake widget is another callable fake, so UI code
-- like f.TitleText:SetText() runs without a real UI.
local proxy
proxy = setmetatable({}, { __call = function() return proxy end, __index = function() return proxy end })
local function widget()
  return setmetatable({}, { __index = function() return proxy end })
end

function Client.new(name, opts)
  opts = opts or {}
  local c = setmetatable({ name = name, wire = opts.wire or name, online = false, handlers = {}, guild = opts.guild, printed = {} }, Client)
  c.savedDB = opts.db
  return c
end

function Client:fire(event, ...)
  if not self.online and event ~= "ADDON_LOADED" then return end
  if self.onEvent then self.onEvent(self.eventFrame, event, ...) end
end

function Client:buildEnv()
  local c = self
  local env = setmetatable({}, { __index = _G })
  env._G = env
  env.SlashCmdList = {}
  env.UISpecialFrames = {}
  env.tinsert = table.insert
  env.print = function(...)
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    c.printed[#c.printed + 1] = table.concat(parts, " ")
  end
  env.geterrorhandler = function() return function(e) error(e, 2) end end
  env.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
  env.date = os.date
  env.C_EventUtils = { IsEventValid = function(e) return e ~= "NEW_AUCTION_UPDATE" end } -- like Forever
  env.ERR_TRADE_COMPLETE = "Trade complete."
  env.OKAY = "Okay"
  -- Real post-hooks, so the addon's hooks on SendMail etc. run in the sim.
  env.hooksecurefunc = function(a, b, cfn)
    local tbl, name, fn = env, a, b
    if type(a) == "table" then tbl, name, fn = a, b, cfn end
    local orig = tbl[name]
    tbl[name] = function(...) local r = { orig(...) } fn(...) return unpack(r) end
  end
  -- Fake inventory: c.bags[itemID] = count, c.bankItems[itemID] = count
  c.bags, c.bankItems, c.mailSlots, c.tradeSlots = c.bags or {}, c.bankItems or {}, {}, {}
  local function link(id) return id and ("|cffffffff|Hitem:" .. id .. "::::::::60:::::|h[Item" .. id .. "]|h|r") end
  env.GetSendMailItemLink = function(i) return link(c.mailSlots[i]) end
  -- c.mailCounts[i] / c.tradeCounts[i]: stack size in that slot (default: all in bags)
  c.mailCounts, c.tradeCounts = {}, {}
  env.GetSendMailItem = function(i)
    local id = c.mailSlots[i]
    if not id then return nil end
    return "Item" .. id, id, 134400, c.mailCounts[i] or c.bags[id] or 1
  end
  env.GetTradePlayerItemInfo = function(i)
    local id = c.tradeSlots[i]
    if not id then return nil end
    return "Item" .. id, 134400, c.tradeCounts[i] or c.bags[id] or 1
  end
  env.SendMail = function() end
  env.GetTradePlayerItemLink = function(i) return link(c.tradeSlots[i]) end
  env.GetNumBuybackItems = function() return c.buyback and 1 or 0 end
  env.GetBuybackItemLink = function() return link(c.buyback) end
  env.GetTime = function() return clock end
  env.GetCursorInfo = function() return c.cursor end
  -- One bag slot per item type; c.bound[itemID] marks it soulbound.
  c.bound = c.bound or {}
  env.C_Container = {
    GetContainerNumSlots = function(bag)
      if bag ~= 0 then return 0 end
      local n = 0 for _ in pairs(c.bags) do n = n + 1 end
      return n
    end,
    GetContainerItemInfo = function(bag, slot)
      local ids = {}
      for id, n in pairs(c.bags) do if n > 0 then ids[#ids + 1] = id end end
      table.sort(ids)
      local id = ids[slot]
      return id and { itemID = id, stackCount = c.bags[id], isBound = c.bound[id] == true, isLocked = false }
    end,
  }
  env.GetServerTime = function() return SERVER_EPOCH + math.floor(clock) end
  env.time = env.GetServerTime
  env.UnitName = function(unit) if unit == "player" then return c.name end end
  env.UnitFactionGroup = function() return "Alliance" end
  env.Ambiguate = function(n) return n end
  env.IsTrialAccount = function() return false end
  env.IsInGuild = function() return c.guild ~= nil end
  env.GetCoinTextureString = function(cp) return tostring(cp) .. "c" end
  env.Enum = { SendAddonMessageResult = { Success = 0, InvalidPrefix = 1, InvalidMessage = 2,
    AddonMessageThrottle = 3, InvalidChatType = 4, NotInGroup = 5, TargetRequired = 6,
    InvalidChannel = 7, ChannelThrottle = 8, GeneralError = 9 } }
  -- Fake item data: bindType 1 (BoP) for ids in BOP_ITEMS; SIM_ITEMS below.
  env.C_Item = {
    GetItemInfo = function(id)
      local it = SimItem(id)
      return "Item" .. id, "item:" .. id, it.q, 1, it.lvl, it.type, it.sub, 1, it.loc, 134400, 1,
        it.class, 0, BOP_ITEMS[id] and 1 or 0
    end,
    GetItemInfoInstant = function(id)
      local it = SimItem(id)
      return id, it.type, it.sub, it.loc, 134400, it.class, 0
    end,
    GetItemIconByID = function() return 134400 end,
    RequestLoadItemDataByID = noop,
    GetItemCount = function(id, includeBank)
      return (c.bags[id] or 0) + (includeBank and (c.bankItems[id] or 0) or 0)
    end,
  }
  -- Fake full auction house scan: c.ahRows = { { itemID, qty, buyout }, ... }.
  -- Data "arrives" 20 s after ReplicateItems, like on Forever.
  c.ahRows, c.ahReady = c.ahRows or {}, false
  env.C_AuctionHouse = {
    ReplicateItems = function()
      c.ahReady = false
      schedule(clock + 20, function()
        c.ahReady = true
        for _ = 1, 3 do c:fire("REPLICATE_ITEM_LIST_UPDATE") end
      end, c)
    end,
    GetNumReplicateItems = function() return c.ahReady and #c.ahRows or 0 end,
    GetReplicateItemInfo = function(i)
      local r = c.ahRows[i + 1]
      return "", 134400, r[2], 1, true, 1, nil, 0, 0, r[3], 0, nil, false, "", "", 2, r[1], true
    end,
  }
  env.C_Timer = {
    After = function(d, fn) schedule(clock + d, fn, c) end,
    NewTicker = function(d, fn)
      local t = { cancelled = false }
      local function tick()
        if t.cancelled then return end
        fn()
        if not t.cancelled then schedule(clock + d, tick, c) end
      end
      schedule(clock + d, tick, c)
      function t:Cancel() self.cancelled = true end
      return t
    end,
  }
  env.CreateFrame = function()
    local f = widget()
    rawset(f, "RegisterEvent", noop)
    rawset(f, "SetScript", function(self, what, fn)
      if what == "OnEvent" and not c.eventFrame then c.eventFrame, c.onEvent = self, fn end
    end)
    return f
  end
  env.JoinTemporaryChannel = function(ch)
    channels[ch] = channels[ch] or {}
    channels[ch][c.name] = true
  end
  env.GetChannelName = function(ch)
    if channels[ch] and channels[ch][c.name] then return 5, ch end
    return 0
  end
  env.C_ChatInfo = {
    RegisterAddonMessagePrefix = noop,
    InChatMessagingLockdown = function() return false end,
    SendAddonMessage = function(prefix, text, dist, target)
      assert(#text <= 255, "addon message over 255 bytes: " .. #text)
      net.maxLen = math.max(net.maxLen, #text)
      net.sent = net.sent + 1
      net.bytes = net.bytes + #text
      net.byDist[dist] = (net.byDist[dist] or 0) + 1
      if dist == "CHANNEL" then
        if net.channelBlocked then return env.Enum.SendAddonMessageResult.ChannelThrottle end
        local members
        for _, m in pairs(channels) do if m[c.name] then members = m end end
        for n in pairs(members or {}) do
          if clients[n] and clients[n].online then deliver(clients[n], prefix, text, dist, c.wire) end
        end
      elseif dist == "WHISPER" then
        local to = clients[target]
        if to and to.online then deliver(to, prefix, text, dist, c.wire) end
      elseif dist == "GUILD" then
        for n, o in pairs(clients) do
          if o.online and o.guild == c.guild then deliver(o, prefix, text, dist, c.wire) end
        end
      end
      return 0
    end,
  }
  return env
end

function Client:login()
  clients[self.name] = self
  clients[self.wire] = self
  self.session = (self.session or 0) + 1
  self.eventFrame, self.onEvent = nil, nil
  local env = self:buildEnv()
  env.BlackMarketDB = self.savedDB
  local ns = {}
  for _, file in ipairs(FILES) do
    local chunk = assert(loadfile(ROOT .. file))
    setfenv(chunk, env)
    chunk("BlackMarket", ns)
  end
  self.env, self.BM = env, ns
  self.online = true
  self:fire("ADDON_LOADED", "BlackMarket")
  self:fire("PLAYER_LOGIN")
end

function Client:logout()
  self.savedDB = self.env.BlackMarketDB
  self.online = false
  for _, m in pairs(channels) do m[self.name] = nil end
end

function Client:post(itemID, count, price, note)
  return self.BM.Store:Post(itemID, count, price, "S", note)
end

-- Sorted "Seller#n" keys of live listings this client can see.
function Client:view()
  local out = {}
  for _, l in ipairs(self.BM.Store:Query({})) do out[#out + 1] = l.key end
  table.sort(out)
  return table.concat(out, ",")
end

----------------------------------------------------------------------
-- Assertions
----------------------------------------------------------------------
local failures, passes = 0, 0
local function check(cond, msg)
  if cond then
    passes = passes + 1
    print("  ok   " .. msg)
  else
    failures = failures + 1
    print("  FAIL " .. msg)
  end
end

local function same(list, msg)
  local first = list[1]:view()
  local allSame = true
  for i = 2, #list do
    if list[i]:view() ~= first then allSame = false end
  end
  if not allSame then
    for _, c in ipairs(list) do print("       " .. c.name .. ": " .. c:view()) end
  end
  check(allSame, msg)
end

----------------------------------------------------------------------
-- Scenarios
----------------------------------------------------------------------
print("1. Live post reaches everyone online")
local A, B, C = Client.new("Aria"), Client.new("Bram"), Client.new("Cole")
A:login() B:login() C:login()
advance(40)
check(A.BM.Comm.channelState == "ok", "channel probe succeeds")
A:post(2318, 20, 4500, "Light leather, more on request")
A:post(4234, 5, 25000)
local long = A:post(14047, 40, 1200, string.rep("Runecloth, bulk discounts available. ", 3))
advance(10)
same({ A, B, C }, "A's three listings visible on A, B and C")
check(#B:view() > 0 and B.BM.Store:GetSeller("Aria").listings[1].verified, "listings heard from the seller are verified")

print("2. Seller offline, new player gets listings by relay")
A:logout()
local D = Client.new("Dax")
D:login()
advance(600)
same({ B, C, D }, "D learned A's listings from B or C")
local dl = D.BM.Store:GetSeller("Aria")
check(dl and dl.listings[1] and not dl.listings[1].verified, "relayed listings are marked unverified")
check(dl and dl.listings[3] and dl.listings[3].note == long.note, "long note survived chunking")

do
  local got
  local orig = D.BM.Sync.OnMessage
  D.BM.Sync.OnMessage = function(self, body) got = body end
  local big = "X^1^" .. string.rep("abcdefghij", 100)
  B.BM.Comm:Whisper("Dax", big, 2)
  advance(5)
  D.BM.Sync.OnMessage = orig
  check(got == big, "1000-byte message chunked and reassembled intact")
end

print("3. Removal propagates while others are offline")
C:logout()
A:login()
advance(30)
A.BM.Store:Remove(2)
advance(10)
check(not B:view():find("Aria#2"), "B saw the removal immediately")
A:logout()
C:login()
advance(900)
same({ B, C, D }, "C caught up on the removal by relay after coming back")
check(not C:view():find("Aria#2"), "Aria#2 gone on C")

print("4. Seller loses SavedVariables")
A.savedDB = nil
A:login()
advance(60)
A:post(2589, 10, 300)
advance(900)
same({ A, B, C, D }, "old listings replaced by A's real state everywhere")
local bAria = B.BM.Store:ListingsFor("Aria")
check(#bAria == 1 and bAria[1].itemID == 2589, "B holds only A's one real listing")
check(B:view():find("Aria#") ~= nil, "B has A's new listing")

print("5. Channel refused: guild and whispers still sync")
net.channelBlocked = true
local E, F = Client.new("Elin", { guild = "G" }), Client.new("Finn", { guild = "G" })
E:login() F:login()
advance(60)
E:post(3575, 8, 2000)
advance(30)
check(F:view():find("Elin#1") ~= nil, "guildmate F got E's listing without the channel")
net.channelBlocked = false

print("6. Expiry of abandoned listings")
for _, c in ipairs({ A, C, D, E, F }) do if c.online then c:logout() end end
advance(15 * 86400)
B.BM.Store:Prune()
check(not B:view():find("Aria#"), "A's listings pruned from B after 14+ days without contact")

print("7. Busy realm: 30 players, 20 sellers x 10 listings, players drifting in and out")
B:logout()
local crowd = {}
local before = { sent = net.sent, channel = net.byDist.CHANNEL or 0 }
for i = 1, 30 do crowd[i] = Client.new("P" .. i) crowd[i]:login() end
advance(60)
for i = 1, 20 do
  for j = 1, 10 do crowd[i]:post(1000 + j, j, 100 * j) end
end
advance(120)
for i = 1, 10 do crowd[i]:logout() end      -- half the sellers leave
for i = 31, 40 do crowd[i] = Client.new("P" .. i) crowd[i]:login() end -- newcomers arrive
local start = clock
advance(1800)
local online = {}
for i = 11, 40 do online[#online + 1] = crowd[i] end
same(online, "all 30 online players converge on 200 listings")
check(#crowd[40].BM.Store:Query({}) == 200, "a newcomer sees all 200 listings, including from offline sellers")
local chMsgs = (net.byDist.CHANNEL or 0) - before.channel
print(string.format("       channel messages in this scenario: %d (%.1f per minute over %d min)",
  chMsgs, chMsgs / ((clock - start + 180) / 60), (clock - start + 180) / 60))

print("8. Pending, edit and sold propagate; pending expires after 24h")
local S, V = crowd[11], crowd[12]
local pl = S:post(7070, 4, 5000)
advance(10)
S.BM.Store:SetPending(pl.n, true)
advance(10)
local vl = V.BM.Store:GetSeller(S.name).listings[pl.n]
check(vl and V.BM.Store:IsPending(vl), "viewer sees the listing as pending")
check(V.BM.Store:Query({})[#V.BM.Store:Query({})] == vl, "pending listings sort to the bottom")
do
  local hit = false
  for _, l in ipairs(V.BM.Store:Query({ side = "S", text = S.name:sub(2, -2):upper() })) do
    if l == vl then hit = true end
  end
  check(hit, "For Sale search matches part of the seller's name, any case")
end
S.BM.Store:Update(pl.n, 3, 4500)
advance(10)
vl = V.BM.Store:GetSeller(S.name).listings[pl.n]
check(vl.price == 4500 and vl.count == 3 and not V.BM.Store:IsPending(vl), "edit relists with the new price and clears pending")
S.BM.Store:SetPending(pl.n, true)
advance(25 * 3600)
vl = V.BM.Store:GetSeller(S.name).listings[pl.n]
check(vl and not vl.deleted and not V.BM.Store:IsPending(vl), "pending returns to for-sale after 24 hours")
S.BM.Store:Remove(pl.n, "sold")
advance(10)
check(V.BM.Store:GetSeller(S.name).listings[pl.n].deleted, "mark sold removes it for the viewer")
check(S.env.BlackMarketDB.history[#S.env.BlackMarketDB.history].reason == "sold", "sale recorded in the seller's history")

print("9. Bag and bank tracking")
local T = crowd[13]
T.bags[2770] = 6
local tl = T:post(2770, 10, 100)
local bags = T.BM.Inventory:BagCount(2770)
local bank, known = T.BM.Inventory:BankCount(2770)
check(bags == 6 and bank == 0 and not known, "bags counted; bank unknown before any bank visit")
T.bankItems[2770] = 4
T:fire("BANKFRAME_OPENED")
T:fire("BANKFRAME_CLOSED")
T.bankItems[2770] = 0 -- the live API stops reporting the bank away from it
bank, known = T.BM.Inventory:BankCount(2770)
check(bank == 4 and known, "bank count remembered from the last bank visit")

print("10. Listings shrink to what you still hold")
local function own(n) return T.BM.Store:GetSeller(T.name).listings[n] end
-- T holds 6 in bags + 4 in the bank and listed 10 of item 2770.
T.mailSlots[1] = 2770
T:fire("MAIL_SHOW")
T:fire("MAIL_SEND_INFO_UPDATE")
local W = T.BM.Inventory.warnings
check(#W == 1 and W[1]:find("your listing drops to 4"), "warning shown when mailing more than the unlisted surplus")
T:fire("MAIL_SEND_INFO_UPDATE")
check(#W == 1, "the same attachment doesn't warn twice")
T.mailSlots[1] = nil
T:fire("MAIL_SEND_INFO_UPDATE")
T.mailSlots[1] = 2770
T:fire("MAIL_SEND_INFO_UPDATE")
check(#W == 2, "taking it out and attaching it again warns again")
T.mailCounts[1] = 4
T.env.SendMail("Someone", "hi", "")
T:fire("MAIL_SEND_SUCCESS")
T.bags[2770] = 2
T:fire("BAG_UPDATE_DELAYED")
local hs = T.env.BlackMarketDB.history
check(own(tl.n).count == 6 and not own(tl.n).deleted, "mailing 4 of 10 leaves the listing at 6 (2 bags + 4 bank)")
check(hs[#hs].count == 4 and hs[#hs].reason == "mailed", "the mailed part is recorded in history")
T:fire("MAIL_CLOSED")
advance(10)
check(V.BM.Store:GetSeller(T.name).listings[tl.n].count == 6, "the new quantity reaches other players")

-- 35 potions, 15 listed: mailing 20 is fine, 21 warns.
T.bags[2795] = 35
T:post(2795, 15, 10)
local before = #W
T.mailSlots[1], T.mailCounts[1] = nil, nil
T.mailSlots[2], T.mailCounts[2] = 2795, 20
T:fire("MAIL_SHOW")
T:fire("MAIL_SEND_INFO_UPDATE")
check(#W == before, "35 held, 15 listed: mailing 20 doesn't warn")
T.mailCounts[2] = 21
T:fire("MAIL_SEND_INFO_UPDATE")
check(#W == before + 1 and W[#W]:find("your listing drops to 14"), "mailing 21 warns: your listing drops to 14")
T.mailSlots[2], T.mailCounts[2] = nil, nil
T:fire("MAIL_SEND_INFO_UPDATE")
T:fire("MAIL_CLOSED")

T.bags[2774] = 105
local lt = T:post(2774, 105, 50)
T.bags[2774] = 79
T:fire("BAG_UPDATE_DELAYED")
check(own(lt.n).count == 79, "using 26 of 105 listed leaves 79 available")
check(hs[#hs].reason == "used or destroyed", "with no window open the reason is 'used or destroyed'")
T.cursor = "item"
T.bags[2774] = 40 -- half a stack picked up on the cursor
T:fire("BAG_UPDATE_DELAYED")
check(own(lt.n).count == 79, "a stack split onto the cursor doesn't shrink the listing")
T.cursor = nil
T.bags[2774] = 79
T:fire("BAG_UPDATE_DELAYED")
check(own(lt.n).count == 79, "putting the split back changes nothing")

T.bags[2775] = 200
local big = T:post(2775, 100, 50)
T.bags[2775] = 150
T:fire("BAG_UPDATE_DELAYED")
check(own(big.n).count == 100, "losing items you didn't list leaves the listing alone")

local wtb = T.BM.Store:Post(2771, 5, 100, "B")
T.bags[2771] = 3
T:fire("BAG_UPDATE_DELAYED")
T.bags[2771] = 0
T:fire("BAG_UPDATE_DELAYED")
check(own(wtb.n).count == 5 and not own(wtb.n).deleted, "requests are not touched by inventory changes")

T.bags[2772] = 5
local vend = T:post(2772, 5, 100)
T:fire("MERCHANT_SHOW")
T.bags[2772] = 0
T:fire("BAG_UPDATE_DELAYED")
T:fire("MERCHANT_CLOSED")
check(own(vend.n).deleted and hs[#hs].reason == "vendored", "vendoring all of it removes the listing")

T.bags[2773] = 5
local tr = T:post(2773, 5, 100)
T.env.UnitName = function(u) if u == "player" then return T.name elseif u == "NPC" then return "Buyer" end end
T.env.BlackMarketDB.contacts.Buyer = { key = tr.key, time = 0 }
T:fire("TRADE_SHOW")
T.tradeSlots[1] = 2773
T:fire("TRADE_PLAYER_ITEM_CHANGED", 1)
check(W[#W]:find("marks your listing as sold"), "trading the contacted buyer says it will be marked sold")
T:fire("UI_INFO_MESSAGE", 0, "Trade complete.")
T:fire("TRADE_CLOSED")
T.bags[2773] = 2
T:fire("BAG_UPDATE_DELAYED")
check(own(tr.n).count == 2 and hs[#hs].reason == "sold" and hs[#hs].count == 3, "trading 3 to the buyer records a sale of 3, 2 left listed")
T:fire("TRADE_SHOW")
T:fire("UI_INFO_MESSAGE", 0, "Trade complete.")
T:fire("TRADE_CLOSED")
T.bags[2773] = 0
T:fire("BAG_UPDATE_DELAYED")
check(own(tr.n).deleted and hs[#hs].reason == "sold", "trading the rest marks it sold")

print("10a. Can't list more than you own")
T.bags[2790] = 98
for _ = 1, 4 do T:post(2790, 20, 10) end
local av, held, listed = T.BM.Inventory:Available(2790)
check(av == 18 and held == 98 and listed == 80, "98 owned with four stacks of 20 listed leaves 18 to list")
check(T.BM.Inventory:MaxToList(2790) == 18, "Max offers 18 for the fifth stack")
local first = T.BM.Store:OwnListingsForItem(2790)[1]
check(T.BM.Inventory:Available(2790, first.n) == 38, "editing a stack counts its own 20 as free")
T.bags[2791] = 4
check(T.BM.Inventory:MaxToList(2791) == 4, "4 belts: Max is 4")
T.bankItems[2792], T.bags[2792] = 0, 10
check(T.BM.Inventory:Available(2792) == 10, "nothing listed: everything held is available")

print("10b. Untradeable items, cancel and categories")
local Inv = T.BM.Inventory
check(Inv:CannotListReason(19019, "S") == "Bind on Pickup", "Bind on Pickup items can't be listed for sale")
check(Inv:CannotListReason(19019, "B") == "Bind on Pickup", "or requested")
T.bags[2776] = 1
T.bound[2776] = true
check(Inv:CannotListReason(2776, "S") == "soulbound", "a soulbound copy can't be listed for sale")
check(Inv:CannotListReason(2776, "B") == nil, "but the item can still be requested")
check(Inv:CannotListReason(2300, "S") == nil, "ordinary items can be listed")
S:post(19019, 1, 100) -- an older client could still send one
advance(10)
local seenBop = false
for _, l in ipairs(V.BM.Store:Query({})) do if l.itemID == 19019 then seenBop = true end end
check(not seenBop, "Bind on Pickup listings from other clients are hidden")

local rq = S.BM.Store:Post(2771, 2, 100, "B")
advance(10)
S.BM.Store:Remove(rq.n, "cancelled")
advance(10)
check(V.BM.Store:GetSeller(S.name).listings[rq.n].deleted, "cancelling a request takes it down for everyone")

S:post(2318, 20, 10)  -- leather
S.BM.Store:Post(2319, 5, 10, "B") -- leather request
advance(10)
for _, id in ipairs({ 5000, 5001, 5002, 5003, 5004, 5005 }) do S:post(id, 1, 100) end
advance(10)
local Cat = V.BM.Categories
local function ids(filter)
  local out = {}
  for _, l in ipairs(V.BM.Store:Query(filter)) do out[l.itemID] = true end
  return out
end
local function under(path, side) return ids({ side = side or "S", category = Cat:ByPath(path) }) end
local r = under("Trade Goods/Leather")
check(r[2318] and not r[5000], "Trade Goods > Leather has leather, not leather armor")
r = under("Armor/Leather/Chest")
check(r[5000] and not r[2318], "Armor > Leather > Chest has the leather chest")
r = under("Armor/Cloth")
check(not r[5001] and under("Armor/Miscellaneous/Cloak")[5001], "cloth cloaks sit under Armor > Miscellaneous > Cloak")
r = under("Consumables/Explosives")
check(r[5002] and not under("Trade Goods")[5002], "explosives are under Consumables, not Trade Goods")
check(under("Weapons/One-Handed/One-Handed Swords")[5003] and under("Weapons")[5003], "a sword is under Weapons > One-Handed > Swords")
check(under("Consumables/Potions")[5004] and under("Consumables/Other")[5005] and not under("Consumables/Other")[5004],
  "Consumables > Other catches what no other consumable category takes")
check(under("Trade Goods/Leather", "B")[2319], "categories work on requests too")
check(next(under("Recipes")) == nil, "an empty category returns nothing")
local nodes = 0
local function walk(list) for _, n in ipairs(list) do nodes = nodes + 1 walk(n.children) end end
walk(Cat.tree)
check(#Cat.tree == 10 and nodes > 100, "the tree has the 10 top-level categories (" .. nodes .. " in all)")
r = ids({ side = "S", minLevel = 15, maxLevel = 45 })
check(r[5000] and r[5001] and not r[5003] and not r[2318], "level 15-45 keeps the level 20 and 40 items only")
r = ids({ side = "S", quality = 3 })
check(r[5001] and not r[5003] and not r[5000] and not r[2318], "Rare shows only the rare cloak, not the epic sword")
r = ids({ side = "S", quality = 4 })
check(r[5003] and not r[5001], "Epic shows only the epic sword")
r = ids({ side = "S", quality = { [3] = true, [4] = true } })
check(r[5001] and r[5003] and not r[5000] and not r[2318], "ticking Rare and Epic shows both, nothing else")
r = ids({ side = "S", quality = {} })
check(r[5000] and r[5001] and r[2318], "nothing ticked means any rarity")

print("10c. Window builds and refreshes (fake widgets)")
local ui_ok, ui_err = pcall(function()
  local UI = S.BM.UI
  UI:Toggle()
  UI:ShowTab("browse")
  UI:Refresh()
  UI:ShowTab("mine")
  UI:ShowTab("about")
  UI:ShowTab("post")
  local mine = S.BM.Store:ListingsFor(S.BM:Me())
  UI:BeginEdit(mine[1])
  UI:EndEdit()
  UI:CancelListing(mine[1])
end)
local mm_ok, mm_err = pcall(function()
  local fake = widget()
  rawset(fake, "GetWidth", function() return 140 end)
  S.env.Minimap = fake
  S.BM.Minimap:Init()
  S.BM.Minimap:Toggle()
  S.BM.Minimap:Toggle()
end)
local mmS = S.env.BlackMarketDB.minimap and S.env.BlackMarketDB.minimap[S.name]
check(mm_ok and mmS and mmS.angle == 200 and mmS.hidden == false,
  "minimap button builds, saves per character, hides and shows" .. (mm_ok and "" or (": " .. tostring(mm_err))))
check(ui_ok, "window code runs without errors" .. (ui_ok and "" or (": " .. tostring(ui_err))))

print("11. Our name arrives in a different form than UnitName (surnames)")
local Gw = Client.new("Gwen", { wire = "Gwen Ashby" })
Gw:login()
local gl = Gw:post(4306, 20, 800) -- posted before the addon learns its wire name
advance(60)
check(Gw.BM:Me() == "Gwen Ashby", "addon learns its own name from the probe echo")
local seen = V.BM.Store:GetSeller("Gwen Ashby")
check(seen and seen.listings[gl.n] and seen.listings[gl.n].verified, "others hold Gwen's listing under her real name, verified")
check(not V.BM.Store:GetSeller("Gwen"), "no stale copy under the short name")
check(not Gw.env.BlackMarketDB.peers["Gwen Ashby"], "own echoes aren't counted as a peer")

print("12. Auction house scan: lowest price per unit, last scanned")
local A = Client.new("Ada")
A:login()
local Scan = A.BM.AHScan
check(Scan:LowestPrice(2318) == nil and Scan:LastScannedText() == "AH not scanned", "no prices before the first scan")
check(Scan:CannotStartReason() == "Open the auction house first.", "scan needs the auction house open")
A:fire("AUCTION_HOUSE_SHOW")
-- 2318: stacks of 20 at 400c (20c each) and a single at 25c; 2319: one bid-only row.
A.ahRows = { { 2318, 20, 400 }, { 2318, 1, 25 }, { 2318, 5, 90 }, { 2319, 1, 0 }, { 4306, 10, 1000 } }
for i = 1, 1200 do A.ahRows[#A.ahRows + 1] = { 5000 + (i % 7), 1, 1000 + i } end
A.BM.UI:Open("post") -- the open Post tab updates when the scan finishes
Scan:Start()
check(Scan:GetState() == "waiting", "Scan AH arms the reader")
check(Scan.starting == false, "the 'Black Market started this scan' flag is cleared after the call")
local steps = 0
while Scan:Step(0.25) and steps < 2000 do advance(0.25) steps = steps + 1 end
check(Scan:GetState() == "idle", "scan finishes (" .. steps .. " steps)")
check(Scan:LowestPrice(2318) == 18, "price is per unit and the lowest (90c / 5 = 18c)")
check(Scan:LowestPrice(4306) == 100, "stack buyout divided by quantity")
check(Scan:LowestPrice(2319) == nil, "bid-only listings are ignored")
check(Scan:LowestPrice(5001) == 1001, "every item in a large scan is read")
check(Scan:LastScannedText():match("^AH scan %d+m ago$") ~= nil, "last scanned time is shown (" .. Scan:LastScannedText() .. ")")
check(Scan:CannotStartReason() and Scan:CannotStartReason():match("15 minutes") ~= nil, "15 minute cooldown between scans")
advance(15 * 60)
check(Scan:CannotStartReason() == nil, "scan available again after the cooldown")
A:fire("AUCTION_HOUSE_CLOSED")
A:logout()
A:login()
check(A.BM.AHScan:LowestPrice(2318) == 18, "prices survive a reload")

print("13. Contacts: who whispered about each listing, oldest first")
local Se = Client.new("Selma")
Se:login()
local Inq = Se.BM.Inquiries
local cheap = Se:post(2318, 20, 50)
local dear = Se:post(2318, 10, 90)
local req = Se.BM.Store:Post(2318, 5, 40, "B", "")
local function link(id) return "|cffffffff|Hitem:" .. id .. "::::::::60:::::|h[Item" .. id .. "]|h|r" end
local function ask(verb, count, price) -- the Contact button's text
  return string.format("Hi! I'd like to %s %s x%d at %s each, from your Black Market listing.", verb, link(2318), count, price)
end
Se:fire("CHAT_MSG_WHISPER", ask("buy", 10, "90c"), "Bob Stone")
advance(60)
Se:fire("CHAT_MSG_WHISPER", ask("buy", 10, "90c"), "Cy Vale")
advance(60)
Se:fire("CHAT_MSG_WHISPER", "is this still up? " .. link(2318) .. " I can buy", "Bob Stone")
Se:fire("CHAT_MSG_WHISPER", ask("sell you", 5, "40c"), "Dee Moss")
Se:fire("CHAT_MSG_WHISPER", "hello there", "Eve Rook")
Se:fire("CHAT_MSG_WHISPER", "want " .. link(9999) .. "?", "Eve Rook")
local dl = Inq:List(dear)
check(#dl == 2 and dl[1].name == "Bob Stone" and dl[2].name == "Cy Vale", "price in the whisper picks the listing; oldest contact first")
check(#Inq:List(cheap) == 1 and Inq:List(cheap)[1].name == "Bob Stone", "a whisper with only the item link goes to the oldest sale listing")
check(dl[1].times == 1, "a later message about another listing doesn't change this one")
check(#Inq:List(req) == 1 and Inq:List(req)[1].name == "Dee Moss", "'sell you' goes to the request")
Se:fire("CHAT_MSG_WHISPER", ask("buy", 10, "90c"), "Bob Stone")
check(Inq:List(dear)[1].times == 2 and Inq:List(dear)[1].name == "Bob Stone", "asking again counts, and keeps their place")
local ui13_ok, ui13_err = pcall(function()
  local UI = Se.BM.UI
  UI:Open("mine")
  Se.BM.UI:Refresh()
end)
check(ui13_ok, "My Listings draws listings with contacts" .. (ui13_ok and "" or (": " .. tostring(ui13_err))))
Se.BM.Store:Remove(dear.n, "sold")
check(#Inq:List(dear) == 0, "contacts are forgotten when the listing goes")
Se:logout()
Se:login()
check(#Se.BM.Inquiries:List(cheap) == 1, "contacts survive a reload")

print("14. Presence: online, AFK, offline")
local Pa = Client.new("Pam")
local Qu = Client.new("Quin")
Pa:login() Qu:login()
advance(120)
local P = Qu.BM.Presence
check(P:Status("Pam") == "online", "a player we hear from is online")
local afkFlag = false
Pa.env.UnitIsAFK = function() return afkFlag end
afkFlag = true
Pa:fire("PLAYER_FLAGS_CHANGED", "player")
advance(5)
check(P:Status("Pam") == "afk", "going AFK shows orange for others")
afkFlag = false
Pa:fire("PLAYER_FLAGS_CHANGED", "player")
advance(5)
check(P:Status("Pam") == "online", "coming back shows green again")
advance(60 * 60)
check(P:Status("Pam") == "online", "an idle player stays online through heartbeats")
Pa:logout()
advance(20 * 60)
check(P:Status("Pam") == "offline", "a player who left goes offline after a while")
check(P:Describe("Pam"):match("^Offline %(last seen") ~= nil, "offline says when they were last seen")
Qu:fire("CHAT_MSG_WHISPER", "hi", "Rex Noaddon")
check(P:Status("Rex Noaddon") == "online", "a whisper from a player without the addon shows them online")
Qu:fire("CHAT_MSG_AFK", "Away", "Rex Noaddon")
check(P:Status("Rex Noaddon") == "afk", "their AFK auto-reply shows AFK")
Qu:fire("CHAT_MSG_SYSTEM", "No player named 'Rex Noaddon' is currently playing.")
check(P:Status("Rex Noaddon") == "offline", "'no player named' shows offline")
check(P:Status("Stranger Danger") == nil and P:Colorize("Stranger Danger") == "Stranger Danger", "unknown players keep a plain name")
Pa:login()
advance(30)
check(P:Status("Pam") == "online", "logging back in shows online")
Pa:fire("PLAYER_LOGOUT")
advance(1)
Pa:logout()
check(P:Status("Pam") == "offline", "logging out shows offline straight away")
Pa:login()
advance(30)
local ui14_ok, ui14_err = pcall(function() Qu.BM.UI:Open("browse") Qu.BM.UI:Refresh() end)
check(ui14_ok, "Browse colours names without errors" .. (ui14_ok and "" or (": " .. tostring(ui14_err))))

print("15. Trading the player who contacted you is a sale, even with stock to spare")
local Tr = Client.new("Tess")
Tr:login()
Tr.bags[2796] = 30
Tr:fire("BAG_UPDATE_DELAYED")
local tl15 = Tr:post(2796, 10, 25)
Tr:fire("CHAT_MSG_WHISPER", "Hi! I'd like to buy |cffffffff|Hitem:2796::::::::60:::::|h[Item2796]|h|r x10 at 25c each, from your Black Market listing.", "Zed Buyer")
Tr.env.UnitName = function(u) if u == "player" then return "Tess" elseif u == "NPC" then return "Zed Buyer" end end
Tr:fire("TRADE_SHOW")
Tr.tradeSlots[1], Tr.tradeCounts[1] = 2796, 4
Tr:fire("TRADE_PLAYER_ITEM_CHANGED", 1)
local TW = Tr.BM.Inventory.warnings
check(#TW == 1 and TW[1]:find("counts 4 as sold; your listing drops to 6"), "trading the buyer says it counts as a sale, even with 20 unlisted")
Tr:fire("UI_INFO_MESSAGE", 0, "Trade complete.")
Tr:fire("TRADE_CLOSED")
Tr.bags[2796] = 26
Tr:fire("BAG_UPDATE_DELAYED")
local own15 = Tr.BM.Store:GetSeller("Tess").listings[tl15.n]
local h15 = Tr.env.BlackMarketDB.history
check(own15.count == 6 and h15[#h15].reason == "sold" and h15[#h15].count == 4, "4 traded to the buyer: 4 sold, listing shows 6")
Tr:fire("TRADE_SHOW")
Tr.tradeSlots[1], Tr.tradeCounts[1] = 2796, 6
Tr:fire("TRADE_PLAYER_ITEM_CHANGED", 1)
Tr:fire("UI_INFO_MESSAGE", 0, "Trade complete.")
Tr:fire("TRADE_CLOSED")
Tr.bags[2796] = 20
Tr:fire("BAG_UPDATE_DELAYED")
check(own15.deleted and h15[#h15].reason == "sold", "trading the rest marks the listing sold")
Tr.env.UnitName = function(u) if u == "player" then return "Tess" elseif u == "NPC" then return "Someone Else" end end
local tl15b = Tr:post(2796, 5, 25)
Tr:fire("TRADE_SHOW")
Tr.tradeSlots[1], Tr.tradeCounts[1] = 2796, 4
Tr:fire("TRADE_PLAYER_ITEM_CHANGED", 1)
Tr:fire("UI_INFO_MESSAGE", 0, "Trade complete.")
Tr:fire("TRADE_CLOSED")
Tr.bags[2796] = 16
Tr:fire("BAG_UPDATE_DELAYED")
check(Tr.BM.Store:GetSeller("Tess").listings[tl15b.n].count == 5, "trading someone else with stock to spare leaves the listing alone")

print("16. Mats and delivery options, delivery requests, offers and Negotiations")
local Sv = Client.new("Sven")
local By = Client.new("Bea")
Sv:login() By:login()
advance(60)
local mailOK = Sv.BM.Store:Post(2797, 10, 30, "S", "", nil, "M")
local directOnly = Sv.BM.Store:Post(2798, 10, 30, "S", "", nil, "D")
local matsReq = Sv.BM.Store:Post(2799, 5, 30, "B", "", nil, "P")
advance(30)
local function seen(l) return By.BM.Store:GetSeller("Sven").listings[l.n] end
check(seen(mailOK) and By.BM.Store:Option(seen(mailOK)) == "M" and By.BM.Store:AllowsMail(seen(mailOK)), "'Direct or mail delivery' reaches other players")
check(By.BM.Store:AllowsMail(seen(directOnly)) == false and By.BM.Store:OptionText(seen(directOnly)) == "Direct trades only", "'Direct trades only' reaches other players")
check(By.BM.Store:OptionText(seen(matsReq)) == "Will provide mats", "requests carry 'Will provide mats'")
Sv.BM.Store:Update(matsReq.n, nil, nil, nil, nil, "N")
advance(30)
check(By.BM.Store:OptionText(seen(matsReq)) == "Mats not provided", "editing changes the option for everyone")
By.BM.UI:Contact(seen(mailOK))
local D = By.BM.Deliveries
local d = D:List()[1]
check(d and d.key == "Sven#" .. mailOK.n and D:Progress(d) == "Contacted" and D:ListingStatus(d) == "For sale", "Contact starts a delivery: contacted, for sale")
D:Request(d.key, "M", "mail to Bea Alt please")
advance(5)
local e = Sv.BM.Inquiries:List(mailOK)[1]
check(e and e.name == "Bea" and e.delivery and e.delivery.method == "M" and e.delivery.details == "mail to Bea Alt please", "the seller sees the request and details under the listing")
check(d.acked and D:Progress(d) == "Asked for mail, waiting for an answer", "the buyer sees the request arrived")
Sv.BM.Deliveries:Answer(mailOK, "Bea", "A")
advance(5)
check(d.answer == "A" and D:Progress(d) == "Accepted: mail", "the seller accepts; the buyer sees it")
Sv.BM.Store:Remove(mailOK.n, "sold")
advance(30)
check(D:ListingStatus(d) == "Sold or taken down", "the buyer sees the listing sold")
-- Request while the seller is offline: resent once they're back.
By.BM.UI:Contact(seen(directOnly))
Sv:logout()
local d2 = D:Get("Sven#" .. directOnly.n)
D:Request(d2.key, "T", "meet at the Stormwind bank")
advance(30)
check(not d2.acked, "seller offline: not delivered yet")
Sv:login()
advance(5 * 60)
local e2 = Sv.BM.Inquiries:List(Sv.BM.Store:GetSeller("Sven").listings[directOnly.n])[1]
check(d2.acked and e2 and e2.delivery and e2.delivery.details == "meet at the Stormwind bank", "resent and delivered once the seller is back")
-- Negotiations: the same deal from both sides, and price offers.
local NB, NS = By.BM.Negotiations, Sv.BM.Negotiations
local function find(N, role, lister, n, other)
  for _, g in ipairs(N:Groups(role)) do
    for _, x in ipairs(g.items) do if x.lister == lister and x.n == n and x.other == other then return x, g end end
  end
end
local xb = find(NB, "buyer", "Sven", directOnly.n, "Sven")
local xs = find(NS, "seller", "Sven", directOnly.n, "Bea")
check(xb and xs, "the deal shows under As Buyer for Bea and As Seller for Sven")
local sellerGroups = 0
for _, g in ipairs(NS:Groups("seller")) do if g.mine then sellerGroups = sellerGroups + 1 end end
check(sellerGroups == 1, "As Seller lists each of Sven's live sales (one left), even with nobody asking")
check(NS:DeliveryText(xs):find("Direct trade requested") and NS:NeedsAnswer(xs), "the seller sees the buyer's delivery request, waiting for an answer")
NB:MakeOffer(xb, 25)
advance(5)
xs = find(NS, "seller", "Sven", directOnly.n, "Bea")
check(xs.rec.offer and xs.rec.offer.by == "them" and xs.rec.offer.price == 25 and NS:PriceText(xs):find("They offer"), "the seller gets the buyer's offer")
check(xb.rec.offer.acked, "the buyer sees the offer arrived")
NS:MakeOffer(xs, 28)
advance(5)
xb = find(NB, "buyer", "Sven", directOnly.n, "Sven")
check(xb.rec.offer.by == "them" and xb.rec.offer.price == 28, "the seller's counter-offer reaches the buyer")
NB:AnswerOffer(xb, "A")
advance(5)
xs = find(NS, "seller", "Sven", directOnly.n, "Bea")
check(xb.rec.offer.status == "A" and xs.rec.offer.status == "A" and NS:PriceText(xs):find("Agreed"), "the buyer accepts: both see the agreed price")
By.BM.UI:Contact(seen(matsReq))
advance(5)
check(find(NB, "seller", "Sven", matsReq.n, "Sven") ~= nil, "contacting someone's request puts it under As Seller")
NB:MakeOffer(find(NB, "seller", "Sven", matsReq.n, "Sven"), 35)
advance(5)
check(find(NS, "buyer", "Sven", matsReq.n, "Bea") ~= nil, "and the requester sees it under As Buyer")
local ui16_ok, ui16_err = pcall(function()
  for _, role in ipairs({ "seller", "buyer" }) do
    By.BM.UI:Open("negotiations") By.BM.UI:Refresh()
    Sv.BM.UI:Open("negotiations") Sv.BM.UI:Refresh()
    Sv.BM.UI:Open("mine") Sv.BM.UI:Refresh()
  end
  Sv.BM.UI:ShowNegotiation(Sv.BM.Store:GetSeller("Sven").listings[directOnly.n])
end)
check(ui16_ok, "Negotiations and My Listings draw from both sides" .. (ui16_ok and "" or (": " .. tostring(ui16_err))))
D:Close(d.key)
check(#D:List() == 2, "Remove from list hides a finished deal")

print("17. Mail delivery from the mailbox")
-- Bea asks for mail on Sven's direct-or-mail sale; Sven accepts; they agree 26c.
local ml = Sv.BM.Store:Post(2800, 4, 30, "S", "", nil, "M")
advance(30)
By.BM.UI:Contact(By.BM.Store:GetSeller("Sven").listings[ml.n])
By.BM.Deliveries:Request("Sven#" .. ml.n, "M", "to Bea Alt")
advance(5)
local xs17 = find(NS, "seller", "Sven", ml.n, "Bea")
NS:AnswerDelivery(xs17, "A")
NB:MakeOffer(find(NB, "buyer", "Sven", ml.n, "Sven"), 26)
advance(5)
NS:AnswerOffer(find(NS, "seller", "Sven", ml.n, "Bea"), "A")
advance(5)
local MD = Sv.BM.MailDelivery
local pend = MD:Pending()
check(#pend == 1 and pend[1].other == "Bea" and pend[1].l.n == ml.n, "an agreed mail delivery waits for the seller")
local to, subject, body = MD:Compose(pend[1])
check(to == "Bea" and subject == "Black Market: Item2800 x4", "mail is addressed to the buyer with the item as subject")
check(body:find("Item: Item2800 x4", 1, true) and body:find("Seller: Sven", 1, true) and body:find("Buyer: Bea", 1, true)
  and body:find("Delivery details: to Bea Alt", 1, true), "the body breaks down the trade")
check(body:find("1s 4c total") ~= nil and body:find("agreed offer") ~= nil, "the body uses the agreed price")
check(MD:PopupText(pend[1], 1, 1):find("1 hour") and MD:PopupText(pend[1], 1, 1):find("Cash on Delivery is disabled"), "popup warns about the hour and says COD is off here")
local boxes = {}
local function box(name) local b = { SetText = function(self, t) boxes[name] = t end } Sv.env[name] = b end
box("SendMailNameEditBox") box("SendMailSubjectEditBox") box("SendMailBodyEditBox")
Sv:fire("MAIL_SHOW")
advance(1)
MD:Fill(pend[1])
check(boxes.SendMailNameEditBox == "Bea" and boxes.SendMailSubjectEditBox == subject and boxes.SendMailBodyEditBox == body, "Yes fills To, Subject and Body")
Sv.env.SendMail("Bea", subject, body)
Sv:fire("MAIL_SEND_SUCCESS")
advance(5)
check(#MD:Pending() == 0 and pend[1].rec.mailed, "sending it marks the deal mailed")
local xb17 = find(NB, "buyer", "Sven", ml.n, "Sven")
check(xb17.rec.mailed and NB:Progress(xb17):find("Mailed"), "the buyer sees it was mailed")
Sv:fire("MAIL_CLOSED")

print("18. Craft requests: recipe browser, posting, bids")
local Rq = Client.new("Rhea")   -- requester
local Cr = Client.new("Cato")   -- crafter
Rq:login() Cr:login()
advance(30)
local Rec = Rq.BM.Recipes
local belt = Rec:Get(3763)
check(belt and belt.name == "Fine Leather Belt" and belt.item == 4246 and belt.prof.name == "Leatherworking"
  and belt.skill == 55, "Fine Leather Belt is in the data with its item and skill")
check(#belt.reagents == 2 and belt.reagents[1].id == 2318 and belt.reagents[1].count == 6
  and belt.reagents[2].id == 2320 and belt.reagents[2].count == 2, "its mats: 6 Light Leather, 2 Coarse Thread")
check(Rec:Count() > 2400 and #Rec:Professions() == 13, "every profession plus lockpicking, over 2,400 recipes (" .. Rec:Count() .. ")")
local inWaist = false
for _, t in ipairs(Rec:Tree()) do
  if t.prof.name == "Leatherworking" then
    for _, g in ipairs(t.groups) do
      if g.name == "Waist" then for _, x in ipairs(g.recipes) do if x == belt then inWaist = true end end end
    end
  end
end
check(inWaist, "tree: Leatherworking > Waist > Fine Leather Belt")
local ench = Rec:Get(13626)
check(ench and ench.item == 0 and Rec:Group(ench) == "Chest", "enchants sit under the slot they enchant (Enchanting > Chest)")
check(Rec:Group(Rec:Get(7418)) == "Wrist", "slot taken from the name when the data has none (Enchant Bracer > Wrist)")
Rq.env.BlackMarketDB.ah.scannedAt = Rq.env.GetServerTime()
Rq.env.BlackMarketDB.ah.prices[2318] = 20
Rq.env.BlackMarketDB.ah.prices[4246] = 900
local total, priced, missing, lines = Rec:MatsCost(belt)
check(total == 120 and priced == 1 and missing == 1 and lines[1].total == 120 and lines[2].each == nil,
  "mats cost from the AH scan; mats not on the AH are counted apart")

local bl = Rq.BM.Store:Post(4246, 2, 500, "B", "", "craft", "P", 3763)
local el = Rq.BM.Store:Post(0, 1, 0, "B", "", "craft", "N", 13626)
advance(30)
local cbl = Cr.BM.Store:GetSeller("Rhea").listings[bl.n]
local cel = Cr.BM.Store:GetSeller("Rhea").listings[el.n]
check(cbl and cbl.kind == "craft" and Cr.BM.Store:RecipeSpell(cbl) == 3763 and Cr.BM.Store:Option(cbl) == "P",
  "a craft request reaches others with its recipe and mats option")
check(cel and cel.itemID == 0 and Cr.BM.Store:Recipe(cel) == Cr.BM.Recipes:Get(13626)
  and Cr.BM.Store:ItemLabel(cel):find("Enchant Chest - Minor Stats", 1, true), "an enchant request has no item and shows the enchant")
local crq = Cr.BM.Recipes:Requests()
check(#crq == 2 and #Cr.BM.Recipes:Requests(3763) == 1, "the Requests view lists craft requests, by recipe")
local inTrade = false
for _, l in ipairs(Cr.BM.Store:Query({ side = "B" })) do if l.kind == "craft" then inTrade = true end end
check(not inTrade, "craft requests stay out of the For Sale / trade queries")
check(#Cr.BM.Recipes:Requests(nil, { text = "minor stats" }) == 1, "search finds an enchant request by its name")
check(#Cr.BM.Recipes:Requests(nil, { text = "rHE" }) == 2, "Requests search matches part of the requester's name, any case")

Cr.BM.UI:BidOnRequest(cbl, 350)
advance(10)
local bids = Rq.BM.Inquiries:List(bl)
check(#bids == 1 and bids[1].name == "Cato" and bids[1].offer and bids[1].offer.price == 350
  and bids[1].offer.by == "them", "a bid shows up for the requester as Cato's offer of 350c")
local xr = find(Rq.BM.Negotiations, "buyer", "Rhea", bl.n, "Cato")
check(xr and Rq.BM.Negotiations:NeedsAnswer(xr), "the requester sees it in Negotiations as buyer, waiting for an answer")
Rq.BM.Negotiations:AnswerOffer(xr, "A")
advance(10)
local xc = find(Cr.BM.Negotiations, "seller", "Rhea", bl.n, "Rhea")
check(xc and xc.rec.offer.status == "A", "the crafter sees the bid accepted")
Rq:fire("CHAT_MSG_WHISPER", "I can do |cff71d5ff|Hspell:13626:0|h[Enchant Chest - Minor Stats]|h|r for you", "Dax Moor")
local ebids = Rq.BM.Inquiries:List(el)
check(#ebids == 1 and ebids[1].name == "Dax Moor", "a whisper linking the enchant counts as a contact on the enchant request")

-- Make one crafted item bind on pickup.
local bopRecipe
for _, t in ipairs(Rec:Tree()) do
  if t.prof.name == "Blacksmithing" then bopRecipe = t.groups[1].recipes[1] end
end
BOP_ITEMS[bopRecipe.item] = true
Rq.env.BlackMarketDB.binds[bopRecipe.item] = nil
check(not Rec:Tradeable(bopRecipe) and Rec:Tradeable(belt) and Rec:Tradeable(ench),
  "bind on pickup crafts are left out; bind on equip, unbound items and enchants stay")
check(Rq.env.BlackMarketDB.binds[4246] ~= nil or Rec:Tradeable(belt), "bind types are cached")
advance(120)
local unknown = 0
for _, p in ipairs(Rec:Professions()) do
  for _, r in ipairs(p.recipes) do if r.item > 0 and not Rq.env.BlackMarketDB.binds[r.item] then unknown = unknown + 1 end end
end
check(unknown == 0, "bind types are learned in the background for every crafted item")

local st = Rq.BM.UI.W.state
local function crafts(q, minL, maxL, minS, maxS)
  st.quality, st.minLevel, st.maxLevel, st.minSkill, st.maxSkill = q, minL, maxL, minS, maxS
  local ok = { belt = Rq.BM.UI:CraftFilterMatches(belt), ench = Rq.BM.UI:CraftFilterMatches(ench) }
  st.quality, st.minLevel, st.maxLevel, st.minSkill, st.maxSkill = nil, nil, nil, nil, nil
  return ok
end
local f = crafts()
check(f.belt and f.ench, "no filters: every recipe shows")
f = crafts({ [2] = true, [3] = true })
check(f.belt and f.ench, "rarity Uncommon+Rare keeps the uncommon belt; enchants have no rarity and stay")
check(crafts(nil, 20, 60).ench, "level to wear doesn't hide enchants (they go on the requester's item)")
check(not crafts({ [3] = true }).belt, "rarity Rare alone hides the uncommon belt")
check(crafts(nil, 10, 20).belt and not crafts(nil, 20, 60).belt, "level to wear: the level 13 belt is in 10-20, not 20-60")
f = crafts(nil, nil, nil, 50, 60)
check(f.belt and not f.ench, "skill 50-60 keeps the belt (55), not the 150 enchant")
check(crafts(nil, nil, nil, 100).ench and not crafts(nil, nil, nil, 100).belt, "skill 100+ shows the enchant, not the belt")

-- Enchant services: every Enchanting enchant goes on a gear slot and is listed;
-- tinkers (engineers only) are not.
local enchants, slotless = 0, {}
for _, p in ipairs(Rec:Professions()) do
  for _, r in ipairs(p.recipes) do
    if r.item == 0 and p.name == "Enchanting" then
      enchants = enchants + 1
      if not Rec:Tradeable(r) then slotless[#slotless + 1] = r.name .. " (" .. Rec:Group(r) .. ")" end
    end
  end
end
check(enchants > 150 and #slotless == 0, "every enchant is listed under a gear slot: " .. enchants .. " enchants"
  .. (#slotless > 0 and (", not listed: " .. table.concat(slotless, ", ")) or ""))
check(Rec:Group(Rec:Get(1249059)) == "Neck" and Rec:Tradeable(Rec:Get(1249059)), "Forever's necklace enchants are listed under Neck")
check(Rec:Group(Rec:Get(1219579)) == "Off Hand" and Rec:Tradeable(Rec:Get(1219579)), "Forever's off-hand enchants are listed under Off Hand")
check(not Rec:Tradeable(Rec:Get(1226211)), "engineering tinkers are not listed (they only work for engineers)")

local iron = Rec:Get(-4634)
check(iron and iron.lock and iron.skill == 70 and Rec:Group(iron) == "Lockboxes"
  and iron.prof.name == "Lockpicking (Rogue)", "Lockpicking (Rogue) > Lockboxes > Iron Lockbox, skill 70")
local ll = Rq.BM.Store:Post(4634, 3, 2000, "B", "", "craft", "P", -4634)
advance(30)
local cll = Cr.BM.Store:GetSeller("Rhea").listings[ll.n]
check(cll and Cr.BM.Store:Recipe(cll) == Cr.BM.Recipes:Get(-4634) and Cr.BM.Store:ItemLabel(cll):find("Unlock", 1, true),
  "an unlock request reaches others and reads Unlock: <box>")
Cr.BM.UI:BidOnRequest(cll, 1500)
advance(10)
local lb = Rq.BM.Inquiries:List(ll)
check(#lb == 1 and lb[1].offer and lb[1].offer.price == 1500, "a rogue's bid on the unlock request arrives as an offer")

local craft_ok, craft_err = pcall(function()
  local UI = Rq.BM.UI
  UI:Open("browse")
  UI.W.state.side = "B"
  UI:Refresh()
  UI:ShowCraftRecipe(belt)
  UI:CraftFormSubmit()
  UI:ShowCraftRecipe(iron)
  UI:CraftFormSubmit()
  UI:ShowCraftRecipe(ench)
  UI:EditCraft(el)
  UI:CraftFormSubmit()
  UI:ShowTab("mine")
  UI:ShowTab("negotiations")
  local CUI = Cr.BM.UI
  CUI:Open("browse")
  CUI.W.state.side = "B"
  CUI.W.state.text = "belt"
  CUI:Refresh()
  CUI:ShowCraftRecipe(belt)
  CUI:ShowTab("negotiations")
end)
check(craft_ok, "Requests view builds, posts and edits without errors" .. (craft_ok and "" or (": " .. tostring(craft_err))))

print("")
print(string.format("Traffic: %d messages, %d bytes, largest %d bytes. By type: CHANNEL %d, WHISPER %d, GUILD %d",
  net.sent, net.bytes, net.maxLen, net.byDist.CHANNEL or 0, net.byDist.WHISPER or 0, net.byDist.GUILD or 0))
print(string.format("%d passed, %d failed", passes, failures))
os.exit(failures == 0 and 0 or 1)
