-- Live check: `:Git ui diffview open|close` without diffview.nvim falls back to diff.nvim (a dependency of gitsuite):
-- its picker asks what to compare with, `close` ends the diff.
return {
  id = "gitsuite.diffview-fallback",
  feature = "gitsuite.diff",
  title = ":Git ui diffview open/close work through diff.nvim when diffview.nvim is not installed",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "git is not installed" },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()
      vim.fn.setreg("+", "from the clipboard\n")
      _G.diffwins = function()
        return #vim.tbl_filter(function(w) return vim.wo[w].diff end, vim.api.nvim_tabpage_list_wins(0))
      end
      _G.shown = function(part)
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local lines = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)
          if table.concat(lines, "\n"):find(part, 1, true) then return true end
        end
        return false
      end]],
      note = "a repository, a text on the clipboard (testing.nvim's, in memory)",
    },
    { expect = [[not pcall(require, "diffview")]], note = "diffview.nvim is not there" },
    { keys = ":Git ui diffview open<CR>", note = "open" },
    {
      wait = [[_G.floattext():find("Diff target:", 1, true) and _G.floattext():find("clipboard", 1, true)]],
      note = "diff.nvim asks for the target",
    },
    { keys = "<CR>", note = "the clipboard, which stands first" },
    { wait = "_G.diffwins() == 2", note = "two windows are in diff mode" },
    { expect = [[_G.shown("from the clipboard")]], note = "one of them with the clipboard" },
    { keys = ":Git ui diffview close<CR>", note = "close" },
    { wait = "_G.diffwins() == 0", note = "no window is in diff mode any more" },
    { expect = [[not _G.shown("from the clipboard")]], note = "and the target is gone" },
  },
}
