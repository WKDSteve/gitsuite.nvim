#!/usr/bin/env bash
# large_files_scenarios.sh -- scenario test for scripts/hooks/pre-commit-large-files.sh (run by
# TESTS/gitsuite/large_files_script_spec.lua).
#
#   bash TESTS/scripts/large_files_scenarios.sh
#
# Builds throwaway repos under a temp dir, installs the hook and checks what lands in
# the commit. The interactive prompt is fed from a file via LARGE_FILE_TTY.

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
hook="$(cd "$here/../../scripts/hooks" && pwd)/pre-commit-large-files.sh"
root="$(mktemp -d)"
trap 'rm -rf "$root"' EXIT
fails=0

check() { # check <description> <command...>
  local what="$1"
  shift
  if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi
}
not() { ! "$@"; }
export LARGE_FILE_MB=1
# Nobody to ask unless a case says so: no real terminal, no real Neovim (a run from a
# Neovim terminal would otherwise put dialogs into it).
export LARGE_FILE_TTY=/nonexistent
unset NVIM NVIM_ASK LARGE_FILE_NVIM_ASK LARGE_FILE_ACTION LARGE_FILE_DELETE LARGE_FILE_OK
new_repo() {
  repo="$root/$1"
  mkdir -p "$repo" && cd "$repo" && git init -q && git config user.email t@t && git config user.name t
  printf '#!/usr/bin/env bash
# large-files-hook
exec bash "%s" "$@"
' "$hook" >.git/hooks/pre-commit
  chmod +x .git/hooks/pre-commit
}

big_text() { yes "repeated log line 0123456789" | head -c "${2:-1500000}" >"$1"; }
in_head() { git ls-tree -r --name-only HEAD 2>/dev/null | grep -qxF -- "$1"; }
no_commit() { ! git rev-parse -q --verify HEAD >/dev/null; }

# No terminal: abort, nothing committed.
new_repo plain
big_text "a b.evtx"
git add -A
git commit -qm t </dev/null 2>/dev/null
check "no terminal aborts" no_commit

# LARGE_FILE_ACTION=compress: the zip is committed, the original stays untracked.
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>/dev/null
check "action=compress commits the zip" in_head "a b.evtx.zip"
check "action=compress leaves the original out" not in_head "a b.evtx"
check "action=compress keeps the original on disk" test -f "a b.evtx"

# Interactive: c, then y deletes the originals.
new_repo interactive
mkdir sub && big_text sub/App.evtx && big_text Sys.evtx 1800000
git add -A
printf 'c\ny\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "interactive c commits both zips" in_head sub/App.evtx.zip
check "interactive c commits the second zip" in_head Sys.evtx.zip
check "interactive y deletes the originals" test ! -e sub/App.evtx

# Interactive: N aborts.
new_repo declined
big_text x.log
git add -A
printf 'n\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "interactive N aborts" no_commit

# Partial commit (`git commit <paths>`): compressing is refused.
new_repo partial
echo seed >seed.txt && git add seed.txt && git commit -qm seed
big_text p.log
git add p.log
LARGE_FILE_ACTION=compress git commit -qm p -- p.log </dev/null 2>/dev/null
check "partial commit is refused" not in_head p.log
check "partial commit writes no zip" test ! -e p.log.zip

# --compress outside a commit, with LARGE_FILE_DELETE=1.
new_repo standalone
big_text s.log
git add -A
LARGE_FILE_DELETE=1 bash "$hook" --compress 2>/dev/null
check "--compress stages the zip" test "$(git diff --cached --name-only)" = s.log.zip
check "--compress deletes the original" test ! -e s.log

# Still too large after compressing: asked again.
new_repo incompressible
head -c 1500000 /dev/urandom >r.bin
git add -A
printf 'c\nn\nn\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "still-large zip is asked about again" no_commit

# git config largefiles.action decides without anybody to ask.
new_repo cfg_compress
big_text g.log
git add -A
git config largefiles.action compress
git config largefiles.deleteOriginals true
git commit -qm t </dev/null 2>/dev/null
check "config compress: the zip is committed" in_head g.log.zip
check "config deleteOriginals: the original is gone" test ! -e g.log

new_repo cfg_commit
big_text h.log
git add -A
git config largefiles.action commit
git commit -qm t </dev/null 2>/dev/null
check "config commit: the large file is committed" in_head h.log

new_repo cfg_abort
big_text i.log
git add -A
git config largefiles.action abort
LARGE_FILE_NVIM_ASK=/nonexistent NVIM=x git commit -qm t </dev/null 2>/dev/null
check "config abort: nothing committed, nobody asked" no_commit

new_repo cfg_env_wins
big_text j.log
git add -A
git config largefiles.action abort
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>/dev/null
check "LARGE_FILE_ACTION wins over git config" in_head j.log.zip

# Neovim is asked (no terminal, $NVIM set): a stub nvim-ask answers and logs its arguments.
stub="$root/nvim-ask-stub"
cat >"$stub" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" >>"$STUB_LOG"
case "$*" in
  *"Delete the originals"*) [ -n "$STUB_DELETE" ] && echo "$STUB_DELETE" ;;
  *) [ -n "$STUB_MAIN" ] && echo "$STUB_MAIN" ;;
esac
exit "${STUB_EXIT:-0}"
STUB
export STUB_LOG="$root/stub.log"

new_repo nvim_compress
big_text k.log
git add -A
NVIM=fake LARGE_FILE_NVIM_ASK="$stub" STUB_MAIN="Compress to .zip" STUB_DELETE="Delete originals" \
  git commit -qm t </dev/null 2>/dev/null
check "nvim: Compress commits the zip" in_head k.log.zip
check "nvim: Delete originals deletes them" test ! -e k.log
check "nvim: the question names the file" grep -q "k.log" "$STUB_LOG"
check "nvim: the dialog gets a title" grep -qx -- "--title" "$STUB_LOG"

new_repo nvim_commit
big_text l.log
git add -A
NVIM=fake LARGE_FILE_NVIM_ASK="$stub" STUB_MAIN="Commit anyway" git commit -qm t </dev/null 2>/dev/null
check "nvim: Commit anyway commits the large file" in_head l.log

new_repo nvim_abort
big_text m.log
git add -A
NVIM=fake LARGE_FILE_NVIM_ASK="$stub" STUB_MAIN="Abort" git commit -qm t </dev/null 2>/dev/null
check "nvim: Abort commits nothing" no_commit
NVIM=fake LARGE_FILE_NVIM_ASK="$stub" STUB_EXIT=3 git commit -qm t </dev/null 2>/dev/null
check "nvim: no answer (nvim-ask fails) commits nothing" no_commit

# $NVIM_ASK (what terminal.nvim's native terminals actually set) must be used directly,
# not just the LARGE_FILE_NVIM_ASK test override above.
new_repo nvim_ask_env
big_text n.log
git add -A
NVIM=fake NVIM_ASK="$stub" STUB_MAIN="Compress to .zip" STUB_DELETE="Delete originals" \
  git commit -qm t </dev/null 2>/dev/null
check "\$NVIM_ASK alone (terminal.nvim's own bridge) is used" in_head n.log.zip

# ---- ignore: the file leaves the commit and goes into .gitignore -----------------------------------------------
in_ignore() { git show HEAD:.gitignore 2>/dev/null | grep -qxF -- "$1"; }

new_repo ign_env
big_text ig.log
git add -A
LARGE_FILE_ACTION=ignore git commit -qm t </dev/null 2>/dev/null
check "action=ignore: the file is not committed" not in_head ig.log
check "action=ignore: .gitignore is committed with the entry" in_ignore /ig.log
check "action=ignore: the file stays on disk" test -f ig.log

# The entry is a pattern: glob characters of the name are escaped, so only that file is ignored.
new_repo ign_glob
big_text 'a[1].bin'
echo small >a1.bin
git add -- 'a[1].bin'
LARGE_FILE_ACTION=ignore git commit -qm t </dev/null 2>/dev/null
check "ignore: a name with glob characters is ignored itself" git check-ignore -q --no-index -- 'a[1].bin'
check "ignore: a name with glob characters ignores no other file" not git check-ignore -q --no-index -- a1.bin

# The name is no pattern for git either: only the large file itself leaves the commit.
check "ignore: a file the name matches as a pattern stays in the commit" in_head a1.bin

new_repo ign_glob_tracked
big_text 'b[1].bin'
echo one >b1.bin
git add -- 'b[1].bin' b1.bin && LARGE_FILE_OK=1 git commit -qm base 2>/dev/null
echo more >>'b[1].bin'
echo two >b1.bin
git add -A
LARGE_FILE_ACTION=ignore git commit -qm t </dev/null 2>/dev/null
check "ignore of a tracked file: a file the name matches keeps its change" test "$(git show HEAD:b1.bin)" = two

new_repo zip_glob
big_text c1.bin
git add c1.bin
bash "$hook" --compress 2>/dev/null
git rm -q --cached c1.bin.zip # a whole archive, untracked: unzip takes a name for a pattern too
big_text 'c[1].bin'
echo small >c1.bin
git add -- c1.bin
git --literal-pathspecs add -- 'c[1].bin'
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>/dev/null
check "compress: a file the name matches as a pattern stays in the commit" in_head c1.bin
check "compress: a file the zip's name matches is not added" not in_head c1.bin.zip
check "compress: a name with glob characters is zipped" in_head 'c[1].bin.zip'

new_repo ign_cfg
printf 'build' >.gitignore
big_text ic.log
git add -A
git config largefiles.action ignore
git commit -qm t </dev/null 2>/dev/null
check "config ignore: an existing .gitignore keeps its last line" in_ignore build
check "config ignore: the entry is on a line of its own" in_ignore /ic.log

# Edits of .gitignore that are not staged stay out of the commit.
new_repo ign_open_edit
printf 'build' >.gitignore
git add .gitignore && git commit -qm base
printf 'build\nmine' >.gitignore
big_text io.log
big_text io2.log
git add io.log io2.log
LARGE_FILE_ACTION=ignore git commit -qm t </dev/null 2>/dev/null
check "ignore: an open edit of .gitignore is not committed" \
  test "$(git show HEAD:.gitignore)" = "$(printf 'build\n/io.log\n/io2.log')"
check "ignore: the open edit is still in the file" \
  test "$(cat .gitignore)" = "$(printf 'build\nmine\n/io.log\n/io2.log')"

new_repo ign_untracked_gitignore
echo mine >.gitignore
big_text iu.log
git add iu.log
LARGE_FILE_ACTION=ignore git commit -qm t </dev/null 2>/dev/null
check "ignore: of a .gitignore nobody added only the entry is committed" test "$(git show HEAD:.gitignore)" = /iu.log

new_repo ign_tty
big_text it.log
git add -A
printf 'i\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "interactive i ignores the file" in_ignore /it.log
check "interactive i leaves the file out of the commit" not in_head it.log

# An archive cannot be compressed: c goes back to the question instead of aborting.
new_repo ign_zip
head -c 1500000 /dev/urandom >z.zip
git add -A
printf 'c\ni\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "already packed: c asks again, then i ignores it" in_ignore /z.zip

# Several files: e decides per file.
new_repo each_files
big_text a.log
big_text b.log
git add -A
printf 'e\ni\ny\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "each: the first file is ignored" in_ignore /a.log
check "each: the first file is not committed" not in_head a.log
check "each: the second file is committed anyway" in_head b.log

new_repo each_mixed
big_text a.log
big_text b.log
git add -A
printf 'e\nc\ni\nn\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "each: compress and ignore in one commit (zip)" in_head a.log.zip
check "each: compress and ignore in one commit (ignored)" in_ignore /b.log

new_repo each_abort
big_text a.log
big_text b.log
git add -A
printf 'e\ni\nn\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "each: No for one file aborts the commit" no_commit

# `git commit <paths>`: ignoring would stage a .gitignore the commit does not carry.
new_repo ign_partial
echo seed >seed.txt && git add seed.txt && git commit -qm seed
big_text pp.log
git add pp.log
LARGE_FILE_ACTION=ignore git commit -qm p -- pp.log </dev/null 2>/dev/null
check "partial commit: ignoring is refused" not in_head pp.log
check "partial commit: no .gitignore written" test ! -e .gitignore

# A large file the repository tracks already: ignoring must not delete it from the repository, only keep
# the staged change out of the commit.
new_repo ign_tracked
big_text t.log
git add t.log && LARGE_FILE_OK=1 git commit -qm base t.log
echo more >>t.log
echo x >other.txt
git add t.log other.txt
LARGE_FILE_ACTION=ignore git commit -qm second </dev/null 2>/dev/null
check "ignore of a tracked file: it stays in HEAD" in_head t.log
check "ignore of a tracked file: no .gitignore entry" test ! -e .gitignore
check "ignore of a tracked file: the rest is committed" in_head other.txt
check "ignore of a tracked file: its change is not in the commit" test -z "$(git diff HEAD~1 HEAD --name-only | grep -x t.log)"

# The same for one that is renamed: with the new name taken out alone, the commit deletes the file.
new_repo ign_renamed
big_text old.log
git add old.log && LARGE_FILE_OK=1 git commit -qm base 2>/dev/null
git mv old.log new.log
echo x >other.txt
git add other.txt
LARGE_FILE_ACTION=ignore git commit -qm second </dev/null 2>/dev/null
check "ignore of a renamed file: it stays in HEAD under its old name" in_head old.log
check "ignore of a renamed file: the new name is not committed" not in_head new.log
check "ignore of a renamed file: no .gitignore entry" test ! -e .gitignore
check "ignore of a renamed file: the rest is committed" in_head other.txt
check "ignore of a renamed file: it stays on disk" test -f new.log

new_repo ign_standalone
big_text st.log
git add -A
bash "$hook" --ignore 2>/dev/null
check "--ignore unstages the file" test -z "$(git diff --cached --name-only | grep -x st.log)"
check "--ignore stages the .gitignore" test "$(git diff --cached --name-only)" = .gitignore

# Neovim dialog: no Compress entry for a packed file, the ignore entry works.
new_repo nvim_zip
head -c 1500000 /dev/urandom >n.zip
git add -A
: >"$STUB_LOG"
NVIM=fake LARGE_FILE_NVIM_ASK="$stub" STUB_MAIN="Add to .gitignore" git commit -qm t </dev/null 2>/dev/null
check "nvim: a packed file is not offered for compression" not grep -q "Compress to .zip" "$STUB_LOG"
check "nvim: Add to .gitignore ignores the file" in_ignore /n.zip

new_repo nvim_each
big_text c1.log
big_text c2.log
git add -A
: >"$STUB_LOG"
NVIM=fake LARGE_FILE_NVIM_ASK="$stub" STUB_MAIN="Choose per file" git commit -qm t </dev/null 2>/dev/null
check "nvim: Choose per file asks for the first file" grep -q "c1.log" "$STUB_LOG"
check "nvim: a stub that never decides ends in an abort" no_commit

# ---- compress: never for a file the repository has, nor for one that differs from what is staged ------------
# `tracked <path>`: the index still has the file itself.
tracked() { git --literal-pathspecs ls-files --error-unmatch -- "$1" >/dev/null 2>&1; }
commits() { git rev-list --count HEAD; }

new_repo zip_tracked
big_text t.log
git add t.log && LARGE_FILE_OK=1 git commit -qm base 2>/dev/null
echo more >>t.log
git add t.log
LARGE_FILE_ACTION=compress LARGE_FILE_DELETE=1 git commit -qm t </dev/null 2>"$root/err"
check "compress of a tracked file: nothing committed" test "$(commits)" = 1
check "compress of a tracked file: no zip written" test ! -e t.log.zip
check "compress of a tracked file: it stays tracked" tracked t.log
check "compress of a tracked file: the original is not deleted" test -f t.log
check "compress of a tracked file: the reason is said" grep -q "already in the repository" "$root/err"
LARGE_FILE_DELETE=1 bash "$hook" --compress 2>/dev/null
check "--compress of a tracked file: no zip, still tracked" test ! -e t.log.zip -a -f t.log
printf 'c\nn\n' >"$root/answers"
LARGE_FILE_TTY="$root/answers" git commit -qm t 2>/dev/null
check "interactive c on a tracked file asks again" test "$(commits)" = 1 -a ! -e t.log.zip

# together with a new file: the new one is packed, the tracked one stops the commit
big_text n.log
git add n.log
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>/dev/null
check "compress, tracked and new: nothing committed" test "$(commits)" = 1
check "compress, tracked and new: the tracked one stays tracked" tracked t.log
check "compress, tracked and new: the new one is packed" tracked n.log.zip

new_repo zip_renamed
big_text old.log
git add old.log && LARGE_FILE_OK=1 git commit -qm base 2>/dev/null
git mv old.log new.log
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>/dev/null
check "compress of a renamed file: nothing committed" test "$(commits)" = 1
check "compress of a renamed file: no zip written" test ! -e new.log.zip
check "compress of a renamed file: the rename stays staged" tracked new.log
git config diff.renames false
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>/dev/null
check "compress of a renamed file, diff.renames=false: nothing committed" test "$(commits)" = 1 -a ! -e new.log.zip

new_repo zip_first
big_text 'my big [1].log'
git add -A
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>/dev/null
check "compress, first commit, space and [1]: the zip is committed" in_head 'my big [1].log.zip'
check "compress, first commit, space and [1]: the original is not" not in_head 'my big [1].log'
git rm -q --cached 'my big [1].log.zip' >/dev/null 2>&1
git reset -q HEAD -- . && git add -f -- ':(literal)my big [1].log' && LARGE_FILE_OK=1 git commit -qm base 2>/dev/null
echo more >>'my big [1].log'
git --literal-pathspecs add -- 'my big [1].log'
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>"$root/err"
check "compress of a tracked file with space and [1] is refused" grep -q "already in the repository" "$root/err"
check "compress of a tracked file with space and [1]: it stays tracked" tracked 'my big [1].log'

new_repo zip_differs
big_text 'w [1].log'
git add -A
printf '\nunstaged\n' >>'w [1].log'
LARGE_FILE_ACTION=compress LARGE_FILE_DELETE=1 git commit -qm t </dev/null 2>"$root/err"
check "compress, work tree differs: nothing committed" no_commit
check "compress, work tree differs: no zip written" test ! -e 'w [1].log.zip'
check "compress, work tree differs: the unstaged line survives" grep -qx unstaged 'w [1].log'
check "compress, work tree differs: the reason is said" grep -q "differs from what is staged" "$root/err"

new_repo zip_touched
big_text u.log
git add -A
touch -d '2001-01-01' u.log
LARGE_FILE_ACTION=compress git commit -qm t </dev/null 2>/dev/null
check "compress: a new time stamp alone is no difference" in_head u.log.zip

# ---- run by hand from a subdirectory: git names the files relative to the root ------------------------------
staged() { git diff --cached --name-only; }

new_repo cdup_compress
mkdir 'sub dir' && big_text 'sub dir/s [1].log' && big_text r.log
git add -A
cd 'sub dir'
LARGE_FILE_DELETE=1 bash "$hook" --compress 2>/dev/null
check "--compress from a subdirectory succeeds" test $? = 0
cd "$repo"
check "--compress from a subdirectory stages every zip" test "$(staged)" = "$(printf 'r.log.zip\nsub dir/s [1].log.zip')"
check "--compress from a subdirectory deletes the originals" test ! -e 'sub dir/s [1].log' -a ! -e r.log

new_repo cdup_ignore
mkdir sub && big_text sub/s.log
git add -A
cd sub
bash "$hook" --ignore 2>/dev/null
check "--ignore from a subdirectory succeeds" test $? = 0
cd "$repo"
check "--ignore from a subdirectory: only the .gitignore of the root is staged" test "$(staged)" = .gitignore
check "--ignore from a subdirectory: the entry is relative to the root" grep -qx /sub/s.log .gitignore

mkdir "$root/nowhere" && cd "$root/nowhere"
GIT_CEILING_DIRECTORIES="$root" bash "$hook" --compress 2>"$root/err"
check "--compress outside a repository fails" test $? = 1
check "--compress outside a repository says why" grep -q "not inside the work tree" "$root/err"

# ---- while a merge, pick or rebase is stopped, the commit taken in counts as the repository ------------------
# side_repo <name> <file>: main has base.txt, branch `side` adds the large <file>.
side_repo() {
  new_repo "$1"
  git symbolic-ref HEAD refs/heads/main
  echo base >base.txt && git add base.txt && git commit -qm base 2>/dev/null
  git checkout -q -b side
  big_text "$2"
  git add -- "$2" && LARGE_FILE_OK=1 git commit -qm side 2>/dev/null
  git checkout -q main
}

# refused <prefix>: neither way touches the file of the side branch.
refused() {
  LARGE_FILE_DELETE=1 bash "$hook" --compress 2>"$root/err"
  check "$1: --compress fails" test $? = 1
  check "$1: --compress writes no zip, keeps the file" test ! -e m.log.zip -a -f m.log
  check "$1: the file stays staged" tracked m.log
  check "$1: the reason is said" grep -q "already in the repository" "$root/err"
  bash "$hook" --ignore 2>/dev/null
  check "$1: --ignore fails" test $? = 1
  check "$1: --ignore keeps the file staged, no .gitignore" test "$(staged | grep -cx m.log)" = 1 -a ! -e .gitignore
}

side_repo merge_one m.log
git merge -q --no-ff --no-commit side >/dev/null 2>&1
refused "merge"
LARGE_FILE_ACTION=compress bash "$hook" 2>/dev/null
check "merge: action=compress aborts, no zip" test $? = 1 -a ! -e m.log.zip

side_repo merge_octopus m.log
git checkout -q -b other main && echo o >o.txt && git add o.txt && git commit -qm other 2>/dev/null
git checkout -q main
git merge -q --no-ff --no-commit other side >/dev/null 2>&1
check "octopus: the file's head is not the first MERGE_HEAD" test "$(head -n1 .git/MERGE_HEAD)" = "$(git rev-parse other)"
refused "octopus"

side_repo merge_worktree m.log
git worktree add -q "$root/linked wt" -b linked main 2>/dev/null
cd "$root/linked wt"
git merge -q --no-ff --no-commit side >/dev/null 2>&1
refused "merge in a linked worktree"

# a tracked file changed by the merge: ignoring must not reset it to HEAD
new_repo merge_tracked
git symbolic-ref HEAD refs/heads/main
big_text m.log && git add m.log && LARGE_FILE_OK=1 git commit -qm base 2>/dev/null
git checkout -q -b side && echo theirs >>m.log && git add m.log && LARGE_FILE_OK=1 git commit -qm side 2>/dev/null
git checkout -q main && git merge -q --no-ff --no-commit side >/dev/null 2>&1
bash "$hook" --ignore 2>/dev/null
check "merge, tracked file: --ignore keeps the merged content staged" test "$(git show :m.log | grep -c 'theirs$')" = 1

# a file the merge does not have is still packed
side_repo merge_new m.log
git merge -q --no-ff --no-commit side >/dev/null 2>&1
big_text mine.log && git add mine.log
bash "$hook" --compress mine.log 2>/dev/null
check "merge: a new file of one's own is still packed" tracked mine.log.zip

# a stopped pick: the picked commit conflicts in base.txt and adds the large file
pick_repo() {
  side_repo "$1" m.log
  git checkout -q side && echo theirs >base.txt && git add base.txt && LARGE_FILE_OK=1 git commit -qm s2 2>/dev/null
  git reset -q --soft HEAD~2 && LARGE_FILE_OK=1 git commit -qm side-squashed 2>/dev/null
  git checkout -q main && echo mine >base.txt && git add base.txt && git commit -qm mine 2>/dev/null
}
pick_repo cherry
git cherry-pick side >/dev/null 2>&1
git add base.txt
refused "cherry-pick"

pick_repo rebasing
git checkout -q side
git rebase main >/dev/null 2>&1
git add base.txt
refused "rebase"

# ---- named paths: only those, resolved from the caller's folder -----------------------------------------------
two_big() {
  new_repo "$1"
  mkdir 'sub dir' && big_text 'sub dir/my file [1].log' && big_text other.log && echo s >small.txt
  git add -A
}

two_big named_compress
git config diff.relative true # the names must still be relative to the root
cd 'sub dir'
LARGE_FILE_DELETE=1 bash "$hook" --compress 'my file [1].log' 2>/dev/null
check "--compress <path> succeeds" test $? = 0
cd "$repo"
check "--compress <path> packs the named file" tracked 'sub dir/my file [1].log.zip'
check "--compress <path> leaves the other one staged" tracked other.log
check "--compress <path> deletes only the named original" test -f other.log -a ! -e 'sub dir/my file [1].log'
check "--compress <path> writes no other zip" test ! -e other.log.zip

two_big named_ignore
cd 'sub dir'
bash "$hook" --ignore '../other.log' 2>/dev/null
check "--ignore <../path> succeeds" test $? = 0
cd "$repo"
check "--ignore <path> ignores the named file only" test "$(cat .gitignore)" = /other.log
check "--ignore <path> keeps the other one staged" tracked 'sub dir/my file [1].log'

two_big named_missing
big_text loose.log
LARGE_FILE_DELETE=1 bash "$hook" --compress other.log loose.log 2>"$root/err"
check "a path that is not staged fails" test $? = 1
check "a path that is not staged is named" grep -q "not staged: loose.log" "$root/err"
check "a path that is not staged: nothing packed or deleted" test ! -e other.log.zip -a -f other.log
bash "$hook" --ignore nothing.log 2>/dev/null
check "--ignore of an unknown path: nothing ignored" test $? = 1 -a ! -e .gitignore
LARGE_FILE_DELETE=1 bash "$hook" --compress small.txt 2>/dev/null
check "a small named file: nothing else is packed" test $? = 0 -a ! -e other.log.zip -a -f other.log

echo
[ "$fails" -eq 0 ] && echo "all passed" || echo "$fails failed"
exit $((fails > 0))
