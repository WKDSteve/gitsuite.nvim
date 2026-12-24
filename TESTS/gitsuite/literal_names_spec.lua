-- TESTS/gitsuite/literal_names_spec.lua -- a folder may be called `$NAME`. A path that is already real is taken
-- as it is; expanded, it names another folder and the action runs there. What the user types or configures still
-- resolves `~` and `$NAME`, once.
--
-- Every case has both folders side by side: `$GITSUITE_LITERAL_SPEC` and `val`, the variable's value.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
local F = dofile(dir_of_spec .. "git_fixture.lua")

local VAR = "GITSUITE_LITERAL_SPEC"
local NAME = "$" .. VAR
-- A variable whose value holds a reference: expanded once it is `NAME`, expanded twice it is `val`.
local TWICE = "GITSUITE_LITERAL_SPEC_TWICE"

local template = F.template_root() .. "/repo"
vim.fn.mkdir(template, "p")
F.git(template, "init", "-q", "-b", "main")
F.append_config(template, "[core]\n\tautocrlf = false\n")
vim.fn.writefile({ "one" }, template .. "/a.txt")
F.git(template, "add", "-A")
F.git(template, "commit", "-q", "-m", "first")

describe("a folder called $NAME", function()
  editor_scope.install()

  local base, dollar, val, cwd

  before_each(function()
    vim.env[VAR] = "val"
    vim.env[TWICE] = NAME
    cwd = vim.uv.cwd()
    base = F.path(vim.fn.tempname())
    vim.fn.mkdir(base, "p")
    base = F.path(assert(vim.uv.fs_realpath(base)))
    dollar, val = base .. "/" .. NAME, base .. "/val"
    F.copy(template, dollar)
    F.copy(template, val)
  end)

  after_each(function()
    vim.uv.chdir(cwd)
    vim.env[VAR] = nil
    vim.env[TWICE] = nil
    vim.fn.delete(base, "rf")
  end)

  local function register()
    require("gitsuite.config").setup({})
    require("gitsuite.bindings.usrcmds").register(require("gitsuite.config").get())
  end

  ---@param path string
  ---@return boolean
  local function exists(path)
    return vim.uv.fs_lstat(path) ~= nil
  end

  describe("literal.path", function()
    local literal = require("gitsuite.util.literal")

    it("keeps $NAME and a leading ~, absolute or relative", function()
      vim.uv.chdir(base)
      assert.equals(dollar, literal.path(dollar .. "/"))
      assert.equals(dollar, literal.path(NAME))
      assert.equals(base .. "/~", literal.path("~"))
      assert.equals(base .. "/~/x", literal.path("~/x"))
      assert.equals(val, literal.path(dollar .. "/../val/."))
    end)

    it("root finds the nearest folder with the marker", function()
      vim.fn.mkdir(dollar .. "/sub/deep", "p")
      assert.equals(dollar, literal.root(dollar .. "/sub/deep", ".git"))
      assert.equals(dollar, literal.root(dollar, ".git"))
      assert.is_nil(literal.root(base, ".gitsuite-no-such-marker"))
    end)
  end)

  describe(":Git hooks", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({
      { "gitsuite.util.notify", "notify" },
      { "gitsuite.features.hooks", "inspect_async" },
    })
    local hooks = require("gitsuite.features.hooks")
    local cmd = require("gitsuite.bindings.hooks_cmd")
    local said

    before_each(function()
      said = {}
      require("gitsuite.util.notify").notify = function(msg)
        said[#said + 1] = msg
      end
    end)

    ---@param run fun()
    ---@return string report
    local function report_of(run)
      local before = #said
      run()
      assert(
        vim.wait(20000, function()
          return #said > before
        end, 10),
        "no report"
      )
      return said[#said]
    end

    ---@param repo string
    ---@return boolean
    local function has_hooks(repo)
      return exists(repo .. "/.git/hooks/commit-msg") and exists(repo .. "/.git/hooks/pre-commit")
    end

    it("install and uninstall change that repository, not the variable's", function()
      hooks.install(dollar)
      assert.is_true(has_hooks(dollar))
      assert.is_false(has_hooks(val))

      hooks.install(val)
      hooks.uninstall(dollar)
      assert.is_false(has_hooks(dollar))
      assert.is_true(has_hooks(val), "the other repository keeps its hooks")
    end)

    it("the commands take the repository of the cwd and of the buffer", function()
      vim.uv.chdir(dollar)
      report_of(function()
        cmd.run("install", {})
      end)
      assert.is_true(has_hooks(dollar))
      assert.is_false(has_hooks(val))
      assert.truthy(report_of(function()
        cmd.list(nil)
      end):find(dollar, 1, true))

      hooks.install(val)
      vim.uv.chdir(base)
      editor_scope.open_file(dollar .. "/a.txt")
      report_of(function()
        cmd.run("uninstall", {})
      end)
      assert.is_false(has_hooks(dollar))
      assert.is_true(has_hooks(val))
    end)

    it("outside a repository the cwd itself is named", function()
      vim.fn.delete(dollar .. "/.git", "rf")
      vim.uv.chdir(dollar)
      assert.truthy(report_of(function()
        cmd.run("install", {})
      end):find("not a git repository: " .. dollar, 1, true))
      assert.is_false(has_hooks(val))
    end)

    it("a relative core.hooksPath is the folder of that name, as git reads it", function()
      F.append_config(dollar, '[core]\n\thooksPath = "' .. NAME .. '"\n')
      hooks.install(dollar, nil, { into_versioned = true })
      assert.is_true(exists(dollar .. "/" .. NAME .. "/commit-msg"))
      assert.is_false(exists(dollar .. "/val"))
    end)

    it("a core.hooksPath in the other repository is outside the work tree", function()
      F.append_config(val, '[core]\n\thooksPath = "../' .. NAME .. '/shared"\n')
      vim.fn.mkdir(dollar .. "/shared", "p")
      local results = hooks.install(val, nil, { into_versioned = true })
      assert.equals("manual", results[1].status)
      assert.is_false(exists(dollar .. "/shared/commit-msg"))
      assert.is_false(exists(val .. "/shared"))
    end)

    it("a hooks folder linked out of the work tree is not written to", function()
      F.append_config(dollar, '[core]\n\thooksPath = ".githooks"\n')
      vim.fn.mkdir(base .. "/shared", "p")
      vim.fn.mkdir(val .. "/.githooks", "p")
      if not vim.uv.fs_symlink(base .. "/shared", dollar .. "/.githooks", { dir = true }) then
        print("n/a  symbolic links cannot be made here")
        return
      end
      local results = hooks.install(dollar, nil, { into_versioned = true })
      assert.equals("manual", results[1].status)
      assert.is_false(exists(base .. "/shared/commit-msg"))
    end)

    it("the shipped script is named where the plugin lies", function()
      local copy = dollar .. "/lua/gitsuite/features/hooks/init.lua"
      vim.fn.mkdir(vim.fs.dirname(copy), "p")
      assert(vim.uv.fs_copyfile(debug.getinfo(hooks.catalog, "S").source:sub(2), copy))
      local there = dofile(copy)
      local entry = there.catalog()[1]
      assert.equals(dollar .. "/scripts/hooks/" .. entry.script, there.script_path(entry))
    end)

    it("a typed --repo resolves $NAME, once", function()
      vim.uv.chdir(base)
      register()
      report_of(function()
        vim.cmd("Git hooks install --repo=" .. NAME)
      end)
      assert.is_true(has_hooks(val))
      assert.is_false(has_hooks(dollar))

      hooks.uninstall(val)
      report_of(function()
        vim.cmd("Git hooks install --repo=$" .. TWICE)
      end)
      assert.is_true(has_hooks(dollar))
      assert.is_false(has_hooks(val))
      assert.truthy(report_of(function()
        vim.cmd("Git hooks list --repo=$" .. TWICE)
      end):find(dollar, 1, true))
    end)

    it("a typed --repo resolves a leading ~", function()
      vim.uv.chdir(base)
      local seen
      register()
      hooks.inspect_async = function(path)
        seen = path
      end
      vim.cmd("Git hooks list --repo=~")
      assert.equals(F.path(vim.uv.os_homedir()), seen)
    end)
  end)
end)
