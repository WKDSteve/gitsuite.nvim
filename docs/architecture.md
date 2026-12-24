# Why it does it that way

## Own implementation where it pays off, a thin adapter where it doesn't

Each of the eleven feature families in [scope.md](scope.md) picked one of
two shapes on its own merits, not by a blanket rule:

- **Own implementation** for conflict resolution, blame, browse, branch,
  status and dashboard — none of gitsigns/fugitive/rhubarb/pickers offered
  exactly what was needed (a diff3/zdiff3-aware conflict parser; a pure
  remote-URL grammar; a `git`-only fallback that needs no picker plugin at
  all), and the actual logic is small enough that owning it beats wrapping
  it. `dashboard` is a special case of this: it *is* an own
  implementation, just one moved in from reposcope.nvim rather than
  written for gitsuite.nvim from scratch — see
  [around-it.md](around-it.md).
- **Thin adapter** for the hunk engine (gitsigns), diffing (`diff.nvim`)
  and the `ui` launchers (lazygit/neogit/diffview) — each of those is
  years of edge-case work in the plugin it wraps, and reimplementing any
  of them was explicitly rejected (`docs/scope.md`'s "Does not").

## The adapter registry

`lua/gitsuite/adapter/` is a small registry (`register`/`resolve`/
`resolve_first`), not a single global "which UI backend is active" switch
— because there isn't one answer. `ui` wants a specific named adapter per
action (`lazygit`, `neogit`, `diffview`) with no fallback beyond "not
installed"; `hunk` wants `gitsigns` outright, with no priority list at all
(`stage`/`reset`/`stage-buffer`/`reset-buffer`/`toggle-deleted`/`inline`
report "not installed" without it — only `preview` falls back on its own,
to `:Git diff head`, not through the adapter registry). `resolve_first`
exists for a feature that genuinely has an ordered list of interchangeable
backends; `plugins` is its caller: "where do the installed plugins come from"
has exactly that shape — lazy.nvim, then `vim.pack`, then plain clones — so
`plugins.sources = "auto"` is `resolve_first({ "lazy", "pack", "clones" })`.
Each of those source adapters reads data only (lazy's in-memory plugin table,
`vim.pack`'s lockfile, a directory listing), type-guards what it reads, and
reports an unexpected shape as an error so the next source takes over.

**`plugins` reads files, and runs git only where files cannot answer.** `features/plugins/gitfs` reads a clone's `.git` directly (HEAD, loose and packed refs, tags, the HEAD reflog, `FETCH_HEAD`) with size caps and strict parsing — the directory belongs to whoever published the plugin. That is what makes "did anything change?" free for fifty clones; only a plugin that did change costs one `git log from...to --left-right` (plus, for its releases and its commit convention, a `for-each-ref` pair only when the clone has tags and a short `git log` only when the update is small). `breaking` and `summary` are pure: commits in, a deterministic digest out — the breaking-change tiers are `vim.regex` rules gated by a hand-labelled corpus of real commits (`TESTS/fixtures/breaking/`), and what depends on this machine (the running Neovim, the installed parsers) is read when a report is shown, never stored. `runs` turns a reflog into "the last update" (a state counts only after two minutes, so an install's `clone` + `checkout` is not an update), `target` rebuilds lazy.nvim's own choice of target (commit, tag, `version` range, branch) with lazy's own semver rules, and `gitlog` is the single place that starts git: a read-only verb allowlist, no patch or file-content output, `GIT_DIR` pinned to the clone, no network — except `gitlog.fetch`, the one network call, which only `features/plugins/fetch` makes for an explicit `report --mode=pending --fetch` (confirmed, `fetch_jobs` at a time, a deadline that kills the process tree). Nothing else in the feature starts git or any other process on its own; the only other process is the system browser opener (via `lib.nvim.cross.open_default`), started when you press the open-commit key in the log picker.

**Availability is checked via `package.loaded`, never by `require`ing the
foreign plugin.** `adapter.gitsigns.is_available()` reads
`package.loaded["gitsigns"] ~= nil`; calling `require("gitsigns")` there
would itself trigger a lazy-loaded plugin to load just to ask whether it's
loaded. `native.lua` is the one adapter that needs nothing but `git`
itself (through `lib.nvim.git`) — every feature family that has a native
implementation stays usable with zero adapter plugins installed.

## Dependencies point down or stay soft, never back up

A rule enforced throughout, not just stated: an adapted plugin
(gitsigns, `diff.nvim`, diffview, neogit) never gets a dependency *back*
onto gitsuite.nvim. Concretely:

- `diff.nvim` is a hard dependency of gitsuite.nvim, so `diff.nvim`
  exposing a "delegate to gitsuite's hunk preview" hook was rejected
  outright — that would have closed a cycle (gitsuite → diff.nvim →
  gitsuite).
- `insights.nvim`'s conflict scan used to `pcall`-delegate to
  `gitsuite.conflict.list()`; if gitsuite had grown a reverse delegation
  back, the two would have called each other in a loop. Instead
  `insights.conflicts` was moved to call `lib.nvim.git.status_porcelain`
  directly — the same primitive gitsuite's own conflict scan uses,
  with neither plugin aware of the other.
- `ui.nvim`'s statusline `git_clickable` module optionally calls
  `gitsuite.features.branch.switch()` (its own picker), and gitsuite
  contributes a context-menu item list consumable by `ui.contextmenu`.
  Both directions go through a soft, `pcall`-guarded check
  (`ui.util.soft_require` on ui.nvim's side) — no hard dependency either
  way for *that* pair. `:Git dashboard`'s popup/confirm dialogs are the
  one exception: they're built on `ui.kit` directly, a hard dependency
  gitsuite.nvim did not have before the dashboard moved in from
  reposcope.nvim (see [requirements.md](requirements.md)) — but it still
  only points one way, `gitsuite → ui.nvim`, so no cycle opens.

## Post-action hooks are `User` autocmd events, not direct calls

`gitsuite.events` is the one place gitsuite.nvim fires its own `User`
autocmd events (`GitsuiteBranchSwitched`, `GitsuiteConflictsResolved`, a
hunk stage/reset event) — it never `require`s or otherwise knows about a
consumer. A sister plugin that wants to react to a branch switch or a
buffer becoming conflict-free subscribes with its own `autocmd User
Gitsuite* ...`. This is the same "dependencies point down, never up" rule
applied to *reacting to* gitsuite.nvim instead of *being adapted by* it:
an event is something a listener opts into, not a call gitsuite.nvim has
to know exists.

## `setup()` never lets a bad option silently do nothing worse than the default

`gitsuite.config`'s schema (`KNOWN` in `config/init.lua`) validates every
top-level and one-level-nested key before merging: an unknown key or a
wrong-typed value is dropped with a message (collected, not thrown), and
the built-in default underneath still applies. `:checkhealth gitsuite`
surfaces whatever the last `setup()` call rejected — see
[health.md](health.md).

## See also

- [Scope](scope.md) — the same split, from the "what it does" side.
- [Health check](health.md) — where a broken adapter or a rejected option actually shows up.
