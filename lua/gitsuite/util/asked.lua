---@module 'gitsuite.util.asked'
--- Where something was asked for. git answers later, and by then the user may be somewhere else: what opens then must
--- not take the focus from there, nor the keys being typed.

local api = vim.api

local M = {}

---@class GitSuite.Asked
---@field win integer
---@field buf integer What `win` showed then
---@field mode? string The mode then, first letter (default: "n")

---@return string The mode, first letter
local function mode()
  return api.nvim_get_mode().mode:sub(1, 1)
end

---The window, the buffer and the mode something is asked in now.
---@return GitSuite.Asked
function M.here()
  return { win = api.nvim_get_current_win(), buf = api.nvim_get_current_buf(), mode = mode() }
end

---Whether the window is still there and shows the same buffer.
---@param asked GitSuite.Asked
---@return boolean
function M.shows_the_same(asked)
  return api.nvim_win_is_valid(asked.win) and api.nvim_win_get_buf(asked.win) == asked.buf
end

---Whether the user is still there: same window, same buffer, and not begun to type or to select.
---@param asked GitSuite.Asked
---@return boolean
function M.still(asked)
  if api.nvim_get_current_win() ~= asked.win or not M.shows_the_same(asked) then return false end
  local now = mode()
  return now == "n" or (now == asked.mode and now ~= "i" and now ~= "R")
end

---`:copen` for an answer to `asked`: with the focus for who is still there, else in the tab page of that window (in the
---current one when it is closed) with the focus left where it is. Asked from a float (the status panel's commit buffer,
---whose gates answer while the message is typed) the list never takes the focus.
---@param asked GitSuite.Asked
function M.copen(asked)
  local there = api.nvim_win_is_valid(asked.win)
  local floating = there and api.nvim_win_get_config(asked.win).relative ~= ""
  if M.still(asked) and not floating then
    vim.cmd("copen")
    return
  end
  api.nvim_win_call(there and asked.win or api.nvim_get_current_win(), function()
    vim.cmd("copen")
  end)
end

return M
