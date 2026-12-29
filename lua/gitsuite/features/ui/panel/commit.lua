---@module 'gitsuite.features.ui.panel.commit'
--- The commit buffer of the status panel: a `gitcommit` buffer in a float;
--- `:w` (or `:wq`, `ZZ`) commits what is staged with the text as message,
--- `:q!` drops it. Opened from the panel with `c` (commit) or `A` (amend the
--- last commit, its message filled in).
---
--- The message is handed to git on stdin (`lib.nvim.git.commit_async`), so no
--- editor process and no shell are involved; hooks run as usual. A failed
--- commit (a refusing hook, nothing staged) keeps the buffer and its text.
---
--- Lines starting with `#` are left out of the message here, not by git's
--- `--cleanup=strip`: git strips by `core.commentChar`, which may not be `#`,
--- while the help lines this buffer writes always are.

local asked = require("gitsuite.util.asked")
local gitq = require("gitsuite.util.gitq")
local notify = require("gitsuite.util.notify")

local api = vim.api

local M = {}

local AUGROUP_PREFIX = "gitsuite_panel_commit_"

--- Words for the status letters in the list of staged files.
local VERB = {
  M = "modified",
  A = "new file",
  D = "deleted",
  R = "renamed",
  C = "copied",
  T = "typechange",
  U = "unmerged",
}

--- The message in `lines`: comment lines (`#`) left out, leading and trailing
--- blank lines and trailing blanks of each line removed. nil when nothing is
--- left (an empty message commits nothing).
---@param lines string[]
---@return string|nil
function M.message(lines)
  local kept = {}
  for _, l in ipairs(lines) do
    if l:sub(1, 1) ~= "#" then kept[#kept + 1] = (l:gsub("%s+$", "")) end
  end
  while #kept > 0 and kept[1] == "" do
    table.remove(kept, 1)
  end
  while #kept > 0 and kept[#kept] == "" do
    kept[#kept] = nil
  end
  if #kept == 0 then return nil end
  return table.concat(kept, "\n")
end

--- The lines a new commit buffer starts with: the prefilled message (if any),
--- then the help and the staged files as comments.
---@param prefill string|nil the message to start from (amend: the last one; a merge: MERGE_MSG)
---@param staged Gitsuite.Panel.Entry[]
---@param amend boolean
---@return string[]
function M.template(prefill, staged, amend)
  local lines = {}
  local msg = prefill and M.message(vim.split(prefill, "\n", { plain = true })) or nil
  if msg then
    vim.list_extend(lines, vim.split(msg, "\n", { plain = true }))
  else
    lines[1] = ""
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "# Write the commit message above. Lines starting with '#' are left out,"
  lines[#lines + 1] = "# an empty message commits nothing. :w commits, :q! drops the message."
  if amend then
    lines[#lines + 1] = "# This AMENDS the last commit: message and staged changes replace it."
  end
  lines[#lines + 1] = "#"
  if #staged == 0 then
    lines[#lines + 1] = "# Nothing staged" .. (amend and ": only the message changes." or ".")
  else
    lines[#lines + 1] = "# Changes to be committed:"
    for _, e in ipairs(staged) do
      local what = VERB[e.mark] or e.mark
      local path = e.orig_path and (e.orig_path .. " -> " .. e.path) or e.path
      lines[#lines + 1] = ("#\t%-11s %s"):format(what .. ":", path)
    end
  end
  return lines
end

---@class Gitsuite.Panel.Commit
---@field root string
---@field amend boolean
---@field bufnr integer
---@field winid integer|nil
---@field busy boolean
---@field head string|nil amend: the commit the message is of
---@field on_done fun()|nil
---@field left GitSuite.Asked|nil where closing the window put the user

--- Open commit buffers, by buffer number.
---@type table<integer, Gitsuite.Panel.Commit>
local open_buffers = {}

---@param root string
---@param amend boolean
---@return string
local function buffer_name(root, amend)
  return ("gitsuite://%s/%s"):format(amend and "amend" or "commit", root)
end

--- A float for `bufnr` over the middle of the editor, above the panel.
---@param bufnr integer
---@param amend boolean
---@param enter boolean
---@return integer winid
local function open_window(bufnr, amend, enter)
  local width = math.min(80, math.max(40, vim.o.columns - 8))
  local height = math.min(math.max(api.nvim_buf_line_count(bufnr) + 2, 12), vim.o.lines - 6)
  local win = api.nvim_open_win(bufnr, enter, {
    relative = "editor",
    row = math.floor((vim.o.lines - height) / 2) - 1,
    col = math.floor((vim.o.columns - width) / 2),
    width = width,
    height = height,
    border = require("gitsuite.config").get().panel.border
      or require("lib.nvim.window.border")("rounded"),
    title = amend and " Amend the last commit " or " Commit ",
    title_pos = "center",
    footer = " :w commit   :q! drop ",
    footer_pos = "center",
    zindex = 60,
  })
  vim.wo[win].wrap = true
  return win
end

--- Commit with the buffer's text. Called from `:w`; the buffer counts as
--- written at once (so `:wq` can close the window) and as modified again when
--- the commit fails, which also brings the window back.
---@param c Gitsuite.Panel.Commit
local function commit(c)
  if c.busy then
    notify.warn("commit: still committing")
    return
  end
  local msg = M.message(api.nvim_buf_get_lines(c.bufnr, 0, -1, false))
  if not msg then
    notify.warn("commit: empty message, nothing committed")
    return
  end
  -- The message is the one of `c.head`: put on a commit made (or checked out) since, it would
  -- replace that one's message and mix the two. Read from git's files, without waiting for a
  -- process, so that `:xa` still starts the commit.
  if c.amend and require("lib.nvim.git").head_hash_fast({ dir = c.root }) ~= c.head then
    notify.error(
      "commit: nothing amended, the last commit is another one than when this message was opened"
        .. " (:q! drops the message, A opens the new one's)"
    )
    return
  end
  c.busy = true
  vim.bo[c.bufnr].modified = false
  require("lib.nvim.git").commit_async(
    msg,
    { dir = c.root, amend = c.amend, cleanup = "whitespace" },
    function(ok, err, out)
      c.busy = false
      if not api.nvim_buf_is_valid(c.bufnr) then return end
      if ok then
        open_buffers[c.bufnr] = nil
        pcall(api.nvim_del_augroup_by_name, AUGROUP_PREFIX .. c.bufnr)
        if c.winid and api.nvim_win_is_valid(c.winid) then
          pcall(api.nvim_win_close, c.winid, true)
        end
        pcall(api.nvim_buf_delete, c.bufnr, { force = true })
        notify.info((out or ""):match("^[^\n]*") or "committed")
        if c.on_done then c.on_done() end
        return
      end
      vim.bo[c.bufnr].modified = true
      if not (c.winid and api.nvim_win_is_valid(c.winid)) then
        -- `:wq` closed it; who went on from there meanwhile keeps the focus.
        c.winid = open_window(c.bufnr, c.amend, c.left == nil or asked.still(c.left))
      end
      notify.error("commit failed, the message is kept:\n" .. (err or "git commit failed"))
    end
  )
end

--- Run the gates the config names (`panel.commit_gates`) against `root`.
---@param root string
---@param at GitSuite.Asked the commit window: a list of the gates never takes the focus from it
local function run_gates(root, at)
  local gates = require("gitsuite.config").get().panel.commit_gates or {}
  if #gates == 0 then return end
  local mod = require("gitsuite.features.status.gates")
  for _, name in ipairs(gates) do
    if type(mod[name]) == "function" then mod[name](root, at) end
  end
end

--- Show the commit buffer that is open already again.
---@param c Gitsuite.Panel.Commit
---@param on_done fun()|nil
---@param enter boolean
local function show_again(c, on_done, enter)
  c.on_done = on_done or c.on_done
  if not (c.winid and api.nvim_win_is_valid(c.winid)) then
    c.winid = open_window(c.bufnr, c.amend, enter)
  elseif enter then
    api.nvim_set_current_win(c.winid)
  end
end

---@param root string
---@param amend boolean
---@param staged Gitsuite.Panel.Entry[]
---@param prefill string|nil
---@param on_done fun()|nil
---@param at GitSuite.Asked where the commit was asked for
---@param head string|nil amend: the commit `prefill` is the message of
local function create(root, amend, staged, prefill, on_done, at, head)
  -- Who has moved on before git answered keeps the focus and the keys being typed.
  local enter = asked.still(at)
  -- A second `c` while git still answered the first one: its buffer is here by now.
  local existing = M.find(root, amend)
  if existing then
    show_again(existing, on_done, enter)
    return
  end
  local name = buffer_name(root, amend)
  local bufnr = api.nvim_create_buf(false, false)
  api.nvim_buf_set_name(bufnr, name)
  vim.bo[bufnr].buftype = "acwrite"
  vim.bo[bufnr].bufhidden = "hide"
  vim.bo[bufnr].swapfile = false
  api.nvim_buf_set_lines(bufnr, 0, -1, false, M.template(prefill, staged, amend))
  vim.bo[bufnr].filetype = "gitcommit"
  vim.bo[bufnr].modified = false

  ---@type Gitsuite.Panel.Commit
  local c =
    { root = root, amend = amend, bufnr = bufnr, busy = false, on_done = on_done, head = head }
  open_buffers[bufnr] = c
  name = api.nvim_buf_get_name(bufnr)
  local group = api.nvim_create_augroup(AUGROUP_PREFIX .. bufnr, { clear = true })
  api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    buffer = bufnr,
    callback = function(ev)
      -- `:w {file}` lands here too, with the name of the other file, and `:saveas {file}`, which
      -- renames the buffer first: its old name (held by a new buffer then) is given back to it.
      if ev.match ~= name then
        notify.warn("commit: nothing written; :w without a file name commits")
        vim.schedule(function()
          if not api.nvim_buf_is_valid(bufnr) or api.nvim_buf_get_name(bufnr) == name then
            return
          end
          for _, b in ipairs(api.nvim_list_bufs()) do
            if api.nvim_buf_get_name(b) == name then api.nvim_buf_delete(b, { force = true }) end
          end
          api.nvim_buf_set_name(bufnr, name)
        end)
        return
      end
      commit(c)
    end,
    desc = "gitsuite.nvim: commit with this message",
  })
  api.nvim_create_autocmd("BufWipeout", {
    group = group,
    buffer = bufnr,
    callback = function()
      open_buffers[bufnr] = nil
      pcall(api.nvim_del_augroup_by_name, AUGROUP_PREFIX .. bufnr)
    end,
  })
  -- Closing the window drops the message (`:q!`, `:q`), as git does when its
  -- editor quits without a commit. Not while a commit runs: `:wq` closes the
  -- window right after the write, and a failed commit brings it back.
  api.nvim_create_autocmd("BufWinLeave", {
    group = group,
    buffer = bufnr,
    callback = function()
      vim.schedule(function()
        if api.nvim_buf_is_valid(bufnr) and vim.fn.bufwinid(bufnr) == -1 then
          c.left = asked.here()
        end
        if c.busy or not api.nvim_buf_is_valid(bufnr) or vim.fn.bufwinid(bufnr) ~= -1 then
          return
        end
        local msg = M.message(api.nvim_buf_get_lines(bufnr, 0, -1, false))
        open_buffers[bufnr] = nil
        pcall(api.nvim_buf_delete, bufnr, { force = true })
        if msg then notify.info("commit: message dropped, nothing committed") end
      end)
    end,
    desc = "gitsuite.nvim: closing the commit buffer drops the message",
  })
  c.winid = open_window(bufnr, amend, enter)
  api.nvim_win_set_cursor(c.winid, { 1, 0 })
  if not enter then
    notify.info("commit: the message window is open, <C-w>w enters it")
  elseif not prefill or prefill == "" then
    vim.cmd("startinsert")
  end
  run_gates(root, { win = c.winid, buf = bufnr })
end

--- Whether no commit is running and no git query of this module is pending:
--- what a test waits for after `:w`.
---@return boolean
function M.idle()
  for _, c in pairs(open_buffers) do
    if c.busy then return false end
  end
  return gitq.idle()
end

--- The commit buffer of `root`, if one is open (a commit not yet written).
---@param root string
---@param amend boolean
---@return Gitsuite.Panel.Commit|nil
function M.find(root, amend)
  for _, c in pairs(open_buffers) do
    if c.root == root and c.amend == amend and api.nvim_buf_is_valid(c.bufnr) then return c end
  end
  return nil
end

--- Open the commit buffer for `root`. A commit buffer of the same repository
--- and kind that is still open (its message not yet written) is shown again
--- instead of a new one. Without `amend`, a pending merge's message
--- (`MERGE_MSG`) is filled in; with it, the last commit's message.
---@param root string
---@param opts { amend?: boolean, staged: Gitsuite.Panel.Entry[], on_done?: fun() }
function M.open(root, opts)
  local amend = opts.amend == true
  local existing = M.find(root, amend)
  if existing then
    show_again(existing, opts.on_done, true)
    return
  end
  if not amend and #opts.staged == 0 then
    notify.warn("commit: nothing staged; stage with s or a first (A amends the last commit)")
    return
  end
  local at = asked.here()
  -- Read before the message: a commit made in between makes the two differ, never match.
  local head = amend and require("lib.nvim.git").head_hash_fast({ dir = root }) or nil
  local query = amend and { "log", "-1", "--format=%B" }
    or { "rev-parse", "--git-path", "MERGE_MSG" }
  gitq.run(query, { dir = root, read_only = true }, function(res)
    if amend then
      if res.code ~= 0 then
        notify.error("commit: no commit to amend (" .. vim.trim(res.stderr or "") .. ")")
        return
      end
      create(root, true, opts.staged, res.stdout or "", opts.on_done, at, head)
      return
    end
    local prefill
    local rel = gitq.line(res)
    if rel then
      local path = rel
      if not (path:match("^%a:[/\\]") or path:sub(1, 1) == "/") then
        path = vim.fs.joinpath(root, rel)
      end
      local fd = io.open(path, "rb")
      if fd then
        prefill = fd:read("*a")
        fd:close()
      end
    end
    create(root, false, opts.staged, prefill, opts.on_done, at)
  end)
end

return M
