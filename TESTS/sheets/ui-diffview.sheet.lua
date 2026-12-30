-- Live check: `:Git ui diffview open|close` with the real diffview.nvim, installed but not loaded, which is how a
-- plugin manager leaves it until its first command (the fallback without it is gitsuite.diffview-fallback). A reported
-- skip without the plugin; no `feature`, because no runner has it and a skipped feature sheet is red under CI.
return {
  id = "gitsuite.diffview",
  title = ":Git ui diffview open/close open and close the real diffview.nvim, also when it is not loaded yet",
  minit = "TESTS/sheets/minit-extra.lua",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "git is not installed" },
    {
      lua = [[#vim.api.nvim_get_runtime_file("lua/diffview/init.lua", false) == 1]],
      reason = "diffview.nvim is not on the runtimepath",
    },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()
      _G.write(_G.repo .. "/notes.txt", { "one", "two changed again", "three" })
      vim.cmd("edit!")
      if vim.fn.exists(":DiffviewOpen") ~= 2 then vim.cmd("runtime plugin/diffview.lua") end
      _G.views = function()
        return #vim.tbl_filter(function(b)
          return vim.api.nvim_buf_is_loaded(b) and vim.bo[b].filetype == "DiffviewFiles" and vim.fn.bufwinid(b) ~= -1
        end, vim.api.nvim_list_bufs())
      end]],
      note = "a repository with one changed file",
    },
    {
      expect = [[vim.fn.exists(":DiffviewOpen") == 2 and package.loaded["diffview"] == nil]],
      note = "the command is there, the plugin is not loaded",
    },
    { keys = ":Git ui diffview open<CR>", note = "open" },
    {
      wait = [[#vim.api.nvim_list_tabpages() == 2 and _G.views() == 1]],
      timeout = 15000,
      note = "diffview's tab with its file panel, no question for a target",
    },
    { keys = ":Git ui diffview close<CR>", note = "close" },
    {
      wait = [[#vim.api.nvim_list_tabpages() == 1 and vim.api.nvim_buf_get_name(0):find("notes.txt", 1, true) ~= nil]],
      timeout = 10000,
      note = "the tab is gone, the file is in front again",
    },
  },
}
