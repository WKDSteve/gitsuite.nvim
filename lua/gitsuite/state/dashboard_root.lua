---@module 'gitsuite.state.dashboard_root'
---@brief The repository root the dashboard's auto-scan suggested and the user accepted, for this session.
---@description
--- `:Git dashboard` with no usable `dashboard.base_dir` shows its empty state
--- (`features/dashboard/empty.lua`), which can search the usual places for
--- clones (`features/dashboard/autoscan.lua`) and suggest a root. Accepting a
--- suggestion lands here: it is kept in memory only, for the rest of this
--- Neovim session, and never written to the user's config or environment --
--- the empty state tells the user how to make it permanent themselves.
---
--- `base_dir` wins over the configured `dashboard.base_dir` (that one is
--- what was missing or empty in the first place); `extra_paths` are the found
--- repositories that do not sit directly below `base_dir` (the dashboard's
--- scan is not recursive), merged onto the default page like the configured
--- `dashboard.extra_paths`.

---@class GitSuiteDashboardRootState
local M = {}

---@type { base_dir: string, extra_paths: string[] }|nil
local session = nil

---Uses `base_dir` (and `extra_paths`, each a repository) for the default
---dashboard page until `clear()` or the end of the session.
---@param base_dir string Absolute directory
---@param extra_paths? string[] Absolute repository paths
---@return nil
function M.set(base_dir, extra_paths)
  session = { base_dir = base_dir, extra_paths = vim.deepcopy(extra_paths or {}) }
end

---The accepted root, or nil when none was accepted this session.
---@return { base_dir: string, extra_paths: string[] }|nil
function M.get()
  if not session then return nil end
  return { base_dir = session.base_dir, extra_paths = vim.deepcopy(session.extra_paths) }
end

---Forgets the accepted root: the configured `dashboard.base_dir` applies again.
---@return nil
function M.clear()
  session = nil
end

return M
