---@module 'gitsuite.features.dashboard.poller'
---@brief `dashboard.fetch_poll`: asks GitHub in the background which clones moved, and only remembers it.
---@description
--- Opt-in (`dashboard.fetch_poll = true`, off by default). At an interval (`dashboard.fetch_poll_interval`
--- seconds) it runs the GitHub precheck (`precheck.lua`: one GraphQL query per 50 clones) on the repositories
--- of the default dashboard page, even with no dashboard open, and keeps the verdicts. It never runs git and
--- never fetches: the dashboard shows "⇣" behind the state of a clone that moved when it opens, and a fetch
--- (`gf`, fetch on open) with the precheck on reuses a verdict that is at most one interval old instead of
--- asking again, so it starts at once and fetches only what moved.
---
--- It stays out of the way:
---   * it waits `FIRST_DELAY_MS` after start, so Neovim's own startup is not in its way;
---   * `FocusLost` pauses it, `FocusGained` takes it up again (a check that fell due meanwhile runs one
---     second later);
---   * a failed check (no answer, rate limit) doubles the wait, up to `MAX_BACKOFF` times the interval,
---     and a good one resets it;
---   * with no token, or nothing on GitHub to ask about, it asks again only at the longest wait, never in a
---     tight loop.

local precheck = require("gitsuite.features.dashboard.precheck")

local M = {}

---Delay before the first check after start, in ms.
M.FIRST_DELAY_MS = 30000
---The longest wait is this many intervals.
M.MAX_BACKOFF = 8
---A check that fell due while paused runs this long after the focus came back, in ms.
M.RESUME_DELAY_MS = 1000

---Seams for the specs.
M.now = function()
  return (vim.uv or vim.loop).now()
end
---@return { start: fun(self, ms: integer, rep: integer, cb: fun()), stop: fun(self), close: fun(self) }
M.new_timer = function()
  return (vim.uv or vim.loop).new_timer()
end

local augroup = "GitsuiteFetchPoll"

---@class GitSuitePollerState
---@field running boolean Started and not stopped
---@field paused boolean Neovim lost the focus
---@field busy boolean A check is in flight
---@field interval_ms integer
---@field failures integer Failed checks in a row
---@field dormant boolean The last check had nothing to ask (no token, no GitHub clone)
---@field last_check integer|nil Clock of the last finished check, ms
---@field checks integer Checks finished since start
---@field timer table|nil
local S = {
  running = false,
  paused = false,
  busy = false,
  interval_ms = 0,
  failures = 0,
  dormant = false,
  checks = 0,
}

---The repositories of the default dashboard page: the scan of `base_dir` plus `extra_paths`.
---@return string[]
function M.paths()
  local config = require("gitsuite.config")
  local repos_util = require("gitsuite.util.repos")
  local dashboard = config.get().dashboard
  local repos = require("gitsuite.features.dashboard.repos")
  local paths = {}
  local base = repos.resolve_base_dir(nil)
  if base then
    if repos_util.is_git_repo(base) then
      paths[1] = base
    else
      paths = repos_util.collect_repos(base)
    end
  end
  vim.list_extend(paths, repos.resolve_group_repos(dashboard.extra_paths or {}, paths))
  return paths
end

---How long to wait before the next check, in ms.
---@return integer
function M.next_delay_ms()
  local factor = 1
  if S.dormant then
    factor = M.MAX_BACKOFF
  elseif S.failures > 0 then
    factor = math.min(2 ^ S.failures, M.MAX_BACKOFF)
  end
  return math.floor(S.interval_ms * factor)
end

---One check, now. `on_done` gets the precheck that ran.
---@param on_done? fun(pc: GitSuitePrecheck)
---@return nil
function M.tick(on_done)
  if S.busy then return end
  S.busy = true
  local pc = precheck.new()
  pc:start(M.paths())
  pc:wait(function()
    S.busy = false
    S.checks = S.checks + 1
    S.last_check = M.now()
    if pc.failure then
      S.failures = S.failures + 1
      S.dormant = pc.asked == 0 and pc.cached == 0
    else
      S.failures = 0
      S.dormant = pc.asked == 0 and pc.cached == 0
    end
    if on_done then on_done(pc) end
  end)
end

local function stop_timer()
  local timer = S.timer
  S.timer = nil
  if timer then
    pcall(timer.stop, timer)
    pcall(timer.close, timer)
  end
end

---Arms the timer for the next check after `delay_ms`.
---@param delay_ms integer
local function arm(delay_ms)
  stop_timer()
  if not S.running or S.paused then return end
  local timer = M.new_timer()
  S.timer = timer
  timer:start(
    math.max(1, delay_ms),
    0,
    vim.schedule_wrap(function()
      if S.timer ~= timer then return end
      S.timer = nil
      pcall(timer.close, timer)
      if not S.running or S.paused then return end
      M.tick(function()
        arm(M.next_delay_ms())
      end)
    end)
  )
end

---@return nil
local function on_focus_lost()
  S.paused = true
  stop_timer()
end

---@return nil
local function on_focus_gained()
  if not S.running or not S.paused then return end
  S.paused = false
  if S.busy then return end
  local waited = S.last_check and (M.now() - S.last_check) or math.huge
  local left = M.next_delay_ms() - waited
  arm(left <= 0 and M.RESUME_DELAY_MS or left)
end

---Starts the poller with the interval of `dashboard.fetch_poll_interval`; a second call restarts it.
---@param cfg GitSuite.Config
---@return nil
function M.setup(cfg)
  M.stop()
  local dashboard = cfg.dashboard
  if not dashboard.fetch_poll then return end
  S.running = true
  S.interval_ms = (dashboard.fetch_poll_interval or 900) * 1000
  -- a verdict is reused for as long as one interval: a check is due by then
  precheck.verdict_ttl_ms = S.interval_ms
  local group = vim.api.nvim_create_augroup(augroup, { clear = true })
  vim.api.nvim_create_autocmd("FocusLost", { group = group, callback = on_focus_lost })
  vim.api.nvim_create_autocmd("FocusGained", { group = group, callback = on_focus_gained })
  vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = M.stop })
  arm(M.FIRST_DELAY_MS)
end

---Stops the poller and forgets what it learned.
---@return nil
function M.stop()
  stop_timer()
  S.running, S.paused, S.busy = false, false, false
  S.failures, S.dormant, S.last_check, S.checks = 0, false, nil, 0
  precheck.verdict_ttl_ms = 0
  precheck.forget_all()
  pcall(vim.api.nvim_del_augroup_by_name, augroup)
end

---What the poller is doing, for `:checkhealth` and the specs.
---@return GitSuitePollerState
function M.state()
  return vim.deepcopy(S)
end

return M
