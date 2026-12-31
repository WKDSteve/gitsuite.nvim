# Commands

Full sub-command reference: → [BINDINGS.md](BINDINGS.md)

## One command tree, one dispatch needle

A word too many is refused and nothing runs (`:Git hunk reset foo` resets
nothing). The folder of `dashboard`, `dashboard update` and `ui
lazygit|panel|log` is the rest of the line, so it may hold blanks.

Every `:Git <scope> <action>` invocation — `conflict`, `hunk`, `blame`,
`diff`, `browse`, `branch`, `ui`, `status`, `plugins`, `dashboard`, `hooks` — is a leaf in a
single route tree registered through `lib.nvim.bindings.usercmd.composer`.
That one tree drives all of these:

- Dispatch — what actually runs.
- `<Tab>` completion at every level (`:Git <Tab>` lists the eleven scopes,
  `:Git conflict <Tab>` lists its actions).
- The command table of [BINDINGS.md](BINDINGS.md), generated from the same
  tree (and regenerated after a change) rather than written by hand.

A `features.<scope> = false` in `setup()` (see
[configuration.md](configuration.md)) removes that scope's routes from the
tree entirely — `<Tab>` no longer offers it, and invoking it fails the same
way an unrecognized scope would. `dashboard`, `plugins` and `hooks` have no such flag — see
[below](#dashboard-a-multi-repo-scope) for why.

## `dashboard`, a multi-repo scope

Most scopes operate on the repository the current buffer belongs
to. `dashboard` is a deliberate exception (`plugins report`, below, is the
other): a git-status panel across a
whole directory of clones (or a configured set of named pages), with
row/marked-set/whole-page push, pull and fetch. Moved here from
reposcope.nvim, which stays scoped to GitHub/GitLab/Codeberg discovery —
see [scope.md](scope.md) for the boundary and [configuration.md](configuration.md)
for `dashboard.base_dir`/`extra_paths`/`groups`.

```vim
:Git dashboard [dir] [--out=popup|buffer|split|vsplit|clipboard|path] [--to=<path>] [--fetch|--no-fetch]
:Git dashboard update [dir]
```

`--fetch` fetches the page while it opens and `--no-fetch` does not, for that one
opening and whatever [`dashboard.fetch_on_open`](configuration.md#dashboard) says
(both together are refused; only an interactive `--out` fetches).

`--out=path` writes the table to `--to` (default a file in
`stdpath("cache")/gitsuite/`). A `--to` file that already exists is replaced only
after a question (Cancel is the default); `:Git! dashboard ...` replaces it without
asking. Without a UI (headless) nothing can be asked: the existing file is kept and the
message names it. The file typed after `E` is asked about the same way. `!` means
something only here and for `:Git! plugins report`; every other `:Git!` is refused.

`:Git dashboard update` is the headless counterpart: fetch + fast-forward
pull over every repository in `dir`/`dashboard.base_dir`, no UI, one
summary notification when it's done — the same pair the dashboard's own
`gu` key runs without leaving the panel. A repository that diverged cannot be
fast-forwarded; it is named with its counts (`beta: diverged: 1 ahead, 2 behind -
not fast-forwarded`), any other failure with git's own message.

Every closing message says how long the run took: the summary of `gf`, `f` on
marked rows, `gp`, `gP`, `gS`/`gs` and fetch on open ends its first line with
`in 12,3 s`, the first scan after `:Git dashboard` writes it into its last
progress line (`read 83 of 83 repositories in 19,0 s`), and `:Git dashboard
update` into its summary. So a before/after of a change to the dashboard needs
no stopwatch.

Linked worktrees (`git worktree add`) share the remote-tracking refs of their
clone, so `gf` and fetch on open fetch that remote once when a clone and its
worktrees are on the same page: the first of them fetches, the others show
`fetched with <clone>` under "Skipped" and are read again afterwards. A
worktree whose clone is not on the page is fetched as before.

Three keys on a row open more of that row's repository: `c` the status panel
(the same as `:Git ui panel`, see [below](#ui-panel--the-status-panel)), `L`
lazygit (the same float as `:Git ui lazygit`, started in the repository of the
row under the cursor, not in Neovim's cwd), and `<CR>` asks whether to open its
`README.md` or browse its files.
`c` and `L` need `features.ui` (on by default), `L` also `launchers.lazygit = true` and `lazygit` on `$PATH`;
without either it says which and opens nothing. Every key of the dashboard:
[BINDINGS.md](BINDINGS.md#dashboard-keys-component-local) (or `?` in the panel).

Without an editor at all, `scripts/gitsuite.lua status --dir=<dir>` prints the
same rows as JSON — see [cli.md](cli.md).

## `ui panel` — the status panel

`:Git ui panel [dir]` is the everyday part of lazygit's files view inside
Neovim: the changed files of one repository in sections (conflicts, staged,
unstaged, untracked) beside a preview of the file under the cursor. `s`, `u`
and `x` stage, unstage and discard the file under the cursor, a whole section
(on its header) or a Visual selection; `x` asks first and names what it will
throw away. `c` commits what is staged in a `gitcommit` buffer (`:w`
commits, `:q!` drops it), `A` amends the last commit. `<CR>` opens the file
where you came from (a conflicted one on its first conflict, with the conflict
keys). `p`, `P` and `f` pull (fast-forward only), push and fetch; a merge or
rebase that stopped is named in the title, and `m` continues or aborts it. `l` goes to
the [log panel](#ui-log--the-log-panel) of the same repository. No external program:
every git call goes through `lib.nvim.git`, asynchronously, so a repository
with thousands of changes does not freeze the editor. Starting a rebase,
stash and the rest stay with `:Git ui lazygit`. Every key:
[BINDINGS.md](BINDINGS.md#status-panel-keys-component-local).

## `ui log` — the log panel

`:Git ui log [dir]` is the reading part of lazygit's commits view: the
commits of the current branch with short sha, graph, refs, subject, author
and age, beside a preview of the commit under the cursor. It reads 200 commits
at a time and the next ones as you scroll down. `<CR>` on a commit shows its
changed files, `<CR>` on a file opens that file's diff in the commit in
diff.nvim; `y` copies the sha, `t` hides the graph, `s` goes to the status
panel (whose `l` comes back). It never changes the repository: reset, revert
and cherry-pick stay with `:Git ui lazygit`. Every key:
[BINDINGS.md](BINDINGS.md#log-panel-keys-component-local).

### `plugins` — the history of the clones a plugin manager installed

```vim
:Git plugins log [plugin|owner/repo|path] [n] [--count=n] [--out=picker|buffer|clipboard]
```

Shows the newest `n` commits (default `plugins.log_limit`, 50, at most 5000) of one clone:
an installed plugin by name (`<Tab>` completes the names of whatever lazy.nvim,
`vim.pack` or your plugin folders hold — no process is started), the
`owner/repo` of its remote, or a path to the top of a git checkout that has its own `.git` directory (a worktree or submodule, whose `.git` is a file, is refused: point at the main checkout). Without a target
it uses the plugin the current buffer's file belongs to, else asks. The
installed commit (`HEAD`) and release tags are marked. The positional `n` needs
a target before it (`log lazy.nvim 20`); for the buffer's own plugin write
`log --count=20`.

In the **picker** (default) the right pane previews the message and the
changed files of the commit under the cursor; `<CR>` opens the commit on its
web host (or copies the hash when the host is not recognised), `<M-o>` does the
same without closing the list, `<M-y>` copies the hash. There is deliberately no
lazygit key: lazygit can change a clone, this feature never does — use
`:Git ui lazygit <dir>` for that. `--out=buffer` keeps a read-only listing,
`--out=clipboard` copies it. If you are in another window or buffer when git
answers, the listing opens below the window you asked in and the focus stays
where you are; the picker, which needs the focus, does not open and a message
says so.

It only **reads**: one `git log` process per call, never a fetch, never a write
to the clone, and no patch or file-content output (so neither a missing blob in a
blobless clone nor a `textconv`/diff program named in the clone's own config is
ever involved). In a blobless clone it
works offline — it needs commits and file *names*, not file contents. A plugin
that is not installed (`owner/repo` naming something you never installed) is
refused with that reason: gitsuite does not clone or look anything up.

```vim
:Git plugins report [--mode=updated|pending] [--all] [--last] [--out=tab|buffer|clipboard|path] [--to=<path>] [--no-open] [--fetch [--yes]]
:Git plugins
```

The question behind `:Lazy sync`: *which plugins changed, and what did they
bring?* It looks at **every** installed plugin and lists the ones that changed,
each with its commits. By default the report opens in a tab of its own
(`--out=tab`): an overview of the changed plugins (breaking ones first), a
breaking digest over all of them (`D`), a detail per plugin (`<CR>`, with the
place of the commit under the cursor in the update, `c 17/86`) and a
preview of the commit under the cursor: its message and the files it changed,
from one `git diff-tree` (cached, and only once the cursor rests). A full clone
also shows the lines added and removed per file; lazy.nvim's clones are
blobless (`--filter=blob:none`) and keep no contents of past commits, so there
the preview lists the files without counts and says why -- gitsuite never
fetches the missing contents. `m` marks a commit (or every new commit of a
plugin) as seen, `M` everything the view lists; the marks are kept in
`stdpath("state")/gitsuite/plugins_seen.json` per plugin and commit, so a later
update of the same plugin shows only its new commits as unseen (two Neovims
marking at once both keep their marks; marks expire after
`plugins.seen_ttl_days`). A clone that moved since the report was made is
marked `↻ moved since the report`. From a line, `o` opens the commit (or the
plugin's compare page) in the browser, which also marks it as seen; `y`/`gy`
copy the hash or the URL, `S` shows the clone's status (read only), `C` its
CHANGELOG and `Q` puts the breaking commits into the quickfix list (both in the
tab you came from, never in the report's own windows), `L` opens lazygit in the
clone, `O` lists all of it as a menu and `F` jumps by name. When you went to
another window or began to type while the report was built, its tab opens
behind the current one and a message names it. The report itself
never pushes, pulls, fetches or writes a clone. A clone that could not be read
is a `✗ error` row; `r` reads it again (for the tab only), `R` builds and
stores a new report. While a report is built, its progress goes through
`lib.nvim.progress` (`progress_style`), so a statusline component can show it.
`plugins.ascii` draws the glyphs as `^ v x @ *`; the groups
`GitSuitePlugins*` link to standard groups and can be set like any other. The tab can be closed and comes back
as it was, cursor included: `:Git plugins` opens it again, or after a restart
the newest stored report, without a scan. Its keys are in
[BINDINGS.md](BINDINGS.md#plugins-report-keys-component-local). `--out=buffer`
is the same report as a read-only Markdown buffer; when you are in
another window or buffer by the time the report is built, it opens below the
window you asked in and the focus stays where you are.

- `--mode=updated` (default, `plugins.mode`): what the **last update** changed.
  The state before the update comes from each clone's own HEAD reflog, which
  lazy.nvim fills with a `git checkout` per update — so it survives a restart,
  which lazy's in-memory "updated" list does not. Plugins updated within
  `plugins.run_window_s` (300 s) of each other form one run; the newest run is
  reported. A freshly installed plugin is "newly installed", not an update (a
  state counts only once it lasted two minutes), and the user's own commits in
  a clone are not updates either. If a clone has no usable reflog, the state of
  the previous stored report stands in, marked `snapshot ~` (approximate).
- `--mode=pending`: what the **next update would bring** — the installed
  commit against the one lazy.nvim would check out for that plugin: its
  `commit`, `tag`, the highest tag matching its `version` range
  (`defaults.version` included) or the tip of its branch. For a plugin of
  `vim.pack` it is what its `version` names: a branch, a tag, a commit hash or
  the highest tag in a range. A pinned plugin is
  listed as pinned; one whose target cannot be told is listed as such, never
  compared with some other branch. This is the state **as of the last fetch**
  (`:Lazy check` fetches; gitsuite only with `--fetch`) and the report says how
  old that is.
- `--fetch` (with `--mode=pending` only, never a default): first `git fetch
  --all --prune` every clone the report looks at, then build the report — the
  ages it shows are then fresh. This is the one place gitsuite uses the
  network, and it moves remote-tracking refs (never HEAD or the work tree).
  From `plugins.fetch_confirm` (5) clones on it asks first; `--yes` skips the
  question. `plugins.fetch_jobs` (2) at a time, each killed with its child
  processes after `plugins.fetch_timeout_ms` (60 s); no credential prompt can
  appear, so a private or vanished repository fails and the others go on. A
  clone whose own configuration names a program the fetch would start
  (`core.sshCommand`, a credential helper, `remote.<name>.uploadpack`) is not
  fetched and counts as failed; your own configuration is used as always. The
  report says how many clones were fetched, and names each failed one (which
  then does not count as fetched) and each skipped one (an `index.lock` is
  held). Refused while lazy.nvim is working on plugins. Without gitsuite:
  `:Lazy check`, then `:Git plugins report --mode=pending`.
- `--all` also takes `dir`-mode plugins (usually your own repositories;
  `plugins.include_local`). `--last` shows the newest stored report without
  scanning. `--out=path` writes the Markdown to `--to` (default a file in
  `stdpath("cache")/gitsuite/`; a `--to` file that already exists is replaced only
  after a question, `:Git! plugins report ...` does not ask, and without a UI it is
  kept); `--to=<file>` alone implies `--out=path`, and
  with another `--out` it is ignored with a warning. Only one report runs at a
  time; a second `:Git plugins report` meanwhile says `already running` (the
  `:Lazy sync` hook instead waits and builds afterwards). The picker of
  `plugins log` shows at most the newest 1000 commits (use `--out=buffer` for
  all).
- `--no-open` opens no buffer: it builds and stores the report and fires the
  event, and shows only a one-line summary; `--last` opens it later. An explicit
  `--out=clipboard` or `--out=path` (also implied by `--to=<file>`) still
  copies or writes the report; `--out=tab` and `--out=buffer` are ignored with a warning. With
  `--last`, `--no-open` shows only the stored report's summary. Meant for
  scripts and hooks; to run it automatically after every `:Lazy sync`, see
  `plugins.after_sync` ([integrations.md](integrations.md#lazy-sync-hook)).

Each plugin is read from files first (HEAD, refs, reflog — about 100 ms for fifty
clones); only a plugin that **changed** costs git processes: one
`git log from...to --left-right --topo-order --name-status`, which also tells
the direction, plus — only when the clone has tags at all — two
`git for-each-ref --merged/--no-merged` for its releases, and one short
`git log` of the newest subjects when the update itself has fewer than 100
commits (for the convention check below); at most `plugins.parallel` plugins at
a time. A range seen in an earlier report is taken from the store.

#### Breaking changes in the report

Every changed plugin gets a summary that is computed, not written by an AI, and
is the same for the same commits: commits per conventional type, top scopes,
authors (with the share of bots), changed directories, the releases of the
range — `MAJOR v1.9.1 → v2.0.0`, or `no release tag in this update (last
v0.9.3)`; pre-release tags are left out — and a breaking-change digest. The
overview table has a **Breaking** column (`!3` breaking, `?1` probably,
`~23` grouped).

| Tier | What counts | Shown |
| --- | --- | --- |
| breaking | `type(scope)!:` (also `feat(a,b)!:`), a `BREAKING CHANGE:` / `BREAKING-CHANGE:` / `BREAKING_CHANGE:` footer (upper case), a subject that starts with `BREAKING` | listed |
| probably breaking | "drop support/compat", "requires Neovim x", a lower-case `breaking change:` footer, "by default" in the subject, a misplaced marker (`fix!(lsp):`) | listed |
| hint | remove/rename/deprecate in the subject, a removed Lua module, "breaking" in the body — scored | folded, best 5 first |
| parser updates | a `!` on a tree-sitter parser bump (`feat(kdl)!: update parser and queries`) | one folded group, with the installed languages |

Reverts never count, a `!` elsewhere in the subject (`buffer!`, `:!`) or in the
body is no marker, CI/docs/test/chore commits without a marker of their own get
no tier, and commit bodies with CRLF line ends are normalized first. A subject
that repeats `plugins.breaking.collapse_repeats` (5) times or more is folded into
one group — except a commit with a breaking marker, which always stays listed.
Each flagged commit carries its place in the update (`17/86`, oldest first, in
the order git applied them; only when the list is complete) and, where it can
be told offline, whether it concerns you: "drops Neovim 0.11; you run 0.12.2
(does not affect you)", "requires Neovim 0.13 (NOT met)", or the installed
languages of a parser commit.

This is a heuristic over commit messages. On a hand-labelled corpus of real
plugin commits (`TESTS/fixtures/breaking/`) "breaking" is right about nine
times in ten and "probably breaking" about every other time — but only about
half of what a person calls breaking carries a marker at all, so **0 hits does
not mean no breaking changes**; the report says so in its header. A plugin
whose newest 100 subjects are mostly not conventional commits is marked "no
marker convention recognized". Per-plugin overrides (`force`, `ignore`,
`style`) are in [configuration.md](configuration.md#plugins). The direction is stated, not assumed: **rolled back** (the old state
had commits the new one lacks), **diverged** (both sides have some, e.g. a
`master` → `main` switch) and **old state gone** (a force-push removed the
previous commit) are shown as such, not as "N new commits".

Reports live in `stdpath("state")/gitsuite/plugins_reports.json` — one file per
machine, written atomically, never silently overwritten (an unreadable one is
moved to `.corrupt`; one written on another host is kept aside as `.foreign-<host>.bak` and this machine starts its own; one from a newer gitsuite, or a store that is not a plain file, is not touched and the report is not saved). Each of these is announced with a
warning, also when the `:Lazy sync` hook turns its report down because the sync
changed nothing (the read has already moved an unreadable store aside then).
`plugins.keep_reports`/`max_age_days` bound it, the newest report is never
rotated out. After each report `User GitsuitePluginsReported` fires (see
`doc/gitsuite.txt` §7).

## `hooks` — prepared git hooks

`:Git hooks install` puts two prepared hooks into a repository: `commit-msg`
removes the `Co-Authored-By:` trailers of Claude, the model (the address
`noreply@anthropic.com`, or "Claude" with a model or version; a person called
Claude stays), `pre-commit` stops at staged files above 5 MB (`LARGE_FILE_MB`)
and asks what to do with them (commit, compress, ignore, abort); where nobody
can be asked it lists them and aborts the commit (`LARGE_FILE_OK=1` lets it
pass). The script also runs by hand: `bash pre-commit-large-files.sh
--compress [<path>...]` (or `--ignore`) acts on the named staged files only,
paths relative to where you call it, and on every large staged file without any;
a path that is not staged is reported and nothing is done. While a merge,
cherry-pick or rebase is stopped, a file that `HEAD` or the commit being taken
in already has is neither compressed nor ignored.

Each hook is a one-line wrapper in
`.git/hooks/` that calls the script in gitsuite's own checkout, so a later
change to the script needs no reinstall. When that checkout is gone, `commit-msg`
fails the commit, while `pre-commit` only warns and lets it pass (run
`:Git hooks install` again to give an older hook this guard). A hook that is not gitsuite's is never
overwritten or removed. `:Git hooks list` shows what is installed,
`:Git hooks uninstall` takes gitsuite's own hooks out again.

**A repository with its own `core.hooksPath`** (`.husky`, `scripts/hooks`)
keeps its hooks in a versioned folder, and git no longer reads `.git/hooks/`
there. By default gitsuite writes nothing in such a repository: the result is
`manual`, with the line to add to the hook there yourself and the one
`git config --local gitsuite.hook.<id> <path>` to run once.

The line holds no path. That folder is shared with every clone, and a public
repository with everyone, so the path of the script (with your user name in it)
lives only in the repository's local config, under `gitsuite.hook.<id>`, which
is never committed. The line reads that key and runs the script only where it
names a file; in a clone without the key it does nothing, also under `sh -e`
(husky). A failure of the script still stops the commit.

`--into-versioned` adds that line for you, to the hook file in that folder
(for example `.husky/commit-msg`; created with a `#!/usr/bin/env sh` line if it
is missing, otherwise appended, before a last `exec` or `exit` line; with husky 9, whose
`core.hooksPath` is the generated `.husky/_`, the file in `.husky/`), and sets
`gitsuite.hook.<id>` in the local config. Nothing else: no commit, and
`core.hooksPath` stays as it is. The change shows up in `git status`; review it
and commit it yourself, or leave it uncommitted. `:Git hooks uninstall
--into-versioned` takes the line and the key out again, and removes a hook file
that held nothing else. Without the flag, `uninstall` only touches
`.git/hooks/`: nothing in the versioned folder is ever deleted.

In such a repository `:Git hooks list` names the versioned folder and shows,
per hook, whether the line is in its hook file there (`in-versioned`) or not
(`manual`), not the unused `.git/hooks/`. With a `core.hooksPath` outside the
work tree every hook is `manual`.

Run again, it reports `unchanged`. In another clone, where the line is already
committed, it only sets the key (`updated`); a line in an older form is
replaced in place (`updated`). A hook file that is a symlink
is never written through (`error`), and a `core.hooksPath` outside the work tree
(a shared `~/hooks` folder) is not versioned with the repository: it stays
`manual`, with or without the flag.

A hook file that cannot be read or deleted (on Windows: while another program has
it open) is reported as `error` and left as it is.

```vim
:Git hooks install --repo=~/src/web-app --into-versioned
:Git hooks uninstall --repo=~/src/web-app --into-versioned
```

## Rename the command

```lua
require("gitsuite").setup({
  commands = { git = "Git" },  -- default
})
```

Useful if `:Git` collides with something else already registered (a common
case: vim-fugitive also defines `:Git`, which is one reason gitsuite.nvim
is meant to replace it rather than sit alongside it).

## See also

- [Bindings cheatsheet](BINDINGS.md) — the generated table, and the default keymaps.
- [Configuration](configuration.md) — the full `commands`/`keymaps` option reference.
