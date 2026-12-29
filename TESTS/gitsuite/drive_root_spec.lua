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
      vim.cmd("silent! only!")
      assert.is_true(ok, tostring(err))
      assert.same({ ROOT, ROOT .. "clone" }, listed)
      assert.equals(ROOT .. "link", resolved[1])
    end)
  end)
end)
