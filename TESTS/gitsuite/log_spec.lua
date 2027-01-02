-- TESTS/gitsuite/log_spec.lua -- `:Git ui log`: the log panel against real repositories. What is
-- pinned is what it lists, how it pages, what a commit unfolds, what it copies and what it hands to
-- diff.nvim, and the way to the status panel and back.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
local screen = dofile(dir_of_spec .. "screen.lua")
local F = dofile(dir_of_spec .. "git_fixture.lua")

describe("gitsuite.features.ui.log", function()
  editor_scope.install()

  local root = F.template_root()

  --- A fast-import stream: one git process for the whole history.
  ---@param commits { ref: string, mark: integer, msg: string, from?: integer, merge?: integer, files: string[][] }[]
  ---@return string
  local function stream(commits)
    local out = {}
    local function data(s)
      out[#out + 1] = ("data %d\n%s\n"):format(#s, s)
    end
    for i, c in ipairs(commits) do
      out[#out + 1] = ("commit %s\nmark :%d\n"):format(c.ref, c.mark)
      local who = ("t <t@example.invalid> %d +0000\n"):format(1700000000 + i * 60)
      out[#out + 1] = "author " .. who .. "committer " .. who
      data(c.msg)
      if c.from then out[#out + 1] = ("from :%d\n"):format(c.from) end
      if c.merge then out[#out + 1] = ("merge :%d\n"):format(c.merge) end
      for _, f in ipairs(c.files) do
        if f[1] == "D" then
          out[#out + 1] = ("D %s\n"):format(f[2])
        else
          out[#out + 1] = ("M 644 inline %s\n"):format(f[2])
          data(f[3])
        end
      end
    end
    out[#out + 1] = "reset refs/tags/v1\nfrom :5\n"
    return table.concat(out)
  end

  -- history (newest first): edit a, remove b, add c (tag v1), merge side, two, side, first.
  local template = root .. "/history"
  vim.fn.mkdir(template, "p")
  F.git(template, "init", "-q", "-b", "main")
  local res = vim
    .system({ "git", "-C", template, "fast-import", "--quiet" }, {
      stdin = stream({
        {
          ref = "refs/heads/main",
          mark = 1,
          msg = "first",
          files = { { "M", "a.txt", "one\n" }, { "M", "b.txt", "b\n" } },
        },
        {
          ref = "refs/heads/side",
          mark = 2,
          msg = "side",
          from = 1,
          files = { { "M", "b.txt", "side\n" } },
        },
        {
          ref = "refs/heads/main",
          mark = 3,
          msg = "two",
          from = 1,
          files = { { "M", "a.txt", "two\n" } },
        },
        {
          ref = "refs/heads/main",
          mark = 4,
          msg = "merge side",
          from = 3,
          merge = 2,
          files = { { "M", "b.txt", "side\n" } },
        },
        {
          ref = "refs/heads/main",
          mark = 5,
          msg = "add c",
          from = 4,
          files = { { "M", "c.txt", "c\n" } },
        },
        {
          ref = "refs/heads/main",
          mark = 6,
          msg = "remove b",
          from = 5,
          files = { { "D", "b.txt" } },
        },
        {
          ref = "refs/heads/main",
          mark = 7,
          msg = "edit a",
          from = 6,
          files = { { "M", "a.txt", "three\n" } },
        },
      }),
      text = true,
    })
    :wait()
  assert(res.code == 0, "fast-import failed: " .. tostring(res.stderr))
  F.git(template, "reset", "-q", "--hard")

  local empty = root .. "/empty"
  vim.fn.mkdir(empty, "p")
  F.git(empty, "init", "-q", "-b", "main")

  local model = require("gitsuite.features.ui.log.model")
  local real_page = model.PAGE
  local log, panel
  local repo
  local count = 0

  local function wait_idle()
    assert(
      vim.wait(20000, function()
        return log.state() ~= nil and log.idle()
      end, 10),
      "the log panel did not settle"
    )
  end

  --- A path with its symlinks resolved: on macOS `/tmp` is `/private/tmp`, and git reports the
  --- repository root resolved.
  ---@param path string
  ---@return string
  local function resolved(path)
    return F.path(vim.uv.fs_realpath(path) or path)
  end

  ---@return string[]
  local function lines()
    return vim.api.nvim_buf_get_lines(log.state().list.bufnr, 0, -1, false)
  end

  ---@return string[] the subjects of the commit lines, in order
  local function subjects()
    local out = {}
    for _, it in ipairs(log.state().items) do
      if it.kind == "commit" then out[#out + 1] = it.row.entry.subject end
    end
    return out
  end

  ---@param pattern string
  ---@return integer
  local function line_matching(pattern)
    for i, l in ipairs(lines()) do
      if l:find(pattern) then return i end
    end
    error(("no line matching %q in:\n%s"):format(pattern, table.concat(lines(), "\n")))
  end

  ---@param lnum integer
  local function cursor(lnum)
    vim.api.nvim_win_set_cursor(log.state().list.winid, { lnum, 0 })
    vim.api.nvim_exec_autocmds("CursorMoved", { buffer = log.state().list.bufnr })
  end

  ---@param template_dir string
  local function open(template_dir)
    count = count + 1
    repo = root .. "/case" .. count
    F.copy(template_dir, repo)
    log.open(repo)
    wait_idle()
  end

  ---@param subject string
  local function unfold(subject)
    cursor(line_matching(" " .. subject .. " "))
    log.open_item()
    wait_idle()
  end

  before_each(function()
    package.loaded["gitsuite.features.ui.log"] = nil
    package.loaded["gitsuite.features.ui.panel"] = nil
    log = require("gitsuite.features.ui.log")
    panel = require("gitsuite.features.ui.panel")
  end)

  after_each(function()
    screen.restore()
    model.PAGE = real_page
    if log.state() then log.close() end
    if panel.state() then panel.close() end
  end)

  it("lists the commits of the branch newest first, with refs, graph and author", function()
    -- Wide enough for the author column (a narrow window drops it).
    screen.resize(200)
    open(template)
    assert.same({ "edit a", "remove b", "add c", "merge side", "two", "side", "first" }, subjects())
    local l = lines()
    assert.equals(7, #l, "no note at the end of a history read to its end")
    assert.truthy(l[1]:find("^%x%x%x%x%x%x%x ● %(HEAD, main%) edit a +t %S+$"), l[1])
    assert.truthy(l[3]:find("(v1) add c", 1, true), l[3])
    assert.truthy(l[4]:find("● ┐ merge side", 1, true), l[4])
    assert.truthy(l[6]:find("│ ● (side) side", 1, true), l[6])
    assert.truthy(l[7]:find("● ┘ first", 1, true), l[7])
    local t = vim.api.nvim_win_get_config(log.state().list.winid).title
    local text = type(t) == "table"
        and table.concat(vim.tbl_map(function(c)
          return c[1]
        end, t))
      or tostring(t)
    assert.equals((" case%d · log · main "):format(count), text)
  end)

  it("reads a page at a time, the next one when the cursor nears the end", function()
    model.PAGE = 3
    open(template)
    assert.same({ "edit a", "remove b", "add c" }, subjects())
    assert.equals("  … more below", lines()[#lines()])
    cursor(#lines())
    wait_idle()
    cursor(#lines())
    wait_idle()
    assert.same({ "edit a", "remove b", "add c", "merge side", "two", "side", "first" }, subjects())
    assert.truthy(lines()[7]:find("● ┘ first", 1, true), "the graph carries over the pages")
    assert.equals(7, #lines())
  end)

  it("unfolds a commit's files on <CR> and folds them again", function()
    open(template)
    unfold("remove b")
    assert.equals("        D  b.txt", lines()[3])
    assert.equals("file", log.state().items[3].kind)
    cursor(2)
    log.open_item()
    wait_idle()
    assert.truthy(lines()[3]:find(" add c ", 1, true), "folded again")
  end)

  it("keeps an unfolded commit's files across a reload", function()
    open(template)
    unfold("remove b")
    log.refresh()
    wait_idle()
    assert.equals("        D  b.txt", lines()[3])
  end)

  it("lists a merge's files against its first parent", function()
    open(template)
    unfold("merge side")
    assert.equals("        M  b.txt", lines()[line_matching(" merge side ") + 1])
  end)

  it("copies the full sha of the commit under the cursor", function()
    open(template)
    cursor(2)
    log.copy_sha()
    assert.equals(F.git(repo, "rev-parse", "HEAD~1"), vim.fn.getreg('"'))
  end)

  it("says copied after the clipboard has answered, and why when it did not take it", function()
    local name = "lib.nvim.cross.copy_to_clipboard"
    local notify = require("gitsuite.util.notify")
    local lib, info, warn = package.loaded[name], notify.info, notify.warn
    local said, answer = {}, nil
    package.loaded[name] = function(_, on_done)
      answer = on_done
    end
    notify.info = function(msg)
      said[#said + 1] = msg
    end
    notify.warn = notify.info
    local ok, err = pcall(function()
      open(template)
      cursor(2)
      log.copy_sha()
      local short = F.git(repo, "rev-parse", "HEAD~1"):sub(1, 7)
      assert.same({}, said)
      answer(true)
      assert.same({ "Copied " .. short }, said)
      log.copy_sha()
      answer(false, "failed: wl-copy")
      assert.equals(short .. " not on the clipboard (failed: wl-copy), p puts it", said[2])
    end)
    package.loaded[name], notify.info, notify.warn = lib, info, warn
    assert(ok, err)
  end)

  it("hides and shows the graph", function()
    open(template)
    log.toggle_graph()
    assert.truthy(lines()[4]:find("^%x+ merge side"), lines()[4])
    log.toggle_graph()
    assert.truthy(lines()[4]:find("● ┐ merge side", 1, true), lines()[4])
  end)

  it("says so for a branch without commits", function()
    open(empty)
    assert.same({ "  No commits yet" }, lines())
  end)

  it("reads git's answer in English whatever the user's language is", function()
    -- "Ihr aktueller Branch 'main' hat noch keine Commits." is no message this panel knows.
    local git = require("lib.nvim.git")
    local real, env = git.log_async, nil
    git.log_async = function(range, opts, on_done)
      env = opts.env
      return real(range, opts, on_done)
    end
    local ok, err = pcall(open, empty)
    git.log_async = real
    assert.is_true(ok, tostring(err))
    assert.same({ LC_ALL = "C", LANGUAGE = "C" }, env)
  end)

  it("binds every key of its key table on the list buffer", function()
    open(template)
    for _, k in ipairs(log.keys()) do
      for _, lhs in ipairs(k.keys) do
        assert.is_true(vim.fn.maparg(lhs, "n", false, true).buffer == 1, lhs)
      end
    end
  end)

  describe("a file's diff", function()
    local real_diff, got

    before_each(function()
      real_diff = package.loaded["diff"]
      got = nil
      package.loaded["diff"] = {
        run = function(args, o)
          local function side(buf)
            return {
              name = vim.api.nvim_buf_get_name(buf),
              lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false),
            }
          end
          got = {
            source = side(args.source),
            target = side(args.target),
            bufs = { args.source, args.target },
          }
          o.on_done(nil, nil)
        end,
      }
    end)

    after_each(function()
      package.loaded["diff"] = real_diff
    end)

    ---@param subject string
    ---@param file string
    local function open_file_diff(subject, file)
      open(template)
      unfold(subject)
      cursor(line_matching("^        %u  " .. vim.pesc(file) .. "$"))
      log.open_item()
      assert(
        vim.wait(20000, function()
          return got ~= nil
        end, 10),
        "diff.nvim was not called"
      )
    end

    it("hands both versions to diff.nvim and closes the panel", function()
      open_file_diff("edit a", "a.txt")
      assert.same({ "two" }, got.source.lines)
      assert.same({ "three" }, got.target.lines)
      local short = F.git(repo, "rev-parse", "--short=7", "HEAD")
      assert.truthy(
        got.target.name:find("gitsuite://" .. short .. "/a.txt", 1, true),
        got.target.name
      )
      assert.is_nil(log.state(), "the panel closed")
      for _, buf in ipairs(got.bufs) do
        assert.is_false(vim.api.nvim_buf_is_valid(buf), "the hand-over buffers are wiped")
      end
    end)

    it("diffs an added file against nothing", function()
      open_file_diff("add c", "c.txt")
      assert.same({ "" }, got.source.lines)
      assert.same({ "c" }, got.target.lines)
      assert.truthy(got.source.name:find("gitsuite://empty/c.txt", 1, true), got.source.name)
    end)

    it("diffs a deleted file against nothing", function()
      open_file_diff("remove b", "b.txt")
      assert.same({ "side" }, got.source.lines)
      assert.same({ "" }, got.target.lines)
    end)
  end)

  it("goes to the status panel with s, and back with the status panel's l", function()
    local start_win = vim.api.nvim_get_current_win()
    open(template)
    log.status()
    assert(
      vim.wait(20000, function()
        return panel.state() ~= nil and panel.idle()
      end, 10),
      "the status panel did not open"
    )
    assert.is_nil(log.state())
    assert.equals(resolved(repo), panel.state().root)
    assert.equals(start_win, panel.state().origin_win, "the window it came from carries over")
    panel.log()
    wait_idle()
    assert.is_nil(panel.state())
    assert.equals(resolved(repo), log.state().root)
    assert.equals(start_win, log.state().origin_win)
  end)

  it("opens on the other panel's repository from inside it, one panel at a time", function()
    open(template)
    -- The cwd is no repository: only the focused panel can name the one meant.
    require("gitsuite.features.ui").panel()
    assert(
      vim.wait(20000, function()
        return panel.state() ~= nil and panel.idle()
      end, 10),
      "the status panel did not open"
    )
    assert.equals(resolved(repo), panel.state().root)
    assert.is_nil(log.state(), "the log closed")
    require("gitsuite.features.ui").log()
    wait_idle()
    assert.equals(resolved(repo), log.state().root)
    assert.is_nil(panel.state(), "the status panel closed")
  end)
end)
