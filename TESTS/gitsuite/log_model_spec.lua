-- TESTS/gitsuite/log_model_spec.lua -- gitsuite.features.ui.log.model: the log panel's pure logic
-- (graph, lines, highlights, which git call shows what), without a window and without git.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's
local model = require("gitsuite.features.ui.log.model")

local NOW = 1800000000

---@param sha string
---@param parents? string[]
---@param over? table
---@return Lib.Git.LogEntry
local function entry(sha, parents, over)
  return vim.tbl_extend("force", {
    sha = sha,
    parents = parents or {},
    author = "Ann Author",
    email = "ann@example.com",
    author_time = NOW - 3 * 86400,
    commit_time = NOW - 3 * 86400,
    refs = {},
    subject = "subject of " .. sha,
    body = "",
  }, over or {})
end

---@param entries Lib.Git.LogEntry[]
---@return string[] graph rows
local function graph(entries)
  local state, out = model.graph_new(), {}
  for i, e in ipairs(entries) do
    out[i] = model.graph_row(state, e)
  end
  return out
end

---@return Gitsuite.Log.RenderOpts
local function opts(over)
  return vim.tbl_extend("force", {
    width = 80,
    graph = true,
    remotes = { origin = true },
    expanded = {},
    files = {},
    now = NOW,
    done = true,
    loading = false,
    err = nil,
  }, over or {})
end

---@param rows Gitsuite.Log.Row[]
---@param o? table
---@return string[], Gitsuite.Log.Item[], Gitsuite.Log.Hl[]
local function render(rows, o)
  return model.render(rows, opts(o))
end

describe("gitsuite.features.ui.log.model", function()
  describe("age", function()
    it("names the age in the largest unit that fits", function()
      assert.equals("now", model.age(NOW - 10, NOW))
      assert.equals("5m", model.age(NOW - 300, NOW))
      assert.equals("3h", model.age(NOW - 3 * 3600, NOW))
      assert.equals("13d", model.age(NOW - 13 * 86400, NOW))
      assert.equals("2w", model.age(NOW - 14 * 86400, NOW))
      assert.equals("4mo", model.age(NOW - 125 * 86400, NOW))
      assert.equals("2y", model.age(NOW - 800 * 86400, NOW))
    end)

    it("says now for a commit dated in the future and ? without a date", function()
      assert.equals("now", model.age(NOW + 5000, NOW))
      assert.equals("?", model.age(nil, NOW))
    end)
  end)

  describe("fit", function()
    it("keeps what fits and cuts the rest with an ellipsis, by display width", function()
      assert.equals("abc", model.fit("abc", 3))
      assert.equals("ab…", model.fit("abcd", 3))
      assert.equals("ä…", model.fit("äöü", 2))
      -- A wide character is never split: two columns for 世, one for the ellipsis.
      assert.equals("世…", model.fit("世界世界", 4))
      assert.equals("", model.fit("abc", 0))
    end)
  end)

  describe("refs", function()
    it("splits HEAD -> branch and tells branches, remote branches and tags apart", function()
      assert.same(
        {
          { text = "HEAD", kind = "head" },
          { text = "main", kind = "branch" },
          { text = "origin/main", kind = "remote" },
          { text = "feature/x", kind = "branch" },
          { text = "v1.0", kind = "tag" },
          { text = "grafted", kind = "other" },
        },
        model.refs({ "HEAD -> main", "origin/main", "feature/x", "tag: v1.0", "grafted" }, {
          origin = true,
        })
      )
      assert.same({ { text = "HEAD", kind = "head" } }, model.refs({ "HEAD" }, {}))
    end)
  end)

  describe("graph", function()
    it("draws a straight history as one lane", function()
      assert.same(
        { "●", "●", "●" },
        graph({ entry("c", { "b" }), entry("b", { "a" }), entry("a") })
      )
    end)

    it(
      "opens a lane for a merge's second parent and closes it where the branches forked",
      function()
        assert.same(
          { "● ┐", "● │", "│ ●", "● ┘" },
          graph({
            entry("m", { "x", "y" }),
            entry("x", { "b" }),
            entry("y", { "b" }),
            entry("b"),
          })
        )
      end
    )

    it("reuses a free lane and gives a commit no lane waits for a lane of its own", function()
      local state = model.graph_new()
      assert.equals("●", model.graph_row(state, entry("a")))
      assert.same({}, state.lanes, "a root commit frees its lane")
      assert.equals("●", model.graph_row(state, entry("z", { "y" })))
      assert.equals("│ ●", model.graph_row(state, entry("q", { "y" })))
      assert.equals("● ┘", model.graph_row(state, entry("y")))
      assert.same({}, state.lanes)
    end)

    it("draws a lane that starts left of the commit with ┌", function()
      local state = model.graph_new()
      state.lanes = { false, "m" }
      assert.equals("┌ ●", model.graph_row(state, entry("m", { "p1", "p2" })))
      assert.same({ "p2", "p1" }, state.lanes)
    end)

    it("follows at most MAX_LANES lanes when merge parents never show up", function()
      local state = model.graph_new()
      for i = 1, 100 do
        model.graph_row(state, entry("m" .. i, { "m" .. (i + 1), "gone" .. i }))
        assert.is_true(#state.lanes <= model.MAX_LANES, "lanes: " .. #state.lanes)
      end
      local row = model.graph_row(state, entry("m101", { "m102" }))
      assert.is_true(vim.fn.strchars(row) <= 2 * model.MAX_LANES, row)
    end)

    it("carries over from one page to the next", function()
      local state = model.graph_new()
      model.graph_row(state, entry("m", { "x", "y" }))
      -- The next page starts here, with the same state.
      assert.equals("● │", model.graph_row(state, entry("x", { "b" })))
    end)
  end)

  describe("render", function()
    it("puts sha, graph, refs and subject on the left, author and age on the right", function()
      local rows = {
        {
          entry = entry("1234567890abcdef", { "p" }, { refs = { "HEAD -> main", "origin/main" } }),
          graph = "●",
        },
      }
      local lines, items, hls = render(rows, { width = 90 })
      assert.equals(
        "1234567 ● (HEAD, main, origin/main) subject of 1234567890abcdef",
        lines[1]:match("^(.-)%s%s+Ann Author 3d$")
      )
      assert.equals(90, vim.fn.strdisplaywidth(lines[1]))
      assert.equals("commit", items[1].kind)
      local groups = {}
      for _, h in ipairs(hls) do
        groups[#groups + 1] = h.group
          .. "="
          .. lines[1]:sub(h.col_start + 1, h.col_end == -1 and -1 or h.col_end)
      end
      assert.same({
        "GitsuiteLogSha=1234567",
        "GitsuiteLogGraph=●",
        "GitsuiteLogHead=HEAD",
        "GitsuiteLogBranch=main",
        "GitsuiteLogRemote=origin/main",
        "GitsuiteLogMuted=Ann Author 3d",
      }, groups)
    end)

    it("leaves the graph out when it is off", function()
      local lines = render({ { entry = entry("abcdef0123"), graph = "●" } }, { graph = false })
      assert.truthy(lines[1]:find("^abcdef0 subject"), lines[1])
    end)

    it("cuts a long subject so author and age stay in view", function()
      local long = entry(
        "abcdef0123",
        {},
        { subject = ("word "):rep(40), author = "A Very Long Author Name" }
      )
      local lines = render({ { entry = long, graph = "●" } }, { width = 60 })
      assert.equals(60, vim.fn.strdisplaywidth(lines[1]))
      assert.truthy(lines[1]:find("… +A Very Long A… 3d$"), lines[1])
    end)

    it("drops the author in a narrow window and keeps the age", function()
      local lines = render({ { entry = entry("abcdef0123"), graph = "●" } }, { width = 40 })
      assert.equals(40, vim.fn.strdisplaywidth(lines[1]))
      assert.truthy(lines[1]:find("subject of abcdef0123 +3d$"), lines[1])
      assert.falsy(lines[1]:find("Ann Author", 1, true), lines[1])
    end)

    it("lists the files of an unfolded commit under it, and a note while they are read", function()
      local a, b = entry("aaaaaaa1"), entry("bbbbbbb2")
      local rows = { { entry = a, graph = "●" }, { entry = b, graph = "●" } }
      local lines, items = render(rows, {
        expanded = { aaaaaaa1 = true, bbbbbbb2 = true },
        files = {
          aaaaaaa1 = { { status = "M", path = "lua/x.lua" }, { status = "A", path = "new file" } },
          bbbbbbb2 = "…",
        },
      })
      assert.same({ "        M  lua/x.lua", "        A  new file" }, { lines[2], lines[3] })
      assert.equals("file", items[2].kind)
      assert.equals("new file", items[3].file.path)
      assert.equals("        …", lines[5])
      assert.equals("note", items[5].kind)
    end)

    it("ends with a note: more to come, being read, failed, or nothing at all", function()
      local rows = { { entry = entry("aaaaaaa1"), graph = "●" } }
      assert.equals("  … more below", render(rows, { done = false })[2])
      assert.equals("  …", render(rows, { done = false, loading = true })[2])
      assert.equals("  git log failed: x", render(rows, { err = "git log failed: x" })[2])
      assert.is_nil(render(rows)[2], "a history read to its end has no note")
      assert.same({ "  No commits yet" }, (render({})))
    end)
  end)

  describe("locate", function()
    it("finds the same file, else its commit, else stays on the line", function()
      local a = { entry = entry("aaaaaaa1"), graph = "" }
      local file = { status = "M", path = "x" }
      local items = {
        { kind = "commit", row = a },
        { kind = "file", row = a, file = file },
      }
      assert.equals(
        2,
        model.locate(items, { kind = "file", row = a, file = { status = "M", path = "x" } }, 1)
      )
      assert.equals(
        1,
        model.locate(items, { kind = "file", row = a, file = { status = "M", path = "gone" } }, 2)
      )
      assert.equals(2, model.locate(items, nil, 5), "clamped to the last line")
    end)
  end)

  describe("files and diffs", function()
    it("lists a commit's files against its first parent, a root commit against nothing", function()
      local args = model.files_args(entry("c", { "p1", "p2" }))
      assert.same({ "p1", "c" }, { args[#args - 1], args[#args] })
      local root = model.files_args(entry("r"))
      assert.same({ "--root", "r" }, { root[#root - 1], root[#root] })
    end)

    it("parses diff-tree -z --name-status", function()
      assert.same({
        { status = "M", path = "a.txt" },
        { status = "A", path = "dir/b c.txt" },
        { status = "D", path = "gone" },
      }, model.parse_files("M\0a.txt\0A\0dir/b c.txt\0D\0gone\0"))
      assert.same({}, model.parse_files(""))
    end)

    it(
      "diffs a file between the first parent and the commit; added and deleted have one side",
      function()
        local e = entry("c", { "p1", "p2" })
        local old, new = model.sides(e, { status = "M", path = "f" })
        assert.same({ rev = "p1", path = "f" }, old)
        assert.same({ rev = "c", path = "f" }, new)
        old, new = model.sides(e, { status = "A", path = "f" })
        assert.is_nil(old)
        assert.same({ rev = "c", path = "f" }, new)
        old, new = model.sides(e, { status = "D", path = "f" })
        assert.same({ rev = "p1", path = "f" }, old)
        assert.is_nil(new)
        old = model.sides(entry("r"), { status = "M", path = "f" })
        assert.is_nil(old, "a root commit has no parent to diff against")
      end
    )

    it("previews a commit whole and a file alone, the path taken literally", function()
      local row = { entry = entry("c", { "p" }), graph = "" }
      local commit = model.preview_args({ kind = "commit", row = row })
      assert.equals("c", commit[#commit])
      assert.truthy(vim.tbl_contains(commit, "--stat"))
      local file =
        model.preview_args({ kind = "file", row = row, file = { status = "M", path = "a[1].txt" } })
      assert.same({ "c", "--", ":(literal)a[1].txt" }, vim.list_slice(file, #file - 2))
      assert.is_nil(model.preview_args({ kind = "note" }))
      assert.is_nil(model.preview_args(nil))
    end)
  end)
end)
