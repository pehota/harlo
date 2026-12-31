#!/bin/bash
#
# test-timeline.sh — tests for timeline.sh: the functions, called directly on throwaway task folders.
# Each caller's own suite proves that it calls them. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() { if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi; }

. ./timeline.sh || { echo "cannot source timeline.sh" >&2; exit 1; }

TMP="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP"' EXIT
D="$TMP/b-1-x"
LOG="$D/timeline.log"

# ---- what a task waits for ------------------------------------------------------
# Args: <expected> <phase> <Now> <After> <Blocked by> <Type>
waits() {
  TL_PHASE="$2" TL_NOW="$3" TL_AFTER="$4" TL_BLOCKED="$5" TL_TYPE="$6"
  timeline_waits
  assert_eq "$1" "$TL_WAITS" "waits: $2 | $3 | after '$4' blocked '$5' $6"
}
waits "lead slot" queued "waiting for a lead slot" a "" build
waits intake      queued "waiting for its intake" "" "" build
waits user        queued "waits for you to land a, b" "a, b" "" build
waits "task a, b" queued "waiting for a, b" "a, b" "" build
waits "lead slot" queued "waiting for a lead slot" - "" build
waits "lead slot" queued "waiting for x" - "" build
waits "task b-2"  paused "x" "" b-2 build
waits user        paused "reply held" "" "" build
waits GitHub      pr "waiting for review" "" "" build
waits GitHub      pr "can't read PR" "" "" build
waits user        pr "approved, ready to merge" "" "" build
waits user        pr "mergeable, ready to merge" "" "" build
waits user        pr "merged, update main" "" "" build
waits "lead slot" pr "opening PR" "" "" build
waits -           pr "publish round 1" "" "" build
waits -           pr "publishing round 1" "" "" build
waits user        "done" "committed" "" "" build
waits -           "done" "report ready" "" "" research
waits -           "done" "stopped, dropped" "" "" build
waits -           "done" "cancelled, a stopped, never launched" "" "" build
waits -           "done" "declined, never launched" "" "" build
waits -           "done" "nothing to do, never launched" "" "" build
waits -           implement "waiting for review" "" b-2 build
waits -           launching "setting up" "" "" build

# ---- sync -----------------------------------------------------------------------
# Writes the task.md. Args: <phase> <Now> [<more header line>]
task() {
  mkdir -p "$D"
  { printf '# b-1-x T\n\nStatus: %s | Now: %s | Next: SECRETNEXT | Blocked on: - | Updated: 2026-01-01 10:00\nType: build | Iteration: 0/8 | Lead: t-b-1-x\n' "$1" "$2"
    [ -z "${3:-}" ] || printf '%s\n' "$3"
    printf '\n## Goal\nStatus: pr | Now: not the header\n'; } > "$D/task.md"
}
# the log without its times
logged() { cut -f2- "$LOG" 2>/dev/null | tr '\t' '|'; }

task launching "SECRETNOW"
assert_eq "0 " "$(timeline_sync "$D/task.md"; echo $?) $(timeline_sync "$D/other.md")" "sync: returns 0, prints nothing"
assert_eq "status|launching|-" "$(logged)" "sync: a new task gets its first line"
case "$(cut -f1 "$LOG")" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9][+-][0-9][0-9][0-9][0-9]) ok "sync: the time has seconds and a zone" ;;
  *) bad "sync: time: $(cut -f1 "$LOG")" ;;
esac

# unchanged: no program. Each one it could start is recorded.
(
  for program in date mkdir rmdir find sleep cat jq; do eval "$program() { echo $program >> \"$TMP/ran\"; }"; done
  PATH=/nonexistent
  timeline_sync "$D/task.md"
  timeline_sync "$D/task.md" late
)
assert_eq "status|launching|- " "$(logged) $(cat "$TMP/ran" 2>/dev/null)" "sync: unchanged: nothing appended, no program started"

task paused "SECRETNOW" "Blocked by: b-2"
timeline_sync "$D/task.md"
assert_eq "status|paused|task b-2" "$(logged | tail -n 1)" "sync: a change is appended"
task paused "SECRETNOW"
timeline_sync "$D/task.md" late
assert_eq "status|paused|user|2026-01-01 10:00" "$(logged | tail -n 1)" "sync: the same phase with another wait; caught late: the Updated time too"
cp "$D/task.md" "$D/task.md.tmp"; sed -i.bak 's/^Status: paused/Status: review/' "$D/task.md.tmp"
timeline_sync "$D/task.md.tmp"
assert_eq 3 "$(wc -l < "$LOG" | tr -d ' ')" "sync: only a file named task.md"
printf '# no status\n' > "$D/task.md"; timeline_sync "$D/task.md"
assert_eq 3 "$(wc -l < "$LOG" | tr -d ' ')" "sync: no Status line, nothing"

task implement x
mkdir "$D/timeline.lock"
( sleep() { :; }; timeline_sync "$D/task.md" ); rc=$?
assert_eq "0 3" "$rc $(wc -l < "$LOG" | tr -d ' ')" "sync: a held lock: gives up, returns 0"
touch -t 202001010000 "$D/timeline.lock"
timeline_sync "$D/task.md"
assert_eq "status|implement|- no" "$(logged | tail -n 1) $([ -e "$D/timeline.lock" ] && echo yes || echo no)" "sync: a lock left behind is taken over and removed"

task verify x
for _ in 1 2 3 4 5 6; do timeline_sync "$D/task.md" & done; wait
assert_eq "5 status|verify|-" "$(wc -l < "$LOG" | tr -d ' ') $(logged | tail -n 1)" "sync: writers at once leave one line"

# ---- the lead's context was measured, once per phase ------------------------------
measured() { timeline_past "$D"; assert_eq "$1" "$TL_MEASURED" "measured: $2"; }
timeline_measured "$D"; measured yes "in this phase"
timeline_append "$D" status verify user; measured yes "the same phase waits for something else"
task report x; timeline_sync "$D/task.md"
assert_eq "" "$TL_MEASURED" "measured: not in the phase that this sync logged"
measured "" "not in a new phase"

# ---- started --------------------------------------------------------------------
timeline_started "$D" t-b-1-x
timeline_started "$D" t-b-1-x
timeline_started "$D" t-b-1-x-1
assert_eq "started|t-b-1-x" "$(logged | grep '^started')" "started: once, a restart or successor changes nothing"
rm "$LOG"; task implement x; timeline_sync "$D/task.md"
timeline_started "$D" t-b-1-x-2
assert_eq "" "$(logged | grep '^started')" "started: a later lead of a log that begins late writes none"
rm "$LOG"; task queued x; timeline_sync "$D/task.md"
timeline_started "$D" t-b-1-x-1
assert_eq "started|t-b-1-x-1" "$(logged | grep '^started')" "started: any first lead of a log that begins before the start"

# ---- permission dialog ----------------------------------------------------------
rm "$LOG"
timeline_go_on "$D" ""
timeline_dialog "$D" a1
timeline_dialog "$D" a1
assert_eq "wait|permission dialog" "$(logged)" "dialog: logged once while open"
timeline_go_on "$D" ""
timeline_go_on "$D" a2
assert_eq "wait|permission dialog" "$(logged)" "dialog: another agent working does not close it"
timeline_go_on "$D" a1
timeline_go_on "$D" a1
assert_eq "wait|permission dialog
go on" "$(logged)" "dialog: its agent works again: go on, once"

# ---- the blocker of a paused task is over ---------------------------------------
rm "$LOG"; task paused x "Blocked by: b-2"; timeline_sync "$D/task.md"
timeline_asked "$D"; timeline_asked "$D"; timeline_sync "$D/task.md" late
assert_eq "status|paused|task b-2
status|paused|user" "$(logged)" "asked: it waits for the user from then on, though task.md still names the blocker"
task paused x "Blocked by: b-3"; timeline_sync "$D/task.md"
assert_eq "status|paused|task b-3" "$(logged | tail -n 1)" "asked: another blocker is a new wait"

# ---- answers --------------------------------------------------------------------
TL_BLOCKED=b-2 TL_ON_UNBLOCK='resume "rebase onto main and go on"'
# Args: <expected giver> <prompt> <name>
giver() { timeline_giver "$2"; assert_eq "$1" "$TL_GIVER" "answer: $3"; }
giver user "yes, SECRETANSWER" "his own words"
giver "tech lead" "From the tech lead, not the user: go" "the tech lead, typed in"
giver "tech lead" 'From the tech lead, not the user: take "A".
Then $HOME stays as it is.' "the tech lead, several lines typed in"
giver "tech lead" 'Another Claude session sent a message:
<agent-message from="t9">
From the tech lead, not the user: go
</agent-message>' "the tech lead, as a message"
giver "" 'Another Claude session sent a message:
<agent-message from="t9">
done
</agent-message>' "another session is no answer"
giver "task b-2" "rebase onto main and go on" "the watcher's resume message"
for prompt in '<agent-message from="x">y</agent-message>' "<task-notification>x" "<system-reminder>x" \
  "From harlo, not the user: why are you idle?" "/goal x" "[hc] t9 exited" ""; do
  giver "" "$prompt" "no answer: '$prompt'"
done

rm "$LOG"; task paused x; timeline_sync "$D/task.md"
timeline_answer "$D" user; timeline_answer "$D" user; timeline_answer "$D" "tech lead"; timeline_answer "$D" user
task implement x; timeline_sync "$D/task.md"; task paused x; timeline_sync "$D/task.md"
timeline_answer "$D" user
assert_eq "status|paused|user
answer|user
answer|tech lead
status|implement|-
status|paused|user
answer|user" "$(logged)" "answer: one line per giver after the last status line"
assert_eq "" "$(grep SECRET "$LOG")" "the log holds no message text or Now"

echo
echo "test-timeline: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
