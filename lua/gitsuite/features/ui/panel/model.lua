---@module 'gitsuite.features.ui.panel.model'
--- The status panel's logic, without a window: which section a status entry
--- belongs to, the lines the panel draws and which entry each line stands for,
--- and which `lib.nvim.git` call a key means for the entries under the cursor.
---
--- Pure on purpose (no git, no buffer): everything the panel decides is
--- testable here, the view (`init.lua`) only draws and dispatches.

local M = {}

---@alias Gitsuite.Panel.SectionId "conflicts"|"staged"|"unstaged"|"untracked"

---@class Gitsuite.Panel.Section
---@field id Gitsuite.Panel.SectionId
---@field title string

--- Display order. A file with both a staged and an unstaged change is listed
--- in both sections, as in `git status`.
---@type Gitsuite.Panel.Section[]
M.SECTIONS = {
  { id = "conflicts", title = "Conflicts" },
  { id = "staged", title = "Staged" },
  { id = "unstaged", title = "Unstaged" },
  { id = "untracked", title = "Untracked" },
}

--- The unmerged XY codes (`git status` "Unmerged paths").
local CONFLICT = { DD = true, AU = true, UD = true, UA = true, DU = true, AA = true, UU = true }

---@class Gitsuite.Panel.Entry
---@field path string repository-relative, as git reports it
---@field orig_path string|nil source of a rename or copy
---@field code string the XY code
---@field mark string the one-letter status shown in this section (`M`, `A`, `D`, `R`, `?`, `U`)

---@class Gitsuite.Panel.Item
---@field kind "header"|"file"
---@field section Gitsuite.Panel.SectionId
---@field entry Gitsuite.Panel.Entry|nil only for `file`

---@class Gitsuite.Panel.Highlight
---@field line integer 0-based
---@field col_start integer 0-based byte
---@field col_end integer 0-based byte, exclusive; -1 = end of line
---@field group string

--- The sections an XY code lists a file in (none for an ignored file).
---@param code string
---@return Gitsuite.Panel.SectionId[]
function M.classify(code)
  if CONFLICT[code] then return { "conflicts" } end
  if code == "??" then return { "untracked" } end
  if code == "!!" then return {} end
  local out = {}
  local x, y = code:sub(1, 1), code:sub(2, 2)
  if x ~= " " and x ~= "?" then out[#out + 1] = "staged" end
  if y ~= " " and y ~= "?" then out[#out + 1] = "unstaged" end
  return out
end

---@param code string
---@param section Gitsuite.Panel.SectionId
---@return string
local function mark_of(code, section)
  if section == "conflicts" then
    return "U"
  elseif section == "untracked" then
    return "?"
  elseif section == "staged" then
    return code:sub(1, 1)
  end
  return code:sub(2, 2)
end

--- The status map (`lib.nvim.git.parse_status`) sorted into sections, each
--- sorted by path. One pass over the map plus one sort per section.
---
--- `git rm --cached f` leaves two entries in git's answer, `D  f` and `?? f`: the
--- file is listed as untracked and, by `index_code`, as a staged deletion. A
--- lib.nvim without `index_code` gives the untracked one only.
---@param map Lib.Git.StatusMap
---@return table<Gitsuite.Panel.SectionId, Gitsuite.Panel.Entry[]>
function M.entries(map)
  local by = { conflicts = {}, staged = {}, unstaged = {}, untracked = {} }
  ---@param section Gitsuite.Panel.SectionId
  ---@param path string
  ---@param code string
  ---@param orig_path string|nil
  local function add(section, path, code, orig_path)
    local list = by[section]
    list[#list + 1] =
      { path = path, orig_path = orig_path, code = code, mark = mark_of(code, section) }
  end
  for path, st in pairs(map or {}) do
    for _, section in ipairs(M.classify(st.code)) do
      add(section, path, st.code, st.orig_path)
    end
    if st.index_code then add("staged", path, st.index_code) end
  end
  local function by_path(a, b)
    return a.path < b.path
  end
  for _, list in pairs(by) do
    table.sort(list, by_path)
  end
  return by
end

--- Highlight group of a mark.
local MARK_HL = {
  M = "GitsuitePanelModified",
  A = "GitsuitePanelAdded",
  D = "GitsuitePanelDeleted",
  R = "GitsuitePanelRenamed",
  C = "GitsuitePanelRenamed",
  T = "GitsuitePanelModified",
  U = "GitsuitePanelConflict",
  ["?"] = "GitsuitePanelUntracked",
}

--- The lines of the panel and what each one stands for. Empty sections are
--- left out; a clean tree is one line saying so. A collapsed section shows its
--- header only.
---@param by table<Gitsuite.Panel.SectionId, Gitsuite.Panel.Entry[]>
---@param collapsed? table<Gitsuite.Panel.SectionId, boolean>
---@return string[] lines
---@return Gitsuite.Panel.Item[] items one per line (index = line number), nil for a blank line
---@return Gitsuite.Panel.Highlight[] highlights
function M.render(by, collapsed)
  collapsed = collapsed or {}
  local lines, items, hls = {}, {}, {}
  for _, sec in ipairs(M.SECTIONS) do
    local list = by[sec.id] or {}
    if #list > 0 then
      if #lines > 0 then lines[#lines + 1] = "" end
      local closed = collapsed[sec.id] == true
      local header = ("%s %s (%d)"):format(closed and "▸" or "▾", sec.title, #list)
      lines[#lines + 1] = header
      items[#lines] = { kind = "header", section = sec.id }
      hls[#hls + 1] =
        { line = #lines - 1, col_start = 0, col_end = -1, group = "GitsuitePanelHeader" }
      if not closed then
        for _, e in ipairs(list) do
          local text = e.orig_path and (e.path .. " ← " .. e.orig_path) or e.path
          lines[#lines + 1] = ("  %s  %s"):format(e.mark, text)
          items[#lines] = { kind = "file", section = sec.id, entry = e }
          hls[#hls + 1] = {
            line = #lines - 1,
            col_start = 2,
            col_end = 2 + #e.mark,
            group = MARK_HL[e.mark] or "GitsuitePanelModified",
          }
        end
      end
    end
  end
  if #lines == 0 then
    lines[1] = "Nothing to commit, working tree clean"
    hls[1] = { line = 0, col_start = 0, col_end = -1, group = "GitsuitePanelMuted" }
  end
  return lines, items, hls
end

--- The line of the file `path` in `section` (or, without a path, the header
--- of `section`), nil when it is gone: where the cursor goes back to after a
--- redraw.
---@param items Gitsuite.Panel.Item[]
---@param section Gitsuite.Panel.SectionId|nil
---@param path string|nil
---@return integer|nil
function M.find_line(items, section, path)
  for lnum, item in pairs(items) do
    if item.section == section then
      if path and item.kind == "file" and item.entry.path == path then return lnum end
      if not path and item.kind == "header" then return lnum end
    end
  end
  return nil
end

---@class Gitsuite.Panel.Spot where the cursor was before a redraw
---@field section Gitsuite.Panel.SectionId|nil
---@field path string|nil nil on a header
---@field index integer|nil position of the file within its section (1-based)
---@field lnum integer

--- Where the cursor was, in terms that survive a redraw.
---@param items Gitsuite.Panel.Item[]
---@param lnum integer
---@return Gitsuite.Panel.Spot
function M.spot(items, lnum)
  local item = items[lnum]
  if not item then return { lnum = lnum } end
  if item.kind == "header" then return { section = item.section, lnum = lnum } end
  local index = 0
  for l = lnum, 1, -1 do
    local it = items[l]
    if not it or it.section ~= item.section or it.kind ~= "file" then break end
    index = index + 1
  end
  return { section = item.section, path = item.entry.path, index = index, lnum = lnum }
end

--- The line for `spot` after a redraw: the same file or header; when the file
--- left its section, the file now at its position there (the last one when
--- the section got shorter), so a run of `s` walks down a section the way it
--- does in lazygit; when the section is gone or folded, the nearest file.
---@param items Gitsuite.Panel.Item[]
---@param spot Gitsuite.Panel.Spot
---@param nlines integer
---@return integer
function M.locate(items, spot, nlines)
  local exact = spot.section and M.find_line(items, spot.section, spot.path)
  if exact then return exact end
  if spot.section and spot.index then
    local files = {}
    for l = 1, nlines do
      local it = items[l]
      if it and it.kind == "file" and it.section == spot.section then files[#files + 1] = l end
    end
    if #files > 0 then return files[math.min(spot.index, #files)] end
  end
  return M.nearest(items, spot.lnum, nlines)
end

--- Where the cursor goes when its file left the list (staged, unstaged,
--- discarded): the first file at or below `lnum`, else the last file above
--- it, else the first line that stands for anything. So a run of `s` walks
--- down the list, the way it does in lazygit.
---@param items Gitsuite.Panel.Item[]
---@param lnum integer
---@param nlines integer
---@return integer
function M.nearest(items, lnum, nlines)
  for l = math.max(1, lnum), nlines do
    if items[l] and items[l].kind == "file" then return l end
  end
  for l = math.min(lnum - 1, nlines), 1, -1 do
    if items[l] and items[l].kind == "file" then return l end
  end
  for l = 1, nlines do
    if items[l] then return l end
  end
  return 1
end

--- The file items a key acts on: the file under the cursor, every file of a
--- section when the cursor is on its header (also when it is collapsed), or
--- every file of a Visual range.
---@param items Gitsuite.Panel.Item[]
---@param by table<Gitsuite.Panel.SectionId, Gitsuite.Panel.Entry[]>
---@param first integer
---@param last integer
---@return { section: Gitsuite.Panel.SectionId, entry: Gitsuite.Panel.Entry }[]
function M.targets(items, by, first, last)
  local out, seen = {}, {}
  local function add(section, entry)
    local key = section .. "\0" .. entry.path
    if not seen[key] then
      seen[key] = true
      out[#out + 1] = { section = section, entry = entry }
    end
  end
  for lnum = first, last do
    local item = items[lnum]
    if item and item.kind == "file" then
      add(item.section, item.entry)
    elseif item and item.kind == "header" then
      for _, e in ipairs(by[item.section] or {}) do
        add(item.section, e)
      end
    end
  end
  return out
end

---@class Gitsuite.Panel.Plan
---@field fn "stage_async"|"unstage_async"|"discard_async"
---@field paths string[]
---@field opts table extra options for the call (`staged`, `untracked`)
---@field section Gitsuite.Panel.SectionId
---@field also_unstaged string[] files whose unstaged change a discard of the staged one takes along

--- What each verb does in each section: the `lib.nvim.git` function and its
--- extra options, or the reason it does nothing there.
local VERBS = {
  stage = {
    conflicts = { fn = "stage_async" },
    unstaged = { fn = "stage_async" },
    untracked = { fn = "stage_async" },
    staged = "already staged",
  },
  unstage = {
    staged = { fn = "unstage_async" },
    unstaged = "not staged",
    untracked = "not staged",
    conflicts = "a conflict is not staged: resolve it, then stage it",
  },
  discard = {
    unstaged = { fn = "discard_async", opts = {} },
    untracked = { fn = "discard_async", opts = { untracked = true } },
    staged = { fn = "discard_async", opts = { staged = true } },
    conflicts = "a conflict is resolved with :Git conflict ours|theirs|both, not discarded",
  },
}

--- The calls a verb makes for `targets`, one per section involved (sections in
--- display order), and the reasons for the targets it skips. A rename brings
--- its source path along where the index entry of both changes (`unstage`,
--- `discard` of a staged rename).
---@param verb "stage"|"unstage"|"discard"
---@param targets { section: Gitsuite.Panel.SectionId, entry: Gitsuite.Panel.Entry }[]
---@param in_the_way? fun(path: string, new_path: string|nil): boolean whether a file that is not in the index lies at `path`
---@param obstructed? fun(paths: string[]): string|nil which of one row's paths has other files where git would write
---@return Gitsuite.Panel.Plan[] plans
---@return string[] skipped reasons, one per section that was skipped
function M.plan(verb, targets, in_the_way, obstructed)
  local rules = VERBS[verb]
  assert(rules, "unknown verb " .. tostring(verb))
  local per, skipped = {}, {}
  local kept, lost = {}, {}
  -- Discarding the staged change of a file takes its unstaged one along, and a newly added file is
  -- gone then: git refuses the whole second call (every other file in it too) for that one path.
  local gone = {}
  for _, t in ipairs(verb == "discard" and targets or {}) do
    if t.section == "staged" then gone[t.entry.path] = true end
  end
  for _, t in ipairs(targets) do
    local rule = rules[t.section]
    if t.section == "unstaged" and gone[t.entry.path] then
      rule = nil
    elseif verb == "discard" and t.section == "unstaged" and t.entry.mark:match("^[ARC]$") then
      -- `git add -N`: the index has the name only, and going back to the index empties the file.
      rule =
        "a file added with git add -N has no content to go back to: stage it (s), then discard it"
    elseif t.section == "untracked" and gone[t.entry.path] then
      -- `git rm --cached`, both lines selected: the staged one is kept for the sake of this very file.
      rule =
        "a file whose deletion is staged is not deleted along with that line: discard it on its own"
    end
    if verb == "discard" and t.section == "staged" and in_the_way then
      -- The staged change took this name out of the index; going back to HEAD would write over the
      -- file that lies there now (a new one, or the one `git rm --cached` left).
      local old = t.entry.mark == "D" and t.entry.path
        or t.entry.mark == "R" and t.entry.orig_path
        or nil
      if old and in_the_way(old, t.entry.mark == "R" and t.entry.path or nil) then
        kept[#kept + 1] = old
        rule = ("not discarded, git does not track the file that is there now and would write over it: %s"):format(
          table.concat(kept, ", ")
        )
      end
    end
    if
      verb == "discard"
      and obstructed
      and type(rule) == "table"
      and (t.section == "staged" or t.section == "unstaged")
    then
      -- git replaces a folder (or a file where a folder has to be) and everything untracked in it.
      local hit = obstructed({ t.entry.path, t.entry.mark == "R" and t.entry.orig_path or nil })
      if hit then
        lost[#lost + 1] = hit
        rule = ("not discarded, other files are in the way and would be lost: %s"):format(
          table.concat(lost, ", ")
        )
      end
    end
    if type(rule) == "string" then skipped[t.section] = rule end
    if type(rule) == "table" then
      local p = per[t.section]
      if not p then
        p = { fn = rule.fn, paths = {}, opts = vim.deepcopy(rule.opts or {}), section = t.section }
        p.also_unstaged = {}
        per[t.section] = p
      end
      p.paths[#p.paths + 1] = t.entry.path
      if verb == "discard" and t.section == "staged" and t.entry.code:sub(2, 2) ~= " " then
        p.also_unstaged[#p.also_unstaged + 1] = t.entry.path
      end
      -- Not a copy's source: that file is a change of its own (or none), on a line of its own.
      if t.entry.orig_path and t.section == "staged" and t.entry.mark ~= "C" then
        p.paths[#p.paths + 1] = t.entry.orig_path
      end
    end
  end
  local plans, reasons = {}, {}
  for _, sec in ipairs(M.SECTIONS) do
    if per[sec.id] then plans[#plans + 1] = per[sec.id] end
    if skipped[sec.id] then
      reasons[#reasons + 1] = ("%s: %s"):format(sec.title, skipped[sec.id])
    end
  end
  return plans, reasons
end

--- Split `paths` into lists whose joined length stays under `budget` bytes, so
--- no single git command line grows past what Windows accepts (32767
--- characters for the whole command line).
---@param paths string[]
---@param budget? integer default 8000
---@return string[][]
function M.chunks(paths, budget)
  budget = budget or 8000
  local out, cur, size = {}, {}, 0
  for _, p in ipairs(paths) do
    local cost = #p + 3 -- a separator and quotes
    if #cur > 0 and size + cost > budget then
      out[#out + 1] = cur
      cur, size = {}, 0
    end
    cur[#cur + 1] = p
    size = size + cost
  end
  if #cur > 0 then out[#out + 1] = cur end
  return out
end

--- The git arguments that show what `entry` changes in `section`, or nil when
--- the preview is the file itself (untracked).
---@param section Gitsuite.Panel.SectionId
---@param entry Gitsuite.Panel.Entry
---@return string[]|nil
function M.preview_args(section, entry)
  if section == "untracked" then return nil end
  -- Literal: a file may be called `*.txt` or `:x` on Unix, and that is a pattern to git.
  local args =
    { "--no-optional-locks", "--literal-pathspecs", "diff", "--no-color", "--no-ext-diff" }
  if section == "staged" then
    args[#args + 1] = "--cached"
    if entry.orig_path then args[#args + 1] = "-M" end
  end
  args[#args + 1] = "--"
  args[#args + 1] = entry.path
  if section == "staged" and entry.orig_path then args[#args + 1] = entry.orig_path end
  return args
end

-- =========================================================
-- A merge, rebase, cherry-pick or revert that stopped
-- =========================================================

---@alias Gitsuite.Panel.OpKind "merge"|"rebase"|"cherry-pick"|"revert"|"am"

---@class Gitsuite.Panel.Operation
---@field kind Gitsuite.Panel.OpKind also the git command that continues or aborts it
---@field label string what the title says, e.g. "rebasing feat 2/5"
---@field branch string|nil the branch a rebase works on (HEAD is detached meanwhile)

--- The first line of a file's content, trimmed; nil for none or an empty one.
---@param text string|true|nil
---@return string|nil
local function first_line(text)
  if type(text) ~= "string" then return nil end
  local line = (text:match("^[^\r\n]*") or ""):match("^%s*(.-)%s*$")
  return line ~= "" and line or nil
end

--- What stopped in the middle, read from the files git leaves in its directory
--- (what `git status` reads too). `probe(name)` answers for a path relative to
--- the git directory: nil when it does not exist, `true` for a directory, the
--- content for a file.
---@param probe fun(name: string): string|true|nil
---@return Gitsuite.Panel.Operation|nil
function M.operation(probe)
  for _, dir in ipairs({ "rebase-merge", "rebase-apply" }) do
    if probe(dir) ~= nil then
      if dir == "rebase-apply" and probe("rebase-apply/applying") ~= nil then
        return { kind = "am", label = "applying patches (am)" }
      end
      local head = first_line(probe(dir .. "/head-name"))
      -- "detached HEAD" for a rebase that did not start on a branch
      local branch = head and head:match("^refs/heads/(.+)$") or nil
      local merge = dir == "rebase-merge"
      local step = first_line(probe(dir .. (merge and "/msgnum" or "/next")))
      local total = first_line(probe(dir .. (merge and "/end" or "/last")))
      local label = "rebasing" .. (branch and (" " .. branch) or "")
      if step and total then label = ("%s %s/%s"):format(label, step, total) end
      return { kind = "rebase", label = label, branch = branch }
    end
  end
  if probe("MERGE_HEAD") ~= nil then return { kind = "merge", label = "merging" } end
  if probe("CHERRY_PICK_HEAD") ~= nil then
    return { kind = "cherry-pick", label = "cherry-picking" }
  end
  if probe("REVERT_HEAD") ~= nil then return { kind = "revert", label = "reverting" } end
  return nil
end

--- The git arguments that continue or abort `op`.
---@param op Gitsuite.Panel.Operation
---@param verb "continue"|"abort"
---@return string[]
function M.op_args(op, verb)
  return { op.kind, "--" .. verb }
end

--- The files `git diff --check` (run with `LC_ALL=C`) finds a leftover conflict
--- marker in, sorted, each once.
---@param output string|nil
---@return string[]
function M.marker_files(output)
  local seen, out = {}, {}
  for line in (output or ""):gmatch("[^\r\n]+") do
    local path = line:match("^(.-):%d+: leftover conflict marker")
    if path and not seen[path] then
      seen[path] = true
      out[#out + 1] = path
    end
  end
  table.sort(out)
  return out
end

return M
