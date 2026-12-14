-- Black Market: one view of every deal in progress, from either side.
--
-- A negotiation is one listing plus one other player. It's stored where it
-- started:
--   * on our own listing, as a contact entry (Inquiries), when someone
--     whispered or sent a request about it;
--   * on someone else's listing, as a deal record (Deliveries), when we
--     clicked Contact.
-- This module joins the two into the same shape, works out whether we're
-- the seller or the buyer, and carries price offers in both directions.
--
-- Our role: our sale or their request = seller; our request or their sale =
-- buyer.
--
-- Wire (addon whisper; older clients ignore it):
--   O lister n action price   action "O" offer, "R" received, "A" accept, "D" decline,
--                             "M" the seller mailed the items (MailDelivery.lua)
-- An offer we made is resent every few minutes while the other player is
-- online until they confirm it arrived.
local _, BM = ...
local U = BM.Util
local Neg = {}
BM.Negotiations = Neg

local RESEND_S = 120
local function Send(t, ...) return U.Pack(t, BM.PROTOCOL, ...) end
local function Changed() BM:Fire("DELIVERIES_CHANGED") end

function Neg:Role(l, mine)
  if mine then return l.side == "S" and "seller" or "buyer" end
  return l.side == "S" and "buyer" or "seller"
end

local function Make(l, mine, other, rec)
  return { l = l, mine = mine, other = other, rec = rec, lister = l.seller, n = l.n,
    id = l.seller .. "#" .. l.n .. "|" .. other }
end

-- Groups for one role ("seller" or "buyer"): { l, mine, items = { negotiation, ... } }.
-- Our own listings come first (all of them, so each listing shows even with
-- nobody asking yet), then deals we started on other players' listings.
function Neg:Groups(role)
  local out = {}
  local own = BM.Store:ListingsFor(BM:Me())
  table.sort(own, function(a, b) return a.created < b.created end)
  for _, l in ipairs(own) do
    if self:Role(l, true) == role then
      local g = { l = l, mine = true, items = {} }
      for _, e in ipairs(BM.Inquiries:List(l)) do
        if not e.hidden then g.items[#g.items + 1] = Make(l, true, e.name, e) end
      end
      out[#out + 1] = g
    end
  end
  for _, d in ipairs(BM.Deliveries:List()) do
    local l = BM.Deliveries:Listing(d) or d -- the record keeps a copy if the listing is gone
    if self:Role(l, false) == role then
      out[#out + 1] = { l = l, mine = false, items = { Make(l, false, d.seller, d) } }
    end
  end
  return out
end

-- How many negotiations wait for us to answer (delivery request or offer).
function Neg:WaitingCount(role)
  local n = 0
  for _, g in ipairs(self:Groups(role)) do
    for _, x in ipairs(g.items) do if self:NeedsAnswer(x) then n = n + 1 end end
  end
  return n
end

function Neg:Find(lister, n, other)
  local id = lister .. "#" .. n .. "|" .. other
  for _, role in ipairs({ "seller", "buyer" }) do
    for _, g in ipairs(self:Groups(role)) do
      for _, x in ipairs(g.items) do if x.id == id then return x end end
    end
  end
end

----------------------------------------------------------------------
-- Reading a negotiation
----------------------------------------------------------------------
-- method ("M"/"T"), details, answer ("A"/"D"/nil), fromMe (we asked).
function Neg:Delivery(x)
  local r = x.rec
  if x.mine then
    local d = r.delivery
    if not d or not d.method then return nil end
    return d.method, d.details, d.answer, false
  end
  if not r.method then return nil end
  return r.method, r.details, r.answer, true
end

function Neg:DeliveryText(x)
  local method, details, answer, fromMe = self:Delivery(x)
  if not method then return "-" end
  local m = BM.Deliveries.METHOD[method]
  m = m:sub(1, 1):upper() .. m:sub(2)
  if answer == "A" then return "|cff40ff40" .. m .. " (agreed)|r" end
  if answer == "D" then return "|cffff4040" .. m .. " (declined)|r" end
  if fromMe then return m .. " (asked)" end
  return "|cffffd000" .. m .. " requested|r"
end

-- The offer on the table: { price, by = "me"/"them", status = "open"/"A"/"D" } or nil.
function Neg:Offer(x) return x.rec.offer end

function Neg:PriceText(x)
  local o = x.rec.offer
  if not o then return "-" end
  local p = U.Money(o.price)
  if o.status == "A" then return "|cff40ff40Agreed " .. p .. "|r" end
  if o.status == "D" then return "|cffff4040" .. (o.by == "me" and "You offered " or "They offered ") .. p .. ", declined|r" end
  if o.by == "me" then return "You offered " .. p .. (o.acked and "" or " (not delivered yet)") end
  return "|cffffd000They offer " .. p .. "|r"
end

function Neg:NeedsAnswer(x)
  local o = x.rec.offer
  if o and o.by == "them" and o.status == "open" then return true end
  local method, _, answer, fromMe = self:Delivery(x)
  return method ~= nil and not fromMe and not answer
end

function Neg:LastMessage(x)
  local r = x.rec
  if x.mine then return math.max(r.last or 0, r.lastOut or 0) end
  return r.lastMsg
end

function Neg:Progress(x)
  local r = x.rec
  if r.traded then return "Traded " .. U.Age(r.traded) .. " ago" end
  if r.mailed then return "|cff40ff40Mailed " .. U.Age(r.mailed) .. " ago|r" end
  if self:NeedsAnswer(x) then return "|cffffd000Your answer|r" end
  local o = r.offer
  if o and o.status == "A" then return "Price agreed" end
  if (o and o.status == "open") or self:Delivery(x) then return "Negotiating" end
  return "Contacted"
end

-- "For sale", "Pending", "Sold or taken down", ...
function Neg:ListingStatus(l)
  local live = BM.Store:GetSeller(l.seller or "")
  live = live and live.listings[l.n]
  if not live then return "Unknown" end
  if live.deleted then return l.side == "B" and "Filled or taken down" or "Sold or taken down" end
  if BM.Store:IsPending(live) then return "Pending" end
  return l.side == "B" and "Requested" or "For sale"
end

----------------------------------------------------------------------
-- Actions
----------------------------------------------------------------------
local function SendOffer(x, action, price)
  BM.Comm:Whisper(x.other, Send("O", x.lister, x.n, action, price or 0), 1)
end

-- Offer a price per item (either side; a new offer replaces the last one).
function Neg:MakeOffer(x, price)
  price = math.floor(tonumber(price) or 0)
  if price < 1 then return false end
  x.rec.offer = { price = price, by = "me", status = "open", at = U.Now(), sentAt = U.Now() }
  SendOffer(x, "O", price)
  Changed()
  return true
end

-- Accept ("A") or decline ("D") their open offer.
function Neg:AnswerOffer(x, answer)
  local o = x.rec.offer
  if not o or o.by ~= "them" or o.status ~= "open" then return false end
  o.status, o.answeredAt = answer, U.Now()
  SendOffer(x, answer, o.price)
  Changed()
  return true
end

-- Accept or decline their delivery request (we're the lister).
function Neg:AnswerDelivery(x, answer)
  if not x.mine then return false end
  return BM.Deliveries:Answer(x.l, x.other, answer)
end

-- Tell the buyer we mailed their items.
function Neg:NotifyMailed(x)
  SendOffer(x, "M", 0)
end

-- Remove from the list (doesn't tell the other player).
function Neg:Dismiss(x)
  if x.mine then x.rec.hidden = true else BM.Deliveries:Close(x.rec.key) end
  Changed()
end

----------------------------------------------------------------------
-- Incoming
----------------------------------------------------------------------
function Neg:OnOffer(sender, lister, n, action, price)
  lister, n, price = BM.NormalizeName(lister), U.ToInt(n), U.ToInt(price, 0)
  if not lister or not n then return end
  local rec, l
  if lister == BM:Me() then
    local s = BM.Store:GetSeller(lister)
    l = s and s.listings[n]
    if not l or l.deleted then return end
    rec = BM.Inquiries:Add(l, sender, nil)
    rec.hidden = nil
  elseif lister == sender then
    rec = BM.Deliveries:Get(lister .. "#" .. n)
    if not rec then return end
    l = BM.Deliveries:Listing(rec) or rec
  else
    return
  end
  local label = BM.Store:ItemLabel(l)
  if action == "M" then
    rec.mailed = U.Now()
    BM:Print(string.format("%s mailed you %s. Mail with items takes up to an hour to arrive.", sender, label))
  elseif action == "O" then
    if price < 1 then return end
    rec.offer = { price = price, by = "them", status = "open", at = U.Now() }
    SendOffer({ other = sender, lister = lister, n = n }, "R", price)
    BM:Print(string.format("%s offers %s each for %s. Answer in Negotiations.", sender, U.Money(price), label))
  elseif rec.offer and rec.offer.by == "me" and rec.offer.price == price then
    rec.offer.acked = true
    if action == "A" or action == "D" then
      rec.offer.status = action
      BM:Print(string.format("%s %s your offer of %s each for %s.", sender,
        action == "A" and "accepted" or "declined", U.Money(price), label))
    end
  end
  if lister == BM:Me() then BM:Fire("INQUIRY", l, sender) end
  Changed()
end

function Neg:Init()
  C_Timer.NewTicker(60, function()
    local now = U.Now()
    for _, role in ipairs({ "seller", "buyer" }) do
      for _, g in ipairs(Neg:Groups(role)) do
        for _, x in ipairs(g.items) do
          local o = x.rec.offer
          if o and o.by == "me" and o.status == "open" and not o.acked and now - (o.sentAt or 0) >= RESEND_S then
            local st = BM.Presence:Status(x.other)
            if st == "online" or st == "afk" then
              o.sentAt = now
              SendOffer(x, "O", o.price)
            end
          end
        end
      end
    end
  end)
end
