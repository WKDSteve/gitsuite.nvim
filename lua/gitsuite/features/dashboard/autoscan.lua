---@module 'gitsuite.features.dashboard.autoscan'
---@brief Finds git repositories in a short list of usual places and suggests a dashboard root.
---@description
--- The dashboard's empty state (`features/dashboard/empty.lua`) offers this
--- when `dashboard.base_dir` is unset, missing or holds no repository. It is
--- careful on purpose -- a short list of well-known places, never a whole drive:
---
---   * Locations: `~/repos`, `~/src`, `~/code`, `~/projects`, `~/dev`, `~/git`,
---     and on Windows the same names at the root of every local fixed drive
---     (`D:/repos`, ...); network, removable and optical drives are never
---     touched. `dashboard.autoscan.roots` replaces the list.
---   * A location that does not exist, is a symlink/junction or a UNC path is
---     skipped. Below it no link is followed (no loops, no leaving the tree),
---     hidden folders and the usual heavy ones (`node_modules`, `target`,
---     `AppData`, ...) are not entered, nor is a repository once found.
---   * Bounded: `dashboard.autoscan.depth` levels below a location, at most
---     `timeout_ms` and `MAX_DIRS` directories. The walk runs in slices of a
---     few milliseconds between which the editor keeps working.
---
--- `common_roots` turns the finds into suggestions: the deepest directory that
--- holds them all, unless that would be the home directory, one of its
--- ancestors or a drive root -- then one suggestion per cluster instead.

local uv = vim.uv or vim.loop
local util = require("gitsuite.util.repos")
local to_absolute = require("lib.nvim.cross.fs.to_absolute")
local unify_slashes = require("lib.nvim.cross.fs.separators.unify_slashes")
local is_windows = require("lib.nvim.cross.platform.is_windows")

local M = {}

---The folder names looked for below the home directory (and, on Windows, at
---the root of every local fixed drive).
M.NAMES = { "repos", "src", "code", "projects", "dev", "git" }

---Directory names never entered (compared case-insensitively). Hidden ones
---(a leading `.`) are skipped as well.
M.SKIP = {
  ["node_modules"] = true,
  ["target"] = true,
  ["build"] = true,
  ["dist"] = true,
  ["out"] = true,
  ["vendor"] = true,
  ["venv"] = true,
  ["__pycache__"] = true,
  ["appdata"] = true,
  ["library"] = true,
  ["$recycle.bin"] = true,
  ["system volume information"] = true,
}

---At most this many directories are read in one scan, whatever the time limit.
M.MAX_DIRS = 20000

---Milliseconds one slice of the walk may take before it yields to the editor.
M.SLICE_MS = 8

---@param path string
---@return string
local function key_of(path)
  local key = unify_slashes(path)
  if is_windows() then key = key:lower() end
  return key
end

---Whether `dir` is too broad for a dashboard root: a drive or file-system
---root, the home directory or one of its ancestors.
---@param dir string
---@param home string
---@param ignore_case boolean
---@return boolean
local function too_broad(dir, home, ignore_case)
  local function cmp(p)
    p = unify_slashes(p):gsub("/+$", "")
    return ignore_case and p:lower() or p
  end
  local d, h = cmp(dir), cmp(home)
  if d == "" or d:match("^%a:$") then return true end -- "/" or "D:/"
  return d == h or vim.startswith(h, d .. "/")
end

---The drive letters of the local fixed drives (Windows only), via kernel32's
---GetLogicalDrives/GetDriveTypeA -- no process. Empty elsewhere or when FFI is
---not available.
---@return string[] letters e.g. { "C", "D" }
function M.fixed_drives()
  if not is_windows() then return {} end
  local ok, letters = pcall(function()
    local ffi = require("ffi")
    pcall(
      ffi.cdef,
      [[
      unsigned long GetLogicalDrives(void);
      unsigned int GetDriveTypeA(const char *lpRootPathName);
    ]]
    )
    local k32 = ffi.load("kernel32")
    local mask = tonumber(k32.GetLogicalDrives())
    local out = {}
    for i = 0, 25 do
      if math.floor(mask / 2 ^ i) % 2 == 1 then
        local letter = string.char(65 + i)
        -- 3 = DRIVE_FIXED; 2 removable, 4 remote, 5 cdrom, 6 ramdisk are left out.
        if k32.GetDriveTypeA(letter .. ":\\") == 3 then out[#out + 1] = letter end
      end
    end
    return out
  end)
  return ok and letters or {}
end

---The built-in list of locations, before any is checked on disk.
---@return string[]
function M.default_locations()
  local out = {}
  for _, name in ipairs(M.NAMES) do
    out[#out + 1] = "~/" .. name
  end
  for _, letter in ipairs(M.fixed_drives()) do
    for _, name in ipairs(M.NAMES) do
      out[#out + 1] = letter .. ":/" .. name
    end
  end
  return out
end

---The locations a scan starts from: `roots` (or the built-in list), expanded,
---deduplicated, and only those that are real directories -- not a link, not a
---UNC path.
---@param roots? string[]
---@return string[] locations Absolute, forward slashes
function M.locations(roots)
  if not roots or #roots == 0 then roots = M.default_locations() end
  local out, seen = {}, {}
  for _, raw in ipairs(roots) do
    local path = unify_slashes(to_absolute(raw))
    local key = key_of(path)
    if not seen[key] and not path:match("^//") then
      seen[key] = true
      local stat = uv.fs_lstat(path)
      if stat and stat.type == "directory" then out[#out + 1] = path end
    end
  end
  return out
end

---@param name string
---@return boolean
local function skipped(name)
  return name:sub(1, 1) == "." or M.SKIP[name:lower()] == true
end

---@class GitSuiteAutoscanResult
---@field repos string[] Absolute repository paths, forward slashes, in walk order
---@field locations string[] Where the walk started
---@field truncated "timeout"|"limit"|nil Why the walk stopped early
---@field dirs integer Directories read

---@class GitSuiteAutoscanOpts
---@field roots? string[] Instead of the built-in locations
---@field depth? integer Levels below a location a repository may lie (default 3)
---@field timeout_ms? integer Time limit of the whole walk (default 3000)
---@field max_dirs? integer Directory limit (default `MAX_DIRS`)

---Walks the locations breadth-first, in slices, and calls `on_done` once.
---@param opts GitSuiteAutoscanOpts|nil
---@param on_done fun(result: GitSuiteAutoscanResult)
---@return { cancel: fun() } handle `cancel()` stops the walk; `on_done` is then not called
function M.scan(opts, on_done)
  opts = opts or {}
  local depth = opts.depth or 3
  local timeout_ms = opts.timeout_ms or 3000
  local max_dirs = opts.max_dirs or M.MAX_DIRS
  local locations = M.locations(opts.roots)
  local started = uv.hrtime()
  local cancelled = false
  local result = { repos = {}, locations = locations, truncated = nil, dirs = 0 }
  local seen = {}

  ---@type { path: string, level: integer }[]
  local queue = {}
  -- Explicit ends: the length of a table whose consumed front is nil is not defined.
  local head, tail = 1, 0
  local function push(item)
    tail = tail + 1
    queue[tail] = item
  end
  local home = to_absolute("~")
  for _, loc in ipairs(locations) do
    -- A home directory may be a repository itself (dotfiles). It is no dashboard
    -- root, so what lies below it is searched like below any other place.
    if util.is_git_repo(loc) and not too_broad(loc, home, is_windows()) then
      if not seen[key_of(loc)] then
        seen[key_of(loc)] = true
        result.repos[#result.repos + 1] = loc
      end
    else
      push({ path = loc, level = 0 })
    end
  end

  -- The directory being read, open across slices: one folder with thousands of
  -- folders in it takes many slices of its own (every child is looked at).
  ---@type { path: string, level: integer, handle: uv.uv_fs_t }|nil
  local open

  ---Opens the next directory of the queue.
  local function open_dir()
    local item = queue[head]
    queue[head] = nil
    head = head + 1
    result.dirs = result.dirs + 1
    local handle = uv.fs_scandir(item.path)
    if handle then open = { path = item.path, level = item.level, handle = handle } end
  end

  ---Looks at the next entry of the open directory; closes it after the last.
  local function read_entry()
    local dir = open --[[@as { path: string, level: integer, handle: uv.uv_fs_t }]]
    local name, typ = uv.fs_scandir_next(dir.handle)
    if not name then
      open = nil
      return
    end
    if not typ then
      local st = uv.fs_lstat(util.child(dir.path, name))
      typ = st and st.type or nil
    end
    -- "link" covers symlinks and junctions: never followed.
    if typ ~= "directory" or skipped(name) then return end
    local child = util.child(dir.path, name)
    local key = key_of(child)
    if seen[key] then return end
    seen[key] = true
    if util.is_git_repo(child) then
      result.repos[#result.repos + 1] = child
    elseif dir.level + 1 < depth then
      push({ path = child, level = dir.level + 1 })
    end
  end

  local function slice()
    if cancelled then return end
    local slice_start = uv.hrtime()
    while open or head <= tail do
      local now = uv.hrtime()
      if (now - started) / 1e6 >= timeout_ms then
        result.truncated = "timeout"
        break
      end
      if not open and result.dirs >= max_dirs then
        result.truncated = "limit"
        break
      end
      if (now - slice_start) / 1e6 >= M.SLICE_MS then
        vim.schedule(slice)
        return
      end
      if open then
        read_entry()
      else
        open_dir()
      end
    end
    on_done(result)
  end

  vim.schedule(slice)
  return {
    cancel = function()
      cancelled = true
    end,
  }
end

---@param path string
---@return string[] parts `D:/a/b` -> { "D:", "a", "b" }; `/a/b` -> { "", "a", "b" }
local function split(path)
  local parts = {}
  for part in (path .. "/"):gmatch("(.-)/") do
    parts[#parts + 1] = part
  end
  -- "/" alone, and a trailing separator, leave an empty last part
  if #parts > 1 and parts[#parts] == "" then parts[#parts] = nil end
  return parts
end

---@param parts string[]
---@param n integer
---@return string
local function join(parts, n)
  local s = table.concat(parts, "/", 1, n)
  if n == 1 then s = s .. "/" end -- "D:" -> "D:/", "" -> "/"
  return s
end

---@class GitSuiteAutoscanSuggestion
---@field root string The directory to use as `dashboard.base_dir`
---@field repos string[] Every found repository the suggestion covers
---@field direct string[] Those directly below `root` (what the dashboard's own scan finds)
---@field extra string[] Those deeper below it (to go into `extra_paths`)

---Suggests dashboard roots for the found repositories. One suggestion when
---they all fit below a directory that is narrower than `home` (and its
---ancestors, and a drive or file-system root); otherwise one per cluster,
---split at the first directory level below the too-broad common ancestor.
---Sorted by the number of repositories, most first.
---@param repos string[] Absolute repository paths
---@param opts? { home?: string, ignore_case?: boolean }
---@return GitSuiteAutoscanSuggestion[]
function M.common_roots(repos, opts)
  opts = opts or {}
  local ignore_case = opts.ignore_case
  if ignore_case == nil then ignore_case = is_windows() end
  local function norm(p)
    p = unify_slashes(p):gsub("/+$", "")
    return p
  end
  local function cmp(p)
    return ignore_case and p:lower() or p
  end
  local home = opts.home or to_absolute("~")

  ---@type { path: string, parent: string[] }[]
  local items = {}
  for _, r in ipairs(repos) do
    -- Not even on its own: a repository that is the home directory or above it.
    if not too_broad(r, home, ignore_case) then
      local p = norm(r)
      local parts = split(p)
      local parent = {}
      for i = 1, #parts - 1 do
        parent[i] = parts[i]
      end
      items[#items + 1] = { path = p, parent = parent }
    end
  end

  ---@type GitSuiteAutoscanSuggestion[]
  local out = {}

  ---@param group { path: string, parent: string[] }[]
  local function cluster(group)
    -- common prefix of the parents' parts
    local n = #group[1].parent
    for _, it in ipairs(group) do
      n = math.min(n, #it.parent)
      for i = 1, n do
        if cmp(it.parent[i]) ~= cmp(group[1].parent[i]) then
          n = i - 1
          break
        end
      end
    end
    local root = join(group[1].parent, n)
    if not too_broad(root, home, ignore_case) then
      local s = { root = root, repos = {}, direct = {}, extra = {} }
      for _, it in ipairs(group) do
        s.repos[#s.repos + 1] = it.path
        if #it.parent == n then
          s.direct[#s.direct + 1] = it.path
        else
          s.extra[#s.extra + 1] = it.path
        end
      end
      out[#out + 1] = s
      return
    end
    -- Too broad: split by the next level. A repository right inside the broad
    -- directory (`~/notes`) has no next level: it is suggested on its own (a
    -- dashboard root may itself be a repository).
    local order, by = {}, {}
    for _, it in ipairs(group) do
      local next_part = it.parent[n + 1]
      if not next_part then
        out[#out + 1] = { root = it.path, repos = { it.path }, direct = { it.path }, extra = {} }
      else
        local k = cmp(next_part)
        if not by[k] then
          by[k] = {}
          order[#order + 1] = k
        end
        table.insert(by[k], it)
      end
    end
    for _, k in ipairs(order) do
      cluster(by[k])
    end
  end

  if #items > 0 then cluster(items) end
  table.sort(out, function(a, b)
    if #a.repos ~= #b.repos then return #a.repos > #b.repos end
    return cmp(a.root) < cmp(b.root)
  end)
  return out
end

---The session root and extra paths for accepting `chosen`: the first one's
---root is the base directory, every covered repository not directly below it
---goes into the extra paths.
---@param chosen GitSuiteAutoscanSuggestion[]
---@return string base_dir
---@return string[] extra_paths
function M.adopt_plan(chosen)
  local base = chosen[1].root
  local direct = {}
  for _, r in ipairs(chosen[1].direct) do
    direct[key_of(r)] = true
  end
  local extra = {}
  for _, s in ipairs(chosen) do
    for _, r in ipairs(s.repos) do
      if not direct[key_of(r)] and key_of(r) ~= key_of(base) then extra[#extra + 1] = r end
    end
  end
  return base, extra
end

return M
