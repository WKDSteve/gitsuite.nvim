-- TESTS/gitsuite/usrcmds_range_spec.lua -- a line range before `:Git`.
--
-- `:` typed in Visual mode puts `'<,'>` before the command. `:Git browse selection` takes that range; Neovim then
-- lets a range through to every route, so all others must refuse it: `:'<,'>Git hunk reset` must not reset the hunk.
-- The feature modules are recorders, so no git, file or browser is touched.

describe("gitsuite.bindings.usrcmds with a line range", function()
  local composer = require("lib.nvim.bindings.usercmd.composer")
  local notify = require("gitsuite.util.notify")
  local calls, errors, real, buf
  local STUBBED = { "gitsuite.features.browse", "gitsuite.features.hunk" }

  before_each(function()
    calls, errors, real = {}, {}, { error = notify.error }
    notify.error = function(msg)
      errors[#errors + 1] = msg
    end
    for _, module in ipairs(STUBBED) do
      real[module] = package.loaded[module]
      package.loaded[module] = setmetatable({}, {
        __index = function(_, name)
          return function(...)
            calls[#calls + 1] = { name, ... }
          end
        end,
      })
    end
    require("gitsuite.config").setup({ commands = { git = "Git" } })
    require("gitsuite.bindings.usrcmds").register(require("gitsuite.config").get())
    buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "one", "two", "three", "four" })
    vim.api.nvim_set_current_buf(buf)
  end)

  after_each(function()
    notify.error = real.error
    for _, module in ipairs(STUBBED) do
      package.loaded[module] = real[module]
    end
    pcall(vim.api.nvim_del_user_command, "Git")
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end)

  it("browse selection gets the lines of the range", function()
    vim.cmd("2,3Git browse selection")
    assert.same({ { "selection", 2, 3 } }, calls)
  end)

  it("browse selection works from Visual mode, as typed", function()
    vim.api.nvim_win_set_cursor(0, { 2, 0 })
    local keys = vim.api.nvim_replace_termcodes("Vj:Git browse selection<CR>", true, false, true)
    vim.api.nvim_feedkeys(keys, "tx", false)
    assert.same({ { "selection", 2, 3 } }, calls)
  end)

  it("browse selection without a range leaves the lines to the marks", function()
    vim.cmd("Git browse selection")
    assert.same({ { "selection" } }, calls)
  end)

  it("every other route refuses a range and runs nothing", function()
    vim.cmd("1,3Git hunk reset")
    vim.cmd("2Git hunk stage")
    vim.cmd("1,3Git browse file")
    assert.same({}, calls)
    assert.same({
      "hunk reset takes no line range",
      "hunk stage takes no line range",
      "browse file takes no line range",
    }, errors)
    vim.cmd("Git browse file")
    assert.same({ { "file" } }, calls)
  end)

  it("only browse selection takes one", function()
    local with_range = {}
    for _, route in ipairs(composer.registry().Git:spec().routes) do
      if route.range then with_range[#with_range + 1] = table.concat(route.path, " ") end
    end
    assert.same({ "browse selection" }, with_range)
  end)
end)
