-- Live check: `T` and "Show in Filetree" of `:Git dashboard` with the real filetree.nvim and its own tree (task
-- gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor, "Dashboard T / Show in Filetree"). Without
-- filetree.nvim the menu has no such entry and `T` says so. Needs a filetree.nvim checkout: .deps/ (what the
-- workflow brings) or beside the checkout (of a worktree: beside the main checkout, its `.git` file names it).
-- Not `$REPOS_DIR`: no spec sees it (TESTS/isolate.lua).
local FILETREE = [[(function()
  local root = vim.fs.normalize(vim.fn.getcwd())
  local places = { root .. "/.deps/filetree.nvim", vim.fs.dirname(root) .. "/filetree.nvim" }
  local ok, lines = pcall(vim.fn.readfile, root .. "/.git", "", 1)
  local gitdir = ok and lines[1] and lines[1]:match("^gitdir:%s*(.-)%s*$")
  local main = gitdir and vim.fs.normalize(gitdir):match("^(.*)/%.git/worktrees/[^/]+$")
  if main then places[#places + 1] = vim.fs.dirname(main) .. "/filetree.nvim" end
  for _, d in ipairs(places) do
    if vim.uv.fs_stat(d .. "/lua/filetree/init.lua") then return d end
  end
end)()]]
local MENU = [[(function()
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= _G.dwin() and vim.api.nvim_win_get_config(w).relative ~= "" then
      local text = table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false), "\n")
      if text:find("Whole dashboard", 1, true) then return text end
    end
  end
  return ""
end)()]]

return {
  id = "gitsuite.dashboard-filetree",
  feature = "gitsuite.dashboard",
  title = "gitsuite.nvim: T and the context menu show the repository in the real filetree.nvim",
  task = "gitsuite.nvim/abnahme-runde-gitsuite-nvim-im-echten-editor",
  engine = "rpc",
  sizes = { { rows = 40, cols = 120 } },
  requires = {
    {
      lua = FILETREE .. " ~= nil",
      reason = "no filetree.nvim checkout in .deps/ or beside this one",
    },
  },
  steps = {
    {
      lua = [[vim.opt.shortmess:append("I"); vim.o.ruler = false; vim.o.showcmd = false
      if vim.fn.exists("+messagesopt") == 1 then vim.o.messagesopt = "wait:0,history:500" end
      _G.sheet_said = {}
      local notify = vim.notify
      vim.notify = function(msg, ...) table.insert(_G.sheet_said, tostring(msg)); return notify(msg, ...) end
      dofile("TESTS/sheets/_gated_remotes.lua")
      _G.NAMES = { "alpha", "bravo" }
      require("gitsuite").setup({ progress_style = "statusline", dashboard = { fetch_on_open = false } })
      _G.on_row = function(name)
        local w = assert(_G.dwin(), "no dashboard")
        for i, l in ipairs(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(w), 0, -1, false)) do
          if l:find(" " .. name .. " ", 1, true) then
            vim.api.nvim_set_current_win(w)
            vim.api.nvim_win_set_cursor(w, { i, 0 })
            return w, i
          end
        end
        error("no row " .. name)
      end
      _G.right_click = function(name)
        local w, line = _G.on_row(name)
        vim.cmd("redraw")
        local p = vim.fn.screenpos(w, line, 3)
        vim.api.nvim_input_mouse("right", "press", "", 0, p.row - 1, p.col - 1)
        vim.api.nvim_input_mouse("right", "release", "", 0, p.row - 1, p.col - 1)
      end
      -- the tree window, its text, and the path of the line the cursor is on
      _G.tree = function()
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          local b = vim.api.nvim_win_get_buf(w)
          if vim.bo[b].filetype:find("filetree", 1, true) then
            return { win = w, line = vim.api.nvim_buf_get_lines(b, vim.api.nvim_win_get_cursor(w)[1] - 1, vim.api.nvim_win_get_cursor(w)[1], false)[1] or "" }
          end
        end
      end]],
      note = "the helpers; gitsuite set up, filetree.nvim not on the runtimepath",
    },
    { lua = "_G.build_template()" },
    { wait = "_G.template_ready()", timeout = 20000 },
    { lua = "for _, name in ipairs(_G.NAMES) do _G.make(name) end", note = "two clones" },

    { lua = "_G.dashboard()", note = "first without filetree.nvim" },
    { wait = [[_G.dwin() ~= nil and _G.count("clean") == 2]], timeout = 20000 },
    { lua = [[_G.on_row("bravo")]] },
    { keys = "T" },
    {
      wait = [[_G.said("filetree.nvim is not available")]],
      note = "T says that filetree.nvim is not there",
    },
    {
      expect = [[_G.dwin() ~= nil and vim.v.errmsg == ""]],
      note = "the dashboard stays, no error",
    },
    { lua = [[_G.right_click("bravo")]] },
    { wait = MENU .. [[ ~= ""]], note = "the context menu is open" },
    {
      expect = "not " .. MENU .. [[:find("Show in Filetree", 1, true)]],
      note = "without an entry for the tree",
    },
    { keys = "<Esc>" },
    { wait = MENU .. [[ == ""]] },

    {
      lua = "vim.opt.runtimepath:append(" .. FILETREE .. [[)
      require("filetree").setup({ adapter = "native" })]],
      note = "now the real filetree.nvim with its own tree",
    },
    { lua = [[_G.right_click("bravo")]] },
    { wait = MENU .. [[ ~= ""]] },
    {
      expect = MENU .. [[:find("Open[^\n]*\n[^\n]*Show in Filetree[^\n]*T%s") ~= nil]],
      note = [["Show in Filetree" stands right below "Open", with T at its right]],
    },
    { keys = "<Esc>" },
    { wait = MENU .. [[ == ""]] },

    { lua = [[_G.on_row("bravo")]] },
    { keys = "T" },
    {
      wait = [[_G.dwin() == nil and _G.tree() ~= nil and _G.tree().line:find("bravo", 1, true) ~= nil]],
      timeout = 10000,
      note = "the popup closes, the tree stands on the repository",
    },
    { expect = [[vim.v.errmsg == ""]] },

    {
      lua = [[vim.api.nvim_win_close(_G.tree().win, true); _G.dashboard()]],
      note = "the same by the menu",
    },
    { wait = [[_G.dwin() ~= nil and _G.count("clean") == 2]], timeout = 20000 },
    { lua = [[_G.right_click("alpha")]] },
    { wait = MENU .. [[ ~= ""]] },
    {
      lua = [[for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local b = vim.api.nvim_win_get_buf(w)
        for i, l in ipairs(vim.api.nvim_buf_get_lines(b, 0, -1, false)) do
          if w ~= _G.dwin() and l:find("Show in Filetree", 1, true) then
            vim.api.nvim_set_current_win(w)
            vim.api.nvim_win_set_cursor(w, { i, 0 })
          end
        end
      end]],
    },
    { keys = "<CR>" },
    {
      wait = [[_G.dwin() == nil and _G.tree() ~= nil and _G.tree().line:find("alpha", 1, true) ~= nil]],
      timeout = 10000,
      note = "the entry does what T does",
    },
    { expect = [[vim.v.errmsg == ""]] },
  },
}
