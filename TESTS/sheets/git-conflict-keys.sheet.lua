-- Live check: the keys a buffer with conflict markers gets on its own (co, ct, cb, c0, ]x, [x), pressed on the two
-- conflicts a real `git merge` left. The sheets gitsuite.conflict and gitsuite.conflict-merge run the commands.
return {
  id = "gitsuite.conflict-keys",
  feature = "gitsuite.conflict",
  title = "The keys co, ct, cb, c0, ]x and [x on the conflicts of a real merge, and Vim's own c0 after the last one",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "git is not installed" },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()
      local function side(name) return { "a", name .. " 1", "b", "c", "d", "e", name .. " 2", "f" } end
      _G.git(_G.repo, "switch", "-q", "topic")
      _G.write(_G.repo .. "/keys.txt", side("topic"))
      _G.git(_G.repo, "add", "keys.txt")
      _G.git(_G.repo, "commit", "-q", "-m", "topic")
      _G.git(_G.repo, "switch", "-q", "main")
      _G.write(_G.repo .. "/keys.txt", side("base"))
      _G.git(_G.repo, "add", "keys.txt")
      _G.git(_G.repo, "commit", "-q", "-m", "main")
      assert(not pcall(_G.git, _G.repo, "merge", "-q", "topic"), "the merge must conflict")
      _G.again = function()
        _G.git(_G.repo, "checkout", "-q", "--conflict=merge", "--", "keys.txt")
        vim.cmd("edit! " .. vim.fn.fnameescape(_G.repo .. "/keys.txt"))
        vim.api.nvim_win_set_cursor(0, { 1, 0 })
      end
      _G.lines = function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "|") end
      _G.mapped = function(lhs) return vim.fn.maparg(lhs, "n", false, true).buffer == 1 end
      _G.again()]],
      note = "a merge that leaves two conflicts in one file, opened as git wrote it",
    },
    { wait = [[_G.mapped("co") and _G.mapped("]x")]], note = "reading the file sets the keys" },
    { keys = "]x", note = "the first conflict" },
    { expect = [[vim.api.nvim_win_get_cursor(0)[1] == 2]], note = "the cursor is on its marker" },
    { keys = "]x", note = "the next one" },
    { expect = [[vim.api.nvim_win_get_cursor(0)[1] == 11]], note = "the marker of the second" },
    { keys = "[x", note = "back" },
    { expect = [[vim.api.nvim_win_get_cursor(0)[1] == 2]], note = "the first again" },
    { keys = "co", note = "ours" },
    {
      expect = [[_G.lines():find("a|base 1|b", 1, true) == 1 and _G.lines():find("<<<<<<<", 1, true) ~= nil]],
      note = "the first is resolved, the second still there",
    },
    { keys = "]xct", note = "theirs for the second" },
    { expect = [[_G.lines() == "a|base 1|b|c|d|e|topic 2|f"]], note = "no marker is left" },
    { lua = [[vim.api.nvim_win_set_cursor(0, { 2, 3 })]] },
    { keys = "c0X<Esc>", note = "without a conflict c0 is Vim's: change to the start of the line" },
    { expect = [[_G.lines() == "a|Xe 1|b|c|d|e|topic 2|f"]], note = "it changed the text" },
    { keys = "uu", note = "undo brings the second conflict back" },
    { expect = [[_G.lines():find("<<<<<<<", 1, true) ~= nil]], note = "its markers are there" },
    { keys = "gg]xcb", note = "and the keys work on it" },
    { expect = [[_G.lines() == "a|base 1|b|c|d|e|base 2|topic 2|f"]], note = "both sides" },
    { lua = "_G.again()", note = "both conflicts again" },
    { wait = [[_G.mapped("cb")]], note = "the keys are back" },
    { keys = "]xcb", note = "both for the first" },
    { keys = "]xc0", note = "neither for the second" },
    { expect = [[_G.lines() == "a|base 1|topic 1|b|c|d|e|f"]], note = "both sides, then none" },
  },
  judge = { "ours, theirs and the markers have colours of their own that can be told apart" },
}
