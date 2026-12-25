-- Live check of `:Git dashboard update` and `gP` with real clones and local remotes, one of them with commits on both sides:
-- the others move, the diverged one is named and left as it is, never merged.
return {
  id = "gitsuite.dashboard-diverged",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: :Git dashboard update and gP leave a diverged repository alone, without a merge",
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
    {
      lua = [[_G.start({ "alpha", "bravo" })
      _G.prep(_G.clone("bravo"), "commit", "-q", "--allow-empty", "-m", "local")]],
      timeout = 30000,
      note = "alpha is one commit behind, bravo has one of its own besides",
    },
    { keys = ":Git dashboard update <C-r>=v:lua.repos_dir()<CR><CR>", note = "update the folder" },
    {
      wait = [[_G.said("Updated 1, 1 failed in")]],
      timeout = 30000,
      note = "one went well, one did not",
    },
    {
      expect = [[_G.said("bravo: diverged: 1 ahead, 1 behind - not fast-forwarded")]],
      note = "it is named, with how far it is off",
    },
    { expect = [[not _G.said("hint:")]], note = "without git's hints" },
    { expect = [[_G.subject(_G.clone("alpha")) == "second"]], note = "alpha has the new commit" },
    { expect = [[_G.subject(_G.clone("bravo")) == "local"]], note = "bravo stands where it stood" },
    {
      expect = [[_G.prep(_G.clone("bravo"), "log", "--merges", "--format=%s") == ""]],
      note = "nothing was merged",
    },
    {
      lua = [[_G.remote_commit("alpha", "third"); _G.prep(_G.clone("alpha"), "fetch", "-q")]],
      timeout = 30000,
      note = "alpha is behind again",
    },
    { keys = ":Git dashboard <C-r>=v:lua.repos_dir()<CR><CR>", note = "the dashboard" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("bravo") ~= ""
        and not (_G.row("alpha") .. _G.row("bravo")):find("scanning", 1, true)]],
      timeout = 20000,
      note = "the rows are read",
    },
    { keys = "gP", note = "pull those that are behind" },
    { wait = [[_G.asking("Only behind (1)")]], note = "it asks which: alpha is behind" },
    {
      expect = [[_G.asking("diverged") and _G.asking("NOT SYNCED")]],
      note = "bravo is listed as not synced",
    },
    { keys = "<CR>", note = "only those behind" },
    {
      wait = [[_G.subject(_G.clone("alpha")) == "third" and _G.verb() == nil]],
      timeout = 30000,
      note = "alpha is pulled",
    },
    {
      expect = [[_G.subject(_G.clone("bravo")) == "local"]],
      note = "bravo still stands where it stood",
    },
    {
      expect = [[_G.prep(_G.clone("bravo"), "log", "--merges", "--format=%s") == ""]],
      note = "nothing was merged",
    },
  },
}
