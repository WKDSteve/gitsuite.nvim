# Cross-platform notes

CI runs the full test suite on `ubuntu-latest`, `windows-latest` and
`macos-latest` on every push (see
[.github/workflows/ci.yml](../.github/workflows/ci.yml)) — all three are a
gate, not just Linux with the other two as a courtesy.

## Every git call is argv, never a shell string

Both this plugin and `lib.nvim.git`/`lib.nvim.cross.run_argv` underneath it
build git invocations as argument arrays (`vim.system(cmd, ...)`), never by
interpolating a command string. This sidesteps the usual cross-platform
shell-quoting divergence (`cmd.exe` vs. POSIX shells) entirely — there is
no shell in the loop to quote for.

## Text vs. bytes

git output that is *messages* (branch names, status codes, blame text) goes
through `lib.nvim`'s text-mode capture, which normalizes `\r\n` → `\n` the
same way on every platform. git output that *is data* — a file's content at
a revision (`:Git browse *` never needs this, but `lib.nvim.git.show` that
other consumers use does) — goes through byte-exact capture instead, so a
CRLF file's line endings and a binary blob's bytes both survive intact
regardless of host.

## `:Git ui lazygit`'s `nvr` bridge

The `O`/`<C-o>` bridge from inside the lazygit float back into the parent
Neovim depends on `nvr` (`pip install neovim-remote`), which is itself
cross-platform (pure Python + a socket connection). The whole way, with the
real `lazygit` (0.62.2) and the real `nvr`, is checked on Windows by a feature
sheet (`TESTS/sheets/lazygit-real.sheet.lua`: the float opens, `O` and `<C-o>`
open the file in the parent Neovim, `q` closes); it runs wherever both programs
are installed and is a reported skip elsewhere. CI has neither, so there the
`jobstart` call is stubbed on all three platforms.

## See also

- [Requirements](requirements.md) — the `nvr` and `lazygit` optional-dependency rows.
- [Health check](health.md) — `git executable on PATH` is checked the same way on every platform.
