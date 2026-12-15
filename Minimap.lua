-- Black Market: minimap button. Click to open the board; drag it around the
-- minimap edge to move it. Its position is saved per character.
-- Built by hand (no LibDBIcon), with the same look as other addons' buttons.
local _, BM = ...
local MM = {}
BM.Minimap = MM

local button

local function Settings()
  BM.db.minimap = BM.db.minimap or {}
  local key = UnitName("player") or "?"
  BM.db.minimap[key] = BM.db.minimap[key] or { angle = 200, hidden = false }
  return BM.db.minimap[key]
end

local function Place()
  local angle = math.rad(Settings().angle)
  local radius = (Minimap:GetWidth() / 2) + 10
  button:ClearAllPoints()
  button:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function FollowCursor()
  local mx, my = Minimap:GetCenter()
  local px, py = GetCursorPosition()
  local scale = Minimap:GetEffectiveScale()
  px, py = px / scale, py / scale
  Settings().angle = math.deg(math.atan2(py - my, px - mx)) % 360
  Place()
end

function MM:Init()
  if button or not Minimap then return end
  button = CreateFrame("Button", "BlackMarketMinimapButton", Minimap)
  button:SetSize(31, 31)
  button:SetFrameStrata("MEDIUM")
  button:SetFrameLevel(8)
  button:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

  local bg = button:CreateTexture(nil, "BACKGROUND")
  bg:SetSize(20, 20)
  bg:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
  bg:SetPoint("TOPLEFT", 7, -5)
  local icon = button:CreateTexture(nil, "ARTWORK")
  icon:SetSize(17, 17)
  icon:SetTexture("Interface\\Icons\\INV_Misc_Coin_02")
  icon:SetPoint("TOPLEFT", 7, -6)
  local border = button:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetPoint("TOPLEFT")

  button:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  button:RegisterForDrag("LeftButton")
  button:SetScript("OnClick", function(_, which)
    if which == "RightButton" then
      BM.UI:Open("mine")
    else
      BM.UI:Toggle()
    end
  end)
  button:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", FollowCursor)
    GameTooltip:Hide()
  end)
  button:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  button:SetScript("OnEnter", function(self)
    BM.Util.TipOwner(self)
    GameTooltip:SetText("Black Market")
    GameTooltip:AddLine("Left-click to open the board.", 1, 1, 1)
    GameTooltip:AddLine("Right-click to open My Listings.", 1, 1, 1)
    GameTooltip:AddLine("Drag to move around the minimap.", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("/bm minimap hides or shows this button.", 0.7, 0.7, 0.7)
    GameTooltip:AddLine("Bugs and betas: /bm discord", 0.6, 0.8, 1)
    GameTooltip:Show()
  end)
  button:SetScript("OnLeave", function() GameTooltip:Hide() end)

  Place()
  button:SetShown(not Settings().hidden)
end

function MM:Toggle()
  local s = Settings()
  s.hidden = not s.hidden
  if button then button:SetShown(not s.hidden) end
  BM:Print("Minimap button " .. (s.hidden and "hidden. /bm minimap brings it back." or "shown."))
end
