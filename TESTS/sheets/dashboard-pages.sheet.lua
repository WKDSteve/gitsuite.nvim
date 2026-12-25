-- Live check of `a` and `x` on `:Git dashboard`: they add a repository to the page and take one off it. That is kept in the
-- state file of gitsuite, never in the repositories themselves.
return {
  id = "gitsuite.dashboard-pages",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: a adds a repository to the dashboard page, x takes one off, and the next dashboard remembers",
  sizes = { { rows = 30, cols = 120 } },
  prompts = "real",
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "git is not installed" },
  },
  steps = {
    {
      lua = [[dofile("TESTS/sheets/_dashboard_rows.lua")
      require("gitsuite").setup({ progress_style = "statusline", dashboard = { fetch_on_open = false, base_dir = _G.repos_dir() } })
      _G.build_template()]],
      note = "gitsuite set up, a template of a remote and a clone one commit behind it",
    },
    { wait = "_G.template_ready()", timeout = 20000, note = "the template is built" },
    {
      lua = [[_G.start({ "alpha", "bravo" })
      _G.make("outside")
      vim.fn.rename(_G.clone("outside"), _G.sheet_root .. "/outside")]],
      note = "two clones on the page, one beside it",
    },
    { keys = ":Git dashboard<CR>", note = "the dashboard" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("bravo") ~= ""
        and not (_G.row("alpha") .. _G.row("bravo")):find("scanning", 1, true)]],
      timeout = 20000,
      note = "the rows are read",
    },
    { expect = [[_G.row("outside") == ""]], note = "the third one is not on it" },
    { lua = [[_G.goto_row("bravo")]], note = "the cursor on bravo" },
    { keys = "x", note = "take it off the page" },
    { wait = [[_G.asking('Remove "bravo" from this dashboard page?')]], note = "it asks first" },
    { keys = "y", note = "yes" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("bravo") == ""]],
      timeout = 20000,
      note = "the row is gone",
    },
    {
      expect = [[vim.fn.isdirectory(_G.clone("bravo") .. "/.git") == 1]],
      note = "the repository is not",
    },
    { input = "a", note = "add one: it asks for the path" },
    { input = "<C-r>=v:lua.repos_dir()<CR>/../outside<CR>", note = "type it" },
    { wait = [[_G.row("outside") ~= ""]], timeout = 20000, note = "the row is there" },
    { keys = "q", note = "close the dashboard" },
    { keys = ":Git dashboard<CR>", note = "open it again" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("outside") ~= ""]],
      timeout = 20000,
      note = "the added one is remembered",
    },
    { expect = [[_G.row("bravo") == ""]], note = "and so is the removed one" },
  },
}
