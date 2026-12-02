---@module 'gitsuite.features.ui.log.model'
--- The log panel's pure logic: the commit graph, the lines and their
--- highlights, which git call shows what. No window and no git here, so all of
--- it is tested without either (`TESTS/gitsuite/log_model_spec.lua`).

local M = {}

--- Commits read per page: the first page is on screen at once, the next one is
--- read when the cursor nears the end.
M.PAGE = 200

--- Display columns kept for the author at the end of a commit line.
local AUTHOR_WIDTH = 14
--- Below this window width a commit line shows no author, only the age.
local NARROW = 60

--- The graph follows at most this many lanes at once.
M.MAX_LANES = 16

-- =========================================================
-- Small pieces
-- =========================================================

--- The age of a commit, short: `now`, `5m`, `3h`, `2d`, `3w`, `4mo`, `2y`.
---@param t integer|nil unix time
---@param now integer
---@return string
function M.age(t, now)
  if not t then return "?" end
  local s = math.max(0, now - t)
  if s < 60 then return "now" end
  if s < 3600 then return math.floor(s / 60) .. "m" end
  if s < 86400 then return math.floor(s / 3600) .. "h" end
  local d = math.floor(s / 86400)
  if d < 14 then return d .. "d" end
  if d < 60 then return math.floor(d / 7) .. "w" end
  if d < 365 then return math.floor(d / 30) .. "mo" end
  return math.floor(d / 365) .. "y"
end

--- `s` cut to at most `width` display columns, with `…` where it was cut.
---@param s string
---@param width integer
---@return string
function M.fit(s, width)
  if width <= 0 then return "" end
  if vim.fn.strdisplaywidth(s) <= width then return s end
  local chars = vim.fn.strchars(s)
  local lo, hi = 0, chars
  -- The longest prefix that leaves one column for the ellipsis.
  while lo < hi do
    local mid = math.ceil((lo + hi) / 2)
    if vim.fn.strdisplaywidth(vim.fn.strcharpart(s, 0, mid)) <= width - 1 then
      lo = mid
    else
      hi = mid - 1
    end
  end
  return vim.fn.strcharpart(s, 0, lo) .. "…"
end

---@alias Gitsuite.Log.RefKind "head"|"branch"|"remote"|"tag"|"other"

--- The decorations of a commit, each with its kind. `HEAD -> main` becomes
--- `HEAD` and `main`; a name is a remote branch when its first segment is one
--- of `remotes` (a local branch may have a `/` too).
---@param refs string[] `%D` items as lib.nvim.git's `log` returns them
---@param remotes table<string, boolean>
---@return { text: string, kind: Gitsuite.Log.RefKind }[]
function M.refs(refs, remotes)
  local out = {}
  for _, r in ipairs(refs or {}) do
    local branch = r:match("^HEAD %-> (.+)$")
    if branch then
      out[#out + 1] = { text = "HEAD", kind = "head" }
      out[#out + 1] = { text = branch, kind = "branch" }
    elseif r == "HEAD" then
      out[#out + 1] = { text = "HEAD", kind = "head" }
    elseif r:match("^tag: ") then
      out[#out + 1] = { text = r:sub(6), kind = "tag" }
    elseif r == "grafted" or r == "replaced" then
      out[#out + 1] = { text = r, kind = "other" }
    else
      local first = r:match("^([^/]+)/")
      out[#out + 1] = { text = r, kind = (first and remotes[first]) and "remote" or "branch" }
    end
  end
  return out
end

-- =========================================================
-- Graph
-- =========================================================

---@class Gitsuite.Log.GraphState
---@field lanes (string|false)[] the commit each lane waits for; false = free

---@return Gitsuite.Log.GraphState
function M.graph_new()
  return { lanes = {} }
end

--- The graph cells of the next commit, one row per commit: `●` the commit,
--- `│` a lane passing by, `┘` a lane that ends here (a branch forked off this
--- commit), `┐`/`┌` a lane that starts here (a merge's other parent). Commits
--- must come in log order (children first); the state carries over pages.
---@param state Gitsuite.Log.GraphState
---@param entry { sha: string, parents: string[] }
---@return string cells # one column and a blank per lane
function M.graph_row(state, entry)
  local lanes, sha = state.lanes, entry.sha
  local col
  for i, want in ipairs(lanes) do
    if want == sha then
      col = i
      break
    end
  end
  if not col then
    for i, want in ipairs(lanes) do
      if not want then
        col = i
        break
      end
    end
    col = col or #lanes + 1
    lanes[col] = sha
  end
  local cells = {}
  for i = 1, #lanes do
    if i == col then
      cells[i] = "●"
    elseif lanes[i] == sha then
      cells[i] = "┘"
      lanes[i] = false
    elseif lanes[i] then
      cells[i] = "│"
    else
      cells[i] = " "
    end
  end
  local parents = entry.parents or {}
  lanes[col] = parents[1] or false
  for p = 2, #parents do
    local taken = false
    for _, want in ipairs(lanes) do
      if want == parents[p] then
        taken = true
        break
      end
    end
    if not taken then
      local j
      for i = 1, #lanes do
        if not lanes[i] and i ~= col then
          j = i
          break
        end
      end
      j = j or #lanes + 1
      lanes[j] = parents[p]
      for i = #cells + 1, j - 1 do
        cells[i] = " "
      end
      cells[j] = j > col and "┐" or "┌"
    end
  end
  -- Lanes past the cap stop being followed: a merge whose other parent never shows up (a shallow
  -- clone's boundary, a side branch beyond the pages read) would keep its lane open for ever, and
  -- every later row would grow wider -- quadratic over the log (PERF-17).
  for i = #lanes, M.MAX_LANES + 1, -1 do
    lanes[i] = nil
  end
  while #lanes > 0 and not lanes[#lanes] do
    lanes[#lanes] = nil
  end
  -- Trailing blanks carry nothing.
  while #cells > 0 and cells[#cells] == " " do
    cells[#cells] = nil
  end
  return table.concat(cells, " ")
end

-- =========================================================
-- Lines
-- =========================================================

---@class Gitsuite.Log.Row
---@field entry Lib.Git.LogEntry
---@field graph string the commit's graph cells

---@class Gitsuite.Log.File
---@field status string one letter: A, M, D, T, ...
---@field path string

---@alias Gitsuite.Log.Item
---| { kind: "commit", row: Gitsuite.Log.Row }
---| { kind: "file", row: Gitsuite.Log.Row, file: Gitsuite.Log.File }
---| { kind: "note", row?: Gitsuite.Log.Row }

---@class Gitsuite.Log.Hl
---@field line integer 0-based
---@field col_start integer byte
---@field col_end integer byte, -1 = end of line
---@field group string

local REF_HL = {
  head = "GitsuiteLogHead",
  branch = "GitsuiteLogBranch",
  remote = "GitsuiteLogRemote",
  tag = "GitsuiteLogTag",
  other = "GitsuiteLogMuted",
}

local FILE_HL = {
  A = "GitsuitePanelAdded",
  D = "GitsuitePanelDeleted",
  M = "GitsuitePanelModified",
  T = "GitsuitePanelModified",
}

---@class Gitsuite.Log.RenderOpts
---@field width integer display columns of the window
---@field graph boolean draw the graph column
---@field remotes table<string, boolean>
---@field expanded table<string, boolean> sha -> its files shown
---@field files table<string, Gitsuite.Log.File[]|string> sha -> files, or a note (`…`, an error)
---@field now integer
---@field done boolean the history is read to its end
---@field loading boolean a page is being read
---@field err string|nil the last page failed

--- The lines of the log, the item behind each line and the highlights.
---@param rows Gitsuite.Log.Row[]
---@param o Gitsuite.Log.RenderOpts
---@return string[] lines
---@return Gitsuite.Log.Item[] items
---@return Gitsuite.Log.Hl[] hls
function M.render(rows, o)
  local lines, items, hls = {}, {}, {}
  local function hl(line, s, e, group)
    hls[#hls + 1] = { line = line, col_start = s, col_end = e, group = group }
  end
  for _, row in ipairs(rows) do
    local e = row.entry
    local line = #lines
    local short = e.sha:sub(1, 7)
    local left = { short, " " }
    local spans = { { 0, #short, "GitsuiteLogSha" } }
    local pos = #short + 1
    if o.graph and row.graph ~= "" then
      left[#left + 1] = row.graph .. " "
      spans[#spans + 1] = { pos, pos + #row.graph, "GitsuiteLogGraph" }
      pos = pos + #row.graph + 1
    end
    local refs = M.refs(e.refs, o.remotes)
    if #refs > 0 then
      left[#left + 1] = "("
      pos = pos + 1
      for i, r in ipairs(refs) do
        if i > 1 then
          left[#left + 1] = ", "
          pos = pos + 2
        end
        left[#left + 1] = r.text
        spans[#spans + 1] = { pos, pos + #r.text, REF_HL[r.kind] }
        pos = pos + #r.text
      end
      left[#left + 1] = ") "
    end
    left[#left + 1] = e.subject
    -- A narrow window keeps the subject and drops the author.
    local author = o.width >= NARROW and (M.fit(e.author or "", AUTHOR_WIDTH) .. " ") or ""
    local right = author .. M.age(e.author_time, o.now)
    local rw = vim.fn.strdisplaywidth(right)
    local text = M.fit(table.concat(left), math.max(10, o.width - rw - 2))
    local gap = math.max(2, o.width - vim.fn.strdisplaywidth(text) - rw)
    local full = text .. (" "):rep(gap) .. right
    lines[#lines + 1] = full
    items[#items + 1] = { kind = "commit", row = row }
    for _, s in ipairs(spans) do
      if s[1] < #text then hl(line, s[1], math.min(s[2], #text), s[3]) end
    end
    hl(line, #full - #right, -1, "GitsuiteLogMuted")
    if o.expanded[e.sha] then
      local files = o.files[e.sha]
      if type(files) == "table" then
        if #files == 0 then
          lines[#lines + 1] = "        (no changed files)"
          items[#items + 1] = { kind = "note", row = row }
        end
        for _, f in ipairs(files) do
          hl(#lines, 8, 9, FILE_HL[f.status] or "GitsuitePanelRenamed")
          lines[#lines + 1] = ("        %s  %s"):format(f.status, f.path)
          items[#items + 1] = { kind = "file", row = row, file = f }
        end
      else
        lines[#lines + 1] = "        " .. (files or "…")
        items[#items + 1] = { kind = "note", row = row }
      end
    end
  end
  local tail
  if o.err then
    tail = "  " .. o.err
  elseif o.loading then
    tail = "  …"
  elseif #rows == 0 and o.done then
    tail = "  No commits yet"
  elseif not o.done then
    tail = "  … more below"
  end
  if tail then
    hl(#lines, 0, -1, "GitsuiteLogMuted")
    lines[#lines + 1] = tail
    items[#items + 1] = { kind = "note" }
  end
  return lines, items, hls
end

--- The line to keep the cursor on after a redraw: the same commit (or file)
--- as before, found by its sha and path.
---@param items Gitsuite.Log.Item[]
---@param old Gitsuite.Log.Item|nil
---@param fallback integer
---@return integer
function M.locate(items, old, fallback)
  if old and old.row then
    local sha = old.row.entry.sha
    local path = old.kind == "file" and old.file.path or nil
    local commit_line
    for i, it in ipairs(items) do
      if it.row and it.row.entry.sha == sha then
        commit_line = commit_line or i
        if it.kind == old.kind and (not path or (it.kind == "file" and it.file.path == path)) then
          return i
        end
      end
    end
    if commit_line then return commit_line end
  end
  return math.max(1, math.min(fallback, #items))
end

-- =========================================================
-- Files and diffs of a commit
-- =========================================================

--- The arguments of `git diff-tree` that list a commit's changed files:
--- against its first parent (a merge shows what it brought into the branch),
--- a root commit against the empty tree.
---@param entry Lib.Git.LogEntry
---@return string[]
function M.files_args(entry)
  local args = { "diff-tree", "-r", "-z", "--no-commit-id", "--name-status", "--no-renames" }
  if entry.parents[1] then
    args[#args + 1] = entry.parents[1]
  else
    args[#args + 1] = "--root"
  end
  args[#args + 1] = entry.sha
  return args
end

--- Parse `git diff-tree -z --name-status --no-renames` output.
---@param raw string
---@return Gitsuite.Log.File[]
function M.parse_files(raw)
  local out = {}
  local parts = vim.split(raw or "", "\0", { plain = true })
  local i = 1
  while i < #parts do
    local status, path = parts[i], parts[i + 1]
    if status ~= "" and path and path ~= "" then
      out[#out + 1] = { status = status:sub(1, 1), path = path }
    end
    i = i + 2
  end
  return out
end

---@class Gitsuite.Log.Side
---@field rev string
---@field path string

--- The two sides of a file's diff in a commit: the first parent's version
--- and the commit's. An added file (or one of a root commit) has no old side,
--- a deleted one no new side.
---@param entry Lib.Git.LogEntry
---@param file Gitsuite.Log.File
---@return Gitsuite.Log.Side|nil old
---@return Gitsuite.Log.Side|nil new
function M.sides(entry, file)
  local parent = entry.parents[1]
  local old = (parent and file.status ~= "A") and { rev = parent, path = file.path } or nil
  local new = file.status ~= "D" and { rev = entry.sha, path = file.path } or nil
  return old, new
end

--- What the preview shows for an item: a commit's message, stat and patch; a
--- file's patch in that commit. Nil for a note.
---@param item Gitsuite.Log.Item|nil
---@return string[]|nil
function M.preview_args(item)
  if not item or item.kind == "note" then return nil end
  local sha = item.row.entry.sha
  local args = { "show", "--no-color", "--diff-merges=first-parent" }
  if item.kind == "commit" then
    vim.list_extend(args, { "--stat", "--patch", "--format=fuller", sha })
  else
    vim.list_extend(args, { "--format=", sha, "--", ":(literal)" .. item.file.path })
  end
  return args
end

return M
