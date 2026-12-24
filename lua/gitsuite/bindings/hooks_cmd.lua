---@module 'gitsuite.bindings.hooks_cmd'
---@brief The `:Git hooks ...` handlers: resolve the repositories, call `features.hooks`, show the report.

local literal = require("gitsuite.util.literal")

local M = {}

---The repository a command without `--repo` means: the buffer's, else the cwd's.
---@return string
local function current_repo()
  local name = vim.api.nvim_buf_get_name(0)
  local from = name ~= "" and vim.fs.dirname(name) or vim.fn.getcwd()
  return literal.root(from, ".git") or literal.path(vim.fn.getcwd())
end

---@param flags table<string, any> `repo` as the `DIR` type hands it over: `~` and `$VAR` are expanded already
---@return string[] repos
local function repos_for(flags)
  if flags.all then
    local repos = require("gitsuite.features.dashboard.repos")
    local base = repos.resolve_base_dir(nil)
    if not base then return {} end
    return repos.collect_repos(base)
  end
  return { flags.repo and literal.path(vim.fn.fnamemodify(flags.repo, ":p")) or current_repo() }
end

---@param text string
---@param level integer
local function say(text, level)
  require("gitsuite.util.notify").notify(text, level)
end

---@param action "install"|"uninstall"
---@param flags table<string, any>
function M.run(action, flags)
  local hooks = require("gitsuite.features.hooks")
  local repos = repos_for(flags or {})
  if #repos == 0 then
    say("hooks: no repository (set dashboard.base_dir for --all)", vim.log.levels.WARN)
    return
  end
  local ids = flags and flags.hook and { flags.hook } or nil
  local opts = { into_versioned = flags and flags["into-versioned"] == true }
  -- Asynchronous: the editor keeps running while git answers (with --all, one repository after the other), the
  -- report comes once at the end.
  local fn = action == "install" and hooks.install_async or hooks.uninstall_async
  hooks.each_async(repos, fn, ids, opts, function(results)
    local level = vim.log.levels.INFO
    for _, r in ipairs(results) do
      if r.status == "error" or r.status == "foreign" or r.status == "manual" then
        level = vim.log.levels.WARN
      end
    end
    say(hooks.format(results), level)
  end)
end

---@param repo string|nil expanded already, like `flags.repo`
function M.list(repo)
  local path = repo and literal.path(vim.fn.fnamemodify(repo, ":p")) or current_repo()
  require("gitsuite.features.hooks").inspect_async(path, function(info)
    local lines, err = M.lines_of(path, info)
    if not lines then
      say(err or ("hooks: cannot inspect " .. path), vim.log.levels.WARN)
      return
    end
    say(table.concat(lines, "\n"), vim.log.levels.INFO)
  end)
end

---The report of `:Git hooks list` for one repository (waits for git; `list` does not).
---@param path string
---@return string[]|nil lines
---@return string|nil err
function M.list_lines(path)
  return M.lines_of(path, require("gitsuite.features.hooks").inspect(path))
end

---The report of `:Git hooks list` from an inspection.
---@param path string
---@param info Gitsuite.Hooks.Inspection
---@return string[]|nil lines
---@return string|nil err
function M.lines_of(path, info)
  local hooks = require("gitsuite.features.hooks")
  if info.err then return nil, info.err end
  -- With a core.hooksPath of the repository's own, git never reads .git/hooks/: what counts is the line in the
  -- versioned folder, or `manual` for a folder outside the work tree (gitsuite writes nothing there).
  local state = {}
  if info.versioned then
    for _, e in ipairs(info.versioned) do
      state[e.id] = e.state
    end
  elseif info.hooks_path_local then
    for _, e in ipairs(info.entries) do
      state[e.id] = "manual"
    end
  else
    for _, e in ipairs(info.entries) do
      state[e.id] = e.state
    end
  end
  local lines =
    { path .. (info.hooks_path and ("  (core.hooksPath = " .. info.hooks_path .. ")") or "") }
  if info.versioned_dir then
    lines[#lines + 1] = "  versioned hooks folder: " .. info.versioned_dir
  elseif info.hooks_path_local then
    lines[#lines + 1] =
      "  hooks folder outside the work tree: :Git hooks install names the line to add there"
  end
  for _, e in ipairs(hooks.catalog()) do
    lines[#lines + 1] = ("  %-18s %-12s %s"):format(e.id, state[e.id] or "absent", e.desc)
  end
  return lines, nil
end

return M
