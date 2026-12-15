-- Black Market: bootstrap, saved variables, events, callbacks, slash commands.
local ADDON, BM = ...
_G.BlackMarket = BM
BM.VERSION = "0.9.2-beta"
BM.PROTOCOL = 1     -- bump the major wire version only for breaking changes
BM.DB_SCHEMA = 1
BM.DISCORD = "https://discord.gg/M84m4ZEEDc"   -- community, bug reports, beta builds
BM.GITHUB = "https://github.com/andrewsamerhanna/BlackMarket"
BM.AUTHOR = "KaleidoFuse"

local U = BM.Util

BM.defaults = {
  relayDays = 14,        -- keep other sellers' listings this long after we last heard of them
  refreshDays = 3,       -- re-stamp own listings on login when older than this, so relays keep them
  tombstoneDays = 30,    -- how long deletions are remembered so they propagate
  maxPerSeller = 200,
  maxTotal = 20000,
  useChannel = true,
  useGuild = true,
  debug = false,
}

----------------------------------------------------------------------
-- Output
----------------------------------------------------------------------
function BM:Print(...)
  print("|cff9966ffBlack Market|r:", ...)
end

function BM:Debug(...)
  if self.db and self.db.settings.debug then
    print("|cff666666BM debug|r:", ...)
  end
end

----------------------------------------------------------------------
-- Identity. WoW Forever uses region-unique names (with surnames) rather
-- than Name-Realm, but we still strip any realm suffix so keys stay stable.
----------------------------------------------------------------------
function BM.NormalizeName(name)
  if not name or name == "" then return nil end
  if Ambiguate then name = Ambiguate(name, "none") end
  return (name:gsub("%-.*$", ""))
end

-- Our name as other players' clients see it in addon messages. Normally
-- that's UnitName("player"), but WoW Forever's surname names may arrive in a
-- different form, so Comm learns the real one from the echo of a message we
-- sent ourselves (see Comm:LearnWireName) and it's remembered per character.
function BM:Me()
  if not self.me then
    local unit = BM.NormalizeName(UnitName("player"))
    self.me = (self.db and self.db.wireNames and self.db.wireNames[unit]) or unit
  end
  return self.me
end

function BM:SetWireName(name)
  local unit = BM.NormalizeName(UnitName("player"))
  local old = self:Me()
  if not name or name == old then return end
  self.db.wireNames[unit] = name
  self.me = name
  self.db.peers[name] = nil -- we may have counted our own echoes as a peer
  -- Move our own listings to the new key so peers see them as ours.
  local sellers = self.db.sellers
  if sellers[old] and not sellers[name] then
    sellers[name] = sellers[old]
    for n, l in pairs(sellers[name].listings) do
      l.seller, l.key = name, name .. "#" .. n
    end
    sellers[old] = nil
    BM.Store:Init()
    BM.Store:RefreshOwnListings(true)
  end
  BM:Debug("other players see us as '" .. name .. "' (UnitName gives '" .. tostring(unit) .. "')")
end

----------------------------------------------------------------------
-- Tiny callback bus. Future modules (craft requests, bot detection)
-- subscribe here instead of patching Store/Sync.
--   LISTING_CHANGED(listing, isNew, fromSender)
--   STORE_PRUNED()
--   SYNC_STATE(state)
----------------------------------------------------------------------
local callbacks = {}
function BM:On(event, fn)
  callbacks[event] = callbacks[event] or {}
  table.insert(callbacks[event], fn)
end

function BM:Fire(event, ...)
  local list = callbacks[event]
  if not list then return end
  for i = 1, #list do
    local ok, err = pcall(list[i], ...)
    if not ok then geterrorhandler()(err) end
  end
end

----------------------------------------------------------------------
-- Saved variables
----------------------------------------------------------------------
local function InitDB()
  BlackMarketDB = BlackMarketDB or {}
  local db = BlackMarketDB
  db.schema = db.schema or BM.DB_SCHEMA
  db.settings = db.settings or {}
  for k, v in pairs(BM.defaults) do
    if db.settings[k] == nil then db.settings[k] = v end
  end
  db.sellers = db.sellers or {}   -- [sellerName] = { seq, lastSeen, purgedBelow, listings = { [n] = listing } }
  db.peers = db.peers or {}       -- [name] = lastHeardTime, used for whisper fallback
  db.contacts = db.contacts or {} -- [name] = { key = listingKey, time } listings we whispered about
  db.history = db.history or {}   -- our removed listings: { itemID, count, price, side, reason, time }
  db.wireNames = db.wireNames or {} -- [UnitName] = name as it arrives in addon messages
  db.bank = db.bank or {}         -- [character] = { [itemID] = count } as of the last bank visit
  db.inquiries = db.inquiries or {} -- [own listing n] = { { name, first, last, times, msg }, ... } oldest first
  db.deliveries = db.deliveries or {} -- [listing key] = deals we started with Contact (Deliveries tab)
  db.ah = db.ah or {}             -- last auction house scan: prices, scannedAt, items, listings, lastReplicate
  db.ah.prices = db.ah.prices or {} -- [itemID] = lowest buyout per unit (copper)
  db.binds = db.binds or {}         -- [crafted itemID] = bind type, learned from the client (Recipes.lua)
  -- Future migrations go here: if db.schema < 2 then ... db.schema = 2 end
  BM.db = db
end

----------------------------------------------------------------------
-- Events
----------------------------------------------------------------------
local frame = CreateFrame("Frame")
BM.eventFrame = frame
local handlers = {}

-- Events differ between game flavours (WoW Forever has no classic auction
-- house events, for example). Unknown events are skipped instead of erroring.
-- Returns true if the event was registered.
function BM:RegisterEvent(event, fn)
  if C_EventUtils and C_EventUtils.IsEventValid and not C_EventUtils.IsEventValid(event) then
    return false
  end
  if not handlers[event] then
    if not pcall(frame.RegisterEvent, frame, event) then return false end
    handlers[event] = {}
  end
  table.insert(handlers[event], fn)
  return true
end

frame:SetScript("OnEvent", function(_, event, ...)
  local list = handlers[event]
  if not list then return end
  for i = 1, #list do list[i](event, ...) end
end)

BM:RegisterEvent("ADDON_LOADED", function(_, name)
  if name ~= ADDON then return end
  InitDB()
  BM.Store:Init()
end)

-- If the game ever blocks something we did, say exactly which function, so
-- it can be fixed. (Blizzard's own message doesn't name it.)
for _, ev in ipairs({ "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN" }) do
  BM:RegisterEvent(ev, function(event, addon, func)
    if addon == ADDON then
      BM:Print(string.format("|cffff4040%s|r: the game blocked %s. Please send this line to the developer.", event, tostring(func)))
    end
  end)
end

BM:RegisterEvent("PLAYER_LOGIN", function()
  BM.me = nil
  if IsTrialAccount and IsTrialAccount() then
    BM.isTrial = true
    BM:Print("Trial accounts can't send addon messages on WoW Forever, so you can browse but not post.")
  end
  BM.Store:Prune()
  BM.Store:RefreshOwnListings()
  BM.Comm:Init()
  BM.Sync:Init()
  BM.Inventory:Init()
  BM.AHScan:Init()
  BM.Inquiries:Init()
  BM.Presence:Init()
  BM.Deliveries:Init()
  BM.Negotiations:Init()
  BM.MailDelivery:Init()
  BM.Minimap:Init()
end)

-- Trade helper: when a trade window opens, remind both sides what was listed.
BM:RegisterEvent("TRADE_SHOW", function()
  local partner = BM.NormalizeName(UnitName("NPC"))
  if not partner then return end
  local theirs = BM.Store:ListingsFor(partner)
  local mine = BM.Store:ListingsFor(BM:Me())
  local contact = BM.db.contacts[partner]
  local shown = 0
  for _, l in ipairs(theirs) do
    if shown < 5 and (not contact or contact.key == l.key) then
      BM:Print(string.format("%s listed: %s x%d @ %s each", partner, BM.Store:ItemLabel(l), l.count, U.Money(l.price)))
      shown = shown + 1
    end
  end
  if #mine > 0 and contact == nil then
    BM:Print("You have " .. #mine .. " active listing(s). Mark them sold from /bm once the trade completes.")
  end
end)

-- Ask peers for updates now (/bm sync and the window's Sync button).
function BM:RequestSync()
  BM.Sync:BroadcastHello(true)
  BM.Sync:BroadcastDigest(true)
  BM:Print("Sync requested.")
end

-- One line for bug reports: addon version, realm, faction.
function BM:VersionLine()
  local realm = GetRealmName and GetRealmName() or "?"
  local faction = UnitFactionGroup and UnitFactionGroup("player") or "?"
  return string.format("Black Market %s (protocol %d) | %s | %s", BM.VERSION, BM.PROTOCOL, realm or "?", faction or "?")
end

-- Chat can't be copied in game, so show text in a selected edit box.
-- Own frame, not StaticPopup (addon popups there can taint Blizzard's dialogs).
local copyFrame
function BM:ShowCopyBox(title, text)
  if not copyFrame then
    copyFrame = CreateFrame("Frame", "BlackMarketCopyBox", UIParent, "BasicFrameTemplateWithInset")
    copyFrame:SetSize(400, 110)
    copyFrame:SetPoint("TOP", 0, -180)
    copyFrame:SetFrameStrata("DIALOG")
    copyFrame:EnableMouse(true)
    copyFrame.hint = copyFrame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    copyFrame.hint:SetPoint("TOP", 0, -32)
    copyFrame.hint:SetText("Press Ctrl+C to copy, then Escape to close.")
    local e = CreateFrame("EditBox", nil, copyFrame, "InputBoxTemplate")
    e:SetSize(350, 22)
    e:SetPoint("TOP", 0, -56)
    e:SetAutoFocus(true)
    e:SetScript("OnEscapePressed", function() copyFrame:Hide() end)
    e:SetScript("OnEnterPressed", function() copyFrame:Hide() end)
    -- Keep the text fixed so a stray keypress can't change what gets copied.
    e:SetScript("OnTextChanged", function(self, user)
      if user then self:SetText(copyFrame.value) self:HighlightText() end
    end)
    copyFrame.edit = e
    tinsert(UISpecialFrames, "BlackMarketCopyBox")
  end
  copyFrame.value = text
  if copyFrame.TitleText then copyFrame.TitleText:SetText(title) end
  copyFrame:Show()
  copyFrame.edit:SetText(text)
  copyFrame.edit:SetFocus()
  copyFrame.edit:HighlightText()
end

----------------------------------------------------------------------
-- Slash commands
----------------------------------------------------------------------
SLASH_BLACKMARKET1 = "/bm"
SLASH_BLACKMARKET2 = "/blackmarket"
SlashCmdList.BLACKMARKET = function(msg)
  local cmd, rest = (msg or ""):match("^%s*(%S*)%s*(.-)%s*$")
  cmd = (cmd or ""):lower()
  if cmd == "" or cmd == "show" then
    BM.UI:Toggle()
  elseif cmd == "status" then
    local s = BM.Store:Stats()
    BM:Print(string.format("%d listings from %d sellers cached (%d yours).", s.listings, s.sellers, s.mine))
    BM:Print("Sync: " .. BM.Comm:StatusText() .. ", peers heard in the last hour: " .. BM.Comm:RecentPeerCount())
  elseif cmd == "diag" then
    BM.Comm:PrintDiagnostics()
  elseif cmd == "sync" then
    BM:RequestSync()
  elseif cmd == "scan" then
    BM.AHScan:Start()
  elseif cmd == "channel" then
    BM.db.settings.useChannel = (rest ~= "off")
    BM:Print("Channel sync " .. (BM.db.settings.useChannel and "on" or "off") .. ". /reload to apply.")
  elseif cmd == "debug" then
    BM.db.settings.debug = not BM.db.settings.debug
    BM:Print("Debug " .. (BM.db.settings.debug and "on" or "off"))
  elseif cmd == "minimap" then
    BM.Minimap:Toggle()
  elseif cmd == "version" or cmd == "ver" then
    local line = BM:VersionLine()
    BM:Print(line)
    BM:ShowCopyBox("Black Market version", line)
  elseif cmd == "discord" then
    BM:Print("Community, bug reports and beta builds: " .. BM.DISCORD)
    BM:ShowCopyBox("Black Market Discord", BM.DISCORD)
  elseif cmd == "wipe" then
    BM.Store:WipeOthers()
    BM:Print("Cleared cached listings from other players. Yours were kept.")
  else
    BM:Print("/bm  open the board")
    BM:Print("/bm status  cache and sync state")
    BM:Print("/bm sync  ask peers for updates now")
    BM:Print("/bm scan  scan the auction house for lowest prices (auction house must be open)")
    BM:Print("/bm diag  sync diagnostics to send to the developer")
    BM:Print("/bm channel on|off  use the hidden sync channel")
    BM:Print("/bm minimap  hide or show the minimap button")
    BM:Print("/bm wipe  forget other players' listings")
    BM:Print("/bm debug  toggle debug output")
    BM:Print("/bm version  addon version, realm and faction (paste it in bug reports)")
    BM:Print("/bm discord  copy the Discord invite")
    BM:Print("Discord (community, bug reports, betas): " .. BM.DISCORD)
  end
end
