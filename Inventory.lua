-- Black Market: keeps your listings honest about what you actually have.
--  * Counts each listed item in your bags and bank (bank as of your last visit).
--  * Warns when a listed item is put in the mail, a trade, or the auction house,
--    and flags it in tooltips while a vendor is open.
--  * Cancels the listing once the item actually leaves: mail sent, trade
--    completed, auction posted, or sold to a vendor. Trading it to the player
--    who contacted you about it counts as a sale.
-- Only "for sale" listings are touched; "wanted" listings are left alone.
local _, BM = ...
local U = BM.Util
local Inv = {}
BM.Inventory = Inv

local ctx = { merchant = false, mail = false, trade = false, auction = false, bank = false }
local warned = {}          -- [context .. itemID] = true, reset when that window closes
local mailItems = {}       -- itemIDs currently attached to the outgoing mail
local mailSending = nil    -- snapshot of mailItems taken when SendMail was called
local tradeItems = {}      -- [slot] = itemID we put in the trade window
local tradePartner = nil
local merchantSnapshot = {}-- [itemID] = bag count when the vendor opened

local CONTEXT_WORDS = {
  mail = { "mail", "mailed" },
  trade = { "trade", "traded" },
  auction = { "post on the auction house", "auctioned" },
  merchant = { "sell to a vendor", "vendored" },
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

function Inv:Warn(context, itemID)
  local l = ListedForSale(itemID)
  if not l then return end
  local key = context .. itemID
  if warned[key] then return end
  warned[key] = true
  local words = CONTEXT_WORDS[context]
  local msg
  if context == "trade" and tradePartner and BM.db.contacts[tradePartner]
    and BM.db.contacts[tradePartner].key == l.key then
    msg = string.format("%s is listed for %s.\n\nCompleting this trade marks the listing as sold.",
      ItemText(itemID), tradePartner)
  else
    msg = string.format("%s is listed on the Black Market (x%d at %s each).\n\nIf you %s it, the listing will be cancelled.",
      ItemText(itemID), l.count, U.MoneyPlain(l.price), words[1])
  end
  ShowWarning(msg)
  BM:Print((msg:gsub("\n+", " ")))
end

function Inv:AutoCancel(itemID, context)
  local words = CONTEXT_WORDS[context]
  for _, l in ipairs(BM.Store:OwnListingsForItem(itemID)) do
    if l.side == "S" then
      local reason = words and words[2] or context
      local partner = context == "trade" and tradePartner
      local contact = partner and BM.db.contacts[partner]
      if contact and contact.key == l.key then
        reason = "sold"
        BM.db.contacts[partner] = nil
      end
      BM.Store:Remove(l.n, reason)
      if reason == "sold" then
        BM:Print(string.format("Marked %s x%d as sold to %s.", ItemText(itemID), l.count, partner))
      else
        BM:Print(string.format("Cancelled your listing of %s x%d because you %s it.", ItemText(itemID), l.count, reason))
      end
    end
  end
end

----------------------------------------------------------------------
-- Mail
----------------------------------------------------------------------
local function ScanMail()
  wipe(mailItems)
  for i = 1, (ATTACHMENTS_MAX_SEND or 12) do
    local link = GetSendMailItemLink and GetSendMailItemLink(i)
    local id = link and tonumber(link:match("item:(%d+)"))
    if id then
      mailItems[#mailItems + 1] = id
      Inv:Warn("mail", id)
    end
  end
end

local function OnSendMail()
  mailSending = {}
  for i, id in ipairs(mailItems) do mailSending[i] = id end
end

----------------------------------------------------------------------
-- Trade
----------------------------------------------------------------------
local function ScanTradeSlot(slot)
  local link = GetTradePlayerItemLink and GetTradePlayerItemLink(slot)
  local id = link and tonumber(link:match("item:(%d+)"))
  tradeItems[slot] = id
  if id then Inv:Warn("trade", id) end
end

----------------------------------------------------------------------
-- Auction house (modern C_AuctionHouse and the classic PostAuction path)
----------------------------------------------------------------------
local function AfterAuctionPost(itemID)
  if not itemID or not ListedForSale(itemID) then return end
  local before = Inv:BagCount(itemID)
  C_Timer.After(2, function()
    if Inv:BagCount(itemID) < before or before == 0 then Inv:AutoCancel(itemID, "auction") end
  end)
end

local function ItemIDFromLocation(loc)
  if loc and C_Item and C_Item.DoesItemExist and C_Item.DoesItemExist(loc) then
    return C_Item.GetItemID(loc)
  end
end

local classicSellItem
local function HookAuctionHouse()
  -- Post-hooks run right after the request is sent, while the item is still
  -- in the bag, so the location is still readable here.
  if C_AuctionHouse then
    for _, fn in ipairs({ "PostItem", "PostCommodity" }) do
      if C_AuctionHouse[fn] then
        hooksecurefunc(C_AuctionHouse, fn, function(loc) AfterAuctionPost(ItemIDFromLocation(loc) or Inv.lastAuctionItem) end)
      end
    end
  end
  if PostAuction then
    hooksecurefunc("PostAuction", function() AfterAuctionPost(classicSellItem or Inv.lastAuctionItem) end)
  end
end

-- Bag slot locks: when you place a bag item into an auction house sell slot
-- the client locks that bag slot. That's our cue to warn before posting.
local function OnItemLock(bag, slot)
  if not ctx.auction or not bag or not slot then return end
  local info = C_Container and C_Container.GetContainerItemInfo and C_Container.GetContainerItemInfo(bag, slot)
  if info and info.isLocked and info.itemID then
    Inv:Warn("auction", info.itemID)
    Inv.lastAuctionItem = info.itemID
  end
end

----------------------------------------------------------------------
-- Vendor
----------------------------------------------------------------------
local function SnapshotMerchant()
  wipe(merchantSnapshot)
  for itemID in pairs(ListedItemIDs()) do merchantSnapshot[itemID] = Inv:BagCount(itemID) end
end

local function NewestBuybackItemID()
  if not (GetNumBuybackItems and GetBuybackItemLink) then return nil end
  local n = GetNumBuybackItems()
  local link = n and n > 0 and GetBuybackItemLink(n)
  return link and tonumber(link:match("item:(%d+)"))
end

local function CheckMerchantSales()
  if not ctx.merchant then return end
  local newest = NewestBuybackItemID()
  for itemID, before in pairs(merchantSnapshot) do
    local now = Inv:BagCount(itemID)
    if now < before and (newest == nil or newest == itemID) then
      Inv:AutoCancel(itemID, "merchant")
    end
  end
  SnapshotMerchant()
end

local function MerchantBanner()
  local n = 0
  for itemID in pairs(ListedItemIDs()) do
    if Inv:BagCount(itemID) > 0 then n = n + 1 end
  end
  if n > 0 then
    BM:Print(string.format("%d of the items in your bags %s listed on the Black Market. Selling them to this vendor cancels their listings.",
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
    tooltip:AddLine("Selling, mailing, trading or auctioning this cancels the listing.", 1, 0.5, 0.2, true)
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
local function Close(name)
  ctx[name] = false
  for k in pairs(warned) do
    if k:sub(1, #name) == name then warned[k] = nil end
  end
end

function Inv:Init()
  HookTooltips()

  BM:RegisterEvent("BANKFRAME_OPENED", function() Open("bank") Inv:SnapshotBank() end)
  BM:RegisterEvent("BANKFRAME_CLOSED", function() Inv:SnapshotBank() ctx.bank = false end)
  BM:RegisterEvent("PLAYERBANKSLOTS_CHANGED", function() Inv:SnapshotBank() end)
  BM:RegisterEvent("BAG_UPDATE_DELAYED", function()
    Inv:SnapshotBank()
    CheckMerchantSales()
    BM:Fire("INVENTORY_CHANGED")
  end)

  BM:RegisterEvent("MERCHANT_SHOW", function() Open("merchant") SnapshotMerchant() MerchantBanner() end)
  BM:RegisterEvent("MERCHANT_CLOSED", function() Close("merchant") end)

  BM:RegisterEvent("MAIL_SHOW", function() Open("mail") end)
  BM:RegisterEvent("MAIL_CLOSED", function() Close("mail") wipe(mailItems) end)
  BM:RegisterEvent("MAIL_SEND_INFO_UPDATE", ScanMail)
  if SendMail then hooksecurefunc("SendMail", OnSendMail) end
  if C_Mail and C_Mail.SendMail then hooksecurefunc(C_Mail, "SendMail", OnSendMail) end
  BM:RegisterEvent("MAIL_SEND_SUCCESS", function()
    local sent = mailSending or {}
    mailSending = nil
    local done = {}
    for _, id in ipairs(sent) do
      if not done[id] then done[id] = true Inv:AutoCancel(id, "mail") end
    end
  end)
  BM:RegisterEvent("MAIL_FAILED", function() mailSending = nil end)

  BM:RegisterEvent("TRADE_SHOW", function()
    Open("trade")
    wipe(tradeItems)
    tradePartner = BM.NormalizeName(UnitName("NPC"))
  end)
  BM:RegisterEvent("TRADE_CLOSED", function() Close("trade") end)
  BM:RegisterEvent("TRADE_PLAYER_ITEM_CHANGED", function(_, slot) if slot then ScanTradeSlot(slot) end end)
  BM:RegisterEvent("UI_INFO_MESSAGE", function(_, _, msg)
    if msg and ERR_TRADE_COMPLETE and msg == ERR_TRADE_COMPLETE then
      local done = {}
      for _, id in pairs(tradeItems) do
        if not done[id] then done[id] = true Inv:AutoCancel(id, "trade") end
      end
      wipe(tradeItems)
    end
  end)

  BM:RegisterEvent("AUCTION_HOUSE_SHOW", function() Open("auction") end)
  BM:RegisterEvent("AUCTION_HOUSE_CLOSED", function() Close("auction") end)
  BM:RegisterEvent("ITEM_LOCK_CHANGED", function(_, bag, slot) OnItemLock(bag, slot) end)
  BM:RegisterEvent("NEW_AUCTION_UPDATE", function()
    if not GetAuctionSellItemInfo then return end
    local itemID = select(10, GetAuctionSellItemInfo())
    classicSellItem = itemID
    if itemID then Inv:Warn("auction", itemID) end
  end)
  HookAuctionHouse()
end
