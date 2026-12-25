-- TESTS/gitsuite/module_path_spec.lua -- scripts/gitsuite.lua loads no module from the working directory. Lua's own
-- search begins there (`./?.lua`), so the relative entries leave the search paths at the top of the script. The lines
-- are those of testing.nvim (lua/testing/scaffold/templates/module_path.lua.tpl; its conformance rule MODPATH-01
-- compares them). A lib.nvim without a single module stands in for one that lacks a module; the file in the way only
-- leaves a mark.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local F = dofile(dir_of_spec .. "git_fixture.lua")

describe("the module search of scripts/gitsuite.lua", function()
  local script = F.path(vim.fn.fnamemodify(dir_of_spec .. "../../scripts/gitsuite.lua", ":p"))
  local base = F.template_root() .. "/module-path"
  local work, mark = base .. "/work", base .. "/mark"
  vim.fn.mkdir(base .. "/lib.nvim/lua/lib/nvim", "p")
  vim.fn.mkdir(work, "p")

  ---@param file string
  ---@param ... string
  ---@return vim.SystemCompleted
  local function run(file, ...)
    local argv = { vim.v.progpath, "-n", "-i", "NONE", "--headless", "-u", "NONE", "-l", file }
    return vim
      .system(vim.list_extend(argv, { ... }), {
        cwd = work,
        text = true,
        env = { LIB_NVIM_DIR = base .. "/lib.nvim", LUA_PATH = ";;" },
      })
      :wait(20000)
  end
  ---@return boolean
  local function marked()
    local there = vim.uv.fs_stat(mark) ~= nil
    os.remove(mark)
    return there
  end

  it("leaves a module of the working directory alone", function()
    local before = run(script, "log")
    local said = (before.stderr or "") .. (before.stdout or "")
    local module = said:match("module '(lib%.[%w_%.]+)' not found")
    assert.is_truthy(module, said)

    local decoy = work .. "/" .. module:gsub("%.", "/") .. ".lua"
    vim.fn.mkdir(vim.fs.dirname(decoy), "p")
    vim.fn.writefile({ ("io.open(%q, 'w'):close()"):format(mark), "return {}" }, decoy)
    vim.fn.writefile({ ("require(%q)"):format(module) }, base .. "/plain.lua")
    run(base .. "/plain.lua")
    assert.is_true(marked(), "Neovim finds " .. module .. " there by itself")

    local after = run(script, "log")
    assert.is_false(marked(), "and the script does not load it")
    assert.equals(before.code, after.code)
  end)
end)
