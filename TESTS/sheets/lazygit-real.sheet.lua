-- Live check of `:Git ui lazygit` with the real lazygit and the real nvr (task gitsuite.nvim/live-test-checklist,
-- GS-30): the float opens, `O` and `<C-o>` inside lazygit open the selected file in this Neovim, `q` ends lazygit and
-- closes the float; a key typed right after the command breaks nothing. lazygit reads docs/lazygit-config.yml (the
-- shipped example) and a state folder of the sheet, never the user's config. A reported skip without either
-- program; no `feature`, because no runner has them and a skipped feature sheet is red under CI.
return {
  id = "gitsuite.lazygit-real",
  title = ":Git ui lazygit with the real lazygit: O and <C-o> open the file here through nvr, <Esc> goes back, q closes",
  task = "gitsuite.nvim/live-test-checklist",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    { lua = "vim.fn.executable('lazygit') == 1", reason = "lazygit is not installed" },
    { lua = "vim.fn.executable('nvr') == 1", reason = "nvr (neovim-remote) is not installed" },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); local lines = vim.fn.readfile(vim.fn.getcwd() .. "/docs/lazygit-config.yml")
      _G.boot({ launchers = { lazygit = true } })
      local state = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(state, "p")
      -- the shipped example, without the first-run popups and the update check
      vim.list_extend(lines, { "disableStartupPopups: true", "update:", "  method: never", "git:", "  autoFetch: false" })
      _G.write(state .. "/config.yml", lines)
      vim.env.LG_CONFIG_FILE = state .. "/config.yml"
      vim.env.XDG_STATE_HOME = state
      if vim.fn.has("win32") == 1 then vim.env.LOCALAPPDATA = state end
      _G.write(_G.repo .. "/picked.txt", { "picked" })
      _G.float = function()
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_get_config(w).relative ~= "" then return w end
        end
      end
      _G.term = function()
        local w = _G.float()
        if not w then return "" end
        return table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
      end
      _G.editor = vim.api.nvim_get_current_win()
      _G.shown = function() return vim.fs.basename(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(_G.editor))) end
      _G.before = _G.shown()
      _G.forget()]],
      timeout = 30000,
      note = "a throwaway repository with one untracked file; lazygit reads the shipped example config",
    },
    { input = ":Git ui lazygit<CR>j", note = "with a key right behind the command" },
    {
      wait = [[_G.term():find("picked.txt", 1, true) ~= nil]],
      timeout = 60000,
      note = "lazygit runs in the float and lists the file",
    },
    {
      expect = [[vim.api.nvim_get_current_win() == _G.float() and vim.api.nvim_get_mode().mode == "t" and vim.v.errmsg == ""]],
      note = "the float has the focus, in terminal mode, no error",
    },
    { input = "2", note = "lazygit's files panel" },
    { input = "O" },
    {
      wait = [[vim.fn.bufexists(_G.repo .. "/picked.txt") == 1 and _G.noted("+buffer picked.txt")]],
      timeout = 60000,
      note = "O: the file is a buffer of this Neovim, through nvr",
    },
    {
      expect = [[_G.shown() == _G.before and _G.float() ~= nil]],
      note = "the window behind keeps its file, lazygit stays open",
    },
    { input = "<C-o>" },
    {
      wait = [[_G.shown() == "picked.txt"]],
      timeout = 60000,
      note = "<C-o>: the window behind shows the file",
    },
    { expect = [[_G.float() ~= nil]], note = "lazygit is still there" },
    { input = "4", note = "lazygit's commits panel" },
    { input = "<CR>", note = "into the files of the commit" },
    {
      wait = [[_G.term():find("Diff files", 1, true) ~= nil]],
      timeout = 10000,
      note = "the files of the commit are listed",
    },
    { input = "<Esc>" },
    {
      -- not the file name: the diff at the right side shows it before and after
      wait = [[_G.term():find("Diff files", 1, true) == nil]],
      timeout = 10000,
      note = "<Esc>: lazygit goes back to the commits",
    },
    {
      expect = [[vim.api.nvim_get_mode().mode == "t" and vim.api.nvim_get_current_win() == _G.float()]],
      note = "the float is still in terminal mode, the next key reaches lazygit",
    },
    { input = "q" },
    {
      wait = [[_G.float() == nil]],
      timeout = 10000,
      note = "q ends lazygit, the float closes",
    },
    { expect = [[_G.shown() == "picked.txt" and vim.v.errmsg == ""]] },
  },
}
