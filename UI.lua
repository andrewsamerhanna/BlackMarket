-- Black Market: auction-house style window. Browse (for sale and requests,
-- with an auction-house style category list), Post, My Listings.
-- All sync traffic is automatic; the player only ever sees listings.
local _, BM = ...
local U = BM.Util
local UI = {}
BM.UI = UI

local ROWS = 14
local ROW_H = 26
local WIDTH, HEIGHT = 960, 530
local CAT_W = 170     -- category list on the left of Browse
local CAT_LINES = 21
local CAT_H = 15

local frame
local panels = {}
local tabs = {}
local state = { tab = "browse", side = "S", sort = "updated", text = "", page = 1, minePage = 1,
  cat = nil, catOffset = 0, minLevel = nil, maxLevel = nil, quality = nil,
  mineRole = "seller", negRole = "seller", -- My Listings / Negotiations: As Seller or As Buyer
  negSel = nil } -- selected negotiation id in Negotiations

----------------------------------------------------------------------
-- Small widget helpers
----------------------------------------------------------------------
local function Label(parent, text, template)
  local fs = parent:CreateFontString(nil, "OVERLAY", template or "GameFontNormal")
  fs:SetText(text or "")
  return fs
end

local function Button(parent, text, w, h, small)
  local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
  b:SetSize(w or 100, h or 22)
  if small then
    b:SetNormalFontObject(GameFontNormalSmall)
    b:SetHighlightFontObject(GameFontHighlightSmall)
    b:SetDisabledFontObject(GameFontDisableSmall)
  end
  b:SetText(text)
  return b
end

-- The tab or view you're on: the button stays lit (faint gold tint, gold
-- bar underneath, white text) instead of greying out like a disabled one.
local function SetSelected(b, on)
  if not b.selGlow then
    local g = b:CreateTexture(nil, "OVERLAY")
    g:SetPoint("TOPLEFT", 3, -3)
    g:SetPoint("BOTTOMRIGHT", -3, 3)
    g:SetColorTexture(1, 0.82, 0, 0.12)
    g:SetBlendMode("BLEND")
    local bar = b:CreateTexture(nil, "OVERLAY")
    bar:SetPoint("BOTTOMLEFT", 4, 3)
    bar:SetPoint("BOTTOMRIGHT", -4, 3)
    bar:SetHeight(2)
    bar:SetColorTexture(0.8, 0.65, 0, 0.7)
    b.selGlow, b.selBar = g, bar
    b.baseFont = b:GetNormalFontObject()
  end
  b:Enable()
  b.selGlow:SetShown(on)
  b.selBar:SetShown(on)
  if on then
    b:SetNormalFontObject(GameFontHighlight)
  else
    if b.baseFont then b:SetNormalFontObject(b.baseFont) end
  end
end

-- Two-click confirm without a popup (Blizzard StaticPopups can taint).
-- The first click turns the button into "Sure?" for 3 seconds.
local function ArmConfirm(button, holder, key, normalText)
  if holder.confirmKey == key then
    holder.confirmKey = nil
    button:SetText(normalText)
    return true
  end
  holder.confirmKey = key
  button:SetText("Sure?")
  C_Timer.After(3, function()
    if holder.confirmKey == key then
      holder.confirmKey = nil
      button:SetText(normalText)
    end
  end)
  return false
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

local function SetMoneyBoxes(g, s, c, copper)
  if not copper then
    g:SetText("") s:SetText("") c:SetText("")
    return
  end
  g:SetText(math.floor(copper / 10000))
  s:SetText(math.floor(copper / 100) % 100)
  c:SetText(copper % 100)
end

local function OpenWhisper(name, text)
  local open = ChatFrame_OpenChat or (ChatFrameUtil and ChatFrameUtil.OpenChat)
  if open then
    open("/w " .. name .. " " .. text)
  else
    BM:Print("Whisper " .. name .. ": " .. text)
  end
end

-- Tooltip for a listing's item, or the enchant for an enchant request.
local function SetListingTooltip(l)
  if l.itemID == 0 then
    local spell = BM.Store:RecipeSpell(l)
    if spell and GameTooltip.SetSpellByID then GameTooltip:SetSpellByID(spell)
    else GameTooltip:SetText(BM.Store:ItemLabel(l)) end
  else
    GameTooltip:SetItemByID(l.itemID)
  end
  local r = BM.Store:Recipe(l)
  if r then
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine("Craft request: " .. r.prof.name .. " (" .. r.skill .. ")", 0.6, 0.8, 1)
    if l.price == 0 then GameTooltip:AddLine("Open to bids: no fee set.", 1, 0.82, 0) end
  end
end

----------------------------------------------------------------------
-- Listing rows (shared by Browse and My Listings)
----------------------------------------------------------------------
local COLUMNS = {
  { key = "item",   title = "Item",        width = 200 },
  { key = "count",  title = "Qty",         width = 40 },
  { key = "price",  title = "Price each",  width = 105, sort = "price" },
  { key = "total",  title = "Total",       width = 105 },
  { key = "seller", title = "Seller",      width = 125, mineTitle = "You have" },
  { key = "age",    title = "Age",         width = 70, sort = "updated", mineTitle = "Status" },
}
-- Columns end at 645px; buttons sit in the remaining space on the right.

-- actions: button labels; widths: matching pixel widths (default 80).
local function CreateRow(parent, i, actions, width, widths)
  local row = CreateFrame("Button", nil, parent)
  row:SetSize(width, ROW_H)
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
    local b = Button(row, actions[j], widths and widths[j] or 80, ROW_H - 4, true)
    if prevBtn then b:SetPoint("RIGHT", prevBtn, "LEFT", -2, 0) else b:SetPoint("RIGHT", -2, 0) end
    row.buttons[j] = b
    prevBtn = b
  end
  row.action = row.buttons[1]

  row:SetScript("OnEnter", function(self)
    if not self.listing then return end
    BM.Util.TipOwner(self)
    SetListingTooltip(self.listing)
    if self.listing.note ~= "" then
      GameTooltip:AddLine(" ")
      GameTooltip:AddLine("Note: " .. self.listing.note, 1, 1, 1, true)
    end
    local who = self.listing.seller
    local opt = BM.Store:OptionText(self.listing)
    if opt then GameTooltip:AddLine(opt, 0.6, 0.8, 1) end
    GameTooltip:AddLine(" ")
    GameTooltip:AddLine((self.listing.side == "B" and "Requester: " or "Seller: ") .. who .. "  ·  " .. BM.Presence:Describe(who),
      BM.Presence:Color(who))
    if not self.listing.verified then
      GameTooltip:AddLine("* Relayed by another player while the seller was away. Confirm with the seller.", 0.6, 0.6, 0.6, true)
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
  row.icon:SetTexture(BM.Store:ListingIcon(l))
  row.cells.item:SetText(BM.Store:ItemLabel(l))
  row.cells.count:SetText(l.count)
  row.cells.price:SetText(l.price > 0 and U.Money(l.price) or "|cffffd000Open to bids|r")
  row.cells.total:SetText(l.price > 0 and U.Money(l.price * l.count) or "-")
  -- Name coloured by status: green online, orange AFK, red offline. * = relayed.
  local seller = BM.Presence:Colorize(l.seller) .. (l.verified and "" or "|cff999999*|r")
  row.cells.seller:SetText(mine and HaveText(l) or seller)
  if pending then
    local left = math.max(1, math.ceil((l.pendingUntil - U.Now()) / 3600))
    row.cells.age:SetText("|cffffd000Pending " .. left .. "h|r")
  else
    row.cells.age:SetText(mine and (l.side == "S" and "For sale" or "Request") or U.Age(l.updated))
  end
  row:Show()
end

local function CreateHeader(parent, mine)
  local labels = {}
  local x = 0
  for _, col in ipairs(COLUMNS) do
    local h = CreateFrame("Button", nil, parent)
    h:SetSize(col.width, 18)
    h:SetPoint("TOPLEFT", x, 0)
    local fs = Label(h, mine and col.mineTitle or col.title, "GameFontNormalSmall")
    fs:SetPoint("LEFT", 0, 0)
    labels[col.key] = fs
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
  return labels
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
-- Categories (tree in Categories.lua). The selected category opens to show
-- its children; counts follow the current side, search, level and rarity.
----------------------------------------------------------------------
local function CategoryEntries(list)
  local Cat = BM.Categories
  local entries = { { all = true, depth = 0, count = #list } }
  local function Add(nodes, depth)
    for _, n in ipairs(nodes) do
      entries[#entries + 1] = { node = n, depth = depth }
      if state.cat and #n.children > 0 and Cat:Contains(n, state.cat) then Add(n.children, depth + 1) end
    end
  end
  Add(Cat.tree, 0)
  local infos = {}
  for _, l in ipairs(list) do infos[#infos + 1] = Cat:Info(l.itemID) end
  for i = 2, #entries do
    local e, n = entries[i], 0
    for _, info in ipairs(infos) do
      if Cat.NodeMatches(e.node, info) then n = n + 1 end
    end
    e.count = n
  end
  return entries
end

local function BuildCategories(p, height)
  local pane = CreateFrame("Frame", nil, p)
  pane:SetPoint("TOPLEFT", 14, -36)
  pane:SetSize(CAT_W, height)
  local bg = pane:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.25)
  pane.lines = {}
  for i = 1, CAT_LINES do
    local b = CreateFrame("Button", nil, pane)
    b:SetSize(CAT_W - 4, CAT_H)
    b:SetPoint("TOPLEFT", 2, -2 - (i - 1) * CAT_H)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b.sel = b:CreateTexture(nil, "BACKGROUND")
    b.sel:SetAllPoints()
    b.sel:SetColorTexture(1, 0.82, 0, 0.18)
    b.text = Label(b, "", "GameFontHighlightSmall")
    b.text:SetJustifyH("LEFT")
    b.text:SetWordWrap(false)
    b:SetScript("OnClick", function(self)
      local e = self.entry
      if not e then return end
      if e.all then
        state.cat = nil
      elseif e.node == state.cat then
        state.cat = e.node.parent -- clicking the open category again closes it
      else
        state.cat = e.node
      end
      state.page = 1
      UI:Refresh()
    end)
    pane.lines[i] = b
  end
  pane:EnableMouseWheel(true)
  pane:SetScript("OnMouseWheel", function(_, delta)
    state.catOffset = math.max(0, state.catOffset - delta * 3)
    UI:Refresh()
  end)

  function pane:Fill(entries)
    state.catOffset = U.Clamp(state.catOffset, 0, math.max(0, #entries - CAT_LINES))
    for i, b in ipairs(self.lines) do
      local e = entries[state.catOffset + i]
      b.entry = e
      if e then
        local name = e.all and "All" or e.node.name
        if e.node and #e.node.children > 0 then
          name = (state.cat and BM.Categories:Contains(e.node, state.cat) and "- " or "+ ") .. name
        end
        b.text:ClearAllPoints()
        b.text:SetPoint("LEFT", 4 + e.depth * 10, 0)
        b.text:SetPoint("RIGHT", -2, 0)
        b.text:SetText(name .. (e.count > 0 and (" (" .. e.count .. ")") or ""))
        local font = e.depth == 0 and GameFontNormalSmall or GameFontHighlightSmall
        b.text:SetFontObject(e.count == 0 and GameFontDisableSmall or font)
        b.sel:SetShown((e.all and not state.cat) or (e.node ~= nil and e.node == state.cat))
        b:Show()
      else
        b:Hide()
      end
    end
  end
  return pane
end

-- Rarity filter: exact match (Rare shows only Rare). nil means any.
local RARITIES = { { nil, "Any rarity" }, { 0, "Poor" }, { 1, "Common" }, { 2, "Uncommon" }, { 3, "Rare" },
  { 4, "Epic" }, { 5, "Legendary" } }

local function QualityName(q)
  local name = "Any rarity"
  for _, r in ipairs(RARITIES) do
    if r[1] ~= nil and r[1] == q then name = r[2] end
  end
  local color = q and ITEM_QUALITY_COLORS and ITEM_QUALITY_COLORS[q]
  if color and color.hex then return color.hex .. name .. "|r" end
  return name
end

-- Button text for the ticked set: "Any rarity", "Rare", or "Uncommon +2".
local function RarityText(set)
  local ticked = {}
  for _, r in ipairs(RARITIES) do
    if r[1] ~= nil and set and set[r[1]] then ticked[#ticked + 1] = r[1] end
  end
  if #ticked == 0 then return "Any rarity" end
  return QualityName(ticked[1]) .. (#ticked > 1 and (" +" .. (#ticked - 1)) or "")
end

-- Our own small multi-select dropdown. Blizzard's UIDropDownMenu is shared by
-- the whole UI and is a well known source of taint, so we don't touch it.
-- Ticking rarities adds them to the set; "Any rarity" clears it. The menu
-- stays open while ticking and closes on a second click of the button or a
-- click anywhere else.
-- onChange(set) gets the new set (nil when empty).
local function Dropdown(parent, width, options, getSet, onChange)
  local d = Button(parent, "", width, 22, true)
  local arrow = d:CreateTexture(nil, "OVERLAY")
  arrow:SetSize(14, 14)
  arrow:SetPoint("RIGHT", -6, -1)
  arrow:SetTexture("Interface\\ChatFrame\\UI-ChatIcon-ScrollDown-Up")
  local menu = CreateFrame("Frame", nil, d, "TooltipBackdropTemplate")
  menu:SetPoint("TOPLEFT", d, "BOTTOMLEFT", 0, -2)
  menu:SetSize(width, #options * 18 + 12)
  menu:SetFrameStrata("FULLSCREEN_DIALOG")
  menu:EnableMouse(true)
  menu:Hide()
  local checks = {}
  local function Update()
    local set = getSet()
    for i, opt in ipairs(options) do
      if opt[1] == nil then checks[i]:SetShown(set == nil or next(set) == nil)
      else checks[i]:SetShown(set ~= nil and set[opt[1]] == true) end
    end
  end
  for i, opt in ipairs(options) do
    local b = CreateFrame("Button", nil, menu)
    b:SetSize(width - 12, 18)
    b:SetPoint("TOPLEFT", 6, -6 - (i - 1) * 18)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    local check = b:CreateTexture(nil, "OVERLAY")
    check:SetSize(14, 14)
    check:SetPoint("LEFT", 2, 0)
    check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
    checks[i] = check
    local t = Label(b, QualityName(opt[1]), "GameFontHighlightSmall")
    t:SetPoint("LEFT", 20, 0)
    b:SetScript("OnClick", function()
      local set
      if opt[1] ~= nil then
        set = {}
        for k, v in pairs(getSet() or {}) do set[k] = v end
        set[opt[1]] = not set[opt[1]] or nil
        if next(set) == nil then set = nil end
      end
      onChange(set)
      Update()
    end)
  end
  d:SetScript("OnClick", function() Update() menu:SetShown(not menu:IsShown()) end)
  d:SetScript("OnHide", function() menu:Hide() end)
  -- Close on a click anywhere outside the menu and its button. Polled while
  -- open, so it needs no event that this client might not have.
  menu:SetScript("OnUpdate", function(self)
    if (IsMouseButtonDown("LeftButton") or IsMouseButtonDown("RightButton"))
      and not self:IsMouseOver() and not d:IsMouseOver() then
      self:Hide()
    end
  end)
  d.menu = menu
  return d
end

----------------------------------------------------------------------
-- Browse
----------------------------------------------------------------------
local function BuildBrowse(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()

  local search = CreateFrame("EditBox", nil, p, "SearchBoxTemplate")
  search:SetSize(190, 20)
  search:SetPoint("TOPLEFT", 20, -6)
  search:HookScript("OnTextChanged", function(self)
    state.text = self:GetText() or ""
    state.page = 1
    UI:Refresh()
  end)
  p.search = search

  -- Required level range
  local lvl = Label(p, "Level", "GameFontNormalSmall")
  lvl:SetPoint("LEFT", search, "RIGHT", 14, 0)
  p.minLevel = EditBox(p, 26, true)
  p.minLevel:SetMaxLetters(2)
  p.minLevel:SetPoint("LEFT", lvl, "RIGHT", 8, 0)
  local dash = Label(p, "-", "GameFontHighlightSmall")
  dash:SetPoint("LEFT", p.minLevel, "RIGHT", 4, 0)
  p.maxLevel = EditBox(p, 26, true)
  p.maxLevel:SetMaxLetters(2)
  p.maxLevel:SetPoint("LEFT", dash, "RIGHT", 8, 0)
  local function LevelChanged()
    state.minLevel = tonumber(p.minLevel:GetText())
    state.maxLevel = tonumber(p.maxLevel:GetText())
    state.page = 1
    UI:Refresh()
  end
  p.minLevel:HookScript("OnTextChanged", LevelChanged)
  p.maxLevel:HookScript("OnTextChanged", LevelChanged)

  p.rarity = Dropdown(p, 120, RARITIES, function() return state.quality end, function(set)
    state.quality = set
    state.page = 1
    UI:Refresh()
  end)
  p.rarity:SetPoint("LEFT", p.maxLevel, "RIGHT", 12, 0)

  p.sell = Button(p, "For Sale", 90)
  p.sell:SetPoint("LEFT", p.rarity, "RIGHT", 16, 0)
  p.buy = Button(p, "Requests", 90)
  p.buy:SetPoint("LEFT", p.sell, "RIGHT", 4, 0)
  -- Skill to craft, shown on Requests only.
  p.skillLabel = Label(p, "Skill", "GameFontNormalSmall")
  p.skillLabel:SetPoint("LEFT", p.buy, "RIGHT", 14, 0)
  p.minSkill = EditBox(p, 30, true)
  p.minSkill:SetMaxLetters(3)
  p.minSkill:SetPoint("LEFT", p.skillLabel, "RIGHT", 8, 0)
  local sdash = Label(p, "-", "GameFontHighlightSmall")
  sdash:SetPoint("LEFT", p.minSkill, "RIGHT", 4, 0)
  p.maxSkill = EditBox(p, 30, true)
  p.maxSkill:SetMaxLetters(3)
  p.maxSkill:SetPoint("LEFT", sdash, "RIGHT", 8, 0)
  p.skillDash = sdash
  local function SkillChanged()
    state.minSkill = tonumber(p.minSkill:GetText())
    state.maxSkill = tonumber(p.maxSkill:GetText())
    UI:Refresh()
  end
  p.minSkill:HookScript("OnTextChanged", SkillChanged)
  p.maxSkill:HookScript("OnTextChanged", SkillChanged)
  for _, w in ipairs({ lvl, p.skillLabel }) do
    local hit = CreateFrame("Frame", nil, p)
    hit:SetAllPoints(w)
    hit:EnableMouse(true)
    hit:SetScript("OnEnter", function(self)
      BM.Util.TipOwner(self)
      GameTooltip:SetText(w == lvl and "Level required to wear or use the item." or
        "Profession skill needed to craft it.", 1, 1, 1, 1, true)
      GameTooltip:Show()
    end)
    hit:SetScript("OnLeave", function() GameTooltip:Hide() end)
  end
  p.sell:SetScript("OnClick", function() state.side = "S"; state.page = 1; UI:Refresh() end)
  p.buy:SetScript("OnClick", function() state.side = "B"; state.page = 1; UI:Refresh() end)

  p.count = Label(p, "", "GameFontHighlightSmall")
  p.count:SetPoint("TOPRIGHT", -16, -10)

  -- For Sale: category list and listings. Requests: the recipe browser (CraftUI.lua).
  local sv = CreateFrame("Frame", nil, p)
  sv:SetAllPoints()
  p.saleView = sv
  local listW = WIDTH - 40 - CAT_W - 10
  p.categories = BuildCategories(sv, 18 + ROWS * ROW_H)

  local list = CreateFrame("Frame", nil, sv)
  list:SetPoint("TOPLEFT", 14 + CAT_W + 10, -36)
  list:SetSize(listW, 18 + ROWS * ROW_H)
  p.header = CreateHeader(list)
  local body = CreateFrame("Frame", nil, list)
  body:SetPoint("TOPLEFT", 0, -20)
  body:SetSize(listW, ROWS * ROW_H)
  p.rows = {}
  for i = 1, ROWS do
    local row = CreateRow(body, i, { "Contact" }, listW)
    row.action:SetScript("OnClick", function() UI:Contact(row.listing) end)
    p.rows[i] = row
  end
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta)
    state.page = state.page - delta
    UI:Refresh()
  end)

  p.pager = Pager(sv, function(d) state.page = state.page + d; UI:Refresh() end)
  p.pager:SetPoint("BOTTOMLEFT", 14 + CAT_W + 10, 8)
  p.craftView = UI:BuildCraftView(p)
  return p
end

function UI:Contact(l)
  if not l then return end
  local item = ItemLink(l.itemID) or BM.Store:ItemLabel(l)
  local verb = l.side == "S" and "buy" or "sell you"
  local msg = string.format("Hi! I'd like to %s %s x%d at %s each, from your Black Market listing.",
    verb, item, l.count, U.MoneyPlain(l.price))
  BM.db.contacts[l.seller] = { key = l.key, time = U.Now() }
  BM.Deliveries:Track(l)
  OpenWhisper(l.seller, msg)
end

----------------------------------------------------------------------
-- Post
----------------------------------------------------------------------
local post = { itemID = nil }

----------------------------------------------------------------------
-- Price comparison beside the Post form: everyone's for-sale listings of
-- the chosen item, cheapest per item first.
----------------------------------------------------------------------
local CMP_ROWS, CMP_H = 15, 18
local CMP_COLS = { { "seller", "Seller", 150 }, { "count", "Qty", 45 }, { "price", "Price each", 130 } }

local function BuildCompare(p)
  local c = CreateFrame("Frame", nil, p)
  c:SetPoint("TOPRIGHT", -14, -24)
  c:SetSize(340, 40 + CMP_ROWS * CMP_H)
  local bg = c:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.25)
  c.title = Label(c, "", "GameFontNormal")
  c.title:SetPoint("TOPLEFT", 8, -6)
  local x = 8
  for _, col in ipairs(CMP_COLS) do
    local h = Label(c, col[2], "GameFontNormalSmall")
    h:SetPoint("TOPLEFT", x, -24)
    x = x + col[3]
  end
  c.rows = {}
  for i = 1, CMP_ROWS do
    local row = CreateFrame("Frame", nil, c)
    row:SetSize(324, CMP_H)
    row:SetPoint("TOPLEFT", 8, -40 - (i - 1) * CMP_H)
    row.cells = {}
    local cx = 0
    for _, col in ipairs(CMP_COLS) do
      local fs = Label(row, "", "GameFontHighlightSmall")
      fs:SetPoint("LEFT", cx, 0)
      fs:SetWidth(col[3] - 6)
      fs:SetJustifyH("LEFT")
      fs:SetWordWrap(false)
      row.cells[col[1]] = fs
      cx = cx + col[3]
    end
    c.rows[i] = row
  end
  c.empty = Label(c, "", "GameFontDisableSmall")
  c.empty:SetPoint("TOPLEFT", 8, -44)
  c.offset = 0
  c:EnableMouseWheel(true)
  c:SetScript("OnMouseWheel", function(self, delta)
    self.offset = self.offset - delta * 3
    self:Fill(post.itemID)
  end)

  function c:Fill(itemID)
    if not itemID then self:Hide() return end
    self:Show()
    local list = {}
    for _, l in ipairs(BM.Store:Query({ side = "S", sort = "price" })) do
      if l.itemID == itemID then list[#list + 1] = l end
    end
    self.offset = U.Clamp(self.offset, 0, math.max(0, #list - CMP_ROWS))
    self.title:SetText("For sale now (" .. #list .. "), cheapest first")
    self.empty:SetText(#list == 0 and "Nobody is selling this right now." or "")
    local me = BM:Me()
    for i, row in ipairs(self.rows) do
      local l = list[self.offset + i]
      if l then
        local pending = BM.Store:IsPending(l)
        local who = l.seller == me and BM.Presence:Colorize(me, "You")
          or (BM.Presence:Colorize(l.seller) .. (l.verified and "" or "|cff999999*|r"))
        row.cells.seller:SetText(who .. (pending and " |cffffd000(pending)|r" or ""))
        row.cells.count:SetText(l.count)
        row.cells.price:SetText(U.Money(l.price))
        row:SetAlpha(pending and 0.6 or 1)
        row:Show()
      else
        row:Hide()
      end
    end
  end
  c:Hide()
  return c
end

-- "AH lowest: 1g 20s / scanned 2h ago" beside the price boxes.
local function UpdateAHPrice(p, itemID)
  local price, at = BM.AHScan:LowestPrice(itemID)
  p.ahPrice:SetEnabled(price ~= nil)
  if not itemID then
    p.ahInfo:SetText("")
  elseif not BM.AHScan:LastScanned() then
    p.ahInfo:SetText("No auction house scan yet.\nOpen the AH and click Scan AH.")
  elseif price then
    p.ahInfo:SetText("AH lowest: " .. U.Money(price) .. " each\n|cff999999scanned " .. U.Age(at) .. " ago|r")
  else
    p.ahInfo:SetText("Not on the AH in the last scan\n|cff999999scanned " .. U.Age(BM.AHScan:LastScanned()) .. " ago|r")
  end
  return price
end

local function SetPostItem(itemID)
  local p = panels.post
  if itemID ~= post.itemID then
    post.priceTyped = false
    -- Quantity starts at 1 for every new item; Max or typing changes it.
    if itemID and not post.editing then p.qty:SetText("1") end
  end
  post.itemID = itemID
  local ahPrice = UpdateAHPrice(p, itemID)
  -- Fill the price from the auction house unless the player typed one or is
  -- editing an existing listing. Works for sales and requests alike.
  if not post.editing and not post.priceTyped then
    post.filling = true
    SetMoneyBoxes(p.gold, p.silver, p.copper, ahPrice)
    post.filling = false
  end
  if not itemID then
    p.slot.icon:SetTexture(nil)
    p.itemName:SetText("Drop an item here, or Shift-click one in your bags")
    p.hint:SetText("")
    p.max:Disable()
    p.compare:Fill(nil)
    return
  end
  p.max:Enable()
  p.slot.icon:SetTexture(BM.Store:ItemIcon(itemID))
  p.itemName:SetText(ItemLink(itemID) or ("item:" .. itemID))
  local inBags = BM.Inventory:BagCount(itemID)
  local inBank, bankKnown = BM.Inventory:BankCount(itemID)
  local exceptN = post.editing and post.editing.n
  local avail, _, listed = BM.Inventory:Available(itemID, exceptN)
  local lowest
  for _, l in ipairs(BM.Store:Query({ side = "S" })) do
    if l.itemID == itemID and l.seller ~= BM:Me() and (not lowest or l.price < lowest) then lowest = l.price end
  end
  -- The bank count is from the last bank visit; "?" until the bank has been opened once.
  local hint = "In your bags: " .. inBags .. "    In your bank: " .. (bankKnown and inBank or "? (open your bank once)")
  local second = {}
  if listed > 0 then second[#second + 1] = "Already listed: " .. listed .. "    Left to sell: " .. avail end
  if lowest then second[#second + 1] = "Lowest on Black Market: " .. U.Money(lowest) .. " each" end
  if #second > 0 then hint = hint .. "\n" .. table.concat(second, "    ") end
  local why = BM.Inventory:CannotListReason(itemID, "S")
  if why then hint = hint .. "\n|cffff4040This item is " .. why .. " and can't be traded" ..
    (why == "soulbound" and " (it can still be requested)." or ".") .. "|r" end
  p.hint:SetText(hint)
  if p.compare.lastItem ~= itemID then p.compare.offset = 0 end
  p.compare.lastItem = itemID
  p.compare:Fill(itemID)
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
    BM.Util.TipOwner(self)
    GameTooltip:SetItemByID(post.itemID)
    GameTooltip:Show()
  end)
  slot:SetScript("OnLeave", function() GameTooltip:Hide() end)
  p.slot = slot

  p.itemName = Label(p, "", "GameFontHighlight")
  p.itemName:SetPoint("LEFT", slot, "RIGHT", 12, 8)
  p.hint = Label(p, "", "GameFontDisableSmall")
  p.hint:SetPoint("TOPLEFT", p.itemName, "BOTTOMLEFT", 0, -6)
  p.hint:SetWidth(500) -- stay clear of the For sale now panel
  p.hint:SetJustifyH("LEFT")

  local y = -100
  local qtyLabel = Label(p, "Quantity")
  qtyLabel:SetPoint("TOPLEFT", 24, y)
  p.qty = EditBox(p, 70, true)
  p.qty:SetPoint("TOPLEFT", 130, y + 4)
  -- Max: everything of this item in your bags.
  p.max = Button(p, "Max", 50, 22)
  p.max:SetPoint("LEFT", p.qty, "RIGHT", 6, 0)
  p.max:SetScript("OnClick", function()
    if not post.itemID then return end
    local n = BM.Inventory:MaxToList(post.itemID, post.editing and post.editing.n)
    if n > 0 then p.qty:SetText(n) else BM:Print("All of these you have are already listed.") end
  end)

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
  for _, e in ipairs({ p.gold, p.silver, p.copper }) do
    e:HookScript("OnTextChanged", function(_, userInput)
      if userInput and not post.filling then post.priceTyped = true end
    end)
  end
  -- Put the auction house's lowest price back after typing over it.
  p.ahPrice = Button(p, "AH price", 72, 22)
  p.ahPrice:SetPoint("LEFT", cl, "RIGHT", 12, 0)
  p.ahPrice:SetScript("OnClick", function()
    local price = BM.AHScan:LowestPrice(post.itemID)
    if not price then return end
    post.filling = true
    SetMoneyBoxes(p.gold, p.silver, p.copper, price)
    post.filling = false
    post.priceTyped = false
  end)
  p.ahPrice:SetScript("OnEnter", function(self)
    BM.Util.TipOwner(self)
    GameTooltip:SetText("Use the lowest buyout per item from the last auction house scan.", 1, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  p.ahPrice:SetScript("OnLeave", function() GameTooltip:Hide() end)
  p.ahInfo = Label(p, "", "GameFontHighlightSmall")
  p.ahInfo:SetPoint("LEFT", p.ahPrice, "RIGHT", 8, 0)
  p.ahInfo:SetWidth(165)
  p.ahInfo:SetJustifyH("LEFT")

  y = y - 34
  local sideLabel = Label(p, "Listing type")
  sideLabel:SetPoint("TOPLEFT", 24, y)
  p.sideSell = CreateFrame("CheckButton", nil, p, "UIRadioButtonTemplate")
  p.sideSell:SetPoint("TOPLEFT", 130, y + 2)
  local ss = Label(p, "I'm selling", "GameFontHighlight") ss:SetPoint("LEFT", p.sideSell, "RIGHT", 4, 0)
  p.sideBuy = CreateFrame("CheckButton", nil, p, "UIRadioButtonTemplate")
  p.sideBuy:SetPoint("LEFT", ss, "RIGHT", 24, 0)
  local sb = Label(p, "I'm requesting it", "GameFontHighlight") sb:SetPoint("LEFT", p.sideBuy, "RIGHT", 4, 0)
  p.sideSell:SetChecked(true)

  -- Second choice, which depends on the listing type:
  --   selling:    Direct trades only (D) / Direct or mail delivery (M)
  --   requesting: Will provide mats (P) / Mats not provided (N)
  y = y - 34
  p.optLabel = Label(p, "Delivery")
  p.optLabel:SetPoint("TOPLEFT", 24, y)
  p.optA = CreateFrame("CheckButton", nil, p, "UIRadioButtonTemplate")
  p.optA:SetPoint("TOPLEFT", 130, y + 2)
  p.optAText = Label(p, "", "GameFontHighlight") p.optAText:SetPoint("LEFT", p.optA, "RIGHT", 4, 0)
  p.optB = CreateFrame("CheckButton", nil, p, "UIRadioButtonTemplate")
  p.optB:SetPoint("LEFT", p.optAText, "RIGHT", 24, 0)
  p.optBText = Label(p, "", "GameFontHighlight") p.optBText:SetPoint("LEFT", p.optB, "RIGHT", 4, 0)
  p.optA:SetScript("OnClick", function() p.optA:SetChecked(true) p.optB:SetChecked(false) end)
  p.optB:SetScript("OnClick", function() p.optB:SetChecked(true) p.optA:SetChecked(false) end)
  -- Show the choices for the current listing type; opt picks one ("D", "M", "P", "N").
  function p:SetSide(side, opt)
    self.sideSell:SetChecked(side == "S")
    self.sideBuy:SetChecked(side == "B")
    if side == "B" then
      self.optLabel:SetText("Materials")
      self.optAText:SetText("Will provide mats")
      self.optBText:SetText("Mats not provided")
      self.optCodes = { "P", "N" }
    else
      self.optLabel:SetText("Delivery")
      self.optAText:SetText("Direct trades only")
      self.optBText:SetText("Direct or mail delivery")
      self.optCodes = { "D", "M" }
    end
    local second = opt == self.optCodes[2]
    self.optA:SetChecked(not second)
    self.optB:SetChecked(second)
  end
  function p:GetOption()
    return self.optB:GetChecked() and self.optCodes[2] or self.optCodes[1]
  end
  p.sideSell:SetScript("OnClick", function() p:SetSide("S") end)
  -- Requests are for crafted items (1.0) and are posted from Browse > Requests.
  -- Old requests can still be edited here.
  p.sideBuy:SetScript("OnClick", function()
    if post.editing then return p:SetSide("B") end
    p:SetSide("S")
    local recipes = post.itemID and BM.Recipes:ForItem(post.itemID)
    if recipes then
      UI:ShowCraftRecipe(recipes[1])
    else
      BM:Print("Requests are for crafted items. Open Browse > Requests and pick a recipe"
        .. (post.itemID and " (no profession makes this item)." or "."))
    end
  end)
  p:SetSide("S")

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
    local why = BM.Inventory:CannotListReason(post.itemID, side)
    if why then
      return BM:Print((ItemLink(post.itemID) or "That item") .. " is " .. why .. " and can't be traded, so it can't be "
        .. (side == "B" and "requested." or "listed for sale."))
    end
    if side == "S" then
      local avail, held, listed = BM.Inventory:Available(post.itemID, post.editing and post.editing.n)
      if qty > avail then
        return BM:Print(string.format("You can list at most %d more of %s: you have %d (bags and bank) and %d %s already listed.",
          avail, ItemLink(post.itemID) or "that item", held, listed, listed == 1 and "is" or "are"))
      end
    end
    if post.editing then
      BM.Store:Update(post.editing.n, qty, price, p.note:GetText(), side, p:GetOption())
      BM:Print("Relisted " .. (ItemLink(post.itemID) or post.itemID) .. " x" .. qty .. " at " .. U.Money(price) .. " each.")
    else
      BM.Store:Post(post.itemID, qty, price, side, p.note:GetText(), nil, p:GetOption())
      BM:Print("Listed " .. (ItemLink(post.itemID) or post.itemID) .. " x" .. qty .. " at " .. U.Money(price) .. " each.")
    end
    UI:EndEdit()
    UI:ShowTab("mine")
  end)

  p.cancelEdit = Button(p, "Back", 80, 26)
  p.cancelEdit:SetPoint("LEFT", p.postButton, "RIGHT", 8, 0)
  p.cancelEdit:SetScript("OnClick", function() UI:EndEdit() UI:ShowTab("mine") end)
  p.cancelEdit:Hide()

  -- Take the listing being edited down for good.
  p.removeListing = Button(p, "Cancel listing", 120, 26)
  p.removeListing:SetPoint("LEFT", p.cancelEdit, "RIGHT", 24, 0)
  p.removeListing:SetScript("OnClick", function(self)
    local l = post.editing
    if not l then return end
    if not ArmConfirm(self, p, l.key, "Cancel listing") then return end
    UI:EndEdit()
    UI:CancelListing(l)
    UI:ShowTab("mine")
  end)
  p.removeListing:SetScript("OnEnter", function(self)
    BM.Util.TipOwner(self)
    GameTooltip:SetText("Take this listing down. Click twice to confirm.", 1, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  p.removeListing:SetScript("OnLeave", function() GameTooltip:Hide() end)
  p.removeListing:Hide()
  p.UpdateTotal = UpdateTotal

  p.compare = BuildCompare(p)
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
  SetMoneyBoxes(p.gold, p.silver, p.copper, l.price)
  p.note:SetText(l.note or "")
  p:SetSide(l.side, BM.Store:Option(l))
  p.postButton:SetText("Save and relist")
  p.cancelEdit:Show()
  p.confirmKey = nil
  p.removeListing:SetText(l.side == "B" and "Cancel request" or "Cancel listing")
  p.removeListing:Show()
  p.UpdateTotal()
  self:ShowTab("post")
end

function UI:EndEdit()
  local p = panels.post
  post.editing = nil
  post.priceTyped = false
  p.qty:SetText("")
  SetMoneyBoxes(p.gold, p.silver, p.copper, nil)
  p.note:SetText("")
  p:SetSide("S")
  p.postButton:SetText("Post listing")
  p.cancelEdit:Hide()
  p.removeListing:Hide()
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
-- Seller / Buyer switch shared by My Listings and Negotiations.
-- Seller side: your sales, and other players' requests you answered.
-- Buyer side: your requests, and other players' sales you contacted.
-- Labels differ per tab: My Listings says Selling / Requests,
-- Negotiations says As Seller / As Buyer.
----------------------------------------------------------------------
local function RoleSwitch(parent, key, sellerText, buyerText)
  sellerText, buyerText = sellerText or "As Seller", buyerText or "As Buyer"
  local f = CreateFrame("Frame", nil, parent)
  f:SetSize(250, 22)
  f.seller = Button(f, sellerText, 122, 22)
  f.seller:SetPoint("LEFT", 0, 0)
  f.buyer = Button(f, buyerText, 122, 22)
  f.buyer:SetPoint("LEFT", f.seller, "RIGHT", 4, 0)
  f.seller:SetScript("OnClick", function() state[key] = "seller" UI:Refresh() end)
  f.buyer:SetScript("OnClick", function() state[key] = "buyer" UI:Refresh() end)
  -- Lit button = the view you're on. Counts flag deals waiting for you.
  function f:Set(role, sellerWaiting, buyerWaiting)
    local function label(text, n) return n and n > 0 and (text .. " |cffffd000(" .. n .. "!)|r") or text end
    self.seller:SetText(label(sellerText, sellerWaiting))
    self.buyer:SetText(label(buyerText, buyerWaiting))
    SetSelected(self.seller, role == "seller")
    SetSelected(self.buyer, role == "buyer")
  end
  return f
end

----------------------------------------------------------------------
-- My listings
----------------------------------------------------------------------
local function FillMineListing(row, l)
  FillRow(row, l, true)
  row.buttons[1]:SetText(l.side == "B" and "Filled" or "Sold")
  row.buttons[2]:SetText(BM.Store:IsPending(l) and "Release" or "Pending")
  row.buttons[4]:SetText(row.confirmKey == l.key and "Sure?" or "Cancel")
  local n = BM.Inquiries:Count(l)
  if n > 0 then
    local waiting = 0
    for _, g in ipairs(BM.Negotiations:Groups(BM.Negotiations:Role(l, true))) do
      if g.l == l then
        for _, x in ipairs(g.items) do if BM.Negotiations:NeedsAnswer(x) then waiting = waiting + 1 end end
      end
    end
    -- Yellow with "!" while someone waits for your answer.
    local text = n .. " asked"
    row.expand:SetText(waiting > 0 and ("|cffffd000" .. text .. "!|r") or text)
    row.expand:Show()
  else
    row.expand:Hide()
  end
end

local function BuildMine(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  p.title = Label(p, "Listings stay up while you log in at least every 14 days. When listed items leave your bags and bank, the quantity drops to what you have left.", "GameFontHighlightSmall")
  p.title:SetPoint("TOPLEFT", 14, -8)
  p.title:SetWidth(640)
  p.title:SetJustifyH("LEFT")
  p.role = RoleSwitch(p, "mineRole", "Selling", "Requests")
  p.role:SetPoint("TOPRIGHT", -14, -6)

  local list = CreateFrame("Frame", nil, p)
  list:SetPoint("TOPLEFT", 14, -36)
  list:SetSize(WIDTH - 40, 18 + ROWS * ROW_H)
  CreateHeader(list, true)
  local body = CreateFrame("Frame", nil, list)
  body:SetPoint("TOPLEFT", 0, -20)
  body:SetSize(WIDTH - 40, ROWS * ROW_H)
  p.rows = {}
  for i = 1, ROWS do
    local row = CreateRow(body, i, { "Sold", "Pending", "Edit", "Cancel" }, WIDTH - 40, { 50, 64, 44, 58 })
    row.buttons[1]:SetScript("OnClick", function()
      local l = row.listing
      if not l then return end
      if l.side == "B" then
        BM.Store:Remove(l.n, "filled")
        BM:Print("Marked your request for " .. BM.Store:ItemLabel(l) .. " x" .. l.count .. " as filled. It's off the board.")
      else
        BM.Store:Remove(l.n, "sold")
        BM:Print("Marked " .. BM.Store:ItemLabel(l) .. " x" .. l.count .. " as sold. It's off the market.")
      end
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
      local l = row.listing
      if not l then return end
      if l.kind == "craft" then UI:EditCraft(l) else UI:BeginEdit(l) end
    end)
    row.buttons[4]:SetScript("OnClick", function(self)
      local l = row.listing
      if l and ArmConfirm(self, row, l.key, "Cancel") then UI:CancelListing(l) end
    end)
    for _, b in ipairs(row.buttons) do
      b:SetScript("OnEnter", function(self)
        BM.Util.TipOwner(self)
        local tips = {
          Sold = "Mark as sold and take it off the market.",
          Filled = "Mark the request as filled and take it down.",
          Cancel = "Take this listing down. Click twice to confirm.",
          ["Sure?"] = "Click again to take it down.",
          Pending = "Hold it for a buyer for up to 24 hours. Other players see it as pending.",
          Release = "Put it back on sale now.",
          Edit = "Change the quantity, price or note and relist it.",
        }
        GameTooltip:SetText(tips[self:GetText()] or "", 1, 1, 1, 1, true)
        GameTooltip:Show()
      end)
      b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end
    -- "3 asked": opens this listing in Negotiations.
    row.expand = Button(row, "", 60, ROW_H - 4, true)
    row.expand:SetPoint("RIGHT", row.buttons[1], "LEFT", -8, 0)
    local function Open()
      local l = row.listing
      if l and BM.Inquiries:Count(l) > 0 then UI:ShowNegotiation(l) end
    end
    row.expand:SetScript("OnClick", Open)
    row:SetScript("OnClick", Open)
    row.expand:SetScript("OnEnter", function(self)
      BM.Util.TipOwner(self)
      GameTooltip:SetText("Players who contacted you about this listing. Click to see them in Negotiations.", 1, 1, 1, 1, true)
      GameTooltip:Show()
    end)
    row.expand:SetScript("OnLeave", function() GameTooltip:Hide() end)
    p.rows[i] = row
  end
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta)
    state.minePage = state.minePage - delta
    UI:Refresh()
  end)
  p.pager = Pager(p, function(d) state.minePage = state.minePage + d; UI:Refresh() end)
  p.pager:SetPoint("BOTTOMLEFT", 14, 8)
  p.empty = Label(p, "", "GameFontDisable")
  p.empty:SetPoint("TOPLEFT", 20, -64)
  return p
end

function UI:CancelListing(l)
  if not BM.Store:Remove(l.n, "cancelled") then return end
  BM:Print("Cancelled your " .. (l.side == "B" and "request for " or "listing of ") .. BM.Store:ItemLabel(l) .. " x" .. l.count .. ".")
  self:Refresh()
end

----------------------------------------------------------------------
-- Negotiations: every deal in progress, grouped by listing, from the
-- seller's or the buyer's side. Pick a player's line to see the details:
-- delivery (mail or direct trade, where to meet), price offers both ways,
-- whisper and dismiss.
----------------------------------------------------------------------
local NEG_ROWS, NEG_ROW_H = 10, 24
local NEG_COLS = {
  { "name", "Item / Player", 230 }, { "count", "Qty", 40 }, { "listed", "Listed price", 105 },
  { "deal", "Offer", 165 }, { "delivery", "Delivery", 170 }, { "status", "Status", 125 }, { "last", "Last message", 85 },
}

-- Flat list for the rows: a line per listing, then a line per player.
local function NegEntries(role)
  local out = {}
  for _, g in ipairs(BM.Negotiations:Groups(role)) do
    out[#out + 1] = { g = g }
    for _, x in ipairs(g.items) do out[#out + 1] = { g = g, x = x } end
  end
  return out
end

----------------------------------------------------------------------
-- About: creator, links and the version line for bug reports
----------------------------------------------------------------------
-- In-game text can't be clicked or copied, so links sit in read-only edit
-- boxes: click one to select it, then Ctrl+C.
local function CopyField(parent, value)
  local e = EditBox(parent, 420)
  e:SetText(value)
  e:SetCursorPosition(0)
  e:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
  e:SetScript("OnEditFocusLost", function(self) self:HighlightText(0, 0) end)
  e:SetScript("OnTextChanged", function(self, user)
    if user then self:SetText(value) self:HighlightText() end
  end)
  return e
end

local function BuildAbout(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  local title = Label(p, "Black Market", "GameFontNormalHuge")
  title:SetPoint("TOP", 0, -40)
  local ver = Label(p, "Version " .. BM.VERSION, "GameFontHighlight")
  ver:SetPoint("TOP", title, "BOTTOM", 0, -8)
  local by = Label(p, "Created by " .. BM.AUTHOR, "GameFontNormalLarge")
  by:SetPoint("TOP", ver, "BOTTOM", 0, -16)
  local blurb = Label(p, "Trade directly with other players: no deposits, no auction house cut, no listing timers.", "GameFontHighlightSmall")
  blurb:SetPoint("TOP", by, "BOTTOM", 0, -12)

  local rows = {
    { "GitHub", BM.GITHUB },
    { "Discord", BM.DISCORD },
    { "Bug report line", function() return BM:VersionLine() end },
  }
  local y = -200
  p.fields = {}
  for _, r in ipairs(rows) do
    local l = Label(p, r[1], "GameFontNormal")
    l:SetPoint("TOPRIGHT", p, "TOP", -230, y - 3)
    l:SetJustifyH("RIGHT")
    local value = type(r[2]) == "function" and r[2]() or r[2]
    local e = CopyField(p, value)
    e:SetPoint("TOPLEFT", p, "TOP", -210, y)
    p.fields[#p.fields + 1] = e
    y = y - 34
  end
  local hint = Label(p, "Click a box to select it, then press Ctrl+C to copy.", "GameFontDisableSmall")
  hint:SetPoint("TOP", p, "TOP", 0, y - 6)
  local help = Label(p, "Report bugs in #bug-reports on Discord (paste the bug report line). Beta builds are in #beta-downloads.", "GameFontHighlightSmall")
  help:SetPoint("TOP", hint, "BOTTOM", 0, -14)
  return p
end

local function BuildNegotiations(parent)
  local p = CreateFrame("Frame", nil, parent)
  p:SetAllPoints()
  p.offset = 0
  p.role = RoleSwitch(p, "negRole")
  p.role:SetPoint("TOPLEFT", 14, -6)
  p.help = Label(p, "", "GameFontHighlightSmall")
  p.help:SetPoint("LEFT", p.role, "RIGHT", 16, 0)
  local x = 14
  for _, col in ipairs(NEG_COLS) do
    local h = Label(p, col[2], "GameFontNormalSmall")
    h:SetPoint("TOPLEFT", x, -36)
    x = x + col[3]
  end
  p.rows = {}
  for i = 1, NEG_ROWS do
    local row = CreateFrame("Button", nil, p)
    row:SetSize(WIDTH - 40, NEG_ROW_H)
    row:SetPoint("TOPLEFT", 14, -50 - (i - 1) * NEG_ROW_H)
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row.bg = row:CreateTexture(nil, "BACKGROUND")
    row.bg:SetAllPoints()
    row.cells = {}
    local cx = 0
    for _, col in ipairs(NEG_COLS) do
      local fs = Label(row, "", "GameFontHighlightSmall")
      fs:SetPoint("LEFT", cx, 0)
      fs:SetWidth(col[3] - 6)
      fs:SetJustifyH("LEFT")
      fs:SetWordWrap(false)
      row.cells[col[1]] = fs
      cx = cx + col[3]
    end
    row:SetScript("OnClick", function(self)
      local e = self.e
      if not e then return end
      if e.x then
        state.negSel = e.x.id
      elseif e.g.items[1] then
        state.negSel = e.g.items[1].id
      end
      UI:Refresh()
    end)
    row:SetScript("OnEnter", function(self)
      local e = self.e
      if not e then return end
      BM.Util.TipOwner(self)
      if e.x then
        local x = e.x
        GameTooltip:SetText(x.other, BM.Presence:Color(x.other))
        GameTooltip:AddLine(BM.Presence:Describe(x.other), BM.Presence:Color(x.other))
        local msg = x.mine and x.rec.msg or ""
        if msg ~= "" then
          GameTooltip:AddLine(" ")
          GameTooltip:AddLine(msg, 1, 1, 1, true)
        end
      else
        SetListingTooltip(e.g.l)
        local opt = BM.Store:OptionText(e.g.l)
        if opt then GameTooltip:AddLine(opt, 0.6, 0.8, 1) end
      end
      GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    p.rows[i] = row
  end
  p:EnableMouseWheel(true)
  p:SetScript("OnMouseWheel", function(_, delta)
    p.offset = math.max(0, p.offset - delta)
    UI:Refresh()
  end)
  p.empty = Label(p, "", "GameFontDisable")
  p.empty:SetPoint("TOPLEFT", 20, -60)

  ---------------- details of the selected player ----------------
  local box = CreateFrame("Frame", nil, p)
  box:SetPoint("TOPLEFT", 14, -50 - NEG_ROWS * NEG_ROW_H - 8)
  box:SetPoint("BOTTOMRIGHT", -14, 4)
  local bg = box:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.25)
  p.box = box
  box.title = Label(box, "", "GameFontNormal")
  box.title:SetPoint("TOPLEFT", 10, -7)
  box.title:SetWidth(880)
  box.title:SetJustifyH("LEFT")
  box.title:SetWordWrap(false)

  -- Delivery line. The player who contacted asks; the lister accepts or declines.
  local how = Label(box, "Delivery", "GameFontHighlight")
  how:SetPoint("TOPLEFT", 10, -32)
  box.trade = CreateFrame("CheckButton", nil, box, "UIRadioButtonTemplate")
  box.trade:SetPoint("TOPLEFT", 100, -30)
  box.tradeText = Label(box, "Direct trade", "GameFontHighlight") box.tradeText:SetPoint("LEFT", box.trade, "RIGHT", 4, 0)
  box.mail = CreateFrame("CheckButton", nil, box, "UIRadioButtonTemplate")
  box.mail:SetPoint("LEFT", box.tradeText, "RIGHT", 20, 0)
  box.mailText = Label(box, "Mail delivery", "GameFontHighlight") box.mailText:SetPoint("LEFT", box.mail, "RIGHT", 4, 0)
  box.trade:SetScript("OnClick", function() box.trade:SetChecked(true) box.mail:SetChecked(false) end)
  box.mail:SetScript("OnClick", function() box.mail:SetChecked(true) box.trade:SetChecked(false) end)
  box.details = EditBox(box, 330)
  box.details:SetPoint("TOPLEFT", 470, -28)
  box.details:SetMaxLetters(BM.Deliveries.DETAILS_MAX)
  box.detailsHint = Label(box, "where to meet / who to mail", "GameFontDisableSmall")
  box.detailsHint:SetPoint("BOTTOMLEFT", box.details, "TOPLEFT", -2, 0)
  box.send = Button(box, "Ask", 70, 22)
  box.send:SetPoint("LEFT", box.details, "RIGHT", 6, 0)
  box.deliveryText = Label(box, "", "GameFontHighlight")
  box.deliveryText:SetPoint("TOPLEFT", 100, -32)
  box.deliveryText:SetWidth(560)
  box.deliveryText:SetJustifyH("LEFT")
  box.deliveryText:SetWordWrap(false)
  box.dAccept = Button(box, "Accept", 70, 22)
  box.dAccept:SetPoint("TOPLEFT", 670, -28)
  box.dDecline = Button(box, "Decline", 70, 22)
  box.dDecline:SetPoint("LEFT", box.dAccept, "RIGHT", 4, 0)

  -- Price line: either side can offer a price per item; the other accepts or declines (or counters).
  local pr = Label(box, "Price", "GameFontHighlight")
  pr:SetPoint("TOPLEFT", 10, -62)
  box.priceText = Label(box, "", "GameFontHighlight")
  box.priceText:SetPoint("TOPLEFT", 100, -62)
  box.priceText:SetWidth(300)
  box.priceText:SetJustifyH("LEFT")
  box.gold = EditBox(box, 60, true)
  box.gold:SetPoint("TOPLEFT", 412, -58)
  local gl = Label(box, "g", "GameFontHighlight") gl:SetPoint("LEFT", box.gold, "RIGHT", 3, 0)
  box.silver = EditBox(box, 30, true)
  box.silver:SetPoint("LEFT", gl, "RIGHT", 10, 0)
  box.silver:SetMaxLetters(2)
  local sl = Label(box, "s", "GameFontHighlight") sl:SetPoint("LEFT", box.silver, "RIGHT", 3, 0)
  box.copper = EditBox(box, 30, true)
  box.copper:SetPoint("LEFT", sl, "RIGHT", 10, 0)
  box.copper:SetMaxLetters(2)
  local cl = Label(box, "c each", "GameFontHighlight") cl:SetPoint("LEFT", box.copper, "RIGHT", 3, 0)
  box.offer = Button(box, "Offer", 70, 22)
  box.offer:SetPoint("LEFT", cl, "RIGHT", 10, 0)
  box.oAccept = Button(box, "Accept", 70, 22)
  box.oAccept:SetPoint("LEFT", box.offer, "RIGHT", 16, 0)
  box.oDecline = Button(box, "Decline", 70, 22)
  box.oDecline:SetPoint("LEFT", box.oAccept, "RIGHT", 4, 0)

  box.whisper = Button(box, "Whisper", 90, 22)
  box.whisper:SetPoint("BOTTOMLEFT", 100, 8)
  box.dismiss = Button(box, "Remove from list", 130, 22)
  box.dismiss:SetPoint("LEFT", box.whisper, "RIGHT", 6, 0)
  box.status = Label(box, "", "GameFontHighlightSmall")
  box.status:SetPoint("LEFT", box.dismiss, "RIGHT", 16, 0)

  local function Selected()
    return state.negSel and BM.Negotiations:Find(state.negSelLister or "", state.negSelN or 0, state.negSelOther or "")
  end
  box.send:SetScript("OnClick", function()
    local x = Selected()
    if not x or x.mine then return end
    local method = box.mail:GetChecked() and "M" or "T"
    BM.Deliveries:Request(x.rec.key, method, box.details:GetText())
    box.details:ClearFocus()
    local st = BM.Presence:Status(x.other)
    BM:Print("Asked " .. x.other .. " for " .. BM.Deliveries.METHOD[method] .. "." ..
      ((st == "online" or st == "afk") and "" or " They look offline; it's sent again when they're back online."))
    UI:Refresh()
  end)
  box.dAccept:SetScript("OnClick", function() local x = Selected() if x then BM.Negotiations:AnswerDelivery(x, "A") UI:Refresh() end end)
  box.dDecline:SetScript("OnClick", function() local x = Selected() if x then BM.Negotiations:AnswerDelivery(x, "D") UI:Refresh() end end)
  box.offer:SetScript("OnClick", function()
    local x = Selected()
    if not x then return end
    local price = MoneyFromBoxes(box.gold, box.silver, box.copper)
    if price < 1 then return BM:Print("Enter a price per item first.") end
    BM.Negotiations:MakeOffer(x, price)
    for _, e in ipairs({ box.gold, box.silver, box.copper }) do e:ClearFocus() end
    BM:Print("Offered " .. x.other .. " " .. U.Money(price) .. " each.")
    UI:Refresh()
  end)
  box.oAccept:SetScript("OnClick", function() local x = Selected() if x then BM.Negotiations:AnswerOffer(x, "A") UI:Refresh() end end)
  box.oDecline:SetScript("OnClick", function() local x = Selected() if x then BM.Negotiations:AnswerOffer(x, "D") UI:Refresh() end end)
  box.whisper:SetScript("OnClick", function()
    local x = Selected()
    if x then OpenWhisper(x.other, string.format("Hi! About the %s x%d on the Black Market: ", (x.l.itemID ~= 0 and ItemLink(x.l.itemID)) or BM.Store:ItemLabel(x.l), x.l.count)) end
  end)
  box.dismiss:SetScript("OnClick", function(self)
    local x = Selected()
    if not x or not ArmConfirm(self, box, x.id, "Remove from list") then return end
    BM.Negotiations:Dismiss(x)
    state.negSel = nil
    UI:Refresh()
  end)

  function p:Fill()
    local role = state.negRole
    local N = BM.Negotiations
    self.role:Set(role, N:WaitingCount("seller"), N:WaitingCount("buyer"))
    self.help:SetText(role == "seller"
      and "Your sales, and requests from other players you've answered."
      or "Your requests, and other players' sales you've contacted.")
    local list = NegEntries(role)
    self.offset = U.Clamp(self.offset, 0, math.max(0, #list - NEG_ROWS))
    self.empty:SetText(#list == 0 and (role == "seller"
      and "Nothing yet. Post something for sale, or Contact a request in Browse."
      or "Nothing yet. Contact a listing in Browse, or post a request.") or "")
    -- Keep the selection on a player line in this view, else the first one.
    local selected
    for _, e in ipairs(list) do
      if e.x and e.x.id == state.negSel then selected = e.x end
    end
    if not selected then
      for _, e in ipairs(list) do if e.x then selected = e.x break end end
    end
    state.negSel = selected and selected.id
    state.negSelLister, state.negSelN, state.negSelOther = selected and selected.lister, selected and selected.n, selected and selected.other
    for i, row in ipairs(self.rows) do
      local e = list[self.offset + i]
      row.e = e
      if not e then
        row:Hide()
      elseif e.x then
        local x = e.x
        row.bg:SetColorTexture(1, 0.82, 0, x == selected and 0.18 or 0)
        row.cells.name:SetText("      " .. BM.Presence:Colorize(x.other, x.other))
        row.cells.count:SetText("")
        row.cells.listed:SetText("")
        row.cells.deal:SetText(N:PriceText(x))
        row.cells.delivery:SetText(N:DeliveryText(x))
        row.cells.status:SetText(N:Progress(x))
        local last = N:LastMessage(x)
        row.cells.last:SetText(last and last > 0 and (U.Age(last) .. " ago") or "-")
        row:Show()
      else
        local g = e.g
        row.bg:SetColorTexture(1, 1, 1, 0.06)
        local who = g.mine and "" or ("  |cff999999" .. (g.l.side == "B" and "requested by " or "from ") .. "|r" .. BM.Presence:Colorize(g.l.seller))
        row.cells.name:SetText(BM.Store:ItemLabel(g.l) .. who)
        row.cells.count:SetText(g.l.count)
        row.cells.listed:SetText(U.Money(g.l.price))
        row.cells.deal:SetText(#g.items == 0 and "|cff999999Nobody has asked yet|r" or "")
        row.cells.delivery:SetText("|cff99ccff" .. (BM.Store:OptionText(g.l) or "") .. "|r")
        row.cells.status:SetText(N:ListingStatus(g.l))
        row.cells.last:SetText("")
        row:Show()
      end
    end

    box:SetShown(selected ~= nil)
    if not selected then return end
    local x = selected
    local l = x.l
    box.title:SetText(string.format("%s x%d at %s each  ·  %s %s", BM.Store:ItemLabel(l), l.count, U.Money(l.price),
      role == "seller" and "buyer" or "seller", BM.Presence:Colorize(x.other)))
    if box.shownId ~= x.id then
      box.shownId = x.id
      local o = x.rec.offer
      SetMoneyBoxes(box.gold, box.silver, box.copper, o and o.price or nil)
      if not x.mine then
        local mail = x.rec.method == "M" and BM.Store:AllowsMail(l)
        box.mail:SetChecked(mail)
        box.trade:SetChecked(not mail)
        box.details:SetText(x.rec.details or "")
      end
    end
    -- Delivery: the player who contacted chooses and asks; the lister answers.
    local method, details, answer = N:Delivery(x)
    local asker = not x.mine
    for _, w in ipairs({ box.trade, box.tradeText, box.mail, box.mailText, box.details, box.detailsHint, box.send }) do w:SetShown(asker) end
    box.deliveryText:SetShown(not asker)
    if asker then
      local mailOK = BM.Store:AllowsMail(l)
      box.mail:SetEnabled(mailOK)
      box.mailText:SetText(mailOK and "Mail delivery" or "|cff999999Mail (they trade directly only)|r")
      if not mailOK and box.mail:GetChecked() then box.mail:SetChecked(false) box.trade:SetChecked(true) end
      box.send:SetText(method and "Ask again" or "Ask")
    elseif method then
      box.deliveryText:SetText(N:DeliveryText(x) .. ((details or "") ~= "" and ("|cffffffff: " .. details .. "|r") or ""))
    else
      box.deliveryText:SetText("|cff999999They haven't asked for a delivery method yet.|r")
    end
    local pendingDelivery = x.mine and method and not answer
    box.dAccept:SetShown(pendingDelivery and true or false)
    box.dDecline:SetShown(pendingDelivery and true or false)
    -- Price
    local o = x.rec.offer
    box.priceText:SetText(o and N:PriceText(x) or "|cff999999No offer yet. Offer a different price per item:|r")
    local theirs = o and o.by == "them" and o.status == "open"
    box.oAccept:SetShown(theirs and true or false)
    box.oDecline:SetShown(theirs and true or false)
    box.offer:SetText(theirs and "Counter" or "Offer")
    box.status:SetText(N:Progress(x) .. "  ·  " .. N:ListingStatus(l))
  end
  return p
end

-- Open Negotiations at one of our listings (from My Listings' "N asked").
function UI:ShowNegotiation(l)
  state.negRole = BM.Negotiations:Role(l, true)
  local first = BM.Inquiries:List(l)[1]
  for _, e in ipairs(BM.Inquiries:List(l)) do if not e.hidden then first = e break end end
  if first then
    state.negSel = l.seller .. "#" .. l.n .. "|" .. first.name
  end
  self:ShowTab("negotiations")
end

-- Shared with CraftUI.lua (loaded after this file).
UI.W = { Label = Label, Button = Button, EditBox = EditBox, ArmConfirm = ArmConfirm, ItemLink = ItemLink,
  MoneyFromBoxes = MoneyFromBoxes, SetMoneyBoxes = SetMoneyBoxes, OpenWhisper = OpenWhisper,
  Pager = Pager, SetListingTooltip = SetListingTooltip, state = state, panels = panels,
  WIDTH = WIDTH, ROW_H = ROW_H }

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
    p.rarity:SetText(RarityText(state.quality))
    SetSelected(p.sell, state.side ~= "B")
    SetSelected(p.buy, state.side == "B")
    p.saleView:SetShown(state.side ~= "B")
    for _, w in ipairs({ p.skillLabel, p.minSkill, p.skillDash, p.maxSkill }) do w:SetShown(state.side == "B") end
    p.craftView:SetShown(state.side == "B")
    if state.side == "B" then
      p.craftView:Fill()
      return UI:RefreshStatus()
    end
    local all = BM.Store:Query({ text = state.text, side = state.side, sort = state.sort,
      minLevel = state.minLevel, maxLevel = state.maxLevel, quality = state.quality })
    p.categories:Fill(CategoryEntries(all))
    p.rarity:SetText(RarityText(state.quality))
    local list = all
    if state.cat then
      list = {}
      for _, l in ipairs(all) do
        if BM.Categories:Matches(state.cat, l.itemID) then list[#list + 1] = l end
      end
    end
    local page, pages, offset = Paginate(list, state.page)
    state.page = page
    for i = 1, ROWS do FillRow(p.rows[i], list[offset + i]) end
    for i = 1, ROWS do
      local l = list[offset + i]
      if l then p.rows[i].action:SetEnabled(l.seller ~= BM:Me()) end
    end
    p.pager:Set(page, pages)
    p.count:SetText(#list .. " listing" .. (#list == 1 and "" or "s"))
  elseif state.tab == "post" then
    panels.post.compare:Fill(post.itemID) -- new listings may have arrived
  elseif state.tab == "negotiations" then
    panels.negotiations:Fill()
  elseif state.tab == "mine" then
    local p = panels.mine
    -- Selling: your sales. Requests: your requests.
    local side = state.mineRole == "seller" and "S" or "B"
    local list = {}
    for _, l in ipairs(BM.Store:ListingsFor(BM:Me())) do
      if l.side == side then list[#list + 1] = l end
    end
    local N = BM.Negotiations
    p.role:Set(state.mineRole, N:WaitingCount("seller"), N:WaitingCount("buyer"))
    p.empty:SetText(#list == 0 and (side == "S" and "You have nothing for sale. Use Post to list something."
      or "You have no requests. Open Browse > Requests, pick a recipe and click Post request.") or "")
    local page, pages, offset = Paginate(list, state.minePage)
    state.minePage = page
    for i = 1, ROWS do
      local l, row = list[offset + i], p.rows[i]
      if l then FillMineListing(row, l) else FillRow(row, nil) end
    end
    p.pager:Set(page, pages)
  end
  self:RefreshStatus()
end

function UI:RefreshStatus()
  local sync = BM.Comm.channelState == "ok" and "|cff40ff40live|r"
    or (BM.Comm.channelState == "blocked" and "|cffffd000guild and whispers only|r" or "|cff999999connecting|r")
  local peers = BM.Comm:RecentPeerCount()
  frame.status:SetText(string.format("Sync %s  ·  %d player%s", sync, peers, peers == 1 and "" or "s"))
  local scanState, scanProgress = BM.AHScan:GetState()
  if scanState == "waiting" then
    frame.scan:SetText("Waiting...")
  elseif scanState == "reading" then
    frame.scan:SetText(string.format("Reading %d%%", scanProgress * 100))
  else
    frame.scan:SetText("Scan AH")
  end
  frame.scan:SetEnabled(scanState == "idle")
end

function UI:ShowTab(name)
  if name ~= "post" and post.editing then self:EndEdit() end
  state.tab = name
  for k, p in pairs(panels) do p:SetShown(k == name) end
  for k, t in pairs(tabs) do SetSelected(t, k == name) end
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
  -- Same layer as Blizzard's panels (bags, auction house, mail): clicking a
  -- window raises it above the others, so this one comes forward when clicked
  -- and falls behind when another window is clicked.
  frame:SetFrameStrata("MEDIUM")
  frame:SetToplevel(true)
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
  panels.negotiations = BuildNegotiations(content)
  panels.about = BuildAbout(content)

  local order = { { "browse", "Browse", 88 }, { "post", "Post", 88 }, { "mine", "My Listings", 88 },
    { "negotiations", "Negotiations", 88 }, { "about", "About", 62 } }
  local prev
  for _, t in ipairs(order) do
    local b = Button(frame, t[2], t[3], 24)
    if prev then b:SetPoint("LEFT", prev, "RIGHT", 4, 0) else b:SetPoint("BOTTOMLEFT", 12, 6) end
    b:SetScript("OnClick", function() UI:ShowTab(t[1]) end)
    tabs[t[1]] = b
    prev = b
  end

  -- Same as /bm sync. Rests 10 seconds after a click so it can't flood the channel.
  local sync = Button(frame, "Sync", 70, 24)
  sync:SetPoint("LEFT", prev, "RIGHT", 16, 0)
  sync:SetScript("OnClick", function(self)
    BM:RequestSync()
    self:Disable()
    C_Timer.After(10, function() self:Enable() end)
  end)
  sync:SetScript("OnEnter", function(self)
    BM.Util.TipOwner(self)
    GameTooltip:SetText("Ask other players for updates now (same as /bm sync).", 1, 1, 1, 1, true)
    GameTooltip:Show()
  end)
  sync:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.sync = sync

  -- Same as /bm scan: full auction house scan for lowest prices.
  local scan = Button(frame, "Scan AH", 80, 24)
  scan:SetPoint("LEFT", sync, "RIGHT", 4, 0)
  scan:SetScript("OnClick", function() BM.AHScan:Start() end)
  scan:SetScript("OnEnter", function(self)
    BM.Util.TipOwner(self)
    GameTooltip:SetText("Scan the auction house for the lowest price of every item (same as /bm scan). "
      .. "The Post tab fills its price from this.", 1, 1, 1, 1, true)
    local t = BM.AHScan:LastScanned()
    GameTooltip:AddLine(t and ("Last scanned " .. U.Age(t) .. " ago (" .. date("%H:%M %d %b", t) .. ").") or "Never scanned.", 0.8, 0.8, 0.8, true)
    local why = BM.AHScan:CannotStartReason()
    if why then GameTooltip:AddLine(why, 1, 0.3, 0.3, true) end
    GameTooltip:Show()
  end)
  scan:SetScript("OnLeave", function() GameTooltip:Hide() end)
  frame.scan = scan

  frame.status = Label(frame, "", "GameFontDisableSmall")
  frame.status:SetPoint("BOTTOMRIGHT", -14, 8)
  frame.status:SetWidth(320) -- wraps to two lines rather than run into the buttons
  frame.status:SetJustifyH("RIGHT")

  frame:SetScript("OnShow", function() UI:Refresh() end)
  HookBagClicks()
  self:ShowTab("browse")
end

function UI:Open(tab)
  if not frame then self:Build() end
  frame:Show()
  if tab then self:ShowTab(tab) end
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
BM:On("AH_SCAN_STATE", function() UI:QueueRefresh() end)
BM:On("INQUIRY", function() UI:QueueRefresh() end)
BM:On("PRESENCE_CHANGED", function() UI:QueueRefresh() end)
BM:On("DELIVERIES_CHANGED", function() UI:QueueRefresh() end)
-- A finished scan updates the Post tab, and fills the price if it's still untouched.
BM:On("AH_SCAN_DONE", function()
  if panels.post then SetPostItem(post.itemID) end
  UI:QueueRefresh()
end)
BM:RegisterEvent("GET_ITEM_INFO_RECEIVED", function() UI:QueueRefresh() end)

-- Addon compartment (minimap addon menu), if this client has one.
function BlackMarket_OnAddonCompartmentClick()
  UI:Toggle()
end
