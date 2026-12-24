---@module 'gitsuite.features.dashboard.worktrees'
---@brief Linked worktrees share their remote-tracking refs: fetch that remote once per batch.
---@description
--- A directory made by `git worktree add` has a `.git` *file* ("gitdir: <main>/.git/worktrees/<name>")
--- and shares `refs/remotes/*` with the clone it hangs off. When both stand on one dashboard page, a
--- fetch in each fetches the same thing twice. `common_dir` finds what two directories share from
--- those files alone (no process), and `share_fetch` wraps a fetch action so that the first of a
--- group does the fetch and the others report its result without a git call of their own.
---
--- The first one to start fetches, whichever row that is: a later member that starts while it still
--- runs waits for it (it is already running, so no slot can be waiting for a row that never starts),
--- one that starts after it is through answers at once.

local literal = require("gitsuite.util.literal")

local M = {}

local uv = vim.uv or vim.loop

local IS_WIN = vim.fn.has("win32") == 1

---@param path string
---@return string
local function norm(path)
  -- The real path: git writes it into the `.git` file of a worktree (`/private/tmp/...` on macOS), while
  -- the dashboard may name the clone through a symlink (`/tmp/...`, or a repository linked into place).
  local p = literal.path(uv.fs_realpath(path) or path)
  p = p:gsub("/+$", "")
  return IS_WIN and p:lower() or p
end

---@param path string
---@return string|nil
local function read_line(path)
  local fd = io.open(path, "rb")
  if not fd then return nil end
  local line = fd:read("*l")
  fd:close()
  return line and vim.trim(line) or nil
end

---A path that may be relative to `base`, as an absolute one.
---@param base string
---@param path string
---@return string
local function resolve(base, path)
  if path:match("^%a:[/\\]") or path:sub(1, 1) == "/" or path:sub(1, 2) == "\\\\" then
    return path
  end
  return base .. "/" .. path
end

---The git directory that holds the shared refs of `repo`: its own `.git` for a clone, the main clone's
---`.git` for a linked worktree (found through `<gitdir>/commondir`), and the module directory of a
---submodule (no `commondir`, so nothing shared). Read from files only. nil when `repo` has no `.git`.
---@param repo string
---@return string|nil key Normalized, comparable
function M.common_dir(repo)
  local dotgit = repo .. "/.git"
  local stat = uv.fs_stat(dotgit)
  if not stat then return nil end
  if stat.type == "directory" then return norm(dotgit) end
  local line = read_line(dotgit)
  local gitdir = line and line:match("^gitdir:%s*(.+)$")
  if not gitdir then return nil end
  gitdir = literal.path(resolve(repo, vim.trim(gitdir)))
  local common = read_line(gitdir .. "/commondir")
  if not common then return norm(gitdir) end
  return norm(literal.path(resolve(gitdir, common)))
end

---Wraps `fetch` for ONE batch (one state per call): repositories that share a git directory are
---fetched once. The others answer with the result of that fetch and `skipped` naming where it ran.
---@param fetch fun(repo: string, on_done: GitSuiteDashboardActionDone): nil
---@param name_of? fun(repo: string): string How the dashboard names a repository
---@return fun(repo: string, on_done: GitSuiteDashboardActionDone): nil
function M.share_fetch(fetch, name_of)
  name_of = name_of or function(repo)
    return vim.fn.fnamemodify(repo, ":t")
  end
  ---@type table<string, { owner: string, done: boolean, ok: boolean, err: string|nil, waiting: fun()[] }>
  local groups = {}

  ---@param on_done GitSuiteDashboardActionDone
  ---@param group table
  local function follow(on_done, group)
    local function answer()
      local where = "fetched with " .. name_of(group.owner)
      if group.ok then
        on_done(true, nil, nil, where)
      else
        on_done(false, group.err or "fetch failed", nil, nil)
      end
    end
    if group.done then return answer() end
    group.waiting[#group.waiting + 1] = answer
  end

  return function(repo, on_done)
    local key = M.common_dir(repo)
    if not key then return fetch(repo, on_done) end
    local group = groups[key]
    if group then return follow(on_done, group) end
    group = { owner = repo, done = false, ok = false, waiting = {} }
    groups[key] = group
    ---@param ok boolean
    ---@param err string|nil
    local function settle(ok, err)
      if group.done then return end
      group.done, group.ok, group.err = true, ok and true or false, err
      local waiting = group.waiting
      group.waiting = {}
      for _, answer in ipairs(waiting) do
        answer()
      end
    end
    local started, start_err = pcall(fetch, repo, function(ok, err, detail, skipped)
      on_done(ok, err, detail, skipped)
      settle(ok, err)
    end)
    -- A fetch that raises never answers: the rows waiting for it would wait for ever and the batch
    -- never end. They fail with it, and the raise goes on to the walk, which reports this row.
    if not started then
      settle(false, tostring(start_err))
      error(start_err, 0)
    end
  end
end

return M
