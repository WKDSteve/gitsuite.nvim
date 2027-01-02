-- TESTS/gitsuite/dashboard_quit_spec.lua -- `q` in a split or buffer dashboard
-- (gitsuite.features.dashboard.view): it takes the dashboard off the screen as in the popup, closes
-- no window of the user's, and leaves a `q` the user bound to the dashboard's buffer alone.
--
-- No git: the records are fakes. `q` is typed, so without the mapping it starts a macro recording.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local screen = dofile(dir_of_spec .. "screen.lua")

describe("gitsuite.features.dashboard.view: q in a split or buffer dashboard", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({ { "gitsuite.util.notify", "notify", "success" } })

  local view, file, home, group

  local function show(output)
    view.show({
      {
        name = "alpha",
        path = "/fake/alpha",
        branch = "main",
        ahead = 0,
        behind = 0,
        has_upstream = true,
        dirty = 0,
        state = "clean",
        last_commit = os.time(),
      },
    }, { output = output })
    return vim.api.nvim_get_current_win()
  end

  local function dashboard()
    return vim.fn.bufnr("gitsuite://dashboard")
  end

  local function press_q()
    vim.api.nvim_feedkeys("q", "mx", false)
    local recording = vim.fn.reg_recording()
    if recording ~= "" then vim.cmd("normal! q") end
    assert.equals("", recording, "q started a macro recording")
  end

  local function legend(win)
    return vim.api.nvim_eval_statusline(vim.wo[win].statusline, { winid = win }).str
  end

  before_each(function()
    require("gitsuite.util.notify").notify = function() end
    package.loaded["gitsuite.features.dashboard.view"] = nil
    view = require("gitsuite.features.dashboard.view")
    group = vim.api.nvim_create_augroup("quit_spec", {})
    vim.cmd("tabnew") -- windows of its own; closed with everything in it afterwards
    home = vim.api.nvim_get_current_win()
    file = vim.api.nvim_get_current_buf()
    vim.api.nvim_buf_set_lines(file, 0, -1, false, { "the user's text" })
  end)

  after_each(function()
    vim.api.nvim_del_augroup_by_id(group)
    if #vim.api.nvim_list_tabpages() > 1 then vim.cmd("tabclose!") end
    for _, buf in ipairs({ dashboard(), file }) do
      if buf > 0 then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
    end
  end)

  for _, output in ipairs({ "split", "vsplit" }) do
    it(output .. ": q closes the window, and again after a second look", function()
      for _ = 1, 2 do
        local win = show(output)
        assert.are_not.equal(home, win)
        assert.equals(win, show(output), "shown again in the same window")
        assert.truthy(legend(win):find("q Close", 1, true), legend(win))
        press_q()
        assert.is_false(vim.api.nvim_win_is_valid(win), "the split is gone")
        assert.same({ home }, vim.api.nvim_tabpage_list_wins(0))
        assert.equals(file, vim.api.nvim_win_get_buf(home))
      end
    end)
  end

  it("split: as the last window it stays and shows the buffer from before", function()
    local win = show("split")
    vim.api.nvim_win_close(home, true)
    local tabs = #vim.api.nvim_list_tabpages()
    press_q()
    assert.same({ win }, vim.api.nvim_tabpage_list_wins(0))
    assert.equals(tabs, #vim.api.nvim_list_tabpages())
    assert.equals(file, vim.api.nvim_win_get_buf(win))
    assert.is_nil(vim.wo[win].statusline:find("dashboard", 1, true), "no legend is left behind")
  end)

  it("buffer: the window stays and shows the buffer from before, beside others too", function()
    vim.cmd("split")
    local win = show("buffer")
    assert.equals(dashboard(), vim.api.nvim_win_get_buf(win))
    assert.truthy(legend(win):find("q Close", 1, true), legend(win))
    press_q()
    assert.equals(2, #vim.api.nvim_tabpage_list_wins(0), "both windows are there")
    assert.equals(file, vim.api.nvim_win_get_buf(win))
  end)

  it("buffer: with nothing to go back to an empty buffer is shown", function()
    local win = show("buffer")
    vim.api.nvim_buf_delete(file, { force = true })
    press_q()
    assert.is_true(vim.api.nvim_win_is_valid(win))
    local empty = vim.api.nvim_win_get_buf(win)
    assert.are_not.equal(dashboard(), empty)
    assert.same({ "" }, vim.api.nvim_buf_get_lines(empty, 0, -1, false))
    file = empty -- wiped afterwards
  end)

  it("a split window taken over by --out=buffer is the user's: q leaves it open", function()
    local win = show("split")
    vim.api.nvim_win_set_buf(win, file)
    assert.equals(win, show("buffer"))
    press_q()
    assert.is_true(vim.api.nvim_win_is_valid(win))
    assert.equals(file, vim.api.nvim_win_get_buf(win))
  end)

  it("a q the user bound to the dashboard's buffer stays, and the legend names none", function()
    local own = 0
    vim.api.nvim_create_autocmd("FileType", {
      group = group,
      pattern = "gitsuite-dashboard",
      callback = function(args)
        vim.keymap.set("n", "q", function()
          own = own + 1
        end, { buffer = args.buf })
      end,
    })
    local win = show("split")
    press_q()
    assert.equals(1, own)
    assert.is_true(vim.api.nvim_win_is_valid(win))
    assert.is_nil(legend(win):find("q Close", 1, true), legend(win))
    assert.truthy(legend(win):find("? Keys", 1, true), legend(win))
  end)

  it("the legend stays whole at 80 columns", function()
    local win = show("split")
    screen.resize(80)
    local text = legend(win)
    screen.restore()
    assert.is_true(vim.fn.strdisplaywidth(text) <= 80, text)
    assert.truthy(text:find("q Close  │  ? Keys", 1, true), text)
  end)
end)
