-- Black Market: gossip protocol. Keeps every client's cache converging
-- without a server, and lets listings outlive their seller's session.
--
-- Messages (fields joined by "^", field 2 is the protocol version):
--   H seller seq           hello from a seller: "my listings are at seq"     broadcast
--   L <listing fields>     one listing (or tombstone)                       broadcast or whisper
--   D digest               16 bucket hashes of everything we hold           broadcast
--   Q bucket               "list the sellers you hold in this bucket"       whisper
--   B bucket name seq ...  reply to Q                                       whisper
--   R seller have          "send me this seller's listings with seq > have" whisper
--   E seller seq full n    end of an R reply; full=1 means replace          whisper or broadcast
--   Y seller seq           to a seller: "I hold you at a higher seq"        whisper
--   A flag                 presence: 1 AFK, 0 here, 2 logging out          broadcast
--   V n method details     delivery request to a lister (M mail, T trade)  whisper
--   W n answer             lister's reply: R received, A accept, D decline  whisper
--   O lister n action price price offer: O offer, R received, A/D answer   whisper
--
-- Flow: owners broadcast each change once. Peers compare digests every few
-- minutes (with suppression so a busy channel isn't flooded), then pull only
-- the sellers that differ, by whisper, from whoever has newer data.
local _, BM = ...
local U = BM.Util
local Sync = {}
BM.Sync = Sync

local REPLY_COALESCE = 2.5       -- seconds to collect R requests before answering
local REPLY_BROADCAST_MIN = 3    -- answer on the channel when this many asked at once
local DIGEST_MIN, DIGEST_MAX = 180, 480
local MAX_PULLS_PER_ROUND = 25

local pendingReplies = {}   -- [seller] = { requesters = {name=have}, timer }
local pendingPulls = {}     -- [seller] = true while an R is scheduled or in flight
local incoming = {}         -- [sender|seller] = { keep = {[n]=true}, count, time }
local lastAnswered = {}     -- [requester|seller] = time
local lastQuery = 0
local digestReplyTo = {}    -- [peer] = time, for whisper digests
local nextDigestAt = 0
local lastSameDigest = 0
local warnedNewer = false
local lastYTo = {}          -- [owner] = time we last told them they're behind
local bumping = false

local function Me() return BM:Me() end
local function Send(t, ...) return U.Pack(t, BM.PROTOCOL, ...) end

----------------------------------------------------------------------
-- Outgoing
----------------------------------------------------------------------
function Sync:ListingBody(l)
  return "L^" .. BM.PROTOCOL .. "^" .. U.PackList(BM.Store:ToWire(l))
end

function Sync:BroadcastHello(force)
  local me = Me()
  local seq = BM.Store:SellerSeq(me)
  local body = Send("H", me, seq)
  BM.Comm:Broadcast(body, 1)
  if not BM.Comm:ChannelUsable() then
    for _, peer in ipairs(BM.Comm:RecentPeers(7 * 86400, 5)) do
      BM.Comm:Whisper(peer, body, 2)
    end
  end
end

function Sync:BroadcastDigest(force)
  local now = GetTime()
  if not force and now - lastSameDigest < DIGEST_MIN / 2 then
    BM:Debug("digest suppressed, a peer just sent the same one")
    return
  end
  local body = Send("D", BM.Store:Digest())
  BM.Comm:Broadcast(body, 2)
  if not BM.Comm:ChannelUsable() then
    local peers = BM.Comm:RecentPeers(3 * 86400, 10)
    for i = 1, math.min(2, #peers) do
      BM.Comm:Whisper(peers[math.random(#peers)], body, 2)
    end
  end
end

-- A peer holds a higher seq for us than we do (we lost SavedVariables or
-- someone forged one). Jump past it, re-stamp our real listings, and say
-- hello so everyone pulls a full snapshot from us. Debounced.
function Sync:OwnSeqBehind(seq)
  BM.Store:BumpOwnSeqPast(seq)
  if bumping then return end
  bumping = true
  C_Timer.After(2, function()
    bumping = false
    Sync:BroadcastHello()
  end)
end

-- Owner just changed a listing: push it to everyone right away.
function Sync:OnOwnChange(l)
  BM.Comm:Broadcast(self:ListingBody(l), 1)
end

local function SchedulePull(seller, from, targetSeq)
  if pendingPulls[seller] or seller == Me() then return end
  pendingPulls[seller] = true
  C_Timer.After(0.5 + math.random() * 3.5, function()
    local have = BM.Store:SellerSeq(seller)
    if have >= targetSeq then
      pendingPulls[seller] = nil -- someone's broadcast already brought us up to date
      return
    end
    BM.Comm:Whisper(from, Send("R", seller, have), 1)
    C_Timer.After(45, function() pendingPulls[seller] = nil end)
  end)
end

local function Answer(seller)
  local p = pendingReplies[seller]
  pendingReplies[seller] = nil
  if not p then return end
  local minHave, n = math.huge, 0
  for _, have in pairs(p.requesters) do
    n = n + 1
    if have < minHave then minHave = have end
  end
  local useChannel = n >= REPLY_BROADCAST_MIN and BM.Comm:ChannelUsable()
  local function Ship(dist, target, have)
    local list, full, seq = BM.Store:Delta(seller, have)
    for _, l in ipairs(list) do
      BM.Comm:Send(dist, target, Sync:ListingBody(l), 2)
    end
    BM.Comm:Send(dist, target, Send("E", seller, seq, full and 1 or 0, #list), 2)
  end
  if useChannel then
    Ship("CHANNEL", nil, minHave)
  else
    for who, have in pairs(p.requesters) do Ship("WHISPER", who, have) end
  end
end

----------------------------------------------------------------------
-- Incoming
----------------------------------------------------------------------
local handlers = {}

handlers.H = function(f, dist, sender)
  local seller, seq = BM.NormalizeName(f[3]), U.ToInt(f[4], 0)
  if seller ~= sender then return end
  BM.Presence:OnHello(sender)
  local s = BM.Store:GetSeller(seller, true)
  s.lastSeen = U.Now()
  local mine = s.seq
  if seq > mine then
    SchedulePull(seller, sender, seq)
  elseif mine > seq then
    BM.Comm:Whisper(sender, Send("Y", seller, mine), 2)
  end
end

handlers.Y = function(f, dist, sender)
  local seller, seq = BM.NormalizeName(f[3]), U.ToInt(f[4], 0)
  if seller ~= Me() then return end
  if seq >= BM.Store:SellerSeq(Me()) then
    BM:Debug(sender .. " holds us at seq " .. seq .. ", bumping past it")
    Sync:OwnSeqBehind(seq)
  end
end

handlers.L = function(f, dist, sender)
  local l = BM.Store:FromWire(f, 3)
  if not l then return end
  if l.seller == Me() then
    if sender ~= Me() and l.seq >= BM.Store:SellerSeq(Me()) then Sync:OwnSeqBehind(l.seq) end
    return
  end
  local key = sender .. "|" .. l.seller
  local batch = incoming[key]
  if not batch then
    batch = { keep = {}, count = 0 }
    incoming[key] = batch
  end
  if not batch.keep[l.n] then
    batch.keep[l.n] = true
    batch.count = batch.count + 1
  end
  batch.time = GetTime()
  BM.Store:Apply(l, sender)
  if sender == l.seller then
    local held = BM.Store:SellerSeq(l.seller)
    if held > l.seq and (not lastYTo[sender] or GetTime() - lastYTo[sender] > 30) then
      -- The owner is behind our copy of them (lost SavedVariables?). Tell them.
      lastYTo[sender] = GetTime()
      BM.Comm:Whisper(sender, Send("Y", l.seller, held), 2)
    end
  end
end

handlers.E = function(f, dist, sender)
  local seller, seq = BM.NormalizeName(f[3]), U.ToInt(f[4], 0)
  local full, n = f[5] == "1", U.ToInt(f[6], -1)
  if not seller then return end
  local key = sender .. "|" .. seller
  local batch = incoming[key]
  incoming[key] = nil
  pendingPulls[seller] = nil
  if full and seq >= BM.Store:SellerSeq(seller) then
    local got = batch and batch.count or 0
    if got == n then
      BM.Store:ApplyFull(seller, seq, batch and batch.keep or {})
    else
      BM:Debug("incomplete snapshot of " .. seller .. " from " .. sender .. " (" .. got .. "/" .. n .. ")")
    end
  end
end

handlers.R = function(f, dist, sender)
  if dist ~= "WHISPER" then return end
  local seller, have = BM.NormalizeName(f[3]), U.ToInt(f[4], 0)
  if not seller or BM.Store:SellerSeq(seller) <= have then return end
  local k = sender .. "|" .. seller
  if lastAnswered[k] and GetTime() - lastAnswered[k] < 30 then return end
  lastAnswered[k] = GetTime()
  local p = pendingReplies[seller]
  if not p then
    p = { requesters = {} }
    pendingReplies[seller] = p
    C_Timer.After(REPLY_COALESCE, function() Answer(seller) end)
  end
  p.requesters[sender] = have
end

handlers.D = function(f, dist, sender)
  local theirs = f[3] or ""
  local mine = BM.Store:Digest()
  if theirs == mine then
    lastSameDigest = GetTime()
    return
  end
  if #theirs ~= #mine then return end
  -- Pull from them: ask about up to two differing buckets.
  if GetTime() - lastQuery > 20 then
    lastQuery = GetTime()
    local asked = 0
    for b = 0, BM.Store.BUCKETS - 1 do
      local i = b * 8 + 1
      if theirs:sub(i, i + 7) ~= mine:sub(i, i + 7) and theirs:sub(i, i + 7) ~= "00000000" then
        BM.Comm:Whisper(sender, Send("Q", b), 2)
        asked = asked + 1
        if asked >= 2 then break end
      end
    end
  end
  -- A whispered digest gets ours back so they can pull from us too.
  if dist == "WHISPER" and (not digestReplyTo[sender] or GetTime() - digestReplyTo[sender] > 60) then
    digestReplyTo[sender] = GetTime()
    BM.Comm:Whisper(sender, Send("D", mine), 2)
  end
end

handlers.Q = function(f, dist, sender)
  if dist ~= "WHISPER" then return end
  local b = U.ToInt(f[3])
  if not b or b < 0 or b >= BM.Store.BUCKETS then return end
  local fields = { "B", BM.PROTOCOL, b }
  for _, e in ipairs(BM.Store:BucketEntries(b)) do
    fields[#fields + 1] = e[1]
    fields[#fields + 1] = e[2]
  end
  BM.Comm:Whisper(sender, U.PackList(fields), 2)
end

handlers.B = function(f, dist, sender)
  local pulls = 0
  for i = 4, #f - 1, 2 do
    local seller, seq = BM.NormalizeName(f[i]), U.ToInt(f[i + 1], 0)
    if seller == Me() and seq >= BM.Store:SellerSeq(Me()) and seq > 0 then
      Sync:OwnSeqBehind(seq)
    elseif seller and seller ~= Me() and seq > BM.Store:SellerSeq(seller) then
      SchedulePull(seller, sender, seq)
      pulls = pulls + 1
      if pulls >= MAX_PULLS_PER_ROUND then break end
    end
  end
end

-- Presence: "A^v^flag", 1 = AFK, 0 = here, 2 = logging out (see Presence.lua).
handlers.A = function(f, dist, sender)
  BM.Presence:OnAway(sender, f[3])
end

-- Deliveries (see Deliveries.lua): request and answer, by whisper.
handlers.V = function(f, dist, sender)
  if dist ~= "WHISPER" then return end
  BM.Deliveries:OnRequest(sender, f[3], f[4], f[5])
end
handlers.O = function(f, dist, sender)
  if dist ~= "WHISPER" then return end
  BM.Negotiations:OnOffer(sender, f[3], f[4], f[5], f[6])
end
handlers.W = function(f, dist, sender)
  if dist ~= "WHISPER" then return end
  BM.Deliveries:OnAnswer(sender, U.ToInt(f[3]), f[4])
end

function Sync:OnMessage(body, dist, sender)
  local f = U.Unpack(body)
  local t, v = f[1], U.ToInt(f[2], 0)
  if v > BM.PROTOCOL then
    if not warnedNewer then
      warnedNewer = true
      BM:Print("A newer version of Black Market is in use by other players. Please update.")
    end
    return
  end
  local h = handlers[t]
  if h then h(f, dist, sender) end
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------
function Sync:Init()
  BM:On("LISTING_CHANGED", function(l, _, sender)
    if l.seller == Me() and sender == Me() then Sync:OnOwnChange(l) end
  end)
  -- Wait for the channel probe, then announce ourselves and compare digests.
  C_Timer.After(20, function() Sync:BroadcastHello() end)
  C_Timer.After(30, function() Sync:BroadcastDigest(true) end)
  nextDigestAt = GetTime() + DIGEST_MIN + math.random() * (DIGEST_MAX - DIGEST_MIN)
  C_Timer.NewTicker(15, function()
    local now = GetTime()
    if now >= nextDigestAt and BM.Comm:RecentPeerCount(900) > 0 then
      nextDigestAt = now + DIGEST_MIN + math.random() * (DIGEST_MAX - DIGEST_MIN)
      Sync:BroadcastDigest()
    end
    for k, b in pairs(incoming) do
      if now - (b.time or 0) > 90 then incoming[k] = nil end
    end
  end)
  C_Timer.NewTicker(3600, function() BM.Store:Prune() end)
end
