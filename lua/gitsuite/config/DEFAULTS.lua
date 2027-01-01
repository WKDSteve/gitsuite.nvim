---@module 'gitsuite.config.DEFAULTS'
--- Immutable default configuration for gitsuite.nvim.
---
--- Pure data only (LUA-06): no env-/FS-lookup at module level. A default that
--- needs to be *computed* (e.g. resolved from an environment variable) is
--- resolved in config/init.lua's M.get()/M.setup(), never here.

---@type GitSuite.Config
local DEFAULTS = {
  features = {
    conflict = true,
    hunk = true,
    blame = true,
    diff = true,
    browse = true,
    branch = true,
    ui = true,
    status = true,
  },
  -- Opt-in launchers of foreign TUIs: `:Git ui lazygit` and `:Git ui neogit` (and the `ui_lazygit` key)
  -- exist only where the config switches them on; both are off by default. `:Git ui panel`, `log` and
  -- `diffview` are gitsuite's own and need no switch.
  launchers = {
    lazygit = false,
    neogit = false,
  },
  -- The colours of a merge conflict in a buffer.
  conflict = {
    colors = {
      -- The hue of each side: "auto" picks one that is clear on the colorscheme's background, else a
      -- name ("green", "blue", "violet", "magenta", "amber") or a colour "#rrggbb".
      ours = "auto",
      theirs = "auto",
      -- How much of the hue is mixed into the background: "auto", or a number from 0.05 to 1.
      strength = "auto",
    },
  },
  -- The window of `:Git ui lazygit`.
  lazygit = {
    -- Who gets `<Esc>` in it: false = lazygit, where it means "back"; true = Neovim, which leaves
    -- terminal mode (until `i`, lazygit then gets no key at all). `<C-\><C-n>` leaves it either way.
    map_esc = false,
  },
  commands = {
    git = "Git",
  },
  keymaps = {
    blame_full = "<leader>gb",
    ui_lazygit = "<leader>lg",
    hunk_inline = "<leader>di",
    diffview_open = "<leader>dv",
    diffview_close = "<leader>dc",
    diff_history = "<leader>dh",
  },
  browse = {
    -- Additional self-hosted GitHub/GitLab/Codeberg(Gitea) instances, keyed
    -- by host, e.g. { ["git.example.org"] = "gitlab" }. Empty by default --
    -- only the three public hosts are recognized out of the box.
    hosts = {},
  },
  branch = {
    -- GS-24, opt-in: save/load the window/tab layout (sessions.nvim,
    -- optional soft dep) around a branch.switch() checkout. Off by default
    -- -- an automatic load can discard unsaved buffers.
    sessions = false,
  },
  dashboard = {
    -- Placeholder, overwritten in config/init.lua right after this table is
    -- required (via lib.nvim's env snapshot, `$REPOS_DIR`) -- kept out of
    -- this table so requiring DEFAULTS.lua alone stays pure data.
    base_dir = "",
    -- Repository paths shown on the default dashboard page in addition to
    -- whatever `base_dir`'s scan finds -- e.g. a Neovim config, which is a
    -- git repository of its own but never itself a checkout cloned into
    -- `base_dir`. Each entry must itself be a repository; one that isn't is
    -- reported and skipped (see docs/configuration.md).
    extra_paths = {},
    -- Named pages the dashboard can flip between (`<C-l>`/`<Right>` next,
    -- `<C-h>`/`<Left>` previous, alongside the default `base_dir` page).
    -- Each entry is `{ name = string, paths = string[] }`; a path is either
    -- a repository itself or a directory scanned for its immediate
    -- git-repository children (the same rule `extra_paths`' entries do NOT
    -- get -- see docs/configuration.md).
    groups = {},
    -- `gP` (pull the whole page) asks "Only behind" or "All"; this picks the
    -- focused default. "behind" = only repositories behind their upstream
    -- (as of the last fetch); "all" = every repository on the page.
    pull_scope = "behind",
    -- `gf` (fetch the whole page) and the syncs `gS`/`gs` run this many at once. Fetch
    -- only reads the remote; `gp` and `gP` stay one after another.
    fetch_jobs = 4,
    -- `:Git dashboard` fetches every repository of the page it opens with, each one
    -- as soon as its row is read (`fetch_jobs` at once), and redraws the row once
    -- its fetch is through -- the `gf` most opens are followed by, without asking.
    -- Off by default: opening a panel should not reach the network unasked.
    fetch_on_open = false,
    -- `gf` and fetch on open ask GitHub first, in one GraphQL query for the whole page,
    -- and fetch only the repositories whose default branch moved ("github"; needs a
    -- token: `gh auth login` or github_stats' token variable). false fetches every one.
    fetch_precheck = false,
    -- Opt-in background poller: every `fetch_poll_interval` seconds, even with no dashboard open,
    -- ask GitHub (the precheck's one GraphQL query per 50 clones, needs a token) which clones of the
    -- default page moved. It only remembers it, it never runs git: the dashboard shows a "⇣" behind
    -- the state of a clone that moved when it opens, and a fetch reuses a verdict that is at most one
    -- interval old. Pauses while Neovim is out of focus. Off by default; keep it off on a machine whose
    -- policy forbids background network traffic.
    fetch_poll = false,
    fetch_poll_interval = 900,
    -- `<RightMouse>` on the dashboard opens a menu of the same row/whole-page
    -- actions the keys already run (lib.nvim.contextmenu.bind_buffer),
    -- instead of ui.nvim's global one. Off disables the binding only --
    -- every key still works.
    context_menu = true,
    -- The keys of the dashboard rows, per action a key, a list of keys or false (no key); `false` for
    -- the whole table binds none. Empty = the defaults (`?` lists them; docs/BINDINGS.md names the
    -- actions). The keys that close the dashboard (`q`, the popup also `<Esc>`) are not among them.
    keymaps = {},
    -- The empty dashboard (no usable base_dir) offers `a`: a search for git
    -- repositories in a few usual places, suggesting a root to use for the
    -- session. `roots` replaces the built-in places (`~/repos`, `~/src`,
    -- `~/code`, `~/projects`, `~/dev`, `~/git`, and on Windows the same names at
    -- every local fixed drive's root); `depth` is how many levels below a place a
    -- repository may lie; `timeout_ms` bounds the whole search.
    autoscan = {
      roots = {},
      depth = 3,
      timeout_ms = 3000,
    },
  },
  -- `:Git ui panel` -- the status panel.
  panel = {
    -- The keys of the status panel, per action a key, a list of keys or false; `false` for the whole
    -- table binds none (`:q` still closes it). Empty = the defaults (docs/BINDINGS.md).
    keymaps = {},
    -- Gates (`:Git status todos|lint|spell`) run on the panel's repository when its
    -- commit buffer opens; they report, they do not block. Empty = none.
    commit_gates = {},
    -- `:Git ui log` draws the commit graph in a column of its own (`t` toggles it).
    log_graph = true,
  },
  -- `:Git plugins` -- the history of the clones a plugin manager installed.
  plugins = {
    -- "auto" = the first available of lazy.nvim, vim.pack, plain clones; or an
    -- explicit list of those names (their union, deduplicated).
    sources = "auto",
    -- Folders of clones for the "clones" source; empty = stdpath("data")/lazy
    -- and stdpath("data")/site/pack/*/{start,opt}, resolved at run time.
    roots = {},
    -- Commits `:Git plugins log` shows when no count is given.
    log_limit = 50,
    -- Timeout of each git process in milliseconds: a clone on a network drive
    -- or a stalled antivirus scan must not hang the editor's request forever.
    timeout_ms = 30000,
    -- `:Git plugins report`: which clones. false = only third-party plugins the
    -- manager updates; true also takes `dir`-mode ones (usually your own repos).
    include_local = false,
    -- What the report compares: "updated" = the previous state with the current
    -- one (what the last update changed, from each clone's reflog); "pending" =
    -- the current state with the target lazy.nvim would move to (as of the last
    -- fetch -- gitsuite fetches only on `report --fetch`).
    mode = "updated",
    -- Commits kept per plugin in a report; more are cut and marked as such.
    max_commits = 1000,
    -- git processes at once while a report is built (a Windows machine with a
    -- virus scanner is happier with few).
    parallel = 4,
    -- `:Git plugins report --mode=pending --fetch` (never without the flag):
    -- fetches at once, the timeout of each in milliseconds, and from how many
    -- clones on it asks first (`--yes` skips the question).
    fetch_jobs = 2,
    fetch_timeout_ms = 60000,
    fetch_confirm = 5,
    -- Plugins whose update times lie at most this many seconds apart belong to
    -- one update run (one `:Lazy sync`).
    run_window_s = 300,
    -- Merge commits in a report: false = left out of the commit lists.
    merges = false,
    -- Stored reports (newest first): how many, and for how many days.
    keep_reports = 20,
    max_age_days = 365,
    -- The report tab's seen marks (`m`/`M`, in plugins_seen.json): a mark older
    -- than this many days is dropped on the next write.
    seen_ttl_days = 180,
    -- The report tab draws its state glyphs (↑ ↓ ✗ ↻ •) in plain ASCII
    -- (^ v x @ *) for a terminal or font without them; the words stay.
    ascii = false,
    -- The report tab's preview of the commit under the cursor.
    preview = {
      -- The share of the tab it takes, 0.2 to 0.8. "auto" = 0.55, and beside the
      -- list less where the list needs the room to show its rows whole.
      share = "auto",
      -- From this many columns on it is beside the list, below it otherwise.
      beside_from = 140,
      -- The line between the two: "strong" = a heavy line in the colour of
      -- `GitSuitePluginsSeparator`, "theme" = the colorscheme's own.
      separator = "strong",
    },
    -- After `:Lazy sync` (`User LazySync`): "off" = nothing (no listener at
    -- all); "toast" = build and store the `updated` report, show a corner toast
    -- that never takes focus; "open" = also open the report.
    after_sync = "off",
    -- Optional AI summary of one plugin's update in a report: a function
    -- `function(input, done)` that calls `done(text?, err?, meta?)` (meta.provider
    -- names the source). `false` = off: no key, no network, no `require("ai")`.
    -- Only runs when you press `summarize_key` in the report buffer, never by itself;
    -- `input` is a structured digest marked `untrusted = true` (commit messages
    -- of other people's repositories). See docs/integrations.md.
    summarize = false,
    summarize_key = "gS",
    -- The breaking-change heuristic of the report (commit messages only).
    breaking = {
      -- Commits whose subject (without its `type(scope):` prefix) repeats at
      -- least this often are folded into one expandable group.
      collapse_repeats = 5,
      -- `vim.regex` patterns on the subject: a match is never flagged.
      ignore = {},
      -- Per plugin (by name): { ignore = { patterns }, force = { commit hashes
      -- that are always breaking }, style = "none"|"conventional" (the project
      -- does not / does use conventional commits, instead of guessing) }.
      plugins = {},
    },
  },
  -- Indicator style for `:Git dashboard`/`:Git dashboard update` over many
  -- repositories; "auto" picks fidget.nvim when installed, else `vim.notify`.
  -- Needs lib.nvim (always present), no-op otherwise.
  progress_style = "auto",
}

return DEFAULTS
