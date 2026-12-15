-- TESTS/gitsuite/install_lazygit_config_spec.lua -- scripts/install-lazygit-config.ps1 against a throwaway
-- config directory (-ConfigDir): install, backup, refusal of foreign settings, -Check, and the refusal
-- inside a Claude session.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local root = vim.fs.normalize(vim.fn.fnamemodify(dir_of_spec .. "../..", ":p"))
local script = root .. "/scripts/install-lazygit-config.ps1"
local template = root .. "/docs/lazygit-config.yml"

local function read(path)
  local f = assert(io.open(path, "rb"))
  local s = f:read("*a")
  f:close()
  return s
end

local function write(path, text)
  local f = assert(io.open(path, "wb"))
  f:write(text)
  f:close()
end

--- Runs the script outside a Claude session (CLAUDECODE removed) unless `claude` is set.
local function run(dir, args, claude)
  local cmd = { "pwsh", "-NoProfile", "-NonInteractive", "-File", script, "-ConfigDir", dir }
  vim.list_extend(cmd, args or {})
  local env = vim.fn.environ()
  env.CLAUDECODE = claude and "1" or nil
  local res = vim.system(cmd, { text = true, env = env, clear_env = true }):wait(60000)
  return res.code, res.stdout or ""
end

describe("scripts/install-lazygit-config.ps1", function()
  local dir

  before_each(function()
    dir = vim.fn.tempname()
    vim.fn.mkdir(dir, "p")
  end)

  after_each(function()
    vim.fn.delete(dir, "rf")
  end)

  it("installs, then reports up to date; -Check fails while missing", function()
    if vim.fn.executable("pwsh") ~= 1 then
      print("n/a  pwsh is not on PATH")
      return
    end
    local code = run(dir, { "-Check" })
    assert.equals(1, code, "-Check: missing file is exit 1")
    assert.equals(0, vim.fn.filereadable(dir .. "/config.yml"), "-Check writes nothing")

    code = run(dir)
    assert.equals(0, code)
    assert.equals(read(template), read(dir .. "/config.yml"))

    local out
    code, out = run(dir, { "-Check" })
    assert.equals(0, code)
    assert.truthy(out:find("up to date", 1, true))
  end)

  it("replaces an old customCommands-only config and keeps a backup", function()
    if vim.fn.executable("pwsh") ~= 1 then
      print("n/a  pwsh is not on PATH")
      return
    end
    local old =
      'customCommands:\n  - key: "O"\n    command: \'nvr -c "LazygitBadd {{.SelectedFile.Name}}"\'\n'
    write(dir .. "/config.yml", old)
    local code = run(dir)
    assert.equals(0, code)
    assert.equals(read(template), read(dir .. "/config.yml"))
    local backups = vim.fn.glob(dir .. "/config.yml.bak-*", false, true)
    assert.equals(1, #backups)
    assert.equals(old, read(backups[1]))
  end)

  it("stops on settings besides customCommands unless -Force", function()
    if vim.fn.executable("pwsh") ~= 1 then
      print("n/a  pwsh is not on PATH")
      return
    end
    local own = "gui:\n  theme: {}\ncustomCommands: []\n"
    write(dir .. "/config.yml", own)
    local code, out = run(dir)
    assert.equals(1, code)
    assert.truthy(out:find("gui", 1, true), "names the foreign key")
    assert.equals(own, read(dir .. "/config.yml"), "the file is left alone")

    code = run(dir, { "-Force" })
    assert.equals(0, code)
    assert.equals(read(template), read(dir .. "/config.yml"))
  end)

  it("refuses to write inside a Claude session", function()
    if vim.fn.executable("pwsh") ~= 1 then
      print("n/a  pwsh is not on PATH")
      return
    end
    local code, out = run(dir, {}, true)
    assert.equals(2, code)
    assert.truthy(out:find("outside the app", 1, true))
    assert.equals(0, vim.fn.filereadable(dir .. "/config.yml"))
  end)
end)
