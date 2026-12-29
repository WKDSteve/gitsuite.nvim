---@module 'gitsuite.features.ui.panel.ops'
--- The status panel's calls that reach beyond the index: push, pull and fetch
--- (the dashboard's own actions, `gitsuite.features.dashboard.actions`, so
--- both mean the same: pull is `--ff-only`), and continuing or aborting a
--- merge, rebase, cherry-pick or revert that stopped on a conflict.
---
--- A network call takes the repository's lock in the dashboard's
--- `repo_state`, so the panel and a dashboard row never run git on the same
--- repository at once.
---
--- Every function reports to the user itself and ends with `on_done(ok)`; the
--- panel only reloads.

local git = require("lib.nvim.git")
local model = require("gitsuite.features.ui.panel.model")
local notify = require("gitsuite.util.notify")
local repo_name = require("gitsuite.util.repos").name

local M = {}

--- git's own wording, whatever language it is set to: `marker_files` reads it.
local C_LOCALE = { LC_ALL = "C", LANGUAGE = "C" }

--- Continuing commits; a hook may take its time.
local CONTINUE_TIMEOUT_MS = 120000

--- The longest a status file of git's directory is read (they hold a ref name or a number).
local PROBE_MAX_BYTES = 4096

---@class Gitsuite.Panel.NetVerb
---@field doing string
---@field nothing string what a call that changed nothing reports

---@type table<"push"|"pull"|"fetch", Gitsuite.Panel.NetVerb>
local NET = {
  push = { doing = "Pushing", nothing = "Nothing to push" },
  pull = { doing = "Pulling", nothing = "Already up to date" },
  fetch = { doing = "Fetching", nothing = "No new refs" },
}

--- Say once, when a panel opens, that git started this Neovim (as the editor
--- of `git commit`, a `reword`, a hook) and which of the variables it handed
--- over the panel's git calls leave out (`lib.nvim.git.session_env`): its index
--- (`GIT_INDEX_FILE`) and author belong to that one git command.
---@return string|nil message, nil when git did not start this Neovim
function M.session_note()
  local names = type(git.session_env) == "function" and git.session_env() or {}
  if #names == 0 then return nil end
  local msg = ("Neovim was started by git: the panel's git calls leave out %s"):format(
    table.concat(names, ", ")
  )
  notify.info(msg)
  return msg
end

--- Push, pull (fast-forward only) or fetch `root`.
---@param root string
---@param verb "push"|"pull"|"fetch"
---@param on_done fun(ok: boolean)
function M.net(root, verb, on_done)
  local repo_state = require("gitsuite.features.dashboard.repo_state")
  local acquired, why = repo_state.acquire(root, verb)
  if not acquired then
    notify.warn(("%s: %s"):format(verb, why or "busy"))
    on_done(false)
    return
  end
  notify.info(("%s %s …"):format(NET[verb].doing, repo_name(root)))
  require("gitsuite.features.dashboard.actions")[verb](root, function(ok, err, detail, skipped)
    repo_state.unlock(root)
    if not ok then
      notify.error(("%s failed: %s"):format(verb, err or "unknown error"))
    else
      notify.info(detail or skipped or NET[verb].nothing)
    end
    on_done(ok)
  end)
end

--- A `probe` for `model.operation` over the git directory `gitdir`.
---@param gitdir string
---@return fun(name: string): string|true|nil
function M.probe(gitdir)
  return function(name)
    local path = vim.fs.joinpath(gitdir, name)
    local stat = vim.uv.fs_stat(path)
    if not stat then return nil end
    if stat.type == "directory" then return true end
    local fd = io.open(path, "rb")
    if not fd then return "" end
    local text = fd:read(PROBE_MAX_BYTES) or ""
    fd:close()
    return text
  end
end

--- For a call that is given names, not patterns.
local LITERAL = { GIT_LITERAL_PATHSPECS = "1" }

---@param paths string[]
---@return string
local function listed(paths)
  local shown = vim.list_slice(paths, 1, 5)
  local more = #paths > 5 and ("\n  … and %d more"):format(#paths - 5) or ""
  return "  " .. table.concat(shown, "\n  ") .. more
end

---@param res { stdout?: string, stderr?: string, code?: integer }
---@param fallback string
---@return string
local function output_of(res, fallback)
  local text = vim.trim(((res.stderr or "") .. "\n" .. (res.stdout or "")))
  return text ~= "" and text or fallback
end

--- Whether the work-tree file still holds a conflict marker: a line that starts with a run of at
--- least seven `<`, `|` or `>` (git's own check looks for the same). Not a line of `=` alone, which
--- is a heading in Markdown. A side that was deleted, a binary file, a link and a submodule have none.
---@param path string absolute
---@return boolean
local function has_markers(path)
  local stat = vim.uv.fs_lstat(path)
  if not stat or stat.type ~= "file" then return false end
  local fd = io.open(path, "rb")
  if not fd then return false end
  local text = "\n" .. (fd:read("*a") or "") .. "\n"
  fd:close()
  for _, ch in ipairs({ "<", "|", ">" }) do
    if text:find("\n" .. ch:rep(7) .. ch .. "*%s") then return true end
  end
  return false
end

--- Stage every change of the work tree but the unmerged files that still hold conflict markers:
--- staging one marks it resolved. What is unmerged is asked of git now, not taken from the panel.
---@param root string
---@param on_done fun(ok: boolean)
function M.stage_all(root, on_done)
  local function finish(ok, err)
    if not ok then notify.error(err or "git add failed") end
    on_done(ok)
  end
  git.run_async({ "ls-files", "-u", "-z" }, { dir = root, read_only = true }, function(res)
    if not res.ok then return finish(false, output_of(res, "git ls-files failed")) end
    local marked, seen = {}, {}
    for path in (res.stdout or ""):gmatch("%x+ %x+ %d\t(%Z+)") do
      if not seen[path] and has_markers(root .. "/" .. path) then marked[#marked + 1] = path end
      seen[path] = true
    end
    if #marked == 0 then return git.stage_async({ "." }, { dir = root }, finish) end
    -- By name, not as "all but these": git 2.53 stages an unmerged file although a pathspec excludes it.
    git.run_async(
      { "ls-files", "-m", "-d", "-o", "--exclude-standard", "-z" },
      { dir = root, read_only = true },
      function(all)
        if not all.ok then return finish(false, output_of(all, "git ls-files failed")) end
        local taken, names = {}, {}
        for _, path in ipairs(marked) do
          taken[path] = true
        end
        local function take(path)
          if not taken[path] then names[#names + 1] = path end
          taken[path] = true
        end
        for path in pairs(seen) do
          take(path)
        end
        for path in (all.stdout or ""):gmatch("%Z+") do
          take(path)
        end
        local function left_out()
          notify.warn(
            ("Left out %d file%s with conflict markers (s stages a file anyway):\n%s"):format(
              #marked,
              #marked == 1 and "" or "s",
              listed(marked)
            )
          )
          finish(true)
        end
        if #names == 0 then return left_out() end
        -- On stdin: hundreds of names do not fit a Windows command line.
        git.run_async(
          { "add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul" },
          { dir = root, env = LITERAL, input = table.concat(names, "\0") .. "\0" },
          function(add)
            if add.ok then return left_out() end
            finish(false, output_of(add, "git add failed"))
          end
        )
      end
    )
  end)
end

--- Continue `op` once no file is unmerged. A staged change with a conflict
--- marker left in it is named and asked about first (default: Cancel).
---@param root string
---@param op Gitsuite.Panel.Operation
---@param conflicts Gitsuite.Panel.Entry[] the panel's Conflicts section
---@param on_done fun(ok: boolean)
function M.continue(root, op, conflicts, on_done)
  if #conflicts > 0 then
    local paths = vim.tbl_map(function(e)
      return e.path
    end, conflicts)
    notify.warn(
      ("Cannot continue the %s: %d file%s still unmerged. Resolve, then stage (s):\n%s"):format(
        op.kind,
        #paths,
        #paths == 1 and " is" or "s are",
        listed(paths)
      )
    )
    on_done(false)
    return
  end
  git.run_async(
    { "diff", "--cached", "--check" },
    { dir = root, read_only = true, env = C_LOCALE },
    function(check)
      local function go()
        git.run_async(
          model.op_args(op, "continue"),
          -- The message git prepared is taken as it is; the panel has no editor to offer here.
          { dir = root, env = { GIT_EDITOR = "true" }, timeout_ms = CONTINUE_TIMEOUT_MS },
          function(res)
            if res.ok then
              notify.info(("Continued the %s"):format(op.kind))
            else
              notify.error(output_of(res, ("git %s --continue failed"):format(op.kind)))
            end
            on_done(res.ok == true)
          end
        )
      end
      local marked = model.marker_files(check.stdout)
      -- --check answers 0 or 2; anything else (killed, git gone) says nothing about markers.
      local checked = check.code == 0 or check.code == 2
      if checked and #marked == 0 then
        go()
        return
      end
      -- Asked, not refused: a file may hold marker-shaped lines on purpose (a test fixture, docs).
      require("ui.kit").confirm({
        question = checked
            and ("Conflict markers are left in what is staged:\n%s\nContinue the %s anyway?"):format(
              listed(marked),
              op.kind
            )
          or ("Could not check what is staged for conflict markers:\n  %s\nContinue the %s anyway?"):format(
            output_of(check, "git diff --check failed"),
            op.kind
          ),
        choices = { "Continue anyway", "Cancel" },
        default = 2,
        kind = "warn",
        on_answer = function(choice)
          if choice == "Continue anyway" then
            go()
          else
            on_done(false)
          end
        end,
      })
    end
  )
end

--- Abort `op`: the work tree and the index go back to where it started.
---@param root string
---@param op Gitsuite.Panel.Operation
---@param on_done fun(ok: boolean)
function M.abort(root, op, on_done)
  git.run_async(model.op_args(op, "abort"), { dir = root }, function(res)
    if res.ok then
      notify.info(("Aborted the %s"):format(op.kind))
    else
      notify.error(output_of(res, ("git %s --abort failed"):format(op.kind)))
    end
    on_done(res.ok == true)
  end)
end

return M
