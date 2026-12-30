-- TESTS/gitsuite/browse_spec.lua -- gitsuite.features.browse (the impure
-- shell) against this repo's own real "origin" remote (github.com), no
-- fixture needed. open.nvim is not a sibling checkout in this test
-- environment, so every case here exercises the resolve()/error path up to
-- (but not through) actually opening a browser -- the pure build()/
-- parse_remote() grammar moved to lib.nvim (GS-16) and is covered there by
-- lib.nvim's TESTS/git_remote_spec.lua.
---@diagnostic disable: undefined-field -- luassert extends `assert` (assert.is_nil, assert.equals, ...) beyond stock Lua's; the test body itself is the guard, so one disable per file beats one disable-next-line per assertion (LLS-40/42 discipline).
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
describe("gitsuite.features.browse", function()
  editor_scope.install()
  local browse
  local bufnr

  before_each(function()
    package.loaded["gitsuite.features.browse"] = nil
    browse = require("gitsuite.features.browse")
    editor_scope.open_file(vim.fn.getcwd() .. "/README.md")
    bufnr = vim.api.nvim_get_current_buf()
  end)

  after_each(function()
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end)

  it("file() does not error on a real tracked file with a real remote", function()
    local ok = pcall(browse.file)
    assert.is_true(ok)
  end)

  it("repo() does not error", function()
    local ok = pcall(browse.repo)
    assert.is_true(ok)
  end)

  it("selection() reports an error, not a crash, without a visual selection", function()
    vim.cmd("normal! mA") -- irrelevant mark, just to ensure we're not accidentally reusing a stray '< from a prior test
    local ok = pcall(browse.selection)
    assert.is_true(ok)
  end)

  it("file() reports an error, not a crash, on an unnamed buffer", function()
    vim.cmd("enew")
    local ok = pcall(browse.file)
    assert.is_true(ok)
    vim.cmd("bdelete!")
  end)

  it("file() reports an error, not a crash, on an untracked file", function()
    -- A throwaway repo: the live checkout must never receive scratch files
    -- (and parallel runs must not see each other's).
    local original_cwd = vim.fn.getcwd()
    local dir = vim.fn.tempname() .. "-gitsuite-browse-untracked"
    vim.fn.mkdir(dir, "p")
    local init = vim.system({ "git", "-C", dir, "init", "-q" }):wait()
    assert.equals(0, init.code, "fixture: git init failed: " .. tostring(init.stderr))
    local scratch = dir .. "/scratch.md"
    vim.fn.writefile({ "scratch" }, scratch)
    vim.api.nvim_set_current_dir(dir)

    local ok, err = pcall(function()
      editor_scope.open_file(scratch)
      assert.is_true(pcall(browse.file))
    end)

    vim.api.nvim_set_current_dir(original_cwd)
    pcall(vim.cmd, "bdelete!")
    pcall(vim.fn.delete, dir, "rf")
    assert.is_true(ok, tostring(err))
  end)

  it("file() links a name with an umlaut, and one git would read as a pattern", function()
    local F = dofile(dir_of_spec .. "git_fixture.lua")
    local dir = F.template_root()
    F.git(dir, "init", "-q", "-b", "main")
    F.git(dir, "remote", "add", "origin", "https://github.com/o/r.git")
    local want = { ["Über.md"] = "%C3%9Cber.md" }
    -- Windows cannot name a file like this one.
    if vim.fn.has("win32") == 0 then want[":x.md"] = "%3Ax.md" end
    for name in pairs(want) do
      vim.fn.writefile({ "x" }, dir .. "/" .. name)
    end
    F.git(dir, "add", "--all")

    local opened
    browse.open_url = function(url)
      opened = url
    end
    for name, encoded in pairs(want) do
      opened = nil
      editor_scope.open_file(dir .. "/" .. name)
      browse.file()
      vim.wait(5000, function()
        return opened ~= nil
      end, 10)
      assert.equals("https://github.com/o/r/blob/main/" .. encoded, opened)
    end
  end)

  it("says nothing while open.nvim still asks, and reports a failed handler", function()
    local notify = require("gitsuite.util.notify")
    local real_error, real_registry = notify.error, package.loaded["open.registry"]
    local errors, answer = {}, nil
    notify.error = function(msg)
      errors[#errors + 1] = msg
    end
    package.loaded["open.registry"] = {
      dispatch = function()
        return answer
      end,
    }
    local ok, err = pcall(function()
      browse.open_url("https://github.com/o/r")
      assert.equals(0, #errors)
      answer = false
      browse.open_url("https://github.com/o/r")
      assert.equals(1, #errors)
    end)
    notify.error, package.loaded["open.registry"] = real_error, real_registry
    assert(ok, err)
  end)

  describe("the remote of a throwaway repository", function()
    local F, dir, opened, errors
    local notify = require("gitsuite.util.notify")
    local original_error = notify.error

    before_each(function()
      F = dofile(dir_of_spec .. "git_fixture.lua")
      dir = F.template_root()
      F.git(dir, "init", "-q", "-b", "main")
      vim.fn.writefile({ "x" }, dir .. "/a.md")
      F.git(dir, "add", "--all")
      F.git(dir, "commit", "-q", "-m", "first")
      opened, errors = nil, {}
      browse.open_url = function(url)
        opened = url
      end
      notify.error = function(msg)
        errors[#errors + 1] = msg
      end
    end)

    after_each(function()
      notify.error = original_error
    end)

    ---`browse.file()` on a.md, waited for: the opened URL or the error.
    local function file()
      editor_scope.open_file(dir .. "/a.md")
      browse.file()
      assert(
        vim.wait(5000, function()
          return opened ~= nil or #errors > 0
        end, 10),
        "browse answered nothing"
      )
      return opened, errors[1]
    end

    it("file() links the commit of a detached HEAD as a commit, on Codeberg too", function()
      F.git(dir, "checkout", "-q", "--detach")
      local short = vim.trim(F.git(dir, "rev-parse", "--short", "HEAD"))
      F.git(dir, "remote", "add", "origin", "https://codeberg.org/o/r.git")
      -- /src/branch/<hash> is a 404 there
      assert.equals("https://codeberg.org/o/r/src/commit/" .. short .. "/a.md", (file()))
    end)

    it("selection() links the lines it is given, in either order", function()
      F.git(dir, "remote", "add", "origin", "https://github.com/o/r.git")
      editor_scope.open_file(dir .. "/a.md")
      for _, lines in ipairs({ { 2, 4 }, { 4, 2 } }) do
        opened = nil
        browse.selection(lines[1], lines[2])
        vim.wait(5000, function()
          return opened ~= nil or #errors > 0
        end, 10)
        assert.equals("https://github.com/o/r/blob/main/a.md#L2-L4", opened)
      end
    end)

    it("a remote URL that cannot be read is named without its credentials", function()
      for _, url in ipairs({
        "https://me:s3cret@example.org/only-a-name",
        "https://me:s3c@ret@example.org/only-a-name",
        "https://example.org/only-a-name?private_token=s3cret",
      }) do
        F.git(dir, "config", "remote.origin.url", url)
        opened, errors = nil, {}
        local url_opened, err = file()
        assert.is_nil(url_opened)
        assert.equals("browse: could not parse remote URL: https://example.org/only-a-name", err)
      end
    end)

    it("neither is the short form user:token@host:path, a path is shown as it is", function()
      for url, shown in pairs({
        ["me:s3cret@github.com:o/r.git"] = "github.com:o/r.git",
        ["me:s3c@ret@github.com:o/r.git"] = "github.com:o/r.git",
        ["s3cret@example.org:only-a-name"] = "example.org:only-a-name",
        ["https:/me:s3cret@example.org/o/r.git"] = "example.org/o/r.git",
        ["example.org:o/r.git?private_token=s3cret"] = "example.org:o/r.git",
        ["/srv/me@home/r.git"] = "/srv/me@home/r.git",
        ["//server/me@home/r.git"] = "//server/me@home/r.git",
        ["../me@home/r.git"] = "../me@home/r.git",
        ["~/me@home/r.git"] = "~/me@home/r.git",
        ["C:/me@home/r.git"] = "C:/me@home/r.git",
        ["C:\\me@home\\r.git"] = "C:\\me@home\\r.git",
      }) do
        F.git(dir, "config", "remote.origin.url", url)
        opened, errors = nil, {}
        local url_opened, err = file()
        assert.is_nil(url_opened)
        assert.equals("browse: could not parse remote URL: " .. shown, err)
      end
    end)

    describe("without an origin", function()
      local function remote(name, url)
        F.git(dir, "remote", "add", name, url)
      end
      local function upstream(name)
        F.git(dir, "config", "branch.main.remote", name)
        F.git(dir, "config", "branch.main.merge", "refs/heads/main")
      end

      it("the remote of the branch's upstream is used, whatever else there is", function()
        remote("fork", "https://github.com/me/r.git")
        remote("up.stream", "https://gitlab.com/o/r.git")
        upstream("up.stream")
        assert.equals("https://gitlab.com/o/r/-/blob/main/a.md", (file()))
      end)

      it("origin still wins over the upstream", function()
        remote("origin", "https://github.com/me/r.git")
        remote("upstream", "https://gitlab.com/o/r.git")
        upstream("upstream")
        assert.equals("https://github.com/me/r/blob/main/a.md", (file()))
      end)

      it("the only remote is used when the branch has no upstream", function()
        remote("forge", "https://github.com/o/r.git")
        assert.equals("https://github.com/o/r/blob/main/a.md", (file()))
      end)

      it("several remotes and no upstream: nothing opens, they are named", function()
        remote("one", "https://me:s3cret@github.com/o/r.git")
        remote("two", "https://gitlab.com/o/r.git")
        local url, err = file()
        assert.is_nil(url)
        assert.equals(
          "browse: no 'origin' remote, and no upstream to choose one of these by: one, two",
          err
        )
      end)

      it("a detached HEAD has no upstream: the only remote, or the names of several", function()
        local short = vim.trim(F.git(dir, "rev-parse", "--short", "HEAD"))
        remote("one", "https://github.com/o/r.git")
        upstream("one")
        F.git(dir, "checkout", "-q", "--detach")
        assert.equals("https://github.com/o/r/blob/" .. short .. "/a.md", (file()))
        remote("two", "https://gitlab.com/o/r.git")
        opened = nil
        local url, err = file()
        assert.is_nil(url)
        assert.truthy(err:find("one, two", 1, true), err)
      end)

      it("an upstream that is a local branch ('.') is no remote", function()
        remote("one", "https://github.com/o/r.git")
        upstream(".")
        assert.equals("https://github.com/o/r/blob/main/a.md", (file()))
        remote("two", "https://gitlab.com/o/r.git")
        opened = nil
        local url, err = file()
        assert.is_nil(url)
        assert.truthy(err:find("one, two", 1, true), err)
      end)

      it("an upstream whose remote is gone counts as none", function()
        remote("one", "https://github.com/o/r.git")
        upstream("gone")
        assert.equals("https://github.com/o/r/blob/main/a.md", (file()))
      end)

      it("a remote that is no web host opens nothing", function()
        remote("share", "x")
        for _, url in ipairs({
          "/srv/git/o/r.git",
          "file:///srv/git/o/r.git",
          "//server/share/o/r.git",
          [[\\server\share\o\r.git]],
          [[C:\git\o\r.git]],
        }) do
          F.git(dir, "config", "remote.share.url", url)
          opened, errors = nil, {}
          local web, err = file()
          assert.is_nil(web, url)
          assert.equals("browse: could not parse remote URL: " .. url, err)
        end
        for _, login in ipairs({ "me:s3cret", "me:s3c@ret", "s3cret" }) do
          F.git(dir, "config", "remote.share.url", "https://" .. login .. "@example.org/o/r.git")
          opened, errors = nil, {}
          local web, err = file()
          assert.is_nil(web)
          -- a raw '@' in the password is no valid URL: that one is reported as unreadable
          assert.truthy(err:find("example.org", 1, true), err)
          assert.is_nil(err:find("s3c", 1, true), err)
        end
      end)

      it("the credentials of the chosen remote are not in the URL", function()
        remote("forge", "https://me:s3cret@github.com/o/r.git")
        assert.equals("https://github.com/o/r/blob/main/a.md", (file()))
      end)

      it("an upstream given as a URL is not used and not shown", function()
        remote("one", "https://github.com/o/r.git")
        remote("two", "https://gitlab.com/o/r.git")
        upstream("https://me:s3cret@github.com/o/r.git")
        local url, err = file()
        assert.is_nil(url)
        assert.truthy(err:find("one, two", 1, true), err)
        assert.is_nil(err:find("s3cret", 1, true), err)
      end)

      it("no remote at all is told as before", function()
        local url, err = file()
        assert.is_nil(url)
        assert.equals("browse: no 'origin' remote", err)
      end)
    end)
  end)
end)
