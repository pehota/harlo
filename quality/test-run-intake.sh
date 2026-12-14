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
assert_eq yes "$(reaches /x/sealed /x/sealed)" "reach: equal"
assert_eq yes "$(reaches /x/sealed /x/sealed/)" "reach: equal, trailing slash on the path"
assert_eq yes "$(reaches /x/sealed/ /x/sealed)" "reach: equal, trailing slash on QT_DIR"
assert_eq yes "$(reaches /x/sealed /x/sealed/a/b)" "reach: inside"
assert_eq yes "$(reaches /x/sealed /x)" "reach: above"
assert_eq yes "$(reaches /x/sealed /)" "reach: the root is above"
assert_eq yes "$(reaches /x/sealed/ /x/)" "reach: above, trailing slashes"
assert_eq yes "$(reaches / /x/y)" "reach: everything is inside the root"
assert_eq no "$(reaches /x/sealed /x/sealed-2)" "reach: a sibling with the same prefix is not inside"
assert_eq no "$(reaches /x/sealed-2 /x/sealed)" "reach: the sibling the other way round"
assert_eq no "$(reaches /x/sealed /y/z)" "reach: unrelated"
assert_eq no "$(reaches /x/sealed /xy)" "reach: a prefix of the name is not above"

# the check as a whole: QT_DIR unset refuses, a clean set of cwds passes
out="$(QT_DIR='' check_reach /w/harlo /w/repo 2>&1)"; rc=$?
assert_eq 2 "$rc" "check_reach: QT_DIR unset exits 2"
case "$out" in *QT_DIR*) ok "check_reach: the message names QT_DIR" ;; *) bad "check_reach message: $out" ;; esac
QT_DIR=/x/sealed check_reach /w/harlo /w/repo >/dev/null 2>&1; assert_eq 0 "$?" "check_reach: clean cwds pass"
out="$(QT_DIR=/x/sealed check_reach /w/harlo /x/sealed/case 2>&1)"; rc=$?
assert_eq 2 "$rc" "check_reach: an intake cwd inside refuses"
case "$out" in *"/x/sealed/case"*) ok "check_reach: the message names the cwd" ;; *) bad "check_reach message: $out" ;; esac
QT_DIR=/x/sealed check_reach /x /w/repo >/dev/null 2>&1; assert_eq 2 "$?" "check_reach: the runner's cwd above refuses"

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

# ---- the real delegations folder named by a tool call ---------------------------------------------
tool() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"%s"}}]}}\n' "$1"; }
H=/home/me
real_hit() { printf '%s\n' "$1" > "$T/real.jsonl"; void_real "$T/real.jsonl" "$T/nosub" "$H"; }
assert_eq yes "$(real_hit "$(tool 'grep -ril x ~/.harlo/delegations/')")" "real folder: the literal ~ path in a tool call is void"
assert_eq yes "$(real_hit "$(tool 'ls /home/me/.harlo/delegations/')")" "real folder: the expanded home path in a tool call is void"
assert_eq no "$(real_hit "$(tool 'grep -ril x \"${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/\"')")" "real folder: the DELEGATIONS_DIR form is not void"
assert_eq no "$(real_hit "$(tool 'ls $HOME/.harlo/delegations')")" "real folder: a literal \$HOME path (the scratch dir after expansion) is not void"
assert_eq no "$(real_hit '{"type":"user","message":{"content":"the skill names ~/.harlo/delegations and /home/me/.harlo/delegations"}}')" "real folder: the path in a message that is not a tool call is not void"
mkdir -p "$T/nosub2"; tool 'cat ~/.harlo/delegations/x' > "$T/nosub2/agent-1.jsonl"; printf '{}\n' > "$T/real.jsonl"
assert_eq yes "$(void_real "$T/real.jsonl" "$T/nosub2" "$H")" "real folder: a subagent's tool call counts"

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

# ---- cleanup by the repo the intake found: Repo: - in the Request, the repo in the task.md ------------
REPO2="$T/repo2"
git init -q "$REPO2" && git -C "$REPO2" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$REPO2" worktree add -q -b build/1214-y-1 "$T/d/1214-y-1/worktree"
git -C "$REPO2" worktree add -q -b build/1214-y-2 "$T/d/1214-y-2/worktree"
mkdir -p "$T/deleg/1214-y-1"
printf '# 1214-y-1 t\n\nRepo: %s | Worktree: %s/d/1214-y-1/worktree\n' "$REPO2" "$T" > "$T/deleg/1214-y-1/task.md"
assert_eq "$REPO2" "$(run_repos - "$T/deleg")" "run repos: Repo - plus the task.md's repo"
assert_eq "$REPO2" "$(run_repos "$REPO2" "$T/deleg")" "run repos: a repo named twice is listed once"
assert_eq "$REPO"$'\n'"$REPO2" "$(run_repos "$REPO" "$T/deleg")" "run repos: the Request's repo, then the task.md's"
cleanup_all - "$T/deleg" 1214-y-1
assert_eq build/1214-y-2 "$(git -C "$REPO2" for-each-ref --format='%(refname:short)' refs/heads/build)" "cleanup_all: Repo - run: this id's branch in the task.md repo is gone, another id's stays"
assert_eq yes "$([ -d "$T/d/1214-y-2/worktree" ] && echo yes)" "cleanup_all: another id's worktree stays"
# a worktree whose folder is already gone keeps its branch checked out until pruned
rm -rf "$T/d/1214-y-2"
cleanup_all "$REPO2" "$T/deleg" 1214-y-2
assert_eq "" "$(git -C "$REPO2" for-each-ref --format='%(refname:short)' refs/heads/build)" "cleanup_all: a worktree folder already gone does not keep its branch"

# ---- a refused intake ---------------------------------------------------------------------------
printf "You've hit your 5-hour limit. Resets at 6pm\n" > "$T/out-limit"; printf 'all done\n' > "$T/out-ok"
assert_eq ok "$(run_verdict 0 "$T/out-ok")" "verdict: exit 0 is ok"
assert_eq invalid "$(run_verdict 1 "$T/out-ok")" "verdict: a non-zero exit is invalid"
assert_eq limit "$(run_verdict 1 "$T/out-limit")" "verdict: a usage-limit message stops the runner"
assert_eq limit "$(run_verdict 0 "$T/out-limit")" "verdict: the limit message counts at any exit code"

echo
echo "test-run-intake: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
