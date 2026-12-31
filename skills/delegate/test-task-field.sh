#!/bin/bash
#
# test-task-field.sh — tests for task-field.sh on throwaway task.md files (mktemp, removed on exit).

set -u
cd "$(dirname "$0")" || exit 1
TF="$PWD/task-field.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
T="$TMP/task.md"

fixture() {
  cat > "$T" <<'TASKMD'
# b-1 title

Status: build | Now: x | Next: y | Blocked on: - | Updated: 2026-01-01 00:00
Type: build | Iteration: 0/8 | Lead:  | Ping: t5 | Ping-session: mine
Repo: /r | Worktree: /w

## Goal (the user's words)
Status: not a header line
Lead: nor this | one
TASKMD
}

# ---- set ------------------------------------------------------------------------
fixture
bash "$TF" set "$T" Lead t-b-1; rc=$?
assert_eq 0 "$rc" "set: exit 0"
assert_eq "Type: build | Iteration: 0/8 | Lead: t-b-1 | Ping: t5 | Ping-session: mine" "$(sed -n 4p "$T")" "set: an empty Lead: gets the value, the rest of the line is intact"
bash "$TF" set "$T" Lead t-b-1-2
assert_eq "Type: build | Iteration: 0/8 | Lead: t-b-1-2 | Ping: t5 | Ping-session: mine" "$(sed -n 4p "$T")" "set: a filled Lead: is replaced"
bash "$TF" set "$T" Status review
assert_eq "Status: review | Now: x | Next: y | Blocked on: - | Updated: 2026-01-01 00:00" "$(sed -n 3p "$T")" "set Status: replaces the phase word only"
assert_eq "Status: not a header line" "$(sed -n 8p "$T")" "set: a line under a ## heading is never touched"
bash "$TF" set "$T" Worktree /w2
assert_eq "Repo: /r | Worktree: /w2" "$(sed -n 5p "$T")" "set: the last segment of a line"

fixture; before="$(cksum < "$T")"
bash "$TF" set "$T" Nope x 2>/dev/null; rc=$?
assert_eq 1 "$rc" "set: a missing field exits 1"
assert_eq "$before" "$(cksum < "$T")" "set: a missing field leaves task.md byte-identical"
assert_eq "task.md" "$(ls -A "$TMP" | grep -vx timeline.log)" "set: a missing field leaves no tmp file and no lock"
( mv() { return 1; }; export -f mv; bash "$TF" set "$T" Lead t-x 2>/dev/null ); rc=$?
assert_eq 1 "$rc" "set: a failed mv exits 1"
assert_eq "$before" "$(cksum < "$T")" "set: a failed mv leaves task.md byte-identical"
assert_eq "task.md" "$(ls -A "$TMP" | grep -vx timeline.log)" "set: a failed mv leaves no tmp file and no lock"
bash "$TF" set "$T" Lead 'a|b' 2>/dev/null; rc=$?
assert_eq 2 "$rc" "set: a value with | exits 2"
bash "$TF" set "$T" Lead $'a\nb' 2>/dev/null; rc=$?
assert_eq 2 "$rc" "set: a value with a newline exits 2"
assert_eq "$before" "$(cksum < "$T")" "set: a refused value leaves task.md byte-identical"
bash "$TF" set "$TMP/none.md" Lead x 2>/dev/null; rc=$?
assert_eq 1 "$rc" "set: no task.md exits 1"
bash "$TF" bogus "$T" Lead x 2>/dev/null; rc=$?
assert_eq 2 "$rc" "usage: an unknown command exits 2"

# ---- set-line -------------------------------------------------------------------
fixture
bash "$TF" set-line "$T" Status "Status: done | Now: ok | Next: - | Blocked on: - | Updated: 2026-02-02 02:02"
assert_eq "Status: done | Now: ok | Next: - | Blocked on: - | Updated: 2026-02-02 02:02" "$(sed -n 3p "$T")" "set-line: the first Status line is replaced whole"
assert_eq "Status: not a header line" "$(sed -n 8p "$T")" "set-line: a Status line under a ## heading is never touched"
assert_eq "Type: build | Iteration: 0/8 | Lead:  | Ping: t5 | Ping-session: mine" "$(sed -n 4p "$T")" "set-line: other lines intact"

# ---- put-line, drop-line --------------------------------------------------------
fixture; before="$(cksum < "$T")"
bash "$TF" put-line "$T" "PR round" "PR round: 0"
bash "$TF" put-line "$T" PR "PR: https://x/pull/1"; rc=$?
assert_eq 0 "$rc" "put-line: exit 0"
assert_eq "PR: https://x/pull/1
PR round: 0" "$(sed -n 4,5p "$T")" "put-line: inserted under the Status line, PR is not PR round"
bash "$TF" put-line "$T" PR "PR: https://x/pull/2"
assert_eq "PR: https://x/pull/2
PR round: 0" "$(sed -n 4,5p "$T")" "put-line: replaced where it is"
bash "$TF" put-line "$T" Lead "Lead: x"
assert_eq "Lead: nor this | one" "$(tail -n 1 "$T")" "put-line: a line under a ## heading is never touched"
bash "$TF" drop-line "$T" Lead; bash "$TF" drop-line "$T" PR
assert_eq "PR round: 0" "$(sed -n 4p "$T")" "drop-line: only that line goes"
bash "$TF" drop-line "$T" "PR round"
assert_eq "$before" "$(cksum < "$T")" "drop-line: the file is back to what it was"
bash "$TF" drop-line "$T" PR; rc=$?
assert_eq 0 "$rc" "drop-line: no such line is fine"
assert_eq "$before" "$(cksum < "$T")" "drop-line: no such line changes nothing"

# ---- set-line with the old line ---------------------------------------------------
fixture; old="$(sed -n 3p "$T")"
bash "$TF" set-line "$T" Status "Status: a" "$old"; assert_eq "0 Status: a" "$? $(sed -n 3p "$T")" "set-line: the old line is still there: replaced"
bash "$TF" set-line "$T" Status "Status: b" "$old" 2>/dev/null; assert_eq "1 Status: a" "$? $(sed -n 3p "$T")" "set-line: the line changed meanwhile: exit 1, nothing written"

# ---- file hygiene ---------------------------------------------------------------
fixture; chmod 640 "$T"
bash "$TF" set "$T" Lead t-x
assert_eq "" "$(ls -A "$TMP" | grep -vxE 'task.md|timeline.log')" "no tmp file and no lock left in the folder"
assert_eq "640" "$(stat -f %Lp "$T" 2>/dev/null || stat -c %a "$T")" "the file mode is kept"

# ---- batch: several operations, one swap ------------------------------------------
fixture
bash "$TF" batch "$T" put-line PR "PR: u/1" put-line "PR round" "PR round: 0" set Lead t-b-1 \
  set-line Status "Status: pr | Now: go" drop-line "PR round"; rc=$?
assert_eq "0
Status: pr | Now: go
PR: u/1
Type: build | Iteration: 0/8 | Lead: t-b-1 | Ping: t5 | Ping-session: mine" "$rc
$(sed -n 3,5p "$T")" "batch: every operation is applied, each on what the one before it left"
assert_eq "Repo: /r | Worktree: /w" "$(sed -n 6p "$T")" "batch: nothing else moves"

fixture; before="$(cksum < "$T")"
err="$(bash "$TF" batch "$T" set Lead t-x drop-line Repo set Nope x 2>&1)"; rc=$?
assert_eq "1 task-field: Nope not found in the header of $T, nothing written" "$rc $err" "batch: a failing operation exits 1 and is named"
assert_eq "$before" "$(cksum < "$T")" "batch: a failing operation leaves task.md byte-identical"
assert_eq "task.md" "$(ls -A "$TMP" | grep -vx timeline.log)" "batch: a failing operation leaves no tmp file and no lock"
bash "$TF" batch "$T" drop-line Repo set Lead 'a|b' 2>/dev/null; rc=$?
assert_eq "2 $before" "$rc $(cksum < "$T")" "batch: a refused value writes nothing"
bash "$TF" batch "$T" drop-line Repo set Lead 2>/dev/null; rc=$?
assert_eq "2 $before" "$rc $(cksum < "$T")" "batch: a cut-off operation writes nothing"
bash "$TF" batch "$T" 2>/dev/null; rc=$?
assert_eq 2 "$rc" "batch: no operation is bad usage"

fixture; chmod 640 "$T"; rm -f "$TMP/timeline.log"
bash "$TF" batch "$T" set Status plan set Lead t-x set Status review
assert_eq "640" "$(stat -f %Lp "$T" 2>/dev/null || stat -c %a "$T")" "batch: the file mode is kept"
assert_eq "status|build|-|2026-01-01 00:00
status|review|-" "$(cut -f2- "$TMP/timeline.log" | tr '\t' '|')" "batch: one timeline line, for the final status"

# ---- lock -----------------------------------------------------------------------
fixture; before="$(cksum < "$T")"
mkdir "$T.lock"; echo "$$" > "$T.lock/pid"      # held by a live pid (this shell)
err="$(TASK_FIELD_WAIT_SEC=0.2 bash "$TF" set "$T" Lead t-x 2>&1)"; rc=$?
assert_eq 1 "$rc" "lock: a lock held by a live pid times out with exit 1"
assert_eq "task-field: lock $T.lock held for 0.2s, nothing written" "$err" "lock: giving up says so"
assert_eq "$$" "$(cat "$T.lock/pid")" "lock: the holder's lock is still there after giving up"
assert_eq "$before" "$(cksum < "$T")" "lock: nothing written while the lock is held"
rm -f "$T.lock/pid"; rmdir "$T.lock"

mkdir "$T.lock"; echo 999999 > "$T.lock/pid"   # a dead pid
bash "$TF" set "$T" Lead t-x; rc=$?
assert_eq 0 "$rc" "lock: a lock of a dead pid is taken over"
assert_eq "t-x" "$(sed -n 4p "$T" | sed -E 's/.*Lead: ([^ ]*).*/\1/')" "lock: the write happened after the takeover"

# the holder releases and exits right after its pid was read, and a live writer (this shell) has the lock next
fixture; before="$(cksum < "$T")"
mkdir "$T.lock"; echo 999999 > "$T.lock/pid"
( cat() { command cat "$@"; echo "$NEXT" > "$1"; }; export -f cat
  NEXT="$$" TASK_FIELD_WAIT_SEC=0.2 bash "$TF" set "$T" Lead t-x 2>/dev/null ); rc=$?
assert_eq "1 $$" "$rc $(cat "$T.lock/pid" 2>/dev/null)" "lock: the lock of the next writer is not taken for a dead one"
assert_eq "$before" "$(cksum < "$T")" "lock: nothing written meanwhile"
rm -rf "$T.lock"

fixture
mkdir "$T.lock"; echo "$$" > "$T.lock/pid"
( sleep 0.3; rm -f "$T.lock/pid"; rmdir "$T.lock" ) &
TASK_FIELD_WAIT_SEC=5 bash "$TF" set "$T" Lead t-waited; rc=$?
wait
assert_eq 0 "$rc" "lock: a writer waits for a lock that is released"
assert_eq "Type: build | Iteration: 0/8 | Lead: t-waited | Ping: t5 | Ping-session: mine" "$(sed -n 4p "$T")" "lock: the waiting write landed"

# ---- two writers at once --------------------------------------------------------
# Both find the lock held and poll it; the lock is released only once both do. A writer's poll is its `sleep`.
fixture
W="$TMP/waiting"; mkdir "$W" "$T.lock"; echo "$$" > "$T.lock/pid"
sleep() { : > "$WAITING"; command sleep "$@"; }
export -f sleep
WAITING="$W/lead" TASK_FIELD_WAIT_SEC=30 bash "$TF" set "$T" Lead t-a & a=$!
WAITING="$W/worktree" TASK_FIELD_WAIT_SEC=30 bash "$TF" set "$T" Worktree /w-b & b=$!
unset -f sleep
tries=200
until [ -e "$W/lead" ] && [ -e "$W/worktree" ]; do
  [ "$tries" -gt 0 ] || break
  tries=$((tries - 1)); sleep 0.05
done
[ -e "$W/lead" ] && [ -e "$W/worktree" ] && ok "two writers: both wait for the lock" || bad "two writers: not both waiting"
rm -rf "$T.lock"
wait "$a"; rc_a=$?; wait "$b"; rc_b=$?
rm -rf "$W"
assert_eq "0 0" "$rc_a $rc_b" "two writers: both exit 0"
assert_eq "Type: build | Iteration: 0/8 | Lead: t-a | Ping: t5 | Ping-session: mine
Repo: /r | Worktree: /w-b" "$(sed -n 4,5p "$T")" "two writers: both updates are kept"

# ---- parallel writers never lose an update ----------------------------------------
fixture
for n in 1 2 3 4; do
  ( bash "$TF" set "$T" Now "n$n" ) &
  ( bash "$TF" set "$T" Worktree "/w$n" ) &
done
wait
case "$(sed -n 3p "$T")" in "Status: build | Now: n"?" | Next: y | Blocked on: - | Updated: 2026-01-01 00:00") ok "parallel: Status line whole after 8 writers" ;; *) bad "parallel: Status line: $(sed -n 3p "$T")" ;; esac
case "$(sed -n 5p "$T")" in "Repo: /r | Worktree: /w"?) ok "parallel: Repo line whole after 8 writers" ;; *) bad "parallel: Repo line: $(sed -n 5p "$T")" ;; esac
assert_eq "" "$(ls -A "$TMP" | grep -vxE 'task.md|timeline.log')" "parallel: no tmp file and no lock left"

# ---- the timeline log (timeline.sh) ---------------------------------------------
fixture; rm -f "$TMP/timeline.log"
bash "$TF" set "$T" Status review
assert_eq "status|build|-|2026-01-01 00:00
status|review|-" "$(cut -f2- "$TMP/timeline.log" | tr '\t' '|')" "timeline: a Status nobody logged is caught before the write, the write is logged after it"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
