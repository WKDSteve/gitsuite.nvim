---@module 'gitsuite.integrations.pickers_nvim'
--- Branch-switch picker bridge over `lib.nvim.pick` (LUA-05: the one module
--- that knows how a picker engine is reached --
--- `gitsuite.features.branch.switch()` degrades to `vim.ui.select` when no
--- engine answers).
---
--- `pick.builtin("git_branches", { on_confirm })` asks whichever provider is
--- registered at `lib.nvim.pick` (pickers.nvim, with snacks, telescope or
--- fzf-lua behind it) for its native branch picker and routes the confirmed
--- branch through gitsuite's own `on_confirm` (gitsuite's error handling and
--- `GitsuiteBranchSwitched`) instead of the engine's raw `git checkout`; the
--- per-engine override is the provider's job, not gitsuite's. Without a
--- provider that serves `git_branches` the call answers false and the caller
--- falls back.

local M = {}

---The `lib.nvim.pick` module, or nil when it cannot load.
---@return table|nil
local function lib_pick()
  local ok, pick = pcall(require, "lib.nvim.pick")
  if ok and type(pick) == "table" and type(pick.builtin) == "function" then return pick end
  return nil
end

---Whether a `lib.nvim.pick` provider serves `git_branches` (an engine may still
---fail to resolve at call time -- `branch_picker()` reports that separately via
---its return).
---@return boolean
function M.available()
  local pick = lib_pick()
  if not pick then return false end
  local ok, served = pcall(pick.available, "builtin:git_branches")
  return ok and served == true
end

---Open the `git_branches` picker through `lib.nvim.pick`, with preview,
---routing the confirmed selection through `on_confirm` instead of the
---engine's own checkout.
---@param on_confirm fun(branch: string)
---@return boolean ok  false when no provider serves `git_branches` -- the caller
---should fall back.
function M.branch_picker(on_confirm)
  local pick = lib_pick()
  if not pick then return false end
  local ok, opened = pcall(pick.builtin, "git_branches", {
    on_confirm = function(value)
      if type(value) == "string" and value ~= "" then on_confirm(value) end
    end,
  })
  return ok and opened == true
end

return M
