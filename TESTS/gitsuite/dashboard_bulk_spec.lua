-- TESTS/gitsuite/dashboard_bulk_spec.lua -- acting on settled dashboard rows while a bulk
-- action (gf/gp/gu) still works through the rest: per-repository phases and lock
-- (gitsuite.features.dashboard.repo_state) and the view's use of them.
--
-- No network and no real git: the actions and the row re-read are fakes, and each fake git
-- call is either completed by hand (to pin down an exact interleaving) or after a timer
-- (simulated delay).
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local screen = dofile(dir_of_spec .. "screen.lua")

describe("gitsuite.features.dashboard.repo_state", function()
  local state

  before_each(function()
    package.loaded["gitsuite.features.dashboard.repo_state"] = nil
    state = require("gitsuite.features.dashboard.repo_state")
  end)

  it("try_lock is per repository and reports the holder", function()
    assert.is_true(state.try_lock("/a", "pull"))
    local ok, holder = state.try_lock("/a", "fetch")
    assert.is_false(ok)
    assert.equals("pull", holder)
    assert.is_true(state.try_lock("/b", "fetch"), "another repository is independent")
    state.unlock("/a")
    assert.is_true(state.try_lock("/a", "fetch"))
  end)

  it(
    "two spellings of one repository are one lock and one phase (the panel's and a row's)",
    function()
      assert.is_true(state.try_lock("E:\\repos\\x\\", "pull"))
      local ok, holder = state.try_lock("e:/repos/x", "push")
      assert.is_false(ok)
      assert.equals("pull", holder)
      assert.equals("pull", state.holder("E:/repos/x"))
      state.unlock("e:/REPOS/x")
      assert.is_nil(state.holder("E:\\repos\\x"))
      state.begin_bulk("fetch", { "E:\\repos\\y" })
      assert.equals("pending", state.phase("e:/repos/y"))
      assert.is_false((state.acquire("E:/repos/y", "push")))
      -- A POSIX path keeps its case: two folders that differ in it are two repositories.
      assert.is_true(state.try_lock("/srv/R", "pull"))
      assert.is_false((state.try_lock("/srv/R/", "pull")), "a trailing slash is the same folder")
      assert.is_true(state.try_lock("/srv/r", "pull"))
    end
  )

  it("acquire refuses pending and fetching rows, allows done and failed ones", function()
    state.begin_bulk("fetch", { "/p", "/f", "/d", "/x" })
    state.set_phase("/f", "fetching")
    state.set_phase("/d", "done")
    state.set_phase("/x", "failed")

    local ok, why = state.acquire("/p", "pull")
    assert.is_false(ok)
    assert.truthy(why:find("queued", 1, true), why)
    ok, why = state.acquire("/f", "pull")
    assert.is_false(ok)
    assert.truthy(why:find("running on it", 1, true), why)
    assert.is_true(state.acquire("/d", "pull"))
    assert.is_true(state.acquire("/x", "fetch"))
    ok, why = state.acquire("/d", "push")
    assert.is_false(ok, "the lock taken above still holds")
    assert.truthy(why:find("pull already running", 1, true), why)

    assert.same({ total = 4, pending = 1, fetching = 1, done = 1, failed = 1 }, state.counts())
    state.end_bulk()
    assert.is_nil(state.phase("/p"))
    assert.is_nil(state.bulk_verb())
    assert.equals("pull", state.holder("/d"), "ending the bulk leaves locks to their holders")
  end)

  it("a stale bulk's callbacks touch neither the phases nor the end of a newer bulk", function()
    local first = state.begin_bulk("fetch", { "/a", "/b" })
    state.set_phase("/a", "fetching", first)
    local second = state.begin_bulk("pull", { "/b", "/c" })
    assert.is_not.equal(first, second)

    state.set_phase("/a", "done", first)
    state.set_phase("/b", "done", first)
    assert.is_nil(state.phase("/a"), "the first bulk no longer writes phases")
    assert.equals("pending", state.phase("/b"))
    assert.is_false(state.end_bulk(first), "the first bulk cannot end the second")
    assert.equals("pull", state.bulk_verb())
    assert.equals("pending", state.phase("/c"))

    state.set_phase("/b", "done", second)
    assert.equals("done", state.phase("/b"))
    assert.is_true(state.end_bulk(second))
    assert.is_nil(state.bulk_verb())
  end)
end)

describe("gitsuite.features.dashboard.view: bulk does not block settled rows", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { "gitsuite.util.notify", "notify", "success" },
    { "gitsuite.util.progress", "create" },
    { "gitsuite.features.dashboard.actions", "fetch", "pull", "push", "sync" },
    { "gitsuite.features.dashboard.status", "dashboard_one", "scan" },
    { "ui.kit", "confirm" },
  })

  local view, state, actions
  local messages
  -- Fake git: calls waiting to be completed, calls per verb, and the
  -- concurrency high-water marks per repository and overall.
  local waiting, calls, inflight, max_same_repo, max_total, total_inflight

  local function record(name)
    return {
      name = name,
      path = "/fake/" .. name,
      branch = "main",
      ahead = 0,
      behind = 0,
      has_upstream = true,
      dirty = 0,
      state = "clean",
    }
  end

  ---A fake async git action: counts concurrency and waits for `release`.
  ---@param verb string
  ---@param delay_ms integer|nil Complete by itself after this delay (nil: by hand)
  ---@param fails table<string, boolean>|nil Paths whose call fails
  local function fake(verb, delay_ms, fails)
    return function(path, on_done)
      calls[#calls + 1] = verb .. " " .. path
      inflight[path] = (inflight[path] or 0) + 1
      total_inflight = total_inflight + 1
      max_same_repo = math.max(max_same_repo, inflight[path])
      max_total = math.max(max_total, total_inflight)
      local function complete(ok)
        inflight[path] = inflight[path] - 1
        total_inflight = total_inflight - 1
        on_done(ok, (not ok) and (verb .. " exploded") or nil)
      end
      if delay_ms then
        vim.defer_fn(function()
          complete(not (fails and fails[path]))
        end, delay_ms)
      else
        waiting[verb .. " " .. path] = complete
      end
    end
  end

  local function release(key, ok)
    local complete = waiting[key]
    assert.is_not_nil(complete, "no call waiting: " .. key)
    waiting[key] = nil
    complete(ok)
  end

  local function bufnr()
    return vim.fn.bufnr("gitsuite://dashboard")
  end

  local function press(lhs, line)
    if line then vim.api.nvim_win_set_cursor(0, { line, 0 }) end
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "n")) do
      if m.lhs == lhs then
        m.callback()
        return
      end
    end
    error("no dashboard mapping for " .. lhs)
  end

  local function wait_for(pred, what)
    assert.is_true(vim.wait(2000, pred, 5), "timed out waiting for " .. what)
  end

  local function last_message()
    return messages[#messages] or ""
  end

  local function row_text(name)
    for _, l in ipairs(vim.api.nvim_buf_get_lines(bufnr(), 0, -1, false)) do
      if l:find(name, 1, true) then return l end
    end
    return ""
  end

  before_each(function()
    messages, waiting, calls, inflight = {}, {}, {}, {}
    max_same_repo, max_total, total_inflight = 0, 0, 0
    -- The interleavings below are pinned down for one fetch at a time; the
    -- parallel fetch has its own cases.
    require("gitsuite.config").setup({ dashboard = { fetch_jobs = 1 } })

    local notify_mod = require("gitsuite.util.notify")
    notify_mod.notify = function(msg)
      messages[#messages + 1] = msg
    end
    notify_mod.success = notify_mod.notify
    require("gitsuite.util.progress").create = function()
      return nil
    end
    require("ui.kit").confirm = function(o)
      o.on_answer(true)
    end
    -- The row re-read: an instant fake record, no git process.
    require("gitsuite.features.dashboard.status").dashboard_one = function(path, on_done)
      on_done(record(vim.fn.fnamemodify(path, ":t")))
    end

    package.loaded["gitsuite.features.dashboard.repo_state"] = nil
    package.loaded["gitsuite.features.dashboard.bulk"] = nil
    package.loaded["gitsuite.features.dashboard.view"] = nil
    state = require("gitsuite.features.dashboard.repo_state")
    view = require("gitsuite.features.dashboard.view")
    actions = require("gitsuite.features.dashboard.actions")
  end)

  after_each(function()
    state.reset()
    local buf = bufnr()
    if buf ~= -1 then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
  end)

  -- gitsuite.nvim/dashboard-tab-waehlt-repos-aus-und-die-g-tasten-gelten-nur
  describe("with marked repositories", function()
    local questions

    ---r1 and r2 are ahead of their upstream, r3 and r4 behind it.
    local function show_four()
      local rows = {}
      for i = 1, 4 do
        rows[i] = record("r" .. i)
        rows[i].has_upstream = true
        rows[i].ahead = i <= 2 and 1 or 0
        rows[i].behind = i > 2 and 1 or 0
      end
      view.show(rows, { output = "buffer" })
    end

    ---What `key` calls, after its question was answered with the first choice.
    local function run(key)
      press(key)
      wait_for(function()
        return state.bulk_verb() == nil
      end, key .. " finished")
      local done = vim.deepcopy(calls)
      table.sort(done)
      return done
    end

    local function of(verb, ...)
      local out = {}
      for i, name in ipairs({ ... }) do
        out[i] = verb .. " /fake/" .. name
      end
      return out
    end

    before_each(function()
      questions = {}
      require("ui.kit").confirm = function(o)
        questions[#questions + 1] = o.question
        o.on_answer(o.choices and o.choices[1] or true)
      end
      for _, verb in ipairs({ "push", "pull", "fetch", "update", "sync" }) do
        actions[verb] = fake(verb, 1)
      end
    end)

    for _, case in ipairs({
      { key = "gp", verb = "push", marked = { "r1" }, all = { "r1", "r2" } },
      { key = "gP", verb = "pull", marked = { "r3" }, all = { "r3", "r4" } },
      { key = "gf", verb = "fetch", marked = { "r1", "r3" }, all = { "r1", "r2", "r3", "r4" } },
      { key = "gu", verb = "update", marked = { "r1", "r3" }, all = { "r1", "r2", "r3", "r4" } },
      { key = "gs", verb = "sync", marked = { "r1", "r3" }, all = { "r1", "r2", "r3", "r4" } },
      { key = "gS", verb = "sync", marked = { "r1", "r3" }, all = { "r1", "r2", "r3", "r4" } },
    }) do
      it(case.key .. " acts on the marked repositories only, and its question says so", function()
        show_four()
        press("m", 1)
        press("m", 3)
        assert.same(of(case.verb, unpack(case.marked)), run(case.key))
        assert.equals(1, #questions)
        assert.truthy(
          questions[1]:find("Only the 2 marked of 4 repositories.", 1, true),
          questions[1]
        )
      end)

      it(case.key .. " acts on the whole page when nothing is marked", function()
        show_four()
        assert.same(of(case.verb, unpack(case.all)), run(case.key))
        assert.is_nil(questions[1]:find("marked", 1, true), questions[1])
      end)
    end

    for _, case in ipairs({
      { key = "gp", row = 3, says = "Nothing to push" },
      { key = "gs", row = 0, says = "Nothing to sync" },
    }) do
      it(case.key .. " with nothing to do among the marked ones says so", function()
        show_four()
        if case.row > 0 then
          press("m", case.row)
        else
          -- A marked repository without an upstream has nothing to sync.
          view.show({ record("a"), record("b") }, { output = "buffer" })
          press("m", 1)
        end
        press(case.key)
        assert.same({}, calls)
        assert.truthy(last_message():find("marked of", 1, true), last_message())
        assert.truthy(last_message():find(case.says, 1, true), last_message())
      end)
    end

    for _, case in ipairs({
      { key = "gs", row = 5, says = "4 unmarked repositories have something to sync" },
      { key = "gp", row = 3, says = "2 unmarked repositories have something to push" },
    }) do
      it(case.key .. " names what the marks left out, and how to clear them", function()
        local rows = {}
        for i = 1, 5 do
          rows[i] = record("r" .. i)
          rows[i].has_upstream = true
          rows[i].ahead = i <= 2 and 1 or 0
          rows[i].behind = (i == 3 or i == 4) and 1 or 0
        end
        view.show(rows, { output = "buffer" })
        press("m", case.row)
        press(case.key)
        assert.same({}, calls)
        assert.truthy(last_message():find(case.says, 1, true), last_message())
        assert.truthy(last_message():find("M (twice)", 1, true), last_message())
        -- as the message says: without the marks the same key finds them
        press("M")
        press("M")
        assert.is_true(#run(case.key) > 0)
      end)
    end

    it("<Tab> toggles the mark and goes down, <S-Tab> goes up", function()
      show_four()
      press("<Tab>", 1)
      assert.equals(2, vim.api.nvim_win_get_cursor(0)[1])
      press("<S-Tab>", 2)
      assert.equals(1, vim.api.nvim_win_get_cursor(0)[1])
      assert.truthy(view.summary({}) ~= nil)
      assert.same(of("fetch", "r1", "r2"), run("gf"))
      calls = {}
      press("<Tab>", 1)
      press("<Tab>", 2)
      press("<Tab>", 4)
      assert.equals(4, vim.api.nvim_win_get_cursor(0)[1], "stays on the last row")
      assert.same(of("fetch", "r4"), run("gf"))
    end)

    it("<Tab> and <S-Tab> mark a Visual selection, as m does", function()
      show_four()
      local found = {}
      for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "x")) do
        found[m.lhs] = true
      end
      assert.is_true(found["<Tab>"])
      assert.is_true(found["<S-Tab>"])
    end)
  end)

  it("refuses unsettled rows, runs a settled row in parallel, never two calls per repo", function()
    actions.fetch = fake("fetch")
    actions.pull = fake("pull")
    view.show({ record("r1"), record("r2"), record("r3") }, { output = "buffer" })

    press("gf")
    assert.equals("fetching", state.phase("/fake/r1"))
    assert.equals("pending", state.phase("/fake/r2"))
    assert.truthy(row_text("r2"):find("fetch queued", 1, true), row_text("r2"))
    assert.truthy(row_text("r1"):find("fetch...", 1, true), row_text("r1"))
    assert.truthy(view.summary({}):find("fetch 0/3", 1, true), view.summary({}))

    -- r2 is still queued, r1 is being fetched: both refuse, nothing starts.
    press("P", 2)
    assert.truthy(last_message():find("r2: still queued", 1, true), last_message())
    press("P", 1)
    assert.truthy(last_message():find("r1: the bulk fetch is running on it", 1, true))
    assert.same({ "fetch /fake/r1" }, calls)

    release("fetch /fake/r1", true)
    wait_for(function()
      return state.phase("/fake/r1") == "done" and state.phase("/fake/r2") == "fetching"
    end, "r1 done, r2 fetching")

    -- r1 is done: its pull runs while the bulk still fetches r2.
    press("P", 1)
    assert.same({ "fetch /fake/r1", "fetch /fake/r2", "pull /fake/r1" }, calls)
    assert.equals(2, max_total, "the pull ran alongside the bulk fetch")
    assert.truthy(row_text("r1"):find("pull...", 1, true), row_text("r1"))

    -- The lock: a second action on r1 while its pull runs is refused.
    press("f", 1)
    assert.truthy(last_message():find("r1: pull already running", 1, true), last_message())

    release("fetch /fake/r2", false)
    wait_for(function()
      return state.phase("/fake/r2") == "failed"
    end, "r2 failed")
    assert.truthy(row_text("r2"):find("fetch failed", 1, true), row_text("r2"))
    assert.truthy(view.summary({}):find("fetch 2/3", 1, true), view.summary({}))

    release("pull /fake/r1", true)
    release("fetch /fake/r3", true)
    wait_for(function()
      return state.bulk_verb() == nil and state.holder("/fake/r1") == nil
    end, "bulk and pull finished")

    assert.equals(1, max_same_repo, "never two git calls on one repository at once")
    local joined = table.concat(messages, "\n")
    assert.truthy(joined:find("fetch: 1 of 3 failed", 1, true), joined)
    assert.truthy(joined:find("r2: fetch exploded", 1, true), joined)
    assert.is_nil(row_text("r2"):find("failed", 1, true), "phases are gone after the bulk")
  end)

  it("with simulated delays and a failing repository every row settles", function()
    actions.fetch = fake("fetch", 30, { ["/fake/r2"] = true })
    actions.pull = fake("pull", 30)
    view.show({ record("r1"), record("r2"), record("r3"), record("r4") }, { output = "buffer" })

    press("gf")
    wait_for(function()
      return state.phase("/fake/r1") == "done"
    end, "r1 done")
    assert.is_not.equal("done", state.phase("/fake/r4"), "the bulk is still running")
    press("P", 1)
    assert.equals("pull /fake/r1", calls[#calls])

    wait_for(function()
      return state.bulk_verb() == nil and state.holder("/fake/r1") == nil
    end, "everything finished")
    assert.equals(1, max_same_repo)
    assert.equals(2, max_total)
    local joined = table.concat(messages, "\n")
    assert.truthy(joined:find("fetch: 1 of 4 failed", 1, true), joined)
    assert.truthy(joined:find("r1: pull done", 1, true), joined)
  end)

  it("the bulk waits for a repository somebody else holds the lock of", function()
    actions.fetch = fake("fetch")
    view.show({ record("r1"), record("r2") }, { output = "buffer" })

    press("gf")
    assert.is_true(state.try_lock("/fake/r2", "other"))
    release("fetch /fake/r1", true)
    vim.wait(300, function()
      return false
    end)
    assert.same({ "fetch /fake/r1" }, calls, "r2 is not fetched while locked")
    assert.equals("pending", state.phase("/fake/r2"))

    state.unlock("/fake/r2")
    wait_for(function()
      return waiting["fetch /fake/r2"] ~= nil
    end, "r2 fetch to start")
    release("fetch /fake/r2", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")
  end)

  ---A dashboard over `rows` with a second page, whose scan waits for the returned `land`.
  local function show_with_pages(rows)
    local scan = {}
    view.show(rows, {
      output = "buffer",
      pages = { { name = "one" }, { name = "two" } },
      page_index = 1,
      on_switch_page = function(_, on_done)
        scan.land = on_done
      end,
    })
    return scan
  end

  it("a running batch refuses a re-sort, a page switch and a rescan", function()
    actions.fetch = fake("fetch")
    local scan = show_with_pages({ record("r2"), record("r1") })
    press("gf")

    press("s")
    assert.truthy(last_message():find("Cannot re-sort while a bulk fetch", 1, true), last_message())
    assert.truthy(row_text("r2") ~= "" and vim.fn.getbufline(bufnr(), 1)[1]:find("r2", 1, true))

    press("<Right>")
    assert.truthy(last_message():find("Cannot switch pages while a bulk fetch", 1, true))
    press("R")
    assert.truthy(last_message():find("Cannot switch pages while a bulk fetch", 1, true))
    assert.is_nil(scan.land, "no scan started")

    release("fetch /fake/r2", true)
    wait_for(function()
      return waiting["fetch /fake/r1"] ~= nil
    end, "r1 to start")
    release("fetch /fake/r1", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")

    press("<Right>")
    assert.is_function(scan.land, "the guard is the batch's: over, and the page switches")
  end)

  it(
    "no batch starts while a page is loading, and none after a question asked meanwhile",
    function()
      actions.fetch = fake("fetch")
      local answers = {}
      require("ui.kit").confirm = function(o)
        answers[#answers + 1] = o.on_answer
      end
      local scan = show_with_pages({ record("r1") })

      press("<Right>")
      press("gf")
      assert.truthy(last_message():find("while a page is loading", 1, true), last_message())
      assert.equals(0, #answers, "refused before the question")
      assert.is_nil(state.bulk_verb())

      scan.land({ record("r9") }, {})
      wait_for(function()
        return row_text("r9") ~= ""
      end, "page two")
      press("gf")
      press("R")
      answers[1](true)
      assert.truthy(last_message():find("while a page is loading", 1, true), last_message())
      assert.same({}, calls, "a yes answered during a load starts nothing")
      assert.is_nil(state.bulk_verb())
    end
  )

  it("the yes runs on the repositories asked about, whatever a scan put there since", function()
    actions.fetch = fake("fetch")
    local answer
    require("ui.kit").confirm = function(o)
      answer = o.on_answer
    end
    local scan = show_with_pages({ record("r1"), record("r2") })

    press("gf")
    press("R")
    scan.land({ record("other"), record("another") }, {})
    wait_for(function()
      return row_text("other") ~= ""
    end, "the rescan to land")
    answer(true)

    assert.same({ "fetch /fake/r1" }, calls)
    release("fetch /fake/r1", true)
    wait_for(function()
      return waiting["fetch /fake/r2"] ~= nil
    end, "r2 to start")
    release("fetch /fake/r2", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")
    assert.same({ "fetch /fake/r1", "fetch /fake/r2" }, calls)
  end)

  it("gP's yes runs on the repositories asked about too", function()
    actions.pull = fake("pull")
    local answer, choices
    require("ui.kit").confirm = function(o)
      answer, choices = o.on_answer, o.choices
    end
    local behind = record("r1")
    behind.behind = 1
    local scan = show_with_pages({ behind, record("r2") })

    press("gP")
    press("R")
    scan.land({ record("other"), record("another") }, {})
    wait_for(function()
      return row_text("other") ~= ""
    end, "the rescan to land")
    answer(choices[1])

    assert.same({ "pull /fake/r1" }, calls)
    release("pull /fake/r1", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")
  end)

  it("gf runs dashboard.fetch_jobs fetches at once, in row order, and settles every row", function()
    require("gitsuite.config").setup({ dashboard = { fetch_jobs = 2 } })
    actions.fetch = fake("fetch")
    view.show({ record("r1"), record("r2"), record("r3"), record("r4") }, { output = "buffer" })

    press("gf")
    assert.same({ "fetch /fake/r1", "fetch /fake/r2" }, calls)
    assert.equals("pending", state.phase("/fake/r3"))

    -- r2 finishing first frees a slot for r3 while r1 is still running.
    release("fetch /fake/r2", true)
    wait_for(function()
      return waiting["fetch /fake/r3"] ~= nil
    end, "r3 fetch to start")
    assert.equals("fetching", state.phase("/fake/r1"))
    release("fetch /fake/r1", false)
    wait_for(function()
      return waiting["fetch /fake/r4"] ~= nil
    end, "r4 fetch to start")
    assert.truthy(view.summary({}):find("fetch 2/4", 1, true), view.summary({}))
    release("fetch /fake/r3", true)
    release("fetch /fake/r4", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")

    assert.equals(2, max_total, "never more than fetch_jobs at once")
    assert.equals(1, max_same_repo)
    local joined = table.concat(messages, "\n")
    assert.truthy(joined:find("fetch: 1 of 4 failed", 1, true), joined)
  end)

  ---The layout `git worktree add` leaves -- a clone `main`, two worktrees of it and an unrelated
  ---clone `solo` -- written by hand: no git process. `rec(name)` is the dashboard record of one.
  local function worktree_layout()
    local base = vim.fn.tempname() .. "-gitsuite-wt"
    vim.fn.mkdir(base .. "/main/.git", "p")
    for _, wt in ipairs({ "wt1", "wt2" }) do
      local gitdir = base .. "/main/.git/worktrees/" .. wt
      vim.fn.mkdir(gitdir, "p")
      vim.fn.writefile({ "../.." }, gitdir .. "/commondir")
      vim.fn.mkdir(base .. "/" .. wt, "p")
      vim.fn.writefile({ "gitdir: " .. gitdir }, base .. "/" .. wt .. "/.git")
    end
    vim.fn.mkdir(base .. "/solo/.git", "p")
    return base,
      function(name)
        local r = record(name)
        r.path = base .. "/" .. name
        return r
      end
  end

  it("fetch on open fetches a clone and its worktrees once as well", function()
    local base, rec = worktree_layout()
    actions.fetch = fake("fetch")
    view.show({ rec("wt1"), rec("main"), rec("wt2") }, { output = "buffer" })
    local feeder = view.fetch_pipeline()
    assert.is_not_nil(feeder)
    for _, name in ipairs({ "wt1", "main", "wt2" }) do
      feeder.push({ path = base .. "/" .. name, name = name })
    end
    feeder.close()
    wait_for(function()
      return waiting["fetch " .. base .. "/wt1"] ~= nil
    end, "the first row fetching")
    release("fetch " .. base .. "/wt1", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "the queue to end")
    assert.same({ "fetch " .. base .. "/wt1" }, calls, "one fetch for the three rows")
    vim.fn.delete(base, "rf")
  end)

  it(
    "gf fetches a clone and its two worktrees once and says where the others were fetched",
    function()
      local base, rec = worktree_layout()
      require("gitsuite.config").setup({ dashboard = { fetch_jobs = 4 } })
      actions.fetch = fake("fetch")
      view.show({ rec("main"), rec("wt1"), rec("wt2"), rec("solo") }, { output = "buffer" })

      press("gf")
      assert.same(
        { "fetch " .. base .. "/main", "fetch " .. base .. "/solo" },
        calls,
        "the two worktrees wait for the clone's fetch instead of fetching the remote again"
      )
      release("fetch " .. base .. "/main", true)
      release("fetch " .. base .. "/solo", true)
      wait_for(function()
        return state.bulk_verb() == nil
      end, "bulk finished")

      assert.equals(2, #calls, "two git fetches for four rows")
      local joined = table.concat(messages, "\n")
      assert.truthy(joined:find("fetch: 4 repositories done", 1, true), joined)
      assert.truthy(joined:find("Skipped:", 1, true), joined)
      assert.truthy(joined:find("wt1: fetched with main", 1, true), joined)
      assert.truthy(joined:find("wt2: fetched with main", 1, true), joined)
      vim.fn.delete(base, "rf")
    end
  )

  it(
    "with fetch_precheck, gf fetches only what GitHub reports moved and says how many it saved",
    function()
      require("gitsuite.config").setup({ dashboard = { fetch_jobs = 2, fetch_precheck = "github" } })
      actions.fetch = fake("fetch")
      local precheck = require("gitsuite.features.dashboard.precheck")
      local orig =
        { local_state = precheck.local_state, token = precheck.token, request = precheck.request }
      local OID = string.rep("a", 40)
      precheck.local_state = function(dir)
        local name = vim.fn.fnamemodify(dir, ":t")
        return { slug = "me/" .. name, owner = "me", name = name, branch = "main", oid = OID }
      end
      precheck.token = function()
        return "tkn", "gh"
      end
      local release_answer
      precheck.request = function(_, _, cb)
        -- r1 and r3 unchanged, r2 moved.
        release_answer = function()
          cb({
            status = 200,
            data = {
              data = {
                r1 = { defaultBranchRef = { name = "main", target = { oid = OID } } },
                r2 = {
                  defaultBranchRef = { name = "main", target = { oid = string.rep("b", 40) } },
                },
                r3 = { defaultBranchRef = { name = "main", target = { oid = OID } } },
              },
            },
          }, nil)
        end
      end

      local ok, err = pcall(function()
        view.show({ record("r1"), record("r2"), record("r3") }, { output = "buffer" })
        press("gf")
        wait_for(function()
          return release_answer ~= nil
        end, "the GitHub query")
        assert.same({}, calls, "no fetch before GitHub answered")
        release_answer()
        wait_for(function()
          return waiting["fetch /fake/r2"] ~= nil
        end, "r2 fetching")
        wait_for(function()
          return row_text("r1"):find("up to date (precheck)", 1, true) ~= nil
        end, "r1 shown as up to date by the precheck")
        release("fetch /fake/r2", true)
        wait_for(function()
          return state.bulk_verb() == nil
        end, "bulk finished")
        assert.same({ "fetch /fake/r2" }, calls)
        local joined = table.concat(messages, "\n")
        assert.truthy(joined:find("GitHub precheck: 2 of 3 fetches saved", 1, true), joined)
      end)
      precheck.local_state, precheck.token, precheck.request =
        orig.local_state, orig.token, orig.request
      if not ok then error(err, 0) end
    end
  )

  it(
    "gS syncs every repository, dashboard.fetch_jobs at once, and lists the one that failed",
    function()
      require("gitsuite.config").setup({ dashboard = { fetch_jobs = 2 } })
      actions.sync = fake("sync")
      -- Nothing is marked here: all four are synced.
      view.show({ record("r1"), record("r2"), record("r3"), record("r4") }, { output = "buffer" })

      press("gS")
      assert.same({ "sync /fake/r1", "sync /fake/r2" }, calls)
      assert.equals("pending", state.phase("/fake/r3"))
      assert.equals("sync", state.bulk_verb())

      release("sync /fake/r2", true)
      wait_for(function()
        return waiting["sync /fake/r3"] ~= nil
      end, "r3 sync to start")
      release("sync /fake/r1", false)
      wait_for(function()
        return waiting["sync /fake/r4"] ~= nil
      end, "r4 sync to start")
      release("sync /fake/r3", true)
      release("sync /fake/r4", true)
      wait_for(function()
        return state.bulk_verb() == nil
      end, "bulk finished")

      assert.equals(2, max_total, "never more than fetch_jobs at once")
      assert.equals(1, max_same_repo)
      local joined = table.concat(messages, "\n")
      assert.truthy(joined:find("sync: 1 of 4 failed", 1, true), joined)
      assert.truthy(joined:find("r1: sync exploded", 1, true), joined)
    end
  )

  it("gS ends with a summary: per repository what happened, unchanged ones counted", function()
    require("gitsuite.config").setup({ dashboard = { fetch_jobs = 4 } })
    -- What each fake sync reports; r2 and r5 are level and must only be counted.
    local outcome = {
      r1 = { true, nil, "pulled 3 commits" },
      r2 = { true },
      r3 = { false, "diverged: 1 ahead, 2 behind - neither pulled nor pushed" },
      r4 = { true, nil, nil, "no upstream or detached HEAD" },
      r5 = { true },
      r6 = { true, nil, "pushed 1 commit" },
    }
    actions.sync = function(path, on_done)
      local o = outcome[vim.fn.fnamemodify(path, ":t")]
      -- Finishing in reverse order must not reorder the summary.
      vim.defer_fn(function()
        on_done(o[1], o[2], o[3], o[4])
      end, path:find("r1", 1, true) and 60 or 5)
    end
    local list = {}
    for i = 1, 6 do
      list[i] = record("r" .. i)
    end
    view.show(list, { output = "buffer" })

    press("gS")
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")

    local msg = last_message()
    assert.truthy(msg:find("sync: 1 of 6 failed, 2 changed, 1 skipped, 2 unchanged", 1, true), msg)
    local want = table.concat({
      "Failed:",
      "  r3: diverged: 1 ahead, 2 behind - neither pulled nor pushed",
      "Changed:",
      "  r1: pulled 3 commits",
      "  r6: pushed 1 commit",
      "Skipped:",
      "  r4: no upstream or detached HEAD",
    }, "\n")
    assert.truthy(msg:find(want, 1, true), msg)
    assert.is_nil(msg:find("r2", 1, true), "unchanged repositories are only counted")
    assert.is_nil(msg:find("r5", 1, true), "unchanged repositories are only counted")
  end)

  it("gS asks before it starts, and an answer of no starts nothing", function()
    actions.sync = fake("sync")
    local question
    require("ui.kit").confirm = function(o)
      question = o.question
      o.on_answer(false)
    end
    view.show({ record("r1"), record("r2") }, { output = "buffer" })

    press("gS")
    assert.truthy(question and question:find("Sync 2 repositories", 1, true), question)
    assert.same({}, calls)
    assert.is_nil(state.bulk_verb())
  end)

  it("gS and gu add what the last fetch showed: pending counts and the diverged", function()
    actions.sync, actions.update = fake("sync"), fake("update")
    local question
    require("ui.kit").confirm = function(o)
      question = o.question
      o.on_answer(false)
    end
    local level, behind, ahead, diverged = record("r1"), record("r2"), record("r3"), record("r4")
    behind.behind = 2
    ahead.ahead = 1
    diverged.ahead, diverged.behind = 1, 1
    view.show({ level, behind, ahead, diverged }, { output = "buffer" })

    press("gS")
    assert.truthy(question:find("Sync 4 repositories", 1, true), question)
    assert.truthy(
      question:find("As of the last fetch: 1 to pull, 1 to push, 1 diverged", 1, true),
      question
    )
    press("gu")
    assert.truthy(question:find("Update 4 repositories", 1, true), question)
    assert.truthy(question:find("As of the last fetch: 1 to pull, 1 diverged", 1, true), question)
    assert.is_nil(question:find("to push", 1, true), "update never pushes")
    assert.is_nil(
      question:find("left alone", 1, true),
      "a diverged repository is reported, not skipped"
    )
    assert.truthy(question:find("1 diverged, reported as failed", 1, true), question)
  end)

  it("gS adds no summary line when nothing is known to be pending", function()
    actions.sync = fake("sync")
    local question
    require("ui.kit").confirm = function(o)
      question = o.question
      o.on_answer(false)
    end
    view.show({ record("r1"), record("r2") }, { output = "buffer" })

    press("gS")
    assert.equals("Sync 2 repositories in this dashboard?", question)
  end)

  it("gs syncs only the repositories the status shows ahead or behind", function()
    require("gitsuite.config").setup({ dashboard = { fetch_jobs = 4 } })
    actions.sync = fake("sync")
    local question
    require("ui.kit").confirm = function(o)
      question = o.question
      o.on_answer(o.choices[1])
    end
    local level, behind, ahead, diverged = record("r1"), record("r2"), record("r3"), record("r4")
    behind.behind = 2
    ahead.ahead = 1
    diverged.ahead, diverged.behind = 1, 1
    view.show({ level, behind, ahead, diverged }, { output = "buffer" })

    press("gs")
    assert.truthy(question:find("Sync 2 repositories with something to sync", 1, true), question)
    assert.truthy(question:match("r4%s+main%s+1%s+1%s+diverged"), question)
    assert.same({ "sync /fake/r2", "sync /fake/r3" }, calls)
    assert.is_nil(state.phase("/fake/r1"), "a level repository is not part of the batch")
    assert.is_nil(state.phase("/fake/r4"), "a diverged repository is not part of the batch")

    release("sync /fake/r2", true)
    release("sync /fake/r3", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")
    assert.same({ "sync /fake/r2", "sync /fake/r3" }, calls)
  end)

  it("gs offers only pull and only push next to sync, each acting on its own subset", function()
    actions.pull = fake("pull")
    actions.push = fake("push")
    local offered
    local pick
    require("ui.kit").confirm = function(o)
      offered = o.choices
      o.on_answer(o.choices[pick])
    end
    local behind, ahead = record("r1"), record("r2")
    behind.behind = 2
    ahead.ahead = 1
    view.show({ behind, ahead }, { output = "buffer" })

    pick = 2
    press("gs")
    assert.same({ "Sync (2)", "Only pull (1)", "Only push (1)" }, offered)
    assert.same({ "pull /fake/r1" }, calls)
    release("pull /fake/r1", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "pull batch finished")

    pick = 3
    press("gs")
    assert.same({ "pull /fake/r1", "push /fake/r2" }, calls)
    release("push /fake/r2", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "push batch finished")
  end)

  it("gs cancelled runs nothing", function()
    actions.sync = fake("sync")
    require("ui.kit").confirm = function(o)
      o.on_answer(nil)
    end
    local r1 = record("r1")
    r1.behind = 1
    view.show({ r1 }, { output = "buffer" })
    press("gs")
    assert.same({}, calls)
  end)

  it("gs with nothing ahead or behind says so and asks nothing", function()
    actions.sync = fake("sync")
    local asked = false
    require("ui.kit").confirm = function(o)
      asked = true
      o.on_answer(true)
    end
    view.show({ record("r1"), record("r2") }, { output = "buffer" })

    press("gs")
    assert.is_false(asked)
    assert.same({}, calls)
    assert.is_nil(state.bulk_verb())
    assert.truthy(last_message():find("Nothing to sync", 1, true), last_message())
  end)

  it("gs acts on the repositories the question named, not on a later state", function()
    actions.sync = fake("sync")
    local answer
    local sync_label
    require("ui.kit").confirm = function(o)
      answer = o.on_answer
      sync_label = o.choices[1]
    end
    local r1, r2 = record("r1"), record("r2")
    r1.behind = 1
    view.show({ r1, r2 }, { output = "buffer" })

    press("gs")
    r2.ahead = 3 -- changes while the question is open
    answer(sync_label)
    assert.same({ "sync /fake/r1" }, calls)
  end)

  -- GS: gitsuite.nvim/git-dashboard-gf-waehrend-eines-laufenden-batches-fragt-erst
  -- -- a second whole-page action during a batch is refused at once, without
  -- first asking a question whose yes could only be refused.
  it("a second gf / gP during a batch is refused without asking first", function()
    actions.fetch = fake("fetch")
    view.show({ record("r1"), record("r2") }, { output = "buffer" })
    press("gf")
    assert.equals("fetch", state.bulk_verb())

    local questions = {}
    require("ui.kit").confirm = function(o)
      questions[#questions + 1] = o.question
      o.on_answer(true)
    end
    press("gf")
    assert.same({}, questions)
    assert.equals("A bulk fetch is already running", last_message())
    press("gP")
    assert.same({}, questions)
    assert.equals("A bulk fetch is already running", last_message())
    assert.same({ "fetch /fake/r1" }, calls, "no second batch started")

    release("fetch /fake/r1", true)
    wait_for(function()
      return waiting["fetch /fake/r2"] ~= nil
    end, "r2 fetching")
    release("fetch /fake/r2", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")
    press("gf")
    assert.same({ "Fetch 2 repositories in this dashboard?" }, questions, "asks again once through")
  end)

  it("gS has a description, which is what the ? help lists", function()
    view.show({ record("r1") }, { output = "buffer" })
    local desc
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "n")) do
      if m.lhs == "gS" then desc = m.desc end
    end
    assert.truthy(desc and desc:find("Sync every repository", 1, true), tostring(desc))
  end)

  it(
    "gp asks with a table of commits to push, leaves a diverged repository out and names it",
    function()
      actions.push = fake("push")
      local question
      require("ui.kit").confirm = function(o)
        question = o.question
        o.on_answer(true)
      end
      local level, ahead, ahead3, diverged = record("r1"), record("r2"), record("r3"), record("r4")
      ahead.ahead = 1
      ahead3.ahead = 3
      diverged.ahead, diverged.behind = 2, 5
      view.show({ level, ahead, ahead3, diverged }, { output = "buffer" })

      press("gp")
      assert.truthy(question:find("Push 2 repositories (4 commits)?", 1, true), question)
      assert.truthy(question:match("r3%s+main%s+%-%s+3"), question)
      assert.truthy(question:match("TOTAL%s+0%s+4"), question)
      assert.truthy(question:match("r4%s+main%s+5%s+2%s+diverged"), question)
      assert.is_nil(question:match("r1%s+main"), "a level repository is not listed")
      -- Pushes run one at a time: r3 starts once r2 is done, r1 and r4 never do.
      assert.same({ "push /fake/r2" }, calls)
      release("push /fake/r2", true)
      wait_for(function()
        return #calls == 2
      end, "second push")
      assert.same({ "push /fake/r2", "push /fake/r3" }, calls)
      release("push /fake/r3", true)
      wait_for(function()
        return state.bulk_verb() == nil
      end, "bulk finished")
    end
  )

  it("gp with nothing ahead starts nothing and does not ask", function()
    actions.push = fake("push")
    local asked = false
    require("ui.kit").confirm = function()
      asked = true
    end
    view.show({ record("r1"), record("r2") }, { output = "buffer" })

    press("gp")
    assert.is_false(asked)
    assert.same({}, calls)
    assert.truthy(last_message():find("Nothing to push", 1, true), last_message())
  end)

  it("push stays one at a time whatever fetch_jobs says", function()
    require("gitsuite.config").setup({ dashboard = { fetch_jobs = 4 } })
    actions.push = fake("push")
    local rows = { record("r1"), record("r2"), record("r3") }
    for _, r in ipairs(rows) do
      r.ahead = 1
    end
    view.show(rows, { output = "buffer" })

    press("gp")
    wait_for(function()
      return #calls > 0
    end, "first push")
    assert.equals(1, #calls)
    assert.equals(1, max_total)
    for _, key in ipairs(vim.tbl_keys(waiting)) do
      release(key, true)
    end
    wait_for(function()
      return #calls == 2
    end, "second push")
    for _, key in ipairs(vim.tbl_keys(waiting)) do
      release(key, true)
    end
    wait_for(function()
      return #calls == 3
    end, "third push")
    for _, key in ipairs(vim.tbl_keys(waiting)) do
      release(key, true)
    end
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")
    assert.equals(1, max_total)
  end)

  -- Fetch on open belongs to the table it fills: closing the dashboard cancels it.
  it("closing the dashboard cancels fetch on open: nothing further starts, no summary", function()
    actions.fetch = fake("fetch")
    view.show({ record("r1"), record("r2") }, { output = "buffer" })
    local feeder = view.fetch_pipeline()
    assert.is_not_nil(feeder)
    feeder.push({ path = "/fake/r1", name = "r1" })
    feeder.push({ path = "/fake/r2", name = "r2" })
    feeder.close()
    wait_for(function()
      return waiting["fetch /fake/r1"] ~= nil
    end, "r1 fetching")

    vim.api.nvim_buf_delete(bufnr(), { force = true })
    release("fetch /fake/r1", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "the queue to end")
    assert.same({ "fetch /fake/r1" }, calls, "r2 never started")
    assert.is_nil(last_message():find("fetch", 1, true), "no result summary: " .. last_message())
  end)

  it("q in a split dashboard cancels fetch on open just the same", function()
    actions.fetch = fake("fetch")
    view.show({ record("r1"), record("r2") }, { output = "split" })
    local split = vim.api.nvim_get_current_win()
    local feeder = view.fetch_pipeline()
    assert.is_not_nil(feeder)
    feeder.push({ path = "/fake/r1", name = "r1" })
    feeder.push({ path = "/fake/r2", name = "r2" })
    feeder.close()
    wait_for(function()
      return waiting["fetch /fake/r1"] ~= nil
    end, "r1 fetching")

    vim.api.nvim_feedkeys("q", "mx", false)
    if vim.fn.reg_recording() ~= "" then vim.cmd("normal! q") end
    local open = vim.api.nvim_win_is_valid(split)
    if open then vim.api.nvim_win_close(split, true) end
    release("fetch /fake/r1", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "the queue to end")
    assert.is_false(open, "q closed the split")
    assert.same({ "fetch /fake/r1" }, calls, "r2 never started")
    assert.is_nil(last_message():find("fetch", 1, true), "no result summary: " .. last_message())
  end)

  -- GS: gitsuite.nvim/dashboard-zweiter-lauf-haengt -- close the dashboard while
  -- a batch still runs, open it again (a fresh scan, a fresh buffer): the new
  -- dashboard takes the running batch over instead of starting a second one,
  -- and every one of its rows settles once that batch is through.
  it("a dashboard reopened mid-batch follows the running batch and settles every row", function()
    actions.fetch = fake("fetch", 30)
    view.show({ record("r1"), record("r2"), record("r3") }, { output = "buffer" })

    press("gf")
    wait_for(function()
      return state.phase("/fake/r1") == "done"
    end, "r1 done")

    -- Closing the popup wipes its buffer; reopening scans again into a new one.
    vim.api.nvim_buf_delete(bufnr(), { force = true })
    view.show({ record("r1"), record("r2"), record("r3") }, { output = "buffer" })
    assert.truthy(row_text("r3"):find("fetch queued", 1, true), row_text("r3"))

    -- No second batch on top of the running one.
    press("gf")
    assert.truthy(last_message():find("already running", 1, true), last_message())

    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")
    assert.same({ "fetch /fake/r1", "fetch /fake/r2", "fetch /fake/r3" }, calls)
    for _, name in ipairs({ "r1", "r2", "r3" }) do
      local row = row_text(name)
      assert.is_nil(row:find("queued", 1, true), row)
      assert.is_nil(row:find("fetch...", 1, true), row)
      assert.truthy(row:find("clean", 1, true), row)
    end
  end)

  -- The reopened dashboard's own scan runs alongside the batch: a repository it
  -- read before the batch's fetch of it landed carries the state from before
  -- that fetch. The batch's re-read of it is newer and must win, or the row
  -- shows "nothing behind" for good although the fetch just found new commits.
  it("a dashboard reopened mid-batch keeps the re-reads its own scan raced", function()
    actions.fetch = fake("fetch")
    -- After the fetch the remote has moved on: every re-read is two behind.
    require("gitsuite.features.dashboard.status").dashboard_one = function(path, on_done)
      local r = record(vim.fn.fnamemodify(path, ":t"))
      r.behind = 2
      on_done(r)
    end
    -- The view binds `dashboard_one` when it is loaded.
    package.loaded["gitsuite.features.dashboard.view"] = nil
    view = require("gitsuite.features.dashboard.view")
    view.show({ record("r1"), record("r2") }, { output = "buffer" })
    press("gf")
    vim.api.nvim_buf_delete(bufnr(), { force = true })

    -- `:Git dashboard` again: its scan is in flight while r1's fetch lands.
    local scanned
    require("gitsuite.features.dashboard.status").scan = function(_, on_done)
      scanned = on_done
    end
    require("gitsuite.features.dashboard").show(nil, "buffer")
    assert.is_not_nil(scanned, "the reopened dashboard scans")
    -- The scan read both repositories before the fetch moved anything.
    local scan_result = { record("r1"), record("r2") }
    release("fetch /fake/r1", true)
    wait_for(function()
      return state.phase("/fake/r1") == "done" and waiting["fetch /fake/r2"] ~= nil
    end, "r1 done")
    scanned(scan_result, {})
    assert.truthy(row_text("r1"):find("↓2", 1, true), row_text("r1"))

    release("fetch /fake/r2", true)
    wait_for(function()
      return state.bulk_verb() == nil
    end, "bulk finished")
    for _, name in ipairs({ "r1", "r2" }) do
      assert.truthy(row_text(name):find("↓2", 1, true), row_text(name))
    end
  end)

  local function line_of(name)
    for i, l in ipairs(vim.api.nvim_buf_get_lines(bufnr(), 0, -1, false)) do
      if l:find(name, 1, true) then return i end
    end
    error("no row for " .. name)
  end

  -- GS: gitsuite.nvim/dashboard-zeilenaktions-spinner-per-index-statt-per-pfad-fal
  -- -- a row action's spinner belongs to its repository, not to its row: a
  -- dashboard opened again (fresh scan, discovery order) while the action runs
  -- shows it on that repository and lets every other row run its own action.
  it("a row action's spinner follows its repository into a reopened dashboard", function()
    actions.pull = fake("pull")
    view.show({ record("rc"), record("ra"), record("rb") }, { output = "buffer" })
    press("s") -- by name: ra, rb, rc
    press("P", line_of("rc"))
    assert.same({ "pull /fake/rc" }, calls)

    vim.api.nvim_buf_delete(bufnr(), { force = true })
    view.show({ record("rc"), record("ra"), record("rb") }, { output = "buffer" })
    assert.truthy(row_text("rc"):find("pull...", 1, true), row_text("rc"))
    assert.is_nil(row_text("rb"):find("pull...", 1, true), row_text("rb"))

    press("P", line_of("rb"))
    assert.same({ "pull /fake/rc", "pull /fake/rb" }, calls)

    release("pull /fake/rc", true)
    release("pull /fake/rb", true)
    wait_for(function()
      return state.holder("/fake/rc") == nil and state.holder("/fake/rb") == nil
    end, "both pulls finished")
    for _, name in ipairs({ "ra", "rb", "rc" }) do
      assert.is_nil(row_text(name):find("pull...", 1, true), row_text(name))
    end
  end)

  -- Same task: after a page switch the rows on screen were a copy of the page's
  -- scan, so a re-read and a re-sort changed only the copy and `reopen()` (back
  -- from a README) showed the stale, unsorted scan.
  it("reopen after a page switch shows the re-read and sorted rows", function()
    require("gitsuite.features.dashboard.status").dashboard_one = function(path, on_done)
      local r = record(vim.fn.fnamemodify(path, ":t"))
      r.behind = 2
      on_done(r)
    end
    package.loaded["gitsuite.features.dashboard.view"] = nil
    view = require("gitsuite.features.dashboard.view")
    view.show({ record("r1") }, {
      output = "buffer",
      pages = { { name = "one" }, { name = "two" } },
      page_index = 1,
      on_switch_page = function(_, on_done)
        on_done({ record("rc"), record("ra"), record("rb") }, {})
      end,
    })
    press("<Right>")
    wait_for(function()
      return row_text("rc") ~= ""
    end, "page two loaded")
    press("s") -- by name: ra, rb, rc
    press("r", line_of("rb"))
    wait_for(function()
      return row_text("rb"):find("↓2", 1, true) ~= nil
    end, "rb re-read")

    vim.api.nvim_buf_delete(bufnr(), { force = true })
    assert.is_true(view.reopen())
    assert.equals(1, line_of("ra"))
    assert.equals(3, line_of("rc"))
    assert.truthy(row_text("rb"):find("↓2", 1, true), row_text("rb"))
  end)

  ---Re-reads held back until `go(path)`, each returning the repository with ↓7.
  local function held_rereads()
    local held = {}
    require("gitsuite.features.dashboard.status").dashboard_one = function(path, on_done)
      held[path] = function()
        local r = record(vim.fn.fnamemodify(path, ":t"))
        r.behind = 7
        on_done(r)
      end
    end
    package.loaded["gitsuite.features.dashboard.view"] = nil
    view = require("gitsuite.features.dashboard.view")
    return held
  end

  -- Review of gitsuite.nvim@d003a9a: the re-read after a row action was
  -- stored at the row index the repository had when the action settled. `s`
  -- (allowed then) moved another repository to that index meanwhile, and the
  -- re-read replaced it: one repository twice, the other gone.
  it("a row action's re-read lands on its repository after a re-sort", function()
    local held = held_rereads()
    actions.pull = fake("pull")
    view.show({ record("rc"), record("ra"), record("rb") }, { output = "buffer" })
    press("P", line_of("rc"))
    release("pull /fake/rc", true)
    wait_for(function()
      return held["/fake/rc"] ~= nil
    end, "rc re-read started")

    press("s") -- by name: ra, rb, rc
    held["/fake/rc"]()
    wait_for(function()
      return row_text("rc"):find("↓7", 1, true) ~= nil
    end, "rc re-read stored")
    assert.equals(1, line_of("ra"))
    assert.equals(2, line_of("rb"))
    assert.equals(3, line_of("rc"))
  end)

  -- Same review: a page reload while that re-read was in flight put the old
  -- page's repository over the new page's row at the same index.
  it("a row action's re-read does not land on another page", function()
    local held = held_rereads()
    actions.pull = fake("pull")
    view.show({ record("r1") }, {
      output = "buffer",
      pages = { { name = "one" }, { name = "two" } },
      page_index = 1,
      on_switch_page = function(_, on_done)
        on_done({ record("rc"), record("ra") }, {})
      end,
    })
    press("P", line_of("r1"))
    release("pull /fake/r1", true)
    wait_for(function()
      return held["/fake/r1"] ~= nil
    end, "r1 re-read started")

    press("<Right>")
    wait_for(function()
      return row_text("rc") ~= ""
    end, "page two loaded")
    held["/fake/r1"]()
    vim.wait(50)
    assert.equals("", row_text("r1"))
    assert.equals(1, line_of("rc"))
    assert.equals(2, line_of("ra"))
  end)

  -- GS: gitsuite.nvim/dashboard-sortierung-zurueck-auf-fundreihenfolge-zeigt-wiede
  -- -- the discovery-order snapshot held copies of the scanned records, so `s`
  -- cycling back to discovery order put the scan's stale state back over every
  -- row re-read since.
  it("cycling the sort back to discovery order keeps a row's re-read", function()
    local held = held_rereads()
    view.show({ record("rc"), record("ra"), record("rb") }, { output = "buffer" })
    press("r", line_of("rb"))
    held["/fake/rb"]()
    wait_for(function()
      return row_text("rb"):find("↓7", 1, true) ~= nil
    end, "rb re-read stored")

    for _ = 1, 4 do
      press("s") -- name, state, age, back to discovery
    end
    assert.equals(1, line_of("rc"))
    assert.equals(2, line_of("ra"))
    assert.equals(3, line_of("rb"))
    assert.truthy(row_text("rb"):find("↓7", 1, true), row_text("rb"))
  end)

  -- GS: gitsuite.nvim/git-dashboard-float-wird-nicht-breiter-wenn-state-sync-spalt
  -- -- the popup kept the width it opened with while a batch widened the
  -- table ("⟳ fetch...", a SYNC column) and the title ("fetch 1/3"): LAST
  -- COMMIT was cut off on the right, the title on the left.
  it("the popup grows and shrinks with the table and the title during a batch", function()
    actions.fetch = fake("fetch")
    local behind = {}
    require("gitsuite.features.dashboard.status").dashboard_one = function(path, on_done)
      local r = record(vim.fn.fnamemodify(path, ":t"))
      if behind[path] then
        r.behind, r.state = behind[path], "behind"
      end
      on_done(r)
    end
    package.loaded["gitsuite.features.dashboard.view"] = nil
    view = require("gitsuite.features.dashboard.view")
    view.show({ record("r1"), record("r2"), record("r3") }, { output = "popup" })
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_win_get_buf(win)
    -- The float is closed whatever the outcome: a leftover one with
    -- 'winfixbuf' breaks every later case of this file.
    local ok, err = pcall(function()
      assert.equals("gitsuite-dashboard", vim.bo[buf].filetype)
      local function row_of(name)
        for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
          if l:find(name, 1, true) then return l end
        end
        return ""
      end

      local function title()
        local t = vim.api.nvim_win_get_config(win).title or ""
        if type(t) == "table" then
          local parts = {}
          for _, chunk in ipairs(t) do
            parts[#parts + 1] = chunk[1]
          end
          t = table.concat(parts)
        end
        return t
      end
      -- Exactly as wide as `make_scratch` would open these lines (+2), or the
      -- title if that is wider -- never cutting either off, never wider.
      local function assert_fits(what)
        local w = 0
        for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
          w = math.max(w, vim.fn.strdisplaywidth(l))
        end
        -- the column header, drawn in the winbar
        w = math.max(w, vim.fn.strdisplaywidth(vim.b[buf].gitsuite_dashboard_header or ""))
        local want = math.max(w + 2, vim.fn.strdisplaywidth(title()))
        assert.equals(want, vim.api.nvim_win_get_config(win).width, what)
      end
      local function press_here(lhs)
        for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
          if m.lhs == lhs then return m.callback() end
        end
        error("no dashboard mapping for " .. lhs)
      end

      assert_fits("at open")
      local open_width = vim.api.nvim_win_get_config(win).width

      press_here("gf")
      assert.truthy(title():find("fetch 0/3", 1, true), title())
      assert_fits("fetch running")
      assert.is_true(vim.api.nvim_win_get_config(win).width > open_width, "grew")

      behind["/fake/r1"] = 12
      release("fetch /fake/r1", true)
      wait_for(function()
        return state.phase("/fake/r1") == "done" and waiting["fetch /fake/r2"] ~= nil
      end, "r1 done, r2 fetching")
      assert.truthy(row_of("r1"):find("↓12", 1, true), row_of("r1"))
      assert_fits("SYNC column")

      release("fetch /fake/r2", true)
      wait_for(function()
        return waiting["fetch /fake/r3"] ~= nil
      end, "r3 fetching")
      release("fetch /fake/r3", true)
      wait_for(function()
        return state.bulk_verb() == nil
      end, "bulk finished")
      assert_fits("settled")
    end)
    pcall(vim.api.nvim_win_close, win, true)
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    if not ok then error(err, 0) end
  end)

  -- Same task: a title wider than the table (a long page name over a single
  -- row) must widen the float to the title, both at open and on every redraw,
  -- instead of being cut off from the left ("<te Dashboard ...").
  it("the popup is as wide as a title that is wider than the table", function()
    local page = "a-page-name-far-wider-than-the-whole-one-row-table-below-it"
    -- Room for the whole title: `_resize_float` clamps to `columns - 4`,
    -- which on the headless default of 80 would cut it short again.
    screen.resize(200)
    view.show({ record("r1") }, {
      output = "popup",
      pages = { { name = page }, { name = "other" } },
      page_index = 1,
      on_switch_page = function(_, on_done)
        on_done({ record("r1") }, {})
      end,
    })
    local win = vim.api.nvim_get_current_win()
    local buf = vim.api.nvim_win_get_buf(win)
    local ok, err = pcall(function()
      assert.equals("gitsuite-dashboard", vim.bo[buf].filetype)
      local function title()
        local t = vim.api.nvim_win_get_config(win).title or ""
        if type(t) == "table" then
          local parts = {}
          for _, chunk in ipairs(t) do
            parts[#parts + 1] = chunk[1]
          end
          t = table.concat(parts)
        end
        return t
      end
      local function assert_title_fits(what)
        local t = title()
        assert.truthy(t:find(page, 1, true), what .. ": " .. t)
        local w = 0
        for _, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
          w = math.max(w, vim.fn.strdisplaywidth(l))
        end
        -- the column header, drawn in the winbar
        w = math.max(w, vim.fn.strdisplaywidth(vim.b[buf].gitsuite_dashboard_header or ""))
        assert.is_true(vim.fn.strdisplaywidth(t) > w + 2, what .. ": title not wider than table")
        assert.equals(vim.fn.strdisplaywidth(t), vim.api.nvim_win_get_config(win).width, what)
        assert.is_nil(t:find("^<"), what .. ": " .. t)
      end
      local function press_here(lhs)
        for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
          if m.lhs == lhs then return m.callback() end
        end
        error("no dashboard mapping for " .. lhs)
      end

      assert_title_fits("at open")
      vim.api.nvim_win_set_cursor(win, { 1, 0 })
      press_here("m")
      assert.truthy(title():find("1 marked", 1, true), title())
      assert_title_fits("after a mark")
    end)
    pcall(vim.api.nvim_win_close, win, true)
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
    screen.restore()
    if not ok then error(err, 0) end
  end)
end)

-- GS: gitsuite.nvim/git-dashboard-startablauf-optimieren -- the popup used to
-- open only once every repository had been read; now it opens first and
-- fills in as each one resolves.
describe("gitsuite.features.dashboard.view: live popup", function()
  local view

  before_each(function()
    package.loaded["gitsuite.features.dashboard.view"] = nil
    package.loaded["gitsuite.features.dashboard.bulk"] = nil
    package.loaded["gitsuite.features.dashboard.repo_state"] = nil
    view = require("gitsuite.features.dashboard.view")
    require("gitsuite.features.dashboard.repo_state").reset()
  end)

  after_each(function()
    pcall(view.live_abort)
  end)

  ---@param name string
  ---@param overrides table|nil
  local function rec(name, overrides)
    return vim.tbl_extend("force", {
      name = name,
      path = "/fake/" .. name,
      branch = "main",
      ahead = 0,
      behind = 0,
      has_upstream = true,
      dirty = 0,
      state = "clean",
      last_commit = nil,
    }, overrides or {})
  end

  ---The live popup's window, found by its filetype rather than by whatever
  ---happens to be the current window -- the same lookup `show_popup`'s reuse
  ---path has to survive, since nothing here pins the window as "current".
  ---@return integer|nil
  local function dashboard_win()
    for _, win in ipairs(vim.api.nvim_list_wins()) do
      local buf = vim.api.nvim_win_get_buf(win)
      if vim.bo[buf].filetype == "gitsuite-dashboard" then return win end
    end
    return nil
  end

  it("is a no-op for every output mode but popup", function()
    assert.is_false(view.live_begin("buffer"))
    assert.is_false(view.live_begin("split"))
    assert.is_false(view.live_begin("clipboard"))
    assert.is_nil(dashboard_win())
    -- Nowhere to write to, must not raise.
    view.live_discover({ "/fake/r1" })
    view.live_record("/fake/r1", rec("r1"), nil)
  end)

  it(
    "opens before any repository is known, fills in as each one resolves, "
      .. "and show() reuses its window for the final table",
    function()
      assert.is_true(view.live_begin("popup"))
      local winid = dashboard_win()
      assert.is_not_nil(winid, "the live popup opened a window")
      local bufnr = vim.api.nvim_win_get_buf(winid)
      local function text()
        return table.concat(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false), "\n")
      end

      assert.is_nil(text():find("r1", 1, true), "nothing is known yet: " .. text())
      local narrow_width = vim.api.nvim_win_get_config(winid).width

      view.live_discover({ "/fake/r1", "/fake/r2" })
      assert.truthy(text():find("r1", 1, true), text())
      assert.truthy(text():find("r2", 1, true), text())
      assert.truthy(text():find("scanning", 1, true), text())
      -- Sized for the final row count right away (2 rows under the header
      -- in the winbar): nothing still unread can grow the table
      -- lengthwise once it does come back.
      assert.equals(3, vim.api.nvim_win_get_config(winid).height)
      -- Regression: the window used to stay sized for its one-line
      -- "Scanning repositories ..." placeholder forever -- wide enough for
      -- that short line, but not for the table, which goes on growing while
      -- every row stayed clipped to a sliver of the real table.
      local discover_width = vim.api.nvim_win_get_config(winid).width
      assert.is_true(
        discover_width > narrow_width,
        ("table (width %d) must be wider than the placeholder (width %d)"):format(
          discover_width,
          narrow_width
        )
      )
      for _, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
        assert.is_true(
          vim.fn.strdisplaywidth(line) <= discover_width - 2,
          ("line clipped by the window: %q wider than width %d"):format(line, discover_width)
        )
      end

      view.live_record("/fake/r1", rec("r1"), nil)
      assert.is_nil(text():match("r1[^\n]*scanning"), "r1's placeholder is gone: " .. text())
      assert.truthy(text():match("r2[^\n]*scanning"), "r2 is still unresolved: " .. text())

      -- A long branch name on a resolved row must widen the window again --
      -- the row count was fixed at discovery, but no single row's own width
      -- was, since that depends on data read AFTER discovery.
      local long_branch = "claude/" .. ("x"):rep(40)
      view.live_record("/fake/r2", rec("r2", { branch = long_branch }), nil)
      -- `_elide_middle` keeps the head and cuts the middle, so only a short
      -- head prefix is guaranteed to survive verbatim.
      assert.truthy(text():find(long_branch:sub(1, 10), 1, true), text())
      local widened = vim.api.nvim_win_get_config(winid).width
      assert.is_true(
        widened > discover_width,
        ("window (width %d) must widen for the long branch (was %d)"):format(
          widened,
          discover_width
        )
      )
      for _, line in ipairs(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)) do
        assert.is_true(
          vim.fn.strdisplaywidth(line) <= widened - 2,
          ("line clipped by the window: %q wider than width %d"):format(line, widened)
        )
      end

      local win_count = #vim.api.nvim_list_wins()
      view.show({ rec("r1"), rec("r2") }, { output = "popup" })

      assert.equals(winid, dashboard_win(), "the live window is reused, not replaced")
      assert.equals(win_count, #vim.api.nvim_list_wins(), "no second popup was stacked on top")
      assert.is_nil(text():find("scanning", 1, true), "the final table replaced the placeholders")
      assert.truthy(text():find("r1", 1, true), text())

      vim.api.nvim_win_close(winid, true)
    end
  )

  -- Regression: the row keymaps only arrived with the finished table, so a key
  -- pressed while the scan ran fell through to Vim's own command (`P` = put)
  -- and raised "E21: Cannot make changes, 'modifiable' is off".
  it("answers a dashboard key pressed during the scan with a notice, not E21", function()
    local notify_mod = require("gitsuite.util.notify")
    local orig_notify = notify_mod.notify
    local messages = {}
    notify_mod.notify = function(msg)
      messages[#messages + 1] = msg
    end
    package.loaded["gitsuite.features.dashboard.view"] = nil
    view = require("gitsuite.features.dashboard.view")

    local ok, err = pcall(function()
      assert.is_true(view.live_begin("popup"))
      view.live_discover({ "/fake/r1", "/fake/r2" })
      local winid = assert(dashboard_win())
      vim.api.nvim_set_current_win(winid)
      local bufnr = vim.api.nvim_win_get_buf(winid)
      local before = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
      vim.fn.setreg('"', "pasted")

      for _, keys in ipairs({ "P", "p", "x", "gf" }) do
        messages = {}
        -- `normal` (no `!`) goes through the buffer's mappings, like a keypress.
        local pressed, press_err = pcall(vim.cmd, "normal " .. keys)
        assert.is_true(pressed, keys .. ": " .. tostring(press_err))
        assert.equals(1, #messages, keys)
        assert.truthy(messages[1]:find("still loading", 1, true), messages[1])
      end
      assert.same(before, vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
    end)
    notify_mod.notify = orig_notify
    if not ok then error(err, 0) end
  end)
end)

-- GS: gitsuite.nvim/dashboard-kontextmenue -- <RightMouse> on the dashboard
-- opens a menu built from the same ROW_KEYMAPS entries the keys run, acting
-- on the marked set when one exists, otherwise the row under the mouse
-- pointer (not wherever the cursor happened to be).
describe("gitsuite.features.dashboard.view: context menu", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { "lib.nvim.contextmenu", "bind_buffer" },
    { vim.fn, "getmousepos", "mode", "line" },
  })

  local view, state, config
  local captured_get_items

  local function rec(name, overrides)
    return vim.tbl_extend("force", {
      name = name,
      path = "/fake/" .. name,
      branch = "main",
      ahead = 0,
      behind = 0,
      has_upstream = true,
      dirty = 0,
      state = "clean",
      last_commit = nil,
    }, overrides or {})
  end

  local function bufnr()
    return vim.fn.bufnr("gitsuite://dashboard")
  end

  ---Names of every non-heading, non-separator item, in order.
  ---@param items table[]
  local function item_names(items)
    local names = {}
    for _, item in ipairs(items) do
      if not item.__heading and not item.separator then names[#names + 1] = item.name end
    end
    return names
  end

  ---The item named `name`, or nil.
  local function find_item(items, name)
    for _, item in ipairs(items) do
      if item.name == name then return item end
    end
    return nil
  end

  before_each(function()
    captured_get_items = nil
    require("lib.nvim.contextmenu").bind_buffer = function(_, get_items, _opts)
      captured_get_items = get_items
    end

    package.loaded["gitsuite.features.dashboard.view"] = nil
    package.loaded["gitsuite.features.dashboard.bulk"] = nil
    package.loaded["gitsuite.features.dashboard.repo_state"] = nil
    state = require("gitsuite.features.dashboard.repo_state")
    state.reset()
    view = require("gitsuite.features.dashboard.view")
    config = require("gitsuite.config")
    config.setup({})
  end)

  after_each(function()
    state.reset()
    local buf = bufnr()
    if buf ~= -1 then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
    config.setup({})
  end)

  it("binds a get_items provider by default", function()
    view.show({ rec("r1") }, { output = "buffer" })
    assert.is_function(captured_get_items)
  end)

  it("does not bind at all when dashboard.context_menu = false", function()
    config.setup({ dashboard = { context_menu = false } })
    view.show({ rec("r1") }, { output = "buffer" })
    assert.is_nil(captured_get_items)
  end)

  it("a click on a row moves the cursor there and offers that repository's own actions", function()
    view.show({ rec("r1"), rec("r2") }, { output = "buffer" })
    -- Line 2 is r2's row: buffer line N holds record N (see `_mark_rows`).
    vim.fn.getmousepos = function()
      return { winid = vim.api.nvim_get_current_win(), line = 2, column = 1 }
    end
    vim.fn.mode = function()
      return "n"
    end

    local items = captured_get_items()

    assert.equals(2, vim.api.nvim_win_get_cursor(0)[1], "cursor moved to the clicked row")
    local names = item_names(items)
    for _, expected in ipairs({ "Open", "Push", "Pull", "Fetch", "Status", "Mark" }) do
      assert.truthy(
        vim.tbl_contains(names, expected),
        expected .. " missing: " .. vim.inspect(names)
      )
    end
    assert.is_nil(find_item(items, "Clear marks"), "no marks: nothing to clear")
    -- The heading names the target.
    assert.equals("r2", items[1].name)
    assert.truthy(vim.tbl_contains(names, "Fetch all"), "whole-dashboard group is always offered")
  end)

  it("a locked/running repository's row actions name the reason instead of the key hint", function()
    view.show({ rec("r1") }, { output = "buffer" })
    state.begin_bulk("fetch", { "/fake/r1" })
    state.set_phase("/fake/r1", "fetching")

    vim.fn.getmousepos = function()
      return { winid = vim.api.nvim_get_current_win(), line = 1, column = 1 }
    end
    vim.fn.mode = function()
      return "n"
    end

    local items = captured_get_items()
    local fetch_item = find_item(items, "Fetch")
    assert.is_not_nil(fetch_item)
    assert.truthy(fetch_item.rtxt:find("running", 1, true), fetch_item.rtxt)
    assert.is_not_nil(fetch_item.hl, "a busy row's action is visually muted")
  end)

  it("marked repositories: bulk actions only, heading names the count", function()
    view.show({ rec("r1"), rec("r2"), rec("r3") }, { output = "buffer" })
    -- Mark r1 and r2 through the real `m` key, exactly as a user would.
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "n")) do
      if m.lhs == "m" then
        vim.api.nvim_win_set_cursor(0, { 1, 0 })
        m.callback()
        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        m.callback()
      end
    end

    vim.fn.getmousepos = function()
      return { winid = vim.api.nvim_get_current_win(), line = 3, column = 1 }
    end
    vim.fn.mode = function()
      return "n"
    end

    local items = captured_get_items()
    assert.equals("2 marked repositories", items[1].name)
    local names = item_names(items)
    assert.same({
      "Push",
      "Pull",
      "Fetch",
      "Clear marks",
      "Fetch marked",
      "Pull marked…",
      "Push marked",
      "Update marked",
      "Sync pending marked",
      "Sync marked",
      "Export…",
    }, names)
  end)

  it("Clear marks clears them, also while some rows are unmarked", function()
    view.show({ rec("r1"), rec("r2"), rec("r3") }, { output = "buffer" })
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "n")) do
      if m.lhs == "m" then
        vim.api.nvim_win_set_cursor(0, { 2, 0 })
        m.callback()
      end
    end
    local items = captured_get_items()
    assert.equals("1 marked repository", items[1].name)
    find_item(items, "Clear marks").cmd()
    assert.is_nil(find_item(captured_get_items(), "Clear marks"), "no mark is left")
  end)

  it("M marks every row, the first one included, and clears them all again", function()
    view.show({ rec("r1"), rec("r2"), rec("r3") }, { output = "buffer" })
    local function press_mark_all()
      for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "n")) do
        if m.lhs == "M" then m.callback() end
      end
    end
    press_mark_all()
    assert.equals("3 marked repositories", captured_get_items()[1].name)
    press_mark_all()
    assert.is_nil(find_item(captured_get_items(), "Clear marks"), "no mark is left")
  end)

  it("a Visual selection at click time is converted to marks first", function()
    view.show({ rec("r1"), rec("r2"), rec("r3") }, { output = "buffer" })
    vim.fn.mode = function()
      return "v"
    end
    vim.fn.line = function(what)
      return what == "v" and 1 or 2 -- lines 1..2: r1 and r2
    end

    local items = captured_get_items()
    assert.equals("2 marked repositories", items[1].name)

    -- The marks it produced persist like any other mark: a later click in
    -- Normal mode still sees them, regardless of where it lands.
    vim.fn.mode = function()
      return "n"
    end
    vim.fn.getmousepos = function()
      return { winid = vim.api.nvim_get_current_win(), line = 3, column = 1 }
    end
    local later = captured_get_items()
    assert.equals("2 marked repositories", later[1].name)
  end)

  -- GS: gitsuite.nvim/dashboard-menue-repository-im-filetree-zeigen --
  -- "Show in Filetree" (key T) reveals the row's repository in filetree.nvim,
  -- a soft dependency: without it the menu leaves the entry out.
  describe("Show in Filetree (filetree.nvim)", function()
    local saved_loaded, saved_preload

    before_each(function()
      saved_loaded = package.loaded["filetree"]
      saved_preload = package.preload["filetree"]
      vim.fn.getmousepos = function()
        return { winid = vim.api.nvim_get_current_win(), line = 2, column = 1 }
      end
      vim.fn.mode = function()
        return "n"
      end
    end)

    after_each(function()
      package.loaded["filetree"] = saved_loaded
      package.preload["filetree"] = saved_preload
    end)

    ---Installs a fake filetree.nvim whose adapter records every reveal.
    ---@param initialized boolean
    ---@return string[] revealed
    local function fake_filetree(initialized)
      local revealed = {}
      package.loaded["filetree"] = {
        is_initialized = function()
          return initialized
        end,
        adapter = function()
          return {
            open_reveal = function(path)
              revealed[#revealed + 1] = path
              return true
            end,
          }
        end,
      }
      return revealed
    end

    it("is left out without filetree.nvim", function()
      package.loaded["filetree"] = nil
      package.preload["filetree"] = function()
        error("filetree.nvim is not installed")
      end
      view.show({ rec("r1"), rec("r2") }, { output = "buffer" })
      assert.is_nil(find_item(captured_get_items(), "Show in Filetree"))
    end)

    it("is left out while filetree.nvim has not run setup()", function()
      fake_filetree(false)
      view.show({ rec("r1"), rec("r2") }, { output = "buffer" })
      assert.is_nil(find_item(captured_get_items(), "Show in Filetree"))
    end)

    it("with filetree.nvim: reveals the clicked repository's path", function()
      local revealed = fake_filetree(true)
      view.show({ rec("r1"), rec("r2") }, { output = "buffer" })
      local item = find_item(captured_get_items(), "Show in Filetree")
      assert.is_not_nil(item)
      ---@cast item -nil
      assert.equals("T", item.rtxt)
      item.cmd()
      assert.same({ "/fake/r2" }, revealed)
    end)
  end)
end)
