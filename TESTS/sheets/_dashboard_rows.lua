-- TESTS/sheets/_dashboard_rows.lua -- `_gated_remotes.lua` plus what the sheets about single rows of the dashboard need.
-- Not a sheet; a sheet's first step runs it with `dofile`, the child's working directory is the project root.
--
-- Defines, besides what `_gated_remotes.lua` does: `_G.sheet_said`, `_G.prep(dir, ...)`, `_G.repos_dir()`, `_G.clone(name)`,
-- `_G.remote(name)`, `_G.remote_commit(name, subject)`, `_G.subject(dir)`, `_G.goto_row(name)`, `_G.start(names)`.

vim.opt.shortmess:append("I")
vim.o.swapfile, vim.o.ruler, vim.o.showcmd = false, false, false
-- no hit-enter prompt from the notifications (see dashboard-fetch-on-open.sheet.lua)
_G.sheet_said = {}
if vim.fn.exists("+messagesopt") == 1 then
  vim.o.messagesopt = "wait:0,history:500"
else
  vim.notify = function(msg)
    table.insert(_G.sheet_said, tostring(msg))
  end
end
dofile("TESTS/sheets/_gated_remotes.lua")

---Run git in `dir` with a fixed identity; raises when it fails.
---@param dir string
---@param ... string
---@return string
function _G.prep(dir, ...)
  local argv = {
    "git",
    "-c",
    "user.name=sheet",
    "-c",
    "user.email=sheet@example.invalid",
    "-c",
    "commit.gpgsign=false",
    "-C",
    dir,
  }
  vim.list_extend(argv, { ... })
  local res = vim.system(argv, { text = true, timeout = 20000 }):wait()
  assert(res.code == 0, table.concat({ ... }, " ") .. ": " .. (res.stderr or ""))
  return vim.trim(res.stdout or "")
end

---The folder of the clones (a function: `v:lua` calls functions, it reads no variable).
---@return string
function _G.repos_dir()
  return _G.sheet_root .. "/repos"
end

---@param name string
---@return string
function _G.clone(name)
  return _G.sheet_root .. "/repos/" .. name
end

---@param name string
---@return string
function _G.remote(name)
  return _G.sheet_root .. "/remotes/" .. name .. ".git"
end

---A commit that is only on the remote of `name`: main moves on there.
---@param name string
---@param subject string
function _G.remote_commit(name, subject)
  local dir = _G.remote(name)
  local sha = _G.prep(dir, "commit-tree", "-p", "main", "-m", subject, "main^{tree}")
  _G.prep(dir, "update-ref", "refs/heads/main", sha)
end

---The subject of the newest commit on main.
---@param dir string
---@return string
function _G.subject(dir)
  return _G.prep(dir, "log", "-1", "--format=%s", "main")
end

---Put the cursor on the row of `name`.
---@param name string
function _G.goto_row(name)
  local w = assert(_G.dwin(), "no dashboard")
  for i, l in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)) do
    if l:find(" " .. name .. " ", 1, true) then
      vim.api.nvim_set_current_win(w)
      vim.api.nvim_win_set_cursor(w, { i, 0 })
      return
    end
  end
  error("no row " .. name)
end

---Clones of the template for `names`, every fetch free to run.
---@param names string[]
function _G.start(names)
  _G.NAMES = names
  for _, name in ipairs(names) do
    _G.make(name)
    _G.release(name)
  end
end
