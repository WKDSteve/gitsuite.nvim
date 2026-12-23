-- Live check of `:Git hooks` over the kinds of repositories a real base_dir holds, and `--all` over them (task
-- gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor, ":Git hooks live in echten Repos"): an empty hooks
-- folder, a commit-msg hook of somebody else, a versioned .husky folder, a global core.hooksPath. Then a real commit
-- runs through the installed hook. The global config is a file of the sheet (GIT_CONFIG_GLOBAL), never the user's.
return {
  id = "gitsuite.hooks-repos",
  feature = "gitsuite.hooks",
  title = ":Git hooks install --all: empty, foreign, .husky and global hooksPath repositories; a commit loses the trailer",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  sizes = { { rows = 40, cols = 120 } },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua")
      local base = vim.fs.normalize(vim.fn.tempname())
      vim.fn.mkdir(base .. "/repos", "p")
      _G.base = base .. "/repos"
      _G.write(base .. "/gitconfig", { "[user]", "\tname = sheet", "\temail = sheet@example.invalid" })
      vim.env.GIT_CONFIG_GLOBAL = base .. "/gitconfig"
      _G.config = base .. "/gitconfig"
      _G.boot({ dashboard = { base_dir = _G.base, fetch_on_open = false } })
      for _, name in ipairs({ "empty", "foreign", "husky" }) do
        local dir = _G.base .. "/" .. name
        vim.fn.mkdir(dir, "p")
        _G.git(dir, "init", "-q", "-b", "main")
        for f in vim.fs.dir(dir .. "/.git/hooks") do os.remove(dir .. "/.git/hooks/" .. f) end
        vim.fn.mkdir(dir .. "/.git/hooks", "p")
      end
      _G.write(_G.base .. "/foreign/.git/hooks/commit-msg", { "#!/bin/sh", "# somebody else's", "exit 0" })
      vim.fn.mkdir(_G.base .. "/husky/.husky", "p")
      _G.write(_G.base .. "/husky/.husky/commit-msg", { "#!/bin/sh", "echo husky" })
      _G.git(_G.base .. "/husky", "config", "--local", "core.hooksPath", ".husky")
      _G.read = function(path)
        local f = io.open(_G.base .. "/" .. path, "rb")
        if not f then return nil end
        local text = f:read("*a"); f:close()
        return text
      end
      _G.foreign, _G.husky = _G.read("foreign/.git/hooks/commit-msg"), _G.read("husky/.husky/commit-msg")
      _G.forget()]],
      timeout = 60000,
      note = "three repositories under one base_dir; git's global config is a file of the sheet",
    },
    { keys = ":Git hooks install --all<CR>" },
    {
      wait = [[_G.noted("foreign") and _G.noted("manual") and _G.noted("installed")]],
      timeout = 20000,
      note = "the report names what was installed and what was left alone",
    },
    {
      expect = [[(_G.read("empty/.git/hooks/commit-msg") or ""):find("gitsuite-hook", 1, true) ~= nil
        and (_G.read("empty/.git/hooks/pre-commit") or ""):find("gitsuite-hook", 1, true) ~= nil]],
      note = "the empty folder has both hooks",
    },
    {
      expect = [[_G.read("foreign/.git/hooks/commit-msg") == _G.foreign
        and (_G.read("foreign/.git/hooks/pre-commit") or ""):find("gitsuite-hook", 1, true) ~= nil]],
      note = "the hook of somebody else is as it was, the free name is used",
    },
    {
      expect = [[_G.read("husky/.husky/commit-msg") == _G.husky and _G.read("husky/.husky/pre-commit") == nil
        and vim.trim(_G.git(_G.base .. "/husky", "status", "--porcelain")) == "?? .husky/"]],
      note = "the versioned folder is untouched",
    },

    {
      lua = [[local dir = _G.base .. "/empty"
      _G.write(dir .. "/a.txt", { "a" })
      _G.git(dir, "add", "a.txt")
      _G.git(dir, "commit", "-q", "-m", "a change\n\nCo-Authored-By: Claude <noreply@anthropic.com>\nCo-Authored-By: Ada <ada@example.invalid>")
      _G.message = _G.git(dir, "log", "-1", "--format=%B")]],
      timeout = 30000,
      note = "a real commit with two co-authors",
    },
    {
      expect = [[_G.message:find("a change", 1, true) ~= nil and not _G.message:find("Claude", 1, true)
        and _G.message:find("Co-Authored-By: Ada", 1, true) ~= nil]],
      note = "Claude's trailer is gone, the person's stays",
    },

    {
      lua = [[local shared = vim.fs.dirname(_G.base) .. "/shared-hooks"
      vim.fn.mkdir(shared, "p")
      _G.shared = shared
      _G.git(_G.base, "config", "--file", _G.config, "core.hooksPath", shared)
      for _, h in ipairs({ "commit-msg", "pre-commit" }) do os.remove(_G.base .. "/empty/.git/hooks/" .. h) end
      _G.forget()]],
      note = "a global core.hooksPath; the repository without hooks again",
    },
    { lua = [[vim.cmd("Git hooks install --repo=" .. vim.fn.fnameescape(_G.base .. "/empty"))]] },
    {
      wait = [[_G.noted("is set globally: the hook runs only if that folder hands over to this one")]],
      timeout = 10000,
      note = "the report says that the global folder decides",
    },
    {
      expect = [[#vim.fn.readdir(_G.shared) == 0]],
      note = "nothing is written into the global folder",
    },

    {
      lua = [[_G.git(_G.base, "config", "--file", _G.config, "--unset", "core.hooksPath"); _G.forget()]],
    },
    { keys = ":Git hooks uninstall --all<CR>" },
    {
      wait = [[_G.read("empty/.git/hooks/commit-msg") == nil and _G.read("foreign/.git/hooks/pre-commit") == nil]],
      timeout = 20000,
      note = "uninstall --all takes gitsuite's hooks out",
    },
    {
      expect = [[_G.read("foreign/.git/hooks/commit-msg") == _G.foreign and _G.read("husky/.husky/commit-msg") == _G.husky]],
      note = "and only those",
    },
  },
}
