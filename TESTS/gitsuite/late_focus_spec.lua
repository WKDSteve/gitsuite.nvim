-- TESTS/gitsuite/late_focus_spec.lua -- what opens once git answered, for a user who is somewhere else by then: the
-- quickfix list of `:Git status quickfix|lint`, the commit message window of the panel and the report tab open, but do
-- not take the focus. No git runs: each case answers when it says so.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")

local api = vim.api

---@param code integer
---@param stdout string
---@return table
local function result(code, stdout)
  return { code = code, stdout = stdout, stderr = "" }
end

-- Ways of not being where it was asked any more.
local moves = {
  ["another window"] = function()
    vim.cmd("new")
  end,
  ["another tab page"] = function()
    vim.cmd("tabnew")
  end,
  ["another buffer in the same window"] = function(asked)
    api.nvim_win_set_buf(asked, api.nvim_create_buf(true, false))
  end,
  ["the window closed"] = function(asked)
    vim.cmd("new")
    api.nvim_win_close(asked, true)
  end,
  ["typing in the same window"] = function()
    api.nvim_get_mode = function()
      return { mode = "i", blocking = false }
    end
  end,
}

describe("a late answer of git", function()
  editor_scope.install()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { api, "nvim_get_mode" },
    { "gitsuite.util.gitq", "all", "run" },
    { "gitsuite.util.notify", "info", "warn", "error" },
    { "lib.nvim.git", "commit_async" },
  })

  local answer, said

  before_each(function()
    require("gitsuite.config").setup({})
    answer, said = nil, {}
    local notify = require("gitsuite.util.notify")
    for _, level in ipairs({ "info", "warn", "error" }) do
      notify[level] = function(msg)
        said[#said + 1] = msg
      end
    end
    vim.fn.setqflist({}, "r", { items = {} })
  end)

  ---Ask from a new window, go on, let git answer: the focus is where the user went.
  ---@param ask fun()
  ---@param go fun(asked: integer)
  ---@return integer asked
  local function late(ask, go)
    vim.cmd("new")
    local asked = api.nvim_get_current_win()
    ask()
    assert.is_function(answer, "git was asked")
    go(asked)
    local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    answer()
    assert.equals(win, api.nvim_get_current_win(), "the focus stays")
    assert.equals(buf, api.nvim_get_current_buf())
    return asked
  end

  ---@return integer|nil winid The quickfix window, in whatever tab page
  local function quickfix_window()
    for _, win in ipairs(api.nvim_list_wins()) do
      if vim.fn.win_gettype(win) == "quickfix" then return win end
    end
  end

  describe("in the quickfix list", function()
    local asks = {
      quickfix = function()
        require("gitsuite.features.status").quickfix()
      end,
      lint = function()
        require("gitsuite.features.status.gates").lint()
      end,
    }
    local ns = api.nvim_create_namespace("gitsuite_late_focus_spec")
    local root, file_buf

    before_each(function()
      root = vim.fs.normalize(vim.fn.tempname())
      -- `lint` lists the diagnostics of changed files that are open.
      file_buf = api.nvim_create_buf(true, false)
      api.nvim_buf_set_name(file_buf, root .. "/a.lua")
      vim.diagnostic.set(ns, file_buf, { { lnum = 0, col = 0, message = "bad" } })
      require("gitsuite.util.gitq").all = function(_, on_done)
        answer = function()
          on_done({ result(0, root .. "\n"), result(0, "?? a.lua\0") })
        end
      end
    end)

    after_each(function()
      vim.diagnostic.reset(ns)
      vim.cmd("cclose")
    end)

    for name, ask in pairs(asks) do
      for move_name, go in pairs(moves) do
        it(("%s, %s: opens without the focus"):format(name, move_name), function()
          local asked = late(ask, go)
          assert.equals(1, #vim.fn.getqflist(), vim.inspect(said))
          local list = quickfix_window()
          assert.is_not_nil(list, "the list is open")
          if api.nvim_win_is_valid(asked) then
            assert.equals(api.nvim_win_get_tabpage(asked), api.nvim_win_get_tabpage(list))
          end
        end)
      end

      it(name .. ", nothing changed: opens with the focus", function()
        ask()
        answer()
        assert.equals(quickfix_window(), api.nvim_get_current_win(), vim.inspect(said))
      end)
    end
  end)

  describe("in the commit message window", function()
    local commit = require("gitsuite.features.ui.panel.commit")
    local root

    before_each(function()
      root = vim.fs.normalize(vim.fn.tempname())
      require("gitsuite.util.gitq").run = function(_, _, on_done)
        answer = function()
          on_done(result(1, ""))
        end
      end
    end)

    after_each(function()
      vim.cmd("stopinsert")
      local c = commit.find(root, false)
      if c then api.nvim_buf_delete(c.bufnr, { force = true }) end
    end)

    local function ask()
      commit.open(root, { staged = { { path = "a.txt", code = "M ", mark = "M" } } })
    end

    for move_name, go in pairs(moves) do
      it(move_name .. ": opens without the focus and says so", function()
        late(ask, go)
        local c = assert(commit.find(root, false))
        assert.is_true(api.nvim_win_is_valid(c.winid), "the window is open")
        assert.equals(1, #said, vim.inspect(said))
        assert.is_truthy(said[1]:find("message window is open", 1, true), said[1])
      end)
    end

    it("nothing changed: opens with the focus", function()
      ask()
      answer()
      assert.equals(assert(commit.find(root, false)).winid, api.nvim_get_current_win())
      assert.same({}, said)
    end)

    ---Write the message, close its window as `:wq` does, let the commit fail.
    ---@param go fun()
    ---@return integer winid The window that came back
    ---@return integer win The window the user was in before
    local function fail_after(go)
      vim.cmd("new")
      ask()
      answer()
      vim.cmd("stopinsert")
      local c = assert(commit.find(root, false))
      local failed
      require("lib.nvim.git").commit_async = function(_, _, on_done)
        failed = function()
          on_done(false, "hook says no")
        end
      end
      api.nvim_buf_set_lines(c.bufnr, 0, 1, false, { "subject" })
      api.nvim_buf_call(c.bufnr, function()
        vim.cmd("write")
      end)
      assert.is_function(failed, "the commit was started")
      api.nvim_win_close(c.winid, true)
      assert(vim.wait(2000, function()
        return c.left ~= nil
      end, 10))
      go()
      local win = api.nvim_get_current_win()
      failed()
      assert.is_true(api.nvim_win_is_valid(c.winid), "the window is back")
      return c.winid, win
    end

    it("a failed commit brings it back with the focus for who waited", function()
      local back = fail_after(function() end)
      assert.equals(back, api.nvim_get_current_win())
    end)

    it("a failed commit brings it back without the focus for who went on", function()
      local _, win = fail_after(function()
        vim.cmd("new")
      end)
      assert.equals(win, api.nvim_get_current_win())
    end)
  end)
end)

describe("a late report of :Git plugins report", function()
  -- window.reset() first: it deletes the WinClosed handler before the report tab is closed.
  editor_scope.install({ manual = true })
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { api, "nvim_get_mode" },
    { "gitsuite.util.notify", "info" },
  })

  local ui, window, report, said

  before_each(function()
    for _, mod in ipairs({ "", ".window", ".keys", ".render", ".model" }) do
      package.loaded["gitsuite.features.plugins.report_ui" .. mod] = nil
    end
    ui = require("gitsuite.features.plugins.report_ui")
    window = require("gitsuite.features.plugins.report_ui.window")
    window.set_seen_path(vim.fn.tempname() .. "/plugins_seen.json")
    report = dofile(dir_of_spec .. "../fixtures/report_ui_report.lua")
    said = {}
    require("gitsuite.util.notify").info = function(msg)
      said[#said + 1] = msg
    end
  end)

  after_each(function()
    window.reset()
    editor_scope.restore()
  end)

  ---@param go fun(asked: integer)
  ---@return table state The report tab's
  local function late(go)
    local place = require("gitsuite.features.plugins.view").asked_here()
    go(place.win)
    local win, buf = api.nvim_get_current_win(), api.nvim_get_current_buf()
    ui.open(report, { place = place })
    assert.equals(win, api.nvim_get_current_win(), "the focus stays")
    assert.equals(buf, api.nvim_get_current_buf())
    return window.state()
  end

  for move_name, go in pairs(moves) do
    it(move_name .. ": the tab is made behind the current one", function()
      vim.cmd("new")
      local tabs = api.nvim_list_tabpages()
      local S = late(go)
      assert.is_false(vim.tbl_contains(tabs, S.tab), "a tab page of its own")
      assert.are_not.equal(api.nvim_get_current_tabpage(), S.tab)
      assert.equals(2, #api.nvim_tabpage_list_wins(S.tab), "the list and its preview")
      assert.equals(S.list_buf, api.nvim_win_get_buf(S.list_win))
      assert.is_true(vim.wo[S.list_win].winfixbuf)
      assert.is_true(api.nvim_buf_line_count(S.list_buf) > 1, "it is filled")
      assert.equals(1, #said, vim.inspect(said))
      assert.is_truthy(said[1]:find("it is in tab page", 1, true), said[1])
    end)
  end

  it("a tab that is there already is filled behind the current one", function()
    ui.open(report)
    local tab = window.state().tab
    vim.cmd("tabprevious")
    local tabs = #api.nvim_list_tabpages()
    local S = late(function()
      vim.cmd("new")
    end)
    assert.equals(tab, S.tab)
    assert.equals(tabs, #api.nvim_list_tabpages())
  end)

  it("nothing changed: opens with the focus", function()
    ui.open(report, { place = require("gitsuite.features.plugins.view").asked_here() })
    assert.equals(window.state().list_win, api.nvim_get_current_win())
    assert.same({}, said)
  end)

  it("being in the report tab is no moving on", function()
    local place = require("gitsuite.features.plugins.view").asked_here()
    ui.open(report)
    ui.open(report, { place = place })
    assert.equals(window.state().list_win, api.nvim_get_current_win())
    assert.same({}, said)
  end)
end)
