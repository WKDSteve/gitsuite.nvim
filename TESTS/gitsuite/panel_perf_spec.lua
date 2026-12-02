-- TESTS/gitsuite/panel_perf_spec.lua -- the status and log panels stay fast on a large repository
-- (PERFORMANCE.md). Absolute millisecond budgets flake on a loaded runner, so the model checks are
-- RELATIVE, measured in the same process (best of several runs): four times the input may cost at
-- most eleven times the time -- linear work costs about four (a sort a little more), work per
-- element over all elements (PERF-17, O(n^2)) sixteen. The panels themselves must not block the
-- editor while they open on thousands of files or commits (PERF-13): every git call is
-- asynchronous, so the longest pause of the event loop stays short.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
local F = dofile(dir_of_spec .. "git_fixture.lua")

local uv = vim.uv or vim.loop

--- The longest the event loop may stand still while a panel opens. Measured on Windows: 40-240 ms
--- (the first draw of the lines). Reading the whole history or the status synchronously, or
--- drawing every commit at once, takes seconds on these repositories.
local PAUSE_LIMIT_MS = 1000

--- 4x the input may cost at most this many times the time. Linear work measured 4-6x (a sort
--- grows n log n, and bigger tables miss the cache more), 9.8x once on a hosted macOS runner;
--- work per element over all elements is 16x.
local LINEAR_LIMIT = 11

---@param fn fun()
---@param runs integer
---@return number ms best of `runs`
local function best_ms(fn, runs)
  local best = math.huge
  for _ = 1, runs do
    -- A collection started by an earlier run must not land in this one.
    collectgarbage("collect")
    local t0 = uv.hrtime()
    fn()
    best = math.min(best, (uv.hrtime() - t0) / 1e6)
  end
  return best
end

---@param small number ms
---@param large number ms
---@param what string
local function assert_linear(small, large, what)
  -- A floor keeps a sub-millisecond small run from turning timer noise into a ratio.
  local ratio = large / math.max(small, 0.5)
  assert.is_true(
    ratio < LINEAR_LIMIT,
    ("%s: 4x the input took %.1fx the time (%.2f ms -> %.2f ms, limit %dx)"):format(
      what,
      ratio,
      small,
      large,
      LINEAR_LIMIT
    )
  )
end

--- The longest pause of the event loop while `start` runs and until `done()` holds: a 10 ms timer
--- notes the gap between its ticks.
---@param start fun()
---@param done fun(): boolean
---@return number ms
local function longest_pause(start, done)
  local timer = assert(uv.new_timer())
  local last, worst = uv.hrtime(), 0
  timer:start(0, 10, function()
    local now = uv.hrtime()
    worst = math.max(worst, (now - last) / 1e6)
    last = now
  end)
  start()
  local ok = vim.wait(60000, done, 10)
  timer:stop()
  timer:close()
  assert(ok, "the panel did not settle")
  return worst
end

describe("panel performance", function()
  describe("status model", function()
    local model = require("gitsuite.features.ui.panel.model")

    ---@param n integer
    ---@return Lib.Git.StatusMap
    local function status_map(n)
      local map, codes = {}, { " M", "M ", "MM", "??", "A ", " D" }
      for i = 1, n do
        map[("dir%d/file_%05d.lua"):format(i % 50, i)] = { code = codes[i % #codes + 1] }
      end
      return map
    end

    it("sorts and draws its sections in linear time", function()
      local small, large = status_map(8000), status_map(32000)
      local function run(map)
        return function()
          local by = model.entries(map)
          model.render(by, {})
        end
      end
      run(small)()
      assert_linear(best_ms(run(small), 7), best_ms(run(large), 7), "status entries + render")
    end)

    it("finds the targets of a selection over every line in linear time", function()
      local function setup(n)
        local by = model.entries(status_map(n))
        local _, items = model.render(by, {})
        return by, items
      end
      -- Large enough that the small run takes milliseconds, not timer noise.
      local by_s, items_s = setup(20000)
      local by_l, items_l = setup(80000)
      local small = best_ms(function()
        model.targets(items_s, by_s, 1, #items_s)
      end, 5)
      local large = best_ms(function()
        model.targets(items_l, by_l, 1, #items_l)
      end, 5)
      assert_linear(small, large, "status targets of a full selection")
    end)
  end)

  describe("log model", function()
    local model = require("gitsuite.features.ui.log.model")

    --- A history of `n` commits with a merge every 10th commit, newest first.
    ---@param n integer
    ---@return Lib.Git.LogEntry[]
    local function history(n)
      local out = {}
      for i = n, 1, -1 do
        local parents = i > 1 and { "c" .. (i - 1) } or {}
        if i % 10 == 0 and i > 2 then parents[2] = "side" .. i end
        out[#out + 1] = {
          sha = ("c%d"):format(i) .. ("0"):rep(30),
          parents = parents,
          author = "Ann Author",
          email = "a@example.invalid",
          author_time = 1700000000 + i,
          commit_time = 1700000000 + i,
          refs = i == n and { "HEAD -> main", "origin/main" } or {},
          subject = "commit number " .. i .. " with a subject of ordinary length",
          body = "",
        }
      end
      return out
    end

    it("builds the graph and draws the lines in linear time", function()
      local function run(entries)
        return function()
          local state, rows = model.graph_new(), {}
          for i, e in ipairs(entries) do
            rows[i] = { entry = e, graph = model.graph_row(state, e) }
          end
          model.render(rows, {
            width = 120,
            graph = true,
            remotes = { origin = true },
            expanded = {},
            files = {},
            now = 1800000000,
            done = true,
            loading = false,
          })
        end
      end
      local small, large = history(1000), history(4000)
      run(small)()
      assert_linear(best_ms(run(small), 7), best_ms(run(large), 7), "log graph + render")
    end)
  end)

  describe("opening on a large repository", function()
    editor_scope.install()

    local root = F.template_root()

    --- Feed a fast-import stream to a new repository: one process for the whole history.
    ---@param dir string
    ---@param text string
    local function fast_import(dir, text)
      vim.fn.mkdir(dir, "p")
      F.git(dir, "init", "-q", "-b", "main")
      F.append_config(dir, "[core]\n\tautocrlf = false\n")
      local res = vim
        .system({ "git", "-C", dir, "fast-import", "--quiet" }, { stdin = text, text = true })
        :wait()
      assert(res.code == 0, "fast-import failed: " .. tostring(res.stderr))
    end

    ---@param path string
    ---@param text string
    local function write(path, text)
      local f = assert(io.open(path, "wb"))
      f:write(text)
      f:close()
    end

    -- 3 000 changed files: 1 500 tracked and modified, 1 500 untracked. The commit comes from
    -- fast-import and one `reset --hard` writes the work tree: no `git add` hashing 1 500 files.
    local files_repo = root .. "/files"
    local stamp = "t <t@example.invalid> 1700000000 +0000\n"
    local files =
      { ("commit refs/heads/main\nauthor %scommitter %sdata 5\nfiles\n"):format(stamp, stamp) }
    for i = 1, 1500 do
      files[#files + 1] = ("M 644 inline d%02d/t%04d.txt\ndata 4\none\n\n"):format(i % 30, i)
    end
    fast_import(files_repo, table.concat(files))
    F.git(files_repo, "reset", "-q", "--hard")
    for i = 1, 1500 do
      local d = ("%s/d%02d"):format(files_repo, i % 30)
      write(("%s/t%04d.txt"):format(d, i), "two\n")
      write(("%s/u%04d.txt"):format(d, i), "new\n")
    end

    -- 1 000 commits in one fast-import process.
    local log_repo = root .. "/log"
    local stream = {}
    for i = 1, 1000 do
      local who = ("t <t@example.invalid> %d +0000\n"):format(1700000000 + i * 60)
      local msg = "commit " .. i
      stream[#stream + 1] = ("commit refs/heads/main\nmark :%d\nauthor %scommitter %sdata %d\n%s\n"):format(
        i,
        who,
        who,
        #msg,
        msg
      )
      if i > 1 then stream[#stream + 1] = ("from :%d\n"):format(i - 1) end
      local body = "line " .. i .. "\n"
      stream[#stream + 1] = ("M 644 inline f%d.txt\ndata %d\n%s\n"):format(i % 20, #body, body)
    end
    fast_import(log_repo, table.concat(stream))

    after_each(function()
      for _, name in ipairs({ "gitsuite.features.ui.panel", "gitsuite.features.ui.log" }) do
        local mod = package.loaded[name]
        if mod and mod.state() then mod.close() end
      end
    end)

    it("the status panel lists 3 000 changes without blocking the editor", function()
      local panel = require("gitsuite.features.ui.panel")
      local pause = longest_pause(function()
        panel.open(files_repo)
      end, function()
        return panel.state() ~= nil and panel.idle() and #panel.state().items > 3000
      end)
      assert.equals(1500, #panel.state().by.unstaged)
      assert.equals(1500, #panel.state().by.untracked)
      assert.is_true(pause < PAUSE_LIMIT_MS, ("longest pause %.0f ms"):format(pause))
    end)

    it("the log panel reads its first page of 1 000 commits without blocking the editor", function()
      local log = require("gitsuite.features.ui.log")
      local pause = longest_pause(function()
        log.open(log_repo)
      end, function()
        return log.state() ~= nil and log.idle() and #log.state().rows > 0
      end)
      assert.equals(require("gitsuite.features.ui.log.model").PAGE, #log.state().rows)
      assert.is_true(pause < PAUSE_LIMIT_MS, ("longest pause %.0f ms"):format(pause))
    end)
  end)
end)
