-- Live check: the resolutions of `:Git conflict` on the conflict a real `git merge` left (diff3 style, so there is a
-- base), read from the disk. The sheet gitsuite.conflict checks the same commands on markers written into the buffer.
return {
  id = "gitsuite.conflict-merge",
  feature = "gitsuite.conflict",
  title = ":Git conflict ours/theirs/both/none/base on the conflict of a real merge",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("git") == 1]], reason = "git is not installed" },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()
      _G.git(_G.repo, "switch", "-q", "topic")
      _G.write(_G.repo .. "/notes.txt", { "one", "from topic", "three" })
      _G.git(_G.repo, "commit", "-q", "-a", "-m", "topic")
      _G.git(_G.repo, "switch", "-q", "main")
      _G.write(_G.repo .. "/notes.txt", { "one", "from main", "three" })
      _G.git(_G.repo, "commit", "-q", "-a", "-m", "main")
      assert(not pcall(_G.git, _G.repo, "merge", "-q", "topic"), "the merge must conflict")
      -- git writes the conflict into the file again, the buffer reads it, the cursor stands in it
      _G.again = function()
        _G.git(_G.repo, "checkout", "-q", "--conflict=diff3", "--", "notes.txt")
        vim.cmd("edit!")
        vim.api.nvim_win_set_cursor(0, { 3, 0 })
      end
      _G.lines = function() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "|") end
      _G.again()]],
      note = "a merge of two branches that changed the same line",
    },
    {
      expect = [[_G.lines():find("|||||||", 1, true) ~= nil]],
      note = "the conflict has a base section",
    },
    { keys = ":Git conflict ours<CR>", note = "take ours" },
    { expect = [[_G.lines() == "one|from main|three"]], note = "ours stays" },
    { lua = "_G.again()", note = "the conflict is there again" },
    { keys = ":Git conflict theirs<CR>", note = "take theirs" },
    { expect = [[_G.lines() == "one|from topic|three"]], note = "theirs stays" },
    { lua = "_G.again()", note = "the conflict is there again" },
    { keys = ":Git conflict both<CR>", note = "take both" },
    { expect = [[_G.lines() == "one|from main|from topic|three"]], note = "both stays" },
    { lua = "_G.again()", note = "the conflict is there again" },
    { keys = ":Git conflict none<CR>", note = "take neither" },
    { expect = [[_G.lines() == "one|three"]], note = "neither stays" },
    { lua = "_G.again()", note = "the conflict is there again" },
    { keys = ":Git conflict base<CR>", note = "take the base" },
    { expect = [[_G.lines() == "one|two changed|three"]], note = "the base stays" },
    { keys = ":write<CR>", note = "save" },
    {
      expect = [[_G.git(_G.repo, "diff", "--check") == ""]],
      note = "git finds no marker in the file",
    },
  },
}
