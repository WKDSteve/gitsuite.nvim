-- @timeout case=150000 file=170000
-- TESTS/gitsuite/large_files_script_spec.lua -- the large-files hook script itself, against throwaway repositories:
-- compress / ignore / per-file answers, the archive rule, and the loop brake of the dialog
-- (TESTS/scripts/large_files_scenarios.sh does the work; this spec runs it and reads every case).
---@diagnostic disable: undefined-field
describe("scripts/hooks/pre-commit-large-files.sh", function()
  local function bash()
    -- On Windows the first `bash` on PATH may be the WSL launcher; the one of Git for Windows runs the hook.
    for _, candidate in ipairs({
      "C:/Program Files/Git/bin/bash.exe",
      "C:/Program Files (x86)/Git/bin/bash.exe",
    }) do
      if vim.uv.fs_stat(candidate) then return candidate end
    end
    local found = vim.fn.exepath("bash")
    return found ~= "" and found or nil
  end

  it("passes every scenario of the script", function()
    local sh = bash()
    if not sh then
      print("n/a  no bash on this machine")
      return
    end
    local here = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/")
    local root = here:gsub("/TESTS/gitsuite/[^/]*$", "")
    local script = root .. "/TESTS/scripts/large_files_scenarios.sh"
    local res = vim.system({ sh, script }, { text = true }):wait(140000)
    local out = (res.stdout or "") .. (res.stderr or "")
    assert.is_nil(out:find("\nFAIL ", 1, true), out)
    assert.truthy(out:find("all passed", 1, true), out)
    assert.equals(0, res.code, out)
    -- the cases this port brought along (ignore, each, archive rule) are in the run, not silently dropped
    assert.truthy(out:find("ignore of a tracked file", 1, true), out)
    assert.truthy(out:find("Choose per file", 1, true), out)
  end)
end)
