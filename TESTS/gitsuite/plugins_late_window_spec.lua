-- TESTS/gitsuite/plugins_late_window_spec.lua -- `:Git plugins log` and `report --out=buffer` answer after git ran.
-- When the user is in another window or buffer by then, the split opens below the window of the question and the focus
-- stays; the picker, which needs the focus, does not open and a message says so.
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
    { "gitsuite.features.plugins.sources", "of_buffer", "list", "resolve" },
    { vim.ui, "select" },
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
    answer, said, pickers, attached = nil, {}, 0, nil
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
    require("gitsuite.features.plugins.ai_summary").attach = function(buf)
      attached = buf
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

  ---@param before integer[]
  ---@return integer[]
  local function new_wins(before)
    return vim.tbl_filter(function(w)
      return not vim.tbl_contains(before, w)
    end, api.nvim_list_wins())
  end

  ---@param asked integer
  ---@return integer winid The window right below
  local function below(asked)
    return api.nvim_win_call(asked, function()
      return vim.fn.win_getid(vim.fn.winnr("j"))
    end)
  end

  -- `beside`: the window of the question is still there with its buffer.
  local moves = {
    ["another window"] = {
      beside = true,
      go = function()
        vim.cmd("new")
      end,
    },
    ["another window on the same buffer"] = {
      beside = true,
      go = function()
        vim.cmd("split")
      end,
    },
    ["another tab page"] = {
      beside = true,
      go = function()
        vim.cmd("tabnew")
      end,
    },
    ["another buffer in the same window"] = {
      go = function(asked)
        api.nvim_win_set_buf(asked, api.nvim_create_buf(true, false))
      end,
    },
    ["the window it was asked in is closed"] = {
      go = function(asked)
        vim.cmd("new")
        api.nvim_win_close(asked, true)
      end,
    },
  }

  for move_name, move in pairs(moves) do
    ---Ask, go on, let git answer.
    ---@param ask fun()
    ---@return integer asked
    ---@return integer[] opened
    local function late(ask)
      vim.cmd("new")
      local asked = api.nvim_get_current_win()
      ask()
      assert.is_function(answer)
      move.go(asked)
      local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
      local before = api.nvim_list_wins()
      answer()
      assert.equals(win, api.nvim_get_current_win(), "the focus stays")
      assert.equals(buf, api.nvim_get_current_buf())
      return asked, new_wins(before)
    end

    for ask_name, content in pairs({
      ["log --out=buffer"] = "1 commit of",
      ["report --out=buffer"] = "# report",
    }) do
      it(("%s, %s: opens without the focus"):format(ask_name, move_name), function()
        local asked, opened = late(asks[ask_name])
        assert.equals(1, #opened)
        assert.same({}, said)
        local shown = api.nvim_win_get_buf(opened[1])
        local lines = table.concat(api.nvim_buf_get_lines(shown, 0, -1, false), "\n")
        assert.is_truthy(lines:find(content, 1, true), lines)
        if move.beside then assert.equals(opened[1], below(asked)) end
        if ask_name == "report --out=buffer" then
          assert.equals(shown, attached, "the key of the report is in its own buffer")
        end
      end)
    end

    it(("log in the picker, %s: stays closed and says so"):format(move_name), function()
      local _, opened = late(asks["log in the picker"])
      assert.same({}, opened)
      assert.equals(0, pickers)
      assert.equals(1, #said, vim.inspect(said))
      assert.is_truthy(said[1]:find("not shown since you moved on", 1, true), said[1])
    end)
  end

  for ask_name, ask in pairs(asks) do
    it(ask_name .. ", nothing changed: opens with the focus", function()
      vim.cmd("new")
      local asked = api.nvim_get_current_win()
      ask()
      local before = api.nvim_list_wins()
      answer()
      assert.same({}, said)
      if ask_name == "log in the picker" then
        assert.equals(1, pickers)
      else
        assert.same({ api.nvim_get_current_win() }, new_wins(before))
        assert.are_not.equal(asked, api.nvim_get_current_win())
      end
    end)
  end

  -- Two answers in a row: what the first one opened has the focus, which is not the user moving on.
  for _, names in ipairs({
    { "log --out=buffer", "log --out=buffer" },
    { "log --out=buffer", "report --out=buffer" },
    { "log --out=buffer", "log in the picker" },
    { "log in the picker", "log --out=buffer" },
  }) do
    ---@param between fun(asked: integer)
    ---@return integer[] opened Windows the second answer opened
    ---@return integer front The window with the focus before it
    local function both(between)
      -- a picker that takes the focus with a float of its own, as the real one does
      package.loaded["ui.kit"].picker = function()
        api.nvim_open_win(
          api.nvim_create_buf(false, true),
          true,
          { relative = "editor", row = 1, col = 1, width = 10, height = 1 }
        )
        return {}
      end
      vim.cmd("new")
      local asked = api.nvim_get_current_win()
      asks[names[1]]()
      local first = answer
      asks[names[2]]()
      local second = answer
      first()
      local front = api.nvim_get_current_win()
      assert.are_not.equal(asked, front, "the first answer has the focus")
      between(asked)
      local before = api.nvim_list_wins()
      second()
      return new_wins(before), front
    end

    it(("%s, then %s: both open with the focus"):format(names[1], names[2]), function()
      local opened = both(function() end)
      assert.same({ api.nvim_get_current_win() }, opened)
      assert.same({}, said)
    end)

    it(("%s, then %s: another buffer in the window"):format(names[1], names[2]), function()
      local opened, front = both(function(asked)
        api.nvim_win_set_buf(asked, api.nvim_create_buf(true, false))
      end)
      local picker = names[2] == "log in the picker"
      assert.equals(picker and 0 or 1, #opened)
      assert.equals(picker and 1 or 0, #said, vim.inspect(said))
      assert.equals(front, api.nvim_get_current_win(), "the focus stays")
    end)
  end

  it("a queued report belongs to the window it was asked in, not where it starts", function()
    vim.cmd("new")
    local asked = api.nvim_get_current_win()
    asks["report --out=buffer"]()
    plugins.report({ out = "buffer", quiet = true, queue = true })
    local first = answer
    answer = nil
    vim.cmd("new")
    local gone_to = api.nvim_get_current_win()
    first()
    vim.wait(2000, function()
      return answer ~= nil
    end, 10)
    assert.is_function(answer, "the queued report was started")
    local before = api.nvim_list_wins()
    answer()
    local opened = new_wins(before)
    assert.equals(1, #opened)
    assert.equals(opened[1], below(asked))
    assert.equals(gone_to, api.nvim_get_current_win(), "the focus stays")
  end)

  it("the choice of a plugin belongs to the window it was asked in", function()
    local sources = require("gitsuite.features.plugins.sources")
    sources.of_buffer = function() end
    sources.list = function()
      return { { name = "clone" } }, nil, {}
    end
    sources.resolve = function()
      return target
    end
    local choose
    vim.ui.select = function(_, _, on_choice)
      choose = on_choice
    end
    vim.cmd("new")
    local asked = api.nvim_get_current_win()
    plugins.log(nil, { out = "buffer" })
    assert.is_function(choose, "the plugin was asked for")
    vim.cmd("new")
    local gone_to = api.nvim_get_current_win()
    choose("clone")
    local before = api.nvim_list_wins()
    answer()
    local opened = new_wins(before)
    assert.equals(1, #opened)
    assert.equals(opened[1], below(asked))
    assert.equals(gone_to, api.nvim_get_current_win(), "the focus stays")
  end)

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
