#!/bin/bash
#
# test-run-intake.sh — tests for run-intake.sh: the reach check (no cwd inside or above the sealed
# folder) and the cleanup decision (only what a run created). Pure functions only; never calls claude.

set -u
cd "$(dirname "$0")" || exit 1
. ./run-intake.sh || { echo "cannot source run-intake.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}
reaches() { path_reaches "$@" && echo yes || echo no; }

# ---- the reach check ---------------------------------------------------------------------
assert_eq yes "$(reaches /x/quality-tests /x/quality-tests)" "reach: equal"
assert_eq yes "$(reaches /x/quality-tests /x/quality-tests/)" "reach: equal, trailing slash on the path"
assert_eq yes "$(reaches /x/quality-tests/ /x/quality-tests)" "reach: equal, trailing slash on QT_DIR"
assert_eq yes "$(reaches /x/quality-tests /x/quality-tests/a/b)" "reach: inside"
assert_eq yes "$(reaches /x/quality-tests /x)" "reach: above"
assert_eq yes "$(reaches /x/quality-tests /)" "reach: the root is above"
assert_eq yes "$(reaches /x/quality-tests/ /x/)" "reach: above, trailing slashes"
assert_eq yes "$(reaches / /x/y)" "reach: everything is inside the root"
assert_eq no "$(reaches /x/quality-tests /x/quality-tests-2)" "reach: a sibling with the same prefix is not inside"
assert_eq no "$(reaches /x/quality-tests-2 /x/quality-tests)" "reach: the sibling the other way round"
assert_eq no "$(reaches /x/quality-tests /y/z)" "reach: unrelated"
assert_eq no "$(reaches /x/quality-tests /xy)" "reach: a prefix of the name is not above"

# the check as a whole: QT_DIR unset refuses, a clean set of cwds passes
out="$(QT_DIR='' check_reach /w/harlo /w/repo 2>&1)"; rc=$?
assert_eq 2 "$rc" "check_reach: QT_DIR unset exits 2"
case "$out" in *QT_DIR*) ok "check_reach: the message names QT_DIR" ;; *) bad "check_reach message: $out" ;; esac
QT_DIR=/x/quality-tests check_reach /w/harlo /w/repo >/dev/null 2>&1; assert_eq 0 "$?" "check_reach: clean cwds pass"
out="$(QT_DIR=/x/quality-tests check_reach /w/harlo /x/quality-tests/case 2>&1)"; rc=$?
assert_eq 2 "$rc" "check_reach: an intake cwd inside refuses"
case "$out" in *"/x/quality-tests/case"*) ok "check_reach: the message names the cwd" ;; *) bad "check_reach message: $out" ;; esac
QT_DIR=/x/quality-tests check_reach /x /w/repo >/dev/null 2>&1; assert_eq 2 "$?" "check_reach: the runner's cwd above refuses"

# ---- the cleanup decision ----------------------------------------------------------------
ids="1214-fix-login-1 1214-fix-login-2"
wts=$'/r/main\n/h/.harlo/delegations/1214-fix-login-1/worktree\n/h/.harlo/delegations/1214-fix-login-3/worktree\n/h/.harlo/delegations/1214-fix-login-2/worktree\n/h/other/1214-fix-login-1/notworktree'
brs=$'main\nbuild/1214-fix-login-1\nbuild/1214-fix-login-3\nbuild/1214-fix-login-10\nbuild/1214-fix-login-2\nfeature/build/1214-fix-login-1'
assert_eq $'/h/.harlo/delegations/1214-fix-login-1/worktree\n/h/.harlo/delegations/1214-fix-login-2/worktree' "$(owned_worktrees "$ids" "$wts")" "cleanup: only the worktrees of this run's ids"
assert_eq $'build/1214-fix-login-1\nbuild/1214-fix-login-2' "$(owned_branches "$ids" "$brs")" "cleanup: only the build/<id> branches of this run's ids"
assert_eq "" "$(owned_worktrees "" "$wts")" "cleanup: no ids, no worktree"
assert_eq "" "$(owned_branches "" "$brs")" "cleanup: no ids, no branch"

# ---- the task id and the transcript path -----------------------------------------------------
assert_eq "1214-fix-login-2" "$(run_id 1214-fix-login 2)" "run id: base and run number"
run_id 1214-abcdefghijklmnopqr 10 >/dev/null 2>&1; assert_eq 1 "$?" "run id: refuses a name over the 32-character terminal limit"
assert_eq "-Users-me-Work-my-repo" "$(transcript_dir_name /Users/me/Work/my.repo)" "transcript dir: every non-alphanumeric is a -"

# ---- the void decision ---------------------------------------------------------------------
T="$(mktemp -d)"; REPO="$T/repo"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sub"
printf 'nothing here\n' > "$T/main.jsonl"
assert_eq no "$(void_of "$T/main.jsonl" "$T/sub" /q/sealed /q/sealed2)" "void: no hit is no"
printf 'read /q/sealed/a.md\n' > "$T/main.jsonl"
assert_eq yes "$(void_of "$T/main.jsonl" "$T/sub" /real/q/sealed /q/sealed)" "void: a hit of the raw value is yes"
assert_eq yes "$(void_of "$T/main.jsonl" "$T/sub" /q/sealed /nope)" "void: a hit of the canonical value is yes"
printf 'nothing here\n' > "$T/main.jsonl"; printf 'cat /q/sealed/x\n' > "$T/sub/agent-1.jsonl"
assert_eq yes "$(void_of "$T/main.jsonl" "$T/sub" /q/sealed)" "void: a hit only in a subagent transcript is yes"
assert_eq unknown "$(void_of "$T/missing.jsonl" "$T/sub" /q/sealed)" "void: a missing main transcript is unknown, never no"

# ---- the trap cleanup: removes this run's worktree and branch and the scratch dir, nothing else ----
git init -q "$REPO" && git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
mkdir -p "$T/d/1214-x-1" "$T/d/1214-x-9"
git -C "$REPO" worktree add -q -b build/1214-x-1 "$T/d/1214-x-1/worktree"
git -C "$REPO" worktree add -q -b build/1214-x-9 "$T/d/1214-x-9/worktree"
SCRATCH="$T/scratch"; mkdir -p "$SCRATCH"
CUR_REPO="$REPO"; CUR_IDS="1214-x-1"
abort_cleanup
assert_eq "" "$(git -C "$REPO" for-each-ref --format='%(refname:short)' refs/heads/build | grep -Fx build/1214-x-1)" "abort cleanup: this run's branch is gone"
assert_eq yes "$([ ! -d "$T/d/1214-x-1/worktree" ] && echo yes)" "abort cleanup: this run's worktree is gone"
assert_eq build/1214-x-9 "$(git -C "$REPO" for-each-ref --format='%(refname:short)' refs/heads/build)" "abort cleanup: another id's branch stays"
assert_eq yes "$([ -d "$T/d/1214-x-9/worktree" ] && echo yes)" "abort cleanup: another id's worktree stays"
assert_eq yes "$([ ! -e "$T/scratch" ] && echo yes)" "abort cleanup: the scratch dir is removed"
abort_cleanup; assert_eq 0 "$?" "abort cleanup: nothing in flight is a no-op"

echo
echo "test-run-intake: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
