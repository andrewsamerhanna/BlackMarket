-- Black Market: auction-house style window. Browse, Post, My Listings.
-- All sync traffic is automatic; the player only ever sees listings.
local _, BM = ...
local U = BM.Util
local UI = {}
BM.UI = UI

local ROWS = 12
local ROW_H = 26
local WIDTH, HEIGHT = 880, 470

local frame
local panels = {}
local tabs = {}
local state = { tab = "browse", side = "S", sort = "updated", text = "", page = 1, minePage = 1 }

----------------------------------------------------------------------
-- Small widget helpers
----------------------------------------------------------------------
local function Label(parent, text, template)
  local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontNormal")
  fs:SetText(text or "")
  return fs
end

local function Button(parent, text, w, h)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(w or 100, h or 22)
  b:SetText(text)
  return b
end

local function EditBox(parent, w, numeric)
  local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
  e:SetSize(w, 20)
  e:SetAutoFocus(false)
  if numeric then e:SetNumeric(true) end
  e:SetScript("OnEscapePressed", e.ClearFocus)
  e:SetScript("OnEnterPressed", e.ClearFocus)
  return e
end

local function ItemLink(itemID)
  local link
  if C_Item and C_Item.GetItemInfo then
    link = select(2, C_Item.GetItemInfo(itemID))
  elseif GetItemInfo then
    link = select(2, GetItemInfo(itemID))
  end
  return link
end

local function MoneyFromBoxes(g, s, c)
  return (tonumber(g:GetText()) or 0) * 10000 + (tonumber(s:GetText()) or 0) * 100 + (tonumber(c:GetText()) or 0)
end

local function OpenWhisper(name, text)
  local open = ChatFrame_OpenChat or (ChatFrameUtil and ChatFrameUtil.OpenChat)
  if open then
    open("/w " .. name .. " " .. text)
  else
    BM:Print("Whisper " .. name .. ": " .. text)
  end
end

----------------------------------------------------------------------
-- Listing rows (shared by Browse and My Listings)
----------------------------------------------------------------------
local COLUMNS = {
  { key = "item",   title = "Item",        width = 230 },
  { key = "count",  title = "Qty",         width = 45 },
  { key = "price",  title = "Price each",  width = 110, sort = "price" },
  { key = "total",  title = "Total",       width = 110 },
  { key = "seller", title = "Seller",      width = 120, mineTitle = "You have" },
  { key = "age",    title = "Age",         width = 70, sort = "updated", mineTitle = "Status" },
}
-- Columns end at 685px; buttons sit in the remaining space on the right.

local function CreateRow(parent, i, actions)
  local row = CreateFrame("Button", nil, parent)
  row:SetSize(WIDTH - 40, ROW_H)
  row:SetPoint("TOPLEFT", 0, -(i - 1) * ROW_H)
  row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")

  local bg = row:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(1, 1, 1, i % 2 == 0 and 0.04 or 0)

  row.icon = row:CreateTexture(nil, "ARTWORK")
  row.icon:SetSize(ROW_H - 4, ROW_H - 4)
  row.icon:SetPoint("LEFT", 2, 0)

  row.cells = {}
  local x = 0
  for _, col in ipairs(COLUMNS) do
    local fs = Label(row, "", "GameFontHighlightSmall")
    fs:SetJustifyH("LEFT")
    fs:SetWordWrap(false)
    if col.key == "item" then
      fs:SetPoint("LEFT", row.icon, "RIGHT", 6, 0)
      fs:SetWidth(col.width - ROW_H - 6)
    else
      fs:SetPoint("LEFT", x, 0)
      fs:SetWidth(col.width - 6)
    end
    row.cells[col.key] = fs
    x = x + col.width
  end

  -- actions: list of button labels, laid out right to left from the row's edge.
  row.buttons = {}
  local prevBtn
  for j = #actions, 1, -1 do
    local b = Button(row, actions[j], #actions > 1 and 52 or 80, ROW_H - 4)
    if prevBtn then b:SetPoint("RIGHT", prevBtn, "LEFT", -2, 0) else b:SetPoint("RIGHT", -2, 0) end
    row.buttons[j] = b
    prevBtn = b
  end
  row.action = row.buttons[1]

  row:SetScript("OnEnter", function(self)
    if not self.listing then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(self.listing.itemID)
    if self.listing.note ~= "" then
      GameTooltip:AddLine(" ")
      GameTooltip:AddLine("Note: " .. self.listing.note, 1, 1, 1, true)
    end
    if not self.listing.verified then
      GameTooltip:AddLine("Relayed by another player. Confirm with the seller.", 0.6, 0.6, 0.6, true)
    end
    if BM.Store:IsPending(self.listing) then
      GameTooltip:AddLine("Pending: held for a buyer until " .. date("%H:%M %b %d", self.listing.pendingUntil) .. ".", 1, 0.82, 0, true)
    end
    GameTooltip:Show()
  end)
  row:SetScript("OnLeave", function() GameTooltip:Hide() end)
  return row
end

local function HaveText(l)
  if l.side ~= "S" then return "|cff999999-|r" end
  local bags = BM.Inventory:BagCount(l.itemID)
  local bank, known = BM.Inventory:BankCount(l.itemID)
  local text = "Bags " .. bags .. " · Bank " .. (known and bank or "?")
  if bags + bank < l.count then return "|cffff4040" .. text .. "|r" end
  return "|cff40ff40" .. text .. "|r"
end

local function FillRow(row, l, mine)
  row.listing = l
  if not l then row:Hide() return end
  local pending = BM.Store:IsPending(l)
  row:SetAlpha(pending and not mine and 0.6 or 1)
  row.icon:SetTexture(BM.Store:ItemIcon(l.itemID))
  row.cells.item:SetText(BM.Store:ItemLabel(l))
  row.cells.count:SetText(l.count)
  row.cells.price:SetText(U.Money(l.price))
  row.cells.total:SetText(U.Money(l.price * l.count))
  local seller = l.seller
  if not l.verified then seller = "|cff999999" .. seller .. "|r" end
  row.cells.seller:SetText(mine and HaveText(l) or seller)
  if pending then
    local left = math.max(1, math.ceil((l.pendingUntil - U.Now()) / 3600))
    row.cells.age:SetText("|cffffd000Pending " .. left .. "h|r")
  else
    row.cells.age:SetText(mine and (l.side == "S" and "For sale" or "Wanted") or U.Age(l.updated))
  end
  row:Show()
end

local function CreateHeader(parent, mine)
  local x = 0
  for _, col in ipairs(COLUMNS) do
    local h = CreateFrame("Button", nil, parent)
    h:SetSize(col.width, 18)
    h:SetPoint("TOPLEFT", x, 0)
    local fs = Label(h, mine and col.mineTitle or col.title, "GameFontNormalSmall")
    fs:SetPoint("LEFT", col.key == "item" and 0 or 0, 0)
    if col.sort and not mine then
      h:SetScript("OnClick", function()
        state.sort = col.sort
        state.page = 1
        UI:Refresh()
      end)
      h:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    end
    x = x + col.width
  end
end

local function Pager(parent, onChange)
  local p = CreateFrame("Frame", nil, parent)
  p:SetSize(200, 22)
  p.prev = Button(p, "<", 26, 22)
  p.prev:SetPoint("LEFT")
  p.text = Label(p, "", "GameFontHighlightSmall")
  p.text:SetPoint("LEFT", p.prev, "RIGHT", 8, 0)
  p.next = Button(p, ">", 26, 22)
  p.next:SetPoint("LEFT", p.text, "RIGHT", 8, 0)
  p.prev:SetScript("OnClick", function() onChange(-1) end)
  p.next:SetScript("OnClick", function() onChange(1) end)
  function p:Set(page, pages)
    self.text:SetText(string.format("Page %d of %d", page, math.max(1, pages)))
    self.prev:SetEnabled(page > 1)
    self.next:SetEnabled(page < pages)
  end
  return p
end

----------------------------------------------------------------------
-- Browse
----------------------------------------------------------------------
local function BuildBrowse(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()

  local search = CreateFrame("EditBox", nil, p, "SearchBoxTemplate")
  search:SetSize(240, 20)
  search:SetPoint("TOPLEFT", 14, -6)
  search:HookScript("OnTextChanged", function(self)
    state.text = self:GetText() or ""
    state.page = 1
    UI:Refresh()
  end)
  p.search = search

  p.sell = Button(p, "For sale", 90)
  p.sell:SetPoint("LEFT", search, "RIGHT", 16, 0)
  p.buy = Button(p, "Wanted", 90)
  p.buy:SetPoint("LEFT", p.sell, "RIGHT", 4, 0)
  p.sell:SetScript("OnClick", function() state.side = "S"; state.page = 1; UI:Refresh() end)
  p.buy:SetScript("OnClick", function() state.side = "B"; state.page = 1; UI:Refresh() end)

  p.count = Label(p, "", "GameFontHighlightSmall")
  p.count:SetPoint("TOPRIGHT", -16, -10)

  local list = CreateFrame("Frame", nil, p)
  list:SetPoint("TOPLEFT", 14, -36)
  list:SetSize(WIDTH - 40, 18 + ROWS * ROW_H)
  CreateHeader(list)
  local body = CreateFrame("Frame", nil, list)
  body:SetPoint("TOPLEFT", 0, -20)
  body:SetSize(WIDTH - 40, ROWS * ROW_H)
  p.rows = {}
  for i = 1, ROWS do
    local row = CreateRow(body, i, { "Contact" })
    row.action:SetScript("OnClick", function() UI:Contact(row.listing) end)
    p.rows[i] = row
  end
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta)
    state.page = state.page - delta
    UI:Refresh()
  end)

  p.pager = Pager(p, function(d) state.page = state.page + d; UI:Refresh() end)
  p.pager:SetPoint("BOTTOMLEFT", 14, 8)
  return p
end

function UI:Contact(l)
  if not l then return end
  local item = ItemLink(l.itemID) or BM.Store:ItemLabel(l)
  local verb = l.side == "S" and "buy" or "sell you"
  local msg = string.format("Hi! I'd like to %s %s x%d at %s each, from your Black Market listing.",
    verb, item, l.count, U.MoneyPlain(l.price))
  BM.db.contacts[l.seller] = { key = l.key, time = U.Now() }
  OpenWhisper(l.seller, msg)
end

----------------------------------------------------------------------
-- Post
----------------------------------------------------------------------
local post = { itemID = nil }

local function SetPostItem(itemID)
  local p = panels.post
  post.itemID = itemID
  if not itemID then
    p.slot.icon:SetTexture(nil)
    p.itemName:SetText("Drop an item here, or Shift-click one in your bags")
    p.hint:SetText("")
    return
  end
  p.slot.icon:SetTexture(BM.Store:ItemIcon(itemID))
  p.itemName:SetText(ItemLink(itemID) or ("item:" .. itemID))
  local inBags = (C_Item and C_Item.GetItemCount and C_Item.GetItemCount(itemID)) or (GetItemCount and GetItemCount(itemID)) or 0
  if (tonumber(p.qty:GetText()) or 0) < 1 then p.qty:SetText(math.max(1, inBags)) end
  local lowest
  for _, l in ipairs(BM.Store:Query({ side = "S" })) do
    if l.itemID == itemID and l.seller ~= BM:Me() and (not lowest or l.price < lowest) then lowest = l.price end
  end
  local hint = "In your bags: " .. inBags
  if lowest then hint = hint .. "    Lowest on Black Market: " .. U.Money(lowest) .. " each" end
  p.hint:SetText(hint)
end

local function TakeCursorItem()
  local kind, itemID = GetCursorInfo()
  if kind == "item" and itemID then
    ClearCursor()
    SetPostItem(itemID)
  end
end

local function BuildPost(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()

  local slot = CreateFrame("Button", nil, p)
  slot:SetSize(48, 48)
  slot:SetPoint("TOPLEFT", 24, -24)
  local border = slot:CreateTexture(nil, "BACKGROUND")
  border:SetAllPoints()
  border:SetTexture("Interface\\Buttons\\UI-EmptySlot")
  border:SetTexCoord(0.2, 0.8, 0.2, 0.8)
  slot.icon = slot:CreateTexture(nil, "ARTWORK")
  slot.icon:SetPoint("TOPLEFT", 3, -3)
  slot.icon:SetPoint("BOTTOMRIGHT", -3, 3)
  slot:RegisterForDrag("LeftButton")
  slot:SetScript("OnReceiveDrag", function() if not post.editing then TakeCursorItem() end end)
  slot:SetScript("OnClick", function()
    if post.editing then return end
    if GetCursorInfo() then TakeCursorItem() else SetPostItem(nil) end
  end)
  slot:SetScript("OnEnter", function(self)
    if not post.itemID then return end
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetItemByID(post.itemID)
    GameTooltip:Show()
  end)
  slot:SetScript("OnLeave", function() GameTooltip:Hide() end)
  p.slot = slot

  p.itemName = Label(p, "", "GameFontHighlight")
  p.itemName:SetPoint("LEFT", slot, "RIGHT", 12, 8)
  p.hint = Label(p, "", "GameFontDisableSmall")
  p.hint:SetPoint("TOPLEFT", p.itemName, "BOTTOMLEFT", 0, -6)

  local y = -100
  local qtyLabel = Label(p, "Quantity")
  qtyLabel:SetPoint("TOPLEFT", 24, y)
  p.qty = EditBox(p, 70, true)
  p.qty:SetPoint("TOPLEFT", 130, y + 4)

  y = y - 34
  local priceLabel = Label(p, "Price each")
  priceLabel:SetPoint("TOPLEFT", 24, y)
  p.gold = EditBox(p, 70, true)
  p.gold:SetPoint("TOPLEFT", 130, y + 4)
  local gl = Label(p, "g", "GameFontHighlight") gl:SetPoint("LEFT", p.gold, "RIGHT", 4, 0)
  p.silver = EditBox(p, 34, true)
  p.silver:SetPoint("LEFT", gl, "RIGHT", 14, 0)
  p.silver:SetMaxLetters(2)
  local sl = Label(p, "s", "GameFontHighlight") sl:SetPoint("LEFT", p.silver, "RIGHT", 4, 0)
  p.copper = EditBox(p, 34, true)
  p.copper:SetPoint("LEFT", sl, "RIGHT", 14, 0)
  p.copper:SetMaxLetters(2)
  local cl = Label(p, "c", "GameFontHighlight") cl:SetPoint("LEFT", p.copper, "RIGHT", 4, 0)

  y = y - 34
  local sideLabel = Label(p, "Listing type")
  sideLabel:SetPoint("TOPLEFT", 24, y)
  p.sideSell = CreateFrame("CheckButton", nil, p, "UIRadioButtonTemplate")
  p.sideSell:SetPoint("TOPLEFT", 130, y + 2)
  local ss = Label(p, "I'm selling", "GameFontHighlight") ss:SetPoint("LEFT", p.sideSell, "RIGHT", 4, 0)
  p.sideBuy = CreateFrame("CheckButton", nil, p, "UIRadioButtonTemplate")
  p.sideBuy:SetPoint("LEFT", ss, "RIGHT", 24, 0)
  local sb = Label(p, "I want to buy", "GameFontHighlight") sb:SetPoint("LEFT", p.sideBuy, "RIGHT", 4, 0)
  p.sideSell:SetChecked(true)
  p.sideSell:SetScript("OnClick", function() p.sideSell:SetChecked(true) p.sideBuy:SetChecked(false) end)
  p.sideBuy:SetScript("OnClick", function() p.sideBuy:SetChecked(true) p.sideSell:SetChecked(false) end)

  y = y - 34
  local noteLabel = Label(p, "Note (optional)")
  noteLabel:SetPoint("TOPLEFT", 24, y)
  p.note = EditBox(p, 400)
  p.note:SetPoint("TOPLEFT", 130, y + 4)
  p.note:SetMaxLetters(120)

  p.total = Label(p, "", "GameFontHighlight")
  p.total:SetPoint("TOPLEFT", 130, y - 34)
  local function UpdateTotal()
    local qty = tonumber(p.qty:GetText()) or 0
    p.total:SetText("Total: " .. U.Money(qty * MoneyFromBoxes(p.gold, p.silver, p.copper)) .. "    No deposit, no cut, no expiry.")
  end
  for _, e in ipairs({ p.qty, p.gold, p.silver, p.copper }) do e:HookScript("OnTextChanged", UpdateTotal) end

  p.postButton = Button(p, "Post listing", 140, 26)
  p.postButton:SetPoint("TOPLEFT", 130, y - 64)
  p.postButton:SetScript("OnClick", function()
    if BM.isTrial then return BM:Print("Trial accounts can't post.") end
    local qty = tonumber(p.qty:GetText()) or 0
    local price = MoneyFromBoxes(p.gold, p.silver, p.copper)
    if not post.itemID then return BM:Print("Pick an item first.") end
    if qty < 1 then return BM:Print("Quantity must be at least 1.") end
    if price < 1 then return BM:Print("Set a price.") end
    local side = p.sideBuy:GetChecked() and "B" or "S"
    if post.editing then
      BM.Store:Update(post.editing.n, qty, price, p.note:GetText(), side)
      BM:Print("Relisted " .. (ItemLink(post.itemID) or post.itemID) .. " x" .. qty .. " at " .. U.Money(price) .. " each.")
    else
      BM.Store:Post(post.itemID, qty, price, side, p.note:GetText())
      BM:Print("Listed " .. (ItemLink(post.itemID) or post.itemID) .. " x" .. qty .. " at " .. U.Money(price) .. " each.")
    end
    UI:EndEdit()
    UI:ShowTab("mine")
  end)

  p.cancelEdit = Button(p, "Cancel edit", 110, 26)
  p.cancelEdit:SetPoint("LEFT", p.postButton, "RIGHT", 8, 0)
  p.cancelEdit:SetScript("OnClick", function() UI:EndEdit() UI:ShowTab("mine") end)
  p.cancelEdit:Hide()
  p.UpdateTotal = UpdateTotal

  panels.post = p -- SetPostItem reads panels.post, so register before first use
  SetPostItem(nil)
  UpdateTotal()
  return p
end

-- Edit: reuse the Post tab, prefilled, with the item locked.
function UI:BeginEdit(l)
  local p = panels.post
  post.editing = l
  p.qty:SetText(l.count)
  SetPostItem(l.itemID)
  p.gold:SetText(math.floor(l.price / 10000))
  p.silver:SetText(math.floor(l.price / 100) % 100)
  p.copper:SetText(l.price % 100)
  p.note:SetText(l.note or "")
  p.sideSell:SetChecked(l.side == "S")
  p.sideBuy:SetChecked(l.side == "B")
  p.postButton:SetText("Save and relist")
  p.cancelEdit:Show()
  p.UpdateTotal()
  self:ShowTab("post")
end

function UI:EndEdit()
  local p = panels.post
  post.editing = nil
  p.qty:SetText("")
  p.gold:SetText("")
  p.silver:SetText("")
  p.copper:SetText("")
  p.note:SetText("")
  p.sideSell:SetChecked(true)
  p.sideBuy:SetChecked(false)
  p.postButton:SetText("Post listing")
  p.cancelEdit:Hide()
  SetPostItem(nil)
end

-- Shift-click an item in your bags while the Post tab is open.
local function HookBagClicks()
  if not HandleModifiedItemClick then return end
  hooksecurefunc("HandleModifiedItemClick", function(link)
    if not (frame and frame:IsShown() and state.tab == "post" and IsShiftKeyDown()) or post.editing then return end
    local id = link and tonumber(link:match("item:(%d+)"))
    if id then
      SetPostItem(id)
      if ChatEdit_GetActiveWindow and ChatEdit_GetActiveWindow() then ChatEdit_GetActiveWindow():ClearFocus() end
    end
  end)
end

----------------------------------------------------------------------
-- My listings
----------------------------------------------------------------------
local function BuildMine(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  p.title = Label(p, "Listings stay up while you log in at least every 14 days. Mailing, trading, auctioning or vendoring a listed item cancels its listing.", "GameFontHighlightSmall")
  p.title:SetPoint("TOPLEFT", 14, -10)

  local list = CreateFrame("Frame", nil, p)
  list:SetPoint("TOPLEFT", 14, -36)
  list:SetSize(WIDTH - 40, 18 + ROWS * ROW_H)
  CreateHeader(list, true)
  local body = CreateFrame("Frame", nil, list)
  body:SetPoint("TOPLEFT", 0, -20)
  body:SetSize(WIDTH - 40, ROWS * ROW_H)
  p.rows = {}
  for i = 1, ROWS do
    local row = CreateRow(body, i, { "Sold", "Pending", "Edit" })
    row.buttons[1]:SetScript("OnClick", function()
      local l = row.listing
      if not l then return end
      BM.Store:Remove(l.n, "sold")
      BM:Print("Marked " .. BM.Store:ItemLabel(l) .. " x" .. l.count .. " as sold. It's off the market.")
      UI:Refresh()
    end)
    row.buttons[2]:SetScript("OnClick", function()
      local l = row.listing
      if not l then return end
      local on = not BM.Store:IsPending(l)
      BM.Store:SetPending(l.n, on)
      BM:Print(on and ("Holding " .. BM.Store:ItemLabel(l) .. " as pending for 24 hours. It goes back on sale after that.")
        or ("Released " .. BM.Store:ItemLabel(l) .. ". It's back on sale."))
      UI:Refresh()
    end)
    row.buttons[3]:SetScript("OnClick", function()
      if row.listing then UI:BeginEdit(row.listing) end
    end)
    for _, b in ipairs(row.buttons) do
      b:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_TOP")
        local tips = {
          Sold = "Mark as sold and take it off the market.",
          Pending = "Hold it for a buyer for up to 24 hours. Other players see it as pending.",
          Release = "Put it back on sale now.",
          Edit = "Change the quantity, price or note and relist it.",
        }
        GameTooltip:SetText(tips[self:GetText()] or "", 1, 1, 1, 1, true)
        GameTooltip:Show()
      end)
      b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    p.rows[i] = row
  end
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta)
    state.minePage = state.minePage - delta
    UI:Refresh()
  end)
  p.pager = Pager(p, function(d) state.minePage = state.minePage + d; UI:Refresh() end)
  p.pager:SetPoint("BOTTOMLEFT", 14, 8)
  return p
end

----------------------------------------------------------------------
-- Window
----------------------------------------------------------------------
local function Paginate(list, page)
  local pages = math.max(1, math.ceil(#list / ROWS))
  page = U.Clamp(page, 1, pages)
  return page, pages, (page - 1) * ROWS
end

function UI:Refresh()
  if not frame or not frame:IsShown() then return end
  if state.tab == "browse" then
    local p = panels.browse
    local list = BM.Store:Query({ text = state.text, side = state.side, sort = state.sort })
    local page, pages, offset = Paginate(list, state.page)
    state.page = page
    for i = 1, ROWS do FillRow(p.rows[i], list[offset + i]) end
    for i = 1, ROWS do
      local l = list[offset + i]
      if l then p.rows[i].action:SetEnabled(l.seller ~= BM:Me()) end
    end
    p.pager:Set(page, pages)
    p.count:SetText(#list .. " listing" .. (#list == 1 and "" or "s"))
    p.sell:SetEnabled(state.side ~= "S")
    p.buy:SetEnabled(state.side ~= "B")
  elseif state.tab == "mine" then
    local p = panels.mine
    local list = BM.Store:ListingsFor(BM:Me())
    local page, pages, offset = Paginate(list, state.minePage)
    state.minePage = page
    for i = 1, ROWS do
      local l = list[offset + i]
      FillRow(p.rows[i], l, true)
      if l then p.rows[i].buttons[2]:SetText(BM.Store:IsPending(l) and "Release" or "Pending") end
    end
    p.pager:Set(page, pages)
  end
  local st = BM.Store:Stats()
  local sync = BM.Comm.channelState == "ok" and "|cff40ff40live|r"
    or (BM.Comm.channelState == "blocked" and "|cffffd000guild and whispers only|r" or "|cff999999connecting|r")
  frame.status:SetText(string.format("Sync %s  ·  %d players seen this hour  ·  %d listings from %d sellers",
    sync, BM.Comm:RecentPeerCount(), st.listings, st.sellers))
end

function UI:ShowTab(name)
  if name ~= "post" and post.editing then self:EndEdit() end
  state.tab = name
  for k, p in pairs(panels) do p:SetShown(k == name) end
  for k, t in pairs(tabs) do t:SetEnabled(k ~= name) end
  self:Refresh()
end

local refreshPending = false
function UI:QueueRefresh()
  if refreshPending then return end
  refreshPending = true
  C_Timer.After(0.5, function()
    refreshPending = false
    UI:Refresh()
  end)
end

function UI:Build()
  frame = CreateFrame("Frame", "BlackMarketFrame", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(WIDTH, HEIGHT)
  frame:SetPoint("CENTER")
  frame:SetFrameStrata("HIGH")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:RegisterForDrag("LeftButton")
  frame:SetScript("OnDragStart", frame.StartMoving)
  frame:SetScript("OnDragStop", frame.StopMovingOrSizing)
  frame:SetClampedToScreen(true)
  frame:Hide()
  tinsert(UISpecialFrames, "BlackMarketFrame")

  local title = frame.TitleText or Label(frame, "")
  if not frame.TitleText then title:SetPoint("TOP", 0, -5) end
  title:SetText("Black Market")

  local content = CreateFrame("Frame", nil, frame)
  content:SetPoint("TOPLEFT", 6, -28)
  content:SetPoint("BOTTOMRIGHT", -6, 34)

  panels.browse = BuildBrowse(content)
  panels.post = BuildPost(content)
  panels.mine = BuildMine(content)

  local order = { { "browse", "Browse" }, { "post", "Post" }, { "mine", "My Listings" } }
  local prev
  for _, t in ipairs(order) do
    local b = Button(frame, t[2], 110, 24)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("BOTTOMLEFT", 12, 6) end
    b:SetScript("OnClick", function() UI:ShowTab(t[1]) end)
    tabs[t[1]] = b
    prev = b
  end

  frame.status = Label(frame, "", "GameFontDisableSmall")
  frame.status:SetPoint("BOTTOMRIGHT", -14, 12)

  frame:SetScript("OnShow", function() UI:Refresh() end)
  HookBagClicks()
  self:ShowTab("browse")
end

function UI:Toggle()
  if not frame then self:Build() end
  frame:SetShown(not frame:IsShown())
end

-- Keep the window current as listings arrive or item names load.
BM:On("LISTING_CHANGED", function() UI:QueueRefresh() end)
BM:On("STORE_PRUNED", function() UI:QueueRefresh() end)
BM:On("SYNC_STATE", function() UI:QueueRefresh() end)
BM:On("INVENTORY_CHANGED", function() UI:QueueRefresh() end)
BM:RegisterEvent("GET_ITEM_INFO_RECEIVED", function() UI:QueueRefresh() end)

-- Addon compartment (minimap addon menu), if this client has one.
function BlackMarket_OnAddonCompartmentClick()
  UI:Toggle()
end
