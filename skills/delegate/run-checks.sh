#!/bin/bash
#
# run-checks.sh — check runner for delegated build tasks.
# Design: docs/delegation/build-tasks.md §5 (check runner, diff-hash binding).
#
# Usage:
#   run-checks.sh <task dir> <worktree>   run the checks of <task dir>/task.md
#   run-checks.sh --git-rows <task dir> <worktree>
#                                         after a commit that changed nothing: run only the rows that read git
#   run-checks.sh --hash <worktree>       print `diff <hash12>` for the current tree
#   run-checks.sh --lint <task dir>       lint the Check column of <task dir>/task.md
#
# Reads the Check column of the `## Done means` table in task.md. Runs every
# command row with `bash -c` in the worktree (pass = exit 0); a `verifier:` row
# is not run. Writes <task dir>/checks.md and prints one line:
#   checks: <passed>/<command rows> pass, <v> verifier @ diff <hash12>
# Exit 0 all command rows passed, 1 any failed (or the tree changed during the
# checks), 2 usage, parse or git error.
#
# --git-rows runs only the command rows whose command contains `git ` (the
# dedupe still applies); every other row keeps its Result and Exit from
# <task dir>/checks.md. Exit 2, nothing run, when checks.md is missing, its
# `@ diff <h>` is not the current hash, or a row differs: run the full checks.
# The line ends ` (git rows only)`; passes kept from the earlier run count.
#
# --lint prints `fail:` and `warn:` lines on stdout (all problems, not the first
# only) and runs nothing. Rules: R1 two rows with the same command (warn); R2 a
# command that rewrites the tree (--fix, --write, -w with a formatter, pnpm
# install without --frozen-lockfile); R3 prose mixed into a command (a stray
# backtick, or verifier: inside it); R4 an inline script (node -e, python -c,
# a heredoc ...); R5 an empty Done means or Check cell, or no readable table.
# Exit 0 clean or warnings only, 2 any fail or usage error.
#
# Shape: table_rows, parse_checks, lint_checks, kept_rows, summary_line, escape_cell (pure) -> diff_hash,
# load_kept, run_rows, write_checks (impure). Sourcing this file only defines the functions; main
# runs only when executed, so test-run-checks.sh can drive the pure parts.

set -u

# ---- pure (stdin = task.md, or args) --------------------------------------------

# Read the `## Done means` table of task.md (stdin) and print one line per data
# row, `row<TAB>label<TAB>check`, or `err<TAB>message` for a table that cannot
# be read (no table, no Check column, no rows), then stop. The Check column and
# the `Done means` label column are found by header name (case-insensitive;
# label falls back to column 1). `\|` in a cell is a literal `|`; surrounding
# backticks of the Check cell are stripped. Cells are not validated here:
# parse_checks and lint_checks each decide what an empty cell means.
table_rows() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function fail(msg) { print "err\t" msg; failed = 1; exit }
    # Split a table row into cell[1..n]; returns n. \| stays a literal |.
    function cells(line,   n, i, s) {
      s = trim(line)
      gsub(/\\[|]/, "\001", s)
      sub(/^\|/, "", s); sub(/\|$/, "", s)
      n = split(s, cell, "|")
      for (i = 1; i <= n; i++) {
        gsub("\001", "|", cell[i])
        gsub("\t", " ", cell[i])   # a tab would split the label<TAB>check output line
        cell[i] = trim(cell[i])
      }
      return n
    }
    /^## / { in_sec = ($0 ~ /^## Done means[ \t]*$/); next }
    !in_sec { next }
    !/^[ \t]*\|/ { if (header_seen) in_sec = 0; next }  # only the first table counts
    /^[ \t]*\|[-| :]*$/ { next }                    # |---|---| separator
    !header_seen {
      header_seen = 1
      n = cells($0); check_col = 0; label_col = 1
      for (i = 1; i <= n; i++) {
        h = tolower(cell[i])
        if (h == "check") check_col = i
        if (h == "done means") label_col = i
      }
      if (!check_col) fail("task.md: the Done means table has no Check column")
      next
    }
    {
      cells($0)
      label = cell[label_col]; check = cell[check_col]
      if (check ~ /^`.*`$/) check = substr(check, 2, length(check) - 2)
      check = trim(check)
      rows++
      print "row\t" label "\t" check
    }
    END {
      if (failed) exit
      if (!header_seen) fail("task.md: no table under ## Done means")
      if (!rows) fail("task.md: the Done means table has no rows")
    }'
}

# Print one `label<TAB>check` line per data row of the `## Done means` table
# (see table_rows).
# Exit 2 with a message on stderr when there is no table, no Check column, no
# rows, or an empty Check or Done means cell: a build task must have checks.
parse_checks() {
  table_rows | awk -F'\t' '
    function fail(msg) { print "run-checks: " msg > "/dev/stderr"; failed = 1; exit 2 }
    $1 == "err" { fail($2) }
    {
      label = $2; check = $3
      if (check == "") fail("task.md: empty Check cell in row \"" label "\"")
      # An empty label would let read (tab is IFS whitespace) shift the command
      # into the label field: reject it here.
      if (label == "") fail("task.md: empty Done means cell in a row with Check \"" check "\"")
      out[++rows] = label "\t" check
    }
    END {
      if (failed) exit 2
      for (i = 1; i <= rows; i++) print out[i]
    }'
}

# Lint the Check column of the `## Done means` table (stdin = task.md): print
# every problem, not the first only; rows are numbered 1.. in table order.
#   fail: row <n> "<label>": <what is wrong and how to fix>   (R2-R5)
#   warn: rows <a>, <b>: same command "<cmd>" (runs once)     (R1)
# A table that cannot be read is one `fail: <message>` line. A `verifier:` row
# is never run, so only its empty cells are checked. Exit 2 on any fail, else 0.
lint_checks() {
  table_rows | awk -F'\t' '
    function bad(msg) { printf "fail: row %d \"%s\": %s\n", n, label, msg; nfail++ }
    function mutating(why) {
      bad("tree-mutating command (" why "): it rewrites files while the checks run; use the read-only form, e.g. " hint)
    }
    $1 == "err" { printf "fail: %s\n", $2; nfail++; exit }
    {
      n++; label = $2; check = $3
      if (label == "") bad("empty Done means cell: name what the row proves")
      if (check == "") { bad("empty Check cell: write the command, or verifier: and what to observe"); next }
      if (check ~ /^verifier:/) next
      cmd[n] = check
      # R2 tree-mutating
      if (check ~ /(^|[^A-Za-z0-9_-])--fix([^A-Za-z0-9_-]|$)/) { hint = "eslint without --fix"; mutating("--fix") }
      if (check ~ /(^|[^A-Za-z0-9_-])--write([^A-Za-z0-9_-]|$)/) { hint = "prettier --check"; mutating("--write") }
      if (check ~ /(^|[ \t])-w([ \t]|$)/ && check ~ /(prettier|gofmt|goimports)/) { hint = "gofmt -l"; mutating("-w with a formatter") }
      if (check ~ /pnpm[ \t]+install/ && check !~ /--frozen-lockfile/)
        bad("tree-mutating command (pnpm install without --frozen-lockfile): it can rewrite pnpm-lock.yaml; add --frozen-lockfile")
      # R3 prose mixed into a command
      if (index(check, "`") || tolower(check) ~ /verifier:/)
        bad("prose mixed into a command: bash would run the prose; make the cell one command, or a verifier: row")
      # R4 inline script
      if (check ~ /(^|[^A-Za-z0-9_.-])(node[ \t]+(-e|--eval)|python3?[ \t]+-c|perl[ \t]+-e|ruby[ \t]+-e)([^A-Za-z0-9_-]|$)/ || index(check, "<<"))
        bad("inline script in the command: untested code inside markdown; move it into a script file, or make the row a verifier:")
    }
    END {
      # R1 duplicate commands: one warn per command, in first-seen order
      for (i = 1; i <= n; i++) {
        if (cmd[i] == "") continue
        if (!(cmd[i] in count)) order[++k] = cmd[i]
        count[cmd[i]]++
        rowlist[cmd[i]] = (cmd[i] in rowlist ? rowlist[cmd[i]] ", " : "") i
      }
      for (j = 1; j <= k; j++)
        if (count[order[j]] > 1) printf "warn: rows %s: same command \"%s\" (runs once)\n", rowlist[order[j]], order[j]
      exit (nfail ? 2 : 0)
    }'
}

# Read a checks.md (stdin) and print `hash<TAB><hash12>` (its header), then one
# `row<TAB>check<TAB>result<TAB>exit` line per row of its table, in order. `\|`
# in a cell is a literal `|`, backticks of the check are stripped.
kept_rows() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^# Checks/ && !hashed { if (match($0, /@ diff [0-9a-f]+/)) print "hash\t" substr($0, RSTART + 7, RLENGTH - 7); hashed = 1; next }
    done { next }
    /^\|[-| :]*$/ { in_table = 1; next }
    !in_table { next }
    !/^\|/ { done = 1; next }
    {
      s = $0; gsub(/\\[|]/, "\001", s); sub(/^\|/, "", s); sub(/\|$/, "", s)
      n = split(s, c, "|")
      for (i = 1; i <= n; i++) { gsub("\001", "|", c[i]); c[i] = trim(c[i]) }
      if (c[2] ~ /^`.*`$/) c[2] = substr(c[2], 2, length(c[2]) - 2)
      print "row\t" c[2] "\t" c[3] "\t" c[4]
    }'
}

# Print the one-line result.
# Args: <passed> <command rows> <verifier rows> <hash12> [yes = changed during checks] [yes = git rows only]
summary_line() {
  local passed="$1" total="$2" verifiers="$3" hash="$4" changed="${5:-}" gitonly="${6:-}"
  local line="checks: $passed/$total pass, $verifiers verifier @ diff $hash"
  [ "$changed" = yes ] && line="$line (changed during checks)"
  [ "$gitonly" = yes ] && line="$line (git rows only)"
  printf '%s\n' "$line"
}

# Print a value made safe for a markdown table cell (| escaped).
# Args: <text>
escape_cell() {
  printf '%s\n' "$1" | sed 's/|/\\|/g'
}

# ---- impure ----------------------------------------------------------------------

# Print the 12-char hash of the worktree's change against its merge-base with
# origin/main: the base commit id (a rebase onto a newer main changes the hash),
# `git diff --binary <base>` (tracked changes, committed or not), and path and
# content hash of each untracked, non-ignored file. Committing a change keeps
# the hash: the base does not move. Exit 2 when there is no merge-base.
# Args: <worktree>
diff_hash() {
  local wt="$1" base f sum hash
  base="$(git -C "$wt" merge-base HEAD origin/main 2>/dev/null)" \
    || { echo "run-checks: no merge-base of HEAD and origin/main in $wt" >&2; return 2; }
  hash="$( set -o pipefail
    { printf 'base %s\n' "$base" &&
      git -C "$wt" diff --binary --no-ext-diff --no-textconv --no-color "$base" &&
      git -C "$wt" ls-files --others --exclude-standard -z | LC_ALL=C sort -z |
        while IFS= read -r -d '' f; do
          # A dir (nested repo) or an unreadable file must fail, not hash as empty.
          [ -f "$wt/$f" ] && [ -r "$wt/$f" ] && sum="$(shasum < "$wt/$f")" && [ -n "$sum" ] \
            || { echo "run-checks: cannot hash untracked $f in $wt (unreadable, or a nested repo)" >&2; exit 1; }
          printf 'untracked %s %s\n' "$f" "${sum%% *}"
        done
    } | shasum | cut -c1-12
  )" || { echo "run-checks: cannot hash the diff in $wt" >&2; return 2; }
  printf '%s\n' "$hash"
}

# Load <task dir>/checks.md for --git-rows: K_HASH (its header hash) and
# K_CHECK/K_RESULT/K_EXIT, one entry per table row, K_N rows. Returns 2 with a
# message when checks.md is missing or unreadable as a table.
# Args: <checks.md path>
load_kept() {
  local file="$1" kind check result code
  K_HASH=""; K_N=0; K_CHECK=(); K_RESULT=(); K_EXIT=()
  [ -f "$file" ] || { echo "run-checks: no checks.md in $(dirname "$file"): run the full checks" >&2; return 2; }
  while IFS="$(printf '\t')" read -r kind check result code; do
    if [ "$kind" = hash ]; then K_HASH="$check"; continue; fi
    K_N=$((K_N + 1)); K_CHECK[K_N]="$check"; K_RESULT[K_N]="$result"; K_EXIT[K_N]="$code"
  done < <(kept_rows < "$file")
  grep -q '^# Checks.*changed during checks' "$file" && { echo "run-checks: $file is from a run that changed during checks: run the full checks" >&2; return 2; }
  [ -n "$K_HASH" ] || { echo "run-checks: no diff hash in $file: run the full checks" >&2; return 2; }
}

# Run each parsed row; fills R_RESULT/R_EXIT (one entry per row) and counts.
# Output of row i goes to $RUN_TMP/out.<i>. A row whose command equals an
# earlier row's reuses that row's result and output instead of running again
# (counted and listed like any row). Returns 2 on a row without a
# command: `bash -c ""` exits 0, so it must never be run as a pass.
# With GIT_ONLY=yes (load_kept done, rows matched) a command row that does not
# read git keeps K_RESULT/K_EXIT of its row instead of running.
# Args: <worktree> <parsed rows file>
run_rows() {
  local wt="$1" rows="$2" label check rc i=0 j first
  N_PASS=0; N_CMD=0; N_VERIFIER=0; R_RESULT=(); R_EXIT=(); R_LABEL=(); R_CHECK=()
  while IFS="$(printf '\t')" read -r label check; do
    i=$((i + 1))
    R_LABEL[i]="$label"; R_CHECK[i]="$check"
    [ -n "$check" ] || { echo "run-checks: row $i (\"$label\") has no command" >&2; return 2; }
    case "$check" in
      verifier:*) R_RESULT[i]=verifier; R_EXIT[i]=""; N_VERIFIER=$((N_VERIFIER + 1)); continue ;;
    esac
    N_CMD=$((N_CMD + 1))
    # ponytail: the substring `git ` marks a row that reads git history. Ceiling: a
    # command that reads git history inside a script (bash run-tests.sh) keeps its
    # old result. Upgrade path: an explicit per-row marker.
    if [ "${GIT_ONLY:-}" = yes ]; then
      case "$check" in *"git "*) ;; *)
        R_RESULT[i]="${K_RESULT[i]}"; R_EXIT[i]="${K_EXIT[i]}"
        printf 'kept from diff %s, output not kept\n' "$K_HASH" > "$RUN_TMP/out.$i"
        [ "${R_RESULT[i]}" = pass ] && N_PASS=$((N_PASS + 1))
        continue ;;
      esac
    fi
    # Dedupe: the first row with this command ran it; reuse its result.
    first=""
    for ((j = 1; j < i; j++)); do
      [ "${R_CHECK[j]}" = "$check" ] && [ -n "${R_EXIT[j]}" ] && { first=$j; break; }
    done
    if [ -n "$first" ]; then
      R_EXIT[i]="${R_EXIT[first]}"; R_RESULT[i]="${R_RESULT[first]}"
      cp "$RUN_TMP/out.$first" "$RUN_TMP/out.$i"
      [ "${R_RESULT[i]}" = pass ] && N_PASS=$((N_PASS + 1))
      continue
    fi
    (cd "$wt" && bash -c "$check") < /dev/null > "$RUN_TMP/out.$i" 2>&1
    rc=$?
    R_EXIT[i]="$rc"
    if [ "$rc" -eq 0 ]; then R_RESULT[i]=pass; N_PASS=$((N_PASS + 1)); else R_RESULT[i]=fail; fi
  done < "$rows"
  N_ROWS=$i
}

# Fail (2, message on stderr) unless the loaded checks.md (load_kept) is the
# earlier run of this very table on the current tree: hash, row count, and the
# Check cell of each row, by row number.
# Args: <current hash12> <parsed rows file>
verify_kept() {
  local hash="$1" rows="$2" label check i=0
  [ "$K_HASH" = "$hash" ] || { echo "run-checks: checks.md is @ diff $K_HASH, the tree is diff $hash: run the full checks" >&2; return 2; }
  while IFS="$(printf '\t')" read -r label check; do
    i=$((i + 1))
    [ "${K_CHECK[i]-}" = "$check" ] || { echo "run-checks: row $i (\"$label\") differs from checks.md: run the full checks" >&2; return 2; }
  done < "$rows"
  [ "$i" -eq "$K_N" ] || { echo "run-checks: checks.md has $K_N rows, task.md has $i: run the full checks" >&2; return 2; }
}

# Write checks.md from the run_rows results.
# Args: <checks.md path> <hash12 after> <hash12 before>
write_checks() {
  local file="$1" after="$2" before="$3" i note=""
  [ "$after" = "$before" ] || note=" (changed during checks, was diff $before)"
  [ "${GIT_ONLY:-}" = yes ] && note="$note (git rows only, other rows kept from diff $K_HASH)"
  {
    printf '# Checks %s @ diff %s%s\n\n' "$(date '+%Y-%m-%d %H:%M')" "$after" "$note"
    printf '| Done means | Check | Result | Exit |\n|---|---|---|---|\n'
    for ((i = 1; i <= N_ROWS; i++)); do
      printf '| %s | `%s` | %s | %s |\n' "$(escape_cell "${R_LABEL[$i]}")" \
        "$(escape_cell "${R_CHECK[$i]}")" "${R_RESULT[$i]}" "${R_EXIT[$i]}"
    done
    for ((i = 1; i <= N_ROWS; i++)); do
      [ "${R_RESULT[$i]}" = fail ] || continue
      printf '\n## Failed: %s\n\n`%s` exit %s, last 20 lines:\n\n```text\n' \
        "${R_LABEL[$i]}" "${R_CHECK[$i]}" "${R_EXIT[$i]}"
      tail -n 20 "$RUN_TMP/out.$i" | awk 1   # awk 1: last line always ends in a newline
      printf '```\n'
    done
  } > "$file"
}

usage() {
  echo "usage: run-checks.sh <task dir> <worktree> | run-checks.sh --git-rows <task dir> <worktree> | run-checks.sh --hash <worktree> | run-checks.sh --lint <task dir>" >&2
  exit 2
}

main() {
  local task_dir wt before after changed="" gitonly=""
  if [ "${1:-}" = --hash ]; then
    [ $# -eq 2 ] || usage
    after="$(diff_hash "$2")" || exit 2
    echo "diff $after"
    exit 0
  fi
  if [ "${1:-}" = --lint ]; then
    [ $# -eq 2 ] || usage
    [ -f "$2/task.md" ] || { echo "run-checks: no task.md in $2" >&2; exit 2; }
    lint_checks < "$2/task.md"
    exit $?
  fi
  if [ "${1:-}" = --git-rows ]; then
    [ $# -eq 3 ] || usage
    GIT_ONLY=yes; gitonly=yes; shift
  fi
  [ $# -eq 2 ] || usage
  task_dir="$1"; wt="$2"
  [ -f "$task_dir/task.md" ] || { echo "run-checks: no task.md in $task_dir" >&2; exit 2; }
  [ -d "$wt" ] || { echo "run-checks: no worktree at $wt" >&2; exit 2; }

  RUN_TMP="$(mktemp -d)" || exit 2   # global: the EXIT trap runs after locals are gone
  trap 'rm -rf "$RUN_TMP"' EXIT
  parse_checks < "$task_dir/task.md" > "$RUN_TMP/rows" || exit 2

  # Hash before and after: a check may edit files, and a pass belongs to one
  # tree only. The line carries the after hash; a difference fails the run.
  before="$(diff_hash "$wt")" || exit 2
  if [ -n "$gitonly" ]; then
    load_kept "$task_dir/checks.md" || exit 2
    verify_kept "$before" "$RUN_TMP/rows" || exit 2
  fi
  run_rows "$wt" "$RUN_TMP/rows" || exit 2
  after="$(diff_hash "$wt")" || exit 2
  [ "$after" = "$before" ] || changed=yes

  write_checks "$task_dir/checks.md" "$after" "$before" || exit 2
  summary_line "$N_PASS" "$N_CMD" "$N_VERIFIER" "$after" "$changed" "$gitonly"
  [ "$N_PASS" -eq "$N_CMD" ] && [ -z "$changed" ] || exit 1
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
