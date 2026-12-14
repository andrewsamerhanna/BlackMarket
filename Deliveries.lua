-- Black Market: the buyer's side of a deal, shown in the Deliveries tab.
--
-- Clicking Contact on someone's listing starts a delivery entry. It tracks:
-- the listing's state (for sale, pending, sold or removed), the last whisper
-- either way, and a delivery request (mail or direct trade, with details
-- such as where to meet) that the other player accepts or declines.
--
-- Wire (addon whispers; older clients ignore unknown types):
--   V n method details   buyer -> lister: delivery request for listing n
--                        (method "M" mail, "T" direct trade)
--   W n answer           lister -> buyer: "R" received, "A" accepted, "D" declined
-- A request is resent every few minutes while the other player is online
-- until they confirm it arrived.
--
-- Stored per character in BlackMarketDB.deliveries[listing key].
local _, BM = ...
local U = BM.Util
local Del = {}
BM.Deliveries = Del

Del.DETAILS_MAX = 120
local RESEND_S = 120

local function DB()
  BM.db.deliveries = BM.db.deliveries or {}
  return BM.db.deliveries
end

local function Send(t, ...) return U.Pack(t, BM.PROTOCOL, ...) end

local function Changed() BM:Fire("DELIVERIES_CHANGED") end

-- Called by the Contact button.
function Del:Track(l)
  local all = DB()
  local d = all[l.key]
  local now = U.Now()
  if not d then
    d = { key = l.key, seller = l.seller, n = l.n, contacted = now }
    all[l.key] = d
  end
  d.itemID, d.count, d.price, d.side = l.itemID, l.count, l.price, l.side
  d.kind, d.extra = l.kind, l.extra -- craft requests: the recipe, for labels after the listing is gone
  d.lastMsg = now
  d.done = nil
  Changed()
  return d
end

-- Open deliveries, most recent contact first.
function Del:List()
  local out = {}
  for _, d in pairs(DB()) do
    if not d.done then out[#out + 1] = d end
  end
  table.sort(out, function(a, b) return (a.contacted or 0) > (b.contacted or 0) end)
  return out
end

function Del:Get(key) return DB()[key] end

-- The listing as we hold it now, or nil.
function Del:Listing(d)
  local s = BM.Store:GetSeller(d.seller)
  return s and s.listings[d.n]
end

-- "For sale", "Pending", "Sold or taken down", ...
function Del:ListingStatus(d)
  local l = self:Listing(d)
  if not l then return "Unknown" end
  if l.deleted then return d.side == "B" and "Filled or taken down" or "Sold or taken down" end
  if BM.Store:IsPending(l) then return "Pending" end
  return d.side == "B" and "Requested" or "For sale"
end

local METHOD = { M = "mail", T = "direct trade" }
Del.METHOD = METHOD

-- Where the deal stands, in words.
function Del:Progress(d)
  if d.traded then return "Traded " .. U.Age(d.traded) .. " ago" end
  if not d.method then return "Contacted" end
  local m = METHOD[d.method]
  if d.answer == "A" then return "Accepted: " .. m end
  if d.answer == "D" then return "Declined: " .. m end
  if d.acked then return "Asked for " .. m .. ", waiting for an answer" end
  return "Asked for " .. m .. ", not delivered yet"
end

function Del:SendRequest(d)
  d.sentAt = U.Now()
  BM.Comm:Whisper(d.seller, Send("V", d.n, d.method, d.details or ""), 1)
end

-- Ask the other player for mail delivery ("M") or a direct trade ("T").
function Del:Request(key, method, details)
  local d = DB()[key]
  if not d or not METHOD[method] then return false end
  details = (details or ""):gsub("[\r\n|]", " "):sub(1, self.DETAILS_MAX)
  d.method, d.details, d.requestedAt = method, details, U.Now()
  d.acked, d.answer = nil, nil
  self:SendRequest(d)
  Changed()
  return true
end

-- Hide a finished deal.
function Del:Close(key)
  local d = DB()[key]
  if d then d.done = U.Now() Changed() end
end

----------------------------------------------------------------------
-- Incoming
----------------------------------------------------------------------
-- W from the lister.
function Del:OnAnswer(sender, n, answer)
  local d = DB()[sender .. "#" .. tostring(n)]
  if not d then return end
  d.acked = true
  if answer == "A" or answer == "D" then
    d.answer, d.answeredAt = answer, U.Now()
    BM:Print(string.format("%s %s your request for %s of %s.", sender, answer == "A" and "accepted" or "declined",
      METHOD[d.method] or "delivery", BM.Store:ItemLabel(d)))
  end
  d.lastMsg = U.Now()
  Changed()
end

local function Touch(name)
  name = BM.NormalizeName(name)
  if not name then return end
  local changed = false
  for _, d in pairs(DB()) do
    if d.seller == name and not d.done then d.lastMsg = U.Now() changed = true end
  end
  if changed then Changed() end
end

-- A completed trade with the other player.
function Del:OnTraded(partner)
  if not partner then return end
  for _, d in pairs(DB()) do
    if d.seller == partner and not d.done then d.traded = U.Now() end
  end
  -- Our own listings' contacts too (only listings of items we just traded
  -- would be exact; marking every open contact with this player is close enough).
  for _, list in pairs(BM.db.inquiries or {}) do
    for _, e in ipairs(list) do if e.name == partner then e.traded = U.Now() end end
  end
  Changed()
end

function Del:Init()
  DB()
  BM:RegisterEvent("CHAT_MSG_WHISPER", function(_, _, sender) Touch(sender) end)
  BM:RegisterEvent("CHAT_MSG_WHISPER_INFORM", function(_, _, target) Touch(target) end)
  -- Resend undelivered requests while the other player is online.
  C_Timer.NewTicker(60, function()
    local now = U.Now()
    for _, d in pairs(DB()) do
      if d.method and not d.acked and not d.done and now - (d.sentAt or 0) >= RESEND_S then
        local st = BM.Presence:Status(d.seller)
        if st == "online" or st == "afk" then Del:SendRequest(d) end
      end
    end
  end)
end

----------------------------------------------------------------------
-- The lister's side: requests arrive on the listing's contact entry
-- (Inquiries), where the lister accepts or declines.
----------------------------------------------------------------------
function Del:OnRequest(sender, n, method, details)
  n = U.ToInt(n)
  if not n or not METHOD[method] then return end
  local s = BM.Store:GetSeller(BM:Me())
  local l = s and s.listings[n]
  if not l or l.deleted then return end
  local e = BM.Inquiries:Add(l, sender, nil)
  local isNew = not (e.delivery and e.delivery.method == method and e.delivery.details == details)
  e.delivery = e.delivery or {}
  if isNew then
    e.delivery.method, e.delivery.details, e.delivery.at, e.delivery.answer = method, (details or ""):sub(1, self.DETAILS_MAX), U.Now(), nil
    BM:Print(string.format("%s asks for %s of your %s %s x%d%s. Answer in My Listings.", sender, METHOD[method],
      l.side == "B" and "request for" or "listing of", BM.Store:ItemLabel(l), l.count,
      (details and details ~= "") and (": " .. details) or ""))
  end
  BM.Comm:Whisper(sender, Send("W", n, e.delivery.answer or "R"), 1)
  BM:Fire("INQUIRY", l, sender)
end

-- Accept ("A") or decline ("D") a contact's delivery request.
function Del:Answer(l, name, answer)
  for _, e in ipairs(BM.Inquiries:List(l)) do
    if e.name == name and e.delivery then
      e.delivery.answer = answer
      BM.Comm:Whisper(name, Send("W", l.n, answer), 1)
      BM:Fire("INQUIRY", l, name)
      return true
    end
  end
  return false
end
