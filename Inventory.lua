-- Black Market: keeps your listings honest about what you actually have.
--  * Counts each listed item in your bags and bank (bank as of your last visit).
--  * Warns when a listed item is put in the mail, a trade, or the auction house,
--    and flags it in tooltips while a vendor is open.
--  * Keeps the listed quantity in step with what you hold. When items leave
--    (used, vendored, mailed, traded, auctioned, destroyed) and you're left
--    with fewer than you listed, the listing drops to what you have left, and
--    is removed at zero. Trading it to the player who contacted you about it
--    counts as a sale.
--  * Blocks soulbound items from being listed for sale.
-- Only "for sale" listings are touched; requests are left alone.
local _, BM = ...
local U = BM.Util
local Inv = {}
BM.Inventory = Inv

local ctx = { merchant = false, mail = false, trade = false, auction = false, bank = false }
local warned = {}          -- [context .. itemID] = quantity we last warned about; cleared when the item leaves the window
local tradePartner = nil
local recent = { context = nil, partner = nil, untilTime = 0 } -- what just moved items out
local lastHeld = {}        -- [itemID] = bags + bank at the last check

local CONTEXT_WORDS = {
  mail = { "mail", "mailed" },
  trade = { "trade", "traded" },
  auction = { "post on the auction house", "auctioned" },
  merchant = { "sell to a vendor", "vendored" },
  used = { "use", "used or destroyed" },
}

----------------------------------------------------------------------
-- Counting
----------------------------------------------------------------------
local function ItemCount(itemID, includeBank)
  if C_Item and C_Item.GetItemCount then return C_Item.GetItemCount(itemID, includeBank) or 0 end
  if GetItemCount then return GetItemCount(itemID, includeBank) or 0 end
  return 0
end

local function BankCache()
  local me = BM:Me()
  BM.db.bank[me] = BM.db.bank[me] or {}
  return BM.db.bank[me]
end

function Inv:BagCount(itemID)
  return ItemCount(itemID, false)
end

-- Returns count, known. known=false means we've never seen this character's
-- bank and the client didn't report one either.
function Inv:BankCount(itemID)
  local live = ItemCount(itemID, true) - ItemCount(itemID, false)
  if ctx.bank then return math.max(0, live), true end
  local cached = BankCache()[itemID]
  if live > 0 then return live, true end
  if cached then return cached, true end
  return 0, BankCache().__visited == true
end

local function ListedForSale(itemID)
  for _, l in ipairs(BM.Store:OwnListingsForItem(itemID)) do
    if l.side == "S" then return l end
  end
end

local function ListedItemIDs()
  local ids = {}
  for _, l in ipairs(BM.Store:ListingsFor(BM:Me())) do
    if l.side == "S" then ids[l.itemID] = true end
  end
  return ids
end

-- Everything we hold: bags plus bank (bank as of the last visit).
function Inv:HeldCount(itemID)
  return self:BagCount(itemID) + (self:BankCount(itemID))
end

-- How many more of this item we could list for sale: everything we hold
-- (bags + bank) minus what our other for-sale listings already promise.
-- exceptN skips one listing (the one being edited). Returns available,
-- held, alreadyListed.
function Inv:Available(itemID, exceptN)
  local held = self:HeldCount(itemID)
  local listed = 0
  for _, l in ipairs(BM.Store:OwnListingsForItem(itemID)) do
    if l.side == "S" and l.n ~= exceptN then listed = listed + l.count end
  end
  return math.max(0, held - listed), held, listed
end

-- Quantity the Max button fills in: what's in your bags, capped by what's
-- still unlisted.
function Inv:MaxToList(itemID, exceptN)
  return math.min(self:BagCount(itemID), (self:Available(itemID, exceptN)))
end

-- True when every copy of the item in our bags is soulbound.
function Inv:AllCopiesBound(itemID)
  if not (C_Container and C_Container.GetContainerNumSlots and C_Container.GetContainerItemInfo) then return false end
  local found, unbound = false, false
  for bag = 0, (NUM_BAG_SLOTS or 4) do
    for slot = 1, (C_Container.GetContainerNumSlots(bag) or 0) do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID == itemID then
        found = true
        if not info.isBound then unbound = true end
      end
    end
  end
  return found and not unbound
end

-- Why this item can't be listed (side "S" sell / "B" request), or nil.
function Inv:CannotListReason(itemID, side)
  local why = BM.Store:UntradeableReason(itemID)
  if why then return why end
  if side ~= "B" and self:AllCopiesBound(itemID) then return "soulbound" end
end

function Inv:SnapshotBank()
  if not ctx.bank then return end
  local cache = BankCache()
  cache.__visited = true
  for itemID in pairs(ListedItemIDs()) do
    cache[itemID] = math.max(0, ItemCount(itemID, true) - ItemCount(itemID, false))
  end
end

----------------------------------------------------------------------
-- Warnings and auto-cancel
----------------------------------------------------------------------
local function ItemText(itemID)
  local link = C_Item and C_Item.GetItemInfo and select(2, C_Item.GetItemInfo(itemID))
  return link or ("item " .. itemID)
end

-- Our own warning window. We deliberately don't use StaticPopup: addon
-- popups there can taint Blizzard's own dialogs (delete item, etc.).
Inv.warnings = {}
local warnFrame
local function ShowWarning(msg)
  table.insert(Inv.warnings, msg)
  if not warnFrame then
    warnFrame = CreateFrame("Frame", "BlackMarketWarning", UIParent, "BasicFrameTemplateWithInset")
    warnFrame:SetSize(380, 170)
    warnFrame:SetPoint("TOP", 0, -180)
    warnFrame:SetFrameStrata("DIALOG")
    warnFrame:EnableMouse(true)
    if warnFrame.TitleText then warnFrame.TitleText:SetText("Black Market") end
    warnFrame.text = warnFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
    warnFrame.text:SetPoint("TOPLEFT", 18, -36)
    warnFrame.text:SetPoint("TOPRIGHT", -18, -36)
    warnFrame.text:SetJustifyH("CENTER")
    local ok = CreateFrame("Button", nil, warnFrame, "UIPanelButtonTemplate")
    ok:SetSize(100, 22)
    ok:SetPoint("BOTTOM", 0, 14)
    ok:SetText(OKAY or "OK")
    ok:SetScript("OnClick", function() warnFrame:Hide() end)
    tinsert(UISpecialFrames, "BlackMarketWarning")
  end
  warnFrame.text:SetText(msg)
  warnFrame:Show()
end

-- Total listed for sale of an item across our listings.
local function ListedTotal(itemID)
  local n = 0
  for _, l in ipairs(BM.Store:OwnListingsForItem(itemID)) do
    if l.side == "S" then n = n + l.count end
  end
  return n
end

-- `count` of a listed item was just put in the mail, a trade or an auction.
-- Warn only when that leaves fewer than are listed: with 35 held and 15
-- listed, mailing 20 is fine and 21 warns. Items in a mail or trade slot are
-- still in the bags until it goes through, so held still includes them.
-- Warns again whenever the quantity changes or the item is put back in.
function Inv:Warn(context, itemID, count)
  local l = ListedForSale(itemID)
  if not l then return end
  count = count or 1
  local key = context .. itemID
  local listed, held = ListedTotal(itemID), self:HeldCount(itemID)
  local left = held - count
  local sale = context == "trade" and self:SaleListingFor(tradePartner, itemID)
  -- A trade to the buyer who asked always changes the listing, so say so.
  if left >= listed and not sale then warned[key] = nil return end
  if warned[key] == count then return end
  warned[key] = count
  local words = CONTEXT_WORDS[context]
  local after = math.max(0, left)
  local msg
  if sale then
    local sold = math.min(count, sale.count)
    msg = string.format("%s contacted you about your listing of %s.\n\nCompleting this trade %s.",
      tradePartner, ItemText(itemID), sold >= sale.count and "marks your listing as sold"
        or string.format("counts %d as sold; your listing drops to %d", sold, sale.count - sold))
  else
    msg = string.format("You're about to %s %d of %s. You have %d and %d %s listed on the Black Market.\n\n%s",
      words[1], count, ItemText(itemID), held, listed, listed == 1 and "is" or "are",
      after == 0 and "If you do, your listing is removed."
        or string.format("If you do, your listing drops to %d.", after))
  end
  ShowWarning(msg)
  BM:Print((msg:gsub("\n+", " ")))
end

-- The window no longer holds this item: placing it again warns again.
local function ClearWarned(context, present)
  for k in pairs(warned) do
    if k:sub(1, #context) == context then
      local id = tonumber(k:sub(#context + 1))
      if not present[id] then warned[k] = nil end
    end
  end
end

local function Context()
  for _, name in ipairs({ "merchant", "mail", "trade", "auction" }) do
    if ctx[name] then return name end
  end
  if recent.context and GetTime() < recent.untilTime then return recent.context end
  return "used"
end

local function OwnSellListings(itemID)
  local out = {}
  for _, l in ipairs(BM.Store:OwnListingsForItem(itemID)) do
    if l.side == "S" then out[#out + 1] = l end
  end
  return out
end

-- Compare what we hold with what we listed and shrink listings that now
-- promise more than we have. Only reacts to items leaving: listing more than
-- you carry (e.g. some are on an alt) is fine until your count drops.
-- Our for-sale listing of this item that `partner` contacted us about (most
-- recent contact wins), or nil. Contacts come from Inquiries (their whisper
-- linked the item); db.contacts covers the older single-contact record.
function Inv:SaleListingFor(partner, itemID)
  if not partner then return nil end
  local best, bestAt
  for _, l in ipairs(OwnSellListings(itemID)) do
    for _, c in ipairs(BM.Inquiries and BM.Inquiries:List(l) or {}) do
      if c.name == partner and (not bestAt or c.last > bestAt) then best, bestAt = l, c.last end
    end
    local old = BM.db.contacts[partner]
    if not best and old and old.key == l.key then best = l end
  end
  return best
end

local function Report(itemID, old, new, cut, reason, partner)
  local item = ItemText(itemID)
  if partner and new < 1 then
    BM:Print(string.format("Marked your listing of %s x%d as sold to %s.", item, old, partner))
  elseif partner then
    BM:Print(string.format("Sold %d of %s to %s. Your listing now shows %d.", cut, item, partner, new))
  elseif new < 1 then
    BM:Print(string.format("Removed your listing of %s: you have none left (%s).", item, reason))
  else
    BM:Print(string.format("Your listing of %s now shows %d (was %d): %d %s.", item, new, old, cut, reason))
  end
end

function Inv:Reconcile(itemID)
  if GetCursorInfo and GetCursorInfo() == "item" then return end -- mid-move or split; wait
  local held = self:HeldCount(itemID)
  local before = lastHeld[itemID]
  lastHeld[itemID] = held
  if not before or held >= before then return end
  local context = Context()

  -- A trade to the player who contacted us about the listing is a sale of
  -- what we traded them, even when we had enough unlisted to cover it.
  if context == "trade" then
    local partner = recent.partner or tradePartner
    local sale = self:SaleListingFor(partner, itemID)
    if sale then
      local old = sale.count
      local cut = math.min(old, before - held)
      BM.Store:Shrink(sale.n, old - cut, "sold")
      if old - cut < 1 and BM.db.contacts[partner] and BM.db.contacts[partner].key == sale.key then
        BM.db.contacts[partner] = nil
      end
      Report(itemID, old, old - cut, cut, "sold", partner)
    end
  end

  -- Anything still listed beyond what we hold shrinks, newest listings first.
  local listings = OwnSellListings(itemID)
  local listed = 0
  for _, l in ipairs(listings) do listed = listed + l.count end
  local excess = listed - held
  if excess <= 0 then return end
  table.sort(listings, function(a, b) return a.created > b.created end)
  local reason = CONTEXT_WORDS[context][2]
  for _, l in ipairs(listings) do
    if excess <= 0 then break end
    local cut = math.min(l.count, excess)
    excess = excess - cut
    local old = l.count
    BM.Store:Shrink(l.n, old - cut, reason)
    Report(itemID, old, old - cut, cut, reason)
  end
end

function Inv:ReconcileAll()
  for itemID in pairs(ListedItemIDs()) do self:Reconcile(itemID) end
end

----------------------------------------------------------------------
-- Mail
----------------------------------------------------------------------
-- Total of each item across all attachment slots, then warn per item.
local function ScanMail()
  local totals = {}
  for i = 1, (ATTACHMENTS_MAX_SEND or 12) do
    local link = GetSendMailItemLink and GetSendMailItemLink(i)
    local id = link and tonumber(link:match("item:(%d+)"))
    if id then
      local count = GetSendMailItem and select(4, GetSendMailItem(i))
      totals[id] = (totals[id] or 0) + (count or 1)
    end
  end
  ClearWarned("mail", totals)
  for id, count in pairs(totals) do Inv:Warn("mail", id, count) end
end

----------------------------------------------------------------------
-- Trade
----------------------------------------------------------------------
-- Slot 7 is "will not be traded", so only 1-6 count.
local function ScanTrade()
  local totals = {}
  for slot = 1, (MAX_TRADABLE_ITEMS or 6) do
    local link = GetTradePlayerItemLink and GetTradePlayerItemLink(slot)
    local id = link and tonumber(link:match("item:(%d+)"))
    if id then
      local count = GetTradePlayerItemInfo and select(3, GetTradePlayerItemInfo(slot))
      totals[id] = (totals[id] or 0) + (count or 1)
    end
  end
  ClearWarned("trade", totals)
  for id, count in pairs(totals) do Inv:Warn("trade", id, count) end
end

----------------------------------------------------------------------
-- Auction house
----------------------------------------------------------------------
-- Bag slot locks: when you place a bag item into an auction house sell slot
-- the client locks that bag slot. That's our cue to warn before posting.
local function OnItemLock(bag, slot)
  if not ctx.auction or not bag or not slot then return end
  local info = C_Container and C_Container.GetContainerItemInfo and C_Container.GetContainerItemInfo(bag, slot)
  if not (info and info.itemID) then return end
  if info.isLocked then
    Inv:Warn("auction", info.itemID, info.stackCount or 1)
  else
    warned["auction" .. info.itemID] = nil -- taken back out: warn again next time
  end
end

----------------------------------------------------------------------
-- Vendor
----------------------------------------------------------------------
local function MerchantBanner()
  local n = 0
  for itemID in pairs(ListedItemIDs()) do
    if Inv:BagCount(itemID) > 0 then n = n + 1 end
  end
  if n > 0 then
    BM:Print(string.format("%d of the items in your bags %s listed on the Black Market. Selling them to this vendor can lower your listing.",
      n, n == 1 and "is" or "are"))
  end
end

----------------------------------------------------------------------
-- Tooltips: tag listed items, louder while a vendor/mail/trade/AH is open.
----------------------------------------------------------------------
local function AddTooltipLines(tooltip, itemID)
  if not itemID then return end
  local l = ListedForSale(itemID)
  if not l then return end
  tooltip:AddLine(string.format("Black Market: listed x%d at %s each", l.count, U.MoneyPlain(l.price)), 0.6, 0.4, 1)
  if ctx.merchant or ctx.mail or ctx.trade or ctx.auction then
    tooltip:AddLine("Selling, mailing, trading or auctioning more than you have unlisted lowers your listing.", 1, 0.5, 0.2, true)
  end
end

local function HookTooltips()
  if TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum and Enum.TooltipDataType then
    TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
      if tooltip == GameTooltip or tooltip == ItemRefTooltip then AddTooltipLines(tooltip, data and data.id) end
    end)
  elseif GameTooltip and GameTooltip.HookScript then
    GameTooltip:HookScript("OnTooltipSetItem", function(tooltip)
      local _, link = tooltip:GetItem()
      AddTooltipLines(tooltip, link and tonumber(link:match("item:(%d+)")))
    end)
  end
end

----------------------------------------------------------------------
-- Wiring
----------------------------------------------------------------------
local function Open(name) ctx[name] = true end
-- Bags update a moment after a trade or mail goes through, sometimes after
-- the window has closed, so remember what just happened for a few seconds.
local function Remember(context, partner)
  recent.context, recent.partner, recent.untilTime = context, partner, GetTime() + 5
end
local function Close(name)
  ctx[name] = false
  for k in pairs(warned) do
    if k:sub(1, #name) == name then warned[k] = nil end
  end
end

function Inv:Init()
  HookTooltips()
  for itemID in pairs(ListedItemIDs()) do lastHeld[itemID] = self:HeldCount(itemID) end

  -- Start tracking an item as soon as we list it.
  BM:On("LISTING_CHANGED", function(l)
    if l.seller == BM:Me() and l.side == "S" and not l.deleted and lastHeld[l.itemID] == nil then
      lastHeld[l.itemID] = Inv:HeldCount(l.itemID)
    end
  end)

  BM:RegisterEvent("BANKFRAME_OPENED", function() Open("bank") Inv:SnapshotBank() Inv:ReconcileAll() end)
  BM:RegisterEvent("BANKFRAME_CLOSED", function() Inv:SnapshotBank() ctx.bank = false end)
  BM:RegisterEvent("PLAYERBANKSLOTS_CHANGED", function() Inv:SnapshotBank() Inv:ReconcileAll() end)
  BM:RegisterEvent("BAG_UPDATE_DELAYED", function()
    Inv:SnapshotBank()
    Inv:ReconcileAll()
    BM:Fire("INVENTORY_CHANGED")
  end)

  BM:RegisterEvent("MERCHANT_SHOW", function() Open("merchant") MerchantBanner() end)
  BM:RegisterEvent("MERCHANT_CLOSED", function() Close("merchant") end)

  BM:RegisterEvent("MAIL_SHOW", function() Open("mail") end)
  BM:RegisterEvent("MAIL_CLOSED", function() Close("mail") end)
  BM:RegisterEvent("MAIL_SEND_INFO_UPDATE", ScanMail)
  BM:RegisterEvent("MAIL_SEND_SUCCESS", function() Remember("mail") end)

  BM:RegisterEvent("TRADE_SHOW", function()
    Open("trade")
    tradePartner = BM.NormalizeName(UnitName("NPC"))
  end)
  BM:RegisterEvent("TRADE_CLOSED", function() Close("trade") end)
  BM:RegisterEvent("TRADE_PLAYER_ITEM_CHANGED", function() ScanTrade() end)
  BM:RegisterEvent("UI_INFO_MESSAGE", function(_, _, msg)
    if msg and ERR_TRADE_COMPLETE and msg == ERR_TRADE_COMPLETE then
      Remember("trade", tradePartner)
      BM.Deliveries:OnTraded(tradePartner)
    end
  end)

  BM:RegisterEvent("AUCTION_HOUSE_SHOW", function() Open("auction") end)
  BM:RegisterEvent("AUCTION_HOUSE_CLOSED", function() Close("auction") end)
  BM:RegisterEvent("ITEM_LOCK_CHANGED", function(_, bag, slot) OnItemLock(bag, slot) end)
end
