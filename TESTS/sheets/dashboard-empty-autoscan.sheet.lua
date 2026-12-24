-- Live check: `:Git dashboard` with no root configured keeps its window and says why, `a` searches
-- the configured places, shows the suggested root without taking it over, `1` takes it over for the
-- session and the dashboard opens on it (task
-- gitsuite.nvim/dashboard-leerer-zustand-und-auto-scan-der-repo-wurzel). Two local repositories, no
-- network. No screen snapshot: the temp paths in the window differ on every run. The built-in
-- places below the home directory are searched in `dashboard-autoscan-home`; the roots of a real
-- Windows drive stay with a person.
return {
  id = "gitsuite.dashboard-empty-autoscan",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: the empty dashboard says why and its auto-scan suggests a root",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 30, cols = 120 } },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      if vim.fn.exists("+messagesopt") == 1 then vim.o.messagesopt = "wait:0,history:500" end]],
      note = "no intro, no ruler, no hit-enter prompt",
    },
    {
      lua = [=[local root = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(root .. "/place/group", "p")
      _G.sheet_root = root
      local left, failure = 2, nil
      for _, name in ipairs({ "place/alpha", "place/group/beta" }) do
        local ok, err = pcall(vim.system, { "git", "init", "-q", "-b", "main", root .. "/" .. name },
          { text = true, timeout = 15000 }, vim.schedule_wrap(function(res)
            left = left - 1
            if res.code ~= 0 then failure = ("git init %s: %s"):format(name, res.stderr or "") end
          end))
        if not ok then failure = tostring(err) end
      end
      _G.repos_ready = function()
        assert(not failure, failure)
        return left == 0
      end
      require("gitsuite").setup({
        progress_style = "statusline",
        dashboard = { base_dir = "", fetch_on_open = false, autoscan = { roots = { root .. "/place" } } },
      })
      _G.ftext = function(ft)
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local b = vim.api.nvim_win_get_buf(w)
          if vim.bo[b].filetype == ft then
            return vim.fs.normalize(table.concat(vim.api.nvim_buf_get_lines(b, 0, -1, false), "\n"))
          end
        end
        return ""
      end
      -- the live popup's title counts the reads ("scanning 1/2") until the last is back
      _G.settled = function()
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          local title = vim.api.nvim_win_get_config(w).title
          if type(title) == "table" then
            for _, chunk in ipairs(title) do
              if tostring(chunk[1]):find("scanning", 1, true) then return false end
            end
          end
        end
        return true
      end
      _G.has = function(ft, text) return _G.ftext(ft):find(text, 1, true) ~= nil end]=],
      note = "two repositories, one a level deeper; gitsuite without a root, the auto-scan on their folder",
    },
    { wait = "_G.repos_ready()", timeout = 20000, note = "the repositories are built" },
    { lua = [[vim.cmd("Git dashboard")]], note = ":Git dashboard with no root" },
    {
      wait = [[_G.has("gitsuite-dashboard-empty", "No repository root is configured")]],
      timeout = 10000,
      note = "the window says why it is empty",
    },
    {
      expect = [[_G.has("gitsuite-dashboard-empty", "Root:  (none)")]],
      note = "and which root it looked at",
    },
    { expect = [[_G.has("gitsuite-dashboard-empty", "REPOS_DIR")]], note = "and how to set one" },
    { keys = "q", note = "q closes it" },
    { wait = [[_G.ftext("gitsuite-dashboard-empty") == ""]] },
    { lua = [[vim.cmd("Git dashboard")]] },
    { wait = [[_G.has("gitsuite-dashboard-empty", "R  try again    q  close")]], timeout = 10000 },
    { keys = "<Esc>", note = "so does <Esc>" },
    { wait = [[_G.ftext("gitsuite-dashboard-empty") == ""]] },
    { lua = [[vim.cmd("Git dashboard")]] },
    { wait = [[_G.has("gitsuite-dashboard-empty", "R  try again    q  close")]], timeout = 10000 },
    { lua = [[_G.first = vim.api.nvim_get_current_buf()]] },
    { keys = "R", note = "R: look again" },
    {
      wait = [[_G.has("gitsuite-dashboard-empty", "No repository root is configured")
        and vim.api.nvim_get_current_buf() ~= _G.first]],
      timeout = 10000,
      note = "nothing changed, so the window is there again",
    },
    { keys = "a", note = "a: search" },
    {
      wait = [[_G.has("gitsuite-dashboard-empty", "Suggested root")]],
      timeout = 10000,
      note = "the suggestion is listed",
    },
    {
      expect = [[_G.has("gitsuite-dashboard-empty", "1  " .. _G.sheet_root .. "/place   2 repositories  (1 deeper")]],
      note = "one root, the deeper repository counted as an extra path",
    },
    {
      expect = [[require("gitsuite.state.dashboard_root").get() == nil]],
      note = "nothing taken over yet",
    },
    { keys = "1", note = "1: use it" },
    {
      wait = [[_G.has("gitsuite-dashboard", "alpha") and _G.has("gitsuite-dashboard", "beta")
        and _G.settled()]],
      timeout = 20000,
      note = "the dashboard opens on it with both repositories",
    },
    {
      expect = [[vim.fs.normalize(require("gitsuite.state.dashboard_root").get().base_dir) == _G.sheet_root .. "/place"]],
      note = "the root holds for the session",
    },
    {
      expect = [[(function()
        local said = vim.fs.normalize(vim.fn.execute("messages"))
        local env = vim.fn.has("win32") == 1 and "setx REPOS_DIR " or "export REPOS_DIR="
        return said:find("Dashboard root for this session", 1, true) ~= nil and said:find(env, 1, true) ~= nil
          and said:find("dashboard = { base_dir = ", 1, true) ~= nil
      end)()]],
      note = "the notification names both ways to keep it",
    },
    { keys = "q", note = "close the dashboard" },
  },
}
