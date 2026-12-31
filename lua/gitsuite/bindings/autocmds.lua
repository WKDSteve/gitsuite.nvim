---@module 'gitsuite.bindings.autocmds'
--- Autocommand registration for gitsuite.nvim.
---
--- The one consumer is `features/conflict/`: a `BufReadPost`/`BufNewFile`
--- scan for conflict markers sets up buffer-local keymaps the moment a
--- buffer actually has one, mirroring git-conflict.nvim's own
--- `setup_buffer_mappings` -- same six keys (`co`/`ct`/`cb`/`c0`/`]x`/`[x`),
--- kept 1:1 for muscle memory, buffer-local and fixed (not routed through
--- the user-configurable keymap registry the way `<leader>gb`/`<leader>lg`
--- are: these are conflict-resolution mode keys, not plugin entry points).

local map = require("lib.nvim.bindings.keymap")

local M = {}

---@internal
---@param bufnr integer
local function setup_buffer_mappings(bufnr)
  if vim.b[bufnr].gitsuite_conflict_mappings_set then return end
  vim.b[bufnr].gitsuite_conflict_mappings_set = true

  local conflict = require("gitsuite.features.conflict")
  local opts = { buffer = bufnr, silent = true }

  -- `ct`, `cb` and `c0` are Vim's own once the last conflict is resolved. They are not unmapped
  -- then: an undo brings a conflict back, and no BufReadPost with it.
  local expr = { buffer = bufnr, silent = true, expr = true }
  local function choose(lhs, keep)
    map("n", lhs, function()
      if not conflict.has_conflicts(bufnr) then return lhs end
      return ('<Cmd>lua require("gitsuite.features.conflict").choose("%s")<CR>'):format(keep)
    end, expr, "[gitsuite] Conflict: choose " .. keep)
  end
  choose("co", "ours")
  choose("ct", "theirs")
  choose("cb", "both")
  choose("c0", "none")
  map("n", "]x", function()
    conflict.next()
  end, opts, "[gitsuite] Conflict: next")
  map("n", "[x", function()
    conflict.prev()
  end, opts, "[gitsuite] Conflict: previous")
end

---Soft listener for reposcope.nvim's `User ReposcopeCloned`: an open dashboard re-reads
---its page, so a fresh clone appears. Without reposcope the event never fires -- no change.
---@return nil
function M.register_cloned()
  local group = vim.api.nvim_create_augroup("gitsuite_repo_cloned", { clear = true })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "ReposcopeCloned",
    desc = "[gitsuite] Re-read the open dashboard after a reposcope clone",
    callback = function()
      if not package.loaded["gitsuite.features.dashboard.view"] then return end
      require("gitsuite.features.dashboard.view").on_repo_cloned()
    end,
  })
end

---@param cfg GitSuite.Config
function M.register(cfg)
  M.register_cloned()
  if not cfg.features.conflict then return end

  local group = vim.api.nvim_create_augroup("gitsuite_conflict_scan", { clear = true })
  vim.api.nvim_create_autocmd({ "BufReadPost", "BufNewFile" }, {
    group = group,
    desc = "[gitsuite] Scan for merge-conflict markers, highlight + bind if found",
    callback = function(args)
      -- Cheap guard before the scan itself: conflict markers are a file-
      -- buffer concept, never meaningful in a terminal/quickfix/help/scratch
      -- buffer, so there is no reason to read + parse those at all.
      if vim.bo[args.buf].buftype ~= "" then return end

      -- One scan, not two: has_conflicts() + refresh() used to each
      -- independently read and re-parse the whole buffer for any buffer
      -- that DOES have a conflict. refresh() already returns the regions
      -- it found, so that single call answers both "are there any" and
      -- "highlight them" at once.
      M.attach_conflict(args.buf)
    end,
  })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = group,
    desc = "[gitsuite] Re-define the conflict colours, which a colorscheme clears",
    callback = function()
      local highlights = package.loaded["gitsuite.features.conflict.highlights"]
      if highlights then highlights.on_colorscheme() end
    end,
  })
end

---Highlights the conflict regions of `bufnr` and, when it has any, binds the conflict keys on it
---(once per buffer). The same as a freshly read buffer gets; for a caller that opens a conflicted
---file which may already be loaded, so no `BufReadPost` fires (the status panel).
---@param bufnr integer
---@return GitSuite.Conflict.Region[] regions
function M.attach_conflict(bufnr)
  local regions = require("gitsuite.features.conflict").refresh(bufnr)
  if #regions > 0 then setup_buffer_mappings(bufnr) end
  return regions
end

return M
