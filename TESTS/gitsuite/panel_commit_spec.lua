-- TESTS/gitsuite/panel_commit_spec.lua -- the status panel's commit buffer (`c`, `A`): its message
-- rules without git, and what `:w` does to a real repository.
--
-- A case may take 60 s here, not the project's 30 s: the body of the second describe builds the template repository
-- with seven git processes, and on a Windows machine at 100 % CPU that alone ran past 30 s (2026-12-15); unloaded it
-- takes well under a second and the slowest case about 5 s.
-- @timeout case=60000
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's
local dir_of_spec = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local editor_scope = dofile(dir_of_spec .. "editor_scope.lua")
local F = dofile(dir_of_spec .. "git_fixture.lua")

describe("gitsuite.features.ui.panel.commit: message and template", function()
  local commit = require("gitsuite.features.ui.panel.commit")

  it("leaves out comment lines and the blank lines around the message", function()
    assert.equals(
      "subject\n\nbody line",
      commit.message({ "", "subject  ", "", "body line", "", "# help", "#\tmodified: a" })
    )
  end)

  it("an empty or comment-only message is nil", function()
    assert.is_nil(commit.message({}))
    assert.is_nil(commit.message({ "", "   ", "# only help" }))
  end)

  it("lists the staged files under the help, with the prefilled message on top", function()
    local lines = commit.template("last subject\n\nlast body\n", {
      { path = "a.txt", code = "M ", mark = "M" },
      { path = "new.txt", orig_path = "old.txt", code = "R ", mark = "R" },
    }, true)
    assert.equals("last subject", lines[1])
    assert.equals("last body", lines[3])
    local text = table.concat(lines, "\n")
    assert.truthy(text:find("AMENDS", 1, true), text)
    assert.truthy(text:find("#\tmodified:   a.txt", 1, true), text)
    assert.truthy(text:find("#\trenamed:    old.txt -> new.txt", 1, true), text)
    assert.equals("last subject\n\nlast body", commit.message(lines), "the help never reaches git")
  end)

  it("starts with an empty first line when there is nothing to fill in", function()
    local lines = commit.template(nil, { { path = "a.txt", code = "A ", mark = "A" } }, false)
    assert.equals("", lines[1])
    assert.is_nil(commit.message(lines))
  end)
end)

describe("gitsuite.features.ui.panel.commit: :w commits", function()
  editor_scope.install()

  local panel
  local template = F.template_root() .. "/repo"
  vim.fn.mkdir(template, "p")
  F.git(template, "init", "-q", "-b", "main")
  F.git(template, "config", "core.autocrlf", "false")
  -- The panel's own commit sees no global config (minimal_init keeps it away): the repository
  -- carries the identity, and signs nothing.
  F.git(template, "config", "user.name", "t")
  F.git(template, "config", "user.email", "t@example.invalid")
  F.git(template, "config", "commit.gpgsign", "false")
  vim.fn.writefile({ "one" }, template .. "/a.txt")
  F.git(template, "add", "-A")
  F.git(template, "commit", "-q", "-m", "first")

  local repo
  local count = 0
  local messages
  local real_notify = {}

  local function wait_idle()
    assert(
      vim.wait(20000, function()
        return panel.state() ~= nil and panel.idle()
      end, 10),
      "the panel did not settle"
    )
  end

  ---@return integer
  local function commit_count()
    return tonumber((F.git(repo, "rev-list", "--count", "HEAD")))
  end

  ---@return string
  local function head_message()
    return F.git(repo, "log", "-1", "--format=%B")
  end

  --- The commit buffer the panel opened, once it is there.
  ---@return integer bufnr
  local function commit_buffer()
    local buf
    assert(
      vim.wait(10000, function()
        for _, b in ipairs(vim.api.nvim_list_bufs()) do
          if
            vim.api.nvim_buf_get_name(b):match("^gitsuite://")
            and vim.bo[b].filetype == "gitcommit"
          then
            buf = b
            return true
          end
        end
        return false
      end, 10),
      "no commit buffer opened"
    )
    return buf
  end

  ---@param buf integer
  ---@param lines string[] replaces the message lines above the help
  local function write_message(buf, lines)
    local all = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local help = 1
    while all[help] and all[help]:sub(1, 1) ~= "#" do
      help = help + 1
    end
    vim.api.nvim_buf_set_lines(
      buf,
      0,
      help - 1,
      false,
      vim.list_extend(vim.deepcopy(lines), { "" })
    )
  end

  --- `:w` in the commit buffer, then wait until git answered.
  ---@param buf integer
  local function write(buf)
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("write")
    end)
    vim.wait(50)
    assert(
      vim.wait(20000, function()
        return require("gitsuite.features.ui.panel.commit").idle() and panel.idle()
      end, 10),
      "the commit did not finish"
    )
  end

  before_each(function()
    package.loaded["gitsuite.features.ui.panel"] = nil
    package.loaded["gitsuite.features.ui.panel.commit"] = nil
    panel = require("gitsuite.features.ui.panel")
    count = count + 1
    repo = F.template_root() .. "/case" .. count
    F.copy(template, repo)
    messages = {}
    local notify = require("gitsuite.util.notify")
    real_notify = { info = notify.info, warn = notify.warn, error = notify.error }
    for level in pairs(real_notify) do
      notify[level] = function(msg)
        messages[#messages + 1] = level .. ": " .. msg
      end
    end
  end)

  after_each(function()
    local notify = require("gitsuite.util.notify")
    for level, fn in pairs(real_notify) do
      notify[level] = fn
    end
    if panel.state() then panel.close() end
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(b):match("^gitsuite://") then
        pcall(vim.api.nvim_buf_delete, b, { force = true })
      end
    end
    vim.cmd("stopinsert")
  end)

  ---@param pattern string
  ---@return boolean
  local function said(pattern)
    for _, m in ipairs(messages) do
      if m:find(pattern, 1, true) then return true end
    end
    return false
  end

  local function open_panel()
    panel.open(repo)
    wait_idle()
  end

  it("the commit float draws our border until 'winborder' is set", function()
    if vim.fn.exists("&winborder") == 0 then
      print("n/a  'winborder' came with Neovim 0.11")
      return
    end
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    local winborder, seen = vim.o.winborder, {}
    for _, option in ipairs({ "", "double" }) do
      vim.o.winborder = option
      panel.commit(false)
      local buf = commit_buffer()
      seen[#seen + 1] = vim.api.nvim_win_get_config(vim.fn.bufwinid(buf)).border[1]
      vim.api.nvim_buf_delete(buf, { force = true })
    end
    vim.o.winborder = winborder
    assert.same({ "╭", "╔" }, seen)
  end)

  it("c opens the buffer, :w commits the staged change and the panel reloads", function()
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    local before = commit_count()
    panel.commit(false)
    local buf = commit_buffer()
    assert.equals("gitcommit", vim.bo[buf].filetype)
    assert.truthy(
      table
        .concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
        :find("modified:   a.txt", 1, true)
    )
    write_message(buf, { "change a", "", "because" })
    write(buf)
    assert(
      vim.wait(10000, function()
        return commit_count() == before + 1
      end, 20),
      "a commit was made"
    )
    assert.equals("change a\n\nbecause", head_message())
    assert.is_false(vim.api.nvim_buf_is_valid(buf), "the buffer is gone after the commit")
    wait_idle()
    assert.same(
      { "Nothing to commit, working tree clean" },
      vim.api.nvim_buf_get_lines(panel.state().files.bufnr, 0, -1, false)
    )
  end)

  it("an empty message commits nothing and keeps the buffer", function()
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    local before = commit_count()
    panel.commit(false)
    local buf = commit_buffer()
    write(buf)
    assert.equals(before, commit_count())
    assert.is_true(vim.api.nvim_buf_is_valid(buf))
    assert.is_true(said("empty message"), vim.inspect(messages))
  end)

  it("with nothing staged, c says so and opens nothing", function()
    open_panel()
    panel.commit(false)
    vim.wait(200)
    assert.is_true(said("nothing staged"), vim.inspect(messages))
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      assert.is_nil(vim.api.nvim_buf_get_name(b):match("^gitsuite://commit"))
    end
  end)

  it("A fills in the last message and amends instead of adding a commit", function()
    open_panel()
    local before = commit_count()
    panel.commit(true)
    local buf = commit_buffer()
    assert.equals("first", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    write_message(buf, { "reworded" })
    write(buf)
    assert(
      vim.wait(10000, function()
        return head_message() == "reworded"
      end, 20),
      "the last commit was reworded"
    )
    assert.equals(before, commit_count())
  end)

  it(":w with a file name does not commit", function()
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    local before = commit_count()
    panel.commit(false)
    local buf = commit_buffer()
    write_message(buf, { "a draft" })
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("write " .. vim.fn.fnameescape(repo .. "/draft.txt"))
    end)
    wait_idle()
    assert(vim.wait(20000, require("gitsuite.features.ui.panel.commit").idle, 10))
    assert.equals(before, commit_count())
    assert.is_true(vim.bo[buf].modified)
    assert.is_true(said("without a file name"), vim.inspect(messages))
  end)

  it(":saveas does not commit, and the buffer stays the commit buffer", function()
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    local before = commit_count()
    panel.commit(false)
    local buf = commit_buffer()
    local name = vim.api.nvim_buf_get_name(buf)
    write_message(buf, { "a draft" })
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("saveas " .. vim.fn.fnameescape(repo .. "/draft.txt"))
    end)
    wait_idle()
    assert(vim.wait(20000, require("gitsuite.features.ui.panel.commit").idle, 10))
    assert.equals(before, commit_count(), "nothing committed")
    vim.wait(1000, function()
      return vim.api.nvim_buf_get_name(buf) == name
    end, 5)
    assert.equals(name, vim.api.nvim_buf_get_name(buf))
    write(buf)
    assert.equals(before + 1, commit_count())
    assert.equals("a draft", head_message())
  end)

  it("c twice before git answered opens one commit buffer", function()
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    panel.commit(false)
    panel.commit(false)
    wait_idle()
    commit_buffer()
    local named, filetype = 0, 0
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(b):match("^gitsuite://") then named = named + 1 end
      if vim.bo[b].filetype == "gitcommit" then filetype = filetype + 1 end
    end
    assert.same({ 1, 1 }, { named, filetype })
    local floats = vim.tbl_filter(function(w)
      return vim.bo[vim.api.nvim_win_get_buf(w)].filetype == "gitcommit"
    end, vim.api.nvim_list_wins())
    assert.equals(1, #floats)
    assert.equals("", vim.v.errmsg)
  end)

  it("A does not amend a commit made since its message was opened", function()
    open_panel()
    panel.commit(true)
    local buf = commit_buffer()
    F.git(repo, "commit", "-q", "--allow-empty", "-m", "made in a terminal")
    write_message(buf, { "first, reworded" })
    write(buf)
    assert.is_true(said("another one than when"), vim.inspect(messages))
    assert.equals("made in a terminal", head_message())
    assert.equals("first, reworded", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    assert.is_true(vim.bo[buf].modified)
  end)

  it("a refusing hook keeps the buffer, its text and the window, and says why", function()
    local hook = repo .. "/.git/hooks/commit-msg"
    vim.fn.mkdir(repo .. "/.git/hooks", "p")
    vim.fn.writefile({ "#!/bin/sh", "echo 'hook says no' >&2", "exit 1" }, hook)
    vim.fn.setfperm(hook, "rwxr-xr-x")
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    local before = commit_count()
    panel.commit(false)
    local buf = commit_buffer()
    write_message(buf, { "blocked" })
    -- :wq closes the window at once; a failed commit brings it back
    vim.api.nvim_buf_call(buf, function()
      vim.cmd("write")
    end)
    vim.api.nvim_win_close(vim.fn.bufwinid(buf), true)
    assert(
      vim.wait(20000, function()
        return said("hook says no")
      end, 20),
      vim.inspect(messages)
    )
    assert.equals(before, commit_count())
    assert.is_true(vim.api.nvim_buf_is_valid(buf))
    assert.equals("blocked", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
    assert.is_true(vim.bo[buf].modified, "the text counts as unwritten again")
    assert.is_true(vim.fn.bufwinid(buf) ~= -1, "the window is back")
  end)

  it("fills in a pending merge's message", function()
    vim.fn.writefile(
      { "Merge branch 'topic'", "", "# Conflicts:", "#\ta.txt" },
      repo .. "/.git/MERGE_MSG"
    )
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    panel.commit(false)
    local buf = commit_buffer()
    assert.equals("Merge branch 'topic'", vim.api.nvim_buf_get_lines(buf, 0, 1, false)[1])
  end)

  it(":q! drops the message: the next c starts empty, nothing was committed", function()
    vim.fn.writefile({ "two" }, repo .. "/a.txt")
    F.git(repo, "add", "a.txt")
    open_panel()
    local before = commit_count()
    panel.commit(false)
    local buf = commit_buffer()
    write_message(buf, { "never written" })
    vim.api.nvim_win_close(vim.fn.bufwinid(buf), true) -- what :q! does to the float
    assert(
      vim.wait(5000, function()
        return not vim.api.nvim_buf_is_valid(buf)
      end, 10),
      "the dropped buffer is gone"
    )
    assert.is_true(said("message dropped"), vim.inspect(messages))
    panel.commit(false)
    local again = commit_buffer()
    assert.are_not.equal(buf, again)
    assert.equals("", vim.api.nvim_buf_get_lines(again, 0, 1, false)[1], "a fresh, empty message")
    assert.equals(before, commit_count())
  end)

  it("the float has the rounded border, or the one of panel.border", function()
    ---@param opts table
    ---@return any border as nvim_win_get_config reports it
    local function border_with(opts)
      require("gitsuite.config").setup(opts)
      open_panel()
      panel.commit(false)
      local buf = commit_buffer()
      local border = vim.api.nvim_win_get_config(vim.fn.bufwinid(buf)).border
      vim.api.nvim_buf_delete(buf, { force = true })
      panel.close()
      return border
    end
    local has_option = vim.fn.exists("&winborder") == 1
    local winborder = has_option and vim.o.winborder
    local ok, err = pcall(function()
      vim.fn.writefile({ "two" }, repo .. "/a.txt")
      F.git(repo, "add", "a.txt")
      assert.equals("╭", border_with({})[1])
      assert.equals("╔", border_with({ panel = { border = "double" } })[1])
      assert.equals("x", border_with({ panel = { border = { "x" } } })[1])
      local none = border_with({ panel = { border = "none" } })
      assert.is_true(none == nil or none == "none", vim.inspect(none))
      if has_option then
        vim.o.winborder = "double"
        assert.equals("╔", border_with({})[1])
        assert.equals("┌", border_with({ panel = { border = "single" } })[1])
        local empty = border_with({ panel = { border = "" } })
        assert.is_true(empty == nil or empty == "none", vim.inspect(empty))
      end
    end)
    if has_option then vim.o.winborder = winborder end
    require("gitsuite.config").setup({})
    assert.is_true(ok, tostring(err))
  end)

  it("a gate's quickfix list opens below without taking the focus from the message", function()
    require("gitsuite.config").setup({ panel = { commit_gates = { "spell" } } })
    local ok, err = pcall(function()
      vim.fn.writefile({ "teh qick brwn fox" }, repo .. "/a.txt")
      F.git(repo, "add", "a.txt")
      open_panel()
      panel.commit(false)
      local buf = commit_buffer()
      assert(
        vim.wait(10000, function()
          return vim.fn.getqflist({ title = 0 }).title == "gitsuite: status spell"
            and vim.fn.getqflist({ winid = 0 }).winid ~= 0
        end, 10),
        "the spell gate opened its list"
      )
      vim.wait(50)
      assert.equals(buf, vim.api.nvim_get_current_buf(), "the cursor stays in the message")
    end)
    pcall(vim.cmd, "cclose")
    require("gitsuite.config").setup({})
    assert.is_true(ok, tostring(err))
  end)

  it("runs the configured gates on the panel's repository", function()
    local gates = require("gitsuite.features.status.gates")
    local real = gates.todos
    local seen
    gates.todos = function(dir)
      seen = dir
    end
    require("gitsuite.config").setup({ panel = { commit_gates = { "todos" } } })
    local ok, err = pcall(function()
      vim.fn.writefile({ "two" }, repo .. "/a.txt")
      F.git(repo, "add", "a.txt")
      open_panel()
      panel.commit(false)
      commit_buffer()
    end)
    gates.todos = real
    require("gitsuite.config").setup({})
    assert.is_true(ok, tostring(err))
    assert.equals(panel.state().root, seen)
  end)
end)
