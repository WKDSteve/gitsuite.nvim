-- TESTS/gitsuite/isolation_spec.lua -- a spec never reads or writes the data of the machine (TESTS/isolate.lua). A child
-- editor whose environment points into a decoy folder loads what starts a spec (TESTS/minimal_init.lua) and works as
-- specs do (TESTS/isolation_probe.lua): nothing below the decoy is looked at, and git reads no user config there.
-- @cache-inputs TESTS/isolate.lua TESTS/isolation_probe.lua TESTS/minimal_init.lua
---@diagnostic disable: undefined-global
-- luacheck: read globals describe it

local here = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local tests = vim.fs.dirname(vim.fs.dirname(here))

---@param path string
---@param text string
local function write(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
end

---The environment of this process without what testing.nvim set for its child (a run without it has none of that),
---with every variable of a machine that names data bent into the decoy.
---@param decoy string
---@return table<string, string>
local function machine(decoy)
  local env = vim.fn.environ()
  for name in pairs(env) do
    local up = name:upper()
    if
      up:sub(1, 14) == "TESTING_OUTER_"
      or up == "TESTING_QUEUE"
      or up:sub(1, 11) == "GIT_CONFIG_"
    then
      env[name] = nil
    end
  end
  local folders = {
    HOME = "home",
    USERPROFILE = "home",
    APPDATA = "home/roaming",
    LOCALAPPDATA = "home/local",
    XDG_CONFIG_HOME = "config",
    XDG_DATA_HOME = "data",
    XDG_STATE_HOME = "state",
    XDG_CACHE_HOME = "cache",
    REPOS_DIR = "repos",
    NVIM_CONFIG_DIR = "nvim-config",
    NVIM_CONFIG = "nvim-config",
    RULES_VAULT = "rules-vault",
    TASKS_VAULT = "tasks-vault",
    TASKS_MARKER_DOCS = "marker.md",
  }
  for name, folder in pairs(folders) do
    env[name] = decoy .. "/" .. folder
  end
  env.GIT_CONFIG_GLOBAL = decoy .. "/global.gitconfig"
  env.GIT_CONFIG_SYSTEM = decoy .. "/system.gitconfig"
  -- as in a git hook
  env.GIT_DIR = decoy .. "/repo/.git"
  env.GIT_WORK_TREE = decoy .. "/repo"
  env.GIT_INDEX_FILE = decoy .. "/repo/.git/index"
  return env
end

describe("isolation", function()
  it("nothing of the machine reaches a spec", function()
    local decoy = vim.fs.normalize(vim.fn.tempname()) .. "-decoy"
    -- every place git takes a user's or a system's config from
    for _, file in ipairs({ "home/.gitconfig", "config/git/config", "global.gitconfig" }) do
      write(decoy .. "/" .. file, "[user]\n\tname = decoy-user\n")
    end
    write(decoy .. "/system.gitconfig", "[user]\n\temail = decoy@example.invalid\n")
    write(decoy .. "/repos/real/.git/HEAD", "ref: refs/heads/main")
    local result = vim.fn.tempname()
    -- stylua: ignore
    local argv = {
      vim.v.progpath, "-n", "-i", "NONE", "--headless", "-u", "NONE",
      "-l", tests .. "/isolation_probe.lua", decoy, result,
    }
    local run =
      vim.system(argv, { env = machine(decoy), clear_env = true, text = true }):wait(60000)
    assert(run.code == 0, "the probe ran: " .. (run.stderr or ""))
    local seen = vim.json.decode(table.concat(vim.fn.readfile(result), "\n"))
    -- the in-process runner of testing.nvim: `$TESTING_QUEUE` is off there, the folders are the machine's
    local env = machine(decoy)
    env.TESTING_QUEUE = "off"
    local inproc = vim.system(argv, { env = env, clear_env = true, text = true }):wait(60000)
    assert(inproc.code == 0, "the in-process probe ran: " .. (inproc.stderr or ""))
    local there = vim.json.decode(table.concat(vim.fn.readfile(result), "\n"))
    vim.fn.delete(decoy, "rf")
    vim.fn.delete(result)

    local function none(list, what)
      assert(#list == 0, what .. ": " .. vim.inspect(list))
    end
    none(seen.leaked, "variables that still name the data of the machine")
    assert(seen.nosystem == "1", "git reads the system config")
    none(seen.stdpaths, "stdpath() folders of the machine")
    none(there.stdpaths, "stdpath() folders of the machine, in-process runner")
    none(seen.touched, "paths of the machine that were looked at")
    none(seen.paths, "folders of the machine the plugin would work on")
    assert(seen.git_user == "", "git reads the user's config: " .. seen.git_user)
  end)
end)
