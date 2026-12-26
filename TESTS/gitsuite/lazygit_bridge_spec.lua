-- TESTS/gitsuite/lazygit_bridge_spec.lua -- the nvr bridge lazygit's O/<C-o>
-- custom commands call into (badd/replace). Real file operations against
-- this repo's own tracked files, no fixture needed.
---@diagnostic disable: undefined-field -- luassert extends `assert` (assert.is_nil, assert.equals, ...) beyond stock Lua's; the test body itself is the guard, so one disable per file beats one disable-next-line per assertion (LLS-40/42 discipline).
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
describe("gitsuite.features.ui.lazygit bridge", function()
  editor_scope.install()
  local badd
  local replace

  before_each(function()
    package.loaded["gitsuite.features.ui.lazygit.badd"] = nil
    package.loaded["gitsuite.features.ui.lazygit.replace"] = nil
    badd = require("gitsuite.features.ui.lazygit.badd")
    replace = require("gitsuite.features.ui.lazygit.replace")
  end)

  describe("badd", function()
    it("adds a repo-relative path as a background buffer, not focused", function()
      local before_win = vim.api.nvim_get_current_win()
      local ok = badd.run("README.md")
      assert.is_true(ok)
      assert.equals(before_win, vim.api.nvim_get_current_win(), "badd never changes focus")

      local bufnr = vim.fn.bufnr(vim.fn.getcwd() .. "/README.md")
      assert.is_true(bufnr > 0, "the buffer now exists in the buffer list")
      assert.equals(0, vim.fn.bufloaded(bufnr), "badd does not load the buffer's content")
    end)

    it("returns false, does not raise, for an unreadable path", function()
      local ok, result = pcall(badd.run, "this/file/does/not/exist.md")
      assert.is_true(ok)
      assert.is_false(result)
    end)

    it("returns false, does not raise, for an empty/nil path", function()
      local ok, result = pcall(badd.run, "")
      assert.is_true(ok)
      assert.is_false(result)
    end)
  end)

  describe("replace", function()
    it("falls back to badd when there is no normal editor window to replace", function()
      -- Close every window down to exactly one, showing a non-file scratch
      -- buffer, so find_last_normal_window() finds nothing to replace.
      vim.cmd("only")
      vim.cmd("enew")
      vim.bo.buftype = "nofile"

      local ok = replace.run("README.md")
      assert.is_true(ok, "falls back to badd, which succeeds")

      local bufnr = vim.fn.bufnr(vim.fn.getcwd() .. "/README.md")
      assert.is_true(bufnr > 0, "README.md was added as a background buffer instead")
    end)

    it("replaces the visible file in a real editor window", function()
      vim.cmd("only")
      local dir = vim.fn.tempname() .. "-gitsuite-lazygit-bridge"
      vim.fn.mkdir(dir, "p")
      local scratch = dir .. "/scratch.md"
      vim.fn.writefile({ "scratch" }, scratch)
      editor_scope.open_file(scratch)
      local win = vim.api.nvim_get_current_win()

      local ok = replace.run("README.md")
      assert.is_true(ok)
      -- fs_realpath on both sides: the same file, different strings. nvim_buf_get_name can come
      -- back with OS-native separators (backslashes on Windows) while getcwd() here returns
      -- forward slashes, and with a path resolved that getcwd() leaves as it is (a checkout below
      -- an AppData the packaged Claude app redirects, as `ci commit`'s snapshots are).
      assert.equals(
        vim.uv.fs_realpath(vim.fn.getcwd() .. "/README.md"),
        vim.uv.fs_realpath(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)))
      )

      vim.fn.delete(dir, "rf")
    end)

    it("never clobbers an unsaved buffer -- falls back to badd instead", function()
      vim.cmd("only")
      vim.cmd("enew")
      vim.api.nvim_buf_set_lines(0, 0, -1, false, { "unsaved change" })
      local win = vim.api.nvim_get_current_win()
      local original_buf = vim.api.nvim_win_get_buf(win)

      local ok = replace.run("README.md")
      assert.is_true(ok, "falls back to badd, which succeeds")
      assert.equals(original_buf, vim.api.nvim_win_get_buf(win), "the modified buffer is untouched")

      local bufnr = vim.fn.bufnr(vim.fn.getcwd() .. "/README.md")
      assert.is_true(bufnr > 0, "README.md was added as a background buffer instead")

      vim.bo[original_buf].modified = false -- so :bdelete/test teardown never prompts
    end)
  end)

  -- lazygit hands over repo-relative paths; the root of the lazygit gitsuite.nvim started is known (the
  -- terminal's b:gitsuite_lazygit_root), so resolving one must not ask git (a blocking rev-parse).
  describe("the root of the running lazygit", function()
    local real_system = vim.system
    local starts

    before_each(function()
      starts = {}
      vim.system = function(cmd)
        starts[#starts + 1] = cmd
        return {
          -- never a made-up number: lib signals the process group of a child for real on POSIX, and leaves pid 1 alone
          pid = 1,
          wait = function()
            error("vim.system():wait() called: the editor would freeze")
          end,
          kill = function() end,
          is_closing = function()
            return false
          end,
        }
      end
    end)

    after_each(function()
      vim.system = real_system
    end)

    ---Focus a scratch buffer standing in for the lazygit terminal, rooted at `root`.
    local function focus_lazygit(root)
      vim.cmd("enew")
      vim.bo.buftype = "nofile"
      vim.b.gitsuite_lazygit_root = root
    end

    it("badd resolves below it without starting git", function()
      vim.cmd("only")
      focus_lazygit(vim.fn.getcwd())
      assert.is_true(badd.run("README.md"))
      assert.equals(0, #starts, "no git start: " .. vim.inspect(starts))
      assert.is_true(vim.fn.bufnr(vim.fn.getcwd() .. "/README.md") > 0)
    end)

    it("replace resolves below it without starting git", function()
      vim.cmd("only")
      local dir = vim.fn.tempname() .. "-gitsuite-lazygit-root"
      vim.fn.mkdir(dir, "p")
      local scratch = dir .. "/scratch.md"
      vim.fn.writefile({ "scratch" }, scratch)
      editor_scope.open_file(scratch)
      local win = vim.api.nvim_get_current_win()
      vim.cmd("split")
      focus_lazygit(vim.fn.getcwd())

      assert.is_true(replace.run("README.md"))
      assert.equals(0, #starts, "no git start: " .. vim.inspect(starts))
      assert.equals(
        vim.uv.fs_realpath(vim.fn.getcwd() .. "/README.md"),
        vim.uv.fs_realpath(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(win)))
      )
      vim.fn.delete(dir, "rf")
    end)

    it("a path that is not below it is taken from the cwd, still without git", function()
      vim.cmd("only")
      focus_lazygit(vim.fn.tempname() .. "-not-a-repo")
      assert.equals(vim.fn.fnamemodify("README.md", ":p"), badd.resolve("README.md"))
      assert.equals(0, #starts)
    end)
  end)
end)
