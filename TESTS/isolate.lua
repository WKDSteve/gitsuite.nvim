-- TESTS/isolate.lua -- a spec never reads or writes the data of the machine it runs on.
--
-- A child editor of testing.nvim gets an allowlist only, but `REPOS_DIR` is on it here (.testing.lua), and the plugin
-- takes its default `dashboard.base_dir` from it: a spec that names no folder would scan the real repositories. A run
-- without testing.nvim's child editor inherits everything. TESTS/minimal_init.lua `dofile`s this before any code of the
-- plugin runs:
--   * what names data, or changes what the plugin does with it, is unset (CI has none of it either);
--   * outside a child of testing.nvim (which has folders of its own) `stdpath()` points into a throwaway folder.
-- A spec that needs one of these sets it itself, to a folder of its own.
--
-- Returns what the machine had, for the one case that means the machine: a sheet with `config = "user"`
-- (TESTS/sheets_spec.lua). It is also kept as `package.loaded["gitsuite_test_machine"]`.

local UNSET = {
  "REPOS_DIR",
  "NVIM_CONFIG_DIR",
  "NVIM_CONFIG",
  "RULES_VAULT",
  "TASKS_VAULT",
  "TASKS_MARKER_DOCS",
  -- git's own pointers (a run from a git hook has them): a fixture's `git commit` would go to the real repository
  "GIT_DIR",
  "GIT_WORK_TREE",
  "GIT_INDEX_FILE",
  "GIT_COMMON_DIR",
  "GIT_OBJECT_DIRECTORY",
  "GIT_NAMESPACE",
  "GIT_CONFIG",
  "GIT_CONFIG_COUNT",
  "GIT_CONFIG_PARAMETERS",
  -- what testing.nvim carries on for a child that runs on the user's config
  "TESTING_OUTER_REPOS_DIR",
  "TESTING_OUTER_NVIM_CONFIG_DIR",
  "TESTING_OUTER_RULES_VAULT",
  "TESTING_OUTER_TASKS_VAULT",
}

local STATE = {
  XDG_CONFIG_HOME = "config",
  XDG_DATA_HOME = "data",
  XDG_STATE_HOME = "state",
  XDG_CACHE_HOME = "cache",
}

local machine = {}
local repos = vim.env.REPOS_DIR
for _, name in ipairs(UNSET) do
  -- git's pointers are never given back: no sheet means "commit into the repository of the hook"
  if name:sub(1, 4) ~= "GIT_" then machine[name] = vim.env[name] end
  vim.env[name] = nil
end
-- the global config is off in TESTS/minimal_init.lua; this keeps the system one out as well
vim.env.GIT_CONFIG_NOSYSTEM = "1"

-- a script a spec starts finds lib.nvim through `$REPOS_DIR` too: name the checkout itself instead
if repos and repos ~= "" and (vim.env.LIB_NVIM_DIR or "") == "" then
  local lib = repos .. "/lib.nvim"
  if vim.fn.isdirectory(lib .. "/lua/lib/nvim") == 1 then vim.env.LIB_NVIM_DIR = lib end
end

local env = vim.fn.environ()
-- A child of testing.nvim has `$TESTING_OUTER_XDG_STATE_HOME` (empty when the parent had none). Not `$TESTING_QUEUE`:
-- the in-process runner of testing.nvim switches it off too, and that editor has the folders of the machine.
if env.TESTING_OUTER_XDG_STATE_HOME == nil then
  local sandbox = vim.fs.normalize(vim.fn.tempname()) .. "-sandbox"
  for name, folder in pairs(STATE) do
    vim.fn.mkdir(sandbox .. "/" .. folder, "p")
    vim.env[name] = sandbox .. "/" .. folder
  end
end

-- the first load holds the values of the machine; a later one finds them already unset
package.loaded["gitsuite_test_machine"] = package.loaded["gitsuite_test_machine"] or machine
return package.loaded["gitsuite_test_machine"]
