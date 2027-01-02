-- TESTS/gitsuite/screen_spec.lua -- the helper that gives a spec another editor size (screen.lua), and that the
-- specs use it: `vim.o.columns = 160` without a UI lets Neovim draw past its grid and crash.
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local screen = dofile(dir_of_spec .. "screen.lua")

describe("the size of a spec's editor", function()
  after_each(screen.restore)

  it("grows and shrinks, and a forced redraw stays inside the grid", function()
    local columns, lines = vim.o.columns, vim.o.lines
    for _, size in ipairs({ { 160 }, { 50, 12 }, { 240, 60 } }) do
      screen.resize(size[1], size[2])
      assert.equals(size[1], vim.o.columns)
      assert.equals(size[2] or lines, vim.o.lines)
      vim.cmd("topleft vsplit")
      vim.cmd("redraw! | redrawstatus!")
      vim.cmd("close")
      vim.cmd("redraw! | redrawstatus!")
      local ui = vim.api.nvim_list_uis()[1]
      assert.same({ size[1], size[2] or lines }, { ui.width, ui.height })
    end
    screen.restore()
    assert.same({ columns, lines }, { vim.o.columns, vim.o.lines })
    assert.equals(0, #vim.api.nvim_list_uis())
  end)

  it("no spec sets the options itself", function()
    local found = {}
    for name in vim.fs.dir(dir_of_spec) do
      if name:find("_spec%.lua$") and name ~= "screen_spec.lua" then
        for nr, line in ipairs(vim.fn.readfile(dir_of_spec .. name)) do
          if
            line:find("vim%.g?o%.columns[%s,%w%.]*=[^=]")
            or line:find("vim%.g?o%.lines[%s,%w%.]*=[^=]")
          then
            found[#found + 1] = ("%s:%d"):format(name, nr)
          end
        end
      end
    end
    assert.same({}, found)
  end)
end)
