---@module 'gitsuite.state.commit_times'
---@brief Remembers the commit time of each repository's HEAD across scans and sessions.
---@description
--- `git status` names the commit HEAD points at, not its date, so the dashboard
--- needs a second `git log` per repository for the "last commit" column. The date
--- of a given commit never changes, so it is remembered here together with the
--- hash it belongs to: a scan asks git again only for a repository whose HEAD
--- moved. An entry can therefore be out of use, never wrong.
---
--- A cache in the strict sense: a missing, unreadable or damaged file costs one
--- `git log` per repository again and nothing else.

local json = require("lib.nvim.fs.json")
local comparison_key = require("gitsuite.util.repos").comparison_key

---@class GitSuiteCommitTimeEntry
---@field oid string Full hash of the commit
---@field ts integer Its committer date (Unix time)

---@class GitSuiteCommitTimesState
local M = {}

---@type table<string, GitSuiteCommitTimeEntry>|nil
local entries
---Entries set since the last `flush`.
---@type table<string, GitSuiteCommitTimeEntry>
local pending = {}

---@return string
local function state_path()
  return vim.fs.joinpath(vim.fn.stdpath("cache"), "gitsuite", "commit_times.json")
end

---@return table<string, GitSuiteCommitTimeEntry>
local function read_file()
  local data = json.read(state_path())
  local out = {}
  if type(data) ~= "table" then return out end
  for key, e in pairs(data) do
    if type(e) == "table" and type(e.oid) == "string" and type(e.ts) == "number" then
      out[key] = { oid = e.oid, ts = e.ts }
    end
  end
  return out
end

---The remembered commit time of `repo` if its HEAD is still at `oid`.
---@param repo string Absolute repository path
---@param oid string Full hash HEAD points at
---@return integer|nil ts
function M.get(repo, oid)
  entries = entries or read_file()
  local e = entries[comparison_key(repo)]
  if e and e.oid == oid then return e.ts end
  return nil
end

---@param repo string Absolute repository path
---@param oid string Full hash of the commit `ts` belongs to
---@param ts integer
---@return nil
function M.set(repo, oid, ts)
  entries = entries or read_file()
  local key = comparison_key(repo)
  local e = { oid = oid, ts = ts }
  entries[key] = e
  pending[key] = e
end

---Writes what `set` collected. Reads the file again first, so another Neovim's
---entries are kept.
---@return nil
function M.flush()
  if next(pending) == nil then return end
  local data = read_file()
  for key, e in pairs(pending) do
    data[key] = e
  end
  pending = {}
  entries = data
  pcall(function()
    vim.fn.mkdir(vim.fs.dirname(state_path()), "p")
    json.write(state_path(), data)
  end)
end

---Drops the in-memory state (the specs).
---@return nil
function M.reset()
  entries, pending = nil, {}
end

return M
