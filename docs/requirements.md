# Requirements

| | |
| --- | --- |
| Neovim | **0.11+** — `lib.nvim.git`/`lib.nvim.cross.run_argv` use `vim.system()` unguarded on the paths gitsuite.nvim calls, and `lib.nvim` itself requires 0.11 |
| [lib.nvim](https://github.com/WKDSteve/lib.nvim) | **required** — the `:Git` command layer is built on `usercmd.composer`, and every feature's git calls go through `lib.nvim.git`/`lib.nvim.cross.run_argv` (argv, no shell). `require("gitsuite")` cannot succeed without it; `:checkhealth gitsuite` reports it missing as an error, not a warning |
| [diff.nvim](https://github.com/WKDSteve/diff.nvim) | **required** — `:Git diff *` calls into it directly (as do the `hunk preview` fallback without gitsigns and the diffview fallbacks); there is no fallback |
| [ui.nvim](https://github.com/WKDSteve/ui.nvim) | **required** — `:Git dashboard`'s popup/confirm dialogs, the status and log panels (`:Git ui panel`, `:Git ui log`) and the default picker of `:Git plugins log` are built on its `ui.kit`; there is no fallback (`--out=buffer` needs none). Only loaded when one of them is actually invoked, same as `diff.nvim` for `:Git diff *` |
| `git` on `$PATH` | **required** — every feature shells out to the real `git` binary (via `lib.nvim.git`); there is no bundled or vendored git. `:Git plugins` needs git 2.31+ (it pins config through `GIT_CONFIG_COUNT`, so a hostile clone cannot start a program through `core.fsmonitor`, a gpg program or a mailmap on network storage) and additionally sets `GIT_NO_LAZY_FETCH=1` (git 2.44+) and `-c protocol.allow=never` on every process, so a blobless clone is never filled in behind your back — on older git the second setting alone does the job |

Optional, each detected at runtime and degrading to a clear error or a
narrower feature set rather than a crash:

| | |
| --- | --- |
| [gitsigns.nvim](https://github.com/lewis6991/gitsigns.nvim) | Backs `:Git hunk *` — gitsigns' own hunk engine is never reimplemented (see [architecture.md](architecture.md)). Without it, `stage`, `reset`, `stage-buffer`, `reset-buffer`, `toggle-deleted` and `inline` are unavailable and `preview` falls back to `:Git diff head`; blame and diff do not need it |
| [diffview.nvim](https://github.com/sindrets/diffview.nvim) | Backs `:Git ui diffview open\|close` — without it, those two fall back to `diff.nvim`'s own `split()`/`clear()` |
| [neogit](https://github.com/NeogitOrg/neogit) | Backs `:Git ui neogit` (the staging UI; opt-in: `launchers.neogit = true`) — without it, that one action reports "not installed" |
| `lazygit` executable | Backs `:Git ui lazygit` (a real `lazygit` TUI in a float; opt-in: `launchers.lazygit = true`) — without it, that action reports a clear error, nothing else is affected |
| `nvr` (neovim-remote, `pip install neovim-remote`) | Lets `:Git ui lazygit`'s `O`/`<C-o>` open a file in the *parent* Neovim from inside the float — see [docs/lazygit-config.yml](lazygit-config.yml). Without it, lazygit still opens; those two keys just don't reach back into the editor |
| [terminal.nvim](https://github.com/WKDSteve/terminal.nvim) | Hosts `:Git ui lazygit` (`require("terminal").run(argv, { direct = true })`): its window, job, exit handling and identity, one lazygit terminal per project. `q` only hides it, and the next `:Git ui lazygit` for the same repo shows that lazygit again (still running, a push or rebase in it is not interrupted); one for another repo replaces it (stops it). Its configured backend applies: with the native backend lazygit gets `$NVIM` from Neovim, so the `nvr` bridge (`O`/`<C-o>`) reaches back; a tmux/WezTerm backend opens a pane, which has no `$NVIM` (those backends cannot pass environment variables), so the bridge does not reach back from there, and `q`/`<Esc>` are not mapped (the pane is the multiplexer's). When terminal.nvim does not start lazygit (it reports why), gitsuite.nvim falls back to its own float. The lazygit terminal is started with `session = false`, so terminal.nvim's sessions integration does not save it with a session (terminal.nvim from commit cee511d on). A lazygit an earlier session had saved and the last load did not start (skipped at the prompt, or opened as a plain shell) is dropped by the first save while a lazygit `:Git ui lazygit` started is open (running, shown or hidden, native backend); a save without one (`:Git ui lazygit` not run yet, or lazygit already quit) writes it again. From terminal.nvim commit 1f81ce3 on it stays dropped once such a save has happened; before that commit it is dropped only while that lazygit is open, and a save after it has exited writes it again. A lazygit a restore brought back is a live terminal without `session = false`, so it is saved again until `:Git ui lazygit` replaces it. An older terminal.nvim ignores the option and still saves a running lazygit; one it restores lacks `q`/`<Esc>` and stays open after lazygit exits, and the next `:Git ui lazygit` replaces it. Without terminal.nvim, gitsuite.nvim opens its own float around `jobstart` — same keys (`<Esc>`, and `q` in normal mode), but `q` leaves that lazygit running in a hidden buffer and the next `:Git ui lazygit` opens a new one beside it |
| [open.nvim](https://github.com/WKDSteve/open.nvim) | Backs `:Git browse *` (opening a file/selection/repo on its web host) — without it, `:Git browse *` reports a clear error; every other feature family is unaffected |
| [pickers.nvim](https://github.com/WKDSteve/pickers.nvim) | Gives `:Git branch switch` a real picker (snacks/telescope/fzf-lua, whichever is installed) with preview — without it, the picker is a bare `vim.ui.select` over the branch list |
| [insights.nvim](https://github.com/WKDSteve/insights.nvim) | Backs `:Git conflict list` (repo-wide unresolved-conflict scan in the quickfix list) and `:Git status todos` (TODO/FIXME/... annotations, filtered to the changed files) — without it, those two actions report "not installed"; buffer-local conflict scanning (`has_conflicts()`, `choose()`, `next()`/`prev()`) is unaffected |
| [color_my_ascii.nvim](https://github.com/WKDSteve/color_my_ascii.nvim) | Filters conflict-marker-shaped text inside a fenced code block (a Markdown documentation example) out of the buffer scan — without it, such an example is treated as one more conflict to resolve |
| [filetree.nvim](https://github.com/WKDSteve/filetree.nvim) | Backs `:Git status relink` (fix Markdown/Lua/Python/TS-JS references after a git-detected rename) via its reference engine, and `T` on a dashboard row (show the repository in the tree) — without it, both report that it is not installed |
| [sessions.nvim](https://github.com/WKDSteve/sessions.nvim) | Backs `branch.sessions` (opt-in, default off — see [configuration.md](configuration.md)): saves/loads the window/tab layout around a `:Git branch switch` checkout — without it, that opt-in setting is silently inert |

None of the optional row's absence is reported by `:checkhealth gitsuite` as
a warning — see [health.md](health.md) for exactly what is and isn't
checked, and why.

## See also

- [Installation](installation.md) — a spec per plugin manager.
- [Health check](health.md) — what `:checkhealth gitsuite` reports, line by line.
