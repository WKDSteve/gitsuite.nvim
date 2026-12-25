-- TESTS/gitsuite/features_off_spec.lua -- `features.<scope> = false` registers none of that scope's
-- `:Git` routes; the scopes without a flag stay. Looks at completion only, runs no route.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.

local SCOPES = { "blame", "branch", "browse", "conflict", "diff", "hunk", "status", "ui" }
local ALWAYS = { "dashboard", "hooks", "plugins" }

describe("gitsuite.bindings.usrcmds with features switched off", function()
  local verbs = 0

  ---@param features table<string, boolean>
  ---@return table<string, boolean> offered the scopes `:<verb> <Tab>` offers
  local function offered(features)
    verbs = verbs + 1
    local name = "GitFeatures" .. verbs
    package.loaded["gitsuite.config"] = nil
    local config = require("gitsuite.config")
    local cfg = config.setup({ commands = { git = name }, features = features })
    require("gitsuite.bindings.usrcmds").register(cfg)
    local set = {}
    for _, item in ipairs(vim.fn.getcompletion(name .. " ", "cmdline")) do
      set[item] = true
    end
    vim.api.nvim_del_user_command(name)
    return set
  end

  after_each(function()
    package.loaded["gitsuite.config"] = nil
  end)

  it("offers every scope by default", function()
    local set = offered({})
    for _, scope in ipairs(vim.list_extend(vim.list_extend({}, SCOPES), ALWAYS)) do
      assert.is_true(set[scope], scope)
    end
  end)

  it("drops exactly the scope that is off", function()
    for _, off in ipairs(SCOPES) do
      local set = offered({ [off] = false })
      assert.is_nil(set[off], off .. " is off")
      for _, scope in ipairs(SCOPES) do
        if scope ~= off then assert.is_true(set[scope], scope .. " with " .. off .. " off") end
      end
      for _, scope in ipairs(ALWAYS) do
        assert.is_true(set[scope], scope .. " has no flag")
      end
    end
  end)
end)
