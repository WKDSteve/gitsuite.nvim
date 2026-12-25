-- TESTS/gitsuite/plugins_late_window_spec.lua -- `:Git plugins log` and `report --out=buffer` answer after git ran.
-- When the user is in another window or buffer by then, no split and no picker opens there; a message says so.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")

local api = vim.api

describe("a late answer of :Git plugins", function()
  editor_scope.install()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { package.loaded, "ui.kit", "lib.nvim.cross.copy_to_clipboard" },
    { "gitsuite.util.notify", "info", "warn", "error" },
    { "gitsuite.features.plugins.gitlog", "log" },
    { "gitsuite.features.plugins.report", "build" },
    { "gitsuite.features.plugins.markdown", "render" },
    { "gitsuite.features.plugins.ai_summary", "attach" },
  })

  local plugins, answer, said, pickers, attached
  local target = { kind = "path", name = "clone", dir = "/d/clone" }
  local entry = {
    sha = ("ab12"):rep(10),
    parents = {},
    author = "Ann",
    email = "ann@example.invalid",
    commit_time = 1700000200,
    refs = {},
    subject = "one",
    body = "",
  }
  local report = {
    id = "r1",
    mode = "updated",
    at = 1700000200,
    errors = {},
    counts = { changed = 1, checked = 1, commits = 1, failed = 0 },
  }

  before_each(function()
    require("gitsuite.config").setup({})
    plugins = require("gitsuite.features.plugins")
    answer, said, pickers, attached = nil, {}, 0, 0
    local notify = require("gitsuite.util.notify")
    for _, level in ipairs({ "info", "warn", "error" }) do
      notify[level] = function(msg)
        said[#said + 1] = msg
      end
    end
    package.loaded["ui.kit"] = {
      picker = function()
        pickers = pickers + 1
        return {}
      end,
    }
    -- git answers when the case says so
    require("gitsuite.features.plugins.gitlog").log = function(_, _, on_done)
      answer = function()
        on_done({ entry }, nil)
      end
      return { stop = function() end }
    end
    require("gitsuite.features.plugins.report").build = function(_, on_done)
      answer = function()
        on_done(report, {})
      end
      return { stop = function() end }
    end
    require("gitsuite.features.plugins.markdown").render = function()
      return { "# report" }
    end
    require("gitsuite.features.plugins.ai_summary").attach = function()
      attached = attached + 1
    end
  end)

  local asks = {
    ["log --out=buffer"] = function()
      plugins.log(target, { out = "buffer" })
    end,
    ["log in the picker"] = function()
      plugins.log(target, {})
    end,
    ["report --out=buffer"] = function()
      plugins.report({ out = "buffer", quiet = true })
    end,
  }

  local moves = {
    ["another window"] = function()
      vim.cmd("new")
    end,
    ["another window on the same buffer"] = function()
      vim.cmd("split")
    end,
    ["another buffer in the same window"] = function(asked)
      api.nvim_win_set_buf(asked, api.nvim_create_buf(true, false))
    end,
    ["the window it was asked in is closed"] = function(asked)
      vim.cmd("new")
      api.nvim_win_close(asked, true)
    end,
  }

  for ask_name, ask in pairs(asks) do
    for move_name, move in pairs(moves) do
      it(("%s, %s: opens nothing and says so"):format(ask_name, move_name), function()
        vim.cmd("new")
        ask()
        assert.is_function(answer)
        move(api.nvim_get_current_win())
        local win, buf, wins =
          api.nvim_get_current_win(), api.nvim_get_current_buf(), #api.nvim_list_wins()
        answer()
        assert.equals(wins, #api.nvim_list_wins())
        assert.equals(win, api.nvim_get_current_win())
        assert.equals(buf, api.nvim_get_current_buf())
        assert.equals(0, pickers)
        assert.equals(0, attached, "no key of the report lands in a buffer of the user")
        assert.equals(1, #said, vim.inspect(said))
        assert.is_truthy(said[1]:find("not shown since you moved on", 1, true), said[1])
      end)
    end

    it(ask_name .. ", nothing changed: opens as before", function()
      vim.cmd("new")
      ask()
      local wins = #api.nvim_list_wins()
      answer()
      assert.equals(1, pickers + #api.nvim_list_wins() - wins)
      assert.same({}, said)
    end)
  end

  it("the clipboard takes the log wherever the user is", function()
    local copied
    package.loaded["lib.nvim.cross.copy_to_clipboard"] = function(value)
      copied = value
    end
    plugins.log(target, { out = "clipboard" })
    vim.cmd("new")
    answer()
    assert.is_truthy(copied and copied:find("1 commit of", 1, true))
  end)
end)
