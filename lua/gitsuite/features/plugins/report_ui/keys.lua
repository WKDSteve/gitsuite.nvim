---@module 'gitsuite.features.plugins.report_ui.keys'
--- The keys of the report tab, in ONE table. The window binds them from it,
--- the winbar legend and the `?` list are made from it, and a spec compares it
--- with the "Plugins report keys" section of `docs/BINDINGS.md` (`doc_rows`),
--- so the four can never say different things. Pure: no window here; the
--- window maps `action` to what it does.

local M = {}

---@class GitSuite.ReportUi.Key
---@field keys string[]        Every lhs; several keys share one action (`run(lhs)` tells them apart).
---@field action string        What the window does (`window.lua` holds the handlers).
---@field desc string          The keymap's `desc`, the `?` line and the BINDINGS cell.
---@field label? string        Short "key word" for the winbar legend; nil = only under `?`.
---@field views? string[]      Views the key works in; nil = all. The legend only shows those of the current view.

---@type GitSuite.ReportUi.Key[]
M.KEYS = {
  {
    keys = { "<CR>" },
    action = "open",
    label = "<CR> open",
    desc = "On a plugin: its detail. On a commit in the digest: its plugin's detail, cursor on the commit",
  },
  {
    keys = { "<BS>" },
    action = "back",
    views = { "digest", "detail" },
    label = "<BS> back",
    desc = "Back to the overview",
  },
  {
    keys = { "D" },
    action = "digest",
    label = "D digest",
    desc = "Breaking digest: the breaking commits of every plugin in one list",
  },
  {
    keys = { "s" },
    action = "sort",
    views = { "overview" },
    label = "s sort",
    desc = "Cycle the sort: breaking first, name, number of commits, time of the update",
  },
  {
    keys = { "A" },
    action = "all",
    views = { "overview" },
    desc = "List the unchanged plugins too, or count them again",
  },
  {
    keys = { "]]", "[[" },
    action = "plugin",
    views = { "detail" },
    label = "]] next",
    desc = "Next / previous plugin's detail (in the overview's order)",
  },
  {
    keys = { "]b", "[b" },
    action = "breaking",
    label = "]b breaking",
    desc = "Next / previous breaking commit not marked as seen",
  },
  {
    keys = { "m" },
    action = "mark",
    label = "m seen",
    desc = "Mark the commit under the cursor as seen, or every new commit of the plugin under it; again: unmark",
  },
  {
    keys = { "M" },
    action = "mark_all",
    desc = "Mark every commit this view lists as seen",
  },
  {
    keys = { "o", "K" },
    action = "browser",
    label = "o browser",
    desc = "Open in the browser: the commit, or on a plugin the compare page of its update; counts as seen",
  },
  {
    keys = { "go" },
    action = "compare",
    desc = "Open the compare page of the plugin's update, also from a commit line",
  },
  {
    keys = { "gy" },
    action = "copy_url",
    desc = "Copy the URL `o` would open",
  },
  {
    keys = { "y", "Y" },
    action = "yank",
    desc = "Copy the short / full hash (on a plugin: the commit its update ended on)",
  },
  {
    keys = { "L" },
    action = "lazygit",
    desc = "lazygit in the plugin's clone (lazygit can change the clone; the report itself never does)",
  },
  {
    keys = { "S" },
    action = "status",
    desc = "The clone's git status and last five commits, read only",
  },
  {
    keys = { "C" },
    action = "changelog",
    desc = "The plugin's CHANGELOG, in the tab the report was opened from",
  },
  {
    keys = { "Q" },
    action = "quickfix",
    desc = "The breaking commits into the quickfix list, opened in the tab the report was opened from",
  },
  {
    keys = { "F" },
    action = "find",
    desc = "Jump to a plugin or a commit by name (picker)",
  },
  {
    keys = { "O" },
    action = "menu",
    label = "O actions",
    desc = "Menu of the actions for the line under the cursor",
  },
  {
    keys = { "r" },
    action = "retry",
    desc = "Read the clone under the cursor again (a failed one, say); for this tab only, nothing is stored",
  },
  {
    keys = { "R" },
    action = "rebuild",
    desc = "Build a new report (same mode), store it and show it",
  },
  {
    keys = { "p" },
    action = "preview",
    label = "p preview",
    desc = "Show or hide the preview (follows the cursor)",
  },
  {
    keys = { "q" },
    action = "close",
    label = "q close",
    desc = "Close the report tab; the report stays, `:Git plugins` opens it again",
  },
  {
    keys = { "?" },
    action = "help",
    label = "? keys",
    desc = "List every one of these keys",
  },
}

---Whether `key` works in `view` (a view kind).
---@param key GitSuite.ReportUi.Key
---@param view string
---@return boolean
function M.applies(key, view)
  return key.views == nil or vim.tbl_contains(key.views, view)
end

---Separator between legend entries.
local SEP = "  │  "

---The winbar legend for `view`, fitted to `width` cells: entries are dropped
---from the right until it fits, except the last one (`? keys`), which says
---how to reach everything dropped. Plain text, unless `paint` is given.
---@param view string
---@param width integer
---@param paint? fun(key: string, words: string): string Writes one entry (the window adds highlights)
---@return string
function M.legend(view, width, paint)
  local labels = {}
  for _, k in ipairs(M.KEYS) do
    if k.label and M.applies(k, view) then labels[#labels + 1] = k.label end
  end
  if #labels == 0 then return "" end
  local pinned = table.remove(labels)
  local budget = math.max(width, 0) - 2
  local used = vim.fn.strdisplaywidth(pinned)
  local kept = {}
  for _, l in ipairs(labels) do
    local cost = vim.fn.strdisplaywidth(l) + vim.fn.strdisplaywidth(SEP)
    if used + cost > budget then break end
    kept[#kept + 1] = l
    used = used + cost
  end
  kept[#kept + 1] = pinned
  if paint then
    for i, l in ipairs(kept) do
      kept[i] = paint(l:match("^(%S+)(.*)$"))
    end
  end
  return " " .. table.concat(kept, SEP)
end

---@param key GitSuite.ReportUi.Key
---@return string
local function lhs_text(key)
  return table.concat(key.keys, " / ")
end

---The title of the `?` list. It also says how to close the list: the title
---stays on screen at any height, a last line would scroll out of a short one.
M.HELP_TITLE = "GitSuite Plugins Report Keys · q / <Esc> close"

---The lines of the `?` list: every key, aligned, one line each and nothing
---else (the title names the list and how to close it), so the list fits a
---30-row screen without scrolling.
---@return string[]
function M.help_lines()
  local widest = 0
  for _, k in ipairs(M.KEYS) do
    widest = math.max(widest, vim.fn.strdisplaywidth(lhs_text(k)))
  end
  local lines = {}
  for _, k in ipairs(M.KEYS) do
    local lhs = lhs_text(k)
    lines[#lines + 1] = ("  %s%s   %s"):format(
      lhs,
      string.rep(" ", widest - vim.fn.strdisplaywidth(lhs)),
      k.desc
    )
  end
  return lines
end

---The rows of the "Plugins report keys" table in `docs/BINDINGS.md`, exactly
---as they must stand there.
---@return string[]
function M.doc_rows()
  local rows = {}
  for _, k in ipairs(M.KEYS) do
    local cells = {}
    for _, lhs in ipairs(k.keys) do
      cells[#cells + 1] = "`" .. lhs .. "`"
    end
    rows[#rows + 1] = ("| %s | n | %s |"):format(table.concat(cells, " / "), k.desc)
  end
  return rows
end

return M
