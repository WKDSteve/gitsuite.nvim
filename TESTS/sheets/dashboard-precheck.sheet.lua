-- Live check of `dashboard.fetch_precheck = "github"` with real fetches (task
-- gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor, "GitHub-Vorabcheck"). The clones name github.com as
-- their origin, git takes them from local remotes (url.<base>.insteadOf), and GitHub's answer comes from those same
-- remotes: no network, no token. alpha has a new commit on the default branch, bravo has nothing new, charlie stands
-- on a feature branch, delta's origin is not on GitHub. Then the same without a token: `gh` is a stand-in that prints
-- none.
return {
  id = "gitsuite.dashboard-precheck",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: the GitHub precheck saves only the fetch that brings nothing, and without a token none",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 30, cols = 120 } },
  fakes = { "gh" },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      _G.sheet_said = {}
      if vim.fn.exists("+messagesopt") == 1 then
        vim.o.messagesopt = "wait:0,history:500"
      else
        vim.notify = function(msg) table.insert(_G.sheet_said, tostring(msg)) end
      end
      dofile("TESTS/sheets/_gated_remotes.lua")
      _G.NAMES = { "alpha", "bravo", "charlie", "delta" }
      require("gitsuite").setup({
        progress_style = "statusline",
        dashboard = { fetch_on_open = false, fetch_precheck = "github" },
      })
      _G.sh = function(dir, ...)
        local argv = { "git", "-c", "commit.gpgsign=false", "-C", dir }
        vim.list_extend(argv, { ... })
        local res = vim.system(argv, { text = true, timeout = 20000 }):wait()
        assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. (res.stderr or ""))
        return vim.trim(res.stdout or "")
      end
      _G.clone = function(name) return _G.sheet_root .. "/repos/" .. name end
      _G.fetched = function(name) return vim.uv.fs_stat(_G.clone(name) .. "/.git/FETCH_HEAD") ~= nil end
      _G.tip = function(name) return _G.sh(_G.clone(name), "rev-parse", "origin/main") end
      _G.remote_tip = function(name)
        return _G.sh(_G.sheet_root .. "/remotes/" .. name .. ".git", "rev-parse", "main")
      end
      _G.behind = function()
        for _, name in ipairs(_G.NAMES) do os.remove(_G.clone(name) .. "/.git/FETCH_HEAD") end
      end]],
      note = "gitsuite with the precheck on",
    },
    { lua = "_G.build_template()" },
    { wait = "_G.template_ready()", timeout = 20000 },
    {
      lua = [[for _, name in ipairs(_G.NAMES) do _G.make(name); _G.release(name) end
      local base = _G.sheet_root .. "/remotes/"
      base = "file://" .. (base:sub(1, 1) == "/" and "" or "/") .. base
      for _, name in ipairs({ "alpha", "bravo", "charlie" }) do
        _G.sh(_G.clone(name), "config", "url." .. base .. ".insteadOf", "https://github.com/sheet/")
        _G.sh(_G.clone(name), "config", "remote.origin.url", "https://github.com/sheet/" .. name .. ".git")
      end
      _G.sh(_G.clone("bravo"), "pull", "-q", "--ff-only")
      _G.sh(_G.clone("charlie"), "checkout", "-q", "-b", "feature")
      _G.behind()]],
      timeout = 30000,
      note = "bravo is level with its remote, charlie is on a feature branch, delta keeps its local origin",
    },
    {
      lua = [[local precheck = require("gitsuite.features.dashboard.precheck")
      _G.real_token, _G.asked = precheck.token, {}
      precheck.token = function() return "sheet" end
      precheck.request = function(_, opts, done)
        local data = {}
        for alias, name in vim.json.decode(opts.body).query:gmatch('(r%d+): repository%(owner: "sheet", name: "(%w+)"%)') do
          table.insert(_G.asked, name)
          data[alias] = { defaultBranchRef = { name = "main", target = { oid = _G.remote_tip(name) } } }
        end
        vim.schedule(function() done({ data = { data = data } }) end)
      end]],
      note = "GitHub answers with the tips of the remotes",
    },

    { lua = "_G.dashboard()" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("delta") ~= "" and _G.count("clean") == 4]],
      timeout = 20000,
    },
    { keys = "gf" },
    { wait = [[_G.asking("Fetch 4 repositories in this dashboard?")]] },
    { keys = "y" },
    {
      wait = [[_G.verb() == nil and _G.said("GitHub precheck: 1 of 4 fetches saved")]],
      timeout = 30000,
      note = "one fetch saved, and the closing message says so",
    },
    {
      wait = [[_G.row("alpha"):find("↓1", 1, true) ~= nil and _G.fetched("alpha")]],
      timeout = 10000,
      note = "the clone with a new commit on GitHub is fetched and shows that it is behind",
    },
    {
      expect = [[not _G.fetched("bravo") and not _G.row("bravo"):find("↓", 1, true)]],
      note = "the one with nothing new is not fetched",
    },
    {
      expect = [[_G.fetched("charlie") and _G.tip("charlie") == _G.remote_tip("charlie")]],
      note = "a clone on a feature branch is fetched as before",
    },
    {
      expect = [[_G.fetched("delta") and _G.row("delta"):find("↓1", 1, true) ~= nil and not vim.tbl_contains(_G.asked, "delta")]],
      note = "so is one that is not on GitHub, and GitHub is not asked about it",
    },

    {
      lua = [[local precheck = require("gitsuite.features.dashboard.precheck")
      precheck.token = _G.real_token
      vim.env.GITHUB_TOKEN, vim.env.GH_TOKEN = nil, nil
      _G.asked = {}
      _G.behind()]],
      note = "now without a token: the real lookup, gh prints none",
    },
    { keys = "gf" },
    { wait = [[_G.asking("Fetch 4 repositories in this dashboard?")]] },
    { keys = "y" },
    {
      wait = [[_G.verb() == nil and _G.said("GitHub precheck fell back to fetching: no GitHub token (")]],
      timeout = 30000,
      note = "the message names the reason",
    },
    {
      expect = [[_G.fetched("alpha") and _G.fetched("bravo") and _G.fetched("charlie") and _G.fetched("delta") and #_G.asked == 0]],
      note = "everything is fetched, GitHub was not asked",
    },
    { keys = "q" },
    { wait = [[_G.dwin() == nil]] },
  },
}
