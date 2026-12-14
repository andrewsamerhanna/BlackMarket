-- Black Market: recipe lookups for craft requests (v1.0).
--
-- RecipeData.lua holds every WoW Forever recipe as compact strings; this
-- module unpacks them the first time they're needed and sorts them into the
-- tree the Requests tab shows: profession > slot or kind > recipe.
--
-- The slot comes from the crafted item via GetItemInfoInstant, which reads
-- the client's own item tables and needs no server round trip, so the tree
-- always matches the game (Waist, Chest, Potion, Parts...). Enchants make no
-- item and are grouped by the gear they enchant.
--
-- A craft request is a listing with kind "craft", side "B", itemID = the
-- crafted item (0 for enchants), and extra[2] = the recipe's spell id.
local _, BM = ...
local Rec = {}
BM.Recipes = Rec

local profs, bySpell, byItem

-- Slot groups for crafted gear, in the order they're listed.
local EQUIP = {
  INVTYPE_HEAD = "Head", INVTYPE_NECK = "Neck", INVTYPE_SHOULDER = "Shoulder", INVTYPE_CLOAK = "Back",
  INVTYPE_CHEST = "Chest", INVTYPE_ROBE = "Chest", INVTYPE_BODY = "Shirt", INVTYPE_TABARD = "Tabard",
  INVTYPE_WRIST = "Wrist", INVTYPE_HAND = "Hands", INVTYPE_WAIST = "Waist", INVTYPE_LEGS = "Legs",
  INVTYPE_FEET = "Feet", INVTYPE_FINGER = "Finger", INVTYPE_TRINKET = "Trinket",
  INVTYPE_WEAPON = "One-Hand", INVTYPE_WEAPONMAINHAND = "One-Hand", INVTYPE_WEAPONOFFHAND = "One-Hand",
  INVTYPE_2HWEAPON = "Two-Hand", INVTYPE_SHIELD = "Off Hand", INVTYPE_HOLDABLE = "Off Hand",
  INVTYPE_RANGED = "Ranged", INVTYPE_RANGEDRIGHT = "Ranged", INVTYPE_THROWN = "Ranged",
  INVTYPE_RELIC = "Relic", INVTYPE_BAG = "Bags", INVTYPE_QUIVER = "Bags", INVTYPE_AMMO = "Ammo",
}
local ORDER = { "Head", "Neck", "Shoulder", "Back", "Chest", "Shirt", "Tabard", "Wrist", "Hands", "Waist",
  "Legs", "Feet", "Finger", "Trinket", "One-Hand", "Two-Hand", "Off Hand", "Ranged", "Relic", "Bags", "Ammo" }
local RANK = {}
for i, name in ipairs(ORDER) do RANK[name] = i end

-- Enchant targets: the data's slot code, or the word after "Enchant" in the name.
local ENCHANT_SLOT = { BACK = "Back", CHEST = "Chest", FEET = "Feet", HANDS = "Hands", SHIELD = "Off Hand",
  WAIST = "Waist", WEAPON1H = "One-Hand", WEAPON2H = "Two-Hand", WRIST = "Wrist" }
local ENCHANT_WORD = { Bracer = "Wrist", Boots = "Feet", Gloves = "Hands", Cloak = "Back", Chest = "Chest",
  Shield = "Off Hand", ["Off-Hand"] = "Off Hand", Weapon = "One-Hand", ["2H Weapon"] = "Two-Hand",
  Necklace = "Neck", Ring = "Finger", Belt = "Waist", Legs = "Legs", Head = "Head", Shoulder = "Shoulder" }

local SOURCE = { a = "learned with the profession", t = "trainer", v = "vendor", q = "quest", c = "container", d = "drop" }

local function Instant(itemID)
  local f = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if not f or not itemID or itemID == 0 then return nil end
  return f(itemID)
end

local function Unpack(prof, s)
  local spell, item, skill, src, slot, reag, name = s:match("^(%d+)|(%d+)|(%d+)|(%a*)|([%w]*)|([%dx,]*)|(.*)$")
  if not spell then return nil end
  local r = { spell = tonumber(spell), item = tonumber(item), skill = tonumber(skill), src = src,
    slot = slot ~= "" and slot or nil, name = name, prof = prof, reagents = {} }
  for id, n in reag:gmatch("(%d+)x(%d+)") do
    r.reagents[#r.reagents + 1] = { id = tonumber(id), count = tonumber(n) }
  end
  r.lname = name:lower()
  return r
end

local function Load()
  if profs then return end
  profs, bySpell, byItem = {}, {}, {}
  for _, p in ipairs(BM.RecipeData or {}) do
    local prof = { id = p.id, name = p.name, recipes = {} }
    for _, s in ipairs(p.recipes) do
      local r = Unpack(prof, s)
      if r then
        prof.recipes[#prof.recipes + 1] = r
        bySpell[r.spell] = r
        if r.item > 0 then
          byItem[r.item] = byItem[r.item] or {}
          table.insert(byItem[r.item], r)
        end
      end
    end
    profs[#profs + 1] = prof
  end
end

function Rec:Professions() Load() return profs end
function Rec:Get(spell) Load() return spell and bySpell[tonumber(spell)] end
function Rec:ForItem(itemID) Load() return byItem[itemID] end
function Rec:Count()
  Load()
  local n = 0
  for _ in pairs(bySpell) do n = n + 1 end
  return n
end

-- Which group a recipe goes under within its profession.
function Rec:Group(r)
  if r.group then return r.group end
  local g
  if r.item == 0 then
    g = ENCHANT_SLOT[r.slot or ""]
    if not g then
      local word = r.name:match("^Enchant (.-) %- ")
      g = word and ENCHANT_WORD[word]
    end
    if not g then g = r.slot and "Enhancements" or "Other" end
    if r.prof.name ~= "Enchanting" then g = "Enhancements" end
  else
    local _, itemType, itemSubType, equipLoc = Instant(r.item)
    g = equipLoc and EQUIP[equipLoc]
    if not g then
      if itemSubType and itemSubType ~= "" and itemSubType ~= "Other" and itemSubType ~= "Miscellaneous"
        and itemSubType ~= "Consumable" then
        g = itemSubType
      elseif itemType and itemType ~= "" then
        g = itemType
      else
        g = "Other"
      end
    end
  end
  r.group = g
  return g
end

-- Profession tree: { { prof, groups = { { name, recipes = {...} }, ... } }, ... }
-- Groups follow the slot order, then the rest alphabetically; recipes by
-- required skill, then name. Built once.
local tree
function Rec:Tree()
  if tree then return tree end
  Load()
  tree = {}
  for _, p in ipairs(profs) do
    local groups, index = {}, {}
    for _, r in ipairs(p.recipes) do
      local name = self:Group(r)
      local g = index[name]
      if not g then
        g = { name = name, prof = p, recipes = {} }
        index[name] = g
        groups[#groups + 1] = g
      end
      g.recipes[#g.recipes + 1] = r
    end
    table.sort(groups, function(a, b)
      local ra, rb = RANK[a.name] or 100, RANK[b.name] or 100
      if ra ~= rb then return ra < rb end
      return a.name < b.name
    end)
    for _, g in ipairs(groups) do
      table.sort(g.recipes, function(a, b)
        if a.skill ~= b.skill then return a.skill < b.skill end
        return a.name < b.name
      end)
    end
    tree[#tree + 1] = { prof = p, groups = groups }
  end
  return tree
end

-- "trainer, vendor" or nil.
function Rec:SourceText(r)
  if not r.src or r.src == "" then return nil end
  local out = {}
  for c in r.src:gmatch("%a") do out[#out + 1] = SOURCE[c] end
  return table.concat(out, ", ")
end

function Rec:Icon(r)
  if r.item > 0 then return BM.Store:ItemIcon(r.item) end
  local tex
  if C_Spell and C_Spell.GetSpellTexture then tex = C_Spell.GetSpellTexture(r.spell)
  elseif GetSpellTexture then tex = GetSpellTexture(r.spell) end
  return tex or 136244 -- Trade_Engraving
end

-- Coloured name: the crafted item's name and quality once loaded, else the recipe name.
function Rec:Label(r)
  if r.item > 0 then
    local name, quality = BM.Store:ItemName(r.item)
    local color = ITEM_QUALITY_COLORS and quality and ITEM_QUALITY_COLORS[quality]
    if name and color and color.hex then return color.hex .. name .. "|r" end
    return name or r.name
  end
  return "|cff71d5ff" .. r.name .. "|r"
end

-- Clickable link for chat: the item, or the enchant spell.
function Rec:Link(r)
  if r.item > 0 then
    local f = (C_Item and C_Item.GetItemInfo) or GetItemInfo
    local link = f and select(2, f(r.item))
    if link then return link end
    return r.name
  end
  local link = (C_Spell and C_Spell.GetSpellLink and C_Spell.GetSpellLink(r.spell))
    or (GetSpellLink and GetSpellLink(r.spell))
  return link or r.name
end

-- Mats cost from the last AH scan. Returns total copper for one craft, the
-- number of reagents priced and the number not on the AH; and per reagent
-- { id, count, each, total } in r.reagents order.
function Rec:MatsCost(r)
  local total, priced, missing, lines = 0, 0, 0, {}
  for _, x in ipairs(r.reagents) do
    local each = BM.AHScan:LowestPrice(x.id)
    lines[#lines + 1] = { id = x.id, count = x.count, each = each, total = each and each * x.count }
    if each then
      total, priced = total + each * x.count, priced + 1
    else
      missing = missing + 1
    end
  end
  return total, priced, missing, lines
end

-- Craft requests on the board for one recipe (spell), or all of them.
function Rec:Requests(spell, filter)
  filter = filter or {}
  local out = {}
  for _, l in ipairs(BM.Store:Query({ kind = "craft", side = "B", text = filter.text, sort = filter.sort,
    minLevel = filter.minLevel, maxLevel = filter.maxLevel, quality = filter.quality })) do
    if not spell or BM.Store:RecipeSpell(l) == spell then out[#out + 1] = l end
  end
  return out
end
