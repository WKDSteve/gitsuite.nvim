-- Feature gitsuite.statusline (TESTS/sheets/features.lua): the component in the native status line counts the conflicts of the
-- buffer, follows every edit without a save, and is empty without one.
return {
  id = "gitsuite.statusline",
  feature = "gitsuite.statusline",
  title = "gitsuite.nvim: the status line counts the conflicts of the buffer",
  engine = "rpc",
  sizes = { { rows = 30, cols = 100 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
_G.boot()
vim.o.laststatus = 2
vim.o.statusline = "[%{v:lua.require'gitsuite.statusline'.status()}]"
_G.bar = function()
  local out = {}
  for c = 1, vim.o.columns do out[c] = vim.fn.screenstring(vim.o.lines - vim.o.cmdheight, c) end
  return vim.trim(table.concat(out))
end]],
      timeout = 60000,
      note = "a repository, the component in the native status line",
    },
    { wait = [[_G.bar():sub(1, 2) == "[]"]], timeout = 5000, note = "no conflict: empty" },
    {
      lua = [[_G.write(_G.repo .. "/clash.txt", vim.iter({ { "<<<<<<< HEAD", "ours", "=======", "theirs", ">>>>>>> topic" }, "between", { "<<<<<<< HEAD", "ours", "=======", "theirs", ">>>>>>> topic" } }):flatten():totable())
vim.cmd.edit(vim.fn.fnameescape(_G.repo .. "/clash.txt"))]],
      note = "a file with two conflicts",
    },
    {
      wait = [[_G.bar():sub(1, 9) == "[MERGE 2]"]],
      timeout = 5000,
      note = "the status line counts them",
    },
    { keys = [[gg:Git conflict ours<CR>]], note = "settle the first" },
    {
      wait = [[_G.bar():sub(1, 9) == "[MERGE 1]"]],
      timeout = 5000,
      note = "one is left, without a save",
    },
    { keys = [[G:Git conflict theirs<CR>]], note = "settle the other" },
    { wait = [[_G.bar():sub(1, 2) == "[]"]], timeout = 5000, note = "empty again" },
    { keys = [[u]], note = "undo" },
    {
      wait = [[_G.bar():sub(1, 9) == "[MERGE 1]"]],
      timeout = 5000,
      note = "the undone conflict counts again",
    },
    {
      expect = [[require("gitsuite.statusline").lualine_component() == "MERGE 1"]],
      note = "the component of lualine says the same",
    },
  },
}
