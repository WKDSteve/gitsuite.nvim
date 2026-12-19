---@diagnostic disable: undefined-global
-- gitsuite.statusline follows the statusline provider contract of lib.nvim (`Lib.Statusline.Provider`): `status` is a
-- string for no buffer, the current one and an invalid one, `lualine_component` a function, `invalidate` a function when there.

describe("gitsuite.statusline provider contract", function()
  it("holds to lib.nvim.ui.statusline.provider.check", function()
    package.loaded["gitsuite.statusline"] = nil
    local ok, problems =
      require("lib.nvim.ui.statusline.provider").check(require("gitsuite.statusline"))
    assert.is_true(ok, table.concat(problems, "; "))
  end)
end)
