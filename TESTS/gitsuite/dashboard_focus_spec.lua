-- TESTS/gitsuite/dashboard_focus_spec.lua -- the user works on in another window, or closes the dashboard, while
-- `:Git dashboard` still reads the repositories: the table goes where it was asked for, the window the user is in
-- keeps its cursor, its buffer and the focus, and nothing opens again that was closed.
--
-- No git: the scan and the status of a row are fakes, answered by hand.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("gitsuite.features.dashboard: the user is elsewhere when the scan is through", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { "gitsuite.util.notify", "notify", "success" },
    { "gitsuite.features.dashboard.status", "scan", "dashboard_detail" },
  })

  local dashboard, home, other, answer, detail, buffers

  local function rec(name)
    return {
      name = name,
      path = "/fake/" .. name,
      branch = "main",
      ahead = 0,
      behind = 0,
      has_upstream = true,
      dirty = 0,
      state = "clean",
      last_commit = os.time(),
    }
  end

  ---@param filetype string|nil
  ---@return integer[]
  local function windows(filetype)
    return vim.tbl_filter(function(w)
      return vim.bo[vim.api.nvim_win_get_buf(w)].filetype == (filetype or "gitsuite-dashboard")
    end, vim.api.nvim_list_wins())
  end

  ---The user goes on in a window with five lines, the cursor on the fourth.
  local function work_elsewhere()
    vim.api.nvim_set_current_win(other)
    vim.api.nvim_win_set_cursor(other, { 4, 2 })
  end

  local function assert_undisturbed()
    assert.equals(other, vim.api.nvim_get_current_win(), "the focus stays")
    assert.same({ 4, 2 }, vim.api.nvim_win_get_cursor(other), "so does the cursor")
    assert.equals("line 1", vim.api.nvim_buf_get_lines(0, 0, 1, false)[1], "and the buffer")
  end

  before_each(function()
    require("gitsuite.util.notify").notify = function() end
    require("gitsuite.config").setup({ dashboard = { fetch_on_open = false } })
    package.loaded["gitsuite.features.dashboard.view"] = nil
    dashboard = require("gitsuite.features.dashboard")
    local status = require("gitsuite.features.dashboard.status")
    status.scan = function(_, on_done)
      answer = on_done
    end
    status.dashboard_detail = function(_, on_done)
      detail = on_done
    end
    buffers = vim.api.nvim_list_bufs()
    vim.cmd("tabnew")
    home = vim.api.nvim_get_current_win()
    vim.cmd("vnew")
    other = vim.api.nvim_get_current_win()
    vim.api.nvim_buf_set_lines(
      0,
      0,
      -1,
      false,
      { "line 1", "line 2", "line 3", "line 4", "line 5" }
    )
    vim.bo.modified = false
    vim.api.nvim_set_current_win(home)
  end)

  after_each(function()
    for _, ft in ipairs({ "gitsuite-dashboard", "gitsuite-dashboard-empty" }) do
      for _, w in ipairs(windows(ft)) do
        if vim.api.nvim_win_get_config(w).relative ~= "" then vim.api.nvim_win_close(w, true) end
      end
    end
    if #vim.api.nvim_list_tabpages() > 1 then vim.cmd("tabclose!") end
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if not vim.tbl_contains(buffers, buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
    end
  end)

  it("popup: the cursor is set in the dashboard, not in the current window", function()
    dashboard.show("/fake", "popup")
    work_elsewhere()
    answer({ rec("a"), rec("b") }, {})
    assert.equals(1, #windows())
    assert_undisturbed()
  end)

  it("popup: closed during the scan it stays closed", function()
    dashboard.show("/fake", "popup")
    vim.api.nvim_win_close(windows()[1], true)
    work_elsewhere()
    answer({ rec("a") }, {})
    assert.same({}, windows())
    assert_undisturbed()
  end)

  it("popup: closed during a scan that finds nothing, no empty state pops up", function()
    dashboard.show("/fake", "popup")
    vim.api.nvim_win_close(windows()[1], true)
    work_elsewhere()
    answer({}, { "No git repositories found in /fake" })
    assert.same({}, windows("gitsuite-dashboard-empty"))
    assert_undisturbed()
  end)

  it("popup: a dashboard opened after the closed one is shown", function()
    dashboard.show("/fake", "popup")
    local first = answer
    vim.api.nvim_win_close(windows()[1], true)
    dashboard.show("/fake", "popup")
    first({ rec("a") }, {})
    answer({ rec("b") }, {})
    assert.equals(1, #windows())
    local text = vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(windows()[1]), 0, -1, false)
    assert.truthy(text[1]:find("b", 1, true), text[1])
  end)

  it(
    "popup: a closed scan that finds nothing leaves the dashboard opened after it alone",
    function()
      dashboard.show("/fake", "popup")
      local first = answer
      vim.api.nvim_win_close(windows()[1], true)
      dashboard.show("/fake", "popup")
      local second = windows()
      first({}, { "No git repositories found in /fake" })
      assert.equals(1, #second)
      assert.same(second, windows())
      answer({ rec("b") }, {})
      assert.same(second, windows())
    end
  )

  it("buffer: the window it was asked in shows it", function()
    dashboard.show("/fake", "buffer")
    work_elsewhere()
    answer({ rec("a"), rec("b") }, {})
    assert.same({ home }, windows())
    assert_undisturbed()
  end)

  for _, output in ipairs({ "split", "vsplit" }) do
    it(output .. ": it opens beside the window it was asked in", function()
      dashboard.show("/fake", output)
      work_elsewhere()
      answer({ rec("a"), rec("b") }, {})
      assert.equals(1, #windows())
      local at, from = vim.fn.win_screenpos(windows()[1]), vim.fn.win_screenpos(home)
      assert.equals(from[output == "split" and 2 or 1], at[output == "split" and 2 or 1])
      assert.is_true(vim.w[windows()[1]].gitsuite_dashboard_split)
      assert_undisturbed()
    end)

    it(output .. ": the focus goes to it when the user stayed", function()
      dashboard.show("/fake", output)
      answer({ rec("a") }, {})
      assert.same({ vim.api.nvim_get_current_win() }, windows())
    end)
  end

  for _, output in ipairs({ "buffer", "split" }) do
    it(output .. ": nothing happens when that window is closed by then", function()
      dashboard.show("/fake", output)
      work_elsewhere()
      vim.api.nvim_win_close(home, true)
      answer({ rec("a") }, {})
      assert.same({}, windows())
      assert_undisturbed()
    end)
  end

  it("S: the status popup does not come once the dashboard is closed", function()
    dashboard.show("/fake", "popup")
    answer({ rec("a") }, {})
    vim.api.nvim_set_current_win(windows()[1])
    vim.api.nvim_feedkeys("S", "mx", false)
    assert.is_function(detail)
    vim.api.nvim_win_close(windows()[1], true)
    work_elsewhere()
    detail({ "clean" })
    local ran = false
    vim.schedule(function()
      ran = true
    end)
    assert.is_true(vim.wait(5000, function()
      return ran
    end))
    assert.same({}, windows("gitsuite-dashboard-detail"))
    assert_undisturbed()
  end)
end)
