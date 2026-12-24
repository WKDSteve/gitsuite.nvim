-- TESTS/gitsuite/open_literal_spec.lua -- a file is opened by its real name, whatever characters the name holds.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
local F = dofile(dir_of_spec .. "git_fixture.lua")

local windows = vim.fn.has("win32") == 1
---@type string[]
local names = {
  "plain.md",
  "with space.md",
  "ümläut.md",
  "$LITERAL_NAME.md",
  "`mkdir marker`.md",
  "+x.md",
  "50%.md",
  "#1.md",
  "[1].md",
}
if not windows then
  table.insert(names, "line\nbreak.md") -- no file can have this name on Windows
end

local work, cwd, tab, before

---@param rel string
---@return string
local function put(rel)
  local path = work .. "/" .. rel
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local f = assert(io.open(path, "wb"))
  f:write("one\ntwo\nthree\n")
  f:close()
  return path
end

---The name of the buffer in the current window.
---@return string
local function shown()
  return vim.fs.normalize(vim.api.nvim_buf_get_name(0), { expand_env = false })
end

---Whether a name was read as syntax: that makes this folder.
---@return boolean
local function marked()
  return vim.uv.fs_stat(work .. "/marker") ~= nil
end

---An empty buffer of its own in the current window: `:edit` reuses it, never the one the editor started with.
local function blank()
  vim.api.nvim_win_set_buf(0, vim.api.nvim_create_buf(true, false))
end

local function begin()
  cwd = vim.fn.getcwd()
  work = vim.fn.tempname()
  vim.fn.mkdir(work, "p")
  work = vim.fs.normalize(assert(vim.uv.fs_realpath(work)), { expand_env = false })
  vim.api.nvim_set_current_dir(work)
  vim.env.LITERAL_NAME = "expanded"
  tab, before = vim.api.nvim_get_current_tabpage(), {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    before[buf] = true
  end
  vim.cmd("tab split")
  blank()
end

local function finish()
  if vim.api.nvim_tabpage_is_valid(tab) then vim.api.nvim_set_current_tabpage(tab) end
  vim.cmd("silent! tabonly!")
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if not before[buf] then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
  end
  vim.env.LITERAL_NAME = nil
  vim.api.nvim_set_current_dir(cwd)
  vim.fn.delete(work, "rf")
end

describe("files are opened by their real names", function()
  editor_scope.install({ manual = true })
  before_each(begin)
  after_each(function()
    editor_scope.restore()
    finish()
  end)

  it("from the status panel, and into the buffer list", function()
    local panel = require("gitsuite.features.ui.panel")
    F.git(work, "init", "-q", "-b", "main")
    for _, name in ipairs(names) do
      local path = put(name)
      blank()
      local function open()
        panel.open(work)
        assert(vim.wait(20000, function()
          return panel.state() ~= nil and panel.idle()
        end, 10))
        vim.api.nvim_win_set_cursor(panel.state().files.winid, { 2, 0 })
      end
      open()
      vim.api.nvim_feedkeys("O", "x", false)
      assert.equals(1, vim.fn.bufexists(path), name)
      assert.is_true(vim.bo[vim.fn.bufadd(path)].buflisted)
      vim.api.nvim_buf_delete(vim.fn.bufadd(path), { force = true })
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
      assert.equals(path, shown())
      -- without a window that takes the file it gets one of its own
      blank()
      open()
      local editor_window = panel._editor_window
      panel._editor_window = function() end
      vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
      panel._editor_window = editor_window
      assert.equals(path, shown())
      vim.cmd("silent! only")
      assert.is_false(marked(), name)
      vim.fn.delete(path)
    end
  end)

  it("from the file list of the dashboard", function()
    local kit = require("ui.kit")
    local select = kit.select
    local view = require("gitsuite.features.dashboard.view")
    local ok, err = pcall(function()
      for i, name in ipairs(names) do
        local path = put("repo" .. i .. "/" .. name)
        blank()
        kit.select = function(o)
          for _, e in ipairs(o.items) do
            if e.name == name then return o.on_select(e) end
          end
          error("not offered: " .. name)
        end
        view.show({
          {
            name = "repo" .. i,
            path = work .. "/repo" .. i,
            branch = "main",
            ahead = 0,
            behind = 0,
            has_upstream = true,
            dirty = 0,
            state = "clean",
          },
        }, { output = "buffer" })
        local buf = vim.fn.bufnr("gitsuite://dashboard")
        for row, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
          if l:find("repo" .. i, 1, true) then
            vim.api.nvim_win_set_cursor(0, { row, 0 })
            break
          end
        end
        vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
        assert.equals(path, shown())
        assert.is_false(marked(), name)
      end
    end)
    kit.select = select
    assert(ok, err)
  end)

  it("the changelog of a plugin report", function()
    local window = require("gitsuite.features.plugins.report_ui.window")
    window.set_seen_path(work .. "/seen.json")
    local actions = require("gitsuite.features.plugins.report_ui.actions")
    local changelog = actions.changelog
    local ok, err = pcall(function()
      for _, name in ipairs(names) do
        local path = put("plugin/" .. name)
        blank()
        actions.changelog = function()
          return path
        end
        require("gitsuite.features.plugins.report_ui").open(
          dofile(dir_of_spec .. "../fixtures/report_ui_report.lua")
        )
        local key
        for _, k in ipairs(require("gitsuite.features.plugins.report_ui.keys").KEYS) do
          if k.action == "changelog" then key = k.keys[1] end
        end
        vim.api.nvim_set_current_win(window.state().list_win)
        vim.api.nvim_feedkeys(vim.keycode(key), "x", false)
        assert.equals(path, shown())
        assert.is_false(marked(), name)
        window.reset()
      end
    end)
    actions.changelog = changelog
    window.reset()
    assert(ok, err)
  end)
end)
