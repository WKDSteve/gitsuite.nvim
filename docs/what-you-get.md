# What you get with the defaults

The handful of things worth knowing before reading anything else.

- **One command tree replaces four plugins.** `:Git <scope> <action>`
  covers what vim-fugitive (`:Git blame`), vim-rhubarb (`:Gbrowse`),
  git-conflict.nvim (`:GitConflict*` + `co`/`ct`/`cb`/`c0`/`]x`/`[x`) and
  lazygit.nvim (the float + the `nvr` `O`/`<C-o>` bridge) used to cover
  separately — see [around-it.md](around-it.md) for what's genuinely new
  code versus a thin adapter.

- **Conflict markers are detected the moment a buffer is read**, not only
  after you type `:Git` — `event = { "BufReadPost", "BufNewFile" }` in the
  install spec. `<leader>gb` (full blame) works immediately too; `<leader>lg`
  is bound only with `launchers.lazygit = true` (opt-in).

- **`git conflict *` is a real parser**, not a regex over `<<<<<<<`/
  `=======`/`>>>>>>>`: it understands `diff3`/`zdiff3` styles (the base
  version between "ours" and "theirs"), nested/nested-in-nested conflicts
  via marker length, and takes longer markers (a `conflict-marker-size` set
  in `.gitattributes`) from the markers themselves.

- **`:Git ui lazygit` opens the real `lazygit` binary** in a float, not a
  reimplementation (opt-in: `launchers.lazygit = true`) — and its own `O`/`<C-o>` open a file in the *parent*
  Neovim via `nvr`, not a second nested editor. See
  [docs/lazygit-config.yml](lazygit-config.yml). In `:Git dashboard`, `L` on
  a row opens it in that row's repository.

- **`:Git ui panel` stages without any external tool** — the changed files
  of one repository in sections (conflicts, staged, unstaged, untracked)
  next to a diff preview of the file under the cursor; `s`/`u`/`x` stage,
  unstage and discard a file, a whole section (on its header) or a Visual
  selection, `<CR>` opens the file; `c` commits, `p`/`P`/`f` pull, push
  and fetch, and a merge or rebase that stopped is shown and continued or
  aborted with `m`. Every git call is asynchronous
  (`lib.nvim.git`), so a big repository never freezes the editor. In
  `:Git dashboard`, `c` on a row opens it in that row's repository.

- **`:Git ui log` reads the history without an external tool** — the
  commits of the current branch with graph, refs, author and age, a page at
  a time; a commit unfolds its files, a file opens its diff in diff.nvim, `y`
  copies the sha. `l` in the status panel and `s` in the log switch between
  the two.

- **`:Git browse *` needs no git-hosting plugin** (only
  [open.nvim](https://github.com/WKDSteve/open.nvim), to open the browser) — GitHub, GitLab,
  Codeberg and any self-hosted instance you add to `browse.hosts` are all
  handled by [lib.nvim.git.remote](https://github.com/WKDSteve/lib.nvim/blob/main/lua/lib/nvim/git/README.md)'s
  pure URL grammar, not a per-host API client.

- **Almost everything works with no adapter plugin installed.** diffview and
  neogit each make one narrow slice better (side-by-side view, own UI) but
  nothing requires them; only `:Git hunk *` needs gitsigns (`hunk preview`
  falls back to a diff against HEAD). The rest runs on plain `git`, via
  `lib.nvim.git`, and on `diff.nvim`. See [architecture.md](architecture.md).

- **`:Git plugins log <Tab>` completes your installed plugins** — from
  lazy.nvim's own plugin table, `vim.pack` or plain plugin folders — and shows
  the newest commits of the one you pick, with a preview of the message and the
  changed files. It only reads: one `git log`, never a fetch, and it works in the
  blobless clones lazy.nvim makes. See [commands.md](commands.md#plugins--the-history-of-the-clones-a-plugin-manager-installed).

- **`:Git plugins report` answers "what did that `:Lazy sync` change?"** It
  names the plugins the last update touched — from each clone's own reflog, so
  it still works after a restart — and lists the commits each one brought in,
  with the direction stated: a rollback, a diverged branch or a
  force-pushed-away old state is called that, never "N new commits".
  `--mode=pending` shows instead what the next update would bring, measured
  against the target lazy.nvim itself would check out (a tag range, a pin and a
  branch all compare differently). Reports are kept under `stdpath("state")`.
  Nothing is fetched unless you pass `--fetch`; run `:Lazy check` first for a
  fresh pending view. See
  [commands.md](commands.md#plugins--the-history-of-the-clones-a-plugin-manager-installed).

- **`:Git dashboard` is one of two commands that aren't about the current
  repository.** A git-status panel (branch, ahead/behind, dirty,
  last-commit age) across a whole folder of clones, or a configured set
  of named pages (`dashboard.groups`) you flip between with
  `<C-l>`/`<C-h>` — with push/pull/fetch per row, per marked set, or for
  the whole page, `L` for lazygit in a row's repository (opt-in launcher),
  `<CR>` for its `README.md` or its files; with `dashboard.fetch_on_open` it fetches the page while
  it opens, row by row. See [configuration.md](configuration.md#dashboard) for
  `dashboard.*` and [BINDINGS.md](BINDINGS.md#dashboard-keys-component-local)
  for its own keys.

- **A rejected `setup()` option never breaks the default.** An unknown key
  or a wrong-typed value is dropped with a warning (surfaced through
  `:checkhealth gitsuite`), and the built-in default underneath still
  applies.

## See also

- [Configuration](configuration.md) — every option this list only samples.
- [Quickstart](quickstart.md) — the first commands to actually run.
