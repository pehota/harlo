#!/bin/bash
#
# test-run-checks.sh — tests for run-checks.sh (no network).
# Sources the runner (main does not run when sourced) for the pure parts
# (parse_checks, summary_line), then drives diff_hash and the whole script
# against throwaway git repos under one temp dir, removed on exit.
# Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1

# Fixtures must never touch the host repo or pick up his git config (hooks,
# signing, excludes, diff settings), so the hash is the same on any machine.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

. ./run-checks.sh || { echo "cannot source run-checks.sh" >&2; exit 1; }
RUNNER="$PWD/run-checks.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# Args: <needle> <haystack> <desc>
assert_contains() {
  local needle="$1" hay="$2" desc="$3"
  case "$hay" in *"$needle"*) ok "$desc" ;; *) bad "$desc: '$needle' not in: $hay" ;; esac
}

TMP_ROOT="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP_ROOT"' EXIT
TAB="$(printf '\t')"

# ---- parse_checks -------------------------------------------------------------

NORMAL_FIXTURE='# Task

## Done means

| Done means | Proves | Check |
|---|---|---|
| Tests pass | nothing broke | `bun test` |
| Lint clean | it builds | bun run lint |

## Status
'
assert_eq "Tests pass${TAB}bun test
Lint clean${TAB}bun run lint" "$(printf '%s' "$NORMAL_FIXTURE" | parse_checks)" "parse_checks: normal table, backticks stripped"

MIDDLE_FIXTURE='## Done means
| Check | Done means | Proves |
|:--|:--|:--|
| `true` | Row A | a |
'
assert_eq "Row A${TAB}true" "$(printf '%s' "$MIDDLE_FIXTURE" | parse_checks)" "parse_checks: Check column not last, found by header name"

CASE_FIXTURE='## Done means
| done MEANS | proves | CHECK |
|---|---|---|
| Row A | a | `make test` |
'
assert_eq "Row A${TAB}make test" "$(printf '%s' "$CASE_FIXTURE" | parse_checks)" "parse_checks: header names case-insensitive"

PIPE_FIXTURE='## Done means
| Done means | Proves | Check |
|---|---|---|
| Grep \| count | a | `grep -c x f \| wc -l` |
'
assert_eq "Grep | count${TAB}grep -c x f | wc -l" "$(printf '%s' "$PIPE_FIXTURE" | parse_checks)" "parse_checks: escaped \\| unescaped in label and command"

VERIFIER_FIXTURE='## Done means
| Done means | Proves | Check |
|---|---|---|
| Button works | for him | `verifier: click Export (PROXY)` |
'
assert_eq "Button works${TAB}verifier: click Export (PROXY)" "$(printf '%s' "$VERIFIER_FIXTURE" | parse_checks)" "parse_checks: verifier row kept as verifier: text"

SECTIONS_FIXTURE='## Context

| Done means | Check |
|---|---|
| Outside before | `echo before` |

## Done means

| Done means | Check |
|---|---|
| Inside | `echo in` |

## Next

| Done means | Check |
|---|---|
| Outside after | `echo after` |
'
assert_eq "Inside${TAB}echo in" "$(printf '%s' "$SECTIONS_FIXTURE" | parse_checks)" "parse_checks: tables outside the section ignored, section ends at next ## "

SECOND_TABLE_FIXTURE='## Done means

| Done means | Check |
|---|---|
| First | `echo 1` |

### Notes

| Other | Check |
|---|---|
| Second | `echo 2` |
'
assert_eq "First${TAB}echo 1" "$(printf '%s' "$SECOND_TABLE_FIXTURE" | parse_checks)" "parse_checks: only the first table in the section counts"

NOCHECK_FIXTURE='## Done means
| Done means | Proves |
|---|---|
| Row A | a |
'
out="$(printf '%s' "$NOCHECK_FIXTURE" | parse_checks 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "parse_checks: no Check column -> exit 2, no rows"
assert_contains "Check" "$(cat "$TMP_ROOT/err")" "parse_checks: no Check column -> says so on stderr"

EMPTY_FIXTURE='## Done means
| Done means | Proves | Check |
|---|---|---|
| Row A | a | `true` |
| Row B | b |  |
'
printf '%s' "$EMPTY_FIXTURE" | parse_checks >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 2 "$rc" "parse_checks: empty Check cell -> exit 2"
assert_contains "Row B" "$(cat "$TMP_ROOT/err")" "parse_checks: empty Check cell -> names the row on stderr"

NOLABEL_FIXTURE='## Done means
| Done means | Proves | Check |
|---|---|---|
|  | a | `false` |
'
printf '%s' "$NOLABEL_FIXTURE" | parse_checks >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "parse_checks: empty Done means cell -> exit 2"

TAB_FIXTURE="## Done means
| Done means | Proves | Check |
|---|---|---|
| x${TAB}true # | a | \`false\` |
"
assert_eq "x true #${TAB}false" "$(printf '%s' "$TAB_FIXTURE" | parse_checks)" "parse_checks: tab inside a cell becomes a space"

printf '# Task\n\nNo table here.\n' | parse_checks >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "parse_checks: no Done means table -> exit 2"

# ---- summary_line ---------------------------------------------------------------

assert_eq "checks: 1/2 pass, 1 verifier @ diff abc123def456" "$(summary_line 1 2 1 abc123def456)" "summary_line: plain"
assert_eq "checks: 3/3 pass, 0 verifier @ diff abc123def456" "$(summary_line 3 3 0 abc123def456)" "summary_line: all pass, no verifier"
assert_eq "checks: 2/2 pass, 0 verifier @ diff 111111111111 (changed during checks)" "$(summary_line 2 2 0 111111111111 yes)" "summary_line: changed during checks"

# ---- diff_hash (temp git repo) ----------------------------------------------------

# Make a repo with one commit, the local main ref at it, and HEAD on a work
# branch (HEAD on main itself would hide committed changes from the merge-base).
# Args: <dir>
make_repo() {
  local dir="$1"
  git init -q "$dir"
  git -C "$dir" config user.email t@t
  git -C "$dir" config user.name t
  echo one > "$dir/a.txt"
  git -C "$dir" add a.txt
  git -C "$dir" commit -q -m init
  git -C "$dir" update-ref refs/heads/main HEAD
  git -C "$dir" checkout -q -b work
}

REPO="$TMP_ROOT/repo"
make_repo "$REPO"
h0="$(diff_hash "$REPO")"
assert_eq 12 "${#h0}" "diff_hash: 12 chars"
assert_eq "$h0" "$(diff_hash "$REPO")" "diff_hash: stable on rerun"

echo two > "$REPO/a.txt"
h1="$(diff_hash "$REPO")"
[ "$h1" != "$h0" ] && ok "diff_hash: tracked edit changes hash" || bad "diff_hash: tracked edit kept hash $h1"

git -C "$REPO" commit -q -am edit
assert_eq "$h1" "$(diff_hash "$REPO")" "diff_hash: committing the same edit keeps hash"

echo new > "$REPO/b.txt"
h2="$(diff_hash "$REPO")"
[ "$h2" != "$h1" ] && ok "diff_hash: new untracked file changes hash" || bad "diff_hash: untracked file kept hash $h2"
echo newer > "$REPO/b.txt"
[ "$(diff_hash "$REPO")" != "$h2" ] && ok "diff_hash: untracked file content counts" || bad "diff_hash: untracked content ignored"
rm "$REPO/b.txt"

echo 'ignored.log' > "$REPO/.git/info/exclude"
echo x > "$REPO/ignored.log"
assert_eq "$h1" "$(diff_hash "$REPO")" "diff_hash: ignored file does not count"

echo secret > "$REPO/locked.txt"; chmod 000 "$REPO/locked.txt"
out="$(bash "$RUNNER" --hash "$REPO" 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "--hash: unreadable untracked file -> exit 2, no hash"
assert_contains "locked.txt" "$(cat "$TMP_ROOT/err")" "--hash: unreadable untracked file -> named on stderr"
out="$(diff_hash "$REPO" 2>/dev/null)"; rc=$?
assert_eq "2|" "$rc|$out" "diff_hash: unreadable untracked file -> return 2, prints no hash"
chmod 600 "$REPO/locked.txt"; rm -f "$REPO/locked.txt"

git init -q "$REPO/sub"
echo x > "$REPO/sub/f.txt"
out="$(bash "$RUNNER" --hash "$REPO" 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "--hash: untracked nested repo -> exit 2, no hash"
assert_contains "sub" "$(cat "$TMP_ROOT/err")" "--hash: untracked nested repo -> named on stderr"
rm -rf "$REPO/sub"
assert_eq "$h1" "$(diff_hash "$REPO")" "diff_hash: back to the committed tree after cleanup"

# Rebase onto a newer local main that touches other files: same diff text,
# new base. A pass from before the rebase must not match the rebased tree.
# origin/main is never read: a stale one must not matter.
REBASED="$TMP_ROOT/rebased"
make_repo "$REBASED"
git -C "$REBASED" update-ref refs/remotes/origin/main HEAD
echo branch >> "$REBASED/a.txt"
git -C "$REBASED" commit -q -am branch
hpre="$(diff_hash "$REBASED")"
git -C "$REBASED" checkout -q -b upstream main
echo upstream > "$REBASED/b.txt"
git -C "$REBASED" add b.txt
git -C "$REBASED" commit -q -m upstream
git -C "$REBASED" update-ref refs/heads/main HEAD
git -C "$REBASED" checkout -q work
git -C "$REBASED" rebase -q main
hpost="$(diff_hash "$REBASED")"
[ -n "$hpost" ] && [ "$hpost" != "$hpre" ] && ok "diff_hash: rebase onto newer local main changes hash" \
  || bad "diff_hash: rebase onto newer local main kept hash $hpre -> $hpost"

# A sibling task's landed commit on local main (ahead of origin/main) touches
# other files: only this branch's files are changed paths.
SIB="$TMP_ROOT/sibling"
make_repo "$SIB"
git -C "$SIB" update-ref refs/remotes/origin/main HEAD
echo mine > "$SIB/mine.txt"
git -C "$SIB" add mine.txt
git -C "$SIB" commit -q -m mine
git -C "$SIB" checkout -q main
echo sibling > "$SIB/sibling.txt"
git -C "$SIB" add sibling.txt
git -C "$SIB" commit -q -m sibling
git -C "$SIB" checkout -q work
git -C "$SIB" rebase -q main
assert_eq "mine.txt" "$(changed_paths "$SIB")" "changed_paths: sibling's landed commit on local main is not this task's change"

NOMAIN="$TMP_ROOT/nomain"
make_repo "$NOMAIN"
git -C "$NOMAIN" update-ref refs/remotes/origin/main HEAD
git -C "$NOMAIN" update-ref -d refs/heads/main
diff_hash "$NOMAIN" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 2 "$rc" "diff_hash: no local main -> exit 2"
assert_contains "main" "$(cat "$TMP_ROOT/err")" "diff_hash: no local main -> says so on stderr"
changed_paths "$NOMAIN" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 2 "$rc" "changed_paths: no local main -> exit 2"
assert_contains "main" "$(cat "$TMP_ROOT/err")" "changed_paths: no local main -> says so on stderr"

out="$(bash "$RUNNER" --hash "$REPO")"; rc=$?
assert_eq "0|diff $h1" "$rc|$out" "--hash: prints diff <hash12>, exit 0"
bash "$RUNNER" --hash "$NOMAIN" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "--hash: no local main -> exit 2"

# ---- end to end --------------------------------------------------------------------

# Write a task.md whose Done means table has the given rows.
# Args: <task dir> <row>...  (each row a full `| ... |` line)
write_task() {
  local dir="$1" row; shift
  mkdir -p "$dir"
  { printf '# Task\n\n## Done means\n\n| Done means | Proves | Check |\n|---|---|---|\n'
    for row in "$@"; do printf '%s\n' "$row"; done
    printf '\n## Status\n'
  } > "$dir/task.md"
}

WT="$TMP_ROOT/wt"
make_repo "$WT"
echo change >> "$WT/a.txt"

# Task dirs live outside the worktree: checks.md must not count as a change.
TASK="$TMP_ROOT/task-mixed"
write_task "$TASK" \
  '| Passes | a | `true` |' \
  '| Fails | b | `echo boom >&2; exit 3` |' \
  '| Looks right | c | `verifier: open the page (PROXY)` |'
out="$(bash "$RUNNER" "$TASK" "$WT")"; rc=$?
hwt="$(diff_hash "$WT")"
assert_eq "1|checks: 1/2 pass, 1 verifier @ diff $hwt" "$rc|$out" "e2e: pass + fail + verifier -> one line, exit 1"
CHECKS="$(cat "$TASK/checks.md" 2>/dev/null)"
assert_contains "diff $hwt" "$CHECKS" "e2e: checks.md header has the hash"
assert_contains '| Passes | `true` | pass | 0 |' "$CHECKS" "e2e: checks.md pass row"
assert_contains '| Fails | `echo boom >&2; exit 3` | fail | 3 |' "$CHECKS" "e2e: checks.md fail row with exit code"
assert_contains '| Looks right | `verifier: open the page (PROXY)` | verifier |' "$CHECKS" "e2e: checks.md verifier row"
assert_contains "boom" "$CHECKS" "e2e: checks.md has the failing row's output (stderr captured)"
assert_eq "diff $hwt" "$(bash "$RUNNER" --hash "$WT")" "e2e: --hash after the run matches the result line"

TASK="$TMP_ROOT/task-cwd"
write_task "$TASK" '| Runs in worktree | a | `test -f a.txt` |' '| Pipe \| in cmd | b | `printf x \| grep -q x` |'
out="$(bash "$RUNNER" "$TASK" "$WT")"; rc=$?
assert_eq "0|checks: 2/2 pass, 0 verifier @ diff $hwt" "$rc|$out" "e2e: all pass (cwd is the worktree, escaped pipe runs) -> exit 0"

TASK="$TMP_ROOT/task-nocheck"
mkdir -p "$TASK"
printf '## Done means\n\n| Done means | Proves |\n|---|---|\n| A | a |\n' > "$TASK/task.md"
out="$(bash "$RUNNER" "$TASK" "$WT" 2>/dev/null)"; rc=$?
assert_eq "2|" "$rc|$out" "e2e: no Check column -> exit 2, no summary line"

TASK="$TMP_ROOT/task-writes"
write_task "$TASK" '| Writes a file | a | `echo x > made.txt` |'
out="$(bash "$RUNNER" "$TASK" "$WT")"; rc=$?
hafter="$(diff_hash "$WT")"
assert_eq "1|checks: 1/1 pass, 0 verifier @ diff $hafter (changed during checks)" "$rc|$out" "e2e: check that writes a file -> changed during checks, exit 1"
assert_contains "changed during checks" "$(cat "$TASK/checks.md" 2>/dev/null)" "e2e: checks.md reports changed during checks"
rm -f "$WT/made.txt"

TASK="$TMP_ROOT/task-nolabel"
write_task "$TASK" '|  | a | `false` |'
out="$(bash "$RUNNER" "$TASK" "$WT" 2>/dev/null)"; rc=$?
assert_eq "2|" "$rc|$out" "e2e: empty label with failing check -> exit 2, never a pass"

# Defence in depth: a row with no command is an error, never a pass.
RUN_TMP="$TMP_ROOT/run"; mkdir -p "$RUN_TMP"
printf 'Row A\t\n' > "$RUN_TMP/rows"
run_rows "$WT" "$RUN_TMP/rows" 2>/dev/null; rc=$?
assert_eq 2 "$rc" "run_rows: empty check -> exit 2"

# Rows with an identical command share one run: 4 rows, 1 execution; a distinct
# command still runs on its own. checks.md lists every row, failures included.
TASK="$TMP_ROOT/task-dedupe"
SIDE="$TMP_ROOT/side-effect"; SIDE2="$TMP_ROOT/side-effect-2"
write_task "$TASK" \
  "| One | a | \`echo x >> $SIDE\` |" \
  "| Two | b | \`echo x >> $SIDE\` |" \
  "| Three | c | \`echo x >> $SIDE\` |" \
  "| Four | d | \`echo x >> $SIDE\` |" \
  "| Other | e | \`echo y >> $SIDE2\` |"
out="$(bash "$RUNNER" "$TASK" "$WT")"; rc=$?
hafter="$(diff_hash "$WT")"
assert_eq "0|checks: 5/5 pass, 0 verifier @ diff $hafter" "$rc|$out" "dedupe: 5 rows counted and passed"
assert_eq 1 "$(wc -l < "$SIDE" | tr -d ' ')" "dedupe: 4 identical rows ran the command once"
assert_eq 1 "$(wc -l < "$SIDE2" | tr -d ' ')" "dedupe: a distinct command ran separately"
CHECKS="$(cat "$TASK/checks.md" 2>/dev/null)"
for label in One Two Three Four Other; do
  assert_contains "| $label |" "$CHECKS" "dedupe: checks.md lists row $label"
done

TASK="$TMP_ROOT/task-dedupe-fail"
write_task "$TASK" '| A | a | `echo boom >&2; exit 3` |' '| B | b | `echo boom >&2; exit 3` |'
out="$(bash "$RUNNER" "$TASK" "$WT")"; rc=$?
assert_eq "1|checks: 0/2 pass, 0 verifier @ diff $hafter" "$rc|$out" "dedupe: a shared failure fails every row"
CHECKS="$(cat "$TASK/checks.md" 2>/dev/null)"
assert_contains '| B | `echo boom >&2; exit 3` | fail | 3 |' "$CHECKS" "dedupe: the reusing row carries the exit code"
assert_contains '## Failed: B' "$CHECKS" "dedupe: the reusing row has its failure output section"

# A verifier: row above a command row has no command: the dedupe scan must not
# read its unset R_CMD/R_EXIT (a crash under set -u).
TASK="$TMP_ROOT/task-verifier-first"
write_task "$TASK" '| Looks right | a | `verifier: open the page (PROXY)` |' '| Tests | b | `true` |'
out="$(bash "$RUNNER" "$TASK" "$WT" 2>"$TMP_ROOT/verifier-first.err")"; rc=$?
assert_eq "0|checks: 1/1 pass, 1 verifier @ diff $hafter" "$rc|$out" "verifier row above a command row: run reaches its checks line"
assert_eq "" "$(cat "$TMP_ROOT/verifier-first.err")" "verifier row above a command row: nothing on stderr"

TASK="$TMP_ROOT/task-tab"
write_task "$TASK" "| x${TAB}true # | a | \`false\` |"
out="$(bash "$RUNNER" "$TASK" "$WT" 2>/dev/null)"; rc=$?
assert_eq "1|checks: 0/1 pass, 0 verifier @ diff $hwt" "$rc|$out" "e2e: tab in label cannot smuggle a command, the real check (false) runs"

# ---- --git-rows ---------------------------------------------------------------------

# The earlier full run, then --git-rows: only rows whose command contains `git `
# run; the rest keep Result and Exit from checks.md.
GW="$TMP_ROOT/gwt"
make_repo "$GW"
echo change >> "$GW/a.txt"
hg="$(diff_hash "$GW")"
GSIDE="$TMP_ROOT/git-side"
git_rows_task() {   # <dir> <git row command>: a full run first, so checks.md exists
  write_task "$1" \
    "| Reads git | a | \`$2\` |" \
    "| Writes a side file | b | \`echo x >> $GSIDE\` |" \
    '| Pipe \| row | c | `printf x \| grep -q x` |' \
    '| Kept fail | d | `exit 4` |' \
    '| Looks right | e | `verifier: open the page (PROXY)` |'
  bash "$RUNNER" "$1" "$GW" >/dev/null
}

TASK="$TMP_ROOT/task-git"
git_rows_task "$TASK" 'git log --oneline \| grep -q init'
gside_runs() { wc -l < "$GSIDE" | tr -d ' '; }
assert_eq 1 "$(gside_runs)" "git-rows setup: the full run executed the side-file row once"
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>/dev/null)"; rc=$?
assert_eq "1|checks: 3/4 pass, 1 verifier @ diff $hg (git rows only)" "$rc|$out" "git-rows: summary line, a kept fail stays fail (exit 1), kept passes count"
assert_eq 1 "$(gside_runs)" "git-rows: a non-git row is not executed"
CHECKS="$(cat "$TASK/checks.md")"
assert_contains "@ diff $hg (git rows only, other rows kept from diff $hg)" "$CHECKS" "git-rows: checks.md header notes the mode"
assert_contains '| Reads git | `git log --oneline \| grep -q init` | pass | 0 |' "$CHECKS" "git-rows: the git row ran and passed"
assert_contains '| Pipe \| row | `printf x \| grep -q x` | pass | 0 |' "$CHECKS" "git-rows: an escaped-pipe row keeps its result"
assert_contains '| Kept fail | `exit 4` | fail | 4 |' "$CHECKS" "git-rows: a failed row keeps its exit code"
assert_contains '| Looks right | `verifier: open the page (PROXY)` | verifier |' "$CHECKS" "git-rows: the verifier row is kept"
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>/dev/null)"; rc=$?
assert_eq "1|checks: 3/4 pass, 1 verifier @ diff $hg (git rows only)" "$rc|$out" "git-rows: runs again on its own checks.md"

TASK="$TMP_ROOT/task-git-ok"
write_task "$TASK" '| Reads git | a | `git log -1 --format=%s \| grep -q init` |' '| Plain | b | `true` |'
bash "$RUNNER" "$TASK" "$GW" >/dev/null
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW")"; rc=$?
assert_eq "0|checks: 2/2 pass, 0 verifier @ diff $hg (git rows only)" "$rc|$out" "git-rows: all pass -> exit 0"

TASK="$TMP_ROOT/task-git-runs"
GSIDE2="$TMP_ROOT/git-side-2"
write_task "$TASK" "| Reads git | a | \`git log -1 --format=%s >> $GSIDE2\` |"
bash "$RUNNER" "$TASK" "$GW" >/dev/null
bash "$RUNNER" --git-rows "$TASK" "$GW" >/dev/null
assert_eq 2 "$(wc -l < "$GSIDE2" | tr -d ' ')" "git-rows: a git row executes again"

TASK="$TMP_ROOT/task-git-fail"
git_rows_task "$TASK" 'git log --oneline \| grep -q nothing-like-this'
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>/dev/null)"; rc=$?
assert_eq "1|checks: 2/4 pass, 1 verifier @ diff $hg (git rows only)" "$rc|$out" "git-rows: a failing git row fails the run (exit 1)"
assert_contains '| Reads git | `git log --oneline \| grep -q nothing-like-this` | fail | 1 |' "$(cat "$TASK/checks.md")" "git-rows: checks.md has the failed git row"

# Refusals: exit 2, no summary line, checks.md untouched, nothing executed.
TASK="$TMP_ROOT/task-git-none"
write_task "$TASK" '| Reads git | a | `git log -1` |'
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "git-rows: no checks.md -> exit 2"
assert_contains "full checks" "$(cat "$TMP_ROOT/err")" "git-rows: no checks.md -> tells to run the full checks"

TASK="$TMP_ROOT/task-git-stale"
git_rows_task "$TASK" 'git log -1'
echo more >> "$GW/a.txt"
before_md="$(cat "$TASK/checks.md")"; runs_before="$(gside_runs)"
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "git-rows: checks.md from another tree -> exit 2"
assert_contains "full checks" "$(cat "$TMP_ROOT/err")" "git-rows: hash mismatch -> tells to run the full checks"
assert_eq "$before_md" "$(cat "$TASK/checks.md")" "git-rows: a refusal leaves checks.md as it was"
assert_eq "$runs_before" "$(gside_runs)" "git-rows: a refusal runs nothing"
git -C "$GW" checkout -q a.txt; echo change >> "$GW/a.txt"

TASK="$TMP_ROOT/task-git-unstable"
git_rows_task "$TASK" 'git log -1'
sed -i.bak "1,/^# Checks/ s/@ diff $hg/@ diff $hg (changed during checks, was diff 000000000000)/" "$TASK/checks.md"
before_md="$(cat "$TASK/checks.md")"; runs_before="$(gside_runs)"
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "git-rows: checks.md of a run that changed during checks -> exit 2"
assert_contains "full checks" "$(cat "$TMP_ROOT/err")" "git-rows: a changed-during-checks run -> tells to run the full checks"
assert_eq "$before_md" "$(cat "$TASK/checks.md")" "git-rows: that refusal leaves checks.md as it was"
assert_eq "$runs_before" "$(gside_runs)" "git-rows: that refusal runs nothing"

TASK="$TMP_ROOT/task-git-changed"
git_rows_task "$TASK" 'git log -1'
write_task "$TASK" \
  '| Reads git | a | `git log -1` |' \
  "| Writes a side file | b | \`echo y >> $GSIDE\` |"
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "git-rows: a task.md row that differs from checks.md -> exit 2"
assert_contains "row 2" "$(cat "$TMP_ROOT/err")" "git-rows: the differing row is named"
write_task "$TASK" '| Reads git | a | `git log -1` |'
bash "$RUNNER" --git-rows "$TASK" "$GW" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "git-rows: a different row count -> exit 2"
bash "$RUNNER" --git-rows "$TASK" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "git-rows: missing worktree arg -> exit 2"

# ---- lint_checks / --lint ------------------------------------------------------

LINT_DIR="$PWD/fixtures/run-checks-lint"
# Args: <fixture name> -> sets LINT_OUT and LINT_RC
lint_fixture() { LINT_OUT="$(lint_checks < "$LINT_DIR/$1")"; LINT_RC=$?; }

lint_fixture clean.md
assert_eq "0|" "$LINT_RC|$LINT_OUT" "lint: clean table prints nothing, exit 0"

lint_fixture r1-duplicate.md
assert_eq '0|warn: rows 1, 3: same command "bash run-tests.sh" (runs once)' "$LINT_RC|$LINT_OUT" "lint R1: duplicate command is one warn, exit 0"

lint_fixture r2-fix.md
assert_eq '2|fail: row 1 "Lint fixes": tree-mutating command (--fix): it rewrites files while the checks run; use the read-only form, e.g. eslint without --fix' "$LINT_RC|$LINT_OUT" "lint R2: --fix fails, --fix-dry-run does not"

lint_fixture r2-write.md
assert_eq '2|fail: row 1 "Format writes": tree-mutating command (--write): it rewrites files while the checks run; use the read-only form, e.g. prettier --check' "$LINT_RC|$LINT_OUT" "lint R2: --write fails, --check does not"

lint_fixture r2-w-formatter.md
assert_eq '2|fail: row 1 "Format writes": tree-mutating command (-w with a formatter): it rewrites files while the checks run; use the read-only form, e.g. gofmt -l' "$LINT_RC|$LINT_OUT" "lint R2: -w with gofmt fails, grep -w does not"

lint_fixture r2-pnpm-install.md
assert_eq '2|fail: row 1 "Install": tree-mutating command (pnpm install without --frozen-lockfile): it can rewrite pnpm-lock.yaml; add --frozen-lockfile' "$LINT_RC|$LINT_OUT" "lint R2: pnpm install fails, with --frozen-lockfile does not"

lint_fixture verifier-mid.md
assert_eq "0|" "$LINT_RC|$LINT_OUT" "lint: a verifier row between command rows is clean, exit 0"

lint_fixture r3-backtick.md
assert_eq '2|fail: row 1 "Mixed": prose mixed into a command: bash would run the prose; make the cell one command, or a verifier: row' "$LINT_RC|$LINT_OUT" "lint R3: a backtick left in the command fails"

lint_fixture r3-verifier.md
assert_eq '2|fail: row 1 "Mixed": prose mixed into a command: bash would run the prose; make the cell one command, or a verifier: row' "$LINT_RC|$LINT_OUT" "lint R3: verifier: inside a command fails, a verifier: row with backticks does not"

lint_fixture r4-inline.md
R4_MSG='inline script in the command: untested code inside markdown; move it into a script file, or make the row a verifier:'
assert_eq "2|fail: row 1 \"Node\": $R4_MSG
fail: row 2 \"Eval\": $R4_MSG
fail: row 3 \"Py\": $R4_MSG
fail: row 4 \"Py3\": $R4_MSG
fail: row 5 \"Perl\": $R4_MSG
fail: row 6 \"Ruby\": $R4_MSG
fail: row 7 \"Heredoc\": $R4_MSG" "$LINT_RC|$LINT_OUT" "lint R4: each inline interpreter form and a heredoc fail, a script file does not"

lint_fixture r5-empty.md
assert_eq '2|fail: row 1 "Empty check": empty Check cell: write the command, or verifier: and what to observe
fail: row 2 "": empty Done means cell: name what the row proves' "$LINT_RC|$LINT_OUT" "lint R5: every empty cell is reported, not the first only"

lint_fixture r5-no-check-column.md
assert_eq '2|fail: task.md: the Done means table has no Check column' "$LINT_RC|$LINT_OUT" "lint R5: no Check column is one fail line"
lint_fixture r5-no-table.md
assert_eq '2|fail: task.md: no table under ## Done means' "$LINT_RC|$LINT_OUT" "lint R5: no table is one fail line"
lint_fixture r5-no-rows.md
assert_eq '2|fail: task.md: the Done means table has no rows' "$LINT_RC|$LINT_OUT" "lint R5: no rows is one fail line"

# The archive holds the lead's fixed version of this row; the fixture restores
# the text /delegate originally wrote.
lint_fixture real-meeting-triage.md
assert_eq '2|fail: row 4 "A test asserts task-template.md has the `Meeting:` field and an empty `## Triage` heading": prose mixed into a command: bash would run the prose; make the cell one command, or a verifier: row' "$LINT_RC|$LINT_OUT" "lint real: b-1207-meeting-triage fails row 4 only"

lint_fixture real-netapp-axios-cve.md
assert_eq "2|fail: row 6 \"No new lint errors vs origin/main (eslint without --fix; backend clean, frontend errors <= origin/main's 25)\": $R4_MSG" "$LINT_RC|$LINT_OUT" "lint real: b-1207-netapp-axios-cve fails row 6 only"

lint_fixture real-land-and-launch.md
assert_eq '0|warn: rows 1, 2, 3, 4: same command "bash run-tests.sh" (runs once)' "$LINT_RC|$LINT_OUT" "lint real: b-1207-land-and-launch warns rows 1-4, exit 0"

# --lint <task dir>
mkdir -p "$TMP_ROOT/lint-dir"
cp "$LINT_DIR/clean.md" "$TMP_ROOT/lint-dir/task.md"
out="$(bash "$RUNNER" --lint "$TMP_ROOT/lint-dir")"; rc=$?
assert_eq "0|" "$rc|$out" "--lint: clean task.md prints nothing, exit 0"
cp "$LINT_DIR/r2-fix.md" "$TMP_ROOT/lint-dir/task.md"
out="$(bash "$RUNNER" --lint "$TMP_ROOT/lint-dir")"; rc=$?
assert_eq "2|$(lint_checks < "$LINT_DIR/r2-fix.md")" "$rc|$out" "--lint: fail lines on stdout, exit 2"
bash "$RUNNER" --lint "$TMP_ROOT/missing" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "--lint: no task.md -> exit 2"
bash "$RUNNER" --lint >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "--lint: no task dir -> exit 2"

# ---- gate rows: workspace mapping, skips, base re-run of failing gates, --lint staleness ------------------

# A monorepo: frontend/ and backend/ workspaces plus a root file, all at local main.
GATE_LOG="$TMP_ROOT/gate-log"
make_gate_repo() {   # <dir>
  make_repo "$1"
  mkdir -p "$1/frontend/src" "$1/backend"
  echo f > "$1/frontend/src/app.ts"; echo b > "$1/backend/main.ts"; echo '{}' > "$1/pnpm-lock.yaml"
  git -C "$1" add -A && git -C "$1" commit -q -m ws
  git -C "$1" update-ref refs/heads/main HEAD
}
gate_task() {   # <task dir>: one gate row per workspace, each logging its name
  write_task "$1" \
    "| Gate frontend | a | \`gate frontend: echo frontend >> $GATE_LOG\` |" \
    "| Gate backend | a | \`gate backend: echo backend >> $GATE_LOG\` |" \
    '| Plain | b | `true` |'
}
GW1="$TMP_ROOT/gate-wt"
make_gate_repo "$GW1"

# One workspace changed: only its gate runs, the other is named as skipped, p/m excludes it.
echo x >> "$GW1/frontend/src/app.ts"
TASK="$TMP_ROOT/task-gate1"; gate_task "$TASK"; : > "$GATE_LOG"
out="$(bash "$RUNNER" "$TASK" "$GW1")"; rc=$?
hg1="$(diff_hash "$GW1")"
assert_eq "0|skip: gate backend (no changed file under backend)
checks: 2/2 pass, 0 verifier @ diff $hg1" "$rc|$out" "gate: change under frontend -> backend skipped and named, p/m excludes it"
assert_eq "frontend" "$(cat "$GATE_LOG")" "gate: only the mapped workspace's command ran, from the worktree root"
CHECKS="$(cat "$TASK/checks.md")"
assert_contains "| Gate backend | \`gate backend: echo backend >> $GATE_LOG\` | skip |" "$CHECKS" "gate: checks.md marks the skipped row skip"
assert_contains "| Gate frontend | \`gate frontend: echo frontend >> $GATE_LOG\` | pass | 0 |" "$CHECKS" "gate: checks.md marks the run row pass"

# Untracked and committed changes map too; deepest workspace wins.
git -C "$GW1" commit -q -am f; echo n > "$GW1/backend/new.ts"
: > "$GATE_LOG"; out="$(bash "$RUNNER" "$TASK" "$GW1")"
assert_eq "backend
frontend" "$(sort "$GATE_LOG")" "gate: committed change under frontend plus untracked file under backend -> both run"
assert_eq "checks: 3/3 pass, 0 verifier @ diff $(diff_hash "$GW1")" "$out" "gate: no skip line when nothing is skipped"
rm "$GW1/backend/new.ts"

# A root file (lockfile) runs ALL gates.
git -C "$GW1" reset -q --hard main
echo l >> "$GW1/pnpm-lock.yaml"
: > "$GATE_LOG"; out="$(bash "$RUNNER" "$TASK" "$GW1")"; rc=$?
assert_eq "0|checks: 3/3 pass, 0 verifier @ diff $(diff_hash "$GW1")" "$rc|$out" "gate: lockfile outside every workspace -> all gates run, no skip"
assert_eq "backend
frontend" "$(sort "$GATE_LOG")" "gate: lockfile change ran both workspace gates"

# Nothing changed: every gate skipped, named with the reason.
git -C "$GW1" checkout -q pnpm-lock.yaml
out="$(bash "$RUNNER" "$TASK" "$GW1")"; rc=$?
assert_eq "0|skip: gate frontend (no changed file under frontend)
skip: gate backend (no changed file under backend)
checks: 1/1 pass, 0 verifier @ diff $(diff_hash "$GW1")" "$rc|$out" "gate: no change -> both gates skipped with reasons"

# A root gate (.) runs only when a path lies outside the non-root workspaces; nested workspace: deepest wins.
mkdir -p "$GW1/frontend/e2e"; echo e > "$GW1/frontend/e2e/t.ts"
TASK="$TMP_ROOT/task-gate-nest"
write_task "$TASK" \
  "| G root | a | \`gate .: echo root >> $GATE_LOG\` |" \
  "| G fe | a | \`gate frontend: echo fe >> $GATE_LOG\` |" \
  "| G e2e | a | \`gate frontend/e2e: echo e2e >> $GATE_LOG\` |"
: > "$GATE_LOG"; out="$(bash "$RUNNER" "$TASK" "$GW1")"
assert_eq "e2e" "$(cat "$GATE_LOG")" "gate: a path under a nested workspace maps to the deepest one only"
assert_contains "skip: gate . (no changed file outside the workspaces)" "$out" "gate: root gate skipped with its reason"
assert_contains "skip: gate frontend (no changed file under frontend)" "$out" "gate: parent workspace skipped, the deepest took the path"
rm -rf "$GW1/frontend/e2e"

# Dedupe still holds: identical gate rows share one run; a gate row also dedupes against its bare command.
echo x >> "$GW1/frontend/src/app.ts"
TASK="$TMP_ROOT/task-gate-dedupe"
write_task "$TASK" \
  "| One | a | \`gate frontend: echo x >> $GATE_LOG\` |" \
  "| Two | a | \`gate frontend: echo x >> $GATE_LOG\` |" \
  "| Three | a | \`echo x >> $GATE_LOG\` |"
: > "$GATE_LOG"; out="$(bash "$RUNNER" "$TASK" "$GW1")"
assert_eq 1 "$(wc -l < "$GATE_LOG" | tr -d ' ')" "gate: identical commands in gate rows ran once"
assert_contains "checks: 3/3 pass" "$out" "gate: deduped gate rows still counted"

# --git-rows keeps a skip row: no exit 2, skip stays out of p/m, skip line printed again.
TASK="$TMP_ROOT/task-gate-git"
write_task "$TASK" \
  "| Gate frontend | a | \`gate frontend: echo frontend >> $GATE_LOG\` |" \
  "| Gate backend | a | \`gate backend: echo backend >> $GATE_LOG\` |" \
  '| Reads git | b | `git log --oneline \| grep -q init` |'
bash "$RUNNER" "$TASK" "$GW1" >/dev/null
: > "$GATE_LOG"; out="$(bash "$RUNNER" --git-rows "$TASK" "$GW1" 2>&1)"; rc=$?
assert_eq "0|skip: gate backend (no changed file under backend)
checks: 2/2 pass, 0 verifier @ diff $(diff_hash "$GW1") (git rows only)" "$rc|$out" "gate git-rows: skip row kept, exit 0, not a full rerun"
assert_eq 0 "$(wc -l < "$GATE_LOG" | tr -d ' ')" "gate git-rows: a non-git gate row is not rerun"
assert_contains "| skip |" "$(cat "$TASK/checks.md")" "gate git-rows: checks.md keeps the skip row"
git -C "$GW1" checkout -q frontend/src/app.ts

# ---- failing gates re-run on the merge-base: failing on main vs broken by the change ----------

# Two workspaces whose gates grep a file for "good"; each gate logs the directory it ran in.
BASE_LOG_FE="$TMP_ROOT/base-log-fe"; BASE_LOG_BE="$TMP_ROOT/base-log-be"
make_base_repo() {   # <dir> <backend/main.ts content on main>
  make_repo "$1"
  mkdir -p "$1/frontend" "$1/backend"
  echo good > "$1/frontend/app.ts"; echo "$2" > "$1/backend/main.ts"
  git -C "$1" add -A && git -C "$1" commit -q -m ws
  git -C "$1" update-ref refs/heads/main HEAD
}
base_task() {   # <task dir>
  write_task "$1" \
    "| Gate frontend | a | \`gate frontend: pwd >> $BASE_LOG_FE; grep -q good frontend/app.ts\` |" \
    "| Gate backend | a | \`gate backend: pwd >> $BASE_LOG_BE; grep -q good backend/main.ts\` |"
}
BW1="$TMP_ROOT/base-wt1"; make_base_repo "$BW1" good
BT1="$TMP_ROOT/base-task1"; base_task "$BT1"
BSHA="$(git -C "$BW1" rev-parse main)"; B12="${BSHA:0:12}"
echo more >> "$BW1/frontend/app.ts"; echo broken > "$BW1/backend/main.ts"
: > "$BASE_LOG_FE"; : > "$BASE_LOG_BE"
out="$(bash "$RUNNER" "$BT1" "$BW1" 2>&1)"; rc=$?
assert_eq "1|base: gate backend broken by the change (passes on base $B12)
checks: 1/2 pass, 0 verifier @ diff $(diff_hash "$BW1")" "$rc|$out" "base (a): a gate that passes on base is broken by the change, labelled, exit 1"
assert_eq 1 "$(wc -l < "$BASE_LOG_FE" | tr -d ' ')" "base (a): the passing gate was not re-run on base"
assert_eq 2 "$(wc -l < "$BASE_LOG_BE" | tr -d ' ')" "base (a): the failing gate re-ran once on base"
BASE_RUN_DIR="$(sed -n 2p "$BASE_LOG_BE")"
[ "$BASE_RUN_DIR" != "$BW1" ] && [ "$BASE_RUN_DIR" != "$(sed -n 1p "$BASE_LOG_BE")" ] && ok "base (a): the re-run ran in another directory" || bad "base (a): the re-run ran in $BASE_RUN_DIR"
BC="$(cat "$BT1/checks.md")"
assert_contains "Base: $BSHA" "$BC" "base: checks.md records the full base sha"
assert_contains "base: gate backend broken by the change (passes on base $B12)" "$BC" "base (a): checks.md has the label"
[ ! -d "$BASE_RUN_DIR" ] && ok "base (d): the temporary worktree directory is gone" || bad "base (d): $BASE_RUN_DIR still exists"
assert_eq 1 "$(git -C "$BW1" worktree list | wc -l | tr -d ' ')" "base (d): git worktree list holds only the task worktree"
# (c) a second run reuses base.md: the failing gate is not run on base again.
[ -f "$BT1/base.md" ] && ok "base (c): base.md written" || bad "base (c): no base.md"
out="$(bash "$RUNNER" "$BT1" "$BW1" 2>&1)"; rc=$?
assert_eq 3 "$(wc -l < "$BASE_LOG_BE" | tr -d ' ')" "base (c): the second run reused base.md (only the worktree run was added)"
assert_eq "$BW1" "$(sed -n 3p "$BASE_LOG_BE")" "base (c): the added run is the task worktree's"
assert_contains "base: gate backend broken by the change (passes on base $B12)" "$out" "base (c): the cached result is labelled again"

# (b) a gate already failing on main: labelled, counted as a fail until accepted.
BW2="$TMP_ROOT/base-wt2"; make_base_repo "$BW2" nope
BT2="$TMP_ROOT/base-task2"; base_task "$BT2"
B2="$(git -C "$BW2" rev-parse main)"; B212="${B2:0:12}"
echo more >> "$BW2/frontend/app.ts"; echo still-nope > "$BW2/backend/main.ts"
out="$(bash "$RUNNER" "$BT2" "$BW2" 2>&1)"; rc=$?
assert_eq "1|base: gate backend failing on main (also fails on base $B212)
checks: 1/2 pass, 0 verifier @ diff $(diff_hash "$BW2")" "$rc|$out" "base (b): failing on main is labelled and still a fail"
assert_contains "base: gate backend failing on main (also fails on base $B212)" "$(cat "$BT2/checks.md")" "base (b): checks.md has the label"
printf '\n## Gate\naccepted failing on main: backend @ %s\n' "$B212" >> "$BT2/task.md"
out="$(bash "$RUNNER" "$BT2" "$BW2" 2>&1)"; rc=$?
assert_eq "0|skip: gate backend (failing on main, accepted at $B212)
base: gate backend failing on main (also fails on base $B212)
checks: 1/1 pass, 0 verifier @ diff $(diff_hash "$BW2")" "$rc|$out" "base (b): with the accept line it is a skip outside p/m"
assert_contains "| Gate backend | \`gate backend: pwd >> $BASE_LOG_BE; grep -q good backend/main.ts\` | skip |" "$(cat "$BT2/checks.md")" "base (b): checks.md marks the accepted row skip"
out="$(bash "$RUNNER" --git-rows "$BT2" "$BW2" 2>&1)"; rc=$?
assert_contains "skip: gate backend (failing on main, accepted at $B212)" "$out" "base (b): --git-rows keeps the accepted skip"
# an accept line for another sha does not count
sed -i.bak "s/@ $B212/@ 000000000000/" "$BT2/task.md"; rm -f "$BT2/task.md.bak"
bash "$RUNNER" "$BT2" "$BW2" >/dev/null 2>&1; rc=$?
assert_eq 1 "$rc" "base (b): an accept line for another base sha does not accept"
# passing gates never create a worktree: no failing gate, no base.md.
BW3="$TMP_ROOT/base-wt3"; make_base_repo "$BW3" good
BT3="$TMP_ROOT/base-task3"; base_task "$BT3"
echo more >> "$BW3/backend/main.ts"
out="$(bash "$RUNNER" "$BT3" "$BW3" 2>&1)"; rc=$?
assert_eq "0|skip: gate frontend (no changed file under frontend)
checks: 1/1 pass, 0 verifier @ diff $(diff_hash "$BW3")" "$rc|$out" "base: all gates pass -> no base line"
[ ! -f "$BT3/base.md" ] && ok "base: all gates pass -> no base.md" || bad "base: base.md written without a failing gate"
# a failing non-gate row never triggers a base run
BT4="$TMP_ROOT/base-task4"; write_task "$BT4" '| Plain | a | `false` |'
bash "$RUNNER" "$BT4" "$BW3" >/dev/null 2>&1
[ ! -f "$BT4/base.md" ] && ok "base: a failing non-gate row has no base run" || bad "base: base.md written for a non-gate row"
# (e) --baseline is gone
bash "$RUNNER" --baseline "$BT1" "$BW1" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "base (e): --baseline is rejected as usage"
case "$(bash "$RUNNER" --baseline "$BT1" "$BW1" 2>&1)" in *--baseline*) bad "base (e): usage still names --baseline" ;; *) ok "base (e): usage no longer names --baseline" ;; esac
# frozen install per lockfile dir whose node_modules exists in the task worktree
BW5="$TMP_ROOT/base-wt5"; make_base_repo "$BW5" good
printf 'node_modules\n' > "$BW5/.gitignore"; echo l > "$BW5/frontend/pnpm-lock.yaml"; echo l > "$BW5/backend/package-lock.json"
git -C "$BW5" add -A && git -C "$BW5" commit -q -m locks && git -C "$BW5" update-ref refs/heads/main HEAD
mkdir -p "$BW5/frontend/node_modules"; echo y > "$BW5/frontend/node_modules/x"
STUBS="$TMP_ROOT/stubs"; mkdir -p "$STUBS"; INSTALL_LOG="$TMP_ROOT/install-log"; : > "$INSTALL_LOG"
for pm in pnpm npm; do printf '#!/bin/sh\necho "%s $PWD $*" >> "%s"\n' "$pm" "$INSTALL_LOG" > "$STUBS/$pm"; chmod +x "$STUBS/$pm"; done
BT5="$TMP_ROOT/base-task5"; base_task "$BT5"; echo broken > "$BW5/backend/main.ts"
PATH="$STUBS:$PATH" bash "$RUNNER" "$BT5" "$BW5" >/dev/null 2>&1
assert_eq 1 "$(wc -l < "$INSTALL_LOG" | tr -d ' ')" "base install: only the lockfile dir with node_modules is installed"
assert_contains "pnpm " "$(cat "$INSTALL_LOG")" "base install: pnpm for pnpm-lock.yaml"
assert_contains "install --frozen-lockfile --prefer-offline" "$(cat "$INSTALL_LOG")" "base install: frozen, offline-preferred"
case "$(cat "$INSTALL_LOG")" in *"$BW5/frontend"*) bad "base install: ran in the task worktree" ;; *"/frontend pnpm"*|*"pnpm "*"/frontend "*) ok "base install: ran in the base worktree's frontend dir" ;; *) bad "base install: wrong dir: $(cat "$INSTALL_LOG")" ;; esac

# --lint: a gate command that no longer resolves in a manifest fails.
LW="$TMP_ROOT/lint-wt"; mkdir -p "$LW/frontend" "$LW/svc"
echo '{"scripts":{"lint":"x","frontend:check":"x"}}' > "$LW/package.json"
echo '{"scripts":{"test":"x"}}' > "$LW/frontend/package.json"
printf 'build:\n\ttrue\n' > "$LW/svc/Makefile"
printf 'check:\n  true\n' > "$LW/justfile"
LT="$TMP_ROOT/lint-gate"; mkdir -p "$LT"
lint_gate() {   # <check cell>... -> LINT_OUT, LINT_RC for a task whose Worktree is $LW
  { printf '# t\n\nRepo: /nonexistent | Worktree: %s\n\n## Done means\n\n| Done means | Proves | Check |\n|---|---|---|\n' "$LW"
    for c in "$@"; do printf '| Gate | a | `%s` |\n' "$c"; done
  } > "$LT/task.md"
  LINT_OUT="$(bash "$RUNNER" --lint "$LT")"; LINT_RC=$?
}
lint_gate 'gate frontend: pnpm run frontend:check' 'gate frontend: cd frontend && npm run test' 'gate .: just check && cd svc && make build'
assert_eq "0|" "$LINT_RC|$LINT_OUT" "lint gate: existing scripts and targets resolve, exit 0"
lint_gate 'gate frontend: cd frontend && pnpm run lint && pnpm run test'
assert_eq 2 "$LINT_RC" "lint gate: a script missing from that dir's manifest fails, exit 2"
assert_contains 'fail: row 1 "Gate": gate command not found in a manifest: pnpm run lint (in frontend)' "$LINT_OUT" "lint gate: names the stale segment and its dir"
lint_gate 'gate svc: cd svc && make deploy'
assert_contains 'fail: row 1 "Gate": gate command not found in a manifest: make deploy (in svc)' "$LINT_OUT" "lint gate: a missing make target fails"
lint_gate 'gate .: just nope'
assert_contains 'fail: row 1 "Gate": gate command not found in a manifest: just nope (in .)' "$LINT_OUT" "lint gate: a missing just target fails"
lint_gate 'gate frontend: cd nodir && pnpm run test'
assert_contains 'fail: row 1 "Gate": gate command not found in a manifest: pnpm run test (in nodir)' "$LINT_OUT" "lint gate: a manifest-less dir fails"
lint_gate 'gate .: echo hi && ./script.sh'
assert_eq "0|" "$LINT_RC|$LINT_OUT" "lint gate: segments of another form are not checked"
# Falls back to Repo: when task.md has no Worktree.
{ printf '# t\n\nRepo: %s\n\n## Done means\n\n| Done means | Proves | Check |\n|---|---|---|\n| Gate | a | `gate .: pnpm run missing` |\n' "$LW"; } > "$LT/task.md"
out="$(bash "$RUNNER" --lint "$LT")"; rc=$?
assert_contains "pnpm run missing" "$out" "lint gate: Repo: used when there is no Worktree:"
assert_eq 2 "$rc" "lint gate: stale command with Repo: only -> exit 2"

# ---- the repo gate row: one row, resolved by the diff ----------------------------------

# Checks never read or write the user's proposals and never call the model.
export GATE_PROPOSALS_DIR="$TMP_ROOT/gate-proposals"; mkdir -p "$GATE_PROPOSALS_DIR"
RG_MARK="$TMP_ROOT/rg-backend-ran"
# A monorepo whose CLAUDE.md ## Verify lists frontend and backend.
make_verify_repo() {   # <dir> <frontend cmd> <backend cmd>
  make_gate_repo "$1"
  printf '# Repo\n\n## Verify\n\n- frontend: %s\n- backend: %s\n' "$2" "$3" > "$1/CLAUDE.md"
  git -C "$1" add -A && git -C "$1" commit -q -m verify
  git -C "$1" update-ref refs/heads/main HEAD
}
repo_gate_task() {   # <task dir> <repo> [extra row]
  write_task "$1" '| Repo gate | a | `repo gate` |' '| Plain | b | `true` |' ${3:+"$3"}
  sed -i.bak "1a\\
\\
Repo: $2 | Worktree: $2" "$1/task.md"; rm -f "$1/task.md.bak"
}

RG1="$TMP_ROOT/rg-wt"
make_verify_repo "$RG1" "echo frontend >> $GATE_LOG" "touch $RG_MARK"
repo_gate_task "$TMP_ROOT/task-rg1" "$RG1"
rm -f "$RG_MARK"; : > "$GATE_LOG"
echo x >> "$RG1/frontend/src/app.ts"
out="$(bash "$RUNNER" "$TMP_ROOT/task-rg1" "$RG1")"; rc=$?
hrg="$(diff_hash "$RG1")"
assert_eq "0|checks: 2/2 pass, 0 verifier @ diff $hrg" "$rc|$out" "repo gate: frontend-only diff runs the frontend gate and the plain row, no skip line"
assert_eq "frontend" "$(cat "$GATE_LOG")" "repo gate: the touched workspace's gate ran"
[ ! -e "$RG_MARK" ] && ok "repo gate: no backend command ran (marker absent)" || bad "repo gate: the backend command ran"
RGC="$(cat "$TMP_ROOT/task-rg1/checks.md")"
case "$RGC" in *backend*) bad "repo gate: checks.md has a backend row: $RGC" ;; *) ok "repo gate: checks.md has no backend row" ;; esac
assert_contains "| Gate frontend | \`gate frontend: echo frontend >> $GATE_LOG\` | pass | 0 |" "$RGC" "repo gate: the expanded row is the old gate row, label Gate <ws>"

# --git-rows after a commit that changes nothing: the expansion matches checks.md, no exit 2.
git -C "$RG1" add -A && git -C "$RG1" commit -q -m same
out="$(bash "$RUNNER" --git-rows "$TMP_ROOT/task-rg1" "$RG1" 2>&1)"; rc=$?
assert_eq "0|checks: 2/2 pass, 0 verifier @ diff $hrg (git rows only)" "$rc|$out" "repo gate git-rows: after a no-op commit, exit 0 not 2"

# A repo gate row whose gate resolves to nothing fails, never passes vacuously.
RG3="$TMP_ROOT/rg-wt3"; make_gate_repo "$RG3"
repo_gate_task "$TMP_ROOT/task-rg3" "$RG3"
echo z >> "$RG3/frontend/src/app.ts"
out="$(bash "$RUNNER" "$TMP_ROOT/task-rg3" "$RG3" 2>&1)"; rc=$?
assert_eq 1 "$rc" "repo gate: a gate that resolves to nothing -> failing row, exit 1"
assert_contains "| Repo gate | \`repo gate\` | fail |" "$(cat "$TMP_ROOT/task-rg3/checks.md")" "repo gate: checks.md shows the unresolved row as fail"

# --lint: the repo gate row passes; a table without it fails when the repo has a gate.
lint_rg() {   # <repo> <check cell>... -> LINT_OUT, LINT_RC
  { printf '# t\n\nRepo: %s | Worktree: %s\n\n## Done means\n\n| Done means | Proves | Check |\n|---|---|---|\n' "$1" "$1"; shift
    for c in "$@"; do printf '| Row | a | `%s` |\n' "$c"; done
  } > "$LT/task.md"
  LINT_OUT="$(bash "$RUNNER" --lint "$LT")"; LINT_RC=$?
}
lint_rg "$RG1" 'repo gate' 'true'
assert_eq "0|" "$LINT_RC|$LINT_OUT" "lint repo gate: the repo gate row is accepted"
lint_rg "$RG1" 'true'
assert_eq 2 "$LINT_RC" "lint repo gate: no repo gate row while the repo has a gate -> exit 2"
assert_contains "fail:" "$LINT_OUT" "lint repo gate: says fail"
assert_contains "repo gate" "$LINT_OUT" "lint repo gate: names the missing row"
lint_rg "$RG3" 'true'
assert_eq "0|" "$LINT_RC|$LINT_OUT" "lint repo gate: a repo with no gate and no repo gate row lints clean"
lint_rg "$RG3" 'repo gate'
assert_eq 2 "$LINT_RC" "lint repo gate: a repo gate row with no gate to resolve -> exit 2"
RG4="$TMP_ROOT/rg-wt4"
make_verify_repo "$RG4" "pnpm run missing" "true"
echo '{"scripts":{"other":"x"}}' > "$RG4/package.json"
lint_rg "$RG4" 'repo gate'
assert_eq 2 "$LINT_RC" "lint repo gate: R6 applies to the resolved commands"
assert_contains "pnpm run missing" "$LINT_OUT" "lint repo gate: names the unresolvable script"

# ---- the gate lives in task.md ## Gate: the shared proposal and CLAUDE.md never decide a running task ----

# parse_checks and the Done means parsers are not confused by a ## Gate section.
GATE_FIXTURE="$NORMAL_FIXTURE
## Gate
source: CLAUDE.md ## Verify
- frontend: bun test
accepted failing on main: backend @ 0123456789ab
"
assert_eq "Tests pass${TAB}bun test
Lint clean${TAB}bun run lint" "$(printf '%s' "$GATE_FIXTURE" | parse_checks)" "## Gate: parse_checks ignores a ## Gate section after the table"
GATE_FIXTURE2="$(printf '%s' "$NORMAL_FIXTURE" | sed '/^| Lint clean/a\
\
## Gate\
- frontend: bun test')"
assert_eq "Tests pass${TAB}bun test
Lint clean${TAB}bun run lint" "$(printf '%s\n' "$GATE_FIXTURE2" | parse_checks)" "## Gate: parse_checks ignores a ## Gate section right after the table"

gate_task_md() {   # <task dir> <repo> <section line>...: a repo gate task whose task.md has a ## Gate section
  local dir="$1" repo="$2" line; shift 2
  repo_gate_task "$dir" "$repo"
  { while IFS= read -r line; do
      if [ "$line" = "## Status" ]; then echo "## Gate"; printf '%s\n' "$@"; echo; fi
      printf '%s\n' "$line"
    done < "$dir/task.md"
  } > "$dir/task.md.new" && mv "$dir/task.md.new" "$dir/task.md"
}
TG="$TMP_ROOT/tg-wt"
make_verify_repo "$TG" "echo WRONG-frontend >> $GATE_LOG" "echo WRONG-backend >> $GATE_LOG"
gate_task_md "$TMP_ROOT/task-tg" "$TG" "source: CLAUDE.md ## Verify" "- frontend: echo frontend >> $GATE_LOG" "- backend: echo backend >> $GATE_LOG" "accepted failing on main: backend @ 0123456789ab"
run_tg() {   # run the checks of task-tg after touching frontend; prints the gate log
  : > "$GATE_LOG"; echo t >> "$TG/frontend/src/app.ts"
  TG_OUT="$(bash "$RUNNER" "$TMP_ROOT/task-tg" "$TG" 2>&1)"; TG_RC=$?
  TG_LOG="$(cat "$GATE_LOG")"
}
run_tg
assert_eq "0|frontend" "$TG_RC|$TG_LOG" "## Gate: the task.md gate runs, the CLAUDE.md commands do not; non '- ' lines ignored"
rm -rf "$GATE_PROPOSALS_DIR"; run_tg
assert_eq "0|frontend" "$TG_RC|$TG_LOG" "## Gate: proposal dir deleted -> same checks"
mkdir -p "$GATE_PROPOSALS_DIR"; : > "$GATE_PROPOSALS_DIR/anything.md"; run_tg
assert_eq "0|frontend" "$TG_RC|$TG_LOG" "## Gate: proposal file emptied -> same checks"
printf 'source: hand edit\n- frontend: echo HAND >> %s\n- backend: echo HAND >> %s\n' "$GATE_LOG" "$GATE_LOG" > "$GATE_PROPOSALS_DIR/anything.md"
printf '# Repo\n\n## Verify\n\n- frontend: echo HAND >> %s\n' "$GATE_LOG" > "$TG/CLAUDE.md"
git -C "$TG" add -A && git -C "$TG" commit -q -m hand && git -C "$TG" update-ref refs/heads/main HEAD; run_tg
assert_eq "0|frontend" "$TG_RC|$TG_LOG" "## Gate: proposal and CLAUDE.md hand-edited to other commands -> same checks"
git -C "$TG" rm -q CLAUDE.md && git -C "$TG" commit -q -m gone && git -C "$TG" update-ref refs/heads/main HEAD; run_tg
assert_eq "0|frontend" "$TG_RC|$TG_LOG" "## Gate: CLAUDE.md gone -> same checks"
git -C "$TG" add -A && git -C "$TG" commit -q -m same
: > "$GATE_LOG"
out="$(bash "$RUNNER" --git-rows "$TMP_ROOT/task-tg" "$TG" 2>&1)"; rc=$?
assert_eq "0|" "$rc|$(cat "$GATE_LOG")" "## Gate: --git-rows reads the task.md gate too (nothing re-run)"

# --lint reads the task.md gate: R6 on its commands, R7 when it exists and the table has no repo gate row.
lint_tg() {   # <repo> <yes: table has a repo gate row | no> <gate lines...> -> LINT_OUT, LINT_RC
  local repo="$1" withrow="$2"; shift 2
  { printf '# t\n\nRepo: %s | Worktree: %s\n\n## Done means\n\n| Done means | Proves | Check |\n|---|---|---|\n' "$repo" "$repo"
    printf '| Row | a | `true` |\n'
    [ "$withrow" = yes ] && printf '| Gate | a | `%s` |\n' "$REPO_GATE"
    printf '\n## Gate\nsource: CLAUDE.md ## Verify\n'; printf '%s\n' "$@"
  } > "$LT/task.md"
  LINT_OUT="$(bash "$RUNNER" --lint "$LT")"; LINT_RC=$?
}
TL="$TMP_ROOT/tl-wt"; make_gate_repo "$TL"   # no CLAUDE.md gate, no proposal: only task.md has one
echo '{"scripts":{"other":"x"}}' > "$TL/package.json"
lint_tg "$TL" yes "- .: pnpm run missing"
assert_eq "2" "$LINT_RC" "lint ## Gate: the repo gate row resolves from task.md; R6 fails on its command"
lint_tg "$TL" no "- .: true"
assert_contains "no \`repo gate\` row" "$LINT_OUT" "lint ## Gate: R7 fires from the task.md gate (the repo itself has none)"
assert_eq "2" "$LINT_RC" "lint ## Gate: R7 -> exit 2"

# A ## Gate section with no '- <ws>: <cmd>' line fails the repo gate row, never passes.
TE="$TMP_ROOT/te-wt"; make_verify_repo "$TE" "true" "true"
gate_task_md "$TMP_ROOT/task-te" "$TE" "source: CLAUDE.md ## Verify" "accepted failing on main: backend @ 0123456789ab"
echo t >> "$TE/frontend/src/app.ts"
out="$(bash "$RUNNER" "$TMP_ROOT/task-te" "$TE" 2>&1)"; rc=$?
assert_eq 1 "$rc" "## Gate: a section with no '- <ws>: <cmd>' line fails the repo gate row (exit 1)"
assert_contains "| Repo gate | \`repo gate\` | fail |" "$(cat "$TMP_ROOT/task-te/checks.md")" "## Gate: checks.md shows the unresolved row as fail"

# A legacy task.md (no ## Gate): the gate is resolved once, written after the Done means table, then read from task.md only.
TL2="$TMP_ROOT/tl2-wt"
make_verify_repo "$TL2" "echo frontend >> $GATE_LOG" "echo backend >> $GATE_LOG"
repo_gate_task "$TMP_ROOT/task-tl2" "$TL2"
: > "$GATE_LOG"; echo t >> "$TL2/frontend/src/app.ts"
out="$(bash "$RUNNER" "$TMP_ROOT/task-tl2" "$TL2" 2>&1)"; rc=$?
assert_eq "0|frontend" "$rc|$(cat "$GATE_LOG")" "legacy ## Gate: the first run resolves and runs the gate"
TLMD="$(cat "$TMP_ROOT/task-tl2/task.md")"
assert_contains "## Gate
source: CLAUDE.md ## Verify
- frontend: echo frontend >> $GATE_LOG
- backend: echo backend >> $GATE_LOG

## Status" "$TLMD" "legacy ## Gate: written after the Done means table with the source line and every workspace"
printf '# Repo\n\n## Verify\n\n- frontend: echo OTHER >> %s\n' "$GATE_LOG" > "$TL2/CLAUDE.md"
git -C "$TL2" add -A && git -C "$TL2" commit -q -m other && git -C "$TL2" update-ref refs/heads/main HEAD
: > "$GATE_LOG"; echo u >> "$TL2/frontend/src/app.ts"
out="$(bash "$RUNNER" "$TMP_ROOT/task-tl2" "$TL2" 2>&1)"; rc=$?
assert_eq "0|frontend" "$rc|$(cat "$GATE_LOG")" "legacy ## Gate: the second run reads the section, not the changed CLAUDE.md"
assert_eq 1 "$(grep -c '^## Gate' "$TMP_ROOT/task-tl2/task.md")" "legacy ## Gate: the section is written once"

# A legacy task.md whose repo has only a header-less (pre-change) proposal, classifier off: rediscovery cannot
# run, so the running task keeps the proposal's gate as it is and writes it into task.md once.
TL3="$TMP_ROOT/tl3-wt"; make_gate_repo "$TL3"
TL3REAL="$(cd "$TL3" && pwd -P)"
TL3PROP="$GATE_PROPOSALS_DIR/$(basename "$TL3REAL")-$(printf '%s\n' "$TL3REAL" | shasum | cut -c1-12).md"
mkdir -p "$GATE_PROPOSALS_DIR"
printf '## Verify\n\n- frontend: echo kept >> %s\n' "$GATE_LOG" > "$TL3PROP"
repo_gate_task "$TMP_ROOT/task-tl3" "$TL3"
: > "$GATE_LOG"; echo t >> "$TL3/frontend/src/app.ts"
out="$(bash "$RUNNER" "$TMP_ROOT/task-tl3" "$TL3" 2>&1)"; rc=$?
assert_eq "0|kept" "$rc|$(cat "$GATE_LOG")" "legacy ## Gate: a header-less proposal and no classifier -> the running task keeps the proposal's gate"
assert_contains "## Gate
source: proposal $TL3PROP (kept for a running task, not regenerated)
- frontend: echo kept >> $GATE_LOG" "$(cat "$TMP_ROOT/task-tl3/task.md")" "legacy ## Gate: the kept proposal is written into task.md with its source"
rm -f "$TL3PROP"; : > "$GATE_LOG"; echo u >> "$TL3/frontend/src/app.ts"
out="$(bash "$RUNNER" "$TMP_ROOT/task-tl3" "$TL3" 2>&1)"; rc=$?
assert_eq "0|kept" "$rc|$(cat "$GATE_LOG")" "legacy ## Gate: the kept gate then reads task.md only (proposal deleted)"

# ---- --rebased: after `git rebase main`, only what the diff or the rebased-in main commits touch re-runs ----

# Workspaces a, b, c (gate rows log their name) plus a root file; the change is in a.
rb_setup() {   # <name> -> RBW (worktree), RBT (task dir): the change committed, full checks run on it
  RBW="$TMP_ROOT/rb-$1-wt"; RBT="$TMP_ROOT/task-rb-$1"
  make_repo "$RBW"
  mkdir -p "$RBW/a" "$RBW/b" "$RBW/c"; echo a > "$RBW/a/f"; echo b > "$RBW/b/f"; echo c > "$RBW/c/f"; echo r > "$RBW/root.txt"
  git -C "$RBW" add -A && git -C "$RBW" commit -q -m ws && git -C "$RBW" update-ref refs/heads/main HEAD
  write_task "$RBT" \
    "| Gate a | a | \`gate a: echo a >> $GATE_LOG\` |" \
    "| Gate b | a | \`gate b: echo b >> $GATE_LOG\` |" \
    "| Gate c | a | \`gate c: echo c >> $GATE_LOG\` |" \
    "| Plain | b | \`echo plain >> $GATE_LOG\` |" \
    '| Reads git | c | `git log --oneline \| grep -q ws` |'
  echo x >> "$RBW/a/f"
  bash "$RUNNER" "$RBT" "$RBW" >/dev/null 2>&1
  git -C "$RBW" commit -q -am change
}
rb_main_commit() {   # <file>: a commit on local main touching <file>, then rebase the work branch onto it
  git -C "$RBW" checkout -q main && echo m >> "$RBW/$1" && git -C "$RBW" commit -q -am "main $1" \
    && git -C "$RBW" checkout -q work && git -C "$RBW" rebase -q main
}
rb_run() {   # run --rebased; sets RB_OUT, RB_RC, RB_LOG (sorted names of what ran)
  : > "$GATE_LOG"
  RB_OUT="$(bash "$RUNNER" --rebased "$RBT" "$RBW" 2>"$TMP_ROOT/rb-err")"; RB_RC=$?
  RB_LOG="$(sort "$GATE_LOG" | tr '\n' ' ')"
}

# (1) same base (a commit that changed nothing new from main): git rows only, no gate or plain re-run.
rb_setup same
rb_run
assert_eq "0|" "$RB_RC|$RB_LOG" "rebased: same base -> nothing but git rows ran"
assert_contains "(git rows only)" "$RB_OUT" "rebased: same base -> the --git-rows summary"

# (2) main commit in b: a (diff) and b (main touched it) re-run, c has no row; plain re-runs.
rb_setup b
rb_main_commit b/f
rb_run
assert_eq "a b plain " "$RB_LOG" "rebased: main touched b -> gates a and b and the plain row re-run, c not"
assert_eq 0 "$RB_RC" "rebased: new base -> exit 0"
assert_eq "checks: 4/4 pass, 0 verifier @ diff $(diff_hash "$RBW") (after rebase: 1 gates reused)" "$(printf '%s\n' "$RB_OUT" | tail -n 1)" "rebased: summary keeps the prefix and ends with the reused count"
assert_contains "Base: $(git -C "$RBW" merge-base HEAD main)" "$(cat "$RBT/checks.md")" "rebased: checks.md records the new Base"
assert_contains "| Gate b |" "$(cat "$RBT/checks.md")" "rebased: checks.md has the newly run gate b"

# (3) main commit in c: a and c re-run, b reused (not run).
rb_setup c
rb_main_commit c/f
rb_run
assert_eq "a c plain " "$RB_LOG" "rebased: main touched c -> gates a and c re-run, b not"
assert_contains "(after rebase: 1 gates reused)" "$RB_OUT" "rebased: one gate reused"
assert_contains "Base: $(git -C "$RBW" merge-base HEAD main)" "$(cat "$RBT/checks.md")" "rebased: checks.md Base is the new merge-base"
assert_contains "@ diff $(diff_hash "$RBW")" "$(cat "$RBT/checks.md")" "rebased: checks.md has the new diff hash"
# a second --rebased now has the same base: git rows only
rb_run
assert_eq "0|" "$RB_RC|$RB_LOG" "rebased: a second run on the new base is git rows only"

# (4) main commit on a root file: all gates re-run, nothing reused.
rb_setup root
rb_main_commit root.txt
rb_run
assert_eq "a b c plain " "$RB_LOG" "rebased: main touched a root file -> all gates re-run"
assert_contains "(after rebase: 0 gates reused)" "$RB_OUT" "rebased: nothing reused"

# (5) a task.md row that differs from checks.md refuses.
rb_setup fail
rb_main_commit b/f
sed -i.bak "s|gate a: echo a >> $GATE_LOG|gate a: exit 3|" "$RBT/task.md"; rm "$RBT/task.md.bak"
rb_run
assert_eq 2 "$RB_RC" "rebased: a changed row vs checks.md -> exit 2"
assert_eq "" "$RB_LOG" "rebased: a refusal runs nothing"

# (6) refusals: no checks.md, no Base line.
rb_setup nomd
rm "$RBT/checks.md"; rb_main_commit b/f; rb_run
assert_eq "2|" "$RB_RC|$RB_LOG" "rebased: no checks.md -> exit 2, nothing run"
assert_contains "full checks" "$(cat "$TMP_ROOT/rb-err")" "rebased: no checks.md -> tells to run the full checks"
rb_setup nobase
sed -i.bak '/^Base: /d' "$RBT/checks.md"; rm "$RBT/checks.md.bak"; rb_main_commit b/f; rb_run
assert_eq "2|" "$RB_RC|$RB_LOG" "rebased: no Base line -> exit 2, nothing run"
assert_contains "full checks" "$(cat "$TMP_ROOT/rb-err")" "rebased: no Base line -> tells to run the full checks"

bash "$RUNNER" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "usage: no args -> exit 2"
bash "$RUNNER" "$TMP_ROOT/missing" "$WT" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "usage: no task.md -> exit 2"

echo
echo "test-run-checks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
