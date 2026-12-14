-- Black Market: transport. Chunking, reassembly, throttling, and the hidden
-- sync channel with fallbacks.
--
-- WoW Forever notes (checked Dec 2026, patch 1.60.1, interface 16001):
--  * Addon messages over custom channels were refused at launch and were
--    re-enabled in Live Update 1, but channels have a player cap and the
--    server limits how many messages a channel accepts. So we treat the
--    channel as a best-effort gossip bus: small, jittered, backed off on any
--    refusal. Bulk data always goes by WHISPER.
--  * We probe the channel by listening for our own message to echo back. If
--    it doesn't, we fall back to GUILD plus whispers to recently seen peers.
--  * Trial accounts can't send addon messages at all.
local _, BM = ...
local U = BM.Util
local Comm = {}
BM.Comm = Comm

Comm.PREFIX = "BlkMkt"
local MAX_MSG = 255
local CHUNK = 250          -- payload per message after the 3-byte frame header
local CPS, BURST = 800, 2400
local CHANNEL_MIN_GAP = 1.0   -- seconds between our channel sends; whispers are not paced by this
-- Short and jittered: the channel limit is shared, so a refusal usually means
-- a burst from everyone, not that we're blocked. Long backoffs left players
-- deaf to the channel for up to 15 minutes in the load test.
local CHANNEL_BACKOFF_MIN, CHANNEL_BACKOFF_MAX = 10, 120
local PROBE_TIMEOUT = 12
local REASSEMBLY_TIMEOUT = 30

local queues = { {}, {} }  -- [1] urgent (own changes, replies), [2] bulk (relays, gossip)
local held = {}            -- our own channel frames waiting out a refusal backoff
local tokens, lastRefill = BURST, 0
local channelNextOK, channelBackoff = 0, 0  -- refusal backoff: channel frames are dropped until then
local channelGapUntil = 0                  -- pacing: channel frames wait until then
local msgCounter = 0
local partial = {}         -- [sender .. dist .. id] = { parts, time }
local ticker

Comm.channelState = "off"  -- off | joining | probing | ok | blocked
Comm.channelName = nil
local channelCandidates = {}
local probeNonce

local Result = Enum and Enum.SendAddonMessageResult

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------
local function GetTime_() return GetTime() end

local function IsSuccess(ok, res)
  if not ok then return false end
  if res == nil or res == true then return true end
  if Result and Result.Success ~= nil then return res == Result.Success end
  return res == 0
end

local function IsThrottle(res)
  if not Result then return false end
  return res == Result.AddonMessageThrottle or res == Result.ChannelThrottle
end

local function InLockdown()
  return C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown()
end

function Comm:ChannelId()
  if not self.channelName then return 0 end
  local id = GetChannelName(self.channelName)
  return id or 0
end

function Comm:ChannelJoined()
  return self.channelState == "ok" and self:ChannelId() > 0
end

function Comm:ChannelUsable()
  return self.channelState == "ok" and GetTime_() >= channelNextOK and self:ChannelId() > 0
end

function Comm:StatusText()
  local s = self.channelState
  if s == "ok" and GetTime_() < channelNextOK then s = "ok (backing off)" end
  return "channel " .. (self.channelName or "-") .. " " .. s
end

function Comm:NotePeer(name)
  if name and name ~= BM:Me() then BM.db.peers[name] = U.Now() end
end

function Comm:RecentPeers(maxAge, limit)
  local now, out = U.Now(), {}
  for name, t in pairs(BM.db.peers) do
    if now - t <= maxAge then out[#out + 1] = { name, t } end
  end
  table.sort(out, function(a, b) return a[2] > b[2] end)
  local names = {}
  for i = 1, math.min(#out, limit or #out) do names[i] = out[i][1] end
  return names
end

function Comm:RecentPeerCount(maxAge)
  return #self:RecentPeers(maxAge or 3600)
end

----------------------------------------------------------------------
-- Sending
----------------------------------------------------------------------
local function StartPump()
  if ticker then return end
  ticker = C_Timer.NewTicker(0.1, function() Comm:Pump() end)
end

-- Queue a logical message. It is split into frames:
--   "S" .. body                      single frame
--   "F"/"M"/"L" .. id(2 hex) .. part  first / middle / last frame
function Comm:Send(dist, target, body, prio)
  if BM.isTrial then return false end
  prio = prio or 2
  if dist == "CHANNEL" then
    -- While backing off, only our own changes (prio 1) queue; they go out
    -- when the backoff ends.
    if not (self:ChannelUsable() or (prio == 1 and self:ChannelJoined())) then return false end
    target = nil
  end
  local q = queues[prio]
  if dist == "CHANNEL" and not self:ChannelUsable() then q = held end
  if #body + 1 <= MAX_MSG then
    q[#q + 1] = { dist = dist, target = target, text = "S" .. body }
  else
    msgCounter = (msgCounter + 1) % 256
    local id = string.format("%02x", msgCounter)
    local pos, n = 1, 0
    while pos <= #body do
      local part = body:sub(pos, pos + CHUNK - 1)
      pos = pos + CHUNK
      local tag = (n == 0) and "F" or (pos > #body and "L" or "M")
      q[#q + 1] = { dist = dist, target = target, text = tag .. id .. part }
      n = n + 1
    end
  end
  StartPump()
  return true
end

function Comm:Whisper(target, body, prio)
  return self:Send("WHISPER", target, body, prio)
end

-- Reach as many peers as we can with one small message.
function Comm:Broadcast(body, prio)
  self.lastBroadcast = GetTime_() -- Presence skips its heartbeat while we're talking anyway
  if self:ChannelUsable() or (prio == 1 and self:ChannelJoined()) then
    return self:Send("CHANNEL", nil, body, prio)
  end
  local sent = false
  if BM.db.settings.useGuild and IsInGuild and IsInGuild() then
    sent = self:Send("GUILD", nil, body, prio) or sent
  end
  return sent
end

local function Refill()
  local now = GetTime_()
  tokens = math.min(BURST, tokens + (now - lastRefill) * CPS)
  lastRefill = now
end

local function DropChannelFrames(q)
  for i = #q, 1, -1 do
    if q[i].dist == "CHANNEL" then table.remove(q, i) end
  end
end

function Comm:ChannelRefused(reason)
  channelBackoff = channelBackoff == 0 and CHANNEL_BACKOFF_MIN or math.min(channelBackoff * 2, CHANNEL_BACKOFF_MAX)
  channelNextOK = GetTime_() + channelBackoff * (0.5 + math.random())
  -- Gossip is re-sent later anyway. Our own changes (queue 1) wait for the
  -- backoff to end, or nobody hears them until the next digest round.
  DropChannelFrames(queues[2])
  for i = #queues[1], 1, -1 do -- set our own aside so whispers behind them aren't stuck
    if queues[1][i].dist == "CHANNEL" then table.insert(held, 1, table.remove(queues[1], i)) end
  end
  BM:Debug("channel refused (" .. tostring(reason) .. "), backing off " .. channelBackoff .. "s")
end

function Comm:Pump()
  if InLockdown() then return end
  Refill()
  if held[1] and GetTime_() >= channelNextOK then
    for i = #held, 1, -1 do table.insert(queues[1], 1, held[i]) end
    held = {}
  end
  for p = 1, #queues do
    local q = queues[p]
    while q[1] do
      local item = q[1]
      local cost = #item.text + 40
      if tokens < cost then return end
      if item.dist == "CHANNEL" then
        if GetTime_() < channelNextOK then
          DropChannelFrames(q) -- gossip is disposable; it will be re-sent later
          break
        end
        if GetTime_() < channelGapUntil then break end -- pace: wait, try the next queue
        item.channelId = self:ChannelId()
        if item.channelId == 0 then DropChannelFrames(q) break end
      end
      local target = item.dist == "CHANNEL" and item.channelId or item.target
      local ok, res = pcall(C_ChatInfo.SendAddonMessage, self.PREFIX, item.text, item.dist, target)
      if IsSuccess(ok, res) then
        table.remove(q, 1)
        tokens = tokens - cost
        if item.dist == "CHANNEL" then
          channelGapUntil = GetTime_() + CHANNEL_MIN_GAP
        end
      elseif item.dist == "CHANNEL" then
        self:ChannelRefused(res)
        break
      elseif IsThrottle(res) then
        tokens = 0
        return
      else
        item.tries = (item.tries or 0) + 1
        if item.tries >= 3 then table.remove(q, 1) end
        return
      end
    end
  end
  if not queues[1][1] and not queues[2][1] and not held[1] and ticker then
    ticker:Cancel()
    ticker = nil
  end
end

-- The server sometimes accepts a send and then refuses it with a system
-- message. Treat those as a channel refusal.
local REFUSAL_PATTERNS = {
  "not permitted in this channel",
  "messages that can be sent to this channel is limited",
}

----------------------------------------------------------------------
-- Receiving
----------------------------------------------------------------------
-- Self-probes: "P^nonce" on the channel, "I^nonce" on guild. Only we know
-- the nonce, so whoever it arrives "from" is how others see our name.
local function Deliver(body, dist, sender)
  local kind = body:sub(1, 2)
  if kind == "P^" or kind == "I^" then
    if body:sub(3) == tostring(probeNonce) then
      BM:SetWireName(sender)
      if kind == "P^" and dist == "CHANNEL" then
        Comm.probeEchoAt = GetTime_()
        Comm.channelState = "ok"
        channelBackoff = 0
        BM:Debug("channel probe echoed, channel sync on")
        BM:Fire("SYNC_STATE", "ok")
      end
    end
    return
  end
  if sender == BM:Me() then return end
  Comm:NotePeer(sender)
  BM.Sync:OnMessage(body, dist, sender)
end

local recentRaw = {}
function Comm:OnAddonMessage(prefix, text, dist, sender)
  if prefix ~= self.PREFIX then return end
  table.insert(recentRaw, 1, string.format("%s from '%s' %s", dist, tostring(sender), text:sub(1, 12)))
  recentRaw[7] = nil
  sender = BM.NormalizeName(sender)
  if not sender or #text < 1 then return end
  local tag = text:sub(1, 1)
  if tag == "S" then
    return Deliver(text:sub(2), dist, sender)
  end
  local id, part = text:sub(2, 3), text:sub(4)
  local key = sender .. dist .. id
  local now = GetTime_()
  if tag == "F" then
    partial[key] = { parts = { part }, time = now }
  elseif tag == "M" or tag == "L" then
    local p = partial[key]
    if not p then return end
    p.parts[#p.parts + 1] = part
    p.time = now
    if tag == "L" then
      partial[key] = nil
      Deliver(table.concat(p.parts), dist, sender)
    end
  end
  for k, p in pairs(partial) do
    if now - p.time > REASSEMBLY_TIMEOUT then partial[k] = nil end
  end
end

----------------------------------------------------------------------
-- Channel join and probe
----------------------------------------------------------------------
-- Addon messages never show in chat, so the only visible trace of the sync
-- channel is its join/leave notices. Filter those out. We don't touch the
-- chat frames themselves: calling Blizzard's chat functions from addon code
-- can taint them.
local filterAdded = false
local function HideChannelFromChat()
  if filterAdded then return end
  local add = ChatFrame_AddMessageEventFilter or (ChatFrameUtil and ChatFrameUtil.AddMessageEventFilter)
  if not add then return end
  filterAdded = true
  local function filter(_, _, ...)
    local base = select(9, ...)
    local name = select(4, ...)
    for _, ours in ipairs(channelCandidates) do
      if base == ours or (type(name) == "string" and name:find(ours, 1, true)) then return true end
    end
    return false
  end
  add("CHAT_MSG_CHANNEL_NOTICE", filter)
  add("CHAT_MSG_CHANNEL_NOTICE_USER", filter)
end

function Comm:Probe()
  if self:ChannelId() == 0 then
    self.channelState = "blocked"
    return
  end
  self.channelState = "probing"
  self.probeSentAt = GetTime_()
  local id = self:ChannelId()
  local ok, res = pcall(C_ChatInfo.SendAddonMessage, self.PREFIX, "SP^" .. probeNonce, "CHANNEL", id)
  self.probeResult = ok and tostring(res) or ("error: " .. tostring(res))
  if ok and IsThrottle(res) then
    -- A busy channel, not a blocked one: try again shortly.
    self.channelState = "joining"
    C_Timer.After(10 + math.random() * 20, function() Comm:Probe() end)
    return
  end
  if not IsSuccess(ok, res) then
    self.channelState = "blocked"
  end
  C_Timer.After(PROBE_TIMEOUT, function()
    if Comm.channelState == "probing" then
      Comm.channelState = "blocked"
      BM:Debug("channel probe got no echo, using guild and whispers")
      BM:Fire("SYNC_STATE", "blocked")
    end
  end)
end

function Comm:TryJoin(i)
  local name = channelCandidates[i]
  if not name then
    self.channelState = "blocked"
    BM:Fire("SYNC_STATE", "blocked")
    return
  end
  self.channelName = name
  self.channelState = "joining"
  HideChannelFromChat()
  if GetChannelName(name) == 0 then
    JoinTemporaryChannel(name)
  end
  C_Timer.After(3, function()
    if GetChannelName(name) > 0 then
      Comm:Probe()
    else
      Comm:TryJoin(i + 1) -- full, banned or passworded: try the next name
    end
  end)
end

function Comm:JoinChannel()
  if not BM.db.settings.useChannel or BM.isTrial then return end
  local faction = UnitFactionGroup("player") == "Horde" and "H" or "A"
  local base = "BlackMarket" .. faction
  channelCandidates = { base, base .. "2", base .. "3" }
  self:TryJoin(1)
end

function Comm:PrintDiagnostics()
  local now = GetTime_()
  BM:Print("UnitName: '" .. tostring(UnitName("player")) .. "', addon name for you: '" .. tostring(BM:Me()) .. "'")
  BM:Print("Channel: " .. tostring(self.channelName) .. " id " .. self:ChannelId() .. ", state " .. self.channelState
    .. (self.probeSentAt and string.format(", probe sent %ds ago (result %s)", now - self.probeSentAt, tostring(self.probeResult)) or ", no probe yet")
    .. (self.probeEchoAt and string.format(", echo after %.1fs", self.probeEchoAt - self.probeSentAt) or ", no echo"))
  BM:Print("Backoff: " .. math.max(0, math.floor(channelNextOK - now)) .. "s. Queued: " .. #queues[1] .. "+" .. #queues[2]
    .. ". Trial: " .. tostring(BM.isTrial) .. ". Guild: " .. tostring(IsInGuild and IsInGuild()))
  local peers = self:RecentPeers(3600, 5)
  BM:Print("Peers this hour: " .. (#peers > 0 and table.concat(peers, ", ") or "none"))
  for i, line in ipairs(recentRaw) do BM:Print("Last received " .. i .. ": " .. line) end
end

function Comm:Init()
  C_ChatInfo.RegisterAddonMessagePrefix(self.PREFIX)
  probeNonce = math.random(100000, 999999)
  -- Learn our wire name from the guild echo too, in case the channel is refused.
  C_Timer.After(5, function()
    if IsInGuild and IsInGuild() then Comm:Send("GUILD", nil, "I^" .. probeNonce, 1) end
  end)
  lastRefill = GetTime_()
  BM:RegisterEvent("CHAT_MSG_ADDON", function(_, prefix, text, dist, sender)
    Comm:OnAddonMessage(prefix, text, dist, sender)
  end)
  BM:RegisterEvent("CHAT_MSG_SYSTEM", function(_, msg)
    if not msg or Comm.channelState ~= "ok" then return end
    local lower = msg:lower()
    for _, pat in ipairs(REFUSAL_PATTERNS) do
      if lower:find(pat, 1, true) then return Comm:ChannelRefused("system message") end
    end
  end)
  -- Join after General/Trade so we don't take their channel numbers.
  C_Timer.After(8, function() Comm:JoinChannel() end)
  -- Re-probe a blocked channel every 10 minutes; Blizzard has toggled this before.
  C_Timer.NewTicker(600, function()
    if Comm.channelState == "blocked" and BM.db.settings.useChannel then Comm:JoinChannel() end
  end)
end
