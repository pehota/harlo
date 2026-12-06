#!/bin/bash
#
# test-delegation-watch.sh — pure unit tests for delegation-watch.sh (no hc needed).
# Sources the watcher (main does not run when sourced) and asserts `classify`
# for one case per row of the state table in docs/delegation/long-running.md
# §3.6, plus null status and missing Iteration, and the task.md parsers that
# feed it. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
. ./delegation-watch.sh || { echo "cannot source delegation-watch.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

# Assert classify over one set of facts.
# Args: <expected> <desc> <key=value>...  (keys as classify documents them)
assert_action() {
  local expected="$1" desc="$2"; shift 2
  local got
  got="$(classify "$@")"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected $expected got $got"; fi
}

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# A healthy working lead; each case overrides only the facts it is about.
HEALTHY="status=research lead=t-r-1204-x term=live prog=working recent=yes iter=2/8 noprog=no idle=0 nudged= pinged=no"

# ---- row 1: skip -------------------------------------------------------------
assert_action skip "status done -> skip"    $HEALTHY status=done
assert_action skip "status paused -> skip"  $HEALTHY status=paused
assert_action skip "no Lead: -> skip"       $HEALTHY lead=
assert_action skip "done wins over dead"    $HEALTHY status=done term=missing

# ---- row 2: dead (only on 2 consecutive dead checks) -------------------------
assert_action dead "terminal finished, 2nd dead check -> dead"  $HEALTHY term=finished deadc=2
assert_action dead "terminal missing, 2nd dead check -> dead"   $HEALTHY term=missing prog= deadc=2
assert_action none "1 dead check (handoff window) -> none"      $HEALTHY term=missing prog= deadc=1
assert_action none "dead, no count given -> none"               $HEALTHY term=finished
assert_action none "dead, already pinged -> none"               $HEALTHY term=finished deadc=3 pinged=yes

# dead_count: consecutive dead checks, reset when the lead is seen live
assert_eq 1 "$(dead_count 0 missing)"  "dead_count: first dead check -> 1"
assert_eq 2 "$(dead_count 1 finished)" "dead_count: second dead check -> 2"
assert_eq 0 "$(dead_count 1 live)"     "dead_count: live resets -> 0"
assert_eq 1 "$(dead_count '' missing)" "dead_count: no previous count -> 1"
c="$(dead_count 0 missing)"; c="$(dead_count "$c" live)"; c="$(dead_count "$c" missing)"
assert_action none "dead, live, dead -> no ping (count $c)" $HEALTHY term=missing prog= deadc="$c"
c="$(dead_count 0 missing)"; c="$(dead_count "$c" missing)"
assert_action dead "dead, dead -> ping (count $c)"          $HEALTHY term=missing prog= deadc="$c"

# ---- lead change resets the episode (restart or handoff) ----------------------
assert_eq no  "$(lead_changed t-a-2 t-a-2)" "lead_changed: same lead -> no"
assert_eq yes "$(lead_changed t-a-2 t-a-3)" "lead_changed: new lead -> yes"
assert_eq yes "$(lead_changed '' t-a)"      "lead_changed: none seen yet -> yes"

WATCH_DIR="$(mktemp -d)" || exit 1
T_ID=t-a
for f in pinged idle nudged dead; do echo 1 > "$WATCH_DIR/t-a.$f"; done
T_LEAD=t-a-8; sync_lead
assert_eq "t-a-8|" "$(cat "$WATCH_DIR/t-a.lead")|$(ls "$WATCH_DIR" | grep -v '\.lead$' | tr '\n' ' ')" "sync_lead: first sight records lead, clears episode"
for f in pinged idle nudged dead; do echo 1 > "$WATCH_DIR/t-a.$f"; done
sync_lead
assert_eq 5 "$(ls "$WATCH_DIR" | wc -l | tr -d ' ')" "sync_lead: same lead keeps episode state"
T_LEAD=t-a-9; sync_lead
assert_eq "t-a-9|" "$(cat "$WATCH_DIR/t-a.lead")|$(ls "$WATCH_DIR" | grep -v '\.lead$' | tr '\n' ' ')" "sync_lead: restart past cap (new lead) clears episode"
rm -rf "$WATCH_DIR"

# ---- wait_draining: waits the interval, discards hc notes typed into stdin ----
# Lines are queued in a file before the call. Interval is 2s, not 1s: the loop
# checks whole seconds, so with 1s a second-boundary crossing between computing
# the deadline and the first check skips the read (left=0) and the lines stay.
queued="$(mktemp)"
printf 'note 1\nnote 2\n' > "$queued"
left="$({ wait_draining 2; cat; } < "$queued")"
rm -f "$queued"
assert_eq "" "$left" "wait_draining: queued lines are consumed"
# stdin stays open (like the pty): returns on its own after the interval
t0="$(date +%s)"
t1="$( { printf 'note\n'; sleep 4; } | { wait_draining 1; date +%s; } )"
assert_eq yes "$([ $((t1 - t0)) -ge 1 ] && [ $((t1 - t0)) -le 2 ] && echo yes || echo no)" "wait_draining: open stdin, returns after the interval ($((t1 - t0))s)"
t0="$(date +%s)"
wait_draining 2 </dev/null
t1="$(date +%s)"
assert_eq yes "$([ $((t1 - t0)) -ge 2 ] && [ $((t1 - t0)) -le 3 ] && echo yes || echo no)" "wait_draining: closed stdin still waits the interval ($((t1 - t0))s), no busy loop"

# ---- row 3: blocked / error --------------------------------------------------
assert_action ping-blocked "status blocked -> ping-blocked"  $HEALTHY prog=blocked
assert_action ping-blocked "status error -> ping-blocked"    $HEALTHY prog=error
assert_action none "blocked, already pinged -> none"         $HEALTHY prog=blocked pinged=yes

# ---- row 4: stopped, first ---------------------------------------------------
assert_action nudge "idle, not nudged -> nudge"          $HEALTHY prog=idle idle=1
assert_action nudge "program done, not nudged -> nudge"  $HEALTHY prog=done idle=1
assert_action nudge "null status, not nudged -> nudge"   $HEALTHY prog= idle=1
NUDGE_AFTER_CHECKS=2 assert_action none "idle checks below NUDGE_AFTER_CHECKS -> none" $HEALTHY prog=idle idle=1
NUDGE_AFTER_CHECKS=2 assert_action nudge "idle checks reach NUDGE_AFTER_CHECKS -> nudge" $HEALTHY prog=idle idle=2

# ---- row 5: stopped, after nudge ---------------------------------------------
assert_action ping-stalled "nudged 10 min ago, still idle -> ping-stalled"  $HEALTHY prog=idle idle=3 nudged=10
assert_action ping-stalled "nudged 25 min ago, null status -> ping-stalled" $HEALTHY prog= idle=6 nudged=25
assert_action none "nudged 3 min ago -> wait"                               $HEALTHY prog=idle idle=2 nudged=3
assert_action none "stalled, already pinged -> none"                        $HEALTHY prog=idle idle=4 nudged=15 pinged=yes

# ---- row 6: over cap / no progress -------------------------------------------
assert_action ping-cap "Iteration 9/8 -> ping-cap"                  $HEALTHY iter=9/8
assert_action ping-cap "raised cap honoured: 11/10 -> ping-cap"     $HEALTHY iter=11/10
assert_action clear "Iteration 8/8 is not over cap -> clear"        $HEALTHY iter=8/8
assert_action ping-noprog "last 2 handoffs equal -> ping-noprog"    $HEALTHY noprog=yes
assert_action none "over cap, already pinged -> none"               $HEALTHY iter=9/8 pinged=yes

# ---- row 7: spinning ---------------------------------------------------------
assert_action ping-spin "working, no file changed -> ping-spin"  $HEALTHY recent=no
assert_action none "spinning, already pinged -> none"            $HEALTHY recent=no pinged=yes

# ---- row 8: healthy ----------------------------------------------------------
assert_action clear "working, recent change -> clear"            $HEALTHY
assert_action clear "healthy after a ping ends the episode"      $HEALTHY pinged=yes nudged=12

# ---- missing Iteration / unknown program state -------------------------------
assert_action clear "no Iteration line, healthy -> clear"        $HEALTHY iter=
DEFAULT_CAP=1 assert_action ping-cap "Iteration without a cap uses DEFAULT_CAP" $HEALTHY iter=2
assert_action none "unknown program state -> none"               $HEALTHY prog=weird

# ---- task.md parsers ---------------------------------------------------------
TASK_FIXTURE='# r-1204-x Some task

Status: research | Now: spawning researchers | Next: meeting | Blocked on: - | Updated: 2026-12-04 10:00
Type: research | Iteration: 2/8 | Lead: t-r-1204-x-2 | Ping: t2

## Plan
Status: is mentioned here too, and Lead: t-wrong | Ping: t-wrong | Iteration: 7/9

## Handoffs
| n | time | phase | findings | report hash | meeting hash |
|---|---|---|---|---|---|
| 1 | 2026-12-04 09:00 | plan | 0 | - | - |
| 2 | 2026-12-04 10:00 | research | 12 | - | - |

## Restart
hc run --bg --outlive-parent --parent delegation-watch --name t-r-1204-x-3 ...'

assert_eq "research | Now: spawning researchers | Next: meeting | Blocked on: - | Updated: 2026-12-04 10:00" \
  "$(printf '%s\n' "$TASK_FIXTURE" | status_line)" "status_line reads the anchored Status: line"
assert_eq research "$(status_word "research | Now: x")" "status_word drops the pipe"
assert_eq done "$(status_word "done")" "status_word without pipe"
assert_eq "" "$(status_word "")" "status_word of empty line"
assert_eq t-r-1204-x-2 "$(printf '%s\n' "$TASK_FIXTURE" | header_field Lead)" "header_field Lead from the Type: line only"
assert_eq t2 "$(printf '%s\n' "$TASK_FIXTURE" | header_field Ping)" "header_field Ping from the Type: line only"
assert_eq 2/8 "$(printf '%s\n' "$TASK_FIXTURE" | header_field Iteration)" "header_field Iteration from the Type: line only"
assert_eq "" "$(printf 'Type: research | Lead: t-a | Ping: t2\n' | header_field Iteration)" "header_field missing field -> empty"
assert_eq no "$(printf '%s\n' "$TASK_FIXTURE" | handoffs_noprog)" "handoffs: last 2 rows differ -> no"

handoffs() {  # print a Handoffs section; each arg is "findings report meeting", or "continued"
  local r n=0 f m h
  printf '## Handoffs\n| n | time | phase | findings | report hash | meeting hash |\n|---|---|---|---|---|---|\n'
  for r in "$@"; do
    if [ "$r" = continued ]; then printf '| - | t | continued (his) | - | - | - |\n'; continue; fi
    n=$((n + 1)); read -r f h m <<<"$r"
    printf '| %s | t | p | %s | %s | %s |\n' "$n" "$f" "$h" "$m"
  done
  printf '\n## Restart\nline\n'
}
assert_eq no  "$(handoffs | handoffs_noprog)" "handoffs: no rows -> no"
assert_eq no  "$(handoffs "3 abc -" | handoffs_noprog)" "handoffs: one row -> no"
assert_eq yes "$(handoffs "3 abc m1" "3 abc m1" | handoffs_noprog)" "handoffs: all three equal -> yes"
assert_eq no  "$(handoffs "3 abc -" "4 abc -" | handoffs_noprog)" "handoffs: findings changed -> no"
assert_eq no  "$(handoffs "3 abc -" "3 def -" | handoffs_noprog)" "handoffs: report hash changed -> no"
assert_eq no  "$(handoffs "3 - -" "3 - m1" | handoffs_noprog)" "handoffs: meeting-only phase (meeting hash changed) -> no"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m2" | handoffs_noprog)" "handoffs: meeting hash changed, rest equal -> no"
assert_eq yes "$(handoffs "1 - -" "5 abc m1" "5 abc m1" | handoffs_noprog)" "handoffs: only the last 2 rows count"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m1" continued | handoffs_noprog)" "handoffs: his continue resets -> no"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m1" continued "3 abc m1" | handoffs_noprog)" "handoffs: 1 equal row after continue -> no"
assert_eq yes "$(handoffs "3 abc m1" "3 abc m1" continued "3 abc m1" "3 abc m1" | handoffs_noprog)" "handoffs: 2 equal rows after continue -> yes"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m1" continued "3 abc m1" "4 abc m1" | handoffs_noprog)" "handoffs: progress after continue -> no"
assert_eq no  "$(handoffs "3 abc m1" continued continued | handoffs_noprog)" "handoffs: continue rows are not data rows -> no"
assert_eq yes "$(printf '## Handoffs\n| n | time | phase | findings | report hash |\n|---|---|---|---|---|\n| 1 | t | p | 3 | abc |\n| 2 | t | p | 3 | abc |\n' | handoffs_noprog)" "handoffs: old 5-column rows still parse"

# ---- restart_line parser and ping_text builder -------------------------------
assert_eq "hc run --bg --outlive-parent --parent delegation-watch --name t-r-1204-x-3 ..." \
  "$(printf '%s\n' "$TASK_FIXTURE" | restart_line)" "restart_line: command from the Restart section"
RESTART_TEMPLATE_FIXTURE='## Handoffs

## Restart
(only if no lead of this task is live; the name is the one in Lead: +1)
hc run --bg --name t-x-1 claude

## Resume goal
hc run not-this'
assert_eq "hc run --bg --name t-x-1 claude" "$(printf '%s\n' "$RESTART_TEMPLATE_FIXTURE" | restart_line)" "restart_line: skips the (parenthetical) hint line"
assert_eq "" "$(printf '## Restart\n(hint only)\n\n## Resume goal\nhc run x\n' | restart_line)" "restart_line: hint only, next section ignored -> empty"
assert_eq "" "$(printf '## Plan\nx\n' | restart_line)" "restart_line: no Restart section -> empty"

assert_eq "dead: t-a, last Status: research | Now: x. Restart: hc run --name t-a-2 claude" \
  "$(ping_text dead t-a "research | Now: x" "hc run --name t-a-2 claude")" "ping_text dead carries the Restart command"
assert_eq "dead: t-a, last Status: research | Now: x. Restart: no Restart line in task.md" \
  "$(ping_text dead t-a "research | Now: x" "")" "ping_text dead without Restart line says so"
assert_eq "blocked: t-a, last Status: research" "$(ping_text ping-blocked t-a research "hc run x")" "ping_text blocked has no Restart"

# ---- close rule: only the current lead of an unfinished task stays alive ------
# close_targets <status> <lead> <done_min> <name>... prints the names to close.
targets() { close_targets "$@" | tr '\n' ' '; }
CLOSE_AFTER_DONE_MIN=10
assert_eq "t-a-3 t-a-4 " "$(targets done t-a-4 10 t-a-3 t-a-4)"  "close_targets: done past grace -> all"
assert_eq "" "$(targets done t-a-4 3 t-a-4)"                     "close_targets: done within grace -> none"
assert_eq "" "$(targets done t-a-4 "" t-a-4)"                    "close_targets: done, no done_min -> none"
assert_eq "t-a-1 " "$(targets research t-a-2 "" t-a-1 t-a-2)"    "close_targets: unfinished, leftover + live lead -> leftover only"
assert_eq "" "$(targets research t-a-2 "" t-a-1)"                "close_targets: unfinished, lead not live -> none"
assert_eq "t-a-1 " "$(targets paused t-a-2 "" t-a-2 t-a-1)"      "close_targets: paused, leftover + live lead -> leftover"
assert_eq "" "$(targets research "" "" t-a t-a-1)"               "close_targets: no Lead: -> none"
assert_eq "" "$(targets research t-a-2 "" t-a-2)"                "close_targets: only the current lead -> none"
assert_eq "" "$(targets done t-a-4 12)"                          "close_targets: done, no live terminals -> none"

# close_pending <status> <done_min> <count>: a done lead is still up inside the grace
assert_eq yes "$(close_pending done 3 1)"        "close_pending: done within grace, lead live -> yes"
assert_eq yes "$(close_pending done "" 1)"       "close_pending: done, no done_min yet, lead live -> yes"
assert_eq no  "$(close_pending done 10 1)"       "close_pending: done past grace (closed now) -> no"
assert_eq no  "$(close_pending done 3 0)"        "close_pending: done, no live lead -> no"
assert_eq no  "$(close_pending research 3 2)"    "close_pending: unfinished task -> no (active anyway)"

# done stamp <id>.done: written once when first seen done, kept by skip, removed when not done
WATCH_DIR="$(mktemp -d)" || exit 1
T_ID=t-d
T_STATUS=done; stamp_done
assert_eq yes "$([ -f "$WATCH_DIR/t-d.done" ] && echo yes || echo no)" "stamp_done: done -> <id>.done written"
assert_eq 0 "$(done_minutes)" "done_minutes: just stamped -> 0"
echo $(( $(date +%s) - 900 )) > "$WATCH_DIR/t-d.done"
stamp_done
assert_eq 15 "$(done_minutes)" "stamp_done: existing stamp kept, grace not restarted"
for f in nudged pinged idle dead lead; do echo 1 > "$WATCH_DIR/t-d.$f"; done
act skip
assert_eq "t-d.done " "$(ls "$WATCH_DIR" | tr '\n' ' ')" "act skip: clears episode files, keeps <id>.done"
T_STATUS=research; stamp_done
assert_eq no "$([ -f "$WATCH_DIR/t-d.done" ] && echo yes || echo no)" "stamp_done: not done -> <id>.done removed"
assert_eq "" "$(done_minutes)" "done_minutes: no stamp -> empty"
rm -rf "$WATCH_DIR"

# close_leads glue, with a fake hc: lists canned terminals, records kills
WATCH_DIR="$(mktemp -d)" || exit 1
HC_KILLS="$WATCH_DIR/kills"
hc() {
  case "$1" in
    ls)   printf '{"terminals":[{"address":"t1","name":"t-c","state":"finished"},{"address":"t2","name":"t-c-1","state":"live"},{"address":"t3","name":"t-c-2","state":"live"}]}\n' ;;
    kill) echo "$2" >> "$HC_KILLS" ;;
  esac
}
T_ID=c; T_LEAD=t-c-2; T_STATUS=research
close_leads >/dev/null
assert_eq "t-c-1|no" "$(cat "$HC_KILLS" | tr '\n' ' ' | sed 's/ $//')|$CLOSE_PENDING" "close_leads: unfinished -> kills the leftover only, nothing pending"
rm -f "$HC_KILLS"
T_STATUS=done; stamp_done
close_leads >/dev/null
assert_eq "|yes" "$(cat "$HC_KILLS" 2>/dev/null)|$CLOSE_PENDING" "close_leads: done within grace -> no kill, close pending"
echo $(( $(date +%s) - 600 )) > "$WATCH_DIR/c.done"
close_leads >/dev/null
assert_eq "t-c-1 t-c-2|no" "$(cat "$HC_KILLS" | tr '\n' ' ' | sed 's/ $//')|$CLOSE_PENDING" "close_leads: done past grace -> kills all live leads, nothing pending"
hc() {
  case "$1" in
    ls)   printf '{"terminals":[{"address":"t2","name":"t-c-1","state":"live"}]}\n' ;;
    kill) return 1 ;;
  esac
}
close_leads >/dev/null 2>&1
assert_eq yes "$CLOSE_PENDING" "close_leads: done past grace, hc kill fails -> close stays pending (retry next check)"
unset -f hc
rm -rf "$WATCH_DIR"

# read_task spin check: a fresh file only under worktree/ is not progress, a fresh file in the task folder is
SPIN_DIR="$(mktemp -d)" || exit 1
mkdir -p "$SPIN_DIR/t-s/worktree/node_modules"
printf 'Status: build\nType: build | Lead: t-s\n' > "$SPIN_DIR/t-s/task.md"
touch -t 202601010000 "$SPIN_DIR/t-s/task.md"
touch "$SPIN_DIR/t-s/worktree/node_modules/fresh.js"
hc() { printf '{"state":"live","status":{"state":"working"}}\n'; }
read_task "$SPIN_DIR/t-s"
assert_eq no "$T_RECENT" "read_task: fresh file only under worktree/ -> not recent"
touch "$SPIN_DIR/t-s/checks.md"
read_task "$SPIN_DIR/t-s"
assert_eq yes "$T_RECENT" "read_task: fresh file in the task folder -> recent"
unset -f hc
rm -rf "$SPIN_DIR"

echo
echo "test-delegation-watch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
