# Contributing to gitsuite.nvim

Thank you for your interest! Bugs, ideas and questions are welcome in the
[issue tracker](https://github.com/WKDSteve/gitsuite.nvim/issues); pull
requests very welcome.

## Getting the repository into a session

Clone `lib.nvim`, `diff.nvim` and `ui.nvim` alongside it (all three hard
dependencies), then add all four to the runtime path:

```lua
vim.opt.rtp:prepend("/path/to/lib.nvim")
vim.opt.rtp:prepend("/path/to/diff.nvim")
vim.opt.rtp:prepend("/path/to/ui.nvim")
vim.opt.rtp:prepend("/path/to/gitsuite.nvim")
require("gitsuite").setup({})
```

## Ground rules

- Lua only, idiomatic Neovim Lua. 2-space indentation, `stylua`-formatted.
- **A feature never names an adapter plugin directly.** Everything under
  `features/` goes through `gitsuite.adapter`'s `resolve`/`resolve_first`;
  the moment a feature branches on `if package.loaded["gitsigns"]` outside
  the adapter layer, the registry no longer does its job.
- **Availability is checked via `package.loaded`, never `require`.**
  Checking whether a foreign plugin is loaded must not be what *loads* it
  — see [architecture.md](architecture.md).
- **A dependency never points back up.** An adapted plugin (gitsigns,
  `diff.nvim`, diffview, neogit) must never gain a hook that calls back
  into gitsuite.nvim — that closes a cycle. A sister plugin that wants to
  react to gitsuite.nvim subscribes to its `User` autocmd events
  (`gitsuite.events`) instead; see [architecture.md](architecture.md) for
  the concrete cases this rule has already prevented.
- Every git call goes through `lib.nvim.git`/`lib.nvim.cross.run_argv`
  (argv, never a shell string) — no `vim.fn.system("git " .. ...)`
  anywhere in this codebase.
- Commands are registered through `lib.nvim.bindings.usercmd.composer` —
  one route tree drives dispatch and `<Tab>` completion, and the command table
  of [BINDINGS.md](BINDINGS.md) is generated from it (see
  [commands.md](commands.md)).
- Descriptive commit messages.

## Project layout

| Path | Contains |
| --- | --- |
| `lua/gitsuite/adapter/` | The registry, plus one file per backend: gitsigns, diffview, neogit, lazygit, native — and the plugin sources `features/plugins` reads: lazy, pack, clones |
| `lua/gitsuite/features/` | Every `:Git` scope's implementation, written against the adapter registry |
| `lua/gitsuite/features/plugins/` | `:Git plugins`: `sources` (which clones), `gitfs` (process-free `.git` reader), `runs` (reflog → update runs), `target` + `semver` (lazy's update target), `gitlog` (the one git runner: read-only, plus the explicit `--fetch`), `fetch` (`report --fetch`: confirmation, parallelism, skip rules), `report` + `state` + `markdown` (the report, its store and its text), `breaking` + `summary` (the breaking-change heuristic and the per-plugin digest, both pure; gate: `TESTS/fixtures/breaking/`, `scripts/breaking_eval.lua`), `view` + `text` + `links` (output and untrusted-text handling) |
| `lua/gitsuite/util/` | Helpers shared by features that must not import each other (`repos`, `notify`, `asked`: where a late answer opens) |
| `lua/gitsuite/integrations/` | Soft-dependency bridges (context menu, pickers.nvim) — see [integrations.md](integrations.md) |
| `lua/gitsuite/bindings/` | The `:Git` route tree, keymaps |
| `lua/gitsuite/config/` | Defaults, the `setup()` option schema |
| `lua/gitsuite/events.lua` | Every `User` autocmd event this plugin fires |
| `lua/gitsuite/health.lua` | `:checkhealth gitsuite` |
| `docs/` | Everything the README links to |
| `TESTS/` | The spec suite |

## Adding a `:Git` scope or action

1. Write the feature under `features/<scope>/`, against `gitsuite.adapter`
   if it needs an external backend, or `lib.nvim.git` directly if it
   doesn't.
2. Add its route(s) to `lua/gitsuite/bindings/usrcmds.lua` — this alone
   wires up dispatch and `<Tab>` completion. Then regenerate the command table
   of [BINDINGS.md](BINDINGS.md) (`composer.document()`).
3. Add it to the `features` table in `config/DEFAULTS.lua` if the whole
   scope should be toggleable.
4. Give it a keymap entry in `config/DEFAULTS.lua`'s `keymaps` table, and the
   matching action in `bindings/keymaps.lua`, if a default binding makes sense.
5. Add a spec under `TESTS/gitsuite/`.
6. Update [commands.md](commands.md)/[configuration.md](configuration.md)
   if the change is user-visible beyond the generated
   [BINDINGS.md](BINDINGS.md).

## Adding an adapter

Implement `GitSuite.Adapter` (`name`, `is_available()`, and whatever
action methods the feature family needs) in a new file under
`lua/gitsuite/adapter/`, checked against `package.loaded`, never
`require`d, to resolve availability. Register it (built-ins self-register
on first `resolve()`/`resolve_first()` call) and add it to
`health.lua`'s adapter list.

## Tests

`TESTS/` is a busted-style suite (`describe` / `it`, luassert) run by
[testing.nvim](https://github.com/WKDSteve/testing.nvim), configured in
[`.testing.lua`](../.testing.lua). testing.nvim, lib.nvim, diff.nvim and ui.nvim are
looked up in `$<NAME>_DIR`, `.deps/<name>`, `../<name>`,
`stdpath("data")/lazy/<name>` and `$REPOS_DIR/<name>`, in this order; a missing one stops the run with
exit code 1.

```bash
bash scripts/test.sh                       # every spec under TESTS/
bash scripts/test.sh --file config         # spec files whose name contains "config"
bash scripts/test.sh --json ir.json        # also write the machine-readable result
```

Most specs run against this repository's own real git state (its actual
branch, its actual conflict-free tree) rather than mocked output — see
existing specs under `TESTS/gitsuite/` for the pattern before adding a
mock where a real temp repo would do.

Live checks that a machine can walk through stand as test sheets under
`TESTS/sheets/` (format: testing.nvim's `docs/SHEETS.md`): `TESTS/sheets_spec.lua`
runs each in a child editor as the case `sheet:<id>` and compares its screens with
the snapshots under `TESTS/__snapshots__/sheets/` (a new one is written on the
first local run; review and commit it, CI never writes one). What only a person
can judge is listed by `testing sheets report`.

[GitHub Actions](../.github/workflows/ci.yml)
runs the full suite on Linux, Windows and macOS on every push and PR to
`main`.

## Workflow

1. Fork the repository.
2. Branch as `feature/<name>`.
3. Make the change, add a spec, update the affected pages under `docs/`
   and regenerate [BINDINGS.md](BINDINGS.md) if a route changed.
4. `stylua --check .` and `luacheck lua TESTS` clean.
5. Open a PR with a clear description of what changed and why.
