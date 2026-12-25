-- Live check of the keys for one row of `:Git dashboard` on real clones with local remotes: `p` pushes the row under the
-- cursor, `S` shows its git status, `<CR>` opens its README and `q` there comes back to the row.
return {
  id = "gitsuite.dashboard-row-keys",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: p pushes one repository, S shows its status, <CR> opens its README and q comes back",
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
      _G.prep(_G.clone("bravo"), "fetch", "-q")
      _G.prep(_G.clone("bravo"), "merge", "-q", "--ff-only", "origin/main")
      vim.fn.writefile({ "# bravo", "", "the readme" }, _G.clone("bravo") .. "/README.md")
      _G.prep(_G.clone("bravo"), "add", "README.md")
      _G.prep(_G.clone("bravo"), "commit", "-q", "-m", "a readme")
      vim.fn.writefile({ "x" }, _G.clone("alpha") .. "/new.txt")]],
      timeout = 30000,
      note = "bravo has a commit to push, alpha an untracked file",
    },
    { keys = ":Git dashboard <C-r>=v:lua.repos_dir()<CR><CR>", note = "the dashboard" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("bravo") ~= ""
        and not (_G.row("alpha") .. _G.row("bravo")):find("scanning", 1, true)]],
      timeout = 20000,
      note = "the rows are read",
    },
    { lua = [[_G.goto_row("bravo")]], note = "the cursor on bravo" },
    { keys = "p", note = "push it" },
    { wait = [[_G.said("bravo: push done")]], timeout = 20000, note = "the user is told" },
    {
      expect = [[_G.subject(_G.remote("bravo")) == "a readme"]],
      note = "the commit is on the remote",
    },
    {
      expect = [[_G.subject(_G.remote("alpha")) == "second"]],
      note = "the other remote is untouched",
    },
    { lua = [[_G.goto_row("alpha")]], note = "the cursor on alpha" },
    { keys = "S", note = "its status" },
    {
      wait = [[_G.asking("?? new.txt")]],
      timeout = 20000,
      note = "a popup names the untracked file",
    },
    {
      expect = [[_G.asking("Recent commits") and _G.asking("first")]],
      note = "and the newest commits",
    },
    { keys = "q", note = "close it" },
    { expect = [[not _G.asking("Recent commits")]], note = "the popup is gone" },
    { lua = [[_G.goto_row("bravo")]], note = "the cursor on bravo" },
    { keys = "<CR>", note = "open" },
    { wait = [[_G.asking('Open README.md of "bravo"?')]], note = "it asks what" },
    { keys = "<CR>", note = "the README" },
    {
      wait = [[vim.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "# bravo"]],
      note = "is the current buffer",
    },
    { expect = "_G.dwin() == nil", note = "the dashboard made room" },
    { keys = "q", note = "back" },
    { wait = "_G.dwin() ~= nil", timeout = 20000, note = "the dashboard is there again" },
    {
      wait = [[vim.api.nvim_get_current_line():find(" bravo ", 1, true) ~= nil]],
      timeout = 20000,
      note = "on the row it was left from, not the first",
    },
  },
}
