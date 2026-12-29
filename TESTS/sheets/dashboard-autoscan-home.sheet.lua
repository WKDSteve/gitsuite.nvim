-- Live check: the auto-scan of the empty dashboard (`a`) over the built-in places of a home directory
-- with many folders. The home directory is an artificial one in a temp folder (`$HOME` of the child
-- points there, and the sheet stops before the search when a place lies elsewhere); the drives of a
-- Windows machine are left out. The home directory is itself a repository, as with dotfiles.
-- The disk is slowed down (half a millisecond for every folder looked at), so the search lasts long
-- enough to type into on any machine. Checked: the cursor moves and the screen is redrawn while the
-- search runs, `q` ends it at once, and neither the home directory nor the file-system root is ever
-- suggested, with the built-in places and with `dashboard.autoscan.roots = { "~" }`.
-- `dashboard-empty-autoscan` checks taking a suggestion over.
-- How it feels on a real, full home directory stays with a person.
return {
  id = "gitsuite.dashboard-autoscan-home",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: the auto-scan leaves the editor free and never suggests the home directory",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 30, cols = 120 } },
  limits = { settle = 10000, wait = 20000 },
  steps = {
    {
      lua = [=[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      if vim.fn.exists("+messagesopt") == 1 then vim.o.messagesopt = "wait:0,history:500" end
      local home = vim.fs.normalize(vim.fn.tempname()) .. "/home"
      _G.home = home
      vim.fn.mkdir(home, "p")
      vim.env.HOME = home
      vim.env.USERPROFILE = home
      vim.env.REPOS_DIR = nil
      -- 1500 folders side by side, 600 below each other, three repositories, and home a fourth.
      vim.fn.mkdir(home .. "/repos/wide", "p")
      for i = 1, 1500 do vim.uv.fs_mkdir(("%s/repos/wide/d%04d"):format(home, i), 493) end
      for i = 1, 20 do
        for j = 1, 30 do vim.fn.mkdir(("%s/src/a%02d/b%02d"):format(home, i, j), "p") end
      end
      for _, repo in ipairs({ "", "/repos/alpha", "/repos/bravo", "/src/a07/charlie" }) do
        vim.fn.mkdir(home .. repo .. "/.git", "p")
      end]=],
      timeout = 60000,
      note = "an artificial home directory with some 2100 folders",
    },
    {
      lua = [=[_G.setup = function(roots)
        local opts = {
          progress_style = "statusline",
          dashboard = { base_dir = "", fetch_on_open = false, autoscan = { timeout_ms = 60000, roots = roots } },
        }
        require("gitsuite").setup(opts) -- takes the first call only
        require("gitsuite.config").setup(opts)
      end
      _G.setup(nil)
      local autoscan = require("gitsuite.features.dashboard.autoscan")
      autoscan.fixed_drives = function() return {} end
      local places = autoscan.locations(nil)
      assert(#places == 2, "places: " .. vim.inspect(places))
      for _, place in ipairs(places) do
        assert(vim.startswith(place, _G.home .. "/"), "not in the artificial home: " .. place)
      end
      -- A slow disk.
      local stat = vim.uv.fs_stat
      vim.uv.fs_stat = function(path, ...)
        if type(path) == "string" and path:sub(-5) == "/.git" then
          _G.looked = (_G.looked or 0) + 1
          local till = vim.uv.hrtime() + 5e5
          while vim.uv.hrtime() < till do end
        end
        return stat(path, ...)
      end
      _G.ewin = function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "gitsuite-dashboard-empty" then return w end
        end
      end
      _G.has = function(text)
        local w = _G.ewin()
        return w ~= nil and table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
          :find(text, 1, true) ~= nil
      end
      -- The suggested roots as listed: `  1  <path>   2 repositories`.
      _G.suggested = function()
        local out = {}
        for _, line in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(_G.ewin()), 0, -1, false)) do
          local path = line:match("^%s+%d+  (.-)   +%d+ repositor")
          if path then out[#out + 1] = (vim.fs.normalize(path):gsub("^" .. vim.pesc(_G.home), "~")) end
        end
        return out
      end
      -- What the person sees of the editor while it searches: a clock on the main loop, and the keys.
      _G.watch = function()
        local seen = { gap = 0, moved = 0, last = _G.looked or 0 }
        _G.seen = seen
        local timer = assert(vim.uv.new_timer())
        timer:start(0, 10, vim.schedule_wrap(function()
          if timer:is_closing() then return end
          local now = _G.looked or 0
          seen.gap = math.max(seen.gap, now - seen.last)
          seen.last = now
          if _G.has("Suggested root") or not _G.ewin() then
            seen.done = true
            timer:close()
          end
        end))
        vim.api.nvim_create_autocmd("CursorMoved", {
          group = vim.api.nvim_create_augroup("sheet_watch", {}),
          callback = function()
            if _G.has("Searching") then seen.moved = seen.moved + 1 end
          end,
        })
      end]=],
      note = "every place is in the artificial home; a slow disk, a clock on the main loop",
    },

    { lua = [[vim.cmd("Git dashboard")]], note = ":Git dashboard with no root" },
    { wait = [[_G.has("No repository root is configured")]] },
    { lua = [[_G.watch()]] },
    { input = "a", note = "a: search" },
    { wait = [[_G.has("Searching 2 place(s)")]], note = "it searches" },
    {
      wait = [[(function()
        for r = 1, vim.o.lines do
          local cells = {}
          for c = 1, vim.o.columns do cells[c] = vim.fn.screenstring(r, c) end
          if table.concat(cells):find("Searching 2 place(s)", 1, true) then return true end
        end
      end)()]],
      note = "and the screen says so",
    },
    { input = "jlllh", note = "moving the cursor while it searches" },
    {
      wait = [[_G.seen.done or vim.api.nvim_win_get_cursor(_G.ewin())[2] == 2]],
      note = "the cursor is where the keys put it",
    },
    { expect = [[_G.seen.moved > 0]], note = "it moved during the search, not after it" },
    { wait = [[_G.seen.done]], timeout = 60000, note = "the search ends" },
    {
      -- Counted in folders, not in milliseconds: on a busy machine the clock runs on while the search has no turn.
      lua = [[assert(_G.seen.gap < 400, ("%d folders were looked at in one go"):format(_G.seen.gap))]],
      note = "at no time did the editor stand still (the wide folder alone holds 1500)",
    },
    {
      lua = [[local got = _G.suggested()
      assert(vim.deep_equal(got, { "~/repos", "~/src/a07" }), vim.inspect(got))]],
      note = "two roots below the home directory, not the directory itself",
    },
    {
      lua = [[_G.wipe = require("gitsuite.state.dashboard_root").get()
      assert(_G.wipe == nil, "nothing is taken over yet")]],
    },

    -- `q` during a search.
    { lua = [[_G.watch()]] },
    { input = "a", note = "a: once more" },
    { wait = [[_G.has("Searching")]] },
    { input = "q", note = "q while it searches" },
    { wait = [[_G.ewin() == nil]], timeout = 2000, note = "the window is gone" },
    { lua = [[_G.at = _G.looked]] },
    { settle = 5000 },
    {
      expect = [[_G.ewin() == nil and _G.looked == _G.at]],
      note = "no result comes after it, and no folder is looked at any more",
    },

    -- The home directory named as a place, and itself a repository.
    { lua = [[_G.setup({ "~" }); vim.cmd("Git dashboard")]], note = 'autoscan.roots = { "~" }' },
    { wait = [[_G.has("No repository root is configured")]] },
    { keys = "a", note = "a: search" },
    { wait = [[_G.has("Suggested root") or _G.has("No repository found")]], timeout = 60000 },
    {
      lua = [[local got = _G.suggested()
      local places = require("gitsuite.config").get().dashboard.autoscan.roots
      assert(vim.deep_equal(places, { "~" }), "the setting did not arrive: " .. vim.inspect(places))
      for _, root in ipairs(got) do
        assert(root ~= "~" and root ~= "/" and vim.startswith(root, "~/"), "suggested: " .. vim.inspect(got))
      end
      assert(#got == 2, vim.inspect(got))]],
      note = "never the home directory itself; what lies below it is found",
    },
    { keys = "q" },
  },
  manual = {
    "On a real, full home directory: `a` finds the usual places in a few seconds and typing stays free",
    "On Windows: the roots of the local drives (D:/repos, ...) are searched, network drives are not",
  },
}
