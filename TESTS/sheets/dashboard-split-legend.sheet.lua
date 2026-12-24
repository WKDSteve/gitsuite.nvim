-- Live check: the key legend of a split dashboard beside a statusline plugin that sets 'statusline'
-- window by window. The stand-in writes every window of the tab page, in the event (`WinEnter`,
-- `BufWinEnter`, `ModeChanged`) and once more a tick later, as such plugins do.
-- What is read is the drawn screen, the status row under each window: with laststatus=2 both rows
-- stand at once, the legend under the dashboard and the plugin's under the other window; with
-- laststatus=3 the one row follows the focus.
-- `dashboard-sticky-header` checks the same split beside a global 'statusline'.
-- The colours of the legend beside a real statusline theme stay with a person.
return {
  id = "gitsuite.dashboard-split-legend",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: the split dashboard keeps its key legend beside a per-window statusline plugin",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 24, cols = 100 } },
  steps = {
    {
      lua = [=[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      if vim.fn.exists("+messagesopt") == 1 then vim.o.messagesopt = "wait:0,history:500" end
      vim.o.laststatus = 2
      local root = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(root .. "/repos", "p")
      _G.sheet_root = root
      local left, failure = 2, nil
      for _, name in ipairs({ "alpha", "bravo" }) do
        local ok, err = pcall(vim.system, { "git", "init", "-q", "-b", "main", root .. "/repos/" .. name },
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
      require("gitsuite").setup({ progress_style = "statusline", dashboard = { fetch_on_open = false } })
      vim.api.nvim_buf_set_name(0, "notes.txt")

      -- The stand-in for a statusline plugin.
      _G.writes = 0
      local function write()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.api.nvim_win_get_config(w).relative == "" then
            local here = w == vim.api.nvim_get_current_win()
            vim.api.nvim_set_option_value("statusline", (here and "PLUGIN active" or "PLUGIN inactive") .. " %t", { win = w })
            _G.writes = _G.writes + 1
          end
        end
      end
      vim.api.nvim_create_autocmd({ "WinEnter", "BufWinEnter", "ModeChanged" }, {
        callback = function()
          write()
          vim.schedule(write)
        end,
      })
      write()

      _G.dwin = function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "gitsuite-dashboard" then return w end
        end
      end
      _G.scanned = function()
        local w = _G.dwin()
        if not w then return false end
        local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
        return text:find("bravo", 1, true) ~= nil and text:find("scanning", 1, true) == nil
      end
      -- A row of the screen as it is drawn.
      _G.row = function(r)
        local cells = {}
        for c = 1, vim.o.columns do cells[c] = vim.fn.screenstring(r, c) end
        return vim.trim(table.concat(cells))
      end
      -- The status row under a window (laststatus=2).
      _G.under = function(w)
        return _G.row(vim.fn.win_screenpos(w)[1] + vim.api.nvim_win_get_height(w))
      end
      _G.is_legend = function(text)
        return text:find("<CR> Open", 1, true) == 1 and text:find("? Keys", 1, true) == #text - 5
          and text:find("PLUGIN", 1, true) == nil
      end]=],
      note = "two repositories, the stand-in plugin, helpers that read the drawn rows",
    },
    { wait = "_G.repos_ready()", timeout = 20000, note = "the repositories are built" },
    { expect = [[_G.writes > 0]], note = "the stand-in writes" },
    {
      lua = [[_G.other = vim.api.nvim_get_current_win()
      vim.cmd("Git dashboard --out=split " .. vim.fn.fnameescape(_G.sheet_root .. "/repos"))]],
      note = ":Git dashboard --out=split",
    },
    { wait = "_G.scanned()", timeout = 20000, note = "both rows are read" },
    {
      wait = [[_G.is_legend(_G.under(_G.dwin()))]],
      note = "under the dashboard stands its legend, whole up to `? Keys`",
    },
    {
      wait = [[_G.under(_G.other):find("PLUGIN", 1, true) == 1]],
      note = "under the other window stands the plugin's line",
    },

    -- Every change of window makes the plugin write both windows again.
    { lua = [[vim.api.nvim_set_current_win(_G.dwin()); _G.seen = _G.writes]] },
    { keys = "<C-w>k", note = "<C-w>k: to the other window" },
    { wait = [[_G.writes > _G.seen and vim.api.nvim_get_current_win() == _G.other]] },
    { wait = [[_G.under(_G.other) == "PLUGIN active notes.txt"]], note = "the plugin has its row" },
    { wait = [[_G.is_legend(_G.under(_G.dwin()))]], note = "and the dashboard its legend" },
    { settle = 2000 },
    { screen = "other-focused" },
    { keys = "<C-w>j", note = "<C-w>j: back to the dashboard" },
    { wait = [[_G.under(_G.other) == "PLUGIN inactive notes.txt"]] },
    { wait = [[_G.is_legend(_G.under(_G.dwin()))]] },
    { lua = [[_G.seen = _G.writes]] },
    { keys = "v<Esc>", note = "a change of mode in the dashboard: the plugin writes again" },
    { wait = [[_G.writes > _G.seen and _G.is_legend(_G.under(_G.dwin()))]] },
    { settle = 2000 },
    { screen = "dashboard-focused" },

    -- One statusline for the editor: it belongs to the window in focus.
    { lua = [[vim.o.laststatus = 3]], note = "laststatus=3" },
    { wait = [[_G.is_legend(_G.row(vim.o.lines - vim.o.cmdheight))]], note = "the legend" },
    { keys = "<C-w>k" },
    {
      wait = [[_G.row(vim.o.lines - vim.o.cmdheight) == "PLUGIN active notes.txt"]],
      note = "the plugin's line in the other window",
    },
    { keys = "<C-w>j" },
    { wait = [[_G.is_legend(_G.row(vim.o.lines - vim.o.cmdheight))]], note = "the legend again" },

    -- The dashboard leaves nothing behind.
    { lua = [[vim.o.laststatus = 2]] },
    { keys = "<C-w>c", note = "<C-w>c closes the dashboard" },
    { wait = [[_G.dwin() == nil]] },
    {
      wait = [[_G.under(_G.other) == "PLUGIN active notes.txt"]],
      note = "the window that is left has the plugin's line",
    },
  },
  judge = {
    "The legend and a plugin's line, one above the other, are easy to tell apart",
  },
  manual = {
    "With the statusline plugin in daily use: the legend stays and does not flicker while the cursor moves",
  },
}
