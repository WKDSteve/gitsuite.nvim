-- Live check of `dashboard.fetch_on_open` over the real network (task
-- gitsuite.nvim/abnahme-dashboard-fetch-on-open-und-cli-mit-echten-repos-che, checklist section 8): three clones of the
-- public throw-away repository WKDSteve/testing-sandbox, each set one commit back (branch and origin/main), so a real
-- `git fetch` from GitHub brings one commit. :Git dashboard fetches them by itself; every row settles on ↓1 without a
-- `gf`, with one summary. `--out=path` fetches nothing. Then the remotes point at a closed port (what no network looks
-- like to git): after three failures one warning, the dashboard stays usable, no row stays on fetch.
-- The gated sheet gitsuite.dashboard-fetch-on-open covers the queue itself; this one the real network. Runs only with
-- `testing sheets run --live --sheet gitsuite.dashboard-fetch-on-open-live`.
return {
  id = "gitsuite.dashboard-fetch-on-open-live",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: :Git dashboard fetches over the real network on open, and stops after three failures offline",
  task = "gitsuite.nvim/abnahme-dashboard-fetch-on-open-und-cli-mit-echten-repos-che",
  engine = "rpc",
  sizes = { { rows = 30, cols = 120 } },
  live = {
    env = {},
    hosts = { "github.com", "127.0.0.1" },
    programs = { "git" },
    cost = "nothing: three clones and three fetches of a small public repository",
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      _G.sheet_said = {}
      if vim.fn.exists("+messagesopt") == 1 then
        vim.o.messagesopt = "wait:0,history:500"
      else
        vim.notify = function(msg) table.insert(_G.sheet_said, tostring(msg)) end
      end
      -- the display helpers of the gated sheet (its remotes are not used)
      dofile("TESTS/sheets/_gated_remotes.lua")
      _G.NAMES = { "alpha", "bravo", "charlie" }
      require("gitsuite").setup({
        progress_style = "statusline",
        dashboard = { fetch_jobs = 2, fetch_on_open = true },
      })
      -- three clones from GitHub, each set one commit back; asynchronously, the child keeps answering
      _G.cloned = 0
      local function git(args, done)
        vim.system(vim.list_extend({ "git" }, args), { text = true }, function(r)
          assert(r.code == 0, table.concat(args, " ") .. ": " .. (r.stderr or ""))
          done()
        end)
      end
      for _, name in ipairs(_G.NAMES) do
        local dir = _G.sheet_root .. "/repos/" .. name
        git({ "clone", "-q", "https://github.com/WKDSteve/testing-sandbox", dir }, function()
          git({ "-C", dir, "reset", "-q", "--hard", "HEAD~1" }, function()
            git({ "-C", dir, "update-ref", "refs/remotes/origin/main", "HEAD" }, function()
              _G.cloned = _G.cloned + 1
            end)
          end)
        end)
      end]],
      note = "gitsuite with fetch_on_open; three clones of the sandbox, one commit back",
    },
    { wait = "_G.cloned == 3", timeout = 120000, note = "the clones are there" },

    {
      lua = [[_G.out_file = _G.sheet_root .. "/out.md"
      vim.cmd("Git dashboard --out=path --to=" .. vim.fn.fnameescape(_G.out_file) .. " " .. vim.fn.fnameescape(_G.sheet_root .. "/repos"))]],
      note = ":Git dashboard --out=path",
    },
    {
      wait = [[vim.uv.fs_stat(_G.out_file) ~= nil]],
      timeout = 30000,
      note = "the Markdown is written",
    },
    {
      expect = [[(function()
        for _, name in ipairs(_G.NAMES) do
          local r = vim.system({ "git", "-C", _G.sheet_root .. "/repos/" .. name, "rev-parse", "HEAD", "origin/main" }, { text = true }):wait()
          local a, b = r.stdout:match("^(%x+)%s+(%x+)")
          if a ~= b then return false end
        end
        return true
      end)()]],
      note = "--out=path fetched nothing: origin/main is still where the clone is",
    },

    { lua = "_G.dashboard()", note = ":Git dashboard on the three clones" },
    { wait = [[_G.dwin() ~= nil]], timeout = 20000, note = "it opens at once" },
    {
      wait = [[_G.verb() == nil and _G.count("fetch") == 0 and _G.count("↓1") == 3]],
      timeout = 120000,
      note = "every row fetches from GitHub and settles by itself with its new commit (↓1), no gf",
    },
    {
      expect = [[_G.said("fetch: 3 repositories done, 3 changed, 0 unchanged")]],
      note = "one summary at the end",
    },
    { keys = "q", note = "close the dashboard" },
    { wait = [[_G.dwin() == nil]], note = "the dashboard is gone" },

    {
      lua = [[for _, name in ipairs(_G.NAMES) do
        vim.system({ "git", "-C", _G.sheet_root .. "/repos/" .. name, "remote", "set-url", "origin", "http://127.0.0.1:9/sandbox.git" }):wait()
      end
      require("gitsuite.config").get().dashboard.fetch_jobs = 1]],
      note = "no network as git sees it: the remotes point at a closed port; one fetch at a time",
    },
    { lua = "_G.dashboard()", note = ":Git dashboard again" },
    {
      wait = [[_G.said("fetch on open stopped: the first 3 fetches failed") and _G.verb() == nil]],
      timeout = 60000,
      note = "after three failures it stops, with one warning",
    },
    {
      expect = [[_G.dwin() ~= nil and _G.count("fetch") == 0 and _G.count("↓1") == 3]],
      note = "the dashboard stays usable, no row is left on fetch",
    },
    { keys = "q", note = "close the dashboard" },
  },
  manual = {
    "On the workstation (NVIM_MACHINE_ROLE=workstation) with the real $REPOS_DIR: no Falcon/EDR alert with fetch_on_open = true",
  },
}
