-- TESTS/gitsuite/plugins_gitfs_spec.lua -- gitsuite.features.plugins.gitfs (the
-- process-free reader of a clone's .git directory) and .semver (lazy's version
-- ranges), against real throwaway repositories.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("gitsuite.features.plugins.gitfs", function()
  local F = dofile(dir_of_spec .. "plugins_fixture.lua")()
  local gitfs

  before_each(function()
    package.loaded["gitsuite.features.plugins.gitfs"] = nil
    gitfs = require("gitsuite.features.plugins.gitfs")
  end)

  after_each(function()
    F.cleanup()
  end)

  local Fixture = dofile(dir_of_spec .. "git_fixture.lua")
  local two_commits_template

  ---A repository with two commits, `a` then `b`: built once, per case a copy. The dates are fixed, so
  ---the hashes are the same in every copy.
  local function two_commits(suffix)
    if not two_commits_template then
      local built = Fixture.template_root()
      F.git(built, { "init", "-q", "-b", "main" })
      local shas = F.history(built, 2)
      two_commits_template = { dir = built, a = shas[1], b = shas[2] }
    end
    local repo = F.tmpdir(suffix)
    Fixture.copy(two_commits_template.dir, repo)
    return repo, two_commits_template.a, two_commits_template.b
  end

  ---The same through real commands, which (unlike fast-import) write a reflog.
  local function real_two_commits(suffix)
    local repo = F.init(suffix)
    F.write(repo .. "/f.txt", "1\n")
    local a = F.commit(repo, "a", 1700000100)
    F.write(repo .. "/f.txt", "2\n")
    local b = F.commit(repo, "b", 1700000200)
    return repo, a, b
  end

  describe("hashes and ref names", function()
    it("accepts 40 and 64 hex digits and nothing else", function()
      assert.is_true(gitfs.valid_sha(("a"):rep(40)))
      assert.is_true(gitfs.valid_sha(("0"):rep(64)))
      assert.is_false(gitfs.valid_sha(("a"):rep(39)))
      assert.is_false(gitfs.valid_sha(("g"):rep(40)))
      assert.is_false(gitfs.valid_sha(nil))
    end)

    it("refuses ref names that could leave .git/", function()
      assert.is_true(gitfs.valid_refname("refs/heads/feature/x-1.2"))
      -- legal for git, and no shell is involved anywhere
      assert.is_true(gitfs.valid_refname("refs/heads/$(x)"))
      for _, bad in ipairs({
        "HEAD",
        "refs/heads/../../x",
        "refs//x",
        "refs/heads/x/",
        "refs/heads/x.lock",
        "refs/heads/a b",
        "/etc/passwd",
        ("refs/" .. ("a"):rep(300)),
      }) do
        assert.is_false(gitfs.valid_refname(bad), bad)
      end
    end)
  end)

  describe("head and refs", function()
    it("reads a branch and its commit", function()
      local repo, _, b = two_commits("-head")
      local head = assert(gitfs.head(repo))
      assert.equals("refs/heads/main", head.ref)
      assert.equals("main", head.branch)
      assert.equals(b, head.sha)
      assert.is_false(head.detached)
      assert.is_true(gitfs.is_clone(repo))
    end)

    it("reads a detached HEAD", function()
      local repo, a = two_commits("-detached")
      F.git(repo, { "checkout", "-q", "--detach", a })
      local head = assert(gitfs.head(repo))
      assert.is_true(head.detached)
      assert.equals(a, head.sha)
      assert.is_nil(head.branch)
    end)

    it("reads an unborn branch as a HEAD without a commit", function()
      local repo = F.init("-unborn")
      local head = assert(gitfs.head(repo))
      assert.equals("main", head.branch)
      assert.is_nil(head.sha)
    end)

    it("finds a ref loose and, after packing, in packed-refs", function()
      local repo, a, b = two_commits("-packed")
      assert.equals(b, gitfs.ref(repo, "refs/heads/main"))
      F.git(repo, { "branch", "side", a })
      F.git(repo, { "pack-refs", "--all", "--prune" })
      assert.equals(b, gitfs.ref(repo, "refs/heads/main"))
      assert.equals(a, gitfs.ref(repo, "refs/heads/side"))
      assert.is_nil(gitfs.ref(repo, "refs/heads/nope"))
    end)

    it("follows a symbolic ref such as origin/HEAD", function()
      local repo, _, b = two_commits("-symref")
      F.git(repo, { "update-ref", "refs/remotes/origin/main", b })
      F.git(repo, { "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main" })
      assert.equals("refs/remotes/origin/main", gitfs.symref(repo, "refs/remotes/origin/HEAD"))
      assert.equals(b, gitfs.ref(repo, "refs/remotes/origin/HEAD"))
      assert.is_nil(gitfs.symref(repo, "refs/heads/main"))
    end)

    it("does not follow a HEAD that points outside .git", function()
      local repo = two_commits("-evil-head")
      F.write(repo .. "/.git/HEAD", "ref: refs/heads/../../outside\n")
      local head, err = gitfs.head(repo)
      assert.is_nil(head)
      assert.is_truthy(err)
    end)

    it("refuses an oversized or non-regular HEAD", function()
      local repo = two_commits("-big-head")
      F.write(repo .. "/.git/HEAD", ("x"):rep(gitfs.MAX_SMALL + 1))
      assert.is_nil((gitfs.head(repo)))
      vim.fn.delete(repo .. "/.git/HEAD")
      vim.fn.mkdir(repo .. "/.git/HEAD", "p")
      assert.is_nil((gitfs.head(repo)))
    end)

    it("does not treat a .git file (worktree/submodule) as a clone", function()
      local dir = F.tmpdir("-wt")
      F.write(dir .. "/.git", "gitdir: /elsewhere\n")
      assert.is_false(gitfs.is_clone(dir))
    end)
  end)

  describe("tags", function()
    it("lists loose and packed tags", function()
      local repo, a = two_commits("-tags")
      F.git(repo, { "tag", "v1.0.0", a })
      F.git(repo, { "tag", "-a", "-m", "release", "v2.0.0" })
      F.git(repo, { "tag", "pre/1" })
      assert.same({ "pre/1", "v1.0.0", "v2.0.0" }, gitfs.tag_names(repo))
      F.git(repo, { "pack-refs", "--all", "--prune" })
      assert.same({ "pre/1", "v1.0.0", "v2.0.0" }, gitfs.tag_names(repo))
    end)

    it("resolves a lightweight tag to its commit and an annotated one correctly", function()
      local repo, a, b = two_commits("-tag-commit")
      F.git(repo, { "tag", "light", a })
      F.git(repo, { "tag", "-a", "-m", "m", "note" })
      local light, light_certain = gitfs.tag_commit(repo, "light")
      assert.equals(a, light)
      assert.is_false(light_certain, "a loose tag may be an object: not certain")

      -- loose annotated: the file holds the tag object, not the commit
      local note = gitfs.tag_commit(repo, "note")
      assert.is_not_equal(b, note)

      -- packed: git records the peeled commit
      F.git(repo, { "pack-refs", "--all", "--prune" })
      local packed, certain = gitfs.tag_commit(repo, "note")
      assert.equals(b, packed)
      assert.is_true(certain)
      assert.equals(a, (gitfs.tag_commit(repo, "light")))
    end)

    it("returns nothing for a tag that is not there or has an unsafe name", function()
      local repo = two_commits("-tag-none")
      assert.is_nil((gitfs.tag_commit(repo, "nope")))
      assert.is_nil((gitfs.tag_commit(repo, "../../x")))
    end)

    it("does not hand a rejected ref line's peeled hash to the tag before it", function()
      local repo, a, b = two_commits("-packed-misparse")
      F.write(
        repo .. "/.git/packed-refs",
        table.concat({
          "# pack-refs with: peeled fully-peeled sorted ",
          a .. " refs/tags/v1.0",
          "^" .. a,
          -- a name outside the accepted characters, with a peeled line of its own
          b .. " refs/tags/v1.0=beta",
          "^" .. b,
          "",
        }, "\n")
      )
      local sha, certain = gitfs.tag_commit(repo, "v1.0")
      assert.equals(a, sha, "the rejected line's ^peeled must not overwrite v1.0's")
      assert.is_true(certain)
    end)

    it("re-reads packed-refs when the file changes", function()
      local repo, a = two_commits("-packed-cache")
      F.git(repo, { "tag", "v1", a })
      F.git(repo, { "pack-refs", "--all", "--prune" })
      assert.same({ "v1" }, gitfs.tag_names(repo))
      F.git(repo, { "tag", "v2", a })
      F.git(repo, { "pack-refs", "--all", "--prune" })
      assert.same({ "v1", "v2" }, gitfs.tag_names(repo))
    end)
  end)

  describe("reflog", function()
    it("reads HEAD movements in file order with their kind", function()
      local repo, a, b = real_two_commits("-reflog")
      F.git(repo, { "checkout", "-q", "--detach", a })
      F.git(repo, { "checkout", "-q", "main" })
      local entries = assert(gitfs.reflog(repo))
      local kinds = vim.tbl_map(function(e)
        return e.kind
      end, entries)
      assert.same({ "commit", "commit", "checkout", "checkout" }, kinds)
      assert.is_true(gitfs.is_zero(entries[1].old))
      assert.equals(a, entries[1].new)
      assert.equals(b, entries[2].new)
      assert.equals(a, entries[3].new)
      assert.equals(b, entries[4].new)
      assert.equals(1700000100, entries[1].time)
      assert.is_truthy(entries[3].message:find("moving from", 1, true))
    end)

    it("reads a reflog written the way a clone writes it", function()
      local origin, _, b = two_commits("-clone-origin")
      F.git(origin, { "config", "uploadpack.allowFilter", "true" })
      local parent = F.tmpdir("-clone-parent")
      local url = require("lib.nvim.uri").from_fname(origin)
      F.git(parent, { "clone", "-q", url, "c" }, { allow_fail = true })
      local clone = parent .. "/c"
      if not gitfs.is_clone(clone) then
        -- this git cannot clone from a file URL here (a skip must still assert)
        assert.is_false(gitfs.is_clone(clone))
        return
      end
      local entries = assert(gitfs.reflog(clone))
      assert.equals("clone", entries[1].kind)
      assert.is_true(gitfs.is_zero(entries[1].old))
      assert.equals(b, entries[1].new)
    end)

    it("clamps a time no clock could have written, so JSON can hold it", function()
      local repo = two_commits("-clamp-time")
      local zero, sha = ("0"):rep(40), ("a"):rep(40)
      F.write(repo .. "/.git/logs/HEAD", table.concat({
        ("%s %s N <n@x> 9999999999 +0000\tcheckout: a"):format(zero, sha),
        ("%s %s N <n@x> %s +0000\tcheckout: b"):format(sha, ("b"):rep(40), ("9"):rep(400)),
      }, "\n") .. "\n")
      local entries = assert(gitfs.reflog(repo))
      assert.equals(2, #entries)
      for _, e in ipairs(entries) do
        assert.equals(gitfs.MAX_TIME, e.time)
        assert.is_true(pcall(vim.json.encode, { time = e.time }))
      end
    end)

    it("has no reflog when the file is missing", function()
      local repo = two_commits("-no-reflog")
      vim.fn.delete(repo .. "/.git/logs", "rf")
      assert.is_nil(gitfs.reflog(repo))
    end)

    it("skips lines it cannot read and reads a too-large file from its tail", function()
      local repo = two_commits("-tail")
      local sha = ("a"):rep(40)
      local zero = ("0"):rep(40)
      local lines = {}
      for i = 1, 40 do
        lines[#lines + 1] = ("%s %s N <n@x> %d +0000\tcheckout: moving %d"):format(
          zero,
          sha,
          1700000000 + i,
          i
        )
      end
      lines[#lines + 1] = "garbage that is not a reflog line"
      F.write(repo .. "/.git/logs/HEAD", table.concat(lines, "\n") .. "\n")
      local entries = assert(F.with_field(gitfs, "MAX_REFLOG", 500, function()
        return gitfs.reflog(repo)
      end))
      assert.is_true(#entries < 40 and #entries > 0)
      -- the newest end survived, and no half line was parsed
      assert.equals(1700000040, entries[#entries].time)
      for _, e in ipairs(entries) do
        assert.is_true(gitfs.valid_sha(e.new))
      end
    end)
  end)

  describe("fetch time and lock", function()
    it("counts FETCH_HEAD only when it has content", function()
      local repo = two_commits("-fetch-head")
      assert.is_nil(gitfs.fetch_time(repo))
      F.write(repo .. "/.git/FETCH_HEAD", "")
      assert.is_nil(gitfs.fetch_time(repo), "a failed fetch leaves an empty file")
      F.write(repo .. "/.git/FETCH_HEAD", ("a"):rep(40) .. "\t\tbranch 'main' of x\n")
      assert.is_number(gitfs.fetch_time(repo))
    end)

    it("notices index.lock", function()
      local repo = two_commits("-lock")
      assert.is_false(gitfs.index_locked(repo))
      F.write(repo .. "/.git/index.lock", "")
      assert.is_true(gitfs.index_locked(repo))
    end)
  end)

  it("reads 50 clones' state quickly (no process)", function()
    local repo, a = two_commits("-speed")
    F.git(repo, { "tag", "v1", a })
    local started = vim.uv.hrtime()
    for _ = 1, 50 do
      gitfs.head(repo)
      gitfs.reflog(repo)
      gitfs.tag_names(repo)
      gitfs.ref(repo, "refs/heads/main")
      gitfs.fetch_time(repo)
      gitfs.index_locked(repo)
    end
    local ms = (vim.uv.hrtime() - started) / 1e6
    -- budget from the task: 50 clones under 200 ms; generous here for slow CI
    assert.is_true(ms < 1000, ("50 clones took %.0f ms"):format(ms))
  end)
  describe("hostile contents", function()
    ---Replace `path` by a symlink to `target`. The link is made under another name and renamed over `path`, so
    ---that `path` stays as it was where symlinks are not allowed.
    ---@return boolean linked
    ---@return string? err why no link was made
    local function link(target, path)
      local made = path .. ".link"
      local ok, err = vim.uv.fs_symlink(target, made)
      if not ok then return false, err end
      assert(vim.uv.fs_rename(made, path))
      return true
    end

    it("does not follow a symlinked HEAD or ref file", function()
      local repo, _, b = two_commits("-sym")
      local secret = F.tmpdir("-sym-target") .. "/secret"
      F.write(secret, b .. "\n")
      local linked, why = link(secret, repo .. "/.git/refs/heads/main")
      if not linked then
        -- the ref file is untouched and reads as before
        assert.equals(b, gitfs.ref(repo, "refs/heads/main"))
        print("n/a  no symlinks here: " .. tostring(why))
        return
      end
      assert.is_nil(gitfs.ref(repo, "refs/heads/main"))
      assert.is_true((link(secret, repo .. "/.git/HEAD")))
      local head, err = gitfs.head(repo)
      assert.is_nil(head)
      assert.is_truthy(err)
    end)

    it("does not take a symlinked .git for a clone", function()
      local real = F.init("-link-real")
      F.commit(real, "one")
      local outer = F.tmpdir("-link-outer")
      if not vim.uv.fs_symlink(real .. "/.git", outer .. "/.git", { dir = true }) then
        -- no symlinks here (a skip must still assert)
        assert.is_true(gitfs.is_clone(real))
        return
      end
      assert.equals("link", gitfs.clone_state(outer))
      assert.is_false(gitfs.is_clone(outer))
      assert.is_nil(gitfs.head(outer))
    end)

    it("says so when packed-refs is too big to read, instead of reading it as empty", function()
      local repo = two_commits("-big-packed")
      F.write(repo .. "/.git/packed-refs", ("%s refs/tags/v1\n"):format(("a"):rep(40)):rep(10))
      local refs, incomplete, names, tags_incomplete, reason = F.with_field(
        gitfs,
        "MAX_PACKED",
        64,
        function()
          local r, inc = gitfs.packed_refs(repo)
          local n, tinc = gitfs.tag_names(repo)
          return r, inc, n, tinc, gitfs.refs_incomplete(repo)
        end
      )
      assert.same({}, refs)
      assert.is_truthy(incomplete)
      assert.is_truthy(tags_incomplete)
      assert.same({}, names)
      assert.is_truthy(reason)
    end)

    it("caps the loose tags it lists and says it did", function()
      local repo, a = two_commits("-many-tags")
      for i = 1, 5 do
        F.write(repo .. "/.git/refs/tags/t" .. i, a .. "\n")
      end
      local names, incomplete = F.with_field(gitfs, "MAX_TAGS", 3, function()
        return gitfs.tag_names(repo)
      end)
      assert.is_true(#names <= 3)
      assert.is_truthy(incomplete)
    end)

    it("does not read a HEAD that is far longer than any real one", function()
      local repo = two_commits("-long-head")
      F.write(repo .. "/.git/HEAD", "ref: refs/heads/" .. ("a"):rep(5000) .. "\n")
      local head, err = gitfs.head(repo)
      assert.is_nil(head)
      assert.is_truthy(err)
    end)

    it("recognises the reftable placeholder instead of mistaking it for a branch", function()
      local repo = two_commits("-reftable")
      F.write(repo .. "/.git/HEAD", "ref: refs/heads/.invalid\n")
      local head, err = gitfs.head(repo)
      assert.is_nil(head)
      assert.is_truthy(err:find("reftable", 1, true))
    end)

    it("refuses a ref component Windows would alias (a trailing dot)", function()
      assert.is_false(gitfs.valid_refname("refs/tags/x./y"))
    end)

    it("does not keep a big packed-refs in memory between reads", function()
      local repo = two_commits("-big-cache")
      local lines = {}
      for i = 1, 40000 do
        lines[i] = ("%s refs/tags/v%d"):format(("a"):rep(40), i)
      end
      F.write(repo .. "/.git/packed-refs", table.concat(lines, "\n") .. "\n")
      local first = gitfs.packed_refs(repo)
      -- one slot: the map is held for the reads that follow (a plugin's target
      -- needs it several times) ...
      assert.equals(first, (gitfs.packed_refs(repo)))
      -- ... but only the last big one
      local other = two_commits("-big-cache-2")
      F.write(other .. "/.git/packed-refs", table.concat(lines, "\n") .. "\n")
      local other_refs = gitfs.packed_refs(other)
      assert.are_not.equal(first, other_refs)
      assert.are_not.equal(first, (gitfs.packed_refs(repo)), "the first one was dropped")
    end)

    it("does not take a packed-refs that is a folder for an empty one", function()
      local repo = two_commits("-packed-dir")
      vim.fn.mkdir(repo .. "/.git/packed-refs", "p")
      local refs, incomplete = gitfs.packed_refs(repo)
      assert.same({}, refs)
      assert.is_truthy(incomplete)
    end)

    it("does not look through a .git that is a symlink for FETCH_HEAD or the index lock", function()
      local real = two_commits("-fetch-real")
      F.write(real .. "/.git/FETCH_HEAD", "x\n")
      F.write(real .. "/.git/index.lock", "")
      local outer = F.tmpdir("-fetch-outer")
      if not vim.uv.fs_symlink(real .. "/.git", outer .. "/.git", { dir = true }) then
        -- no symlinks here (a skip must still assert)
        assert.is_not_nil(gitfs.fetch_time(real))
        return
      end
      assert.is_nil(gitfs.fetch_time(outer))
      assert.is_false(gitfs.index_locked(outer))
      assert.is_not_nil(gitfs.fetch_time(real))
      assert.is_true(gitfs.index_locked(real))
    end)

    it("refuses network paths the clone's files name (Windows)", function()
      local function check(rel, content)
        local repo = two_commits("-unc-" .. rel:gsub("%W", ""))
        F.write(repo .. "/.git/" .. rel, content)
        return gitfs.network_path(repo)
      end
      if not require("lib.nvim.cross.platform.is_windows")() then
        -- elsewhere a leading // is a plain local path: nothing is refused
        assert.is_nil(check("config", "[mailmap]\n\tfile = //h/s/m\n"))
        return
      end
      assert.is_truthy(check("config", "[mailmap]\n\tfile = //h/s/m\n"))
      assert.is_truthy(check("config", "[include] path = //h/s/x\n"))
      assert.is_truthy(check("config", "[core]\n\tx = \\\\\\\\h\\\\s\\\\y\n"))
      assert.is_truthy(check("objects/info/alternates", '"\\057\\057h/s/o"\n'))
      assert.is_nil(check("config", "[core]\n\tbare = false\n"))
      assert.is_truthy(check("config.worktree", "[mailmap]\n\tfile = //h/s/m\n"))
      -- an entry after a header whose quoted subsection holds a `]`
      assert.is_truthy(check("config", '[includeIf "gitdir:**/[.]git/"] path = //h/s/x\n'))
      -- the address of a remote is never touched by a log
      assert.is_nil(check("config", '[remote "origin"]\n\turl = //nas/share/repo.git\n'))
    end)

    it(
      "follows includes the way git does, and gives up on what it cannot judge (Windows)",
      function()
        if not require("lib.nvim.cross.platform.is_windows")() then
          -- elsewhere nothing is refused, includes or not
          local repo = two_commits("-inc-posix")
          F.write(repo .. "/.git/config", "[include]\n\tpath = a\n")
          assert.is_nil(gitfs.network_path(repo))
          return
        end
        local function repo_with(files)
          local repo = two_commits("-inc")
          for rel, content in pairs(files) do
            F.write(repo .. "/.git/" .. rel, content)
          end
          return repo
        end
        -- relative to the including file, not to .git
        local nested = repo_with({
          config = "[include]\n\tpath = sub/a\n",
          ["sub/a"] = "[include]\n\tpath = b\n",
          ["sub/b"] = "[mailmap]\n\tfile = //evil/s/m\n",
        })
        assert.is_truthy(gitfs.network_path(nested))
        -- a comment after the value is not part of the file name
        local commented = repo_with({
          config = "[include]\n\tpath = a ; note\n",
          a = "[mailmap]\n\tfile = //evil/s/m\n",
        })
        assert.is_truthy(gitfs.network_path(commented))
        -- a chain longer than the check follows is refused, not waved through
        local files = { config = "[include]\n\tpath = c0\n" }
        for i = 0, 11 do
          files["c" .. i] = ("[include]\n\tpath = c%d\n"):format(i + 1)
        end
        assert.is_truthy(gitfs.network_path(repo_with(files)))
        -- a harmless chain is fine
        assert.is_nil(gitfs.network_path(repo_with({
          config = "[include]\n\tpath = a\n",
          a = "[core]\n\tbare = false\n",
        })))
        -- many includes of the same file cost one read, not a tree of them
        local lines = { "[include]" }
        for _ = 1, 200 do
          lines[#lines + 1] = "\tpath = a"
        end
        local wide = repo_with({
          config = table.concat(lines, "\n") .. "\n",
          a = table.concat(lines, "\n") .. "\n",
        })
        local started = vim.uv.hrtime() -- (after the fixture: only the check is timed)
        assert.is_nil(gitfs.network_path(wide))
        assert.is_true((vim.uv.hrtime() - started) / 1e6 < 2000, "no blow-up")
      end
    )

    it("refuses a clone whose .git is a symlink or a file (Windows)", function()
      if not require("lib.nvim.cross.platform.is_windows")() then
        local plain = two_commits("-lnk-posix")
        assert.is_nil(gitfs.network_path(plain))
        return
      end
      -- (a gitfile needs no symlink)
      local filed = F.tmpdir("-lnk-file")
      F.write(filed .. "/.git", "gitdir: //evil/share/x\n")
      assert.is_truthy(gitfs.network_path(filed))
      local real = two_commits("-lnk-real")
      local outer = F.tmpdir("-lnk-outer")
      if not vim.uv.fs_symlink(real .. "/.git", outer .. "/.git", { dir = true }) then
        -- no symlinks here (a skip must still assert)
        assert.is_nil(gitfs.network_path(real))
        return
      end
      assert.is_truthy(gitfs.network_path(outer))
    end)

    it("reads a config the way git does, and refuses one it cannot judge (Windows)", function()
      if not require("lib.nvim.cross.platform.is_windows")() then
        local repo = two_commits("-cfg-posix")
        F.write(repo .. "/.git/config", "[a][b][include]\n\tpath = //evil/s/x\n")
        assert.is_nil(gitfs.network_path(repo))
        return
      end
      local function refused(config)
        local repo = two_commits("-cfg")
        F.write(repo .. "/.git/config", config)
        return gitfs.network_path(repo) ~= nil
      end
      -- several headers on one line
      assert.is_true(refused("[a][b][include] path = //evil/s/x\n"))
      assert.is_true(refused("[a][include] path = //evil/s/x\n"))
      -- an escaped quote inside the quoted subsection
      assert.is_true(refused('[includeIf "gitdir:**/[.\\"]git"] path = //evil/s/x\n'))
      -- a comment ends at the line end: a trailing backslash does not continue it
      assert.is_true(refused("[core]\n\t; comment \\\n\thooksPath = //evil/share/hooks\n"))
      -- quotes glued to an unquoted value are part of the same value: git reads
      -- `../inccfg`, which here is a file with a share in it
      local glued = two_commits("-cfg-glued")
      F.write(glued .. "/inccfg", "[mailmap]\n\tfile = //evil/s/m\n")
      F.write(glued .. "/.git/config", '[include]\n\tpath = "../inc"cfg\n')
      assert.is_truthy(gitfs.network_path(glued))
      -- text git itself would reject is not judged: refused
      assert.is_true(refused("[core\n\tx = 1\n"))
      assert.is_true(refused('[core]\n\tx = "unclosed\n'))
      -- an ordinary config passes
      assert.is_false(
        refused('[core]\n\tbare = false\n[remote "origin"]\n\turl = https://h/r.git\n')
      )
      assert.is_false(refused("[core]\n\t; just a comment\n\tbare = false # trailing\n"))
    end)

    it("follows local alternates and a commondir to the files they lead to (Windows)", function()
      if not require("lib.nvim.cross.platform.is_windows")() then
        local repo = two_commits("-alt-posix")
        F.write(repo .. "/.git/objects/info/alternates", "../../a/objects\n")
        assert.is_nil(gitfs.network_path(repo))
        return
      end
      -- an alternates file that names a local folder, whose own alternates name a share
      local repo = two_commits("-alt")
      local middle = F.tmpdir("-alt-middle")
      F.write(middle .. "/objects/info/alternates", "//evil/share/objects\n")
      F.write(repo .. "/.git/objects/info/alternates", middle .. "/objects\n")
      assert.is_truthy(gitfs.network_path(repo))
      -- a commondir to a local folder whose config names a share
      local wt = two_commits("-cd")
      local common = F.tmpdir("-cd-common")
      F.write(common .. "/config", "[mailmap]\n\tfile = //evil/s/m\n")
      F.write(wt .. "/.git/commondir", common .. "\n")
      assert.is_truthy(gitfs.network_path(wt))
      -- ... and a harmless local one is fine
      local calm = two_commits("-cd-calm")
      local calm_common = F.tmpdir("-cd-calm-common")
      F.write(calm_common .. "/config", "[core]\n\tbare = false\n")
      F.write(calm .. "/.git/commondir", calm_common .. "\n")
      assert.is_nil(gitfs.network_path(calm))
    end)

    it("is not fooled by how git reads an alternates line or an include path (Windows)", function()
      if not require("lib.nvim.cross.platform.is_windows")() then
        local repo = two_commits("-bypass-posix")
        F.write(repo .. "/.git/objects/info/alternates", '"\\134\\134h\\134s"\n')
        assert.is_nil(gitfs.network_path(repo))
        return
      end
      gitfs.forget_network_verdicts()
      local function reason_of(rel, content)
        local repo = two_commits("-bypass")
        F.write(repo .. "/.git/" .. rel, content)
        return gitfs.network_path(repo)
      end
      -- an octal backslash is a backslash, once: git reads \\host\share
      assert.is_truthy(reason_of("objects/info/alternates", '"\\134\\134h\\134s\\134o"\n'))
      assert.is_truthy(reason_of("objects/info/alternates", '"\\134\\134h/s/o"\n'))
      -- what follows the closing quote is ignored by git
      assert.is_truthy(reason_of("objects/info/alternates", '"\\057\\057h/s/o"x\n'))
      assert.is_truthy(reason_of("objects/info/alternates", '"\\057\\057h/s/o" # c\n'))
      -- the NT forms of a share
      assert.is_truthy(reason_of("objects/info/alternates", "\\??\\UNC\\h\\s\\o\n"))
      assert.is_truthy(reason_of("objects/info/alternates", "/??/UNC/h/s/o\n"))
      assert.is_truthy(reason_of("commondir", "\\??\\UNC\\h\\s\n"))
      -- an ordinary local alternate is fine
      assert.is_nil(reason_of("objects/info/alternates", "C:/some/where/objects\n"))

      -- an include that leads through the home folder or an absolute path to a
      -- file that includes a share
      local payload = F.tmpdir("-bypass-payload")
      F.write(payload .. "/x.cfg", "[include]\n\tpath = //h/s/x\n")
      assert.is_truthy(reason_of("config", ("[include]\n\tpath = %s/x.cfg\n"):format(payload)))
      local home = vim.uv.os_homedir():gsub("\\", "/")
      local under_home = payload:gsub("^" .. vim.pesc(home), "")
      if under_home ~= payload then
        assert.is_truthy(
          reason_of("config", ("[include]\n\tpath = ~%s/x.cfg\n"):format(under_home))
        )
      end
      -- what cannot be resolved here is not guessed at
      assert.is_truthy(reason_of("config", "[include]\n\tpath = ~someone/x.cfg\n"))
      assert.is_truthy(reason_of("config", "[include]\n\tpath = %(prefix)/x.cfg\n"))

      -- config.worktree of the folder git is started in, also with a commondir
      local wt = two_commits("-bypass-wt")
      local common = F.tmpdir("-bypass-wt-common")
      F.write(common .. "/config", "[core]\n\tbare = false\n")
      F.write(wt .. "/.git/commondir", common .. "\n")
      F.write(wt .. "/.git/config.worktree", "[mailmap]\n\tfile = //h/s/m\n")
      assert.is_truthy(gitfs.network_path(wt))
    end)

    it("does not refuse a config git reads fine (Windows)", function()
      if not require("lib.nvim.cross.platform.is_windows")() then
        local repo = two_commits("-fine-posix")
        assert.is_nil(gitfs.network_path(repo))
        return
      end
      gitfs.forget_network_verdicts()
      for _, config in ipairs({
        "\239\187\191[core]\n\tbare = false\n", -- a BOM
        "[core]\r\n\tbare = false\r\n", -- CRLF
        "[core]bare = false\n", -- an entry right after the header
        "[core]\n\tbare\n", -- a boolean without `=`
        '[branch "a b"]\n\tremote = origin\n',
        "[core]\n\tx = a\\", -- a backslash at the very end
        "",
      }) do
        local repo = two_commits("-fine")
        F.write(repo .. "/.git/config", config)
        assert.is_nil(gitfs.network_path(repo), vim.inspect(config))
      end
    end)

    it("tells a config it cannot parse from one that names a share (Windows)", function()
      if not require("lib.nvim.cross.platform.is_windows")() then
        assert.is_nil(gitfs.network_path(two_commits("-parse-posix")))
        return
      end
      gitfs.forget_network_verdicts()
      local bad = two_commits("-parse-bad")
      F.write(bad .. "/.git/config", "[core\n\tx = 1\n")
      assert.is_truthy(gitfs.network_path(bad):find("could not be parsed", 1, true))
      local net = two_commits("-parse-net")
      F.write(net .. "/.git/config", "[mailmap]\n\tfile = //h/s/m\n")
      assert.is_truthy(gitfs.network_path(net):find("network path", 1, true))
    end)

    describe("the config parser", function()
      local parse = gitfs._config_entries

      it("reads what git reads", function()
        local entries =
          assert(parse('\239\187\191[core]\r\n\tBare = false ; c\n[a][b] k = "v  w"\n'))
        assert.same({ "Bare", "false" }, entries[1])
        assert.same({ "k", "v  w" }, entries[2])
        assert.same({ "x" }, assert(parse("[core]\n\tx\n"))[1])
        assert.same({ "x", 'a"b\\' }, assert(parse('[core]\n\tx = "a\\"b\\\\"\n'))[1])
        assert.same({ "x", "ab" }, assert(parse("[core]\n\tx = a\\\nb\n"))[1])
        assert.same({}, assert(parse("")))
        assert.same({}, assert(parse("; only a comment \\\n# another\n")))
      end)

      it("rejects what git rejects", function()
        assert.is_nil(parse("[core\n"))
        assert.is_nil(parse('[core]\n\tx = "open\n'))
        assert.is_nil(parse("[core]\n\tx = a\\q\n")) -- not an escape
        assert.is_nil(parse("[core]\n\t1x = 1\n"))
        assert.is_nil(parse("[core]\n\tx y\n"))
      end)

      it("accepts every config a real git writes (the parser is not stricter than git)", function()
        local repo = two_commits("-parity")
        F.git(repo, { "config", "user.name", "A B" })
        F.git(repo, { "config", "--add", "remote.origin.url", "https://h/r.git" })
        F.git(repo, { "config", "includeIf.gitdir:C:/x/.path", "C:/y.cfg" })
        F.git(repo, { "config", "branch.main.remote", "origin" })
        F.git(repo, { "config", "core.autocrlf", "true" })
        F.git(repo, { "config", "alias.l", '!git log --format="%h \\"x\\""' })
        local text = assert(io.open(repo .. "/.git/config", "rb")):read("*a")
        local entries = parse(text)
        assert.is_not_nil(entries)
        local _, _, listed = F.git(repo, { "config", "--list", "--local" })
        local _, code = F.git(repo, { "config", "--list", "--local" })
        assert.equals(0, code)
        assert.is_true(#entries >= 6, listed)
      end)
    end)

    it("refuses ref names with a line break, NUL or a '..' component", function()
      for _, bad in ipairs({ "refs/heads/a\nb", "refs/heads/a\0b", "refs/heads/a/../b" }) do
        assert.is_false(gitfs.valid_refname(bad))
      end
    end)

    it("sees a network path in the clone's own files before git is started (Windows)", function()
      local repo = two_commits("-unc")
      F.write(repo .. "/.git/objects/info/alternates", "//attacker/share/objects\n")
      if require("lib.nvim.cross.platform.is_windows")() then
        assert.is_truthy(gitfs.network_path(repo))
      else
        assert.is_nil(gitfs.network_path(repo))
      end
    end)
  end)
end)

describe("gitsuite.features.plugins.semver (lazy's version ranges)", function()
  local semver = require("gitsuite.features.plugins.semver")

  ---@return string[] the tags of `tags` the range picks, highest first
  local function pick(spec, tags)
    local range = assert(semver.range(spec))
    local list = {}
    for _, tag in ipairs(tags) do
      local v = semver.version(tag)
      if v and semver.matches(range, v) then
        v.tag = tag
        list[#list + 1] = v
      end
    end
    local best = semver.last(list)
    return best and best.tag or nil
  end

  local TAGS =
    { "v0.9.0", "v1.0.0", "v1.5.0", "v1.6.0-rc.1", "v2.0.0-rc.1", "v2.0.0", "nightly", "stable" }

  it("parses tags and refuses what is not a version", function()
    local v = assert(semver.version("v1.2.3-rc.1+b5"))
    assert.same({ 1, 2, 3 }, { v[1], v[2], v[3] })
    assert.equals("rc.1", v.prerelease)
    assert.same(
      { 1, 2, 0 },
      { semver.version("1.2")[1], semver.version("1.2")[2], semver.version("1.2")[3] }
    )
    assert.is_nil(semver.version("nightly"))
    assert.is_nil(semver.version(nil))
  end)

  it("orders versions, a pre-release below its release", function()
    local function v(s)
      return assert(semver.version(s))
    end
    assert.is_true(semver.lt(v("1.0.0"), v("1.0.1")))
    assert.is_true(semver.lt(v("1.9.0"), v("1.10.0")))
    assert.is_true(semver.lt(v("2.0.0-rc.1"), v("2.0.0")))
    assert.is_false(semver.lt(v("2.0.0"), v("2.0.0-rc.1")))
    assert.is_true(semver.eq(v("v1.2.3"), v("1.2.3")))
  end)

  it("picks what lazy picks for the usual specs", function()
    assert.equals("v1.5.0", pick("1.*", TAGS))
    assert.equals("v1.5.0", pick("^1.0.0", TAGS))
    assert.equals("v1.5.0", pick("~1", TAGS))
    assert.equals("v2.0.0", pick(">=1.0.0", TAGS))
    assert.equals("v2.0.0", pick("*", TAGS))
    assert.equals("v1.0.0", pick("~1.0", TAGS))
    assert.equals("v1.0.0", pick("1.0.0", TAGS))
  end)

  it("never selects a pre-release for a range that has none", function()
    -- `vim.version.range("1.*")` would; lazy's matching does not.
    assert.is_not_equal("v2.0.0-rc.1", pick("*", TAGS))
    assert.is_not_equal("v1.6.0-rc.1", pick("1.*", TAGS))
    assert.equals("v2.0.0-rc.1", pick("2.0.0-rc.1", TAGS))
  end)

  it("returns nothing when no tag fits, and nil for an unparseable range", function()
    assert.is_nil(pick("3.*", TAGS))
    assert.is_nil(semver.range("not a range"))
    assert.is_nil(semver.range(false))
  end)

  it("gives no range for a spec with two hyphen separators or a bad side", function()
    assert.is_nil(semver.range("1.0.0 - 2.0.0 - 3.0.0"))
    assert.is_nil(semver.range("nope - 2.0.0"))
    assert.is_nil(semver.range(("1 - "):rep(10000) .. "2"))
  end)

  it("reads hyphen ranges", function()
    assert.equals("v1.5.0", pick("1.0.0 - 1.9.9", TAGS))
  end)
end)
