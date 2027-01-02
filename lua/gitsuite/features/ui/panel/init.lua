---@module 'gitsuite.features.ui.panel'
--- `:Git ui panel [dir]` -- the status panel: what lazygit's files view did,
--- inside Neovim. Two floats side by side: the changed files of one repository
--- in sections (conflicts, staged, unstaged, untracked) and a preview of the
--- file under the cursor (its diff; the file itself when it is untracked).
---
--- Every git call is asynchronous: reads go through `gitsuite.util.gitq`, the
--- staging verbs through `lib.nvim.git.{stage,unstage,discard}_async`. The
--- decisions (sections, lines, which call a key makes) live in `model.lua`;
--- this file draws and dispatches.
---
--- One panel at a time: opening it again focuses and reloads the open one.
--- It reloads after each action, when Neovim gets the focus back and when a
--- buffer is written.

local gitq = require("gitsuite.util.gitq")
local keytable = require("gitsuite.features.ui.keytable")
local literal = require("gitsuite.util.literal")
local model = require("gitsuite.features.ui.panel.model")
local ops = require("gitsuite.features.ui.panel.ops")
local notify = require("gitsuite.util.notify")
local repo_name = require("gitsuite.util.repos").name

local api = vim.api

local M = {}

local NS = api.nvim_create_namespace("gitsuite_panel")
local AUGROUP = "gitsuite_panel"

--- The longest preview drawn; a bigger diff or file is cut with a note.
local PREVIEW_MAX_LINES = 3000
--- Cap on what git may print for one preview.
local PREVIEW_MAX_BYTES = 4 * 1024 * 1024
--- Delay between the cursor resting on a line and its preview being asked for.
local PREVIEW_DELAY_MS = 60
--- An untracked file bigger than this is not read for its preview: the read is
--- synchronous, and `readfile`'s line limit does not bound a file with few line
--- breaks (a binary, a minified bundle).
local PREVIEW_MAX_FILE_BYTES = 1024 * 1024
--- How much of an untracked file is looked at to tell a binary (a NUL byte).
local BINARY_PROBE_BYTES = 8000
--- Deadline of the status read: a large repository with a cold cache needs more
--- than gitq's default for a quick query.
local STATUS_TIMEOUT_MS = 60000

---@class Gitsuite.Panel.State
---@field root string repository root
---@field layout { slots: table<string, Lib.UI.Kit.Surface>, close: fun() }
---@field files Lib.UI.Kit.Surface
---@field preview Lib.UI.Kit.Surface
---@field origin_win integer the window that was current when the panel opened
---@field by table<Gitsuite.Panel.SectionId, Gitsuite.Panel.Entry[]>
---@field items Gitsuite.Panel.Item[]
---@field collapsed table<Gitsuite.Panel.SectionId, boolean>
---@field head string branch line of the title
---@field op Gitsuite.Panel.Operation|nil a merge, rebase, ... that stopped
---@field failure string|nil why the last status read failed: nothing is known of the changes then
---@field loading boolean
---@field reload_again boolean
---@field busy boolean an action is running
---@field preview_seq integer
---@field preview_key string|nil what the preview shows now

---The open panel; nil while it is closed. Whatever runs later (a timer, an answer of git) asks `valid()` first.
---@type Gitsuite.Panel.State
local S

local HL_LINKS = {
  GitsuitePanelHeader = "Title",
  GitsuitePanelModified = "Changed",
  GitsuitePanelAdded = "Added",
  GitsuitePanelDeleted = "Removed",
  GitsuitePanelRenamed = "Special",
  GitsuitePanelConflict = "DiagnosticError",
  GitsuitePanelUntracked = "Comment",
  GitsuitePanelMuted = "Comment",
  GitsuitePanelKey = "Special",
}

local function define_highlights()
  for group, link in pairs(HL_LINKS) do
    api.nvim_set_hl(0, group, { link = link, default = true })
  end
end

---@return boolean
local function valid()
  return S ~= nil and S.files:is_valid() and S.preview:is_valid()
end

--- Whether the panel has nothing in flight: no reload, no action, no git query.
--- What a test waits for after a key.
---@return boolean
function M.idle()
  return (S == nil or (not S.loading and not S.busy)) and gitq.idle()
end

--- The open panel's state, for tests and the dashboard; nil when closed.
---@return Gitsuite.Panel.State|nil
function M.state()
  return valid() and S or nil
end

-- =========================================================
-- Drawing
-- =========================================================

---@param surf Lib.UI.Kit.Surface
---@param lines string[]
local function put_lines(surf, lines)
  -- A NUL from a binary file arrives as an embedded "\n" the API refuses.
  for i, l in ipairs(lines) do
    if l:find("\n", 1, true) then lines[i] = l:gsub("\n", "\\0") end
  end
  surf:set_lines(lines)
end

--- The preview lines of an untracked file and its filetype. A file too big to
--- read on the cursor's path, or a binary one (a NUL byte in its start), is
--- named instead of read.
---@param path string
---@param size integer bytes
---@return string[] lines
---@return string filetype
function M._untracked_preview(path, size)
  if size > PREVIEW_MAX_FILE_BYTES then
    return { ("(%s, %.1f MB: too big to preview)"):format(vim.fs.basename(path), size / 1048576) },
      ""
  end
  local fd = io.open(path, "rb")
  if not fd then return { "(cannot read " .. vim.fs.basename(path) .. ")" }, "" end
  local head = fd:read(BINARY_PROBE_BYTES) or ""
  fd:close()
  if head:find("\0", 1, true) then
    return { ("(%s, %d bytes: binary file)"):format(vim.fs.basename(path), size) }, ""
  end
  local ok, lines = pcall(vim.fn.readfile, path, "", PREVIEW_MAX_LINES)
  if not ok then return { "(cannot read " .. vim.fs.basename(path) .. ")" }, "" end
  return lines, vim.filetype.match({ filename = path }) or ""
end

---@return Gitsuite.Panel.Item|nil item
---@return integer lnum
local function item_at_cursor()
  local lnum = api.nvim_win_get_cursor(S.files.winid)[1]
  return S.items[lnum], lnum
end

---@param entry Gitsuite.Panel.Entry
---@return string
local function abs_path(entry)
  return vim.fs.joinpath(S.root, entry.path)
end

--- The preview of the line under the cursor. Late answers for a line the cursor
--- already left are dropped (`gitq.ticket`).
local function show_preview()
  if not valid() then return end
  local item = item_at_cursor()
  -- A line that is no file has a key of its own: `nil` is what "nothing shown yet" looks like.
  local key = item and item.kind == "file" and (item.section .. "\0" .. item.entry.path) or "-"
  if key == S.preview_key then return end
  S.preview_key = key
  local surf = S.preview
  if not item or item.kind ~= "file" then
    put_lines(surf, { "", "  Move the cursor onto a file to see its changes." })
    vim.bo[surf.bufnr].filetype = ""
    return
  end
  local entry = item.entry ---@cast entry -nil  (a file has one)
  local args = model.preview_args(item.section, entry)
  if not args then
    local path = abs_path(entry)
    local stat = vim.uv.fs_stat(path)
    if stat and stat.type == "directory" then
      local names = vim.fn.readdir(path)
      table.insert(names, 1, ("untracked directory %s (%d entries)"):format(entry.path, #names))
      put_lines(surf, names)
      vim.bo[surf.bufnr].filetype = ""
      return
    end
    local lines, ft = M._untracked_preview(path, stat and stat.size or 0)
    put_lines(surf, lines)
    vim.bo[surf.bufnr].filetype = ft
    return
  end
  local still = gitq.ticket("panel-preview")
  put_lines(surf, { "", "  …" })
  gitq.run(args, { dir = S.root, max_output_bytes = PREVIEW_MAX_BYTES }, function(res)
    if not still() or not valid() then return end
    local lines
    if res.code ~= 0 then
      lines = { gitq.failure(res, vim.trim(res.stderr or "git diff failed")) }
    else
      lines = vim.split(res.stdout or "", "\n", { plain = true, trimempty = true })
      if #lines == 0 then
        lines = { "(no textual change: mode, submodule or binary)" }
      elseif #lines > PREVIEW_MAX_LINES then
        local total = #lines
        lines = vim.list_slice(lines, 1, PREVIEW_MAX_LINES)
        lines[#lines + 1] = ("… %d more lines"):format(total - PREVIEW_MAX_LINES)
      end
    end
    put_lines(S.preview, lines)
    vim.bo[S.preview.bufnr].filetype = "diff"
    api.nvim_win_set_cursor(S.preview.winid, { 1, 0 })
  end)
end

local function schedule_preview()
  if not valid() then return end
  S.preview_seq = S.preview_seq + 1
  local seq = S.preview_seq
  vim.defer_fn(function()
    if valid() and S.preview_seq == seq then show_preview() end
  end, PREVIEW_DELAY_MS)
end

---Forward declaration: the footer is built from `KEYS`, defined below.
---@type fun(): { [1]: string, [2]: string }[]
local footer_chunks

--- Draw the model into the files float, keeping the cursor on the same file
--- (or header) across the redraw, or on the next file where it was.
local function draw()
  if not valid() then return end
  local spot = model.spot(S.items, api.nvim_win_get_cursor(S.files.winid)[1])
  local lines, items, hls = model.render(S.by, S.collapsed)
  if S.failure then
    -- Not "working tree clean": there may be any number of changes.
    lines = { "Could not read the status (R tries again):" }
    vim.list_extend(lines, vim.split(S.failure, "\n", { plain = true }))
    hls = { { line = 0, col_start = 0, col_end = -1, group = "GitsuitePanelConflict" } }
  end
  S.items = items
  put_lines(S.files, lines)
  api.nvim_buf_clear_namespace(S.files.bufnr, NS, 0, -1)
  for _, h in ipairs(hls) do
    local text = lines[h.line + 1] or ""
    api.nvim_buf_set_extmark(S.files.bufnr, NS, h.line, h.col_start, {
      end_col = h.col_end == -1 and #text or math.min(h.col_end, #text),
      hl_group = h.group,
    })
  end
  local target = model.locate(items, spot, #lines)
  api.nvim_win_set_cursor(S.files.winid, { math.max(1, math.min(target, #lines)), 0 })
  local title = (" %s · %s "):format(repo_name(S.root), S.head)
  -- Only the verb in capitals ("REBASING feat 2/5"): a branch name stays as it is spelled.
  if S.op then title = title .. ("· %s "):format((S.op.label:gsub("^%S+", string.upper))) end
  S.files:set_title(title)
  keytable.set_footer(S.files.winid, footer_chunks())
  S.preview_key = nil
  schedule_preview()
end

-- =========================================================
-- Loading
-- =========================================================

--- Read the status and the branch again and redraw. A reload asked for while
--- one runs is done once that one is back.
function M.refresh()
  if not valid() then return end
  if S.loading then
    S.reload_again = true
    return
  end
  S.loading = true
  local root = S.root
  gitq.all({
    {
      args = { "status", "--porcelain", "-z", "-u" },
      opts = { dir = root, read_only = true, timeout_ms = STATUS_TIMEOUT_MS },
    },
    { args = { "rev-parse", "--abbrev-ref", "HEAD" }, opts = { dir = root, read_only = true } },
    {
      args = { "rev-list", "--left-right", "--count", "HEAD...@{upstream}" },
      opts = { dir = root, read_only = true },
    },
    { args = { "rev-parse", "--absolute-git-dir" }, opts = { dir = root, read_only = true } },
  }, function(res)
    if not valid() or S.root ~= root then return end
    S.loading = false
    local status, branch, counts, gitdir = res[1], res[2], res[3], gitq.line(res[4])
    if status.code ~= 0 then
      S.by = { conflicts = {}, staged = {}, unstaged = {}, untracked = {} }
      local why = vim.trim(status.stderr or "")
      S.failure = gitq.failure(status, why ~= "" and why or "git status failed")
      notify.error(S.failure)
    else
      S.failure = nil
      S.by = model.entries(require("lib.nvim.git").parse_status(status.stdout or ""))
    end
    S.op = gitdir and model.operation(ops.probe(gitdir)) or nil
    local head = gitq.line(branch) or "?"
    if head == "HEAD" then head = S.op and S.op.branch or "detached" end
    local ahead, behind = (gitq.line(counts) or ""):match("^(%d+)%s+(%d+)$")
    if ahead then
      local ab = {}
      if ahead ~= "0" then ab[#ab + 1] = "↑" .. ahead end
      if behind ~= "0" then ab[#ab + 1] = "↓" .. behind end
      if #ab > 0 then head = head .. " " .. table.concat(ab, " ") end
    end
    S.head = head
    draw()
    if S.reload_again then
      S.reload_again = false
      M.refresh()
    end
  end)
end

-- =========================================================
-- Actions
-- =========================================================

--- Run the plans one call after another (chunked, so no command line grows
--- too long), then report and reload.
---@param plans Gitsuite.Panel.Plan[]
---@param skipped string[]
local function run_plans(plans, skipped)
  local git = require("lib.nvim.git")
  local calls = {}
  for _, p in ipairs(plans) do
    for _, chunk in ipairs(model.chunks(p.paths)) do
      calls[#calls + 1] = { fn = p.fn, paths = chunk, opts = p.opts }
    end
  end
  local errors = {}
  S.busy = true
  local root = S.root
  local function step(i)
    if i > #calls then
      if S and S.root == root then S.busy = false end
      if #errors > 0 then notify.error(table.concat(errors, "\n")) end
      if #skipped > 0 then notify.info(table.concat(skipped, "\n")) end
      M.refresh()
      return
    end
    local c = calls[i]
    local opts = vim.tbl_extend("force", c.opts, { dir = root })
    git[c.fn](c.paths, opts, function(ok, err)
      if not ok then errors[#errors + 1] = err or (c.fn .. " failed") end
      step(i + 1)
    end)
  end
  step(1)
end

---@param plans Gitsuite.Panel.Plan[]
---@return string
local function discard_question(plans)
  local paths, both, staged, untracked = {}, {}, false, false
  for _, p in ipairs(plans) do
    vim.list_extend(paths, p.paths)
    vim.list_extend(both, p.also_unstaged)
    staged = staged or p.opts.staged == true
    untracked = untracked or p.opts.untracked == true
  end
  local function listed(list)
    local more = #list > 5 and ("\n  … and %d more"):format(#list - 5) or ""
    return "\n  " .. table.concat(vim.list_slice(list, 1, 5), "\n  ") .. more
  end
  local notes = {}
  if staged then
    notes[#notes + 1] = "Staged changes go back to HEAD; a newly added file is deleted."
  end
  if untracked then notes[#notes + 1] = "Untracked files are deleted." end
  local lost = ""
  if #both == 1 then
    lost = ("\nThe unstaged change of %s is lost too."):format(both[1])
  elseif #both > 1 then
    lost = ("\nThe unstaged changes of %d files are lost too:%s"):format(#both, listed(both))
  end
  return ("Discard the changes of %d path%s? This cannot be undone.%s%s%s"):format(
    #paths,
    #paths == 1 and "" or "s",
    listed(paths),
    #notes > 0 and ("\n" .. table.concat(notes, " ")) or "",
    lost
  )
end

--- Whether the panel still shows `root`, for the answer to a question asked
--- about it: another repository may have been opened while the question stood
--- (`M.open` waits for git), and the yes was not meant for that one.
---@param root string
---@return boolean
local function still_shows(root)
  if valid() and S.root == root then return true end
  notify.warn(("The panel no longer shows %s: nothing done"):format(repo_name(root)))
  return false
end

--- libuv hands the device and file numbers to Lua as a double, which holds no integer above 2^53 exactly: two files
--- whose numbers differ only there read as equal (NTFS numbers are often that large).
local EXACT_BELOW = 2 ^ 53

--- A number with its highest bit set (NTFS) arrives negative, and is rounded just the same.
---@param st { dev: number, ino: number }
---@return boolean
local function exact_numbers(st)
  return math.abs(st.dev) < EXACT_BELOW and math.abs(st.ino) < EXACT_BELOW
end

--- Whether two existing spellings that differ in case only are one entry, asked of the folder listings, which need no
--- numbers: where a part differs, a folder that folds case has one entry for both, one that does not has two.
--- Anything it cannot tell is "no".
---@param root string
---@param a string relative to `root`
---@param b string the same but for upper and lower case
---@return boolean
local function one_entry(root, a, b)
  local dir = root
  local as, bs = vim.split(a, "/", { plain = true }), vim.split(b, "/", { plain = true })
  for i = 1, #as do
    if as[i] ~= bs[i] then
      local handle = vim.uv.fs_scandir(dir)
      if not handle then return false end
      local wanted, found = as[i]:lower(), 0
      while true do
        local name = vim.uv.fs_scandir_next(handle)
        if not name then break end
        if name:lower() == wanted then found = found + 1 end
      end
      if found ~= 1 then return false end
    end
    dir = dir .. "/" .. as[i]
  end
  return true
end

--- What two stat results say about being one file: lib.nvim's `same_file`, or with an older lib.nvim the numbers
--- alone. nil: they cannot tell.
---@param a uv.fs_stat.result
---@param b uv.fs_stat.result
---@return boolean|nil
local function by_stat(a, b)
  local ok, same_file = pcall(require, "lib.nvim.fs.same_file")
  if ok then return (same_file(a, b)) end
  if a.ino ~= b.ino or a.dev ~= b.dev then return false end
  if a.ino ~= 0 and exact_numbers(a) then return true end
  return nil
end

--- Whether a file lies at `path` of `root`. The file `new_path` under its old name (a rename that
--- only changes the case, on a disk that ignores it) is not one in the way.
---@param root string
---@param path string
---@param new_path string|nil
---@return boolean
local function in_the_way(root, path, new_path)
  local there = vim.uv.fs_lstat(root .. "/" .. path)
  if not there or there.type == "directory" then return false end
  local new = new_path
    and path:lower() == new_path:lower()
    and vim.uv.fs_lstat(root .. "/" .. new_path)
  if not new then return true end
  local same = by_stat(there, new)
  if same == false then return true end
  -- Equal and exact numbers are proof; for rounded or missing ones the folders are asked: a "one file" here lets
  -- git write over it.
  if same == true and exact_numbers(there) then return false end
  return not one_entry(root, path, new_path --[[@as string]])
end

--- Whether the folder `root/dir` holds anything but the paths in `own`.
---@param root string
---@param dir string
---@param own table<string, true>
---@return boolean
local function holds_other(root, dir, own)
  local handle = vim.uv.fs_scandir(root .. "/" .. dir)
  if not handle then return true end
  while true do
    local name, kind = vim.uv.fs_scandir_next(handle)
    if not name then return false end
    local rel = dir .. "/" .. name
    if kind == "directory" then
      if holds_other(root, rel, own) then return true end
    elseif not own[rel] then
      return true
    end
  end
end

--- Which of one row's `paths` git could only restore by removing something else: a folder with
--- other files in it lies there, or a file lies where one of its folders has to be.
---@param root string
---@param paths string[]
---@return string|nil
local function obstructed(root, paths)
  local own = {}
  for _, path in ipairs(paths) do
    own[path] = true
  end
  for _, path in ipairs(paths) do
    local prefix, blocked = nil, false
    for part in path:gmatch("[^/]+") do
      prefix = prefix and (prefix .. "/" .. part) or part
      local there = vim.uv.fs_lstat(root .. "/" .. prefix)
      if not there then break end
      if prefix == path then
        -- (a folder with a `.git` is a submodule or a repository of its own, which git leaves alone)
        blocked = there.type == "directory"
          and not vim.uv.fs_lstat(root .. "/" .. path .. "/.git")
          and holds_other(root, path, own)
      elseif there.type ~= "directory" then
        if not own[prefix] then return prefix end
        break
      end
    end
    if blocked then return path end
  end
  return nil
end

--- Apply `verb` to the lines `first`..`last`.
---@param verb "stage"|"unstage"|"discard"
---@param first integer
---@param last integer
function M.act(verb, first, last)
  if not valid() then return end
  if S.busy then
    notify.warn("Still working on the last action")
    return
  end
  local targets = model.targets(S.items, S.by, first, last)
  if #targets == 0 then return end
  local root = S.root
  local function plan()
    local plans, skipped = model.plan(verb, targets, function(path, new_path)
      return in_the_way(root, path, new_path)
    end, function(paths)
      return obstructed(root, paths)
    end)
    if #plans == 0 then notify.warn(table.concat(skipped, "\n")) end
    return plans, skipped
  end
  local plans, skipped = plan()
  if #plans == 0 then return end
  if verb ~= "discard" then
    run_plans(plans, skipped)
    return
  end
  require("ui.kit").confirm({
    question = discard_question(plans),
    choices = { "Discard", "Cancel" },
    default = 2,
    on_answer = function(choice)
      if choice ~= "Discard" or not still_shows(root) then return end
      -- Looked at again: a file may have come into the way while the question stood.
      plans, skipped = plan()
      if #plans > 0 then run_plans(plans, skipped) end
    end,
  })
end

--- Open the commit buffer for what is staged (`amend`: replace the last
--- commit, its message filled in). The panel reloads after the commit.
---@param amend boolean
function M.commit(amend)
  if not valid() then return end
  require("gitsuite.features.ui.panel.commit").open(S.root, {
    amend = amend,
    staged = S.by.staged,
    on_done = M.refresh,
  })
end

--- Run `start(root, done)` as the panel's one action: nothing else runs
--- meanwhile, and the panel reloads once it is done.
---@param start fun(root: string, done: fun(ok: boolean))
local function run_op(start)
  if not valid() then return end
  if S.busy then
    notify.warn("Still working on the last action")
    return
  end
  S.busy = true
  local root = S.root
  start(root, function()
    if S and S.root == root then
      S.busy = false
      M.refresh()
    end
  end)
end

--- Stage everything: every change, deletion and untracked file of the work tree. A conflicted file
--- that still holds conflict markers is left out and named.
function M.stage_all()
  if not valid() or S.busy then return end
  local by = S.by
  if #by.unstaged + #by.untracked + #by.conflicts == 0 then
    notify.info("Nothing to stage")
    return
  end
  run_op(ops.stage_all)
end

--- Push, pull (fast-forward only) or fetch the panel's repository.
---@param verb "push"|"pull"|"fetch"
function M.net(verb)
  run_op(function(root, done)
    ops.net(root, verb, done)
  end)
end

---@return Gitsuite.Panel.Operation|nil
local function stopped_op()
  if valid() and S.op then return S.op end
  notify.info("No merge, rebase, cherry-pick or revert is in progress")
  return nil
end

--- Continue the merge, rebase, ... that stopped, once nothing is left to resolve.
function M.continue_op()
  local op = stopped_op()
  if not op then return end
  local conflicts = S.by.conflicts
  run_op(function(root, done)
    ops.continue(root, op, conflicts, done)
  end)
end

--- Abort the merge, rebase, ... that stopped (asks first).
function M.abort_op()
  local op = stopped_op()
  if not op then return end
  local label = "Abort " .. op.kind
  local root = S.root
  require("ui.kit").confirm({
    question = ("Abort the %s? The work tree and the index go back to where it started; "):format(
      op.kind
    ) .. "every conflict resolved so far is lost.",
    choices = { label, "Cancel" },
    default = 2,
    kind = "danger",
    on_answer = function(choice)
      if choice ~= label or not still_shows(root) then return end
      if S.op and S.op.kind == op.kind then
        run_op(function(dir, done)
          ops.abort(dir, op, done)
        end)
      end
    end,
  })
end

--- Ask whether to continue or abort the merge, rebase, ... that stopped.
function M.op_menu()
  local op = stopped_op()
  if not op then return end
  local root = S.root
  require("ui.kit").confirm({
    question = ("%s: continue or abort?"):format((op.label:gsub("^%l", string.upper))),
    choices = { "Continue", "Abort", "Cancel" },
    default = 1,
    on_answer = function(choice)
      if choice ~= "Continue" and choice ~= "Abort" then return end
      if not still_shows(root) then return end
      if choice == "Continue" then
        M.continue_op()
      elseif choice == "Abort" then
        M.abort_op()
      end
    end,
  })
end

--- Open the log panel of the same repository in place of this panel.
function M.log()
  if not valid() then return end
  require("gitsuite.features.ui.log").open(S.root)
end

--- Close the panel (both floats).
function M.close()
  if S then
    local layout = S.layout
    S = nil ---@diagnostic disable-line: cast-local-type
    pcall(api.nvim_del_augroup_by_name, AUGROUP)
    layout.close()
  end
end

--- The window a file is opened in: `win` when it is an ordinary editor window,
--- else the first ordinary one of the tab page. A float (the dashboard the
--- panel came from) or a window with `winfixbuf` cannot take another buffer.
---@param win integer|nil
---@return integer|nil
function M._editor_window(win)
  local function usable(w)
    return w
      and api.nvim_win_is_valid(w)
      and api.nvim_win_get_config(w).relative == ""
      and not vim.wo[w].winfixbuf
  end
  if usable(win) then return win end
  for _, w in ipairs(api.nvim_tabpage_list_wins(0)) do
    if usable(w) then return w end
  end
  return nil
end

--- Open the file under the cursor in the window the panel was opened from
--- (or the first ordinary window), closing the panel; on a section header,
--- fold it instead.
---@param keep boolean add it to the buffer list only, keep the panel open
local function open_file(keep)
  local item = item_at_cursor()
  if not item then return end
  if item.kind == "header" then
    if not keep then
      S.collapsed[item.section] = not S.collapsed[item.section]
      draw()
    end
    return
  end
  local path = abs_path(item.entry)
  if not vim.uv.fs_stat(path) then
    notify.warn(("%s is deleted in the work tree"):format(item.entry.path))
    return
  end
  if keep then
    literal.ex("badd", path)
    notify.info(("Added %s to the buffer list"):format(item.entry.path))
    return
  end
  local conflicted = item.section == "conflicts"
  local win = M._editor_window(S.origin_win)
  M.close()
  if win then
    api.nvim_set_current_win(win)
    literal.ex("edit", path)
  else
    literal.ex("split", path)
  end
  if conflicted and require("gitsuite.config").get().features.conflict then
    -- A buffer loaded before gets no BufReadPost, so the conflict keys are bound here.
    local regions =
      require("gitsuite.bindings.autocmds").attach_conflict(api.nvim_get_current_buf())
    if regions[1] then api.nvim_win_set_cursor(0, { regions[1].start_line + 1, 0 }) end
  end
end

---@param keys string
local function scroll_preview(keys)
  if valid() then
    api.nvim_win_call(S.preview.winid, function()
      vim.cmd("normal! " .. vim.keycode(keys))
    end)
  end
end

---@param verb "stage"|"unstage"|"discard"
---@return fun() normal
---@return fun() visual
local function verb_runners(verb)
  return function()
    local lnum = api.nvim_win_get_cursor(0)[1]
    M.act(verb, lnum, lnum)
  end, function()
    local first, last = vim.fn.line("v"), vim.fn.line(".")
    if first > last then
      first, last = last, first
    end
    api.nvim_feedkeys(vim.keycode("<Esc>"), "n", false)
    M.act(verb, first, last)
  end
end

local stage_n, stage_x = verb_runners("stage")
local unstage_n, unstage_x = verb_runners("unstage")
local discard_n, discard_x = verb_runners("discard")

---Forward declaration: `?` lists `KEYS`.
local show_help

--- Every key of the panel, in one table: the mappings, the footer legend and
--- the `?` list are all built from it, so they cannot drift apart.
--- `when`: the footer shows the label only while it holds.
---@type Gitsuite.Ui.Key[]
local KEYS = {
  {
    id = "stage",
    keys = { "s" },
    label = "s Stage",
    desc = "Stage the file, every file of the section, or the selection",
    run = stage_n,
    visual = stage_x,
  },
  {
    id = "unstage",
    keys = { "u" },
    label = "u Unstage",
    desc = "Unstage the file, the section, or the selection",
    run = unstage_n,
    visual = unstage_x,
  },
  {
    id = "discard",
    keys = { "x" },
    label = "x Discard",
    desc = "Discard the changes of the file, the section, or the selection (asks first)",
    run = discard_n,
    visual = discard_x,
  },
  {
    id = "stage_all",
    keys = { "a" },
    label = "a Stage all",
    desc = "Stage every change of the work tree, except files with conflict markers left in them",
    run = M.stage_all,
  },
  {
    id = "commit",
    keys = { "c" },
    label = "c Commit",
    desc = "Commit what is staged: write the message, :w commits, :q! drops it",
    run = function()
      M.commit(false)
    end,
  },
  {
    id = "amend",
    keys = { "A" },
    desc = "Amend the last commit: its message filled in, the staged changes added",
    run = function()
      M.commit(true)
    end,
  },
  {
    id = "open",
    keys = { "<CR>", "<2-LeftMouse>" },
    label = "<CR> Open",
    desc = "Open the file in the editor (closes the panel); on a section: fold it",
    run = function()
      open_file(false)
    end,
  },
  {
    id = "open_keep",
    keys = { "O" },
    desc = "Add the file to the buffer list and keep the panel open",
    run = function()
      open_file(true)
    end,
  },
  {
    id = "toggle_section",
    keys = { "<Tab>" },
    desc = "Fold or unfold the section under the cursor",
    run = function()
      local item = item_at_cursor()
      if item then
        S.collapsed[item.section] = not S.collapsed[item.section]
        draw()
      end
    end,
  },
  {
    id = "scroll_down",
    keys = { "<C-d>" },
    desc = "Scroll the preview down",
    run = function()
      scroll_preview("<C-d>")
    end,
  },
  {
    id = "scroll_up",
    keys = { "<C-u>" },
    desc = "Scroll the preview up",
    run = function()
      scroll_preview("<C-u>")
    end,
  },
  {
    id = "op_menu",
    keys = { "m" },
    label = "m Continue/abort",
    when = function()
      return S ~= nil and S.op ~= nil
    end,
    desc = "Continue or abort the merge, rebase, cherry-pick or revert that stopped",
    run = M.op_menu,
  },
  {
    id = "pull",
    keys = { "p" },
    desc = "Pull the current branch from its upstream (fast-forward only)",
    run = function()
      M.net("pull")
    end,
  },
  {
    id = "push",
    keys = { "P" },
    desc = "Push the current branch",
    run = function()
      M.net("push")
    end,
  },
  {
    id = "fetch",
    keys = { "f" },
    desc = "Fetch every remote",
    run = function()
      M.net("fetch")
    end,
  },
  {
    id = "log",
    keys = { "l" },
    label = "l Log",
    desc = "Go to the log panel of this repository",
    run = function()
      M.log()
    end,
  },
  { id = "reload", keys = { "R" }, desc = "Reload", run = M.refresh },
  {
    id = "close",
    keys = { "q", "<Esc>" },
    label = "q Close",
    desc = "Close the panel",
    run = M.close,
  },
  {
    id = "help",
    keys = { "?" },
    label = "? Keys",
    desc = "Show every key",
    run = function()
      show_help()
    end,
  },
}

--- `KEYS` with the keys of `panel.keymaps`.
---@return Gitsuite.Ui.Key[]
local function panel_keys()
  return keytable.resolve(KEYS, "panel", require("gitsuite.config").get().panel.keymaps)
end

show_help = function()
  keytable.help(panel_keys(), "Status panel keys", "GitSuite Status Panel Keys")
end

footer_chunks = function()
  return keytable.footer(panel_keys(), "GitsuitePanelKey", "GitsuitePanelMuted")
end

--- The key table, for the docs and the tests.
---@return { keys: string[], label?: string, desc: string, visual: boolean }[]
function M.keys()
  return keytable.list(panel_keys())
end

-- =========================================================
-- Opening
-- =========================================================

---@param root string
---@param origin_win integer
local function mount(root, origin_win)
  define_highlights()
  local layout = require("ui.kit.layout").mount({
    width = 0.9,
    height = 0.85,
    gap = 0,
    rows = {
      {
        cols = {
          { name = "files", width = 0.4 },
          { name = "preview" },
        },
      },
    },
  }, {
    enter = "files",
    slot = {
      files = {
        title = " " .. repo_name(root) .. " ",
        filetype = "gitsuite-panel",
        wo = { cursorline = true, wrap = false },
      },
      preview = { filetype = "diff", focusable = false, wo = { wrap = false } },
    },
  })
  local files, preview = layout.slots.files, layout.slots.preview
  if not files or not preview then
    layout.close()
    notify.error("ui panel: could not open the panel windows")
    return
  end
  S = {
    root = root,
    layout = layout,
    files = files,
    preview = preview,
    origin_win = origin_win,
    by = { conflicts = {}, staged = {}, unstaged = {}, untracked = {} },
    items = {},
    collapsed = {},
    head = "…",
    loading = false,
    reload_again = false,
    busy = false,
    preview_seq = 0,
    preview_key = nil,
  }
  local this = S
  files:on_close(function()
    if S == this then
      S = nil ---@diagnostic disable-line: cast-local-type
      pcall(api.nvim_del_augroup_by_name, AUGROUP)
    end
  end)
  keytable.attach(panel_keys(), files.bufnr)
  put_lines(files, { "", "  Reading the status of " .. root .. " …" })

  local group = api.nvim_create_augroup(AUGROUP, { clear = true })
  api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = files.bufnr,
    callback = schedule_preview,
    desc = "gitsuite.nvim: status panel preview",
  })
  api.nvim_create_autocmd({ "FocusGained", "BufWritePost" }, {
    group = group,
    callback = function()
      M.refresh()
    end,
    desc = "gitsuite.nvim: reload the status panel",
  })
  -- replacer.nvim writes files without a buffer write; its run-end event (one per run, `applied` says
  -- whether a spot was written) is the only sign the work tree moved. Listening needs no replacer.nvim:
  -- the pattern is just a name. `M.refresh` folds a burst of runs into one reload plus one more.
  api.nvim_create_autocmd("User", {
    group = group,
    pattern = "ReplacerDone",
    callback = function(args)
      local data = type(args.data) == "table" and args.data or {}
      if data.applied then M.refresh() end
    end,
    desc = "gitsuite.nvim: reload the status panel after a :Replace run wrote files",
  })
  ops.session_note()
  M.refresh()
end

--- The repository of this panel when its list has the focus, else nil.
---@return string|nil
function M.focused_root()
  if valid() and api.nvim_get_current_buf() == S.files.bufnr then return S.root end
  return nil
end

--- The other panel (status or log) when it is open: opening this one closes it,
--- and takes over its repository and the window it was opened from.
---@return table|nil module
local function other_panel()
  local other = package.loaded["gitsuite.features.ui.log"]
  return (other and other.state()) and other or nil
end

---@param dir string|nil
---@return string|nil dir to start from
---@return string|nil err
local function start_dir(dir)
  if dir == nil or dir == "" then
    -- From inside the panel or the log panel it stays on that panel's repository.
    local root = M.focused_root() or (other_panel() and other_panel().focused_root())
    if root then return root, nil end
  end
  if dir ~= nil and dir ~= "" then
    local d = literal.path(dir)
    local stat = vim.uv.fs_stat(d)
    if not stat then return nil, "not a directory: " .. dir end
    return stat.type == "directory" and d or vim.fs.dirname(d), nil
  end
  local name = api.nvim_buf_get_name(0)
  if name ~= "" and vim.bo.buftype == "" then
    local parent = vim.fs.dirname(name)
    if vim.uv.fs_stat(parent) then return parent, nil end
  end
  return vim.fn.getcwd(), nil
end

--- Open the status panel for the repository containing `dir`, else the current
--- buffer's file, else the cwd. With a panel already open, focus and reload it
--- (for a different repository: close it and open the new one).
---@param dir? string a real path: `$NAME` in it is a name (a typed one is expanded by the command)
function M.open(dir)
  local from, err = start_dir(dir)
  if not from then
    notify.error("ui panel: " .. err)
    return
  end
  local other = other_panel()
  local origin_win = other and other.state().origin_win or api.nvim_get_current_win()
  -- One of the two panels at a time, and the one asked for last: a slow answer opens nothing.
  local latest = gitq.ticket("ui-panel.open")
  gitq.run({ "rev-parse", "--show-toplevel" }, { dir = from, read_only = true }, function(res)
    if not latest() then return end
    local root = gitq.line(res)
    if not root then
      notify.error("ui panel: " .. gitq.failure(res, "not inside a git repository: " .. from))
      return
    end
    root = literal.path(root)
    if valid() then
      if S.root == root then
        S.files:focus()
        M.refresh()
        return
      end
      origin_win = S.origin_win
      M.close()
    end
    other = other_panel()
    if other then other.close() end
    mount(root, origin_win)
  end)
end

return M
