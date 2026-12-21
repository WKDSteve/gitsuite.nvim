-- TESTS/gitsuite/pickers_nvim_spec.lua -- gitsuite.integrations.pickers_nvim.
--
-- pickers.nvim is reached only through `lib.nvim.pick`, so the provider is a fake
-- (`pick.testing.fake()`), not the real plugin.

---@diagnostic disable: undefined-field -- luassert extends `assert` (assert.is_nil, assert.equals, ...) beyond stock Lua's; the test body itself is the guard, so one disable per file beats one disable-next-line per assertion (LLS-40/42 discipline).
describe("gitsuite.integrations.pickers_nvim", function()
  local pickers_nvim

  before_each(function()
    package.loaded["gitsuite.integrations.pickers_nvim"] = nil
    pickers_nvim = require("gitsuite.integrations.pickers_nvim")
  end)

  it("without a provider: not available, and branch_picker() opens nothing", function()
    -- an installed pickers.nvim alone is not a provider
    local names = { "pickers.engines", "pickers.builtins" }
    local saved = {}
    for _, name in ipairs(names) do
      saved[name] = package.loaded[name]
    end
    package.loaded["pickers.engines"] = {
      load = function()
        return {}, "snacks"
      end,
    }
    local ran = false
    package.loaded["pickers.builtins"] = {
      run = function()
        ran = true
      end,
    }

    local available = pickers_nvim.available()
    local opened = pickers_nvim.branch_picker(function() end)

    for _, name in ipairs(names) do
      package.loaded[name] = saved[name]
    end
    assert.is_false(available)
    assert.is_false(opened)
    assert.is_false(ran)
  end)

  describe("through a lib.nvim.pick provider", function()
    local fake

    before_each(function()
      fake = require("lib.nvim.pick").testing.fake()
    end)

    after_each(function()
      fake:restore()
    end)

    it("available() is true while a provider serves builtins", function()
      assert.is_true(pickers_nvim.available())
    end)

    it("branch_picker() opens git_branches and hands the confirmed branch to on_confirm", function()
      local chosen
      assert.is_true(pickers_nvim.branch_picker(function(branch)
        chosen = branch
      end))
      local call = fake.calls[#fake.calls]
      assert.equals("builtin", call.op)
      assert.equals("git_branches", call.args[1])
      fake:pick("feature/z")
      assert.equals("feature/z", chosen)
    end)

    it("a dismissal never reaches on_confirm", function()
      local called = false
      assert.is_true(pickers_nvim.branch_picker(function()
        called = true
      end))
      fake:cancel()
      assert.is_false(called)
    end)

    it("a confirmation without a branch name is ignored, not turned into a checkout", function()
      local called = false
      assert.is_true(pickers_nvim.branch_picker(function()
        called = true
      end))
      fake:pick("")
      assert.is_false(called)
    end)
  end)
end)
