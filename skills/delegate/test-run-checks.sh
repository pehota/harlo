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

# New files hash the same untracked, staged and committed, and hashing leaves the real index alone.
ADDED="$TMP_ROOT/added"
make_repo "$ADDED"
mkdir "$ADDED/new dir"
echo plain > "$ADDED/plain.txt"
echo spaced > "$ADDED/new dir/f.txt"
: > "$ADDED/empty.txt"
echo 'echo hi' > "$ADDED/run.sh"; chmod +x "$ADDED/run.sh"
printf '\000\001\002' > "$ADDED/blob.bin"
echo glob > "$ADDED/[x].txt"
status_before="$(git -C "$ADDED" status --porcelain)"
huntracked="$(diff_hash "$ADDED")"
assert_eq "$status_before" "$(git -C "$ADDED" status --porcelain)" "diff_hash: new files stay untracked in the real index"
git -C "$ADDED" add -A
assert_eq "$huntracked" "$(diff_hash "$ADDED")" "diff_hash: staging new files keeps hash"
git -C "$ADDED" commit -q -m added
assert_eq "$huntracked" "$(diff_hash "$ADDED")" "diff_hash: committing new files keeps hash"

rm "$ADDED/a.txt"
hdeleted="$(diff_hash "$ADDED")"
[ "$hdeleted" != "$huntracked" ] && ok "diff_hash: deletion changes hash" || bad "diff_hash: deletion kept hash $hdeleted"
git -C "$ADDED" commit -q -am deleted
assert_eq "$hdeleted" "$(diff_hash "$ADDED")" "diff_hash: committing a deletion keeps hash"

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

NOMAIN="$TMP_ROOT/nomain"
make_repo "$NOMAIN"
git -C "$NOMAIN" update-ref refs/remotes/origin/main HEAD
git -C "$NOMAIN" update-ref -d refs/heads/main
diff_hash "$NOMAIN" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 2 "$rc" "diff_hash: no local main -> exit 2"
assert_contains "main" "$(cat "$TMP_ROOT/err")" "diff_hash: no local main -> says so on stderr"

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

GIT_TPL="$TMP_ROOT/task-git-tpl"   # one full run, copied into each refusal case below
git_rows_task "$GIT_TPL" 'git log -1'
TASK="$TMP_ROOT/task-git-stale"
cp -R "$GIT_TPL" "$TASK"
echo more >> "$GW/a.txt"
before_md="$(cat "$TASK/checks.md")"; runs_before="$(gside_runs)"
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "git-rows: checks.md from another tree -> exit 2"
assert_contains "full checks" "$(cat "$TMP_ROOT/err")" "git-rows: hash mismatch -> tells to run the full checks"
assert_eq "$before_md" "$(cat "$TASK/checks.md")" "git-rows: a refusal leaves checks.md as it was"
assert_eq "$runs_before" "$(gside_runs)" "git-rows: a refusal runs nothing"
git -C "$GW" checkout -q a.txt; echo change >> "$GW/a.txt"

TASK="$TMP_ROOT/task-git-unstable"
cp -R "$GIT_TPL" "$TASK"
sed -i.bak "1,/^# Checks/ s/@ diff $hg/@ diff $hg (changed during checks, was diff 000000000000)/" "$TASK/checks.md"
before_md="$(cat "$TASK/checks.md")"; runs_before="$(gside_runs)"
out="$(bash "$RUNNER" --git-rows "$TASK" "$GW" 2>"$TMP_ROOT/err")"; rc=$?
assert_eq "2|" "$rc|$out" "git-rows: checks.md of a run that changed during checks -> exit 2"
assert_contains "full checks" "$(cat "$TMP_ROOT/err")" "git-rows: a changed-during-checks run -> tells to run the full checks"
assert_eq "$before_md" "$(cat "$TASK/checks.md")" "git-rows: that refusal leaves checks.md as it was"
assert_eq "$runs_before" "$(gside_runs)" "git-rows: that refusal runs nothing"

TASK="$TMP_ROOT/task-git-changed"
cp -R "$GIT_TPL" "$TASK"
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

# ---- base helpers: base_cached, run_on_base, drop_base_worktree ---------------------------------------

# The base worktree is made at BASE_SHA outside the repo tree, each `ws<TAB>command` line runs in it,
# the results land in base.md, and the worktree is gone afterwards.
BH="$TMP_ROOT/base-helpers"; make_repo "$BH"
echo good > "$BH/f.txt"; git -C "$BH" add -A; git -C "$BH" commit -q -m f
git -C "$BH" update-ref refs/heads/main HEAD
echo local-change > "$BH/f.txt"
BHT="$TMP_ROOT/base-helpers-task"; mkdir -p "$BHT"
BASE_SHA="$(git -C "$BH" rev-parse main)"
RUN_TMP="$TMP_ROOT/base-helpers-run"; mkdir -p "$RUN_TMP"
BH_RUNS="$TMP_ROOT/base-helpers-runs"
printf 'a%sgrep -q good f.txt\nb%spwd >> %s; grep -q nothing f.txt\n' "$TAB" "$TAB" "$BH_RUNS" > "$RUN_TMP/need"
run_on_base "$BHT" "$BH" "$RUN_TMP/need"; rc=$?
assert_eq 0 "$rc" "run_on_base: succeeds"
assert_eq pass "$(base_cached "$BHT/base.md" "$BASE_SHA" a 'grep -q good f.txt')" "base_cached: a command passing on the base sha is cached as pass"
assert_eq fail "$(base_cached "$BHT/base.md" "$BASE_SHA" b "pwd >> $BH_RUNS; grep -q nothing f.txt")" "base_cached: a command failing on the base sha is cached as fail"
assert_eq "" "$(base_cached "$BHT/base.md" "$BASE_SHA" c 'true')" "base_cached: an unknown command has no cached result"
assert_eq "" "$(base_cached "$BHT/base.md" 0000000 a 'grep -q good f.txt')" "base_cached: another base sha has no cached result"
assert_eq "" "$(base_cached "$TMP_ROOT/no-such-base.md" "$BASE_SHA" a 'true')" "base_cached: no base.md has no cached result"
BH_DIR="$(cat "$BH_RUNS")"
[ -n "$BH_DIR" ] && [ "$BH_DIR" != "$BH" ] && ok "run_on_base: the command ran in another directory" || bad "run_on_base: ran in '$BH_DIR'"
[ ! -d "$BH_DIR" ] && ok "run_on_base: the temporary worktree directory is gone" || bad "run_on_base: $BH_DIR still exists"
assert_eq 1 "$(git -C "$BH" worktree list | wc -l | tr -d ' ')" "run_on_base: git worktree list holds only the task worktree"
assert_eq "" "$BASE_WT" "run_on_base: BASE_WT is cleared"
BASE_SHA=""; RUN_TMP=""

# A base sha that does not exist: nothing cached, the worktree is cleaned up, return 1.
BASE_SHA="0000000000000000000000000000000000000000"
RUN_TMP="$TMP_ROOT/base-helpers-run2"; mkdir -p "$RUN_TMP"
BHT2="$TMP_ROOT/base-helpers-task2"; mkdir -p "$BHT2"
run_on_base "$BHT2" "$BH" "$RUN_TMP/../base-helpers-run/need" 2>/dev/null; rc=$?
assert_eq 1 "$rc" "run_on_base: an unknown base sha returns 1"
[ ! -f "$BHT2/base.md" ] && ok "run_on_base: nothing cached when the worktree cannot be made" || bad "run_on_base: base.md written"
assert_eq 1 "$(git -C "$BH" worktree list | wc -l | tr -d ' ')" "run_on_base: a failed worktree add leaves no worktree"
BASE_SHA=""; RUN_TMP=""

# ---- scoped checks ---------------------------------------------------------------------------------

SCOPED_FIXTURE='## Done means

| Done means | Check |
|---|---|
| Tests pass | `true` |

## Scoped checks

- `bash a.sh` — touches the importer
- `bash b.sh` -- two dashes
- `bash c.sh` - one dash
- `grep -q "x" f | wc -l` — pipe in command, reason with a - dash
- `bash d.sh`
- no backticks here — reason

## Status
'
assert_eq "scoped: touches the importer${TAB}bash a.sh
scoped: two dashes${TAB}bash b.sh
scoped: one dash${TAB}bash c.sh
scoped: pipe in command, reason with a - dash${TAB}grep -q \"x\" f | wc -l
scoped: no reason${TAB}invalid: \`bash d.sh\`
scoped: no command${TAB}invalid: no backticks here — reason" "$(printf '%s' "$SCOPED_FIXTURE" | scoped_rows)" "scoped_rows: three separators, a missing reason and a missing command are invalid rows"
assert_eq "" "$(printf '%s' "$NORMAL_FIXTURE" | scoped_rows)" "scoped_rows: no section, no rows"
assert_eq "tests${TAB}bun test
no reason${TAB}invalid: \`x\`
no command${TAB}invalid: prose" "$(printf '## Full check\n- `bun test` — tests\n- `x`\n- prose\n\n## Scoped checks\n- `no` — no\n' | scoped_rows "Full check" "")" "scoped_rows: a named section with an empty label prefix reads the Full check lines"

TASK="$TMP_ROOT/task-scoped"
mkdir -p "$TASK"
{ printf '# Task\n\n## Done means\n\n| Done means | Proves | Check |\n|---|---|---|\n| Passes | a | `true` |\n\n'
  printf '## Scoped checks\n\n- `test -f a.txt` — a.txt exists\n- `exit 5` — breaks on purpose\n- `true`\n\n## Status\n'
} > "$TASK/task.md"
out="$(bash "$RUNNER" "$TASK" "$WT")"; rc=$?
hwt="$(diff_hash "$WT")"
assert_eq "1|checks: 2/4 pass, 0 verifier @ diff $hwt" "$rc|$out" "scoped e2e: rows after the Done means rows count in p/m, a failing or reasonless one fails the run"
CHECKS="$(cat "$TASK/checks.md")"
assert_contains '| scoped: a.txt exists | `test -f a.txt` | pass | 0 |' "$CHECKS" "scoped e2e: checks.md has the scoped pass row"
assert_contains '| scoped: breaks on purpose | `exit 5` | fail | 5 |' "$CHECKS" "scoped e2e: checks.md has the scoped fail row"
assert_contains '| scoped: no reason | `invalid: `true`` | fail | 1 |' "$CHECKS" "scoped e2e: a line without a reason is a failing row"
out="$(bash "$RUNNER" --git-rows "$TASK" "$WT" 2>&1)"; rc=$?
assert_eq "1|checks: 2/4 pass, 0 verifier @ diff $hwt (git rows only)" "$rc|$out" "scoped e2e: --git-rows keeps the scoped rows too"

out="$(bash "$RUNNER" --lint "$TASK")"; rc=$?
assert_eq '2|fail: row 4 "scoped: no reason": scoped check without a reason or a backticked command: write - `<command>` — <reason>' "$rc|$out" "scoped lint: a reasonless line fails"
TASK="$TMP_ROOT/task-scoped-lint"
mkdir -p "$TASK"
{ printf '## Done means\n\n| Done means | Check |\n|---|---|\n| Lint | `bun run lint` |\n\n'
  printf '## Scoped checks\n\n- `eslint --fix .` — fixes\n- `bun run lint` — same as above\n- `node -e "1"` — inline\n'
} > "$TASK/task.md"
out="$(bash "$RUNNER" --lint "$TASK")"; rc=$?
assert_contains 'fail: row 2 "scoped: fixes": tree-mutating command (--fix)' "$out" "scoped lint: R2 applies to a scoped command"
assert_contains 'fail: row 4 "scoped: inline": inline script' "$out" "scoped lint: R4 applies to a scoped command"
assert_contains 'warn: rows 1, 3: same command "bun run lint"' "$out" "scoped lint: R1 spans the table and the scoped rows"

# ---- verify_parts ------------------------------------

VERIFY_FIXTURE='# Repo

## Verify

Run these:

- lint: `bun run lint`
- unit tests: bun test --bail
- e2e: `bash e2e.sh && echo "a: b"`
- not a part

## Other

- nope: `false`
'
assert_eq "lint${TAB}bun run lint
unit tests${TAB}bun test --bail
e2e${TAB}bash e2e.sh && echo \"a: b\"" "$(printf '%s' "$VERIFY_FIXTURE" | verify_parts)" "verify_parts: name: command lines of ## Verify, backticks stripped, other sections and prose ignored"
assert_eq "" "$(printf '# R\n\n## Other\n\n- a: b\n' | verify_parts)" "verify_parts: no ## Verify, no parts"


# ---- --full -----------------------------------------------------------------------------------------

FW="$TMP_ROOT/full-wt"; make_repo "$FW"
FT="$TMP_ROOT/full-task"; mkdir -p "$FT"
echo change >> "$FW/a.txt"
out="$(bash "$RUNNER" --full "$FT" "$FW")"; rc=$?
assert_eq "0|full: none (no ## Verify in CLAUDE.md, no ## Full check in task.md)" "$rc|$out" "full: nothing declared -> the none line, exit 0"
[ ! -e "$FT/full.md" ] && ok "full: none writes no full.md" || bad "full: none wrote full.md"

printf '# Repo\n\n## Verify\n\n- ok part: `true`\n- stays: `echo nope >&2; false`\n- broken: `test ! -f new.txt`\n' > "$FW/CLAUDE.md"
echo n > "$FW/new.txt"
hfw="$(diff_hash "$FW")"; sha12="$(git -C "$FW" merge-base HEAD main | cut -c1-12)"
out="$(bash "$RUNNER" --full "$FT" "$FW" 2>&1)"; rc=$?
assert_eq "1|base: stays failing on main (also fails on base $sha12)
base: broken broken by the change (passes on base $sha12)
full: 1/3 pass @ diff $hfw" "$rc|$out" "full: declared parts run, failing ones are labelled against the base, summary is the last line, exit 1"
FULLMD="$(cat "$FT/full.md")"
assert_contains "# Full check" "$FULLMD" "full.md: title"
assert_contains "Source: ## Verify in CLAUDE.md" "$FULLMD" "full.md: names the ## Verify source"
assert_contains "@ diff $hfw" "$FULLMD" "full.md: diff hash"
assert_contains "Base: $(git -C "$FW" merge-base HEAD main)" "$FULLMD" "full.md: Base header"
assert_contains '| Part | Check | Result | Exit |' "$FULLMD" "full.md: part table header"
assert_contains '| ok part | `true` | pass | 0 |' "$FULLMD" "full.md: pass row"
assert_contains '| broken | `test ! -f new.txt` | fail | 1 |' "$FULLMD" "full.md: fail row"
assert_contains "base: broken broken by the change" "$FULLMD" "full.md: base label noted"
assert_contains "nope" "$FULLMD" "full.md: failing part output"
assert_contains "nope" "$(cat "$FT/full.log")" "full.log: failing part output"
BASEMD="$(cat "$FT/base.md")"
assert_contains "$(printf 'full\ttest ! -f new.txt\tpass')" "$BASEMD" "full: the base result is cached in base.md"
assert_eq 1 "$(git -C "$FW" worktree list | wc -l | tr -d ' ')" "full: no base worktree is left behind"

printf '# Repo\n\n## Verify\n\n- ok part: `true`\n- writes: `echo w > made.txt`\n' > "$FW/CLAUDE.md"
rm -f "$FW/new.txt"
out="$(bash "$RUNNER" --full "$FT" "$FW" 2>&1)"; rc=$?
assert_contains "(changed during checks)" "$out" "full: a part that changes the tree is flagged"
assert_eq 1 "$rc" "full: a tree that changed during the run exits 1"
assert_eq "FAILED: the files changed during the check" "$(sed -n 's/^Result: //p' "$FT/full.md")" "full.md: Result is FAILED when the files changed during the run"
rm -f "$FW/made.txt"

printf '# Repo\n\n## Verify\n\n- ok part: `seq -f "suite %%g took 7 s" 30`\n' > "$FW/CLAUDE.md"
hfw="$(diff_hash "$FW")"
out="$(bash "$RUNNER" --full "$FT" "$FW" 2>&1)"; rc=$?
assert_eq "0|full: 1/1 pass @ diff $hfw" "$rc|$out" "full: all parts pass -> the summary only, exit 0"
assert_eq "passed" "$(sed -n 's/^Result: //p' "$FT/full.md")" "full.md: Result is passed when every part passes"
FULLLOG="$(cat "$FT/full.log")"
assert_eq "# Full check output @ diff $hfw" "${FULLLOG%%$'\n'*}" "full.log: starts anew at a new diff hash"
assert_contains "## ok part: pass" "$FULLLOG" "full.log: names the passing part"
assert_eq 30 "$(grep -c 'took 7 s' "$FT/full.log")" "full.log: the whole output of a passing part, not its last lines"
bash "$RUNNER" --full "$FT" "$FW" >/dev/null 2>&1
assert_contains "(reused from full" "$(cat "$FT/full.md")" "full: a second run reuses the pass"
assert_eq "$FULLLOG" "$(cat "$FT/full.log")" "full.log: a reused part keeps the output of its run"

# ## Full check in task.md: the lead's choice, when CLAUDE.md declares no ## Verify
rm -f "$FW/CLAUDE.md" "$FT/full.md"
printf '# Task\n\n## Full check\n\n- `true` — the demo project suite\n- `exit 4` — broken suite\n' > "$FT/task.md"
hfw="$(diff_hash "$FW")"; sha12="$(git -C "$FW" merge-base HEAD main | cut -c1-12)"
out="$(bash "$RUNNER" --full "$FT" "$FW" 2>&1)"; rc=$?
assert_eq "1|base: broken suite failing on main (also fails on base $sha12)
full: 1/2 pass @ diff $hfw" "$rc|$out" "full: ## Full check parts run, the reason is the part label, failing ones are labelled against the base"
FULLMD="$(cat "$FT/full.md")"
assert_contains "Source: ## Full check in task.md" "$FULLMD" "full.md: names the ## Full check source"
assert_contains '| the demo project suite | `true` | pass | 0 |' "$FULLMD" "full.md: Full check pass row labelled by its reason"
assert_contains '| broken suite | `exit 4` | fail | 4 |' "$FULLMD" "full.md: Full check fail row"

printf '# Task\n\n## Full check\n\n- `true`\n- no backticks here — reason\n- `true` — fine\n' > "$FT/task.md"
out="$(bash "$RUNNER" --full "$FT" "$FW" 2>&1)"; rc=$?
assert_contains "full: 1/3 pass @ diff $hfw" "$out" "full: a line without a reason or without a command is a failing part"
assert_eq 1 "$rc" "full: an invalid ## Full check line exits 1"
assert_contains "no reason" "$(cat "$FT/full.md")" "full.md: the reasonless line is a part"

# an invalid line is never run, not even on the base, and gets no base label
rm -f "$FT/base.md" "$FT/full.md" "$TMP_ROOT/base-marker"
printf '# Task\n\n## Full check\n\n- `true` — fine\n- `touch %s`\n' "$TMP_ROOT/base-marker" > "$FT/task.md"
out="$(bash "$RUNNER" --full "$FT" "$FW" 2>&1)"; rc=$?
assert_eq "1|full: 1/2 pass @ diff $hfw" "$rc|$out" "full: an invalid line is a failing part with no base: line"
[ ! -e "$TMP_ROOT/base-marker" ] && ok "full: an invalid line runs nothing on the base" || bad "full: an invalid line ran on the base"
assert_eq 0 "$(cat "$FT/base.md" 2>/dev/null | grep -c 'invalid:')" "full: base.md caches no invalid row"

printf '# Repo\n\n## Verify\n\n- from claude: `true`\n' > "$FW/CLAUDE.md"
printf '# Task\n\n## Full check\n\n- `exit 9` — lead pick\n' > "$FT/task.md"
hfw="$(diff_hash "$FW")"
out="$(bash "$RUNNER" --full "$FT" "$FW" 2>&1)"; rc=$?
assert_eq "0|full: 1/1 pass @ diff $hfw" "$rc|$out" "full: ## Verify in CLAUDE.md wins over ## Full check"
assert_contains "Source: ## Verify in CLAUDE.md" "$(cat "$FT/full.md")" "full.md: the winning source is ## Verify"
rm -f "$FW/CLAUDE.md"

# full.md `Result:` header: the writer's own verdict, by row index, never by name
full_result() {   # $1 = the ## Verify lines; sets FULLRES and FULLRC
  printf '# Repo\n\n## Verify\n\n%s\n' "$1" > "$FW/CLAUDE.md"
  rm -f "$FT/base.md" "$FT/full.md"
  bash "$RUNNER" --full "$FT" "$FW" >/dev/null 2>&1; FULLRC=$?
  FULLRES="$(sed -n 's/^Result: //p' "$FT/full.md")"
}
# In-process: full_result_line over the result arrays (verdict by row index, never by name)
verdict() {   # $1 = changed flag; the caller sets N_CMD, N_ROWS, R_RESULT, R_LABEL, R_BASE
  full_result_line "$1"; echo "$FULL_RESULT"
}
N_CMD=2 N_ROWS=2 R_RESULT=("" pass pass) R_LABEL=("" "ok part" "also ok") R_BASE=()
assert_eq "passed" "$(verdict "")" "Result: every part passes"
N_CMD=2 N_ROWS=2 R_RESULT=("" fail fail) R_LABEL=("" stays "also stays") R_BASE=("" main main)
assert_eq "FAILED, also on main without this build: stays, also stays" "$(verdict "")" "Result: every failed part failing on main"
N_CMD=1 N_ROWS=1 R_RESULT=("" pass) R_LABEL=("" writes) R_BASE=()
assert_eq "FAILED: the files changed during the check" "$(verdict 1)" "Result: a run that changed the files and passed is not passed"
N_CMD=1 N_ROWS=2 R_RESULT=("" pass fail) R_LABEL=("" ok "no command") R_BASE=()
assert_eq "FAILED: no command" "$(verdict "")" "Result: an invalid line counts as not failing on main"
N_CMD=0 N_ROWS=1 R_RESULT=("" pass) R_LABEL=("" "by hand") R_BASE=()
assert_eq "nothing ran" "$(verdict "")" "Result: no command ran is not passed"
unset N_CMD N_ROWS R_RESULT R_LABEL R_BASE

# End to end: the writer's verdict through the whole run, by row index
rm -f "$FW/new.txt"; echo n > "$FW/new.txt"
full_result '- ok part: `true`
- stays: `false`
- broken: `test ! -f new.txt`'
assert_eq "1|FAILED: broken" "$FULLRC|$FULLRES" "Result: a part broken by the change is named, one failing on main is not"
assert_eq "Result: FAILED: broken" "$(sed -n 4p "$FT/full.md")" "Result: is the header line right after Source:"
full_result '- dup: `false`
- dup: `test ! -f new.txt`'
assert_eq "1|FAILED: dup" "$FULLRC|$FULLRES" "Result: two parts with one name, one on main and one broken by the change, is not on main"
full_result '- a|b: `false`'
assert_eq "1|FAILED, also on main without this build: a|b" "$FULLRC|$FULLRES" "Result: a | in a part name is written unescaped"
rm -f "$FT/task.md" "$FW/CLAUDE.md" "$FW/new.txt"

bash "$RUNNER" --full "$FT" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "full: missing worktree argument -> usage, exit 2"
bash "$RUNNER" --full "$FT" "$TMP_ROOT/missing" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "full: no worktree -> exit 2"

# ---- --full pid file and --stop-full -------------------------------------------------------------

SW="$TMP_ROOT/stop-wt"; make_repo "$SW"
ST="$TMP_ROOT/stop-task"; mkdir -p "$ST"
printf '# Task\n\n## Full check\n\n- `true` — fine\n' > "$ST/task.md"
bash "$RUNNER" --full "$ST" "$SW" >/dev/null 2>&1
[ ! -e "$ST/full.pid" ] && ok "full.pid: a finished --full run leaves none" || bad "full.pid: left behind after a normal run"

out="$(bash "$RUNNER" --stop-full "$ST")"; rc=$?
assert_eq "0|full: not running" "$rc|$out" "stop-full: no pid file -> not running, exit 0"
echo 999999 > "$ST/full.pid"
out="$(bash "$RUNNER" --stop-full "$ST")"; rc=$?
assert_eq "0|full: not running" "$rc|$out" "stop-full: dead pid -> not running, exit 0"
[ ! -e "$ST/full.pid" ] && ok "stop-full: a stale pid file is removed" || bad "stop-full: stale pid file kept"
bash "$RUNNER" --stop-full >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "stop-full: no task dir argument -> usage, exit 2"
bash "$RUNNER" --stop-full "$ST" extra >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "stop-full: extra argument -> usage, exit 2"

# A running --full: the part starts a child script that starts a sleep (a grandchild).
cat > "$SW/slow.sh" <<'SLOW'
#!/bin/bash
echo $$ > "$1/part.pid"
sleep 300 &
echo $! > "$1/sleep.pid"
wait
SLOW
printf '# Task\n\n## Full check\n\n- `bash slow.sh %s` — slow part\n' "$ST" > "$ST/task.md"
printf 'earlier\n' > "$ST/full.md"
start_slow_full() {
  rm -f "$ST/part.pid" "$ST/sleep.pid"
  bash "$RUNNER" --full "$ST" "$SW" >/dev/null 2>&1 &
  RUNPID=$!
  for _ in $(seq 1 100); do [ -s "$ST/sleep.pid" ] && break; sleep 0.1; done
}
start_slow_full
assert_eq "$RUNPID" "$(cat "$ST/full.pid" 2>/dev/null)" "full.pid: names the running --full while it runs"
t0=$SECONDS
out="$(bash "$RUNNER" --stop-full "$ST")"; rc=$?
assert_eq "0|full: stopped" "$rc|$out" "stop-full: running --full -> stopped, exit 0"
[ $((SECONDS - t0)) -lt 8 ] && ok "stop-full: stops at once, not when the part ends" || bad "stop-full: took $((SECONDS - t0))s"
kill -0 "$RUNPID" 2>/dev/null && bad "stop-full: the --full run is still alive" || ok "stop-full: the --full run is gone"
kill -0 "$(cat "$ST/part.pid")" 2>/dev/null && bad "stop-full: the part's script is still alive" || ok "stop-full: the part's script is gone"
if kill -0 "$(cat "$ST/sleep.pid")" 2>/dev/null; then bad "stop-full: the grandchild sleep is still alive"; kill "$(cat "$ST/sleep.pid")" 2>/dev/null; else ok "stop-full: the grandchild sleep is gone"; fi
[ ! -e "$ST/full.pid" ] && ok "stop-full: full.pid removed" || bad "stop-full: full.pid left"
assert_eq "earlier" "$(cat "$ST/full.md")" "stop-full: an earlier full.md is untouched"
rm -f "$ST/full.md"
start_slow_full
bash "$RUNNER" --stop-full "$ST" >/dev/null
[ ! -e "$ST/full.md" ] && ok "stop-full: a stopped run writes no full.md" || bad "stop-full: a stopped run wrote full.md"
rm -f "$SW/slow.sh"

# ---- reuse of a pass recorded at the same diff hash --------------------------------------------

RW="$TMP_ROOT/reuse-wt"; make_repo "$RW"
echo change >> "$RW/a.txt"
RT="$TMP_ROOT/reuse-task"
RCOUNT="$TMP_ROOT/reuse-count"
runs() { wc -l < "$RCOUNT" 2>/dev/null | tr -d ' ' || echo 0; }
: > "$RCOUNT"
write_task "$RT" "| Counts | a | \`echo x >> $RCOUNT\` |"
hrw="$(diff_hash "$RW")"
out="$(bash "$RUNNER" "$RT" "$RW")"
assert_eq 1 "$(runs)" "reuse: first run executes the command"
out="$(bash "$RUNNER" "$RT" "$RW")"; rc=$?
assert_eq 1 "$(runs)" "reuse: same command, passed at the same hash -> not run again"
assert_contains "reused from checks @ diff $hrw" "$out" "reuse: the printed output marks the reused row"
assert_eq "checks: 1/1 pass, 0 verifier @ diff $hrw" "$(printf '%s\n' "$out" | tail -n 1)" "reuse: summary line keeps its format, reused counts as pass"
assert_eq 0 "$rc" "reuse: exit 0"
assert_contains "| Counts |" "$(cat "$RT/checks.md")" "reuse: checks.md keeps the row"
assert_contains "pass (reused from checks @ diff $hrw) | 0 |" "$(cat "$RT/checks.md")" "reuse: checks.md row says reused, exit stays 0"

# In-process: which rows of a record count as reusable
REUSE_FIXTURE='# Checks @ diff aaaaaaaaaaaa

| Done means | Check | Result | Exit |
|---|---|---|---|
| Passed | `echo p` | pass | 0 |
| Reused | `echo r` | pass (reused from checks @ diff aaaaaaaaaaaa) | 0 |
| Failed | `echo f` | fail | 3 |
'
assert_eq "echo p
echo r" "$(printf '%s' "$REUSE_FIXTURE" | reusable_checks aaaaaaaaaaaa)" "reuse: a passed row and a reused row are reusable again, a failed row is not"
assert_eq "" "$(printf '%s' "$REUSE_FIXTURE" | reusable_checks bbbbbbbbbbbb)" "reuse: a record at another hash is not reused"
assert_eq "" "$(printf '%s' "$REUSE_FIXTURE" | sed 's/^# Checks @ diff aaaaaaaaaaaa/& (changed during checks, was diff cccccccccccc)/' | reusable_checks aaaaaaaaaaaa)" "reuse: a record of a run that changed during the checks is not reused"

: > "$RCOUNT"
write_task "$RT" "| Counts fail | a | \`echo x >> $RCOUNT; exit 3\` |"
rm -f "$RT/checks.md"
bash "$RUNNER" "$RT" "$RW" >/dev/null
out="$(bash "$RUNNER" "$RT" "$RW")"; rc=$?
assert_eq 2 "$(runs)" "reuse: a failed record is run again"
assert_eq "1|checks: 0/1 pass, 0 verifier @ $(printf 'diff %s' "$(diff_hash "$RW")")" "$rc|$out" "reuse: failed again -> exit 1, plain summary"

# row side reads full.md, --full reads checks.md and full.md
: > "$RCOUNT"
rm -f "$RT/checks.md" "$RT/full.md"
printf '# Task\n\n## Full check\n\n- `echo x >> %s` — counter\n' "$RCOUNT" > "$RT/task.md"
hrw="$(diff_hash "$RW")"
bash "$RUNNER" --full "$RT" "$RW" >/dev/null
assert_eq 1 "$(runs)" "reuse full: first --full run executes"
out="$(bash "$RUNNER" --full "$RT" "$RW")"
assert_eq 1 "$(runs)" "reuse full: second --full run reuses full.md"
assert_contains "reused from full @ diff $hrw" "$out" "reuse full: printed output marks it"
assert_eq "full: 1/1 pass @ diff $hrw" "$(printf '%s\n' "$out" | tail -n 1)" "reuse full: summary line keeps its format"
assert_eq "passed" "$(sed -n 's/^Result: //p' "$RT/full.md")" "reuse full: Result header passed"
assert_contains "pass (reused from full @ diff $hrw) | 0 |" "$(cat "$RT/full.md")" "reuse full: full.md row says reused"
write_task "$RT" "| Counts | a | \`echo x >> $RCOUNT\` |"
out="$(bash "$RUNNER" "$RT" "$RW")"
assert_eq 1 "$(runs)" "reuse: the row side reuses a pass from full.md"
assert_contains "reused from full @ diff $hrw" "$out" "reuse: row side names full as the source"
printf '# Task\n\n## Full check\n\n- `echo x >> %s` — counter\n' "$RCOUNT" > "$RT/task.md"
rm -f "$RT/full.md"
bash "$RUNNER" --full "$RT" "$RW" > "$RT/out.txt"
assert_eq 1 "$(runs)" "reuse full: --full reuses a pass from checks.md"
assert_contains "reused from checks @ diff $hrw" "$(cat "$RT/out.txt")" "reuse full: names checks as the source"

# --git-rows still runs its git rows
printf '# Task\n\n## Status\n' > "$RT/task.md"
write_task "$RT" "| Git | a | \`git log -1 --format=%h >> $RCOUNT\` |"
rm -f "$RT/checks.md" "$RT/full.md"
bash "$RUNNER" "$RT" "$RW" >/dev/null
n1="$(runs)"
bash "$RUNNER" --git-rows "$RT" "$RW" >/dev/null
assert_eq "$((n1 + 1))" "$(runs)" "reuse: --git-rows runs its git rows, no reuse"

bash "$RUNNER" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "usage: no args -> exit 2"
bash "$RUNNER" "$TMP_ROOT/missing" "$WT" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "usage: no task.md -> exit 2"

echo
echo "test-run-checks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
