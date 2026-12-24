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

-- A clone one commit behind its origin.
local bare, behind = F.template_root() .. "/bare.git", F.template_root() .. "/behind"
F.git(template, "clone", "-q", "--bare", template, bare)
F.git(template, "clone", "-q", bare, behind)
vim.fn.writefile({ "two" }, template .. "/b.txt")
F.git(template, "add", "-A")
F.git(template, "commit", "-q", "-m", "second")
F.git(template, "push", "-q", bare, "main")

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

  ---On Windows `fnameescape` leaves `$` as it is, and `:edit` then expands it. From here on the escape does the
  ---same (the spec guards `fnameescape`).
  local function escape_like_windows()
    local escape = vim.fn.fnameescape
    vim.fn.fnameescape = function(path)
      return (escape(path):gsub("\\%$", "$"))
    end
  end

  ---The file shown in the current window.
  ---@return string
  local function current_file()
    return F.path(vim.api.nvim_buf_get_name(0))
  end

  ---@param bufnr integer
  ---@param lhs string
  local function press(bufnr, lhs)
    for _, mp in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
      if mp.lhs == lhs then return mp.callback() end
    end
    error("no mapping " .. lhs)
  end

  ---@param path string
  ---@return boolean
  local function exists(path)
    return vim.uv.fs_lstat(path) ~= nil
  end

  describe("literal.path", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({ { vim.fn, "has" }, { vim.fs, "normalize" } })
    local literal = require("gitsuite.util.literal")

    it("on Windows changes a drive, a root or a UNC path no further than normalize does", function()
      local has, normalize = vim.fn.has, vim.fs.normalize
      vim.fn.has = function(what)
        return what == "win32" and 1 or has(what)
      end
      vim.fs.normalize = function(path, opts)
        return normalize(path, vim.tbl_extend("force", opts or {}, { win = true }))
      end
      local file = debug.getinfo(literal.path, "S").source:sub(2)
      local windows = dofile(file)
      for path, want in pairs({
        ["c:\\a\\b\\"] = "C:/a/b",
        ["c:/" .. NAME] = "C:/" .. NAME,
        ["E:"] = "E:",
        ["E:\\"] = "E:/",
        ["E:x"] = "E:x",
        ["/x"] = "/x",
        ["\\x"] = "/x",
        ["//server/share/" .. NAME] = "//server/share/" .. NAME,
        ["\\\\server\\share\\x\\"] = "//server/share/x",
      }) do
        assert.equals(want, windows.path(path), path)
      end
    end)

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
        seen = F.path(path)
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
      return F.path(ui.state().root)
    end

    ---@param repo string
    ---@return string
    local function status(repo)
      local res = vim.system({ "git", "-C", repo, "status", "--porcelain" }, { text = true }):wait()
      return ((res.stdout or ""):gsub("\r", ""):gsub("\n$", ""))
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
        started = F.path(opts.cwd)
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

  describe(":Git dashboard", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({
      { "gitsuite.util.notify", "notify" },
      { "gitsuite.features.dashboard", "show", "update_all" },
    })
    local config = require("gitsuite.config")
    local dashboard = require("gitsuite.features.dashboard")
    local repos = require("gitsuite.features.dashboard.repos")
    local root_state = require("gitsuite.state.dashboard_root")
    local status = require("gitsuite.features.dashboard.status")
    local stdpath = vim.fn.stdpath

    before_each(function()
      require("gitsuite.util.notify").notify = function() end
      -- the pages the user edited (`a`/`x`) are read from there
      vim.fn.stdpath = function(what)
        return what == "data" and base .. "/data" or stdpath(what)
      end
      root_state.clear()
      for _, parent in ipairs({ dollar, val }) do
        vim.fn.delete(parent, "rf")
        F.copy(behind, parent .. "/clone")
      end
    end)

    after_each(function()
      vim.fn.stdpath = stdpath
      root_state.clear()
      config.setup({})
    end)

    ---@param parent string
    ---@return boolean whether the clone in it got the second commit
    local function pulled(parent)
      return exists(parent .. "/clone/b.txt")
    end

    ---@param dir string|nil
    ---@return string[] paths
    local function scanned(dir)
      local paths
      status.scan(dir, function(records)
        paths = vim.tbl_map(function(r)
          return F.path(r.path)
        end, records)
        table.sort(paths)
      end)
      assert(
        vim.wait(20000, function()
          return paths ~= nil
        end, 10),
        "the scan did not end"
      )
      return paths
    end

    ---@param run fun(done: fun())
    local function wait_for(run)
      local through = false
      run(function()
        through = true
      end)
      assert(
        vim.wait(20000, function()
          return through
        end, 10),
        "the update did not end"
      )
    end

    it("@spawn the root the search found is updated, not the variable's", function()
      config.setup({ dashboard = { base_dir = "" } })
      root_state.set(dollar, {})
      assert.same({ dollar .. "/clone" }, scanned(nil))
      wait_for(function(done)
        dashboard.update_all(nil, done)
      end)
      assert.is_true(pulled(dollar))
      assert.is_false(pulled(val), "the other clone is as it was")
    end)

    it("@spawn so are the found repositories outside of it", function()
      config.setup({ dashboard = { base_dir = "" } })
      vim.fn.mkdir(base .. "/empty", "p")
      root_state.set(base .. "/empty", { dollar .. "/clone" })
      assert.same({ dollar .. "/clone" }, scanned(nil))
    end)

    it("both are listed when one comes from the scan and one from a group", function()
      assert.same(
        { val .. "/clone" },
        repos.resolve_group_repos({ val .. "/clone" }, { dollar .. "/clone" })
      )
      assert.same(
        {},
        repos.resolve_group_repos({ val .. "/clone" }, { base .. "//val//clone/" }),
        "another spelling is no other repository"
      )
    end)

    it("@spawn configured paths resolve $NAME and ~, once", function()
      config.setup({ dashboard = { base_dir = base .. "/" .. NAME, extra_paths = {} } })
      assert.same({ val .. "/clone" }, scanned(nil))
      config.setup({ dashboard = { base_dir = base .. "/$" .. TWICE, extra_paths = {} } })
      assert.same({ dollar .. "/clone" }, scanned(nil))
      config.setup({
        dashboard = { base_dir = val, extra_paths = { base .. "/$" .. TWICE .. "/clone" } },
      })
      assert.same({ dollar .. "/clone", val .. "/clone" }, scanned(nil))
      assert.same(
        { val .. "/clone", dollar .. "/clone" },
        repos.resolve_group_repos({ base .. "/" .. NAME, base .. "/$" .. TWICE })
      )
      config.setup({ dashboard = { base_dir = "~" } })
      assert.equals(F.path(vim.uv.os_homedir()), F.path(repos.resolve_base_dir(nil)))
    end)

    it("@spawn a typed directory resolves $NAME, once", function()
      vim.uv.chdir(base)
      register()
      wait_for(function(done)
        local update_all = dashboard.update_all
        dashboard.update_all = function(dir)
          update_all(dir, done)
        end
        vim.cmd("Git dashboard update $" .. TWICE)
      end)
      assert.is_true(pulled(dollar))
      assert.is_false(pulled(val))

      local shown
      dashboard.show = function(dir)
        shown = F.path(repos.resolve_base_dir(dir))
      end
      vim.cmd("Git dashboard " .. NAME)
      assert.equals(val, shown)
      vim.cmd("Git dashboard $" .. TWICE)
      assert.equals(dollar, shown)
    end)
  end)

  describe("the store of the plugin reports", function()
    local state = require("gitsuite.features.plugins.state")

    ---@param target string what the link says
    ---@return boolean linked
    local function save_through(target)
      local link = base .. "/store.json"
      if not vim.uv.fs_symlink(target, link) then
        print("n/a  symbolic links cannot be made here")
        return false
      end
      local report = { id = "a", at = 1700000000, mode = "updated", plugins = {} }
      assert.is_true((state.add(report, require("gitsuite.config").get().plugins, link)))
      assert.equals("link", vim.uv.fs_lstat(link).type)
      return true
    end

    it("is created where a dangling link points", function()
      if not save_through(dollar .. "/store.json") then return end
      assert.is_true(exists(dollar .. "/store.json"))
      assert.is_false(exists(val .. "/store.json"))
    end)

    it("is created where a relative dangling link points", function()
      if not save_through(NAME .. "/store.json") then return end
      assert.is_true(exists(dollar .. "/store.json"))
      assert.is_false(exists(val .. "/store.json"))
    end)
  end)

  describe("fetching once per clone", function()
    local worktrees = require("gitsuite.features.dashboard.worktrees")

    ---@param rows string[]
    ---@return string[] fetched
    local function fetched_of(rows)
      local fetched = {}
      local fetch = worktrees.share_fetch(function(repo, on_done)
        fetched[#fetched + 1] = repo
        on_done(true)
      end)
      for _, repo in ipairs(rows) do
        fetch(repo, function() end)
      end
      return fetched
    end

    it("the clone and the one the variable names are two", function()
      assert.same({ dollar, val }, fetched_of({ dollar, val }))
    end)

    it("@spawn their worktrees belong to their own clone", function()
      -- the same worktree name in both: only the path to the clone tells them apart
      local one, two = base .. "/one/wt", base .. "/two/wt"
      F.git(dollar, "worktree", "add", "-q", "-b", "side", one)
      F.git(val, "worktree", "add", "-q", "-b", "side", two)
      assert.same({ one, two }, fetched_of({ one, two, dollar, val }))
    end)

    it("a submodule in it is not the one in the other", function()
      -- `.git` is a file without a `commondir` behind it; the folder it names is taken as written
      for _, repo in ipairs({ dollar, val }) do
        vim.fn.mkdir(repo .. "/sub", "p")
        vim.fn.mkdir(repo .. "/.git/modules/sub", "p")
        vim.fn.writefile({ "gitdir: " .. repo .. "/.git/modules/sub" }, repo .. "/sub/.git")
      end
      assert.same(
        { dollar .. "/sub", val .. "/sub" },
        fetched_of({ dollar .. "/sub", val .. "/sub" })
      )
    end)
  end)

  describe("the installed plugins", function()
    local sources = require("gitsuite.features.plugins.sources")

    ---@param root string as configured in `plugins.roots`
    ---@return string[] dirs
    local function dirs_of(root)
      local refs = sources.list({ sources = { "clones" }, roots = { root } })
      return vim.tbl_map(function(ref)
        return F.path(ref.dir)
      end, refs)
    end

    it("are both listed, each with its own folder", function()
      assert.same({ dollar, val }, dirs_of(base))
    end)

    it("a configured root resolves $NAME, once", function()
      F.copy(template, dollar .. "/clone")
      F.copy(template, val .. "/clone")
      assert.same({ val .. "/clone" }, dirs_of(base .. "/" .. NAME))
      assert.same({ dollar .. "/clone" }, dirs_of(base .. "/$" .. TWICE))
    end)
  end)

  describe("--to", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({
      { "gitsuite.util.notify", "notify", "info", "error" },
      { "gitsuite.features.dashboard.status", "scan" },
      { "gitsuite.features.plugins", "report" },
    })

    before_each(function()
      local notify = require("gitsuite.util.notify")
      notify.notify, notify.info, notify.error = function() end, function() end, function() end
      vim.uv.chdir(base)
      register()
    end)

    ---@param command string
    local function writes_where_named(command)
      vim.cmd(command .. " --to=" .. NAME .. "/out.txt")
      assert.is_true(exists(val .. "/out.txt"), "$NAME is resolved")
      assert.is_false(exists(dollar .. "/out.txt"))
      vim.fn.delete(val .. "/out.txt")
      vim.cmd(command .. " --to=$" .. TWICE .. "/out.txt")
      assert.is_true(exists(dollar .. "/out.txt"), "once")
      assert.is_false(exists(val .. "/out.txt"))
    end

    it("of the dashboard resolves $NAME, once", function()
      require("gitsuite.features.dashboard.status").scan = function(_, on_done)
        on_done({
          {
            name = "alpha",
            path = "/r",
            branch = "main",
            ahead = 0,
            behind = 0,
            has_upstream = true,
            dirty = 0,
            state = "clean",
            last_commit = 1000,
          },
        }, {})
      end
      writes_where_named("Git dashboard --out=path")
    end)

    it("of the plugins report resolves $NAME, once", function()
      require("gitsuite.features.plugins").report = function(opts)
        require("gitsuite.features.plugins.view").show_markdown({ "x" }, "id", opts.out, opts.to)
      end
      writes_where_named("Git plugins report")
    end)
  end)

  describe(":Git status todos|lint|spell", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({
      { "gitsuite.util.notify", "info", "warn", "error" },
      { package.loaded, "insights.todos" },
    })
    local gates = require("gitsuite.features.status.gates")
    local ns = vim.api.nvim_create_namespace("gitsuite_literal_names_spec")

    before_each(function()
      local notify = require("gitsuite.util.notify")
      notify.info, notify.warn, notify.error = function() end, function() end, function() end
      vim.fn.setqflist({}, "r", { items = {} })
      for _, repo in ipairs({ dollar, val }) do
        vim.fn.writefile({ "speling" }, repo .. "/a.txt")
      end
    end)

    after_each(function()
      vim.fn.setqflist({}, "r", { items = {} })
    end)

    ---@param run fun()
    ---@return string[] files named in the quickfix list
    local function found_by(run)
      run()
      assert(vim.wait(20000, require("gitsuite.util.gitq").idle, 10), "git did not answer")
      return vim.tbl_map(function(item)
        return F.path(vim.api.nvim_buf_get_name(item.bufnr))
      end, vim.fn.getqflist())
    end

    ---@param filename string as insights.nvim reports it
    local function insights_finds(filename)
      package.loaded["insights.todos"] = {
        scan = function()
          return { { filename = filename, lnum = 1, col = 1, tag = "TODO", text = "x" } }, nil
        end,
      }
    end

    it("@spawn spell reads the changed file of that repository", function()
      vim.fn.writefile({ "one" }, val .. "/a.txt")
      assert.same(
        { dollar .. "/a.txt" },
        found_by(function()
          gates.spell(dollar)
        end)
      )
    end)

    it("@spawn todos finds an entry named absolute or relative to the root", function()
      for _, filename in ipairs({ dollar .. "/a.txt", "a.txt" }) do
        vim.fn.setqflist({}, "r", { items = {} })
        insights_finds(filename)
        assert.same(
          { dollar .. "/a.txt" },
          found_by(function()
            gates.todos(dollar)
          end),
          filename
        )
      end
    end)

    it("@spawn lint takes the diagnostics of that repository's buffer", function()
      for _, repo in ipairs({ dollar, val }) do
        local bufnr = editor_scope.open_file(repo .. "/a.txt")
        vim.diagnostic.set(ns, bufnr, { { lnum = 0, col = 0, message = repo } })
      end
      assert.same(
        { dollar .. "/a.txt" },
        found_by(function()
          gates.lint(dollar)
        end)
      )
    end)
  end)

  describe("the command line", function()
    local script = F.path(vim.fn.fnamemodify(dir_of_spec .. "../../scripts/gitsuite.lua", ":p"))
    local lib_init = vim.api.nvim_get_runtime_file("lua/lib/nvim/git/init.lua", false)[1]
    local lib = F.path(vim.fn.fnamemodify(lib_init, ":h:h:h:h:h"))

    ---@param args string[]
    ---@param dir string where it runs
    ---@return table result
    local function cli(args, dir)
      local argv = { vim.v.progpath, "--headless", "-u", "NONE", "-l", script }
      vim.list_extend(argv, args)
      local env = { LIB_NVIM_DIR = lib, [VAR] = "val", [TWICE] = NAME }
      local res = vim.system(argv, { text = true, cwd = dir, env = env }):wait(20000)
      local ok, json = pcall(vim.json.decode, res.stdout or "", { luanil = { object = true } })
      assert(ok, (res.stderr or "") .. (res.stdout or ""))
      return json.result or json
    end

    it("@spawn status reads that repository, by the cwd and by --dir", function()
      assert.equals(dollar, F.path(cli({ "status" }, dollar).repos[1].path))
      local paths = vim.tbl_map(function(r)
        return F.path(r.path)
      end, cli({ "status", "--dir=" .. base }, base).repos)
      table.sort(paths)
      assert.same({ dollar, val }, paths)
    end)

    ---The path of the one repository `status` finds, given as `--dir` and as an argument.
    ---@param typed string
    ---@return string
    local function repo_of(typed)
      local by_dir = cli({ "status", "--dir=" .. typed }, base).repos
      assert.equals(1, #(by_dir or {}), "--dir=" .. typed)
      local by_path = cli({ "status", typed }, base).repos
      assert.equals(1, #by_path, typed)
      assert.equals(by_dir[1].path, by_path[1].path)
      return F.path(by_dir[1].path)
    end

    it("@spawn a typed $NAME the shell left alone: the folder of that name wins", function()
      assert.equals(dollar, repo_of(NAME))
      assert.equals(dollar, repo_of(base .. "/" .. NAME))
    end)

    it("@spawn a typed $NAME is resolved when no folder has that name", function()
      vim.fn.delete(dollar, "rf")
      assert.equals(val, repo_of(NAME))
      assert.equals(val, repo_of(base .. "/" .. NAME))
      assert.equals(val, F.path(cli({ "log", NAME }, base).repo))
      assert.equals(val, F.path(cli({ "breaking", NAME, "--from=HEAD" }, base).repo))
      assert.equals("a.txt", cli({ "blame", NAME .. "/a.txt" }, base).file)
    end)

    it("@spawn a typed $NAME is resolved once", function()
      assert.equals(dollar, repo_of("$" .. TWICE))
    end)

    it("@spawn a file missing in $NAME is not looked up in the other folder", function()
      vim.fn.writefile({ "x" }, val .. "/only-here.txt")
      assert.is_nil(cli({ "blame", "only-here.txt" }, dollar).file)
    end)

    it("@spawn a leading ~ is the home folder, not a folder of that name", function()
      local name = "~/gitsuite-literal-names-spec-no-such-folder"
      F.copy(template, base .. "/" .. name)
      assert.same({}, cli({ "status", name }, base).repos)
      assert.equals(
        base .. "/" .. name,
        F.path(cli({ "status", "./" .. name }, base).repos[1].path)
      )
    end)
  end)

  describe("a row of the report tab", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({
      { vim.fn, "fnameescape" },
      { "gitsuite.util.notify", "info" },
      { "gitsuite.features.plugins.sources", "list" },
      { "gitsuite.features.plugins.report", "build" },
    })
    local window, said

    before_each(function()
      for _, mod in ipairs({ "", ".window", ".keys", ".render", ".model", ".seen", ".actions" }) do
        package.loaded["gitsuite.features.plugins.report_ui" .. mod] = nil
      end
      window = require("gitsuite.features.plugins.report_ui.window")
      window.set_seen_path(base .. "/seen.json")
      window.set_loader({
        cached = function()
          return { counts = false, files = {} }
        end,
        request = function() end,
        stop = function() end,
      })
      said = {}
      require("gitsuite.util.notify").info = function(msg)
        said[#said + 1] = msg
      end
    end)

    after_each(function()
      window.reset()
      pcall(vim.cmd, "silent! tabonly")
    end)

    ---Presses `lhs` on the row of the clone in `dollar`.
    ---@param lhs string
    ---@param installed string[] folders of the installed plugins
    ---@param fresh string[] folders of the clones with changes, read again
    local function press_on_row(lhs, installed, fresh)
      local report = dofile(dir_of_spec .. "../fixtures/report_ui_report.lua")
      for _, e in ipairs(report.plugins) do
        if e.name == "broken.nvim" then e.dir = dollar end
      end
      require("gitsuite.features.plugins.sources").list = function()
        return vim.tbl_map(function(dir)
          return { name = vim.fs.basename(dir), dir = dir, managed_by = "clones", spec = {} }
        end, installed),
          { "clones" },
          {}
      end
      require("gitsuite.features.plugins.report").build = function(_, done)
        done({
          plugins = vim.tbl_map(function(dir)
            return { name = "x", dir = dir, status = "error", reason = "of " .. dir }
          end, fresh),
        }, {})
        return { stop = function() end }
      end
      require("gitsuite.features.plugins.report_ui").open(report)
      local st = window.state()
      local line = require("gitsuite.features.plugins.report_ui.render").find(
        st.rendered,
        { name = "broken.nvim" }
      )
      vim.api.nvim_win_set_cursor(st.list_win, { assert(line), 0 })
      press(st.list_buf, lhs)
    end

    ---@param text string
    local function assert_said(text)
      local all = table.concat(said, "\n")
      assert.truthy(all:find(text, 1, true), all)
    end

    it("is not replaced by the other clone", function()
      press_on_row("r", { dollar, val }, { val })
      assert_said("broken.nvim shows no change now")
    end)

    it("is replaced by its own", function()
      press_on_row("r", { dollar, val }, { dollar, val })
      local reason
      for _, e in ipairs(window.state().model.report.plugins) do
        if e.name == "broken.nvim" then reason = e.reason end
      end
      assert.equals("of " .. dollar, reason)
    end)

    it("opens its own CHANGELOG", function()
      escape_like_windows()
      editor_scope.open_file(base .. "/start.txt")
      vim.fn.writefile({ "mine" }, dollar .. "/CHANGELOG.md")
      vim.fn.writefile({ "other" }, val .. "/CHANGELOG.md")
      vim.fn.writefile({ "other" }, val .. "/NEWS")
      press_on_row("C", { dollar }, {})
      assert.equals(dollar .. "/CHANGELOG.md", current_file())
    end)

    it("does not find the CHANGELOG of the other clone", function()
      vim.fn.writefile({ "other" }, val .. "/CHANGELOG.md")
      press_on_row("C", { dollar }, {})
      assert_said("no CHANGELOG at the top of broken.nvim")
    end)

    it("is gone when only the other clone is installed", function()
      press_on_row("r", { val }, { val })
      assert_said("broken.nvim is not installed")
    end)
  end)

  describe("browsing a dashboard row", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({
      { vim.fn, "fnameescape" },
      { vim.uv, "fs_realpath" },
      { "gitsuite.util.notify", "notify" },
      { "ui.kit", "select" },
    })

    after_each(function()
      local buf = vim.fn.bufnr("gitsuite://dashboard")
      if buf ~= -1 then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
    end)

    ---@param repo string
    ---@param pick? string the entry that is picked
    ---@return table<string, boolean> names offered
    local function offered(repo, pick)
      local names = {}
      require("gitsuite.util.notify").notify = function() end
      require("ui.kit").select = function(opts)
        for _, e in ipairs(opts.items) do
          names[e.name] = true
          if e.name == pick then opts.on_select(e) end
        end
      end
      package.loaded["gitsuite.features.dashboard.view"] = nil
      require("gitsuite.features.dashboard.view").show({
        {
          name = "alpha",
          path = repo,
          branch = "main",
          ahead = 0,
          behind = 0,
          has_upstream = true,
          dirty = 0,
          state = "clean",
        },
      }, { output = "buffer" })
      local buf = vim.fn.bufnr("gitsuite://dashboard")
      for i, l in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
        if l:find("alpha", 1, true) then vim.api.nvim_win_set_cursor(0, { i, 0 }) end
      end
      for _, m in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do
        if m.lhs == "<CR>" then m.callback() end
      end
      return names
    end

    it("opens the picked file of that repository", function()
      escape_like_windows()
      offered(dollar, "a.txt")
      assert.equals(dollar .. "/a.txt", current_file())
    end)

    it("offers a link that stays inside a repository at the top of a drive", function()
      if not vim.uv.fs_symlink(dollar .. "/a.txt", dollar .. "/inside") then
        print("n/a  symbolic links cannot be made here")
        return
      end
      vim.uv.fs_realpath = function(path)
        return path == dollar and "E:/" or "E:/a.txt"
      end
      assert.is_true(offered(dollar)["inside"])
    end)

    it("offers a link that stays inside, not one into the other repository", function()
      for _, pair in ipairs({ { dollar, val }, { val, dollar } }) do
        local repo, other = pair[1], pair[2]
        if not vim.uv.fs_symlink(repo .. "/a.txt", repo .. "/inside") then
          print("n/a  symbolic links cannot be made here")
          return
        end
        assert(vim.uv.fs_symlink(other .. "/a.txt", repo .. "/outside"))
        local names = offered(repo)
        assert.is_true(names["a.txt"])
        assert.is_true(names["inside"])
        assert.is_nil(names["outside"], "a link out of the repository is not followed")
      end
    end)
  end)

  describe("the edited dashboard pages", function()
    local pages = require("gitsuite.state.dashboard_pages")
    local stdpath = vim.fn.stdpath

    before_each(function()
      vim.fn.stdpath = function(what)
        return what == "data" and base .. "/data" or stdpath(what)
      end
    end)

    after_each(function()
      vim.fn.stdpath = stdpath
    end)

    it("removing one row keeps the configured other one", function()
      pages.remove("p", dollar)
      assert.same({ val }, pages.apply("p", { val }))
      pages.remove("p", val)
      assert.same({}, pages.apply("p", { val }), "both are hidden on their own")
    end)

    it("removing one row keeps the added other one", function()
      pages.add("p", val)
      pages.remove("p", dollar)
      assert.same({ val }, pages.apply("p", {}))
    end)

    it("a row hides its entry in every spelling of the path", function()
      for i, pair in ipairs({
        { "//server/share/x", "//server/share/x" },
        { "\\\\server\\share\\x", "//server/share/x" },
        { "//server/share/x/", "//server/share/x" },
        { base .. "//val/", val },
        { base .. "/./val", val },
      }) do
        local configured, row = pair[1], pair[2]
        pages.remove("static" .. i, row)
        assert.same({}, pages.apply("static" .. i, { configured }), configured)
        pages.add("added" .. i, configured)
        pages.remove("added" .. i, row)
        assert.same({}, pages.apply("added" .. i, {}), configured)
      end
    end)

    it("a typed path resolves $NAME, once, and its row removes it", function()
      local typed = base .. "/$" .. TWICE
      pages.add("p", typed)
      pages.remove("p", val)
      assert.same({ typed }, pages.apply("p", {}), "it is not the variable's folder")
      pages.remove("p", dollar)
      assert.same({}, pages.apply("p", {}))
      pages.add("p", base .. "/" .. NAME)
      pages.remove("p", val)
      assert.same({}, pages.apply("p", {}))
    end)
  end)

  describe("opening a file", function()
    local G = dofile(dir_of_spec .. "spec_guard.lua")()
    G.install({
      { vim.fn, "fnameescape" },
      { "gitsuite.util.notify", "notify", "info", "warn" },
    })
    local literal = require("gitsuite.util.literal")

    before_each(function()
      escape_like_windows()
      local notify = require("gitsuite.util.notify")
      notify.notify, notify.info, notify.warn = function() end, function() end, function() end
      editor_scope.open_file(base .. "/start.txt")
    end)

    it("literal.ex takes the name as it is, whatever is in it", function()
      vim.uv.chdir(base)
      local names = { NAME .. "/a.txt", "+quit", "a `b` %#.txt", "~", "[x]" }
      -- no file on Windows can be called that
      if vim.fn.has("win32") == 0 then vim.list_extend(names, { "a|b", "*", 'a"b' }) end
      for _, name in ipairs(names) do
        literal.ex("edit", name)
        assert.equals(base .. "/" .. name, current_file())
      end
    end)

    ---Opens the panel on `dollar` and presses `lhs` on its changed a.txt.
    ---@param lhs string
    ---@param no_window? boolean there is no ordinary window to open it in
    local function press_in_panel(lhs, no_window)
      package.loaded["gitsuite.features.ui.panel"] = nil
      local panel = require("gitsuite.features.ui.panel")
      if no_window then panel._editor_window = function() end end
      vim.fn.writefile({ "changed" }, dollar .. "/a.txt")
      panel.open(dollar)
      assert(
        vim.wait(20000, function()
          return panel.state() ~= nil and panel.idle()
        end, 10),
        "the panel did not settle"
      )
      local files = panel.state().files
      for i, l in ipairs(vim.api.nvim_buf_get_lines(files.bufnr, 0, -1, false)) do
        if l == "  M  a.txt" then vim.api.nvim_win_set_cursor(files.winid, { i, 0 }) end
      end
      press(files.bufnr, lhs)
      if panel.state() then panel.close() end
      package.loaded["gitsuite.features.ui.panel"] = nil
    end

    it("@spawn the panel opens the file of that repository", function()
      press_in_panel("<CR>")
      assert.equals(dollar .. "/a.txt", current_file())
    end)

    it("@spawn also in a window of its own", function()
      local before = #vim.api.nvim_tabpage_list_wins(0)
      press_in_panel("<CR>", true)
      assert.equals(dollar .. "/a.txt", current_file())
      assert.equals(before + 1, #vim.api.nvim_tabpage_list_wins(0))
    end)

    it("@spawn also when it only adds it to the buffer list", function()
      press_in_panel("O")
      local listed = {}
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[b].buflisted then listed[F.path(vim.api.nvim_buf_get_name(b))] = true end
      end
      assert.is_true(listed[dollar .. "/a.txt"])
      assert.is_nil(listed[val .. "/a.txt"])
    end)

    it("lazygit's replace opens the file of that repository", function()
      editor_scope.open_file(val .. "/.git/HEAD")
      assert.is_true(require("gitsuite.features.ui.lazygit.replace").run(dollar .. "/a.txt"))
      assert.equals(dollar .. "/a.txt", current_file())
    end)
  end)
end)
