# Health check

`:checkhealth gitsuite` runs eight sections of its own, then the composer's route list.

## gitsuite

| Line | Means |
| --- | --- |
| ✅ `lib.nvim detected (:Git command layer available)` | `lib.nvim.bindings.usercmd.composer` resolved — the `:Git` command itself can register |
| ❌ `lib.nvim not found -- :Git will fail to register` | A hard dependency is missing; install `WKDSteve/lib.nvim` |
| ✅ `diff.nvim detected (:Git diff * available)` | `diff.nvim` resolved |
| ❌ `diff.nvim not found -- :Git diff * will fail` | Another hard dependency is missing; install `WKDSteve/diff.nvim` |
| ✅ `ui.nvim detected (:Git dashboard and :Git plugins log available)` | `ui.kit` resolved — the dashboard's dialogs and the log picker can open |
| ❌ `ui.nvim not found -- :Git dashboard and :Git plugins log will fail` | The third hard dependency is missing; install `WKDSteve/ui.nvim` |
| ✅ `git executable on PATH` | `vim.fn.executable("git") == 1` |
| ❌ `git executable not on PATH -- gitsuite.nvim needs it for everything` | Nothing in this plugin works without a real `git` binary |

All three hard-dependency lines are reported as ❌ errors, never ⚠️
warnings — none of them has a fallback (see [requirements.md](requirements.md)).

## gitsuite: adapters

One line per adapter (`gitsigns`, `diffview`, `neogit`, `lazygit`,
`native`):

| Line | Means |
| --- | --- |
| ✅ `<name>: available` | That adapter's backing plugin/binary is present |
| ℹ️ `<name>: not available` | Absent — never a warning or an error. Every family with a native fallback (`native.lua`) keeps working; a family with no fallback (e.g. `ui neogit` without neogit) simply reports "not installed" when actually invoked, not here |

`native` is always ✅ inside a git repository — it needs nothing beyond
`git` itself, already confirmed above.

## gitsuite: optional dependencies

One line per optional plugin (`color_my_ascii`, `insights`, `github_stats`, `filetree`, `fidget`, `sessions`, `pickers`, `terminal`). Absent is `info`, never a warning or an error — the feature it enables is simply unavailable.

| Line | Means |
| --- | --- |
| ✅ `<name> found: <feature>` | The plugin resolved; the feature is on |
| ℹ️ `<name> not installed: <effect>` | The plugin is absent; see the effect named in the line |
| ⚠️ `module 'terminal' found but not terminal.nvim / too old (no run())` | A Lua module `terminal` loads but has no `run()`: another plugin's module of that name, or a terminal.nvim too old for `:Git ui lazygit`. The check asks the same question `:Git ui lazygit` asks, so lazygit opens in gitsuite.nvim's own float; update terminal.nvim or find which plugin ships `terminal` |

`terminal found` means exactly what `:Git ui lazygit` checks at runtime (a module `terminal` with a `run()` function), not merely that `require("terminal")` succeeds.

## gitsuite: plugin sources

What `:Git plugins` reads. A source that is not there is `info`, never an error — `clones` needs nothing.

| Line | Means |
| --- | --- |
| ✅ `lazy: available, N plugins, lazy.nvim 11.x` | lazy.nvim is loaded and its plugin table was readable |
| ⚠️ `lazy.nvim X: gitsuite's adapter was written against 11.x` | lazy.nvim's data layout may have changed; set `plugins.sources = { "clones" }` if `:Git plugins` misbehaves |
| ✅ `pack: available, N plugins` / ℹ️ `pack: not available` | `vim.pack` manages plugins / does not |
| ✅ `clones: available, N plugins` | the plain-folder source found N clones |
| ⚠️ `<source>: available but unreadable: ...` | the source exists but returned an unexpected shape |
| ✅ `plugins source in use: ...` | the source `plugins.sources` resolved to |
| ⚠️ `none of the configured plugins.sources is available: ...` | an explicit `plugins.sources` list names only sources that are absent; use `"auto"` or add `clones` |
| ⚠️ `plugins.roots entry does not exist: ...` | a configured folder is missing |

## gitsuite: plugin reports

What `:Git plugins report` keeps. The check only looks; an unreadable file is moved aside by the next report, not by `:checkhealth`.

| Line | Means |
| --- | --- |
| ✅ `N stored reports, newest <date>` | The report store was read |
| ℹ️ `no report stored yet` | Nothing to read yet — run `:Git plugins report` |
| ⚠️ `the report store cannot be read: ...` | The file is damaged; the next report moves it to `.corrupt` and starts a new one |
| ⚠️ `the report store was written on another machine (...)` | The state folder is synced between hosts; the other store is kept aside (`.foreign-<host>.bak`) and this machine starts its own |
| ⚠️ `the report store was written by a newer gitsuite` | Update gitsuite.nvim, or remove the file |
| ⚠️ `the report store is not a plain file ...` / `could not be opened` / `could not be moved aside` | The file is left as it is and nothing is saved; the advice names the cause (replace it by a regular file, close what holds it, or move it by hand) |
| ⚠️ `N stored report(s) are not usable` | Entries of the wrong shape are ignored |
| ℹ️ `plugins.mode = ..., keep_reports = ..., max_age_days = ...` | The retention settings in effect |
| ℹ️ `fetch: only on report --mode=pending --fetch (...)` | `:Git plugins` never fetches on its own (the dashboard only with `dashboard.fetch_on_open`); the line shows the `--fetch` settings (`fetch_jobs`, `fetch_timeout_ms`, `fetch_confirm`) |
| ✅ `the last --fetch (<date>) fetched N of M clones` | The newest stored report built with `--fetch` fetched every clone it tried |
| ⚠️ `the last --fetch (<date>) failed for N of M clones` | Some fetches timed out, needed credentials or found no remote; the report names each one, and those clones do not count as fetched ("remote state" stays unknown for them). Check the URL / access, or raise `plugins.fetch_timeout_ms` |
| ℹ️ `lazy integration: off (plugins.after_sync)` | The `:Lazy sync` hook is off (default); no listener is registered |
| ✅ `lazy integration: toast (listening on User LazySync)` / `open (...)` | The hook is on and its listener is registered (see [integrations.md](integrations.md#lazy-sync-hook)) |
| ℹ️ `lazy integration: toast, not listening yet (...)` | The hook is configured, but gitsuite's `setup()` has not run yet (lazy-loaded); add `"User LazySync"` to the spec's `event` list: the sync that loads it is then reported as well |

## gitsuite: plugin state

| Line | Means |
| --- | --- |
| ✅ `plugin loaded (vim.g.loaded_gitsuite = 1)` | `:Git` has run at least once, or `setup()` was called directly |
| ℹ️ `plugin guard not set yet (...)` | Normal under `cmd = "Git"` lazy-loading before the first invocation — not a problem |

## gitsuite: setup() options

| Line | Means |
| --- | --- |
| ✅ `No unknown or invalid setup() options` | The last `setup()` call validated cleanly |
| ⚠️ one line per issue | An unknown key or a wrong-typed value was dropped; the built-in default is in effect for that key. See [configuration.md](configuration.md) for what each key actually accepts |

A further section named after the command (`Git: routes`, generated by
`lib.nvim.bindings.usercmd.composer.checkhealth`) follows `setup() options` and
precedes `dashboard`: one line per registered route, ok or an error when the
route's handler cannot be resolved — useful mainly after renaming the command
via `commands.git` (see [configuration.md](configuration.md)).

## gitsuite: dashboard

| Line | Means |
| --- | --- |
| ℹ️ `dashboard.extra_paths is empty (...)` | Nothing configured — the default page's scan is unaffected either way |
| ✅ `dashboard.extra_paths: N configured repositor{y,ies} resolve to real git repositories` | Every configured entry is an actual git repository |
| ⚠️ `dashboard.extra_paths entries that are not git repositories: ...` | One or more entries don't resolve — `:Git dashboard` skips them and reports the same list again when it runs |

Only validates `extra_paths`; `dashboard.groups`' entries are validated
lazily instead (each is either a repository itself or a directory to
scan, so an invalid one has no separate "wrong" state to report here — see
[configuration.md](configuration.md#dashboard)).

## See also

- [Requirements](requirements.md) — what each hard/optional dependency backs.
- [Configuration](configuration.md) — the options the `setup() options` section validates against.
