-- TESTS/gitsuite/dashboard_fetch_flag_spec.lua -- `:Git dashboard --fetch` / `--no-fetch` overrule
-- `dashboard.fetch_on_open` for that one opening: the command passes the flag on, `dashboard.show`
-- starts (or does not start) the fetch queue accordingly. Nothing is scanned and nothing is fetched.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("gitsuite.features.dashboard fetch per opening", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { "gitsuite.features.dashboard.status", "scan" },
    { "gitsuite.features.dashboard.view", "fetch_pipeline", "live_begin" },
    { "gitsuite.features.dashboard", "show" },
    { "gitsuite.util.notify", "error" },
  })

  local dashboard, view
  local started

  before_each(function()
    started = 0
    dashboard = require("gitsuite.features.dashboard")
    view = require("gitsuite.features.dashboard.view")
    -- A scan that never answers: the opening stays at its start, which is where the queue is made.
    require("gitsuite.features.dashboard.status").scan = function() end
    view.live_begin = function()
      return nil
    end
    view.fetch_pipeline = function()
      started = started + 1
      return nil
    end
  end)

  describe("dashboard.show", function()
    ---@param on_open boolean
    ---@param fetch boolean|nil
    ---@param output string|nil
    local function opened(on_open, fetch, output)
      require("gitsuite.config").setup({ dashboard = { fetch_on_open = on_open } })
      started = 0
      dashboard.show(nil, output or "buffer", nil, fetch)
      return started
    end

    it("follows the option without a flag", function()
      assert.equals(0, opened(false, nil))
      assert.equals(1, opened(true, nil))
    end)

    it("--fetch fetches although the option is off", function()
      assert.equals(1, opened(false, true))
    end)

    it("--no-fetch does not fetch although the option is on", function()
      assert.equals(0, opened(true, false))
    end)

    it("only an interactive output fetches, flag or not", function()
      assert.equals(0, opened(false, true, "clipboard"))
      assert.equals(0, opened(false, true, "path"))
    end)
  end)

  describe(":Git dashboard", function()
    local shown, errors

    before_each(function()
      shown, errors = {}, {}
      dashboard.show = function(dir, output, to, fetch)
        shown[#shown + 1] = { dir = dir, output = output, to = to, fetch = fetch }
      end
      require("gitsuite.util.notify").error = function(msg)
        errors[#errors + 1] = msg
      end
      require("gitsuite.config").setup({ commands = { git = "Git" } })
      require("gitsuite.bindings.usrcmds").register(require("gitsuite.config").get())
    end)

    it("passes --fetch, --no-fetch and neither on", function()
      vim.cmd("Git dashboard --out=buffer --fetch")
      vim.cmd("Git dashboard --out=buffer --no-fetch")
      vim.cmd("Git dashboard --out=buffer")
      assert.equals(3, #shown)
      assert.is_true(shown[1].fetch)
      assert.is_false(shown[2].fetch)
      assert.is_nil(shown[3].fetch)
      assert.equals("buffer", shown[1].output)
      assert.same({}, errors)
    end)

    it("refuses both flags together and opens nothing", function()
      vim.cmd("Git dashboard --fetch --no-fetch")
      assert.same({}, shown)
      assert.equals(1, #errors)
      assert.truthy(errors[1]:find("contradict", 1, true), errors[1])
    end)

    it("offers both flags in the completion", function()
      local matches = vim.fn.getcompletion("Git dashboard --", "cmdline")
      assert.is_true(vim.tbl_contains(matches, "--fetch"), vim.inspect(matches))
      assert.is_true(vim.tbl_contains(matches, "--no-fetch"), vim.inspect(matches))
    end)
  end)
end)
