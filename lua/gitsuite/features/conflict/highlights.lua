---@module 'gitsuite.features.conflict.highlights'
--- Highlight groups for conflict regions. Each side is ONE block of one hue: its marker line (`<<<<<<<` for ours,
--- `>>>>>>>` for theirs) in a stronger tint of the side's own colour, its text in a soft one, and only the `=======`
--- between them neutral. The Diff* groups are not used: `DiffDelete` on every marker line cut a short conflict into
--- alternating stripes, and many colorschemes give `DiffChange` hardly any background, so one side had no colour.
---
--- The tints are mixed into the background of `Normal`, so they fit a dark and a light colorscheme alike. They are
--- defined on the first refresh and after every `ColorScheme` (which clears them; `bindings/autocmds.lua`), not on every
--- refresh: `nvim_set_hl` forces a full redraw. `default = true` on every group: a user's own highlight always wins.

local M = {}

local OURS, THEIRS = 0x3FB950, 0xA371F7

---@class GitSuite.Conflict.Tint
---@field hue integer|nil the colour mixed in; nil: the text colour (neutral)
---@field amount number 0..1, how much of it
---@field marker? boolean a marker line: bold, in the plain text colour
---@field cterm { dark: integer, light: integer } for a terminal without 'termguicolors'

---@type table<string, GitSuite.Conflict.Tint>
local TINTS = {
  GitSuiteConflictOursMarker = {
    hue = OURS,
    amount = 0.40,
    marker = true,
    cterm = { dark = 28, light = 114 },
  },
  GitSuiteConflictOurs = { hue = OURS, amount = 0.18, cterm = { dark = 22, light = 194 } },
  GitSuiteConflictBase = { amount = 0.07, cterm = { dark = 236, light = 254 } },
  GitSuiteConflictMarker = { amount = 0.20, marker = true, cterm = { dark = 240, light = 250 } },
  GitSuiteConflictTheirs = { hue = THEIRS, amount = 0.18, cterm = { dark = 53, light = 225 } },
  GitSuiteConflictTheirsMarker = {
    hue = THEIRS,
    amount = 0.40,
    marker = true,
    cterm = { dark = 91, light = 183 },
  },
}

local defined = false

---@param from integer
---@param to integer
---@param amount number 0 = `from`, 1 = `to`
---@return integer
local function mix(from, to, amount)
  local out = 0
  for _, unit in ipairs({ 0x10000, 0x100, 1 }) do
    local a, b = math.floor(from / unit) % 0x100, math.floor(to / unit) % 0x100
    out = out + math.floor(a + (b - a) * amount + 0.5) * unit
  end
  return out
end

---(Re)define every group from the current `Normal`.
---@return nil
function M.define()
  local shade = vim.o.background == "light" and "light" or "dark"
  local normal = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  -- A transparent colorscheme has no background to mix into.
  local bg = normal.bg or (shade == "light" and 0xFFFFFF or 0x1E1E1E)
  local fg = normal.fg or (shade == "light" and 0x202020 or 0xE0E0E0)
  for group, tint in pairs(TINTS) do
    vim.api.nvim_set_hl(0, group, {
      bg = mix(bg, tint.hue or fg, tint.amount),
      fg = tint.marker and fg or nil,
      bold = tint.marker,
      ctermbg = tint.cterm[shade],
      cterm = tint.marker and { bold = true } or nil,
      default = true,
    })
  end
end

---Define the groups once.
---@return nil
function M.setup()
  if defined then return end
  defined = true
  M.define()
end

---After a `ColorScheme`: the groups are gone or belong to the old one. Nothing before the first conflict.
---@return nil
function M.on_colorscheme()
  if defined then M.define() end
end

return M
