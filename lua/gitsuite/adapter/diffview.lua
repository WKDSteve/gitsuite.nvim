---@module 'gitsuite.adapter.diffview'
--- Adapter for sindrets/diffview.nvim -- side-by-side diff, file history.
--- Years of edge-case work, never reimplemented -- stays a pure adapter.
--- Owns its own `setup()` via `lua/plugins/git.lua` (LUA-90/92).

---@class GitSuite.Adapter.Diffview: GitSuite.Adapter
local M = { name = "diffview" }

---Loaded, or installed and loaded on demand: a plugin manager that waits for the first `:DiffviewOpen`
---defines that command up front, so the command alone says diffview is there. Nothing is loaded to find out.
---@return boolean
function M.is_available()
  return package.loaded["diffview"] ~= nil or vim.fn.exists(":DiffviewOpen") == 2
end

---@return nil
function M.open()
  require("diffview").open({})
end

---Close the current diffview tab. One that was never loaded has no tab, and is not loaded for this.
---@return nil
function M.close()
  if package.loaded["diffview"] == nil then return end
  require("diffview").close()
end

return M
