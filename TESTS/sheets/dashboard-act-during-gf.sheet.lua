-- Live check: finished rows of `:Git dashboard` can be used while `gf` still fetches the others, waiting ones refuse,
-- and a failed one says so (gitsuite.nvim@48ea4d6; task gitsuite.nvim/live-test-checklist, "fertige Repos bedienen
-- während gf"). Six clones with local, gated remotes (TESTS/sheets/_gated_remotes.lua): the sheet decides when each
-- fetch may finish. foxtrot's remote does not exist, so its fetch fails like one without access.
return {
  id = "gitsuite.dashboard-act-during-gf",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: pull a finished row while gf runs, waiting rows refuse, a failed one is named (local remotes)",
  task = "gitsuite.nvim/live-test-checklist",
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
      require("gitsuite").setup({
        progress_style = "statusline",
        dashboard = { fetch_jobs = 2, fetch_on_open = false },
      })
      _G.goto_row = function(name)
        local w = assert(_G.dwin(), "no dashboard")
        for i, l in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)) do
          if l:find(" " .. name .. " ", 1, true) then
            vim.api.nvim_set_current_win(w)
            vim.api.nvim_win_set_cursor(w, { i, 0 })
            return
          end
        end
        error("no row " .. name)
      end]],
      note = "the helpers; gitsuite with two fetches at a time",
    },
    {
      lua = "_G.build_template()",
      note = "the template: a bare remote, a clone one commit behind",
    },
    { wait = "_G.template_ready()", timeout = 20000, note = "the template is built" },
    { lua = "for _, name in ipairs(_G.NAMES) do _G.make(name) end", note = "six clones, gated" },
    {
      lua = [[assert(vim.uv.fs_rename(_G.sheet_root .. "/remotes/foxtrot.git", _G.sheet_root .. "/remotes/gone.git"))
      _G.release("foxtrot")]],
      note = "foxtrot's remote is not there any more",
    },
    { lua = "_G.dashboard()", note = ":Git dashboard" },
    {
      wait = [[_G.dwin() ~= nil and _G.count("clean") == 6 and _G.title():find("6 repos", 1, true) ~= nil]],
      timeout = 20000,
      note = "six clean rows",
    },
    { keys = "gf" },
    { wait = [[_G.asking("Fetch 6 repositories in this dashboard?")]] },
    { keys = "y" },
    {
      wait = [[_G.count("⟳ fetch...") == 2 and _G.count("· fetch queued") == 4
        and _G.title():find("fetch 0/6", 1, true) ~= nil]],
      timeout = 10000,
      note = "two rows fetch, four are queued, the title counts",
    },

    { lua = [[_G.goto_row("alpha")]] },
    { keys = "f", note = "f on a row whose fetch runs" },
    {
      wait = [[_G.said("alpha: the bulk fetch is running on it right now - wait until its row is done")]],
      note = "a clear message, no action",
    },
    { lua = [[_G.goto_row("delta")]] },
    { keys = "P", note = "P on a queued row" },
    {
      wait = [[_G.said("delta: still queued in the bulk fetch - wait until its row is done")]],
      note = "a clear message, no action",
    },

    { lua = [[_G.release("alpha")]], note = "alpha's fetch may finish" },
    {
      wait = [[_G.row("alpha"):find("↓1", 1, true) ~= nil and _G.title():find("fetch 1/6", 1, true) ~= nil]],
      timeout = 20000,
      note = "alpha is done and one behind",
    },
    { lua = [[_G.goto_row("alpha")]] },
    { keys = "P", note = "P on the finished row, the batch still runs" },
    {
      wait = [[_G.said("alpha: pull done") and not _G.row("alpha"):find("↓", 1, true)]],
      timeout = 20000,
      note = "alpha is pulled at once",
    },
    {
      expect = [[_G.verb() == "fetch" and _G.count("⟳ fetch...") == 2 and _G.title():find("fetch 1/6", 1, true) ~= nil]],
      note = "while the batch goes on",
    },

    { lua = [[for _, n in ipairs({ "bravo", "charlie", "delta" }) do _G.release(n) end]] },
    {
      wait = [[_G.row("foxtrot"):find("✗ fetch failed", 1, true) ~= nil and _G.verb() == "fetch"]],
      timeout = 20000,
      note = "foxtrot failed, and its row says so while echo still fetches",
    },
    { lua = [[_G.release("echo")]] },
    {
      wait = [[_G.verb() == nil and _G.said("fetch: 1 of 6 failed") and _G.said("foxtrot:")]],
      timeout = 30000,
      note = "the closing message counts the failure and names the repository",
    },
    {
      wait = [[_G.count("fetch") == 0 and _G.title():find("fetch", 1, true) == nil and _G.count("↓1") == 4]],
      timeout = 20000,
      note = "afterwards the rows and the title are normal again",
    },
    { keys = "q" },
    { wait = [[_G.dwin() == nil]] },
  },
}
