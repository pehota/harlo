#!/bin/bash
#
# test-land.sh — tests for land.sh on throwaway git repos (mktemp, removed on exit).

set -u
cd "$(dirname "$0")" || exit 1
LAND="$PWD/land.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi
}

# Drop repo-local git env a hook may export, so nothing writes into the real repo.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export DELEGATIONS_DIR="$TMP/d"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# Makes a repo on main with file f ("base"), build/<id> in a worktree with one
# commit ("branch") and a task.md. Args: <id> <type> <phase>
# Sets REPO, WT, TASK.
setup() {
  local id="$1" type="$2" phase="$3"
  REPO="$TMP/$id/repo"; WT="$TMP/$id/wt"; TASK="$DELEGATIONS_DIR/$id/task.md"
  mkdir -p "$REPO" "$DELEGATIONS_DIR/$id"
  git init -q -b main "$REPO"
  echo base > "$REPO/f"; git -C "$REPO" add f; git -C "$REPO" commit -qm base
  git -C "$REPO" worktree add -q -b "build/$id" "$WT"
  echo branch > "$WT/f"; git -C "$WT" commit -qam branch
  cat > "$TASK" <<TASKMD
# t
Status: $phase | Now: x | Next: land | Blocked on: - | Updated: 2026-01-01 00:00
Type: $type | Iteration: 0/8 | Lead: t-$id
Repo: $REPO | Worktree: $WT
Status: second line stays
TASKMD
}

# Runs land.sh; sets OUT (stdout), ERR (stderr), RC.
run_land() {
  OUT="$(bash "$LAND" "$1" 2>"$TMP/err")"; RC=$?
  ERR="$(cat "$TMP/err")"
}

# Asserts a refusal changed nothing. Args: <label> <main head before> <task.md sha before>
assert_untouched() {
  [ "$RC" -ne 0 ] && ok "$1: exit non-zero" || bad "$1: exit non-zero (got 0)"
  case "$ERR" in *"land: refused"*) ok "$1: refusal on stderr" ;; *) bad "$1: refusal on stderr, got '$ERR'" ;; esac
  assert_eq "$2" "$(git -C "$REPO" rev-parse main)" "$1: main HEAD unchanged"
  [ -d "$WT" ] && ok "$1: worktree still there" || bad "$1: worktree still there"
  assert_eq "$3" "$(shasum "$TASK")" "$1: task.md byte-identical"
  [ ! -d "$REPO/.git/rebase-merge" ] && [ ! -d "$REPO/.git/rebase-apply" ] && ok "$1: no rebase left running" || bad "$1: rebase left running"
}

# ---- success ----------------------------------------------------------------
setup ok-1 build done
echo other > "$REPO/g"; git -C "$REPO" add g; git -C "$REPO" commit -qm other   # main moved on, no conflict
tip="$(git -C "$REPO" rev-parse build/ok-1)"
run_land ok-1
assert_eq 0 "$RC" "success: exit 0"
assert_eq "branch" "$(git -C "$REPO" show -s --format=%s main~1)" "success: branch commit under main tip"
assert_eq "other" "$(git -C "$REPO" show -s --format=%s main)" "success: main replayed on the branch"
git -C "$REPO" merge-base --is-ancestor "$tip" main && ok "success: branch tip is in main" || bad "success: branch tip is in main"
[ ! -d "$WT" ] && ok "success: worktree gone" || bad "success: worktree gone"
git -C "$REPO" rev-parse -q --verify refs/heads/build/ok-1 >/dev/null && ok "success: branch kept" || bad "success: branch kept"
assert_eq "Status: landed | Now: landed on main, not pushed | Next: git -C $REPO push | Blocked on: - | Updated: $(date '+%Y-%m-%d %H:%M')" "$(sed -n 2p "$TASK")" "success: Status line"
assert_eq "Status: second line stays" "$(sed -n 5p "$TASK")" "success: only the first Status line rewritten"
case "$OUT" in *"git -C $REPO push"*) ok "success: push command printed" ;; *) bad "success: push command printed, got '$OUT'" ;; esac
[ ! -f "$TASK.tmp" ] && ok "success: no tmp file left" || bad "success: no tmp file left"

# fast-forward case: main untouched since the branch point
setup ok-2 build done
run_land ok-2
assert_eq "$(git -C "$REPO" rev-parse build/ok-2)" "$(git -C "$REPO" rev-parse main)" "fast-forward: main HEAD = branch tip"

# never pushes: a remote that would reject / record any push stays untouched
setup nopush build done
git init -q --bare "$TMP/nopush/remote.git"
git -C "$REPO" remote add origin "$TMP/nopush/remote.git"
run_land nopush
assert_eq "" "$(git -C "$TMP/nopush/remote.git" for-each-ref)" "no push: remote has no refs"

# ---- refusals ---------------------------------------------------------------
setup dirty-main build done
echo x > "$REPO/untracked"
run_land dirty-main
assert_untouched "dirty main" "$(git -C "$REPO" rev-parse main)" "$(shasum "$TASK")"

setup dirty-wt build done
echo x > "$WT/untracked"
run_land dirty-wt
assert_untouched "dirty worktree" "$(git -C "$REPO" rev-parse main)" "$(shasum "$TASK")"

setup conflict build done
echo main-side > "$REPO/f"; git -C "$REPO" commit -qam mainside
before="$(git -C "$REPO" rev-parse main)"; sha="$(shasum "$TASK")"
run_land conflict
assert_untouched "conflict" "$before" "$sha"
assert_eq "" "$(git -C "$REPO" status --porcelain)" "conflict: main checkout clean after abort"

setup research research done
run_land research
assert_untouched "research task" "$(git -C "$REPO" rev-parse main)" "$(shasum "$TASK")"

setup review build review
run_land review
assert_untouched "not done" "$(git -C "$REPO" rev-parse main)" "$(shasum "$TASK")"

setup off-main build done
git -C "$REPO" switch -q -c other
run_land off-main
assert_untouched "main checkout not on main" "$(git -C "$REPO" rev-parse main)" "$(shasum "$TASK")"

run_land missing-task
[ "$RC" -ne 0 ] && ok "missing task.md: exit non-zero" || bad "missing task.md: exit non-zero"
case "$ERR" in *"no task.md"*) ok "missing task.md: stderr says so" ;; *) bad "missing task.md: stderr, got '$ERR'" ;; esac

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
