-- Live check of `:Git dashboard --fetch` and `--no-fetch` (task gitsuite.nvim/sheets-fuer-dashboard-fetch-no-fetch-geteilten):
-- the flags decide per opening whether the page fetches, whatever `dashboard.fetch_on_open` says. Two clones with
-- gated local remotes (`_gated_remotes.lua`, no network): a gate that stays closed keeps a fetch on its row
-- ("fetch..."), so a row that never shows it was never fetched.
-- Steps: fetch_on_open = false and a plain `:Git dashboard`: nothing fetches. fetch_on_open = true and `--no-fetch`:
-- nothing fetches. fetch_on_open = false and `--fetch`: both rows fetch, the gates open, the rows settle with their new
-- commit and one summary names how long it took. Both flags together are refused with a message and no dashboard.
-- Sabotage: `local fetch_wanted = nil` in `M.show` of features/dashboard/init.lua turns the third case red; dropping the
-- `--no-fetch` branch of the command in bindings/usrcmds.lua the second.
return {
  id = "gitsuite.dashboard-fetch-flag",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: :Git dashboard --fetch / --no-fetch decide per opening (local remotes)",
  task = "gitsuite.nvim/sheets-fuer-dashboard-fetch-no-fetch-geteilten",
  engine = "rpc",
  sizes = { { rows = 30, cols = 120 } },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      -- see dashboard-fetch-on-open: no hit-enter prompt; Neovim before 0.11 keeps the notifications in a list
      _G.sheet_said = {}
      if vim.fn.exists("+messagesopt") == 1 then
        vim.o.messagesopt = "wait:0,history:500"
      else
        vim.notify = function(msg) table.insert(_G.sheet_said, tostring(msg)) end
      end]],
      note = "no intro, no ruler; no hit-enter prompt",
    },
    {
      lua = [[dofile("TESTS/sheets/_gated_remotes.lua")
      _G.NAMES = { "alpha", "bravo" }
      require("gitsuite").setup({
        progress_style = "statusline",
        dashboard = { fetch_jobs = 2, fetch_on_open = false },
      })]],
      note = "the helpers, two clones; fetch_on_open is off",
    },
    {
      lua = "_G.build_template()",
      note = "the template: a bare remote and a clone one commit behind it",
    },
    { wait = "_G.template_ready()", timeout = 20000, note = "the template is built" },
    {
      lua = "for _, name in ipairs(_G.NAMES) do _G.make(name) end",
      note = "two clones, every fetch gated (and closed)",
    },

    { lua = "_G.dashboard()", note = ":Git dashboard, fetch_on_open off" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("bravo") ~= ""]],
      timeout = 20000,
      note = "the page is up with both rows",
    },
    { settle = 20000, note = "time enough for a fetch to start, were there one" },
    {
      expect = [[_G.count("fetch") == 0 and _G.verb() == nil]],
      note = "nothing fetches: the setting is off",
    },
    { keys = "q", note = "close the dashboard" },
    { wait = [[_G.dwin() == nil]], note = "the dashboard is gone" },

    {
      lua = [[require("gitsuite.config").get().dashboard.fetch_on_open = true
      vim.cmd("Git dashboard --no-fetch " .. vim.fn.fnameescape(_G.sheet_root .. "/repos"))]],
      note = "fetch_on_open on, but :Git dashboard --no-fetch",
    },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("bravo") ~= ""]],
      timeout = 20000,
      note = "the page is up with both rows",
    },
    { settle = 20000, note = "time enough for a fetch to start, were there one" },
    {
      expect = [[_G.count("fetch") == 0 and _G.verb() == nil]],
      note = "nothing fetches: --no-fetch wins over the setting",
    },
    { keys = "q", note = "close the dashboard" },
    { wait = [[_G.dwin() == nil]], note = "the dashboard is gone" },

    {
      lua = [[require("gitsuite.config").get().dashboard.fetch_on_open = false
      vim.cmd("Git dashboard --fetch " .. vim.fn.fnameescape(_G.sheet_root .. "/repos"))]],
      note = "fetch_on_open off again, but :Git dashboard --fetch",
    },
    {
      wait = [[_G.dwin() ~= nil and _G.count("⟳ fetch...") == 2]],
      timeout = 20000,
      note = "both rows fetch: --fetch wins over the setting",
    },
    {
      lua = "for _, name in ipairs(_G.NAMES) do _G.release(name) end",
      note = "the gates open",
    },
    {
      wait = [[_G.verb() == nil and _G.count("fetch") == 0 and _G.count("↓1") == 2]],
      timeout = 30000,
      note = "through: both rows settle with their new commit",
    },
    {
      expect = [[_G.said("fetch: 2 repositories done, 2 changed, 0 unchanged")]],
      note = "one summary at the end",
    },
    {
      expect = [[(vim.fn.execute("messages") .. table.concat(_G.sheet_said, " | ")):find("0 unchanged in %d+,%d s") ~= nil]],
      note = "the summary says how long it took (seconds with one decimal and a comma)",
    },
    { keys = "q", note = "close the dashboard" },
    { wait = [[_G.dwin() == nil]], note = "the dashboard is gone" },

    {
      lua = [[_G.refused = select(2, pcall(vim.cmd, "Git dashboard --fetch --no-fetch " .. vim.fn.fnameescape(_G.sheet_root .. "/repos")))]],
      note = "both flags together",
    },
    {
      expect = [[tostring(_G.refused):find("--fetch and --no-fetch contradict each other", 1, true) ~= nil]],
      note = "refused with a message",
    },
    { expect = [[_G.dwin() == nil]], note = "no dashboard opens" },
  },
  manual = {},
}
