-- Black Market: deliver agreed mail deals from the mailbox.
--
-- When you open a mailbox and a deal where you're the seller has mail
-- delivery agreed (Negotiations: delivery accepted, method mail) and isn't
-- marked mailed yet, a popup offers to fill in the Send Mail form: To (the
-- buyer), Subject and a Body with the trade details. You attach the items
-- and press Send yourself. The popup warns that mail with items takes an
-- hour to arrive and says whether Cash on Delivery is available here.
-- When the mail goes out, the deal is marked mailed on both sides
-- ("O ... M" whisper, see Negotiations.lua).
local _, BM = ...
local U = BM.Util
local MD = {}
BM.MailDelivery = MD

local skipped = {}    -- [negotiation id] = true: "Not now" for this mailbox visit
local filled          -- negotiation we filled the form for
local lastTo          -- recipient of the last SendMail call

-- Agreed mail deliveries we still have to send, oldest listing first.
function MD:Pending()
  local out = {}
  local N = BM.Negotiations
  for _, g in ipairs(N:Groups("seller")) do
    for _, x in ipairs(g.items) do
      local method, _, answer = N:Delivery(x)
      if method == "M" and answer == "A" and not x.rec.mailed and not x.rec.traded then out[#out + 1] = x end
    end
  end
  return out
end

-- Is Cash on Delivery available on this client?
function MD:CODAvailable()
  return type(SetSendMailCOD) == "function" and _G.SendMailCODButton ~= nil
end

-- Price per item for the deal: the agreed offer, else the listing price.
local function DealPrice(x)
  local o = x.rec.offer
  if o and o.status == "A" then return o.price, true end
  return x.l.price, false
end

local function ItemName(itemID)
  local name = itemID ~= 0 and BM.Store:ItemName(itemID)
  return name or ("item " .. itemID)
end

-- To, subject and body for the mail.
function MD:Compose(x)
  local l = x.l
  local price, agreed = DealPrice(x)
  local _, details = BM.Negotiations:Delivery(x)
  local item = ItemName(l.itemID)
  local subject = ("Black Market: %s x%d"):format(item, l.count):sub(1, 64)
  local lines = {
    "Black Market trade",
    "",
    ("Item: %s x%d"):format(item, l.count),
    ("Price: %s each, %s total%s"):format(U.MoneyPlain(price), U.MoneyPlain(price * l.count), agreed and " (agreed offer)" or ""),
    ("Seller: %s"):format(BM:Me()),
    ("Buyer: %s"):format(x.other),
    "Delivery: mail",
  }
  if details and details ~= "" then lines[#lines + 1] = "Delivery details: " .. details end
  lines[#lines + 1] = ""
  if self:CODAvailable() then
    lines[#lines + 1] = ("Cash on Delivery: %s if set on this mail."):format(U.MoneyPlain(price * l.count))
  else
    lines[#lines + 1] = "Payment: please send the gold by mail or trade."
  end
  lines[#lines + 1] = "Thanks for trading on the Black Market!"
  return x.other, subject, table.concat(lines, "\n"):sub(1, 500)
end

-- Fill the Send Mail form and switch to it.
function MD:Fill(x)
  local to, subject, body = self:Compose(x)
  if _G.MailFrameTab2 and MailFrameTab2.Click then pcall(MailFrameTab2.Click, MailFrameTab2) end
  if _G.SendMailNameEditBox then SendMailNameEditBox:SetText(to) end
  if _G.SendMailSubjectEditBox then SendMailSubjectEditBox:SetText(subject) end
  local bodyBox = _G.SendMailBodyEditBox or (_G.MailEditBox and MailEditBox.GetEditBox and MailEditBox:GetEditBox())
  if bodyBox then bodyBox:SetText(body) end
  filled = x
  BM:Print(("Mail to %s filled in. Attach %s x%d, then press Send."):format(to, ItemName(x.l.itemID), x.l.count))
end

----------------------------------------------------------------------
-- Popup (own frame; Blizzard StaticPopups can taint)
----------------------------------------------------------------------
local frame
local function Popup()
  if frame then return frame end
  frame = CreateFrame("Frame", "BlackMarketMailDelivery", UIParent, "BasicFrameTemplateWithInset")
  frame:SetSize(420, 210)
  frame:SetPoint("TOP", 0, -140)
  frame:SetFrameStrata("DIALOG")
  frame:EnableMouse(true)
  if frame.TitleText then frame.TitleText:SetText("Black Market: mail delivery") end
  frame.text = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  frame.text:SetPoint("TOPLEFT", 18, -34)
  frame.text:SetPoint("TOPRIGHT", -18, -34)
  frame.text:SetJustifyH("LEFT")
  local function button(label, x)
    local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
    b:SetSize(120, 22)
    b:SetPoint("BOTTOM", x, 14)
    b:SetText(label)
    return b
  end
  frame.yes = button("Yes, fill in mail", -64)
  frame.no = button("Not now", 64)
  frame.yes:SetScript("OnClick", function()
    frame:Hide()
    if frame.x then MD:Fill(frame.x) end
  end)
  frame.no:SetScript("OnClick", function()
    if frame.x then skipped[frame.x.id] = true end
    frame:Hide()
    MD:Offer()
  end)
  tinsert(UISpecialFrames, "BlackMarketMailDelivery")
  return frame
end

-- The popup's text for one delivery.
function MD:PopupText(x, i, n)
  local price = DealPrice(x)
  local cod = self:CODAvailable()
    and ("|cff40ff40Cash on Delivery is enabled|r: you can set C.O.D. to %s so %s pays when collecting."):format(U.MoneyPlain(price * x.l.count), x.other)
    or "|cffff9900Cash on Delivery is disabled here|r: %s pays you separately."
  return ("%sDeliver %s x%d to %s by mail (%s each)?\n\n|cffffd000Mail with items takes 1 hour to arrive.|r\n%s")
    :format(n > 1 and ("(" .. i .. " of " .. n .. ")  ") or "", ItemName(x.l.itemID), x.l.count, x.other,
      U.MoneyPlain(price), cod:format(x.other))
end

-- Show the next delivery not skipped this visit, if any.
function MD:Offer()
  local list = {}
  for _, x in ipairs(self:Pending()) do
    if not skipped[x.id] then list[#list + 1] = x end
  end
  if #list == 0 then return nil end
  local x = list[1]
  local f = Popup()
  f.x = x
  f.text:SetText(self:PopupText(x, 1, #list))
  f:Show()
  return x
end

-- The mail went out: if it went to the player we filled it in for, the deal is mailed.
function MD:OnSent()
  local x = filled
  filled = nil
  if not x then return end
  local to = lastTo and BM.NormalizeName(lastTo)
  if to and to ~= x.other and x.other:sub(1, #to + 1) ~= to .. " " then return end
  x.rec.mailed = U.Now()
  BM.Negotiations:NotifyMailed(x)
  BM:Print(("Marked %s x%d as mailed to %s."):format(ItemName(x.l.itemID), x.l.count, x.other))
  BM:Fire("DELIVERIES_CHANGED")
  C_Timer.After(1, function() if MD.open then MD:Offer() end end)
end

function MD:Init()
  if type(SendMail) == "function" and hooksecurefunc then
    hooksecurefunc("SendMail", function(to) lastTo = to end)
  end
  BM:RegisterEvent("MAIL_SHOW", function()
    MD.open = true
    wipe(skipped)
    C_Timer.After(0.5, function() if MD.open then MD:Offer() end end)
  end)
  BM:RegisterEvent("MAIL_CLOSED", function()
    MD.open = false
    filled = nil
    if frame then frame:Hide() end
  end)
  BM:RegisterEvent("MAIL_SEND_SUCCESS", function() MD:OnSent() end)
end
