-- TESTS/gitsuite/panel_ops_spec.lua -- the status panel's push, pull and fetch, and continuing or
-- aborting a merge or rebase that stopped on a conflict, against real repositories.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
local F = dofile(dir_of_spec .. "git_fixture.lua")

describe("gitsuite.features.ui.panel: network and stopped operations", function()
  editor_scope.install()

  local IDENTITY = "[user]\n\tname = t\n\temail = t@example.invalid\n[core]\n\tautocrlf = false\n"

  -- base: `main` and `other` both change a.txt, one commit each on top of "first".
  local root = F.template_root()
  local base = root .. "/base"
  vim.fn.mkdir(base, "p")
  F.git(base, "init", "-q", "-b", "main")
  F.append_config(base, IDENTITY)
  vim.fn.writefile({ "one" }, base .. "/a.txt")
  vim.fn.writefile({ "b" }, base .. "/b.txt")
  F.git(base, "add", "-A")
  F.git(base, "commit", "-q", "-m", "first")
  F.git(base, "branch", "other")
  vim.fn.writefile({ "ours" }, base .. "/a.txt")
  F.git(base, "commit", "-q", "-am", "ours")
  F.git(base, "checkout", "-q", "other")
  vim.fn.writefile({ "theirs" }, base .. "/a.txt")
  F.git(base, "commit", "-q", "-am", "theirs")
  local other_sha = F.git(base, "rev-parse", "HEAD")

  ---@param dir string
  ---@param ... string
  ---@return integer code
  local function git_may_fail(dir, ...)
    return vim.system({ "git", "-C", dir, ... }, { text = true, env = F.ENV }):wait().code
  end

  -- merging: on main, `git merge other` stopped on a.txt.
  local merging = root .. "/merging"
  F.copy(base, merging)
  F.git(merging, "checkout", "-q", "main")
  assert(git_may_fail(merging, "merge", "-q", "other") ~= 0, "the merge should conflict")

  -- rebasing: on other, `git rebase main` stopped on a.txt.
  local rebasing = root .. "/rebasing"
  F.copy(base, rebasing)
  assert(git_may_fail(rebasing, "rebase", "main") ~= 0, "the rebase should conflict")

  -- remote: a bare clone of base, and a clone of it on main.
  local bare = root .. "/bare.git"
  F.git(root, "clone", "-q", "--bare", base, bare)
  local clone = root .. "/clone"
  F.git(root, "clone", "-q", "-b", "main", bare, clone)
  F.append_config(clone, IDENTITY)

  local panel
  local repo
  local count = 0
  local said ---@type { level: string, msg: string }[]
  local real_notify = {}
  local kit, real_confirm

  local function wait_idle()
    assert(
      vim.wait(20000, function()
        return panel.state() ~= nil and panel.idle()
      end, 10),
      "the panel did not settle"
    )
  end

  ---@param template string
  local function open(template)
    count = count + 1
    repo = root .. "/case" .. count
    F.copy(template, repo)
    panel.open(repo)
    wait_idle()
  end

  ---@return string
  local function title()
    local t = vim.api.nvim_win_get_config(panel.state().files.winid).title
    return type(t) == "table"
        and table.concat(vim.tbl_map(function(c)
          return c[1]
        end, t))
      or tostring(t)
  end

  ---@param level string
  ---@return string all messages of `level`, joined
  local function messages(level)
    local out = {}
    for _, m in ipairs(said) do
      if m.level == level then out[#out + 1] = m.msg end
    end
    return table.concat(out, "\n")
  end

  ---@param name string
  ---@return boolean
  local function in_gitdir(name)
    return vim.uv.fs_stat(repo .. "/.git/" .. name) ~= nil
  end

  ---@param answers string[] what the dialogs answer, one after another
  local function answer_with(answers)
    local i = 0
    kit.confirm = function(opts)
      i = i + 1
      opts.on_answer(answers[i])
    end
  end

  before_each(function()
    package.loaded["gitsuite.features.ui.panel"] = nil
    panel = require("gitsuite.features.ui.panel")
    said = {}
    local notify = require("gitsuite.util.notify")
    for _, level in ipairs({ "info", "warn", "error" }) do
      real_notify[level] = notify[level]
      notify[level] = function(msg)
        said[#said + 1] = { level = level, msg = msg }
      end
    end
    kit = require("ui.kit")
    real_confirm = kit.confirm
  end)

  after_each(function()
    if panel.state() then panel.close() end
    local notify = require("gitsuite.util.notify")
    for level, fn in pairs(real_notify) do
      notify[level] = fn
    end
    kit.confirm = real_confirm
    require("gitsuite.features.dashboard.repo_state").reset()
  end)

  describe("a merge that stopped", function()
    it("is named in the title, and the footer offers m", function()
      open(merging)
      assert.truthy(title():find("MERGING", 1, true), title())
      local footer = vim.api.nvim_win_get_config(panel.state().files.winid).footer
      local text = table.concat(vim.tbl_map(function(c)
        return c[1]
      end, footer))
      assert.truthy(text:find("Continue/abort", 1, true), text)
    end)

    it("does not continue while a file is unmerged", function()
      open(merging)
      panel.continue_op()
      wait_idle()
      assert.is_true(in_gitdir("MERGE_HEAD"))
      assert.truthy(messages("warn"):find("a.txt", 1, true), messages("warn"))
    end)

    it(
      "asks before it continues with conflict markers staged, and Cancel keeps the merge",
      function()
        open(merging)
        F.git(repo, "add", "a.txt") -- the markers are still in it
        panel.refresh()
        wait_idle()
        local asked
        kit.confirm = function(opts)
          asked = opts.question
          opts.on_answer("Cancel")
        end
        panel.continue_op()
        wait_idle()
        assert.is_true(in_gitdir("MERGE_HEAD"))
        assert.truthy((asked or ""):find("Conflict markers", 1, true), asked)
        assert.truthy((asked or ""):find("a.txt", 1, true), asked)
      end
    )

    it("asks too when the check for markers itself fails", function()
      open(merging)
      F.git(repo, "add", "a.txt") -- the markers are still in it
      panel.refresh()
      wait_idle()
      local asked
      kit.confirm = function(opts)
        asked = opts.question
        opts.on_answer("Cancel")
      end
      local git = require("lib.nvim.git")
      local real = git.run_async
      git.run_async = function(args, opts, done)
        if vim.tbl_contains(args, "--check") then
          return done({ ok = false, code = 137, signal = 9, stdout = "", stderr = "killed" })
        end
        return real(args, opts, done)
      end
      panel.continue_op()
      git.run_async = real
      wait_idle()
      assert.is_true(in_gitdir("MERGE_HEAD"))
      assert.truthy((asked or ""):find("Could not check", 1, true), asked)
      assert.truthy(asked:find("killed", 1, true), asked)
    end)

    it("continues anyway when told so: a file may hold markers on purpose", function()
      open(merging)
      F.git(repo, "add", "a.txt")
      panel.refresh()
      wait_idle()
      answer_with({ "Continue anyway" })
      panel.continue_op()
      wait_idle()
      assert.equals("", messages("error"))
      assert.is_false(in_gitdir("MERGE_HEAD"))
      assert.equals(other_sha, F.git(repo, "rev-parse", "HEAD^2"))
    end)

    it(
      "continues once resolved and staged: a merge commit, the title back to the branch",
      function()
        open(merging)
        vim.fn.writefile({ "resolved" }, repo .. "/a.txt")
        F.git(repo, "add", "a.txt")
        panel.refresh()
        wait_idle()
        answer_with({ "Continue" })
        panel.op_menu()
        wait_idle()
        assert.equals("", messages("error"))
        assert.is_false(in_gitdir("MERGE_HEAD"))
        assert.equals(other_sha, F.git(repo, "rev-parse", "HEAD^2"))
        assert.is_nil(title():find("MERGING", 1, true), title())
      end
    )

    it("aborts only after the second question, back to the branch as it was", function()
      open(merging)
      answer_with({ "Abort", "Cancel" })
      panel.op_menu()
      wait_idle()
      assert.is_true(in_gitdir("MERGE_HEAD"), "Cancel changes nothing")
      answer_with({ "Abort", "Abort merge" })
      panel.op_menu()
      wait_idle()
      assert.is_false(in_gitdir("MERGE_HEAD"))
      assert.same({ "ours" }, vim.fn.readfile(repo .. "/a.txt"))
    end)

    it("a late Abort does not hit the repository the panel shows by then", function()
      open(merging)
      local answer
      kit.confirm = function(opts)
        answer = opts.on_answer
      end
      panel.abort_op()
      open(merging)
      answer("Abort merge")
      wait_idle()
      assert.is_true(in_gitdir("MERGE_HEAD"), "the merge of the other repository goes on")
    end)

    it("a late Continue does not hit the repository the panel shows by then", function()
      open(merging)
      local answer
      kit.confirm = function(opts)
        answer = opts.on_answer
      end
      panel.op_menu()
      open(merging)
      vim.fn.writefile({ "resolved" }, repo .. "/a.txt")
      F.git(repo, "add", "a.txt")
      panel.refresh()
      wait_idle()
      answer("Continue")
      wait_idle()
      assert.is_true(in_gitdir("MERGE_HEAD"), "the other merge is not concluded")
    end)

    it("opens a conflicted file with the conflict keys, on its first conflict", function()
      open(merging)
      -- Loaded before: no BufReadPost fires when the panel opens it.
      local buf = vim.fn.bufadd(repo .. "/a.txt")
      vim.fn.bufload(buf)
      local lnum
      for i, l in ipairs(vim.api.nvim_buf_get_lines(panel.state().files.bufnr, 0, -1, false)) do
        if l:find("a.txt", 1, true) then lnum = i end
      end
      vim.api.nvim_win_set_cursor(panel.state().files.winid, { lnum, 0 })
      vim.fn.maparg("<CR>", "n", false, true).callback()
      assert.equals(buf, vim.api.nvim_get_current_buf())
      assert.equals(1, vim.fn.maparg("co", "n", false, true).buffer, "co is bound")
      local cursor = vim.api.nvim_win_get_cursor(0)[1]
      assert.truthy(vim.fn.getline(cursor):find("^<<<<<<<"), vim.fn.getline(cursor))
      vim.cmd("silent! bwipeout! " .. buf)
    end)
  end)

  describe("a rebase that stopped", function()
    it("is named in the title with its branch and step", function()
      open(rebasing)
      -- Only the verb in capitals: a branch name is shown as it is spelled.
      assert.truthy(title():find("REBASING other 1/1", 1, true), title())
      assert.truthy(title():find("· other ·", 1, true), "the branch, not 'detached': " .. title())
    end)

    it("continues without an editor, keeping the commit's message", function()
      open(rebasing)
      vim.fn.writefile({ "resolved" }, repo .. "/a.txt")
      F.git(repo, "add", "a.txt")
      panel.refresh()
      wait_idle()
      panel.continue_op()
      wait_idle()
      assert.equals("", messages("error"))
      assert.is_false(in_gitdir("rebase-merge"))
      assert.equals("theirs", F.git(repo, "log", "-1", "--format=%s"))
      assert.equals(F.git(repo, "rev-parse", "main"), F.git(repo, "rev-parse", "HEAD~1"))
    end)
  end)

  it("m says so when nothing stopped", function()
    open(clone)
    answer_with({ "Continue" })
    panel.op_menu()
    wait_idle()
    assert.truthy(messages("info"):find("No merge", 1, true), messages("info"))
  end)

  describe("network", function()
    local remote

    ---@param template string
    local function open_clone(template)
      count = count + 1
      remote = root .. "/case" .. count .. ".git"
      F.copy(bare, remote)
      open(template)
      F.point_remote(repo, "origin", remote)
    end

    it("P pushes the current branch", function()
      open_clone(clone)
      vim.fn.writefile({ "new" }, repo .. "/c.txt")
      F.git(repo, "add", "c.txt")
      F.git(repo, "commit", "-q", "-m", "c")
      panel.net("push")
      wait_idle()
      assert.equals("", messages("error"))
      assert.equals(F.git(repo, "rev-parse", "HEAD"), F.git(remote, "rev-parse", "main"))
      assert.truthy(messages("info"):find("pushed 1 commit", 1, true), messages("info"))
    end)

    it("p pulls (fast-forward) and f fetches without touching the work tree", function()
      open_clone(clone)
      local tip = F.git(repo, "rev-parse", "HEAD")
      F.git(repo, "reset", "-q", "--hard", "HEAD~1")
      panel.net("pull")
      wait_idle()
      assert.equals("", messages("error"))
      assert.equals(tip, F.git(repo, "rev-parse", "HEAD"))

      F.git(remote, "update-ref", "refs/heads/main", other_sha)
      panel.net("fetch")
      wait_idle()
      assert.equals("", messages("error"))
      assert.equals(other_sha, F.git(repo, "rev-parse", "origin/main"))
      assert.equals(tip, F.git(repo, "rev-parse", "HEAD"))
    end)

    it("waits for nothing a dashboard action holds: refused, nothing pushed", function()
      open_clone(clone)
      F.git(repo, "commit", "-q", "--allow-empty", "-m", "c")
      local repo_state = require("gitsuite.features.dashboard.repo_state")
      assert.is_true(repo_state.try_lock(panel.state().root, "pull"))
      panel.net("push")
      wait_idle()
      assert.truthy(messages("warn"):find("pull already running", 1, true), messages("warn"))
      assert.are_not.equal(F.git(repo, "rev-parse", "HEAD"), F.git(remote, "rev-parse", "main"))
    end)
  end)

  it("stages into its own repository when git started Neovim as its editor", function()
    count = count + 1
    repo = root .. "/case" .. count
    F.copy(base, repo)
    vim.fn.writefile({ "changed" }, repo .. "/b.txt")
    local foreign = root .. "/foreign-index-" .. count
    -- What `git --git-dir=<elsewhere> commit -a` hands its editor (measured with git 2.53).
    local vars = {
      GIT_PREFIX = "sub/",
      GIT_INDEX_FILE = foreign,
      GIT_DIR = root .. "/elsewhere/.git",
      GIT_WORK_TREE = ".",
      GIT_AUTHOR_DATE = "@1000000000 +0000",
    }
    local uv = vim.uv
    local old = {}
    for k, v in pairs(vars) do
      old[k] = uv.os_getenv(k) or false
      uv.os_setenv(k, v)
    end
    local ok, err = pcall(function()
      panel.open(repo)
      wait_idle()
      local lnum
      for i, l in ipairs(vim.api.nvim_buf_get_lines(panel.state().files.bufnr, 0, -1, false)) do
        if l == "  M  b.txt" then lnum = i end
      end
      assert(lnum, "b.txt is listed as changed")
      panel.act("stage", lnum, lnum)
      wait_idle()
    end)
    for k, v in pairs(old) do
      if v then
        uv.os_setenv(k, v)
      else
        uv.os_unsetenv(k)
      end
    end
    assert(ok, err)
    assert.equals("M  b.txt", F.git(repo, "status", "--porcelain", "--", "b.txt"))
    assert.is_nil(vim.uv.fs_stat(foreign), "the inherited index was not written")
    assert.truthy(messages("info"):find("GIT_INDEX_FILE", 1, true), messages("info"))
    assert.equals("", messages("error"))
  end)
end)
