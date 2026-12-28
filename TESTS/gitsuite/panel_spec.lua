-- TESTS/gitsuite/panel_spec.lua -- `:Git ui panel`: the status panel against real repositories.
-- What is pinned is what the panel shows and what its keys did to the index and the work tree.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
local F = dofile(dir_of_spec .. "git_fixture.lua")

describe("gitsuite.features.ui.panel", function()
  editor_scope.install()

  local panel
  local template = F.template_root() .. "/repo"
  vim.fn.mkdir(template, "p")
  F.git(template, "init", "-q", "-b", "main")
  F.git(template, "config", "core.autocrlf", "false")
  for _, name in ipairs({ "a.txt", "b.txt", "c.txt" }) do
    vim.fn.writefile({ "one " .. name }, template .. "/" .. name)
  end
  F.git(template, "add", "-A")
  F.git(template, "commit", "-q", "-m", "first")

  local repo
  local count = 0

  ---@param path string
  ---@param text string
  local function write(path, text)
    vim.fn.writefile({ text }, repo .. "/" .. path)
  end

  local function wait_idle()
    assert(
      vim.wait(20000, function()
        return panel.state() ~= nil and panel.idle()
      end, 10),
      "the panel did not settle"
    )
  end

  ---@return string[]
  local function lines()
    return vim.api.nvim_buf_get_lines(panel.state().files.bufnr, 0, -1, false)
  end

  ---@param text string
  ---@return integer
  local function line_of(text)
    for i, l in ipairs(lines()) do
      if l == text then return i end
    end
    error(("no line %q in:\n%s"):format(text, table.concat(lines(), "\n")))
  end

  ---@return string porcelain status, `XY path` per entry, sorted by path
  local function status()
    -- Not F.git: it trims, and the leading blank of " M" is the point.
    local res = vim.system({ "git", "-C", repo, "status", "--porcelain" }, { text = true }):wait()
    assert.equals(0, res.code, res.stderr)
    local list = vim.split(res.stdout or "", "\n", { trimempty = true })
    table.sort(list, function(a, b)
      return a:sub(4) < b:sub(4)
    end)
    return table.concat(list, "|")
  end

  --- A path with its symlinks resolved: on macOS `/tmp` is `/private/tmp`, and git reports the
  --- repository root resolved, so the panel opens the same file under the other spelling.
  ---@param path string
  ---@return string
  local function resolved(path)
    return F.path(vim.uv.fs_realpath(path) or path)
  end

  local function open()
    panel.open(repo)
    wait_idle()
  end

  ---@param verb "stage"|"unstage"|"discard"
  ---@param first string line text
  ---@param last? string line text
  local function act(verb, first, last)
    local a = line_of(first)
    panel.act(verb, a, last and line_of(last) or a)
    wait_idle()
  end

  before_each(function()
    package.loaded["gitsuite.features.ui.panel"] = nil
    panel = require("gitsuite.features.ui.panel")
    count = count + 1
    repo = F.template_root() .. "/case" .. count
    F.copy(template, repo)
  end)

  after_each(function()
    if panel.state() then panel.close() end
  end)

  it("shows the changes in sections, with the repository and the branch in the title", function()
    write("a.txt", "changed a")
    write("b.txt", "changed b")
    F.git(repo, "add", "b.txt")
    write("new file.txt", "new")
    open()
    assert.same({
      "▾ Staged (1)",
      "  M  b.txt",
      "",
      "▾ Unstaged (1)",
      "  M  a.txt",
      "",
      "▾ Untracked (1)",
      "  ?  new file.txt",
    }, lines())
    local title = vim.api.nvim_win_get_config(panel.state().files.winid).title
    local text = type(title) == "table"
        and table.concat(vim.tbl_map(function(c)
          return c[1]
        end, title))
      or tostring(title)
    assert.truthy(text:find("case" .. count, 1, true), text)
    assert.truthy(text:find("main", 1, true), text)
  end)

  describe("User ReplacerDone", function()
    ---@param data table
    local function replacer_done(data)
      vim.api.nvim_exec_autocmds("User", { pattern = "ReplacerDone", data = data })
    end

    it("reloads after a run wrote files, though no buffer was written", function()
      open()
      assert.same({ "Nothing to commit, working tree clean" }, lines())
      write("a.txt", "rewritten by :Replace")
      replacer_done({
        reason = "applied",
        applied = true,
        files = 1,
        spots = 1,
        old = "one",
        new = "two",
      })
      assert.is_true(
        vim.wait(20000, function()
          return panel.idle() and lines()[1] == "▾ Unstaged (1)"
        end, 10),
        "the panel did not reload: " .. table.concat(lines(), "|")
      )
      assert.same({ "▾ Unstaged (1)", "  M  a.txt" }, lines())
    end)

    it("leaves the panel alone when the run wrote nothing", function()
      open()
      write("a.txt", "changed behind its back")
      replacer_done({
        reason = "cancelled",
        applied = false,
        files = 0,
        spots = 0,
        old = "x",
        new = "y",
      })
      vim.wait(300, function()
        return false
      end, 10)
      wait_idle()
      assert.same({ "Nothing to commit, working tree clean" }, lines())
    end)

    it("folds a burst of runs into one reload running and one waiting", function()
      open()
      local reloads = 0
      local gitq = require("gitsuite.util.gitq")
      local all = gitq.all
      gitq.all = function(...)
        reloads = reloads + 1
        return all(...)
      end
      for _ = 1, 20 do
        replacer_done({
          reason = "applied",
          applied = true,
          files = 1,
          spots = 1,
          old = "a",
          new = "b",
        })
      end
      wait_idle()
      gitq.all = all
      assert.is_true(reloads >= 1 and reloads <= 2, "reloads: " .. reloads)
    end)

    it("is not heard once the panel is closed", function()
      open()
      panel.close()
      assert.has_no.errors(function()
        replacer_done({
          reason = "applied",
          applied = true,
          files = 1,
          spots = 1,
          old = "a",
          new = "b",
        })
      end)
    end)
  end)

  it("says so for a clean tree", function()
    open()
    assert.same({ "Nothing to commit, working tree clean" }, lines())
  end)

  it("binds every key of its key table on the panel buffer, s/u/x also in Visual mode", function()
    open()
    local buf = panel.state().files.bufnr
    for _, k in ipairs(panel.keys()) do
      for _, lhs in ipairs(k.keys) do
        assert.is_true(vim.fn.maparg(lhs, "n", false, true).buffer == 1, "normal " .. lhs)
        if k.visual then
          assert.is_true(vim.fn.maparg(lhs, "x", false, true).buffer == 1, "visual " .. lhs)
        end
      end
    end
    assert.equals(buf, vim.api.nvim_get_current_buf(), "the panel has the focus")
  end)

  it("stages the file under the cursor, and a whole section from its header", function()
    write("a.txt", "changed a")
    write("b.txt", "changed b")
    write("new.txt", "new")
    open()
    act("stage", "  M  a.txt")
    assert.equals("M  a.txt| M b.txt|?? new.txt", status())
    act("stage", "▾ Untracked (1)")
    assert.equals("M  a.txt| M b.txt|A  new.txt", status())
    assert.same(
      { "▾ Staged (2)", "  M  a.txt", "  A  new.txt", "", "▾ Unstaged (1)", "  M  b.txt" },
      lines()
    )
  end)

  it("stages a Visual range of files", function()
    write("a.txt", "changed a")
    write("b.txt", "changed b")
    write("c.txt", "changed c")
    open()
    act("stage", "  M  a.txt", "  M  b.txt")
    assert.equals("M  a.txt|M  b.txt| M c.txt", status())
  end)

  it("unstages, and refuses to unstage what is not staged", function()
    write("a.txt", "changed a")
    write("b.txt", "changed b")
    F.git(repo, "add", "a.txt")
    open()
    act("unstage", "  M  b.txt")
    assert.equals("M  a.txt| M b.txt", status(), "nothing changed")
    act("unstage", "  M  a.txt")
    assert.equals(" M a.txt| M b.txt", status())
  end)

  describe("untracked files where a discard would write", function()
    local kit = require("ui.kit")
    local notify = require("gitsuite.util.notify")
    local real_confirm, real_warn = kit.confirm, notify.warn
    local said

    before_each(function()
      said = {}
      kit.confirm = function(opts)
        opts.on_answer("Discard")
      end
      notify.warn = function(msg)
        said[#said + 1] = msg
      end
    end)

    after_each(function()
      kit.confirm, notify.warn = real_confirm, real_warn
    end)

    local function folder_with_work()
      vim.fn.mkdir(repo .. "/a.txt", "p")
      write("a.txt/mine", "my work")
    end

    for _, case in ipairs({
      {
        what = "a staged deletion, a folder of that name since",
        row = "  D  a.txt",
        prepare = function()
          F.git(repo, "rm", "-q", "a.txt")
          folder_with_work()
        end,
      },
      {
        what = "a deletion in the work tree, a folder of that name since",
        row = "  D  a.txt",
        prepare = function()
          vim.fn.delete(repo .. "/a.txt")
          folder_with_work()
        end,
      },
    }) do
      it("@spawn keeps them: " .. case.what, function()
        case.prepare()
        open()
        act("discard", case.row)
        assert.same({ "my work" }, vim.fn.readfile(repo .. "/a.txt/mine"))
        assert.truthy(table.concat(said, "\n"):find("would be lost: a.txt", 1, true))
      end)
    end
  end)

  describe("git rm --cached: a staged deletion whose file is still there", function()
    local git = require("lib.nvim.git")
    local notify = require("gitsuite.util.notify")
    local kit = require("ui.kit")
    local real_parse, real_confirm = git.parse_status, kit.confirm
    local real_warn, real_info = notify.warn, notify.info
    local asked, said

    before_each(function()
      asked, said = nil, {}
      -- `index_code` comes with a newer lib.nvim: set here, so the case is the same with both.
      git.parse_status = function(raw)
        local map = real_parse(raw)
        local st = map["a.txt"]
        if st and st.code == "??" and raw:find("D  a.txt\0", 1, true) then st.index_code = "D " end
        return map
      end
      kit.confirm = function(opts)
        asked = opts.question
        opts.on_answer("Discard")
      end
      notify.warn = function(msg)
        said[#said + 1] = msg
      end
      notify.info = notify.warn
      F.git(repo, "rm", "-q", "--cached", "a.txt")
      write("a.txt", "my work")
    end)

    after_each(function()
      git.parse_status, kit.confirm = real_parse, real_confirm
      notify.warn, notify.info = real_warn, real_info
    end)

    local function on_disk()
      return vim.fn.readfile(repo .. "/a.txt")
    end

    it("@spawn is listed as staged and as untracked, each with its own preview", function()
      open()
      assert.same(
        { "▾ Staged (1)", "  D  a.txt", "", "▾ Untracked (1)", "  ?  a.txt" },
        lines()
      )
      vim.api.nvim_win_set_cursor(panel.state().files.winid, { line_of("  D  a.txt"), 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", { buffer = panel.state().files.bufnr })
      assert.is_true(
        vim.wait(10000, function()
          local shown = vim.api.nvim_buf_get_lines(panel.state().preview.bufnr, 0, -1, false)
          return vim.tbl_contains(shown, "-one a.txt")
        end, 10),
        "the preview does not show the staged deletion"
      )
    end)

    it("@spawn unstaging it leaves the file on disk as it is", function()
      open()
      act("unstage", "  D  a.txt")
      assert.equals(" M a.txt", status())
      assert.same({ "my work" }, on_disk())
      assert.same({ "▾ Unstaged (1)", "  M  a.txt" }, lines())
    end)

    it("@spawn discarding it does not write over the file", function()
      open()
      act("discard", "  D  a.txt")
      assert.is_nil(asked, "nothing to ask about")
      assert.truthy(table.concat(said, "\n"):find("write over it: a.txt", 1, true))
      assert.same({ "my work" }, on_disk())
      assert.equals("D  a.txt|?? a.txt", status())
    end)

    it("@spawn discarding both of its lines keeps the file, other untracked files go", function()
      write("junk.txt", "junk")
      open()
      act("discard", "  D  a.txt", "  ?  junk.txt")
      assert.same({ "my work" }, on_disk())
      assert.is_nil(vim.uv.fs_stat(repo .. "/junk.txt"))
      assert.falsy(asked:find("a.txt", 1, true), asked)
      assert.equals("D  a.txt|?? a.txt", status())
      -- on its own it is an untracked file like any other
      act("discard", "  ?  a.txt")
      assert.is_nil(vim.uv.fs_stat(repo .. "/a.txt"))
    end)

    it("@spawn staging it does nothing, the commit buffer names it", function()
      open()
      act("stage", "  D  a.txt")
      assert.equals("D  a.txt|?? a.txt", status())
      local staged = panel.state().by.staged
      local text = table.concat(
        require("gitsuite.features.ui.panel.commit").template(nil, staged, false),
        "\n"
      )
      assert.truthy(text:find("#\tdeleted:    a.txt", 1, true), text)
      assert.same({ "my work" }, on_disk())
    end)

    it("@spawn is untracked only with a lib.nvim that has no index_code", function()
      git.parse_status = function(raw)
        local map = real_parse(raw)
        for _, st in pairs(map) do
          st.index_code = nil
        end
        return map
      end
      open()
      assert.same({ "▾ Untracked (1)", "  ?  a.txt" }, lines())
    end)
  end)

  describe("discard", function()
    local kit, real_confirm, asked
    before_each(function()
      kit = require("ui.kit")
      real_confirm = kit.confirm
      asked = nil
    end)
    after_each(function()
      kit.confirm = real_confirm
    end)

    ---@param answer string
    local function answer_with(answer)
      kit.confirm = function(opts)
        asked = opts.question
        opts.on_answer(answer)
      end
    end

    it("asks first, and Cancel changes nothing", function()
      write("a.txt", "changed a")
      open()
      answer_with("Cancel")
      act("discard", "  M  a.txt")
      assert.truthy(asked and asked:find("cannot be undone", 1, true), asked)
      assert.equals(" M a.txt", status())
    end)

    it("throws away the unstaged change on Discard", function()
      write("a.txt", "changed a")
      open()
      answer_with("Discard")
      act("discard", "  M  a.txt")
      assert.equals("", status())
      assert.same({ "one a.txt" }, vim.fn.readfile(repo .. "/a.txt"))
      assert.same({ "Nothing to commit, working tree clean" }, lines())
    end)

    it("discarding a copy leaves the file it was copied from alone", function()
      -- Long enough for git to call it a copy; only with status.renames=copies is one reported.
      local text = {}
      for i = 1, 20 do
        text[i] = "line " .. i
      end
      vim.fn.writefile(text, repo .. "/a.txt")
      F.git(repo, "commit", "-q", "-am", "long")
      F.append_config(repo, "[status]\n\trenames = copies\n")
      vim.fn.writefile(text, repo .. "/copy.txt")
      text[21] = "staged work"
      vim.fn.writefile(text, repo .. "/a.txt")
      F.git(repo, "add", "-A")
      text[22] = "unstaged work"
      vim.fn.writefile(text, repo .. "/a.txt")
      open()
      answer_with("Discard")
      act("discard", "  C  copy.txt ← a.txt")
      assert.equals("MM a.txt", status())
      assert.same(text, vim.fn.readfile(repo .. "/a.txt"))
      assert.is_nil(vim.uv.fs_stat(repo .. "/copy.txt"))
    end)

    it("a selection with a new file changed again after staging is discarded whole", function()
      write("new.txt", "new")
      F.git(repo, "add", "new.txt")
      write("new.txt", "changed again")
      write("a.txt", "changed a")
      open()
      answer_with("Discard")
      act("discard", "▾ Staged (1)", "  M  new.txt")
      assert.equals("", status())
      assert.same({ "one a.txt" }, vim.fn.readfile(repo .. "/a.txt"))
      assert.truthy(asked:find("changes of 2 paths", 1, true), asked)
    end)

    it(
      "says that the unstaged change of a staged file is lost too, only when there is one",
      function()
        for _, name in ipairs({ "a.txt", "b.txt", "c.txt" }) do
          write(name, "staged")
        end
        F.git(repo, "add", "-A")
        write("a.txt", "and unstaged")
        open()
        answer_with("Cancel")
        act("discard", "  M  b.txt", "  M  c.txt")
        assert.is_nil(asked:find("unstaged", 1, true), asked)
        act("discard", "▾ Staged (3)")
        assert.truthy(asked:find("The unstaged change of a.txt is lost too.", 1, true), asked)
        act("discard", "▾ Unstaged (1)")
        assert.is_nil(asked:find("lost too", 1, true), asked)
        write("b.txt", "and unstaged")
        panel.refresh()
        wait_idle()
        act("discard", "▾ Staged (3)")
        local want = "The unstaged changes of 2 files are lost too:\n  a.txt\n  b.txt"
        assert.truthy(vim.endswith(asked, want), asked)
        assert.equals("MM a.txt|MM b.txt|M  c.txt", status())
      end
    )

    it("does not empty a file added with git add -N, nor one renamed that way", function()
      write("new.txt", "only here")
      assert.equals(0, vim.fn.rename(repo .. "/b.txt", repo .. "/moved.txt"))
      F.git(repo, "add", "-N", "new.txt", "moved.txt")
      write("a.txt", "changed a")
      assert.equals(" M a.txt| R moved.txt| A new.txt", (status():gsub(" ?b%.txt %-> ", " ")))
      open()
      answer_with("Discard")
      act("discard", "▾ Unstaged (3)")
      assert.same({ "one a.txt" }, vim.fn.readfile(repo .. "/a.txt"), "the others are discarded")
      assert.same({ "only here" }, vim.fn.readfile(repo .. "/new.txt"))
      assert.same({ "one b.txt" }, vim.fn.readfile(repo .. "/moved.txt"))
      assert.truthy(asked:find("changes of 1 path?", 1, true), asked)
    end)

    describe("a file that is not tracked at the name a staged change took away", function()
      local notify = require("gitsuite.util.notify")
      local warned, real_warn, real_info
      before_each(function()
        warned, real_warn, real_info = {}, notify.warn, notify.info
        notify.warn = function(msg)
          warned[#warned + 1] = msg
        end
        notify.info = notify.warn
      end)
      after_each(function()
        notify.warn, notify.info = real_warn, real_info
      end)

      it("a new file at the old name of a rename is not written over", function()
        F.git(repo, "mv", "a.txt", "moved.txt")
        write("a.txt", "a new file")
        write("b.txt", "staged")
        F.git(repo, "add", "b.txt")
        open()
        answer_with("Discard")
        act("discard", "▾ Staged (2)")
        assert.same({ "a new file" }, vim.fn.readfile(repo .. "/a.txt"))
        assert.equals(1, vim.fn.filereadable(repo .. "/moved.txt"))
        assert.same({ "one b.txt" }, vim.fn.readfile(repo .. "/b.txt"), "the others are discarded")
        local all = table.concat(warned, "\n")
        assert.truthy(all:find("write over it: a.txt", 1, true), all)
      end)

      it("nor one written at the name of a deleted file since the panel was read", function()
        F.git(repo, "rm", "-q", "a.txt")
        open()
        write("a.txt", "work")
        answer_with("Discard")
        act("discard", "▾ Staged (1)")
        assert.same({ "work" }, vim.fn.readfile(repo .. "/a.txt"))
        assert.is_nil(asked, "nothing to ask about")
        assert.truthy(table.concat(warned, "\n"):find("write over it: a.txt", 1, true))
      end)

      it("nor one that came while the question stood", function()
        F.git(repo, "rm", "-q", "a.txt")
        open()
        kit.confirm = function(opts)
          write("a.txt", "came meanwhile")
          opts.on_answer("Discard")
        end
        act("discard", "▾ Staged (1)")
        assert.same({ "came meanwhile" }, vim.fn.readfile(repo .. "/a.txt"))
      end)

      it("a rename and a deletion with nothing in the way are discarded", function()
        F.git(repo, "mv", "a.txt", "moved.txt")
        F.git(repo, "rm", "-q", "b.txt")
        open()
        answer_with("Discard")
        act("discard", "▾ Staged (2)")
        assert.equals("", status())
        assert.same({}, warned)
      end)

      it("a rename that only changes the case is discarded", function()
        F.git(repo, "mv", "a.txt", "A.txt")
        open()
        answer_with("Discard")
        act("discard", "▾ Staged (1)")
        assert.equals("", status())
        assert.same({}, warned)
      end)

      describe("with file numbers that prove nothing", function()
        local real_lstat = vim.uv.fs_lstat

        --- Both spellings answer the same numbers, times and size, so that nothing a stat result holds tells two
        --- apart; `alias` is answered for by `entry`, as a disk that ignores case does.
        ---@param ino number above 2^53 (rounded), or 0 (a disk without file numbers)
        ---@param alias? string
        ---@param entry? string
        ---@param dev? number
        local function numbers(ino, alias, entry, dev)
          vim.uv.fs_lstat = function(path, ...)
            if alias and path:sub(-#alias) == alias then
              path = path:sub(1, -#alias - 1) .. entry
            end
            local st = real_lstat(path, ...)
            if st then
              st.ino, st.dev, st.size = ino, dev or 2 ^ 54, 1
              st.birthtime, st.mtime = { sec = 1, nsec = 0 }, { sec = 1, nsec = 0 }
            end
            return st
          end
        end

        after_each(function()
          vim.uv.fs_lstat = real_lstat
        end)

        -- A number with its highest bit set (NTFS) arrives negative. Without lib.nvim's `same_file` the panel judges
        -- the numbers itself. The second file is invented (the folder lists both spellings), so this runs on every disk.
        it("keeps the other file with an older lib.nvim: negative numbers above 2^53", function()
          local key = "lib.nvim.fs.same_file"
          local loaded, preload = package.loaded[key], package.preload[key]
          local real_scandir, real_next = vim.uv.fs_scandir, vim.uv.fs_scandir_next
          F.git(repo, "mv", "a.txt", "A.txt")
          open()
          package.loaded[key] = nil
          package.preload[key] = function()
            error("an older lib.nvim")
          end
          numbers(-(2 ^ 55), "/a.txt", "/A.txt", 1)
          vim.uv.fs_scandir = function(dir, ...)
            -- git names the root without links: on macOS the temporary folder is reached through one
            if vim.uv.fs_realpath(dir) == vim.uv.fs_realpath(repo) then
              return { names = { "a.txt", "A.txt" }, at = 0 }
            end
            return real_scandir(dir, ...)
          end
          vim.uv.fs_scandir_next = function(handle)
            if type(handle) ~= "table" then return real_next(handle) end
            handle.at = handle.at + 1
            return handle.names[handle.at]
          end
          answer_with("Discard")
          local ran, failed = pcall(act, "discard", "▾ Staged (1)")
          vim.uv.fs_scandir, vim.uv.fs_scandir_next = real_scandir, real_next
          package.loaded[key], package.preload[key] = loaded, preload
          assert(ran, failed)
          assert.truthy(table.concat(warned, "\n"):find("write over it: a.txt", 1, true))
          assert.truthy(status():find("A.txt", 1, true))
        end)

        for what, ino in pairs({ ["numbers above 2^53"] = 2 ^ 55, ["no file numbers"] = 0 }) do
          it("keeps the other file a case-only rename would write over: " .. what, function()
            F.git(repo, "mv", "a.txt", "A.txt")
            if vim.uv.fs_stat(repo .. "/a.txt") then
              print("n/a  this folder does not tell upper from lower case: no second file to keep")
              return
            end
            write("a.txt", "work")
            numbers(ino)
            open()
            answer_with("Discard")
            act("discard", "▾ Staged (1)")
            assert.same({ "work" }, vim.fn.readfile(repo .. "/a.txt"))
            assert.truthy(table.concat(warned, "\n"):find("write over it: a.txt", 1, true))
          end)

          it("still discards the rename when both spellings are one entry: " .. what, function()
            F.git(repo, "mv", "a.txt", "A.txt")
            numbers(ino, "/a.txt", "/A.txt")
            open()
            answer_with("Discard")
            act("discard", "▾ Staged (1)")
            assert.equals("", status())
            assert.same({}, warned)
          end)
        end
      end)
    end)

    it("a late Discard does not hit the repository the panel shows by then", function()
      write("a.txt", "changed a")
      local first = repo
      local second = F.template_root() .. "/other"
      F.copy(template, second)
      vim.fn.writefile({ "work of the other repository" }, second .. "/a.txt")
      open()
      local answer
      kit.confirm = function(opts)
        answer = opts.on_answer
      end
      act("discard", "  M  a.txt")
      panel.open(second)
      wait_idle()
      assert.truthy(vim.endswith(panel.state().root, "/other"), panel.state().root)
      answer("Discard")
      wait_idle()
      assert.same({ "work of the other repository" }, vim.fn.readfile(second .. "/a.txt"))
      assert.same({ "changed a" }, vim.fn.readfile(first .. "/a.txt"))
    end)

    it("deletes an untracked file and says so in the question", function()
      write("junk.txt", "junk")
      open()
      answer_with("Discard")
      act("discard", "  ?  junk.txt")
      assert.truthy(asked:find("Untracked files are deleted", 1, true), asked)
      assert.is_nil(vim.uv.fs_stat(repo .. "/junk.txt"))
    end)
  end)

  it("does not call the tree clean when the status could not be read", function()
    write("a.txt", "changed a")
    local index = repo .. "/.git/index"
    local good = assert(vim.uv.fs_stat(index)) and vim.fn.readblob(index)
    vim.fn.writefile({ "no index" }, index)
    local notify = require("gitsuite.util.notify")
    local real, said = notify.error, nil
    notify.error = function(msg)
      said = msg
    end
    open()
    notify.error = real
    assert.truthy(said, "the failure is said")
    assert.truthy(lines()[1]:find("Could not read the status", 1, true), lines()[1])
    assert.truthy(table.concat(lines(), "\n"):find(said, 1, true))
    vim.fn.writefile(good, index, "b")
    panel.refresh()
    wait_idle()
    assert.same({ "▾ Unstaged (1)", "  M  a.txt" }, lines())
  end)

  it("the panel asked for last stays: a slow older answer opens nothing", function()
    local gitq = require("gitsuite.util.gitq")
    local log = require("gitsuite.features.ui.log")
    local second = F.template_root() .. "/second"
    F.copy(template, second)
    local real = gitq.run
    ---Open `older` on the first repository with its answer held back, `newer` on the second, let go.
    local function race(older, newer)
      local held
      gitq.run = function(args, opts, done)
        return real(args, opts, function(...)
          local answer = { ... }
          held = function()
            done(unpack(answer))
          end
        end)
      end
      older.open(repo)
      gitq.run = real
      assert(vim.wait(10000, function()
        return held ~= nil
      end, 5))
      newer.open(second)
      assert(vim.wait(10000, function()
        return newer.state() ~= nil and gitq.idle()
      end, 5))
      held()
      assert(vim.wait(10000, gitq.idle, 5))
      local shown = {}
      for name, module in pairs({ panel = panel, log = log }) do
        if module.state() then
          shown[#shown + 1] = name .. " " .. vim.fs.basename(module.state().root)
          module.close()
        end
      end
      return shown
    end
    local ok, err = pcall(function()
      assert.same({ "panel second" }, race(panel, panel))
      assert.same({ "log second" }, race(log, log))
      assert.same({ "log second" }, race(panel, log))
      assert.same({ "panel second" }, race(log, panel))
    end)
    gitq.run = real
    assert(ok, err)
  end)

  it("stages everything with stage_all", function()
    write("a.txt", "changed a")
    os.remove(repo .. "/b.txt")
    write("new.txt", "new")
    open()
    panel.stage_all()
    wait_idle()
    assert.equals("M  a.txt|D  b.txt|A  new.txt", status())
  end)

  it("stage_all leaves out conflicted files with markers in them, and says how many", function()
    -- [1] and a leading colon mean something in a git pattern; Windows has no colon in a name.
    local colon = vim.fn.has("win32") == 0 and ":(top)m.txt" or "m.txt"
    local marked, rest = { "f[1].txt", colon }, { "done.txt", "gone.txt", "raw.bin" }
    local function put(path, bytes)
      local fd = assert(io.open(repo .. "/" .. path, "wb"))
      fd:write(bytes)
      fd:close()
    end
    local function side(text, message)
      for _, path in ipairs({ marked[1], marked[2], "done.txt", "gone.txt" }) do
        put(path, text .. "\n")
      end
      put("raw.bin", "\0" .. text)
      F.git(repo, "add", "-A")
      F.git(repo, "commit", "-q", "-m", message)
    end
    side("base", "base")
    F.git(repo, "checkout", "-q", "-b", "feat")
    side("theirs", "theirs")
    F.git(repo, "checkout", "-q", "main")
    side("ours", "ours")
    F.git(repo, "rm", "-q", "gone.txt")
    F.git(repo, "commit", "-q", "--amend", "-m", "ours")
    local merge = vim
      .system({ "git", "-C", repo, "merge", "feat" }, { text = true, env = F.ENV })
      :wait()
    assert.equals(1, merge.code, merge.stderr)
    put("done.txt", "A heading\n=======\nboth\n")
    -- Neighbours a pattern would take for the files left out, and the usual changes.
    put("f1.txt", "new")
    write("a.txt", "changed a")
    os.remove(repo .. "/b.txt")
    open()
    local notify = require("gitsuite.util.notify")
    local real, said = notify.warn, nil
    notify.warn = function(msg)
      said = msg
    end
    -- Set in a user's shell, it would switch the pattern off that leaves the files out.
    local inherited = vim.env.GIT_LITERAL_PATHSPECS
    vim.env.GIT_LITERAL_PATHSPECS = "1"
    panel.stage_all()
    wait_idle()
    vim.env.GIT_LITERAL_PATHSPECS = inherited
    notify.warn = real
    local unmerged = {}
    for _, e in ipairs(panel.state().by.conflicts) do
      unmerged[#unmerged + 1] = e.path
    end
    table.sort(marked)
    assert.same(marked, unmerged)
    assert.truthy(said and said:find("Left out 2 files with conflict markers", 1, true), said)
    assert.same({}, panel.state().by.unstaged)
    assert.same({}, panel.state().by.untracked)
    local index = F.git(repo, "ls-files", "-s")
    for _, path in ipairs(vim.list_extend({ "a.txt", "f1.txt" }, rest)) do
      assert.truthy(index:find(" 0\t" .. path, 1, true), path .. " is not staged:\n" .. index)
    end
    assert.is_nil(index:find("\tb.txt", 1, true), "the deletion is staged")

    -- Resolved: staged like everything else, and nothing is said.
    said = nil
    for _, path in ipairs(marked) do
      put(path, "both\n")
    end
    notify.warn = function(msg)
      said = msg
    end
    panel.stage_all()
    wait_idle()
    notify.warn = real
    assert.same({}, panel.state().by.conflicts)
    assert.is_nil(said)
  end)

  it("folds a section and keeps the cursor on the same file across a reload", function()
    write("a.txt", "changed a")
    write("b.txt", "changed b")
    write("new.txt", "new")
    open()
    vim.api.nvim_win_set_cursor(panel.state().files.winid, { line_of("  M  b.txt"), 0 })
    write("c.txt", "changed c") -- a line appears above b.txt
    panel.refresh()
    wait_idle()
    assert.equals("  M  b.txt", vim.api.nvim_get_current_line())
    panel.state().collapsed.untracked = true
    panel.refresh()
    wait_idle()
    assert.equals("▸ Untracked (1)", lines()[#lines()])
  end)

  it("after s the cursor is on the next file, so a run of s walks down the list", function()
    write("a.txt", "changed a")
    write("b.txt", "changed b")
    write("c.txt", "changed c")
    open()
    vim.api.nvim_win_set_cursor(panel.state().files.winid, { line_of("  M  b.txt"), 0 })
    act("stage", "  M  b.txt")
    assert.equals("  M  c.txt", vim.api.nvim_get_current_line())
    panel.act("stage", vim.fn.line("."), vim.fn.line("."))
    wait_idle()
    -- the last unstaged file is gone: the cursor goes to the nearest file above
    assert.equals("  M  a.txt", vim.api.nvim_get_current_line())
    assert.equals("M  b.txt|M  c.txt", status():gsub(" M a.txt|", ""))
  end)

  it(
    "opens on the first file, and a redraw that lands on a header replaces the old diff",
    function()
      write("a.txt", "changed a")
      open()
      local st = panel.state()
      assert.equals(
        "  M  a.txt",
        vim.api.nvim_get_current_line(),
        "the panel opens on the first file"
      )
      local function preview_has(text)
        return vim.wait(5000, function()
          for _, l in ipairs(vim.api.nvim_buf_get_lines(st.preview.bufnr, 0, -1, false)) do
            if l:find(text, 1, true) then return true end
          end
          return false
        end, 10)
      end
      assert.is_true(preview_has("+changed a"), "the diff of a.txt")
      -- <Tab> folds the only section: the cursor ends on its header, which has no diff.
      vim.api.nvim_feedkeys(vim.keycode("<Tab>"), "x", false)
      assert.equals("▸ Unstaged (1)", vim.api.nvim_get_current_line())
      assert.is_true(preview_has("Move the cursor onto a file"), "the stale diff is replaced")
    end
  )

  it(
    "previews the diff of the file under the cursor and the content of an untracked one",
    function()
      write("a.txt", "changed a")
      write("new.txt", "brand new")
      open()
      local st = panel.state()
      local function preview_has(text)
        return vim.wait(10000, function()
          for _, l in ipairs(vim.api.nvim_buf_get_lines(st.preview.bufnr, 0, -1, false)) do
            if l == text then return true end
          end
          return false
        end, 10)
      end
      vim.api.nvim_win_set_cursor(st.files.winid, { line_of("  M  a.txt"), 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", { buffer = st.files.bufnr })
      assert.is_true(preview_has("+changed a"), "the diff of a.txt")
      assert.equals("diff", vim.bo[st.preview.bufnr].filetype)
      vim.api.nvim_win_set_cursor(st.files.winid, { line_of("  ?  new.txt"), 0 })
      vim.api.nvim_exec_autocmds("CursorMoved", { buffer = st.files.bufnr })
      assert.is_true(preview_has("brand new"), "the content of new.txt")
    end
  )

  it("<CR> opens the file in the window it came from and closes the panel", function()
    write("a.txt", "changed a")
    local origin = vim.api.nvim_get_current_win()
    open()
    vim.api.nvim_win_set_cursor(panel.state().files.winid, { line_of("  M  a.txt"), 0 })
    vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
    assert.is_nil(panel.state())
    assert.equals(origin, vim.api.nvim_get_current_win())
    assert.equals(resolved(repo .. "/a.txt"), resolved(vim.api.nvim_buf_get_name(0)))
  end)

  it("one panel at a time: opening it again for the same repository keeps it", function()
    open()
    local first = panel.state().files.winid
    panel.open(repo)
    wait_idle()
    assert.equals(first, panel.state().files.winid)
    panel.close()
    assert.is_nil(panel.state())
    assert.is_false(vim.api.nvim_win_is_valid(first))
  end)

  it("reports a directory outside any repository instead of opening", function()
    local outside = F.template_root()
    local errors = {}
    local notify = require("gitsuite.util.notify")
    local real = notify.error
    notify.error = function(msg)
      errors[#errors + 1] = msg
    end
    local ok, err = pcall(function()
      panel.open(outside)
      assert(vim.wait(10000, function()
        return #errors > 0
      end, 10))
    end)
    notify.error = real
    assert.is_true(ok, tostring(err))
    assert.is_nil(panel.state())
    assert.truthy(errors[1]:find("ui panel", 1, true), errors[1])
  end)

  describe("untracked preview", function()
    ---@param name string
    ---@param bytes string
    ---@return string path
    local function raw(name, bytes)
      local path = repo .. "/" .. name
      local fd = assert(io.open(path, "wb"))
      fd:write(bytes)
      fd:close()
      return path
    end

    it("names a binary file instead of drawing its bytes", function()
      local path = raw("blob.bin", "PK\3\4\0\0binary")
      local shown = panel._untracked_preview(path, 12)
      assert.equals(1, #shown)
      assert.truthy(shown[1]:find("binary file", 1, true), shown[1])
    end)

    it("does not read a file too big to preview, even without line breaks", function()
      local path = raw("bundle.min.js", ("x"):rep(1100 * 1024))
      local shown = panel._untracked_preview(path, 1100 * 1024)
      assert.equals(1, #shown)
      assert.truthy(shown[1]:find("too big", 1, true), shown[1])
    end)

    it("shows a small text file with its filetype", function()
      local path = raw("note.lua", "local x = 1\nreturn x\n")
      local shown, ft = panel._untracked_preview(path, 23)
      assert.same({ "local x = 1", "return x" }, shown)
      assert.equals("lua", ft)
    end)
  end)

  it("<CR> from a panel opened over a float opens the file in an ordinary window", function()
    write("a.txt", "changed a")
    local scratch = vim.api.nvim_create_buf(false, true)
    local float = vim.api.nvim_open_win(scratch, true, {
      relative = "editor",
      row = 1,
      col = 1,
      width = 20,
      height = 3,
    })
    vim.wo[float].winfixbuf = true
    open()
    vim.api.nvim_win_set_cursor(panel.state().files.winid, { line_of("  M  a.txt"), 0 })
    local ok, err = pcall(vim.api.nvim_feedkeys, vim.keycode("<CR>"), "x", false)
    assert.is_true(ok, tostring(err))
    local win = vim.api.nvim_get_current_win()
    assert.equals("", vim.api.nvim_win_get_config(win).relative, "an ordinary window")
    assert.equals(resolved(repo .. "/a.txt"), resolved(vim.api.nvim_buf_get_name(0)))
    assert.same(
      { "" },
      vim.api.nvim_buf_get_lines(scratch, 0, -1, false),
      "the float kept its buffer"
    )
    pcall(vim.api.nvim_win_close, float, true)
  end)

  it("reads the status with a deadline for big repositories", function()
    local gitq = require("gitsuite.util.gitq")
    local real = gitq.all
    local seen
    gitq.all = function(queries, done)
      for _, q in ipairs(queries) do
        if q.args[1] == "status" then seen = q.opts.timeout_ms end
      end
      return real(queries, done)
    end
    local ok, err = pcall(open)
    gitq.all = real
    assert.is_true(ok, tostring(err))
    assert.is_true((seen or 0) >= 60000, "status deadline " .. tostring(seen))
  end)

  it(":Git ui panel from inside the panel stays on its repository", function()
    write("a.txt", "changed a")
    open()
    local root = panel.state().root
    local cwd = vim.fn.getcwd()
    -- The cwd is ANOTHER repository: without the rule the panel would switch to it.
    local other = F.template_root() .. "/other"
    F.copy(template, other)
    vim.cmd.lcd(vim.fn.fnameescape(other))
    local ok, err = pcall(function()
      panel.open()
      -- long enough for a switch to happen: the root query and a fresh status read
      vim.wait(300)
      assert(vim.wait(5000, function()
        return panel.idle()
      end, 10))
    end)
    vim.cmd.lcd(vim.fn.fnameescape(cwd))
    assert.is_true(ok, tostring(err))
    assert.is_not_nil(panel.state(), "the panel is still open")
    assert.equals(root, panel.state().root)
  end)
end)
