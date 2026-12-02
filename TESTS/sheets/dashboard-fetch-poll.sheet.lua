-- Live check of `dashboard.fetch_poll`, the opt-in background poller (task gitsuite.nvim/dashboard-opt-in-hintergrund-poller-der-den):
-- it asks GitHub which clones moved and only remembers it; the dashboard shows "⇣" behind the state of a clone GitHub is
-- ahead of, as soon as it opens, and the mark goes when the clone is fetched. Two clones with gated local remotes
-- (`_gated_remotes.lua`, no network): their `origin` reads github.com, and git is told (`url.<file>.insteadOf`) where that
-- really is, so a real fetch still works. GitHub itself is a fake in the child (`precheck.request`, `precheck.token`):
-- `alpha` is behind, `bravo` is where GitHub is.
-- Steps: the poller checks once (the sheet starts the check, the real timer is 30 s away), `:Git dashboard` opens
-- with fetch_on_open off and nothing fetches; alpha's row shows "⇣", bravo's does not. Then alpha is fetched (`f` on its
-- row, its gate opens): its row shows the new commit and the mark is gone.
-- Sabotage: without the `precheck.is_moved` branch in `features/dashboard/view.lua` the first mark never shows.
return {
  id = "gitsuite.dashboard-fetch-poll",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: the background poller marks the clones GitHub is ahead of (⇣), a fetch clears it (local remotes)",
  task = "gitsuite.nvim/dashboard-opt-in-hintergrund-poller-der-den",
  engine = "rpc",
  sizes = { { rows = 30, cols = 120 } },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      _G.sheet_said = {}
      if vim.fn.exists("+messagesopt") == 1 then
        vim.o.messagesopt = "wait:0,history:500"
      else
        vim.notify = function(msg) table.insert(_G.sheet_said, tostring(msg)) end
      end]],
      note = "no intro, no ruler; no hit-enter prompt",
    },
    {
      lua = [[dofile("TESTS/sheets/_gated_remotes.lua")
      _G.NAMES = { "alpha", "bravo" }
      require("gitsuite").setup({
        progress_style = "statusline",
        dashboard = {
          base_dir = _G.sheet_root .. "/repos",
          fetch_jobs = 2,
          fetch_poll = true,
          fetch_poll_interval = 60,
        },
      })]],
      note = "the helpers, two clones; the poller is on (its first check is 30 s away)",
    },
    {
      lua = "_G.build_template()",
      note = "the template: a bare remote and a clone one commit behind it",
    },
    { wait = "_G.template_ready()", timeout = 20000, note = "the template is built" },
    {
      lua = [[for _, name in ipairs(_G.NAMES) do
        _G.make(name)
        -- origin reads as a github.com clone; git is told where that really is
        local config = _G.sheet_root .. "/repos/" .. name .. "/.git/config"
        local text = table.concat(vim.fn.readfile(config, "b"), "\n")
        local file_url = text:match("url = (file://[^\n\r]+)")
        assert(file_url, "no file url in " .. config)
        local github = "https://github.com/me/" .. name .. ".git"
        text = text:gsub(vim.pesc(file_url), github, 1)
        text = text .. '\n[url "' .. file_url .. '"]\n\tinsteadOf = ' .. github .. "\n"
        vim.fn.writefile(vim.split(text, "\n", { plain = true }), config, "b")
      end]],
      note = "two clones with closed gates; origin is github.com/me/<name>, redirected to the local remote",
    },
    {
      lua = [[local precheck = require("gitsuite.features.dashboard.precheck")
      precheck.token = function() return "tkn", "fake" end
      -- GitHub is ahead of alpha and where bravo is
      precheck.request = function(_, opts, cb)
        local body = vim.json.decode(opts.body)
        local data = {}
        for alias, name in body.query:gmatch('(r%d+): repository%(owner: "me", name: "(%w+)"%)') do
          local oid = precheck.local_state(_G.sheet_root .. "/repos/" .. name).oid
          if name == "alpha" then oid = string.rep("f", 40) end
          data[alias] = { defaultBranchRef = { name = "main", target = { oid = oid } } }
        end
        vim.schedule(function() cb({ status = 200, data = { data = data } }, nil) end)
      end
      _G.poller = require("gitsuite.features.dashboard.poller")
      _G.poller.tick()]],
      note = "GitHub is a fake: ahead of alpha, level with bravo; the poller checks now",
    },
    {
      wait = [[require("gitsuite.features.dashboard.precheck").is_moved(_G.sheet_root .. "/repos/alpha")]],
      timeout = 10000,
      note = "the poller has learned that alpha moved",
    },
    { lua = "_G.dashboard()", note = ":Git dashboard (fetch_on_open is off)" },
    {
      wait = [[_G.dwin() ~= nil and _G.row("alpha") ~= "" and _G.row("bravo") ~= ""]],
      timeout = 20000,
      note = "the page is up with both rows",
    },
    {
      expect = [[_G.row("alpha"):find("⇣", 1, true) ~= nil]],
      note = "alpha's row shows ⇣: GitHub is ahead of it",
    },
    { expect = [[_G.row("bravo"):find("⇣", 1, true) == nil]], note = "bravo's row does not" },
    {
      expect = [[_G.count("fetch") == 0 and _G.verb() == nil]],
      note = "nothing fetches by itself",
    },

    {
      lua = [[vim.fn.search("alpha"); _G.release("alpha")]],
      note = "the cursor on alpha's row; its gate opens",
    },
    {
      -- `f` is refused while the scan is still reading ("Dashboard is still loading"): press it again until
      -- the fetch is running
      wait = [[(function()
        if _G.count("fetch") > 0 or _G.row("alpha"):find("↓1", 1, true) then return true end
        vim.api.nvim_feedkeys("f", "tx", false)
        return false
      end)()]],
      timeout = 15000,
      note = "f fetches the row under the cursor (pressed again until the scan lets it)",
    },
    {
      wait = [[_G.row("alpha"):find("↓1", 1, true) ~= nil and _G.count("fetch") == 0]],
      timeout = 20000,
      note = "alpha is fetched: its row shows the new commit",
    },
    {
      expect = [[_G.row("alpha"):find("⇣", 1, true) == nil]],
      note = "and the mark is gone: there is nothing left to fetch",
    },
    { keys = "q", note = "close the dashboard" },
    { wait = [[_G.dwin() == nil]], note = "the dashboard is gone" },
    { lua = [[_G.poller.stop()]], note = "the poller stops" },
  },
  manual = {},
}
