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
end)
