-- TESTS/gitsuite/dashboard_empty_spec.lua -- the dashboard's empty state
-- (gitsuite.features.dashboard.empty): with nothing to show, `:Git dashboard` keeps its window and
-- says why (no root, a missing one, a file, one without repositories), and its `a` searches the
-- usual places, suggests a root and uses it for the session only once one is picked.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")

describe("gitsuite.features.dashboard: the empty state", function()
  editor_scope.install()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { "gitsuite.util.notify", "notify", "success" },
    { vim, "notify" },
  })

  local WAIT_MS = 20000
  local config = require("gitsuite.config")
  local repos = require("gitsuite.features.dashboard.repos")
  local root_state = require("gitsuite.state.dashboard_root")
  local empty = require("gitsuite.features.dashboard.empty")
  local dashboard = require("gitsuite.features.dashboard")
  local root
  local notes

  before_each(function()
    root = vim.fs.normalize(vim.fn.tempname()) .. "-empty"
    vim.fn.mkdir(root, "p")
    notes = {}
    -- modules that took `notify` at load time reach vim.notify
    local function note(msg)
      notes[#notes + 1] = tostring(msg)
    end
    require("gitsuite.util.notify").notify = note
    vim.notify = note
    root_state.clear()
  end)

  after_each(function()
    empty.close()
    root_state.clear()
    config.setup({})
    pcall(vim.fn.delete, root, "rf")
  end)

  ---@return string text of every floating window
  local function floattext()
    local out = {}
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_config(w).relative ~= "" then
        out[#out + 1] =
          table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
      end
    end
    return table.concat(out, "\n")
  end

  ---@return string legend of the empty state's bottom border
  local function footer()
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "gitsuite-dashboard-empty" then
        local out = {}
        for _, chunk in ipairs(vim.api.nvim_win_get_config(w).footer or {}) do
          out[#out + 1] = chunk[1]
        end
        return vim.trim(table.concat(out))
      end
    end
    return ""
  end

  ---@param text string
  local function wait_text(text)
    local ok = vim.wait(WAIT_MS, function()
      return floattext():find(text, 1, true) ~= nil
    end, 20)
    assert(ok, ("no %q in:\n%s"):format(text, floattext()))
  end

  ---@param name string
  local function git_init(name)
    vim.fn.mkdir(vim.fs.dirname(root .. "/" .. name), "p")
    local res = vim.system({ "git", "init", "-q", root .. "/" .. name }, { text = true }):wait()
    assert(res.code == 0, res.stderr)
  end

  describe("diagnose", function()
    it("unset: no base_dir and no $REPOS_DIR", function()
      config.setup({ dashboard = { base_dir = "" } })
      assert.same({ reason = "unset" }, repos.diagnose(nil))
    end)

    it("missing / not a directory / no repositories / fine", function()
      assert.equals("missing", repos.diagnose(root .. "/nope").reason)
      vim.fn.writefile({ "x" }, root .. "/file")
      assert.equals("not_directory", repos.diagnose(root .. "/file").reason)
      vim.fn.mkdir(root .. "/plain/sub", "p")
      local d = repos.diagnose(root .. "/plain")
      assert.equals("no_repos", d.reason)
      assert.equals(root .. "/plain", vim.fs.normalize(d.base_dir))
      vim.fn.mkdir(root .. "/plain/sub/.git", "p")
      assert.is_nil(repos.diagnose(root .. "/plain"))
    end)

    it("the root accepted this session wins over base_dir, an explicit dir over both", function()
      config.setup({ dashboard = { base_dir = root .. "/configured" } })
      root_state.set(root .. "/accepted", {})
      assert.equals(root .. "/accepted", vim.fs.normalize(repos.resolve_base_dir(nil)))
      assert.equals(
        root .. "/explicit",
        vim.fs.normalize(repos.resolve_base_dir(root .. "/explicit"))
      )
    end)
  end)

  describe(":Git dashboard with nothing to show", function()
    local cases = {
      { name = "no root configured", base = "", reason = "unset", root_line = "(none)" },
      { name = "a missing root", base = "/nope", reason = "missing" },
      { name = "a root that is a file", base = "/file", reason = "not_directory" },
      { name = "a root without repositories", base = "/plain", reason = "no_repos" },
    }
    for _, c in ipairs(cases) do
      it(c.name .. ": the window says so, names the root and how to set one", function()
        vim.fn.writefile({ "x" }, root .. "/file")
        vim.fn.mkdir(root .. "/plain/sub", "p")
        local base = c.base == "" and "" or root .. c.base
        config.setup({ dashboard = { base_dir = base } })
        dashboard.show(nil, "popup")
        wait_text(empty.REASONS[c.reason])
        assert.is_true(empty.is_open())
        local text = floattext()
        assert.is_truthy(text:find("Root:  " .. (c.root_line or ""), 1, true))
        if c.base ~= "" then assert.is_truthy(vim.fs.normalize(text):find(base, 1, true)) end
        assert.is_truthy(text:find("REPOS_DIR", 1, true))
        assert.is_truthy(text:find("dashboard = { base_dir", 1, true))
        assert.equals("a Search usual places  │  R Try again  │  q Close", footer())
        -- the window is the news: no second notification about the same refusal
        for _, n in ipairs(notes) do
          assert.is_falsy(n:find("could not be read", 1, true), n)
        end
      end)
    end

    it("--out=path still only notifies: no window opens", function()
      config.setup({ dashboard = { base_dir = "" } })
      dashboard.show(nil, "path", root .. "/out.txt")
      vim.wait(200)
      assert.is_false(empty.is_open())
      assert.is_true(#notes > 0)
    end)

    it("q closes it", function()
      config.setup({ dashboard = { base_dir = "" } })
      dashboard.show(nil, "popup")
      wait_text(empty.REASONS.unset)
      vim.api.nvim_feedkeys("q", "x", false)
      assert.is_true(vim.wait(2000, function()
        return not empty.is_open()
      end))
    end)
  end)

  describe("a: the auto-scan", function()
    it("suggests a root, takes it over only on 1, and the dashboard opens on it", function()
      git_init("place/alpha")
      git_init("place/beta")
      config.setup({
        dashboard = { base_dir = "", autoscan = { roots = { root .. "/place" } } },
      })
      dashboard.show(nil, "popup")
      wait_text(empty.REASONS.unset)
      vim.api.nvim_feedkeys("a", "x", false)
      wait_text("Suggested root")
      assert.is_truthy(vim.fs.normalize(floattext()):find("1  " .. root .. "/place", 1, true))
      assert.equals("1 Use root  │  a Search again  │  R Try again  │  q Close", footer())
      -- shown, not taken over
      assert.is_nil(root_state.get())
      vim.api.nvim_feedkeys("1", "x", false)
      assert.is_true(vim.wait(WAIT_MS, function()
        return root_state.get() ~= nil
      end))
      assert.equals(root .. "/place", vim.fs.normalize(root_state.get().base_dir))
      local hint = table.concat(notes, "\n")
      assert.is_truthy(hint:find("To keep it", 1, true), hint)
      -- the dashboard proper, with both repositories
      wait_text("alpha")
      wait_text("beta")
      -- the rows are placeholders until each read is back; closing earlier leaves the reads to
      -- land in the next test
      assert.is_true(vim.wait(WAIT_MS, function()
        for _, w in ipairs(vim.api.nvim_list_wins()) do
          local title = vim.api.nvim_win_get_config(w).title
          if type(title) == "table" then
            for _, chunk in ipairs(title) do
              if tostring(chunk[1]):find("scanning", 1, true) then return false end
            end
          end
        end
        return true
      end, 20))
      assert.is_false(empty.is_open())
      vim.cmd("normal q")
    end)

    it("nothing found: says where it looked and how to name other places", function()
      vim.fn.mkdir(root .. "/place/nothing", "p")
      config.setup({
        dashboard = { base_dir = "", autoscan = { roots = { root .. "/place" } } },
      })
      dashboard.show(nil, "popup")
      wait_text(empty.REASONS.unset)
      vim.api.nvim_feedkeys("a", "x", false)
      wait_text("No git repository found there.")
      assert.is_truthy(floattext():find("dashboard.autoscan.roots", 1, true))
      assert.is_nil(root_state.get())
    end)
  end)

  describe("the legend", function()
    it("a window without a border gets the keys as its last line", function()
      local surface = require("ui.kit").surface
      local open = surface.open
      surface.open = function(opts)
        local surf = open(opts)
        vim.api.nvim_win_set_config(surf.winid, { border = "none" })
        return surf
      end
      config.setup({ dashboard = { base_dir = "" } })
      local ok, err = pcall(empty.show, { reason = "unset" }, {})
      surface.open = open
      assert(ok, err)
      assert.equals("", footer())
      assert.is_truthy(
        floattext():find("a Search usual places  │  R Try again  │  q Close", 1, true),
        floattext()
      )
    end)

    it("the highlights cover the words they name", function()
      local text = empty.text({ reason = "unset" })
      local seen = {}
      for _, m in ipairs(text.marks) do
        seen[text.lines[m[1] + 1]:sub(m[2] + 1, m[3])] = m[4]
      end
      assert.equals("GitSuiteDashboardHeader", seen["Set a root"])
      assert.equals("GitSuiteDashboardDirty", seen[empty.REASONS.unset])
      assert.equals("GitSuiteDashboardMuted", seen["Why:"])
    end)
  end)

  describe("result_text", function()
    it("several suggestions: numbered, deeper ones counted, A offered", function()
      local out, map = empty.result_text({ repos = { "a", "b", "c" }, locations = { "/x" } }, {
        { root = "/x/r", repos = { "a", "b" }, direct = { "a" }, extra = { "b" } },
        { root = "/x/s", repos = { "c" }, direct = { "c" }, extra = {} },
      })
      local text = table.concat(out.lines, "\n")
      assert.is_truthy(text:find("1  /x/r   2 repositories  (1 deeper", 1, true))
      assert.is_truthy(text:find("2  /x/s   1 repository", 1, true))
      assert.same({ "1-2", "Use root" }, empty.result_keys(2)[1])
      assert.same({ "A", "Use all" }, empty.result_keys(2)[2])
      local indices = {}
      for _, i in pairs(map) do
        indices[#indices + 1] = i
      end
      table.sort(indices)
      assert.same({ 1, 2 }, indices)
    end)

    it("a stopped walk says the list may be incomplete", function()
      local out = empty.result_text({ repos = {}, locations = {}, truncated = "timeout" }, {})
      assert.is_truthy(table.concat(out.lines, "\n"):find("time limit", 1, true))
    end)
  end)
end)
