# Glossary

The words this repository uses, explained as far as they matter here. It is not
a manual: each entry says what the term means in gitsuite.nvim and where to read
more. The commands are listed in [BINDINGS.md](BINDINGS.md).

- [Commands and structure](#commands-and-structure)
- [Panels and dashboard](#panels-and-dashboard)
- [Plugin report](#plugin-report)
- [Git and Neovim](#git-and-neovim)
- [Family libraries](#family-libraries)

## Commands and structure

| Term | Meaning here | More |
| --- | --- | --- |
| **Scope** | The first word after `:Git` (`conflict`, `hunk`, `blame` and so on): one family of actions. Most can be switched off with `features.<scope>`. | [commands.md](commands.md#one-command-tree-one-dispatch-needle) |
| **Adapter** | The thin layer to a foreign tool (gitsigns, diffview, neogit, lazygit). **native** is the one that needs only `git`. | [architecture.md](architecture.md#the-adapter-registry) |
| **Launcher** | Starts a foreign program or plugin (lazygit, neogit). Off until switched on in `launchers`. | [configuration.md](configuration.md#launchers) |
| **`nvr` bridge** | Lets `O` / `<C-o>` inside the lazygit float open a file in the Neovim you came from (needs neovim-remote). | [requirements.md](requirements.md) |
| **Prepared hooks** | Two git hooks installed by `:Git hooks install`: one removes Claude `Co-Authored-By` trailers, one stops at large staged files and asks what to do. A foreign hook is never overwritten. | [commands.md](commands.md#hooks--prepared-git-hooks) |
| **Command line** | `scripts/gitsuite.lua`: status, log, blame and the breaking check as JSON without a running editor. Read only. | [cli.md](cli.md) |

## Panels and dashboard

| Term | Meaning here | More |
| --- | --- | --- |
| **Status panel** | `:Git ui panel`: changed files of one repository in sections with a diff preview; stage, unstage, discard, commit, pull, push, fetch. | [commands.md](commands.md#ui-panel--the-status-panel) |
| **Log panel** | `:Git ui log`: the commits of the current branch with graph, refs and age. It never changes the repository. | [commands.md](commands.md#ui-log--the-log-panel) |
| **Dashboard** | `:Git dashboard`: the git state of many repositories in one table, with push, pull and fetch. | [commands.md](commands.md#dashboard-a-multi-repo-scope) |
| **Page** (group) | A named set of repositories in the dashboard (`dashboard.groups`); `<C-l>` / `<C-h>` switch. | [configuration.md](configuration.md#dashboard) |
| **Marked** | Rows selected with `m`, `<Tab>` or `M` for a batch. `p`, `P`, `f` and the keys starting with `g` then act on these only. | [BINDINGS.md](BINDINGS.md#dashboard-keys-component-local) |
| **Update** / **sync** | `gu`: fetch with prune and fast-forward pull. `gS`: fetch, then pull what is behind or push what is ahead; diverged repositories are left alone. | [BINDINGS.md](BINDINGS.md#dashboard-keys-component-local) |
| **Ahead / behind / diverged** | Commits only here, only on the upstream, or both, as of the last fetch. | [cli.md](cli.md#status) |

## Plugin report

| Term | Meaning here | More |
| --- | --- | --- |
| **Plugin report** | `:Git plugins report`: which installed plugins changed and which commits came with it. It reads the clones and never updates them. | [commands.md](commands.md#plugins--the-history-of-the-clones-a-plugin-manager-installed) |
| **Updated** / **pending** | The two report modes: what the last update changed, or what the next one would bring as of the last fetch. | [commands.md](commands.md#plugins--the-history-of-the-clones-a-plugin-manager-installed) |
| **Run** | Plugin updates close in time, treated as one update; the newest run is reported. | [commands.md](commands.md#plugins--the-history-of-the-clones-a-plugin-manager-installed) |
| **Breaking tiers** | A rating of commit messages: breaking, probably breaking, hint or parser update. A heuristic: no hit does not mean nothing broke. | [Breaking changes](commands.md#breaking-changes-in-the-report) |
| **Rolled back** / **diverged** / **old state gone** | How an update can differ from plain new commits: commits dropped, both sides changed, or the previous commit removed by a force-push. | [Breaking changes](commands.md#breaking-changes-in-the-report) |
| **Seen** | A mark on a commit (`m`, `M`), so a later report shows only what is new as unseen. | [commands.md](commands.md#plugins--the-history-of-the-clones-a-plugin-manager-installed) |
| **Blobless clone** | A clone without the contents of past commits, as lazy.nvim makes them: the preview lists changed files without line counts. | [commands.md](commands.md#plugins--the-history-of-the-clones-a-plugin-manager-installed) |
| **Sync hook** | `plugins.after_sync`: builds the report after `:Lazy sync`. Off by default. | [integrations.md](integrations.md#lazy-sync-hook) |
| **Summarize hook** | Your own function (`plugins.summarize`) that sends one plugin's update to an AI, only on a key press. | [integrations.md](integrations.md#pluginssummarize--an-ai-summary-of-one-plugins-update-optional) |

## Git and Neovim

| Term | Meaning here | More |
| --- | --- | --- |
| **Hunk** | One block of changed lines. Staging and resetting hunks is done by gitsigns; the status panel stages whole files. | [scope.md](scope.md) |
| **Conflict markers** | The `<<<<<<<`, `=======`, `>>>>>>>` lines of an unresolved merge. They are highlighted when a buffer is read; `diff3` / `zdiff3` add the common base. | [scope.md](scope.md) |
| **Blame** | Who last changed each line, for the whole file or the current line. | [BINDINGS.md](BINDINGS.md) |
| **Browse** | Open a file, selection or repository on its web host. Only the address is built; no hosting API is used. | [scope.md](scope.md) |
| **Conventional commits** | Subjects such as `feat(x)!: ...`. The report counts them by type and reads `!` as a breaking marker. | [conventionalcommits.org](https://www.conventionalcommits.org/) |
| **Health check** | `:checkhealth gitsuite`: dependencies, adapters, plugin sources, stored reports and ignored options. | [health.md](health.md) |

## Family libraries

| Term | Meaning here | More |
| --- | --- | --- |
| **lib.nvim** | Shared base of the plugins of this family: command layer, notifications, file writes, progress. | [lib.nvim](https://github.com/WKDSteve/lib.nvim) |
| **ui.nvim** | Draws the dashboard and its dialogs, the status and log panels, the plugin report's menus and viewers and the plugin log picker (`ui.kit`). Required for these. | [ui.nvim](https://github.com/WKDSteve/ui.nvim) |
| **diff.nvim** | Draws every `:Git diff` view. A required dependency. | [diff.nvim](https://github.com/WKDSteve/diff.nvim) |
| **testing.nvim** | Test runner of this family; runs the specs headless. | [testing.nvim](https://github.com/WKDSteve/testing.nvim) |
