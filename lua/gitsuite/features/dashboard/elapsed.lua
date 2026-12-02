---@module 'gitsuite.features.dashboard.elapsed'
---@brief How long a dashboard command took: one clock, one way of writing it.
---@description
--- The closing message of `gf`, `gp`, `gP`, `gS`, fetch on open, the first scan
--- and `:Git dashboard update` all end with the same "in 12,3 s", so a
--- before/after of any performance change needs no stopwatch. The clock is a
--- field (`M.clock`) so a spec can hand in its own and never wait.

---@class GitSuiteDashboardElapsed
local M = {}

---Milliseconds on a monotonic clock. Replaced by specs.
---@type fun(): number
M.clock = function()
  return (vim.uv or vim.loop).hrtime() / 1e6
end

---Starts a stopwatch; calling the result gives the milliseconds since.
---@return fun(): number
function M.start()
  local t0 = M.clock()
  return function()
    return math.max(0, M.clock() - t0)
  end
end

---`12,3 s`: seconds with one decimal and a comma, the way the dashboard's
---messages state a duration.
---@param ms number
---@return string
function M.format(ms)
  return (("%.1f s"):format(ms / 1000):gsub("%.", ","))
end

return M
