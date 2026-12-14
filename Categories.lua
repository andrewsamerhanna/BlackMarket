-- Black Market: the Browse category tree (auction house style, as Andrew laid
-- it out). Items are placed by their class, their subtype name and, for armor,
-- the slot they're worn in, all from GetItemInfoInstant, so no server lookup is
-- needed. Subtype names are matched in English, ignoring case, punctuation and
-- a trailing "s", so "Potion" and "Potions" both match.
--
-- Each node: { name, rule = fn(info) or nil, children = { ... }, parent }.
-- A node with a rule matches what the rule says; a node without one matches
-- whatever any of its children match.
local _, BM = ...
local Cat = {}
BM.Categories = Cat

local function Norm(s)
  s = (s or ""):lower():gsub("[^%w]", "")
  return (s:gsub("s$", ""))
end

local function Set(list)
  local t = {}
  for _, v in ipairs(list) do t[Norm(v)] = true end
  return t
end

local function Keys(list)
  local t = {}
  for _, v in ipairs(list) do t[v] = true end
  return t
end

----------------------------------------------------------------------
-- Item info (cached: an item's class never changes)
----------------------------------------------------------------------
local infoCache = {}
function Cat:Info(itemID)
  local info = infoCache[itemID]
  if info then return info end
  local instant = (C_Item and C_Item.GetItemInfoInstant) or GetItemInfoInstant
  if not instant then return nil end
  local id, _, subType, equipLoc, _, classID, subclassID = instant(itemID)
  if not id then return nil end
  info = { classID = classID, subclassID = subclassID, sub = Norm(subType), loc = equipLoc or "" }
  infoCache[itemID] = info
  return info
end

----------------------------------------------------------------------
-- Rule builders
----------------------------------------------------------------------
local function ClassIs(...)
  local c = Keys({ ... })
  return function(i) return c[i.classID] == true end
end

-- classes: list of classIDs; names: subtype names
local function SubIs(classes, names)
  local c, n = Keys(classes), Set(names)
  return function(i) return c[i.classID] == true and n[i.sub] == true end
end

local function LocIs(classes, locs)
  local c, l = Keys(classes), Keys(locs)
  return function(i) return c[i.classID] == true and l[i.loc] == true end
end

local function All(...)
  local fns = { ... }
  return function(i)
    for _, f in ipairs(fns) do if not f(i) then return false end end
    return true
  end
end

local function Any(...)
  local fns = { ... }
  return function(i)
    for _, f in ipairs(fns) do if f(i) then return true end end
    return false
  end
end

local function Not(f) return function(i) return not f(i) end end

local function Node(name, rule, children)
  return { name = name, rule = rule, children = children or {} }
end

local function Leaf(name, rule) return Node(name, rule) end

function Cat.NodeMatches(node, info)
  if node.rule then return node.rule(info) end
  for _, child in ipairs(node.children) do
    if Cat.NodeMatches(child, info) then return true end
  end
  return false
end

-- "Other": in `base` but not matched by any of the siblings listed before it.
local function Other(base, siblingList)
  local siblings = {}
  for k, v in ipairs(siblingList) do siblings[k] = v end -- copy: Other is appended to the same list
  return function(i)
    if not base(i) then return false end
    for _, s in ipairs(siblings) do
      if Cat.NodeMatches(s, i) then return false end
    end
    return true
  end
end

----------------------------------------------------------------------
-- The tree
----------------------------------------------------------------------
local WEAPON, ARMOR, CONTAINER, CONSUMABLE, REAGENT, PROJECTILE, TRADEGOODS, ENHANCE, RECIPE, QUIVER, QUEST, MISC =
  2, 4, 1, 0, 5, 6, 7, 8, 9, 11, 12, 15

local function Weapons()
  local function W(name, ...) return Leaf(name, SubIs({ WEAPON }, { name, ... })) end
  return Node("Weapons", ClassIs(WEAPON), {
    Node("One-Handed", nil, {
      W("One-Handed Axes"), W("One-Handed Maces"), W("One-Handed Swords"),
      W("Fist Weapons"), W("Daggers"), W("Wands"),
    }),
    Node("Two-Handed", nil, {
      W("Two-Handed Axes"), W("Two-Handed Maces"), W("Two-Handed Swords"),
      W("Polearms"), W("Staves", "Staff"),
    }),
    Node("Ranged", nil, { W("Bows"), W("Crossbows"), W("Guns"), W("Thrown") }),
    Node("Miscellaneous", nil, {
      W("Fishing Poles"),
      Leaf("Other", SubIs({ WEAPON }, { "Miscellaneous", "Other" })),
    }),
  })
end

local SLOTS = {
  { "Head", { "INVTYPE_HEAD" } },
  { "Shoulder", { "INVTYPE_SHOULDER" } },
  { "Chest", { "INVTYPE_CHEST", "INVTYPE_ROBE" } },
  { "Waist", { "INVTYPE_WAIST" } },
  { "Legs", { "INVTYPE_LEGS" } },
  { "Feet", { "INVTYPE_FEET" } },
  { "Wrist", { "INVTYPE_WRIST" } },
  { "Hands", { "INVTYPE_HAND" } },
}

local function Armor()
  local isCloak = LocIs({ ARMOR }, { "INVTYPE_CLOAK" })
  local function Material(name)
    local base = All(SubIs({ ARMOR }, { name }), Not(isCloak)) -- cloaks are "Cloth" but go under Miscellaneous
    local kids = {}
    for _, s in ipairs(SLOTS) do kids[#kids + 1] = Leaf(s[1], All(base, LocIs({ ARMOR }, s[2]))) end
    return Node(name, base, kids)
  end
  local function Slot(name, locs) return Leaf(name, LocIs({ ARMOR }, locs)) end
  return Node("Armor", ClassIs(ARMOR), {
    Material("Cloth"), Material("Leather"), Material("Mail"), Material("Plate"),
    Node("Relic", nil, {
      Leaf("Idols", SubIs({ ARMOR }, { "Idols" })),
      Leaf("Librams", SubIs({ ARMOR }, { "Librams" })),
      Leaf("Totems", SubIs({ ARMOR }, { "Totems" })),
    }),
    Node("Miscellaneous", nil, {
      Slot("Neck", { "INVTYPE_NECK" }),
      Slot("Cloak", { "INVTYPE_CLOAK" }),
      Slot("Finger", { "INVTYPE_FINGER" }),
      Slot("Trinket", { "INVTYPE_TRINKET" }),
      Slot("Off-Hand", { "INVTYPE_HOLDABLE" }),
      Leaf("Shields", Any(SubIs({ ARMOR }, { "Shields" }), LocIs({ ARMOR }, { "INVTYPE_SHIELD" }))),
      Slot("Shirt", { "INVTYPE_BODY" }),
    }),
  })
end

local function Containers()
  local function B(name, ...) return Leaf(name, SubIs({ CONTAINER }, { name, ... })) end
  return Node("Containers", ClassIs(CONTAINER, QUIVER), {
    Node("Regular Bags", nil, { B("Bag", "Container"), B("Soul Bag") }),
    Node("Ammo", nil, {
      Leaf("Quiver", SubIs({ QUIVER }, { "Quiver" })),
      Leaf("Ammo Pouch", SubIs({ QUIVER }, { "Ammo Pouch" })),
    }),
    Node("Trade Bags", nil, {
      B("Herb Bag"), B("Enchanting Bag"), B("Engineering Bag"), B("Mining Bag"),
      B("Leatherworking Bag"), B("Tackle Box"), B("Cooking Bag"), B("Reagent Bag"),
    }),
  })
end

-- Explosives and devices are Trade Goods in the game data, but live here.
local isExplosive = SubIs({ CONSUMABLE, TRADEGOODS }, { "Explosives", "Explosives and Devices" })
local isDevice = SubIs({ CONSUMABLE, TRADEGOODS }, { "Devices" })

local function Consumables()
  local function C(name, ...) return Leaf(name, SubIs({ CONSUMABLE }, { name, ... })) end
  local kids = {
    Leaf("Explosives", isExplosive),
    C("Potions"), C("Elixirs"), C("Flasks"), C("Scrolls"),
    C("Food & Drink"), C("Bandages"),
    Leaf("Item Enhancements", Any(SubIs({ CONSUMABLE }, { "Item Enhancement" }), ClassIs(ENHANCE))),
    C("Draughts"),
    Leaf("Devices", isDevice),
  }
  local base = Any(ClassIs(CONSUMABLE, ENHANCE), isExplosive, isDevice)
  kids[#kids + 1] = Leaf("Other", Other(base, kids))
  return Node("Consumables", base, kids)
end

local function TradeGoods()
  local function T(name, ...) return Leaf(name, SubIs({ TRADEGOODS }, { name, ... })) end
  local base = All(ClassIs(TRADEGOODS), Not(isExplosive), Not(isDevice))
  local kids = {
    T("Parts"), T("Cloth"), T("Leather"), T("Metal & Stone"), T("Cooking", "Meat"),
    T("Herb"), T("Enchanting"), T("Elemental"),
  }
  kids[#kids + 1] = Leaf("Other", Other(base, kids))
  return Node("Trade Goods", base, kids)
end

local function Recipes()
  local function R(name) return Leaf(name, SubIs({ RECIPE }, { name })) end
  return Node("Recipes", ClassIs(RECIPE), {
    R("Leatherworking"), R("Tailoring"), R("Engineering"), R("Blacksmithing"), R("Cooking"),
    R("Alchemy"), R("First Aid"), R("Enchanting"), R("Book"),
  })
end

local function Miscellaneous()
  local function M(name, ...) return Leaf(name, SubIs({ MISC }, { name, ... })) end
  local base = ClassIs(MISC, REAGENT)
  local kids = {
    M("Junk"),
    Leaf("Reagent", Any(ClassIs(REAGENT), SubIs({ MISC }, { "Reagent" }))),
    M("Pet", "Companion Pets"),
    M("Holiday"),
  }
  local mount = M("Mount", "Mounts")
  local siblings = { kids[1], kids[2], kids[3], kids[4], mount }
  kids[#kids + 1] = Leaf("Other", Other(base, siblings))
  kids[#kids + 1] = mount
  return Node("Miscellaneous", base, kids)
end

Cat.tree = {
  Weapons(),
  Armor(),
  Containers(),
  Consumables(),
  TradeGoods(),
  Node("Ammo", ClassIs(PROJECTILE), {
    Leaf("Arrow", SubIs({ PROJECTILE }, { "Arrow" })),
    Leaf("Bullet", SubIs({ PROJECTILE }, { "Bullet" })),
  }),
  Node("Quivers", ClassIs(QUIVER), {
    Leaf("Quiver", SubIs({ QUIVER }, { "Quiver" })),
    Leaf("Ammo Pouch", SubIs({ QUIVER }, { "Ammo Pouch" })),
  }),
  Recipes(),
  Node("Quest Items", ClassIs(QUEST)),
  Miscellaneous(),
}

-- Parent links and a stable path ("Armor/Leather/Chest") for each node.
local byPath = {}
local function Link(nodes, parent)
  for _, n in ipairs(nodes) do
    n.parent = parent
    n.path = parent and (parent.path .. "/" .. n.name) or n.name
    byPath[n.path] = n
    Link(n.children, n)
  end
end
Link(Cat.tree, nil)

function Cat:ByPath(path) return byPath[path] end

function Cat:Matches(node, itemID)
  if not node then return true end
  local info = self:Info(itemID)
  return info ~= nil and Cat.NodeMatches(node, info)
end

-- Is `node` the same as or an ancestor of `other`?
function Cat:Contains(node, other)
  while other do
    if other == node then return true end
    other = other.parent
  end
  return false
end
