-- TESTS/gitsuite/screen.lua -- gives the editor of a spec another width or height. Not a spec.
--
--   local screen = dofile(dir_of_spec .. "screen.lua")
--   screen.resize(160)       -- columns; screen.resize(160, 40): and lines; screen.resize(nil, 40)
--   screen.restore()         -- in after_each: back to the size before the first resize
--
-- Never `vim.o.columns = 160`: an editor without a UI can keep its 80x24 grid then (`nvim -l` up to 0.12 does), and a
-- forced redraw writes past it: Neovim crashes. A UI that asks for the size makes Neovim allocate the grid anew.
-- The UI here is a pipe to the editor's own server that throws away what it is told to draw. It is not a channel of
-- `sockconnect()`: Neovim would take the redraw events for its own.
local M = {}

---@type uv.uv_pipe_t|nil
local pipe
---@type string|nil
local address
---@type { columns: integer, lines: integer }|nil
local before
local id = 0

---@param method string
---@param args any[]
local function request(method, args)
  id = id + 1
  assert(pipe):write(vim.mpack.encode({ 0, id, method, args }))
end

local function attach()
  if pipe then return end
  address = vim.fn.serverstart()
  local opened = assert(vim.uv.new_pipe(false))
  pipe = opened
  local failed
  opened:connect(address, function(err)
    failed = err
    if err then return end
    opened:read_start(function() end)
    request("nvim_ui_attach", { assert(before).columns, before.lines, { ext_linegrid = true } })
  end)
  local attached = vim.wait(5000, function()
    return failed ~= nil or #vim.api.nvim_list_uis() > 0
  end, 5)
  assert(attached and not failed, "no UI attached: " .. tostring(failed))
end

---@param columns integer|nil  nil: as it is
---@param lines integer|nil  nil: as it is
function M.resize(columns, lines)
  before = before or { columns = vim.o.columns, lines = vim.o.lines }
  columns, lines = columns or vim.o.columns, lines or vim.o.lines
  attach()
  request("nvim_ui_try_resize", { columns, lines })
  local done = vim.wait(5000, function()
    return vim.o.columns == columns and vim.o.lines == lines
  end, 5)
  assert(
    done,
    ("the editor is %dx%d, not %dx%d"):format(vim.o.columns, vim.o.lines, columns, lines)
  )
end

---The size before the first `resize`, and no UI any more.
function M.restore()
  if not before then return end
  if pipe then M.resize(before.columns, before.lines) end
  if pipe and not pipe:is_closing() then pipe:close() end
  vim.wait(5000, function()
    return #vim.api.nvim_list_uis() == 0
  end, 5)
  if address then vim.fn.serverstop(address) end
  pipe, address, before = nil, nil, nil
end

return M
