-- TESTS/gitsuite/dashboard_worktrees_spec.lua -- linked worktrees share the remote-tracking refs of their
-- clone, so a batch fetches that remote once: a clone and two worktrees of it are one fetch, not three.
-- The directories are real (`git worktree add`); the fetch itself is the spec's own, it counts calls.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
describe("gitsuite.features.dashboard.worktrees", function()
  local worktrees = require("gitsuite.features.dashboard.worktrees")
  local root, main, wt1, wt2, other

  local function git(dir, ...)
    local res = vim
      .system(
        vim.list_extend({ "git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@t" }, { ... }),
        { text = true }
      )
      :wait()
    assert.equals(0, res.code, (res.stderr or "") .. (res.stdout or ""))
  end

  before_each(function()
    root = vim.fn.tempname() .. "-gitsuite-worktrees"
    main, wt1, wt2, other = root .. "/main", root .. "/wt-one", root .. "/wt-two", root .. "/other"
    vim.fn.mkdir(main, "p")
    vim.fn.mkdir(other, "p")
    git(main, "init", "-q", "-b", "main")
    git(main, "commit", "-q", "--allow-empty", "-m", "first")
    git(main, "worktree", "add", "-q", "-b", "one", wt1)
    git(main, "worktree", "add", "-q", "-b", "two", wt2)
    git(other, "init", "-q")
  end)

  after_each(function()
    vim.fn.delete(root, "rf")
  end)

  describe("common_dir", function()
    it("is the same for a clone and its linked worktrees, and differs between clones", function()
      local key = worktrees.common_dir(main)
      assert.is_truthy(key)
      assert.equals(key, worktrees.common_dir(wt1))
      assert.equals(key, worktrees.common_dir(wt2))
      assert.not_equals(key, worktrees.common_dir(other))
    end)

    it("is the same when the clone is named through a symlink (git writes real paths)", function()
      local link = root .. "-link"
      local ok = (vim.uv or vim.loop).fs_symlink(root, link, { dir = true })
      if not ok then
        print("n/a  symbolic links cannot be made here")
        return
      end
      local ok_spec, err = pcall(function()
        assert.equals(worktrees.common_dir(link .. "/main"), worktrees.common_dir(wt1))
      end)
      vim.fn.delete(link)
      assert(ok_spec, err)
    end)

    it("is nil for a directory without .git", function()
      vim.fn.mkdir(root .. "/plain", "p")
      assert.is_nil(worktrees.common_dir(root .. "/plain"))
    end)
  end)

  describe("share_fetch", function()
    local calls, pending, results

    ---A fetch that answers when the spec says so.
    local function fetch(repo, on_done)
      calls[#calls + 1] = repo
      pending[repo] = on_done
    end

    ---@param wrapped function
    ---@param repo string
    local function run(wrapped, repo)
      wrapped(repo, function(ok, err, detail, skipped)
        results[repo] = { ok = ok, err = err, detail = detail, skipped = skipped }
      end)
    end

    before_each(function()
      calls, pending, results = {}, {}, {}
    end)

    it("fetches a clone and two worktrees once: the first to start fetches", function()
      local wrapped = worktrees.share_fetch(fetch)
      run(wrapped, main)
      run(wrapped, wt1)
      run(wrapped, wt2)
      assert.same({ main }, calls, "one git fetch for the three rows")
      assert.is_nil(results[wt1], "a worktree starting meanwhile waits for the fetch in flight")

      pending[main](true, nil, "fetched new refs")
      assert.same({ ok = true, detail = "fetched new refs" }, results[main])
      assert.same({ ok = true, skipped = "fetched with main" }, results[wt1])
      assert.same({ ok = true, skipped = "fetched with main" }, results[wt2])
    end)

    it("a worktree row ahead of its clone fetches, the clone then goes along", function()
      local wrapped = worktrees.share_fetch(fetch)
      run(wrapped, wt1)
      pending[wt1](true)
      run(wrapped, main)
      assert.same({ wt1 }, calls)
      assert.same(
        { ok = true, skipped = "fetched with wt-one" },
        results[main],
        "answers at once: the fetch is through"
      )
    end)

    it("another clone is fetched on its own", function()
      local wrapped = worktrees.share_fetch(fetch)
      run(wrapped, main)
      run(wrapped, other)
      assert.same({ main, other }, calls)
    end)

    it("a worktree whose clone is not on the page is fetched as before", function()
      local wrapped = worktrees.share_fetch(fetch)
      run(wrapped, wt1)
      assert.same({ wt1 }, calls)
      pending[wt1](true, nil, "fetched new refs")
      assert.same({ ok = true, detail = "fetched new refs" }, results[wt1])
    end)

    it("a failed fetch is the failure of every row that shared it", function()
      local wrapped = worktrees.share_fetch(fetch)
      run(wrapped, main)
      run(wrapped, wt1)
      pending[main](false, "no network")
      assert.is_false(results[main].ok)
      assert.is_false(results[wt1].ok)
      assert.equals("no network", results[wt1].err)
    end)

    it("a fetch that raises fails the rows of its group instead of leaving them waiting", function()
      local wrapped = worktrees.share_fetch(function()
        error("spawn failed")
      end)
      local ok, err = pcall(run, wrapped, main)
      assert.is_false(ok, "the raise goes on to the batch walk, which reports that row")
      assert.truthy(tostring(err):find("spawn failed", 1, true), tostring(err))

      run(wrapped, wt1)
      assert.is_not_nil(results[wt1], "a later row of the group is answered, not left waiting")
      assert.is_false(results[wt1].ok)
      assert.truthy(results[wt1].err:find("spawn failed", 1, true), results[wt1].err)
    end)

    it("names the clone the way the dashboard does", function()
      local wrapped = worktrees.share_fetch(fetch, function(path)
        return "<" .. vim.fn.fnamemodify(path, ":t") .. ">"
      end)
      run(wrapped, main)
      pending[main](true)
      run(wrapped, wt2)
      assert.equals("fetched with <main>", results[wt2].skipped)
    end)

    it("each batch has its own state: the next one fetches again", function()
      run(worktrees.share_fetch(fetch), main)
      run(worktrees.share_fetch(fetch), wt1)
      assert.same({ main, wt1 }, calls)
    end)
  end)
end)
