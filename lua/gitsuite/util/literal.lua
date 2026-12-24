---@module 'gitsuite.util.literal'
---@brief Paths that are real names (git's output, a buffer name, a directory entry, a stored path): never expanded.
---@description
--- `vim.fs.normalize` replaces `$NAME` in a path by the value of that environment variable, and so do `vim.fs.root`
--- and lib.nvim's `to_absolute`. That is right once for what the user types or configures. For a path that is
--- already real it names another folder: a repository `$V` becomes `val`, and the action runs there.

local M = {}

local IS_WIN = vim.fn.has("win32") == 1

---Whether `path` is left to `vim.fs.normalize` alone: absolute, or on Windows any path that names a drive (`E:`, the
---top of one as lib.nvim spells it) or starts at a root (UNC, `\\x`).
---@param path string
---@return boolean
local function rooted(path)
  if IS_WIN then return path:match("^[/\\]") ~= nil or path:match("^%a:") ~= nil end
  return path:sub(1, 1) == "/"
end

---`path` as an absolute path with forward slashes, `.`/`..` resolved and without a trailing slash. `$NAME` and a
---leading `~` are part of the name.
---@param path string
---@return string
function M.path(path)
  if not rooted(path) then
    -- `fnamemodify` resolves a leading `~`, also without a slash behind it
    path = vim.fn.fnamemodify(path:sub(1, 1) == "~" and "./" .. path or path, ":p")
  end
  return vim.fs.normalize(path, { expand_env = false })
end

---`:edit`, `:split` or `:badd` on a real path. Not through `fnameescape`: on Windows that leaves `$` alone, and the
---command then opens the file of the folder the variable names. The path is made absolute, so a name that starts with
---`+` is not read as a command. Raises what the command raises.
---@param cmd "edit"|"split"|"badd"
---@param path string
function M.ex(cmd, path)
  vim.api.nvim_cmd(
    { cmd = cmd, args = { M.path(path) }, magic = { file = false, bar = false } },
    {}
  )
end

---The nearest folder at or above `dir` that holds `marker`: `vim.fs.root` for a real path.
---@param dir string
---@param marker string
---@return string|nil
function M.root(dir, marker)
  local cur = M.path(dir)
  while true do
    if vim.uv.fs_stat(vim.fs.joinpath(cur, marker)) then return cur end
    local up = vim.fs.dirname(cur)
    if up == cur then return nil end
    cur = up
  end
end

return M
