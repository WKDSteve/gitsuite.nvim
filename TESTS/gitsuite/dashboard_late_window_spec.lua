-- TESTS/gitsuite/dashboard_late_window_spec.lua -- the lists and questions of the dashboard stay open while another
-- window is entered. A file of a repository and an exported report open where the dashboard is (or was called from),
-- and never over the buffer of that other window.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")

local api = vim.api

describe("a late answer to a list of the dashboard", function()
  editor_scope.install({ manual = true })
  local kit = require("ui.kit")
  local view = require("gitsuite.features.dashboard.view")
  local real, work, answer, said, tab, before, hidden

  before_each(function()
    hidden = vim.o.hidden
    vim.o.hidden = true
    real = { select = kit.select, confirm = kit.confirm, notify = vim.notify }
    work = vim.fs.normalize(vim.fn.tempname())
    for _, repo in ipairs({ "bare", "told" }) do
      vim.fn.mkdir(work .. "/" .. repo .. "/sub", "p")
      vim.fn.writefile({ "text" }, work .. "/" .. repo .. "/sub/file.txt")
    end
    vim.fn.writefile({ "readme" }, work .. "/told/README.md")
    ---Answers with the entry whose text or name is `want`.
    kit.select = function(o)
      answer = function(want)
        for _, item in ipairs(o.items) do
          if item.name == want or item.label == want then return o.on_select(item) end
        end
        if want == "the first" then return o.on_select(o.items[1]) end
        error("not offered: " .. want)
      end
    end
    kit.confirm = function(o)
      answer = o.on_answer
    end
    vim.notify = function(msg)
      said[#said + 1] = tostring(msg)
    end
    tab, before = api.nvim_get_current_tabpage(), {}
    for _, buf in ipairs(api.nvim_list_bufs()) do
      before[buf] = true
    end
  end)

  after_each(function()
    kit.select, kit.confirm, vim.notify = real.select, real.confirm, real.notify
    editor_scope.restore()
    api.nvim_set_current_tabpage(tab)
    vim.cmd("silent! tabonly!")
    for _, buf in ipairs(api.nvim_list_bufs()) do
      if not before[buf] then pcall(api.nvim_buf_delete, buf, { force = true }) end
    end
    vim.o.hidden = hidden
    vim.fn.delete(work, "rf")
  end)

  ---@param repo string
  ---@param mode "popup"|"buffer"
  ---@param key string
  ---@param answers string[]
  ---@param interlude? fun(asked: integer)
  ---@return { asked: integer, other: integer, other_buf: integer }
  local function detour(repo, mode, key, answers, interlude)
    vim.cmd("tab split")
    vim.cmd("silent! only!")
    api.nvim_win_set_buf(0, api.nvim_create_buf(true, false))
    local at = { other = api.nvim_get_current_win(), other_buf = api.nvim_get_current_buf() }
    vim.cmd("split")
    api.nvim_win_set_buf(0, api.nvim_create_buf(true, false))
    at.asked = api.nvim_get_current_win()
    said, answer = {}, nil
    view.show(
      vim.tbl_map(function(name)
        return {
          name = name,
          path = work .. "/" .. name,
          branch = "main",
          ahead = 0,
          behind = 0,
          has_upstream = true,
          dirty = 0,
          state = "clean",
        }
      end, { "another", repo }),
      { output = mode }
    )
    for row, l in ipairs(api.nvim_buf_get_lines(0, 0, -1, false)) do
      if l:find(repo, 1, true) then api.nvim_win_set_cursor(0, { row, 0 }) end
    end
    api.nvim_feedkeys(vim.keycode(key), "x", false)
    assert.is_function(answer, "a list was opened")
    api.nvim_set_current_win(at.other)
    if interlude then interlude(at.asked) end
    for _, a in ipairs(answers) do
      answer(a)
    end
    return at
  end

  local cases = {
    ["a file of the list"] = { "bare", "<CR>", { "sub", "file.txt" }, "text" },
    ["the README"] = { "told", "<CR>", { "Open README.md" }, "readme" },
    ["a file beside the README"] = {
      "told",
      "<CR>",
      { "Browse files…", "sub", "file.txt" },
      "text",
    },
    ["an export"] = { "bare", "E", { "the first", "New buffer" }, nil },
  }

  for _, mode in ipairs({ "popup", "buffer" }) do
    for name, case in pairs(cases) do
      ---@param interlude? fun(asked: integer)
      local function run(interlude)
        return detour(case[1], mode, case[2], case[3], interlude)
      end

      it(("%s, dashboard in a %s: opens there"):format(name, mode), function()
        local at = run()
        assert.equals(
          at.other_buf,
          api.nvim_win_get_buf(at.other),
          "the other window keeps its buffer"
        )
        assert.equals(at.asked, api.nvim_get_current_win())
        local first = api.nvim_buf_get_lines(api.nvim_win_get_buf(at.asked), 0, 1, false)[1]
        if case[4] then
          assert.equals(case[4], first)
        else
          assert.is_truthy(api.nvim_buf_get_name(0):find("dashboard-export", 1, true))
        end
      end)

      it(("%s, dashboard in a %s: its window is gone"):format(name, mode), function()
        for _, interlude in ipairs({
          function(win)
            api.nvim_win_close(win, true)
          end,
          function(win)
            api.nvim_win_set_buf(win, api.nvim_create_buf(true, false))
          end,
        }) do
          local at = run(interlude)
          assert.equals(
            at.other_buf,
            api.nvim_win_get_buf(at.other),
            "the other window keeps its buffer"
          )
          assert.is_truthy(table.concat(said, "|"):find("Not opened", 1, true), vim.inspect(said))
        end
      end)
    end
  end

  it("q goes back to the row the list was opened on", function()
    for _, mode in ipairs({ "popup", "buffer" }) do
      for _, name in ipairs({ "a file of the list", "an export" }) do
        local case = cases[name]
        detour(case[1], mode, case[2], case[3])
        api.nvim_feedkeys("q", "x", false)
        local line = api.nvim_get_current_line()
        assert.is_truthy(line:find("bare", 1, true), ("%s, %s: %s"):format(mode, name, line))
      end
    end
  end)
end)
