-- Black Market: who contacted you about each of your listings.
--
-- The buyer's Contact button opens a whisper with the item link, quantity
-- and price filled in. On the seller's side, any incoming whisper that links
-- an item we have listed counts as a contact for that listing, so it works
-- whether or not the other player has the addon, and needs no wire change.
-- When we have several listings of the item, the whisper's wording picks the
-- side ("buy" = our sale, "sell you" = our request) and its price picks the
-- listing; otherwise the oldest listing of the item gets it.
--
-- Stored per character in BlackMarketDB.inquiries[listing n] as a list in
-- order of first contact: { name, first, last, times, msg }.
local _, BM = ...
local U = BM.Util
local Inq = {}
BM.Inquiries = Inq

local MAX_PER_LISTING = 50
local MSG_MAX = 255

local function DB()
  BM.db.inquiries = BM.db.inquiries or {}
  return BM.db.inquiries
end

-- Which of our live listings a whisper is about, or nil.
function Inq:MatchListing(msg)
  if not msg then return nil end
  local lower = msg:lower()
  local wantSide
  if lower:find("sell you", 1, true) then wantSide = "B"
  elseif lower:find("buy", 1, true) then wantSide = "S" end
  for id in msg:gmatch("item:(%d+)") do
    local candidates = BM.Store:OwnListingsForItem(tonumber(id)) -- oldest first
    if #candidates > 0 then
      local sided = {}
      for _, l in ipairs(candidates) do
        if not wantSide or l.side == wantSide then sided[#sided + 1] = l end
      end
      if #sided == 0 then sided = candidates end
      for _, l in ipairs(sided) do
        if msg:find(U.MoneyPlain(l.price) .. " each", 1, true) then return l end
      end
      return sided[1]
    end
  end
  -- Enchant requests have no item: match the enchant's spell link.
  for _, pattern in ipairs({ "spell:(%d+)", "enchant:(%d+)" }) do
    for id in msg:gmatch(pattern) do
      id = tonumber(id)
      for _, l in ipairs(BM.Store:ListingsFor(BM:Me())) do
        if l.itemID == 0 and BM.Store:RecipeSpell(l) == id then return l end
      end
    end
  end
  return nil
end

-- Record that `name` contacted us about listing l. Returns the entry and
-- whether this is the first time they asked about it.
function Inq:Add(l, name, msg)
  local all = DB()
  local list = all[l.n]
  if not list then list = {} all[l.n] = list end
  local now = U.Now()
  -- msg nil: contact through the addon (a delivery request), not a whisper.
  for _, e in ipairs(list) do
    if e.name == name then
      e.last, e.hidden = now, nil
      if msg then e.times, e.msg = (e.times or 1) + 1, msg:sub(1, MSG_MAX) end
      return e, false
    end
  end
  local e = { name = name, first = now, last = now, times = msg and 1 or 0, msg = msg and msg:sub(1, MSG_MAX) or "" }
  list[#list + 1] = e
  while #list > MAX_PER_LISTING do table.remove(list, 1) end
  return e, true
end

-- Players who contacted us about listing l, oldest first.
function Inq:List(l)
  return (l and DB()[l.n]) or {}
end

-- Contacts not dismissed in Negotiations.
function Inq:Count(l)
  local n = 0
  for _, e in ipairs(self:List(l)) do if not e.hidden then n = n + 1 end end
  return n
end

-- Forget contacts for listings that are gone.
function Inq:Prune()
  local live = {}
  for _, l in ipairs(BM.Store:ListingsFor(BM:Me())) do live[l.n] = true end
  local all = DB()
  for n in pairs(all) do
    if not live[n] then all[n] = nil end
  end
end

function Inq:OnWhisper(msg, sender)
  local name = BM.NormalizeName(sender)
  if not name or name == BM:Me() then return end
  local l = self:MatchListing(msg)
  if not l then return end
  local _, isNew = self:Add(l, name, msg)
  if isNew then
    local n = self:Count(l)
    BM:Print(string.format("%s contacted you about your %s %s x%d. %s",
      name, l.side == "B" and "request for" or "listing of", BM.Store:ItemLabel(l), l.count,
      n == 1 and "See it under the listing in My Listings." or (n .. " players have asked so far; see them in My Listings.")))
  end
  BM:Fire("INQUIRY", l, name)
end

function Inq:Init()
  DB()
  self:Prune()
  BM:RegisterEvent("CHAT_MSG_WHISPER", function(_, msg, sender)
    Inq:OnWhisper(msg, sender)
  end)
  -- Our whispers to a contact count as their "last message" too.
  BM:RegisterEvent("CHAT_MSG_WHISPER_INFORM", function(_, _, target)
    local name = BM.NormalizeName(target)
    if not name then return end
    for _, list in pairs(DB()) do
      for _, e in ipairs(list) do if e.name == name then e.lastOut = U.Now() end end
    end
  end)
  BM:On("LISTING_CHANGED", function(l)
    if l.deleted and l.seller == BM:Me() then DB()[l.n] = nil end
  end)
end
