---@module 'gitsuite.bindings'
--- Orchestrates gitsuite.nvim's bindings: usrcmds, keymaps, autocmds.
--- Single entry point `require("gitsuite").setup()` calls into.

local M = {}

---Wire up every binding for the resolved config.
---@param cfg GitSuite.Config
---@return nil
function M.register(cfg)
  require("gitsuite.bindings.usrcmds").register(cfg)

  -- After usrcmds: the keymaps point at the composer command, which must
  -- already exist.
  require("gitsuite.bindings.keymaps").register(cfg)

  require("gitsuite.bindings.autocmds").register(cfg)

  if cfg.features.ui and cfg.launchers.lazygit then
    -- GitsuiteLazygitBadd/GitsuiteLazygitReplace: lazygit's O/<C-o> nvr
    -- targets, not part of the :Git tree (see features/ui/lazygit/init.lua).
    require("gitsuite.features.ui.lazygit").setup()
  end

  -- `dashboard.fetch_poll`: the opt-in background check of which clones moved on GitHub.
  if cfg.dashboard.fetch_poll then require("gitsuite.features.dashboard.poller").setup(cfg) end

  -- `plugins.after_sync`: the optional `User LazySync` listener. "off" (the
  -- default) does not even load the integration.
  if cfg.plugins.after_sync ~= "off" then require("gitsuite.integrations.lazy").setup(cfg) end
end

return M
