-- TESTS/gitsuite/dashboard_elapsed_spec.lua -- how long a dashboard command took: the one clock and the
-- one way of writing it ("in 12,3 s"), in the closing message of a batch, of the first scan and of
-- `:Git dashboard update`. The clock is the spec's own: nothing waits.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
describe("gitsuite.features.dashboard.elapsed", function()
  local elapsed = require("gitsuite.features.dashboard.elapsed")
  local real_clock

  before_each(function()
    real_clock = elapsed.clock
  end)

  after_each(function()
    elapsed.clock = real_clock
  end)

  it("writes seconds with one decimal and a comma", function()
    assert.equals("0,0 s", elapsed.format(0))
    assert.equals("12,3 s", elapsed.format(12300))
    assert.equals("0,5 s", elapsed.format(499.9))
    assert.equals("19,0 s", elapsed.format(19020))
    assert.equals("75,2 s", elapsed.format(75200))
  end)

  it("measures from start() to the call, on the clock it is given", function()
    local now = 5000
    elapsed.clock = function()
      return now
    end
    local stop = elapsed.start()
    now = 17300
    assert.equals(12300, stop())
    now = 20000
    assert.equals(15000, stop(), "the stopwatch keeps counting from its start")
  end)

  it("never goes below zero", function()
    local now = 100
    elapsed.clock = function()
      return now
    end
    local stop = elapsed.start()
    now = 50
    assert.equals(0, stop())
  end)

  it("ends the first line of a batch report with the duration", function()
    local report = require("gitsuite.features.dashboard.bulk_report")
    local msg =
      report.format("fetch", { { name = "a", ok = true }, { name = "b", ok = true } }, 2, 12300)
    assert.equals("fetch: 2 repositories done, 0 changed, 2 unchanged in 12,3 s", msg)

    local failed = report.format("push", { { name = "a", ok = false, err = "rejected" } }, 1, 840)
    assert.equals(
      table.concat(
        { "push: 1 of 1 failed, 0 changed, 0 unchanged in 0,8 s", "", "Failed:", "  a: rejected" },
        "\n"
      ),
      failed,
      "also with failures, the duration stays on the first line"
    )

    local cancelled = report.format("sync", { { name = "a", ok = true } }, 3, 2000)
    assert.is_truthy(cancelled:find("2 not started (cancelled) in 2,0 s", 1, true), cancelled)

    assert.is_nil(
      report.format("fetch", { { name = "a", ok = true } }, 1):find(" in ", 1, true),
      "without a duration the line is as before"
    )
  end)

  it("the walk of a batch hands its duration to on_finish", function()
    package.loaded["gitsuite.features.dashboard.repo_state"] = nil
    package.loaded["gitsuite.features.dashboard.bulk"] = nil
    local bulk = require("gitsuite.features.dashboard.bulk")
    local now = 1000
    elapsed.clock = function()
      return now
    end
    local waiting, ended = {}, nil
    bulk.run({
      verb = "fetch",
      targets = { { path = "/elapsed-a", name = "a" } },
      limit = 1,
      action = function(path, on_done)
        waiting[path] = on_done
      end,
      reread = function(path, on_record)
        on_record({ path = path })
      end,
      on_reread = function() end,
      redraw = function() end,
      on_finish = function(_, e)
        ended = e
      end,
    })
    now = 13300
    waiting["/elapsed-a"](true)
    assert.is_true(vim.wait(2000, function()
      return ended ~= nil
    end, 5))
    assert.equals(12300, ended.elapsed_ms)
  end)

  describe("the first scan and :Git dashboard update", function()
    local real_progress, texts, root

    before_each(function()
      real_progress = package.loaded["gitsuite.util.progress"]
      texts = {}
      package.loaded["gitsuite.util.progress"] = {
        in_cmdline = function()
          return false
        end,
        create = function()
          local handle = {}
          function handle:update() end
          function handle:on_cancel() end
          function handle:finish(text)
            texts[#texts + 1] = text
          end
          return handle
        end,
      }
      package.loaded["gitsuite.features.dashboard.status"] = nil
      package.loaded["gitsuite.features.dashboard"] = nil
      root = vim.fn.tempname() .. "-gitsuite-elapsed"
      vim.fn.mkdir(root .. "/alpha", "p")
      vim.fn.system({ "git", "-C", root .. "/alpha", "init", "-q" })
    end)

    after_each(function()
      package.loaded["gitsuite.util.progress"] = real_progress
      package.loaded["gitsuite.features.dashboard.status"] = nil
      package.loaded["gitsuite.features.dashboard"] = nil
      vim.fn.delete(root, "rf")
    end)

    it("the scan names the time it took to read the state", function()
      local now = 0
      elapsed.clock = function()
        now = now + 6150
        return now
      end
      local status = require("gitsuite.features.dashboard.status")
      local done = false
      status.scan(root, function()
        done = true
      end)
      assert.is_true(
        vim.wait(20000, function()
          return done
        end, 10),
        "the scan did not answer"
      )
      assert.same({ "read 1 of 1 repositories in 6,2 s" }, texts)
    end)

    it("update tells how long it took, in the progress text and to the caller", function()
      local now = 0
      elapsed.clock = function()
        now = now + 3000
        return now
      end
      local dashboard = require("gitsuite.features.dashboard")
      local actions = require("gitsuite.features.dashboard.actions")
      local real_update = actions.update
      actions.update = function(_, on_done)
        on_done(true)
      end
      local updated, ms
      dashboard.update_all(root, function(n, _, took)
        updated, ms = n, took
      end)
      local ok = vim.wait(5000, function()
        return updated ~= nil
      end, 10)
      actions.update = real_update
      assert.is_true(ok, "update did not answer")
      assert.equals(1, updated)
      assert.equals(3000, ms)
      assert.same({ "updated 1 of 1 repositories in 3,0 s" }, texts)
    end)
  end)
end)
