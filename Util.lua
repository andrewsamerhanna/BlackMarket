-- Black Market: small helpers with no game-state dependencies.
local _, BM = ...
BM.Util = {}
local U = BM.Util

local FIELD_SEP = "^"

-- Escape characters that break our framing or WoW chat ("|" starts escape codes).
function U.Escape(v)
  if v == nil then return "" end
  if v == true then return "1" end
  if v == false then return "0" end
  return (tostring(v):gsub("[%%%^\r\n|]", function(c)
    return string.format("%%%02X", c:byte())
  end))
end

function U.Unescape(s)
  return (s:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- Pack(a, b, c) -> "a^b^c" with each field escaped.
function U.Pack(...)
  local out = {}
  for i = 1, select("#", ...) do
    out[i] = U.Escape((select(i, ...)))
  end
  return table.concat(out, FIELD_SEP)
end

function U.PackList(list)
  local out = {}
  for i = 1, #list do out[i] = U.Escape(list[i]) end
  return table.concat(out, FIELD_SEP)
end

function U.Unpack(s)
  local out = {}
  for field in (s .. FIELD_SEP):gmatch("([^%^]*)%^") do
    out[#out + 1] = U.Unescape(field)
  end
  return out
end

-- 32-bit polynomial string hash. Pure arithmetic so it needs no bit library,
-- and stays exact in doubles (max intermediate < 2^40).
function U.Hash(s)
  local h = 5381
  for i = 1, #s do
    h = (h * 33 + s:byte(i)) % 4294967296
  end
  return h
end

function U.HashHex(s)
  return string.format("%08x", U.Hash(s))
end

function U.Clamp(n, lo, hi)
  if n < lo then return lo end
  if n > hi then return hi end
  return n
end

function U.ToInt(v, default)
  local n = tonumber(v)
  if not n then return default end
  return math.floor(n)
end

function U.Now()
  if GetServerTime then return GetServerTime() end
  return time()
end

function U.SortedKeys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys)
  return keys
end

-- "3d", "5h", "12m"
function U.Age(ts)
  local d = U.Now() - (ts or 0)
  if d < 3600 then return math.max(1, math.floor(d / 60)) .. "m" end
  if d < 86400 then return math.floor(d / 3600) .. "h" end
  return math.floor(d / 86400) .. "d"
end

function U.Money(copper)
  copper = copper or 0
  if GetCoinTextureString then return GetCoinTextureString(copper) end
  return string.format("%dg %ds %dc", copper / 10000, (copper / 100) % 100, copper % 100)
end

-- "4g 20s 5c" for chat messages (no texture escapes).
function U.MoneyPlain(copper)
  copper = math.floor(copper or 0)
  local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
  local out = {}
  if g > 0 then out[#out + 1] = g .. "g" end
  if s > 0 then out[#out + 1] = s .. "s" end
  if c > 0 or #out == 0 then out[#out + 1] = c .. "c" end
  return table.concat(out, " ")
end

-- Anchor GameTooltip to `owner` on whichever side has room, and keep it on
-- screen: it opens toward the screen's centre (left of owners on the right
-- half, right of owners on the left; growing down from owners in the top half,
-- up from those in the bottom), and is clamped to the screen edges.
function U.TipOwner(owner)
  local tip = GameTooltip
  local x, y, w, h
  if owner.GetCenter then x, y = owner:GetCenter() end
  if UIParent then w, h = UIParent:GetWidth(), UIParent:GetHeight() end
  if type(x) ~= "number" or type(y) ~= "number" or type(w) ~= "number" or type(h) ~= "number" then
    tip:SetOwner(owner, "ANCHOR_RIGHT")
    return
  end
  local scale = owner:GetEffectiveScale() / UIParent:GetEffectiveScale()
  x, y = x * scale, y * scale
  tip:SetOwner(owner, "ANCHOR_NONE")
  tip:ClearAllPoints()
  local right, top = x > w / 2, y > h / 2
  local v = top and "TOP" or "BOTTOM"
  if right then
    tip:SetPoint(v .. "RIGHT", owner, v .. "LEFT", -4, 0)
  else
    tip:SetPoint(v .. "LEFT", owner, v .. "RIGHT", 4, 0)
  end
  tip:SetClampedToScreen(true)
end
