-- Live check: the dashboard's export (`E`, Clipboard) and `--out=clipboard` on a machine without a
-- clipboard: no provider for `+` and no program that could take the text. The provider is switched off
-- in the child, its PATH is an empty folder, and every program but git that is started from Lua is
-- refused, so no clipboard of the machine is touched whatever is installed.
-- `--out=clipboard` is read from `:messages`: Neovim's own "clipboard: No provider", which the copy
-- of lib.nvim brings up, stands beside the message and asks for <CR>.
-- Checked on the drawn screen for `E`: the keys go on working, no hit-enter prompt comes up, the message says
-- why nothing was copied, and the same report goes into a buffer instead.
-- `dashboard-export` checks the copy that works. A clipboard program that hangs or is refused by the
-- session (a remote shell without a display) stays with a person.
return {
  id = "gitsuite.dashboard-export-no-clipboard",
  feature = "gitsuite.dashboard-export",
  title = "gitsuite.nvim: exporting without a clipboard program says why and does not hold the editor",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 24, cols = 80 }, { rows = 30, cols = 120 } },
  steps = {
    {
      lua = [=[dofile("TESTS/sheets/_float_frame.lua")
      vim.opt.shortmess:append("I"); vim.o.ruler = false
      _G.opt = vim.fn.exists("+messagesopt") == 1 and vim.o.messagesopt or nil
      if _G.opt then vim.o.messagesopt = "wait:0,history:500" end
      local root = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(root .. "/repos", "p")
      vim.fn.mkdir(root .. "/no-programs", "p")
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
      _G.dwin = function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "gitsuite-dashboard" then return w end
        end
      end
      _G.scanned = function()
        local w = _G.dwin()
        if not w then return false end
        local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
        return text:find("bravo", 1, true) ~= nil and text:find("clean", 1, true) ~= nil
          and text:find("scanning", 1, true) == nil
      end
      -- The whole screen as drawn.
      _G.screen = function()
        local rows = {}
        for r = 1, vim.o.lines do
          local cells = {}
          for c = 1, vim.o.columns do cells[c] = vim.fn.screenstring(r, c) end
          rows[r] = table.concat(cells)
        end
        return table.concat(rows, "\n")
      end
      _G.shows = function(text) return _G.screen():find(text, 1, true) ~= nil end]=],
      note = "two repositories, readers of the drawn screen",
    },
    { wait = "_G.repos_ready()", timeout = 20000, note = "the repositories are built" },
    {
      lua = [[vim.cmd("Git dashboard " .. vim.fn.fnameescape(_G.sheet_root .. "/repos"))]],
      note = ":Git dashboard",
    },
    { wait = "_G.scanned()", timeout = 20000 },
    {
      lua = [=[vim.g.loaded_clipboard_provider = 1 -- anything but 2: no provider
      assert(vim.fn.has("clipboard") == 0, "there is still a provider")
      _G.path = vim.env.PATH
      vim.env.PATH = _G.sheet_root .. "/no-programs"
      package.loaded["lib.nvim.cross.executable"] = nil
      local system = vim.system
      _G.refused = {}
      -- lib.nvim tries PowerShell on every Windows, there it is the program that failed
      _G.reason = vim.fn.has("win32") == 1 and "failed: " or "no clipboard program"
      vim.system = function(argv, ...)
        if vim.fs.basename(argv[1]):find("^git") then return system(argv, ...) end
        table.insert(_G.refused, argv[1])
        error("ENOENT: no such file or directory (cmd): '" .. argv[1] .. "'")
      end
      _G.clock = function()
        _G.gap = 0
        local last = vim.uv.hrtime()
        _G.timer = assert(vim.uv.new_timer())
        _G.timer:start(0, 10, vim.schedule_wrap(function()
          local now = vim.uv.hrtime()
          _G.gap, last = math.max(_G.gap, (now - last) / 1e6), now
        end))
      end
      vim.cmd("messages clear | echo ''")
      if _G.opt then vim.o.messagesopt = _G.opt end]=],
      note = "no clipboard provider, an empty PATH, no program but git; messages as in every editor",
    },

    { keys = "E", note = "E: which report?" },
    { wait = [[_G.shows("Export which repositories?")]] },
    { keys = "<CR>", note = "All with status" },
    { wait = [[_G.shows("Export all to")]] },
    { lua = "_G.clock()" },
    { input = "<CR>", note = "Clipboard" },
    {
      wait = [[_G.shows("Failed to copy to the clipboard")]],
      note = "the message is on the screen",
    },
    { screen = "message", masks = { "%d+y ", "clipboard: .*" } },
    { expect = [[_G.shows(_G.reason)]], note = "and names the reason" },
    {
      expect = [[_G.gap < 2000]],
      note = "the editor did not stand still (a busy machine alone takes half a second)",
    },
    { lua = "_G.timer:close()" },
    {
      -- since Neovim 0.13 the hit-enter prompt ("r") is not reported as blocking
      expect = [[vim.api.nvim_get_mode().blocking == false and vim.api.nvim_get_mode().mode:sub(1, 1) ~= "r"]],
      note = "no prompt to press away",
    },
    { input = "j", note = "the next key goes to the dashboard" },
    { wait = [[vim.api.nvim_get_current_win() == _G.dwin() and vim.fn.line(".") == 2]] },
    { keys = "E" },
    { wait = [[_G.shows("Export which repositories?")]] },
    { keys = "<CR>" },
    { wait = [[_G.shows("Export all to")]] },
    { keys = "j<CR>", note = "New buffer instead" },
    {
      wait = [[_G.dwin() == nil and _G.shows("Dashboard: 2 of 2 repositories")]],
      note = "the report is there to copy by hand",
    },

    {
      lua = [[if _G.opt then vim.o.messagesopt = "wait:0,history:500" end -- it names the temp folder
      vim.env.PATH = _G.path -- for git; every other program is still refused
      vim.cmd("messages clear | echo ''")
      vim.cmd("Git dashboard --out=clipboard " .. vim.fn.fnameescape(_G.sheet_root .. "/repos"))]],
      note = ":Git dashboard --out=clipboard",
    },
    {
      wait = [[vim.fn.execute("messages"):find("Failed to copy to the clipboard: " .. _G.reason, 1, true)]],
      timeout = 20000,
      note = "the same message",
    },
  },
  judge = {
    "The failure message is understood without looking anything up",
  },
  manual = {
    "Over a remote shell without a display: E, All, Clipboard gives the message at once",
  },
}
