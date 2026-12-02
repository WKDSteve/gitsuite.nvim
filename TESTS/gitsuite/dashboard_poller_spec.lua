-- TESTS/gitsuite/dashboard_poller_spec.lua -- dashboard.fetch_poll: the opt-in background check of which
-- clones moved on GitHub. No network, no real waiting: the request, the token, both clocks and the timer
-- are fakes (`precheck.request`, `precheck.token`, `precheck.now`, `poller.now`, `poller.new_timer`).
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
describe("gitsuite.features.dashboard.poller", function()
  local precheck, poller, config
  local orig_request, orig_token, orig_pnow, orig_now, orig_timer, orig_system
  local roots = {}
  local OID_A = string.rep("a", 40)
  local OID_B = string.rep("b", 40)
  local clock
  local requests
  local timers

  ---A clone as the files show it.
  ---@param base string
  ---@param name string
  ---@param oid string
  ---@return string dir
  local function clone(base, name, oid)
    local dir = base .. "/" .. name
    vim.fn.mkdir(dir .. "/.git/refs/remotes/origin", "p")
    vim.fn.writefile(
      { '[remote "origin"]', "\turl = https://github.com/me/" .. name .. ".git" },
      dir .. "/.git/config"
    )
    vim.fn.writefile({ "ref: refs/heads/main" }, dir .. "/.git/HEAD")
    vim.fn.writefile({ oid }, dir .. "/.git/refs/remotes/origin/main")
    return dir
  end

  ---A directory with a clone `one` (behind GitHub) and `two` (up to date).
  ---@return string base, string one, string two
  local function page()
    local base = vim.fn.tempname()
    roots[#roots + 1] = base
    vim.fn.mkdir(base, "p")
    local one = clone(base, "one", OID_A)
    local two = clone(base, "two", OID_A)
    return base, one, two
  end

  ---GitHub says `one` moved to OID_B and `two` stays at OID_A. Every request is counted; `fail` makes
  ---the next requests fail.
  local fail
  local function fake_github(token)
    requests = 0
    fail = false
    precheck.token = function()
      if token == false then return nil, "`gh auth token` failed" end
      return "tkn", "gh"
    end
    precheck.request = function(_, opts, cb)
      requests = requests + 1
      local body = vim.json.decode(opts.body)
      vim.schedule(function()
        if fail then return cb(nil, "HTTP 403: rate limit") end
        local data = {}
        -- GitHub's tip per repository name: `one` moved, `two` did not
        local tips = { one = OID_B, two = OID_A }
        for alias, name in body.query:gmatch('(r%d+): repository%(owner: "me", name: "(%w+)"%)') do
          data[alias] = { defaultBranchRef = { name = "main", target = { oid = tips[name] } } }
        end
        cb({ status = 200, data = { data = data } }, nil)
      end)
    end
  end

  local function setup_poller(base, interval)
    config = require("gitsuite.config")
    config.setup({
      dashboard = { base_dir = base, fetch_poll = true, fetch_poll_interval = interval or 600 },
    })
    poller.setup(config.get())
  end

  ---The timer the poller armed last, and what it was armed with.
  local function armed()
    return timers[#timers]
  end

  ---Lets the armed timer go off and waits for the check it starts to finish.
  local function fire()
    local timer = armed()
    local checks = poller.state().checks
    assert.is_truthy(timer, "no timer armed")
    timer.fire()
    assert.is_true(vim.wait(3000, function()
      return poller.state().checks > checks
    end, 5))
    -- the next timer is armed by the callback that finished the check
    vim.wait(50)
  end

  before_each(function()
    config = require("gitsuite.config")
    precheck = require("gitsuite.features.dashboard.precheck")
    poller = require("gitsuite.features.dashboard.poller")
    orig_request, orig_token, orig_now = precheck.request, precheck.token, precheck.now
    orig_pnow, orig_timer = poller.now, poller.new_timer
    orig_system = vim.system
    clock = 1000000
    precheck.now = function()
      return clock
    end
    poller.now = function()
      return clock
    end
    timers = {}
    poller.new_timer = function()
      local timer = { closed = false }
      function timer:start(ms, _, cb)
        self.ms, self.cb, self.running = ms, cb, true
      end
      function timer:stop()
        self.running = false
      end
      function timer:close()
        self.closed = true
        self.running = false
      end
      function timer.fire()
        local last = timers[#timers]
        last.running = false
        last.cb()
      end
      timers[#timers + 1] = timer
      return timer
    end
    -- the poller asks GitHub only: a git process of any kind fails the case
    vim.system = function()
      error("the poller must not run a process")
    end
    fake_github()
  end)

  after_each(function()
    poller.stop()
    precheck.request, precheck.token, precheck.now = orig_request, orig_token, orig_now
    poller.now, poller.new_timer = orig_pnow, orig_timer
    vim.system = orig_system
    config.setup({})
    for _, dir in ipairs(roots) do
      vim.fn.delete(dir, "rf")
    end
    roots = {}
  end)

  describe("verdicts of the precheck", function()
    it("are not reused by default: every precheck asks GitHub", function()
      local _, one, two = page()
      for _ = 1, 2 do
        local pc = precheck.new()
        pc:start({ one, two })
        assert.is_true(vim.wait(2000, function()
          return pc.state == "done"
        end, 5))
      end
      assert.equals(2, requests)
    end)

    it("answer a later precheck within their lifetime without a request", function()
      local _, one, two = page()
      precheck.verdict_ttl_ms = 600000
      local first = precheck.new()
      first:start({ one, two })
      assert.is_true(vim.wait(2000, function()
        return first.state == "done"
      end, 5))
      assert.is_true(first.moved[one])
      assert.is_true(first.fresh[two])

      clock = clock + 599000
      local second = precheck.new()
      second:start({ one, two })
      assert.is_true(vim.wait(2000, function()
        return second.state == "done"
      end, 5))

      assert.equals(1, requests)
      assert.equals(2, second.cached)
      assert.is_true(second.moved[one])
      assert.is_true(second.fresh[two])
      assert.is_truthy(second:summary(2):find("GitHub precheck:", 1, true))
    end)

    it("expire after their lifetime, and when the clone moved on", function()
      local _, one, two = page()
      precheck.verdict_ttl_ms = 600000
      local first = precheck.new()
      first:start({ one, two })
      assert.is_true(vim.wait(2000, function()
        return first.state == "done"
      end, 5))

      -- `one` was fetched meanwhile: its origin/main is where GitHub is
      vim.fn.writefile({ OID_B }, one .. "/.git/refs/remotes/origin/main")
      local second = precheck.new()
      second:start({ one, two })
      assert.is_true(vim.wait(2000, function()
        return second.state == "done"
      end, 5))
      assert.equals(1, second.cached, "only `two` is still the verdict's")
      assert.equals(2, requests, "`one` is asked again")

      clock = clock + 600001
      local third = precheck.new()
      third:start({ one, two })
      assert.is_true(vim.wait(2000, function()
        return third.state == "done"
      end, 5))
      assert.equals(0, third.cached)
      assert.equals(3, requests)
    end)

    it(
      "is_moved is true for a clone GitHub is ahead of, until it is fetched or the verdict is old",
      function()
        local _, one, two = page()
        precheck.verdict_ttl_ms = 600000
        local pc = precheck.new()
        pc:start({ one, two })
        assert.is_true(vim.wait(2000, function()
          return pc.state == "done"
        end, 5))

        assert.is_true(precheck.is_moved(one))
        assert.is_false(precheck.is_moved(two))

        vim.fn.writefile({ OID_B }, one .. "/.git/refs/remotes/origin/main")
        assert.is_false(precheck.is_moved(one), "a fetch moved origin/main: nothing left to fetch")

        vim.fn.writefile({ OID_A }, one .. "/.git/refs/remotes/origin/main")
        assert.is_true(precheck.is_moved(one))
        clock = clock + 600001
        assert.is_false(precheck.is_moved(one), "an old verdict says nothing")
      end
    )
  end)

  describe("the poller", function()
    it("does nothing while fetch_poll is off", function()
      local base = page()
      config = require("gitsuite.config")
      config.setup({ dashboard = { base_dir = base } })
      poller.setup(config.get())

      assert.equals(0, #timers)
      assert.is_false(poller.state().running)
      assert.equals(0, precheck.verdict_ttl_ms)
    end)

    it("waits before its first check, then asks once and only remembers", function()
      local base, one, two = page()
      setup_poller(base, 600)

      assert.is_true(poller.state().running)
      assert.equals(poller.FIRST_DELAY_MS, armed().ms)
      assert.equals(0, requests, "nothing at startup")
      assert.equals(600000, precheck.verdict_ttl_ms)

      fire()

      assert.equals(1, requests)
      assert.is_true(precheck.is_moved(one))
      assert.is_false(precheck.is_moved(two))
      assert.equals(600000, armed().ms, "the next check is one interval away")
    end)

    it("makes a fetch reuse what it learned: the dashboard's precheck asks nothing", function()
      local base, one, two = page()
      setup_poller(base, 600)
      fire()
      assert.equals(1, requests)

      clock = clock + 300000
      local pc = precheck.new()
      pc:start({ one, two })
      assert.is_true(vim.wait(2000, function()
        return pc.state == "done"
      end, 5))

      assert.equals(1, requests, "the verdict of the poller stands")
      assert.is_true(pc.moved[one])
      assert.is_true(pc.fresh[two])
    end)

    it(
      "doubles the wait after a failure, up to the cap, and starts over after a good check",
      function()
        local base = page()
        setup_poller(base, 600)
        fail = true

        local waits = {}
        for _ = 1, 5 do
          fire()
          waits[#waits + 1] = armed().ms
        end
        assert.are.same({ 1200000, 2400000, 4800000, 4800000, 4800000 }, waits)
        assert.equals(poller.MAX_BACKOFF * 600000, 4800000)

        fail = false
        fire()
        assert.equals(600000, armed().ms)
        assert.equals(0, poller.state().failures)
      end
    )

    it("with no token tries once and then asks again only at the longest wait", function()
      local base = page()
      fake_github(false)
      setup_poller(base, 600)

      fire()

      assert.equals(0, requests)
      assert.is_true(poller.state().dormant)
      assert.equals(poller.MAX_BACKOFF * 600000, armed().ms)
    end)

    it("with nothing on GitHub to ask about is dormant too", function()
      local base = vim.fn.tempname()
      roots[#roots + 1] = base
      vim.fn.mkdir(base .. "/plain/.git", "p")
      vim.fn.writefile({ "ref: refs/heads/main" }, base .. "/plain/.git/HEAD")
      setup_poller(base, 600)

      fire()

      assert.equals(0, requests)
      assert.is_true(poller.state().dormant)
      assert.equals(poller.MAX_BACKOFF * 600000, armed().ms)
    end)

    it("pauses while Neovim is out of focus and takes up again when it is back", function()
      local base = page()
      setup_poller(base, 600)
      fire()
      local timer = armed()
      assert.is_true(timer.running)

      vim.api.nvim_exec_autocmds("FocusLost", { group = "GitsuiteFetchPoll" })
      assert.is_true(poller.state().paused)
      assert.is_false(armed().running, "no timer runs while paused")

      -- the check fell due while away: it runs a moment after the focus is back
      clock = clock + 700000
      vim.api.nvim_exec_autocmds("FocusGained", { group = "GitsuiteFetchPoll" })
      assert.is_false(poller.state().paused)
      assert.equals(poller.RESUME_DELAY_MS, armed().ms)

      -- not due yet: it waits what is left of the interval
      fire()
      clock = clock + 100000
      vim.api.nvim_exec_autocmds("FocusLost", { group = "GitsuiteFetchPoll" })
      vim.api.nvim_exec_autocmds("FocusGained", { group = "GitsuiteFetchPoll" })
      assert.equals(500000, armed().ms)
    end)

    it("stop closes the timer and forgets the verdicts", function()
      local base, one = page()
      setup_poller(base, 600)
      fire()
      local timer = armed()
      assert.is_true(precheck.is_moved(one))

      poller.stop()

      assert.is_true(timer.closed)
      assert.is_false(poller.state().running)
      assert.equals(0, precheck.verdict_ttl_ms)
      -- with the lifetime back on, an old verdict would count again: it is gone
      precheck.verdict_ttl_ms = 600000
      assert.is_false(precheck.is_moved(one))
      assert.equals(0, vim.fn.exists("#GitsuiteFetchPoll"))
    end)

    it("is started by the bindings only with fetch_poll on", function()
      -- the three registers around it would leave commands, keys and autocmds behind: stand-ins
      local names = { "usrcmds", "keymaps", "autocmds" }
      local saved = {}
      for _, name in ipairs(names) do
        local module = "gitsuite.bindings." .. name
        saved[module] = package.loaded[module]
        package.loaded[module] = { register = function() end }
      end
      local base = page()
      local ok, err = pcall(function()
        config.setup({ dashboard = { base_dir = base } })
        require("gitsuite.bindings").register(config.get())
        assert.is_false(poller.state().running, "off by default")

        config.setup({ dashboard = { base_dir = base, fetch_poll = true } })
        require("gitsuite.bindings").register(config.get())
        assert.is_true(poller.state().running)
        assert.equals(900000, precheck.verdict_ttl_ms, "the interval defaults to 900 s")
      end)
      for module, original in pairs(saved) do
        package.loaded[module] = original
      end
      assert(ok, err)
    end)

    it("takes an interval from 60 to 86400 seconds and ignores anything else", function()
      config = require("gitsuite.config")
      config.setup({ dashboard = { fetch_poll_interval = 5 } })
      assert.equals(900, config.get().dashboard.fetch_poll_interval)
      assert.is_true(#config.issues() > 0)

      config = require("gitsuite.config")
      config.setup({ dashboard = { fetch_poll = true, fetch_poll_interval = 60 } })
      assert.equals(60, config.get().dashboard.fetch_poll_interval)
      assert.are.same({}, config.issues())
    end)
  end)
end)
