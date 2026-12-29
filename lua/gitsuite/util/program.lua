---@module 'gitsuite.util.program'
---@brief Programs by a bare name (`git`, `lazygit`): the installed one, never a file of the current folder.
---@description
--- Windows looks for a bare program name in the working folder of the start before $PATH, and so do `vim.system`,
--- `jobstart` and `executable()`: a lazygit.exe in a cloned repository would be started in place of the installed one.
--- lib.nvim's own starts (`lib.nvim.git`, `lib.nvim.terminal`) resolve the name themselves; an argv handed to
--- anything else takes it from here (`lib.nvim.cross.executable`). With an older lib.nvim both answer as before.

local M = {}

---@param fn "argv"|"installed"
---@return function|nil
local function lib(fn)
  local ok, executable = pcall(require, "lib.nvim.cross.executable")
  return ok and type(executable) == "table" and executable[fn] or nil
end

---`argv` with its program named by its full path, for the call that starts it.
---@param argv string[]
---@return string[]
function M.argv(argv)
  local resolve = lib("argv")
  return resolve and resolve(argv) or argv
end

---`executable(name) == 1`, without counting a file of the current folder.
---@param name string
---@return boolean
function M.installed(name)
  local installed = lib("installed")
  if installed then return installed(name) end
  return vim.fn.executable(name) == 1
end

return M
