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

# Make a repo with one commit and origin/main at it.
# Args: <dir>
make_repo() {
  local dir="$1"
  git init -q "$dir"
  git -C "$dir" config user.email t@t
  git -C "$dir" config user.name t
  echo one > "$dir/a.txt"
  git -C "$dir" add a.txt
  git -C "$dir" commit -q -m init
  git -C "$dir" update-ref refs/remotes/origin/main HEAD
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

# Rebase onto a newer origin/main that touches other files: same diff text,
# new base. A pass from before the rebase must not match the rebased tree.
REBASED="$TMP_ROOT/rebased"
make_repo "$REBASED"
git -C "$REBASED" checkout -q -b work
echo branch >> "$REBASED/a.txt"
git -C "$REBASED" commit -q -am branch
hpre="$(diff_hash "$REBASED")"
git -C "$REBASED" checkout -q -b upstream refs/remotes/origin/main
echo upstream > "$REBASED/b.txt"
git -C "$REBASED" add b.txt
git -C "$REBASED" commit -q -m upstream
git -C "$REBASED" update-ref refs/remotes/origin/main HEAD
git -C "$REBASED" checkout -q work
git -C "$REBASED" rebase -q refs/remotes/origin/main
hpost="$(diff_hash "$REBASED")"
[ -n "$hpost" ] && [ "$hpost" != "$hpre" ] && ok "diff_hash: rebase onto newer origin/main changes hash" \
  || bad "diff_hash: rebase onto newer origin/main kept hash $hpre -> $hpost"

NOORIGIN="$TMP_ROOT/noorigin"
make_repo "$NOORIGIN"
git -C "$NOORIGIN" update-ref -d refs/remotes/origin/main
diff_hash "$NOORIGIN" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 2 "$rc" "diff_hash: no origin/main -> exit 2"
assert_contains "origin/main" "$(cat "$TMP_ROOT/err")" "diff_hash: no origin/main -> says so on stderr"

out="$(bash "$RUNNER" --hash "$REPO")"; rc=$?
assert_eq "0|diff $h1" "$rc|$out" "--hash: prints diff <hash12>, exit 0"
bash "$RUNNER" --hash "$NOORIGIN" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "--hash: no origin/main -> exit 2"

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

bash "$RUNNER" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "usage: no args -> exit 2"
bash "$RUNNER" "$TMP_ROOT/missing" "$WT" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "usage: no task.md -> exit 2"

echo
echo "test-run-checks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
