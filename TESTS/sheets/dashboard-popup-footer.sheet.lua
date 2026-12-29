-- Live check: the key legend in the bottom border of the dashboard popup, at 80, 100 and 160 columns.
-- Read from the drawn screen: the row under the popup has both corners, holds whole entries only (a
-- legend that does not fit drops entries, it never cuts one) and ends with `? Keys`. Three tables: a
-- narrow one (the popup is as wide as its content), one with long names (the popup takes the
-- whole editor at 80 and 100 columns), and the long one again after a batch of marks changed the
-- title, which fits the popup anew.
-- Then the editor gets narrower and wider again under the open popup.
-- How the legend looks in a real terminal's font stays with a person.
return {
  id = "gitsuite.dashboard-popup-footer",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: the dashboard popup's key legend is whole at 80, 100 and 160 columns",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 24, cols = 80 }, { rows = 30, cols = 100 }, { rows = 40, cols = 160 } },
  steps = {
    {
      lua = [=[dofile("TESTS/sheets/_float_frame.lua")
      vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      if vim.fn.exists("+messagesopt") == 1 then vim.o.messagesopt = "wait:0,history:500" end
      local root = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(root .. "/short", "p")
      vim.fn.mkdir(root .. "/long", "p")
      _G.sheet_root = root
      -- Longer than its columns, but short enough for `.git/refs/heads/<name>` below the temp folder of Windows.
      _G.LONG = "bravo-" .. ("x"):rep(40) .. "-end"
      local names = { "short/alpha", "short/bravo", "long/alpha", "long/" .. _G.LONG }
      local left, failure = #names, nil
      for _, name in ipairs(names) do
        local ok, err = pcall(vim.system, { "git", "init", "-q", "-b", name:find("^long") and _G.LONG or "main", root .. "/" .. name },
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
      _G.title = function()
        local out = {}
        for _, chunk in ipairs(vim.api.nvim_win_get_config(_G.dwin()).title or {}) do out[#out + 1] = chunk[1] end
        return table.concat(out)
      end
      _G.scanned = function()
        local w = _G.dwin()
        if not w then return false end
        local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
        return text:find("bravo", 1, true) ~= nil and not (text .. _G.title()):find("scanning", 1, true)
      end
      local LABELS = {}
      for _, label in ipairs({ "<CR> Open", "m Mark", "p Push", "P Pull", "f Fetch", "S Status", "L Lazygit",
        "s Sort", "<C-l>/→ Next", "<C-h>/← Prev", "a Add", "x Remove", "E Export", "? Keys" }) do
        LABELS[label] = true
      end
      -- The entries of the legend as drawn in the popup's bottom border; raises on a cut one.
      _G.legend = function()
        vim.cmd.redraw()
        local w = _G.dwin()
        local pos = vim.fn.win_screenpos(w) -- the top left corner of the border
        local r = pos[1] + vim.api.nvim_win_get_height(w) + 1
        local cells = {}
        local first, last = pos[2], pos[2] + vim.api.nvim_win_get_width(w) + 1
        assert(first >= 1 and last <= vim.o.columns, ("the border is off the screen: %d-%d"):format(first, last))
        for c = first, last do cells[#cells + 1] = vim.fn.screenstring(r, c) end
        local line = table.concat(cells)
        local inner = line:match("^╰(.*)╯$")
        assert(inner, "no corners: " .. line)
        inner = inner:gsub("─", "")
        local out = {}
        for _, part in ipairs(vim.split(inner, "│", { plain = true })) do
          part = vim.trim(part)
          assert(LABELS[part], ("a cut entry %q in %s"):format(part, line))
          out[#out + 1] = part
        end
        assert(out[#out] == "? Keys", "`? Keys` is not the last: " .. line)
        return out
      end]=],
      note = "four repositories, a reader of the drawn bottom border",
    },
    { wait = "_G.repos_ready()", timeout = 20000, note = "the repositories are built" },

    {
      lua = [[vim.cmd("Git dashboard " .. vim.fn.fnameescape(_G.sheet_root .. "/short"))]],
      note = ":Git dashboard on short names",
    },
    { wait = "_G.scanned()", timeout = 20000 },
    { expect = [[#_G.legend() >= 3]], note = "a narrow popup: whole entries, `? Keys` last" },
    { lua = [[vim.cmd("echo ''")]], note = "the message names a temp folder" },
    { screen = "narrow" },
    { keys = "q", note = "q closes it" },
    { wait = "_G.dwin() == nil" },

    {
      lua = [[vim.cmd("Git dashboard " .. vim.fn.fnameescape(_G.sheet_root .. "/long"))]],
      note = ":Git dashboard on long names",
    },
    { wait = "_G.scanned()", timeout = 20000 },
    {
      expect = [[vim.o.columns > 100 or vim.api.nvim_win_get_width(_G.dwin()) == vim.o.columns - 4]],
      note = "at 80 and 100 columns the popup is as wide as the editor allows",
    },
    {
      lua = [[_G.wide = _G.legend()
      assert(vim.o.columns <= 100 or #_G.wide > 7, "more room, more entries: " .. table.concat(_G.wide, ", "))]],
      note = "whole entries, `? Keys` last; the wide popup shows more of them",
    },
    { lua = [[vim.cmd("echo ''")]] },
    { screen = "wide" },
    { keys = "M", note = "M: mark every row, the title changes" },
    { wait = [[_G.title():find("2 marked", 1, true) ~= nil]] },
    { expect = [[vim.deep_equal(_G.legend(), _G.wide)]], note = "the legend is still whole" },
    {
      lua = [[_G.cols = vim.o.columns
      vim.o.columns = 70]],
      note = "the editor gets narrower while the popup is open (70 columns)",
    },
    { wait = [[vim.api.nvim_win_get_width(_G.dwin()) == 66]], note = "the popup follows" },
    {
      expect = [[#_G.legend() < #_G.wide]],
      note = "fewer entries, each whole, `? Keys` last, both corners there",
    },
    { lua = [[vim.o.columns = _G.cols]] },
    {
      wait = [[vim.api.nvim_win_get_width(_G.dwin()) > 66 and vim.deep_equal(_G.legend(), _G.wide)]],
      note = "and back",
    },
    { keys = "?", note = "?: what the footer promises, the list of all keys" },
    { wait = [[vim.api.nvim_get_current_win() ~= _G.dwin()]], note = "the cheatsheet is open" },
  },
  judge = {
    "The legend in the border reads well at every width",
  },
  manual = {
    "In the terminal in daily use: the separators and the arrows of the legend are drawn one cell wide",
  },
}
