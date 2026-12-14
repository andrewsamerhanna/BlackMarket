-- Black Market: is a player online, AFK or offline? Shown by colouring
-- their name in Browse, the Post comparison list and the contacts list.
--
-- Sources, cheapest first:
--   * Any addon message from a player means they're online (Comm keeps
--     BlackMarketDB.peers[name] = last heard). Hellos and digests already
--     arrive every few minutes, so most of the time this costs nothing.
--   * "A^v^flag" broadcast (flag 1 = AFK, 0 = back, 2 = logging out): sent
--     when our AFK flag changes, on logout, and as a heartbeat only when we
--     haven't broadcast anything else for HEARTBEAT_S. Older clients ignore
--     the unknown type, so the protocol version is unchanged.
--   * Chat: a whisper from someone means they're online; the game's AFK/DND
--     auto-reply means AFK; "No player named X is currently playing" means
--     offline. These cover players without the addon (e.g. contacts).
-- A player we haven't heard from in ONLINE_S is offline if they use the
-- addon. Someone without the addon we know nothing about has no status.
local _, BM = ...
local U = BM.Util
local Presence = {}
BM.Presence = Presence

Presence.ONLINE_S = 12 * 60   -- heard within this long = online
Presence.HEARTBEAT_S = 9 * 60 -- broadcast "still here" after this long without broadcasting

local afk = {}        -- [name] = true while they told us they're AFK
local offlineAt = {}  -- [name] = time we learned they went offline
local whisperAt = {}  -- [name] = last whisper (or AFK reply) from them, for non-addon players

local COLORS = { online = "40ff40", afk = "ff9900", offline = "ff4040" }
local LABELS = { online = "Online", afk = "AFK", offline = "Offline" }

local function Notify() BM:Fire("PRESENCE_CHANGED") end

-- "online", "afk", "offline", or nil when unknown. Second value: last heard.
function Presence:Status(name)
  if not name then return nil end
  if name == BM:Me() then
    return (UnitIsAFK and UnitIsAFK("player")) and "afk" or "online", U.Now()
  end
  local now = U.Now()
  local heard = math.max(BM.db.peers[name] or 0, whisperAt[name] or 0)
  if offlineAt[name] and offlineAt[name] >= heard then return "offline", heard end
  if heard > 0 and now - heard <= self.ONLINE_S then
    return afk[name] and "afk" or "online", heard
  end
  if BM.db.peers[name] then return "offline", heard end -- an addon user who's gone quiet
  local s = BM.Store:GetSeller(name)
  if s then return "offline", s.lastSeen end              -- only known from relayed listings
  return nil, heard > 0 and heard or nil
end

-- The name in its status colour (unchanged when unknown).
function Presence:Colorize(name, text)
  local st = self:Status(name)
  text = text or name
  if not st then return text end
  return "|cff" .. COLORS[st] .. text .. "|r"
end

-- "Online", "AFK", "Offline (last seen 3h ago)" or "Status unknown", for tooltips.
function Presence:Describe(name)
  local st, heard = self:Status(name)
  if not st then return "Status unknown (doesn't use Black Market)" end
  local text = LABELS[st]
  if st == "offline" and heard and heard > 0 then text = text .. " (last seen " .. U.Age(heard) .. " ago)" end
  return text
end

function Presence:Color(name)
  local st = self:Status(name)
  if not st then return 1, 1, 1 end
  local hex = COLORS[st]
  return tonumber(hex:sub(1, 2), 16) / 255, tonumber(hex:sub(3, 4), 16) / 255, tonumber(hex:sub(5, 6), 16) / 255
end

----------------------------------------------------------------------
-- Incoming
----------------------------------------------------------------------
-- From Sync: "A" message (flag "1" AFK, "0" back, "2" logging out).
function Presence:OnAway(sender, flag)
  if flag == "2" then
    offlineAt[sender], afk[sender] = U.Now(), nil
  else
    afk[sender] = (flag == "1") or nil
    offlineAt[sender] = nil
  end
  Notify()
end

-- From Sync: a hello means they just logged in, so not AFK.
function Presence:OnHello(sender)
  if afk[sender] or offlineAt[sender] then
    afk[sender], offlineAt[sender] = nil, nil
    Notify()
  end
end

local function OnWhisper(sender, isAway)
  local name = BM.NormalizeName(sender)
  if not name or name == BM:Me() then return end
  whisperAt[name], offlineAt[name] = U.Now(), nil
  if isAway ~= nil then afk[name] = isAway or nil end
  Notify()
end

local notFoundPattern
local function OnSystem(msg)
  if not msg then return end
  if not notFoundPattern then
    local fmt = ERR_CHAT_PLAYER_NOT_FOUND_S or "No player named '%s' is currently playing."
    notFoundPattern = "^" .. fmt:gsub("[%(%)%.%+%-%*%?%[%]%^%$]", "%%%0"):gsub("%%s", "(.+)") .. "$"
  end
  local name = msg:match(notFoundPattern)
  name = name and BM.NormalizeName(name)
  if name then
    offlineAt[name], afk[name] = U.Now(), nil
    Notify()
  end
end

----------------------------------------------------------------------
-- Outgoing
----------------------------------------------------------------------
local function Send(flag) return U.Pack("A", BM.PROTOCOL, flag) end

local wasAFK = false
local function CheckOwnAFK()
  local now = (UnitIsAFK and UnitIsAFK("player")) and true or false
  if now ~= wasAFK then
    wasAFK = now
    BM.Comm:Broadcast(Send(now and "1" or "0"), 1)
    Notify()
  end
end

function Presence:Heartbeat()
  -- Nobody heard in the last hour means nobody to tell.
  if BM.Comm:RecentPeerCount(3600) == 0 then return end
  if GetTime() - (BM.Comm.lastBroadcast or 0) >= self.HEARTBEAT_S then
    BM.Comm:Broadcast(Send(wasAFK and "1" or "0"), 2)
  end
end

function Presence:Init()
  BM:RegisterEvent("PLAYER_FLAGS_CHANGED", function(_, unit)
    if unit == "player" then CheckOwnAFK() end
  end)
  BM:RegisterEvent("CHAT_MSG_WHISPER", function(_, _, sender) OnWhisper(sender) end)
  BM:RegisterEvent("CHAT_MSG_AFK", function(_, _, sender) OnWhisper(sender, true) end)
  BM:RegisterEvent("CHAT_MSG_DND", function(_, _, sender) OnWhisper(sender, true) end)
  BM:RegisterEvent("CHAT_MSG_SYSTEM", function(_, msg) OnSystem(msg) end)
  -- Best effort: the queue won't flush during logout, so send directly.
  BM:RegisterEvent("PLAYER_LOGOUT", function()
    local id = BM.Comm:ChannelUsable() and BM.Comm:ChannelId()
    if id and id > 0 and not BM.isTrial then
      pcall(C_ChatInfo.SendAddonMessage, BM.Comm.PREFIX, "S" .. Send("2"), "CHANNEL", id)
    end
  end)
  C_Timer.NewTicker(60, function() Presence:Heartbeat() CheckOwnAFK() end)
  -- Names fade from online to offline over time; repaint now and then.
  C_Timer.NewTicker(60, Notify)
end
