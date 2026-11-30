-- Live check on the installed config (task gitsuite.nvim/abnahme-views-clones-spalte-im-dashboard-mit-echtem-github-s,
-- gitsuite.nvim@659a941): `:Git dashboard` (on a folder of two throwaway repositories) reads the VIEWS/CLONES column from what github_stats has stored, never from
-- GitHub. Every process the editor starts is recorded from before github_stats is loaded; opening the dashboard with
-- it loaded starts nothing that talks to GitHub (gh, curl, api.github.com) and says no error. Unloaded again, the
-- column is gone and the dashboard still opens without an error. The numbers themselves are what the account stored;
-- whether they look right stays a hand run (no shots: in the suite the guard keeps the browser renderer out). `dashboard.fetch_on_open` (on for this machine
-- in the config) is switched off for the run: its `git fetch` of every repository is Git's traffic, not the column's.
-- A skip on CI and where there is no installed config (`config = "user"`).
local DASH = [[(function()
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) and vim.bo[b].filetype == 'gitsuite-dashboard' then return b end
  end
end)()]]
local LINES = "table.concat(vim.api.nvim_buf_get_lines(" .. DASH .. ", 0, -1, false), '\\n')"
-- The header of the columns is the winbar of the dashboard's window (it stays while the rows scroll), an expression.
local HEADER = "(function() local w = vim.fn.bufwinid("
  .. DASH
  .. "); return w > 0 and vim.api.nvim_eval_statusline(vim.wo[w].winbar, { winid = w, use_winbar = true, maxwidth = 400 }).str or '' end)()"
-- The scan is through: the dashboard shows its rows, none is still being scanned, none waits for its state.
local DONE = "("
  .. DASH
  .. " ~= nil and "
  .. HEADER
  .. ":find('REPOSITORY', 1, true) ~= nil and #vim.api.nvim_buf_get_lines("
  .. DASH
  .. ", 0, -1, false) > 1 and not "
  .. LINES
  .. ":find('⟳', 1, true) and not "
  .. LINES
  .. ":find('scanning', 1, true))"

return {
  id = "gitsuite.dashboard-traffic",
  title = ":Git dashboard reads views/clones from github_stats' store: no GitHub request, no error, gone without it",
  task = "gitsuite.nvim/abnahme-views-clones-spalte-im-dashboard-mit-echtem-github-s",
  config = "user",
  sizes = { { rows = 40, cols = 160 } },
  steps = {
    { wait = "package.loaded['lazy'] ~= nil", timeout = 20000, note = "the config started" },
    {
      lua = "require('lazy').load({ plugins = { 'gitsuite.nvim' } })",
      note = "gitsuite is loaded, github_stats not yet",
    },
    {
      lua = [[
      _G.spawned, _G.errors = {}, {}
      local function rec(cmd, args)
        local parts = type(cmd) == 'table' and vim.list_extend({}, cmd) or { tostring(cmd) }
        vim.list_extend(parts, args or {})
        _G.spawned[#_G.spawned + 1] = table.concat(vim.tbl_map(tostring, parts), ' ')
      end
      local system = vim.system
      vim.system = function(cmd, ...) rec(cmd); return system(cmd, ...) end
      local jobstart = vim.fn.jobstart
      vim.fn.jobstart = function(cmd, ...) rec(cmd); return jobstart(cmd, ...) end
      local spawn = vim.uv.spawn
      vim.uv.spawn = function(path, opts, ...) rec(path, opts and opts.args); return spawn(path, opts, ...) end
      -- What talks to GitHub itself; `git fetch` against a github remote is Git's own traffic and switched off below.
      _G.github = function()
        local out = {}
        for _, c in ipairs(_G.spawned) do
          local l = c:lower()
          if l:find('curl', 1, true) or l:find('api.github.com', 1, true) or l:find('%f[%w]gh%f[%W]') or l:find('gh.exe', 1, true) then
            out[#out + 1] = c
          end
        end
        return out
      end
      -- gitsuite's errors go through its own notifier (lib.nvim.notify); vim.notify itself stays the config's (Noice
      -- warns when it is replaced).
      local gn = require('gitsuite.util.notify')
      local notify = gn.notify
      gn.notify = function(msg, level, ...)
        if level and level >= vim.log.levels.ERROR then _G.errors[#_G.errors + 1] = tostring(msg) end
        return notify(msg, level, ...)
      end
      vim.v.errmsg = ''
      ]],
      note = "every process from here on is recorded, and every error",
    },
    {
      lua = "require('lazy').load({ plugins = { 'github_stats.nvim' } }); require('github_stats')"
        .. "; require('gitsuite.config').get().dashboard.fetch_on_open = false"
        -- A folder of two throwaway repositories, one with a GitHub remote: the dashboard reads them in a second,
        -- where all of $REPOS_DIR took longer than a case of the suite may (timeouts.case_ms).
        .. "; local d = vim.fs.normalize(vim.fn.tempname()) .. '/dash'"
        .. "; for _, n in ipairs({ 'one', 'two' }) do vim.fn.mkdir(d .. '/' .. n, 'p')"
        .. "; vim.system({ 'git', 'init', '-q' }, { cwd = d .. '/' .. n }):wait() end"
        .. "; vim.system({ 'git', 'remote', 'add', 'origin', 'https://github.com/WKDSteve/gitsuite.nvim.git' }, { cwd = d .. '/one' }):wait()"
        .. "; _G.dash = d"
        .. "; require('gitsuite.integrations.github_stats').invalidate(); _G.spawned = {}",
      note = "github_stats is loaded (what its own start does is not the dashboard's), no fetch on open",
    },
    { expect = "package.loaded['github_stats'] ~= nil" },
    { lua = [[vim.cmd("Git dashboard " .. vim.fn.fnameescape(_G.dash))]], timeout = 20000 },
    { wait = DONE, timeout = 120000, note = "the dashboard read every repository" },
    {
      expect = "#_G.github() == 0",
      note = "opening it asked GitHub nothing (gh, curl, api.github.com)",
    },
    { expect = "#_G.errors == 0 and vim.v.errmsg == ''", note = "and said no error" },
    {
      lua = "_G.with_column = " .. HEADER .. ":find('VIEWS/CLONES 14D', 1, true) ~= nil",
      note = "the column shows where github_stats has stored numbers of the last 14 days",
    },
    {
      lua = "vim.api.nvim_buf_delete("
        .. DASH
        .. ", { force = true }); package.loaded['github_stats'] = nil"
        .. "; require('gitsuite.integrations.github_stats').invalidate(); _G.spawned = {}",
      note = "github_stats is not loaded any more",
    },
    { lua = [[vim.cmd("Git dashboard " .. vim.fn.fnameescape(_G.dash))]], timeout = 20000 },
    { wait = DONE, timeout = 120000 },
    {
      expect = "not " .. HEADER .. ":find('VIEWS/CLONES 14D', 1, true)",
      note = "without github_stats there is no column",
    },
    {
      expect = "#_G.github() == 0 and #_G.errors == 0 and vim.v.errmsg == ''",
      note = "and no request, no error",
    },
  },
}
