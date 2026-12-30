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
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

# One template repo on main with file f ("base"), copied for each case.
TEMPLATE="$TMP/template"
git init -q -b main "$TEMPLATE"
echo base > "$TEMPLATE/f"; git -C "$TEMPLATE" add f; git -C "$TEMPLATE" commit -qm base

# Makes a repo on main with file f ("base"), build/<id> in a worktree with one
# commit ("branch") and a task.md. Args: <id> <type> <phase>
# Sets REPO, WT, TASK.
setup() {
  local id="$1" type="$2" phase="$3"
  REPO="$TMP/$id/repo"; WT="$TMP/$id/wt"; TASK="$DELEGATIONS_DIR/$id/task.md"
  mkdir -p "$TMP/$id" "$DELEGATIONS_DIR/$id"
  cp -R "$TEMPLATE" "$REPO"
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
git -C "$REPO" rev-parse -q --verify refs/heads/build/ok-1 >/dev/null && ok "success: branch still there" || bad "success: branch still there"
assert_eq "Landed: $(git -C "$REPO" rev-parse build/ok-1)" "$(grep '^Landed:' "$TASK")" "success: the branch's tip is recorded"
assert_eq "Status: landed | Now: landed on main, not pushed | Next: git -C $REPO push | Blocked on: - | Updated: $(date '+%Y-%m-%d %H:%M')" "$(sed -n 2p "$TASK")" "success: Status line"
assert_eq "Status: second line stays" "$(sed -n 6p "$TASK")" "success: only the first Status line rewritten"
case "$OUT" in *"git -C $REPO push"*) ok "success: push command printed" ;; *) bad "success: push command printed, got '$OUT'" ;; esac
assert_eq "Full check: none recorded.
Landed build/ok-1 on main in $REPO.
Removed the worktree $WT.
The branch build/ok-1 is deleted after its scorecard and any task built on it.
Not pushed.
Push with: git -C $REPO push" "$OUT" "success: one sentence per line"
[ ! -f "$TASK.tmp" ] && ok "success: no tmp file left" || bad "success: no tmp file left"

# the Status writes go through task-field.sh: a held lock stops the land before the rebase, nothing is changed
setup locked-task build done
mkdir "$TASK.lock"; echo "$$" > "$TASK.lock/pid"   # held by a live pid
sha="$(shasum "$TASK")"; head_before="$(git -C "$REPO" rev-parse main)"
TASK_FIELD_WAIT_SEC=0 run_land locked-task
assert_untouched "locked task.md" "$head_before" "$sha"
rm -f "$TASK.lock/pid"; rmdir "$TASK.lock"
run_land locked-task
assert_eq 0 "$RC" "locked task.md: lands once the lock is free"
assert_eq "" "$(ls -A "$(dirname "$TASK")" | grep -E 'task\.md\.(tmp|lock)')" "no task.md tmp or lock left after a land"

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

# Status landing is written before the rebase (git shim records it at the rebase call)
mkdir -p "$TMP/shim"
REAL_GIT="$(command -v git)"
cat > "$TMP/shim/git" <<SHIM
#!/bin/bash
for a in "\$@"; do
  [ "\$a" = --abort ] && exec "$REAL_GIT" "\$@"
done
for a in "\$@"; do
  if [ "\$a" = rebase ]; then grep -m1 '^Status:' "\$SHIM_TASK" > "\$SHIM_OUT"; break; fi
done
exec "$REAL_GIT" "\$@"
SHIM
chmod +x "$TMP/shim/git"

# a conflict from done: the git shim saw landing first, and the Status line is restored byte for byte
setup conflict build done
echo main-side > "$REPO/f"; git -C "$REPO" commit -qam mainside
before="$(git -C "$REPO" rev-parse main)"; sha="$(shasum "$TASK")"
SHIM_TASK="$TASK" SHIM_OUT="$TMP/recorded2" PATH="$TMP/shim:$PATH" run_land conflict
assert_untouched "conflict" "$before" "$sha"
case "$(cat "$TMP/recorded2")" in "Status: landing"*) ok "conflict: landing was set before the rebase" ;; *) bad "conflict: landing set before rebase" ;; esac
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

# a build a pull request delivers is not landed too
setup pr-waiting build pr
sed -i.bak '2a\
PR: https://github.com/o/r/pull/7
' "$TASK"; rm "$TASK.bak"
run_land pr-waiting
assert_untouched "PR open" "$(git -C "$REPO" rev-parse main)" "$(shasum "$TASK")"
case "$ERR" in *"a pull request delivers it: https://github.com/o/r/pull/7"*"M on the board"*) ok "PR open: names it and the way on" ;; *) bad "PR open: message, got '$ERR'" ;; esac
for phase in implement done; do
  sed -i.bak "2s/^Status: [a-z]*/Status: $phase/" "$TASK"; rm "$TASK.bak"
  run_land pr-waiting
  assert_untouched "PR open, Status $phase" "$(git -C "$REPO" rev-parse main)" "$(shasum "$TASK")"
done
setup pr-opening build pr
run_land pr-opening
assert_untouched "PR not open yet" "$(git -C "$REPO" rev-parse main)" "$(shasum "$TASK")"

run_land missing-task
[ "$RC" -ne 0 ] && ok "missing task.md: exit non-zero" || bad "missing task.md: exit non-zero"
case "$ERR" in *"no task.md"*) ok "missing task.md: stderr says so" ;; *) bad "missing task.md: stderr, got '$ERR'" ;; esac

# ---- resumable land ---------------------------------------------------------
# Rewrites the first Status line of the task.md. Args: <task.md> <line>
set_status() {
  { sed -n 1p "$1"; echo "$2"; sed -n '3,$p' "$1"; } > "$1.new" && mv "$1.new" "$1"
}
phase_of() { sed -n 2p "$TASK" | cut -d' ' -f2; }

setup order build done
SHIM_TASK="$TASK" SHIM_OUT="$TMP/recorded" PATH="$TMP/shim:$PATH" run_land order
assert_eq 0 "$RC" "order: exit 0"
case "$(cat "$TMP/recorded")" in "Status: landing | Now: landing build/order, rerun land to finish"*) ok "order: landing written before the rebase" ;; *) bad "order: landing before rebase, got '$(cat "$TMP/recorded")'" ;; esac
assert_eq landed "$(phase_of)" "order: landed at the end"

# rerun on landing, rebase already done: skips the rebase, lands, removes (tree checks skipped)
setup rerun build done
echo other > "$REPO/g"; git -C "$REPO" add g; git -C "$REPO" commit -qm other
git -C "$REPO" rebase -q build/rerun
set_status "$TASK" "Status: landing | Now: landing build/rerun, rerun land to finish | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
echo x > "$REPO/untracked"
head_before="$(git -C "$REPO" rev-parse main)"
run_land rerun
assert_eq 0 "$RC" "rerun landing: exit 0"
assert_eq "$head_before" "$(git -C "$REPO" rev-parse main)" "rerun landing: main HEAD unchanged (no rebase)"
assert_eq landed "$(phase_of)" "rerun landing: Status landed"
[ ! -d "$WT" ] && ok "rerun landing: worktree removed" || bad "rerun landing: worktree removed"

# rerun on landing with a rebase in progress: reports, changes nothing
setup running build done
echo main-side > "$REPO/f"; git -C "$REPO" commit -qam mainside
git -C "$REPO" rebase build/running >/dev/null 2>&1
set_status "$TASK" "Status: landing | Now: landing build/running, rerun land to finish | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
head_before="$(git -C "$REPO" rev-parse HEAD)"; sha="$(shasum "$TASK")"
run_land running
assert_eq 1 "$RC" "rebase running: exit 1"
case "$ERR" in *"rebase is running"*) ok "rebase running: reported" ;; *) bad "rebase running: reported, got '$ERR'" ;; esac
assert_eq "$head_before" "$(git -C "$REPO" rev-parse HEAD)" "rebase running: HEAD unchanged"
assert_eq "$sha" "$(shasum "$TASK")" "rebase running: task.md unchanged"
[ -d "$WT" ] && ok "rebase running: worktree still there" || bad "rebase running: worktree still there"
[ -d "$REPO/.git/rebase-merge" ] && ok "rebase running: rebase left alone" || bad "rebase running: rebase left alone"
git -C "$REPO" rebase --abort

# removal failure: locked worktree. Main and Status are landed, rerun finishes.
setup locked build done
git -C "$REPO" worktree lock "$WT"
run_land locked
assert_eq 1 "$RC" "removal failure: exit 1"
case "$ERR" in *"is landed on main and Status is landed"*"rerun"*) ok "removal failure: message" ;; *) bad "removal failure: message, got '$ERR'" ;; esac
git -C "$REPO" merge-base --is-ancestor "$(git -C "$REPO" rev-parse build/locked)" main && ok "removal failure: main landed" || bad "removal failure: main landed"
assert_eq landed "$(phase_of)" "removal failure: Status landed"
[ -d "$WT" ] && ok "removal failure: worktree still there" || bad "removal failure: worktree still there"
git -C "$REPO" worktree unlock "$WT"
run_land locked
assert_eq 0 "$RC" "removal rerun: exit 0"
[ ! -d "$WT" ] && ok "removal rerun: worktree gone" || bad "removal rerun: worktree gone"
run_land locked
assert_eq 0 "$RC" "nothing left: exit 0"
assert_eq "Build build/locked is already landed.
Its worktree is removed, nothing is left to do." "$OUT" "nothing left: one sentence per line"

# half-deleted worktree after landing: a file that is not the rest of a removal is uncommitted work, so it stays;
# with only files missing it goes
setup half build done
git -C "$REPO" rebase -q build/half
set_status "$TASK" "Status: landed | Now: landed on main, not pushed | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
rm "$WT/f"; echo junk > "$WT/untracked"
run_land half
assert_eq "1 junk" "$RC $(cat "$WT/untracked")" "half-deleted with an untracked file: kept"
case "$ERR" in *"left: checkout $WT: it has uncommitted work"*) ok "half-deleted with an untracked file: says why" ;; *) bad "half-deleted with an untracked file: says why, got '$ERR'" ;; esac
rm "$WT/untracked"
run_land half
assert_eq 0 "$RC" "half-deleted: exit 0"
[ ! -d "$WT" ] && ok "half-deleted: worktree gone" || bad "half-deleted: worktree gone"
assert_eq "" "$(git -C "$REPO" worktree list --porcelain | grep -c "wt$" | sed 's/^0$//')" "half-deleted: no longer registered"

# worktree directory gone but still registered
setup gone build done
git -C "$REPO" rebase -q build/gone
set_status "$TASK" "Status: landed | Now: landed on main, not pushed | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
rm -rf "$WT"
run_land gone
assert_eq 0 "$RC" "dir gone: exit 0"
assert_eq "" "$(git -C "$REPO" worktree list --porcelain | grep -c "gone/wt$" | sed 's/^0$//')" "dir gone: pruned"

# half-deleted worktree whose .git file is already gone, Status landed
setup nogit build done
git -C "$REPO" rebase -q build/nogit
set_status "$TASK" "Status: landed | Now: landed on main, not pushed | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
rm "$WT/.git" "$WT/f"; echo junk > "$WT/untracked"
run_land nogit
assert_eq 0 "$RC" "no .git, landed: exit 0"
[ ! -d "$WT" ] && ok "no .git, landed: worktree gone" || bad "no .git, landed: worktree gone"
assert_eq "" "$(git -C "$REPO" worktree list --porcelain | grep -c "nogit/wt$" | sed 's/^0$//')" "no .git, landed: not registered"

# same, Status landing with the rebase done
setup nogit2 build done
git -C "$REPO" rebase -q build/nogit2
set_status "$TASK" "Status: landing | Now: landing build/nogit2, rerun land to finish | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
rm "$WT/.git" "$WT/f"
run_land nogit2
assert_eq 0 "$RC" "no .git, landing: exit 0"
[ ! -d "$WT" ] && ok "no .git, landing: worktree gone" || bad "no .git, landing: worktree gone"
assert_eq "" "$(git -C "$REPO" worktree list --porcelain | grep -c "nogit2/wt$" | sed 's/^0$//')" "no .git, landing: not registered"
assert_eq landed "$(phase_of)" "no .git, landing: Status landed"

# no .git but build/<id> not in main: the directory is kept
setup nogit3 build done
set_status "$TASK" "Status: landed | Now: landed on main, not pushed | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
rm "$WT/.git"
run_land nogit3
assert_eq 1 "$RC" "no .git, unmerged: exit 1"
[ -d "$WT" ] && ok "no .git, unmerged: directory kept" || bad "no .git, unmerged: directory kept"

# never --force when the branch is not in main: landed Status but unmerged work stays
setup unmerged build done
set_status "$TASK" "Status: landed | Now: landed on main, not pushed | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
echo junk > "$WT/untracked"
run_land unmerged
assert_eq 1 "$RC" "unmerged: exit 1"
[ -d "$WT" ] && ok "unmerged: worktree not forced away" || bad "unmerged: worktree not forced away"

# ---- pushed commits on main that the build lacks ---------------------------------------------------
# Commits a file on the current branch. Args: <checkout> <file> <text> [<subject>]
put() { printf '%s\n' "$3" > "$1/$2"; git -C "$1" add "$2"; git -C "$1" commit -qm "${4:-$3}"; }
subjects() { git -C "$REPO" log --reverse --format=%s "$1" | paste -sd ' ' -; }
rev() { git -C "$REPO" rev-parse "$1"; }
# Gives REPO an origin that has main, as a clone would. Args: <id>
add_origin() {
  git init -q --bare -b main "$TMP/$1/remote.git"
  git -C "$REPO" remote add origin "$TMP/$1/remote.git"
  git -C "$REPO" push -q -u origin main 2>/dev/null
}
# Asserts the landing kept <pushed>, and that a plain push goes through. Args: <label> <pushed sha>
assert_pushes() {
  assert_eq "0 $2 $2" "$RC $(rev origin/main) $(git -C "$REPO" merge-base main origin/main)" "$1: lands, the pushed commits stay as they are"
  assert_eq "" "$(git -C "$REPO" rev-list --merges main)" "$1: no merge commit"
  git -C "$REPO" push -q 2>/dev/null
  assert_eq "$(rev main)" "$(git -C "$TMP/pub/remote.git" rev-parse main)" "$1: a plain push succeeds"
}

# The build changes line 5 twice; main gets a pushed change near it, so the first commit has another patch id there.
# `next` is chained on the build and starts from its commits before the landing.
setup pub build done
printf '%s\n' 1 2 3 4 5 6 7 > "$REPO/n"; git -C "$REPO" add n; git -C "$REPO" commit -qm lines
git -C "$WT" reset -q --hard main
add_origin pub
for text in one two; do sed -i.bak "5s/.*/$text/" "$WT/n"; rm "$WT/n.bak"; git -C "$WT" commit -qam "$text"; done
NEXT_WT="$TMP/pub/next"; NEXT="$DELEGATIONS_DIR/next/task.md"
git -C "$REPO" worktree add -q -b build/next "$NEXT_WT" build/pub
put "$NEXT_WT" c next
mkdir -p "$DELEGATIONS_DIR/next"
sed -e "s,$WT,$NEXT_WT | After: pub," -e 's/t-pub/t-next/' "$TASK" > "$NEXT"
sed -i.bak '3s/.*/3 pushed/' "$REPO/n"; rm "$REPO/n.bak"; git -C "$REPO" commit -qam pushed
git -C "$REPO" push -q 2>/dev/null
put "$REPO" l local
pushed="$(rev origin/main)"; local_tip="$(rev main)"
printf '# Checks\nBase: %s\n' "$(rev main~2)" > "$DELEGATIONS_DIR/pub/checks.md"
run_land pub
assert_eq "base lines pushed local one two" "$(subjects main)" "pushed: the build is on top"
assert_eq "$local_tip" "$(rev main~2)" "pushed: an unpushed local commit stays as it is too"
assert_eq "Landed: $(rev main)" "$(grep '^Landed:' "$TASK")" "pushed: Landed: is in main"
assert_eq "Base: $local_tip" "$(grep '^Base:' "$DELEGATIONS_DIR/pub/checks.md")" "pushed: the build's diff starts at the main it is on"
[ ! -d "$WT" ] && ok "pushed: worktree gone" || bad "pushed: worktree gone"
assert_pushes "pushed" "$pushed"

# the chained build holds the old commits of `pub`, which are on main under new ids
pushed="$(rev main)"
TASK="$NEXT"; WT="$NEXT_WT"
run_land next
assert_eq "base lines pushed local one two next" "$(subjects main)" "chained on old commits: none is doubled"
assert_pushes "chained on old commits" "$pushed"

# only unpushed commits would be rewritten: the build keeps its commit ids
setup unpushed build done
add_origin unpushed
put "$REPO" g other
tip="$(rev build/unpushed)"
run_land unpushed
assert_eq "0 $tip $tip" "$RC $(rev build/unpushed) $(rev main~1)" "unpushed only: the build's commits keep their ids"

# a build that is in main already (here: landed with the one above, then pushed) keeps its commit ids too
git -C "$REPO" push -q 2>/dev/null
WT="$TMP/unpushed/inner"; before="$(rev main)"
git -C "$REPO" worktree add -q -b build/inner "$WT" "$tip"
mkdir -p "$DELEGATIONS_DIR/inner"
sed -e "s,Worktree: .*,Worktree: $WT," -e 's/^Status: landed/Status: done/' -e '/^Landed:/d' "$TASK" > "$DELEGATIONS_DIR/inner/task.md"
TASK="$DELEGATIONS_DIR/inner/task.md"
run_land inner
assert_eq "0 $before Landed: $tip" "$RC $(rev main) $(grep '^Landed:' "$TASK")" "already in main: nothing is rebased"

# a conflict with a pushed commit: main and the build are as before
setup pubconflict build done
put "$REPO" f main-side
add_origin pubconflict
before="$(rev main)"; tip="$(rev build/pubconflict)"; sha="$(shasum "$TASK")"
run_land pubconflict
assert_untouched "pushed conflict" "$before" "$sha"
assert_eq "$tip refs/heads/build/pubconflict " "$(git -C "$WT" rev-parse HEAD) $(git -C "$WT" symbolic-ref HEAD) $(git -C "$WT" status --porcelain)" "pushed conflict: the build is as before"

# the same land interrupted: while the build's rebase runs, a rerun says so; once it is through, a rerun finishes
git -C "$WT" rebase main >/dev/null 2>&1
set_status "$TASK" "Status: landing | Now: landing build/pubconflict, rerun land to finish | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"
sha="$(shasum "$TASK")"
run_land pubconflict
case "$RC $ERR" in "1 "*"rebase is running in $WT"*) ok "build's rebase running: reported" ;; *) bad "build's rebase running: reported, got '$RC $ERR'" ;; esac
assert_eq "$before $sha" "$(rev main) $(shasum "$TASK")" "build's rebase running: nothing changed"
echo both > "$WT/f"; git -C "$WT" add f; GIT_EDITOR=true git -C "$WT" rebase --continue >/dev/null 2>&1
run_land pubconflict
assert_eq "0 landed base main-side branch" "$RC $(phase_of) $(subjects main)" "build rebased, main not yet: a rerun finishes"

# ---- the last full check in the output ---------------------------------------------------------
# land.sh only prints the `Result:` header that `run-checks.sh --full` writes into full.md.
full_line() { bash -c '. "$1" && full_check_line "$2"' _ "$LAND" "$1"; }
write_full() { printf '# Full check 2026-12-15 16:39 @ diff 75042bb77000\nSource: ## Full check in task.md\n%s\n\n| Part | Check | Result | Exit |\n' "$1" > "$TMP/full.md"; full_line "$TMP/full.md"; }

assert_eq "Full check: none recorded." "$(full_line "$TMP/no-such-full.md")" "full check: no full.md"
assert_eq "Full check: passed." "$(write_full "Result: passed")" "full check: passed"
assert_eq "Full check: FAILED: B, a|b." "$(write_full "Result: FAILED: B, a|b")" "full check: FAILED, the names as written"
assert_eq "Full check: FAILED, also on main without this build: B." "$(write_full "Result: FAILED, also on main without this build: B")" "full check: also on main"
assert_eq "Full check: nothing ran." "$(write_full "Result: nothing ran")" "full check: nothing ran"
assert_eq "Full check: result not recorded, see $TMP/full.md." "$(write_full "base: B failing on main (also fails on base abc)")" "full check: a full.md from before the Result header"

# the REAL writer into land.sh's reader: run-checks.sh --full on a task, then a land.
# Args: <id> <part name> <command>; main has f=base, the branch has f=branch.
real_full() {
  printf '\n## Full check\n\n- `%s` — %s\n' "$3" "$2" >> "$DELEGATIONS_DIR/$1/task.md"
  bash "$(dirname "$LAND")/run-checks.sh" --full "$DELEGATIONS_DIR/$1" "$WT" >/dev/null 2>&1
}
fixture_full() {   # <id> <Result: text>: a full.md as run-checks.sh --full writes it (its verdicts are tested in test-run-checks.sh)
  printf '# Full check 2026-12-15 16:39 @ diff 75042bb77000\nSource: ## Full check in task.md\nResult: %s\n\n| Part | Check | Result | Exit |\n' "$2" > "$DELEGATIONS_DIR/$1/full.md"
}
landed_ok() {   # exit 0, Status landed, worktree gone
  assert_eq 0 "$RC" "$1: land still exits 0"
  assert_eq landed "$(phase_of)" "$1: Status landed"
  [ ! -d "$WT" ] && ok "$1: worktree removed" || bad "$1: worktree removed"
}

setup red build done
real_full red B false
run_land red
landed_ok "red (also on main)"
assert_eq "Full check: FAILED, also on main without this build: B.
Landed build/red on main in $REPO.
Removed the worktree $WT.
The branch build/red is deleted after its scorecard and any task built on it.
Not pushed.
Push with: git -C $REPO push" "$OUT" "red (also on main): the warning is the first line"

setup broke build done
fixture_full broke 'FAILED: B'
run_land broke
landed_ok "red (broken by the change)"
assert_eq "Full check: FAILED: B." "$(printf '%s\n' "$OUT" | sed -n 1p)" "red (broken by the change): the warning is the first line"

setup green build done
fixture_full green passed
run_land green
landed_ok "green"
assert_eq "Landed build/green on main in $REPO.
Removed the worktree $WT.
The branch build/green is deleted after its scorecard and any task built on it.
Full check: passed.
Not pushed.
Push with: git -C $REPO push" "$OUT" "green: passed line after the landing lines"

# the line is also printed when the removal fails (the build is landed then too)
setup lockedred build done
fixture_full lockedred 'FAILED, also on main without this build: B'
git -C "$REPO" worktree lock "$WT"
run_land lockedred
assert_eq 1 "$RC" "removal failure with a red full check: exit 1"
assert_eq "Full check: FAILED, also on main without this build: B." "$OUT" "removal failure: the Full check line is printed"
git -C "$REPO" worktree unlock "$WT"

# the sweep deletes the branch of a landed task; a rerun of land still works without it
setup swept build done
run_land swept
: > "$DELEGATIONS_DIR/swept/scorecard.md"
( . ./cleanup.sh; delete_landed_branches ) 2>/dev/null
git -C "$REPO" rev-parse -q --verify refs/heads/build/swept >/dev/null && bad "sweep after land: branch deleted" || ok "sweep after land: branch deleted"
run_land swept
assert_eq "0 Build build/swept is already landed.
Its worktree is removed, nothing is left to do." "$RC $OUT" "sweep after land: rerun says nothing is left"

# a commit that reaches build/<id> while the rebase runs is not in main: nothing is recorded, the branch stays
setup late build done
echo other > "$REPO/g"; git -C "$REPO" add g; git -C "$REPO" commit -qm other   # main moved on, so the rebase rewrites
cat > "$REPO/.git/hooks/post-rewrite" <<HOOK
#!/bin/bash
unset \$(git rev-parse --local-env-vars)
echo late > "$WT/late"; git -C "$WT" add late; git -C "$WT" commit -qm LATE
HOOK
chmod +x "$REPO/.git/hooks/post-rewrite"
run_land late
assert_eq "1 LATE" "$RC $(git -C "$REPO" show -s --format=%s build/late)" "late commit: the checkout with an unlanded commit stays"
assert_eq "" "$(grep '^Landed:' "$TASK")" "late commit: no Landed: line"
[ -d "$WT" ] && ok "late commit: worktree kept" || bad "late commit: worktree kept"
case "$ERR" in *"left: checkout $WT: build/late has commits that were not landed"*) ok "late commit: says why" ;; *) bad "late commit: says why, got '$ERR'" ;; esac
: > "$DELEGATIONS_DIR/late/scorecard.md"
( . ./cleanup.sh; delete_landed_branches ) 2>/dev/null
assert_eq LATE "$(git -C "$REPO" log -1 --format=%s build/late 2>/dev/null)" "late commit: the sweep keeps the branch, LATE still reachable"

# ---- land runs the task's cleanup: tmp/ and the listed things go with the worktree, the records stay ----------
setup clean build done
mkdir -p "$DELEGATIONS_DIR/clean/tmp/x" "$DELEGATIONS_DIR/clean/artifacts"
: > "$DELEGATIONS_DIR/clean/cleanup.list"; : > "$DELEGATIONS_DIR/clean/artifacts/report.md"
git -C "$REPO" worktree add -q --detach "$DELEGATIONS_DIR/clean/tmp/extra" main
run_land clean
assert_eq "0 " "$RC $(ls "$DELEGATIONS_DIR/clean/tmp" 2>/dev/null)" "cleanup on land: tmp/ is gone"
assert_eq 1 "$(git -C "$REPO" worktree list | wc -l | tr -d ' ')" "cleanup on land: the extra checkout and the worktree are gone"
[ -f "$DELEGATIONS_DIR/clean/artifacts/report.md" ] && ok "cleanup on land: artifacts stay" || bad "cleanup on land: artifacts stay"
assert_eq landed "$(sed -n '1s/.*(\([a-z]*\)).*/\1/p' "$DELEGATIONS_DIR/clean/cleanup.md")" "cleanup on land: marked for the landed state"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
