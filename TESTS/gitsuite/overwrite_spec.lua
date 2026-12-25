-- TESTS/gitsuite/overwrite_spec.lua -- a file the user names is not replaced without a question:
-- `:Git dashboard --out=path --to=`, the dashboard's `E` -> File, `:Git plugins report --to=`.
-- The dialog is answered by a stand-in; every file lives in a temp directory.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("a file the user names is not replaced without a question", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({
    { "gitsuite.util.notify", "notify", "info", "error" },
    { "lib.nvim.ui.dialog", "ask", "confirm" },
    { "ui.kit", "select" },
    { vim.ui, "input" },
    { vim.api, "nvim_list_uis" },
    { "gitsuite.features.dashboard.status", "scan" },
    { "gitsuite.features.plugins", "report" },
    { "gitsuite.features.dashboard", "show" },
  })

  local root, target, messages, asked, uis

  local function said(needle)
    for _, msg in ipairs(messages) do
      if msg:find(needle, 1, true) then return true end
    end
    return false
  end

  local function content(path)
    return table.concat(vim.fn.readfile(path or target), "\n")
  end

  ---@return RepoDashboardRecord
  local function rec()
    return {
      name = "alpha",
      path = "/r",
      branch = "main",
      ahead = 0,
      behind = 0,
      has_upstream = true,
      dirty = 0,
      state = "clean",
      last_commit = 1000,
    }
  end

  before_each(function()
    root = vim.fn.tempname()
    vim.fn.mkdir(root, "p")
    target = vim.fs.normalize(root) .. "/mine.txt"
    messages, asked, uis = {}, {}, { {} }
    local function say(msg)
      messages[#messages + 1] = msg
    end
    local notify = require("gitsuite.util.notify")
    notify.notify, notify.info, notify.error = say, say, say
    local dialog = require("lib.nvim.ui.dialog")
    -- Kept, not answered: the answer comes later than the call, as from the real dialog.
    local function keep(opts)
      asked[#asked + 1] = opts
    end
    dialog.ask, dialog.confirm = keep, keep
    vim.api.nvim_list_uis = function()
      return uis
    end
    package.loaded["gitsuite.features.dashboard.view"] = nil
    require("gitsuite.features.dashboard.status").scan = function(_, on_done)
      on_done({ rec() }, {})
    end
  end)

  after_each(function()
    local buf = vim.fn.bufnr("gitsuite://dashboard")
    if buf ~= -1 then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
    vim.fn.delete(root, "rf")
  end)

  ---Each way to name a file; `write(force)` runs it for `target`, `needle` is in what it writes.
  local ways = {
    {
      name = "dashboard --out=path",
      needle = "alpha",
      force = ":Git! dashboard",
      write = function(force)
        require("gitsuite.features.dashboard").show(nil, "path", target, false, force)
      end,
    },
    {
      name = "plugins report --out=path",
      needle = "the report",
      force = ":Git! plugins report",
      write = function(force)
        require("gitsuite.features.plugins.view").show_markdown(
          { "the report" },
          "r1",
          "path",
          target,
          force
        )
      end,
    },
    {
      name = "dashboard E -> File",
      needle = "alpha",
      write = function()
        vim.ui.input = function(_, cb)
          cb(target)
        end
        local picks = { "All", "File" }
        require("ui.kit").select = function(o)
          local want = table.remove(picks, 1)
          for _, item in ipairs(o.items) do
            if o.format_item(item):find(want, 1, true) == 1 then return o.on_select(item) end
          end
        end
        require("gitsuite.features.dashboard.view").show({ rec() }, { output = "buffer" })
        for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, "n")) do
          if m.lhs == "E" then return m.callback() end
        end
        error("no E mapping")
      end,
    },
  }

  for _, way in ipairs(ways) do
    describe(way.name, function()
      it("writes a new file without asking", function()
        way.write()
        assert.equals(0, #asked)
        assert.is_truthy(content():find(way.needle, 1, true))
      end)

      it("asks for an existing file, Cancel first, and writes only after Overwrite", function()
        vim.fn.writefile({ "keep me" }, target)
        way.write()
        assert.equals(1, #asked)
        assert.is_truthy(asked[1].question:find("mine.txt", 1, true))
        assert.equals("Cancel", asked[1].choices[asked[1].default])
        assert.equals("keep me", content())
        asked[1].on_answer("Overwrite", 2)
        assert.is_truthy(content():find(way.needle, 1, true))
        assert.is_nil(content():find("keep me", 1, true))
      end)

      for label, answer in pairs({ Cancel = "Cancel", ["a dismissed dialog"] = false }) do
        it(label .. " leaves the file as it is", function()
          vim.fn.writefile({ "keep me" }, target)
          way.write()
          asked[1].on_answer(answer or nil)
          assert.equals("keep me", content())
          assert.is_true(said("was left as it is"))
        end)
      end

      it("refuses without a UI and names the file", function()
        uis = {}
        vim.fn.writefile({ "keep me" }, target)
        way.write()
        assert.equals(0, #asked)
        assert.equals("keep me", content())
        assert.is_true(said("mine.txt already exists"))
        if way.force then assert.is_true(said(way.force)) end
      end)

      if way.force then
        it("replaces without asking when forced, without a UI too", function()
          uis = {}
          vim.fn.writefile({ "keep me" }, target)
          way.write(true)
          assert.equals(0, #asked)
          assert.is_truthy(content():find(way.needle, 1, true))
        end)
      end
    end)
  end

  it("a :cd during the question does not move the target", function()
    local cwd = vim.fn.getcwd()
    vim.fn.writefile({ "keep me" }, target)
    vim.cmd.cd(vim.fn.fnameescape(root))
    local ok, err = pcall(function()
      require("gitsuite.features.plugins.view").show_markdown({ "new" }, "r", "path", "mine.txt")
      vim.cmd.cd(vim.fn.fnameescape(cwd))
      asked[1].on_answer("Overwrite", 2)
    end)
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    assert.is_true(ok, err)
    assert.equals("new", content())
  end)

  it("the report's own default file is replaced without a question", function()
    local view = require("gitsuite.features.plugins.view")
    local original = view.default_report_path
    view.default_report_path = function()
      return target
    end
    vim.fn.writefile({ "last report" }, target)
    view.show_markdown({ "new" }, "r", "path", nil)
    view.default_report_path = original
    assert.equals(0, #asked)
    assert.equals("new", content())
  end)

  describe("the ! of :Git", function()
    local calls

    before_each(function()
      calls = {}
      require("gitsuite.config").setup({})
      require("gitsuite.bindings.usrcmds").register(require("gitsuite.config").get())
      require("gitsuite.features.plugins").report = function(opts)
        calls[#calls + 1] = opts.force
      end
      require("gitsuite.features.dashboard").show = function(_, _, _, _, force)
        calls[#calls + 1] = force
      end
    end)

    it("reaches dashboard and plugins report", function()
      vim.cmd("Git! dashboard --out=path --to=x.txt")
      vim.cmd("Git dashboard --out=path --to=x.txt")
      vim.cmd("Git! plugins report --to=x.md")
      vim.cmd("Git plugins report --to=x.md")
      assert.same({ true, false, true, false }, calls)
    end)

    it("is refused where it means nothing", function()
      -- said by the composer of lib.nvim, with the next tick; gitsuite itself says nothing
      local notify = vim.notify
      local heard = {}
      vim.notify = function(msg)
        heard[#heard + 1] = msg
      end
      vim.cmd("Git! conflict ours")
      vim.wait(1000, function()
        return #heard > 0
      end, 5)
      vim.wait(20)
      vim.notify = notify
      assert.equals(1, #heard)
      assert.is_truthy(heard[1]:find("no ! allowed: :Git conflict ours", 1, true))
      assert.same({}, messages)
    end)
  end)
end)
