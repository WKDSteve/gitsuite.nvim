-- Live check of the shared fetch of a clone and its linked worktrees (task gitsuite.nvim/sheets-fuer-dashboard-fetch-no-fetch-geteilten):
-- a directory made by `git worktree add` shares `refs/remotes` with its clone, so the page fetches that remote once. Two clones
-- with gated local remotes (`_gated_remotes.lua`, no network) and a linked worktree of the first one: the worktree reads the
-- gate of its clone, so a second fetch would wait at the same closed gate.
-- Steps: the page opens with fetch_on_open and the three rows all show a fetch in progress; the gates open: all three settle, the
-- report says one of the pair (clone or worktree, whichever started first) was fetched with the other, and the summary
-- counts the three rows.
-- Sabotage: without `worktrees.share_fetch` in `fetch_pipeline` (features/dashboard/view.lua) the worktree starts a fetch of its
-- own and the row never says "fetched with".
return {
  id = "gitsuite.dashboard-fetch-worktree",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: a clone and its worktree fetch the remote once (local remotes)",
  task = "gitsuite.nvim/sheets-fuer-dashboard-fetch-no-fetch-geteilten",
  engine = "rpc",
  sizes = { { rows = 30, cols = 120 } },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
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
      _G.NAMES = { "alpha", "bravo", "alpha-wt" }
      require("gitsuite").setup({
        progress_style = "statusline",
        dashboard = { fetch_jobs = 3, fetch_on_open = true },
      })]],
      note = "the helpers; the rows are alpha, bravo and alpha-wt",
    },
    {
      lua = "_G.build_template()",
      note = "the template: a bare remote and a clone one commit behind it",
    },
    { wait = "_G.template_ready()", timeout = 20000, note = "the template is built" },
    {
      lua = [[_G.make("alpha"); _G.make("bravo")
      local res = vim.system({ "git", "-C", _G.sheet_root .. "/repos/alpha", "-c", "user.name=sheet",
        "-c", "user.email=sheet@example.invalid", "worktree", "add", "-q", "-b", "wt", "../alpha-wt" },
        { text = true, timeout = 8000 }):wait()
      assert(res.code == 0, res.stderr)]],
      note = "two clones with closed gates, and a linked worktree of alpha",
    },

    { lua = "_G.dashboard()", note = ":Git dashboard on the three rows" },
    {
      wait = [[_G.dwin() ~= nil and _G.count("fetch") == 3]],
      timeout = 20000,
      note = "all three rows are fetching or waiting for a fetch",
    },
    {
      lua = [[_G.release("alpha"); _G.release("bravo")]],
      note = "the gates open (the worktree has none of its own: it reads alpha's)",
    },
    {
      wait = [[_G.verb() == nil and _G.count("fetch") == 0 and _G.row("alpha"):find("↓1", 1, true) ~= nil
        and _G.row("bravo"):find("↓1", 1, true) ~= nil]],
      timeout = 30000,
      note = "through: the clones show their new commit",
    },
    {
      expect = [[_G.said("fetch: 3 repositories done, 2 changed, 1 skipped, 0 unchanged")]],
      note = "one summary counts the three rows: the worktree is the skipped one",
    },
    {
      expect = [[_G.said("alpha-wt: fetched with alpha") or _G.said("alpha: fetched with alpha-wt")]],
      note = "the report names who fetched for whom (the first of the pair to start, which the scan order decides)",
    },
    {
      expect = [[(vim.fn.execute("messages") .. table.concat(_G.sheet_said, " | ")):find("0 unchanged in %d+,%d s") ~= nil]],
      note = "and how long it took",
    },
    { keys = "q", note = "close the dashboard" },
    { wait = [[_G.dwin() == nil]], note = "the dashboard is gone" },
  },
  manual = {},
}
