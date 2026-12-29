---@module 'gitsuite.features.dashboard'
---@brief Public entry point for `:Git dashboard` and `:Git dashboard update`.
---@description
--- Resolves the configured dashboard pages -- the default (unnamed)
--- `dashboard.base_dir`/`extra_paths` scan, plus every `dashboard.groups`
--- entry, in declaration order -- reads the requested one's git status and
--- hands the result to `features.dashboard.view` for the interactive
--- command, or runs a headless bulk update for `update`.
---
--- Moved from reposcope.nvim (`:Reposcope dashboard`/`:Reposcope update`):
--- a multi-repo git-status/action panel is git tooling, not repository
--- *discovery*, which is what reposcope.nvim stays scoped to.

local config = require("gitsuite.config")
local status = require("gitsuite.features.dashboard.status")
local repos_util = require("gitsuite.features.dashboard.repos")
local repo_name = require("gitsuite.util.repos").name
local actions = require("gitsuite.features.dashboard.actions")
local pages_state = require("gitsuite.state.dashboard_pages")
local progress = require("gitsuite.util.progress")
local notify = require("gitsuite.util.notify").notify

---@class GitSuiteDashboard
local M = {}

---One page `:Git dashboard` can show, and flip to/from with `<C-l>`/`<Right>`
---and `<C-h>`/`<Left>`.
---@class GitSuiteDashboardPage
---@field name string|nil `nil` for the default page (it scans `dir`/`dashboard.base_dir` instead of a fixed path list)
---@field paths string[]|nil `nil` for the default page

---Builds the ordered page list: the default page first, then every
---configured group that has a non-empty `name`, in declaration order.
---@return GitSuiteDashboardPage[]
local function build_pages()
  local pages = { { name = nil, paths = nil } }
  for _, group in ipairs(config.get().dashboard.groups or {}) do
    if type(group) == "table" and type(group.name) == "string" and group.name ~= "" then
      pages[#pages + 1] = { name = group.name, paths = group.paths or {} }
    end
  end
  return pages
end

---Reads one page's git status. The default page scans `dir`/`base_dir`
---exactly like `status.scan`; a named page resolves its (persisted-overlay
---adjusted) `paths` via `status.scan_group`.
---@param page GitSuiteDashboardPage
---@param dir string|nil Explicit directory override; only meaningful for the default page
---@param on_done fun(records: RepoDashboardRecord[], errors: string[]): nil
---@param stream? GitSuiteDashboardScanStream Forwarded to `status.scan`/`status.scan_group`; see there
local function scan_page(page, dir, on_done, stream)
  if not page.name then
    status.scan(dir, on_done, stream)
    return
  end
  local paths = pages_state.apply(page.name, page.paths or {})
  status.scan_group(paths, on_done, stream, page.name)
end

---Opens `:Git dashboard [dir] [--out] [--to]`.
---
---A popup output opens its float right away, before the first page's
---repositories are even discovered on disk, and fills it in as each one's
---status comes back (`view.live_begin`/`live_discover`/`live_record`): the
---directory-wide read this used to wait on in full before showing anything
---at all can run to several seconds on a few dozen clones. Every other
---output mode is unaffected -- `view.live_begin` is itself a no-op for them.
---
---With `dashboard.fetch_on_open`, an interactive output also fetches the page
---it opens with: every repository whose row the scan has read goes into an open
---fetch queue (`view.fetch_pipeline`) right away, and the queue is closed once
---the scan is through. So fetching overlaps the scan instead of waiting for it.
---`fetch` overrules the option for this one opening: `true` fetches even with
---`fetch_on_open = false`, `false` does not even with `true`, `nil` follows the option.
---@param dir string|nil
---@param output GitSuiteDashboardOutputMode|nil
---@param out_path string|nil
---@param fetch boolean|nil `:Git dashboard --fetch` / `--no-fetch`
---@param force boolean|nil Replace an existing `out_path` without asking (`:Git! dashboard`)
---@return nil
function M.show(dir, output, out_path, fetch, force)
  local pages = build_pages()
  local view = require("gitsuite.features.dashboard.view")
  -- Reading the repositories takes a while; the answer belongs in the window it was asked in.
  local asked_in = vim.api.nvim_get_current_win()
  local live, live_surf = view.live_begin(output or "popup")
  -- A batch still running from a dashboard closed meanwhile re-reads rows
  -- while this scan runs; those re-reads are newer than what it reads.
  local reread_since = view.reread_mark()

  local mode = output or "popup"
  local interactive = mode == "popup" or mode == "buffer" or mode == "split" or mode == "vsplit"
  ---@type GitSuiteBulkFeeder|nil
  local feeder
  ---@type GitSuitePrecheck|nil
  local precheck
  local fetch_wanted = fetch
  if fetch_wanted == nil then fetch_wanted = config.get().dashboard.fetch_on_open end
  if interactive and fetch_wanted then
    feeder, precheck = view.fetch_pipeline()
  end

  ---@type GitSuiteDashboardScanStream|nil
  local stream
  if live or feeder then
    stream = {
      -- Guarded: a raise here would stop the scan before its callback, so the
      -- open fetch queue would never be closed and would block `gf` for good.
      on_discover = (live or precheck)
          and function(paths)
            if live then
              local ok, err = pcall(view.live_discover, paths)
              if not ok then notify("dashboard: " .. tostring(err), vim.log.levels.WARN) end
            end
            -- The whole page is known before any row is read: one query for all of it.
            if precheck then pcall(precheck.start, precheck, paths) end
          end
        or nil,
      on_record = function(path, record, err)
        if live then
          local ok, live_err = pcall(view.live_record, path, record, err)
          if not ok then notify("dashboard: " .. tostring(live_err), vim.log.levels.WARN) end
        end
        -- A repository that could not be read is left out: its fetch would fail
        -- the same way, and count towards stopping the queue for no network.
        if feeder and record then
          local ok, push_err = pcall(feeder.push, { path = path, name = record.name })
          if not ok then notify("fetch on open: " .. tostring(push_err), vim.log.levels.WARN) end
        end
      end,
    }
  end

  scan_page(pages[1], dir, function(records, errors)
    -- Closed first: whatever happens below, a queue left open would hold the
    -- batch (and refuse every `gf` and page switch) until Neovim restarts.
    if feeder then feeder.close() end
    if #records > 0 or #pages > 1 then
      view.show(records, {
        output = output,
        path = out_path,
        force = force,
        dir = dir,
        reread_since = reread_since,
        pages = pages,
        page_index = 1,
        on_switch_page = function(page, on_switched)
          scan_page(page, dir, on_switched)
        end,
        win = asked_in,
        live_surf = live_surf,
      })
    elseif live_surf and not live_surf:is_valid() then
      view.live_abort(live_surf) -- closed meanwhile: nothing pops up
      return
    elseif interactive then
      -- Nothing to show: say why in the dashboard's own window instead of
      -- closing it with a notification (features/dashboard/empty.lua).
      if live_surf then view.live_abort(live_surf) end
      local diag = repos_util.diagnose(dir)
      if diag then
        -- The window says it: the refusal `status.scan` reported is the same news.
        -- Anything else (an extra path that failed to read) is listed in the window.
        local rest = {}
        for _, e in ipairs(errors) do
          if
            not (
              e:find("^No git repositories found in ")
              or e:find("^No repository directory provided")
              or e:find("^Repository directory is not accessible")
              or e:find("^Cannot read repository status")
            )
          then
            rest[#rest + 1] = e
          end
        end
        diag.errors = rest
        errors = {}
      else
        diag =
          { reason = "read_failed", base_dir = repos_util.resolve_base_dir(dir), errors = errors }
      end
      require("gitsuite.features.dashboard.empty").show(diag, {
        retry = function()
          M.show(dir, output, out_path, fetch)
        end,
        -- The accepted root is the session's base_dir; an explicit `dir` would win over it.
        open = function()
          M.show(nil, output, out_path, fetch)
        end,
      })
    elseif live then
      view.live_abort()
    end
    if #errors > 0 then
      notify(
        ("%d repositor%s could not be read:\n\n%s"):format(
          #errors,
          #errors == 1 and "y" or "ies",
          table.concat(errors, "\n")
        ),
        vim.log.levels.WARN
      )
    end
  end, stream)
end

---Updates every repository found in the resolved base directory: fetch,
---then fast-forward pull, sequentially (a rate limit or an auth-prompt
---storm is the alternative for a few dozen simultaneous network calls).
---Scoped to the default page only -- same directory-wide sweep
---`:Reposcope update` ran, not group-aware.
---
---Validation failures (missing git, inaccessible directory, no
---repositories) are reported via notification and abort early without
---invoking `on_complete`.
---@param path string|nil Optional directory override (defaults to `dashboard.base_dir`)
---@param on_complete fun(updated: integer, errors: string[], elapsed_ms: number): nil|nil Called once on completion
---@return nil
function M.update_all(path, on_complete)
  if not require("gitsuite.util.program").installed("git") then
    notify("Cannot update repositories: 'git' is not available in PATH", 4)
    return
  end

  local base_dir = repos_util.resolve_base_dir(path)
  if not base_dir then
    notify("No repository directory provided and dashboard.base_dir is not set", 4)
    return
  end

  local stat = (vim.uv or vim.loop).fs_stat(base_dir)
  if not stat or stat.type ~= "directory" then
    notify("Repository directory is not accessible: " .. base_dir, 4)
    return
  end

  local repos = repos_util.collect_repos(base_dir)
  if #repos == 0 then
    notify("No git repositories found in " .. base_dir, 3)
    return
  end

  notify(("Updating %d repositories in %s ..."):format(#repos, base_dir), 2)

  ---@type string[]
  local errors = {}
  local updated = 0
  local index = 1

  local handle = progress.create(("updating %d repositories"):format(#repos), #repos)
  local elapsed = require("gitsuite.features.dashboard.elapsed")
  local stopwatch = elapsed.start()

  -- Cancelling stops the queue rather than killing the in-flight `git`
  -- process: a half-applied fetch is harmless and finishes in a moment
  -- anyway, whereas interrupting a `pull` mid-write is the one thing worth
  -- avoiding here. Repositories already updated stay updated, and
  -- `on_complete` still reports the real count.
  local cancelled = false
  if handle then handle:on_cancel(function()
    cancelled = true
  end) end

  local function run_next()
    local repo = repos[index]
    if not repo or cancelled then
      local took = stopwatch()
      if handle and not cancelled then
        handle:finish(
          ("updated %d of %d repositories in %s"):format(updated, #repos, elapsed.format(took))
        )
      end
      vim.schedule(function()
        if on_complete then on_complete(updated, errors, took) end
      end)
      return
    end

    -- Named before the call, not after: the indicator should show what is
    -- currently being fetched, not what was last finished.
    if handle then
      handle:update({ text = repo_name(repo), current = index - 1, total = #repos })
    end

    actions.update(repo, function(ok, err)
      if ok then
        updated = updated + 1
        notify("Updated " .. repo_name(repo), 2)
      else
        errors[#errors + 1] = repo_name(repo) .. ": " .. (err or "unknown error")
      end

      index = index + 1
      run_next()
    end)
  end

  run_next()
end

return M
