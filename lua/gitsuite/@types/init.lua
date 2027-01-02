---@meta
---@module 'gitsuite.@types'
--- Type declarations for gitsuite.nvim's user-facing configuration table.

---@class GitSuite.Config.Features
---@field conflict boolean  Buffer-local merge-conflict resolution (own implementation).
---@field hunk     boolean  Stage/reset/preview hunks (delegated to gitsigns when available).
---@field blame    boolean  Line/full blame (own implementation, `git blame --porcelain`).
---@field diff     boolean  `:Git diff *` -- thin alias onto diff.nvim.
---@field browse   boolean  Open the current file/selection/repo on its web host.
---@field branch   boolean  List/switch/show the current branch.
---@field ui       boolean  `:Git ui lazygit|neogit|diffview` TUI launcher.
---@field status   boolean  Repo status / quickfix export.

---@class GitSuite.Config.Launchers
---@field lazygit boolean  Opt-in, default false: `:Git ui lazygit` and its key `keymaps.ui_lazygit`.
---@field neogit  boolean  Opt-in, default false: `:Git ui neogit`.

---@class GitSuite.Config.Conflict
---@field colors GitSuite.Config.Conflict.Colors

---@class GitSuite.Config.Conflict.Colors
---@field ours? string  Hue of our side: "auto" (default, chosen for the colorscheme's background), "green", "blue", "violet", "magenta", "amber" or "#rrggbb".
---@field theirs? string  Hue of the other side, the same values.
---@field strength? "auto"|number  How much of the hue is mixed into the background, 0.05 to 1.

---@class GitSuite.Config.Commands
---@field git string  Name of the compound user command (default "Git").

---@class GitSuite.Config.Keymaps
---@field blame_full     string|string[]|false  Default mapping for `:Git blame full`.
---@field ui_lazygit     string|string[]|false  Default mapping for `:Git ui lazygit`.
---@field hunk_inline    string|string[]|false  Default mapping for `:Git hunk inline`.
---@field diffview_open  string|string[]|false  Default mapping for `:Git ui diffview open`.
---@field diffview_close string|string[]|false  Default mapping for `:Git ui diffview close`.
---@field diff_history   string|string[]|false  Default mapping for `:Git diff history`.

---@class GitSuite.Config.Browse
---@field hosts table<string, "github"|"gitlab"|"codeberg">  Self-hosted instances, keyed by hostname.

---@class GitSuite.Config.Panel
---@field commit_gates ("todos"|"lint"|"spell")[]  Gates run on the panel's repository when its commit buffer opens (`:Git status todos|lint|spell`); they report, they do not block. Default empty.
---@field keymaps table<string, string|string[]|false>|false  Keys of the status panel per action (docs/BINDINGS.md); false binds none.
---@field log_graph boolean  `:Git ui log` draws the commit graph (`t` toggles it). Default true.

---@class GitSuite.Config.Branch
---@field sessions boolean  GS-24, opt-in, default false: save the current branch's window/tab layout (sessions.nvim, optional soft dep) before a `branch.switch()` checkout, load the target branch's layout after. Off by default -- an automatic load can discard unsaved buffers.

--- One named page `:Git dashboard` can flip to with `<C-l>`/`<Right>` /
--- `<C-h>`/`<Left>`, alongside the default (unnamed) `base_dir` page.
---@class GitSuite.Config.Dashboard.Group
---@field name string    Shown in the dashboard's title/winbar when this page is active.
---@field paths string[] Each entry is a repository itself, or a directory scanned for its immediate git-repository children.

---@class GitSuite.Config.Dashboard
---@field base_dir    string  Directory `:Git dashboard`/`:Git dashboard update` scan by default. Defaults to `$REPOS_DIR`.
---@field extra_paths string[]  Repositories merged onto the default page's scan; each entry must itself be a repository.
---@field groups      GitSuite.Config.Dashboard.Group[]  Additional named pages, see `GitSuite.Config.Dashboard.Group`.
---@field fetch_jobs  integer  Fetches `gf` and syncs `gS`/`gs` run at once (`gp` and `gP` stay sequential).
---@field pull_scope  "behind"|"all"  Focused default of `gP`'s prompt: only repositories behind their upstream, or all.
---@field fetch_precheck false|"github" `gf` and fetch on open fetch only the repositories whose default branch GitHub reports moved (one GraphQL query per page); false fetches every one.
---@field fetch_on_open boolean `:Git dashboard` fetches the page it opens with, each repository once its row is read (`fetch_jobs` at once).
---@field fetch_poll boolean Opt-in, default false: ask GitHub in the background which clones moved (`poller.lua`); it only remembers, the dashboard shows "⇣" behind a clone that moved.
---@field fetch_poll_interval integer Seconds between two background checks (60 to 86400, default 900); a verdict is reused for one interval.
---@field keymaps table<string, string|string[]|false>|false  Keys of the dashboard rows per action (docs/BINDINGS.md); false binds none.
---@field context_menu boolean `<RightMouse>` opens the dashboard's own menu (lib.nvim.contextmenu.bind_buffer) instead of ui.nvim's global one.
---@field autoscan GitSuite.Config.Dashboard.Autoscan The empty dashboard's `a`: search usual places for git repositories and suggest a root.

---@class GitSuite.Config.Dashboard.Autoscan
---@field roots string[] Places to search instead of the built-in ones (`~/repos`, `~/src`, `~/code`, `~/projects`, `~/dev`, `~/git`, and those names at every local fixed drive's root on Windows). Empty = the built-in ones.
---@field depth integer Levels below a place a repository may lie (1 to 6, default 3).
---@field timeout_ms integer Time limit of the whole search (default 3000).

--- `:Git plugins` -- reading the history of the clones a plugin manager installed.
---@class GitSuite.Config.Plugins
---@field sources    "auto"|string[]  Where the installed plugins come from: "auto" (the first available of lazy, pack, clones) or an explicit list of `"lazy"`, `"pack"`, `"clones"`.
---@field roots      string[]  Folders of clones the `clones` source scans; empty = `stdpath("data")/lazy` and `stdpath("data")/site/pack/*/{start,opt}`.
---@field log_limit  integer   Commits `:Git plugins log` lists when no count is given.
---@field timeout_ms integer   Per-`git` timeout of `:Git plugins` (a clone on a network drive can hang).
---@field include_local boolean  `:Git plugins report` also takes `dir`-mode plugins (default false: only what the manager updates).
---@field mode "updated"|"pending"  What a report compares (default "updated").
---@field max_commits integer  Commits kept per plugin in a report.
---@field parallel integer     git processes at once while a report is built.
---@field fetch_jobs integer   `report --fetch`: fetches at once.
---@field fetch_timeout_ms integer  `report --fetch`: timeout of each clone's fetch.
---@field fetch_confirm integer  `report --fetch` asks first from this many clones on (`--yes` skips it).
---@field run_window_s integer Plugins updated within this many seconds of each other form one run.
---@field merges boolean       Keep merge commits in the commit lists.
---@field keep_reports integer Stored reports (newest first).
---@field seen_ttl_days integer Days a seen mark of the report tab is kept.
---@field ascii boolean The report tab's glyphs in plain ASCII.
---@field preview GitSuite.Config.PluginsPreview  The report tab's preview.
---@field max_age_days integer Stored reports older than this are dropped.
---@field after_sync "off"|"toast"|"open"  After `:Lazy sync`: nothing (default), a toast with the `updated` report's summary, or the toast plus the report.
---@field breaking GitSuite.Config.PluginsBreaking  The breaking-change heuristic of the report.

--- `plugins.preview`: where the report tab's preview is and how much of the tab it takes.
---@class GitSuite.Config.PluginsPreview
---@field share "auto"|number  Share of the tab, 0.2 to 0.8; "auto" leaves the list room for its rows.
---@field beside_from integer  Beside the list from this many columns on, below it otherwise.
---@field separator "strong"|"theme"  The line between the two: heavy and coloured, or the colorscheme's.

--- `plugins.breaking`: how the report flags commits that may break the setup.
---@class GitSuite.Config.PluginsBreaking
---@field collapse_repeats integer  A subject (without its `type(scope):` prefix) repeated this often is folded into one group.
---@field ignore string[]           `vim.regex` patterns on the subject: a match is never flagged.
---@field plugins table<string, GitSuite.Config.PluginsBreakingPlugin>  Per plugin name.

---@class GitSuite.Config.PluginsBreakingPlugin
---@field ignore? string[]  More `vim.regex` patterns for this plugin.
---@field force? string[]   Commit hashes (7+ hex digits, a prefix is enough) that are always breaking.
---@field style? "none"|"conventional"  The project does not / does use conventional commits (instead of guessing from its last 100 subjects).

--- `lazygit`: the window of `:Git ui lazygit`.
---@class GitSuite.Config.Lazygit
---@field map_esc boolean  `<Esc>` leaves terminal mode (true) instead of reaching lazygit (false, the default).

--- The **resolved** configuration, as `config.get()` returns it: DEFAULTS
--- deep-merged with the user's `setup()` table. Every field below is
--- therefore always present.
---@class GitSuite.Config
---@field features GitSuite.Config.Features
---@field launchers GitSuite.Config.Launchers
---@field conflict GitSuite.Config.Conflict
---@field lazygit  GitSuite.Config.Lazygit
---@field commands GitSuite.Config.Commands
---@field keymaps  GitSuite.Config.Keymaps
---@field browse   GitSuite.Config.Browse
---@field branch   GitSuite.Config.Branch
---@field dashboard GitSuite.Config.Dashboard
---@field panel    GitSuite.Config.Panel
---@field plugins  GitSuite.Config.Plugins
---@field progress_style string  Indicator style for `:Git dashboard`/`:Git dashboard update`; "auto" (default), "notify", "statusline", "fidget", "float" or "kit".

--- The partial shape a caller hands to `require("gitsuite").setup(opts)`.
---@class GitSuite.Opts
---@field features? table
---@field launchers? table
---@field conflict? table
---@field lazygit? table
---@field commands? table
---@field keymaps?  table
---@field browse?   table
---@field branch?   table
---@field dashboard? table
---@field panel? table
---@field plugins? table
---@field progress_style? string

--- One entry in `gitsuite.adapter`'s registry. Built-in adapter modules
--- (`adapter/gitsigns.lua`, `adapter/native.lua`, ...) each return a table
--- matching this shape directly -- the module IS the adapter, nothing wraps it.
---@class GitSuite.Adapter
---@field name string             Registry key, matches the module's file name.
---@field is_available fun(): boolean  Reads `package.loaded[...]` only (LUA-91), never `require`s the foreign plugin.
---@field list? fun(opts?: table): GitSuite.Plugins.Ref[]|nil, string|nil  The installed plugins (`lazy`, `pack`, `clones`).
---@field working? fun(): string[]                 `lazy`: the plugins it works on right now.
---@field version? fun(): string|nil               `lazy`: its version.
---@field defaults_version? fun(): string|false|nil  `lazy`: `defaults.version` of its setup.

--- Payload shapes of the `User` autocmd events `gitsuite.events` fires (D-2:
--- events, not direct integrations -- see `gitsuite/events.lua`). Every
--- consumer reads `event.data` in its `autocmd User Gitsuite* callback`.

--- `GitsuiteBranchSwitched` -- after a branch checkout.
---@class GitSuite.Event.BranchSwitched
---@field dir string     Repo root the checkout ran in.
---@field branch string  The branch now checked out.

--- `GitsuiteConflictsResolved` -- after a buffer's last conflict region was resolved.
---@class GitSuite.Event.ConflictsResolved
---@field bufnr integer

--- `GitsuiteStatusChanged` -- after a hunk stage (single hunk or whole
--- buffer) actually writes to the git index. Not fired for a hunk reset:
--- gitsigns' reset only rewrites the buffer's in-memory lines, never the
--- index or the file on disk, so `git status` has not moved.
---@class GitSuite.Event.StatusChanged
---@field dir string  Repo root the change happened in.

--- `GitsuitePluginsReported` -- after `:Git plugins report` built a report.
---@class GitSuite.Event.PluginsReported
---@field id string       The report's id in the store.
---@field mode "updated"|"pending"
---@field at integer      Unix time of the report.
---@field plugins integer Plugins that changed.
---@field commits integer Commits listed across them.
---@field errors integer  Sources that could not be listed plus plugins that could not be checked.
---@field saved boolean   Whether the report reached the store.

--- How a plugin manager pins a plugin; every field is whatever its spec said.
---@class GitSuite.Plugins.Spec
---@field branch? string
---@field tag? string
---@field commit? string
---@field version? string|boolean|table  A version range string (`"1.*"`), `false`, or a `vim.VersionRange`.
---@field pin boolean

--- One installed plugin, as a source adapter lists it.
---@class GitSuite.Plugins.Ref
---@field name string        Plugin name (the clone's folder name for the `clones` source).
---@field dir string         Absolute path of the clone.
---@field url? string        Where it was cloned from, when the source knows.
---@field managed_by "lazy"|"pack"|"clones"
---@field is_local boolean   A `dir`-mode plugin (lazy.nvim never updates it) -- usually one of your own.
---@field spec GitSuite.Plugins.Spec

--- A source of installed plugins: an adapter that can also list them.
---@class GitSuite.PluginSource : GitSuite.Adapter
---@field list fun(opts?: table): GitSuite.Plugins.Ref[]|nil, string|nil

--- What a `:Git plugins` target resolves to: an installed plugin or a folder.
---@class GitSuite.Plugins.Target
---@field kind "plugin"|"path"
---@field name string   Plugin name, or the folder's name.
---@field dir string    Absolute path of the clone.
---@field ref? GitSuite.Plugins.Ref  Set for `kind = "plugin"`.
