---@module 'gitsuite.features.ui.log'
--- `:Git ui log [dir]` -- the log panel: what lazygit's commits view showed,
--- inside Neovim, read-only. Two floats side by side: the commits of the
--- current branch (short sha, graph, refs, subject, author, age) and a preview
--- of the commit or file under the cursor.
---
--- The history is read a page at a time (`model.PAGE` commits); the next page
--- comes when the cursor nears the end. A commit unfolds its changed files; a
--- file opens its diff in that commit in diff.nvim. `s` goes to the status
--- panel of the same repository (whose `l` comes back here).
---
--- Nothing here changes the repository: no reset, revert or cherry-pick (the
--- plan's scope; `:Git ui lazygit` still does those).

local gitq = require("gitsuite.util.gitq")
local keytable = require("gitsuite.features.ui.keytable")
local literal = require("gitsuite.util.literal")
local model = require("gitsuite.features.ui.log.model")
local notify = require("gitsuite.util.notify")
local repo_name = require("gitsuite.util.repos").name

local api = vim.api

local M = {}

local NS = api.nvim_create_namespace("gitsuite_log")
local AUGROUP = "gitsuite_log"

--- The longest preview drawn; a bigger one is cut with a note.
local PREVIEW_MAX_LINES = 3000
--- Cap on what git may print for one preview.
local PREVIEW_MAX_BYTES = 4 * 1024 * 1024
--- Delay between the cursor resting on a line and its preview being asked for.
local PREVIEW_DELAY_MS = 60
--- Deadline of one page of the log: a cold cache of a large repository needs
--- more than gitq's default for a quick query.
local LOG_TIMEOUT_MS = 60000
--- git answers in the language of the user otherwise.
local C_LOCALE = { LC_ALL = "C", LANGUAGE = "C" }
--- The next page is read once the cursor is this close to the last line.
local MORE_MARGIN = 20

---@class Gitsuite.Log.State
---@field root string repository root
---@field layout { slots: table<string, Lib.UI.Kit.Surface>, close: fun() }
---@field list Lib.UI.Kit.Surface
---@field preview Lib.UI.Kit.Surface
---@field origin_win integer the window that was current when the panel opened
---@field rows Gitsuite.Log.Row[]
---@field seen table<string, boolean> shas already listed (a page boundary that moved is not listed twice)
---@field graph_state Gitsuite.Log.GraphState
---@field graph boolean the graph column is shown
---@field items Gitsuite.Log.Item[]
---@field expanded table<string, boolean>
---@field files table<string, Gitsuite.Log.File[]|string>
---@field remotes table<string, boolean>
---@field head string branch of the title
---@field gen integer bumped by a reload: answers of an older one are dropped
---@field loading boolean a page is being read
---@field done boolean the history is read to its end
---@field err string|nil the last page failed
---@field busy boolean a diff is being prepared
---@field preview_seq integer
---@field preview_key string|nil

---The open panel; nil while it is closed. Whatever runs later (a timer, an answer of git) asks `valid()` first.
---@type Gitsuite.Log.State
local S

local HL_LINKS = {
  GitsuiteLogSha = "Identifier",
  GitsuiteLogGraph = "Comment",
  GitsuiteLogHead = "Title",
  GitsuiteLogBranch = "String",
  GitsuiteLogRemote = "Constant",
  GitsuiteLogTag = "Type",
  GitsuiteLogMuted = "Comment",
  GitsuitePanelModified = "Changed",
  GitsuitePanelAdded = "Added",
  GitsuitePanelDeleted = "Removed",
  GitsuitePanelRenamed = "Special",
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
  return S ~= nil and S.list:is_valid() and S.preview:is_valid()
end

--- Whether the panel has nothing in flight: no page, no diff, no git query.
--- What a test waits for after a key.
---@return boolean
function M.idle()
  return (S == nil or (not S.loading and not S.busy)) and gitq.idle()
end

--- The open panel's state, for tests; nil when closed.
---@return Gitsuite.Log.State|nil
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

---@return Gitsuite.Log.Item|nil
local function item_at_cursor()
  return S.items[api.nvim_win_get_cursor(S.list.winid)[1]]
end

--- The preview of the line under the cursor. Late answers for a line the
--- cursor already left are dropped (`gitq.ticket`).
local function show_preview()
  if not valid() then return end
  local item = item_at_cursor()
  local args = model.preview_args(item)
  local key = args and table.concat(args, "\0") or "-"
  if key == S.preview_key then return end
  S.preview_key = key
  if not args then
    put_lines(S.preview, { "", "  Move the cursor onto a commit or a file to see it." })
    vim.bo[S.preview.bufnr].filetype = ""
    return
  end
  local still = gitq.ticket("log-preview")
  put_lines(S.preview, { "", "  …" })
  gitq.run(
    args,
    { dir = S.root, read_only = true, max_output_bytes = PREVIEW_MAX_BYTES },
    function(res)
      if not still() or not valid() then return end
      local lines
      if res.code ~= 0 then
        lines = { gitq.failure(res, vim.trim(res.stderr or "git show failed")) }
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
      vim.bo[S.preview.bufnr].filetype = "git"
      api.nvim_win_set_cursor(S.preview.winid, { 1, 0 })
    end
  )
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

--- Draw the rows into the list float, keeping the cursor on the same commit
--- (or file) across the redraw.
local function draw()
  if not valid() then return end
  local cursor = api.nvim_win_get_cursor(S.list.winid)[1]
  local old = S.items[cursor]
  local lines, items, hls = model.render(S.rows, {
    width = api.nvim_win_get_width(S.list.winid),
    graph = S.graph,
    remotes = S.remotes,
    expanded = S.expanded,
    files = S.files,
    now = os.time(),
    done = S.done,
    loading = S.loading,
    err = S.err,
  })
  S.items = items
  put_lines(S.list, lines)
  api.nvim_buf_clear_namespace(S.list.bufnr, NS, 0, -1)
  for _, h in ipairs(hls) do
    local text = lines[h.line + 1] or ""
    api.nvim_buf_set_extmark(S.list.bufnr, NS, h.line, h.col_start, {
      end_col = h.col_end == -1 and #text or math.min(h.col_end, #text),
      hl_group = h.group,
    })
  end
  api.nvim_win_set_cursor(S.list.winid, { model.locate(items, old, cursor), 0 })
  S.list:set_title((" %s · log · %s "):format(repo_name(S.root), S.head))
  keytable.set_footer(S.list.winid, footer_chunks())
  S.preview_key = nil
  schedule_preview()
end

-- =========================================================
-- Loading
-- =========================================================

--- Read the next page of the log (the first one after a reload).
local function load_page()
  if not valid() or S.loading or S.done or S.err then return end
  S.loading = true
  local gen, root = S.gen, S.root
  require("lib.nvim.git").log_async(nil, {
    dir = root,
    max_count = model.PAGE,
    skip = #S.rows,
    timeout_ms = LOG_TIMEOUT_MS,
    env = C_LOCALE, -- the message about a branch without commits is matched below
  }, function(entries, err)
    vim.schedule(function()
      if not valid() or S.gen ~= gen then return end
      S.loading = false
      if not entries then
        -- A branch without commits is not an error: there is nothing to list.
        if tostring(err):find("does not have any commits", 1, true) then
          S.done = true
        else
          S.err = "git log failed: " .. tostring(err)
        end
        draw()
        return
      end
      if #entries < model.PAGE then S.done = true end
      for _, e in ipairs(entries) do
        if not S.seen[e.sha] then
          S.seen[e.sha] = true
          S.rows[#S.rows + 1] = { entry = e, graph = model.graph_row(S.graph_state, e) }
        end
      end
      draw()
    end)
  end)
  draw()
end

--- Read the next page when the cursor is near the end of what is listed.
local function more_if_near_end()
  if not valid() or S.done or S.loading or S.err then return end
  local lnum = api.nvim_win_get_cursor(S.list.winid)[1]
  if lnum >= #S.items - MORE_MARGIN then load_page() end
end

--- Read the log again from the start, with the branch and the remotes.
function M.refresh()
  if not valid() then return end
  S.gen = S.gen + 1
  S.rows, S.seen, S.graph_state = {}, {}, model.graph_new()
  -- `S.files` stays: a commit's files never change, and an unfolded commit keeps them.
  S.done, S.err, S.loading = false, nil, false
  local gen, root = S.gen, S.root
  gitq.all({
    { args = { "rev-parse", "--abbrev-ref", "HEAD" }, opts = { dir = root, read_only = true } },
    { args = { "remote" }, opts = { dir = root, read_only = true } },
  }, function(res)
    if not valid() or S.gen ~= gen then return end
    local head = gitq.line(res[1]) or "?"
    S.head = head == "HEAD" and "detached" or head
    S.remotes = {}
    if res[2].code == 0 then
      for _, name in ipairs(vim.split(res[2].stdout or "", "\n", { trimempty = true })) do
        S.remotes[vim.trim(name)] = true
      end
    end
    draw()
  end)
  load_page()
end

-- =========================================================
-- Actions
-- =========================================================

--- Fold or unfold the changed files of `row`'s commit; the first unfold reads them.
---@param row Gitsuite.Log.Row
local function toggle(row)
  local sha = row.entry.sha
  S.expanded[sha] = not S.expanded[sha] or nil
  -- Read when not read yet, or when the last read failed (a note other than "…").
  if S.expanded[sha] and type(S.files[sha]) ~= "table" and S.files[sha] ~= "…" then
    S.files[sha] = "…"
    local root = S.root
    gitq.run(model.files_args(row.entry), { dir = root, read_only = true }, function(res)
      if not valid() or S.root ~= root then return end
      if res.code == 0 then
        S.files[sha] = model.parse_files(res.stdout or "")
      else
        S.files[sha] = gitq.failure(res, vim.trim(res.stderr or "git diff-tree failed"))
      end
      draw()
    end)
  end
  draw()
end

--- Copy the full sha of the commit under the cursor into the unnamed register
--- and onto the clipboard; the message comes once the clipboard has answered.
function M.copy_sha()
  if not valid() then return end
  local item = item_at_cursor()
  if not item or not item.row then return end
  local sha = item.row.entry.sha
  require("gitsuite.util.copy").copy(sha, function(ok, failure)
    if ok then
      notify.info("Copied " .. sha:sub(1, 7))
    else
      notify.warn(sha:sub(1, 7) .. " " .. failure)
    end
  end)
end

--- Show or hide the graph column.
function M.toggle_graph()
  if not valid() then return end
  S.graph = not S.graph
  draw()
end

--- A read-only scratch buffer holding one side of a diff.
---@param name string
---@param content string
---@return integer bufnr
local function side_buffer(name, content)
  local lines = vim.split(content, "\n", { plain = true })
  if lines[#lines] == "" then lines[#lines] = nil end
  for i, l in ipairs(lines) do
    lines[i] = l:gsub("\r$", "")
  end
  local buf = api.nvim_create_buf(false, true)
  pcall(api.nvim_buf_set_name, buf, name)
  api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  return buf
end

--- Open the diff of the file under the cursor in its commit in diff.nvim:
--- both versions are read (`git show`), handed over as two buffers, and the
--- panel closes. A binary file is named instead.
---@param item Gitsuite.Log.Item
local function open_diff(item)
  local ok, diff = pcall(require, "diff")
  if not ok then
    notify.error("ui log: diff.nvim is not installed")
    return
  end
  if S.busy then return end
  local entry, file = item.row.entry, item.file
  local old, new = model.sides(entry, file)
  local sides = { old, new }
  local content = { "", "" }
  local pending, failed = 2, nil
  local root, origin_win = S.root, S.origin_win
  S.busy = true
  local function finish()
    pending = pending - 1
    if pending > 0 then return end
    if S and S.root == root then S.busy = false end
    if failed then
      notify.error("ui log: " .. failed)
      return
    end
    if content[1]:find("\0", 1, true) or content[2]:find("\0", 1, true) then
      notify.info(("%s is a binary file"):format(file.path))
      return
    end
    local function name(side, fallback)
      return ("gitsuite://%s/%s"):format(side and side.rev:sub(1, 7) or fallback, file.path)
    end
    local a = side_buffer(name(old, "empty"), content[1])
    local b = side_buffer(name(new, "deleted"), content[2])
    if S and S.root == root then M.close() end
    local win = require("gitsuite.features.ui.panel")._editor_window(origin_win)
    if win then api.nvim_set_current_win(win) end
    diff.run({ source = a, target = b }, {
      on_done = function()
        -- diff.nvim copied both sides into buffers of its own.
        for _, buf in ipairs({ a, b }) do
          if api.nvim_buf_is_valid(buf) then pcall(api.nvim_buf_delete, buf, { force = true }) end
        end
      end,
    })
  end
  local git = require("lib.nvim.git")
  -- Not ipairs: a missing side (an added or a deleted file) is a nil in the list.
  for i = 1, 2 do
    local side = sides[i]
    if side then
      git.show_async(side.rev, side.path, { dir = root }, function(text, err)
        vim.schedule(function()
          if text then
            content[i] = text
          else
            failed = failed or err or ("git show %s:%s failed"):format(side.rev, side.path)
          end
          finish()
        end)
      end)
    else
      vim.schedule(finish)
    end
  end
end

--- `<CR>`: a commit folds or unfolds its files, a file opens its diff.
function M.open_item()
  if not valid() then return end
  local item = item_at_cursor()
  if not item or not item.row then return end
  if item.kind == "file" then
    open_diff(item)
  elseif item.kind == "commit" then
    toggle(item.row)
  end
end

--- `<Tab>`: fold or unfold the commit under the cursor (on a file: its commit).
function M.toggle_item()
  if not valid() then return end
  local item = item_at_cursor()
  if item and item.row then toggle(item.row) end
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

--- Open the status panel of the same repository in place of the log.
function M.status()
  if not valid() then return end
  require("gitsuite.features.ui.panel").open(S.root)
end

---@param keys string
local function scroll_preview(keys)
  if valid() then
    api.nvim_win_call(S.preview.winid, function()
      vim.cmd("normal! " .. vim.keycode(keys))
    end)
  end
end

---Forward declaration: `?` lists `KEYS`.
local show_help

---@type Gitsuite.Ui.Key[]
local KEYS = {
  {
    keys = { "<CR>", "<2-LeftMouse>" },
    label = "<CR> Files/diff",
    desc = "On a commit: show or hide its changed files; on a file: open its diff in diff.nvim (closes the panel)",
    run = M.open_item,
  },
  {
    keys = { "<Tab>" },
    desc = "Show or hide the changed files of the commit under the cursor",
    run = M.toggle_item,
  },
  {
    keys = { "y" },
    label = "y Copy SHA",
    desc = "Copy the full sha of the commit under the cursor",
    run = M.copy_sha,
  },
  { keys = { "t" }, desc = "Show or hide the graph", run = M.toggle_graph },
  {
    keys = { "s" },
    label = "s Status",
    desc = "Go to the status panel of this repository",
    run = M.status,
  },
  {
    keys = { "<C-d>" },
    desc = "Scroll the preview down",
    run = function()
      scroll_preview("<C-d>")
    end,
  },
  {
    keys = { "<C-u>" },
    desc = "Scroll the preview up",
    run = function()
      scroll_preview("<C-u>")
    end,
  },
  { keys = { "R" }, desc = "Read the log again", run = M.refresh },
  { keys = { "q", "<Esc>" }, label = "q Close", desc = "Close the panel", run = M.close },
  {
    keys = { "?" },
    label = "? Keys",
    desc = "Show every key",
    run = function()
      show_help()
    end,
  },
}

show_help = function()
  keytable.help(KEYS, "Log panel keys", "GitSuite Log Panel Keys")
end

footer_chunks = function()
  return keytable.footer(KEYS, "GitsuitePanelKey", "GitsuitePanelMuted")
end

--- The key table, for the docs and the tests.
---@return { keys: string[], label?: string, desc: string, visual: boolean }[]
function M.keys()
  return keytable.list(KEYS)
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
    rows = { { cols = { { name = "list", width = 0.55 }, { name = "preview" } } } },
  }, {
    enter = "list",
    slot = {
      list = {
        title = " " .. repo_name(root) .. " · log ",
        filetype = "gitsuite-log",
        wo = { cursorline = true, wrap = false },
      },
      preview = { filetype = "git", focusable = false, wo = { wrap = false } },
    },
  })
  local list, preview = layout.slots.list, layout.slots.preview
  if not list or not preview then
    layout.close()
    notify.error("ui log: could not open the panel windows")
    return
  end
  local graph = require("gitsuite.config").get().panel.log_graph
  S = {
    root = root,
    layout = layout,
    list = list,
    preview = preview,
    origin_win = origin_win,
    rows = {},
    seen = {},
    graph_state = model.graph_new(),
    graph = graph ~= false,
    items = {},
    expanded = {},
    files = {},
    remotes = {},
    head = "…",
    gen = 0,
    loading = false,
    done = false,
    err = nil,
    busy = false,
    preview_seq = 0,
    preview_key = nil,
  }
  local this = S
  list:on_close(function()
    if S == this then
      S = nil ---@diagnostic disable-line: cast-local-type
      pcall(api.nvim_del_augroup_by_name, AUGROUP)
    end
  end)
  keytable.attach(KEYS, list.bufnr)

  local group = api.nvim_create_augroup(AUGROUP, { clear = true })
  api.nvim_create_autocmd("CursorMoved", {
    group = group,
    buffer = list.bufnr,
    callback = function()
      schedule_preview()
      more_if_near_end()
    end,
    desc = "gitsuite.nvim: log panel preview and paging",
  })
  require("gitsuite.features.ui.panel.ops").session_note()
  M.refresh()
end

--- The repository of this panel when its list has the focus, else nil.
---@return string|nil
function M.focused_root()
  if valid() and api.nvim_get_current_buf() == S.list.bufnr then return S.root end
  return nil
end

--- The other panel (status or log) when it is open: opening this one closes it,
--- and takes over its repository and the window it was opened from.
---@return table|nil module
local function other_panel()
  local other = package.loaded["gitsuite.features.ui.panel"]
  return (other and other.state()) and other or nil
end

---@param dir string|nil
---@return string|nil dir to start from
---@return string|nil err
local function start_dir(dir)
  if dir == nil or dir == "" then
    -- From inside the log or the status panel it stays on that panel's repository.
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

--- Open the log panel for the repository containing `dir`, else the current
--- buffer's file, else the cwd. With a log panel already open, focus and
--- reload it (for a different repository: close it and open the new one).
---@param dir? string a real path: `$NAME` in it is a name (a typed one is expanded by the command)
function M.open(dir)
  local from, err = start_dir(dir)
  if not from then
    notify.error("ui log: " .. err)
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
      notify.error("ui log: " .. gitq.failure(res, "not inside a git repository: " .. from))
      return
    end
    root = literal.path(root)
    if valid() then
      if S.root == root then
        S.list:focus()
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
