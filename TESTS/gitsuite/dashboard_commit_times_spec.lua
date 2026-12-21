-- TESTS/gitsuite/dashboard_commit_times_spec.lua -- the commit date of HEAD is read once per commit: a scan of
-- an unchanged repository starts `git status` only, `git log` runs again once HEAD moves.
---@diagnostic disable: undefined-field
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
describe("gitsuite.features.dashboard.status commit times", function()
  editor_scope.install()
  local status = require("gitsuite.features.dashboard.status")
  local commit_times = require("gitsuite.state.commit_times")
  local git = require("lib.nvim.git")
  local real_run_async = git.run_async
  local real_stdpath = vim.fn.stdpath
  local root, cache, repo, verbs

  local function run(dir, args, env)
    local cmd = { "git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid" }
    vim.list_extend(cmd, { "-c", "commit.gpgsign=false", "-c", "core.hooksPath=" })
    vim.list_extend(cmd, args)
    local res = vim.system(cmd, { text = true, env = env }):wait()
    assert.equals(0, res.code, table.concat(cmd, " ") .. ": " .. tostring(res.stderr))
  end

  local function commit(ts)
    local date = ts .. " +0000"
    run(
      repo,
      { "commit", "--allow-empty", "-m", "c" },
      { GIT_COMMITTER_DATE = date, GIT_AUTHOR_DATE = date }
    )
  end

  local function read()
    verbs = {}
    local record, err
    status.dashboard_one(repo, function(r, e)
      record, err = r, e
    end)
    assert(
      vim.wait(20000, function()
        return record ~= nil or err ~= nil
      end),
      "the read never answered"
    )
    assert.is_nil(err)
    return record
  end

  before_each(function()
    root = vim.fn.tempname() .. "-gitsuite-commit-times"
    cache, repo = root .. "/cache", root .. "/repo"
    vim.fn.mkdir(cache, "p")
    vim.fn.mkdir(repo, "p")
    vim.fn.stdpath = function(what)
      if what == "cache" then return cache end
      return real_stdpath(what)
    end
    commit_times.reset()
    run(repo, { "init", "-q" })
    git.run_async = function(args, opts, on_done)
      verbs[#verbs + 1] = args[1]
      return real_run_async(args, opts, on_done)
    end
  end)

  after_each(function()
    git.run_async = real_run_async
    vim.fn.stdpath = real_stdpath
    commit_times.reset()
    vim.fn.delete(root, "rf")
  end)

  it("asks git log once per commit, across sessions", function()
    commit(1600000000)
    assert.equals(1600000000, read().last_commit)
    assert.same({ "status", "log" }, verbs)

    assert.equals(1600000000, read().last_commit)
    assert.same({ "status" }, verbs)

    commit_times.reset() -- a new session: only the file is left
    assert.equals(1600000000, read().last_commit)
    assert.same({ "status" }, verbs)

    commit(1700000000)
    assert.equals(1700000000, read().last_commit)
    assert.same({ "status", "log" }, verbs)
  end)

  it("a repository without commits starts no git log", function()
    assert.is_nil(read().last_commit)
    assert.same({ "status" }, verbs)
  end)

  it("a damaged cache file only costs the git log again", function()
    commit(1600000000)
    vim.fn.mkdir(cache .. "/gitsuite", "p")
    vim.fn.writefile({ '{"broken' }, cache .. "/gitsuite/commit_times.json")
    assert.equals(1600000000, read().last_commit)
    assert.same({ "status", "log" }, verbs)
    commit_times.reset()
    assert.equals(1600000000, read().last_commit)
    assert.same({ "status" }, verbs)
  end)
end)
