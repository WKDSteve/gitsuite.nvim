-- Live check of `:Git dashboard --out=vsplit` and `--out=clipboard` (the clipboard of the child editor is testing.nvim's, in
-- memory). popup, buffer, split and path have sheets of their own.
return {
  id = "gitsuite.dashboard-out",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: :Git dashboard --out=vsplit opens it in a window on the right, --out=clipboard copies the table",
  sizes = { { rows = 30, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "git is not installed" },
  },
  steps = {
    {
      lua = [[dofile("TESTS/sheets/_dashboard_rows.lua")
      require("gitsuite").setup({ progress_style = "statusline", dashboard = { fetch_on_open = false } })
      _G.build_template()
      _G.has_rows = function()
        local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
        return text:find(" alpha ", 1, true) and text:find(" bravo ", 1, true) and text:find("clean", 1, true)
      end]],
      note = "gitsuite set up, a template of a remote and a clone one commit behind it",
    },
    { wait = "_G.template_ready()", timeout = 20000, note = "the template is built" },
    {
      lua = [[_G.start({ "alpha", "bravo" }) vim.g.first_win = vim.api.nvim_get_current_win()]],
      note = "two clones",
    },
    {
      keys = ":Git dashboard --out=vsplit <C-r>=v:lua.repos_dir()<CR><CR>",
      note = "in a vertical split",
    },
    {
      wait = "_G.has_rows()",
      timeout = 20000,
      note = "both repositories are in the current window",
    },
    { expect = [[vim.api.nvim_win_get_config(0).relative == ""]], note = "which is no popup" },
    {
      expect = [[vim.api.nvim_win_get_position(0)[2] > 0 and vim.api.nvim_win_get_position(vim.g.first_win)[2] == 0]],
      note = "but stands on the right",
    },
    { keys = "q", note = "close it" },
    {
      expect = "#vim.api.nvim_tabpage_list_wins(0) == 1",
      note = "the first window is alone again",
    },
    {
      keys = ":Git dashboard --out=clipboard <C-r>=v:lua.repos_dir()<CR><CR>",
      note = "to the clipboard",
    },
    {
      wait = [[vim.fn.getreg("+"):find("alpha", 1, true) ~= nil]],
      timeout = 20000,
      note = "the table is there",
    },
    { expect = [[vim.fn.getreg("+"):find("bravo", 1, true) ~= nil]], note = "with both rows" },
    { expect = "#vim.api.nvim_tabpage_list_wins(0) == 1", note = "no window was opened" },
  },
}
