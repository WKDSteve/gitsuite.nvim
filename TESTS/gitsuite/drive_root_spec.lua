-- TESTS/gitsuite/drive_root_spec.lua -- the root of a drive (`E:/`) or of the file system (`/`) as a dashboard root or a
-- repository: what lies in it gets one slash, and the keys of one place agree. No real root is read: `Q:/` and `/` are
-- answered by doubles.
---@diagnostic disable: undefined-field, duplicate-set-field -- luassert extends `assert`; the doubles replace uv calls.

describe("gitsuite: a root ends in a slash", function()
  local uv = vim.uv or vim.loop
  local repos = require("gitsuite.util.repos")
  local WIN = vim.fn.has("win32") == 1
  local ROOT = WIN and "Q:/" or "/"
  local saved = {}

  ---The folders below ROOT: `clone` is a repository, `plain` is none.
  before_each(function()
    for _, name in ipairs({ "fs_scandir", "fs_scandir_next", "fs_stat", "fs_lstat" }) do
      saved[name] = uv[name]
    end
    local function stat(path)
      local dirs = { [ROOT] = true, [ROOT .. "clone"] = true, [ROOT .. "clone/.git"] = true }
      return dirs[(path:gsub("//+", "/"))] and { type = "directory" } or nil
    end
    uv.fs_stat, uv.fs_lstat = stat, stat
    uv.fs_scandir = function(path)
      return path == ROOT and { "clone", "plain" } or nil
    end
    uv.fs_scandir_next = function(handle)
      local name = table.remove(handle, 1)
      if name then return name, "directory" end
    end
  end)

  after_each(function()
    for name, f in pairs(saved) do
      uv[name] = f
    end
  end)

  it("collect_repos: one slash", function()
    assert.same({ ROOT .. "clone" }, repos.collect_repos(ROOT))
  end)

  it("the auto-scan finds a repository once, from the root and from its own location", function()
    local autoscan = require("gitsuite.features.dashboard.autoscan")
    local locations = autoscan.locations
    autoscan.locations = function()
      return { ROOT, ROOT .. "clone" }
    end
    local result
    autoscan.scan({ depth = 1 }, function(r)
      result = r
    end)
    autoscan.locations = locations
    vim.wait(5000, function()
      return result ~= nil
    end, 5)
    assert.same({ ROOT .. "clone" }, result.repos)
  end)

  it("a repository at a root is called by its path", function()
    assert.equals(ROOT, repos.name(ROOT))
    assert.equals("clone", repos.name(ROOT .. "clone"))
  end)

  it("a typed root is the repository there, not the one of the current folder", function()
    uv.fs_stat = function(path)
      path = path:gsub("//+", "/")
      return (path == ROOT or path == ROOT .. ".git") and { type = "directory" } or nil
    end
    local sources = require("gitsuite.features.plugins.sources")
    local list = sources.list
    sources.list = function()
      return {}
    end
    local target, err = sources.resolve(ROOT)
    sources.list = list
    assert.is_nil(err)
    assert.same({ kind = "path", name = ROOT, dir = ROOT }, target)
  end)

  it("the keys of a root agree", function()
    local key = WIN and "q:/" or "/"
    assert.equals(key, repos.comparison_key(ROOT))
    assert.equals(key, repos.normalize_path(ROOT))
    assert.equals(key, repos.literal_key(ROOT))
  end)

  describe("in the dashboard", function()
    local config = require("gitsuite.config")
    local git = require("lib.nvim.git")
    local pages = require("gitsuite.state.dashboard_pages")
    local kit = require("ui.kit")
    local view = require("gitsuite.features.dashboard.view")
    local real

    ---ROOT is a repository here, and so is `clone` in it.
    before_each(function()
      real = {
        run_async = git.run_async,
        apply = pages.apply,
        visible = pages.visible,
        select = kit.select,
        notify = vim.notify,
      }
      local dirs = {
        [ROOT] = true,
        [ROOT .. ".git"] = true,
        [ROOT .. "clone"] = true,
        [ROOT .. "clone/.git"] = true,
      }
      uv.fs_stat = function(path)
        return dirs[(path:gsub("//+", "/"))] and { type = "directory" } or nil
      end
      -- what this machine has added to or taken off its own dashboard is not asked
      pages.apply = function(_, static)
        return static
      end
      pages.visible = function(_, found)
        return found
      end
      vim.notify = function() end
    end)

    after_each(function()
      git.run_async, pages.apply, pages.visible = real.run_async, real.apply, real.visible
      kit.select, vim.notify = real.select, real.notify
      config.setup({})
    end)

    ---@param dir string
    ---@param extra string[] dashboard.extra_paths
    ---@param code integer What `git status` ends with
    ---@return string[] names, string[] paths, string[] errors
    local function scan(dir, extra, code)
      git.run_async = function(_, _, on_done)
        on_done({ code = code, stdout = "# branch.head main\n", stderr = "broken" })
        return { stop = function() end }
      end
      config.setup({ dashboard = { extra_paths = extra } })
      local records, errors
      require("gitsuite.features.dashboard.status").scan(dir, function(r, e)
        records, errors = r, e
      end)
      vim.wait(5000, function()
        return records ~= nil
      end, 5)
      local names, paths = {}, {}
      for i, r in ipairs(records) do
        names[i], paths[i] = r.name, r.path
      end
      return names, paths, errors
    end

    it("extra_paths takes a root, and its row is called by the path", function()
      local names, paths, errors = scan(ROOT .. "clone", { ROOT }, 0)
      assert.same({}, errors)
      assert.same({ ROOT .. "clone", ROOT }, paths)
      assert.same({ "clone", ROOT }, names)
    end)

    it("a root that was scanned already is not listed again by extra_paths", function()
      local _, paths = scan(ROOT, { ROOT, ROOT .. "clone/.." }, 0)
      assert.same({ ROOT }, paths)
    end)

    it("the error of a root names it", function()
      local _, _, errors = scan(ROOT, {}, 1)
      assert.same({ ROOT .. ": broken" }, errors)
    end)

    it("health finds the repository of a root in extra_paths", function()
      config.setup({ dashboard = { extra_paths = { ROOT } } })
      local saved_health, said = {}, {}
      for _, level in ipairs({ "start", "ok", "info", "warn", "error" }) do
        saved_health[level] = vim.health[level]
        vim.health[level] = function(msg)
          said[#said + 1] = level .. ": " .. msg
        end
      end
      local ok, err = pcall(require("gitsuite.health").check)
      for level, f in pairs(saved_health) do
        vim.health[level] = f
      end
      assert.is_true(ok, tostring(err))
      local text = table.concat(said, "\n")
      assert.is_not_nil(
        text:find("ok: dashboard.extra_paths: 1 configured repository", 1, true),
        text
      )
    end)

    it("the row shown while a root is being read has its path as the name", function()
      local started, surf = view.live_begin("popup")
      assert.is_true(started)
      view.live_discover({ ROOT })
      local text = table.concat(vim.api.nvim_buf_get_lines(surf.bufnr, 0, -1, false), "\n")
      view.live_abort(surf)
      assert.is_not_nil(text:find(ROOT, 1, true), text)
    end)

    it("the file list of a root asks for what lies in it with one slash", function()
      local listed, resolved, answer = {}, {}, nil
      uv.fs_scandir = function(path)
        listed[#listed + 1] = path
        return { "clone", "link" }
      end
      uv.fs_scandir_next = function(handle)
        local name = table.remove(handle, 1)
        if name then return name, name == "link" and "link" or "directory" end
      end
      local realpath = uv.fs_realpath
      uv.fs_realpath = function(path)
        resolved[#resolved + 1] = path
        return path
      end
      kit.select = function(o)
        answer = function(want)
          for _, item in ipairs(o.items) do
            if item.name == want then return o.on_select(item) end
          end
          error("not offered: " .. want)
        end
      end
      local ok, err = pcall(function()
        view.show({
          {
            name = ROOT,
            path = ROOT,
            branch = "main",
            ahead = 0,
            behind = 0,
            has_upstream = true,
            dirty = 0,
            state = "clean",
          },
        }, { output = "popup" })
        for row, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
          if line:find(ROOT, 1, true) then vim.api.nvim_win_set_cursor(0, { row, 0 }) end
        end
        vim.api.nvim_feedkeys(vim.keycode("<CR>"), "x", false)
        assert.is_function(answer, "a list was opened")
        listed, resolved = { listed[#listed] }, vim.list_slice(resolved, #resolved)
        answer("clone")
      end)
      uv.fs_realpath = realpath
      -- the dashboard and the list are floats: close them, or they outlive the case
      for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_config(win).relative ~= "" then
          pcall(vim.api.nvim_win_close, win, true)
        end
      end
      assert.is_true(ok, tostring(err))
      assert.same({ ROOT, ROOT .. "clone" }, listed)
      assert.equals(ROOT .. "link", resolved[1])
    end)
  end)

  describe("is called by its path in", function()
    local git = require("lib.nvim.git")
    local kit = require("ui.kit")
    local real, said

    before_each(function()
      real = { run_async = git.run_async, confirm = kit.confirm, notify = vim.notify }
      uv.fs_stat = function(path)
        path = path:gsub("//+", "/")
        return (path == ROOT or path == ROOT .. ".git") and { type = "directory" } or nil
      end
      said = {}
      vim.notify = function(msg)
        said[#said + 1] = tostring(msg)
      end
    end)

    after_each(function()
      git.run_async, kit.confirm, vim.notify = real.run_async, real.confirm, real.notify
    end)

    it("the update of every repository", function()
      local dashboard = require("gitsuite.features.dashboard")
      local actions = require("gitsuite.features.dashboard.actions")
      local found = require("gitsuite.features.dashboard.repos")
      local progress = require("gitsuite.util.progress")
      local old = { actions.update, found.collect_repos, progress.create }
      local shown, works = {}, true
      found.collect_repos = function()
        return { ROOT }
      end
      actions.update = function(_, on_done)
        on_done(works, not works and "broken" or nil)
      end
      progress.create = function()
        return {
          on_cancel = function() end,
          finish = function() end,
          update = function(_, o)
            shown[#shown + 1] = o.text
          end,
        }
      end
      local errors
      local ok, err = pcall(function()
        for _, w in ipairs({ true, false }) do
          works, errors = w, nil
          dashboard.update_all(ROOT, function(_, e)
            errors = e
          end)
          vim.wait(5000, function()
            return errors ~= nil
          end, 5)
        end
      end)
      actions.update, found.collect_repos, progress.create = old[1], old[2], old[3]
      assert.is_true(ok, tostring(err))
      assert.same({ ROOT, ROOT }, shown)
      assert.same({ ROOT .. ": broken" }, errors)
      local text = table.concat(said, "\n")
      assert.is_not_nil(text:find("Updated " .. ROOT, 1, true), text)
    end)

    it("a fetch that another worktree shares", function()
      local worktrees = require("gitsuite.features.dashboard.worktrees")
      local common_dir = worktrees.common_dir
      worktrees.common_dir = function()
        return "one"
      end
      local where
      local fetch = worktrees.share_fetch(function(_, on_done)
        on_done(true)
      end)
      local ok, err = pcall(function()
        fetch(ROOT, function() end)
        fetch(ROOT .. "tree", function(_, _, _, skipped)
          where = skipped
        end)
      end)
      worktrees.common_dir = common_dir
      assert.is_true(ok, tostring(err))
      assert.equals("fetched with " .. ROOT, where)
    end)

    it("the answer of the command line", function()
      local status = require("gitsuite.features.dashboard.status")
      local dashboard_one, stdout = status.dashboard_one, io.stdout
      local out = {}
      status.dashboard_one = function(_, on_done)
        on_done({ branch = "main", ahead = 0, behind = 0, dirty = 0, state = "clean" })
      end
      io.stdout = {
        write = function(_, text)
          out[#out + 1] = text
        end,
      }
      local ok, code = pcall(require("gitsuite.cli").run, { "status", ROOT })
      status.dashboard_one, io.stdout = dashboard_one, stdout
      assert.is_true(ok, tostring(code))
      local repo = vim.json.decode(out[1]).result.repos[1]
      assert.same({ ROOT, ROOT }, { repo.name, repo.path })
    end)

    it("the report of the hooks", function()
      local text = require("gitsuite.features.hooks").format({
        { status = "ok", repo = ROOT, id = "pre-push", message = "installed" },
      })
      assert.equals("ok  " .. ROOT .. "  pre-push: installed", text)
    end)

    ---Opens `panel` on ROOT. git answers for the repository at once, for the rest when `answer` is called.
    ---@param panel table
    ---@param slot string The float with the name in its title
    ---@return string first, string later The title it opens with, and the one after git has answered
    local function titles(panel, slot)
      local waiting = {}
      git.run_async = function(args, _, on_done)
        if args[2] == "--show-toplevel" then
          on_done({ code = 0, stdout = ROOT .. "\n", stderr = "" })
        else
          waiting[#waiting + 1] = function()
            on_done({ code = 0, stdout = "", stderr = "" })
          end
        end
        return { stop = function() end }
      end
      local layout, first = require("ui.kit.layout"), nil
      local mount = layout.mount
      layout.mount = function(spec, o)
        first = o.slot[slot].title
        return mount(spec, o)
      end
      local ok, err = pcall(panel.open, ROOT)
      layout.mount = mount
      assert.is_true(ok, tostring(err))
      local win = panel.state()[slot].winid
      local function title()
        local text = {}
        for _, chunk in ipairs(vim.api.nvim_win_get_config(win).title) do
          text[#text + 1] = chunk[1]
        end
        return table.concat(text)
      end
      vim.wait(5000, function()
        while waiting[1] do
          table.remove(waiting, 1)()
        end
        return panel.idle()
      end, 5)
      return first, title()
    end

    it("the title of the status panel, and what the panel says", function()
      local panel = require("gitsuite.features.ui.panel")
      local answer
      kit.confirm = function(o)
        answer = o.on_answer
      end
      local first, later
      local ok, err = pcall(function()
        first, later = titles(panel, "files")
        panel.state().op = { kind = "merge", label = "merging" }
        panel.op_menu()
      end)
      panel.close()
      assert.is_true(ok, tostring(err))
      assert.equals(" " .. ROOT .. " ", first)
      assert.equals(" " .. ROOT .. " · ", later:sub(1, #ROOT + 5))
      answer("Continue")
      local text = table.concat(said, "\n")
      assert.is_not_nil(text:find("no longer shows " .. ROOT .. ":", 1, true), text)
    end)

    it("the title of the log panel", function()
      local log = require("gitsuite.features.ui.log")
      local first, later
      local ok, err = pcall(function()
        first, later = titles(log, "list")
      end)
      log.close()
      assert.is_true(ok, tostring(err))
      assert.equals(" " .. ROOT .. " · log ", first)
      assert.equals(" " .. ROOT .. " · log · ", later:sub(1, #ROOT + 12))
    end)

    it("the message of a push", function()
      local actions = require("gitsuite.features.dashboard.actions")
      local push = actions.push
      actions.push = function(_, on_done)
        on_done(true)
      end
      local ok, err = pcall(
        require("gitsuite.features.ui.panel.ops").net,
        ROOT,
        "push",
        function() end
      )
      actions.push = push
      assert.is_true(ok, tostring(err))
      assert.is_not_nil(said[1]:find(" " .. ROOT .. " …", 1, true), said[1])
    end)
  end)
end)
