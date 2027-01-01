# Configuration

```lua
require("gitsuite").setup({
  -- defaults shown
})
```

Every option below is optional; an unknown key or a value of the wrong
type is dropped (with a warning surfaced through `:checkhealth gitsuite`,
see [health.md](health.md)) rather than silently applied or raised as an
error — the default underneath still takes effect.

## `features`

Toggle whole feature families off. All eight are `true` by default.

```lua
features = {
  conflict = true,  -- merge-conflict resolution (:Git conflict *)
  hunk = true,      -- hunk stage/reset/preview (:Git hunk *)
  blame = true,     -- full-file and current-line blame (:Git blame *)
  diff = true,      -- diff.nvim-backed diffing (:Git diff *)
  browse = true,    -- open file/selection/repo on its web host (:Git browse *)
  branch = true,    -- list/switch/show the current branch (:Git branch *)
  ui = true,        -- the status/log panels and the launchers (:Git ui *)
  status = true,     -- repo status / quickfix export (:Git status *)
},
```

A family set to `false` does not register that scope's routes at all —
`:Git conflict ours` with `features.conflict = false` fails the same way
an unrecognized scope would, not with a "disabled" message.

## `launchers`

```lua
launchers = {
  lazygit = false,  -- :Git ui lazygit, the key keymaps.ui_lazygit, `L` on a dashboard row
  neogit = false,   -- :Git ui neogit
},
```

Both launchers start a foreign program or plugin and are **opt-in**: with the default `false` the
route is neither offered in `:Git ui <Tab>` nor run (`:Git ui lazygit` says how to switch it on), the
`<leader>lg` key is not bound and the `GitsuiteLazygitBadd`/`GitsuiteLazygitReplace` commands are not
created. `:Git ui panel`, `:Git ui log` and `:Git ui diffview` are gitsuite's own and need no switch.
Switching one on still needs what it launches: the `lazygit` executable, the neogit plugin.

## `conflict`

```lua
conflict = {
  colors = {
    ours = "auto",      -- "auto", "green", "blue", "violet", "magenta", "amber" or "#rrggbb"
    theirs = "auto",    -- the same
    strength = "auto",  -- "auto", or how much of the colour is mixed into the background (0.05 to 1)
  },
},
```

The colours of a merge conflict in a buffer. There is nothing to set: with `"auto"` gitsuite measures the
background of your colorscheme and takes two colours that can be told from it, from each other and from the text,
and does so again when the colorscheme changes. A value you set is used as it is, on every colorscheme; what stays
`"auto"` is chosen to go with it. For example always blue and amber:

```lua
opts = { conflict = { colors = { ours = "blue", theirs = "amber" } } },
```

For full control set the highlight groups themselves, which always win: `GitSuiteConflictOurs`,
`GitSuiteConflictOursMarker` (the `<<<<<<<` line), `GitSuiteConflictTheirs`, `GitSuiteConflictTheirsMarker`
(`>>>>>>>`), `GitSuiteConflictBase` and `GitSuiteConflictMarker` (`=======`).

## `lazygit`

```lua
lazygit = {
  map_esc = false,  -- true: <Esc> leaves terminal mode instead of reaching lazygit
},
```

In lazygit `<Esc>` means "back", so by default it goes to lazygit, also when another plugin maps `<Esc>`
in terminal mode. With `map_esc = true` it leaves terminal mode; lazygit then gets no key until you press
`i`, and `q` hides (terminal.nvim) or closes the window. `<C-\><C-n>` leaves terminal mode with either
setting. A change applies to the next lazygit that is started, not to one that is still running.

## `commands`

```lua
commands = {
  git = "Git",  -- the top-level user command name
},
```

Rename the command if `:Git` collides with something else in your setup
(vim-fugitive defines its own `:Git`, for instance — one reason gitsuite.nvim
replaces it outright rather than living alongside it). Every keymap default
below still runs through whatever name you set here.

## `keymaps`

```lua
keymaps = {
  blame_full = "<leader>gb",       -- :Git blame full
  ui_lazygit = "<leader>lg",       -- :Git ui lazygit (bound only with launchers.lazygit)
  hunk_inline = "<leader>di",      -- :Git hunk inline
  diffview_open = "<leader>dv",    -- :Git ui diffview open
  diffview_close = "<leader>dc",   -- :Git ui diffview close
  diff_history = "<leader>dh",     -- :Git diff history
},
```

Each value is a string `lhs`, a list of `lhs` strings (several keys mapped
to the same action), or `false` to disable that one action's default
mapping entirely without touching the others. See
[BINDINGS.md](BINDINGS.md) for what each one runs.

## `browse`

```lua
browse = {
  -- Additional self-hosted GitHub/GitLab/Codeberg(Gitea) instances, keyed
  -- by host. Empty by default -- only github.com/gitlab.com/codeberg.org
  -- are recognized out of the box.
  hosts = {},
  -- hosts = { ["git.example.org"] = "gitlab" },
},
```

Controls which web-URL grammar `:Git browse *` builds for a self-hosted
remote — GitHub's `/blob/`, GitLab's `/-/blob/`, or Codeberg/Gitea's
`/src/branch/` (`/src/commit/` on a detached HEAD). The three public hosts need no entry here.

The remote is `origin`. A repository without one uses the remote the current
branch tracks, else its only remote; with several remotes and no upstream
nothing opens and the message names them. A remote that is no web host (a local
path, a network share, `file://`) opens nothing either.

## `branch`

```lua
branch = {
  -- GS-24, opt-in: save the current branch's window/tab layout
  -- (sessions.nvim, optional soft dep) before a branch.switch() checkout,
  -- load the target branch's layout after. Off by default -- an automatic
  -- load can discard unsaved buffers.
  sessions = false,
},
```

With `sessions.nvim` installed and `sessions = true`, switching branches via
`:Git branch switch` calls `sessions.core.save(nil)` right before the
checkout (while still on the branch being left) and `sessions.core.load(nil)`
right after (once HEAD has moved) — `sessions.nvim`'s own branch-aware
naming (`branch_aware`, on by default there) does the actual per-branch
bookkeeping; this only calls `save`/`load` at the right two moments.
Silently inert without `sessions.nvim` installed.

## `dashboard`

```lua
dashboard = {
  base_dir = "",     -- directory :Git dashboard/:Git dashboard update scan by default; "" -> $REPOS_DIR
  extra_paths = {},  -- repos merged onto the default page's scan; each entry must itself be a repository
  groups = {},       -- additional named pages, see below
  pull_scope = "behind", -- gP's focused default: "behind" (only repos behind upstream) or "all"
  fetch_jobs = 4,    -- gf, gS and gs work on this many repositories at once (1 to 16); gp and gP stay one by one
  fetch_on_open = false, -- :Git dashboard fetches the page it opens with, row by row as the scan reads them
  fetch_precheck = false, -- "github": gf and fetch on open ask GitHub once and fetch only what moved
  fetch_poll = false,     -- opt-in: ask GitHub in the background which clones moved (it only remembers)
  fetch_poll_interval = 900, -- seconds between two background checks (60 to 86400)
  context_menu = true, -- <RightMouse> opens the dashboard's own menu; false disables the binding only
  keymaps = {},        -- keys of the rows per action, e.g. { push = "gx", sync_all = false }; false = none
  autoscan = {         -- the empty dashboard's `a`: search usual places for git repositories
    roots = {},        -- places to search instead of the built-in ones (see below); {} = built-in
    depth = 3,         -- levels below a place a repository may lie (1 to 6)
    timeout_ms = 3000, -- time limit of the whole search
  },
},
```

Unlike every other family, `dashboard` operates across a whole directory
of repositories rather than the one the current buffer belongs to — see
[scope.md](scope.md#multi-repository-scopes). There is
deliberately no `features.dashboard` flag: the scope is always registered.

`base_dir` defaults to `$REPOS_DIR` (via `lib.nvim.system.env`) when unset.
If it resolves to a repository itself, only that one is reported; otherwise
its immediate subdirectories are scanned (non-recursive). `extra_paths`
adds repositories outside that scan — e.g. a Neovim config, which is a git
repo of its own but never a checkout cloned into `base_dir` — each entry
must itself be a repository; one that isn't is reported and skipped.

### The empty dashboard and the auto-scan

When the default page has nothing to show, `:Git dashboard` keeps its window
open and says why: no root configured (`$REPOS_DIR` unset and `base_dir`
empty), a root that does not exist, is not a directory or cannot be read, or
one without a git repository directly below it. It names the root it looked at
and the three ways to set one (`$REPOS_DIR`, `dashboard.base_dir`,
`:Git dashboard <dir>`). `R` tries again, `q` closes. With `--out=clipboard`
or `--out=path` it stays a notification.

`a` there searches for git repositories (a `.git` folder or file) in a short
list of usual places, never a whole drive: `~/repos`, `~/src`, `~/code`,
`~/projects`, `~/dev`, `~/git`, and on Windows the same names at the root of
every local fixed drive (`D:/repos`, ...; network, removable and optical drives
are left out). `autoscan.roots` replaces that list. A place that is a symlink,
a junction or a UNC path is skipped; below it no link is followed, hidden
folders and `node_modules`, `target`, `build`, `dist`, `out`, `vendor`,
`venv`, `__pycache__`, `AppData`, `Library` are not entered, nor is a found
repository. The search stops at `autoscan.depth` levels, `autoscan.timeout_ms`
and 20000 folders, and runs in slices so the editor keeps working.

From the finds it suggests the deepest folder that holds them all; repositories
deeper than its immediate children become extra paths (the dashboard's own scan
is not recursive). If that folder would be the home directory, one of its
parents or a drive root, it suggests one root per cluster instead; those are
never suggested, not even when they are repositories themselves. Nothing is
taken over until you pick one: `1`-`9` or `<CR>` on its line, `A` for all of
them (the first as root, the others' repositories as extra paths). The pick
holds for the session only; the notification shows the `setx`/`export` line
and the `dashboard.base_dir` setting that keep it.

```lua
dashboard = {
  groups = {
    { name = "personal plugins", paths = { "$REPOS_DIR" } },
    { name = "notes", paths = { "~/notes", "~/wiki.nvim" } },
  },
},
```

Each `groups` entry is a named page `:Git dashboard` can flip to with
`<C-l>`/`<Right>` (next) and `<C-h>`/`<Left>` (previous), alongside the
default (unnamed) `base_dir` page. A group's `paths` apply the more
permissive rule `base_dir` itself uses: each entry is either a repository,
or a directory whose immediate git-repository children are all included —
unlike `extra_paths`, which never scans a plain directory. The `a`/`x` keys
inside the dashboard add/remove paths per page at runtime, layered on top
of this config without ever rewriting it — see
[BINDINGS.md](BINDINGS.md#dashboard-keys-component-local). They are kept in
`stdpath("data")/gitsuite/dashboard_pages.json`; a broken file is copied to
`dashboard_pages.json.corrupt` (then `.corrupt.2`, ...) before the next change
replaces it, and one that cannot be read or copied is left as it is. Both are
said. A single malformed page does not cost the others: they stay in use.

`pull_scope` decides which button `gP` (pull the whole page) focuses first.
`gP` always asks "Only behind (N)" or "All (M)"; "behind" counts the
repositories whose upstream is ahead of them as of their last fetch. A
repository without an upstream, or one that shows nothing behind but has no
fetch recorded yet (no non-empty `FETCH_HEAD`), has no trustworthy behind
count: the prompt names it, and "Only behind" skips it — fetch first (`gf`)
or pick "All". A repository that already shows commits behind is pulled by
"Only behind" either way.

`fetch_on_open` turns the `gf` that most `:Git dashboard` openings are
followed by into part of the opening itself: every repository of the page the
dashboard opens with is queued for a fetch as soon as its row is read, while
the scan still reads the rest, and its row is read again and redrawn once its
own fetch is through. It is the same queue `gf` runs — `fetch_jobs` at once,
the rows show `· fetch queued` / `⟳ fetch...`, the title counts it, one summary
at the end — just fed by the scan and without the question. While the scan
itself still runs (up to eight status reads at once) only one fetch runs, so
the two together do not pile up processes; `fetch_jobs` once the scan is through. Off by default:
opening a panel should not reach the network unasked. `:Git dashboard --fetch` and
`--no-fetch` overrule the option for one opening. What it does not do:

- only interactive outputs fetch (`popup`, `buffer`, `split`, `vsplit`), never
  `--out=clipboard` or `--out=path`, and never `<C-l>`/`<C-h>` or `R`;
- a dashboard opened again while its fetch on open (or any batch) still runs
  shows that one and does not queue a second;
- closing the dashboard (its window or buffer) cancels it: nothing further is
  fetched, the fetches already running end by themselves, and no result
  summary appears afterwards;
- when the first three fetches all fail with none through (no network, no
  access), it stops instead of waiting out one timeout per repository, and
  says so once. Each fetch never prompts for credentials (`GIT_TERMINAL_PROMPT=0`)
  and gives up after `lib.nvim.git`'s network timeout.

While it runs, `gf`/`gp`/... and the page keys refuse like during any batch;
cancel it through the progress indicator (it stops queueing, fetches already
running finish).

`fetch_precheck = "github"` lets the batch fetches (`gf`, `f` on marked rows)
and fetch on open skip the fetches that
would bring nothing. Before the first fetch, one GitHub GraphQL query (one per
50 repositories, one rate-limit point each) asks for the tip of every
repository's default branch; a repository whose `origin/<default branch>`
already points there is not fetched, its row shows `✓ up to date (precheck)`
while the batch runs, and the summary ends with `GitHub precheck: 70 of 80
fetches saved`. Off by default (it reaches GitHub). The local side is read from
files (`.git/HEAD`, `refs/remotes/origin/…`, `packed-refs`), not by starting git.
The request goes through `lib.nvim.net.github`, the client github_stats.nvim
uses too; the token is github_stats' `token_env_var` when github_stats is
loaded, otherwise `gh auth token` (`gh auth login` once).

Only the default branch is compared, and only while it is checked out. These
repositories are fetched as before:

- an `origin` that is not github.com (GitLab, Codeberg, self-hosted, no `origin`);
- a clone on another branch, or without a remote-tracking ref for its branch;
- every repository, when there is no token or the query fails (the summary
  says why), and any repository the answer leaves out (renamed, private
  without access).

Other remote branches and tags are not looked at: a repository whose default
branch did not move counts as up to date even if a feature branch on GitHub
did. Fetch that row by hand (`f` on it with nothing marked is always a plain
fetch), or leave the option off. `gS`/`gs` (sync) always fetch.

### `fetch_poll`: the background check

`fetch_poll = true` (opt-in, off by default) runs the same GitHub query as the precheck every
`fetch_poll_interval` seconds (default 900, from 60 to 86400) for the repositories of the default page
(`base_dir` and `extra_paths`), even with no dashboard open. **It only remembers**: it never starts git
and never fetches. What it learns shows up in two places:

- a row whose default branch GitHub reports ahead of the clone shows `⇣` behind its state (`clean ⇣`)
  as soon as the dashboard opens, until the clone is fetched or the verdict is older than one interval;
- a fetch with `fetch_precheck = "github"` (`gf`, fetch on open) reuses a verdict that is at most one
  interval old instead of asking again, so it starts at once and fetches only what moved. Such a
  repository counts into `GitHub precheck: 70 of 80 fetches saved` like any other.

It needs the same token as the precheck. It is quiet on purpose: the first check comes 30 s after
`setup()`, it pauses while Neovim is out of focus and a check that fell due runs a second after the focus
is back, a failed check (rate limit, no answer) doubles the wait up to 8 intervals and a good one resets it,
and with no token or no GitHub clone it asks again only at the longest wait. Keep it off where background
network traffic is not allowed (on the Tricentis workstation until its Falcon check is through).

`context_menu` controls `<RightMouse>` on the dashboard buffer: on by
default, it opens a menu of the same row/batch actions the keys already run
(`lib.nvim.contextmenu.bind_buffer`), acting on whatever is marked (or the
Visual selection) when either is non-empty, otherwise the row under the
mouse pointer — see [BINDINGS.md](BINDINGS.md#dashboard-keys-component-local).
`false` disables the binding only; every key still works.

## `panel`

```lua
panel = {
  commit_gates = {}, -- e.g. { "todos", "spell" }
  log_graph = true,
  keymaps = {},      -- keys of the status panel per action, e.g. { discard = false }; false = none
},
```

`keymaps` (here and under `dashboard`) is described in
[BINDINGS.md](BINDINGS.md#changing-the-panel-and-dashboard-keys).

`commit_gates` names gates of `:Git status todos|lint|spell` that run on the
status panel's repository whenever its commit buffer opens (`c`/`A` in
`:Git ui panel`). They report the way the commands do (quickfix list,
notification) and do not block the commit. Empty by default.

`log_graph` draws the commit graph in `:Git ui log` (`t` toggles it while the
panel is open). The graph is computed from the parents `git log` already
reports, without a second git call.

## `plugins`

```lua
plugins = {
  sources = "auto",  -- "auto" or a list of "lazy", "pack", "clones"
  roots = {},        -- folders of clones for the "clones" source
  log_limit = 50,    -- commits `:Git plugins log` shows when no count is given
  timeout_ms = 30000, -- timeout of each git process
  -- `:Git plugins report`
  include_local = false, -- also take `dir`-mode plugins (usually your own repos)
  mode = "updated",      -- "updated" (what the last update changed) | "pending" (what the next would bring)
  max_commits = 1000,    -- commits kept per plugin in a report; more are cut and marked
  parallel = 4,          -- git processes at once while a report is built
  fetch_jobs = 2,        -- `report --fetch`: fetches at once
  fetch_timeout_ms = 60000, -- `report --fetch`: timeout of each clone's fetch
  fetch_confirm = 5,     -- `report --fetch` asks first from this many clones on (`--yes` skips it)
  run_window_s = 300,    -- plugins updated this close together form one update run
  merges = false,        -- keep merge commits in the commit lists
  keep_reports = 20,     -- stored reports, newest first
  max_age_days = 365,    -- older stored reports are dropped (the newest never is)
  seen_ttl_days = 180,   -- the report tab's seen marks (m/M) are kept this many days
  ascii = false,         -- the report tab's glyphs as ^ v x @ * (the words stay)
  preview = {            -- the report tab's preview of a commit
    share = "auto",      -- "auto", or the share of the tab it takes: 0.2 to 0.8
    beside_from = 140,   -- beside the list from this many columns on, else below it
    separator = "strong", -- the line between the two: "strong" | "theme" (the colorscheme's own)
  },
  after_sync = "off",    -- after :Lazy sync: "off" | "toast" | "open"
  summarize = false,     -- function(input, done) for an AI summary of one plugin; see integrations.md
  summarize_key = "gS",  -- the key in the report buffer that asks for it
  breaking = {           -- the breaking-change heuristic of the report
    collapse_repeats = 5, -- fold a subject repeated this often into one group
    ignore = {},          -- vim.regex patterns on the subject: never flagged
    plugins = {},         -- per plugin: { ignore = {...}, force = { "<hash>" }, style = "none"|"conventional" }
  },
},
```

`:Git plugins` needs to know which clones are your plugins. `"auto"` takes the
first available of **lazy.nvim** (read from its in-memory plugin table — nothing
is called into lazy, nothing is required), **`vim.pack`** (only when it manages
something) and plain **clones**; an explicit list is the union of those sources,
deduplicated by path. `roots` replaces the folders the `clones` source scans
(default: `stdpath("data")/lazy` and `stdpath("data")/site/pack/*/{start,opt}`);
only a child with its own `.git` directory counts, a worktree (`.git` file) is
skipped. `timeout_ms` bounds every git process so a clone on a network drive
cannot hang the request.

The numeric options take whole numbers within a range; a value outside it is
dropped with a `setup()` issue and the default applies: `log_limit` and
`max_commits` 1–1000000, `timeout_ms` 1–2147483647, `parallel` 1–64,
`run_window_s` 1–31536000, `keep_reports` 1–10000, `max_age_days` 1–36500, `seen_ttl_days` 1–36500,
`fetch_jobs` 1–16, `fetch_timeout_ms` 1–3600000, `fetch_confirm` 1–100000
(`math.huge` is not "no limit").

The `fetch_*` options only matter for `:Git plugins report --mode=pending
--fetch` — `:Git plugins` never fetches without that flag. It runs one `git fetch
--all --prune` per clone (only remote-tracking refs and `FETCH_HEAD` move; HEAD
and the work tree stay), `fetch_jobs` at a time (a machine with a virus scanner
is happier with few), each killed after `fetch_timeout_ms` together with its
child processes (`git-remote-https`; the process group on POSIX, `taskkill /T`
on Windows). No credential prompt can appear (`GIT_TERMINAL_PROMPT=0`,
`GCM_INTERACTIVE=never`): a private repository fails like a timeout, the other
plugins go on, and the report lists every failed and skipped clone. From
`fetch_confirm` clones on it asks first (`fetch_confirm = 1`: always); `--yes`
skips the question. Nothing is fetched while lazy.nvim is working on plugins,
and a clone whose `index.lock` is held is skipped. A clone whose fetch failed
never counts as fetched, so the report does not call its remote state current.

The report options: `mode` is the default for `:Git plugins report`
(`--mode=` overrides it per call). `include_local = false` keeps `dir`-mode
plugins out — lazy.nvim never updates them, so "what the update changed" does
not apply; `--all` includes them for one call. `parallel` bounds the git
processes of one report (a machine with a virus scanner may want 2);
`max_commits` bounds what is kept per plugin. `keep_reports`/`max_age_days`
bound the stored reports (`stdpath("state")/gitsuite/plugins_reports.json`;
the file itself is also capped at 8 MiB, oldest report first) — the newest
report is always kept. The report store is **per machine** (clones, reflogs and
the lock file are machine-local); a store written on another host is kept
aside, not used. An unknown key or a wrong-typed value is dropped with a
warning, like everywhere else.

`preview` places the report tab's preview. With `share = "auto"` it takes 55 %
of the tab; beside the list it takes less when the rows of the overview need the
room (a commit count or `unseen` is not cut off), but never fewer than 50 columns
for that. A number from 0.2 to 0.8 is a fixed share, beside the list and below it.
`beside_from` (1–100000) is the number of columns from which on the preview is
beside the list; a large value keeps it below, always. `separator = "strong"`
draws the line between list and preview heavy and in the colour of the highlight
group `GitSuitePluginsSeparator` (links to `Title`; set the group for another
colour), in these two windows only; your own `vert`/`horiz` in `'fillchars'` are
kept. `"theme"` leaves the line to the colorscheme.

`after_sync` is the optional `:Lazy sync` hook. `"off"` (default) registers
nothing: a report is built only when you ask for one. `"toast"` builds and
stores the `updated` report after every `:Lazy sync` that updated something and
shows a toast that never takes focus (`5 of 50 updated, 87 commits -> :Git
plugins report --last`; a sync that updated nothing stores nothing and only says
so); `"open"` also opens the report. Never in a headless instance. With a
lazy-loaded gitsuite, add `"User LazySync"` to its `event` list: the sync that
loads it is reported too (`setup()` notices it runs inside that event) — see
[integrations.md](integrations.md#lazy-sync-hook).

`breaking` tunes the breaking-change digest of each plugin in the report (see
[commands.md](commands.md#breaking-changes-in-the-report)). `collapse_repeats`
(1–1000) folds a subject that repeats this often (without its `type(scope):`
prefix) into one expandable group; a commit with a `BREAKING CHANGE:` footer is
never folded. `ignore` is a list of `vim.regex` patterns matched against the
subject (a pattern that does not compile is a `setup()` issue). `plugins` holds
per-plugin overrides by plugin name:

```lua
breaking = {
  plugins = {
    ["vim-matchup"] = { force = { "da04528e" } },   -- always breaking (7+ hex digits)
    neogit = { style = "none" },                    -- no conventional commits here
    ["mini.ai"] = { ignore = { [[\v^docs]] } },     -- more ignore patterns
  },
},
```

`style = "none"` marks the project as not using conventional commits (the
report then says the classifier sees little there), `"conventional"` as using
them; without it the newest 100 subjects decide (less than half conventional =
"no marker convention recognized").

## `progress_style`

```lua
progress_style = "auto", -- "auto" | "notify" | "statusline" | "echo" | "fidget" | "float" | "kit"
```

Indicator style for `:Git dashboard`/`:Git dashboard update` over many
repositories — both walk a whole directory and run `git` once or twice per
repository, which adds up to a wait long enough to look like a hang without
one. Backed by
[`lib.nvim.progress`](https://github.com/WKDSteve/lib.nvim/blob/main/lua/lib/nvim/progress/README.md);
`lib.nvim` is a hard dependency of gitsuite.nvim already, so this is never a
no-op in practice.

`"auto"` uses fidget when it is installed. Without it, a Neovim whose `vim.notify` is
still the stock one gets `"echo"` (one rewritten command-line line, no "Press ENTER"
prompt in the middle of the scan); with a notifier plugin it stays on `vim.notify`.

## Window borders

The commit float of the status panel has a rounded border. It is a default: set `'winborder'` (Neovim 0.11) and the
float gets that one.

## See also

- [What you get with the defaults](what-you-get.md) — the short version of this page.
- [Commands](commands.md) / [Bindings cheatsheet](BINDINGS.md)
- [Health check](health.md) — where a rejected option surfaces.
