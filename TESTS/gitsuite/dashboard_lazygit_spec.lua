-- TESTS/gitsuite/dashboard_lazygit_spec.lua -- the dashboard's `L`: lazygit for the repository
-- of the row under the cursor, not for Neovim's cwd and not for the first row.
--
-- No real lazygit and no git: `gitsuite.features.ui.lazygit` is a fake that records the
-- directory it was asked to open, and the rows are fake records.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("gitsuite.features.dashboard.view: L opens lazygit", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { "gitsuite.util.notify", "notify", "success" },
    { "gitsuite.features.ui", "lazygit" },
  })

  local view, opened, messages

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

  local function bufnr()
    return vim.fn.bufnr("gitsuite://dashboard")
  end

  ---Moves the cursor onto the row naming `name` and runs the `L` mapping.
  local function press_L_on(name)
    local lines = vim.api.nvim_buf_get_lines(bufnr(), 0, -1, false)
    local row
    for i, l in ipairs(lines) do
      if l:find(name, 1, true) then
        row = i
        break
      end
    end
    assert.is_not_nil(row, "no dashboard row for " .. name)
    vim.api.nvim_win_set_cursor(0, { row, 0 })
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "n")) do
      if m.lhs == "L" then
        m.callback()
        return
      end
    end
    error("no dashboard mapping for L")
  end

  before_each(function()
    opened, messages = {}, {}
    local notify_mod = require("gitsuite.util.notify")
    notify_mod.notify = function(msg)
      messages[#messages + 1] = msg
    end
    notify_mod.success = notify_mod.notify
    require("gitsuite.features.ui").lazygit = function(repo_dir)
      opened[#opened + 1] = repo_dir
    end
    -- The view binds `notify` when it loads: load it after the fake is in place.
    package.loaded["gitsuite.features.dashboard.view"] = nil
    view = require("gitsuite.features.dashboard.view")
  end)

  after_each(function()
    require("gitsuite.config").setup({})
    local buf = bufnr()
    if buf ~= -1 then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
  end)

  it("opens lazygit in the repository of the row under the cursor", function()
    require("gitsuite.config").setup({})
    view.show({ record("alpha"), record("beta"), record("gamma") }, { output = "buffer" })

    press_L_on("beta")
    assert.same({ "/fake/beta" }, opened)

    press_L_on("gamma")
    assert.same({ "/fake/beta", "/fake/gamma" }, opened)
  end)

  it("with features.ui = false says so and opens nothing", function()
    require("gitsuite.config").setup({ features = { ui = false } })
    view.show({ record("alpha"), record("beta") }, { output = "buffer" })

    press_L_on("beta")
    assert.same({}, opened)
    assert.truthy(
      (messages[#messages] or ""):find("features.ui = false", 1, true),
      messages[#messages]
    )
  end)
end)
