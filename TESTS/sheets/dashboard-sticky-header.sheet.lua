-- Live check: the dashboard's column header stays on screen while the rows scroll (task
-- gitsuite.nvim/git-dashboard-spaltenueberschriften-beim-scrollen-fixieren). Fourteen local repositories
-- (no network, no commits) in a small editor, so the popup is shorter than the table and narrower than
-- its columns: the header is drawn in the winbar, also after `G` scrolled the rows and after `zl`
-- scrolled them sideways (each heading over its column), and the cursor can never stand on it.
-- The look of the colours in a real terminal stays with a person.
return {
  id = "gitsuite.dashboard-sticky-header",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: the dashboard's column header stays at the top while the rows scroll",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 16, cols = 80 } },
  steps = {
    {
      lua = [[dofile("TESTS/sheets/_float_frame.lua")
      vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      if vim.fn.exists("+messagesopt") == 1 then vim.o.messagesopt = "wait:0,history:500" end]],
      note = "no intro, no ruler, no hit-enter prompt",
    },
    {
      lua = [=[local root = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(root .. "/repos", "p")
      _G.sheet_root = root
      _G.NAMES = {}
      for i = 1, 14 do _G.NAMES[i] = ("repo-%02d"):format(i) end
      local left, failure = #_G.NAMES, nil
      -- asynchronous and all at once, so the child keeps answering while git runs (slow on Windows)
      for _, name in ipairs(_G.NAMES) do
        local ok, err = pcall(vim.system, { "git", "init", "-q", "-b", "main", root .. "/repos/" .. name },
          { text = true, timeout = 15000 }, vim.schedule_wrap(function(res)
            left = left - 1
            if res.code ~= 0 then
              failure = ("git init %s: exit %d: %s"):format(name, res.code, res.stderr or "")
            end
          end))
        if not ok then failure = tostring(err) end
      end
      _G.repos_ready = function()
        assert(not failure, failure)
        return left == 0
      end
      require("gitsuite").setup({ progress_style = "statusline", dashboard = { fetch_on_open = false } })
      _G.dwin = function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "gitsuite-dashboard" then return w end
        end
      end
      _G.dlines = function()
        return vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.dwin()), 0, -1, false)
      end
      _G.scanned = function()
        local w = _G.dwin()
        if not w then return false end
        local text = table.concat(_G.dlines(), "\n")
        return #_G.dlines() == 14 and text:find("repo-14", 1, true) ~= nil
          and text:find("scanning", 1, true) == nil
      end
      -- what the winbar of the dashboard window draws right now
      _G.bar = function()
        local w = _G.dwin()
        return vim.api.nvim_eval_statusline(vim.wo[w].winbar, { winid = w, use_winbar = true }).str
      end
      _G.view = function()
        return vim.api.nvim_win_call(_G.dwin(), vim.fn.winsaveview)
      end]=],
      note = "fourteen empty repositories, helpers, gitsuite set up without fetch on open",
    },
    { wait = "_G.repos_ready()", timeout = 20000, note = "the repositories are built" },
    {
      lua = [[vim.cmd("Git dashboard " .. vim.fn.fnameescape(_G.sheet_root .. "/repos"))]],
      note = ":Git dashboard (popup) on the fourteen repositories",
    },
    { wait = "_G.scanned()", timeout = 20000, note = "every row is read" },

    -- At the top: the header is the winbar, the first buffer line is the first repository.
    { expect = [[_G.bar():find("REPOSITORY", 1, true) ~= nil]], note = "the winbar is the header" },
    {
      expect = [[_G.dlines()[1]:find("repo-01", 1, true) ~= nil]],
      note = "line 1 is repo-01, no header line",
    },
    { hl = { text = "REPOSITORY", group = "GitSuiteDashboardHeader" } },
    { screen = "top" },

    -- Down: the rows scroll, the header stays.
    { keys = "G", note = "G: to the last row" },
    { expect = [[_G.view().topline > 1]], note = "the rows scrolled" },
    {
      expect = [[_G.dlines()[vim.fn.line(".")]:find("repo-14", 1, true) ~= nil]],
      note = "on repo-14",
    },
    { hl = { text = "REPOSITORY", group = "GitSuiteDashboardHeader" } },
    { screen = "bottom" },

    -- Back up: k stops on the first repository, there is no header line to land on.
    { keys = "ggk", note = "gg, then k once more" },
    { expect = [[vim.fn.line(".") == 1]], note = "the cursor is on line 1" },
    { expect = [[_G.dlines()[1]:find("repo-01", 1, true) ~= nil]], note = "which is repo-01" },

    -- Sideways: the header scrolls with the columns.
    { keys = "6zl", note = "6zl: six columns to the right" },
    { expect = [[_G.view().leftcol == 6]], note = "the rows scrolled sideways" },
    {
      expect = [[vim.startswith(_G.bar(), (vim.b[vim.api.nvim_win_get_buf(_G.dwin())].gitsuite_dashboard_header):sub(7))]],
      note = "the header lost the same six columns",
    },
    { screen = "sideways" },
    { keys = "6zh", note = "6zh: back" },
    {
      expect = [[_G.view().leftcol == 0 and _G.bar():find("REPOSITORY", 1, true) ~= nil]],
      note = "the header is back too",
    },
    { lua = [[_G.whole = _G.bar()]] },
    { keys = "<C-d>", note = "<C-d>: half a page" },
    { expect = [[vim.fn.line(".") > 1 and _G.bar() == _G.whole]], note = "the header stays" },
    { keys = "q", note = "close the dashboard" },
    { wait = [[_G.dwin() == nil]] },

    -- The same as a split: the legend is the window's statusline, and leaves with the focus (laststatus=3).
    {
      lua = [[vim.o.laststatus, vim.o.statusline = 3, "MINE"
      _G.line = function()
        local w = vim.api.nvim_get_current_win()
        local own = vim.wo[w].statusline
        return vim.api.nvim_eval_statusline(own ~= "" and own or vim.o.statusline, { winid = w }).str
      end
      _G.before = vim.api.nvim_get_current_win()
      vim.cmd("Git dashboard --out=split " .. vim.fn.fnameescape(_G.sheet_root .. "/repos"))]],
      note = ":Git dashboard --out=split next to a statusline of one's own",
    },
    { wait = "_G.scanned()", timeout = 20000 },
    { lua = [[vim.api.nvim_set_current_win(_G.dwin())]] },
    { screen = "split" },
    { lua = [[vim.api.nvim_set_current_win(_G.before)]] },
    { expect = [[_G.line() == "MINE"]], note = "in the other window the own statusline is back" },
    { screen = "split-left" },
    { lua = [[vim.api.nvim_set_current_win(_G.dwin())]] },
    {
      wait = [[(function()
        local row = {}
        for c = 1, vim.o.columns do row[c] = vim.fn.screenstring(vim.o.lines - vim.o.cmdheight, c) end
        local text = vim.trim(table.concat(row))
        return text:find("<CR> Open", 1, true) == 1 and vim.endswith(text, "q Close  │  ? Keys")
      end)()]],
      note = "the drawn legend is whole at 80 columns and names q",
    },
    { keys = "q", note = "q closes the split, as it does the popup" },
    {
      expect = [[_G.dwin() == nil and vim.fn.reg_recording() == ""
        and vim.deep_equal(vim.api.nvim_tabpage_list_wins(0), { _G.before })]],
      note = "only the window from before is left, no macro is being recorded",
    },
    { wait = [[_G.line() == "MINE"]], note = "with its own statusline" },
  },
}
