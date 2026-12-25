-- TESTS/sheets_spec.lua -- the live checks of TESTS/sheets/*.sheet.lua (testing.sheet), run by the
-- RPC klicker in a child editor. Busted style on purpose: each sheet is its own case named
-- `sheet:<id>`, the name `testing sheets report` finds the result by.
--
-- A whole sheet (many RPC steps) shares the 30 s `timeouts.case_ms` of a single `it`, so it can time
-- out on a busy machine with the code untouched (measured under TOOLS/scripts/test-load.sh of the
-- tasks-vault: dashboard-reopen-during-gf, plugins-report-tab). `testing ci commit`'s rerun of a new
-- finding (up to 3 attempts, docs/CI.md of testing.nvim) is what keeps that from becoming a false
-- `regression`; a sheet that is genuinely broken still fails every attempt.
--
-- Limits of their own for this file: a sheet may take 3 minutes, the file 30. hooks-husky9 installs husky from npm
-- (its steps allow up to 600 s) and took 90 s alone at 100 % CPU (2026-12-15), and 25 sheets of 7-30 s each ran past
-- the project's 180 s `file_ms` there (killed after the 10th-18th sheet, every one of them green). The project's
-- limits stay for every other spec file, so a real hang there is still reported early.
-- @timeout case=180000 file=1800000
-- @cache-inputs TESTS/sheets/ TESTS/__snapshots__/
---@diagnostic disable: undefined-global
-- luacheck: read globals describe it

local sheet = require("testing.sheet")
local this = vim.fs.normalize(vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p"))
local root = vim.fs.dirname(vim.fs.dirname(this))

---A sheet on the user's installed config means this machine: it gets back what TESTS/isolate.lua took away (the
---config looks for its plugins below `$REPOS_DIR`), for its own run only.
---@param run fun()
local function on_the_machine(run)
  local taken = package.loaded["gitsuite_test_machine"] or {}
  for name, value in pairs(taken) do
    vim.env[name] = value
  end
  local ok, failure = pcall(run)
  for name in pairs(taken) do
    vim.env[name] = nil
  end
  if not ok then error(failure, 0) end
end

describe("test sheets", function()
  for _, path in ipairs(sheet.files(root .. "/TESTS/sheets")) do
    local s, err = sheet.load(path)
    it(s and sheet.spec_name(s) or path, function()
      assert(s, err)
      local function check()
        sheet.check(s, { root = root })
      end
      if s.config == "user" then
        on_the_machine(check)
      else
        check()
      end
    end)
  end
end)
