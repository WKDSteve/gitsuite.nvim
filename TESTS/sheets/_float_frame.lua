-- TESTS/sheets/_float_frame.lua -- one snapshot of a float for every Neovim version: a sheet's first step runs it with
-- `dofile`, before the plugin is loaded. Not a sheet (`testing.sheet` only reads *.sheet.lua).
--
-- Neovim 0.13 draws title, border and footer of a float over the background of that float, before it was the one of the
-- editor. Here the groups they are drawn with say which one: that of the float.

---Define `group` as `from`, with the background of a float.
---@param group string
---@param from string
local function on_float(group, from)
  local hl = vim.api.nvim_get_hl(0, { name = from, link = false })
  hl.bg = vim.api.nvim_get_hl(0, { name = "NormalFloat", link = false }).bg
  vim.api.nvim_set_hl(0, group, hl)
end

on_float("FloatTitle", "Title")
on_float("Function", "Function") -- border and titles of the context menu

-- The key legend in the footer of the dashboard shares its groups with the rows, where a background of their own would
-- hide the cursor line on Neovim 0.11: the footer gets copies.
local set_config = vim.api.nvim_win_set_config
---@diagnostic disable-next-line: duplicate-set-field
vim.api.nvim_win_set_config = function(win, config)
  if type(config.footer) == "table" then
    config = vim.tbl_extend("force", config, {
      footer = vim.tbl_map(function(chunk)
        on_float(chunk[2] .. "OnFloat", chunk[2])
        return { chunk[1], chunk[2] .. "OnFloat" }
      end, config.footer),
    })
  end
  return set_config(win, config)
end
