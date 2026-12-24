-- TESTS/gitsuite/dashboard_autoscan_spec.lua -- gitsuite.features.dashboard.autoscan: the search
-- for git repositories the empty dashboard offers, and the roots it suggests from the finds.
--
-- No git: a repository is a folder with a `.git` folder (or file) in it, built in a temp dir.
---@diagnostic disable: undefined-field -- luassert extends `assert` beyond stock Lua's.

describe("gitsuite.features.dashboard.autoscan", function()
  local autoscan
  local uv = vim.uv or vim.loop
  local WAIT_MS = 10000

  before_each(function()
    package.loaded["gitsuite.features.dashboard.autoscan"] = nil
    autoscan = require("gitsuite.features.dashboard.autoscan")
  end)

  ---@param list string[]
  ---@return string[]
  local function sorted(list)
    local out = vim.deepcopy(list)
    table.sort(out)
    return out
  end

  describe("common_roots", function()
    local HOME = "/home/u"

    it("one root: every repository directly below one folder", function()
      local s = autoscan.common_roots(
        { "/home/u/repos/a", "/home/u/repos/b", "/home/u/repos/c" },
        { home = HOME, ignore_case = false }
      )
      assert.equals(1, #s)
      assert.equals("/home/u/repos", s[1].root)
      assert.equals(3, #s[1].direct)
      assert.same({}, s[1].extra)
    end)

    it("one root with deeper repositories as extra paths", function()
      local s = autoscan.common_roots(
        { "/home/u/repos/a", "/home/u/repos/org/b", "/home/u/repos/org/c" },
        { home = HOME, ignore_case = false }
      )
      assert.equals(1, #s)
      assert.equals("/home/u/repos", s[1].root)
      assert.same({ "/home/u/repos/a" }, s[1].direct)
      assert.same({ "/home/u/repos/org/b", "/home/u/repos/org/c" }, sorted(s[1].extra))
    end)

    it("the deepest common folder, not the place the search started", function()
      local s = autoscan.common_roots(
        { "/home/u/src/work/a", "/home/u/src/work/b" },
        { home = HOME, ignore_case = false }
      )
      assert.equals(1, #s)
      assert.equals("/home/u/src/work", s[1].root)
    end)

    it("scattered below home: one suggestion per cluster, never home itself", function()
      local s = autoscan.common_roots({
        "/home/u/repos/a",
        "/home/u/repos/b",
        "/home/u/code/c",
      }, { home = HOME, ignore_case = false })
      assert.equals(2, #s)
      assert.equals("/home/u/repos", s[1].root) -- the bigger one first
      assert.equals(2, #s[1].repos)
      assert.equals("/home/u/code", s[2].root)
      for _, sug in ipairs(s) do
        assert.are_not.equal(HOME, sug.root)
      end
    end)

    it("across drives: no drive root and no empty root is suggested", function()
      local s = autoscan.common_roots({ "C:/repos/a", "D:/repos/b", "D:/repos/c" }, {
        home = "C:/Users/u",
        ignore_case = true,
      })
      assert.equals(2, #s)
      assert.equals("D:/repos", s[1].root)
      assert.equals("C:/repos", s[2].root)
    end)

    it("ancestors of home are too broad as well", function()
      local s = autoscan.common_roots({ "/home/u/repos/a", "/home/v/repos/b" }, {
        home = HOME,
        ignore_case = false,
      })
      assert.equals(2, #s)
      local roots = sorted({ s[1].root, s[2].root })
      assert.same({ "/home/u/repos", "/home/v/repos" }, roots)
    end)

    it("a repository right inside home is suggested on its own", function()
      local s = autoscan.common_roots({ "/home/u/notes", "/home/u/repos/a" }, {
        home = HOME,
        ignore_case = false,
      })
      assert.equals(2, #s)
      local roots = sorted({ s[1].root, s[2].root })
      assert.same({ "/home/u/notes", "/home/u/repos" }, roots)
    end)

    it("a repository that is home, above it or a root is never suggested", function()
      local s = autoscan.common_roots({ "/home/u", "/home", "/", "/home/u/repos/a" }, {
        home = HOME,
        ignore_case = false,
      })
      assert.equals(1, #s)
      assert.equals("/home/u/repos", s[1].root)
      assert.same({}, autoscan.common_roots({ "/home/u/" }, { home = HOME, ignore_case = false }))
      assert.same(
        {},
        autoscan.common_roots(
          { "C:\\Users\\U", "D:/" },
          { home = "c:/users/u", ignore_case = true }
        )
      )
    end)

    it("Windows spellings: backslashes and case are one folder", function()
      local s = autoscan.common_roots({ "D:\\Repos\\a", "d:/repos/b" }, {
        home = "C:/Users/u",
        ignore_case = true,
      })
      assert.equals(1, #s)
      assert.equals(2, #s[1].direct)
    end)

    it("nothing found: no suggestion", function()
      assert.same({}, autoscan.common_roots({}, { home = HOME }))
    end)

    it(
      "adopt_plan: the first root is the base, everything else not directly below it is extra",
      function()
        local s = autoscan.common_roots({
          "/home/u/repos/a",
          "/home/u/repos/b",
          "/home/u/repos/org/x",
          "/home/u/code/c",
        }, { home = HOME, ignore_case = false })
        local base, extra = autoscan.adopt_plan(s)
        assert.equals("/home/u/repos", base)
        assert.same({ "/home/u/code/c", "/home/u/repos/org/x" }, sorted(extra))
      end
    )
  end)

  describe("scan", function()
    local root

    local function mk(rel)
      vim.fn.mkdir(root .. "/" .. rel, "p")
    end

    before_each(function()
      root = vim.fs.normalize(vim.fn.tempname()) .. "-autoscan"
      vim.fn.mkdir(root, "p")
    end)

    after_each(function()
      pcall(vim.fn.delete, root, "rf")
    end)

    ---@param opts GitSuiteAutoscanOpts
    ---@return GitSuiteAutoscanResult
    local function run(opts)
      local result
      autoscan.scan(opts, function(r)
        result = r
      end)
      assert.is_true(vim.wait(WAIT_MS, function()
        return result ~= nil
      end, 10))
      return result
    end

    ---@param result GitSuiteAutoscanResult
    ---@return string[] names relative to `root`
    local function found(result)
      local out = {}
      for _, p in ipairs(result.repos) do
        out[#out + 1] = p:sub(#root + 2)
      end
      table.sort(out)
      return out
    end

    it(
      "finds .git folders and .git files, also a level down, and does not enter a repository",
      function()
        mk("place/a/.git")
        mk("place/org/b/.git")
        mk("place/a/inner/.git") -- inside a repository: not looked at
        mk("place/wt")
        vim.fn.writefile({ "gitdir: elsewhere" }, root .. "/place/wt/.git")
        local r = run({ roots = { root .. "/place" } })
        assert.same({ "place/a", "place/org/b", "place/wt" }, found(r))
        assert.is_nil(r.truncated)
      end
    )

    it("skips hidden folders, node_modules, target, AppData and their kind", function()
      mk("place/ok/.git")
      mk("place/.cache/x/.git")
      mk("place/node_modules/y/.git")
      mk("place/target/z/.git")
      mk("place/AppData/w/.git")
      mk("place/sub/build/v/.git")
      local r = run({ roots = { root .. "/place" } })
      assert.same({ "place/ok" }, found(r))
    end)

    it("stops at the depth limit", function()
      mk("place/one/.git")
      mk("place/l1/two/.git")
      mk("place/l1/l2/three/.git")
      mk("place/l1/l2/l3/four/.git")
      assert.same(
        { "place/l1/two", "place/one" },
        found(run({ roots = { root .. "/place" }, depth = 2 }))
      )
      assert.same(
        { "place/l1/l2/three", "place/l1/two", "place/one" },
        found(run({ roots = { root .. "/place" }, depth = 3 }))
      )
    end)

    it("does not follow a symlink or junction, and skips a location that is one", function()
      mk("place/real/.git")
      mk("elsewhere/hidden-by-link/.git")
      local ok =
        uv.fs_symlink(root .. "/elsewhere", root .. "/place/link", { junction = true, dir = true })
      local ok2 =
        uv.fs_symlink(root .. "/elsewhere", root .. "/linkplace", { junction = true, dir = true })
      if not (ok and ok2) then
        pending("cannot create a symlink/junction here")
        return
      end
      assert.same({ "place/real" }, found(run({ roots = { root .. "/place" } })))
      assert.same({}, run({ roots = { root .. "/linkplace" } }).locations)
    end)

    it("a missing location is left out; a location that is a repository is found itself", function()
      mk("solo/.git")
      local r = run({ roots = { root .. "/nope", root .. "/solo" } })
      assert.equals(1, #r.locations)
      assert.same({ "solo" }, found(r))
    end)

    it("a home directory that is a repository is searched, not reported", function()
      mk("home/.git")
      mk("home/repos/a/.git")
      -- Windows asks USERPROFILE, everything else HOME.
      local before = { HOME = vim.env.HOME, USERPROFILE = vim.env.USERPROFILE }
      vim.env.HOME, vim.env.USERPROFILE = root .. "/home", root .. "/home"
      local ok, r = pcall(run, { roots = { "~" } })
      vim.env.HOME, vim.env.USERPROFILE = before.HOME, before.USERPROFILE
      assert(ok, r)
      assert.same({ "home/repos/a" }, found(r))
    end)

    it("the directory limit stops the walk and says so", function()
      for i = 1, 5 do
        mk(("place/d%d/x/.git"):format(i))
      end
      local r = run({ roots = { root .. "/place" }, max_dirs = 2 })
      assert.equals("limit", r.truncated)
      assert.is_true(#r.repos < 5)
    end)

    it("the time limit stops the walk and says so", function()
      mk("place/a/.git")
      local r = run({ roots = { root .. "/place" }, timeout_ms = 0 })
      assert.equals("timeout", r.truncated)
    end)

    it("cancel(): on_done is never called", function()
      mk("place/a/.git")
      local called = false
      local h = autoscan.scan({ roots = { root .. "/place" } }, function()
        called = true
      end)
      h.cancel()
      vim.wait(100)
      assert.is_false(called)
    end)

    it("runs in slices: it has not finished when scan() returns", function()
      mk("place/a/.git")
      local done = false
      autoscan.scan({ roots = { root .. "/place" } }, function()
        done = true
      end)
      assert.is_false(done)
      assert.is_true(vim.wait(WAIT_MS, function()
        return done
      end, 10))
    end)
  end)

  describe("scan of one folder with many folders in it", function()
    local root, stat, looked

    before_each(function()
      root = vim.fs.normalize(vim.fn.tempname()) .. "-autoscan-wide"
      for i = 1, 100 do
        vim.fn.mkdir(("%s/d%03d"):format(root, i), "p")
      end
      looked = 0
      -- A slow disk: two milliseconds for every folder looked at.
      stat = uv.fs_stat
      uv.fs_stat = function(path, ...)
        if type(path) == "string" and vim.endswith(path, "/.git") then
          looked = looked + 1
          local till = uv.hrtime() + 2e6
          while uv.hrtime() < till do
          end
        end
        return stat(path, ...)
      end
    end)

    after_each(function()
      uv.fs_stat = stat
      pcall(vim.fn.delete, root, "rf")
    end)

    it("yields to the editor while it reads the folder", function()
      local done, before, most = false, 0, 0
      -- Runs between the slices: how many folders were looked at since the last turn.
      local function turn()
        most = math.max(most, looked - before)
        before = looked
        if not done then vim.schedule(turn) end
      end
      autoscan.scan({ roots = { root }, timeout_ms = 60000 }, function()
        done = true
      end)
      vim.schedule(turn)
      assert.is_true(vim.wait(WAIT_MS, function()
        return done
      end, 10))
      assert.is_true(looked >= 100, "every folder was looked at: " .. looked)
      assert.is_true(most <= 10, most .. " folders in one go")
    end)

    it("the time limit holds inside the folder", function()
      local result
      autoscan.scan({ roots = { root }, timeout_ms = 40 }, function(r)
        result = r
      end)
      assert.is_true(vim.wait(WAIT_MS, function()
        return result ~= nil
      end, 10))
      assert.equals("timeout", result.truncated)
      assert.is_true(looked < 100, looked .. " folders after the time was up")
    end)
  end)

  describe("locations", function()
    it("the built-in list names the usual folders below home", function()
      local list = autoscan.default_locations()
      for _, name in ipairs({ "~/repos", "~/src", "~/code", "~/projects", "~/dev", "~/git" }) do
        assert.is_true(vim.tbl_contains(list, name), name)
      end
    end)

    it("never a UNC path", function()
      assert.same({}, autoscan.locations({ "//server/share/repos" }))
    end)

    if vim.fn.has("win32") == 1 then
      it("Windows: only local fixed drives, each by its letter", function()
        local drives = autoscan.fixed_drives()
        assert.is_true(#drives >= 1)
        for _, d in ipairs(drives) do
          assert.is_truthy(d:match("^%u$"))
        end
        assert.is_true(vim.tbl_contains(autoscan.default_locations(), drives[1] .. ":/repos"))
      end)
    end
  end)
end)
