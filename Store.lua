-- Black Market: local listing cache (SavedVariables) and merge rules.
--
-- Every seller owns a monotonically increasing sequence number (seq). Each
-- change the seller makes (post, edit, remove, refresh) bumps it and stamps
-- the touched listing with the new value. A peer holding a seller at seq N
-- only needs that seller's listings with seq > N, which makes relay sync a
-- cheap delta. Deletions are kept as tombstones for a while so they spread.
--
-- Listing fields (also the wire order, see FIELDS):
--   seller, n (per-seller id), seq, kind ("trade" now; "craft" in v1.0),
--   side ("S" sell / "B" buy), itemID, count, price (copper per unit),
--   created, updated (server time), note, deleted,
--   status ("" active / "P" pending), pendingUntil (server time)
-- A pending listing is shown as "Pending" until pendingUntil, then counts as
-- active again on every client without anyone sending anything.
-- Unknown trailing fields from newer clients are kept in `extra` and relayed
-- unchanged, so old clients can carry new listing kinds.
-- extra[1] is the trade option (0.9.1): on sales "D" direct trade only or
-- "M" direct or mail delivery; on requests "P" requester provides mats or
-- "N" mats not provided. Empty on listings from older clients.
-- extra[2] (1.0) on kind "craft" listings is the recipe's spell id; their
-- itemID is the crafted item, or 0 for an enchant (see Recipes.lua).
local _, BM = ...
local U = BM.Util
local Store = {}
BM.Store = Store

Store.FIELDS = { "seller", "n", "seq", "kind", "side", "itemID", "count", "price", "created", "updated", "note", "deleted", "status", "pendingUntil" }
Store.PENDING_SECONDS = 24 * 3600
Store.KNOWN_KINDS = { trade = true, craft = true }
Store.BUCKETS = 16

local MAX_NOTE = 120
local MAX_COUNT = 100000
local MAX_PRICE = 99999999999 -- copper

local digestCache

local function DB() return BM.db end
local function Settings() return BM.db.settings end

local function Invalidate()
  digestCache = nil
end

function Store:Init()
  for name, s in pairs(DB().sellers) do
    s.listings = s.listings or {}
    s.seq = s.seq or 0
    s.lastSeen = s.lastSeen or 0
    s.purgedBelow = s.purgedBelow or 0
    for n, l in pairs(s.listings) do
      l.seller, l.n = name, n
      l.key = name .. "#" .. n
    end
  end
  Invalidate()
end

function Store:GetSeller(name, create)
  local s = DB().sellers[name]
  if not s and create then
    s = { seq = 0, lastSeen = 0, purgedBelow = 0, nextN = 1, listings = {} }
    DB().sellers[name] = s
  end
  return s
end

function Store:SellerSeq(name)
  local s = DB().sellers[name]
  return s and s.seq or 0
end

----------------------------------------------------------------------
-- Wire conversion
----------------------------------------------------------------------
function Store:ToWire(l)
  local out = {}
  for i, f in ipairs(self.FIELDS) do
    if f == "deleted" then out[i] = l.deleted and 1 or 0 else out[i] = l[f] or "" end
  end
  if l.extra then
    for _, v in ipairs(l.extra) do out[#out + 1] = v end
  end
  return out
end

local function CleanNote(s)
  s = (s or ""):gsub("|", ""):gsub("[%c]", " ")
  if #s > MAX_NOTE then s = s:sub(1, MAX_NOTE) end
  return s
end

-- fields: array of strings; first is at index `start`. Returns listing or nil.
function Store:FromWire(fields, start)
  start = start or 1
  local l = {}
  for i, f in ipairs(self.FIELDS) do l[f] = fields[start + i - 1] end
  l.seller = BM.NormalizeName(l.seller)
  l.n = U.ToInt(l.n)
  l.seq = U.ToInt(l.seq)
  l.itemID = U.ToInt(l.itemID, 0)
  l.count = U.ToInt(l.count, 0)
  l.price = U.ToInt(l.price, 0)
  l.created = U.ToInt(l.created, 0)
  l.updated = U.ToInt(l.updated, l.created)
  l.deleted = l.deleted == "1"
  l.status = (l.status == "P") and "P" or ""
  l.pendingUntil = U.ToInt(l.pendingUntil, 0)
  if l.pendingUntil > U.Now() + Store.PENDING_SECONDS + 600 then l.pendingUntil = U.Now() + Store.PENDING_SECONDS end
  l.note = CleanNote(l.note)
  if not l.seller or not l.n or not l.seq or l.n < 1 or l.seq < 1 then return nil end
  if l.kind == nil or l.kind == "" then return nil end
  if l.side ~= "S" and l.side ~= "B" then l.side = "S" end
  if not l.deleted then
    if l.count < 1 or l.count > MAX_COUNT then return nil end
    if l.price < 0 or l.price > MAX_PRICE then return nil end
  end
  local extraStart = start + #self.FIELDS
  if fields[extraStart] then
    l.extra = {}
    for i = extraStart, #fields do l.extra[#l.extra + 1] = fields[i] end
  end
  l.key = l.seller .. "#" .. l.n
  return l
end

----------------------------------------------------------------------
-- Merge
----------------------------------------------------------------------
-- Returns true if the cache changed. `sender` is who actually sent it to us.
function Store:Apply(l, sender)
  local me = BM:Me()
  local direct = (sender == l.seller)
  if l.seller == me and not direct then
    -- Someone relayed our own listing back. We are the authority; if they
    -- hold a higher seq than we do (e.g. we lost SavedVariables), Sync bumps us.
    return false, "own"
  end
  local s = self:GetSeller(l.seller, true)
  local now = U.Now()
  if direct then s.lastSeen = now end
  local cur = s.listings[l.n]
  if cur and cur.seq >= l.seq then
    if direct and cur.seq == l.seq and not cur.verified then cur.verified = true end
    return false
  end
  if not cur and not l.deleted and l.seller ~= me then
    local live = 0
    for _, x in pairs(s.listings) do if not x.deleted then live = live + 1 end end
    if live >= Settings().maxPerSeller then return false, "cap" end
  end
  l.verified = direct
  s.listings[l.n] = l
  -- Only advance on the very next change. A jump means we missed changes,
  -- so we keep our seq and let Sync pull the gap (or an E confirm it).
  if l.seq == s.seq + 1 then s.seq = l.seq end
  if (s.nextN or 1) <= l.n then s.nextN = l.n + 1 end
  if not direct and l.updated > s.lastSeen and l.updated <= now + 300 then
    s.lastSeen = l.updated
  end
  Invalidate()
  BM:Fire("LISTING_CHANGED", l, cur == nil, sender)
  return true
end

-- After a "full" snapshot of a seller, drop listings the snapshot didn't contain.
function Store:ApplyFull(seller, seq, keep)
  local s = self:GetSeller(seller)
  if not s or seller == BM:Me() then return end
  for n in pairs(s.listings) do
    if not keep[n] then s.listings[n] = nil end
  end
  if seq > s.seq then s.seq = seq end
  Invalidate()
  BM:Fire("STORE_PRUNED")
end

-- A complete delta reply: we now hold everything up to seq.
function Store:ConfirmSeq(seller, seq)
  local s = self:GetSeller(seller, true)
  if seq > s.seq then s.seq = seq Invalidate() end
end

----------------------------------------------------------------------
-- Owner operations
----------------------------------------------------------------------
function Store:NextSeq()
  local s = self:GetSeller(BM:Me(), true)
  s.seq = s.seq + 1
  s.lastSeen = U.Now()
  return s, s.seq
end

local OPTIONS = { S = { D = "Direct trades only", M = "Direct trade or mail delivery" },
                  B = { P = "Will provide mats", N = "Mats not provided" } }

-- The listing's trade option code ("D", "M", "P", "N") or nil.
function Store:Option(l)
  local o = l.extra and l.extra[1]
  if o and OPTIONS[l.side] and OPTIONS[l.side][o] then return o end
  return nil
end

-- "Direct trades only", "Will provide mats", ... or nil.
function Store:OptionText(l)
  local o = self:Option(l)
  return o and OPTIONS[l.side][o]
end

-- Does the seller accept mail delivery? Unknown (older client) counts as no.
function Store:AllowsMail(l)
  return l.side == "B" or self:Option(l) == "M"
end

local function SetOption(l, opt)
  if not opt then return end
  l.extra = l.extra or {}
  l.extra[1] = opt
end

-- spell: the recipe for a craft request (kind "craft").
function Store:Post(itemID, count, price, side, note, kind, opt, spell)
  local s, seq = self:NextSeq()
  local n = s.nextN or 1
  s.nextN = n + 1
  local now = U.Now()
  local l = {
    seller = BM:Me(), n = n, seq = seq, kind = kind or "trade", side = side or "S",
    itemID = itemID, count = count, price = price, created = now, updated = now,
    note = CleanNote(note), deleted = false, verified = true, status = "", pendingUntil = 0,
  }
  l.key = l.seller .. "#" .. n
  SetOption(l, opt)
  if spell then
    l.extra = l.extra or {}
    l.extra[1] = l.extra[1] or ""
    l.extra[2] = tostring(spell)
  end
  s.listings[n] = l
  s.refreshed = now
  Invalidate()
  BM:Fire("LISTING_CHANGED", l, true, l.seller)
  return l
end

-- reason: "sold", "cancelled", or an auto-cancel reason such as "mailed".
-- Kept in a local history for the seller (v2.0 bot detection will want it).
function Store:Remove(n, reason)
  local s = self:GetSeller(BM:Me())
  local l = s and s.listings[n]
  if not l or l.deleted then return nil end
  local hist = BM.db.history
  hist[#hist + 1] = { itemID = l.itemID, count = l.count, price = l.price, side = l.side,
    reason = reason or "cancelled", time = U.Now() }
  while #hist > 500 do table.remove(hist, 1) end
  local _, seq = self:NextSeq()
  l.seq, l.updated, l.deleted, l.note = seq, U.Now(), true, ""
  l.status, l.pendingUntil = "", 0
  Invalidate()
  BM:Fire("LISTING_CHANGED", l, false, l.seller)
  return l
end

-- Lower the quantity of one of our listings because some of the items left
-- (used, vendored, mailed, traded...). The part that left is recorded in the
-- history like a removal. Reaching zero removes the listing. A sale clears a
-- pending mark, since that deal is done; anything else keeps it.
function Store:Shrink(n, newCount, reason)
  local s = self:GetSeller(BM:Me())
  local l = s and s.listings[n]
  if not l or l.deleted or newCount >= l.count then return nil end
  if newCount < 1 then return self:Remove(n, reason) end
  local hist = BM.db.history
  hist[#hist + 1] = { itemID = l.itemID, count = l.count - newCount, price = l.price, side = l.side,
    reason = reason or "cancelled", time = U.Now() }
  while #hist > 500 do table.remove(hist, 1) end
  local _, seq = self:NextSeq()
  l.seq, l.updated, l.count = seq, U.Now(), newCount
  if reason == "sold" then l.status, l.pendingUntil = "", 0 end
  Invalidate()
  BM:Fire("LISTING_CHANGED", l, false, l.seller)
  return l
end

-- Edit (relist) one of our listings. Any field left nil is kept. Editing
-- clears a pending mark, since the deal it was held for is off.
function Store:Update(n, count, price, note, side, opt)
  local s = self:GetSeller(BM:Me())
  local l = s and s.listings[n]
  if not l or l.deleted then return nil end
  local _, seq = self:NextSeq()
  l.seq, l.updated = seq, U.Now()
  if count then l.count = count end
  if price then l.price = price end
  if note then l.note = CleanNote(note) end
  if side then l.side = side end
  SetOption(l, opt)
  l.status, l.pendingUntil = "", 0
  Invalidate()
  BM:Fire("LISTING_CHANGED", l, false, l.seller)
  return l
end

-- Hold a listing for a buyer for up to 24 hours (on=true) or release it.
function Store:SetPending(n, on)
  local s = self:GetSeller(BM:Me())
  local l = s and s.listings[n]
  if not l or l.deleted then return nil end
  local _, seq = self:NextSeq()
  l.seq, l.updated = seq, U.Now()
  if on then
    l.status, l.pendingUntil = "P", U.Now() + self.PENDING_SECONDS
  else
    l.status, l.pendingUntil = "", 0
  end
  Invalidate()
  BM:Fire("LISTING_CHANGED", l, false, l.seller)
  return l
end

function Store:IsPending(l)
  return l.status == "P" and (l.pendingUntil or 0) > U.Now()
end

-- Our live listings for one item, oldest first.
function Store:OwnListingsForItem(itemID)
  local out = {}
  for _, l in ipairs(self:ListingsFor(BM:Me())) do
    if l.itemID == itemID then out[#out + 1] = l end
  end
  table.sort(out, function(a, b) return a.created < b.created end)
  return out
end

-- Re-stamp our live listings so relays see them as fresh. This is what lets
-- listings stay up indefinitely while the seller keeps logging in.
function Store:RefreshOwnListings(force)
  local s = self:GetSeller(BM:Me())
  if not s then return false end
  local now = U.Now()
  if not force and (now - (s.refreshed or 0)) < Settings().refreshDays * 86400 then return false end
  local _, seq = self:NextSeq()
  for _, l in pairs(s.listings) do
    if not l.deleted then l.seq, l.updated = seq, now end
  end
  s.refreshed = now
  Invalidate()
  return true
end

-- A peer holds a higher seq for us than we do; jump past it and re-stamp
-- everything so our real state wins everywhere.
function Store:BumpOwnSeqPast(seq)
  local s = self:GetSeller(BM:Me(), true)
  if s.seq <= seq then s.seq = seq end
  -- Listing ids never exceed the seq at the time they were made, so this
  -- keeps future ids clear of any old ones peers still remember.
  if (s.nextN or 1) <= seq then s.nextN = seq + 1 end
  self:RefreshOwnListings(true)
end

----------------------------------------------------------------------
-- Queries
----------------------------------------------------------------------
function Store:ListingsFor(name)
  local out = {}
  local s = name and DB().sellers[name]
  if not s then return out end
  for _, l in pairs(s.listings) do
    if not l.deleted then out[#out + 1] = l end
  end
  table.sort(out, function(a, b) return a.updated > b.updated end)
  return out
end

-- Listings with seq > have. full=true means "replace what you hold"
-- because tombstones below `have` may already be purged.
function Store:Delta(seller, have)
  local s = DB().sellers[seller]
  local out = {}
  if not s then return out, false, 0 end
  local full = (have or 0) < (s.purgedBelow or 0) or seller == BM:Me()
  for _, l in pairs(s.listings) do
    if full or l.seq > have then
      if not (full and l.deleted) then out[#out + 1] = l end
    end
  end
  table.sort(out, function(a, b) return a.seq < b.seq end)
  return out, full, s.seq
end

function Store:ItemName(itemID)
  local name, _, quality
  if C_Item and C_Item.GetItemInfo then
    name, _, quality = C_Item.GetItemInfo(itemID)
  elseif GetItemInfo then
    name, _, quality = GetItemInfo(itemID)
  end
  if not name and C_Item and C_Item.RequestLoadItemDataByID then
    C_Item.RequestLoadItemDataByID(itemID)
  end
  return name, quality
end

-- The recipe a craft request is for (spell id), or nil.
function Store:RecipeSpell(l)
  if l.kind ~= "craft" then return nil end
  return tonumber(l.extra and l.extra[2])
end

function Store:Recipe(l)
  return BM.Recipes and BM.Recipes:Get(self:RecipeSpell(l))
end

-- Icon for a listing: the item's, or the enchant's for an enchant request.
function Store:ListingIcon(l)
  local r = l.itemID == 0 and self:Recipe(l)
  if r then return BM.Recipes:Icon(r) end
  if l.itemID == 0 then return 134400 end
  return self:ItemIcon(l.itemID)
end

-- Plain name for searching: the item's, or the recipe's.
function Store:ListingName(l)
  if l.itemID ~= 0 then
    local name = self:ItemName(l.itemID)
    if name then return name end
  end
  local r = self:Recipe(l)
  return r and r.name
end

function Store:ItemIcon(itemID)
  if C_Item and C_Item.GetItemIconByID then return C_Item.GetItemIconByID(itemID) end
  if GetItemIcon then return GetItemIcon(itemID) end
  return 134400 -- question mark
end

function Store:ItemLabel(l)
  local spell = self:RecipeSpell(l)
  if spell and spell < 0 then -- lockbox unlock
    local r = self:Recipe(l)
    if r then return BM.Recipes:Label(r) end
  end
  if l.itemID == 0 then
    local r = self:Recipe(l)
    return r and BM.Recipes:Label(r) or "unknown recipe"
  end
  local name, quality = self:ItemName(l.itemID)
  if not name then return "item:" .. l.itemID end
  local color = ITEM_QUALITY_COLORS and quality and ITEM_QUALITY_COLORS[quality]
  if color and color.hex then return color.hex .. name .. "|r" end
  return name
end

-- Required level and quality. nil until the client has loaded the item.
function Store:ItemLevelQuality(itemID)
  local info = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if not info then return nil, nil end
  local name, _, quality, _, minLevel = info(itemID)
  if not name then
    if C_Item and C_Item.RequestLoadItemDataByID then C_Item.RequestLoadItemDataByID(itemID) end
    return nil, nil
  end
  return minLevel or 0, quality or 1
end

-- Rarity filter: one quality (exact) or a set { [2] = true, [3] = true }
-- of the ticked ones. nil or an empty set means any.
function Store.QualityMatches(want, quality)
  if want == nil then return true end
  if type(want) == "table" then return next(want) == nil or want[quality] == true end
  return quality == want
end

-- Level range and rarity (exact: Rare shows only Rare). Items the client
-- hasn't loaded yet are left out until they load.
function Store:MatchesItemFilter(l, filter)
  if not (filter.minLevel or filter.maxLevel or filter.quality) then return true end
  if l.itemID == 0 then return true end -- enchants have no item
  local level, quality = self:ItemLevelQuality(l.itemID)
  if not level then return false end
  if filter.minLevel and level < filter.minLevel then return false end
  if filter.maxLevel and level > filter.maxLevel then return false end
  if filter.quality and not self.QualityMatches(filter.quality, quality) then return false end
  return true
end

-- Items that can never change hands: Bind on Pickup, quest items and
-- account-bound items. nil while the client hasn't loaded the item yet.
-- Enum.ItemBind: 1 on acquire, 4 quest, 7/8 account (2, 3, 9 can be traded).
local UNTRADEABLE_BIND = { [1] = "Bind on Pickup", [4] = "a quest item", [7] = "account bound", [8] = "account bound" }
function Store:UntradeableReason(itemID)
  local info = (C_Item and C_Item.GetItemInfo) or GetItemInfo
  if not info then return nil end
  local bindType = select(14, info(itemID))
  return bindType and UNTRADEABLE_BIND[bindType]
end

-- filter = { text = "leather", side = "S" | "B" | nil, kind = "trade" | "craft", seller = nil,
--            category = node from BM.Categories, minLevel, maxLevel,
--            quality = number or set of ticked qualities }
function Store:Query(filter)
  filter = filter or {}
  local text = filter.text and filter.text ~= "" and filter.text:lower() or nil
  local kind = filter.kind or "trade"
  local out = {}
  for name, s in pairs(DB().sellers) do
    if not filter.seller or filter.seller == name then
      for _, l in pairs(s.listings) do
        if not l.deleted and l.kind == kind and (not filter.side or l.side == filter.side) then
          -- Hide items that can't be traded (older clients could post them).
          local ok = (l.itemID == 0 or not self:UntradeableReason(l.itemID))
            and BM.Categories:Matches(filter.category, l.itemID)
            and self:MatchesItemFilter(l, filter)
          if ok and text then
            local itemName = self:ListingName(l)
            ok = (itemName and itemName:lower():find(text, 1, true))
              or name:lower():find(text, 1, true)
              or (l.note ~= "" and l.note:lower():find(text, 1, true))
          end
          if ok then out[#out + 1] = l end
        end
      end
    end
  end
  local sort = filter.sort or "updated"
  local pend = {}
  for _, l in ipairs(out) do pend[l] = self:IsPending(l) end
  table.sort(out, function(a, b)
    if pend[a] ~= pend[b] then return pend[b] end -- pending listings sink to the bottom
    if sort == "price" and a.price ~= b.price then return a.price < b.price end
    if a.updated ~= b.updated then return a.updated > b.updated end
    return a.key < b.key
  end)
  return out
end

function Store:Stats()
  local st = { sellers = 0, listings = 0, mine = 0 }
  local me = BM:Me()
  for name, s in pairs(DB().sellers) do
    local live = 0
    for _, l in pairs(s.listings) do if not l.deleted then live = live + 1 end end
    if live > 0 then st.sellers = st.sellers + 1 end
    st.listings = st.listings + live
    if name == me then st.mine = live end
  end
  return st
end

----------------------------------------------------------------------
-- Digest: 16 bucket hashes over "seller:seq". Two peers with equal digests
-- hold the same data; differing buckets tell them which sellers to compare.
----------------------------------------------------------------------
function Store:BucketOf(name)
  return U.Hash(name) % self.BUCKETS
end

function Store:Digest()
  if digestCache then return digestCache end
  local parts = {}
  for b = 0, self.BUCKETS - 1 do parts[b] = {} end
  for _, name in ipairs(U.SortedKeys(DB().sellers)) do
    local s = DB().sellers[name]
    if s.seq > 0 then
      local b = self:BucketOf(name)
      table.insert(parts[b], name .. ":" .. s.seq)
    end
  end
  local hex = {}
  for b = 0, self.BUCKETS - 1 do
    hex[b + 1] = #parts[b] == 0 and "00000000" or U.HashHex(table.concat(parts[b], ";"))
  end
  digestCache = table.concat(hex)
  return digestCache
end

function Store:BucketEntries(b)
  local out = {}
  for _, name in ipairs(U.SortedKeys(DB().sellers)) do
    local s = DB().sellers[name]
    if s.seq > 0 and self:BucketOf(name) == b then
      out[#out + 1] = { name, s.seq }
    end
  end
  return out
end

----------------------------------------------------------------------
-- Housekeeping
----------------------------------------------------------------------
function Store:Prune()
  local now = U.Now()
  local st = Settings()
  local me = BM:Me()
  local sellers = DB().sellers
  for name, s in pairs(sellers) do
    if name ~= me and s.lastSeen < now - st.relayDays * 86400 then
      sellers[name] = nil
    else
      for n, l in pairs(s.listings) do
        if l.deleted and l.updated < now - st.tombstoneDays * 86400 then
          if l.seq > (s.purgedBelow or 0) then s.purgedBelow = l.seq end
          s.listings[n] = nil
        end
      end
    end
  end
  -- Hard cap: evict the sellers we heard from least recently.
  local total, order = 0, {}
  for name, s in pairs(sellers) do
    for _ in pairs(s.listings) do total = total + 1 end
    if name ~= me then order[#order + 1] = name end
  end
  if total > st.maxTotal then
    table.sort(order, function(a, b) return sellers[a].lastSeen < sellers[b].lastSeen end)
    for _, name in ipairs(order) do
      if total <= st.maxTotal then break end
      for _ in pairs(sellers[name].listings) do total = total - 1 end
      sellers[name] = nil
    end
  end
  Invalidate()
  BM:Fire("STORE_PRUNED")
end

function Store:WipeOthers()
  local me = BM:Me()
  for name in pairs(DB().sellers) do
    if name ~= me then DB().sellers[name] = nil end
  end
  Invalidate()
  BM:Fire("STORE_PRUNED")
end
