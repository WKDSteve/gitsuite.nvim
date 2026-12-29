-- TESTS/gitsuite/dashboard_spec.lua -- gitsuite.features.dashboard.{repos,status}
-- and the actions wrapper, moved here from reposcope.nvim's own
-- utils/{repos,repo_dashboard,repo_actions}.lua.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
describe("gitsuite.features.dashboard", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { vim.fn, "stdpath" },
  })

  local repos, status, actions

  local F = dofile(dir_of_spec .. "git_fixture.lua")

  -- How long a case waits for an answer that real git processes give: on a loaded machine each of
  -- them takes seconds, and a push starts several. Only a broken case ever waits this long; it stays
  -- under the case's own budget of 30 s, so a case that does nothing else fails on its assertion.
  local WAIT_MS = 28000

  local function tmpdir(suffix)
    local dir = F.path(vim.fn.tempname() .. suffix)
    vim.fn.mkdir(dir, "p")
    return dir
  end

  -- Built once, per case it is a copy (git_fixture.lua says why): a repository with one commit, an
  -- empty bare remote, and that repository as a clone of it with its one commit still to push (the
  -- config of a clone of an empty remote; the url is set per case).
  local TEMPLATE = F.template_root()
  local TPL_REPO, TPL_BARE, TPL_CLONE =
    TEMPLATE .. "/repo", TEMPLATE .. "/bare", TEMPLATE .. "/clone"
  do
    F.git(TEMPLATE, "init", "-q", "--template=", "-b", "main", "repo")
    vim.fn.writefile({ "x" }, TPL_REPO .. "/f.txt")
    F.git(TPL_REPO, "add", "-A")
    F.git(TPL_REPO, "commit", "-q", "-m", "first")
    F.git(TEMPLATE, "init", "-q", "--template=", "--bare", "-b", "main", "bare")
    F.copy(TPL_REPO, TPL_CLONE)
    F.append_config(
      TPL_CLONE,
      '[remote "origin"]\n\turl = unset\n\tfetch = +refs/heads/*:refs/remotes/origin/*\n'
        .. '[branch "main"]\n\tremote = origin\n\tmerge = refs/heads/main\n'
    )
  end

  before_each(function()
    package.loaded["gitsuite.features.dashboard.repos"] = nil
    package.loaded["gitsuite.features.dashboard.status"] = nil
    package.loaded["gitsuite.features.dashboard.actions"] = nil
    repos = require("gitsuite.features.dashboard.repos")
    status = require("gitsuite.features.dashboard.status")
    actions = require("gitsuite.features.dashboard.actions")
  end)

  describe("repos: is_git_repo / collect_repos / resolve_group_repos", function()
    local root

    before_each(function()
      root = tmpdir("-gitsuite-dashboard-repos")
      vim.fn.mkdir(root .. "/a/.git", "p")
      vim.fn.mkdir(root .. "/b/.git", "p")
      vim.fn.mkdir(root .. "/not-a-repo", "p")
    end)

    after_each(function()
      pcall(vim.fn.delete, root, "rf")
    end)

    it("is_git_repo: true for a directory with .git, false otherwise", function()
      assert.is_true(repos.is_git_repo(root .. "/a"))
      assert.is_false(repos.is_git_repo(root .. "/not-a-repo"))
      assert.is_false(repos.is_git_repo(root .. "/does-not-exist"))
    end)

    it("collect_repos: only immediate git-repository children, non-recursive", function()
      local found = repos.collect_repos(root)
      table.sort(found)
      assert.equals(2, #found)
      assert.is_not_nil(found[1]:find("/a$"))
      assert.is_not_nil(found[2]:find("/b$"))
    end)

    it("resolve_group_repos: a repo entry resolves to itself", function()
      local out = repos.resolve_group_repos({ root .. "/a" })
      assert.equals(1, #out)
      assert.is_not_nil(out[1]:find("/a$"))
    end)

    it("resolve_group_repos: a plain-directory entry resolves to its repo children", function()
      local out = repos.resolve_group_repos({ root })
      table.sort(out)
      assert.equals(2, #out)
    end)

    it("resolve_group_repos: dedupes against `existing`", function()
      local out = repos.resolve_group_repos({ root .. "/a", root .. "/b" }, { root .. "/a" })
      assert.equals(1, #out)
      assert.is_not_nil(out[1]:find("/b$"))
    end)

    it(
      "normalize_path: a bare separator resolves to the filesystem root, not vim.fn.getcwd()",
      function()
        -- Regression: to_absolute() used to strip a trailing separator
        -- unconditionally before resolving, so a path made of nothing but
        -- separators ("/") stripped down to "" first -- and fnamemodify/
        -- expand resolve "" to the current working directory, not the
        -- drive/filesystem root.
        local root_key = repos.normalize_path("/")
        local cwd_key = repos.normalize_path(vim.fn.getcwd())
        assert.is_not.equal(
          cwd_key,
          root_key,
          "a bare '/' must not silently resolve to whatever directory nvim happened to start in"
        )
      end
    )

    it("normalize_path: a run of separator characters resolves the same as a single one", function()
      -- Regression: the bare-separator fallback above only re-derived a
      -- SINGLE representative separator when the trailing-strip collapsed
      -- to "" -- a run of two-or-more ("///", "\\\\") also collapses to
      -- "" but was passed through unstripped, and fnamemodify does not
      -- special-case a multi-character separator-only string the way it
      -- does a single one, so it silently fell back to the cwd again.
      local single = repos.normalize_path("/")
      local cwd_key = repos.normalize_path(vim.fn.getcwd())
      for _, variant in ipairs({ "//", "///", "\\\\", "\\/\\" }) do
        assert.equals(
          single,
          repos.normalize_path(variant),
          ("%q must resolve exactly like a single separator"):format(variant)
        )
        assert.is_not.equal(
          cwd_key,
          repos.normalize_path(variant),
          ("%q must not silently resolve to the cwd"):format(variant)
        )
      end
    end)
  end)

  describe("status.scan_group", function()
    local root

    before_each(function()
      root = tmpdir("-gitsuite-dashboard-status")
      F.copy(TPL_REPO, root .. "/repo1")
    end)

    after_each(function()
      pcall(vim.fn.delete, root, "rf")
    end)

    it("reads a group's paths into records, one per repository", function()
      local result
      status.scan_group({ root .. "/repo1" }, function(records, errors)
        result = { records = records, errors = errors }
      end)
      vim.wait(WAIT_MS, function()
        return result ~= nil
      end)

      assert.is_not_nil(result)
      assert.equals(1, #result.records)
      assert.equals(0, #result.errors)
      assert.equals("repo1", result.records[1].name)
      assert.equals("clean", result.records[1].state)
    end)

    it("more repositories than the pool runs at once all come back, in discovery order", function()
      -- MAX_PARALLEL is 8: ten repositories make the pool start the last two
      -- from completions, and one dirty repository proves the records are not
      -- interchangeable.
      local paths = {}
      for i = 1, 10 do
        local repo = ("%s/r%02d"):format(root, i)
        F.copy(TPL_REPO, repo)
        paths[#paths + 1] = repo
      end
      vim.fn.writefile({ "changed" }, paths[7] .. "/f.txt")

      local result
      status.scan_group(paths, function(records, errors)
        result = { records = records, errors = errors }
      end)
      vim.wait(WAIT_MS, function()
        return result ~= nil
      end)

      assert.is_not_nil(result)
      assert.same({}, result.errors)
      assert.equals(10, #result.records)
      for i, record in ipairs(result.records) do
        assert.equals(("r%02d"):format(i), record.name)
        assert.equals(i == 7 and "dirty" or "clean", record.state)
        assert.equals("main", record.branch)
        assert.is_number(record.last_commit)
      end
    end)

    it("dashboard_detail shows the short status and the recent commits", function()
      local lines
      status.dashboard_detail(root .. "/repo1", function(result)
        lines = result
      end)
      vim.wait(WAIT_MS, function()
        return lines ~= nil
      end)

      assert.is_not_nil(lines)
      local text = table.concat(lines, "\n")
      assert.truthy(text:find("working tree clean", 1, true), text)
      assert.truthy(text:find("first", 1, true), text)
    end)

    it("an empty resolved path list completes immediately with no records", function()
      local result
      status.scan_group({ root .. "/does-not-exist" }, function(records, errors)
        result = { records = records, errors = errors }
      end)
      assert.is_not_nil(result, "scan_group calls on_complete synchronously when nothing resolves")
      assert.equals(0, #result.records)
    end)

    it(
      "stream.on_discover fires synchronously with the full list, before any stream.on_record",
      function()
        F.copy(TPL_REPO, root .. "/repo2")

        local discovered
        local seen = {}
        local completed = false
        status.scan_group({ root .. "/repo1", root .. "/repo2" }, function()
          completed = true
        end, {
          on_discover = function(found)
            discovered = found
          end,
          on_record = function(repo, record, err)
            seen[#seen + 1] = { repo = repo, record = record, err = err }
          end,
        })

        -- Documented to fire synchronously, before any repository is read --
        -- so both must already be true by the time scan_group returns, not
        -- just eventually.
        assert.is_not_nil(discovered)
        assert.equals(2, #discovered)
        assert.equals(0, #seen, "no repository has been read yet")

        vim.wait(WAIT_MS, function()
          return completed
        end)
        assert.equals(2, #seen)
        for _, entry in ipairs(seen) do
          assert.is_not_nil(entry.record, entry.repo .. ": " .. tostring(entry.err))
          assert.is_nil(entry.err)
        end
      end
    )
  end)

  describe("status.scan: on_complete always fires, even on a validation failure", function()
    -- Regression: on_complete used to never fire on these paths (a bare
    -- notify() + return), which broke the multi-page dashboard's own
    -- fallback ("the default page failed, fall through to a configured
    -- group page instead") -- that fallback lives in
    -- gitsuite.features.dashboard.init, but the contract it depends on is
    -- this module's, so it belongs here.
    it(
      "an inaccessible directory still invokes on_complete, with the failure as its one error",
      function()
        local result
        status.scan(vim.fn.tempname() .. "-gitsuite-status-scan-missing", function(records, errors)
          result = { records = records, errors = errors }
        end)
        assert.is_not_nil(result, "on_complete fires synchronously on this validation path")
        assert.equals(0, #result.records)
        assert.equals(1, #result.errors)
      end
    )

    it("a directory with no repositories still invokes on_complete", function()
      local empty = vim.fn.tempname() .. "-gitsuite-status-scan-empty"
      vim.fn.mkdir(empty, "p")
      local result
      status.scan(empty, function(records, errors)
        result = { records = records, errors = errors }
      end)
      assert.is_not_nil(result)
      assert.equals(0, #result.records)
      assert.equals(1, #result.errors)
      pcall(vim.fn.delete, empty, "rf")
    end)
  end)

  describe("actions: adapt lib.nvim.git's async primitives to (repo, on_done)", function()
    local bare, clone

    before_each(function()
      bare = tmpdir("-gitsuite-dashboard-actions-bare")
      F.copy(TPL_BARE, bare)
      clone = tmpdir("-gitsuite-dashboard-actions-clone")
      F.copy(TPL_CLONE, clone)
      F.point_remote(clone, "origin", bare)
    end)

    after_each(function()
      pcall(vim.fn.delete, bare, "rf")
      pcall(vim.fn.delete, clone, "rf")
    end)

    it("push() reports success against a real remote", function()
      local ok, err
      actions.push(clone, function(ok_, err_)
        ok, err = ok_, err_
      end)
      vim.wait(WAIT_MS, function()
        return ok ~= nil
      end)
      assert.is_true(ok)
      assert.is_nil(err)
    end)

    it("fetch() reports success with nothing new", function()
      local ok
      actions.fetch(clone, function(ok_)
        ok = ok_
      end)
      vim.wait(WAIT_MS, function()
        return ok ~= nil
      end)
      assert.is_true(ok)
    end)
  end)

  describe("sync_scope: what gs syncs", function()
    local sync_scope

    before_each(function()
      package.loaded["gitsuite.features.dashboard.sync_scope"] = nil
      sync_scope = require("gitsuite.features.dashboard.sync_scope")
    end)

    local function rec(name, ahead, behind, has_upstream, state)
      return {
        name = name,
        path = "/r/" .. name,
        ahead = ahead,
        behind = behind,
        has_upstream = has_upstream ~= false,
        state = state or "clean",
      }
    end

    -- Only "never" has no fetch recorded.
    local function fetch_time(path)
      if path == "/r/never" then return nil end
      return 1700000000
    end

    it("targets are the repositories only ahead or only behind, in row order", function()
      local plan = sync_scope.plan({
        rec("level", 0, 0),
        rec("behind", 0, 3),
        rec("ahead", 2, 0),
        rec("diverged", 1, 1),
        rec("no-upstream", 0, 0, false),
        rec("never", 0, 0),
        -- Dirty hides the counts in `state`; the commits to push are there all the same.
        rec("dirty-ahead", 1, 0, true, "dirty"),
      }, fetch_time)

      assert.same({ 2, 3, 7 }, plan.targets)
      -- The answers "only pull" / "only push" split the same targets by direction.
      assert.same({ 2 }, plan.pull_targets)
      assert.same({ 3, 7 }, plan.push_targets)
      assert.same({ "Sync (3)", "Only pull (1)", "Only push (2)" }, plan.choices)
      assert.same({ verb = "pull", indices = { 2 } }, plan.choice_targets["Only pull (1)"])
      assert.same({ verb = "push", indices = { 3, 7 } }, plan.choice_targets["Only push (2)"])
      assert.same({ verb = "sync", indices = { 2, 3, 7 } }, plan.choice_targets["Sync (3)"])
      assert.equals(1, plan.behind)
      assert.equals(2, plan.ahead)
      assert.same({ 4 }, plan.diverged)
      assert.same({ 6 }, plan.unfetched)
      local lines = vim.split(plan.message, "\n", { plain = true })
      assert.equals("Sync 3 repositories with something to sync (1 behind, 2 ahead)?", lines[1])
      -- A table: one row per target with its counts, then what was left out and why.
      local text = plan.message
      assert.truthy(text:find("REPOSITORY", 1, true), text)
      assert.truthy(text:match("dirty%-ahead%s+%-%s+1"), text)
      assert.truthy(text:match("behind%s+3%s+%-"), text)
      assert.truthy(text:match("TOTAL%s+3%s+3"), text)
      assert.truthy(text:match("diverged%s+1%s+1%s+diverged"), text)
      assert.truthy(text:match("never%s+%-%s+%-%s+not fetched"), text)
    end)

    it(
      "the table lines all have the same width, so the dialog keeps the columns aligned",
      function()
        local plan = sync_scope.plan(
          { rec("behind", 0, 3), rec("a-longer-name", 12, 0), rec("diverged", 1, 1) },
          fetch_time
        )
        local width
        for _, l in ipairs(vim.list_slice(vim.split(plan.message, "\n", { plain = true }), 3)) do
          if l ~= "" then
            width = width or vim.fn.strdisplaywidth(l)
            assert.equals(width, vim.fn.strdisplaywidth(l), l)
          end
        end
      end
    )

    it("a positive count is a target even without a recorded fetch", function()
      local plan = sync_scope.plan({ rec("never", 0, 2) }, fetch_time)
      assert.same({ 1 }, plan.targets)
      assert.same({}, plan.unfetched)
      assert.truthy(plan.message:find("Sync 1 repository with", 1, true), plan.message)
    end)

    it("no targets: the message says so and still names what was left out", function()
      local plan = sync_scope.plan(
        { rec("level", 0, 0), rec("diverged", 2, 5), rec("never", 0, 0) },
        fetch_time
      )
      assert.same({}, plan.targets)
      local want = table.concat({
        "Nothing to sync: no repository is only ahead of or only behind its upstream",
        "Diverged, left alone (neither pull nor push can settle it): diverged",
        "No fetch recorded, skipped (fetch first: gf): never",
      }, "\n")
      assert.equals(want, plan.message)
    end)

    it("all level and fetched: one line, nothing named", function()
      local plan = sync_scope.plan({ rec("a", 0, 0), rec("b", 0, 0, false) }, fetch_time)
      assert.same({}, plan.targets)
      assert.equals(1, #vim.split(plan.message, "\n", { plain = true }))
    end)
  end)

  describe("confirm_table: the bulk confirmation's table", function()
    local confirm_table = require("gitsuite.features.dashboard.confirm_table")
    local saved_lines, saved_columns

    before_each(function()
      saved_lines, saved_columns = vim.o.lines, vim.o.columns
    end)
    after_each(function()
      vim.o.lines, vim.o.columns = saved_lines, saved_columns
    end)

    local function many(n, prefix)
      local records, idx = {}, {}
      for i = 1, n do
        records[i] =
          { name = prefix .. i, branch = "main", behind = 1, ahead = 0, has_upstream = true }
        idx[i] = i
      end
      return records, idx
    end

    it("lists the most open repository first, then by name", function()
      vim.o.lines, vim.o.columns = 40, 120
      local function rec(name, behind, ahead)
        return { name = name, branch = "main", behind = behind, ahead = ahead, has_upstream = true }
      end
      local records = {
        rec("alpha", 1, 0),
        rec("desktop", 7, 3),
        rec("zeta", 2, 0),
        rec("beta", 0, 2),
        rec("vault", 19, 0),
      }
      local targets = { 1, 2, 3, 4, 5 }
      local skipped = { { index = 1, reason = "diverged" }, { index = 5, reason = "diverged" } }
      local names, seen = {}, false
      for _, l in ipairs(confirm_table.lines(records, targets, skipped)) do
        local name = l:match("^(%S+)")
        if name == "NOT" then seen = true end
        if name and name ~= "REPOSITORY" and name ~= "TOTAL" and name ~= "NOT" then
          names[#names + 1] = (seen and "skip:" or "") .. name
        end
      end
      assert.same(
        { "vault", "desktop", "beta", "zeta", "alpha", "skip:vault", "skip:alpha" },
        names
      )
      assert.same({ 1, 2, 3, 4, 5 }, targets)
      assert.equals(1, skipped[1].index)
    end)

    it("keeps the not-synced block inside a small editor instead of cutting it", function()
      vim.o.lines = 30
      local records, idx = many(40, "r")
      local skipped = {}
      for i = 1, 30 do
        skipped[i] = { index = i, reason = "diverged" }
      end
      local lines = confirm_table.lines(records, idx, skipped)
      -- The dialog has about lines - 4 rows, minus buttons, a blank and the question.
      assert.is_true(#lines <= vim.o.lines - 8, #lines)
      assert.truthy(table.concat(lines, "\n"):find("NOT SYNCED", 1, true))
      assert.truthy(table.concat(lines, "\n"):find("more", 1, true))
    end)

    it("clips a long name so the table stays inside a narrow editor", function()
      vim.o.columns = 60
      local records = { { name = string.rep("n", 60), branch = string.rep("b", 40), behind = 1 } }
      local lines = confirm_table.lines(records, { 1 })
      for _, l in ipairs(lines) do
        assert.is_true(vim.fn.strdisplaywidth(l) <= vim.o.columns - 8, l)
      end
    end)
  end)

  describe("pull_scope: what gP offers to pull", function()
    local pull_scope

    before_each(function()
      package.loaded["gitsuite.features.dashboard.pull_scope"] = nil
      pull_scope = require("gitsuite.features.dashboard.pull_scope")
    end)

    local function rec(name, behind, has_upstream)
      return { name = name, path = "/r/" .. name, behind = behind, has_upstream = has_upstream }
    end

    -- "never" and "never-behind" were not fetched yet; every other repository
    -- has a FETCH_HEAD.
    local function fetch_time(path)
      if path == "/r/never" or path == "/r/never-behind" then return nil end
      return 1700000000
    end

    local records = {
      rec("up-to-date", 0, true),
      rec("behind", 3, true),
      rec("no-upstream", 0, false),
      rec("never", 0, true),
      rec("behind2", 1, true),
    }

    it(
      "classify: a zero count needs an upstream and a fetch; the rest is unknown, not dropped",
      function()
        local behind, unknown, all = pull_scope.classify(records, fetch_time)
        assert.same({ 2, 5 }, behind)
        assert.same({ 3, 4 }, unknown, "no upstream and never fetched are both unknown")
        assert.same({ 1, 2, 3, 4, 5 }, all)
      end
    )

    it("classify: a positive behind count is behind even without a recorded fetch", function()
      -- A fresh clone or a linked worktree has no FETCH_HEAD `fetch_time` can
      -- read, yet its tracking ref already shows commits to pull.
      local behind, unknown =
        pull_scope.classify({ rec("never-behind", 2, true), rec("never", 0, true) }, fetch_time)
      assert.same({ 1 }, behind)
      assert.same({ 2 }, unknown)
    end)

    it("plan: default scope focuses 'Only behind', names the unknown repositories", function()
      local plan = pull_scope.plan(records, nil, fetch_time)
      assert.same({ "Only behind (2)", "All (5)" }, plan.choices)
      assert.same({ 2, 5 }, plan.targets["Only behind (2)"])
      assert.same({ 1, 2, 3, 4, 5 }, plan.targets["All (5)"])
      assert.truthy(plan.question:match("no%-upstream%s+%-%s+%-%s+no upstream"), plan.question)
      assert.truthy(plan.question:match("never%s+%-%s+%-%s+not fetched"), plan.question)
      assert.truthy(plan.question:match("TOTAL%s+4"), plan.question)
    end)

    it("plan: a diverged repository is not offered, the fast-forward would fail", function()
      local d = rec("diverged", 2, true)
      d.ahead = 1
      local behind, _, all, diverged = pull_scope.classify({ rec("b", 1, true), d }, fetch_time)
      assert.same({ 1 }, behind)
      assert.same({ 2 }, diverged)
      assert.same({ 1, 2 }, all)
      local plan = pull_scope.plan({ rec("b", 1, true), d }, nil, fetch_time)
      assert.same({ "Only behind (1)", "All (2)" }, plan.choices)
      assert.truthy(plan.question:match("diverged%s+2%s+1%s+diverged"), plan.question)
    end)

    it("plan: scope 'all' puts 'All' first", function()
      local plan = pull_scope.plan(records, "all", fetch_time)
      assert.same({ "All (5)", "Only behind (2)" }, plan.choices)
    end)

    it("plan: no unknown line when every behind state is known", function()
      local plan = pull_scope.plan({ rec("a", 1, true), rec("b", 0, true) }, "behind", fetch_time)
      assert.is_nil(plan.question:find("NOT SYNCED", 1, true))
    end)

    it("plan: a long unknown list is shortened with a count", function()
      local many = {}
      for i = 1, require("gitsuite.features.dashboard.confirm_table").MAX_ROWS + 3 do
        many[i] = rec("r" .. i, 0, false)
      end
      local plan = pull_scope.plan(many, "behind", fetch_time)
      assert.truthy(plan.question:match("%+%d+ more"), plan.question)
    end)

    it("classify: the default fetch lookup reads FETCH_HEAD of a real clone", function()
      local repo = tmpdir("-gitsuite-pull-scope")
      F.copy(TPL_REPO, repo)
      local r = { name = "x", path = repo, behind = 0, has_upstream = true }
      local _, unknown = pull_scope.classify({ r })
      assert.same({ 1 }, unknown, "no FETCH_HEAD yet")
      vim.fn.writefile({ "deadbeef\t\tbranch 'main' of x" }, repo .. "/.git/FETCH_HEAD")
      local _, known_unknown = pull_scope.classify({ r })
      assert.same({}, known_unknown, "a fetch makes the zero count trustworthy")
      pcall(vim.fn.delete, repo, "rf")
    end)
  end)

  describe("state.dashboard_pages: normalized path matching, no long-lived cache", function()
    local dashboard_pages
    local original_stdpath, fake_data_dir

    before_each(function()
      package.loaded["gitsuite.state.dashboard_pages"] = nil
      fake_data_dir = vim.fn.tempname() .. "-gitsuite-dashboard-pages-data"
      original_stdpath = vim.fn.stdpath
      -- luacheck: ignore 122 -- deliberately shadowing a vim.* API for the
      -- duration of this describe block, restored in after_each below.
      vim.fn.stdpath = function(what)
        if what == "data" then return fake_data_dir end
        return original_stdpath(what)
      end
      dashboard_pages = require("gitsuite.state.dashboard_pages")
    end)

    after_each(function()
      vim.fn.stdpath = original_stdpath
      pcall(vim.fn.delete, fake_data_dir, "rf")
    end)

    it("remove() matches a raw, unexpanded add() by its resolved form", function()
      local raw = "~/gitsuite-dashboard-pages-test-dir"
      dashboard_pages.add("p", raw)
      local resolved = vim.fn.fnamemodify(vim.fn.expand(raw), ":p"):gsub("[\\/]+$", "")

      local ok = dashboard_pages.remove("p", resolved)
      assert.is_true(ok)
      assert.same(
        {},
        dashboard_pages.apply("p", {}),
        "the added entry is gone under either spelling"
      )
    end)

    it("remove() hides a statically configured entry spelled with a different separator", function()
      local static = "/tmp/gitsuite-dashboard-pages-static"
      local differently_spelled = static:gsub("/", "\\")

      dashboard_pages.remove("p", differently_spelled)
      assert.same(
        {},
        dashboard_pages.apply("p", { static }),
        "the static entry stays hidden even though it was never spelled exactly like this"
      )
    end)

    it(
      "a repository found in a scanned directory is hidden by remove(), back with add()",
      function()
        local dashboard_status = require("gitsuite.features.dashboard.status")
        local root = vim.fs.normalize(vim.fn.tempname())
        for _, name in ipairs({ "alpha", "bravo" }) do
          vim.fn.mkdir(root .. "/" .. name .. "/.git", "p")
        end

        ---The names a page finds, before any git runs.
        local function found(scan)
          local names, failure
          scan(function(_, errors)
            failure = errors[1]
          end, {
            on_discover = function(paths)
              names = vim.tbl_map(vim.fs.basename, paths)
            end,
          })
          table.sort(names or {})
          return names, failure
        end
        -- the default page scans base_dir, a group a directory in its `paths`
        local pages = {
          [""] = function(...)
            dashboard_status.scan(root, ...)
          end,
          p = function(...)
            local on_done, stream = ...
            dashboard_status.scan_group(dashboard_pages.apply("p", { root }), on_done, stream, "p")
          end,
        }
        for key, scan in pairs(pages) do
          dashboard_pages.remove(key, root .. "/bravo")
          assert.same({ "alpha" }, (found(scan)), "hidden on page " .. vim.inspect(key))
          dashboard_pages.add(key, root .. "/bravo")
          assert.same({ "alpha", "bravo" }, (found(scan)), "back on page " .. vim.inspect(key))
          dashboard_pages.remove(key, root .. "/bravo")
          assert.same({ "alpha" }, (found(scan)), "hidden again on page " .. vim.inspect(key))
        end

        dashboard_pages.remove("", root .. "/alpha")
        local names, failure = found(pages[""])
        assert.is_nil(names)
        assert.truthy(failure:find("removed from this page", 1, true), failure)
        -- a repository asked for by its own path is shown all the same
        assert.same({ "alpha" }, (found(function(...)
          dashboard_status.scan(root .. "/alpha", ...)
        end)))
      end
    )

    it(
      "add() recognizes an already-added path under a different spelling as the same entry",
      function()
        dashboard_pages.add("p", "/tmp/gitsuite-dup/")
        dashboard_pages.add("p", "/tmp/gitsuite-dup") -- no trailing slash this time
        assert.equals(1, #dashboard_pages.apply("p", {}), "not added twice")
      end
    )

    it(
      "apply() re-reads the file fresh -- an external write between calls is not shadowed by a stale cache",
      function()
        dashboard_pages.add("p", "/tmp/from-module")

        -- Simulate a second Neovim instance writing to the same file
        -- directly, between this instance's add() and apply().
        local json = require("lib.nvim.fs.json")
        local path = vim.fs.joinpath(fake_data_dir, "gitsuite", "dashboard_pages.json")
        local data = json.read(path)
        table.insert(data.p.added, "/tmp/from-elsewhere")
        json.write(path, data)

        local result = dashboard_pages.apply("p", {})
        table.sort(result)
        assert.same(
          { "/tmp/from-elsewhere", "/tmp/from-module" },
          result,
          "both this instance's own write and the externally-written one are visible"
        )
      end
    )

    describe("with a file it cannot use", function()
      local path

      ---@param text string
      local function put(text)
        local f = assert(io.open(path, "wb"))
        f:write(text)
        f:close()
      end
      ---@param file string
      ---@return string
      local function bytes(file)
        local f = assert(io.open(file, "rb"))
        local text = f:read("*a")
        f:close()
        return text
      end

      before_each(function()
        path = vim.fs.joinpath(fake_data_dir, "gitsuite", "dashboard_pages.json")
        vim.fn.mkdir(vim.fs.dirname(path), "p")
      end)

      it("keeps every broken version before a change replaces it", function()
        put("{ first")
        local ok, _, backup = dashboard_pages.add("p", "/tmp/one")
        assert.is_true(ok)
        assert.equals(path .. ".corrupt", backup)
        put('{"p": "no page"}')
        ok, _, backup = dashboard_pages.remove("p", "/tmp/two")
        assert.is_true(ok)
        assert.equals(path .. ".corrupt.2", backup)
        assert.equals("{ first", bytes(path .. ".corrupt"))
        assert.equals('{"p": "no page"}', bytes(path .. ".corrupt.2"))
        assert.same({}, dashboard_pages.apply("p", { "/tmp/two" }), "the change is saved")
      end)

      it("keeps the good pages of a file with a malformed one", function()
        local text = '{"good": {"added": ["/tmp/one"], "removed": []}, "bad": "no page",'
          .. ' "half": {"added": ["/tmp/two"], "removed": "x"}}'
        put(text)
        assert.same({ "/tmp/one" }, dashboard_pages.apply("good", {}))
        assert.same({ "/tmp/two" }, dashboard_pages.apply("half", {}))
        local ok, _, backup = dashboard_pages.add("other", "/tmp/three")
        assert.is_true(ok)
        assert.equals(text, bytes(assert(backup)))
        assert.same({ "/tmp/one" }, dashboard_pages.apply("good", {}), "still there after the save")
        assert.same({ "/tmp/two" }, dashboard_pages.apply("half", {}))
        assert.same({ "/tmp/three" }, dashboard_pages.apply("other", {}))
      end)

      it("refuses the change when the file cannot be copied", function()
        local saved = package.loaded["lib.nvim.fs.quarantine"]
        package.loaded["lib.nvim.fs.quarantine"] = function(p)
          return p .. ".corrupt", false, "ENOSPC"
        end
        put("{ no room for a copy")
        local ok, err = dashboard_pages.add("p", "/tmp/one")
        package.loaded["lib.nvim.fs.quarantine"] = saved
        assert.is_false(ok)
        assert.truthy(err:find("ENOSPC", 1, true), err)
        assert.equals("{ no room for a copy", bytes(path))
      end)

      it("does not take a file it cannot read for a missing one", function()
        dashboard_pages.add("p", "/tmp/one")
        local before = bytes(path)
        local saved = package.loaded["lib.nvim.fs.read"]
        package.loaded["lib.nvim.fs.read"] = function()
          return nil, "open failed: Permission denied"
        end
        local ok, err = dashboard_pages.add("p", "/tmp/two")
        package.loaded["lib.nvim.fs.read"] = saved
        assert.is_false(ok)
        assert.truthy(err:find("Permission denied", 1, true), err)
        assert.equals(before, bytes(path))
      end)
    end)
  end)
end)
