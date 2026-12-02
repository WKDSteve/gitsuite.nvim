---@module 'gitsuite.features.dashboard.bulk'
---@brief Runs one action over many repositories: queue, slots, locks, cancel, generation.
---@description
--- The walk behind every dashboard batch (`gf`, `gp`, `gu`, ...), free of any
--- buffer: the view hands in how to redraw, how to re-read a row and what to do
--- with the results, and `repo_state` carries the per-repository phases and locks
--- the table reads. So the queue's rules can be tested by themselves.

local repo_state = require("gitsuite.features.dashboard.repo_state")
local notify = require("gitsuite.util.notify").notify

---@class GitSuiteBulkTarget
---@field path string Absolute repository path
---@field name string Name shown in the progress text and the results

---@class GitSuiteBulkOpts
---@field verb string Human-readable action name, also the lock holder
---@field targets GitSuiteBulkTarget[] In row order, which is the order they start in
---@field action fun(repo: string, on_done: GitSuiteDashboardActionDone): nil
---@field limit integer How many may run at once
---@field reread fun(path: string, on_record: fun(record: RepoDashboardRecord|nil)): nil
---@field on_reread fun(record: RepoDashboardRecord|nil): nil Stores a re-read row
---@field redraw fun(): nil Draws the table; called after every phase change
---@field on_finish fun(results: GitSuiteBulkResult[], ended: GitSuiteBulkEnd): nil Results in `targets` order; a target never started has none
---@field handle? table Progress handle (`on_cancel`, `update`, `finish`), when one could be made
---@field open? boolean The queue stays open for `push` until `close`: targets arrive while it runs (fetch on open, fed by the scan)
---@field open_limit? integer How many may run at once while an `open` queue is still open (its feeder still busy itself); `limit` once it is closed
---@field stop_after_failures? integer Stop starting further targets once this many have finished and every one of them failed (no network: one timeout per repository is a long wait for nothing)

---What `M.run` hands back for an `open` queue.
---@class GitSuiteBulkFeeder
---@field push fun(target: GitSuiteBulkTarget): boolean Queues one more target; false once the queue is closed, stopped or finished, or when it holds that path already
---@field close fun(): nil No more targets: the walk ends once the queued ones are through
---@field cancel fun(): nil The owner lets go of the walk (its dashboard was closed): nothing further starts, the ones in flight end, and `on_finish` hears `abandoned`

---How the walk ended, the second argument of `on_finish`.
---@class GitSuiteBulkEnd
---@field cancelled boolean Through the progress handle
---@field stopped boolean By `stop_after_failures`
---@field abandoned boolean By the feeder's `cancel`: nobody is looking at the result any more
---@field elapsed_ms number From the start of the walk to its last answer (`dashboard.elapsed`'s clock)

---@class GitSuiteDashboardBulk
local M = {}

---How often a batch retries a repository whose lock somebody else holds.
local LOCK_RETRY_MS = 100

---Runs `opts.action` over `opts.targets`, at most `opts.limit` at once, and
---hands all the results to `opts.on_finish` once the last slot is given back.
---
---Cancelling through the progress handle stops the queue from starting further
---repositories rather than killing the ones in flight: interrupting a `pull`
---mid-write is the one outcome worth avoiding.
---
---A callback that raises (a redraw, a re-read, the progress handle) is reported
---once and the walk goes on: a batch that never ends refuses every later batch,
---page switch and re-sort until Neovim restarts, which is worse than a stale row.
---
---An `open` queue starts with whatever `targets` holds (often nothing) and takes
---more through the returned feeder's `push`; it ends only after `close` and once
---the last queued target is through. Every pushed target is `pending` at once,
---like the up-front ones.
---@param opts GitSuiteBulkOpts
---@return GitSuiteBulkFeeder|nil feeder For an `open` queue; nil otherwise
function M.run(opts)
  local verb, handle = opts.verb, opts.handle
  -- A copy: an open queue appends to it, and the caller's list is not this walk's to grow.
  ---@type GitSuiteBulkTarget[]
  local targets = {}
  ---@type table<string, boolean>
  local queued = {}
  ---@type string[]
  local paths = {}
  for i, target in ipairs(opts.targets) do
    targets[i] = target
    paths[i] = target.path
    queued[target.path] = true
  end
  -- Closed from the start unless open: then the walk ends once `targets` is through.
  local closed = not opts.open

  local warned = false
  local function warn_once(err)
    if warned then return end
    warned = true
    notify(("bulk %s: %s"):format(verb, tostring(err)), vim.log.levels.WARN)
  end

  ---Runs a callback of the caller's; what it raises stays out of the walk.
  local function guarded(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then warn_once(err) end
  end

  local function redraw()
    guarded(opts.redraw)
  end

  -- Every target is queued up front, so the whole batch is visible as a column
  -- of "queued" cells instead of one row lighting up at a time with no clue
  -- what else is behind it. Per-repository phases carry this, so a row the
  -- batch is through with can take its own action meanwhile.
  --
  -- The generation keeps this batch's callbacks out of a newer batch's phases:
  -- should one start before this one is through (a page reload ends the running
  -- bulk), this one's late callbacks still release their locks but neither move
  -- the newer batch's rows nor end it.
  local generation = repo_state.begin_bulk(verb, paths)
  local stopwatch = require("gitsuite.features.dashboard.elapsed").start()
  redraw()

  local cancelled, stopped, abandoned = false, false, false
  local pump
  if handle then
    guarded(handle.on_cancel, handle, function()
      cancelled = true
      -- Pumped as well: with nothing in flight (an open queue waiting for the
      -- scan) no slot is ever given back, so only this call can end the walk.
      vim.schedule(function()
        if pump then pump() end
      end)
    end)
  end

  -- Filled per position in `targets`, so the summary lists repositories in
  -- row order whichever of the parallel ones finished first.
  ---@type table<integer, GitSuiteBulkResult>
  local results = {}
  local succeeded, completed, failed = 0, 0, 0
  local next_pos, running, finished = 1, 0, false

  local function finish()
    -- Clears the queue's own phases as well as the cancelled tail's. Row actions
    -- started meanwhile keep their own spinner and lock. A superseded batch ends
    -- nothing: the running bulk is the newer one's.
    repo_state.end_bulk(generation)
    redraw()

    if handle then
      guarded(
        handle.finish,
        handle,
        ("%s: %d of %d repositories"):format(verb, succeeded, #targets)
      )
    end
    ---@type GitSuiteBulkResult[]
    local ordered = {}
    for pos = 1, #targets do
      if results[pos] then ordered[#ordered + 1] = results[pos] end
    end
    opts.on_finish(ordered, {
      cancelled = cancelled,
      stopped = stopped,
      abandoned = abandoned,
      elapsed_ms = stopwatch(),
    })
  end

  local function launch(target, pos)
    repo_state.set_phase(target.path, "fetching", generation)
    redraw()
    if handle then
      guarded(handle.update, handle, { text = target.name, current = completed, total = #targets })
    end

    local function on_done(ok, err, detail, skipped)
      vim.schedule(function()
        repo_state.unlock(target.path)
        if ok then
          succeeded = succeeded + 1
        else
          failed = failed + 1
        end
        results[pos] = {
          name = target.name,
          ok = ok and true or false,
          err = (not ok) and (err or "unknown error") or nil,
          detail = ok and detail or nil,
          skipped = ok and skipped or nil,
        }

        -- The row is re-read *before* its slot is given up, not alongside it:
        -- fired off in parallel, the last repository's re-read would still be
        -- in flight when `finish()` draws the table and announces the batch as
        -- done, leaving that one row showing the state it had before its own
        -- push. The phase settles only after that re-read, so a row action
        -- started on it never races the batch's own stale refresh.
        local settled = false
        local function settle(new_record)
          -- Once only: a re-read that answered and then raised lands here twice.
          if settled then return end
          settled = true
          vim.schedule(function()
            guarded(opts.on_reread, new_record)
            repo_state.set_phase(target.path, ok and "done" or "failed", generation)
            redraw()
            running = running - 1
            completed = completed + 1
            -- Nothing but failures so far: most likely no network (or no access at
            -- all), and every further target would wait out its own timeout too.
            local limit = opts.stop_after_failures
            if limit and not cancelled and succeeded == 0 and failed >= limit then
              cancelled, stopped = true, true
            end
            pump()
          end)
        end
        local reread_ok, reread_err = pcall(opts.reread, target.path, settle)
        if not reread_ok then
          warn_once(reread_err)
          settle(nil)
        end
      end)
    end

    local started, start_err = pcall(opts.action, target.path, on_done)
    if not started then on_done(false, tostring(start_err)) end
  end

  -- Fills the free slots in row order; also the way the batch ends, once the
  -- last slot is given back.
  pump = function()
    if finished then return end
    local limit = (not closed and opts.open_limit) or opts.limit
    while running < limit and not cancelled and next_pos <= #targets do
      local target = targets[next_pos]
      -- Row actions only start on settled rows and this one is still queued, so
      -- the lock is normally free; should anything else hold it, the queue waits
      -- for it rather than starting a second `git` on the same repository.
      if not repo_state.try_lock(target.path, verb) then
        vim.defer_fn(pump, LOCK_RETRY_MS)
        return
      end
      local pos = next_pos
      next_pos = next_pos + 1
      running = running + 1
      launch(target, pos)
    end
    if running == 0 and (cancelled or (closed and next_pos > #targets)) then
      finished = true
      finish()
    end
  end

  pump()
  if not opts.open then return nil end

  ---@type GitSuiteBulkFeeder
  return {
    push = function(target)
      if closed or cancelled or finished or queued[target.path] then return false end
      queued[target.path] = true
      targets[#targets + 1] = target
      repo_state.set_phase(target.path, "pending", generation)
      redraw()
      pump()
      return true
    end,
    close = function()
      if closed then return end
      closed = true
      pump()
    end,
    cancel = function()
      if finished or cancelled then return end
      cancelled, abandoned = true, true
      pump()
    end,
  }
end

return M
