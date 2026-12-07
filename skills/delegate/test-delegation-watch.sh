#!/bin/bash
#
# test-delegation-watch.sh — pure unit tests for delegation-watch.sh (no hc needed).
# Sources the watcher (main does not run when sourced) and asserts `classify`
# for one case per row of the state table in docs/delegation/long-running.md
# §3.6, plus the restart_line, ping_text, dead_count and nostart_count helpers that feed it.
# Exits non-zero on any failure.

# $HEALTHY is unquoted on purpose: it splits into key=value args.
# shellcheck disable=SC2086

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
HEALTHY="status=research lead=t-r-1204-x term=live prog=working recent=yes pinged=no"

# ---- skip --------------------------------------------------------------------
assert_action skip "status done -> skip"    $HEALTHY status=done
assert_action skip "status paused -> skip"  $HEALTHY status=paused
assert_action skip "no Lead: -> skip"       $HEALTHY lead=
assert_action skip "done wins over dead"    $HEALTHY status=done term=missing

# ---- dead (only on 2 consecutive dead checks) -------------------------------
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

# ---- stopped / blocked: none (/goal keeps a stopped lead going; the ---------
# permission-prompt Notification hook pings blocked)
assert_action none "status blocked -> none"         $HEALTHY prog=blocked
assert_action none "status error -> none"           $HEALTHY prog=error
assert_action none "null status -> none"            $HEALTHY prog=
assert_action none "unknown program state -> none"  $HEALTHY prog=weird

# ---- not-started: live terminal, null or blocked, lead never seen started -----
assert_action not-started "null status, never started, 2nd check -> not-started"  $HEALTHY prog= started=no nostartc=2
assert_action not-started "blocked, never started, 2nd check -> not-started"      $HEALTHY prog=blocked started=no nostartc=2
assert_action none "never started, 1st check (lead still starting) -> none"       $HEALTHY prog= started=no nostartc=1
assert_action none "never started, already pinged -> none"                        $HEALTHY prog= started=no nostartc=3 pinged=yes
assert_action none "blocked after it started -> none (lead-hooks.sh pings)"       $HEALTHY prog=blocked started=yes nostartc=0
assert_action none "null status after it started -> none"                         $HEALTHY prog= started=yes nostartc=5
assert_action clear "working lead is not never-started"                           $HEALTHY started=no nostartc=2
assert_action dead "dead wins over never-started"                                 $HEALTHY term=finished prog= deadc=2 started=no nostartc=2

# nostart_count: consecutive live-but-never-started checks
assert_eq 1 "$(nostart_count 0 live '' no)"        "nostart_count: first null check -> 1"
assert_eq 2 "$(nostart_count 1 live blocked no)"   "nostart_count: second blocked check -> 2"
assert_eq 1 "$(nostart_count '' live '' no)"       "nostart_count: no previous count -> 1"
assert_eq 0 "$(nostart_count 1 live working no)"   "nostart_count: working resets -> 0"
assert_eq 0 "$(nostart_count 1 live blocked yes)"  "nostart_count: blocked after start -> 0"
assert_eq 0 "$(nostart_count 1 missing '' no)"     "nostart_count: terminal not live -> 0"

# ---- spin / hung -------------------------------------------------------------
assert_action ping-spin "working, no file changed -> ping-spin"  $HEALTHY recent=no
assert_action none "spinning, already pinged -> none"            $HEALTHY recent=no pinged=yes

# ---- stalled: idle or done (turn finished) terminal, no file changed ---------
assert_action ping-stalled "idle, no file changed -> ping-stalled"  $HEALTHY prog=idle recent=no
assert_action none "stalled, already pinged -> none"               $HEALTHY prog=idle recent=no pinged=yes
assert_action clear "idle, recent change -> clear"                 $HEALTHY prog=idle
assert_action ping-stalled "done (turn finished), no file changed -> ping-stalled" $HEALTHY prog=done recent=no
assert_action none "done, stalled, already pinged -> none"         $HEALTHY prog=done recent=no pinged=yes
assert_action clear "done, recent change -> clear"                 $HEALTHY prog=done recent=yes

# ---- clear -------------------------------------------------------------------
assert_action clear "working, recent change -> clear"            $HEALTHY
assert_action clear "healthy after a ping ends the episode"      $HEALTHY pinged=yes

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


# ---- task.md fixture (parsers are tested in test-handoff-gate.sh) -------------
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
assert_eq "no progress: t-a, last Status: research" "$(ping_text ping-spin t-a research "hc run x")" "ping_text spin has no Restart"
assert_eq "stalled: t-a, last Status: research" "$(ping_text ping-stalled t-a research "hc run x")" "ping_text stalled has no Restart"

assert_eq "not started: t-a, lead t-a-1 is live but never started working (likely at a dialog), last Status: research | Now: x. Look: HC_SESSION=leads hc attach t-a-1" \
  "$(ping_text not-started t-a "research | Now: x" "" t-a-1)" "ping_text not-started names the lead and how to look"

# act skip / clear: end the episode (clear <id>.pinged and <id>.dead)
WATCH_DIR="$(mktemp -d)" || exit 1
T_ID=t-d
for f in pinged dead nostart started; do echo 1 > "$WATCH_DIR/t-d.$f"; done
act skip
assert_eq "" "$(find "$WATCH_DIR" -type f)" "act skip: clears episode files"
for f in pinged dead nostart started; do echo 1 > "$WATCH_DIR/t-d.$f"; done
act clear
assert_eq "started" "$(cd "$WATCH_DIR" && ls | sed 's/^t-d\.//')" "act clear: clears episode files, keeps .started"

# lead_started: records a started lead, a new lead name starts fresh
T_LEAD=t-d-1; T_TERM=live; T_PROG=""
rm -f "$WATCH_DIR"/t-d.*
assert_eq no "$(lead_started)" "lead_started: null status, never seen -> no"
T_PROG=working
assert_eq yes "$(lead_started)" "lead_started: working -> yes"
T_PROG=blocked
assert_eq yes "$(lead_started)" "lead_started: blocked after it worked -> yes"
T_LEAD=t-d-2; T_PROG=""
assert_eq no "$(lead_started)" "lead_started: new lead name after a handoff starts fresh -> no"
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

# read_task session: a task with Ping-session: is asked in the leads session, a
# legacy task (no Ping-session:) in the default session, so a lead still running
# there is not reported dead. The hc function prints the session it ran in.
SESS_DIR="$(mktemp -d)" || exit 1
mkdir -p "$SESS_DIR/t-new" "$SESS_DIR/t-old"
printf 'Status: build\nType: build | Lead: t-new | Ping: t5 | Ping-session: mine\n' > "$SESS_DIR/t-new/task.md"
printf 'Status: build\nType: build | Lead: t-old | Ping: t5\n' > "$SESS_DIR/t-old/task.md"
hc() { printf '{"state":"live","status":{"state":"%s"}}\n' "$HC_SESSION"; }
read_task "$SESS_DIR/t-new"
assert_eq "leads" "$T_PROG" "read_task: task with Ping-session: asks the leads session"
assert_eq "leads" "$T_SESSION" "read_task: task with Ping-session: attach hint names the leads session"
read_task "$SESS_DIR/t-old"
assert_eq "default" "$T_PROG" "read_task: legacy task asks the default session"
assert_eq "default" "$T_SESSION" "read_task: legacy task attach hint names the default session"
unset -f hc

# ping goes through ping.sh: the task's Ping-session:, and the refusal is logged
mkdir -p "$SESS_DIR/bin"
printf '#!/bin/bash\necho "$HC_SESSION $*" >> "$SESS_DIR/sent"\n[ -z "${HC_FAIL:-}" ]\n' > "$SESS_DIR/bin/hc"
chmod +x "$SESS_DIR/bin/hc"
export SESS_DIR
OLD_PATH="$PATH"; PATH="$SESS_DIR/bin:$PATH"
OLD_DELEGATIONS_DIR="$DELEGATIONS_DIR"; DELEGATIONS_DIR="$SESS_DIR"; export DELEGATIONS_DIR
WATCH_DIR="$SESS_DIR/.watch"; mkdir -p "$WATCH_DIR"
T_ID=t-new; T_PING=t5
ping "stalled: t-new" >/dev/null
assert_eq "mine send t5 stalled: t-new" "$(cat "$SESS_DIR/sent")" "ping: sent through ping.sh to the Ping-session: session"
T_ID=t-old; T_PING=t5
ping "stalled: t-old" >/dev/null
assert_eq "default send t5 stalled: t-old" "$(tail -n 1 "$SESS_DIR/sent")" "ping: legacy task pings the default session"
assert_eq "yes" "$([ -f "$WATCH_DIR/t-old.pinged" ] && echo yes)" "ping: success marks the episode pinged"
rm -f "$WATCH_DIR/t-old.pinged"
HC_FAIL=1 ping "stalled: t-old" >/dev/null 2>"$SESS_DIR/err"
assert_eq "yes" "$(grep -q 'ping.sh to t5 refused' "$SESS_DIR/err" && echo yes)" "ping: refusal is logged"
assert_eq "" "$([ -f "$WATCH_DIR/t-old.pinged" ] && echo yes)" "ping: refusal does not mark the episode pinged"
PATH="$OLD_PATH"; DELEGATIONS_DIR="$OLD_DELEGATIONS_DIR"
rm -rf "$SESS_DIR"

echo
echo "test-delegation-watch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]