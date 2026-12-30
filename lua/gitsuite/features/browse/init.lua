---@module 'gitsuite.features.browse'
--- `:Git browse file|selection|repo` -- open the current file/selection/repo
--- on its web host (GitHub, GitLab, Codeberg, or a self-hosted instance
--- declared in `cfg.browse.hosts`). Replaces vim-rhubarb's `:Gbrowse`
--- entirely.
---
--- reposcope.nvim has no file->web-URL mapping to reuse (only hardcoded
--- README-fetch URLs, see README.md). open.nvim is an optional dependency
--- of THIS feature only (LUA-05): gitsuite.nvim as a whole stays usable
--- without it, only `:Git browse *` degrades to a clear error.
---
--- This file is the impure shell (buffer/cursor reads, the actual git
--- calls, opening the browser) around `lib.nvim.git.remote`'s pure
--- parsing/building (GS-16: moved there once github_stats.nvim and
--- docmap.nvim needed the same remote-URL grammar this module used
--- to own alone as `features/browse/url.lua`).

local gitq = require("gitsuite.util.gitq")
local url = require("lib.nvim.git.remote")
local notify = require("gitsuite.util.notify")

local M = {}

---@internal
---@param bufnr integer
---@return string|nil dir
---@return string|nil basename
local function file_location(bufnr)
  local abspath = vim.api.nvim_buf_get_name(bufnr)
  if abspath == "" then return nil, nil end
  return vim.fs.dirname(abspath), vim.fs.basename(abspath)
end

---@internal
--- A remote URL as a message may show it: without user, password or token, and
--- without a query (`?private_token=...`). A password can hold an `@` of its
--- own, so everything up to the last one goes. That holds for the short form
--- `user:token@host:path` too, and for whatever else is no path: a path on this
--- machine or a share has no credentials, and an `@` in it is part of a name.
---@param remote_url string
---@return string
local function without_credentials(remote_url)
  local scheme, rest = remote_url:match("^(%w[%w+.-]*://)(.*)$")
  if not scheme then
    if remote_url:find("^[/\\.~]") or remote_url:find("^%a:[/\\]") then return remote_url end
    scheme, rest = "", remote_url
  end
  return scheme .. rest:gsub("^.*@", ""):gsub("[?#].*$", "")
end

---@internal
--- The URL of the remote to use in a repository without an `origin`: the remote
--- the branch tracks, else the only one there is. With several and no upstream
--- there is nothing to choose by, so their names are reported. An upstream that
--- names no remote counts as none: `.` (a local branch), a removed remote, a
--- plain URL (which could hold credentials, and is never shown).
---@param dir string
---@param branch string|nil nil on a detached HEAD, which has no upstream
---@param done fun(remote_url: string|nil, err: string|nil)
local function other_remote(dir, branch, done)
  local queries = { { args = { "remote" }, opts = { dir = dir } } }
  if branch then
    queries[2] = {
      args = { "config", "--get", ("branch.%s.remote"):format(branch) },
      opts = { dir = dir },
    }
  end
  gitq.all(queries, function(res)
    if res[1].code ~= 0 then return done(nil, gitq.failure(res[1], "no 'origin' remote")) end
    local names = vim.split(res[1].stdout or "", "%s+", { trimempty = true })
    if #names == 0 then return done(nil, "no 'origin' remote") end
    local upstream = res[2] and gitq.line(res[2])
    local name = vim.tbl_contains(names, upstream) and upstream or (#names == 1 and names[1])
    if not name then
      return done(
        nil,
        ("no 'origin' remote, and no upstream to choose one of these by: %s"):format(
          table.concat(names, ", ")
        )
      )
    end
    gitq.run({ "remote", "get-url", "--", name }, { dir = dir }, function(got)
      local remote_url = gitq.line(got)
      if not remote_url then
        return done(nil, gitq.failure(got, ("the remote '%s' has no URL"):format(name)))
      end
      done(remote_url, nil)
    end)
  end)
end

---@internal
--- Resolve remote/host/branch/relative-path for the current buffer.
--- Every failure reason is distinct (ERR-10/11) so the caller can say
--- exactly what went wrong instead of one generic "browse failed".
---
--- The three git queries (`remote get-url`, `symbolic-ref`, `ls-files`) start
--- together and the editor does not wait for them: `done` comes from the event
--- loop. Only a detached HEAD costs a further call (`rev-parse --short HEAD`),
--- and a repository without an `origin` those of `other_remote`, after the others.
---@param bufnr integer
---@param done fun(r: { kind: "github"|"gitlab"|"codeberg", remote: { host: string, owner: string, repo: string }, branch: string, ref: "branch"|"commit", rel_path: string }|nil, err: string|nil)
local function resolve(bufnr, done)
  local cfg = require("gitsuite.config").get()
  local dir, basename = file_location(bufnr)
  if not dir then return done(nil, "buffer has no file") end

  gitq.all({
    -- `--`: a remote name is caller data and must not be readable as an option.
    { args = { "remote", "get-url", "--", "origin" }, opts = { dir = dir } },
    { args = { "symbolic-ref", "--short", "HEAD" }, opts = { dir = dir } },
    -- `-z`: without it git quotes and escapes a name with an umlaut or a quote in it. The name
    -- itself is no pattern (`*.txt` and `:x` are file names on Unix).
    {
      args = { "--literal-pathspecs", "ls-files", "-z", "--full-name", "--", basename },
      opts = { dir = dir },
    },
  }, function(res)
    if res[1].code == -1 or res[1].timed_out then return done(nil, gitq.failure(res[1], "")) end
    local origin = gitq.line(res[1])
    local head = gitq.line(res[2])

    ---@param remote_url string
    local function with_remote(remote_url)
      local remote = url.parse_remote(remote_url)
      if not remote then
        return done(nil, "could not parse remote URL: " .. without_credentials(remote_url))
      end

      local kind = url.host_kind(remote.host, cfg.browse.hosts)
      if not kind then
        return done(
          nil,
          ("unrecognized host '%s' -- add it to browse.hosts in setup()"):format(remote.host)
        )
      end

      ---@param ref "branch"|"commit" what `branch` is: Codeberg serves the two under different paths
      local function finish(branch, ref)
        if not branch then
          return done(nil, "could not determine a branch or commit to link against")
        end
        local rel_path = res[3].code == 0 and (res[3].stdout or ""):match("^[^%z]+") or nil
        if not rel_path then return done(nil, "file is not tracked by git") end
        done({ kind = kind, remote = remote, branch = branch, ref = ref, rel_path = rel_path }, nil)
      end

      -- The branch, or (detached HEAD) the short commit hash.
      if head then return finish(head, "branch") end
      gitq.run({ "rev-parse", "--short", "HEAD" }, { dir = dir }, function(short)
        finish(gitq.line(short), "commit")
      end)
    end

    if origin then return with_remote(origin) end
    other_remote(dir, head, function(remote_url, err)
      if not remote_url then return done(nil, err) end
      with_remote(remote_url)
    end)
  end)
end

---@internal
--- Resolve, then build and open the URL; a newer `:Git browse` wins over one
--- that is still waiting for git (its late answer opens nothing).
---@param build fun(r: table): string|nil, string|nil the URL, or nil and why not
local function browse(build)
  local valid = gitq.ticket("browse")
  resolve(vim.api.nvim_get_current_buf(), function(r, err)
    if not valid() then return end
    if not r then
      notify.error("browse: " .. err)
      return
    end
    local web_url, why = build(r)
    if not web_url then
      notify.error("browse: " .. why)
      return
    end
    M.open_url(web_url)
  end)
end

---Open `web_url` in a browser through open.nvim.
---@param web_url string
function M.open_url(web_url)
  local ok_req, open_registry = pcall(require, "open.registry")
  if not ok_req then
    notify.error(
      'browse: open.nvim is not installed -- install "WKDSteve/open.nvim" to use :Git browse'
    )
    return
  end
  local ok, dispatch_err = open_registry.dispatch("browser", {
    text = web_url,
    is_url = true,
    is_path = false,
  })
  -- nil: open.nvim has a question on screen, nothing has failed
  if ok == false then notify.error("browse: " .. (dispatch_err or "could not open a browser")) end
end

---Open the current file on its web host (no line anchor).
---@return nil
function M.file()
  browse(function(r)
    return url.build(r.kind, r.remote, r.branch, r.rel_path, nil, nil, { ref = r.ref })
  end)
end

---Open the current visual selection on its web host: the lines given (a command's range), else those of the
---`'<`/`'>` marks. The marks are read now, not when git answered.
---@param first? integer
---@param last? integer
---@return nil
function M.selection(first, last)
  first = first or vim.fn.getpos("'<")[2]
  last = last or vim.fn.getpos("'>")[2]
  if first > last then
    first, last = last, first
  end
  browse(function(r)
    if first == 0 or last == 0 then return nil, 'no visual selection ("\'<"/"\'>" not set)' end
    return url.build(r.kind, r.remote, r.branch, r.rel_path, first, last, { ref = r.ref })
  end)
end

---Open the repository root on its web host.
---@return nil
function M.repo()
  browse(function(r)
    return url.build(r.kind, r.remote, r.branch, nil)
  end)
end

return M
