-- TESTS/gitsuite/dashboard_header_spec.lua -- the dashboard's column header and the row under
-- the cursor (gitsuite.features.dashboard.view): whichever line a repository is drawn on, a row key
-- there acts on that repository, also after `s` re-sorted the rows.
--
-- No git: the records are fakes and the window is the current one, at a fixed size.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("gitsuite.features.dashboard.view: rows and the column header", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { "gitsuite.util.notify", "notify", "success" },
    { "gitsuite.features.dashboard.status", "dashboard_one" },
  })

  local view

  ---@param name string
  ---@param age integer Seconds since the last commit
  ---@return RepoDashboardRecord
  local function record(name, age)
    return {
      name = name,
      path = "/fake/" .. name,
      branch = "main",
      ahead = 0,
      behind = 0,
      has_upstream = true,
      dirty = 0,
      state = "clean",
      last_commit = os.time() - age,
    }
  end

  local function bufnr()
    return vim.fn.bufnr("gitsuite://dashboard")
  end

  local function lines()
    return vim.api.nvim_buf_get_lines(bufnr(), 0, -1, false)
  end

  ---Buffer line (1-based) the repository `name` is drawn on.
  ---@param name string
  ---@return integer
  local function line_of(name)
    for i, l in ipairs(lines()) do
      if l:find(" " .. name .. " ", 1, true) then return i end
    end
    error("no row for " .. name .. ":\n" .. table.concat(lines(), "\n"))
  end

  local function press(lhs, line)
    if line then vim.api.nvim_win_set_cursor(0, { line, 0 }) end
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "n")) do
      if m.lhs == lhs then
        m.callback()
        return
      end
    end
    error("no dashboard mapping for " .. lhs)
  end

  local records, win, scratch, asked

  before_each(function()
    require("gitsuite.util.notify").notify = function() end
    -- The row re-read (`r`): recorded, no git. The view binds it when it loads.
    asked = {}
    require("gitsuite.features.dashboard.status").dashboard_one = function(path)
      asked[#asked + 1] = path
    end
    package.loaded["gitsuite.features.dashboard.view"] = nil
    view = require("gitsuite.features.dashboard.view")
    -- A float of a fixed size: sizing the only window would move 'cmdheight'.
    scratch = vim.api.nvim_create_buf(false, true)
    win = vim.api.nvim_open_win(scratch, true, {
      relative = "editor",
      row = 0,
      col = 0,
      width = 100,
      height = 10,
    })
    -- Discovery order differs from name order, so `s` moves every row.
    records = { record("zulu", 60), record("alpha", 7200), record("mike", 86400) }
    view.show(records, { output = "buffer" })
  end)

  local other -- a buffer a case opened in the dashboard's window

  after_each(function()
    local buf = bufnr()
    pcall(vim.api.nvim_win_close, win, true)
    if buf ~= -1 then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
    pcall(vim.api.nvim_buf_delete, scratch, { force = true })
    if other then pcall(vim.api.nvim_buf_delete, other, { force = true }) end
    other = nil
  end)

  ---`m` on the line a repository is drawn on marks exactly that repository.
  local function assert_rows_map_to_their_records()
    for _, name in ipairs({ "zulu", "alpha", "mike" }) do
      press("m", line_of(name))
      assert.truthy(view.summary(records):find("1 marked", 1, true), view.summary(records))
      assert.equals(
        "✓",
        lines()[line_of(name)]:sub(1, #"✓"),
        "the tick sits on " .. name .. "'s row"
      )
      press("m", line_of(name))
      assert.is_nil(view.summary(records):find("marked", 1, true), view.summary(records))
    end
  end

  it("a row key acts on the repository drawn on that line", function()
    assert_rows_map_to_their_records()
  end)

  it("r re-reads the repository drawn on that line", function()
    for _, name in ipairs({ "zulu", "alpha", "mike" }) do
      press("r", line_of(name))
    end
    assert.same({ "/fake/zulu", "/fake/alpha", "/fake/mike" }, asked)
  end)

  ---What the winbar of the dashboard window draws right now.
  local function bar()
    return vim.api.nvim_eval_statusline(vim.wo[win].winbar, { winid = win, use_winbar = true }).str
  end

  local function header()
    return vim.b[bufnr()].gitsuite_dashboard_header
  end

  it("the buffer holds only the rows; the header is the winbar", function()
    assert.equals(#records, #lines(), "one line per repository, no header line")
    assert.truthy(lines()[1]:find(" zulu ", 1, true), lines()[1])
    assert.truthy(header():find("REPOSITORY", 1, true), header())
    assert.truthy(header():find("LAST COMMIT", 1, true), header())
    assert.equals(header(), bar())
  end)

  it("the header scrolls sideways with the rows and never overflows the window", function()
    vim.api.nvim_win_call(win, function()
      vim.fn.winrestview({ leftcol = 4 })
    end)
    assert.equals(header():sub(5), bar())

    vim.api.nvim_win_set_config(win, { width = 20 })
    assert.equals(header():sub(5, 24), bar(), "cut to the window, not by Neovim from the left")
  end)

  it("a number column indents the header by its width", function()
    vim.wo[win].number = true
    local textoff = vim.fn.getwininfo(win)[1].textoff
    assert.is_true(textoff > 0)
    assert.equals((" "):rep(textoff) .. header():sub(1, 100 - textoff), bar())
  end)

  it("the key legend moves to the window's statusline", function()
    local legend = vim.api.nvim_eval_statusline(vim.wo[win].statusline, { winid = win }).str
    assert.truthy(legend:find("m Mark", 1, true), legend)
    assert.truthy(legend:find("? Keys", 1, true), legend)
    assert.is_true(vim.fn.strdisplaywidth(legend) <= 100, legend)
  end)

  it("the legend writes Ctrl keys as Neovim does, <C-l> and not ^L", function()
    -- Room for every entry: a float is never wider than the editor.
    local columns = vim.o.columns
    vim.o.columns = 240
    local ok, err = pcall(function()
      vim.api.nvim_win_set_config(win, { width = 240 })
      local legend = vim.api.nvim_eval_statusline(vim.wo[win].statusline, { winid = win }).str
      assert.truthy(legend:find("<C-l>/→ Next", 1, true), legend)
      assert.truthy(legend:find("<C-h>/← Prev", 1, true), legend)
      assert.is_nil(legend:find("^", 1, true), legend)
    end)
    vim.o.columns = columns
    assert(ok, err)
  end)

  it(
    "another buffer in the dashboard's window shows no dashboard bars, and :b brings them back",
    function()
      local wo = function(name)
        return vim.api.nvim_get_option_value(name, { win = win })
      end
      local global = function(name)
        return vim.api.nvim_get_option_value(name, { scope = "global" })
      end
      assert.truthy(wo("winbar"):find("header()", 1, true), "the dashboard has its header")
      -- The dashboard's bars are its window's own: the global values (what every other window shows) stay clean.
      assert.is_nil(
        global("winbar"):find("dashboard", 1, true),
        "the global winbar: " .. global("winbar")
      )
      assert.is_nil(
        global("statusline"):find("dashboard", 1, true),
        "the global statusline: " .. global("statusline")
      )
      -- A buffer that was never in this window gets the window's global values, not the dashboard's local ones
      -- (checked 2026-11-28 on Neovim 0.12: `nvim_set_option_value(..., { win = 0 })` sets the local value only).
      vim.api.nvim_win_call(win, function()
        vim.cmd("enew")
        other = vim.api.nvim_get_current_buf()
      end)
      assert.equals(other, vim.api.nvim_win_get_buf(win), "the window shows the other buffer")
      assert.is_nil(
        wo("winbar"):find("dashboard", 1, true),
        "no dashboard winbar over another buffer"
      )
      assert.is_nil(
        wo("statusline"):find("dashboard", 1, true),
        "no dashboard legend under another buffer"
      )
      -- Back to the dashboard in the same window: both bars again.
      vim.api.nvim_win_set_buf(win, bufnr())
      assert.truthy(wo("winbar"):find("header()", 1, true), "the header comes back")
      assert.truthy(wo("statusline"):find("legend()", 1, true), "the legend comes back")
    end
  )

  it("a split keeps its legend when a statusline plugin writes every window", function()
    vim.api.nvim_win_close(win, true)
    local left = vim.api.nvim_get_current_win()
    local before = vim.wo[left].statusline
    view.show(records, { output = "split" })
    local split = vim.fn.bufwinid(bufnr())
    local ok, err = pcall(function()
      assert.is_true(split ~= -1 and split ~= left, "a window of its own")
      local legend = vim.wo[split].statusline
      assert.truthy(legend:find("legend()", 1, true), legend)
      for _, w in ipairs({ left, split }) do
        vim.api.nvim_set_option_value("statusline", "PLUGIN", { win = w })
      end
      -- Neovim draws the winbar along with the statusline.
      vim.api.nvim_eval_statusline(vim.wo[split].winbar, { winid = split, use_winbar = true })
      assert.is_true(
        vim.wait(2000, function()
          return vim.wo[split].statusline == legend
        end, 5),
        "the split shows " .. vim.wo[split].statusline
      )
      assert.equals("PLUGIN", vim.wo[left].statusline, "the other window keeps the plugin's line")
    end)
    pcall(vim.api.nvim_win_close, split, true)
    vim.api.nvim_set_option_value("statusline", before, { win = left })
    assert(ok, err)
  end)

  it("is read-only in a split too, also when the split is asked for again", function()
    vim.api.nvim_win_close(win, true)
    -- A buffer of its own: the one of `before_each` is read-only already.
    vim.api.nvim_buf_delete(bufnr(), { force = true })
    local split
    local ok, err = pcall(function()
      for _ = 1, 2 do
        view.show(records, { output = "split" })
        split = vim.fn.bufwinid(bufnr())
        assert.is_true(split ~= -1, "a window of its own")
        assert.is_true(line_of("alpha") > 0)
        assert.is_false(vim.bo[bufnr()].modifiable)
      end
    end)
    pcall(vim.api.nvim_win_close, split, true)
    assert(ok, err)
  end)

  it("in the popup the key legend is the border's footer, fitted to the width", function()
    view.show(records, { output = "popup" })
    local popup = vim.api.nvim_get_current_win()
    local ok, err = pcall(function()
      local cfg = vim.api.nvim_win_get_config(popup)
      assert.is_true(cfg.relative ~= "", "a float")
      local text = {}
      for _, chunk in ipairs(cfg.footer or {}) do
        text[#text + 1] = chunk[1]
      end
      local footer = table.concat(text)
      assert.truthy(footer:find("? Keys", 1, true), footer)
      assert.is_true(vim.fn.strdisplaywidth(footer) <= cfg.width, footer)
      local wb = vim.api.nvim_eval_statusline(vim.wo[popup].winbar, {
        winid = popup,
        use_winbar = true,
      }).str
      assert.truthy(wb:find("REPOSITORY", 1, true), wb)
      assert.equals(#records + 1, cfg.height, "the rows plus the winbar")
    end)
    pcall(vim.api.nvim_win_close, popup, true)
    assert(ok, err)
  end)

  it("the popup and its key legend follow a change of the editor's width", function()
    local columns = vim.o.columns
    vim.o.columns = 120
    view.show({ record(("long-name-"):rep(8), 60), record("mike", 7200) }, { output = "popup" })
    local popup = vim.api.nvim_get_current_win()
    local function width()
      return vim.api.nvim_win_get_config(popup).width
    end
    local ok, err = pcall(function()
      local wide = width()
      assert.is_true(wide > 46, "wider than the narrow editor below: " .. wide)
      vim.o.columns = 50
      vim.api.nvim_exec_autocmds("VimResized", {})
      assert.equals(46, width())
      local footer = {}
      for _, chunk in ipairs(vim.api.nvim_win_get_config(popup).footer) do
        footer[#footer + 1] = chunk[1]
      end
      local text = table.concat(footer)
      assert.truthy(text:find("? Keys", 1, true), text)
      assert.is_true(vim.fn.strdisplaywidth(text) <= 46, text)
      vim.o.columns = 120
      vim.api.nvim_exec_autocmds("VimResized", {})
      assert.equals(wide, width())
    end)
    pcall(vim.api.nvim_win_close, popup, true)
    vim.o.columns = columns
    assert(ok, err)
  end)

  it("follows a column that appears: the header is rewritten on every redraw", function()
    assert.is_nil(header():find("SYNC", 1, true), header())
    records[2].ahead = 3
    press("m", line_of("alpha")) -- any redraw
    assert.truthy(header():find("SYNC", 1, true), header())
    assert.equals(header(), bar())
  end)

  it("after s re-sorts, every row still acts on the repository drawn on it", function()
    local before = line_of("zulu")
    press("s")
    assert.is_not.equal(before, line_of("zulu"), "the sort moved zulu")
    assert_rows_map_to_their_records()
  end)
end)
