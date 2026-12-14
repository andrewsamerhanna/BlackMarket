-- Black Market: auction house price scan. Keeps the lowest buyout per unit of
-- every item on the auction house, so the Post tab can suggest a price.
--
-- Uses the game's full ("replicate") scan, C_AuctionHouse.ReplicateItems,
-- which returns every listing at once. Forever behaviour, measured by
-- Andrew's forever-ah-analyst addon (2026-12-06):
--   * data arrives ~15-30 s after the call; the server allows one full scan
--     per 15 minutes (shared with any other addon's full scan);
--   * REPLICATE_ITEM_LIST_UPDATE fires ~125,000 times, so nothing runs per
--     event: a poller waits until GetNumReplicateItems is non-zero and
--     unchanged for SETTLE_S seconds, then rows are read once;
--   * rows are 0-based; field 3 is quantity, 10 buyout (per stack), 17 item ID.
-- A hook on ReplicateItems captures full scans started by other addons too
-- (Auctionator's replicate scan, Forever AH Analyst), so no scan is wasted.
-- Rows are read ROWS_PER_FRAME at a time so ~280,000 listings never freeze
-- the game. Read-only: the scan is a search, not an auction action.
local _, BM = ...
local U = BM.Util
local Scan = {}
BM.AHScan = Scan

local ROWS_PER_FRAME = 500
local SETTLE_S = 2
local POLL_S = 0.25
local TIMEOUT_S = 120
Scan.COOLDOWN_S = 15 * 60

local state = "idle"   -- idle, waiting, reading
local armedAt, gotEvent, lastCount, stableSince, sinceLastPoll = 0, false, nil, nil, 0
local reader            -- coroutine while reading
local steps = 0
local progress = 0
local ahOpen = false

local function cah(name)
  return type(C_AuctionHouse) == "table" and C_AuctionHouse[name] or nil
end

local function db() return BM.db.ah end

----------------------------------------------------------------------
-- Queries used by the UI
----------------------------------------------------------------------
-- Lowest buyout per unit from the last scan, or nil if the item wasn't on
-- the auction house (or there was no scan yet). Second value: scan time.
function Scan:LowestPrice(itemID)
  local d = BM.db and db()
  if not d or not d.scannedAt or not itemID then return nil end
  return d.prices[itemID], d.scannedAt
end

-- Time of the last finished scan, or nil.
function Scan:LastScanned()
  return BM.db and db().scannedAt
end

-- "AH scan 2h ago" / "AH not scanned", for the window's status line.
function Scan:LastScannedText()
  local t = self:LastScanned()
  if not t then return "AH not scanned" end
  return "AH scan " .. U.Age(t) .. " ago"
end

function Scan:CooldownLeft()
  return math.max(0, (db().lastReplicate or 0) + Scan.COOLDOWN_S - U.Now())
end

function Scan:IsAvailable() return cah("ReplicateItems") ~= nil end
function Scan:IsAHOpen() return ahOpen end

-- state ("idle", "waiting", "reading") and reading progress 0..1.
function Scan:GetState() return state, progress end

-- Why the Scan button can't run right now, or nil if it can.
function Scan:CannotStartReason()
  if not self:IsAvailable() then return "This client has no full auction house scan." end
  if state ~= "idle" then return "A scan is already running." end
  if not ahOpen then return "Open the auction house first." end
  local left = self:CooldownLeft()
  if left > 0 then
    return string.format("The game allows one full scan every 15 minutes. Next scan in %d:%02d.", math.floor(left / 60), left % 60)
  end
  return nil
end

----------------------------------------------------------------------
-- Reading
----------------------------------------------------------------------
local function Read(count)
  local getInfo = cah("GetReplicateItemInfo")
  local prices, items, priced = {}, 0, 0
  for i = 0, count - 1 do
    local _, _, qty, _, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = getInfo(i)
    if itemID and buyout and buyout > 0 then
      if not qty or qty < 1 then qty = 1 end
      local unit = math.floor(buyout / qty)
      local old = prices[itemID]
      if not old then items = items + 1 end
      if not old or unit < old then prices[itemID] = unit end
      priced = priced + 1
    end
    if i % ROWS_PER_FRAME == ROWS_PER_FRAME - 1 then
      progress = (i + 1) / count
      coroutine.yield()
    end
  end
  return prices, items, priced
end

local function Finish(prices, items, count)
  local d = db()
  d.prices = prices
  d.scannedAt = U.Now()
  d.items = items
  d.listings = count
  state, reader, progress = "idle", nil, 0
  BM:Print(string.format("Auction house scanned: lowest prices for %d items from %d listings.", items, count))
  BM:Fire("AH_SCAN_DONE")
end

-- One frame of work. Called from the driver frame's OnUpdate (and by the
-- simulator directly). Returns true while there's more to do.
function Scan:Step(elapsed)
  if state == "waiting" then
    sinceLastPoll = sinceLastPoll + (elapsed or POLL_S)
    if sinceLastPoll < POLL_S then return true end
    sinceLastPoll = 0
    local now = GetTime()
    if now - armedAt > TIMEOUT_S then
      state = "idle"
      BM:Print("No auction house data arrived after " .. TIMEOUT_S .. " seconds. Try again once the 15 minute cooldown is over.")
      BM:Fire("AH_SCAN_STATE")
      return false
    end
    if not gotEvent then return true end
    local count = cah("GetNumReplicateItems")() or 0
    if count <= 0 then return true end
    if count ~= lastCount then
      lastCount, stableSince = count, now
    elseif now - stableSince >= SETTLE_S then
      state, progress = "reading", 0
      reader = coroutine.create(Read)
      local ok, err = coroutine.resume(reader, count)
      if not ok then state, reader = "idle", nil geterrorhandler()(err) end
      BM:Fire("AH_SCAN_STATE")
    end
    return true
  elseif state == "reading" then
    local ok, prices, items = coroutine.resume(reader)
    if not ok then
      state, reader = "idle", nil
      BM:Print("Auction house scan failed: " .. tostring(prices))
      BM:Fire("AH_SCAN_STATE")
      return false
    end
    if coroutine.status(reader) == "dead" then
      Finish(prices, items, lastCount)
      return false
    end
    steps = steps + 1
    if steps % 30 == 0 then BM:Fire("AH_SCAN_STATE") end -- progress on the Scan button
    return true
  end
  return false
end

local driver
local function RunDriver()
  if not driver then
    driver = CreateFrame("Frame")
    driver:SetScript("OnUpdate", function(self, elapsed)
      if not Scan:Step(elapsed) then self:Hide() end
    end)
  end
  driver:Show()
end

-- Any full scan, ours or another addon's, arms the reader.
local function Arm()
  db().lastReplicate = U.Now()
  if state ~= "idle" then return end
  state = "waiting"
  armedAt, gotEvent, lastCount, stableSince, sinceLastPoll = GetTime(), false, nil, nil, 0
  BM:Print("Scanning the auction house. The data takes about 30 seconds to arrive.")
  BM:Fire("AH_SCAN_STATE")
  RunDriver()
end

function Scan:Start()
  local why = self:CannotStartReason()
  if why then return BM:Print(why) end
  -- Other addons hook this call too. While starting is set, Forever AH
  -- Analyst leaves the scan to us (no capture, no Save & Analyze popup).
  self.starting = true
  local ok, err = pcall(C_AuctionHouse.ReplicateItems) -- the hook below arms the reader
  self.starting = false
  if not ok then geterrorhandler()(err) end
end

function Scan:Init()
  BM:RegisterEvent("AUCTION_HOUSE_SHOW", function() ahOpen = true BM:Fire("AH_SCAN_STATE") end)
  BM:RegisterEvent("AUCTION_HOUSE_CLOSED", function() ahOpen = false BM:Fire("AH_SCAN_STATE") end)
  BM:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE", function()
    if state == "waiting" then gotEvent = true end
  end)
  if cah("ReplicateItems") and hooksecurefunc then
    hooksecurefunc(C_AuctionHouse, "ReplicateItems", Arm)
  end
end
