-- Live check with the real husky 9 (task gitsuite.nvim/git-hooks-into-versioned-husky9-abnahme,
-- gitsuite.nvim@61c42be): a throwaway repository gets husky from npm (`npm init -y`, `npm i -D husky`,
-- `npx husky init`, core.hooksPath = .husky/_). `:Git hooks install --into-versioned` puts gitsuite's
-- line into .husky/commit-msg and .husky/pre-commit and leaves .husky/_ as husky wrote it. A real
-- commit runs through husky and the hooks: its Co-Authored-By: Claude trailer is gone, and the
-- `npm test` of husky init still ran. A file above 5 MB, committed in a terminal of the editor (a
-- real PTY: there Git for Windows gives the hook a /dev/tty too), is asked about in that terminal;
-- "n" aborts the commit. Needs npm and the network: a reported skip without npm and on CI.
local GIT_ID = '"git", "-c", "user.name=sheet", "-c", "user.email=sheet@example.invalid"'

return {
  id = "gitsuite.hooks-husky9",
  title = ":Git hooks install --into-versioned with the real husky 9: trailer gone, npm test, large file",
  task = "gitsuite.nvim/git-hooks-into-versioned-husky9-abnahme",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    { lua = [[vim.fn.executable("npm") == 1]], reason = "no npm on PATH" },
    {
      lua = [[vim.env.CI == nil or vim.env.CI == "" or vim.env.CI == "0" or vim.env.CI == "false"]],
      reason = "fetches husky from npm: not on CI",
    },
  },
  steps = {
    {
      lua = [[dofile(vim.fn.getcwd() .. "/TESTS/sheets/_helpers.lua"); _G.boot()
      _G.npm = function(...)
        local argv = vim.fn.has("win32") == 1 and { "cmd.exe", "/c", ... } or { ... }
        local r = vim.system(argv, { cwd = _G.repo, text = true }):wait(240000)
        assert(r.code == 0, table.concat(argv, " ") .. ": " .. (r.stderr or "") .. (r.stdout or ""))
      end
      _G.read = function(path)
        local f = io.open(path, "rb")
        if not f then return nil end
        local s = f:read("*a"); f:close(); return s
      end
      _G.underscore = function()
        local out = {}
        for name, kind in vim.fs.dir(_G.repo .. "/.husky/_") do
          if kind == "file" then out[#out + 1] = name .. "=" .. _G.read(_G.repo .. "/.husky/_/" .. name) end
        end
        table.sort(out)
        return table.concat(out, "|")
      end]],
      note = "a throwaway repository, gitsuite set up",
    },
    {
      lua = [[_G.npm("npm", "init", "-y")
      _G.npm("npm", "i", "-D", "husky")
      _G.npm("npx", "husky", "init")]],
      timeout = 600000,
      note = "husky 9 from npm: npm init -y, npm i -D husky, npx husky init",
    },
    {
      lua = [[local pkg = vim.json.decode(_G.read(_G.repo .. "/package.json"))
      pkg.scripts = pkg.scripts or {}
      pkg.scripts.test = "node npm-test.js"
      _G.write(_G.repo .. "/package.json", { vim.json.encode(pkg) })
      _G.write(_G.repo .. "/npm-test.js", { "require('fs').writeFileSync('npm-test-ran', 'yes')" })
      _G.husky_underscore = _G.underscore()]],
      note = "npm test leaves a mark, so the commit shows it ran",
    },
    {
      expect = [[vim.trim(vim.fn.system({ "git", "-C", _G.repo, "config", "core.hooksPath" })) == ".husky/_"]],
      note = "husky set core.hooksPath to .husky/_",
    },
    {
      lua = [[_G.forget(); vim.cmd("Git hooks install --repo=" .. _G.repo .. " --into-versioned")]],
    },
    {
      wait = [[(_G.read(_G.repo .. "/.husky/commit-msg") or ""):find("gitsuite", 1, true) ~= nil
        and (_G.read(_G.repo .. "/.husky/pre-commit") or ""):find("gitsuite", 1, true) ~= nil]],
      timeout = 10000,
      note = "gitsuite's line is in .husky/commit-msg and .husky/pre-commit",
    },
    {
      expect = [[(_G.read(_G.repo .. "/.husky/pre-commit") or ""):find("npm test", 1, true) ~= nil]],
      note = "husky's npm test stays in pre-commit",
    },
    { expect = [[_G.underscore() == _G.husky_underscore]], note = ".husky/_ is as husky wrote it" },
    {
      lua = [[_G.write(_G.repo .. "/a.txt", { "a" })
      _G.git(_G.repo, "add", "a.txt")
      local r = vim.system({ ]]
        .. GIT_ID
        .. [[, "commit", "-m", "with a trailer",
        "-m", "Co-Authored-By: Claude <noreply@anthropic.com>" }, { cwd = _G.repo, text = true }):wait(120000)
      _G.commit_said = (r.stdout or "") .. (r.stderr or "")
      assert(r.code == 0, "the commit failed: " .. _G.commit_said)]],
      timeout = 150000,
      note = "a real commit through husky 9 with a Claude trailer",
    },
    {
      expect = [[not vim.fn.system({ "git", "-C", _G.repo, "log", "-1", "--format=%B" }):find("Co-Authored-By: Claude", 1, true)
        and vim.fn.system({ "git", "-C", _G.repo, "log", "-1", "--format=%s" }):find("with a trailer", 1, true) ~= nil]],
      note = "the commit landed without the Claude trailer",
    },
    { expect = [[_G.read(_G.repo .. "/npm-test-ran") == "yes"]], note = "husky's npm test ran" },
    {
      lua = [[local f = assert(io.open(_G.repo .. "/big.bin", "wb")); f:write(string.rep("x", 6 * 1024 * 1024)); f:close()
      _G.git(_G.repo, "add", "big.bin")
      _G.head = vim.trim(vim.fn.system({ "git", "-C", _G.repo, "rev-parse", "HEAD" }))
      vim.cmd("enew")
      _G.big_exit = nil
      vim.fn.jobstart({ ]]
        .. GIT_ID
        .. [[, "commit", "-m", "big" },
        { term = true, cwd = _G.repo, on_exit = function(_, code) _G.big_exit = code end })]],
      note = "a 6 MB file staged and committed in a terminal of the editor",
    },
    {
      wait = [[table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), " "):find("Commit anyway?", 1, true) ~= nil
        and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), " "):find("big.bin", 1, true) ~= nil]],
      timeout = 120000,
      note = "the hook asks in the terminal, about big.bin",
    },
    { lua = [[vim.fn.chansend(vim.b.terminal_job_id, "n\r")]], note = "the answer: No" },
    { wait = [[_G.big_exit ~= nil]], timeout = 60000, note = "the commit in the terminal ends" },
    {
      expect = [[_G.big_exit ~= 0
        and vim.trim(vim.fn.system({ "git", "-C", _G.repo, "rev-parse", "HEAD" })) == _G.head]],
      note = "No aborts the commit: HEAD stays",
    },
  },
  manual = {
    "Committed from lazygit in Neovim (no terminal for the hook): the large file is asked about in a dialog of the editor",
  },
}
