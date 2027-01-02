---@module 'gitsuite.features.dashboard.view'
---@brief Renders `:Git dashboard` results and displays them in the user's chosen output.
---@description
--- `vim.notify` truncates and can't be scrolled, which makes it a poor fit for
--- a repository dashboard that can easily run to dozens of lines. This
--- module renders the aligned dashboard table once and then hands it to one of
--- several output backends, all built on `lib.nvim`:
---   - "popup"     (default) a scrollable floating window via `ui.kit`
---   - "buffer"    replaces the current window's buffer with the dashboard buffer
---   - "split"     opens (or reuses) a horizontal split
---   - "vsplit"    opens (or reuses) a vertical split
---   - "clipboard" copies the raw table to the system clipboard
---   - "path"      writes the raw table to a file
---
--- On every interactive backend (popup/buffer/split/vsplit), the repository row
--- under the cursor can be opened: `<CR>` or a double-click (`<2-LeftMouse>`)
--- asks, via `ui.kit`'s button-confirm dialog, whether to open that
--- repository's `README.md` (`:edit`, preselected) or browse its root
--- entries instead. Rows with no readable `README.md` skip straight to that
--- file/directory browser (a themed `ui.kit.select` list) rather than a dead-
--- end notification.
---
--- The same row also drives git itself: `p`/`P`/`f` push, pull (`--ff-only`)
--- or fetch the repository under the cursor via `utils.repo_actions`. Each
--- action reports success/failure via notification and then re-reads just
--- that repository's status (`utils.repo_dashboard.dashboard_one`) and redraws the
--- table in place, so ahead/behind counts and dirty state stay current
--- without re-scanning the whole directory. The window's `winbar` holds the
--- column header, so it stays in view while the rows scroll (`M.header`); a
--- one-line legend of these keys is the popup's border footer, or the
--- `statusline` of a buffer/split dashboard (`M.legend`).
---
--- Those same three keys are also the batch: `m` marks the row under the
--- cursor (or, over a Visual selection, every row it spans) and while
--- anything is marked `p`/`P`/`f` act on the marked set instead of on one
--- row. That is one key doing one thing at two scales, rather than a second
--- uppercase alphabet of batch verbs nobody would find -- and it is why a
--- mark is stored by repository path: `s` re-sorts and `R` re-scans, and a
--- mark that followed the row index would quietly end up on a different
--- repository.
---
--- `gp`/`gP`/`gf`/`gu`/`gS` are the whole-directory forms, which keep to the marked
--- repositories when any is marked: push,
--- pull, fetch, update (fetch + ff-only pull, the same pair
--- `:Git dashboard update` runs), or sync (fetch, then pull what is behind and
--- push what is ahead) every repository in the dashboard; `gs` is that sync for
--- just the repositories whose status on screen shows something to sync
--- (`features.dashboard.sync_scope`). Batches run
--- sequentially and report through `utils.progress` -- these are network
--- calls, and forty simultaneous pushes are a rate limit or an auth-prompt
--- storm -- except fetch and sync, which run `dashboard.fetch_jobs` at once:
--- a sync is mostly its fetch, and a repository that needs a pull or a push
--- does it at once after its own fetch -- and every batch is confirmed first,
--- because unlike a single row there is nothing on screen that says what is
--- about to be touched.
---
--- A running batch does not freeze the table: every repository carries its own
--- phase (`features.dashboard.repo_state`: pending -> fetching -> done/failed),
--- shown in its STATE cell and counted in the title, and a row whose phase is
--- settled can be pushed/pulled/fetched while the batch works through the rest.
--- A per-repository lock keeps two writing `git` processes off the same
--- repository; queued or in-flight rows refuse with a message instead.

---One highlight span produced by `M.render`. Rows and columns are 0-indexed
---byte offsets; `end_col = -1` means "to the end of the line".
---@class DashboardHighlight
---@field row integer
---@field col integer
---@field end_col integer
---@field hl string

---Output backend for `:Git dashboard`, mirrored from reposcope.nvim's own
---`DashboardOutputMode` alias (GS-<dashboard-move>).
---@alias GitSuiteDashboardOutputMode "popup"|"buffer"|"split"|"vsplit"|"clipboard"|"path"

---@class GitSuiteDashboardView
local M = {}

local kit = require("ui.kit")
local contextmenu = require("lib.nvim.contextmenu")
local map = require("lib.nvim.bindings.keymap")
local open_named_scratch = require("lib.nvim.window.open_named_scratch")
local copy = require("gitsuite.util.copy")
local copy_to_clipboard = require("lib.nvim.cross.copy_to_clipboard")
local write_to_file = require("lib.nvim.fs.write.to_file")
local expand_path = require("lib.nvim.cross.fs.expand_path")
local repo_actions = require("gitsuite.features.dashboard.actions")
local comparison_key = require("gitsuite.util.repos").comparison_key
local child = require("gitsuite.util.repos").child
local repo_name = require("gitsuite.util.repos").name
local literal = require("gitsuite.util.literal")
local dashboard_one = require("gitsuite.features.dashboard.status").dashboard_one
local repo_state = require("gitsuite.features.dashboard.repo_state")
local traffic = require("gitsuite.integrations.github_stats")
local bulk = require("gitsuite.features.dashboard.bulk")
local bulk_report = require("gitsuite.features.dashboard.bulk_report")
local worktrees = require("gitsuite.features.dashboard.worktrees")
local progress = require("gitsuite.util.progress")
local notify = require("gitsuite.util.notify").notify
local notify_success = require("gitsuite.util.notify").success
local overwrite = require("gitsuite.util.overwrite")

---In-flight row actions, keyed by absolute path -> verb ("push", "pull", ...).
---Rendered in place of the row's state so a slow push isn't several seconds of
---no visible change at all.
---
---By path and not by row index, like `_marks`: `s` re-sorts the rows and a
---dashboard opened again mid-action is a fresh scan in discovery order, so an
---index-keyed spinner would land on (and lock out) another repository.
---@type table<string, string>
local _pending = {}

---Marked repositories, keyed by absolute path -> true.
---
---By path and not by row index: `s` re-sorts the records in place and `R`
---rebuilds them from a fresh scan, so an index-keyed mark would survive both
---and mean a different repository afterwards.
---@type table<string, boolean>
local _marks = {}

---The most recent dashboard, kept so the popup can be restored after it is torn
---down to open a README. Without this the records only lived in the popup's
---own closure, so closing it meant re-scanning the whole directory to get back.
---@type { records: RepoDashboardRecord[], opts: table, line: integer }|nil
local _last_view

---The dashboard on screen now: the buffer its row keymaps are bound to and the
---records they act on. A batch or row action keeps the buffer and records it
---was started from, but those are gone once the dashboard is closed and opened
---again mid-run (a fresh scan, a fresh buffer) -- so every redraw also lands
---here, and a re-read row is stored here too, or the reopened dashboard would
---keep showing "fetch..." for rows the run long finished.
---@type { bufnr: integer, records: RepoDashboardRecord[] }|nil
local _view

---Guards against `_switch_page` firing twice before its own async scan
---resolves (e.g. a double-tap on the page-next key): `_last_view.opts.
---page_index` only advances once that scan's callback runs, so two
---quick presses would otherwise both compute the same target page and
---dispatch two overlapping, redundant scans of it, whichever resolves last
---silently winning. A batch does not start meanwhile either (`_refuse_while_bulk`).
---@type boolean
local _page_switching = false

---The GitHub precheck of the latest batch fetch (`dashboard.fetch_precheck`):
---its rows show "up to date (precheck)" while that batch runs.
---@type GitSuitePrecheck|nil
local _precheck = nil
-- Defined next to `_run_bulk`, used by `M.fetch_pipeline` as well.
local _new_precheck

---Every row re-read after an action (see `_store_record`), by path, stamped
---with `_reread_seq` at the time it was stored. A scan running alongside a
---batch (`:Git dashboard` again mid-run) may read a repository before the
---batch's action on it lands; `M.show` puts the newer re-read back in.
---@type table<string, { record: RepoDashboardRecord, seq: integer }>
local _rereads = {}

---Bumped by every stored re-read; see `M.reread_mark`.
---@type integer
local _reread_seq = 0

---Discovery-order snapshot as path -> rank, so the `s` sort cycle can return
---to the order the directory scan produced without re-running it. Only the
---order is kept, never the records: a row re-read since the scan must keep its
---new state when the cycle comes back to discovery order.
---@type table<string, integer>
local _discovery_order = {}

---@private
---@internal
---Builds the path -> rank map `_discovery_order` holds for `records`.
---@param records RepoDashboardRecord[] Dashboard records in discovery order
---@return table<string, integer>
local function _discovery_ranks(records)
  local ranks = {}
  for i, r in ipairs(records) do
    ranks[r.path] = ranks[r.path] or i
  end
  return ranks
end

---Index into `SORT_MODES`; 1 is discovery order.
local _sort_index = 1

local SCRATCH_NAME = "gitsuite://dashboard"
local DEFAULT_PATH_OUT = vim.fn.stdpath("cache") .. "/gitsuite/dashboard.txt"
local SPINNER = "⟳"
---STATE-cell prefixes of a row the running batch has queued / failed on.
local QUEUED = "·"
local FAILED = "✗"

---Mark column, rendered as the first two cells of every row. Present (as two
---spaces) on unmarked rows too, so marking a repository never reflows the
---table sideways.
local MARK_INDICATOR = "✓"
local MARK_GUTTER = "  "
local NS = vim.api.nvim_create_namespace("gitsuite_dashboard")

---Highlight groups for the dashboard table. Linked with `default = true` so a
---colorscheme (or the user) can override any of them without being clobbered
---on the next redraw. The links target semantic diagnostic groups rather than
---the small `ui.config.colortheme` palette, which has no notion of
---"ok/warning/error" and would otherwise force fixed hex values here.
local HL = {
  header = "GitSuiteDashboardHeader",
  repo = "GitSuiteDashboardRepo",
  branch = "GitSuiteDashboardBranch",
  clean = "GitSuiteDashboardClean",
  dirty = "GitSuiteDashboardDirty",
  ahead = "GitSuiteDashboardAhead",
  behind = "GitSuiteDashboardBehind",
  diverged = "GitSuiteDashboardDiverged",
  muted = "GitSuiteDashboardMuted",
  pending = "GitSuiteDashboardPending",
  mark = "GitSuiteDashboardMark",
}

local HL_LINKS = {
  [HL.repo] = "Directory",
  [HL.branch] = "Identifier",
  [HL.clean] = "DiagnosticOk",
  [HL.dirty] = "DiagnosticWarn",
  [HL.ahead] = "DiagnosticInfo",
  [HL.behind] = "DiagnosticInfo",
  [HL.diverged] = "DiagnosticError",
  [HL.muted] = "Comment",
  [HL.pending] = "Special",
  [HL.mark] = "DiagnosticOk",
}

---@private
---@internal
---(Re)defines the table's highlight groups. Called at load and again on every
---`ColorScheme`, since a colorscheme clears user-defined groups.
---@return nil
local function _define_highlights()
  for group, target in pairs(HL_LINKS) do
    vim.api.nvim_set_hl(0, group, { link = target, default = true })
  end

  -- The header is the one group that wants an attribute *on top of* a link,
  -- and Neovim's highlight API cannot express that: a group either links or
  -- carries its own attributes. So `Title` is resolved here and re-resolved on
  -- ColorScheme -- which is what the link would have done for free if it could
  -- have carried the bold with it.
  --
  -- Bold and nothing more. An underline across the full width was tried and
  -- read as a hard rule cutting the table in half -- far louder than the one
  -- thing it was meant to say, which is "this row is the heading". Boxing the
  -- header instead would have needed side rules that cannot join anything: the
  -- popup's frame is the window's own border, drawn outside the buffer, so a
  -- drawn line inside it stops short of the frame and reads as broken.
  -- Built rather than mutated: `nvim_get_hl` answers with the *read* side of a
  -- highlight (each attribute `true?`, because it only reports the ones that
  -- are set), `nvim_set_hl` takes the *write* side, which can also unset them.
  -- Two classes for one table, and LuaLS refuses to cast between them.
  local title = vim.api.nvim_get_hl(0, { name = "Title", link = false })
  local header = vim.tbl_extend("force", {}, title, {
    link = nil,
    bold = true,
    default = true,
  })
  vim.api.nvim_set_hl(0, HL.header, header)
end

_define_highlights()

vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("GitsuiteDashboardHighlights", { clear = true }),
  desc = "Re-define the dashboard's highlight groups",
  callback = _define_highlights,
})

---@private
---@internal
---Formats a commit timestamp as a compact age ("3h", "2d", "5mo"). Compact
---rather than "3 hours ago" because this sits in a table column, where the
---unit letter carries the same information in a third of the width.
---@param ts integer|nil Unix timestamp, or nil when the repository has no commits
---@return string
local function _relative_age(ts)
  if not ts then return "-" end
  local diff = os.time() - ts
  if diff < 0 then diff = 0 end

  -- math.floor, not `//`: Neovim runs LuaJIT (5.1), which has no integer-division operator.
  if diff < 60 then return "now" end
  if diff < 3600 then return ("%dm"):format(math.floor(diff / 60)) end
  if diff < 86400 then return ("%dh"):format(math.floor(diff / 3600)) end
  if diff < 604800 then return ("%dd"):format(math.floor(diff / 86400)) end
  if diff < 2592000 then return ("%dw"):format(math.floor(diff / 604800)) end
  if diff < 31536000 then return ("%dmo"):format(math.floor(diff / 2592000)) end
  return ("%dy"):format(math.floor(diff / 31536000))
end

---Widest a single column may get before its content is elided. Without a cap,
---one repository on a long topic branch (e.g. "claude/lsp-nvim-plugin-concept-0bfd66")
---stretches the column for every other row, leaving a corridor of blanks across
---the whole table.
local MAX_NAME_W = 28
local MAX_BRANCH_W = 22

---@private
---@internal
---Truncates `s` to `width` display cells, marking elision with an ellipsis.
---
---Cuts the tail, which is right where the head identifies the value -- a
---repository name is recognised by how it starts.
---@param s string
---@param width integer
---@return string
local function _elide(s, width)
  if vim.fn.strdisplaywidth(s) <= width then return s end
  return vim.fn.strcharpart(s, 0, width - 1) .. "…"
end

---@private
---@internal
---Truncates `s` to `width` display cells, cutting out of the MIDDLE.
---
---For branch names, where the tail is what tells two of them apart. Every
---branch off one workflow shares a prefix -- `claude/nvim-plugin-debugging-47a46e`
---and `claude/nvim-rules-checklists-merge-6656cc` agree for twelve characters
---and differ in a hash at the very end. Cutting the tail throws away exactly
---the half that answers "which one is this".
---
---Two thirds head, one third tail: the head still has to carry enough to read
---as a name, while the tail only has to carry the part that distinguishes.
---@param s string
---@param width integer
---@return string
local function _elide_middle(s, width)
  if vim.fn.strdisplaywidth(s) <= width then return s end
  -- Below four cells there is no room for head + ellipsis + tail, and a
  -- one-character head next to a one-character tail reads as noise; fall back
  -- to the plain form rather than producing "c…6".
  if width < 4 then return _elide(s, width) end

  local keep = width - 1 -- the ellipsis takes one cell
  local head = math.ceil(keep * 2 / 3)
  local tail = keep - head
  local chars = vim.fn.strchars(s)
  return vim.fn.strcharpart(s, 0, head) .. "…" .. vim.fn.strcharpart(s, chars - tail, tail)
end

---Widest the STATE column is allowed to shrink to. Fixed rather than derived
---from the widest cell so the column does not jump a character sideways the
---moment a row swaps `clean` for the wider `⟳ push...` spinner.
local MIN_STATE_W = 12

---Two spaces between every pair of columns.
local GAP = "  "

---@private
---@internal
---Pads `s` on the right to `width` display cells.
---@param s string
---@param width integer
---@return string
local function _ljust(s, width)
  local pad = width - vim.fn.strdisplaywidth(s)
  return pad > 0 and (s .. (" "):rep(pad)) or s
end

---@private
---@internal
---Pads `s` on both sides so it sits centred in `width` display cells, with the
---odd cell going to the right (a centred cell that cannot be exact reads
---better leaning left, the way the eye scans the column).
---@param s string
---@param width integer
---@return string
local function _center(s, width)
  local pad = width - vim.fn.strdisplaywidth(s)
  if pad <= 0 then return s end
  local left = math.floor(pad / 2)
  return (" "):rep(left) .. s .. (" "):rep(pad - left)
end

---Heading of the optional views/clones column (github_stats, last 14 days).
local TRAFFIC_HEADER = "VIEWS/CLONES 14D"

---@private
---@internal
---Renders a record's upstream divergence. Empty when the branch tracks an
---upstream and is exactly in sync — that is the common case, and printing
---"+0/-0" on every row was column-wide noise that buried the rows that differ.
---@param r RepoDashboardRecord
---@return string
local function _sync_cell(r)
  if r.unscanned then return "" end
  if not r.has_upstream then return "no upstream" end
  local parts = {}
  if r.ahead > 0 then parts[#parts + 1] = ("↑%d"):format(r.ahead) end
  if r.behind > 0 then parts[#parts + 1] = ("↓%d"):format(r.behind) end
  return table.concat(parts, " ")
end

---Renders a list of repository dashboard records into an aligned, human-readable block.
---
---Only REPOSITORY is left-aligned; every other column is centred under its
---header. Names are what the eye scans down looking for one entry, and a
---ragged left edge makes that scan impossible — the short values in the other
---columns (a branch, `↑2`, `clean`, `3d`) have no such job and read as a
---column rather than as a ragged stripe when they sit under their heading.
---
---The SYNC column is omitted entirely when no repository has anything to report
---there, so a directory of perfectly in-sync clones doesn't carry a column of
---blanks. Highlight spans are returned alongside the text (rather than matched
---by a syntax file) because the column offsets are only known here, where the
---widths are computed — keyword matching would also colour a repository
---literally named "clean".
---@param records RepoDashboardRecord[] Dashboard records in discovery order
---@return string[] lines Column-aligned dashboard, one entry per line
---@return DashboardHighlight[] highlights Highlight spans, 0-indexed rows and byte columns
function M.render(records)
  local dw = vim.fn.strdisplaywidth
  local name_cells, branch_cells, sync_cells, state_cells, age_cells = {}, {}, {}, {}, {}
  local traffic_cells = {}
  local name_w, branch_w, sync_w, traffic_w = #"REPOSITORY", #"BRANCH", 0, 0
  local state_w, age_w = math.max(#"STATE", MIN_STATE_W), #"LAST COMMIT"

  for i, r in ipairs(records) do
    name_cells[i] = _elide(r.name, MAX_NAME_W)
    branch_cells[i] = _elide_middle(r.branch, MAX_BRANCH_W)
    sync_cells[i] = _sync_cell(r)
    traffic_cells[i] = r.unscanned and "" or traffic.badge(r.path)

    ---@type string
    local state = r.state
    if r.state == "dirty" then state = ("dirty (%d)"):format(r.dirty) end
    local pending = _pending[r.path]
    local phase = repo_state.phase(r.path)
    if pending then
      state = ("%s %s..."):format(SPINNER, pending)
    elseif phase == "pending" then
      state = ("%s %s queued"):format(QUEUED, repo_state.bulk_verb())
    elseif phase == "done" and _precheck and _precheck.fresh[r.path] then
      state = "✓ up to date (precheck)"
    elseif phase == "fetching" then
      state = ("%s %s..."):format(SPINNER, repo_state.bulk_verb())
    elseif phase == "failed" then
      state = ("%s %s failed"):format(FAILED, repo_state.bulk_verb())
    elseif require("gitsuite.features.dashboard.precheck").is_moved(r.path) then
      -- GitHub said (the background poller, `dashboard.fetch_poll`, or an earlier precheck) that the
      -- default branch has commits this clone has not fetched
      state = state .. " ⇣"
    end
    state_cells[i] = state
    age_cells[i] = _relative_age(r.last_commit)

    name_w = math.max(name_w, dw(name_cells[i]))
    branch_w = math.max(branch_w, dw(branch_cells[i]))
    sync_w = math.max(sync_w, dw(sync_cells[i]))
    traffic_w = math.max(traffic_w, dw(traffic_cells[i]))
    state_w = math.max(state_w, dw(state_cells[i]))
    age_w = math.max(age_w, dw(age_cells[i]))
  end

  local show_sync = sync_w > 0
  if show_sync then sync_w = math.max(sync_w, #"SYNC") end
  -- Only while github_stats knows some of these repositories: no column of blanks otherwise.
  local show_traffic = traffic_w > 0
  if show_traffic then traffic_w = math.max(traffic_w, #TRAFFIC_HEADER) end

  -- Cell positions, so the highlight lookups below don't have to repeat the
  -- "is SYNC showing?" arithmetic at every call site.
  local NAME, BRANCH = 1, 2
  local STATE = 3 + (show_sync and 1 or 0) + (show_traffic and 1 or 0)
  local AGE = STATE + 1

  ---Builds one line's cell list. The same function feeds the header, so the
  ---headings are padded and centred exactly like the values beneath them.
  ---@param name string
  ---@param branch string
  ---@param sync string
  ---@param views_clones string
  ---@param state string
  ---@param age string
  ---@return { text: string, width: integer, center?: boolean }[]
  local function cells(name, branch, sync, views_clones, state, age)
    local list = {
      { text = name, width = name_w },
      { text = branch, width = branch_w, center = true },
    }
    if show_sync then list[#list + 1] = { text = sync, width = sync_w, center = true } end
    if show_traffic then
      list[#list + 1] = { text = views_clones, width = traffic_w, center = true }
    end
    list[#list + 1] = { text = state, width = state_w, center = true }
    list[#list + 1] = { text = age, width = age_w, center = true }
    return list
  end

  ---Assembles a line from its mark gutter and cells, reporting the byte range
  ---of each cell's *text* rather than of its padded box — centring puts blanks
  ---on both sides, and a highlight that covered them would colour half a column
  ---of whitespace. The gutter is measured in bytes for the same reason it is
  ---passed in at all: the tick is multi-byte where the blank is not, so every
  ---offset has to start from it rather than from column zero.
  ---@param gutter string Mark column, always two display cells wide
  ---@param list { text: string, width: integer, center?: boolean }[]
  ---@return string line, integer[][] spans One { start, stop } byte pair per cell
  local function build(gutter, list)
    local parts, spans = { gutter }, {}
    local col = #gutter
    for i, cell in ipairs(list) do
      if i > 1 then
        parts[#parts + 1] = GAP
        col = col + #GAP
      end
      local padded = cell.center and _center(cell.text, cell.width) or _ljust(cell.text, cell.width)
      local lead = #(padded:match("^ *"))
      spans[i] = { col + lead, col + lead + #cell.text }
      parts[#parts + 1] = padded
      col = col + #padded
    end
    return table.concat(parts), spans
  end

  ---@type DashboardHighlight[]
  local hls = {}

  local header = build(
    MARK_GUTTER,
    cells("REPOSITORY", "BRANCH", "SYNC", TRAFFIC_HEADER, "STATE", "LAST COMMIT")
  )
  local lines = { (header:gsub("%s+$", "")) }
  hls[#hls + 1] = { row = 0, col = 0, end_col = -1, hl = HL.header }

  for i, r in ipairs(records) do
    local marked = _marks[r.path] == true
    local gutter = marked and (MARK_INDICATOR .. " ") or MARK_GUTTER
    local line, spans = build(
      gutter,
      cells(
        name_cells[i],
        branch_cells[i],
        sync_cells[i],
        traffic_cells[i],
        state_cells[i],
        age_cells[i]
      )
    )

    lines[#lines + 1] = (line:gsub("%s+$", ""))
    local row = #lines - 1

    if marked then hls[#hls + 1] = { row = row, col = 0, end_col = #gutter, hl = HL.mark } end
    hls[#hls + 1] = { row = row, col = spans[NAME][1], end_col = spans[NAME][2], hl = HL.repo }
    hls[#hls + 1] =
      { row = row, col = spans[BRANCH][1], end_col = spans[BRANCH][2], hl = HL.branch }

    local phase = repo_state.phase(r.path)
    local state_hl
    if _pending[r.path] or phase == "fetching" then
      state_hl = HL.pending
    elseif phase == "pending" then
      state_hl = HL.muted
    elseif phase == "failed" or r.state == "error" then
      state_hl = HL.diverged
    elseif r.unscanned then
      state_hl = HL.muted
    else
      state_hl = HL[r.state] or HL.muted
    end
    hls[#hls + 1] = { row = row, col = spans[STATE][1], end_col = spans[STATE][2], hl = state_hl }
    if show_traffic then
      local t = spans[STATE - 1]
      hls[#hls + 1] = { row = row, col = t[1], end_col = t[2], hl = HL.muted }
    end
    hls[#hls + 1] = { row = row, col = spans[AGE][1], end_col = spans[AGE][2], hl = HL.muted }
  end

  return lines, hls
end

---Builds the one-line summary used as the popup title.
---@param records RepoDashboardRecord[]
---@return string
function M.summary(records)
  local dirty, out_of_sync, marked = 0, 0, 0
  for _, r in ipairs(records) do
    if r.dirty > 0 then dirty = dirty + 1 end
    if r.ahead > 0 or r.behind > 0 then out_of_sync = out_of_sync + 1 end
    if _marks[r.path] then marked = marked + 1 end
  end

  local parts = { ("%d repo%s"):format(#records, #records == 1 and "" or "s") }
  if dirty > 0 then parts[#parts + 1] = ("%d dirty"):format(dirty) end
  if out_of_sync > 0 then parts[#parts + 1] = ("%d out of sync"):format(out_of_sync) end
  -- Last, because it is the only part that changes while the window is open --
  -- appending keeps the leading counts from shifting sideways as marks come
  -- and go (see `_redraw`, which re-stamps this onto the float's border).
  if marked > 0 then parts[#parts + 1] = ("%d marked"):format(marked) end
  -- A running batch says how far it got, so "which rows are still running" is
  -- answered without scrolling the table for spinners.
  local verb = repo_state.bulk_verb()
  if verb then
    local c = repo_state.counts()
    parts[#parts + 1] = ("%s %d/%d"):format(verb, c.done + c.failed, c.total)
  end

  -- The active page's name, when there is more than one -- `_last_view` is
  -- always set by the time this runs (`M.show` sets it before calling any
  -- output backend, all of which call this).
  local pages = _last_view and _last_view.opts and _last_view.opts.pages
  local page_index = _last_view and _last_view.opts and _last_view.opts.page_index
  local page = pages and page_index and pages[page_index]
  local title = (page and page.name) and ("GitSuite Dashboard: " .. page.name)
    or "GitSuite Dashboard"

  return title .. " — " .. table.concat(parts, " · ")
end

---@private
---@internal
---Resolves the dashboard row under the cursor to its record. The column header
---lives in the window's `winbar` (see `M.header`), not in the buffer, so
---buffer line N holds record N.
---@param records RepoDashboardRecord[]
---@return RepoDashboardRecord|nil
local function _record_at_cursor(records)
  local line = vim.api.nvim_win_get_cursor(0)[1]
  return records[line]
end

---@private
---@internal
---Hard cap on entries listed per directory level. `_list_repo_entries` scans
---synchronously (`fs_scandir`/`fs_scandir_next`/`fs_stat`, no async variant
---threaded through the picker), so an unbounded scan of a huge or
---symlink-heavy directory -- a checked-in `node_modules`/`vendor` tree, say
----- would block Neovim's UI for however long that scan takes. Stopping
---after this many entries keeps the worst case bounded without having to
---rearchitect the picker as async; ordinary repo roots never come close.
local MAX_ENTRIES = 1000

---@private
---@internal
---Lists `dir`'s entries (files and directories, `.git` excluded), sorted
---case-insensitively and capped at `MAX_ENTRIES` (see above; the second
---return value reports whether the cap was hit). A symlink is resolved via
---`fs_realpath` and excluded unless its real target stays inside
---`repo_root` -- without this, a single symlink pointing outside the
---repository (accidental or crafted) would let the browser recurse into and
---`:edit` arbitrary files elsewhere on disk, with the picker showing only
---the bare entry name and no indication anything left the repo. A symlink
---that resolves inside the repo is otherwise classified normally via
---`fs_stat` (`fs_scandir_next` alone reports it as `"link"`, not
---`"directory"`).
---@param dir string
---@param repo_root string Absolute repo root; bounds symlink containment
---@return { name: string, is_dir: boolean }[] entries
---@return boolean truncated
local function _list_repo_entries(dir, repo_root)
  local uv = vim.uv or vim.loop
  local entries = {}
  local handle = uv.fs_scandir(dir)
  if not handle then return entries, false end

  -- `root_real` is nil when `repo_root` itself can't be resolved (a
  -- transient sharing violation, a network share, ...). Falling back to the
  -- raw, non-canonicalized `repo_root` here while every symlink TARGET below
  -- is always compared via its fully resolved real path would be an
  -- asymmetric comparison: if `repo_root`'s literal spelling ever differs
  -- from its canonical form (a `subst` drive, a junction in its ancestry, an
  -- 8.3 short name), a genuinely in-repo symlink could silently fail the
  -- prefix check and vanish from the listing with no error shown. Instead,
  -- when the root itself can't be resolved, containment can't be verified
  -- for ANY symlink this call encounters, so every symlink is excluded
  -- (fail closed) rather than compared against an unreliable raw string.
  local root_real = uv.fs_realpath(repo_root)
  -- (the top of a drive ends in a slash, `E:/`; the prefix test below adds its own)
  local root_key = root_real and comparison_key(root_real):gsub("/+$", "")
  local truncated = false

  -- Counts every entry the scan LOOKS AT, not just the ones that end up
  -- included: a directory dominated by excluded symlinks (e.g. a pnpm
  -- node_modules, whose symlinks by design resolve outside the repo) would
  -- otherwise never trip this cap -- #entries would stay near zero while the
  -- loop kept paying a blocking fs_realpath per excluded symlink over the
  -- whole directory, reproducing the unbounded-scan problem this cap exists
  -- to prevent.
  local scanned = 0

  while true do
    local name, typ = uv.fs_scandir_next(handle)
    if not name then break end
    if name ~= ".git" then
      -- Checked only once a *real* next entry is confirmed to exist (i.e.
      -- after this fs_scandir_next call already returned one): checking
      -- `scanned >= MAX_ENTRIES` before fetching the next entry would report
      -- `truncated = true` for a directory with EXACTLY MAX_ENTRIES entries
      -- too, even though nothing was actually cut -- a false-positive "more
      -- were truncated" notification for the common case of a directory
      -- that just happens to land on the cap.
      if scanned >= MAX_ENTRIES then
        truncated = true
        break
      end
      scanned = scanned + 1
      local path = child(dir, name)
      local is_dir = typ == "directory"
      local include = true
      if typ == "link" then
        local target_real = root_key and uv.fs_realpath(path)
        local target_key = target_real and comparison_key(target_real)
        include = target_key ~= nil
          and (target_key == root_key or target_key:sub(1, #root_key + 1) == root_key .. "/")
        if include then
          local stat = uv.fs_stat(path)
          is_dir = stat ~= nil and stat.type == "directory"
        end
      end
      if include then entries[#entries + 1] = { name = name, is_dir = is_dir } end
    end
  end

  table.sort(entries, function(a, b)
    return a.name:lower() < b.name:lower()
  end)
  return entries, truncated
end

---Where a file or a report of the dashboard is to open.
---@class DashboardPlace
---@field win integer
---@field buf integer What `win` shows

---@private
---@internal
---The window something opens in when it is asked for now: the dashboard's own, or the one below its popup, which is
---closed for it. The lists stay open while another window is entered, so this is remembered when the first one opens;
---the row of the dashboard with it, for `q`.
---@return DashboardPlace
local function _place()
  local win = vim.api.nvim_get_current_win()
  if _last_view then _last_view.line = vim.api.nvim_win_get_cursor(win)[1] end
  local function floats(w)
    return vim.api.nvim_win_get_config(w).relative ~= ""
  end
  if floats(win) then
    local below = vim.fn.win_getid(vim.fn.winnr("#"))
    if below == 0 or floats(below) then
      below = vim.iter(vim.api.nvim_tabpage_list_wins(0)):find(function(w)
        return not floats(w)
      end)
    end
    win = below
  end
  return { win = win, buf = vim.api.nvim_win_get_buf(win) }
end

---@private
---@internal
---Goes to `place`. When its window is closed or shows another buffer it is said, and nothing changes.
---@param place DashboardPlace
---@param what string What was to be opened
---@param before_open? fun(): nil Called right before (e.g. to close a popup)
---@return boolean there
local function _go_to_place(place, what, before_open)
  local win = place.win
  if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= place.buf then
    notify(
      ("Not opened, the window it was asked for in is closed or shows another buffer: %s"):format(
        what
      ),
      3
    )
    return false
  end
  if before_open then before_open() end
  vim.api.nvim_set_current_win(win)
  return true
end

---@private
---@internal
---Opens `path` (`:edit`) and, on an interactive dashboard, binds `q` to wipe
---it and return to the dashboard. Shared by the README shortcut and the
---file browser below.
---@param path string
---@param place DashboardPlace
---@param before_open? fun(): nil Called right before the file is opened (e.g. to close a popup)
---@return nil
local function _open_repo_path(path, place, before_open)
  if not _go_to_place(place, path, before_open) then return end
  literal.ex("edit", path)

  -- Bound explicitly rather than via a BufWinLeave autocmd: navigating away
  -- with `:edit other` would also fire that, and silently resurrecting the
  -- dashboard on an unrelated buffer switch is worse than not restoring it.
  if not _last_view then return end
  local buf = vim.api.nvim_get_current_buf()
  map("n", "q", function()
    vim.cmd("bwipeout")
    M.reopen()
  end, { buffer = buf, nowait = true }, "Close and return to the gitsuite dashboard")
  notify("q returns to the dashboard", 3)
end

---@private
---@internal
---Lets the user pick a file or directory from `record`'s root -- or, on a
---recursive call, from one of its subdirectories -- to jump into. This is
---the fallback when there is no README.md, and also reachable as a third
---option when there is one. README.md, when present, is preselected (root
---level only).
---
---Selecting a directory re-opens this same picker one level deeper instead
---of `:edit`ing it: `:edit <dir>` only does anything useful when a file
---explorer plugin (netrw, or a replacement) has claimed directory buffers,
---which this codebase cannot assume -- e.g. this user's own config disables
---netrw outright in favor of a separate filetree plugin that never sees a
---`:edit`-opened directory buffer. A `..` entry is added below the repo root
---so a wrong turn isn't a dead end (root itself has none, so browsing can't
---walk above the repository).
---@param record RepoDashboardRecord
---@param before_open? fun(): nil
---@param dir? string Absolute path to browse; defaults to `record.path`
---@param label? string Short display name for `dir`; defaults to `record.name`
---@param place? DashboardPlace From the list or question before this one; default: as asked now
---@return nil
local function _browse_repo(record, before_open, dir, label, place)
  local base_dir = dir or record.path
  local entries, truncated = _list_repo_entries(base_dir, record.path)
  local at_root = base_dir == record.path
  if not at_root then table.insert(entries, 1, { name = "..", is_dir = true, up = true }) end
  if #entries == 0 then
    notify("No files found in " .. (label or record.name), 3)
    return
  end
  if truncated then
    notify(
      ("Showing first %d entries of %s (more were truncated)"):format(
        MAX_ENTRIES,
        label or record.name
      ),
      3
    )
  end

  local initial_index = 1
  if at_root then
    for i, e in ipairs(entries) do
      if not e.is_dir and e.name:lower() == "readme.md" then
        initial_index = i
        break
      end
    end
  end

  place = place or _place()

  kit.select({
    items = entries,
    title = ('Jump into "%s"'):format(label or record.name),
    format_item = function(e)
      if e.up then return ".." end
      return e.is_dir and (e.name .. "/") or e.name
    end,
    initial_index = initial_index,
    on_select = function(entry)
      if entry.up then
        local parent = vim.fn.fnamemodify(base_dir, ":h")
        local parent_label = parent == record.path and record.name
          or vim.fn.fnamemodify(parent, ":t")
        _browse_repo(record, before_open, parent, parent_label, place)
        return
      end
      local path = child(base_dir, entry.name)
      if entry.is_dir then
        _browse_repo(record, before_open, path, entry.name, place)
      else
        _open_repo_path(path, place, before_open)
      end
    end,
  })
end

---@private
---@internal
---Confirms with the user, then opens `record`'s README.md (`:edit`, the
---preselected default) -- or, when there is no README.md, or the user picks
---"Browse files…", lets them jump to any file/directory in the repo root
---instead (see `_browse_repo`).
---@param record RepoDashboardRecord
---@param before_open? fun(): nil Called right before the file is opened (e.g. to close a popup)
---@return nil
local function _open_readme(record, before_open)
  local readme_path = record.path .. "/README.md"
  if not require("lib.nvim.fs.is_readable_file")(readme_path) then
    _browse_repo(record, before_open)
    return
  end

  local place = _place()

  kit.confirm({
    question = ('Open README.md of "%s"?'):format(record.name),
    choices = { "Open README.md", "Browse files…" },
    default = 1,
    on_answer = function(choice)
      if choice == "Open README.md" then
        _open_repo_path(readme_path, place, before_open)
      elseif choice == "Browse files…" then
        _browse_repo(record, before_open, nil, nil, place)
      end
    end,
  })
end

---@private
---@internal
---filetree.nvim's active adapter, or nil when filetree.nvim is not installed
---or has not run `setup()` -- a soft dependency, resolved the same way
---gopath.nvim does (`gopath.util.filetree`).
---@return table|nil
local function _filetree_adapter()
  local ok, filetree = pcall(require, "filetree")
  if not ok or type(filetree) ~= "table" then return nil end
  if type(filetree.is_initialized) == "function" and not filetree.is_initialized() then
    return nil
  end
  local ok_adapter, adapter = pcall(filetree.adapter)
  if not ok_adapter or type(adapter) ~= "table" or type(adapter.open_reveal) ~= "function" then
    return nil
  end
  return adapter
end

---@private
---@internal
---Reveals `record`'s repository root in filetree.nvim (`T`). Without
---filetree.nvim it says so instead of failing; an erroring adapter is
---reported, never a raw traceback (same convention as gopath.nvim).
---@param record RepoDashboardRecord
---@param before_open? fun(): nil Called right before the tree opens (e.g. to close a popup)
---@return nil
local function _reveal_in_filetree(record, before_open)
  local adapter = _filetree_adapter()
  if not adapter then
    notify("filetree.nvim is not available", 3)
    return
  end
  if before_open then before_open() end
  local ok, err = pcall(adapter.open_reveal, record.path)
  if not ok then
    notify("filetree.nvim could not reveal " .. record.path .. ": " .. tostring(err), 4)
  end
end

---@private
---@internal
---Replaces `bufnr`'s content with `lines` and applies `highlights`, toggling
---`modifiable` only for the duration of the write so read-only dashboard buffers
---stay locked afterwards.
---@param bufnr integer
---@param lines string[]
---@param highlights? DashboardHighlight[]
---@return nil
local function _set_buffer_lines(bufnr, lines, highlights)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  local was_modifiable = vim.bo[bufnr].modifiable
  vim.bo[bufnr].modifiable = true
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].modifiable = was_modifiable

  vim.api.nvim_buf_clear_namespace(bufnr, NS, 0, -1)
  for _, h in ipairs(highlights or {}) do
    pcall(vim.api.nvim_buf_set_extmark, bufnr, NS, h.row, h.col, {
      end_col = h.end_col >= 0 and h.end_col or nil,
      end_row = h.end_col < 0 and (h.row + 1) or nil,
      hl_group = h.hl,
    })
  end
end

---@private
---@internal
---Writes a table from `M.render` into a dashboard buffer: the rows go into the
---buffer, the column header (line 1 of what `M.render` returns) goes into
---`b:gitsuite_dashboard_header`, where the window's `winbar` reads it (see
---`M.header`). A header kept as a buffer line scrolled away with the rows, and
---the cursor could stand on it.
---@param bufnr integer
---@param lines string[] What `M.render` returned, header first
---@param highlights DashboardHighlight[] Its highlights, row 0 being the header
---@return nil
local function _set_table(bufnr, lines, highlights)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  local rows, hls = {}, {}
  for i = 2, #lines do
    rows[#rows + 1] = lines[i]
  end
  for _, h in ipairs(highlights) do
    if h.row > 0 then
      hls[#hls + 1] = { row = h.row - 1, col = h.col, end_col = h.end_col, hl = h.hl }
    end
  end
  vim.b[bufnr].gitsuite_dashboard_header = lines[1] or ""
  _set_buffer_lines(bufnr, rows, hls)
end

---@private
---@internal
---Widest display cell any of `lines` needs, plus the two-cell margin
---`lib.nvim.window.make_scratch` itself gives a float whose width was never
---given explicitly -- mirrored here so a *resize* ends up exactly as wide as
---an `M.open` with these same `lines` would have opened.
---@param lines string[]
---@return integer
local function _content_width(lines)
  local w = 0
  for _, line in ipairs(lines) do
    w = math.max(w, vim.fn.strdisplaywidth(line))
  end
  return w + 2
end

---Forward declaration: the legend is built from `ROW_KEYMAPS`, defined far
---below, but `_resize_float` stamps it into the popup's footer.
---@type fun(width: integer, quit?: boolean): { [1]: string, [2]: string }[], integer
local _legend_chunks

---Forward declaration: `ROW_KEYMAPS` with the keys of `dashboard.keymaps`.
---@type fun(): DashboardRowKeymap[]
local _row_keys

---@private
---@internal
---Resizes a floating window to fit `lines` and re-centers it, exactly as
---`lib.nvim.window.make_scratch` sizes and centers one at open -- a resize
---has to redo that math itself, since changing `width`/`height` alone would
---leave the window's top-left corner fixed and the float drifting off-centre
---as it grows or shrinks. A no-op on a window that isn't a float (or isn't
---valid any more) rather than an error, since the live popup's window may
---have been closed by the user while its scan was still running.
---
---`title`, when given, widens the float to fit it as well: the title is
---drawn into the top border, and one wider than the window is cut off from
---the left ("<te Dashboard — ..."). Both sizes are clamped to the editor the
---way `make_scratch` clamps them at open, so a resize never asks for more
---than the screen has.
---@param winid integer
---@param lines string[]
---@param title string|nil
---@return nil
local function _resize_float(winid, lines, title)
  if not vim.api.nvim_win_is_valid(winid) then return end
  local ok, cfg = pcall(vim.api.nvim_win_get_config, winid)
  if not (ok and cfg and cfg.relative and cfg.relative ~= "") then return end
  local width = _content_width(lines)
  if title then width = math.max(width, vim.fn.strdisplaywidth(title)) end
  width = math.max(1, math.min(width, vim.o.columns - 4))
  -- `lines` is `M.render`'s output, header first: the header is drawn in the
  -- winbar, so the rows plus the winbar are exactly `#lines` high (see
  -- `show_popup`'s own fresh-open height, which this mirrors).
  local height = math.max(1, math.min(#lines, vim.o.lines - 4))
  cfg.width = width
  cfg.height = height
  cfg.row = math.max(0, math.floor((vim.o.lines - height) / 2 - 1))
  cfg.col = math.max(0, math.floor((vim.o.columns - width) / 2))
  pcall(vim.api.nvim_win_set_config, winid, cfg)
  -- The key legend goes into the bottom border: the winbar holds the column
  -- header, and a float has no statusline. Re-fitted here because this is
  -- where every popup path settles its width. A float without a border has
  -- no footer to give (Neovim refuses one), hence the separate, guarded call.
  local chunks = _legend_chunks(width)
  if #chunks > 0 then
    table.insert(chunks, 1, { " ", HL.muted })
    chunks[#chunks + 1] = { " ", HL.muted }
    pcall(vim.api.nvim_win_set_config, winid, { footer = chunks, footer_pos = "center" })
  end
end

---@private
---@internal
---Redraws the whole table into `bufnr`, preserving the cursor position.
---@param bufnr integer
---@param records RepoDashboardRecord[]
---@return nil
local function _draw(bufnr, records)
  local win = vim.fn.bufwinid(bufnr)
  local cursor = (win ~= -1) and vim.api.nvim_win_get_cursor(win) or nil
  local lines, hls = M.render(records)
  _set_table(bufnr, lines, hls)
  if cursor then pcall(vim.api.nvim_win_set_cursor, win, cursor) end

  -- A float's title is stamped once at open, but the summary it carries counts
  -- marks and dirty repositories -- both of which change while the window
  -- stays open. Re-stamping here is what keeps "3 marked" accurate.
  -- Its size is fitted again too: a batch widens the table while it runs (the
  -- STATE column's "⟳ fetch...", a SYNC column once the first fetch lands)
  -- and the summary grows by "fetch 1/6"; a float kept at its open width cut
  -- LAST COMMIT off on the right and the title off on the left.
  if win ~= -1 then
    local ok, cfg = pcall(vim.api.nvim_win_get_config, win)
    if ok and cfg and cfg.relative and cfg.relative ~= "" and cfg.title then
      local title = M.summary(records)
      cfg.title = title
      pcall(vim.api.nvim_win_set_config, win, cfg)
      _resize_float(win, lines, title)
    end
  end
end

---@private
---@internal
---Redraws `records` into `bufnr`, and the dashboard on screen now (`_view`) as
---well when that is another one: a run started from a dashboard that was
---closed and reopened meanwhile still keeps the reopened one current. The
---current one is drawn last, so where both share a buffer it wins.
---@param bufnr integer
---@param records RepoDashboardRecord[]
---@return nil
local function _redraw(bufnr, records)
  _draw(bufnr, records)
  local view = _view
  if view and (view.bufnr ~= bufnr or view.records ~= records) then
    _draw(view.bufnr, view.records)
  end
end

---@private
---@internal
---Replaces the row of `new_record`'s repository in `list`, if it holds one.
---@param list RepoDashboardRecord[]
---@param new_record RepoDashboardRecord
---@return nil
local function _replace_by_path(list, new_record)
  for i, r in ipairs(list) do
    if r.path == new_record.path then
      list[i] = new_record
      return
    end
  end
end

---@private
---@internal
---Stores a re-read row by path: into the `records` the action was started on,
---and into the dashboard on screen now when that holds other records (see
---`_view`).
---
---By path and not at the index the row had when the re-read began: `s` may
---re-sort the rows and a page reload may refill them while the re-read runs,
---so that index can hold another repository by now.
---@param records RepoDashboardRecord[]
---@param new_record RepoDashboardRecord|nil Nil when the re-read failed: nothing changes
---@return nil
local function _store_record(records, new_record)
  if not new_record then return end
  _reread_seq = _reread_seq + 1
  _rereads[new_record.path] = { record = new_record, seq = _reread_seq }
  _replace_by_path(records, new_record)
  local current = _view and _view.records
  if current and current ~= records then _replace_by_path(current, new_record) end
end

---@private
---@internal
---Row indices of the marked records, in row order.
---@param records RepoDashboardRecord[]
---@return integer[]
local function _marked_indices(records)
  local out = {}
  for i, r in ipairs(records) do
    if _marks[r.path] then out[#out + 1] = i end
  end
  return out
end

---@private
---@internal
---Sets or clears the mark on every record whose row falls inside [first, last].
---Buffer line N holds record N (see `_record_at_cursor`).
---@param records RepoDashboardRecord[]
---@param first integer First buffer line, 1-based
---@param last integer Last buffer line, 1-based
---@param marked boolean Mark when true, unmark when false
---@return integer changed Number of records whose mark actually flipped
local function _mark_rows(records, first, last, marked)
  local value = marked or nil
  local changed = 0
  for line = first, last do
    local record = records[line]
    if record and _marks[record.path] ~= value then
      _marks[record.path] = value
      changed = changed + 1
    end
  end
  return changed
end

---@private
---@internal
---Re-reads `records[idx]`'s git status and redraws `bufnr`, preserving the
---cursor position. Called after a push/pull/fetch settles so ahead/behind and
---dirty state reflect the outcome without re-scanning every repository.
---@param bufnr integer
---@param records RepoDashboardRecord[]
---@param idx integer
---@return nil
local function _refresh_row(bufnr, records, idx)
  local record = records[idx]
  if not record then return end

  dashboard_one(record.path, function(new_record)
    vim.schedule(function()
      _store_record(records, new_record)
      _redraw(bufnr, records)
    end)
  end)
end

---@private
---@internal
---Runs a single-repository git action against the row under the cursor,
---notifies the outcome, then refreshes that row.
---@param bufnr integer
---@param records RepoDashboardRecord[]
---@param verb string Human-readable action name, used in notifications
---@param action_fn fun(repo: string, on_done: GitSuiteDashboardActionDone): nil One of `repo_actions.push/pull/fetch`
---@return nil
local function _run_row_action(bufnr, records, verb, action_fn)
  local idx = vim.api.nvim_win_get_cursor(0)[1]
  local record = records[idx]
  if not record then return end
  if _pending[record.path] then
    notify(("%s: %s already running"):format(record.name, _pending[record.path]), 3)
    return
  end
  -- A running batch no longer blocks every row: only the rows it has not
  -- settled yet refuse, and the lock keeps this action and any other writer
  -- off the same repository (see `features.dashboard.repo_state`).
  local acquired, why = repo_state.acquire(record.path, verb)
  if not acquired then
    notify(("%s: %s"):format(record.name, why), 3)
    return
  end

  -- WARN (not INFO): a deliberate "in progress" color, distinct from the
  -- green notify_success() the completion below uses on success and the red
  -- ERROR on failure. (An earlier version of this comment claimed INFO-level
  -- messages are invisible by default -- that isn't true of this codebase's
  -- actual notify config, toast_min_level is INFO; don't revive that as a
  -- reason to keep this WARN if it's ever revisited.)
  notify(("%s %s ..."):format(verb, record.name), 3)
  local handle = progress.create(("%s %s"):format(verb, record.name))

  _pending[record.path] = verb
  _redraw(bufnr, records)

  local function on_done(ok, err)
    vim.schedule(function()
      repo_state.unlock(record.path)
      -- The lock held until just now keeps any other action off this
      -- repository, so its spinner is this action's own.
      _pending[record.path] = nil
      if ok then
        notify_success(("%s: %s done"):format(record.name, verb))
        if handle then handle:finish(("%s %s done"):format(verb, record.name)) end
      else
        notify(("%s: %s failed - %s"):format(record.name, verb, err or "unknown error"), 4)
        if handle then handle:finish(("%s %s failed"):format(verb, record.name)) end
      end
      -- The row may have moved meanwhile (`s` re-sorts in place): look it
      -- up again by path. `_store_record` also carries the re-read into a
      -- dashboard opened again since.
      for i, r in ipairs(records) do
        if r.path == record.path then
          _refresh_row(bufnr, records, i)
          return
        end
      end
      _redraw(bufnr, records)
    end)
  end

  -- A synchronous throw must not leave the lock held: the repository would
  -- refuse every later action until Neovim restarts.
  local started, start_err = pcall(action_fn, record.path, on_done)
  if not started then on_done(false, tostring(start_err)) end
end

---@private
---@internal
---Refuses a new batch while one is running, with the message saying so.
---Called before a batch's question is asked, so a second `gf` (or `gF`, `gP`,
---...) during a batch is refused at once instead of after a pointless yes.
---@return boolean refused
local function _refuse_while_bulk()
  local verb = repo_state.bulk_verb()
  if verb then
    notify(("A bulk %s is already running"):format(verb), 3)
    return true
  end
  -- The page landing would end this batch's phases and refill the rows under it.
  if _page_switching then
    notify("Cannot start a batch while a page is loading -- wait for it to finish", 3)
    return true
  end
  return false
end

---@private
---@internal
---The repositories `indices` name right now. Taken before a batch's question is
---asked: a scan landing while it is open refills the rows in place, and the yes
---answers for the repositories the question was about, not for what sits at
---those indices by then.
---@param records RepoDashboardRecord[]
---@param indices integer[] Record indices, in row order
---@return GitSuiteBulkTarget[]
local function _targets_at(records, indices)
  local targets = {}
  for i, idx in ipairs(indices) do
    targets[i] = { path = records[idx].path, name = records[idx].name }
  end
  return targets
end

---@private
---@internal
---The GitHub precheck of a batch fetch (`dashboard.fetch_precheck`), nil when
---it is off or the batch is no fetch. Becomes the one the rows show.
---@param verb string
---@return GitSuitePrecheck|nil
function _new_precheck(verb)
  if verb ~= "fetch" or require("gitsuite.config").get().dashboard.fetch_precheck ~= "github" then
    return nil
  end
  _precheck = require("gitsuite.features.dashboard.precheck").new()
  return _precheck
end

---@private
---@internal
---Runs `action_fn` against every one of `targets`, then reports a single
---summary: per repository what changed, what failed and why, what was skipped, and
---a count of the rest (`gitsuite.features.dashboard.bulk_report`). The walk itself
---is `gitsuite.features.dashboard.bulk`; this is what it needs from the dashboard.
---
---One after another for push and pull: `git push` over forty clones at once is a rate
---limit, forty credential prompts, or both, and the queue is the same shape
---`repo_updater` already uses for a directory-wide update. Only `fetch` and `sync` run
---several at once: a fetch reads the remote and nothing else, and a sync is a fetch
---first (a pull or push follows only for the repositories that are behind or ahead,
---and `dashboard.fetch_jobs` bounds those too).
---@param bufnr integer
---@param records RepoDashboardRecord[]
---@param verb string Human-readable action name, used in notifications
---@param action_fn fun(repo: string, on_done: GitSuiteDashboardActionDone): nil
---@param targets GitSuiteBulkTarget[] From `_targets_at`, in row order
---@return nil
local function _run_bulk(bufnr, records, verb, action_fn, targets)
  local total = #targets
  if total == 0 then return end

  -- Checked again here: a batch may have started while the question was open.
  if _refuse_while_bulk() then return end
  for _, target in ipairs(targets) do
    local busy = _pending[target.path] or repo_state.holder(target.path)
    if busy then
      notify(("%s: %s already running"):format(target.name, busy), 3)
      return
    end
  end

  local pc = _new_precheck(verb)
  if pc then
    local paths = {}
    for i, target in ipairs(targets) do
      paths[i] = target.path
    end
    pc:start(paths)
  end

  -- Worktrees of one clone share its remote-tracking refs: fetch that remote once, not once per row.
  if verb == "fetch" then
    local names = {}
    for _, target in ipairs(targets) do
      names[target.path] = target.name
    end
    action_fn = worktrees.share_fetch(action_fn, function(path)
      return names[path] or repo_name(path)
    end)
  end

  bulk.run({
    verb = verb,
    targets = targets,
    action = pc and pc:wrap_action(action_fn) or action_fn,
    limit = (verb == "fetch" or verb == "sync")
        and require("gitsuite.config").get().dashboard.fetch_jobs
      or 1,
    reread = pc and pc:wrap_reread(dashboard_one) or dashboard_one,
    on_reread = function(new_record)
      _store_record(records, new_record)
    end,
    redraw = function()
      _redraw(bufnr, records)
    end,
    handle = progress.create(
      ("%s %d repositor%s"):format(verb, total, total == 1 and "y" or "ies"),
      total
    ),
    on_finish = function(results, ended)
      local message, any_failed = bulk_report.format(verb, results, total, ended.elapsed_ms)
      local extra = pc and pc:summary(#results)
      if extra then message = message .. "\n\n" .. extra end
      if any_failed then
        notify(message, vim.log.levels.WARN)
      else
        notify_success(message)
      end
    end,
  })
end

---@private
---@internal
---Asks before starting a batch, then runs it.
---
---Confirmed where the single-row actions are not: a row action names its
---target by the line the cursor is on, whereas a batch touches repositories
---that may be scrolled off screen entirely -- so the count is the only thing
---that can state what is about to happen, and it has to be stated.
---@param bufnr integer
---@param records RepoDashboardRecord[]
---@param verb string
---@param action_fn fun(repo: string, on_done: GitSuiteDashboardActionDone): nil
---@param indices integer[]
---@param what string Noun phrase describing the target set, e.g. "marked repositories"
---@param note? string Put above the question: that only the marked repositories are meant
---@return nil
local function _confirm_bulk(bufnr, records, verb, action_fn, indices, what, note)
  if #indices == 0 then
    notify("No repositories to " .. verb, 3)
    return
  end
  if _refuse_while_bulk() then return end

  local targets = _targets_at(records, indices)
  local question = ("%s%s %d %s?"):format(verb:sub(1, 1):upper(), verb:sub(2), #targets, what)
  if verb == "push" or verb == "pull" then
    -- How many commits each repository has to move, not just how many repositories.
    question = question
      .. "\n\n"
      .. table.concat(
        require("gitsuite.features.dashboard.confirm_table").lines(records, indices),
        "\n"
      )
  end
  if verb == "sync" or verb == "update" then
    -- Both fetch first, so the direction is not known yet; what the last fetch showed
    -- still says how much is pending and what will be left alone.
    local summary =
      require("gitsuite.features.dashboard.confirm_table").summary(records, indices, verb)
    if summary then question = question .. "\n" .. summary end
  end
  if note then question = note .. "\n\n" .. question end
  kit.confirm({
    question = question,
    on_answer = function(yes)
      if yes then _run_bulk(bufnr, records, verb, action_fn, targets) end
    end,
  })
end

---@private
---@internal
---The row keys' two scales: with marks set, act on the marked repositories;
---with none set, act on the row under the cursor exactly as before.
---@param ctx DashboardRowContext
---@param verb string
---@param action_fn fun(repo: string, on_done: GitSuiteDashboardActionDone): nil
---@return nil
local function _run_marked_or_row(ctx, verb, action_fn)
  local marked = _marked_indices(ctx.records)
  if #marked == 0 then
    _run_row_action(ctx.bufnr, ctx.records, verb, action_fn)
    return
  end
  _confirm_bulk(
    ctx.bufnr,
    ctx.records,
    verb,
    action_fn,
    marked,
    ("marked repositor%s"):format(#marked == 1 and "y" or "ies")
  )
end

---@private
---@internal
---What a `g` key acts on: the marked repositories of the page, all of them when
---none is marked. With marks, also the sentence that says so.
---@param records RepoDashboardRecord[]
---@return RepoDashboardRecord[] scoped, string|nil note
local function _scope(records)
  local marked = _marked_indices(records)
  if #marked == 0 then return records, nil end
  local scoped = {}
  for i, idx in ipairs(marked) do
    scoped[i] = records[idx]
  end
  return scoped,
    ("Only the %d marked of %d repositor%s."):format(
      #marked,
      #records,
      #records == 1 and "y" or "ies"
    )
end

---@private
---@internal
---`text` under the sentence that only the marked repositories are meant.
---@param note string|nil
---@param text string
---@return string
local function _with_note(note, text)
  if not note then return text end
  return note .. "\n\n" .. text
end

---@private
---@internal
---The message of a `g` key that found nothing to do. When only the marks kept it from
---finding something, it says how much is left out and how the marks are cleared.
---@param note string|nil The sentence of `_scope`; nil when nothing is marked
---@param text string
---@param total integer Repositories of the whole page the key would act on
---@param what string "to sync", "to push"
---@return string
local function _nothing_marked(note, text, total, what)
  local message = _with_note(note, text)
  if not note or total == 0 then return message end
  return ("%s\n\n%d unmarked repositor%s something %s: clear the marks with M (twice), then again."):format(
    message,
    total,
    total == 1 and "y has" or "ies have",
    what
  )
end

---@private
---@internal
---The `g`-prefixed forms: the marked repositories, every one when none is marked.
---@param ctx DashboardRowContext
---@param verb string
---@param action_fn fun(repo: string, on_done: GitSuiteDashboardActionDone): nil
---@return nil
local function _run_all(ctx, verb, action_fn)
  local indices = _marked_indices(ctx.records)
  local _, note = _scope(ctx.records)
  local what
  if note then
    what = ("marked repositor%s"):format(#indices == 1 and "y" or "ies")
  else
    for i = 1, #ctx.records do
      indices[i] = i
    end
    what = ("repositor%s in this dashboard"):format(#indices == 1 and "y" or "ies")
  end
  _confirm_bulk(ctx.bufnr, ctx.records, verb, action_fn, indices, what, note)
end

---@private
---@internal
---`gp`: pushes the repositories that are ahead of their upstream, of the marked
---ones when any is marked.
---A diverged one is listed with the reason and left alone: a push of it would be
---refused. The confirmation shows how many commits each repository pushes.
---@param ctx DashboardRowContext
---@return nil
local function _push_all(ctx)
  if _refuse_while_bulk() then return end
  local confirm_table = require("gitsuite.features.dashboard.confirm_table")
  local records, note = _scope(ctx.records)
  local indices, skipped, n_commits = {}, {}, 0
  for i, r in ipairs(records) do
    local ahead = r.ahead or 0
    if ahead > 0 then
      if confirm_table.problem(r) then
        skipped[#skipped + 1] = { index = i, reason = confirm_table.problem(r) }
      else
        indices[#indices + 1] = i
        n_commits = n_commits + ahead
      end
    end
  end
  if #indices == 0 then
    local waiting = 0
    for _, r in ipairs(note and ctx.records or {}) do
      if (r.ahead or 0) > 0 and not confirm_table.problem(r) then waiting = waiting + 1 end
    end
    notify(
      _nothing_marked(
        note,
        "Nothing to push: no repository is ahead of its upstream",
        waiting,
        "to push"
      ),
      3
    )
    return
  end
  local targets = _targets_at(records, indices)
  local question = ("Push %d repositor%s (%d commit%s)?\n\n%s"):format(
    #indices,
    #indices == 1 and "y" or "ies",
    n_commits,
    n_commits == 1 and "" or "s",
    table.concat(confirm_table.lines(records, indices, skipped), "\n")
  )
  kit.confirm({
    question = _with_note(note, question),
    on_answer = function(yes)
      if yes then _run_bulk(ctx.bufnr, ctx.records, "push", repo_actions.push, targets) end
    end,
  })
end

---@private
---@internal
---`gP`: asks whether to pull only the repositories behind their upstream or
---all of them (`dashboard.pull_scope` picks the focused default), naming the
---ones whose behind state is unknown, then runs the chosen batch.
---@param ctx DashboardRowContext
---@return nil
local function _pull_all(ctx)
  if #ctx.records == 0 then
    notify("No repositories to pull", 3)
    return
  end
  if _refuse_while_bulk() then return end
  local scope = require("gitsuite.config").get().dashboard.pull_scope
  local records, note = _scope(ctx.records)
  local plan = require("gitsuite.features.dashboard.pull_scope").plan(records, scope)
  local targets_by_choice = {}
  for choice, indices in pairs(plan.targets) do
    targets_by_choice[choice] = _targets_at(records, indices)
  end
  kit.confirm({
    question = _with_note(note, plan.question),
    choices = plan.choices,
    default = 1,
    on_answer = function(choice)
      local targets = choice and targets_by_choice[choice]
      if not targets then return end
      if #targets == 0 then
        notify(
          _with_note(note, "No repositories behind their upstream - fetch first (gf) or pull all"),
          3
        )
        return
      end
      _run_bulk(ctx.bufnr, ctx.records, "pull", repo_actions.pull, targets)
    end,
  })
end

---@private
---@internal
---`gs`: syncs only the repositories whose status on screen shows something to
---sync, of the marked ones when any is marked. Runs the same `repo_actions.sync` as `gS`, so each target
---is fetched once more and the direction is decided on the remote's state now: a
---status gone stale since the last fetch ends in a reported divergence, not in a
---wrong pull or push.
---@param ctx DashboardRowContext
---@return nil
local function _sync_pending(ctx)
  if _refuse_while_bulk() then return end
  local records, note = _scope(ctx.records)
  local sync_scope = require("gitsuite.features.dashboard.sync_scope")
  local plan = sync_scope.plan(records)
  if #plan.targets == 0 then
    local waiting = note and #sync_scope.plan(ctx.records).targets or 0
    notify(_nothing_marked(note, plan.message, waiting, "to sync"), 3)
    return
  end
  -- Resolve every choice to its repositories now: the answer must act on what the
  -- question named, not on a state that changed while it was open.
  local resolved = {}
  for label, c in pairs(plan.choice_targets) do
    resolved[label] = { verb = c.verb, targets = _targets_at(records, c.indices) }
  end
  kit.confirm({
    question = _with_note(note, plan.message),
    choices = plan.choices,
    default = 1,
    on_answer = function(choice)
      local c = choice and resolved[choice]
      if not c then return end
      if #c.targets == 0 then
        notify(
          _with_note(
            note,
            ("Nothing to %s: no repository is %s"):format(
              c.verb,
              c.verb == "pull" and "behind its upstream" or "ahead of its upstream"
            )
          ),
          3
        )
        return
      end
      _run_bulk(ctx.bufnr, ctx.records, c.verb, repo_actions[c.verb], c.targets)
    end,
  })
end

---@private
---@internal
---Where `E` can send a report, in the order they are offered.
---@type { label: string, id: "clipboard"|"buffer"|"file" }[]
local EXPORT_TARGETS = {
  { label = "Clipboard", id = "clipboard" },
  { label = "New buffer", id = "buffer" },
  { label = "File", id = "file" },
}

---@private
---@internal
---Opens `lines` in a fresh scratch buffer; `q` wipes it and returns to the dashboard.
---@param lines string[]
---@param id string Report id, for the buffer's name
---@param place DashboardPlace
---@param before_open? fun(): nil Closes a popup dashboard first
---@return nil
local function _export_to_buffer(lines, id, place, before_open)
  if not _go_to_place(place, "the export", before_open) then return end
  vim.cmd.enew()
  local buf = vim.api.nvim_get_current_buf()
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  pcall(vim.api.nvim_buf_set_name, buf, "gitsuite://dashboard-export-" .. id)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  if _last_view then
    map("n", "q", function()
      vim.cmd("bwipeout")
      M.reopen()
    end, { buffer = buf, nowait = true }, "Close and return to the gitsuite dashboard")
  end
end

---@private
---@internal
---Writes `lines` to `target` and says so; asks first when a file is there (`gitsuite.util.overwrite`).
---@param target string
---@param lines string[]
---@param opts { force?: boolean, how?: string, unprompted?: boolean }
---@return nil
local function _write_file(target, lines, opts)
  local body = table.concat(lines, "\n")
  overwrite.guard(target, {
    what = "dashboard",
    force = opts.force,
    how = opts.how,
    unprompted = opts.unprompted,
  }, function(path)
    local ok, err = write_to_file(path, body)
    if ok then
      notify("Dashboard written to " .. path, 2)
    else
      notify("Failed to write dashboard: " .. tostring(err), 4)
    end
  end)
end

---@private
---@internal
---Writes `lines` to a path asked for, defaulting to a file under the cache directory. A file that is
---already there is replaced only after a question (the default one is the plugin's own: without).
---@param lines string[]
---@param id string Report id, for the default file name
---@return nil
local function _export_to_file(lines, id)
  local default = ("%s/gitsuite/dashboard-%s.txt"):format(vim.fn.stdpath("cache"), id)
  vim.ui.input(
    { prompt = "Export to file: ", default = default, completion = "file" },
    function(input)
      if not input or input == "" then return end
      -- The offered default is a path of this machine, not typed words: a `$name` in it is a folder's name,
      -- and expanding it would write (without asking) somewhere else.
      local is_default = input == default
      _write_file(is_default and default or expand_path(input), lines, { force = is_default })
    end
  )
end

---@private
---@internal
---`E`: asks which report to export (all with status, dirty, behind, ...), then
---where to put it (clipboard, new buffer, file).
---@param ctx DashboardRowContext
---@return nil
local function _export(ctx)
  local export = require("gitsuite.features.dashboard.export")
  if #ctx.records == 0 then
    notify("No repositories to export", 3)
    return
  end
  local reports = export.reports(ctx.records)
  local place = _place()
  kit.select({
    items = reports,
    title = "Export which repositories?",
    format_item = function(rep)
      return rep.label
    end,
    on_select = function(rep)
      if #rep.indices == 0 then
        notify("Nothing to export: no repository is " .. rep.title, 3)
        return
      end
      kit.select({
        items = EXPORT_TARGETS,
        title = ("Export %s to"):format(rep.title),
        format_item = function(target)
          return target.label
        end,
        on_select = function(target)
          local lines = export.build(rep.id, ctx.records)
          if not lines then return end
          if target.id == "clipboard" then
            -- The form with a callback never waits for the clipboard tool (the Windows fallback,
            -- PowerShell's Set-Clipboard, froze the editor 300-700 ms); the message comes with the result.
            copy_to_clipboard(table.concat(lines, "\n"), function(ok, err)
              if ok then
                notify(("Copied %s to the clipboard"):format(rep.label), 2)
              else
                notify("Failed to copy to the clipboard: " .. copy.reason(err), 4)
              end
            end)
          elseif target.id == "buffer" then
            _export_to_buffer(lines, rep.id, place, ctx.before_open)
          else
            _export_to_file(lines, rep.id)
          end
        end,
      })
    end,
  })
end

---Context handed to every row keymap handler.
---@class DashboardRowContext
---@field bufnr integer
---@field records RepoDashboardRecord[]
---@field before_open? fun(): nil

---One interactive binding on a dashboard row.
---@class DashboardRowKeymap
---@field id string Action name, what `dashboard.keymaps` overrides the keys by
---@field keys string[] Every lhs that triggers this action
---@field label? string Short "key desc" text for the winbar legend; omitted = listed only under `?`
---@field desc string Full description, used as the keymap's `desc`
---@field run fun(ctx: DashboardRowContext): nil
---@field visual? fun(ctx: DashboardRowContext): nil Optional Visual-mode variant, bound on the same keys

---Sort modes cycled by `s`, in cycle order. "discovery" restores the original
---directory order, so the cycle is always reversible without a rescan.
---@type string[]
local SORT_MODES = { "discovery", "name", "state", "age" }

---Ranks states worst-first, so `s` -> "state" surfaces what needs attention
---instead of sorting alphabetically (where "clean" would come first).
local STATE_RANK = { diverged = 1, dirty = 2, behind = 3, ahead = 4, clean = 5 }

---@private
---@internal
---Reorders `records` in place according to `mode`.
---@param records RepoDashboardRecord[]
---@param mode string
---@param ranks table<string, integer> Discovery-order snapshot (path -> rank)
---@return nil
local function _sort_records(records, mode, ranks)
  table.sort(records, function(a, b)
    if mode == "discovery" then
      local ra, rb = ranks[a.path] or math.huge, ranks[b.path] or math.huge
      if ra ~= rb then return ra < rb end
      return a.name:lower() < b.name:lower()
    elseif mode == "name" then
      return a.name:lower() < b.name:lower()
    elseif mode == "state" then
      local ra, rb = STATE_RANK[a.state] or 9, STATE_RANK[b.state] or 9
      if ra ~= rb then return ra < rb end
      return a.name:lower() < b.name:lower()
    end
    -- "age": most recently touched first; repos with no commits sort last.
    local ta, tb = a.last_commit or -1, b.last_commit or -1
    if ta ~= tb then return ta > tb end
    return a.name:lower() < b.name:lower()
  end)
end

---@private
---@internal
---Shows a repository's full git status and recent commits in a nested popup --
---unless the dashboard has left the screen by the time git answers.
---@param record RepoDashboardRecord
---@param bufnr integer The dashboard it was asked from
---@return nil
local function _show_detail(record, bufnr)
  require("gitsuite.features.dashboard.status").dashboard_detail(record.path, function(body)
    vim.schedule(function()
      if vim.fn.bufwinid(bufnr) == -1 then return end
      local lines = { "", (" %s  (%s)"):format(record.name, record.branch), "" }
      vim.list_extend(lines, body)
      lines[#lines + 1] = ""
      lines[#lines + 1] = " q / <Esc>  close"

      local width = 40
      for _, l in ipairs(lines) do
        width = math.max(width, vim.fn.strdisplaywidth(l))
      end
      kit.viewer({
        lines = lines,
        title = "git status — " .. record.name,
        filetype = "gitsuite-dashboard-detail",
        width = math.min(width + 2, math.floor(vim.o.columns * 0.9)),
        height = math.min(#lines, math.floor(vim.o.lines * 0.8)),
      })
    end)
  end)
end

---@private
---@internal
---The page currently open, or nil before any dashboard has been shown /
---when the current view has no configured pages.
---@return { name: string|nil, paths: string[]|nil }|nil
local function _current_page()
  local view_state = _last_view
  local pages = view_state and view_state.opts and view_state.opts.pages
  if not view_state or not pages then return nil end
  return pages[view_state.opts.page_index or 1]
end

---Say what kept a change of a page (`a`/`x`) from being saved, or where a
---broken file with the earlier changes went.
---@param ok boolean
---@param err string|nil
---@param backup string|nil
---@return nil
local function _tell_saved(ok, err, backup)
  if backup then
    notify("The file with the dashboard paths was broken, original kept at " .. backup, 3)
  end
  if not ok then notify("The change is not saved: " .. tostring(err), 4) end
end

---@private
---@internal
---Re-reads the page currently open (`delta = 0`), or switches to the
---next/previous configured page (`delta = ±1`, wrapping) and reads that one
---instead. Pages come from `dashboard.groups`: the default (unnamed) page
---plus every configured group, in declaration order -- see
---`features.dashboard.init.lua`'s `on_switch_page`, which is what actually
---knows how to read a given page and is threaded through `_last_view.opts`.
---@param ctx DashboardRowContext
---@param delta integer 0 to re-scan the current page, 1/-1 to move to the next/previous
---@return nil
local function _switch_page(ctx, delta)
  local view_state = _last_view
  local pages = view_state and view_state.opts and view_state.opts.pages
  local on_switch_page = view_state and view_state.opts and view_state.opts.on_switch_page
  if not (pages and on_switch_page) then
    notify("This dashboard has no configured pages to switch between", 3)
    return
  end
  if delta ~= 0 and #pages <= 1 then
    notify("Only one dashboard page is open -- add entries to dashboard.groups for more", 3)
    return
  end
  if repo_state.bulk_verb() then
    notify(("Cannot switch pages while a bulk %s is running"):format(repo_state.bulk_verb()), 3)
    return
  end
  -- A page reload starts from a clean slate (`_pending` is reset below);
  -- a row action still running would lose its spinner and its re-read
  -- would land on a page that may not even hold its repository.
  if next(_pending) ~= nil then
    notify("Cannot switch pages while a row action is still running", 3)
    return
  end
  if _page_switching then
    notify("Already loading a page -- wait for it to finish", 3)
    return
  end

  ---@cast view_state -nil  (it has the pages)
  local current_index = view_state.opts.page_index or 1
  local new_index = ((current_index - 1 + delta) % #pages) + 1
  local page = pages[new_index]
  local view_opts = view_state.opts

  _page_switching = true
  notify(("Loading %s ..."):format(page.name or "dashboard"), 3)
  -- `on_switch_page` is a caller-supplied callback (features/dashboard/
  -- init.lua's `scan_page`) that can throw synchronously -- e.g. a
  -- malformed `dashboard.groups` entry that slipped past config
  -- validation -- before it ever invokes its own `on_done`. Without the
  -- pcall, that leaves `_page_switching` stuck `true` forever: every later
  -- `<C-l>`/`<C-h>`/`R` hits the guard above and refuses to run, for the
  -- rest of the session.
  local switch_ok, switch_err = pcall(on_switch_page, page, function(records, errors)
    vim.schedule(function()
      _page_switching = false
      _pending = {}
      _marks = {}
      _sort_index = 1
      repo_state.end_bulk()
      _discovery_order = _discovery_ranks(records)
      for i = #ctx.records, 1, -1 do
        ctx.records[i] = nil
      end
      for i, r in ipairs(records) do
        ctx.records[i] = r
      end

      local new_opts = vim.tbl_extend("force", view_opts, { page_index = new_index })
      -- The rows on screen (`ctx.records`, filled in place), not the scan's
      -- own table: a re-read or re-sort changes only those, and `reopen()`
      -- must show them, not the stale, unsorted scan.
      _last_view = { records = ctx.records, opts = new_opts, line = 1 }
      _redraw(ctx.bufnr, ctx.records)
      notify(
        ("Loaded %s: %d repositor%s"):format(
          page.name or "dashboard",
          #records,
          #records == 1 and "y" or "ies"
        ),
        3
      )
      if errors and #errors > 0 then
        notify(
          ("%d repositor%s could not be read"):format(#errors, #errors == 1 and "y" or "ies"),
          vim.log.levels.WARN
        )
      end
    end)
  end)
  if not switch_ok then
    _page_switching = false
    notify(("Failed to load %s: %s"):format(page.name or "dashboard", switch_err), 4)
  end
end

---@private
---@internal
---Re-reads the current dashboard page (`R`). Marks are cleared along with
---it, same as before: `_switch_page`'s zero-delta path always rebuilds the
---record list from a fresh scan.
---@param ctx DashboardRowContext
---@return nil
local function _rescan_all(ctx)
  _switch_page(ctx, 0)
end

---@private
---@internal
---Toggles the mark of the repository under the cursor.
---@param ctx DashboardRowContext
---@return boolean toggled  false when the cursor is on no repository
local function _toggle_mark(ctx)
  local record = _record_at_cursor(ctx.records)
  if not record then return false end
  _marks[record.path] = (not _marks[record.path]) or nil
  _redraw(ctx.bufnr, ctx.records)
  return true
end

---@private
---@internal
---`<Tab>`/`<S-Tab>`: toggle the mark, then move `step` rows, staying on the table.
---@param ctx DashboardRowContext
---@param step integer
---@return nil
local function _toggle_and_step(ctx, step)
  if not _toggle_mark(ctx) then return end
  local row = vim.api.nvim_win_get_cursor(0)[1] + step
  if ctx.records[row] then vim.api.nvim_win_set_cursor(0, { row, 0 }) end
end

---@private
---@internal
---Marks every repository a Visual selection spans.
---@param ctx DashboardRowContext
---@return nil
local function _mark_selection(ctx)
  local first, last = vim.fn.line("v"), vim.fn.line(".")
  if first > last then
    first, last = last, first
  end
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)

  local changed = _mark_rows(ctx.records, first, last, true)
  _redraw(ctx.bufnr, ctx.records)
  notify(("Marked %d repositor%s"):format(changed, changed == 1 and "y" or "ies"), 3)
end

---Forward declaration: the `?` handler is defined below `ROW_KEYMAPS` because it
---renders that very table, but is referenced from inside it.
---@type fun(): nil
local _show_keymap_help

---Row bindings, and the single source of truth for the winbar legend below —
---adding a key here makes it live *and* documents it, instead of the legend
---being a hand-maintained string that silently drifts out of date.
---@type DashboardRowKeymap[]
local ROW_KEYMAPS = {
  {
    id = "open",
    keys = { "<CR>", "<2-LeftMouse>" },
    label = "<CR> Open",
    desc = "Open README.md (or browse files) of repository under cursor",
    run = function(ctx)
      local record = _record_at_cursor(ctx.records)
      if record then _open_readme(record, ctx.before_open) end
    end,
  },
  {
    id = "mark",
    keys = { "m" },
    label = "m Mark",
    desc = "Toggle the mark on the repository under cursor (Visual: mark the selection)",
    run = function(ctx)
      _toggle_mark(ctx)
    end,
    -- Marking a run of repositories one `m` at a time is exactly the job a
    -- Visual selection over a table already does well; `V}m` beats twelve
    -- keystrokes. Visual mode is left first, because the redraw below changes
    -- the buffer under a selection that would otherwise linger over it.
    visual = _mark_selection,
  },
  {
    id = "mark_down",
    keys = { "<Tab>" },
    desc = "Toggle the mark and go down a row (Visual: mark the selection)",
    run = function(ctx)
      _toggle_and_step(ctx, 1)
    end,
    visual = _mark_selection,
  },
  {
    id = "mark_up",
    keys = { "<S-Tab>" },
    desc = "Toggle the mark and go up a row (Visual: mark the selection)",
    run = function(ctx)
      _toggle_and_step(ctx, -1)
    end,
    visual = _mark_selection,
  },
  {
    id = "mark_all",
    keys = { "M" },
    desc = "Mark every repository, or clear all marks when everything is marked",
    run = function(ctx)
      local total = #ctx.records
      local marked = #_marked_indices(ctx.records)

      -- One key for both directions: "mark all" is only ever wanted when
      -- something is still unmarked, and once everything is marked the only
      -- remaining use for the key is to undo that.
      if total > 0 and marked == total then
        _mark_rows(ctx.records, 1, total, false)
        notify("Cleared all marks", 3)
      else
        _mark_rows(ctx.records, 1, total, true)
        notify(("Marked %d repositor%s"):format(total, total == 1 and "y" or "ies"), 3)
      end
      _redraw(ctx.bufnr, ctx.records)
    end,
  },
  {
    id = "push",
    keys = { "p" },
    label = "p Push",
    desc = "Push the marked repositories, or the one under cursor when nothing is marked",
    run = function(ctx)
      _run_marked_or_row(ctx, "push", repo_actions.push)
    end,
  },
  {
    id = "pull",
    keys = { "P" },
    label = "P Pull",
    desc = "Pull the marked repositories, or the one under cursor when nothing is marked",
    run = function(ctx)
      _run_marked_or_row(ctx, "pull", repo_actions.pull)
    end,
  },
  {
    id = "fetch",
    keys = { "f" },
    label = "f Fetch",
    desc = "Fetch the marked repositories, or the one under cursor when nothing is marked",
    run = function(ctx)
      _run_marked_or_row(ctx, "fetch", repo_actions.fetch)
    end,
  },
  {
    id = "push_all",
    keys = { "gp" },
    desc = "Push the repositories ahead of their upstream, listing what cannot be pushed (marked ones only, if any)",
    run = function(ctx)
      _push_all(ctx)
    end,
  },
  {
    id = "pull_all",
    keys = { "gP" },
    desc = "Pull the repositories behind their upstream, or every one (asks; marked ones only, if any)",
    run = function(ctx)
      _pull_all(ctx)
    end,
  },
  {
    id = "fetch_all",
    keys = { "gf" },
    desc = "Fetch every repository in the dashboard, or the marked ones",
    run = function(ctx)
      _run_all(ctx, "fetch", repo_actions.fetch)
    end,
  },
  {
    id = "update_all",
    keys = { "gu" },
    desc = "Update every repository in the dashboard: fetch + ff-only pull; marked ones only, if any",
    run = function(ctx)
      _run_all(ctx, "update", repo_actions.update)
    end,
  },
  {
    id = "sync_pending",
    keys = { "gs" },
    desc = "Sync only the repositories the current status shows ahead or behind, or only pull / only push them; no fetch of the rest (marked ones only, if any)",
    run = function(ctx)
      _sync_pending(ctx)
    end,
  },
  {
    id = "sync_all",
    keys = { "gS" },
    desc = "Sync every repository in the dashboard: fetch, then pull those behind and push those ahead; diverged ones are only reported (marked ones only, if any)",
    run = function(ctx)
      _run_all(ctx, "sync", repo_actions.sync)
    end,
  },
  {
    id = "status",
    keys = { "S" },
    label = "S Status",
    desc = "Show full git status of repository under cursor",
    run = function(ctx)
      local record = _record_at_cursor(ctx.records)
      if record then _show_detail(record, ctx.bufnr) end
    end,
  },
  {
    id = "lazygit",
    keys = { "L" },
    label = "L Lazygit",
    desc = "Open lazygit for the repository under cursor",
    run = function(ctx)
      local record = _record_at_cursor(ctx.records)
      if not record then return end
      if not require("gitsuite.config").get().features.ui then
        notify("The 'ui' feature is disabled (features.ui = false)", 3)
        return
      end
      require("gitsuite.features.ui").lazygit(record.path)
    end,
  },
  {
    id = "panel",
    keys = { "c" },
    desc = "Open the status panel (stage, unstage, discard) for the repository under cursor",
    run = function(ctx)
      local record = _record_at_cursor(ctx.records)
      if not record then return end
      if not require("gitsuite.config").get().features.ui then
        notify("The 'ui' feature is disabled (features.ui = false)", 3)
        return
      end
      require("gitsuite.features.ui").panel(record.path)
    end,
  },
  {
    id = "sort",
    keys = { "s" },
    label = "s Sort",
    desc = "Cycle sort order (discovery / name / state / age)",
    run = function(ctx)
      -- A batch works down the rows in the order it started with, so a re-sort
      -- mid-batch would leave it jumping around the table. Row actions (`_pending`,
      -- by path) look their row up again once they settle and do not block a re-sort.
      if repo_state.bulk_verb() then
        notify(("Cannot re-sort while a bulk %s is running"):format(repo_state.bulk_verb()), 3)
        return
      end

      _sort_index = (_sort_index % #SORT_MODES) + 1
      local mode = SORT_MODES[_sort_index]
      _sort_records(ctx.records, mode, _discovery_order)
      _redraw(ctx.bufnr, ctx.records)
      notify("Sorted by " .. mode, 3)
    end,
  },
  {
    id = "reread",
    keys = { "r" },
    desc = "Re-read the repository under cursor",
    run = function(ctx)
      local idx = vim.api.nvim_win_get_cursor(0)[1]
      if ctx.records[idx] then _refresh_row(ctx.bufnr, ctx.records, idx) end
    end,
  },
  {
    id = "rescan",
    keys = { "R" },
    desc = "Re-scan the current dashboard page",
    run = function(ctx)
      _rescan_all(ctx)
    end,
  },
  {
    id = "next_page",
    keys = { "<C-l>", "<Right>" },
    label = "<C-l>/→ Next",
    desc = "Switch to the next configured dashboard page (dashboard.groups)",
    run = function(ctx)
      _switch_page(ctx, 1)
    end,
  },
  {
    id = "prev_page",
    keys = { "<C-h>", "<Left>" },
    label = "<C-h>/← Prev",
    desc = "Switch to the previous configured dashboard page (dashboard.groups)",
    run = function(ctx)
      _switch_page(ctx, -1)
    end,
  },
  {
    id = "add",
    keys = { "a" },
    label = "a Add",
    desc = "Add a repository or directory path to the current dashboard page",
    run = function(ctx)
      local page = _current_page()
      local key = (page and page.name) or ""
      vim.ui.input(
        { prompt = ("Add path to %s: "):format(page and page.name or "the default page") },
        function(input)
          if not input or input == "" then return end
          _tell_saved(require("gitsuite.state.dashboard_pages").add(key, input))
          _switch_page(ctx, 0)
        end
      )
    end,
  },
  {
    id = "remove",
    keys = { "x" },
    label = "x Remove",
    desc = "Remove the repository under cursor from this dashboard page (never touches disk)",
    run = function(ctx)
      local record = _record_at_cursor(ctx.records)
      if not record then return end
      local page = _current_page()
      local key = (page and page.name) or ""
      kit.confirm({
        question = ('Remove "%s" from this dashboard page? (the repository itself is untouched)'):format(
          record.name
        ),
        on_answer = function(yes)
          if not yes then return end
          _tell_saved(require("gitsuite.state.dashboard_pages").remove(key, record.path))
          _switch_page(ctx, 0)
        end,
      })
    end,
  },
  {
    id = "export",
    keys = { "E" },
    label = "E Export",
    desc = "Export a report (all, dirty, behind, ...) to the clipboard, a new buffer or a file",
    run = _export,
  },
  {
    id = "yank",
    keys = { "y" },
    desc = "Yank the path of the repository under cursor",
    run = function(ctx)
      local record = _record_at_cursor(ctx.records)
      if not record then return end
      copy.copy(record.path, function(ok, failure)
        if ok then
          notify("Yanked " .. record.path, 3)
        else
          notify("Path " .. failure, 4)
        end
      end)
    end,
  },
  {
    id = "reveal",
    keys = { "T" },
    desc = "Show the repository under cursor in filetree.nvim (when installed)",
    run = function(ctx)
      local record = _record_at_cursor(ctx.records)
      if record then _reveal_in_filetree(record, ctx.before_open) end
    end,
  },
  {
    id = "help",
    keys = { "?" },
    label = "? Keys",
    desc = "Show every key available in the dashboard",
    run = function()
      _show_keymap_help()
    end,
  },
}

---@private
---@internal
---Lists every row binding, including the ones kept out of the winbar legend to
---stop it overflowing. Generated from `ROW_KEYMAPS`, so it cannot drift.
---@return nil
_show_keymap_help = function()
  local rows, widest = {}, 1
  for _, entry in ipairs(_row_keys()) do
    local lhs = table.concat(entry.keys, ", ")
    if lhs ~= "" then
      rows[#rows + 1] = { lhs = lhs, desc = entry.desc }
      widest = math.max(widest, #lhs)
    end
  end

  local lines = { "", " Dashboard keys", "" }
  for _, row in ipairs(rows) do
    lines[#lines + 1] = ("  %-" .. widest .. "s   %s"):format(row.lhs, row.desc)
  end
  lines[#lines + 1] = ("  %-" .. widest .. "s   %s"):format(
    "q",
    "Close the dashboard (the popup: <Esc> too)"
  )
  lines[#lines + 1] = ""
  lines[#lines + 1] = " q / <Esc>  close this list"

  local width = 40
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  require("gitsuite.features.ui.keytable").mark_row(kit.viewer({
    lines = lines,
    title = "GitSuite Dashboard Keys",
    filetype = "gitsuite-help",
    width = math.min(width + 2, math.floor(vim.o.columns * 0.9)),
    height = math.min(#lines, math.floor(vim.o.lines * 0.8)),
  }))
end

_row_keys = function()
  return require("gitsuite.features.ui.keytable").resolve(
    ROW_KEYMAPS,
    "dashboard",
    require("gitsuite.config").get().dashboard.keymaps,
    { q = "closes the dashboard", ["<Esc>"] = "closes the popup" }
  )
end

---Separator between two legend entries, and its width in display cells.
local LEGEND_SEP_W = 5

---The legend entry of `q` in a split or buffer dashboard.
local QUIT_LABEL = "q Close"

---Builds the key legend from `ROW_KEYMAPS`, so it can never list a key that
---isn't actually bound, as `{ text, hl_group }` chunks: the popup draws them as
---its border's `footer`, a split or buffer window as its `statusline` (see
---`_legend` below). The winbar holds the column header instead (`M.header`).
---
---Fitted to `width` rather than emitted whole: a statusline longer than the
---window is truncated by Neovim itself, which cuts it *from the left* and marks
---the cut with a bare `<` — so the overflow silently ate `<CR> README` and
---`m Mark`, the two entries most worth showing. Entries are therefore dropped
---from the right until the line fits, except the last one (`? Keys`), which is
---pinned because it is how everything dropped here is still reachable, and
---`q Close` before it where `q` is the dashboard's own (`quit`).
---@param width integer Window width in display cells
---@param quit? boolean Name `q` as well (a split or buffer dashboard)
---@return { [1]: string, [2]: string }[] chunks
---@return integer used Display width of the chunks
_legend_chunks = function(width, quit)
  local labels = {}
  for _, entry in ipairs(_row_keys()) do
    if entry.label then labels[#labels + 1] = entry.label end
  end
  if #labels == 0 then return {}, 0 end

  local pinned = { table.remove(labels) }
  local used = vim.fn.strdisplaywidth(pinned[1])
  if quit then
    table.insert(pinned, 1, QUIT_LABEL)
    used = used + vim.fn.strdisplaywidth(QUIT_LABEL) + LEGEND_SEP_W
  end
  local budget = math.max(width, 0) - 4 -- a two-cell margin on either side

  local kept = {}
  for _, label in ipairs(labels) do
    local cost = vim.fn.strdisplaywidth(label) + LEGEND_SEP_W
    if used + cost > budget then break end
    kept[#kept + 1] = label
    used = used + cost
  end
  vim.list_extend(kept, pinned)

  local chunks = {}
  for i, label in ipairs(kept) do
    local key, text = label:match("^(%S+)%s+(.*)$")
    if i > 1 then chunks[#chunks + 1] = { "  │  ", HL.muted } end
    chunks[#chunks + 1] = { key, HL.pending }
    chunks[#chunks + 1] = { " " .. text, HL.muted }
  end
  return chunks, used
end

---@private
---@internal
---The legend as a `statusline` string (`%#Group#` items), centred, so the gap
---before the first entry and the gap after the last one match.
---@param width integer Window width in display cells
---@param quit boolean `q` is the dashboard's own there
---@return string
local function _legend(width, quit)
  local chunks, used = _legend_chunks(width, quit)
  if #chunks == 0 then return "" end
  local parts = {}
  for _, c in ipairs(chunks) do
    parts[#parts + 1] = ("%%#%s#%s"):format(c[2], (c[1]:gsub("%%", "%%%%")))
  end
  local lead = math.max(2, math.floor((width - used) / 2))
  return (" "):rep(lead) .. table.concat(parts)
end

---The key legend for the window Neovim is currently drawing: the `statusline`
---of a split or buffer dashboard (a popup carries it in its border's footer
---instead, see `_resize_float`).
---
---Public only because the `statusline` option has to name something callable
---from Vimscript: it is set to a `%!` expression rather than to a fixed string,
---so the legend re-fits itself when the window is resized instead of being
---frozen at the width the dashboard happened to open with. Shown wherever
---Neovim draws this window's statusline: with `laststatus=3` only while the
---dashboard is the current window, with `laststatus=0` never (`?` lists every
---key either way).
---@return string
function M.legend()
  local win = vim.g.statusline_winid
  if not (win and vim.api.nvim_win_is_valid(win)) then win = vim.api.nvim_get_current_win() end
  local buf = vim.api.nvim_win_get_buf(win)
  return _legend(vim.api.nvim_win_get_width(win), vim.b[buf].gitsuite_dashboard_quit == true)
end

---The `statusline` value installed on split and buffer dashboard windows.
local LEGEND_BAR = "%!v:lua.require'gitsuite.features.dashboard.view'.legend()"

---@private
---@internal
---The column header as the winbar of `win` shows it: `header` scrolled
---sideways by the window's `leftcol` and indented by its `textoff` (number and
---sign columns), so every heading stays over its own column, and cut to the
---window's width — a winbar longer than the window is cut by Neovim *from the
---left*, behind a `<`, which would shift every heading off its column.
---@param header string The header line `M.render` returned
---@param win integer
---@return string
local function _header_bar(header, win)
  local info = vim.fn.getwininfo(win)[1]
  local textoff = info and info.textoff or 0
  local leftcol = vim.api.nvim_win_call(win, function()
    return vim.fn.winsaveview().leftcol
  end)
  local room = math.max(vim.api.nvim_win_get_width(win) - textoff, 0)
  -- Display cells, not bytes: the headings are ASCII today, but a cut through
  -- a multibyte character would draw garbage.
  local shown = vim.fn.strcharpart(header, leftcol, room)
  return (" "):rep(textoff) .. ("%%#%s#"):format(HL.header) .. shown:gsub("%%", "%%%%")
end

---@private
---@internal
---Gives a split or buffer dashboard its legend back when something else wrote
---the window's `statusline`: a statusline plugin that sets the option window by
---window (on `WinEnter`, on a timer, ...) also writes this window's. Noticed
---while the winbar is drawn, which Neovim does along with the statusline, so no
---event has to be guessed; written on a later tick, since a draw must not
---change options. Every other window keeps what the plugin gave it. A popup is
---left alone, its legend is the border's footer.
---@param win integer
---@return nil
local function _keep_legend(win)
  if vim.wo[win].statusline == LEGEND_BAR then return end
  if vim.api.nvim_win_get_config(win).relative ~= "" then return end
  local buf = vim.api.nvim_win_get_buf(win)
  vim.schedule(function()
    if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then return end
    vim.api.nvim_set_option_value("statusline", LEGEND_BAR, { win = win })
  end)
end

---The column header for the window Neovim is currently drawing — the `winbar`
---of every interactive dashboard window. A buffer line would scroll away with
---the rows; the winbar stays at the top of the window.
---
---Public only because the `winbar` option has to name something callable from
---Vimscript (see `M.legend`). The header itself comes from the buffer (written
---by `_set_table` on every redraw), so `s`, `R` and a column that appears or
---disappears are picked up on the next redraw without anything else to update.
---@return string
function M.header()
  local win = vim.g.statusline_winid
  if not (win and vim.api.nvim_win_is_valid(win)) then win = vim.api.nvim_get_current_win() end
  local header = vim.b[vim.api.nvim_win_get_buf(win)].gitsuite_dashboard_header
  if type(header) ~= "string" then return "" end
  _keep_legend(win)
  return _header_bar(header, win)
end

---The `winbar` value installed on every interactive dashboard window.
local WINBAR = "%!v:lua.require'gitsuite.features.dashboard.view'.header()"

-- ── Context menu (<RightMouse>) ──────────────────────────────────────────
-- Right-click opens a menu built entirely from `ROW_KEYMAPS` itself (via
-- `_keymap_entry` below): every item calls the exact same `entry.run(ctx)`
-- a key already does, so there is no second implementation of fetch/pull/
-- push/mark/open/... to keep in sync with the keys. "Owns its buffer" shape
-- (see `lib.nvim.contextmenu`'s README) -- this lives beside the keymaps it
-- mirrors rather than in `gitsuite.integrations.menu` (a "contributes only"
-- module for OTHER plugins' buffers), the same split filetree.nvim draws
-- between its own `features/ui/context_menu` and `integrations/menu.lua`.

---@private
---@internal
---Finds the entry of the action `id`, with the keys it has now. A lookup rather than a
---positional index into `ROW_KEYMAPS`, so reordering that table can never
---silently point a menu item at the wrong action.
---@param id string
---@return DashboardRowKeymap
local function _keymap_entry(id)
  for _, entry in ipairs(_row_keys()) do
    if entry.id == id then
      return entry --[[@as DashboardRowKeymap]]
    end
  end
  error("gitsuite dashboard context menu: no ROW_KEYMAPS entry for " .. id, 2)
end

---@private
---@internal
---One repository's lock/bulk-phase state, as a short phrase for a menu
---item's `rtxt` -- nil when nothing is holding it. Reads the exact same
---state `M.render`'s STATE column already shows (`repo_state.phase`/
---`.holder`), not a second "is this busy" policy: `repo_state.acquire` is
---still the one place that actually decides and refuses, reached the normal
---way once the item itself is clicked (`_run_row_action`).
---@param path string
---@return string|nil
local function _busy_reason(path)
  local phase = repo_state.phase(path)
  if phase == "pending" then return ("%s queued"):format(repo_state.bulk_verb()) end
  if phase == "fetching" then return ("%s running"):format(repo_state.bulk_verb()) end
  local holder = repo_state.holder(path)
  if holder then return holder .. " running" end
  return nil
end

---@private
---@internal
---The menu's items: with repositories marked, the bulk-capable actions
---(push/pull/fetch already switch to the marked set on their own -- see
---`_run_marked_or_row`) under a heading naming the count; otherwise the
---single-row actions for the repository under the cursor (moved there by
---`_dashboard_context_menu` below), headed by its name. The whole-dashboard
---group (same as the `g`-prefixed keys: the marked ones, if any) is always offered.
---@param ctx DashboardRowContext
---@return Lib.ContextMenu.Item[]
local function _context_menu_items(ctx)
  local out = {}

  ---@param id string
  ---@return fun(): nil
  local function call(id)
    local entry = _keymap_entry(id)
    return function()
      entry.run(ctx)
    end
  end

  --- The key the menu names beside an item: the configured one, none when off.
  ---@param id string
  ---@return string|nil
  local function key(id)
    return _keymap_entry(id).keys[1]
  end

  local marked = _marked_indices(ctx.records)
  if #marked > 0 then
    contextmenu.group(
      out,
      contextmenu.heading(("%d marked repositor%s"):format(#marked, #marked == 1 and "y" or "ies")),
      contextmenu.entry(true, "Push", call("push"), key("push")),
      contextmenu.entry(true, "Pull", call("pull"), key("pull")),
      contextmenu.entry(true, "Fetch", call("fetch"), key("fetch")),
      -- Not `call("M")`: that key marks every row as long as one is unmarked.
      contextmenu.entry(true, "Clear marks", function()
        _mark_rows(ctx.records, 1, #ctx.records, false)
        notify("Cleared all marks", 3)
        _redraw(ctx.bufnr, ctx.records)
      end)
    )
  else
    local record = _record_at_cursor(ctx.records)
    if record then
      local busy = _busy_reason(record.path)
      local busy_opts = busy and { hl = HL.muted } or nil
      contextmenu.group(
        out,
        contextmenu.heading(record.name),
        contextmenu.entry(true, "Open", call("open"), key("open")),
        -- Soft dependency: left out entirely without filetree.nvim.
        contextmenu.entry(
          _filetree_adapter() ~= nil,
          "Show in Filetree",
          call("reveal"),
          key("reveal")
        ),
        contextmenu.entry(true, "Push", call("push"), busy or key("push"), busy_opts),
        contextmenu.entry(true, "Pull", call("pull"), busy or key("pull"), busy_opts),
        contextmenu.entry(true, "Fetch", call("fetch"), busy or key("fetch"), busy_opts),
        contextmenu.entry(true, "Status", call("status"), key("status")),
        contextmenu.entry(true, "Lazygit", call("lazygit"), key("lazygit")),
        contextmenu.entry(true, "Re-read", call("reread"), key("reread")),
        contextmenu.entry(
          true,
          _marks[record.path] and "Unmark" or "Mark",
          call("mark"),
          key("mark")
        ),
        contextmenu.entry(true, "Yank path", call("yank"), key("yank")),
        contextmenu.entry(true, "Remove from page", call("remove"), key("remove"))
      )
    end
  end

  -- The `g` keys keep to the marked repositories, and their entries say so.
  local all = #marked == 0
  local any = #ctx.records > 0
  contextmenu.group(
    out,
    contextmenu.heading(all and "Whole dashboard" or "g keys: marked only"),
    contextmenu.entry(
      any,
      all and "Fetch all" or "Fetch marked",
      call("fetch_all"),
      key("fetch_all")
    ),
    contextmenu.entry(
      any,
      all and "Pull all…" or "Pull marked…",
      call("pull_all"),
      key("pull_all")
    ),
    contextmenu.entry(any, all and "Push all" or "Push marked", call("push_all"), key("push_all")),
    contextmenu.entry(
      any,
      all and "Update all" or "Update marked",
      call("update_all"),
      key("update_all")
    ),
    contextmenu.entry(
      any,
      all and "Sync pending" or "Sync pending marked",
      call("sync_pending"),
      key("sync_pending")
    ),
    contextmenu.entry(any, all and "Sync all" or "Sync marked", call("sync_all"), key("sync_all")),
    all and contextmenu.entry(any, "Export…", call("export"), key("export")) or nil
  )
  if not all then
    contextmenu.group(
      out,
      contextmenu.heading("Whole dashboard"),
      contextmenu.entry(any, "Export…", call("export"), key("export"))
    )
  end

  return out
end

---@private
---@internal
---Whether the current mode is some flavor of Visual (`v`/`V`/CTRL-V) -- the
---mode `<RightMouse>` fires in when a selection was left open by a previous
---drag/`m` and nothing has closed it since (the same condition `m`'s own
---Visual-mode handler is implicitly bound on, by mode `"x"`).
---@return boolean
local function _in_visual_mode()
  return vim.fn.mode():match("^[vV\22]") ~= nil
end

---@private
---@internal
---`get_items` for `contextmenu.bind_buffer`, called synchronously on
---`<RightMouse>`.
---
---A Visual selection is converted to marks first -- the exact same step
---`m`'s own Visual-mode handler takes (`_mark_rows`), so a selection and
---marks are one input to the items below, not two that could disagree.
---Otherwise the cursor moves to the row under the mouse pointer: every item
---`_context_menu_items` returns is borrowed from `ROW_KEYMAPS`, which acts
---on "the row under the cursor", so this is what makes that end up being
---the row the user actually pointed at rather than wherever the cursor was
---left standing.
---@param ctx DashboardRowContext
---@return Lib.ContextMenu.Item[]
local function _dashboard_context_menu(ctx)
  if _in_visual_mode() then
    local first, last = vim.fn.line("v"), vim.fn.line(".")
    if first > last then
      first, last = last, first
    end
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("<Esc>", true, false, true), "n", false)
    local changed = _mark_rows(ctx.records, first, last, true)
    _redraw(ctx.bufnr, ctx.records)
    if changed > 0 then
      notify(("Marked %d repositor%s"):format(changed, changed == 1 and "y" or "ies"), 3)
    end
  else
    local ok, pos = pcall(vim.fn.getmousepos)
    if ok and type(pos) == "table" and pos.winid == vim.api.nvim_get_current_win() then
      if ctx.records[pos.line] then
        pcall(vim.api.nvim_win_set_cursor, pos.winid, { pos.line, 0 })
      end
    end
  end

  return _context_menu_items(ctx)
end

---@private
---@internal
---Wires every binding in `ROW_KEYMAPS` onto a dashboard buffer, all acting on the
---repository row under the cursor. Safe to call repeatedly on a reused buffer —
---later calls just overwrite the mappings with closures over the current `records`.
---@param bufnr integer
---@param records RepoDashboardRecord[]
---@param before_open? fun(): nil Passed through to `_open_readme`
---@return nil
local function _attach_row_keymaps(bufnr, records, before_open)
  local ctx = { bufnr = bufnr, records = records, before_open = before_open }
  local mo = { buffer = bufnr, nowait = true }
  _view = { bufnr = bufnr, records = records }

  if require("gitsuite.config").get().dashboard.context_menu then
    contextmenu.bind_buffer(bufnr, function()
      return _dashboard_context_menu(ctx)
    end, { desc = "GitSuite dashboard: right-click context menu" })
  end

  for _, entry in ipairs(_row_keys()) do
    for _, lhs in ipairs(entry.keys) do
      map("n", lhs, function()
        entry.run(ctx)
      end, mo, entry.desc)
      if entry.visual then
        map("x", lhs, function()
          entry.visual(ctx)
        end, mo, entry.desc)
      end
    end
  end
end

---The live-scan popup `M.live_begin` opens, kept so `M.live_discover`/
---`M.live_record` can keep filling it and `show_popup` can hand its window
---over to the finished table instead of opening a second one on top of it.
---`nil` while no scan is live.
---@type { surf: Lib.UI.Kit.Surface, order: string[], rows: table<string, RepoDashboardRecord> }|nil
local _live

---@private
---@internal
---The placeholder a not-yet-read repository is shown as. Its name is already
---known from the path alone (directory discovery, not a git call); every
---other column is unknown, which is what `unscanned` tells `_sync_cell` (so
---it reads blank rather than the misleading "no upstream") and `M.render`'s
---own highlight pick (so it reads muted rather than whatever `HL[r.state]`
---would otherwise resolve to).
---@param path string
---@return RepoDashboardRecord
local function _placeholder_record(path)
  return {
    name = repo_name(path),
    path = path,
    branch = "",
    ahead = 0,
    behind = 0,
    has_upstream = false,
    dirty = 0,
    state = "scanning",
    last_commit = nil,
    unscanned = true,
  }
end

---@private
---@internal
---Re-renders `_live`'s rows, in discovery order, into its popup -- resizing
---it to fit every time, since a row's rendered width (a branch name, a sync
---count) is only known once that repository's own read comes back, unlike
---the row count itself (already fixed at `M.live_discover`). A no-op once
---the popup is gone (the user closed it mid-scan -- the scan itself is not
---cancelled by this, it simply has nowhere left to report into, and the final
---table is not shown either: see `show_popup`).
---@return nil
local function _live_redraw()
  if not (_live and _live.surf:is_valid()) then return end
  local records = {}
  for _, path in ipairs(_live.order) do
    records[#records + 1] = _live.rows[path]
  end
  local lines, hls = M.render(records)
  _resize_float(_live.surf.winid, lines)
  _set_table(_live.surf.bufnr, lines, hls)
  local done = 0
  for _, r in ipairs(records) do
    if not r.unscanned then done = done + 1 end
  end
  _live.surf:set_title(("GitSuite Dashboard — scanning %d/%d"):format(done, #records))
end

---@private
---@internal
---Fits the popup to the editor again whenever the editor's size changes: the
---window kept the width and place it was opened with, so a narrower editor cut
---its right side off, the end of the key legend included. Installed by every
---popup that opens; gone with the popup.
---@param winid integer
---@return nil
local function _refit_on_resize(winid)
  local group = vim.api.nvim_create_augroup("GitSuiteDashboardResize", { clear = true })
  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    desc = "GitSuite dashboard: fit the popup to the editor",
    callback = function()
      if not vim.api.nvim_win_is_valid(winid) then return true end
      if _live and _live.surf:is_valid() then
        _live_redraw()
      elseif _view and vim.api.nvim_win_get_buf(winid) == _view.bufnr then
        _draw(_view.bufnr, _view.records)
      end
    end,
  })
end

---@private
---@internal
---Binds every dashboard key on the live popup to a notice that the page is
---still being read. The row keymaps only arrive with the finished table
---(`show_popup` overwrites these with `_attach_row_keymaps`); without this,
---`P`, `p`, `x`, ... fell through to Vim's own put/delete on the read-only
---buffer and raised "E21: Cannot make changes, 'modifiable' is off". `?` keeps
---working: the key help needs no rows.
---@param bufnr integer
---@return nil
local function _attach_loading_keymaps(bufnr)
  local mo = { buffer = bufnr, nowait = true }
  for _, entry in ipairs(_row_keys()) do
    if entry.id ~= "help" then
      local function refuse()
        notify(
          ("Dashboard is still loading -- %s is available once the scan is through"):format(
            entry.keys[1]
          ),
          3
        )
      end
      for _, lhs in ipairs(entry.keys) do
        map("n", lhs, refuse, mo, entry.desc)
        if entry.visual then map("x", lhs, refuse, mo, entry.desc) end
      end
    else
      for _, lhs in ipairs(entry.keys) do
        map("n", lhs, function()
          entry.run({ bufnr = bufnr, records = {} })
        end, mo, entry.desc)
      end
    end
  end
end

---Opens the live popup immediately, before anything about the scan it is
---about to show is known yet -- `:Git dashboard` used to read every
---repository before opening any window at all, which on a directory of a
---few dozen clones was a noticeable wait staring at nothing. A no-op (and
---`false`) for every output mode but "popup": `show_buffer`/`show_split`
---already reuse their window/buffer across calls, so the wait this closes
---was never theirs to begin with.
---@param mode GitSuiteDashboardOutputMode
---@return boolean started
---@return Lib.UI.Kit.Surface|nil surf The popup: hand it to `M.show` as `live_surf`
function M.live_begin(mode)
  if mode ~= "popup" then return false end
  local surf = kit.surface.open({
    lines = { "Scanning repositories ..." },
    title = "GitSuite Dashboard",
    filetype = "gitsuite-dashboard",
    nice_quit = true,
    enter = true,
    focusable = true,
    height = 2,
    wo = { wrap = false, cursorline = true, winbar = WINBAR },
  })
  if not surf then return false end
  _live = { surf = surf, order = {}, rows = {} }
  _refit_on_resize(surf.winid)
  _attach_loading_keymaps(surf.bufnr)
  return true, surf
end

---Replaces the placeholder line with one row per repository -- called once,
---synchronously, as soon as the full repository list is known, before any of
---their statuses are read. The row count is fixed from here on (every name
---is already known from its path); the window's width still grows and
---shrinks as branches and sync counts come in -- see `_live_redraw`.
---@param paths string[]
---@return nil
function M.live_discover(paths)
  if not (_live and _live.surf:is_valid()) then return end
  _live.order = paths
  for _, path in ipairs(paths) do
    _live.rows[path] = _placeholder_record(path)
  end
  _live_redraw()
end

---Fills in one repository's row once its status read settles -- called once
---per repository, in whatever order the reads happen to finish.
---@param path string
---@param record RepoDashboardRecord|nil
---@param _err string|nil Unused: the per-repository failure is also collected into `M.scan`'s own `errors` list, which `features.dashboard.init` already reports.
---@return nil
function M.live_record(path, record, _err)
  if not (_live and _live.surf:is_valid()) then return end
  if record then
    _live.rows[path] = record
  else
    local r = _placeholder_record(path)
    r.state, r.unscanned = "error", false
    _live.rows[path] = r
  end
  _live_redraw()
end

---Tears the live popup down without handing it to `show_popup` -- the scan
---came back with nothing to show at all (an inaccessible directory, an empty
---one), so `features.dashboard.init` reports that by notification instead,
---exactly as it did before the live popup existed.
---@param surf? Lib.UI.Kit.Surface The popup of `M.live_begin`, the one of a later dashboard stays open (default: the one shown now)
---@return nil
function M.live_abort(surf)
  surf = surf or (_live and _live.surf)
  if surf and surf:is_valid() then surf:close() end
  if _live and _live.surf == surf then _live = nil end
end

---@private
---@internal
---Opens the dashboard in a scrollable floating window (default output).
---Reuses `M.live_begin`'s window in place when a live scan opened one for
---this same `:Git dashboard` invocation, rather than opening a second
---floating window on top of it. `live_surf` is the popup this scan reported
---into: closed by the user meanwhile, the table does not come back by itself.
---@param lines string[]
---@param hls DashboardHighlight[]
---@param records RepoDashboardRecord[]
---@param live_surf Lib.UI.Kit.Surface|nil
---@return integer|nil winid The dashboard's window, nil when nothing is shown
local function show_popup(lines, hls, records, live_surf)
  if live_surf and not live_surf:is_valid() then
    if _live and _live.surf == live_surf then _live = nil end
    return nil
  end
  if _live and _live.surf:is_valid() then
    local surf = _live.surf
    _live = nil
    local title = M.summary(records)
    _resize_float(surf.winid, lines, title)
    _set_table(surf.bufnr, lines, hls)
    surf:set_title(title)
    _attach_row_keymaps(surf.bufnr, records, function()
      surf:close()
    end)
    return surf.winid
  end
  _live = nil

  local title = M.summary(records)
  local surf = kit.surface.open({
    lines = lines,
    title = title,
    filetype = "gitsuite-dashboard",
    nice_quit = true,
    enter = true,
    focusable = true,
    -- The header line moves into the winbar, so the rows plus the winbar are
    -- exactly `#lines` high (make_scratch still clamps this to the editor).
    height = #lines,
    wo = { wrap = false, cursorline = true, winbar = WINBAR },
  })
  if not surf then return nil end
  _refit_on_resize(surf.winid)
  -- `make_scratch` sizes by the lines alone; a title wider than them (a long
  -- page name, a running batch's "fetch 1/6") would open cut off.
  _resize_float(surf.winid, lines, title)
  _set_table(surf.bufnr, lines, hls)
  _attach_row_keymaps(surf.bufnr, records, function()
    surf:close()
  end)
  return surf.winid
end

---@private
---@internal
---`q` in a split or buffer dashboard: takes the dashboard off the screen, as it
---does in the popup. A split opened for the dashboard is closed. The window of
---`--out=buffer`, and a split that is the last window of its tab page, stays
---and shows what it showed before (or an empty buffer): `q` closes no window of
---the user's and never Neovim. What runs meanwhile ends as with the popup: fetch
---on open stops when the buffer leaves its window (`_watch_close_for`), a batch
---goes on.
---@return nil
local function _quit_window()
  local win = vim.api.nvim_get_current_win()
  if vim.w[win].gitsuite_dashboard_split then
    local others = vim.tbl_filter(function(w)
      return w ~= win and vim.api.nvim_win_get_config(w).relative == ""
    end, vim.api.nvim_tabpage_list_wins(0))
    if #others > 0 then
      vim.api.nvim_win_close(win, false)
      return
    end
    vim.w[win].gitsuite_dashboard_split = nil -- the user's window from here on
  end
  local here = vim.api.nvim_win_get_buf(win)
  for _, buf in ipairs({ vim.w[win].gitsuite_dashboard_before or -1, vim.fn.bufnr("#") }) do
    if buf > 0 and buf ~= here and vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_win_set_buf(win, buf)
      return
    end
  end
  vim.cmd("enew")
end

---What `q` says in `:map`, and how a mapping is known as this one.
local QUIT_DESC = "Dashboard: close"

---@private
---@internal
---Binds `q` on a split or buffer dashboard (the popup brings its own). A `q` the
---user bound to this buffer, say in a `FileType` autocommand, is theirs and
---stays; the legend then does not promise ours.
---@param bufnr integer
---@return nil
local function _attach_quit(bufnr)
  for _, m in ipairs(vim.api.nvim_buf_get_keymap(bufnr, "n")) do
    if m.lhs == "q" and m.desc ~= QUIT_DESC then
      vim.b[bufnr].gitsuite_dashboard_quit = false
      return
    end
  end
  map("n", "q", _quit_window, { buffer = bufnr, nowait = true }, QUIT_DESC)
  vim.b[bufnr].gitsuite_dashboard_quit = true
end

---@private
---@internal
---Replaces the buffer of `win` with the (reused) dashboard buffer. The scan may
---have taken a while: `win` is the window `:Git dashboard` was asked in, which
---need not be the current one any more.
---@param lines string[]
---@param hls DashboardHighlight[]
---@param records RepoDashboardRecord[]
---@param win integer
---@return integer winid The dashboard's window
local function show_buffer(lines, hls, records, win)
  local bufnr = vim.fn.bufnr(SCRATCH_NAME)
  if bufnr == -1 or not vim.api.nvim_buf_is_valid(bufnr) then
    bufnr = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(bufnr, SCRATCH_NAME)
    vim.bo[bufnr].buftype = "nofile"
    vim.bo[bufnr].bufhidden = "hide"
    vim.bo[bufnr].swapfile = false
    vim.bo[bufnr].filetype = "gitsuite-dashboard"
  end

  _set_table(bufnr, lines, hls)
  vim.bo[bufnr].modifiable = false
  local before = vim.api.nvim_win_get_buf(win)
  if before ~= bufnr then
    vim.w[win].gitsuite_dashboard_before = before
    vim.w[win].gitsuite_dashboard_split = nil
  end
  vim.api.nvim_win_set_buf(win, bufnr)
  vim.api.nvim_set_option_value("winbar", WINBAR, { win = win })
  vim.api.nvim_set_option_value("statusline", LEGEND_BAR, { win = win })
  _attach_row_keymaps(bufnr, records)
  _attach_quit(bufnr)
  return win
end

---@private
---@internal
---Opens (or reuses) a split showing the dashboard buffer, beside `win`. Someone
---who left `win` while the scan ran keeps the focus where it is now.
---@param lines string[]
---@param hls DashboardHighlight[]
---@param vertical boolean
---@param records RepoDashboardRecord[]
---@param win integer The window `:Git dashboard` was asked in
---@return integer winid The dashboard's window
local function show_split(lines, hls, vertical, records, win)
  local windows = #vim.api.nvim_list_wins()
  local bufnr, winid
  local function open()
    bufnr, winid = open_named_scratch(SCRATCH_NAME, lines, {
      filetype = "gitsuite-dashboard",
      split = vertical and "right" or "below",
    })
  end
  if win == vim.api.nvim_get_current_win() then
    open()
  else
    vim.api.nvim_win_call(win, open)
  end
  -- A window that already showed the dashboard is taken over as it is.
  if #vim.api.nvim_list_wins() > windows then vim.w[winid].gitsuite_dashboard_split = true end
  _set_table(bufnr, lines, hls)
  vim.bo[bufnr].modifiable = false -- like the popup and the buffer: `i` or `dd` change nothing
  vim.api.nvim_set_option_value("winbar", WINBAR, { win = winid })
  vim.api.nvim_set_option_value("statusline", LEGEND_BAR, { win = winid })
  _attach_row_keymaps(bufnr, records)
  _attach_quit(bufnr)
  return winid
end

---@private
---@internal
---Copies the raw dashboard table to the system clipboard without waiting for the clipboard tool: the
---message comes once the copy is done, on a later tick.
---@param lines string[]
---@return nil
local function show_clipboard(lines)
  copy_to_clipboard(table.concat(lines, "\n"), function(ok, err)
    if ok then
      notify("Dashboard copied to clipboard", 2)
    else
      notify("Failed to copy to the clipboard: " .. copy.reason(err), 4)
    end
  end)
end

---@private
---@internal
---Writes the raw dashboard table to a file (custom path, or a default under stdpath("cache")). A custom
---path that is already there is replaced only after a question, or with `force`.
---@param lines string[]
---@param path string|nil expanded already (the `PATH` type of `--to`)
---@param force boolean|nil
---@return nil
local function show_path(lines, path, force)
  local custom = path ~= nil and path ~= ""
  -- The question comes when the scan is through, not at the user's key press.
  _write_file(custom and path or DEFAULT_PATH_OUT, lines, {
    force = force or not custom,
    how = "use :Git! dashboard ...",
    unprompted = true,
  })
end

---How many fetches in a row may fail, with none through, before fetch on open
---stops: one is a broken remote, three with nothing through is no network.
local FETCH_ON_OPEN_STOP_AFTER = 3

---Fetches at once while the scan still feeds the queue: the scan itself runs up to
---sixteen status reads (one git process each) at the same time, and a fetch is a git plus its
---transport. Once the scan is through, `dashboard.fetch_jobs` as for `gf`.
local FETCH_ON_OPEN_WHILE_SCANNING = 1

---Cancels `feeder` once the dashboard is closed (its window left or its buffer
---wiped): fetch on open belongs to the table it fills, so nothing further is
---started and no result popup follows. Fetches already running end by themselves.
---@private
---@param feeder GitSuiteBulkFeeder
---@return nil
local function _watch_close_for(feeder)
  local group = vim.api.nvim_create_augroup("GitSuiteDashboardFetchOnOpen", { clear = true })
  vim.api.nvim_create_autocmd({ "BufWinLeave", "BufWipeout" }, {
    group = group,
    callback = function(args)
      if vim.bo[args.buf].filetype ~= "gitsuite-dashboard" then return end
      pcall(feeder.cancel)
      pcall(vim.api.nvim_del_augroup_by_name, "GitSuiteDashboardFetchOnOpen")
    end,
  })
end

---Starts fetch on open (`dashboard.fetch_on_open`): an open fetch queue the scan
---feeds, one repository at a time as its row is read, so fetching starts while
---the rest of the page is still being read instead of after a separate `gf`.
---One at a time while the scan runs (it has its own eight reads going), then at
---most `dashboard.fetch_jobs` at once, like `gf`; every fetched row is
---read again and redrawn by itself -- in the live popup while the scan runs,
---in the finished dashboard after it (and `M.show`'s `reread_since` puts a row
---fetched before the table was shown back into it).
---
---Not started while a batch or a page load runs: a dashboard opened again
---during its own fetch on open shows that one, and does not queue a second.
---Stops early when the first few fetches all fail (no network), says so once.
---@return GitSuiteBulkFeeder|nil feeder `push` each scanned repository, `close` once the scan is through; nil when nothing was started
---@return GitSuitePrecheck|nil precheck With `dashboard.fetch_precheck`: `start` it with the page's paths as soon as they are known (the scan's `on_discover`)
function M.fetch_pipeline()
  if repo_state.bulk_verb() or _page_switching then return nil end
  local cfg = require("gitsuite.config").get().dashboard
  local pc = _new_precheck("fetch")
  local fetch = worktrees.share_fetch(repo_actions.fetch)
  local feeder = bulk.run({
    verb = "fetch",
    targets = {},
    open = true,
    stop_after_failures = FETCH_ON_OPEN_STOP_AFTER,
    action = pc and pc:wrap_action(fetch) or fetch,
    limit = cfg.fetch_jobs,
    open_limit = math.min(FETCH_ON_OPEN_WHILE_SCANNING, cfg.fetch_jobs),
    reread = pc and pc:wrap_reread(dashboard_one) or dashboard_one,
    on_reread = function(new_record)
      if not new_record then return end
      _store_record(_view and _view.records or {}, new_record)
      if _live and _live.rows[new_record.path] then _live.rows[new_record.path] = new_record end
    end,
    redraw = function()
      if _live then
        _live_redraw()
      elseif _view then
        _draw(_view.bufnr, _view.records)
      end
    end,
    handle = progress.create("fetch on open", 0),
    on_finish = function(results, ended)
      -- The dashboard was closed meanwhile: a result popup would come out of nowhere.
      if ended.abandoned or #results == 0 then return end
      local message, any_failed = bulk_report.format("fetch", results, #results, ended.elapsed_ms)
      local extra = pc and pc:summary(#results)
      if extra then message = message .. "\n\n" .. extra end
      if ended.stopped then
        notify(
          ("fetch on open stopped: the first %d fetches failed (no network?)\n\n%s"):format(
            #results,
            message
          ),
          vim.log.levels.WARN
        )
      elseif any_failed then
        notify(message, vim.log.levels.WARN)
      else
        notify_success(message)
      end
    end,
  })
  if feeder then _watch_close_for(feeder) end
  return feeder, feeder and pc or nil
end

---Marks the start of a scan: hand the value to `M.show` as `reread_since`, and
---every row re-read after this point (a batch's or a row action's, landing
---while the scan runs) replaces what the scan read of that repository.
---@return integer mark
function M.reread_mark()
  return _reread_seq
end

---Renders `records` and displays them via the requested output backend.
---@param records RepoDashboardRecord[]
---@param opts? { output?: GitSuiteDashboardOutputMode, path?: string, dir?: string, pages?: table[], page_index?: integer, on_switch_page?: fun(page: table, on_done: fun(records: RepoDashboardRecord[], errors: string[])), reread_since?: integer, force?: boolean, win?: integer, live_surf?: Lib.UI.Kit.Surface } `force`: replace an existing `path` without asking. `win`: the window the dashboard was asked in (default: the current one), `live_surf`: the popup of `M.live_begin`; nothing is shown when the one the output needs is gone
---@return nil
function M.show(records, opts)
  opts = opts or {}
  local mode = opts.output or "popup"
  local force = opts.force
  local win, live_surf = opts.win or vim.api.nvim_get_current_win(), opts.live_surf
  -- Said for this one call: `reopen()` replays the remembered opts.
  if force or opts.win or live_surf then
    opts = vim.tbl_extend("force", opts, { force = false })
    opts.win, opts.live_surf = nil, nil
  end

  -- Only reset the sort cycle for a genuinely new scan, so `reopen()` (which
  -- replays the cached records) doesn't silently undo the user's chosen order.
  if records ~= (_last_view or {}).records then
    -- A row re-read after the scan began is at least as new as what the scan
    -- read of it -- and newer when the scan got there before a still running
    -- batch's action on it landed.
    if opts.reread_since then
      for i, r in ipairs(records) do
        local hit = _rereads[r.path]
        if hit and hit.seq > opts.reread_since then records[i] = hit.record end
      end
    end
    _discovery_order = _discovery_ranks(records)
    _sort_index = 1
  end
  _last_view = { records = records, opts = opts, line = (_last_view or {}).line or 1 }
  local lines, hls = M.render(records)

  -- The dashboard's window: nil for "clipboard"/"path", which open none, and
  -- when the window it belongs in was closed while the repositories were read.
  ---@type integer|nil
  local shown
  local there = vim.api.nvim_win_is_valid(win)

  if mode == "popup" then
    shown = show_popup(lines, hls, records, live_surf)
  elseif mode == "buffer" then
    shown = there and show_buffer(lines, hls, records, win) or nil
  elseif mode == "split" or mode == "vsplit" then
    shown = there and show_split(lines, hls, mode == "vsplit", records, win) or nil
  elseif mode == "clipboard" then
    show_clipboard(lines)
  elseif mode == "path" then
    show_path(lines, opts.path, force)
  else
    notify("Unknown dashboard output mode: " .. tostring(mode), 4)
  end

  if shown then
    -- Restore the row the user was on before the dashboard was last torn down --
    -- in the dashboard's window: the current one may be another by now.
    local count = vim.api.nvim_buf_line_count(vim.api.nvim_win_get_buf(shown))
    pcall(vim.api.nvim_win_set_cursor, shown, { math.min(_last_view.line, count), 0 })
  end
end

---Re-displays the most recent dashboard, using the cached records rather than
---re-scanning the directory. Used to bring the dashboard back after it was
---closed to open a repository's README.
---@return boolean shown False when nothing has been displayed yet this session
function M.reopen()
  if not _last_view then
    notify("No dashboard to return to", 3)
    return false
  end
  M.show(_last_view.records, _last_view.opts)
  return true
end

---A repository appeared on disk (reposcope's `User ReposcopeCloned`): re-read
---the open dashboard page so the new clone shows up without pressing `R`.
---Does nothing when no dashboard window is showing, or while a bulk action,
---row action or page load is running (the next manual `R` picks it up then).
---@return boolean refreshed True when a re-read was started
function M.on_repo_cloned()
  if not (_view and _view.bufnr and vim.api.nvim_buf_is_valid(_view.bufnr)) then return false end
  if vim.fn.bufwinid(_view.bufnr) == -1 then return false end
  if _page_switching or repo_state.bulk_verb() or next(_pending) ~= nil then return false end
  _switch_page({ bufnr = _view.bufnr, records = _view.records }, 0)
  return true
end

return M
