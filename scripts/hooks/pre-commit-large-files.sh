#!/usr/bin/env bash
# pre-commit-large-files.sh -- warn about staged files above a size limit and let the
# committer decide, instead of rejecting them.
#
#   Limit:        LARGE_FILE_MB (default 5)
#   Skip prompt:  LARGE_FILE_OK=1 git commit ...   (or git commit --no-verify)
#   Compress:     LARGE_FILE_ACTION=compress git commit ...
#                 bash pre-commit-large-files.sh --compress [<path>...]   (outside a commit)
#   Ignore:       LARGE_FILE_ACTION=ignore git commit ...   (unstage the file and add it
#                 to the .gitignore of the repository root, the commit goes on without it)
#                 bash pre-commit-large-files.sh --ignore [<path>...]     (outside a commit)
#                 Paths are relative to the folder you call from (a folder stands for what is
#                 staged below it); without any, every large staged file is meant. A path that
#                 is not staged is reported and nothing is done.
#   Originals:    LARGE_FILE_DELETE=1 removes a compressed original from disk too
#   Per repo:     git config largefiles.action compress|ignore|commit|abort|ask
#                 git config largefiles.deleteOriginals true|false
#
# Without a decision from the environment or git config the hook asks
# yes / compress / ignore / each / No. "compress" zips every large file next to itself
# (<file>.zip), unstages the original, stages the zip and checks again. "ignore" unstages
# the file and appends it to .gitignore (staged with the commit). "each" asks per file
# (commit / compress / ignore) when several are too large. A file that is already an
# archive (.zip, .gz, ...) is not offered for compression. A file the repository has
# already (changed or renamed), or whose work tree differs from what is staged, is not
# compressed either: the zip would replace it in the repository, or hold another state.
# While a merge, cherry-pick or rebase is stopped, the commit taken in counts as the repository
# too (MERGE_HEAD, CHERRY_PICK_HEAD, REBASE_HEAD): such a file, or one in HEAD, is neither
# compressed nor ignored, the other side's content would be lost from the result.
# Who is asked:
#   * the terminal, when /dev/tty opens (Linux, macOS);
#   * else the Neovim the commit runs under ($NVIM: lazygit in Neovim, a Neovim
#     terminal), as a dialog via lib.nvim's bin/nvim-ask. Git for Windows starts
#     hooks without any /dev/tty, so on Windows this is the only way to be asked;
#   * nobody (GUI, plain Windows terminal): the files are listed and the commit is
#     aborted with the hints above.
#
# Installed per repo by gitsuite (`:GitSuite hooks`) or the nvim config's install.sh, which write a one-line
# .git/hooks/pre-commit that calls this file.

limit_mb="${LARGE_FILE_MB:-5}"
# Bash arithmetic reads "5MB" or "" as 0, and every file would be "large".
case "$limit_mb" in
  '' | *[!0-9]*)
    echo "pre-commit: LARGE_FILE_MB='$limit_mb' is not a whole number, using 5" >&2
    limit_mb=5
    ;;
esac
limit=$((limit_mb * 1024 * 1024))

standalone=0
[ "${1:-}" = "--compress" ] && standalone=1
[ "${1:-}" = "--ignore" ] && standalone=2
# The files named after --compress / --ignore; none means every large staged file.
requested=()
if [ "$standalone" != 0 ]; then
  shift
  [ "${1:-}" = "--" ] && shift
  requested=("$@")
fi

# Every path below comes from git relative to the repository root: work there, also when the script is
# run by hand from a subdirectory (git itself starts hooks at the root). --show-cdup is relative, so no
# Windows path has to be translated; -P keeps a linked subdirectory from leading elsewhere.
outside() {
  echo "pre-commit: not inside the work tree of a git repository" >&2
  exit 1
}
[ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" = true ] || outside

# Named paths are relative to the caller's folder: let git resolve them before leaving it. What comes back is
# relative to the root, like every other path here. Literal: `a[1].bin` is a name, not a pattern.
selected=()
unstaged=()
for arg in "${requested[@]}"; do
  found=0
  while IFS= read -r -d '' path; do
    selected+=("$path")
    found=1
  done < <(git --literal-pathspecs diff --cached --name-only -z --no-relative --diff-filter=ACMRT -- "$arg" 2>/dev/null)
  [ "$found" = 1 ] || unstaged+=("$arg")
done

cd -P "./$(git rev-parse --show-cdup)" || outside

# Files the committer answered "commit anyway" for (per file): not listed again.
accepted=()

# Bytes as "   6.7 MB" (or KB below one MB, where a zip usually ends up).
human() {
  awk -v s="$1" 'BEGIN { if (s < 1048576) printf "%7.1f KB", s / 1024; else printf "%7.1f MB", s / 1048576 }'
}

# in_list <item> <list...>: whether the item is one of the list.
in_list() {
  local item="$1" other
  shift
  for other in "$@"; do [ "$other" = "$item" ] && return 0; done
  return 1
}

# is_archive <path>: the file is compressed already (zipping it again gains nothing).
is_archive() {
  case "$(basename -- "$1")" in
    *.zip | *.gz | *.7z | *.xz | *.zst | *.bz2 | *.rar) return 0 ;;
  esac
  return 1
}

# Whether at least one large file could be compressed.
any_compressible() {
  local f
  for f in "${big_paths[@]}"; do is_archive "$f" || return 0; done
  return 1
}

# Every staged blob that is new in content: added, copied, modified, renamed or
# changed in type (a large file moved to a new path is a rename, not an add).
# --raw gives the staged blob's id; one `git cat-file --batch-check` sizes them
# all, instead of one process per file. Fills big (display lines) and big_paths.
collect_big() {
  local paths=() ids=() meta path size i=0
  big=()
  big_paths=()
  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    case "$meta" in *' R'* | *' C'*) IFS= read -r -d '' path ;; esac # R/C: old path, then new
    set -- $meta
    [ "$1" = ":160000" ] || [ "$2" = "160000" ] && continue # a submodule commit, no blob
    in_list "$path" "${accepted[@]}" && continue
    paths+=("$path")
    ids+=("$4")
  done < <(git diff --cached --raw -z --diff-filter=ACMRT)

  [ ${#ids[@]} -eq 0 ] && return
  while read -r size; do
    if [ "$size" -eq "$size" ] 2>/dev/null && [ "$size" -gt "$limit" ]; then
      big+=("$(human "$size")  ${paths[$i]}")
      big_paths+=("${paths[$i]}")
    fi
    i=$((i + 1))
  done < <(printf '%s\n' "${ids[@]}" | git cat-file --batch-check='%(objectsize)')
}

# The commits besides HEAD whose files the repository has while an operation is stopped: everything being
# merged (MERGE_HEAD has one line per head), picked or replayed. --git-path knows the git dir of a linked
# worktree. REBASE_HEAD can outlive its rebase, so it counts only while one is under way.
collect_other_heads() {
  local file rev
  other_heads=()
  file="$(git rev-parse --git-path MERGE_HEAD)"
  if [ -f "$file" ]; then
    while read -r rev || [ -n "$rev" ]; do
      [ -n "$rev" ] && other_heads+=("$rev")
    done <"$file"
  fi
  git rev-parse -q --verify CHERRY_PICK_HEAD >/dev/null && other_heads+=(CHERRY_PICK_HEAD)
  if [ -d "$(git rev-parse --git-path rebase-merge)" ] || [ -d "$(git rev-parse --git-path rebase-apply)" ]; then
    git rev-parse -q --verify REBASE_HEAD >/dev/null && other_heads+=(REBASE_HEAD)
  fi
}

# Whether HEAD, or a commit being taken in, has the path.
in_repository() {
  local rev
  for rev in HEAD "${other_heads[@]}"; do
    git cat-file -e "$rev:$1" 2>/dev/null && return 0
  done
  return 1
}

# zip if installed, else a bsdtar (Windows ships one as System32/tar.exe; Git Bash's
# own tar is GNU tar, which cannot write zip).
find_archiver() {
  if command -v zip >/dev/null 2>&1; then
    echo zip
    return
  fi
  local win_tar
  if [ -n "${WINDIR:-}" ] && command -v cygpath >/dev/null 2>&1; then
    win_tar="$(cygpath -u "$WINDIR")/System32/tar.exe"
    [ -x "$win_tar" ] && echo "$win_tar" && return
  fi
  command -v bsdtar >/dev/null 2>&1 && echo bsdtar
}

# Zip one file to <file>.zip (the archive holds the bare file name), verify it,
# then unstage the original and stage the zip. Returns 1 when it did nothing.
compress_one() {
  local file="$1" archiver="$2" dir base out
  dir="$(dirname -- "$file")"
  base="$(basename -- "$file")"
  out="$file.zip"
  if is_archive "$file"; then
    echo "  skip: $file is already compressed (ignore it or commit it as it is)" >&2
    return 1
  fi
  # A file the repository has already (at its place, or under the name it was renamed from) is not
  # packed: untracking it below would delete it from the repository.
  if in_repository "$file" || renamed_from "$file" >/dev/null; then
    echo "  skip: $file is already in the repository; ignore it or commit it as it is" >&2
    return 1
  fi
  if [ -e "$out" ]; then
    echo "  skip: $out already exists" >&2
    return 1
  fi
  if [ ! -f "$file" ]; then
    echo "  skip: $file is not in the work tree (only staged)" >&2
    return 1
  fi
  # The zip is packed from the work tree: with unstaged changes it would hold another state than the staged one.
  if ! git --literal-pathspecs diff --quiet --no-ext-diff -- "$file"; then
    echo "  skip: $file differs from what is staged; git add it again first" >&2
    return 1
  fi
  if [ "$archiver" = zip ]; then
    (cd "$dir" && zip -q -9 "$base.zip" "$base")
  else
    "$archiver" -a -c -f "$out" -C "$dir" "$base"
  fi || {
    echo "  fail: could not write $out" >&2
    rm -f -- "$out"
    return 1
  }
  if command -v unzip >/dev/null 2>&1 && ! unzip -tqq "$out" >/dev/null 2>&1; then
    echo "  fail: $out does not test clean, removed" >&2
    rm -f -- "$out"
    return 1
  fi
  # Literal: `a[1].bin` as a pattern also matches a1.bin.
  git --literal-pathspecs rm --cached -q -- "$file" && git --literal-pathspecs add -- "$out" || return 1
  echo "  $(human "$(wc -c <"$out")")  $out" >&2
  return 0
}

# Stage one more line of the root .gitignore, on top of what is staged of it: `git add` would take the
# committer's other edits of the file, not staged on purpose, into the commit.
stage_ignore_entry() {
  local entry="$1" meta mode=100644 blob
  meta="$(git ls-files -s -- ':(top,literal).gitignore')" || return 1
  [ -n "$meta" ] && mode="${meta%% *}"
  if [ -n "$meta" ] && git cat-file blob :.gitignore | grep -qxF -- "$entry"; then return 0; fi
  blob="$(
    {
      if [ -n "$meta" ]; then
        git cat-file blob :.gitignore
        [ "$(git cat-file blob :.gitignore | tail -c1 | wc -l)" -eq 0 ] && [ "$(git cat-file -s :.gitignore)" -gt 0 ] && echo
      fi
      printf '%s\n' "$entry"
    } | git hash-object -w --stdin
  )" || return 1
  git update-index --add --cacheinfo "$mode,$blob,.gitignore"
}

# Prints the old name of a file whose staged change is a rename.
renamed_from() {
  local meta old new
  while IFS= read -r -d '' meta && IFS= read -r -d '' old; do
    case "$meta" in *' R'* | *' C'*) IFS= read -r -d '' new ;; *) continue ;; esac
    case "$meta" in *' R'*) [ "$new" = "$1" ] && printf '%s' "$old" && return 0 ;; esac
  done < <(git diff --cached --raw -z -M --diff-filter=RC) # -M: also with diff.renames=false
  return 1
}

# Take one large file out of the commit and into the .gitignore of the repository root
# (once). The file stays on disk; the .gitignore is staged so the commit carries it.
ignore_one() {
  local file="$1" top ignore entry old
  top="$(git rev-parse --show-toplevel)" || return 1
  ignore="$top/.gitignore"
  # Mid-merge (pick, rebase) neither way below is safe: resetting to HEAD or untracking drops the other side's
  # content from the result.
  if [ ${#other_heads[@]} -gt 0 ] && { in_repository "$file" || renamed_from "$file" >/dev/null; }; then
    echo "  skip: $file is already in the repository (HEAD or the commit being taken in); commit it as it is" >&2
    return 1
  fi
  # A file the repository tracks already would be deleted from it by `git rm --cached` (and an entry in
  # .gitignore does not untrack it anyway): leave only the staged change out of the commit.
  if git cat-file -e "HEAD:$file" 2>/dev/null; then
    git --literal-pathspecs reset -q HEAD -- "$file" || return 1
    echo "  left out: $file (tracked already: its change stays unstaged, nothing ignored)" >&2
    return 0
  fi
  # So is a renamed one: without its new name only the deletion of the old one is left in the commit.
  if old="$(renamed_from "$file")"; then
    git --literal-pathspecs reset -q HEAD -- "$old" "$file" || return 1
    echo "  left out: $file (renamed from $old, tracked already: the rename stays unstaged, nothing ignored)" >&2
    return 0
  fi
  git --literal-pathspecs rm --cached -q -- "$file" || return 1
  # The entry is a pattern: escape what git would read as one (glob characters, a backslash, a trailing
  # space), or `a[1].bin` ignores a1.bin instead of itself. A leading # or ! is harmless after the slash.
  entry="/$(printf '%s' "$file" | sed -e 's/[][\*?]/\\&/g' -e 's/ $/\\ /')"
  if ! { [ -f "$ignore" ] && grep -qxF -- "$entry" "$ignore"; }; then
    # a file that does not end in a newline must not swallow the entry
    if [ -s "$ignore" ] && [ "$(tail -c1 "$ignore" | wc -l)" -eq 0 ]; then printf '\n' >>"$ignore"; fi
    printf '%s\n' "$entry" >>"$ignore"
  fi
  stage_ignore_entry "$entry" || return 1
  echo "  ignored: $file" >&2
}

# `git commit <paths>` commits from a temporary index: a change staged there (a zip, a .gitignore)
# would land in the commit while the real index keeps the original staged. Returns 1 for that case.
refuse_partial() {
  case "${GIT_INDEX_FILE:-}" in
    *next-index*)
      echo "pre-commit: cannot $1 during 'git commit <paths>'." >&2
      echo "  Run: bash \"$0\" $2   then commit again." >&2
      return 0
      ;;
  esac
  return 1
}

# Ignore the given large files.
ignore_all() {
  local f rc=0
  refuse_partial ignore "--ignore" && return 1
  echo "pre-commit: ignoring:" >&2
  for f in "$@"; do ignore_one "$f" || rc=1; done
  return "$rc"
}

# Compress the given large staged files (default all). $1 = delete originals (1), keep them (0) or ask.
compress_all() {
  local delete="$1" archiver f done_files=()
  shift
  [ $# -eq 0 ] && set -- "${big_paths[@]}"
  refuse_partial compress "--compress" && return 1
  archiver="$(find_archiver)"
  if [ -z "$archiver" ]; then
    echo "pre-commit: no zip or bsdtar found, cannot compress." >&2
    return 1
  fi
  echo "pre-commit: compressing:" >&2
  for f in "$@"; do
    compress_one "$f" "$archiver" && done_files+=("$f")
  done
  [ ${#done_files[@]} -eq 0 ] && return 1

  [ "$delete" = ask ] && delete="$(ask_delete)"
  if [ "$delete" = 1 ]; then
    rm -f -- "${done_files[@]}"
    echo "pre-commit: originals deleted." >&2
  else
    echo "pre-commit: originals kept on disk, now untracked (do not 'git add' them again):" >&2
    printf '  %s\n' "${done_files[@]}" >&2
  fi
  return 0
}

# After compressing, check again: a zip that is still above the limit is listed
# and asked about like any other file.
recheck() {
  collect_big
  [ ${#big[@]} -eq 0 ] && return 0
  echo "pre-commit: still above ${limit_mb} MB after compressing (too large packed, or not packed):" >&2
  printf '  %s\n' "${big[@]}" >&2
  return 1
}

collect_other_heads
collect_big

if [ "$standalone" != 0 ]; then
  if [ ${#unstaged[@]} -gt 0 ]; then
    printf 'pre-commit: not staged: %s\n' "${unstaged[@]}" >&2
    echo "pre-commit: nothing done." >&2
    exit 1
  fi
  if [ ${#requested[@]} -gt 0 ]; then
    targets=()
    for f in "${selected[@]}"; do
      if ! in_list "$f" "${big_paths[@]}"; then
        echo "  not above ${limit_mb} MB, left alone: $f" >&2
      elif ! in_list "$f" "${targets[@]}"; then
        targets+=("$f")
      fi
    done
  else
    targets=("${big_paths[@]}")
  fi
  [ ${#targets[@]} -eq 0 ] && echo "nothing staged above ${limit_mb} MB" >&2 && exit 0
  if [ "$standalone" = 2 ]; then
    ignore_all "${targets[@]}"
  else
    compress_all "${LARGE_FILE_DELETE:-0}" "${targets[@]}"
  fi
  exit $?
fi

[ ${#big[@]} -eq 0 ] && exit 0

echo "pre-commit: ${#big[@]} staged file(s) larger than ${limit_mb} MB:" >&2
printf '  %s\n' "${big[@]}" >&2

[ "${LARGE_FILE_OK:-}" = "1" ] && exit 0

# The decision without asking: LARGE_FILE_ACTION, else `git config largefiles.action`
# (per repo: compress | ignore | commit | abort | ask). Originals: LARGE_FILE_DELETE, else
# `git config --type=bool largefiles.deleteOriginals`, else asked (kept when nobody can be asked).
action="${LARGE_FILE_ACTION:-$(git config --get largefiles.action 2>/dev/null)}"
delete="${LARGE_FILE_DELETE:-}"
if [ -z "$delete" ]; then
  case "$(git config --type=bool --get largefiles.deleteOriginals 2>/dev/null)" in
    true) delete=1 ;;
    false) delete=0 ;;
    *) delete=ask ;;
  esac
fi

# Who answers a question: the terminal when /dev/tty opens (Linux, macOS), else the Neovim the
# commit runs under ($NVIM: lazygit or a Neovim terminal) via lib.nvim's nvim-ask. Git for Windows
# starts hooks without any /dev/tty, so there only Neovim can be asked.
# LARGE_FILE_TTY lets a test feed terminal answers from a file, LARGE_FILE_NVIM_ASK overrides the
# script for a test. In real use terminal.nvim's native terminals already hand it over as $NVIM_ASK.
channel=""
tty="${LARGE_FILE_TTY:-/dev/tty}"
if [ -r "$tty" ] && { exec 3<"$tty"; } 2>/dev/null; then
  channel=tty
elif [ -n "${NVIM:-}" ]; then
  nvim_ask="${LARGE_FILE_NVIM_ASK:-${NVIM_ASK:-$(command -v nvim-ask 2>/dev/null)}}"
  if [ -z "$nvim_ask" ]; then
    nvim_ask="$(nvim --clean --headless --server "$NVIM" --remote-expr \
      "luaeval('require(\"lib.nvim.terminal.ask\").script()')" 2>/dev/null)"
  fi
  [ -n "$nvim_ask" ] && [ -f "$nvim_ask" ] && channel=nvim
fi

# Ask through $channel. ask_nvim <question> <choice>... prints the choice; non-zero = no answer.
ask_nvim() {
  bash "$nvim_ask" --title " pre-commit " --timeout "${LARGE_FILE_ASK_TIMEOUT:-300}" "$@"
}

# Prints y (commit anyway), c (compress), i (ignore), e (decide per file) or n (abort). Compress is
# offered only when a large file is not an archive already, "each" only for several files.
ask_main() {
  local answer prompt="Commit anyway? [y]es" choices=()
  any_compressible && prompt="$prompt / [c]ompress to .zip"
  prompt="$prompt / [i]gnore (.gitignore)"
  [ ${#big_paths[@]} -gt 1 ] && prompt="$prompt / [e]ach file"
  if [ "$channel" = tty ]; then
    printf '%s / [N]o ' "$prompt" >&2
    read -r answer <&3
    case "$answer" in
      y | Y | yes | j | J | ja) echo y ;;
      c | C | compress | k | K) any_compressible && echo c || echo "?" ;;
      i | I | ignore) echo i ;;
      e | E | each) [ ${#big_paths[@]} -gt 1 ] && echo e || echo "?" ;;
      *) echo n ;;
    esac
    return
  fi
  any_compressible && choices+=("Compress to .zip")
  choices+=("Add to .gitignore")
  [ ${#big_paths[@]} -gt 1 ] && choices+=("Choose per file")
  choices+=("Commit anyway" "Abort")
  answer="$(ask_nvim "$(printf '%s staged file(s) larger than %s MB:\n%s' \
    "${#big[@]}" "$limit_mb" "$(printf '%s\n' "${big[@]}" | head -n 8)")" \
    "${choices[@]}")"
  case "$answer" in
    "Commit anyway") echo y ;;
    "Compress to .zip") echo c ;;
    "Add to .gitignore") echo i ;;
    "Choose per file") echo e ;;
    *) echo n ;;
  esac
}

# Prints y (commit this file anyway), c (compress), i (ignore) or n (abort all) for one file.
ask_file() {
  local file="$1" answer choices=()
  if [ "$channel" = tty ]; then
    if is_archive "$file"; then
      printf '%s: [y]es commit / [i]gnore / [N]o (abort) ' "$file" >&2
    else
      printf '%s: [y]es commit / [c]ompress / [i]gnore / [N]o (abort) ' "$file" >&2
    fi
    read -r answer <&3
    case "$answer" in
      y | Y | yes | j | J | ja) echo y ;;
      c | C | compress | k | K) is_archive "$file" && echo "?" || echo c ;;
      i | I | ignore) echo i ;;
      *) echo n ;;
    esac
    return
  fi
  is_archive "$file" || choices+=("Compress to .zip")
  choices+=("Add to .gitignore" "Commit anyway" "Abort")
  answer="$(ask_nvim "$(printf 'Large file:\n%s' "$file")" "${choices[@]}")"
  case "$answer" in
    "Commit anyway") echo y ;;
    "Compress to .zip") echo c ;;
    "Add to .gitignore") echo i ;;
    *) echo n ;;
  esac
}

# Decide per large file. Returns 1 when the committer aborts or an action fails; the files answered
# "commit anyway" go into $accepted so the check afterwards does not list them again.
decide_each() {
  local f answer to_zip=() to_ignore=()
  for f in "${big_paths[@]}"; do
    answer="$(ask_file "$f")"
    case "$answer" in
      y) accepted+=("$f") ;;
      c) to_zip+=("$f") ;;
      i) to_ignore+=("$f") ;;
      *) return 1 ;;
    esac
  done
  if [ ${#to_ignore[@]} -gt 0 ]; then ignore_all "${to_ignore[@]}" || return 1; fi
  if [ ${#to_zip[@]} -gt 0 ]; then compress_all "$delete" "${to_zip[@]}" || return 1; fi
  return 0
}

# Prints 1 (delete the compressed originals) or 0 (keep them).
ask_delete() {
  local answer
  if [ "$channel" = tty ]; then
    printf 'Delete the originals from disk (the .zip holds them)? [y/N] ' >&2
    read -r answer <&3
    case "$answer" in y | Y | yes | j | J | ja) echo 1 ;; *) echo 0 ;; esac
  elif [ "$channel" = nvim ]; then
    answer="$(ask_nvim "Delete the originals from disk? The .zip holds them." "Keep originals" "Delete originals")"
    [ "$answer" = "Delete originals" ] && echo 1 || echo 0
  else
    echo 0
  fi
}

finish() {
  [ "$channel" = tty ] && exec 3<&-
  exit "$1"
}

case "$action" in
  commit) finish 0 ;;
  abort)
    echo "pre-commit: aborted (git config largefiles.action = abort)." >&2
    finish 1
    ;;
  compress)
    compress_all "$delete" || finish 1
    recheck && finish 0
    echo "pre-commit: aborted. Commit anyway with LARGE_FILE_OK=1 git commit ..." >&2
    finish 1
    ;;
  ignore)
    ignore_all "${big_paths[@]}" || finish 1
    finish 0
    ;;
esac

if [ -n "$channel" ]; then
  # A dialog that answers the same thing over and over (a stub, a stuck key) must not loop for ever.
  rounds=0
  while [ $((rounds += 1)) -le 20 ]; do
    case "$(ask_main)" in
      y) finish 0 ;;
      c)
        if compress_all "$delete"; then
          recheck && finish 0
        fi
        # nothing could be compressed (all archives, a failed zip): back to the question
        continue
        ;;
      i)
        ignore_all "${big_paths[@]}" || break
        finish 0
        ;;
      e)
        decide_each || break
        recheck && finish 0
        continue
        ;;
      \?) continue ;;
    esac
    break
  done
  echo "pre-commit: aborted, nothing committed." >&2
  finish 1
fi

echo "pre-commit: nobody to ask (no terminal, no Neovim). Either" >&2
echo "  compress them: LARGE_FILE_ACTION=compress git commit ...   (or: bash \"$0\" --compress)" >&2
echo "  leave them out and ignore them: LARGE_FILE_ACTION=ignore git commit ...   (or: bash \"$0\" --ignore)" >&2
echo "  for this repo for good: git config largefiles.action compress" >&2
echo "  or commit anyway: LARGE_FILE_OK=1 git commit ..." >&2
finish 1
