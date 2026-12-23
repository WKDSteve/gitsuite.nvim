-- Live check of `plugins.after_sync` with the real lazy.nvim (task gitsuite.nvim/live-test-checklist, ":Lazy
-- sync-Hook"): gitsuite is loaded by the sync itself (`event = "User LazySync"`), so this is the case the specs only
-- read out of lazy.nvim's source. One plugin comes from a local remote that gets a new commit; root, lockfile and
-- state are folders of the sheet, nothing of the user's lazy.nvim is touched and no network is used. Needs a
-- lazy.nvim clone: $LAZY_NVIM_DIR, or the one below the data folder of the user's Neovim.
local LAZY = [[(function()
  local dirs = { vim.env.LAZY_NVIM_DIR or "" }
  if vim.env.LOCALAPPDATA then dirs[#dirs + 1] = vim.env.LOCALAPPDATA .. "/nvim-data/lazy/lazy.nvim" end
  if vim.env.USERPROFILE then dirs[#dirs + 1] = vim.env.USERPROFILE .. "/AppData/Local/nvim-data/lazy/lazy.nvim" end
  if vim.env.HOME then dirs[#dirs + 1] = vim.env.HOME .. "/.local/share/nvim/lazy/lazy.nvim" end
  for _, d in ipairs(dirs) do
    if d ~= "" and vim.uv.fs_stat(d .. "/lua/lazy/init.lua") then return vim.fs.normalize(d) end
  end
end)()]]

return {
  id = "gitsuite.lazy-sync-real",
  feature = "gitsuite.lazy-sync-hook",
  title = "gitsuite.nvim: after a real :Lazy sync one toast, the stored report, and with open the report itself",
  task = "gitsuite.nvim/live-test-checklist",
  engine = "rpc",
  sizes = { { rows = 40, cols = 120 } },
  requires = { { lua = LAZY .. " ~= nil", reason = "no lazy.nvim clone found" } },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      if vim.fn.exists("+messagesopt") == 1 then vim.o.messagesopt = "wait:0,history:500" end
      local root = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(root .. "/work", "p")
      _G.sheet_root = root
      local date = os.date("!%Y-%m-%dT12:00:00Z", os.time() - 86400)
      _G.sh = function(dir, ...)
        local argv = { "git", "-c", "user.name=sheet", "-c", "user.email=sheet@example.invalid",
          "-c", "commit.gpgsign=false", "-C", dir }
        vim.list_extend(argv, { ... })
        local res = vim.system(argv, { text = true, timeout = 20000,
          env = { GIT_AUTHOR_DATE = date, GIT_COMMITTER_DATE = date } }):wait()
        assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. (res.stderr or ""))
      end
      _G.commit = function(subject)
        _G.sh(root .. "/work", "commit", "-q", "--allow-empty", "-m", subject)
        _G.sh(root .. "/work", "push", "-q", root .. "/demo.git", "main")
      end
      -- a state younger than two minutes is part of an install, not the one before an update: the clone gets older
      _G.age = function()
        local log = root .. "/lazy/demo/.git/logs/HEAD"
        local lines = vim.fn.readfile(log)
        for i, l in ipairs(lines) do
          lines[i] = l:gsub("> (%d+) ", function(t) return ("> %d "):format(tonumber(t) - 3600) end)
        end
        table.insert(lines, "")
        vim.fn.writefile(lines, log, "b")
      end
      _G.sh(root, "init", "-q", "--bare", "-b", "main", root .. "/demo.git")
      _G.sh(root .. "/work", "init", "-q", "-b", "main")
      vim.fn.mkdir(root .. "/work/lua", "p")
      vim.fn.writefile({ "return {}" }, root .. "/work/lua/demo.lua")
      _G.sh(root .. "/work", "add", ".")
      _G.commit("feat: first")]],
      timeout = 60000,
      note = "a plugin with one commit in a local remote",
    },
    {
      lua = [[local lazy = ]]
        .. LAZY
        .. [[

      vim.opt.runtimepath:prepend(lazy)
      _G.toasts = {}
      local popup = require("lib.nvim.notify").popup
      local deliver = popup.deliver
      popup.deliver = function(msg, level, opts)
        if opts and opts.source == "gitsuite" then table.insert(_G.toasts, msg) end
        return deliver(msg, level, opts)
      end
      local root = _G.sheet_root
      local demo = "file://" .. (root:sub(1, 1) == "/" and "" or "/") .. root .. "/demo.git"
      require("lazy").setup({
        { url = demo, name = "demo", branch = "main", lazy = true },
        {
          dir = vim.fn.getcwd(), name = "gitsuite.nvim", event = "User LazySync",
          config = function() require("gitsuite").setup({ plugins = { after_sync = "toast" } }) end,
        },
      }, {
        root = root .. "/lazy", lockfile = root .. "/lazy-lock.json", state = root .. "/lazy-state.json",
        git = { filter = false }, rocks = { enabled = false }, pkg = { enabled = false },
        readme = { enabled = false }, checker = { enabled = false }, change_detection = { enabled = false },
        install = { missing = true, colorscheme = {} },
        performance = { cache = { enabled = false }, reset_packpath = false, rtp = { reset = false } },
      })]],
      timeout = 60000,
      note = "the real lazy.nvim installs it; gitsuite is to load on User LazySync",
    },
    {
      wait = [[vim.uv.fs_stat(_G.sheet_root .. "/lazy/demo/lua/demo.lua") ~= nil and not require("lazy.manage.runner")._running]],
      timeout = 30000,
      note = "the plugin is installed",
    },
    { expect = [[package.loaded["gitsuite"] == nil]], note = "gitsuite is not loaded yet" },
    {
      lua = [[_G.age(); _G.commit("feat: second"); _G.commit("fix: third")]],
      timeout = 30000,
      note = "two new commits",
    },
    { keys = ":Lazy sync<CR>" },
    {
      wait = [[#_G.toasts > 0]],
      timeout = 40000,
      note = "the sync loads gitsuite, and a toast follows",
    },
    {
      expect = [[_G.toasts[1]:find("^plugins: 1 of %d+ updated, 2 commits %-> :Git plugins report %-%-last$") ~= nil]],
      note = "it names what the sync brought and where the report is",
    },
    {
      expect = [[vim.bo.filetype == "lazy"]],
      note = "the focus stays in lazy.nvim's window",
    },
    { lua = [[_G.later = false; vim.defer_fn(function() _G.later = true end, 700)]] },
    { wait = [[_G.later]], note = "longer than the hook's debounce" },
    { expect = [[#_G.toasts == 1]], note = "one toast, not two" },
    { keys = "q", note = "close lazy.nvim's window" },
    { wait = [[vim.bo.filetype ~= "lazy"]] },

    { keys = ":Git plugins report --last<CR>" },
    {
      wait = [[(function()
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
          if text:find("demo", 1, true) then return true end
        end
        return false
      end)()]],
      timeout = 10000,
      note = "the stored report names the plugin",
    },
    {
      lua = [[vim.cmd("silent! only!"); vim.cmd("silent! tabonly!"); vim.cmd("checkhealth gitsuite")]],
      timeout = 60000,
    },
    {
      wait = [[table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find("lazy integration: toast (listening on User LazySync)", 1, true) ~= nil]],
      timeout = 30000,
      note = ":checkhealth says that the hook listens",
    },

    {
      lua = [[vim.cmd("silent! tabonly!"); vim.cmd("enew!")
      _G.toasts = {}]],
      note = "a second sync, nothing new",
    },
    { keys = ":Lazy sync<CR>" },
    {
      wait = [[_G.toasts[1] ~= nil and _G.toasts[1]:find("^plugins: the sync updated nothing %(%d+ checked%)$") ~= nil]],
      timeout = 40000,
      note = "the toast says that nothing was updated",
    },
    { keys = "q" },
    { wait = [[vim.bo.filetype ~= "lazy"]] },

    {
      lua = [[_G.age(); _G.commit("feat: fourth")
      -- (setup() counts once per session)
      require("gitsuite.integrations.lazy").setup(require("gitsuite.config").setup({ plugins = { after_sync = "open" } }))
      _G.toasts = {}]],
      timeout = 30000,
      note = 'after_sync = "open", and one more commit',
    },
    { keys = ":Lazy sync<CR>" },
    {
      wait = [[(function()
        local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
        return vim.bo.filetype ~= "lazy" and text:find("demo", 1, true) ~= nil and #_G.toasts == 1
      end)()]],
      timeout = 40000,
      note = "the report opens on its own",
    },
  },
}
