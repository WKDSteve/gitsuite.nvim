---@module 'gitsuite.features.dashboard.empty'
---@brief The dashboard's empty state: says in its own window why there is nothing to show, and offers the auto-scan.
---@description
--- `:Git dashboard` used to close its window again with only a notification
--- when the default page had no repository (no `dashboard.base_dir`, a
--- missing or unreadable one, or one without clones). Now the window stays
--- and says which of those it is, which root it looked at and how to set one
--- (`$REPOS_DIR`, `dashboard.base_dir`, or `:Git dashboard <dir>`).
---
--- `a` starts the auto-scan (`features/dashboard/autoscan.lua`) and lists its
--- suggestions in the same window. Nothing is taken over until the user picks
--- one (`1`-`9` or `<CR>` on its line; `A` for all of them): then it holds for
--- this session (`state/dashboard_root.lua`) and the dashboard reopens on it.
--- To keep it, the window shows the line to put into the environment or the
--- config -- it never writes either itself. `R` tries the configured root
--- again, `q` closes.

local kit = require("ui.kit")
local N = require("gitsuite.util.notify")
local config = require("gitsuite.config")
local autoscan = require("gitsuite.features.dashboard.autoscan")
local root_state = require("gitsuite.state.dashboard_root")

local M = {}

---@type table<GitSuiteDashboardEmptyReason|"read_failed", string>
M.REASONS = {
  no_git = "git is not on $PATH, so no repository can be read.",
  unset = "No repository root is configured: $REPOS_DIR is not set and dashboard.base_dir is empty.",
  missing = "The repository root does not exist.",
  not_directory = "The repository root is not a directory.",
  unreadable = "The repository root cannot be read.",
  no_repos = "The repository root holds no git repository (only its immediate subfolders are looked at).",
  read_failed = "Every repository below the root failed to read.",
}

---@param path string
---@return string
local function lua_string(path)
  return ("%q"):format(path)
end

---The lines telling how to make `dir` the root for good.
---@param dir string
---@return string[]
function M.persist_hint(dir)
  local env = vim.fn.has("win32") == 1 and ("setx REPOS_DIR %s"):format(lua_string(dir))
    or ("export REPOS_DIR=%s"):format(vim.fn.shellescape(dir))
  return {
    "  To keep it, either:",
    "    environment  " .. env,
    "    config       dashboard = { base_dir = " .. lua_string(dir) .. " }",
  }
end

---The window's text for `diag`, before any scan.
---@param diag { reason: string, base_dir: string|nil, errors?: string[] }
---@return string[]
function M.lines(diag)
  local lines = {
    "",
    "  The dashboard has nothing to show.",
    "",
    "  Why:   " .. (M.REASONS[diag.reason] or diag.reason),
    "  Root:  " .. (diag.base_dir or "(none)"),
  }
  for _, err in ipairs(diag.errors or {}) do
    lines[#lines + 1] = "         " .. err
  end
  vim.list_extend(lines, {
    "",
    "  Set a root:",
    "    environment  REPOS_DIR=<dir> (read when Neovim starts)",
    '    config       require("gitsuite").setup({ dashboard = { base_dir = "<dir>" } })',
    "    once         :Git dashboard <dir>",
    "",
    "  a  search the usual places for git repositories",
    "  R  try again    q  close",
  })
  return lines
end

---@param result GitSuiteAutoscanResult
---@param suggestions GitSuiteAutoscanSuggestion[]
---@return string[] lines
---@return table<integer, integer> line_to_index Buffer line (1-based) -> suggestion index
function M.result_lines(result, suggestions)
  local lines = { "", ("  Searched %d place(s):"):format(#result.locations) }
  if #result.locations == 0 then
    lines[#lines + 1] = "    none of the usual places exists (dashboard.autoscan.roots sets them)"
  end
  for _, loc in ipairs(result.locations) do
    lines[#lines + 1] = "    " .. loc
  end
  if result.truncated then
    lines[#lines + 1] = result.truncated == "timeout"
        and "  Stopped at the time limit (dashboard.autoscan.timeout_ms): the list may be incomplete."
      or "  Stopped at the directory limit: the list may be incomplete."
  end
  lines[#lines + 1] = ""
  local map = {}
  if #suggestions == 0 then
    lines[#lines + 1] = "  No git repository found there."
    lines[#lines + 1] = "  dashboard.autoscan.roots names other places to search."
    lines[#lines + 1] = ""
    lines[#lines + 1] = "  a  search again    R  try again    q  close"
    return lines, map
  end
  lines[#lines + 1] = ("  Found %d repositor%s. Suggested root%s:"):format(
    #result.repos,
    #result.repos == 1 and "y" or "ies",
    #suggestions == 1 and "" or "s"
  )
  for i, s in ipairs(suggestions) do
    local note = #s.extra > 0 and ("  (%d deeper, added as extra paths)"):format(#s.extra) or ""
    lines[#lines + 1] = ("  %d  %s   %d repositor%s%s"):format(
      i,
      s.root,
      #s.repos,
      #s.repos == 1 and "y" or "ies",
      note
    )
    map[#lines] = i
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "  1-9 or <CR> on a line: use that root for this session"
  if #suggestions > 1 then
    lines[#lines + 1] = "  A  use all of them (the first as root, the rest as extra paths)"
  end
  lines[#lines + 1] = "  a  search again    R  try again    q  close"
  return lines, map
end

---@type { surf: Lib.UI.Kit.Surface, scan: { cancel: fun() }|nil }|nil
local current = nil

---Whether the empty state is open (for the specs and the sheet).
---@return boolean
function M.is_open()
  return current ~= nil and current.surf:is_valid()
end

---@param surf Lib.UI.Kit.Surface
---@param lines string[]
local function draw(surf, lines)
  surf:set_lines(lines)
  local width = 0
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width = math.min(width + 2, math.max(20, vim.o.columns - 4))
  local height = math.min(#lines, math.max(3, vim.o.lines - 4))
  pcall(vim.api.nvim_win_set_config, surf.winid, {
    relative = "editor",
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
  })
end

---Opens the empty state for `diag`.
---@param diag { reason: string, base_dir: string|nil, errors?: string[] }
---@param opts { retry: fun(), open: fun() } `retry` reruns the same `:Git dashboard`; `open` opens it on the accepted root
---@return boolean shown
function M.show(diag, opts)
  if current and current.surf:is_valid() then current.surf:close() end
  local lines = M.lines(diag)
  local surf = kit.surface.open({
    lines = lines,
    title = "GitSuite Dashboard — empty",
    filetype = "gitsuite-dashboard-empty",
    nice_quit = true,
    enter = true,
    focusable = true,
    height = #lines,
    wo = { wrap = false, cursorline = false },
  })
  if not surf then return false end
  draw(surf, lines)
  local state = { surf = surf, scan = nil }
  current = state
  ---@type GitSuiteAutoscanSuggestion[]
  local suggestions = {}
  local line_to_index = {}

  surf:on_close(function()
    if state.scan then state.scan.cancel() end
    if current == state then current = nil end
  end)

  ---@param chosen GitSuiteAutoscanSuggestion[]
  local function adopt(chosen)
    if #chosen == 0 then return end
    local base, extra = autoscan.adopt_plan(chosen)
    root_state.set(base, extra)
    local msg = { ("Dashboard root for this session: %s"):format(base) }
    if #extra > 0 then msg[#msg + 1] = ("plus %d repositories as extra paths"):format(#extra) end
    vim.list_extend(msg, M.persist_hint(base))
    N.notify(table.concat(msg, "\n"), vim.log.levels.INFO)
    surf:close()
    opts.open()
  end

  local function start_scan()
    if state.scan then state.scan.cancel() end
    local ac = config.get().dashboard.autoscan or {}
    local locations = autoscan.locations(ac.roots)
    draw(surf, {
      "",
      ("  Searching %d place(s) for git repositories (depth %d, at most %d s) ..."):format(
        #locations,
        ac.depth or 3,
        math.ceil((ac.timeout_ms or 3000) / 1000)
      ),
    })
    surf:set_title("GitSuite Dashboard — searching")
    state.scan = autoscan.scan(
      { roots = ac.roots, depth = ac.depth, timeout_ms = ac.timeout_ms },
      function(result)
        state.scan = nil
        if not surf:is_valid() then return end
        suggestions = autoscan.common_roots(result.repos)
        local out
        out, line_to_index = M.result_lines(result, suggestions)
        draw(surf, out)
        surf:set_title(
          ("GitSuite Dashboard — %d suggestion%s"):format(
            #suggestions,
            #suggestions == 1 and "" or "s"
          )
        )
      end
    )
  end

  local function key(lhs, fn, desc)
    vim.keymap.set("n", lhs, fn, { buffer = surf.bufnr, nowait = true, silent = true, desc = desc })
  end
  key("a", start_scan, "Dashboard: search the usual places for git repositories")
  key("R", function()
    surf:close()
    opts.retry()
  end, "Dashboard: try the configured root again")
  key("A", function()
    adopt(suggestions)
  end, "Dashboard: use every suggested root")
  key("<CR>", function()
    local i = line_to_index[vim.api.nvim_win_get_cursor(0)[1]]
    if i then adopt({ suggestions[i] }) end
  end, "Dashboard: use the suggested root on this line")
  for i = 1, 9 do
    key(tostring(i), function()
      if suggestions[i] then adopt({ suggestions[i] }) end
    end, "Dashboard: use suggested root " .. i)
  end
  key("<Esc>", function()
    surf:close()
  end, "Dashboard: close")
  return true
end

---Closes the empty state if it is open.
---@return nil
function M.close()
  if current and current.surf:is_valid() then current.surf:close() end
  current = nil
end

return M
