---@module 'gitsuite.features.conflict.highlights'
--- Highlight groups for conflict regions. Each side is ONE block of one hue: its marker line (`<<<<<<<` for ours,
--- `>>>>>>>` for theirs) in a stronger tint of the side's own colour, its text in a soft one, and only the `=======`
--- between them neutral. The Diff* groups are not used: `DiffDelete` on every marker line cut a short conflict into
--- alternating stripes, and many colorschemes give `DiffChange` hardly any background, so one side had no colour.
---
--- The hues are chosen for the background of `Normal` (`palette.lua` measures that they can be told apart). That is
--- looked at whenever a conflict is shown, and the groups are only set when `Normal` changed (or a `ColorScheme`
--- cleared them, `bindings/autocmds.lua`): `nvim_set_hl` forces a full redraw. `conflict.colors` of the config fixes a
--- hue or the strength; a user's own highlight of a group always wins.

local palette = require("gitsuite.features.conflict.palette")

local M = {}

---What `Normal` and the config were when the groups were set; nil before the first conflict.
---@type string|nil
local seen
---The background each group got from here: a group that has another one now is the user's.
---@type table<string, integer>
local own = {}

---@return integer bg, integer fg, "dark"|"light" shade
local function normal()
  local shade = vim.o.background == "light" and "light" or "dark"
  local hl = vim.api.nvim_get_hl(0, { name = "Normal", link = false })
  -- A transparent colorscheme has no background to mix into.
  return hl.bg or (shade == "light" and 0xFFFFFF or 0x1E1E1E),
    hl.fg or (shade == "light" and 0x202020 or 0xE0E0E0),
    shade
end

---@return string everything the colours are made from
local function fingerprint()
  local wish = require("gitsuite.config").get().conflict.colors
  local bg, fg, shade = normal()
  return table.concat({ bg, fg, shade, wish.ours, wish.theirs, wish.strength }, " ")
end

---(Re)define every group for the current `Normal`.
---@return nil
function M.define()
  local bg, fg, shade = normal()
  seen = fingerprint()
  local choice = palette.choose(bg, fg, require("gitsuite.config").get().conflict.colors)

  ---@param name string
  ---@param colour integer
  ---@param cterm integer
  ---@param marker? boolean a marker line: bold, in a text colour that is readable on it
  local function set(name, colour, cterm, marker)
    local group = "GitSuiteConflict" .. name
    local now = vim.api.nvim_get_hl(0, { name = group })
    vim.api.nvim_set_hl(0, group, {
      bg = colour,
      fg = marker and palette.readable(colour, fg) or nil,
      bold = marker,
      ctermbg = cterm,
      cterm = marker and { bold = true } or nil,
      -- `default` leaves a group alone that is set: right for the user's, wrong for the one from the last background.
      default = not (own[group] and now.bg == own[group]),
    })
    own[group] = colour
  end

  for side, hue in pairs({ Ours = choice.ours, Theirs = choice.theirs }) do
    local colour = palette.hue(hue) --[[@as GitSuite.Conflict.Hue]]
    set(side, palette.mix(bg, colour.rgb, choice.amount), colour.cterm[shade][1])
    local strong =
      palette.mix(bg, colour.rgb, math.min(2.2 * choice.amount, math.max(0.6, choice.amount)))
    set(side .. "Marker", strong, colour.cterm[shade][2], true)
  end
  set("Base", palette.mix(bg, fg, 0.07), shade == "light" and 254 or 236)
  set("Marker", palette.mix(bg, fg, 0.20), shade == "light" and 250 or 240, true)
end

---Before a conflict is drawn: define the groups, unless they are there for the `Normal` and config of now.
---@return nil
function M.setup()
  if seen ~= fingerprint() then M.define() end
end

---After a `ColorScheme`: the groups are gone or belong to the old one. Nothing before the first conflict.
---@return nil
function M.on_colorscheme()
  if seen then M.define() end
end

return M
