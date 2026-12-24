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

    it("@spawn install and uninstall change that repository, not the variable's", function()
      hooks.install(dollar)
      assert.is_true(has_hooks(dollar))
      assert.is_false(has_hooks(val))

      hooks.install(val)
      hooks.uninstall(dollar)
      assert.is_false(has_hooks(dollar))
      assert.is_true(has_hooks(val), "the other repository keeps its hooks")
    end)

    it("@spawn the commands take the repository of the cwd and of the buffer", function()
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

    it("@spawn outside a repository the cwd itself is named", function()
      vim.fn.delete(dollar .. "/.git", "rf")
      vim.uv.chdir(dollar)
      assert.truthy(report_of(function()
        cmd.run("install", {})
      end):find("not a git repository: " .. dollar, 1, true))
      assert.is_false(has_hooks(val))
    end)

    it("@spawn a relative core.hooksPath is the folder of that name, as git reads it", function()
      F.append_config(dollar, '[core]\n\thooksPath = "' .. NAME .. '"\n')
      hooks.install(dollar, nil, { into_versioned = true })
      assert.is_true(exists(dollar .. "/" .. NAME .. "/commit-msg"))
      assert.is_false(exists(dollar .. "/val"))
    end)

    it("@spawn a core.hooksPath in the other repository is outside the work tree", function()
      F.append_config(val, '[core]\n\thooksPath = "../' .. NAME .. '/shared"\n')
      vim.fn.mkdir(dollar .. "/shared", "p")
      local results = hooks.install(val, nil, { into_versioned = true })
      assert.equals("manual", results[1].status)
      assert.is_false(exists(dollar .. "/shared/commit-msg"))
      assert.is_false(exists(val .. "/shared"))
    end)

    it("@spawn a hooks folder linked out of the work tree is not written to", function()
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

    it("@spawn a typed --repo resolves $NAME, once", function()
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

  describe(":Git ui", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({
      { "lib.nvim.terminal", "spawn" },
      { vim.fn, "executable" },
      { package.loaded, "terminal" },
      { package.preload, "terminal" },
    })
    local gitq = require("gitsuite.util.gitq")
    local modules = {
      panel = "gitsuite.features.ui.panel",
      log = "gitsuite.features.ui.log",
    }

    after_each(function()
      for _, name in pairs(modules) do
        local ui = require(name)
        if ui.state() then ui.close() end
      end
    end)

    ---@param which "panel"|"log"
    ---@return string root of the open panel
    local function root_of(which)
      local ui = require(modules[which])
      assert(
        vim.wait(20000, function()
          return ui.state() ~= nil and ui.idle()
        end, 10),
        "the panel did not settle"
      )
      return ui.state().root
    end

    ---@param repo string
    ---@return string
    local function status(repo)
      local res = vim.system({ "git", "-C", repo, "status", "--porcelain" }, { text = true }):wait()
      return (res.stdout or ""):gsub("\n$", "")
    end

    ---@param text string
    ---@return integer
    local function panel_line(text)
      local ui = require(modules.panel)
      local lines = vim.api.nvim_buf_get_lines(ui.state().files.bufnr, 0, -1, false)
      for i, l in ipairs(lines) do
        if l == text then return i end
      end
      error(("no line %q in:\n%s"):format(text, table.concat(lines, "\n")))
    end

    ---What lazygit was started in.
    ---@param run fun()
    ---@return string cwd
    local function lazygit_cwd(run)
      local real = vim.fn.executable
      vim.fn.executable = function(name)
        return name == "lazygit" and 1 or real(name)
      end
      package.loaded["terminal"] = nil
      package.preload["terminal"] = function()
        error("terminal.nvim is not installed in this spec")
      end
      local started
      require("lib.nvim.terminal").spawn = function(opts)
        started = opts.cwd
        return { bufnr = 0, winid = 0, job = 1 }
      end
      run()
      assert(
        vim.wait(20000, function()
          return started ~= nil and gitq.idle()
        end, 10),
        "lazygit was not started"
      )
      return started
    end

    for _, how in ipairs({ "named", "from the cwd" }) do
      it("@spawn the panel stages in that repository, " .. how, function()
        vim.fn.writefile({ "changed" }, dollar .. "/a.txt")
        vim.fn.writefile({ "changed" }, val .. "/a.txt")
        local panel = require(modules.panel)
        vim.uv.chdir(how == "named" and base or dollar)
        panel.open(how == "named" and dollar or nil)
        assert.equals(dollar, root_of("panel"))
        local line = panel_line("  M  a.txt")
        panel.act("stage", line, line)
        root_of("panel")
        assert.equals("M  a.txt", status(dollar))
        assert.equals(" M a.txt", status(val), "the other repository is as it was")
      end)

      it("@spawn the log shows that repository, " .. how, function()
        vim.uv.chdir(how == "named" and base or dollar)
        require(modules.log).open(how == "named" and dollar or nil)
        assert.equals(dollar, root_of("log"))
      end)
    end

    it("@spawn lazygit is started in that repository", function()
      assert.equals(
        dollar,
        lazygit_cwd(function()
          require("gitsuite.features.ui.lazygit").open(dollar)
        end)
      )
    end)

    it("@spawn a typed directory resolves $NAME, once", function()
      vim.uv.chdir(base)
      register()
      require("gitsuite.config").setup({ launchers = { lazygit = true } })
      for _, which in ipairs({ "panel", "log" }) do
        vim.cmd(("Git ui %s %s"):format(which, NAME))
        assert.equals(val, root_of(which))
        require(modules[which]).close()
        vim.cmd(("Git ui %s $%s"):format(which, TWICE))
        assert.equals(dollar, root_of(which))
        require(modules[which]).close()
      end
      assert.equals(
        val,
        lazygit_cwd(function()
          vim.cmd("Git ui lazygit " .. NAME)
        end)
      )
      assert.equals(
        dollar,
        lazygit_cwd(function()
          vim.cmd("Git ui lazygit $" .. TWICE)
        end)
      )
      require("gitsuite.config").setup({})
    end)
  end)
end)
