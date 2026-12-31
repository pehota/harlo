#!/bin/bash
#
# run-checks.sh — check runner for delegated build tasks.
# Design: docs/delegation/build-tasks.md §5 (check runner, diff-hash binding).
#
# Usage:
#   run-checks.sh <task dir> <worktree>   run the checks of <task dir>/task.md
#   run-checks.sh --git-rows <task dir> <worktree>
#                                         after a commit that changed nothing: run only the rows that read git
#   run-checks.sh --full <task dir> <worktree>
#                                         the full check
#   run-checks.sh --stop-full <task dir>  stop a running --full of that task (see below)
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
# A `## Scoped checks` section of task.md (written by the lead) adds command rows after the
# Done means rows. Lines: - `<command>` — <reason>   (the separator is an em dash, `--` or `-`).
# A row's label is `scoped: <reason>`; it is counted and written like any row. A line without
# a reason, or without a backticked command, is a failing row: the reason is mandatory.
#
# Reuse: before running a command (a row, or a --full part) the runner looks in <task dir>/checks.md
# and full.md for a record of the exact same command that passed (exit 0) in a file whose
# `@ diff <h>` is the current hash (and that is not from a run that changed during the checks). Such a
# command is not run again: the row counts as a pass, its Result cell reads
# `pass (reused from checks @ diff <h>)` (or `from full`), its exit stays 0 (so it is reusable again)
# and one line `reused: <label> (reused from <file> @ diff <h>)` is printed before the summary line.
# A failed record, or one at another hash, is never reused. --git-rows never reuses.
#
# --git-rows runs only the command rows whose command contains `git ` (the
# dedupe still applies); every other row keeps its Result and Exit from
# <task dir>/checks.md. Exit 2, nothing run, when checks.md is missing, its
# `@ diff <h>` is not the current hash, or a row differs: run the full checks.
# The line ends ` (git rows only)`; passes kept from the earlier run count.
#
# --full runs the parts of the repo's check. Parts, first source that has any wins:
#   1. the lines `- <name>: <command>` of the `## Verify` section of CLAUDE.md in the worktree
#      (backticks around the command stripped; see verify_parts): the repo's own check, it
#      overrides the lead's choice;
#   2. the lines `- \`<command>\` — <reason>` of the `## Full check` section of <task dir>/task.md
#      (the lead's choice of each touched project's own composite check; same line format as
#      `## Scoped checks`, see scoped_rows; the reason is the part name, mandatory: a line
#      without one, or without a backticked command, is a failing part).
# Neither: prints
#   full: none (no ## Verify in CLAUDE.md, no ## Full check in task.md)
# and exits 0. Else runs each part in the worktree, writes <task dir>/full.md (table of part,
# command, result, exit; `Base:` header; a `Source:` header, `## Verify in CLAUDE.md` or
# `## Full check in task.md`; a `Result:` header, the run's verdict: `passed`, `FAILED: <parts not
# failing on main, or: the files changed during the check>`, `FAILED, also on main without this build:
# <parts>` or `nothing ran`; the diff hash) and prints as the last line
#   full: <passed>/<parts> pass @ diff <hash12>
# The whole output of every part that ran, passed or failed, is kept in <task dir>/full.log
# (keep_full_output), for example the seconds per suite of a test run.
# Each failing part, except an invalid line (never run), is re-run alone on the base commit (run_on_base, cached in base.md) and
# one line per part is printed before the summary and noted in full.md:
#   base: <name> failing on main (also fails on base <sha12>)
#   base: <name> broken by the change (passes on base <sha12>)
# Exit 0 all parts passed, 1 any failed (either label) or the tree changed during the run,
# 2 usage or git error.
#
# A running --full records its pid in <task dir>/full.pid and removes it when it ends (pass, fail or
# signal). --stop-full sends that pid TERM, waits until it has exited, prints `full: stopped` and exits 0;
# with no pid file, or a pid that is gone (a stale file is removed), it prints `full: not running`, exit 0;
# a usage error exits 2. TERM (and INT, HUP) stops a run at once, not when the current command ends: each
# command runs in its own process group (run_command), and the signal trap kills that whole group, so
# nothing started by the command (a script's sleep, a test server) outlives the run. A stopped run
# writes no full.md or checks.md (an earlier one stays as it was), so a later run never reuses it.
#
# --lint prints `fail:` and `warn:` lines on stdout (all problems, not the first
# only) and runs nothing. Rules: R1 two rows with the same command (warn); R2 a
# command that rewrites the tree (--fix, --write, -w with a formatter, pnpm
# install without --frozen-lockfile); R3 prose mixed into a command (a stray
# backtick, or verifier: inside it); R4 an inline script (node -e, python -c,
# a heredoc ...); R5 an empty Done means or Check cell, or no readable table.
# Exit 0 clean or warnings only, 2 any fail or usage error.
#
# Base helpers (base_cached, install_frozen, run_on_base, drop_base_worktree): run commands on the
# merge-base commit in a temporary worktree outside the repo tree (mktemp -d, `git worktree add
# --detach`; removed by drop_base_worktree, which the EXIT trap calls, also on error or interrupt).
# Dependencies are installed frozen for each lockfile dir whose node_modules exists in the task
# worktree (pnpm-lock.yaml: `pnpm install --frozen-lockfile --prefer-offline`; package-lock.json:
# `npm ci --prefer-offline`; yarn.lock: `yarn install --frozen-lockfile`, `--immutable` with a
# .yarnrc.yml; bun.lock or bun.lockb: `bun install --frozen-lockfile`; no lockfile: no install).
# Results are cached in <task dir>/base.md by base sha + workspace + command (--full uses workspace `full`).
#
# Shape: table_rows, scoped_rows, verify_parts, parse_checks, lint_checks, kept_rows, reusable_checks, summary_line, escape_cell (pure) -> diff_hash,
# load_kept, load_reuse, run_rows, write_checks, keep_full_output (impure). Sourcing this file only defines the functions; main
# runs only when executed, so test-run-checks.sh can drive the pure parts.

set -u

BASE_SHA=""         # merge-base of HEAD and local main, set by main
BASE_NOTES=()       # lines printed before the summary line and written to checks.md
CMD_PID=""          # the command run_command is waiting on (also its process group id)
BASE_WT=""          # the temporary base worktree while it exists
BASE_REPO=""        # the repo the base worktree was added to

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

# Read a section of task.md (stdin) and print one `label<TAB>check` line per bullet: label
# `<prefix><reason>`. Section and prefix default to `Scoped checks` and `scoped: `; the --full
# parts read `Full check` with an empty prefix. Args: [<section> [<prefix>]]. Bullet: - `<command>` — <reason>; the separator is an
# em dash, `--` or `-`. A bullet without a reason or without a backticked command prints the
# check `invalid: <bullet text>`: run_rows fails it, lint_checks flags it.
scoped_rows() {
  awk -v section="${1-Scoped checks}" -v prefix="${2-scoped: }" '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { in_sec = (trim(substr($0, 4)) == section); next }
    !in_sec { next }
    {
      line = $0; gsub(/\t/, " ", line); line = trim(line)
      if (line !~ /^- /) next
      body = trim(substr(line, 3))
      if (!match(body, /^`[^`]+`/)) { print prefix "no command\tinvalid: " body; next }
      cmd = trim(substr(body, 2, RLENGTH - 2))
      rest = trim(substr(body, RLENGTH + 1))
      sub(/^(—|--|-)/, "", rest)
      rest = trim(rest)
      if (rest == "") print prefix "no reason\tinvalid: " body
      else print prefix rest "\t" cmd
    }'
}

# Read a CLAUDE.md (stdin) and print one `name<TAB>command` line per line `- <name>: <command>`
# of its `## Verify` section (backticks around the command stripped); other lines are ignored.
verify_parts() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { in_sec = ($0 ~ /^## Verify[ \t]*$/); next }
    !in_sec { next }
    /^[ \t]*- / {
      line = $0; sub(/^[ \t]*- /, "", line)
      i = index(line, ": ")
      if (i < 2) next
      name = trim(substr(line, 1, i - 1)); cmd = trim(substr(line, i + 2))
      if (cmd ~ /^`.*`$/) cmd = trim(substr(cmd, 2, length(cmd) - 2))
      if (name == "" || cmd == "") next
      gsub(/\t/, " ", name); gsub(/\t/, " ", cmd)
      print name "\t" cmd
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

# Lint the Check column of the `## Done means` table and the `## Scoped checks` lines (stdin =
# task.md); scoped rows are numbered after the table rows. Print
# every problem, not the first only; rows are numbered 1.. in table order.
#   fail: row <n> "<label>": <what is wrong and how to fix>   (R2-R5)
#   warn: rows <a>, <b>: same command "<cmd>" (runs once)     (R1)
# A table that cannot be read is one `fail: <message>` line. A `verifier:` row
# is never run, so only its empty cells are checked. Exit 2 on any fail, else 0.
lint_checks() {
  local md; md="$(cat)"
  { printf '%s\n' "$md" | table_rows; printf '%s\n' "$md" | scoped_rows | sed 's/^/row\t/'; } | awk -F'\t' '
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
      if (check ~ /^invalid:/) { bad("scoped check without a reason or a backticked command: write - `<command>` — <reason>"); next }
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

# Read a checks.md or full.md (stdin) and print `hash<TAB><hash12>` (its header), then one
# `row<TAB>check<TAB>result<TAB>exit` line per row of its table, in order. `\|`
# in a cell is a literal `|`, backticks of the check are stripped.
kept_rows() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^# (Checks|Full check)/ && !hashed { if (match($0, /@ diff [0-9a-f]+/)) print "hash\t" substr($0, RSTART + 7, RLENGTH - 7); hashed = 1; next }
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

# Read a checks.md or full.md (stdin) and print the command of each row that passed (exit 0) when
# the file's `@ diff <h>` is <hash12> and its run did not change during the checks. The Result
# cell may carry a reuse note (`pass (reused from ...)`): its first word counts.
# Args: <hash12>
reusable_checks() {
  local content; content="$(cat)"
  case "$content" in *"changed during checks"*) return 0 ;; esac
  printf '%s\n' "$content" | kept_rows | awk -F'\t' -v h="$1" '
    $1 == "hash" { ok = ($2 == h); next }
    ok && $1 == "row" { split($3, r, " "); if (r[1] == "pass" && $4 == "0") print $2 }'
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
# local main: the base commit id (a rebase onto a newer main changes the hash)
# and `git diff --binary <base>` of the tracked and the untracked, non-ignored
# files. Untracked files are marked intent-to-add in a temporary copy of the
# index, so the diff shows them as it will once committed: committing a change
# keeps the hash. The real index is not written. Exit 2 when there is no
# merge-base or a file cannot be hashed.
# Args: <worktree>
diff_hash() {
  local wt="$1" base f hash
  base="$(git -C "$wt" merge-base HEAD refs/heads/main 2>/dev/null)" \
    || { echo "run-checks: no merge-base of HEAD and local main (refs/heads/main) in $wt" >&2; return 2; }
  hash="$( set -o pipefail
    tmp="$(mktemp -d)" || exit 1
    trap 'rm -rf "$tmp"' EXIT
    git -C "$wt" ls-files --others --exclude-standard -z > "$tmp/untracked" || exit 1
    while IFS= read -r -d '' f; do
      # A dir (nested repo) or an unreadable file must fail, not drop out of the diff.
      [ -f "$wt/$f" ] && [ -r "$wt/$f" ] \
        || { echo "run-checks: cannot hash untracked $f in $wt (unreadable, or a nested repo)" >&2; exit 1; }
    done < "$tmp/untracked"
    index="$(git -C "$wt" rev-parse --git-path index)" || exit 1
    case "$index" in (/*) ;; (*) index="$wt/$index" ;; esac
    # -p keeps the mtime, which git compares to find files changed right after the index was written.
    if [ -e "$index" ]; then cp -p "$index" "$tmp/index" || exit 1; fi
    export GIT_INDEX_FILE="$tmp/index"
    if [ -s "$tmp/untracked" ]; then
      git -C "$wt" --literal-pathspecs add -N --pathspec-from-file=- --pathspec-file-nul < "$tmp/untracked" || exit 1
    fi
    { printf 'base %s\n' "$base" &&
      git -C "$wt" diff --binary --full-index --no-ext-diff --no-textconv --no-color "$base"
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

# Fill $RUN_TMP/reuse.checks and reuse.full with the commands that passed in the task dir's
# checks.md and full.md at <hash12> (see reusable_checks); REUSE_HASH is that hash. Not for
# --git-rows (its git rows must run).
# Args: <task dir> <hash12>
load_reuse() {
  local dir="$1" name
  REUSE_HASH="$2"
  for name in checks full; do
    : > "$RUN_TMP/reuse.$name"
    [ -f "$dir/$name.md" ] && reusable_checks "$REUSE_HASH" < "$dir/$name.md" > "$RUN_TMP/reuse.$name"
  done
  return 0
}

# Print the file name (checks or full) whose reuse list holds the command, nothing when none.
# Args: <command>
reuse_source() {
  local name
  [ -n "${REUSE_HASH:-}" ] || return 0
  for name in checks full; do
    if grep -Fxq -- "$1" "$RUN_TMP/reuse.$name" 2>/dev/null; then echo "$name"; return 0; fi
  done
}

# Print one `reused:` line per reused row of the last run_rows.
print_reused() {
  local i
  for ((i = 1; i <= N_ROWS; i++)); do
    [ -z "${R_NOTE[$i]:-}" ] || printf 'reused: %s (%s)\n' "${R_LABEL[$i]}" "${R_NOTE[$i]}"
  done
}

# Run one command with `bash -c` in <worktree>, stdin /dev/null, stdout and stderr to <out file>, in its
# own process group (set -m, no setsid on macOS), and wait for it with `wait`, which a trapped signal
# interrupts at once (a foreground command would defer the trap until it ends). Returns its exit code.
# stop_command kills the group.
# Args: <worktree> <command> <out file>
run_command() {
  {   # bash 3.2 on macOS now and then prints a harmless "child setpgid" error for a command that ends at once
    set -m
    (cd "$1" && exec bash -c "$2") < /dev/null > "$3" 2>&1 &
    CMD_PID=$!
    set +m
  } 2>/dev/null
  wait "$CMD_PID"
  local rc=$?
  CMD_PID=""
  return "$rc"
}

# Kill the process group of the command run_command is running, if any.
stop_command() {
  [ -z "$CMD_PID" ] || kill -TERM -- "-$CMD_PID" 2>/dev/null || true
  CMD_PID=""
}

# Run each parsed row; fills R_RESULT/R_EXIT (one entry per row) and counts.
# Output of row i goes to $RUN_TMP/out.<i>. A row whose command equals an
# earlier row's reuses that row's result and output instead of running again
# (counted and listed like any row). A command that passed at the current hash in checks.md or
# full.md (load_reuse) is not run: R_NOTE[i] says where it was reused from. Returns 2 on a row without a
# command: `bash -c ""` exits 0, so it must never be run as a pass.
# With GIT_ONLY=yes (load_kept done, rows matched) a command row that does not
# read git keeps K_RESULT/K_EXIT of its row instead of running.
# Args: <worktree> <parsed rows file>
run_rows() {
  local wt="$1" rows="$2" label check rc i=0 j first cmd src
  N_PASS=0; N_CMD=0; N_VERIFIER=0; R_RESULT=(); R_EXIT=(); R_LABEL=(); R_CHECK=(); R_CMD=(); R_NOTE=()
  while IFS="$(printf '\t')" read -r label check; do
    i=$((i + 1))
    R_LABEL[i]="$label"; R_CHECK[i]="$check"
    [ -n "$check" ] || { echo "run-checks: row $i (\"$label\") has no command" >&2; return 2; }
    case "$check" in
      verifier:*) R_RESULT[i]=verifier; R_EXIT[i]=""; N_VERIFIER=$((N_VERIFIER + 1)); continue ;;
    esac
    cmd="$check"
    R_CMD[i]="$cmd"
    N_CMD=$((N_CMD + 1))
    case "$check" in
      invalid:*)   # a scoped line without a reason or a command: never run, always a fail
        R_RESULT[i]=fail; R_EXIT[i]=1
        printf 'scoped check without a reason or a backticked command: %s\n' "${check#invalid: }" > "$RUN_TMP/out.$i"
        continue ;;
    esac
    # ponytail: the substring `git ` marks a row that reads git history. Ceiling: a
    # command that reads git history inside a script (bash run-tests.sh) keeps its
    # old result. Upgrade path: an explicit per-row marker.
    if [ "${GIT_ONLY:-}" = yes ]; then
      case "$cmd" in *"git "*) ;; *)
        R_RESULT[i]="${K_RESULT[i]%% *}"; R_EXIT[i]="${K_EXIT[i]}"
        printf 'kept from diff %s, output not kept\n' "$K_HASH" > "$RUN_TMP/out.$i"
        [ "${R_RESULT[i]}" = pass ] && N_PASS=$((N_PASS + 1))
        continue ;;
      esac
    fi
    # Dedupe: the first row with this command ran it; reuse its result.
    first=""
    for ((j = 1; j < i; j++)); do
      [ "${R_CMD[j]:-}" = "$cmd" ] && [ -n "${R_EXIT[j]:-}" ] && { first=$j; break; }
    done
    if [ -n "$first" ]; then
      R_EXIT[i]="${R_EXIT[first]}"; R_RESULT[i]="${R_RESULT[first]}"; R_NOTE[i]="${R_NOTE[first]:-}"
      cp "$RUN_TMP/out.$first" "$RUN_TMP/out.$i"
      [ "${R_RESULT[i]}" = pass ] && N_PASS=$((N_PASS + 1))
      continue
    fi
    src="$(reuse_source "$cmd")"
    if [ -n "$src" ]; then
      R_RESULT[i]=pass; R_EXIT[i]=0; R_NOTE[i]="reused from $src @ diff $REUSE_HASH"
      printf '%s\n' "${R_NOTE[i]}, not run again" > "$RUN_TMP/out.$i"
      N_PASS=$((N_PASS + 1))
      continue
    fi
    run_command "$wt" "$cmd" "$RUN_TMP/out.$i"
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

# Print the results table and the failed rows' output from the run_rows results.
# Args: [first column title, default `Done means`]
write_table() {
  local first="${1:-Done means}" i
  # shellcheck disable=SC2016  # backticks are markdown, not command substitution
  {
    printf '| %s | Check | Result | Exit |\n|---|---|---|---|\n' "$first"
    for ((i = 1; i <= N_ROWS; i++)); do
      printf '| %s | `%s` | %s | %s |\n' "$(escape_cell "${R_LABEL[$i]}")" \
        "$(escape_cell "${R_CHECK[$i]}")" "${R_RESULT[$i]}${R_NOTE[$i]:+ (${R_NOTE[$i]})}" "${R_EXIT[$i]}"
    done
    for ((i = 1; i <= N_ROWS; i++)); do
      [ "${R_RESULT[$i]}" = fail ] || continue
      printf '\n## Failed: %s\n\n`%s` exit %s, last 20 lines:\n\n```text\n' \
        "${R_LABEL[$i]}" "${R_CHECK[$i]}" "${R_EXIT[$i]}"
      tail -n 20 "$RUN_TMP/out.$i" | awk 1   # awk 1: last line always ends in a newline
      printf '```\n'
    done
  }
}

# Write checks.md (or full.md) from the run_rows results.
# Args: <path> <hash12 after> <hash12 before> [title, default Checks; Full check for full.md]
write_checks() {
  local file="$1" after="$2" before="$3" title="${4:-Checks}" note="" first="Done means"
  [ "$title" = Checks ] || first=Part
  [ "$after" = "$before" ] || note=" (changed during checks, was diff $before)"
  [ "${GIT_ONLY:-}" = yes ] && note="$note (git rows only, other rows kept from diff $K_HASH)"
  {
    printf '# %s %s @ diff %s%s\n' "$title" "$(date '+%Y-%m-%d %H:%M')" "$after" "$note"
    [ -z "$BASE_SHA" ] || printf 'Base: %s\n' "$BASE_SHA"
    [ "$title" = Checks ] || printf 'Source: %s\nResult: %s\n' "$FULL_SOURCE" "$FULL_RESULT"
    [ ${#BASE_NOTES[@]} -eq 0 ] || printf '%s\n' "${BASE_NOTES[@]}"
    printf '\n'
    write_table "$first"
  } > "$file"
}

# Print the cached result (pass or fail) of <command> in workspace <ws> on <base sha>
# from base.md, nothing when there is none. base.md lines: sha, ws, command, result,
# tab separated.
# Args: <base.md> <base sha> <ws> <command>
base_cached() {
  [ -f "$1" ] || return 0
  B_SHA="$2" B_WS="$3" B_CMD="$4" awk -F'\t' '
    $1 == ENVIRON["B_SHA"] && $2 == ENVIRON["B_WS"] && $3 == ENVIRON["B_CMD"] { r = $4 }
    END { if (r != "") print r }' "$1"
}

# Install dependencies frozen in the base worktree, for each lockfile dir whose
# node_modules exists in the task worktree. A failed install warns on stderr: the
# base result may then be wrong.
# Args: <task worktree> <base worktree>
install_frozen() {
  local wt="$1" base="$2" dir
  while IFS= read -r dir; do
    [ -n "$dir" ] || dir=.
    [ -d "$wt/$dir/node_modules" ] || continue
    (
      cd "$base/$dir" || exit 1
      if [ -f pnpm-lock.yaml ]; then pnpm install --frozen-lockfile --prefer-offline
      elif [ -f package-lock.json ]; then npm ci --prefer-offline
      elif [ -f yarn.lock ]; then
        if [ -f .yarnrc.yml ] || [ -f "$base/.yarnrc.yml" ]; then yarn install --immutable; else yarn install --frozen-lockfile; fi
      else bun install --frozen-lockfile
      fi
    ) < /dev/null > "$RUN_TMP/install.log" 2>&1 \
      || echo "run-checks: frozen install failed in $dir on the base worktree (base result may be unreliable): $(tail -n 3 "$RUN_TMP/install.log" | tr '\n' ' ')" >&2
  done < <(git -C "$base" ls-files | grep -E '(^|/)(pnpm-lock\.yaml|package-lock\.json|yarn\.lock|bun\.lockb?)$' | sed 's|[^/]*$||; s|/$||' | sort -u)
}

# Remove the temporary base worktree, if there is one.
drop_base_worktree() {
  [ -n "$BASE_WT" ] || return 0
  git -C "$BASE_REPO" worktree remove --force "$BASE_WT" >/dev/null 2>&1
  rm -rf "$BASE_WT"
  git -C "$BASE_REPO" worktree prune >/dev/null 2>&1
  BASE_WT=""
}

# Run the `ws<TAB>command` lines of a file on the base commit in a temporary
# worktree and append each result to base.md. Returns 1, message on stderr, when
# the worktree cannot be made (nothing is cached then).
# Args: <task dir> <task worktree> <file>
run_on_base() {
  local cache="$1/base.md" wt="$2" ws cmd rc result
  BASE_REPO="$wt"
  BASE_WT="$(mktemp -d)" || return 1
  git -C "$wt" worktree add -q --detach "$BASE_WT" "$BASE_SHA" > "$RUN_TMP/wt.log" 2>&1 \
    || { echo "run-checks: cannot make the base worktree: $(cat "$RUN_TMP/wt.log")" >&2; drop_base_worktree; return 1; }
  install_frozen "$wt" "$BASE_WT"
  [ -f "$cache" ] || printf '# Base results: base sha, workspace, command, result (tab separated)\n' > "$cache"
  while IFS="$(printf '\t')" read -r ws cmd; do
    run_command "$BASE_WT" "$cmd" /dev/null
    rc=$?
    result=fail; [ "$rc" -ne 0 ] || result=pass
    printf '%s\t%s\t%s\t%s\n' "$BASE_SHA" "$ws" "$cmd" "$result" >> "$cache"
  done < "$3"
  drop_base_worktree
}

usage() {
  echo "usage: run-checks.sh <task dir> <worktree> | run-checks.sh --git-rows <task dir> <worktree> | run-checks.sh --full <task dir> <worktree> | run-checks.sh --stop-full <task dir> | run-checks.sh --hash <worktree> | run-checks.sh --lint <task dir>" >&2
  exit 2
}

# Re-run each failing part of the last run_rows alone on the base commit (results cached in
# base.md) and fill BASE_NOTES with one `base: <name> ...` line per failing part.
# Args: <task dir> <worktree>
label_failing_parts() {
  local task_dir="$1" wt="$2" i cached short="${BASE_SHA:0:12}"
  R_BASE=()
  : > "$RUN_TMP/need"
  for ((i = 1; i <= N_ROWS; i++)); do
    [ "${R_RESULT[$i]}" = fail ] || continue
    [[ "${R_CHECK[$i]}" != invalid:* ]] || continue
    [ -n "$(base_cached "$task_dir/base.md" "$BASE_SHA" full "${R_CHECK[$i]}")" ] ||
      printf 'full\t%s\n' "${R_CHECK[$i]}" >> "$RUN_TMP/need"
  done
  [ ! -s "$RUN_TMP/need" ] || run_on_base "$task_dir" "$wt" "$RUN_TMP/need" || true
  for ((i = 1; i <= N_ROWS; i++)); do
    [ "${R_RESULT[$i]}" = fail ] || continue
    [[ "${R_CHECK[$i]}" != invalid:* ]] || continue
    cached="$(base_cached "$task_dir/base.md" "$BASE_SHA" full "${R_CHECK[$i]}")"
    case "$cached" in
      fail) R_BASE[i]=main; BASE_NOTES+=("base: ${R_LABEL[$i]} failing on main (also fails on base $short)") ;;
      pass) BASE_NOTES+=("base: ${R_LABEL[$i]} broken by the change (passes on base $short)") ;;
      *)    BASE_NOTES+=("base: ${R_LABEL[$i]} not checked on base $short (no base worktree)") ;;
    esac
  done
}

# Sets FULL_RESULT, the verdict of the last run_rows (and label_failing_parts) for full.md's
# `Result:` line, from the result arrays by row index and never by part name. A part counts as failing
# on main only when its base re-run failed (R_BASE=main); an invalid row, a part broken by the change
# and one not checked on base do not. Args: <1 when the files changed during the run, else empty>
full_result_line() {
  local changed="$1" i parts="" on_main=""
  [ "$N_CMD" -gt 0 ] || { FULL_RESULT="nothing ran"; return 0; }
  for ((i = 1; i <= N_ROWS; i++)); do
    [ "${R_RESULT[$i]}" = fail ] || continue
    if [ "${R_BASE[$i]:-}" = main ]; then on_main="${on_main:+$on_main, }${R_LABEL[$i]}"
    else parts="${parts:+$parts, }${R_LABEL[$i]}"; fi
  done
  [ -z "$changed" ] || parts="${parts:+$parts, }the files changed during the check"
  if [ -n "$parts" ]; then FULL_RESULT="FAILED: $parts"
  elif [ -n "$on_main" ]; then FULL_RESULT="FAILED, also on main without this build: $on_main"
  else FULL_RESULT="passed"; fi
}

# The --stop-full mode: stop the running --full of a task. Args: <task dir>
main_stop_full() {
  local pidfile="$1/full.pid" pid i
  [ -d "$1" ] || { echo "run-checks: no task dir $1" >&2; exit 2; }
  pid="$(cat "$pidfile" 2>/dev/null)"
  if [ -z "$pid" ] || ! kill -0 "$pid" 2>/dev/null; then
    rm -f "$pidfile"
    echo "full: not running"
    exit 0
  fi
  kill -TERM "$pid" 2>/dev/null || true
  for ((i = 0; i < 100; i++)); do   # 10 s for the run to clean up, then KILL
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
  done
  if kill -0 "$pid" 2>/dev/null; then kill -KILL "$pid" 2>/dev/null || true; sleep 0.1; fi
  rm -f "$pidfile"
  echo "full: stopped"
  exit 0
}

# Keep the output of each part this run ran in full.log. A part reused from an earlier run at the same hash
# has no output now, so a log of that hash is added to, and only one of another hash is started anew.
# Args: <full.log> <hash12>
keep_full_output() {
  local log="$1" header="# Full check output @ diff $2" i
  [ "$(head -n 1 "$log" 2>/dev/null)" = "$header" ] || printf '%s\n' "$header" > "$log" || return 1
  for ((i = 1; i <= N_ROWS; i++)); do
    [ -z "${R_NOTE[$i]:-}" ] || continue
    printf '\n## %s: %s, %s\n\n' "${R_LABEL[$i]}" "${R_RESULT[$i]}" "$(date '+%Y-%m-%d %H:%M')"
    awk 1 "$RUN_TMP/out.$i"
  done >> "$log"
}

# The --full mode. Args: <task dir> <worktree>
main_full() {
  local task_dir="$1" wt="$2" before after changed="" source
  [ -d "$task_dir" ] || { echo "run-checks: no task dir $task_dir" >&2; exit 2; }
  [ -d "$wt" ] || { echo "run-checks: no worktree at $wt" >&2; exit 2; }
  RUN_TMP="$(mktemp -d)" || exit 2
  echo "$$" > "$task_dir/full.pid"
  trap 'stop_command; drop_base_worktree; rm -rf "$RUN_TMP"; rm -f "$task_dir/full.pid"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  BASE_SHA="$(git -C "$wt" merge-base HEAD refs/heads/main)" || exit 2
  source="## Verify in CLAUDE.md"
  { [ ! -f "$wt/CLAUDE.md" ] || verify_parts < "$wt/CLAUDE.md"; } > "$RUN_TMP/parsed"
  if [ ! -s "$RUN_TMP/parsed" ]; then
    source="## Full check in task.md"
    { [ ! -f "$task_dir/task.md" ] || scoped_rows "Full check" "" < "$task_dir/task.md"; } > "$RUN_TMP/parsed"
  fi
  if [ ! -s "$RUN_TMP/parsed" ]; then
    rm -f "$task_dir/full.md"
    echo "full: none (no ## Verify in CLAUDE.md, no ## Full check in task.md)"
    exit 0
  fi
  before="$(diff_hash "$wt")" || exit 2
  load_reuse "$task_dir" "$before"
  run_rows "$wt" "$RUN_TMP/parsed" || exit 2
  after="$(diff_hash "$wt")" || exit 2
  [ "$after" = "$before" ] || changed=yes
  [ "$N_PASS" -eq "$N_CMD" ] || label_failing_parts "$task_dir" "$wt"
  FULL_SOURCE="$source"
  full_result_line "$changed"
  write_checks "$task_dir/full.md" "$after" "$before" "Full check" || exit 2
  keep_full_output "$task_dir/full.log" "$after" || exit 2
  [ ${#BASE_NOTES[@]} -eq 0 ] || printf '%s\n' "${BASE_NOTES[@]}"
  print_reused
  printf 'full: %s/%s pass @ diff %s%s\n' "$N_PASS" "$N_CMD" "$after" "${changed:+ (changed during checks)}"
  [ "$N_PASS" -eq "$N_CMD" ] && [ -z "$changed" ] || exit 1
  exit 0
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
  if [ "${1:-}" = --stop-full ]; then
    [ $# -eq 2 ] || usage
    main_stop_full "$2"
  fi
  if [ "${1:-}" = --full ]; then
    [ $# -eq 3 ] || usage
    main_full "$2" "$3"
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
  trap 'stop_command; drop_base_worktree; rm -rf "$RUN_TMP"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  parse_checks < "$task_dir/task.md" > "$RUN_TMP/parsed" || exit 2
  scoped_rows < "$task_dir/task.md" >> "$RUN_TMP/parsed"

  # Hash before and after: a check may edit files, and a pass belongs to one
  # tree only. The line carries the after hash; a difference fails the run.
  before="$(diff_hash "$wt")" || exit 2
  if [ -n "$gitonly" ]; then
    load_kept "$task_dir/checks.md" || exit 2
    verify_kept "$before" "$RUN_TMP/parsed" || exit 2
  fi
  BASE_SHA="$(git -C "$wt" merge-base HEAD refs/heads/main)" || exit 2
  [ -n "$gitonly" ] || load_reuse "$task_dir" "$before"
  run_rows "$wt" "$RUN_TMP/parsed" || exit 2
  after="$(diff_hash "$wt")" || exit 2
  [ "$after" = "$before" ] || changed=yes

  write_checks "$task_dir/checks.md" "$after" "$before" || exit 2
  [ ${#BASE_NOTES[@]} -eq 0 ] || printf '%s\n' "${BASE_NOTES[@]}"
  print_reused
  summary_line "$N_PASS" "$N_CMD" "$N_VERIFIER" "$after" "$changed" "$gitonly"
  [ "$N_PASS" -eq "$N_CMD" ] && [ -z "$changed" ] || exit 1
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
