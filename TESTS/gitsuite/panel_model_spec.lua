-- TESTS/gitsuite/panel_model_spec.lua -- gitsuite.features.ui.panel.model: the status panel's pure logic
-- (sections, lines, targets, which lib.nvim.git call a key makes), without a window and without git.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's
local model = require("gitsuite.features.ui.panel.model")

---@param t table<string, string|{ [1]: string, [2]: string }> path -> code, or { code, orig_path }
---@return Lib.Git.StatusMap
local function status(t)
  local map = {}
  for path, v in pairs(t) do
    if type(v) == "table" then
      map[path] = { code = v[1], orig_path = v[2] }
    else
      map[path] = { code = v }
    end
  end
  return map
end

describe("gitsuite.features.ui.panel.model", function()
  describe("classify", function()
    it("puts a file into staged, unstaged or both by its XY code", function()
      assert.same({ "staged" }, model.classify("M "))
      assert.same({ "unstaged" }, model.classify(" M"))
      assert.same({ "staged", "unstaged" }, model.classify("MM"))
      assert.same({ "staged", "unstaged" }, model.classify("AM"))
      assert.same({ "staged" }, model.classify("R "))
      assert.same({ "unstaged" }, model.classify(" D"))
    end)

    it("knows untracked, ignored and every unmerged code", function()
      assert.same({ "untracked" }, model.classify("??"))
      assert.same({}, model.classify("!!"))
      for _, code in ipairs({ "DD", "AU", "UD", "UA", "DU", "AA", "UU" }) do
        assert.same({ "conflicts" }, model.classify(code), code)
      end
    end)
  end)

  describe("a file git lists twice (git rm --cached)", function()
    it("is a staged deletion and an untracked file", function()
      local by = model.entries({ ["a.txt"] = { code = "??", index_code = "D " } })
      assert.same({ { path = "a.txt", code = "D ", mark = "D" } }, by.staged)
      assert.same({ { path = "a.txt", code = "??", mark = "?" } }, by.untracked)
      assert.same({}, by.unstaged)
      assert.same(
        { "▾ Staged (1)", "  D  a.txt", "", "▾ Untracked (1)", "  ?  a.txt" },
        (model.render(by))
      )
    end)

    it("is untracked only with a lib.nvim that has no index_code", function()
      local by = model.entries({ ["a.txt"] = { code = "??" } })
      assert.same({}, by.staged)
      assert.same({ { path = "a.txt", code = "??", mark = "?" } }, by.untracked)
    end)
  end)

  describe("entries and render", function()
    local by = model.entries(status({
      ["b.lua"] = "MM",
      ["a.lua"] = " M",
      ["new.lua"] = { "R ", "old.lua" },
      ["c.txt"] = "??",
      ["x.lua"] = "UU",
      ["ign"] = "!!",
    }))

    it("sorts every section by path and shows the section's own mark", function()
      local function paths(list)
        local out = {}
        for i, e in ipairs(list) do
          out[i] = e.path .. ":" .. e.mark
        end
        return out
      end
      assert.same({ "b.lua:M", "new.lua:R" }, paths(by.staged))
      assert.same({ "a.lua:M", "b.lua:M" }, paths(by.unstaged))
      assert.same({ "c.txt:?" }, paths(by.untracked))
      assert.same({ "x.lua:U" }, paths(by.conflicts))
    end)

    it("draws sections in a fixed order with a blank line between them", function()
      local lines, items = model.render(by)
      assert.same({
        "▾ Conflicts (1)",
        "  U  x.lua",
        "",
        "▾ Staged (2)",
        "  M  b.lua",
        "  R  new.lua ← old.lua",
        "",
        "▾ Unstaged (2)",
        "  M  a.lua",
        "  M  b.lua",
        "",
        "▾ Untracked (1)",
        "  ?  c.txt",
      }, lines)
      assert.equals("header", items[1].kind)
      assert.equals("x.lua", items[2].entry.path)
      assert.is_nil(items[3])
      assert.equals("staged", items[5].section)
      assert.equals("unstaged", items[10].section)
      assert.equals("old.lua", items[6].entry.orig_path)
    end)

    it("shows only the header of a collapsed section", function()
      local lines, items = model.render(by, { staged = true })
      assert.equals("▸ Staged (2)", lines[4])
      assert.equals("", lines[5])
      assert.equals("▾ Unstaged (2)", lines[6])
      assert.equals("header", items[4].kind)
    end)

    it("says so for a clean tree", function()
      local lines, items = model.render(model.entries({}))
      assert.same({ "Nothing to commit, working tree clean" }, lines)
      assert.same({}, items)
    end)

    it("highlights the mark of each file line", function()
      local _, _, hls = model.render(by)
      local seen = {}
      for _, h in ipairs(hls) do
        seen[h.group] = true
      end
      assert.is_true(seen.GitsuitePanelConflict)
      assert.is_true(seen.GitsuitePanelRenamed)
      assert.is_true(seen.GitsuitePanelUntracked)
      assert.is_true(seen.GitsuitePanelHeader)
    end)

    it("finds a file's line again, or a header without a path; nil when it is gone", function()
      local _, items = model.render(by)
      assert.equals(10, model.find_line(items, "unstaged", "b.lua"))
      assert.equals(2, model.find_line(items, "conflicts", "x.lua"))
      assert.equals(8, model.find_line(items, "unstaged", nil))
      assert.is_nil(model.find_line(items, "unstaged", "gone.lua"))
      local _, after = model.render(model.entries(status({ ["a.lua"] = " M" })))
      assert.is_nil(model.find_line(after, "staged", "b.lua"))
    end)

    it(
      "nearest: the next file at or below the line, else the last above, never a header",
      function()
        local _, items = model.render(by)
        -- 1 Conflicts, 2 x.lua, 3 "", 4 Staged, 5 b.lua, 6 new.lua, 7 "", 8 Unstaged, 9 a.lua, 10 b.lua
        assert.equals(9, model.nearest(items, 8, 13))
        assert.equals(5, model.nearest(items, 3, 13))
        assert.equals(13, model.nearest(items, 13, 13))
        assert.equals(13, model.nearest(items, 20, 13))
        local _, only_headers = model.render(by, {
          conflicts = true,
          staged = true,
          unstaged = true,
          untracked = true,
        })
        assert.equals(1, model.nearest(only_headers, 5, #only_headers))
        assert.equals(1, model.nearest({}, 3, 1))
      end
    )

    it("spot and locate keep a file's position within its section across a redraw", function()
      local before = model.entries(status({ ["a.lua"] = " M", ["b.lua"] = " M", ["c.lua"] = " M" }))
      local _, items = model.render(before)
      -- 1 Unstaged, 2 a.lua, 3 b.lua, 4 c.lua
      local spot = model.spot(items, 3)
      assert.same({ section = "unstaged", path = "b.lua", index = 2, lnum = 3 }, spot)
      -- b.lua got staged: a Staged section appears above and shifts every line
      local after = model.entries(status({ ["a.lua"] = " M", ["b.lua"] = "M ", ["c.lua"] = " M" }))
      local lines, moved = model.render(after)
      local target = model.locate(moved, spot, #lines)
      assert.equals("c.lua", moved[target].entry.path, "the file now at b.lua's place")
      assert.equals("unstaged", moved[target].section)
      -- the last one of a section left: the new last one
      local last = model.spot(moved, target)
      local gone = model.entries(status({ ["a.lua"] = " M", ["b.lua"] = "M ", ["c.lua"] = "M " }))
      local l2, i2 = model.render(gone)
      assert.equals("a.lua", i2[model.locate(i2, last, #l2)].entry.path)
      -- the section is gone: the nearest file by line
      local none = model.entries(status({ ["a.lua"] = "M " }))
      local l3, i3 = model.render(none)
      assert.equals(
        "a.lua",
        i3[model.locate(i3, { section = "unstaged", path = "a.lua", index = 1, lnum = 5 }, #l3)].entry.path
      )
      -- a header stays a header; a line without an item is kept by its number
      assert.equals(1, model.locate(items, model.spot(items, 1), 4))
      assert.same({ lnum = 9 }, model.spot(items, 9))
    end)
  end)

  describe("targets and plan", function()
    local by = model.entries(status({
      ["a.lua"] = " M",
      ["b.lua"] = "MM",
      ["new.lua"] = { "R ", "old.lua" },
      ["c.txt"] = "??",
      ["x.lua"] = "UU",
    }))
    local _, items = model.render(by)
    -- lines: 1 Conflicts, 2 x.lua, 4 Staged, 5 b.lua, 6 new.lua, 8 Unstaged, 9 a.lua, 10 b.lua, 12 Untracked, 13 c.txt

    it("a header line targets every file of its section, also a collapsed one", function()
      local t = model.targets(items, by, 8, 8)
      assert.equals(2, #t)
      local _, closed = model.render(by, { unstaged = true })
      assert.equals(2, #model.targets(closed, by, 8, 8))
    end)

    it("a Visual range targets each file once, even when its header is in the range", function()
      local t = model.targets(items, by, 8, 10)
      assert.equals(2, #t)
    end)

    it(
      "stage stages conflicts, unstaged and untracked files and skips staged ones with a reason",
      function()
        local plans, skipped = model.plan("stage", model.targets(items, by, 1, 13))
        assert.equals(3, #plans)
        assert.same({ "x.lua" }, plans[1].paths)
        assert.equals("conflicts", plans[1].section)
        assert.same({ "a.lua", "b.lua" }, plans[2].paths)
        assert.same({ "c.txt" }, plans[3].paths)
        for _, p in ipairs(plans) do
          assert.equals("stage_async", p.fn)
        end
        assert.same({ "Staged: already staged" }, skipped)
      end
    )

    it("unstage of a staged rename takes its source path along", function()
      local plans = model.plan("unstage", model.targets(items, by, 6, 6))
      assert.equals("unstage_async", plans[1].fn)
      assert.same({ "new.lua", "old.lua" }, plans[1].paths)
    end)

    it("discard picks the right options per section and refuses a conflict", function()
      local plans, skipped = model.plan("discard", model.targets(items, by, 1, 13))
      assert.equals(3, #plans)
      assert.same({ staged = true }, plans[1].opts)
      assert.same({ "b.lua", "new.lua", "old.lua" }, plans[1].paths)
      assert.same({}, plans[2].opts)
      assert.same({ untracked = true }, plans[3].opts)
      assert.equals(1, #skipped)
      assert.truthy(skipped[1]:find(":Git conflict", 1, true))
    end)

    it("plans do not share their option tables", function()
      local a = model.plan("discard", model.targets(items, by, 13, 13))
      a[1].opts.dir = "/somewhere"
      local b = model.plan("discard", model.targets(items, by, 13, 13))
      assert.is_nil(b[1].opts.dir)
    end)
  end)

  describe("chunks", function()
    it("keeps every path, in order, in lists under the budget", function()
      local paths = {}
      for i = 1, 1000 do
        paths[i] = ("dir/file-%04d.lua"):format(i)
      end
      local chunks = model.chunks(paths, 1000)
      assert.is_true(#chunks > 1)
      local flat = {}
      for _, c in ipairs(chunks) do
        local size = 0
        for _, p in ipairs(c) do
          flat[#flat + 1] = p
          size = size + #p + 3
        end
        assert.is_true(size <= 1000)
      end
      assert.same(paths, flat)
    end)

    it("puts a path longer than the budget into a list of its own", function()
      local long = ("x"):rep(50)
      assert.same({ { "a" }, { long }, { "b" } }, model.chunks({ "a", long, "b" }, 10))
    end)
  end)

  describe("preview_args", function()
    it("diffs the index for staged, the work tree otherwise, nothing for untracked", function()
      local e = { path = "a.lua", code = "MM", mark = "M" }
      assert.same({
        "--no-optional-locks",
        "--literal-pathspecs",
        "diff",
        "--no-color",
        "--no-ext-diff",
        "--cached",
        "--",
        "a.lua",
      }, model.preview_args("staged", e))
      assert.same({
        "--no-optional-locks",
        "--literal-pathspecs",
        "diff",
        "--no-color",
        "--no-ext-diff",
        "--",
        "a.lua",
      }, model.preview_args("unstaged", e))
      assert.is_nil(model.preview_args("untracked", e))
    end)

    it("shows a staged rename as one diff of both paths", function()
      local args =
        model.preview_args("staged", { path = "new", orig_path = "old", code = "R ", mark = "R" })
      assert.same({ "-M", "--", "new", "old" }, vim.list_slice(args, 7, 10))
    end)
  end)

  it("draws 10 000 changed files well within a frame budget (no quadratic step)", function()
    local map = {}
    for i = 1, 10000 do
      map[("src/module-%05d/file.lua"):format(i)] = { code = (i % 3 == 0) and "MM" or " M" }
    end
    local t0 = vim.uv.hrtime()
    local by = model.entries(map)
    local lines, items = model.render(by)
    local ms = (vim.uv.hrtime() - t0) / 1e6
    assert.is_true(#lines > 10000)
    assert.equals("file", items[#lines].kind)
    -- Generous for a loaded CI machine; quadratic work on 13 334 lines would take seconds.
    assert.is_true(ms < 500, ("entries + render took %.1f ms"):format(ms))
  end)
  describe("operation", function()
    ---@param files table<string, string|true>
    local function probe(files)
      return function(name)
        return files[name]
      end
    end

    it("is nil when nothing stopped", function()
      assert.is_nil(model.operation(probe({})))
    end)

    it("names a merge, a cherry-pick and a revert", function()
      assert.same(
        { kind = "merge", label = "merging" },
        model.operation(probe({ MERGE_HEAD = "abc\n" }))
      )
      assert.equals("cherry-pick", model.operation(probe({ CHERRY_PICK_HEAD = "abc" })).kind)
      assert.equals("revert", model.operation(probe({ REVERT_HEAD = "abc" })).kind)
    end)

    it(
      "names a rebase with its branch and step, before a MERGE_HEAD of a merge it replays",
      function()
        local op = model.operation(probe({
          ["rebase-merge"] = true,
          ["rebase-merge/head-name"] = "refs/heads/feat/x\n",
          ["rebase-merge/msgnum"] = "2\n",
          ["rebase-merge/end"] = "5\r\n",
          MERGE_HEAD = "abc",
        }))
        assert.same({ kind = "rebase", label = "rebasing feat/x 2/5", branch = "feat/x" }, op)
      end
    )

    it("reads an apply rebase's step from next/last, and tells git am apart", function()
      local op = model.operation(probe({
        ["rebase-apply"] = true,
        ["rebase-apply/head-name"] = "refs/heads/main",
        ["rebase-apply/next"] = "1",
        ["rebase-apply/last"] = "3",
      }))
      assert.equals("rebasing main 1/3", op.label)
      local am = model.operation(probe({ ["rebase-apply"] = true, ["rebase-apply/applying"] = "" }))
      assert.equals("am", am.kind)
    end)

    it("a rebase of a detached HEAD has no branch", function()
      local op = model.operation(
        probe({ ["rebase-merge"] = true, ["rebase-merge/head-name"] = "detached HEAD\n" })
      )
      assert.same({ kind = "rebase", label = "rebasing" }, op)
      op = model.operation(probe({ ["rebase-merge"] = true }))
      assert.same({ kind = "rebase", label = "rebasing" }, op)
    end)

    it("continues and aborts with the operation's own command", function()
      assert.same(
        { "rebase", "--continue" },
        model.op_args({ kind = "rebase", label = "" }, "continue")
      )
      assert.same(
        { "cherry-pick", "--abort" },
        model.op_args({ kind = "cherry-pick", label = "" }, "abort")
      )
    end)
  end)

  it("marker_files reads the files with leftover conflict markers from git diff --check", function()
    local out = table.concat({
      "b c.txt:3: leftover conflict marker",
      "b c.txt:3: trailing whitespace.",
      "+<<<<<<< HEAD",
      "a.txt:1: leftover conflict marker",
      "a.txt:5: leftover conflict marker",
      "z.txt:2: trailing whitespace.",
    }, "\n")
    assert.same({ "a.txt", "b c.txt" }, model.marker_files(out))
    assert.same({}, model.marker_files(nil))
  end)
end)
