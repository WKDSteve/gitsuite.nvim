-- Feature gitsuite.config-check (TESTS/sheets/features.lua): setup() drops a wrong value and an unknown option, the default
-- stays, and :checkhealth gitsuite names both.
return {
  id = "gitsuite.config-check",
  feature = "gitsuite.config-check",
  title = "gitsuite.nvim: the health check names the options setup() did not take",
  engine = "rpc",
  sizes = { { rows = 40, cols = 120 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
require("gitsuite").setup({ dashboard = { fetch_jobs = "many" }, no_such_option = true, plugins = { fetch_jobs = 3 } })
_G.health = function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n") end]],
      note = "a wrong value, an unknown option, a right one",
    },
    {
      expect = [[type(require("gitsuite.config").get().dashboard.fetch_jobs) == "number"]],
      note = "the default stays for the wrong one",
    },
    {
      expect = [[require("gitsuite.config").get().no_such_option == nil and require("gitsuite.config").get().plugins.fetch_jobs == 3]],
      note = "the unknown one is gone, the right one is taken",
    },
    { keys = [[:checkhealth gitsuite<CR>]], note = "the health check" },
    {
      wait = [[vim.bo.filetype == "checkhealth" and _G.health():find("setup() options", 1, true) ~= nil and _G.health():find("fetch_jobs", 1, true) ~= nil]],
      timeout = 60000,
      note = "it names the wrong value",
    },
    {
      expect = [[_G.health():find("no_such_option", 1, true) ~= nil]],
      note = "and the unknown option",
    },
    { expect = [[_G.health():find("No unknown or invalid", 1, true) == nil]] },
  },
}
