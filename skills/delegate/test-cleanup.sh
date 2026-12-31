#!/bin/bash
#
# test-cleanup.sh — tests for cleanup.sh and drop.sh: what each way a task ends removes and keeps. Everything is
# scratch: HOME, DELEGATIONS_DIR, INTAKE_DIR, throwaway repos, stub hc, podman and docker on PATH, and child
# processes this suite starts itself. Nothing under the user's ~/.harlo, no real hc or engine.

set -u
cd "$(dirname "$0")" || exit 1
SRC="$PWD"
CLEAN="$SRC/cleanup.sh"
DROP="$SRC/drop.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() { if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi; }
assert_has() { case "$2" in *"$1"*) ok "$3" ;; *) bad "$3: '$1' not in '$2'" ;; esac; }
assert_there() { if [ -e "$1" ] || [ -L "$1" ]; then ok "$2"; else bad "$2: $1 is gone"; fi; }
assert_gone() { if [ ! -e "$1" ] && [ ! -L "$1" ]; then ok "$2"; else bad "$2: $1 is still there"; fi; }

# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars 2>/dev/null)
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 HARLO_LEAD HARLO_DELEGATE HARLO_PING HC_SESSION HARLO_LEADS_SESSION
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

TMP="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
PIDS=""
finish() {
  local p
  for p in $PIDS; do kill -KILL "$p" 2>/dev/null; done
  chmod -R u+w "$TMP" 2>/dev/null
  rm -rf "$TMP"
}
trap finish EXIT

export HOME="$TMP/home"
export DELEGATIONS_DIR="$HOME/.harlo/delegations" INTAKE_DIR="$HOME/.harlo/intake"
D="$DELEGATIONS_DIR"
export CLEANUP_WAIT_SEC=1 CLEANUP_LOCK_SEC=1
export HARLO_LEADS_SESSION=test-leads
export HC_STATE="$TMP/hc" CT="$TMP/containers"
mkdir -p "$D" "$INTAKE_DIR" "$HC_STATE" "$CT" "$TMP/bin" "$TMP/projects"

# ---- stubs ---------------------------------------------------------------------
# hc: a live lead of task <id> is the file lead-<id> holding its name; intakes holds the live intake names.
cat > "$TMP/bin/hc" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$HC_STATE/log"
[ ! -f "$HC_STATE/broken" ] || { echo "hc: no daemon" >&2; exit 1; }
list() { jq -R . | jq -s '{terminals: map({name: ., state: "live"})}'; }
case "$1" in
  ls)
    case "$*" in
      *role=intake*) cat "$HC_STATE/intakes" 2>/dev/null | list ;;
      *) args="$*"; id="${args#*task=}"; id="${id%% *}"; cat "$HC_STATE/lead-$id" 2>/dev/null | list ;;
    esac ;;
  kill)
    [ ! -f "$HC_STATE/nokill" ] || exit 1
    for f in "$HC_STATE"/lead-*; do [ "$(cat "$f" 2>/dev/null)" != "$2" ] || rm -f "$f"; done
    # a lead that writes its Status once more on the way out
    [ ! -f "$HC_STATE/last-words" ] || bash "$HC_STATE/last-words" ;;
  get) echo '{"state":"missing"}' ;;
esac
STUB
# podman knows the containers that are files in $CT; docker knows none
cat > "$TMP/bin/podman" <<'STUB'
#!/bin/bash
printf 'podman %s\n' "$*" >> "$CT/.log"
[ ! -f "$CT/.down" ] || { echo "cannot connect" >&2; exit 125; }
case "$1" in
  container) [ -f "$CT/$5" ] && cat "$CT/$5" ;;
  ps) cat "$CT"/* 2>/dev/null; true ;;
  stop) true ;;
  rm) for f in "$CT"/*; do [ "$(cat "$f")" != "$3" ] || rm -f "$f"; done ;;
  *) exit 1 ;;
esac
STUB
cat > "$TMP/bin/docker" <<'STUB'
#!/bin/bash
printf 'docker %s\n' "$*" >> "$CT/.log"
exit 1
STUB
chmod +x "$TMP/bin/hc" "$TMP/bin/podman" "$TMP/bin/docker"
export PATH="$TMP/bin:$PATH"
REAL_GIT="$(command -v git)"

# ---- fixtures ------------------------------------------------------------------
TEMPLATE="$TMP/template"
git init -q -b main "$TEMPLATE"
echo base > "$TEMPLATE/f"; echo other > "$TEMPLATE/g"; echo '*.ignored' > "$TEMPLATE/.gitignore"
git -C "$TEMPLATE" add -A; git -C "$TEMPLATE" commit -qm base

# The files of a task folder that are never removed.
RECORDS="task.md scorecard.md scorecard.log agent-time.log checks.md full.md full.log findings.md verdict-1.md spawn-counts.log"
KEPT_FILES="artifacts/report.md raw/data.csv pr/body.md"

set_status() { bash "$SRC/task-field.sh" set-line "$TASK" Status "Status: $1 | Next: - | Blocked on: - | Updated: 2026-01-01 00:00"; }

# A task with tmp/ and an empty list. A build gets a repo and its checkout on build/<id> with one commit.
# Sets ID TDIR TASK REPO WT. Args: <id> <research|build> <status: `phase | Now: x`>
mk_task() {
  ID="$1"; TDIR="$D/$1"; TASK="$TDIR/task.md"; REPO="-"; WT="-"
  rm -rf "$TDIR" "${TMP:?}/$1"
  mkdir -p "$TDIR/tmp" "$TDIR/artifacts" "$TDIR/raw" "$TDIR/pr" "$TMP/$1"
  : > "$TDIR/cleanup.list"
  if [ "$2" = build ]; then
    REPO="$TMP/$1/repo"; WT="$TDIR/worktree"
    cp -R "$TEMPLATE" "$REPO"
    git -C "$REPO" worktree add -q -b "build/$1" "$WT"
    echo branch > "$WT/f"; git -C "$WT" commit -qam work
  fi
  cat > "$TASK" <<TASKMD
# $1 t

Status: $3 | Next: - | Blocked on: - | Updated: 2026-01-01 00:00
Type: $2 | Iteration: 0/8 | Lead: t-$1 | Ping: board | Ping-session: leads | Created: 2020-01-01 00:00
Repo: $REPO | Worktree: $WT

## Goal (the user's words)
x
TASKMD
}
records() {
  local f
  for f in $RECORDS; do [ "$f" = task.md ] || echo "$f of $ID" > "$TDIR/$f"; done
  for f in $KEPT_FILES; do echo "$f of $ID" > "$TDIR/$f"; done
}
records_sum() { (cd "$TDIR" && cksum $RECORDS $KEPT_FILES); }

OUT=""; OUT_LAST=""; ERR=""; RC=0
run() { OUT="$(bash "$CLEAN" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; OUT_LAST="${OUT##*$'\n'}"; }
drop() { OUT="$(bash "$DROP" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }
has_branch() { git -C "$REPO" rev-parse -q --verify "refs/heads/$1" >/dev/null && echo yes || echo no; }
# Starts a child of this suite; sets PID. Args: <command>...
start() { "$@" </dev/null >/dev/null 2>&1 & PID=$!; PIDS="$PIDS $PID"; disown "$PID"; }
ended() { case "$(ps -o state= -p "$1" 2>/dev/null)" in ''|*Z*) return 0 ;; esac; return 1; }
assert_ended() { if ended "$1"; then ok "$2"; else bad "$2: pid $1 runs"; fi; }
assert_running() { if ended "$1"; then bad "$2: pid $1 ended"; else ok "$2"; fi; }
# Waits for a file with text, 10 s at most. Args: <file>
wait_file() { local i; for i in $(seq 1 200); do [ -s "$1" ] && return 0; sleep 0.05; done; return 1; }
list_of() { cat "$TDIR/cleanup.list"; }

# ---- one case per way a task ends: the same things made, what goes and what stays -----------------------------
# A task's usual leftovers: a file in tmp/, a recorded process, container, folder outside, extra checkout and
# branch; and of each one that is not recorded. Needs a build or research task. Args: none
make_things() {
  records
  echo x > "$TDIR/tmp/note"
  mkdir -p "$TDIR/verify/deep" "$TMP/$ID/listed" "$TMP/$ID/unlisted" "$TDIR/unlisted"
  echo x > "$TDIR/verify/deep/f"
  run add path "$TDIR/verify" "$ID"
  run add path "$TMP/$ID/listed" "$ID"
  start sleep 300; LISTED_PID=$PID
  run add pid "$LISTED_PID" "$ID"
  start sleep 300; FREE_PID=$PID
  echo "full-$ID" > "$CT/c-$ID"; echo "full-free-$ID" > "$CT/free-$ID"
  run add container "c-$ID" "$ID"
}
assert_things_gone() {
  assert_gone "$TDIR/tmp" "$1: tmp/ is gone"
  assert_gone "$TDIR/verify" "$1: a recorded folder in the task folder is gone"
  assert_gone "$TMP/$ID/listed" "$1: a recorded temp folder is gone"
  assert_ended "$LISTED_PID" "$1: the recorded process is stopped"
  assert_gone "$CT/c-$ID" "$1: the recorded container is removed"
  assert_there "$TMP/$ID/unlisted" "$1: an unlisted temp folder stays"
  assert_there "$TDIR/unlisted" "$1: an unlisted folder in the task folder stays"
  assert_running "$FREE_PID" "$1: an unlisted process runs on"
  assert_there "$CT/free-$ID" "$1: an unlisted container stays"
  assert_eq "$BEFORE" "$(records_sum)" "$1: every record is there, byte for byte"
}

mk_task research research "done | Now: report ready"; make_things; BEFORE="$(records_sum)"
run run research
assert_eq "0 cleanup: research (done): 5 removed, 0 left" "$RC $(printf '%s\n' "$OUT" | tail -n 1)" "research done: the result line"
assert_things_gone "research done"
assert_eq "status done - 2026-01-01 00:00" "$(cut -f2- "$TDIR/timeline.log" | tr '\t' ' ')" "timeline: an end nobody logged is caught by the cleanup, the log stays"
assert_has "removed: path $TMP/research/listed" "$OUT" "research done: one line per removed thing"
run check research; assert_eq 0 "$RC" "check: passes after a run"
run run research; assert_eq "0 cleanup: research (done): 0 removed, 0 left" "$RC $OUT" "a second run removes nothing"
mkdir -p "$TDIR/tmp"; echo y > "$TDIR/tmp/later"
run check research; assert_eq 1 "$RC" "check: fails once tmp/ holds something again"
run run research; run check research; assert_eq 0 "$RC" "check: passes again"
mkdir "$TMP/research/listed"
run run research
assert_there "$TMP/research/listed" "a folder made again after it was removed is not deleted"
assert_has "gone	path	$TMP/research/listed" "$(list_of)" "the list keeps what was removed"
run add path "$TMP/research/listed" research
run check research; assert_eq 1 "$RC" "check: an add after the run needs a new run"
assert_has "has not run" "$ERR" "check: says why"

for way in "bdone|done | Now: all green|done" "bstop|done | Now: stopped|ended" "bcancel|done | Now: cancelled, x stopped, never launched|ended" \
  "bdecl|done | Now: declined, never launched|ended" "bfail|done | Now: repo not trusted, never launched|ended" \
  "bpr|pr | Now: waiting for review|pr" "bland|landed | Now: landed on main, not pushed|landed"; do
  id="${way%%|*}"; status="${way#*|}"; key="${status##*|}"; status="${status%|*}"
  mk_task "$id" build "$status"; make_things
  git -C "$REPO" branch task-made
  run add branch "$REPO:task-made" "$ID"
  git -C "$REPO" worktree add -q --detach "$TMP/$id/extra" main
  run add worktree "$TMP/$id/extra" "$ID"
  if [ "$key" = landed ]; then
    git -C "$REPO" merge -q --ff-only "build/$id"
    bash "$SRC/task-field.sh" put-line "$TASK" Landed "Landed: $(git -C "$REPO" rev-parse "build/$id")"
  fi
  BEFORE="$(records_sum)"
  [ "$key" != landed ] || rm "$TDIR/scorecard.md"   # not scored yet: the branch stays
  run run "$id"
  [ "$key" != landed ] || echo "scorecard.md of $ID" > "$TDIR/scorecard.md"
  assert_eq "0 ($key)" "$RC $(printf '%s\n' "$OUT" | tail -n 1 | grep -o '([a-z]*)')" "$id: state"
  assert_things_gone "$id"
  assert_gone "$TMP/$id/extra" "$id: the recorded extra checkout is removed"
  assert_eq no "$(has_branch task-made)" "$id: the recorded branch is deleted"
  case "$key" in
    done|pr) assert_there "$WT/f" "$id: the checkout stays until the user decides" ;;
    *) assert_gone "$WT" "$id: the checkout is removed"; assert_has "removed: checkout $WT" "$OUT" "$id: and said" ;;
  esac
  assert_eq yes "$(has_branch "build/$id")" "$id: the branch of the task stays"
done

# the landed branch waits for the scorecard
mk_task scored build "landed | Now: x"; records; rm "$TDIR/scorecard.md"
git -C "$REPO" merge -q --ff-only build/scored
bash "$SRC/task-field.sh" put-line "$TASK" Landed "Landed: $(git -C "$REPO" rev-parse build/scored)"
run run scored
assert_eq "yes " "$(has_branch build/scored) $(ls -d "$WT" 2>/dev/null)" "no scorecard.md: the branch stays, the checkout goes"
run sweep; assert_eq yes "$(has_branch build/scored)" "no scorecard.md: the sweep keeps it too"
: > "$TDIR/scorecard.md"
run sweep
assert_eq no "$(has_branch build/scored)" "with a scorecard.md the branch goes"
assert_has "removed: branch $REPO:build/scored (was " "$OUT" "and the sweep says so"

# a scorecard written after the cleanup is the one written before it, but for the time it was written
card() { grep -v '^Scored ' "$1"; }
for way in "card-done|done | Now: all green" "card-stop|done | Now: stopped" "card-land|landed | Now: x"; do
  id="${way%%|*}"; mk_task "$id" build "${way#*|}"; records; rm "$TDIR/scorecard.md" "$TDIR/agent-time.log"
  printf 'Base: %s\n' "$(git -C "$REPO" rev-parse main)" > "$TDIR/checks.md"
  case "$id" in card-land)
    git -C "$REPO" merge -q --ff-only "build/$id"
    bash "$SRC/task-field.sh" put-line "$TASK" Landed "Landed: $(git -C "$REPO" rev-parse "build/$id")" ;;
  esac
  echo x > "$TDIR/tmp/note"
  CLAUDE_PROJECTS_DIR="$TMP/projects" bash "$SRC/scorecard.sh" "$TDIR" >/dev/null 2>&1
  cp "$TDIR/scorecard.md" "$TMP/card.before"; rm "$TDIR/scorecard.md"
  run run "$id"
  CLAUDE_PROJECTS_DIR="$TMP/projects" bash "$SRC/scorecard.sh" "$TDIR" >/dev/null 2>&1
  assert_has "| files_changed | 1 |" "$(cat "$TDIR/scorecard.md")" "$id: the scorecard sees the diff"
  assert_eq "$(card "$TMP/card.before")" "$(card "$TDIR/scorecard.md")" "$id: the same scorecard after the cleanup"
  run run "$id"   # a landed task's branch goes now that it is scored
  CLAUDE_PROJECTS_DIR="$TMP/projects" bash "$SRC/scorecard.sh" "$TDIR" >/dev/null 2>&1
  assert_eq "$(card "$TMP/card.before")" "$(card "$TDIR/scorecard.md")" "$id: and after the branch rule ran"
done

# ---- a task that goes on is left alone ------------------------------------------------------------------------
for way in "paused|paused | Now: need you" "run|implement | Now: x" "queued|queued | Now: waits" "launching|launching | Now: x" \
  "landing|landing | Now: x" "opening|pr | Now: opening PR" "publish|pr | Now: publish round 2"; do
  id="on-${way%%|*}"; mk_task "$id" build "${way#*|}"; echo x > "$TDIR/tmp/note"
  start sleep 300; run add pid "$PID" "$id"
  run run "$id"
  assert_eq 1 "$RC" "$id: refused"
  assert_has "the task goes on, nothing removed" "$ERR" "$id: says why"
  assert_eq "yes x" "$(ended "$PID" || echo yes) $(cat "$TDIR/tmp/note" "$WT/f" | head -n 1)" "$id: process, tmp/ and checkout untouched"
  run check "$id"; assert_eq 1 "$RC" "$id: check fails"
done
mk_task on-round build "pr | Now: waiting for review"; bash "$SRC/task-field.sh" put-line "$TASK" "PR round" "PR round: 1"
run run on-round; assert_eq 1 "$RC" "pr with a round line: refused"

# ---- uncommitted work and unreachable commits keep a checkout --------------------------------------------------
for what in untracked modified staged deleted; do
  mk_task "dirty-$what" build "done | Now: stopped"
  case "$what" in
    untracked) echo mine > "$WT/new" ;;
    modified) echo mine > "$WT/g" ;;
    staged) echo mine > "$WT/new"; git -C "$WT" add new ;;
    deleted) rm "$WT/g" ;;
  esac
  run run "$ID"
  assert_eq "0 1" "$RC $(printf '%s\n' "$OUT" | grep -c "^left: checkout $WT: it has uncommitted work")" "$what: kept and named"
  assert_there "$WT/f" "$what: the checkout stays"
  run check "$ID"; assert_eq 0 "$RC" "$what: what stays does not block done"
done
mk_task ignored build "done | Now: stopped"; echo junk > "$WT/x.ignored"
run run ignored; assert_gone "$WT" "ignored files only: the checkout goes"
mk_task off-branch build "done | Now: stopped"; git -C "$WT" switch -q --detach
run run off-branch; assert_has "its HEAD is not on build/off-branch" "$OUT" "own checkout off its branch: kept"
mk_task locked build "done | Now: stopped"; git -C "$REPO" worktree lock "$WT"
run run locked; assert_has "it is locked" "$OUT" "locked checkout: kept"
mk_task unlanded build "landed | Now: x"
run run unlanded
assert_has "build/unlanded has commits that were not landed" "$OUT" "landed with commits that are not on main: kept"
assert_there "$WT/f" "and the checkout stays"
mk_task extras build "done | Now: all green"
git -C "$REPO" worktree add -q --detach "$TDIR/tmp/dirty" main; echo mine > "$TDIR/tmp/dirty/new"
git -C "$REPO" worktree add -q --detach "$TDIR/tmp/lost" main; echo c > "$TDIR/tmp/lost/c"
git -C "$TDIR/tmp/lost" add c; git -C "$TDIR/tmp/lost" commit -qm lost
git -C "$REPO" worktree add -q --detach "$TDIR/tmp/clean" main
git -C "$REPO" worktree add -q --detach "$TMP/extras/recorded" main; echo mine > "$TMP/extras/recorded/new"
run add worktree "$TMP/extras/recorded"  extras
git -C "$REPO" worktree add -q --detach "$TMP/extras/holder/wt" main; echo mine > "$TMP/extras/holder/wt/new"
run add path "$TMP/extras/holder" extras
git -C "$REPO" worktree add -q --detach "$TMP/extras/unlisted" main
mkdir -p "$TDIR/tmp/other"; echo x > "$TDIR/tmp/other/x"
run run extras
assert_there "$TDIR/tmp/dirty/new" "a dirty checkout below tmp/ stays"
assert_there "$TDIR/tmp/lost/c" "a checkout whose commit is on no ref stays"
assert_has "is on no branch, tag or remote" "$OUT" "and says why"
assert_gone "$TDIR/tmp/clean" "a clean checkout below tmp/ goes"
assert_gone "$TDIR/tmp/other" "the rest of tmp/ goes"
assert_there "$TMP/extras/recorded/new" "a dirty recorded checkout stays"
assert_there "$TMP/extras/holder/wt/new" "a recorded folder holding a dirty checkout stays"
assert_there "$TMP/extras/unlisted/f" "an unlisted checkout outside tmp/ is never touched"
assert_eq 1 "$(printf '%s\n' "$OUT" | grep -c "left: worktree $TMP/extras/recorded:")" "a kept checkout is named once"
run check extras; assert_eq 0 "$RC" "a checkout kept in tmp/ does not block done"

# ---- add refuses what a task may not have made -----------------------------------------------------------------
mk_task refuse build "implement | Now: x"; records
mk_task other research "implement | Now: x"
ID=refuse; TDIR="$D/refuse"; TASK="$TDIR/task.md"; REPO="$TMP/refuse/repo"; WT="$TDIR/worktree"
mkdir -p "$TDIR/harness" "$TDIR/pr-old-1" "$TDIR/harness.old" "$TMP/refuse/real" "$D/other/tmp/x" "$INTAKE_DIR/sent" "$REPO/sub"
ln -s "$TMP/refuse/real" "$TMP/refuse/link"
git -C "$REPO" worktree add -q --detach "$TMP/refuse/linked" main
for p in "$HOME" "$HOME/.harlo" "$D" "$INTAKE_DIR" "$INTAKE_DIR/sent" "$REPO" "$REPO/sub" "$REPO/f" "$TMP/refuse" "$D/other" "$D/other/tmp/x" \
  "$TDIR" "$TDIR/tmp" "$TDIR/artifacts" "$TDIR/artifacts/report.md" "$TDIR/ARTIFACTS" "$TDIR/raw" "$TDIR/pr" "$TDIR/pr-old-1" "$TDIR/harness" \
  "$TDIR/harness.old" "$WT" "$WT/f" /tmp /usr/share "$TMP/refuse/link" "$TMP/refuse/nothing" "$TMP/refuse/real/.." "$TMP/refuse/linked" \
  "$TDIR/task.md" "$TDIR/scorecard.md" "$TDIR/scorecard.log" "$TDIR/agent-time.log" "$TDIR/checks.md" "$TDIR/full.md" "$TDIR/findings.md" \
  "$TDIR/verdict-1.md" "$TDIR/spawn-counts.log" "$TDIR/cleanup.list"; do
  [ -e "$p" ] || [ "$p" = "$TMP/refuse/nothing" ] || [ "$p" = "$TDIR/ARTIFACTS" ] || { bad "refusal fixture missing: $p"; continue; }
  run add path "$p" refuse
  assert_eq 1 "$RC" "add path refused: ${p#"$TMP"/}"
done
run add path "$TDIR/task.md" refuse; assert_has "Make it in $TDIR/tmp/ instead" "$ERR" "the refusal says what to do"
for p in "-rf" "a	b" "a
b" ""; do run add path "$p" refuse; assert_eq 1 "$RC" "add refuses the value '$p'"; done
run add worktree "$REPO" refuse; assert_eq 1 "$RC" "add worktree refuses a main checkout"
run add worktree "$TMP/refuse/real" refuse; assert_eq 1 "$RC" "add worktree refuses a plain folder"
run add worktree "$WT" refuse; assert_eq 1 "$RC" "add worktree refuses the task's own checkout"
run add container nope refuse; assert_eq 1 "$RC" "add container refuses one no engine knows"
start sleep 300
for p in 0 1 x "$$" 99999999; do run add pid "$p" refuse; assert_eq 1 "$RC" "add pid refuses $p"; done
root_pid="$(ps -axo pid=,uid= | awk '$2 == 0 && $1 > 1 { print $1; exit }')"
[ "$(id -u)" = 0 ] || { run add pid "$root_pid" refuse; assert_eq 1 "$RC" "add pid refuses another user's process"; }
for name in hc podman docker com.docker.backend gvproxy vfkit krunkit qemu-system-x86 colima limactl OrbStack; do
  ln -sf /bin/sleep "$TMP/refuse/$name"; start "$TMP/refuse/$name" 300
  run add pid "$PID" refuse
  assert_eq 1 "$RC" "add pid refuses $name"
  kill "$PID" 2>/dev/null
done
git -C "$REPO" branch build/x; git -C "$REPO" branch master; git -C "$REPO" -c core.logAllRefUpdates=false branch no-reflog
git -C "$REPO" worktree add -q -b checked-out "$TMP/refuse/co" main
for name in main master build/x no-reflog nothing; do
  run add branch "$REPO:$name" refuse; assert_eq 1 "$RC" "add branch refuses $name"
done
git -C "$REPO" branch mine
git -C "$REPO" switch -q mine; run add branch "$REPO:mine" refuse; assert_eq 1 "$RC" "add branch refuses the branch the main checkout is on"
git -C "$REPO" switch -q main
bash "$SRC/task-field.sh" set "$TASK" Created "2999-01-01 00:00"
run add branch "$REPO:mine" refuse; assert_eq 1 "$RC" "add branch refuses a branch older than the task"
assert_eq "" "$(cat "$TDIR/cleanup.list")" "a refused add records nothing"
run add nope x refuse; assert_eq 2 "$RC" "usage: unknown kind"
run add path "$TMP/refuse/real"; assert_eq 1 "$RC" "add without an id or HARLO_LEAD refused"
HARLO_LEAD=t-refuse-3 run add path "$TMP/refuse/real"
assert_eq "0 recorded: path $TMP/refuse/real" "$RC $OUT" "the id comes from HARLO_LEAD, t-<id>-<n> too"

# ---- a lead name that fits two tasks: t-twin-2 is handoff 2 of twin and the first lead of twin-2 --------------
mk_task twin-2 research "done | Now: report ready"
mk_task twin research "execute | Now: x"
start sleep 300
HARLO_LEAD=t-twin-2 run add pid "$PID"
assert_eq 1 "$RC" "a lead name that fits two tasks: add refused"
assert_has "name the task" "$ERR" "and says what to do"
assert_eq "" "$(cat "$D/twin/cleanup.list" "$D/twin-2/cleanup.list")" "and records in neither"
mkdir -p "$D/twin/harness" "$TMP/elsewhere/twin-2/harness"
HARLO_DELEGATE="$D/twin/harness" HARLO_LEAD=t-twin-2 run add pid "$PID"
assert_eq "0 1 0" "$RC $(grep -c "$PID" "$D/twin/cleanup.list") $(grep -c "$PID" "$D/twin-2/cleanup.list")" \
  "the task's own pinned harness decides"
run run twin-2
assert_running "$PID" "the cleanup of the other task leaves the process alone"
HARLO_DELEGATE="$TMP/elsewhere/twin-2/harness" HARLO_LEAD=t-twin-2 run add pid "$PID"
assert_eq 1 "$RC" "a harness outside the delegations folder decides nothing"

# ---- a list line that names what may not go: refused at the run too --------------------------------------------
mk_task forged build "done | Now: all green"; records; BEFORE="$(records_sum)"
mkdir -p "$TMP/forged/swap/in" "$TMP/forged/away/in"; echo x > "$TMP/forged/away/in/keep"
run add path "$TMP/forged/swap/in" forged
rm -rf "$TMP/forged/swap"; ln -s "$TMP/forged/away" "$TMP/forged/swap"
ln -s "$TMP/forged/away" "$TMP/forged/sym"
for p in "$HOME" "$D" "$REPO" "$TMP/forged/sym" "$TDIR/artifacts" "$TDIR/pr" "$TDIR/raw" $(for f in $RECORDS; do echo "$TDIR/$f"; done); do
  printf 'add\tpath\t%s\t\n' "$p" >> "$TDIR/cleanup.list"
done
run run forged
assert_eq "0 0" "$RC $(printf '%s\n' "$OUT" | grep -c '^removed: path')" "forged lines: nothing removed"
assert_eq "$BEFORE" "$(records_sum)" "forged lines: every record stays"
assert_there "$REPO/f" "forged lines: the repo stays"
assert_there "$TMP/forged/away/in/keep" "a parent swapped for a symlink: what it leads to stays"
assert_there "$TMP/forged/sym" "a symlink is not removed"

# ---- processes: identity, descendants, KILL, what ps cannot say -------------------------------------------------
mk_task procs research "done | Now: x"
start sleep 300; reused=$PID; run add pid "$reused" procs
awk -F'\t' -v OFS='\t' '$2 == "pid" { $4 = "Mon Jan  1 00:00:00 2001" } 1' "$TDIR/cleanup.list" > "$TDIR/l" && mv "$TDIR/l" "$TDIR/cleanup.list"
run run procs
assert_eq "0 cleanup: procs (done): 0 removed, 0 left" "$RC $OUT" "a reused pid: not counted"
assert_running "$reused" "a reused pid (another start time) is not killed"
assert_has "gone	pid	$reused" "$(list_of)" "a reused pid: the recorded program is gone"
start bash -c "sleep 300 & echo \$! > '$TMP/child'; wait"; parent=$PID
wait_file "$TMP/child"; child="$(cat "$TMP/child")"; PIDS="$PIDS $child"
start bash -c "trap '' TERM; echo up > '$TMP/stubborn'; while :; do sleep 0.1; done"; stubborn=$PID
wait_file "$TMP/stubborn"
run add pid "$parent" procs; run add pid "$stubborn" procs
run run procs
assert_ended "$parent" "the recorded process is stopped"
assert_ended "$child" "and what it started"
assert_ended "$stubborn" "one that ignores TERM gets KILL"
start sleep 300; unsure=$PID; run add pid "$unsure" procs
mkdir -p "$TMP/noppid"; printf '#!/bin/bash\nexit 1\n' > "$TMP/noppid/ps"; chmod +x "$TMP/noppid/ps"
PATH="$TMP/noppid:$PATH" run run procs
assert_has "left: pid $unsure: ps cannot say which program it is" "$OUT" "ps fails: the process is left and named"
assert_running "$unsure" "ps fails: not killed"
run run procs; assert_ended "$unsure" "once ps answers it is stopped"

# ---- containers, git and the list of checkouts that cannot be asked ---------------------------------------------
mk_task engine research "done | Now: x"; echo id-e > "$CT/e"; run add container e engine
assert_has "add	container	id-e	podman" "$(list_of)" "a container is recorded by its full id and engine"
: > "$CT/.log"; : > "$CT/.down"
run run engine
assert_has "left: container id-e: podman does not answer" "$OUT" "an engine that does not answer: left"
assert_eq "" "$(grep -v ' ps ' "$CT/.log")" "nothing but the question was sent: no engine is started or stopped"
rm "$CT/.down"; run run engine
assert_gone "$CT/e" "the next run removes it"
assert_eq "" "$(grep -e 'compose' -e 'machine' "$CT/.log")" "never compose, never the machine"

mk_task nogit build "done | Now: stopped"; echo x > "$TDIR/tmp/note"
mkdir -p "$TMP/badgit"
printf '#!/bin/bash\ncase "$*" in *"worktree list"*) exit 128 ;; esac\nexec "%s" "$@"\n' "$REAL_GIT" > "$TMP/badgit/git"; chmod +x "$TMP/badgit/git"
PATH="$TMP/badgit:$PATH" run run nogit
assert_has "git cannot list the checkouts" "$OUT" "git fails: the checkout is left and named"
assert_there "$WT/f" "git fails: the checkout stays"
assert_there "$TDIR/tmp/note" "git fails: tmp/ stays, it may hold a checkout"
run run nogit; assert_gone "$WT" "once git answers it goes"

mk_task hcdown build "done | Now: stopped"; : > "$HC_STATE/broken"
run run hcdown; assert_eq 1 "$RC" "hc does not answer: an ended task is left"
assert_there "$WT/f" "hc does not answer: the checkout stays"
rm "$HC_STATE/broken"
echo t-hcdown > "$HC_STATE/lead-hcdown"
run run hcdown
assert_eq 1 "$RC" "a live lead: refused"
assert_has "the lead t-hcdown of hcdown is still live" "$ERR" "a live lead: named"
assert_there "$WT/f" "a live lead: nothing removed"
assert_gone "$TDIR/cleanup.md" "a live lead: no marker"
rm "$HC_STATE/lead-hcdown"

# ---- tmp/, the full check, the lock ---------------------------------------------------------------------------
mk_task tmpx research "done | Now: x"
mkdir -p "$TDIR/tmp/mod/pkg" "$TDIR/tmp/.hidden" "$TMP/tmpx/outside"; echo x > "$TDIR/tmp/mod/pkg/f"; echo x > "$TMP/tmpx/outside/keep"
ln -s "$TMP/tmpx/outside" "$TDIR/tmp/link"; chmod -R a-w "$TDIR/tmp/mod"
run run tmpx
assert_gone "$TDIR/tmp" "read-only folders and hidden ones in tmp/ go"
assert_there "$TMP/tmpx/outside/keep" "a symlink in tmp/ is not followed"
ln -s "$TMP/tmpx/outside" "$TDIR/tmp"
run run tmpx
assert_has "left: tmp $TDIR/tmp: it is a symlink, not followed" "$OUT" "tmp/ that is a symlink is not followed"
assert_there "$TMP/tmpx/outside/keep" "and its target stays"
rm "$TDIR/tmp"

mk_task full build "done | Now: all green"
printf 'while :; do sleep 0.1; done\n' > "$TMP/full/run-checks.sh"; start bash "$TMP/full/run-checks.sh"; echo "$PID" > "$TDIR/full.pid"
run run full
assert_ended "$PID" "a running full check is stopped"
assert_has "removed: full check $PID" "$OUT" "and named"
start sleep 300; echo "$PID" > "$TDIR/full.pid"
run run full
assert_running "$PID" "a full.pid that is now another program is not killed"

mk_task busy research "done | Now: x"; echo x > "$TDIR/tmp/note"
mkdir "$TDIR/cleanup.lock"; echo "$$" > "$TDIR/cleanup.lock/pid"
run run busy
assert_eq 1 "$RC" "a run that holds the lock: refused"
assert_there "$TDIR/tmp/note" "and nothing removed"
true & dead=$!; wait "$dead"; echo "$dead" > "$TDIR/cleanup.lock/pid"
run run busy
assert_eq "0 " "$RC $(ls "$TDIR/tmp" 2>/dev/null)" "a dead holder's lock is taken over"
assert_gone "$TDIR/cleanup.lock" "no lock is left"

# ---- a crash in the middle, then a rerun -------------------------------------------------------------------------
for cut in files gitfile; do
  mk_task "crash-$cut" build "done | Now: stopped"; echo x > "$TDIR/tmp/note"
  mkdir -p "$TMP/crash-$cut/bin"
  # a git that removes part of the checkout and then kills the cleanup
  { printf '#!/bin/bash\ncase "$*" in *"worktree remove"*)\n'
    printf '  rm "%s/f"; [ %s = files ] || rm "%s/.git"; kill -KILL "$PPID"; exit 1 ;;\nesac\n' "$WT" "$cut" "$WT"
    printf 'exec "%s" "$@"\n' "$REAL_GIT"; } > "$TMP/crash-$cut/bin/git"
  chmod +x "$TMP/crash-$cut/bin/git"
  PATH="$TMP/crash-$cut/bin:$PATH" run run "crash-$cut"
  assert_eq 137 "$RC" "crash ($cut): the run was killed"
  assert_gone "$TDIR/cleanup.md" "crash ($cut): no marker"
  assert_there "$WT/g" "crash ($cut): the checkout is half removed"
  run run "crash-$cut"
  assert_eq 0 "$RC" "crash ($cut): the rerun exits 0"
  assert_gone "$WT" "crash ($cut): the rerun finishes the removal"
  assert_eq "1 yes" "$(git -C "$REPO" worktree list | wc -l | tr -d ' ') $(has_branch "build/$ID")" "crash ($cut): not registered, the branch stays"
  assert_gone "$TDIR/cleanup.removing" "crash ($cut): nothing left of the started removal"
done

# ---- kept at the run, whatever was true at add -----------------------------------------------------------------
mk_task later build "done | Now: stopped"
rm "$WT/.git"; echo mine > "$WT/mine"
git -C "$REPO" branch used
run add branch "$REPO:used" later
git -C "$REPO" worktree add -q "$TMP/later/on-it" used
ln -sf /bin/sleep "$TMP/later/podman"; start "$TMP/later/podman" 300; engine_pid=$PID
printf 'add\tpid\t%s\t%s\n' "$engine_pid" "$(TZ=UTC LC_ALL=C ps -o lstart= -p "$engine_pid" | sed 's/^ *//;s/ *$//')" >> "$TDIR/cleanup.list"
run run later
assert_has "left: checkout $WT: its .git file is gone" "$OUT" "a checkout without its .git file and no started removal: kept"
assert_there "$WT/mine" "and its files stay"
assert_has "left: branch $REPO:used" "$OUT" "a branch that is checked out: kept"
assert_eq yes "$(has_branch used)" "and is still there"
assert_has "left: pid $engine_pid: a container engine or terminal server is never stopped" "$OUT" "a list line naming an engine: not stopped"
assert_running "$engine_pid" "and it runs on"

# ---- checkouts of other repos in tmp/ and below a recorded folder ----------------------------------------------
mk_task foreign research "done | Now: report ready"
cp -R "$TEMPLATE" "$TMP/foreign/other"; OTHER="$TMP/foreign/other"
mkdir -p "$TMP/foreign/holder"; run add path "$TMP/foreign/holder" foreign
for at in "$TDIR/tmp/dirty" "$TDIR/tmp/clean" "$TDIR/tmp/lost" "$TMP/foreign/holder/dirty"; do
  git -C "$OTHER" worktree add -q --detach "$at" main
done
echo mine > "$TDIR/tmp/dirty/new"; echo mine > "$TMP/foreign/holder/dirty/new"
echo c > "$TDIR/tmp/lost/c"; git -C "$TDIR/tmp/lost" add c; git -C "$TDIR/tmp/lost" commit -qm lost
mkdir -p "$TDIR/tmp/broken"; echo "gitdir: $TMP/foreign/gone/.git/worktrees/x" > "$TDIR/tmp/broken/.git"
git init -q --separate-git-dir "$TMP/foreign/separate" "$TDIR/tmp/not-linked"
run run foreign
assert_there "$TDIR/tmp/dirty/new" "another repo's dirty checkout in tmp/ stays"
assert_has "left: worktree $TDIR/tmp/dirty: it has uncommitted work" "$OUT" "and is named"
assert_there "$TDIR/tmp/lost/c" "another repo's checkout with a commit on no ref stays"
assert_gone "$TDIR/tmp/clean" "another repo's clean checkout goes"
assert_eq "" "$(git -C "$OTHER" worktree list --porcelain | grep '/tmp/clean$')" "and its registration too"
assert_there "$TMP/foreign/holder/dirty/new" "a dirty checkout of another repo below a recorded folder stays"
assert_has "left: worktree $TMP/foreign/holder/dirty: it has uncommitted work" "$OUT" "below a recorded folder: named"
assert_has "left: path $TMP/foreign/holder: it holds a checkout that stays" "$OUT" "and the folder stays"
assert_there "$TDIR/tmp/broken" "a .git file git cannot read, gitdir elsewhere: kept"
assert_has "left: worktree $TDIR/tmp/broken: git cannot read its .git file" "$OUT" "and said so"
assert_gone "$TDIR/tmp/not-linked" "a .git file that is no linked checkout (as a submodule's) goes with tmp/"

mk_task trial research "done | Now: report ready"
mkdir -p "$TMP/trial/holder"; run add path "$TMP/trial/holder" trial
for at in "$TDIR/tmp" "$TMP/trial/holder"; do
  cp -R "$TEMPLATE" "$at/repo"
  git -C "$at/repo" worktree add -q --detach "$at/wt" main; echo mine > "$at/wt/new"
  mkdir -p "$at/stale"; echo "gitdir: $at/repo/.git/worktrees/removed" > "$at/stale/.git"
done
run run trial
assert_eq "0 cleanup: trial (done): 2 removed, 0 left" "$RC $OUT_LAST" "a trial repo with its dirty checkout: nothing left"
assert_gone "$TDIR/tmp" "a trial repo in tmp/ goes as a whole"
assert_gone "$TMP/trial/holder" "a trial repo below a recorded folder goes as a whole"

mk_task blind research "done | Now: report ready"
mkdir -p "$TDIR/tmp/x/closed" "$TMP/blind/holder/closed"; run add path "$TMP/blind/holder" blind
chmod 000 "$TDIR/tmp/x/closed" "$TMP/blind/holder/closed"
run run blind
assert_there "$TDIR/tmp/x" "find fails: tmp/ stays"
assert_there "$TMP/blind/holder" "find fails: the recorded folder stays"
assert_has "left: path $TMP/blind/holder: its checkouts cannot be searched for" "$OUT" "find fails: said"
chmod 700 "$TDIR/tmp/x/closed" "$TMP/blind/holder/closed"
run run blind; assert_gone "$TDIR/tmp" "once it can be searched it goes"

# ---- commits inside a submodule: its git data goes with the checkout --------------------------------------------
git init -q --bare "$TMP/sub.git"; git -C "$TEMPLATE" push -q "$TMP/sub.git" main
git -C "$TMP/sub.git" symbolic-ref HEAD refs/heads/main
# A build with a submodule in its checkout. Args: <id> <status>
mk_sub_task() {
  mk_task "$1" build "$2"
  git -C "$WT" -c protocol.file.allow=always submodule add -q "$TMP/sub.git" sub 2>/dev/null
  git -C "$WT" commit -qm "add sub"
}
sub_commit() { echo "$ID" > "$WT/sub/new"; git -C "$WT/sub" add new; git -C "$WT/sub" commit -qm "in sub of $ID"; }

mk_sub_task sub-pushed "done | Now: stopped"
run run sub-pushed
assert_eq "0 cleanup: sub-pushed (ended): 1 removed, 0 left" "$RC $OUT_LAST" "a submodule with nothing of its own: the checkout goes"
assert_gone "$WT" "and is gone"

mk_sub_task sub-head "done | Now: stopped"
sub_commit; git -C "$WT" commit -qam "move sub"
run run sub-head
assert_there "$WT/sub/new" "a commit only in the submodule: the checkout stays"
assert_has "left: checkout $WT: its submodule sub has commits that were not pushed" "$OUT" "and says why"
git -C "$WT/sub" push -q origin HEAD:main
run run sub-head
assert_gone "$WT" "once the submodule is pushed the checkout goes"

mk_sub_task sub-branch "done | Now: stopped"
git -C "$WT/sub" switch -q -c side; sub_commit; git -C "$WT/sub" switch -q main
run run sub-branch
assert_there "$WT" "a commit on another local branch of the submodule: the checkout stays"

mk_sub_task sub-stash "done | Now: stopped"
sub_commit; git -C "$WT/sub" update-ref refs/stash HEAD; git -C "$WT/sub" reset -q --hard HEAD~1
run run sub-stash
assert_there "$WT" "a stash in the submodule: the checkout stays"

mk_sub_task sub-own-git "done | Now: stopped"
git -C "$WT/sub" config --unset core.worktree
git_dir="$(git -C "$WT/sub" rev-parse --absolute-git-dir)"; rm "$WT/sub/.git"; mv "$git_dir" "$WT/sub/.git"
sub_commit; git -C "$WT" commit -qam "move sub"
run run sub-own-git
assert_there "$WT/sub/new" "a submodule with its git folder inside the checkout: its commit is seen too"

# ---- sweep ------------------------------------------------------------------------------------------------------
rm -rf "${D:?}"/*
mk_task old build "done | Now: stopped"; rm "$TDIR/cleanup.list"; echo x > "$TDIR/tmp/note"
mk_task due build "done | Now: stopped"
mk_task held build "done | Now: stopped"; echo t-held > "$HC_STATE/lead-held"
mk_task going build "implement | Now: x"; echo "cleanup: going (done): 0 removed, 0 left" > "$TDIR/cleanup.md"
mk_task zed research "done | Now: x"; echo x > "$TDIR/tmp/note"
run sweep
assert_eq 0 "$RC" "sweep: exit 0"
assert_there "$D/old/worktree/f" "sweep: a finished task without cleanup.list keeps its checkout"
assert_there "$D/old/tmp/note" "sweep: and its tmp/"
assert_gone "$D/due/worktree" "sweep: an ended task is cleaned"
assert_there "$D/held/worktree/f" "sweep: one with a live lead is left"
assert_gone "$D/zed/tmp" "sweep: one that fails never stops the others"
assert_there "$D/going/worktree/f" "sweep: a running task is left"
assert_gone "$D/going/cleanup.md" "sweep: the marker of a task that goes on again is dropped"
rm "$HC_STATE/lead-held"; : > "$HC_STATE/log"
run sweep
assert_gone "$D/held/worktree" "sweep: cleaned once its lead is gone"
assert_eq "" "$(grep 'task=due' "$HC_STATE/log")" "sweep: a task that is clean for its state is not run again"

# ---- declined and cancelled through intake.sh ------------------------------------------------------------------
mk_task b-decl build "launching | Now: setting up"; echo x > "$TDIR/tmp/note"
OUT="$(bash "$SRC/intake.sh" decline b-decl 2>&1)"
assert_eq "0 declined: b-decl" "$? $OUT" "intake decline: exit 0"
assert_gone "$WT" "intake decline: the checkout is removed"
assert_gone "$TDIR/tmp" "intake decline: tmp/ is removed"
mk_task b-first research "done | Now: declined, never launched"
mk_task b-next research "queued | Now: waits"; echo x > "$TDIR/tmp/note"
bash "$SRC/task-field.sh" set-line "$TASK" Repo "Repo: - | Worktree: - | After: b-first"
OUT="$(bash "$SRC/intake.sh" cancel-chain b-first 2>&1)"
assert_has "cancelled: b-next" "$OUT" "cancel-chain: cancels"
assert_gone "$TDIR/tmp" "cancel-chain: the cancelled task is cleaned"

# ---- drop.sh ----------------------------------------------------------------------------------------------------
dropped() { sed -n 's/^Status: \(.*\) | Next:.*/\1/p' "$TASK" | head -n 1; }

mk_task d-run build "implement | Now: x"; echo t-d-run > "$HC_STATE/lead-d-run"; echo x > "$TDIR/tmp/note"; records
drop d-run
assert_eq "0 done | Now: stopped, dropped" "$RC $(dropped)" "drop running: dropped"
assert_gone "$HC_STATE/lead-d-run" "drop running: the lead is stopped"
assert_gone "$WT" "drop running: the checkout is removed"
assert_gone "$TDIR/tmp" "drop running: tmp/ is removed"
assert_eq yes "$(has_branch build/d-run)" "drop running: the branch stays"
assert_has "Kept the branch build/d-run" "$OUT" "drop running: says how to bring it back"
assert_has "cleanup: d-run (ended):" "$OUT" "drop running: prints the cleanup"
assert_there "$TDIR/artifacts/report.md" "drop running: artifacts stay"
drop d-run; assert_eq "0 done | Now: stopped, dropped" "$RC $(dropped)" "drop twice: harmless"

for way in "d-paused|paused | Now: need you" "d-done|done | Now: all green" "d-queued|queued | Now: waits" "d-failed|paused | Now: can't launch: x"; do
  id="${way%%|*}"; mk_task "$id" build "${way#*|}"
  [ "$id" != d-queued ] || { git -C "$REPO" worktree remove "$WT"; git -C "$REPO" branch -q -D "build/$id"; }
  drop "$id"
  assert_eq "0 done | Now: stopped, dropped" "$RC $(dropped)" "drop $id"
  assert_gone "$WT" "drop $id: no checkout left"
done
case "$OUT" in *"Kept the branch"*) ok "drop: a kept branch is named" ;; *) bad "drop d-failed names its branch" ;; esac
mk_task d-none research "queued | Now: waits"; drop d-none
assert_eq "0 done | Now: stopped, dropped" "$RC $(dropped)" "drop a queued research task"
case "$OUT" in *"Kept the branch"*) bad "drop: no branch, nothing said about one" ;; *) ok "drop: no branch, nothing said about one" ;; esac

# Args: <label> <text in the reason> <id>
refused_drop() {
  local before
  before="$(cat "$D/$3/task.md" 2>/dev/null)"
  drop "$3"
  assert_eq 1 "$RC" "drop refused, $1: exit 1"
  assert_has "drop: refused:" "$ERR" "drop refused, $1: says refused"
  assert_has "$2" "$ERR" "drop refused, $1: the reason"
  assert_eq "$before" "$(cat "$D/$3/task.md" 2>/dev/null)" "drop refused, $1: task.md unchanged"
  [ ! -d "$D/$3/worktree" ] || assert_there "$D/$3/worktree/f" "drop refused, $1: the checkout stays"
}
refused_drop "no task" "no task.md" d-missing
mk_task d-landed build "landed | Now: x"; refused_drop landed "on main already" d-landed
mk_task d-landing build "landing | Now: x"; refused_drop landing "on main already" d-landing
mk_task d-pr build "pr | Now: waiting for review"; bash "$SRC/task-field.sh" put-line "$TASK" PR "PR: https://github.com/o/r/pull/7"
refused_drop "open pull request" "Close it on GitHub: the task goes back to done" d-pr
mk_task d-prstop build "done | Now: stopped"; bash "$SRC/task-field.sh" put-line "$TASK" PR "PR: https://github.com/o/r/pull/7"
refused_drop "stopped with a pull request" "pr.sh finish d-prstop" d-prstop
mk_task d-prpause build "paused | Now: PR rounds stopped"; bash "$SRC/task-field.sh" put-line "$TASK" PR "PR: https://github.com/o/r/pull/7"
bash "$SRC/task-field.sh" put-line "$TASK" "PR round" "PR round: 2"
refused_drop "paused in a pull request round" "pr.sh finish d-prpause" d-prpause
# what `pr.sh finish` leaves of a closed one (test-pr.sh runs it)
set_status "done | Now: PR closed without a merge"
bash "$SRC/task-field.sh" drop-line "$TASK" PR; bash "$SRC/task-field.sh" drop-line "$TASK" "PR round"
drop d-prpause
assert_eq "0 done | Now: stopped, dropped" "$RC $(dropped)" "after finish the drop goes through"
mk_task d-round build "implement | Now: x"; bash "$SRC/task-field.sh" put-line "$TASK" "PR round" "PR round: 1"
refused_drop "pull request round" "a pull request delivers it" d-round
mk_task d-intake build "paused | Now: intake question"; echo intake-d-intake > "$HC_STATE/intakes"
refused_drop "live intake" "intake-d-intake" d-intake
rm "$HC_STATE/intakes"; : > "$HC_STATE/broken"
refused_drop "hc does not answer" "cannot tell whether an intake" d-intake
rm "$HC_STATE/broken"

mk_task d-stuck build "implement | Now: x"; echo t-d-stuck > "$HC_STATE/lead-d-stuck"; : > "$HC_STATE/nokill"
drop d-stuck
assert_eq "1 done | Now: stopped, dropped" "$RC $(dropped)" "drop, a lead that cannot be stopped: exit 1, marked"
assert_has "could not stop the lead t-d-stuck" "$ERR" "and says so"
assert_there "$WT/f" "and its checkout stays"
rm "$HC_STATE/nokill"; drop d-stuck
assert_eq 0 "$RC" "a rerun goes on"
assert_gone "$WT" "and cleans"
mk_task d-words build "implement | Now: x"; echo t-d-words > "$HC_STATE/lead-d-words"
printf 'bash "%s/task-field.sh" set-line "%s" Status "Status: verify | Now: last words | Next: - | Blocked on: - | Updated: x"\n' "$SRC" "$TASK" > "$HC_STATE/last-words"
drop d-words; rm "$HC_STATE/last-words"
assert_eq "0 done | Now: stopped, dropped" "$RC $(dropped)" "a Status the lead wrote while it was stopped is set again"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
