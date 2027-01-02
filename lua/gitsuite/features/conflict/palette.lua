---@module 'gitsuite.features.conflict.palette'
--- Picks the two hues of a conflict for a given background, so that both sides can be told from the background, from
--- each other and from the text on them. Pure: numbers in, numbers out.
---
--- A fixed pair cannot do that: a violet tint on the dark blue of a navy colorscheme has the right brightness but
--- nearly the background's own hue, and reads as "no colour". So the distances are measured (OKLab, times 100: about 2
--- is a difference one just sees) and the pair that is clear with the least colour is taken.

local M = {}

---@class GitSuite.Conflict.Hue
---@field rgb integer
---@field cterm { dark: integer[], light: integer[] } { soft, strong } for a terminal without 'termguicolors'

---@type table<string, GitSuite.Conflict.Hue>
M.HUES = {
  green = { rgb = 0x3FB950, cterm = { dark = { 22, 28 }, light = { 194, 114 } } },
  blue = { rgb = 0x3B8EEA, cterm = { dark = { 17, 25 }, light = { 189, 111 } } },
  violet = { rgb = 0xA371F7, cterm = { dark = { 53, 91 }, light = { 225, 183 } } },
  magenta = { rgb = 0xDB4C9A, cterm = { dark = { 52, 125 }, light = { 224, 211 } } },
  amber = { rgb = 0xE09B2D, cterm = { dark = { 58, 94 }, light = { 230, 221 } } },
}

---The hues each side may get, the preferred one first.
M.OURS = { "green", "blue" }
M.THEIRS = { "violet", "magenta", "amber", "blue", "green" }

---How much of a hue is mixed into the background, the least first.
M.AMOUNTS = { 0.18, 0.22, 0.26, 0.30, 0.34 }

---What a pair has to reach.
M.MIN = {
  background = 8, -- a side against the background
  hue = 5, -- the same without the brightness: the colour itself has to differ
  sides = 9, -- ours against theirs
  contrast = 4.5, -- the text on a side (WCAG); less when the colorscheme's own text has less, see `text_floor`
}

---@param colour integer
---@return integer r, integer g, integer b
local function channels(colour)
  return math.floor(colour / 0x10000) % 0x100, math.floor(colour / 0x100) % 0x100, colour % 0x100
end

---@param from integer
---@param to integer
---@param amount number 0 = `from`, 1 = `to`
---@return integer
function M.mix(from, to, amount)
  local r1, g1, b1 = channels(from)
  local r2, g2, b2 = channels(to)
  local function one(a, b)
    return math.floor(a + (b - a) * amount + 0.5)
  end
  return one(r1, r2) * 0x10000 + one(g1, g2) * 0x100 + one(b1, b2)
end

---@param colour integer
---@return number r, number g, number b linear light, 0..1
local function linear(colour)
  local function one(c)
    c = c / 255
    return c <= 0.04045 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
  end
  local r, g, b = channels(colour)
  return one(r), one(g), one(b)
end

---@param colour integer
---@return number[] lab
local function oklab(colour)
  local r, g, b = linear(colour)
  local l = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b) ^ (1 / 3)
  local m = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b) ^ (1 / 3)
  local s = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b) ^ (1 / 3)
  return {
    0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
    1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
    0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
  }
end

---How different two colours look. `hue_only` leaves the brightness out.
---@param a integer
---@param b integer
---@param hue_only? boolean
---@return number
function M.distance(a, b, hue_only)
  local x, y = oklab(a), oklab(b)
  local light = hue_only and 0 or (x[1] - y[1]) ^ 2
  return 100 * math.sqrt(light + (x[2] - y[2]) ^ 2 + (x[3] - y[3]) ^ 2)
end

---@param a integer
---@param b integer
---@return number ratio WCAG contrast, 1..21
function M.contrast(a, b)
  local function luminance(colour)
    local r, g, bl = linear(colour)
    return 0.2126 * r + 0.7152 * g + 0.0722 * bl
  end
  local x, y = luminance(a), luminance(b)
  return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05)
end

---A colorscheme with faint text (solarized) cannot reach 4.5 on any tint: there most of its own contrast has to stay.
---@param bg integer
---@param fg integer
---@return number
function M.text_floor(bg, fg)
  return math.min(M.MIN.contrast, 0.6 * M.contrast(bg, fg))
end

---How well a pair does: 1 or more means every demand is met, else the share the worst one reaches.
---@param bg integer
---@param fg integer
---@param ours integer the tint of our side
---@param theirs integer the tint of the other side
---@return number
function M.score(bg, fg, ours, theirs)
  local min, floor = M.MIN, M.text_floor(bg, fg)
  local worst = M.distance(ours, theirs) / min.sides
  for _, side in ipairs({ ours, theirs }) do
    worst = math.min(
      worst,
      M.distance(bg, side) / min.background,
      M.distance(bg, side, true) / min.hue,
      M.contrast(fg, side) / floor
    )
  end
  return worst
end

---The hue a name (`HUES`) or a "#rrggbb" stands for; nil for anything else. Without 'termguicolors' a colour of the
---user's looks like the nearest named hue.
---@param value any
---@return GitSuite.Conflict.Hue|nil
function M.hue(value)
  if type(value) ~= "string" then return nil end
  if M.HUES[value] then return M.HUES[value] end
  local hex = value:match("^#(%x%x%x%x%x%x)$")
  if not hex then return nil end
  local rgb = tonumber(hex, 16) --[[@as integer]]
  local nearest, least
  for _, hue in pairs(M.HUES) do
    local distance = M.distance(rgb, hue.rgb)
    if not least or distance < least then
      nearest, least = hue, distance
    end
  end
  return { rgb = rgb, cterm = nearest.cterm }
end

---@class GitSuite.Conflict.Choice
---@field ours string a name in `HUES`, or the "#rrggbb" that was asked for
---@field theirs string the same
---@field amount number
---@field score number

---The colours for this background: the first that meet every demand, the least colour first. When none do, the best.
---What `wish` fixes (`conflict.colors` of the config) is taken as it is, and only the rest is chosen to go with it.
---@param bg integer
---@param fg integer
---@param wish? GitSuite.Config.Conflict.Colors
---@return GitSuite.Conflict.Choice
function M.choose(bg, fg, wish)
  wish = wish or {}
  local all_ours = M.hue(wish.ours) and { wish.ours } or M.OURS
  local all_theirs = M.hue(wish.theirs) and { wish.theirs } or M.THEIRS
  local strength = wish.strength
  local amounts = M.AMOUNTS
  if type(strength) == "number" then amounts = { strength } end
  local best
  for _, amount in ipairs(amounts) do
    for _, ours in ipairs(all_ours) do
      for _, theirs in ipairs(all_theirs) do
        local score =
          M.score(bg, fg, M.mix(bg, M.hue(ours).rgb, amount), M.mix(bg, M.hue(theirs).rgb, amount))
        if not best or score > best.score then
          best = { ours = ours, theirs = theirs, amount = amount, score = score }
          if score >= 1 then return best end
        end
      end
    end
  end
  return best
end

---The text colour for a strong tint: the colorscheme's own, or black or white where that is too faint.
---@param on integer
---@param fg integer
---@return integer
function M.readable(on, fg)
  if M.contrast(on, fg) >= M.MIN.contrast then return fg end
  return M.contrast(on, 0xFFFFFF) >= M.contrast(on, 0x000000) and 0xFFFFFF or 0x000000
end

return M
