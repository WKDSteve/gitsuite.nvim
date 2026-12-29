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
--- again, `q` closes. The keys stand in the bottom border like the dashboard's
--- own legend; a window without a border gets them as its last line.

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

local NS = vim.api.nvim_create_namespace("gitsuite_dashboard_empty")

-- The dashboard's own groups; `features/dashboard/view.lua` defines them.
local HL = {
  header = "GitSuiteDashboardHeader",
  key = "GitSuiteDashboardPending",
  muted = "GitSuiteDashboardMuted",
  path = "GitSuiteDashboardRepo",
  warn = "GitSuiteDashboardDirty",
}

---One legend entry: the key and what it does.
---@alias GitSuiteDashboardEmptyKey { [1]: string, [2]: string }

---@type GitSuiteDashboardEmptyKey[]
M.KEYS = { { "a", "Search usual places" }, { "R", "Try again" }, { "q", "Close" } }

---The keys of the result list, for `count` suggestions.
---@param count integer
---@return GitSuiteDashboardEmptyKey[]
function M.result_keys(count)
  local keys = { { "a", "Search again" }, { "R", "Try again" }, { "q", "Close" } }
  if count > 1 then table.insert(keys, 1, { "A", "Use all" }) end
  if count > 0 then
    table.insert(keys, 1, { count > 1 and ("1-%d"):format(math.min(count, 9)) or "1", "Use root" })
  end
  return keys
end

---The legend as `{ text, hl_group }` chunks, separated like the dashboard's.
---@param keys GitSuiteDashboardEmptyKey[]
---@return { [1]: string, [2]: string }[] chunks
---@return integer width Display width of the chunks
function M.legend_chunks(keys)
  local chunks = { { " ", HL.muted } }
  for i, k in ipairs(keys) do
    if i > 1 then chunks[#chunks + 1] = { "  │  ", HL.muted } end
    chunks[#chunks + 1] = { k[1], HL.key }
    chunks[#chunks + 1] = { " " .. k[2], HL.muted }
  end
  chunks[#chunks + 1] = { " ", HL.muted }
  local width = 0
  for _, c in ipairs(chunks) do
    width = width + vim.fn.strdisplaywidth(c[1])
  end
  return chunks, width
end

---Collects a window's lines together with their highlights.
---@class GitSuiteDashboardEmptyText
---@field lines string[]
---@field marks { [1]: integer, [2]: integer, [3]: integer, [4]: string }[] row, start and end byte (0-based), group

---Adds a line made of plain strings and `{ text, hl_group }` pieces.
---@param text GitSuiteDashboardEmptyText
---@param ... string|{ [1]: string, [2]: string }
local function add(text, ...)
  local line = ""
  for _, piece in ipairs({ ... }) do
    if type(piece) == "table" then
      text.marks[#text.marks + 1] = { #text.lines, #line, #line + #piece[1], piece[2] }
      piece = piece[1]
    end
    line = line .. piece
  end
  text.lines[#text.lines + 1] = line
end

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
---@return GitSuiteDashboardEmptyText
function M.text(diag)
  local text = { lines = {}, marks = {} }
  add(text, "")
  add(text, "  ", { "The dashboard has nothing to show", HL.header })
  add(text, "")
  add(text, "  ", { "Why:", HL.muted }, "   ", { M.REASONS[diag.reason] or diag.reason, HL.warn })
  local root = diag.base_dir
  add(text, "  ", { "Root:", HL.muted }, "  ", { root or "(none)", root and HL.path or HL.muted })
  for _, err in ipairs(diag.errors or {}) do
    add(text, "         " .. err)
  end
  add(text, "")
  add(text, "  ", { "Set a root", HL.header })
  add(text, "")
  local env = "REPOS_DIR=<dir>"
  add(
    text,
    "    ",
    { "environment", HL.muted },
    "  " .. env,
    { "  (read when Neovim starts)", HL.muted }
  )
  local setup = 'require("gitsuite").setup({ dashboard = { base_dir = "<dir>" } })'
  add(text, "    ", { "config", HL.muted }, "       " .. setup)
  add(text, "    ", { "once", HL.muted }, "         :Git dashboard <dir>")
  add(text, "")
  return text
end

---@param n integer
---@return string
local function repositories(n)
  return ("%d repositor%s"):format(n, n == 1 and "y" or "ies")
end

---@param result GitSuiteAutoscanResult
---@param suggestions GitSuiteAutoscanSuggestion[]
---@return GitSuiteDashboardEmptyText text
---@return table<integer, integer> line_to_index Buffer line (1-based) -> suggestion index
function M.result_text(result, suggestions)
  local text = { lines = {}, marks = {} }
  local map = {}
  add(text, "")
  add(text, "  ", { "Searched", HL.header })
  add(text, "")
  if #result.locations == 0 then
    add(text, "    none of the usual places exists (dashboard.autoscan.roots sets them)")
  end
  for _, loc in ipairs(result.locations) do
    add(text, "    ", { loc, HL.path })
  end
  if result.truncated then
    local why = result.truncated == "timeout"
        and "Stopped at the time limit (dashboard.autoscan.timeout_ms): the list may be incomplete."
      or "Stopped at the directory limit: the list may be incomplete."
    add(text, "")
    add(text, "  ", { why, HL.warn })
  end
  add(text, "")
  if #suggestions == 0 then
    add(text, "  ", { "No git repository found there.", HL.warn })
    add(text, "  ", { "dashboard.autoscan.roots names other places to search.", HL.muted })
    add(text, "")
    return text, map
  end
  add(
    text,
    "  ",
    { #suggestions == 1 and "Suggested root" or "Suggested roots", HL.header },
    { ("  (%s found)"):format(repositories(#result.repos)), HL.muted }
  )
  add(text, "")
  local root_width = 0
  for _, s in ipairs(suggestions) do
    root_width = math.max(root_width, vim.fn.strdisplaywidth(s.root))
  end
  for i, s in ipairs(suggestions) do
    local note = repositories(#s.repos)
    if #s.extra > 0 then note = note .. ("  (%d deeper, added as extra paths)"):format(#s.extra) end
    local pad = (" "):rep(root_width - vim.fn.strdisplaywidth(s.root) + 3)
    add(text, "    ", { tostring(i), HL.key }, "  ", { s.root, HL.path }, pad, { note, HL.muted })
    map[#text.lines] = i
  end
  add(text, "")
  add(text, "  ", { "<CR> on a line uses it too. The choice holds for this session.", HL.muted })
  if #suggestions > 1 then
    add(text, "  ", { "A takes the first as root, the rest as extra paths.", HL.muted })
  end
  add(text, "")
  return text, map
end

---@type { surf: Lib.UI.Kit.Surface, scan: { cancel: fun() }|nil }|nil
local current = nil

---Whether the empty state is open (for the specs and the sheet).
---@return boolean
function M.is_open()
  return current ~= nil and current.surf:is_valid()
end

---Shows `text` with the legend of `keys` and fits the window to both.
---@param surf Lib.UI.Kit.Surface
---@param text GitSuiteDashboardEmptyText
---@param keys GitSuiteDashboardEmptyKey[]
local function draw(surf, text, keys)
  local chunks, width = M.legend_chunks(keys)
  pcall(vim.api.nvim_win_set_config, surf.winid, { footer = chunks, footer_pos = "center" })
  -- A window without a border has no footer: Neovim drops it, without an error.
  if not vim.api.nvim_win_get_config(surf.winid).footer then add(text, " ", unpack(chunks)) end
  surf:set_lines(text.lines)
  vim.api.nvim_buf_clear_namespace(surf.bufnr, NS, 0, -1)
  for _, m in ipairs(text.marks) do
    vim.api.nvim_buf_set_extmark(surf.bufnr, NS, m[1], m[2], { end_col = m[3], hl_group = m[4] })
  end
  for _, l in ipairs(text.lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width = math.min(width + 2, math.max(20, vim.o.columns - 4))
  local height = math.min(#text.lines, math.max(3, vim.o.lines - 4))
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
  require("gitsuite.features.dashboard.view") -- defines the highlight groups
  local text = M.text(diag)
  local surf = kit.surface.open({
    lines = text.lines,
    title = "GitSuite Dashboard — empty",
    filetype = "gitsuite-dashboard-empty",
    nice_quit = true,
    enter = true,
    focusable = true,
    height = #text.lines,
    wo = { wrap = false, cursorline = false },
  })
  if not surf then return false end
  draw(surf, text, M.KEYS)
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
    local searching = { lines = {}, marks = {} }
    add(searching, "")
    add(
      searching,
      ("  Searching %d place(s) for git repositories (depth %d, at most %d s) ..."):format(
        #locations,
        ac.depth or 3,
        math.ceil((ac.timeout_ms or 3000) / 1000)
      )
    )
    add(searching, "")
    draw(surf, searching, { { "q", "Close" } })
    surf:set_title("GitSuite Dashboard — searching")
    state.scan = autoscan.scan(
      { roots = ac.roots, depth = ac.depth, timeout_ms = ac.timeout_ms },
      function(result)
        state.scan = nil
        if not surf:is_valid() then return end
        suggestions = autoscan.common_roots(result.repos)
        local out
        out, line_to_index = M.result_text(result, suggestions)
        draw(surf, out, M.result_keys(#suggestions))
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
