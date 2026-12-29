-- TESTS/gitsuite/program_spec.lua -- a program by its bare name is the installed one: Windows would take a file of that
-- name in the current folder first, and the current folder is the repository. Nothing is started here: the lookup of
-- lib.nvim is stood in for, terminal.nvim is a recorder, and the planted files are empty.
---@diagnostic disable: undefined-field
describe("gitsuite.util.program", function()
  local NAME = "lib.nvim.cross.executable"
  local program = require("gitsuite.util.program")
  local real = require(NAME)
  local cwd = vim.fn.getcwd()
  local dir

  before_each(function()
    dir = vim.fs.normalize(vim.fn.tempname())
    vim.fn.mkdir(dir, "p")
  end)

  after_each(function()
    package.loaded[NAME] = real
    package.loaded["terminal"] = nil
    vim.cmd.cd(vim.fn.fnameescape(cwd))
    vim.fn.delete(dir, "rf")
  end)

  ---@param installed boolean
  local function stand_in(installed)
    package.loaded[NAME] = setmetatable({
      argv = function(argv)
        if argv[1] ~= "lazygit" then return real.argv(argv) end
        local out = vim.list_extend({}, argv)
        out[1] = "resolved/" .. argv[1]
        return out
      end,
      installed = function(name)
        if name == "lazygit" or name == "git" then return installed end
        return real.installed(name)
      end,
    }, { __index = real })
  end

  it("answers as before with a lib.nvim that has neither function", function()
    package.loaded[NAME] = {}
    assert.same({ "git", "status" }, program.argv({ "git", "status" }))
    assert.equals(vim.fn.executable("git") == 1, program.installed("git"))
    assert.is_false(program.installed("no-such-program-gitsuite"))
  end)

  it("does not count a program that only the current folder has", function()
    local name = "gitsuite-planted"
    vim.fn.writefile({}, ("%s/%s.exe"):format(dir, name))
    vim.cmd.cd(vim.fn.fnameescape(dir))
    assert.is_false(program.installed(name))
    assert.is_nil(program.argv({ name })[1]:lower():find(vim.fs.basename(dir):lower(), 1, true))
  end)

  it("hands terminal.nvim the resolved lazygit", function()
    stand_in(true)
    local started = {}
    package.loaded["terminal"] = {
      run = function(argv)
        started[#started + 1] = argv[1]
        return true
      end,
    }
    require("gitsuite.features.ui.lazygit").open(cwd)
    assert(vim.wait(10000, require("gitsuite.util.gitq").idle), "git did not answer")
    assert.same({ "resolved/lazygit" }, started)
  end)

  it("treats a planted git or lazygit without an installed one as missing", function()
    local original = vim.fn.executable
    ---@diagnostic disable-next-line: duplicate-set-field
    vim.fn.executable = function()
      return 1 -- what Vim answers for the file in the current folder
    end
    stand_in(false)
    local ok, err = pcall(function()
      assert.is_false(require("gitsuite.adapter.lazygit").is_available())
      assert.equals("no_git", require("gitsuite.features.dashboard.repos").diagnose(dir).reason)
      local said
      require("gitsuite.features.dashboard.status").scan(dir, function(_, errors)
        said = errors[1]
      end)
      assert.truthy((said or ""):find("'git' is not available in PATH", 1, true), said)
    end)
    vim.fn.executable = original
    assert(ok, err)
  end)
end)
