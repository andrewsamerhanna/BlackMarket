-- Black Market: the Requests side of Browse (v1.0 craft requests).
--
-- Left: every WoW Forever recipe as a tree, profession > slot or kind >
-- recipe (Leatherworking > Waist > Fine Leather Belt), with how many open
-- requests each holds. Right, top: the picked recipe with its materials,
-- what they cost on the auction house, the item's own AH price, and a form
-- to post a request (or, with a request selected, to bid on it). Right,
-- bottom: open requests for whatever is picked in the tree.
--
-- Bidding: a crafter's bid is a whisper to the requester (so it works even
-- without the addon) plus a Negotiations price offer, so the requester sees
-- every bid with Accept / Decline / Counter in Negotiations > As Buyer.
local _, BM = ...
local U = BM.Util
local UI = BM.UI

local TREE_W, TREE_H, TREE_LINES = 210, 15, 22
local DETAIL_H = 190
local LIST_ROWS = 5
local REAGENT_LINES = 8

local cv = {           -- view state
  node = nil,          -- selected tree node
  offset = 0,          -- tree scroll
  page = 1,            -- request list page
  onlyRequested = false,
  selected = nil,      -- request selected for bidding
  editing = nil,       -- our own request being edited
  feeTyped = false,
}

----------------------------------------------------------------------
-- Tree nodes: { kind = "prof" | "group" | "recipe", parent, prof/group/recipe }
-- Made once per profession/group/recipe so selection survives refreshes.
----------------------------------------------------------------------
local function ProfNode(t)
  t.node = t.node or { kind = "prof", t = t, name = t.prof.name }
  return t.node
end
local function GroupNode(g, parent)
  g.node = g.node or { kind = "group", g = g, name = g.name, parent = parent }
  return g.node
end
local function RecipeNode(r, parent)
  r.node = r.node or { kind = "recipe", r = r, name = r.name, parent = parent }
  return r.node
end

local function Contains(node, other)
  while other do
    if other == node then return true end
    other = other.parent
  end
  return false
end

-- Recipe node for r, with its parents.
local function NodeFor(r)
  for _, t in ipairs(BM.Recipes:Tree()) do
    if t.prof == r.prof then
      local pn = ProfNode(t)
      for _, g in ipairs(t.groups) do
        local gn = GroupNode(g, pn)
        for _, x in ipairs(g.recipes) do
          if x == r then return RecipeNode(r, gn) end
        end
      end
    end
  end
end

-- Does request l fall under node?
local function NodeHolds(node, r)
  if not node then return true end
  if not r then return false end
  if node.kind == "recipe" then return node.r == r end
  if node.kind == "group" then return node.g.prof == r.prof and BM.Recipes:Group(r) == node.g.name end
  return node.t.prof == r.prof
end

-- Tree lines for the current search and selection, with request counts.
local function TreeEntries(counts)
  local W = UI.W
  local text = W.state.text ~= "" and W.state.text:lower() or nil
  local out = { { all = true, depth = 0, count = counts.total } }
  local function keep(r)
    if not BM.Recipes:Tradeable(r) then return false end -- binds on pickup: can't be handed over
    -- A search matches the recipe name, or any open request for it (the
    -- requester's name or note), so searching a player shows their recipes.
    if text and not r.lname:find(text, 1, true) and not counts.spell[r.spell] then return false end
    if not UI:CraftFilterMatches(r) then return false end
    if cv.onlyRequested and not counts.spell[r.spell] then return false end
    return true
  end
  for _, t in ipairs(BM.Recipes:Tree()) do
    local pn = ProfNode(t)
    local shown, pcount = {}, 0
    for _, g in ipairs(t.groups) do
      local rs, gcount = {}, 0
      for _, r in ipairs(g.recipes) do
        if keep(r) then
          rs[#rs + 1] = r
          gcount = gcount + (counts.spell[r.spell] or 0)
        end
      end
      if #rs > 0 then shown[#shown + 1] = { g = g, recipes = rs, count = gcount } end
      pcount = pcount + gcount
    end
    if #shown > 0 then
      out[#out + 1] = { node = pn, depth = 0, count = pcount }
      -- A search or "with requests" opens everything that matches.
      local openAll = text or cv.onlyRequested
      if openAll or (cv.node and Contains(pn, cv.node)) then
        for _, s in ipairs(shown) do
          local gn = GroupNode(s.g, pn)
          out[#out + 1] = { node = gn, depth = 1, count = s.count }
          if openAll or (cv.node and Contains(gn, cv.node)) then
            for _, r in ipairs(s.recipes) do
              out[#out + 1] = { node = RecipeNode(r, gn), depth = 2, count = counts.spell[r.spell] or 0 }
            end
          end
        end
      end
    end
  end
  return out
end

----------------------------------------------------------------------
-- Building
----------------------------------------------------------------------
local function BuildTree(view)
  local W = UI.W
  local pane = CreateFrame("Frame", nil, view)
  pane:SetPoint("TOPLEFT", 14, -36)
  pane:SetSize(TREE_W, TREE_LINES * TREE_H + 4)
  local bg = pane:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.25)
  pane.lines = {}
  for i = 1, TREE_LINES do
    local b = CreateFrame("Button", nil, pane)
    b:SetSize(TREE_W - 4, TREE_H)
    b:SetPoint("TOPLEFT", 2, -2 - (i - 1) * TREE_H)
    b:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    b.sel = b:CreateTexture(nil, "BACKGROUND")
    b.sel:SetAllPoints()
    b.sel:SetColorTexture(1, 0.82, 0, 0.18)
    b.text = W.Label(b, "", "GameFontHighlightSmall")
    b.text:SetJustifyH("LEFT")
    b.text:SetWordWrap(false)
    b:SetScript("OnClick", function(self)
      local e = self.entry
      if not e then return end
      if e.all then
        cv.node = nil
      elseif e.node == cv.node and e.node.kind ~= "recipe" then
        cv.node = e.node.parent -- clicking an open profession or slot closes it
      else
        cv.node = e.node
      end
      cv.page, cv.selected, cv.editing, cv.feeTyped = 1, nil, nil, false
      UI:Refresh()
    end)
    b:SetScript("OnEnter", function(self)
      local e = self.entry
      if not (e and e.node and e.node.kind == "recipe") then return end
      local r = e.node.r
      BM.Util.TipOwner(self)
      if r.item > 0 then GameTooltip:SetItemByID(r.item)
      elseif GameTooltip.SetSpellByID then GameTooltip:SetSpellByID(r.spell)
      else GameTooltip:SetText(r.name) end
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    pane.lines[i] = b
  end
  pane:EnableMouseWheel(true)
  pane:SetScript("OnMouseWheel", function(_, delta)
    cv.offset = math.max(0, cv.offset - delta * 3)
    UI:Refresh()
  end)

  -- Show only recipes someone has requested.
  local only = CreateFrame("CheckButton", nil, view, "UICheckButtonTemplate")
  only:SetSize(22, 22)
  only:SetPoint("TOPLEFT", pane, "BOTTOMLEFT", 0, -2)
  local ol = W.Label(view, "Only recipes with requests", "GameFontHighlightSmall")
  ol:SetPoint("LEFT", only, "RIGHT", 2, 0)
  only:SetScript("OnClick", function(self)
    cv.onlyRequested = self:GetChecked() and true or false
    cv.offset = 0
    UI:Refresh()
  end)

  function pane:Fill(entries)
    cv.offset = U.Clamp(cv.offset, 0, math.max(0, #entries - TREE_LINES))
    for i, b in ipairs(self.lines) do
      local e = entries[cv.offset + i]
      b.entry = e
      if e then
        local name = e.all and "All professions" or e.node.name
        if e.node and e.node.kind ~= "recipe" then
          name = ((cv.node and Contains(e.node, cv.node)) and "- " or "+ ") .. name
        elseif e.node then
          name = BM.Recipes:Label(e.node.r)
        end
        b.text:ClearAllPoints()
        b.text:SetPoint("LEFT", 4 + e.depth * 10, 0)
        b.text:SetPoint("RIGHT", -2, 0)
        b.text:SetText(name .. (e.count > 0 and (" |cffffd000(" .. e.count .. ")|r") or ""))
        b.text:SetFontObject(e.depth == 0 and GameFontNormalSmall or GameFontHighlightSmall)
        b.sel:SetShown((e.all and not cv.node) or (e.node ~= nil and e.node == cv.node))
        b:Show()
      else
        b:Hide()
      end
    end
  end
  return pane
end

-- Post (or bid) form on the right of the detail box.
local function BuildForm(d)
  local W = UI.W
  local f = CreateFrame("Frame", nil, d)
  f:SetPoint("TOPRIGHT", -8, -6)
  f:SetSize(282, DETAIL_H - 12)
  f.title = W.Label(f, "", "GameFontNormal")
  f.title:SetPoint("TOPLEFT", 0, 0)
  f.title:SetWidth(282)
  f.title:SetJustifyH("LEFT")
  f.title:SetWordWrap(false)

  local ql = W.Label(f, "Quantity", "GameFontHighlightSmall")
  ql:SetPoint("TOPLEFT", 0, -26)
  f.qty = W.EditBox(f, 50, true)
  f.qty:SetMaxLetters(5)
  f.qty:SetPoint("TOPLEFT", 70, -22)
  f.info = W.Label(f, "", "GameFontHighlightSmall") -- bid mode: their quantity and mats
  f.info:SetPoint("TOPLEFT", 0, -26)
  f.info:SetWidth(282)
  f.info:SetJustifyH("LEFT")

  f.feeLabel = W.Label(f, "Fee each", "GameFontHighlightSmall")
  f.feeLabel:SetPoint("TOPLEFT", 0, -52)
  f.gold = W.EditBox(f, 50, true)
  f.gold:SetPoint("TOPLEFT", 70, -48)
  local gl = W.Label(f, "g", "GameFontHighlightSmall") gl:SetPoint("LEFT", f.gold, "RIGHT", 3, 0)
  f.silver = W.EditBox(f, 26, true)
  f.silver:SetMaxLetters(2)
  f.silver:SetPoint("LEFT", gl, "RIGHT", 10, 0)
  local sl = W.Label(f, "s", "GameFontHighlightSmall") sl:SetPoint("LEFT", f.silver, "RIGHT", 3, 0)
  f.copper = W.EditBox(f, 26, true)
  f.copper:SetMaxLetters(2)
  f.copper:SetPoint("LEFT", sl, "RIGHT", 10, 0)
  local cl = W.Label(f, "c", "GameFontHighlightSmall") cl:SetPoint("LEFT", f.copper, "RIGHT", 3, 0)
  for _, e in ipairs({ f.gold, f.silver, f.copper }) do
    e:HookScript("OnTextChanged", function(_, userInput) if userInput then cv.feeTyped = true end end)
  end

  f.matsA = CreateFrame("CheckButton", nil, f, "UIRadioButtonTemplate")
  f.matsA:SetPoint("TOPLEFT", 0, -74)
  local ma = W.Label(f, "I'll provide the mats", "GameFontHighlightSmall") ma:SetPoint("LEFT", f.matsA, "RIGHT", 2, 0)
  f.matsB = CreateFrame("CheckButton", nil, f, "UIRadioButtonTemplate")
  f.matsB:SetPoint("TOPLEFT", 140, -74)
  local mb = W.Label(f, "Crafter brings mats", "GameFontHighlightSmall") mb:SetPoint("LEFT", f.matsB, "RIGHT", 2, 0)
  f.matsLabels = { ma, mb }
  local function SetMats(provide)
    f.matsA:SetChecked(provide)
    f.matsB:SetChecked(not provide)
    if not cv.feeTyped and not cv.editing then UI:Refresh() end -- suggested fee depends on it
  end
  f.matsA:SetScript("OnClick", function() SetMats(true) end)
  f.matsB:SetScript("OnClick", function() SetMats(false) end)
  f.matsA:SetChecked(true)

  local nl = W.Label(f, "Note", "GameFontHighlightSmall")
  nl:SetPoint("TOPLEFT", 0, -100)
  f.noteLabel = nl
  f.note = W.EditBox(f, 210, false)
  f.note:SetMaxLetters(120)
  f.note:SetPoint("TOPLEFT", 70, -96)

  f.go = W.Button(f, "Post request", 120, 24)
  f.go:SetPoint("TOPLEFT", 0, -124)
  f.back = W.Button(f, "Back", 70, 24)
  f.back:SetPoint("LEFT", f.go, "RIGHT", 6, 0)
  f.back:SetScript("OnClick", function()
    local editing = cv.editing
    cv.selected, cv.editing, cv.feeTyped = nil, nil, false
    if editing then UI:ShowTab("mine") else UI:Refresh() end
  end)
  f.hint = W.Label(f, "", "GameFontDisableSmall")
  f.hint:SetPoint("TOPLEFT", 0, -154)
  f.hint:SetWidth(282)
  f.hint:SetJustifyH("LEFT")

  function f:Fee() return W.MoneyFromBoxes(self.gold, self.silver, self.copper) end
  function f:SetFee(copper) W.SetMoneyBoxes(self.gold, self.silver, self.copper, copper) end
  function f:ProvidesMats() return self.matsA:GetChecked() and true or false end
  function f:SetMatsShown(on)
    self.matsA:SetShown(on) self.matsB:SetShown(on)
    self.matsLabels[1]:SetShown(on) self.matsLabels[2]:SetShown(on)
  end
  return f
end

local function BuildDetail(view, x)
  local W = UI.W
  local d = CreateFrame("Frame", nil, view)
  d:SetPoint("TOPLEFT", x, -36)
  d:SetPoint("TOPRIGHT", -14, -36)
  d:SetHeight(DETAIL_H)
  local bg = d:CreateTexture(nil, "BACKGROUND")
  bg:SetAllPoints()
  bg:SetColorTexture(0, 0, 0, 0.25)

  d.icon = CreateFrame("Button", nil, d)
  d.icon:SetSize(36, 36)
  d.icon:SetPoint("TOPLEFT", 8, -8)
  d.icon.tex = d.icon:CreateTexture(nil, "ARTWORK")
  d.icon.tex:SetAllPoints()
  d.icon:SetScript("OnEnter", function(self)
    local r = d.recipe
    if not r then return end
    BM.Util.TipOwner(self)
    if r.item > 0 then GameTooltip:SetItemByID(r.item)
    elseif GameTooltip.SetSpellByID then GameTooltip:SetSpellByID(r.spell) end
    GameTooltip:Show()
  end)
  d.icon:SetScript("OnLeave", function() GameTooltip:Hide() end)
  -- Shift-click links the item or enchant in chat.
  d.icon:SetScript("OnClick", function()
    if d.recipe and IsModifiedClick and IsModifiedClick("CHATLINK") and ChatEdit_InsertLink then
      ChatEdit_InsertLink(BM.Recipes:Link(d.recipe))
    end
  end)

  d.name = W.Label(d, "", "GameFontNormalLarge")
  d.name:SetPoint("TOPLEFT", d.icon, "TOPRIGHT", 8, 0)
  d.name:SetWidth(340)
  d.name:SetJustifyH("LEFT")
  d.name:SetWordWrap(false)
  d.sub = W.Label(d, "", "GameFontHighlightSmall")
  d.sub:SetPoint("TOPLEFT", d.name, "BOTTOMLEFT", 0, -3)
  d.sub:SetWidth(340)
  d.sub:SetJustifyH("LEFT")
  d.prices = W.Label(d, "", "GameFontHighlightSmall")
  d.prices:SetPoint("TOPLEFT", 8, -50)
  d.prices:SetWidth(390)
  d.prices:SetJustifyH("LEFT")

  local hy = -70
  local h1 = W.Label(d, "Materials", "GameFontNormalSmall") h1:SetPoint("TOPLEFT", 8, hy)
  local h2 = W.Label(d, "AH each", "GameFontNormalSmall") h2:SetPoint("TOPLEFT", 230, hy)
  local h3 = W.Label(d, "Total", "GameFontNormalSmall") h3:SetPoint("TOPLEFT", 320, hy)
  d.heads = { h1, h2, h3 }
  d.reagents = {}
  for i = 1, REAGENT_LINES do
    local line = CreateFrame("Button", nil, d)
    line:SetSize(390, 14)
    line:SetPoint("TOPLEFT", 8, hy - 2 - i * 14)
    line.icon = line:CreateTexture(nil, "ARTWORK")
    line.icon:SetSize(13, 13)
    line.icon:SetPoint("LEFT")
    line.name = W.Label(line, "", "GameFontHighlightSmall")
    line.name:SetPoint("LEFT", 16, 0)
    line.name:SetWidth(200)
    line.name:SetJustifyH("LEFT")
    line.name:SetWordWrap(false)
    line.each = W.Label(line, "", "GameFontHighlightSmall")
    line.each:SetPoint("LEFT", 222, 0)
    line.total = W.Label(line, "", "GameFontHighlightSmall")
    line.total:SetPoint("LEFT", 312, 0)
    line:SetScript("OnEnter", function(self)
      if not self.id then return end
      BM.Util.TipOwner(self)
      GameTooltip:SetItemByID(self.id)
      GameTooltip:Show()
    end)
    line:SetScript("OnLeave", function() GameTooltip:Hide() end)
    d.reagents[i] = line
  end
  d.empty = W.Label(d, "", "GameFontHighlight")
  d.empty:SetPoint("TOPLEFT", 12, -14)
  d.empty:SetWidth(380)
  d.empty:SetJustifyH("LEFT")
  d.form = BuildForm(d)
  return d
end

-- Request rows: Item, Qty, Fee each, Mats, Requester, Age, and a Bid button.
local COLS = { { "item", "Item", 190 }, { "count", "Qty", 35 }, { "price", "Fee each", 95 },
  { "mats", "Mats", 85 }, { "seller", "Requester", 115 }, { "age", "Age", 55 } }

local function BuildList(view, x)
  local W = UI.W
  local list = CreateFrame("Frame", nil, view)
  list:SetPoint("TOPLEFT", x, -36 - DETAIL_H - 6)
  list:SetPoint("TOPRIGHT", -14, -36 - DETAIL_H - 6)
  list:SetHeight(18 + LIST_ROWS * W.ROW_H)
  local hx = 0
  for _, c in ipairs(COLS) do
    local h = W.Label(list, c[2], "GameFontNormalSmall")
    h:SetPoint("TOPLEFT", hx, -2)
    hx = hx + c[3]
  end
  -- Compact pager at the right end of the header.
  list.next = W.Button(list, ">", 22, 18)
  list.next:SetPoint("TOPRIGHT", 0, 0)
  list.pageText = W.Label(list, "", "GameFontHighlightSmall")
  list.pageText:SetPoint("RIGHT", list.next, "LEFT", -4, 0)
  list.prev = W.Button(list, "<", 22, 18)
  list.prev:SetPoint("RIGHT", list.pageText, "LEFT", -4, 0)
  list.prev:SetScript("OnClick", function() cv.page = cv.page - 1 UI:Refresh() end)
  list.next:SetScript("OnClick", function() cv.page = cv.page + 1 UI:Refresh() end)
  list.empty = W.Label(list, "", "GameFontDisableSmall")
  list.empty:SetPoint("TOPLEFT", 4, -26)

  list.rows = {}
  for i = 1, LIST_ROWS do
    local row = CreateFrame("Button", nil, list)
    row:SetHeight(W.ROW_H)
    row:SetPoint("TOPLEFT", 0, -18 - (i - 1) * W.ROW_H)
    row:SetPoint("RIGHT")
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    row.sel = row:CreateTexture(nil, "BACKGROUND")
    row.sel:SetAllPoints()
    row.sel:SetColorTexture(1, 0.82, 0, 0.15)
    row.icon = row:CreateTexture(nil, "ARTWORK")
    row.icon:SetSize(W.ROW_H - 4, W.ROW_H - 4)
    row.icon:SetPoint("LEFT", 2, 0)
    row.cells = {}
    local cx = 0
    for _, c in ipairs(COLS) do
      local fs = W.Label(row, "", "GameFontHighlightSmall")
      fs:SetJustifyH("LEFT")
      fs:SetWordWrap(false)
      if c[1] == "item" then
        fs:SetPoint("LEFT", row.icon, "RIGHT", 4, 0)
        fs:SetWidth(c[3] - W.ROW_H - 4)
      else
        fs:SetPoint("LEFT", cx, 0)
        fs:SetWidth(c[3] - 4)
      end
      row.cells[c[1]] = fs
      cx = cx + c[3]
    end
    row.bid = W.Button(row, "Bid", 64, W.ROW_H - 4, true)
    row.bid:SetPoint("RIGHT", -2, 0)
    local function Pick()
      local l = row.listing
      if not l then return end
      local r = BM.Store:Recipe(l)
      if r then cv.node = NodeFor(r) or cv.node end
      cv.selected = l.seller ~= BM:Me() and l or nil
      cv.editing, cv.feeTyped = nil, false
      UI:Refresh()
    end
    row:SetScript("OnClick", Pick)
    row.bid:SetScript("OnClick", Pick)
    row:SetScript("OnEnter", function(self)
      local l = self.listing
      if not l then return end
      BM.Util.TipOwner(self)
      W.SetListingTooltip(l)
      if l.note ~= "" then GameTooltip:AddLine("Note: " .. l.note, 1, 1, 1, true) end
      GameTooltip:AddLine("Requester: " .. l.seller .. "  ·  " .. BM.Presence:Describe(l.seller), BM.Presence:Color(l.seller))
      if not l.verified then
        GameTooltip:AddLine("* Relayed by another player while the requester was away.", 0.6, 0.6, 0.6, true)
      end
      GameTooltip:Show()
    end)
    row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    list.rows[i] = row
  end
  list:EnableMouseWheel(true)
  list:SetScript("OnMouseWheel", function(_, delta) cv.page = cv.page - delta UI:Refresh() end)
  return list
end

function UI:BuildCraftView(parent)
  local view = CreateFrame("Frame", nil, parent)
  view:SetAllPoints()
  view.tree = BuildTree(view)
  local x = 14 + TREE_W + 10
  view.detail = BuildDetail(view, x)
  view.list = BuildList(view, x)
  view.detail.form.go:SetScript("OnClick", function() UI:CraftFormSubmit() end)
  view:Hide()
  function view:Fill() UI:FillCraftView() end
  return view
end

----------------------------------------------------------------------
-- Filling
----------------------------------------------------------------------
local function MatsText(l)
  local o = BM.Store:Option(l)
  if o == "P" then return "Provided" end
  if o == "N" then return "|cffffd000Bring mats|r" end
  return "-"
end

-- What a fee box should start at: blank when mats are provided (the crafter
-- names their fee), else the item's AH price, or what the mats cost.
local function SuggestedFee(r, provides)
  if provides or r.lock then return nil end
  local ah = r.item > 0 and BM.AHScan:LowestPrice(r.item)
  if ah then return ah end
  local total, priced, missing = BM.Recipes:MatsCost(r)
  if priced > 0 and missing == 0 and #r.reagents > 0 then return total end
  return nil
end

local function FillDetail(d, r)
  local W = UI.W
  local f = d.form
  d.recipe = r
  local on = r ~= nil
  for _, h in ipairs(d.heads) do h:SetShown(on) end
  d.icon:SetShown(on)
  d.name:SetShown(on) d.sub:SetShown(on) d.prices:SetShown(on)
  f:SetShown(on)
  if not r then
    for _, line in ipairs(d.reagents) do line:Hide() end
    d.empty:SetText("Pick a profession on the left, then a slot and a recipe, to see what it takes, "
      .. "what the materials and the item cost on the auction house, and to post a request.\n\n"
      .. "|cffaaaaaaCrafters: tick \"Only recipes with requests\" to see what people want made, "
      .. "and click Bid on a request.|r")
    d.empty:Show()
    return
  end
  d.empty:Hide()
  d.icon.tex:SetTexture(BM.Recipes:Icon(r))
  d.name:SetText(BM.Recipes:Label(r))
  local src = BM.Recipes:SourceText(r)
  d.sub:SetText(r.lock and ("Needs Lockpicking " .. r.skill .. "  ·  you trade the box to the rogue, who opens it and trades it back")
    or (r.prof.name .. " " .. r.skill .. (src and ("  ·  recipe from " .. src) or "")))
  for _, h in ipairs(d.heads) do h:SetShown(#r.reagents > 0) end

  -- Prices from the last AH scan.
  local total, priced, missing, lines = BM.Recipes:MatsCost(r)
  local parts = {}
  if not BM.AHScan:LastScanned() then
    parts[1] = "|cffaaaaaaNo auction house scan yet: open the AH and click Scan AH for prices.|r"
  else
    if r.item > 0 then
      local ah = BM.AHScan:LowestPrice(r.item)
      parts[#parts + 1] = (r.lock and "Lockbox on AH: " or "Item on AH: ") .. (ah and U.Money(ah) or "|cffaaaaaanone|r")
    end
    if #r.reagents > 0 then
      local mats = priced > 0 and U.Money(total) or "|cffaaaaaa?|r"
      if missing > 0 and priced > 0 then mats = mats .. " |cffaaaaaa+ " .. missing .. " not on AH|r" end
      parts[#parts + 1] = "Mats on AH: " .. mats
    end
    parts[#parts + 1] = "|cff999999scanned " .. U.Age(BM.AHScan:LastScanned()) .. " ago|r"
  end
  d.prices:SetText(table.concat(parts, "    "))

  for i, line in ipairs(d.reagents) do
    local x = lines[i]
    line.id = x and x.id
    if x then
      local name, quality = BM.Store:ItemName(x.id)
      local color = name and ITEM_QUALITY_COLORS and quality and ITEM_QUALITY_COLORS[quality]
      name = name and color and color.hex and (color.hex .. name .. "|r") or name or ("item " .. x.id)
      line.icon:SetTexture(BM.Store:ItemIcon(x.id))
      line.name:SetText(x.count .. " x " .. name)
      line.each:SetText(x.each and U.Money(x.each) or "|cffaaaaaa-|r")
      line.total:SetText(x.total and U.Money(x.total) or "|cffaaaaaa-|r")
      line:Show()
    else
      line:Hide()
    end
  end

  -- The form: bid on the selected request, edit ours, or post a new one.
  local l = cv.selected
  if l and (l.deleted or BM.Store:RecipeSpell(l) ~= r.spell) then l, cv.selected = nil, nil end
  local bindWhy = r.item > 0 and BM.Store:UntradeableReason(r.item)
  if l then
    f.title:SetText("Bid on " .. BM.Presence:Colorize(l.seller) .. "'s request")
    f.qty:Hide()
    f.info:Show()
    f.info:SetText(string.format("Wants %d.  %s.  %s", l.count,
      r.lock and "They hand you the box" or
      BM.Store:Option(l) == "N" and "|cffffd000You bring the mats|r" or "They provide the mats",
      l.price > 0 and ("Offers " .. U.Money(l.price) .. " each.") or "Open to bids."))
    f.feeLabel:SetText("Your fee")
    f:SetMatsShown(false)
    f.noteLabel:Hide() f.note:Hide()
    f.go:SetText("Send bid")
    f.go:Enable()
    f.back:Show()
    if not cv.feeTyped then f:SetFee(l.price > 0 and l.price or nil) end
    f.hint:SetText("Whispers " .. l.seller .. " your fee and shows it as an offer in their Negotiations, "
      .. "where they can accept, decline or counter.")
  else
    f.title:SetText(cv.editing and "Edit your request" or "Post a request")
    f.qty:Show()
    f.info:Hide()
    f.feeLabel:SetText("Fee each")
    f:SetMatsShown(not r.lock) -- you hand over the box; there are no mats
    f.noteLabel:Show() f.note:Show()
    f.go:SetText(cv.editing and "Save" or "Post request")
    f.back:SetShown(cv.editing ~= nil)
    if (f.qty:GetText() or "") == "" then f.qty:SetText("1") end
    if not cv.feeTyped and not cv.editing then f:SetFee(SuggestedFee(r, f:ProvidesMats())) end
    if bindWhy then
      f.go:Disable()
      f.hint:SetText("|cffff4040This item is " .. bindWhy .. ": it binds to whoever crafts it, so nobody can make it for you.|r")
    else
      f.go:Enable()
      f.hint:SetText(r.lock and "Fee each is what you pay the rogue per box. You hand over the box by trade. Leave it empty to take bids."
        or r.item == 0 and ((f:ProvidesMats() and "Fee each is what you pay the enchanter per enchant."
          or "Fee each is the whole price per enchant, mats included.")
          .. " In a trade window, put your item in the Will not be traded slot and they enchant it. Leave the fee empty to take bids.")
        or f:ProvidesMats() and "Fee each is what you pay the crafter per item. Leave it empty to take bids."
        or "Fee each is the whole price per item, mats included. Leave it empty to take bids.")
    end
  end
end

-- Rarity, level to wear and skill to craft from the Browse bar. Items the
-- client hasn't loaded yet are left out until they load (as in For Sale).
-- Enchants have no rarity or wear level (they go on the requester's own
-- item), so those two filters don't apply to them; Skill still does.
function UI:CraftFilterMatches(r)
  local st = UI.W.state
  if not r then return not (st.minSkill or st.maxSkill) end
  if st.minSkill and r.skill < st.minSkill then return false end
  if st.maxSkill and r.skill > st.maxSkill then return false end
  local q = st.quality
  local itemFilter = st.minLevel or st.maxLevel or (q ~= nil and next(q) ~= nil)
  if not itemFilter then return true end
  if r.item == 0 then return true end
  local level, quality = BM.Store:ItemLevelQuality(r.item)
  if not level then return false end
  if st.minLevel and level < st.minLevel then return false end
  if st.maxLevel and level > st.maxLevel then return false end
  return BM.Store.QualityMatches(q, quality)
end

function UI:FillCraftView()
  local W = UI.W
  local view = W.panels.browse.craftView
  local st = W.state
  -- Every open craft request matching the search, level and rarity filters.
  local all = {}
  for _, l in ipairs(BM.Recipes:Requests(nil, { text = st.text, sort = st.sort })) do
    if UI:CraftFilterMatches(BM.Store:Recipe(l)) then all[#all + 1] = l end
  end
  -- Requests whose recipe matches the search count too (Store searches item and note).
  local counts = { total = #all, spell = {} }
  local recipeOf = {}
  for _, l in ipairs(all) do
    local r = BM.Store:Recipe(l)
    recipeOf[l] = r
    if r then counts.spell[r.spell] = (counts.spell[r.spell] or 0) + 1 end
  end
  view.tree:Fill(TreeEntries(counts))

  local r = cv.node and cv.node.kind == "recipe" and cv.node.r or nil
  FillDetail(view.detail, r)

  local list = {}
  for _, l in ipairs(all) do
    if NodeHolds(cv.node, recipeOf[l]) then list[#list + 1] = l end
  end
  local pages = math.max(1, math.ceil(#list / LIST_ROWS))
  cv.page = U.Clamp(cv.page, 1, pages)
  local offset = (cv.page - 1) * LIST_ROWS
  local me = BM:Me()
  for i, row in ipairs(view.list.rows) do
    local l = list[offset + i]
    row.listing = l
    if l then
      row.icon:SetTexture(BM.Store:ListingIcon(l))
      row.cells.item:SetText(BM.Store:ItemLabel(l))
      row.cells.count:SetText(l.count)
      row.cells.price:SetText(l.price > 0 and U.Money(l.price) or "|cffffd000Open to bids|r")
      row.cells.mats:SetText(MatsText(l))
      row.cells.seller:SetText(l.seller == me and BM.Presence:Colorize(me, "You")
        or (BM.Presence:Colorize(l.seller) .. (l.verified and "" or "|cff999999*|r")))
      local pending = BM.Store:IsPending(l)
      row.cells.age:SetText(pending and "|cffffd000Pending|r" or U.Age(l.updated))
      row:SetAlpha(pending and 0.6 or 1)
      row.bid:SetShown(l.seller ~= me)
      row.sel:SetShown(cv.selected == l)
      row:Show()
    else
      row:Hide()
    end
  end
  view.list.pageText:SetText(cv.page .. "/" .. pages)
  view.list.prev:SetEnabled(cv.page > 1)
  view.list.next:SetEnabled(cv.page < pages)
  local where = cv.node and cv.node.name or "any recipe"
  view.list.empty:SetText(#list == 0 and ("No open requests for " .. where .. ".") or "")
  W.panels.browse.count:SetText(#list .. " request" .. (#list == 1 and "" or "s"))
end

----------------------------------------------------------------------
-- Actions
----------------------------------------------------------------------
function UI:CraftFormSubmit()
  local W = UI.W
  local view = W.panels.browse.craftView
  local f = view.detail.form
  local r = view.detail.recipe
  if not r then return end
  if BM.isTrial then return BM:Print("Trial accounts can't post or bid.") end
  local fee = f:Fee()
  local l = cv.selected
  if l then
    if fee < 1 then return BM:Print("Set your fee first.") end
    self:BidOnRequest(l, fee)
    cv.selected, cv.feeTyped = nil, false
    UI:Refresh()
    return
  end
  local qty = tonumber(f.qty:GetText()) or 0
  if qty < 1 then return BM:Print("Quantity must be at least 1.") end
  local opt = (r.lock or f:ProvidesMats()) and "P" or "N"
  if cv.editing then
    BM.Store:Update(cv.editing.n, qty, fee, f.note:GetText(), "B", opt)
    BM:Print("Updated your request for " .. BM.Recipes:Label(r) .. " x" .. qty .. ".")
    cv.editing, cv.feeTyped = nil, false
    f.note:SetText("")
    UI:ShowTab("mine")
    return
  end
  BM.Store:Post(r.item, qty, fee, "B", f.note:GetText(), "craft", opt, r.spell)
  BM:Print(string.format("Posted a request for %s x%d, %s. Crafters' bids show up in Negotiations > As Buyer.",
    BM.Recipes:Link(r), qty, fee > 0 and (U.Money(fee) .. " each") or "open to bids"))
  f.note:SetText("")
  cv.feeTyped = false
  UI:Refresh()
end

-- Whisper the requester, track the deal, and send the fee as a price offer.
function UI:BidOnRequest(l, fee)
  local r = BM.Store:Recipe(l)
  local what = r and BM.Recipes:Link(r) or BM.Store:ItemLabel(l)
  local mats = BM.Store:Option(l) == "N" and "mats included" or "you provide the mats"
  -- No "buy" or "sell you" in the text: the requester's Inquiries match it by the link.
  local msg = string.format("Hi! I can craft %s x%d for your Black Market request. My fee: %s each (%s).",
    what, l.count, U.MoneyPlain(fee), mats)
  if r and r.lock then
    msg = string.format("Hi! I can open your %s x%d for your Black Market request. My fee: %s each.",
      BM.Recipes:Link(r), l.count, U.MoneyPlain(fee))
  end
  BM.db.contacts[l.seller] = { key = l.key, time = U.Now() }
  BM.Deliveries:Track(l)
  local x = BM.Negotiations:Find(l.seller, l.n, l.seller)
  if x then BM.Negotiations:MakeOffer(x, fee) end
  UI.W.OpenWhisper(l.seller, msg)
  BM:Print("Bid sent to " .. l.seller .. ". Follow it in Negotiations > As Seller.")
end

-- Open Browse > Requests at a recipe (from the Post tab, or a link).
function UI:ShowCraftRecipe(r)
  if not r then return end
  UI:Open()
  UI.W.state.side = "B"
  cv.node, cv.selected, cv.editing, cv.feeTyped, cv.page = NodeFor(r), nil, nil, false, 1
  cv.offset = 0
  UI:ShowTab("browse")
  -- Scroll the tree so the recipe is visible.
  local view = UI.W.panels.browse.craftView
  for _, b in ipairs(view.tree.lines) do if b.entry and b.entry.node == cv.node then return end end
  local entries = TreeEntries({ total = 0, spell = {} })
  for i, e in ipairs(entries) do
    if e.node == cv.node then cv.offset = math.max(0, i - 5) break end
  end
  UI:Refresh()
end

-- My Listings > Edit on a craft request.
function UI:EditCraft(l)
  local r = BM.Store:Recipe(l)
  if not r then return BM:Print("This request is for a recipe this version doesn't know.") end
  self:ShowCraftRecipe(r)
  cv.editing, cv.feeTyped = l, true
  local f = UI.W.panels.browse.craftView.detail.form
  f.qty:SetText(l.count)
  f:SetFee(l.price > 0 and l.price or nil)
  f.note:SetText(l.note or "")
  local provides = BM.Store:Option(l) ~= "N"
  f.matsA:SetChecked(provides)
  f.matsB:SetChecked(not provides)
  UI:Refresh()
end

BM:On("RECIPE_BINDS", function() UI:QueueRefresh() end)
