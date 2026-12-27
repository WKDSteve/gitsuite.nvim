-- Live check of the marks of `:Git dashboard` on real clones with local remotes: `<Tab>` marks a row and goes down, and
-- `gf` then fetches the marked repository only and says so in its question.
return {
  id = "gitsuite.dashboard-marked-g-keys",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: <Tab> marks a repository, and gf then fetches the marked one only",
  sizes = { { rows = 30, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "git is not installed" },
  },
  steps = {
    {
      lua = [[dofile("TESTS/sheets/_dashboard_rows.lua")
      require("gitsuite").setup({ progress_style = "statusline", dashboard = { fetch_on_open = false } })
      _G.build_template()]],
      note = "gitsuite set up, a template of a remote and a clone one commit behind it",
    },
    { wait = "_G.template_ready()", timeout = 20000, note = "the template is built" },
    { lua = [[_G.start({ "alpha", "bravo" })]], timeout = 30000, note = "two clones" },
    { keys = ":Git dashboard <C-r>=v:lua.repos_dir()<CR><CR>", note = "the dashboard" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("bravo") ~= ""
        and not (_G.row("alpha") .. _G.row("bravo")):find("scanning", 1, true)]],
      timeout = 20000,
      note = "the rows are read",
    },
    { lua = [[_G.goto_row("alpha")]], note = "the cursor on alpha" },
    { keys = "<Tab>", note = "mark it and go down" },
    {
      wait = [[_G.row("alpha"):find("✓", 1, true) ~= nil]],
      timeout = 5000,
      note = "alpha is marked",
    },
    { keys = "gf", note = "fetch" },
    {
      wait = [[_G.asking("Only the 1 marked of 2 repositories.")]],
      timeout = 20000,
      note = "the question names the marked repository",
    },
    {
      expect = [[_G.asking("Fetch 1 marked repository?")]],
      note = "and counts one",
    },
  },
}
