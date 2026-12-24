-- TESTS/gitsuite/configurable_keys_spec.lua -- `panel.keymaps` and `dashboard.keymaps`: the keys of
-- the status panel and of the dashboard rows keep their defaults, can be moved and switched off per
-- action or all at once, footer and menu follow, and two actions on one key are said.
--
-- The dashboard shows fake records; the panel is opened on an empty repository of its own.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"

describe("gitsuite: configurable panel and dashboard keys", function()
  local G = dofile(dir_of_spec .. "spec_guard.lua")()
  G.install({ { "gitsuite.util.notify", "notify", "success", "warn" } })

  local view, panel, keytable, warnings

  local function record(name)
    return {
      name = name,
      path = "/fake/" .. name,
      branch = "main",
      ahead = 0,
      behind = 0,
      has_upstream = true,
      dirty = 0,
      state = "clean",
    }
  end

  local function bufnr()
    return vim.fn.bufnr("gitsuite://dashboard")
  end

  --- Set up, show the dashboard, and give the lhs of its Normal-mode maps as a set.
  local function dashboard(keymaps)
    require("gitsuite.config").setup({ dashboard = { keymaps = keymaps } })
    view.show({ record("alpha") }, { output = "buffer" })
    local set = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr(), "n")) do
      set[m.lhs] = m.desc or true
    end
    return set
  end

  local function legend()
    return vim.api.nvim_eval_statusline(vim.wo.statusline, { winid = 0, maxwidth = 200 }).str
  end

  local function entry(list, desc_part)
    for _, k in ipairs(list) do
      if k.desc:find(desc_part, 1, true) then return k end
    end
    error("no entry " .. desc_part)
  end

  before_each(function()
    warnings = {}
    local notify_mod = require("gitsuite.util.notify")
    notify_mod.notify = function() end
    notify_mod.success = notify_mod.notify
    notify_mod.warn = function(msg)
      warnings[#warnings + 1] = msg
    end
    for _, name in ipairs({
      "gitsuite.features.dashboard.view",
      "gitsuite.features.ui.panel",
      "gitsuite.features.ui.keytable",
    }) do
      package.loaded[name] = nil
    end
    view = require("gitsuite.features.dashboard.view")
    panel = require("gitsuite.features.ui.panel")
    keytable = require("gitsuite.features.ui.keytable")
  end)

  after_each(function()
    require("gitsuite.config").setup({})
    local buf = bufnr()
    if buf ~= -1 then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
  end)

  it("keeps the dashboard's default keys, without a warning", function()
    local set = dashboard(nil)
    for _, lhs in ipairs({ "p", "P", "f", "gS", "m", "?", "q" }) do
      assert.is_not_nil(set[lhs], lhs)
    end
    assert.truthy(legend():find("p Push", 1, true), legend())
    assert.same({}, warnings)
  end)

  it("moves and drops dashboard keys, and the legend follows", function()
    local set = dashboard({ push = "gx", fetch = false, mark = { "v", "V" } })
    assert.is_not_nil(set.gx, "push moved")
    assert.is_nil(set.p, "the old push key is free")
    assert.is_nil(set.f, "fetch is off")
    assert.is_not_nil(set.v)
    assert.is_not_nil(set.V)
    assert.is_nil(set.m)
    local text = legend()
    assert.truthy(text:find("gx Push", 1, true), text)
    assert.truthy(text:find("v Mark", 1, true), text)
    assert.is_nil(text:find("f Fetch", 1, true), text)
  end)

  it("keymaps = false binds no row key; q still closes", function()
    local set = dashboard(false)
    assert.is_nil(set.p)
    assert.is_nil(set["?"])
    assert.is_not_nil(set.q)
  end)

  it("says two dashboard actions on one key, and an action on a closing key", function()
    dashboard({ push = "P" })
    assert.equals(1, #warnings, vim.inspect(warnings))
    assert.truthy(warnings[1]:find("push, pull share the key P", 1, true), warnings[1])

    warnings = {}
    dashboard({ fetch = "q" })
    assert.equals(1, #warnings, vim.inspect(warnings))
    assert.truthy(warnings[1]:find("fetch takes the key q", 1, true), warnings[1])
  end)

  it("moves and drops panel keys in the list, the footer and the mappings", function()
    require("gitsuite.config").setup({ panel = { keymaps = { stage = "S", log = false } } })
    local keys = panel.keys()
    assert.same({ "S" }, entry(keys, "Stage the file").keys)
    assert.equals("S Stage", entry(keys, "Stage the file").label)
    assert.same({}, entry(keys, "Go to the log panel").keys)
    assert.is_nil(entry(keys, "Go to the log panel").label)
    for _, line in ipairs(keytable.help_lines(keys, "Status panel keys")) do
      assert.is_nil(line:find("Go to the log panel", 1, true), line)
    end
  end)

  it("binds the configured keys in the open panel", function()
    local F = dofile(dir_of_spec .. "git_fixture.lua")
    local repo = F.template_root() .. "/keys"
    vim.fn.mkdir(repo, "p")
    F.git(repo, "init", "-q", "-b", "main")
    require("gitsuite.config").setup({ panel = { keymaps = { stage = "S", log = false } } })
    panel.open(repo)
    assert.is_true(vim.wait(20000, function()
      return panel.state() ~= nil and panel.idle()
    end, 10))
    local set = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(panel.state().files.bufnr, "n")) do
      set[m.lhs] = true
    end
    panel.close()
    assert.is_true(set.S, "stage moved")
    assert.is_nil(set.s)
    assert.is_nil(set.l, "log is off")
    assert.is_true(set.q, "close keeps its key")
  end)

  it("keeps the panel's default keys and says a collision there", function()
    require("gitsuite.config").setup({})
    assert.same({ "q", "<Esc>" }, entry(panel.keys(), "Close the panel").keys)
    assert.same({}, warnings)

    require("gitsuite.config").setup({ panel = { keymaps = { fetch = "p" } } })
    panel.keys()
    assert.equals(1, #warnings, vim.inspect(warnings))
    assert.truthy(warnings[1]:find("pull, fetch share the key p", 1, true), warnings[1])
  end)

  -- A footer label is split at its first blank, so a key that holds one must not go into it as is.
  it("writes a blank in a key out in the footer and the legend", function()
    require("gitsuite.config").setup({ panel = { keymaps = { stage = " s" } } })
    local keys = panel.keys()
    assert.equals("<Space>s Stage", entry(keys, "Stage the file").label)
    keytable.footer(keys, "Title", "Comment")

    dashboard({ push = " p" })
    assert.truthy(legend():find("<Space>p Push", 1, true), legend())
  end)

  it("setup() keeps the defaults for a keymaps value that is no table", function()
    local config = require("gitsuite.config")
    config.setup({ panel = { keymaps = "s" }, dashboard = { keymaps = true } })
    assert.same({}, config.get().panel.keymaps)
    assert.same({}, config.get().dashboard.keymaps)
    assert.equals(2, #config.issues())
  end)
end)
