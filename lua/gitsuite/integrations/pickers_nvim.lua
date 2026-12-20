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
---
--- Transitional: until pickers.nvim registers itself as a provider
--- (`pickers.nvim/anbieter-fuer-lib-nvim-pick-in-pickers-nvim-a0-2`), an
--- installed pickers.nvim is still reached directly through
--- `pickers.builtins.run` with the per-engine overrides below, verified
--- against the three installed engines' sources, not guessed from docs:
---   snacks:    opts.confirm          a function replaces the "git_checkout" default.
---   telescope: opts.attach_mappings  runs AFTER the picker's own default
---              (`pickers.new` composes both), so replacing
---              `actions.select_default` inside it wins.
---   fzf-lua:   opts.actions["enter"] deep-merged over the default actions table.
--- Drop `legacy_*` and `confirm_opts` once that task has landed.

local M = {}

---The `lib.nvim.pick` module, or nil when it cannot load.
---@return table|nil
local function lib_pick()
  local ok, pick = pcall(require, "lib.nvim.pick")
  if ok and type(pick) == "table" and type(pick.builtin) == "function" then return pick end
  return nil
end

---Whether pickers.nvim is installed, directly (transitional).
---@return boolean
local function legacy_installed()
  local ok_engines = pcall(require, "pickers.engines")
  local ok_builtins = pcall(require, "pickers.builtins")
  return ok_engines and ok_builtins
end

---Whether a picker may answer: a `lib.nvim.pick` provider that serves
---`git_branches`, or pickers.nvim installed (an engine may still fail to
---resolve at call time -- `branch_picker()` reports that separately via its
---return).
---@return boolean
function M.available()
  local pick = lib_pick()
  if pick then
    local ok, served = pcall(pick.available, "builtin:git_branches")
    if ok and served == true then return true end
  end
  return legacy_installed()
end

---@internal
---@param item table|nil  A snacks picker item (has `.branch`/`.commit`).
---@return string|nil
local function snacks_branch_of(item)
  return item and (item.branch or item.commit) or nil
end

---@internal
---Build the engine-specific opts that override `git_branches`' default
---checkout action to call `on_confirm(branch)` instead.
---@param engine_name string  "snacks"|"telescope"|"fzf"
---@param on_confirm fun(branch: string)
---@return table|nil opts  nil for an engine this module does not know how to override
local function confirm_opts(engine_name, on_confirm)
  if engine_name == "snacks" then
    return {
      confirm = function(picker, item)
        picker:close()
        local branch = snacks_branch_of(item)
        if branch then on_confirm(branch) end
      end,
    }
  elseif engine_name == "telescope" then
    return {
      attach_mappings = function(prompt_bufnr, _map)
        local actions = require("telescope.actions")
        local state = require("telescope.actions.state")
        actions.select_default:replace(function()
          local selection = state.get_selected_entry()
          actions.close(prompt_bufnr)
          if selection and selection.value then on_confirm(selection.value) end
        end)
        return true
      end,
    }
  elseif engine_name == "fzf" then
    return {
      actions = {
        ["enter"] = function(selected)
          local line = selected and selected[1]
          -- Same match the engine's own preview uses to pull a branch name
          -- out of `git branch -vv` output ("* branch", "  branch",
          -- "  remotes/origin/branch", "(HEAD detached at ...)").
          local branch = line and line:match("^[%*+]*%s*%(?([^%s)]+)")
          if branch then on_confirm(branch) end
        end,
      },
    }
  end
  return nil
end

---The pre-lib.nvim.pick route: pickers.nvim's own builtins (transitional).
---@param on_confirm fun(branch: string)
---@return boolean
local function legacy_branch_picker(on_confirm)
  local ok_engines, engines = pcall(require, "pickers.engines")
  if not ok_engines then return false end
  local mod, engine_name = engines.load()
  if not mod or not engine_name then return false end

  local ok_builtins, builtins = pcall(require, "pickers.builtins")
  if not ok_builtins then return false end

  local opts = confirm_opts(engine_name, on_confirm)
  if not opts then return false end

  builtins.run("git_branches", opts, engine_name)
  return true
end

---Open the `git_branches` picker through `lib.nvim.pick`, with preview,
---routing the confirmed selection through `on_confirm` instead of the
---engine's own checkout.
---@param on_confirm fun(branch: string)
---@return boolean ok  false when no picker serves `git_branches`, no engine
---resolved, or the engine has no known override -- caller should fall back.
function M.branch_picker(on_confirm)
  local pick = lib_pick()
  if pick then
    local ok, opened = pcall(pick.builtin, "git_branches", {
      on_confirm = function(value)
        if type(value) == "string" and value ~= "" then on_confirm(value) end
      end,
    })
    if ok and opened == true then return true end
  end
  return legacy_branch_picker(on_confirm)
end

return M
