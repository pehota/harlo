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
HERE="$PWD"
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
assert_action skip "status landed -> skip"  $HEALTHY status=landed
assert_action skip "landed wins over dead"  $HEALTHY status=landed term=missing deadc=2
assert_action skip "status landing -> skip"  $HEALTHY status=landing
assert_action skip "landing wins over dead"  $HEALTHY status=landing term=missing deadc=2
assert_action skip "status launching -> skip (terminal not there yet)" $HEALTHY status=launching term=missing deadc=2
assert_action skip "launching wins over not-started" $HEALTHY status=launching prog= started=no nostartc=2

assert_action pr "status pr -> pr (keeps the watcher alive)" $HEALTHY status=pr lead=
assert_action pr "pr wins over dead (its lead may be closed)" $HEALTHY status=pr term=missing deadc=2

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

# ---- chain start: a queued task (empty Lead:, After: <pred>) waits for its predecessor ----
# Q: a queued task whose predecessor exists; each case overrides the pred facts.
Q="status=queued lead= predexists=yes predstatus=done prednow=all-green predworking=no"
assert_action start-next "pred done, lead gone -> start-next"                      $Q
assert_action start-next "pred done, lead finished -> start-next"                  $Q predworking=no
assert_action wait "pred done, lead still working -> wait"                         $Q predworking=yes
assert_action start-next "pred landed, lead gone -> start-next"                    $Q predstatus=landed
assert_action wait "pred landed, lead still working -> wait"                       $Q predstatus=landed predworking=yes
assert_action chain-cancel "pred landed with Now stopped -> chain-cancel"          $Q predstatus=landed prednow=stopped
assert_action chain-cancel "pred landed, never launched -> chain-cancel"           $Q predstatus=landed prednow="cancelled, b-0 stopped, never launched"
assert_action start-next "pred landing, lead gone -> start-next"                   $Q predstatus=landing
assert_action wait "pred landing, lead still working -> wait"                      $Q predstatus=landing predworking=yes
assert_action chain-cancel "pred landing with Now stopped -> chain-cancel"         $Q predstatus=landing prednow=stopped
assert_action wait "pred launching -> wait"                                        $Q predstatus=launching
assert_action wait "pred in plan -> wait"                                          $Q predstatus=plan
assert_action wait "pred paused (needs the user) -> wait, never skip"              $Q predstatus=paused
assert_action wait "pred implementing -> wait"                                     $Q predstatus=implement
assert_action chain-cancel "pred done with Now stopped -> chain-cancel"            $Q prednow=stopped
assert_action chain-cancel "pred done, never launched -> chain-cancel"             $Q prednow="cancelled, b-0 stopped, never launched"
assert_action chain-cancel "no pred task.md -> chain-cancel"                       $Q predexists=no predstatus= prednow=
assert_action wait "queued with no pred facts yet is not skip"                     status=queued lead= predexists=yes
assert_action skip "a plan task (no Lead:) still skips"                            status=plan lead=

# ---- After: a list of predecessors, or `-` (a root) ----
QL="status=queued lead="
B="build"
assert_action start-next "list: one build pred done, one research pred done -> start-next" $QL pred="yes|done|no|$B|all-green" pred="yes|done|no|research|report"
assert_action wait "list: one still implementing -> wait"                  $QL pred="yes|done|no|$B|all-green" pred="yes|implement|yes|$B|working on it"
assert_action wait "list: one done but its lead working -> wait"           $QL pred="yes|done|yes|research|x" pred="yes|done|no|research|x"
assert_action chain-cancel "list: one stopped -> chain-cancel"             $QL pred="yes|done|no|$B|all-green" pred="yes|done|no|research|stopped"
assert_action chain-cancel "list: one missing -> chain-cancel"             $QL pred="yes|done|no|$B|all-green" pred="no||||"
assert_action chain-cancel "list: one never launched beats a waiting one"  $QL pred="yes|implement|no|$B|x" pred="yes|done|no|$B|cancelled, a stopped, never launched"
assert_action start-next "list: Now text with | stays whole"               $QL pred="yes|done|no|$B|a | b"
assert_action start-next "one-element list = single pred, done"            $QL pred="yes|done|no|$B|all-green"
assert_action wait "one-element list = single pred, implementing"          $QL pred="yes|implement|no|$B|x"
assert_action chain-cancel "one-element list = single pred, missing"       $QL pred="no||||"
# ready rule per predecessor type (§4.2)
assert_action start-next "research pred done -> start-next"                $QL pred="yes|done|no|research|report"
assert_action wait "research pred implementing -> wait"                    $QL pred="yes|implement|no|research|x"
assert_action wait "research pred done, lead working -> wait"              $QL pred="yes|done|yes|research|x"
assert_action start-next "one build pred done -> start-next"               $QL pred="yes|done|no|$B|x"
assert_action start-next "one build pred landing -> start-next"            $QL pred="yes|landing|no|$B|x"
assert_action land-wait "two build preds done, not landed -> land-wait"              $QL pred="yes|done|no|$B|x" pred="yes|done|no|$B|x"
assert_action land-wait "two build preds, one landed one landing -> land-wait"       $QL pred="yes|landed|no|$B|x" pred="yes|landing|no|$B|x"
assert_action start-next "two build preds both landed -> start-next"       $QL pred="yes|landed|no|$B|x" pred="yes|landed|no|$B|x"
assert_action start-next "build pred done + research pred done -> start-next (one build pred)" $QL pred="yes|done|no|$B|x" pred="yes|done|no|research|x"
assert_action land-wait "two build preds done + research pred -> land-wait"          $QL pred="yes|done|no|$B|x" pred="yes|done|no|$B|x" pred="yes|done|no|research|x"
assert_eq landwait "$(pred_verdict "yes|done|no|build|x" yes)" "verdict: fan-in build pred done -> landwait"
assert_eq ready "$(pred_verdict "yes|landed|no|build|x" yes)" "verdict: fan-in build pred landed -> ready"
assert_eq ready "$(pred_verdict "yes|landing|no|build|x" no)" "verdict: single build pred landing -> ready"
assert_eq ready "$(pred_verdict "yes|pr|no|build|waiting for review" no)" "verdict: single build pred in pr -> ready"
assert_eq landwait "$(pred_verdict "yes|pr|no|build|waiting for review" yes)" "verdict: fan-in build pred in pr -> landwait"
assert_eq ready "$(pred_verdict "yes|done|no|research|x" no)" "verdict: research pred done -> ready"
assert_eq wait "$(pred_verdict "yes|landed|no|research|x" no)" "verdict: research pred never lands -> wait"
assert_eq cancel "$(pred_verdict "yes|landed|no|build|stopped" yes)" "verdict: landed but stopped -> cancel"

# base of a ready build task (§4.3)
assert_eq origin/main "$(base_ref 0 "" origin/main)" "base: no build pred -> the ref launch-checks printed"
assert_eq main "$(base_ref 0 "" main)" "base: no build pred, no origin -> main"
assert_eq build/b-9 "$(base_ref 1 b-9 origin/main)" "base: one build pred -> build/<pred>"
assert_eq main "$(base_ref 2 b-9 origin/main)" "base: two build preds -> local main"
assert_eq main "$(base_ref 3 b-9 origin/main)" "base: three build preds -> local main"
assert_action start-next "root (After: -) -> start-next"                   $QL root=yes

# ---- wait_draining: waits the interval, discards hc notes typed into stdin ----
# Lines are queued in a file before the call. Interval is 2s, not 1s: the loop
# checks whole seconds, so with 1s a second-boundary crossing between computing
# the deadline and the first check skips the read (left=0) and the lines stay.
queued="$(mktemp)"
printf 'note 1\nnote 2\n' > "$queued"
t0="$(date +%s)"
left="$({ wait_draining 2; cat; } < "$queued")"
t1="$(date +%s)"
rm -f "$queued"
assert_eq "" "$left" "wait_draining: queued lines are consumed"
# stdin at EOF (the lines are read, then nothing more comes): the rest of the interval is slept, no busy loop
assert_eq yes "$([ $((t1 - t0)) -ge 2 ] && [ $((t1 - t0)) -le 3 ] && echo yes || echo no)" "wait_draining: stdin at EOF still waits the interval ($((t1 - t0))s), no busy loop"
# stdin stays open (like the pty): a note is drained and the call returns on its own after the interval.
# A fifo opened read-write on fd 3 is open with no writer process to wait for.
fifo_dir="$(mktemp -d)"; mkfifo "$fifo_dir/f"; exec 3<>"$fifo_dir/f"
printf 'note\n' >&3
t0="$(date +%s)"
wait_draining 1 <&3
t1="$(date +%s)"
exec 3>&-; rm -rf "$fifo_dir"
assert_eq yes "$([ $((t1 - t0)) -ge 1 ] && [ $((t1 - t0)) -le 2 ] && echo yes || echo no)" "wait_draining: open stdin, returns after the interval ($((t1 - t0))s)"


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
assert_eq 'hc run --name t-x-1 env PATH="/x y/bin:$PATH" HARLO_LEAD=t-x-1 claude' \
  "$(printf '## Restart\n(hint)\nhc run --name t-x-1 env PATH="/x y/bin:$PATH" HARLO_LEAD=t-x-1 claude\n' | restart_line)" "restart_line: a PATH=\"...\" token after env is kept whole"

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
# launching and landed: no hc call, so no dead / not-started reading
mkdir -p "$SESS_DIR/t-launch" "$SESS_DIR/t-land"
printf 'Status: launching\nType: build | Lead: t-launch | Ping: t5 | Ping-session: mine\n' > "$SESS_DIR/t-launch/task.md"
printf 'Status: landed\nType: build | Lead: t-land | Ping: t5 | Ping-session: mine\n' > "$SESS_DIR/t-land/task.md"
mkdir -p "$SESS_DIR/t-landing"
printf 'Status: landing\nType: build | Lead: t-landing | Ping: t5 | Ping-session: mine\n' > "$SESS_DIR/t-landing/task.md"
read_task "$SESS_DIR/t-launch"
assert_eq "" "$T_PROG" "read_task: launching task asks no hc"
assert_eq missing "$T_TERM" "read_task: launching task keeps term missing"
read_task "$SESS_DIR/t-land"
assert_eq "" "$T_PROG" "read_task: landed task asks no hc"
assert_eq missing "$T_TERM" "read_task: landed task keeps term missing"
read_task "$SESS_DIR/t-landing"
assert_eq "" "$T_PROG" "read_task: landing task asks no hc"
assert_eq missing "$T_TERM" "read_task: landing task keeps term missing"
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
ping "ok" >/dev/null; assert_eq 0 "$?" "ping: exit 0 when ping.sh accepts"
HC_FAIL=1 ping "no" >/dev/null 2>&1; assert_eq 1 "$?" "ping: non-zero when ping.sh refuses"
# land_wait writes its record only after the ping went out; a refused ping retries
mkdir -p "$SESS_DIR/t-lw"; cp "$SESS_DIR/t-old/task.md" "$SESS_DIR/t-lw/task.md"
T_ID=t-lw; T_DIR="$SESS_DIR/t-lw"; T_PING=t5; T_LANDWAIT="a, b"
HC_FAIL=1 land_wait >/dev/null 2>&1
assert_eq "" "$([ -f "$WATCH_DIR/t-lw.landwait" ] && echo yes)" "land_wait: refused ping writes no record"
land_wait >/dev/null 2>&1
assert_eq "a, b" "$(cat "$WATCH_DIR/t-lw.landwait" 2>/dev/null)" "land_wait: retry with ping working writes the record"
PATH="$OLD_PATH"; DELEGATIONS_DIR="$OLD_DELEGATIONS_DIR"
rm -rf "$SESS_DIR"

# ---- start_next / chain_cancel: real temp git repo, stub hc and launch.sh -----
CH="$(mktemp -d)" || exit 1
git init -q "$CH/repo"
git -C "$CH/repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$CH/repo" branch build/b-1-first
mkdir -p "$CH/bin"
# stub hc: `get` reports the predecessor's lead working when STUB_PRED=live, `send` is logged
cat > "$CH/bin/hc" <<'HCSTUB'
#!/bin/bash
case "$1" in
  get) if [ "${STUB_PRED:-gone}" = live ]; then echo '{"state":"live","status":{"state":"working"}}'; else echo '{"error":"unknown"}'; fi ;;
  send) echo "$HC_SESSION $*" >> "$CH_DIR/sent" ;;
  ls) echo '{"terminals":[]}' ;;
esac
HCSTUB
chmod +x "$CH/bin/hc"
export CH_DIR="$CH"
OLD_PATH="$PATH"; PATH="$CH/bin:$PATH"
OLD_DELEGATIONS_DIR="$DELEGATIONS_DIR"; DELEGATIONS_DIR="$CH/d"; export DELEGATIONS_DIR
WATCH_DIR="$CH/.watch"; mkdir -p "$WATCH_DIR" "$CH/d"

# make_chain <pred Status value> [type]: b-1-first (pred) and b-2-second (queued after it)
make_chain() {
  git -C "$CH/repo" worktree remove --force "$CH/wt" 2>/dev/null; git -C "$CH/repo" branch -D build/b-2-second >/dev/null 2>&1
  rm -rf "$CH/d" "$CH/wt"; mkdir -p "$CH/d/b-1-first" "$CH/d/b-2-second"
  printf '# b-1-first\n\nStatus: %s\nType: build | Iteration: 0/8 | Lead: t-b-1-first | Ping: t5 | Ping-session: mine\n' "$1" > "$CH/d/b-1-first/task.md"
  printf '# b-2-second\n\nStatus: queued | Now: waits | Next: start | Blocked on: - | Updated: 2026-01-01 00:00\nType: %s | Iteration: 0/8 | Lead:  | Ping: t5 | Ping-session: mine\nRepo: %s/repo | Worktree: %s/wt | After: b-1-first\n' "${2:-build}" "$CH" "$CH" > "$CH/d/b-2-second/task.md"
  printf '#!/bin/bash\necho ran >> "%s/launched"\n' "$CH" > "$CH/d/b-2-second/launch.sh"
  rm -f "$CH/launched" "$CH/sent"
}
# one watcher pass over the queued task: read, classify, act (what main does)
chain_cycle() {
  read_task "$CH/d/b-2-second"
  CYCLE_ACTION="$(classify status="$T_STATUS" lead="$T_LEAD" term="$T_TERM" prog="$T_PROG" recent="$T_RECENT" \
    predexists="$T_PRED_EXISTS" predstatus="$T_PRED_STATUS" prednow="$T_PRED_NOW" predworking="$T_PRED_WORKING")"
  act "$CYCLE_ACTION" >/dev/null 2>&1
}
nxt_status() { status_line < "$CH/d/b-2-second/task.md"; }
launched() { wc -l < "$CH/launched" 2>/dev/null | tr -d ' '; }
launched_s() { launched; }
assert_has() { case "$2" in *"$1"*) ok "$3" ;; *) bad "$3: '$1' not in '$2'" ;; esac; }

make_chain "implement | Now: x"
STUB_PRED=live chain_cycle
assert_eq wait "$CYCLE_ACTION" "chain: pred still implementing -> wait"
assert_eq "" "$(cat "$CH/launched" 2>/dev/null)" "chain: no launch while pred is implementing"
make_chain "done | Now: all green"
STUB_PRED=live chain_cycle
assert_eq wait "$CYCLE_ACTION" "chain: pred done but lead still working -> wait"
assert_eq "" "$(cat "$CH/launched" 2>/dev/null)" "chain: no launch while pred lead is working"
assert_eq "" "$(git -C "$CH/repo" branch --list build/b-2-second)" "chain: no branch while waiting"

# worktree setup of a chained build: runs right after the watcher's worktree add, from the branch's CLAUDE.md
set_pred_setup() { # <command>: build/b-1-first gets a CLAUDE.md declaring it
  local home; home="$(git -C "$CH/repo" symbolic-ref --short HEAD)"
  git -C "$CH/repo" checkout -q -B tmp-setup "$home"
  printf '## Worktree setup\n- setup: %s\n' "$1" > "$CH/repo/CLAUDE.md"
  git -C "$CH/repo" add CLAUDE.md
  git -C "$CH/repo" -c user.email=t@t -c user.name=t commit -q -m setup
  git -C "$CH/repo" branch -f build/b-1-first tmp-setup
  git -C "$CH/repo" checkout -q "$home"
  git -C "$CH/repo" branch -D tmp-setup >/dev/null
}
make_chain "landed | Now: all green"
set_pred_setup 'echo "$HARLO_WORKTREE" > setup-ran.txt'
STUB_PRED=gone chain_cycle
assert_eq 1 "$(launched)" "chain setup ok: launch.sh ran"
assert_eq "$CH/wt" "$(cat "$CH/wt/setup-ran.txt" 2>/dev/null)" "chain setup ok: command ran in the new worktree with HARLO_WORKTREE"
[ -f "$CH/d/b-2-second/setup.log" ] && ok "chain setup ok: log in the task folder" || bad "chain setup ok: log in the task folder"
make_chain "landed | Now: all green"
set_pred_setup 'echo broken-here; exit 4'
STUB_PRED=gone chain_cycle
assert_eq "" "$(launched)" "chain setup failed: no launch"
assert_has "paused | Now: can't launch: worktree setup failed | Next: fix the repo's setup, then retry" "$(nxt_status)" "chain setup failed: Status like the intake's can't-launch stop"
assert_has "broken-here" "$(cat "$CH/d/b-2-second/setup.log" 2>/dev/null)" "chain setup failed: output in the task folder's setup.log"
assert_has "b-2-second" "$(cat "$CH/sent" 2>/dev/null)" "chain setup failed: the user is pinged"
# dropped while its setup ran: neither paused nor launched, and cleaned up
drop_it="bash '$PWD/task-field.sh' set-line '$CH/d/b-2-second/task.md' Status 'Status: done | Now: stopped, dropped | Next: - | Blocked on: - | Updated: x'"
for rc in 4 0; do
  make_chain "landed | Now: all green"
  set_pred_setup "$drop_it; exit $rc"
  STUB_PRED=gone chain_cycle
  assert_eq "" "$(launched)" "chain dropped during setup (exit $rc): no launch"
  assert_has "done | Now: stopped, dropped" "$(nxt_status)" "chain dropped during setup (exit $rc): the Status stays"
  assert_eq "" "$(cat "$CH/sent" 2>/dev/null)" "chain dropped during setup (exit $rc): no ping"
  assert_eq gone "$([ -d "$CH/wt" ] || echo gone)" "chain dropped during setup (exit $rc): cleaned up"
done
git -C "$CH/repo" branch -f build/b-1-first "$(git -C "$CH/repo" rev-list --max-parents=0 HEAD)"   # back to the init commit

# a cancelled task is cleaned up
make_chain "done | Now: cancelled, b-0 stopped, never launched"
mkdir -p "$CH/d/b-2-second/tmp"; : > "$CH/d/b-2-second/cleanup.list"; echo x > "$CH/d/b-2-second/tmp/note"
chain_cycle
assert_eq chain-cancel "$CYCLE_ACTION" "cancelled chain: chain-cancel"
assert_eq gone "$([ -e "$CH/d/b-2-second/tmp" ] || echo gone)" "cancelled chain: the cleanup removed tmp/"

make_chain "done | Now: all green"
STUB_PRED=gone chain_cycle
assert_eq start-next "$CYCLE_ACTION" "chain: pred done, lead gone -> start-next"
assert_eq yes "$(git -C "$CH/repo" merge-base --is-ancestor build/b-1-first build/b-2-second && echo yes)" "chain: build/<next> is based on build/<pred>"
assert_eq yes "$([ -d "$CH/wt" ] && echo yes)" "chain: worktree made at Worktree:"
assert_eq "t-b-2-second" "$(task_field "$CH/d/b-2-second/task.md" Lead)" "chain: Lead: written into the Type: line"
assert_eq "build" "$(task_field "$CH/d/b-2-second/task.md" Type)" "chain: Type: line otherwise intact"
assert_eq "mine" "$(task_field "$CH/d/b-2-second/task.md" Ping-session)" "chain: Ping-session: intact after the Lead: write"
assert_eq "plan" "$(status_word "$(nxt_status)")" "chain: Status is plan"
assert_has "Now: chain start after b-1-first" "$(nxt_status)" "chain: Status Now names the predecessor"
assert_eq 1 "$(launched)" "chain: launch.sh ran once"
chain_cycle
assert_eq 1 "$(launched)" "chain: next pass does not launch again (Status is plan, Lead set)"

# the Status and Lead: writes go through task-field.sh: a held lock blocks them, a finished write leaves no tmp or lock
make_chain "done | Now: all green"
mkdir "$CH/d/b-2-second/task.md.lock"; echo "$$" > "$CH/d/b-2-second/task.md.lock/pid"   # held by a live pid
before_lock="$(cksum < "$CH/d/b-2-second/task.md")"
TASK_FIELD_WAIT_SEC=0 STUB_PRED=gone chain_cycle
assert_eq "$before_lock" "$(cksum < "$CH/d/b-2-second/task.md")" "chain: a held task.md lock stops the Lead: and Status writes"
assert_eq "" "$(launched)" "chain: no launch when task.md could not be written"
rm -f "$CH/d/b-2-second/task.md.lock/pid"; rmdir "$CH/d/b-2-second/task.md.lock"
make_chain "done | Now: all green"
STUB_PRED=gone chain_cycle
assert_eq "" "$(ls -A "$CH/d/b-2-second" | grep -E 'task\.md\.(tmp|lock)')" "chain: no task.md tmp or lock left after the writes"

# research: no worktree
make_chain "done | Now: all green" research
STUB_PRED=gone chain_cycle
assert_eq "" "$([ -d "$CH/wt" ] && echo yes)" "chain: research task gets no worktree"
assert_eq 1 "$(launched)" "chain: research task launched"

# a task chained onto an already landed build whose branch the sweep deleted starts from local main
git -C "$CH/repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "first, landed"
git -C "$CH/repo" branch -q -D build/b-1-first
make_chain "landed | Now: landed on main, not pushed"
STUB_PRED=gone chain_cycle
assert_eq start-next "$CYCLE_ACTION" "chain: pred landed, branch gone -> start-next"
assert_eq "$(git -C "$CH/repo" rev-parse main)" "$(git -C "$CH/repo" rev-parse -q --verify build/b-2-second)" "chain: branch gone -> the worktree starts from local main"
assert_eq 1 "$(launched)" "chain: branch gone -> launched"
make_chain "done | Now: all green"
STUB_PRED=gone chain_cycle
assert_eq paused "$(status_word "$(nxt_status)")" "chain: branch of a pred that is not landed is missing -> still a failed start"
git -C "$CH/repo" branch build/b-1-first

# a build predecessor in another repo orders the task but does not decide its worktree's base
full_cycle() {   # as the watcher's own classify call
  read_task "$CH/d/b-2-second"
  CYCLE_ACTION="$(classify status="$T_STATUS" lead="$T_LEAD" root="$T_PRED_ROOT" ${T_PRED_ARGS[@]+"${T_PRED_ARGS[@]}"})"
  act "$CYCLE_ACTION" >/dev/null 2>&1
}
pred_repo() { echo "Repo: $2 | Worktree: /w | After: -" >> "$CH/d/$1/task.md"; }   # Args: <pred id> <repo>
git init -q --bare -b main "$CH/origin.git"
git -C "$CH/repo" remote add origin "$CH/origin.git"; git -C "$CH/repo" push -q origin main
git clone -q "$CH/origin.git" "$CH/upstream" 2>/dev/null
git -C "$CH/upstream" -c user.email=t@t -c user.name=t commit -q --allow-empty -m upstream; git -C "$CH/upstream" push -q origin main
upstream="$(git -C "$CH/upstream" rev-parse HEAD)"
make_chain "done | Now: all green"; pred_repo b-1-first "$CH/other"
STUB_PRED=gone full_cycle
assert_eq start-next "$CYCLE_ACTION" "cross-repo: a done predecessor is enough"
assert_eq "$upstream" "$(git -C "$CH/repo" rev-parse -q --verify build/b-2-second)" "cross-repo only: starts from origin/main, fetched first"
assert_eq 1 "$(launched)" "cross-repo only: launched"
make_chain "implement | Now: x"; pred_repo b-1-first "$CH/other"
STUB_PRED=gone full_cycle
assert_eq wait "$CYCLE_ACTION" "cross-repo: the task still waits for it"
# one in the same repo (written with a trailing slash) plus one in another: the branch stacks on the same-repo one
make_chain "done | Now: all green"; pred_repo b-1-first "$CH/repo/"
mkdir -p "$CH/d/b-0-other"
printf '# b-0-other\n\nStatus: done | Now: x\nType: build | Iteration: 0/8 | Lead: t-b-0-other | Ping: t5\n' > "$CH/d/b-0-other/task.md"
pred_repo b-0-other "$CH/other"
sed -i.bak 's/After: b-1-first$/After: b-0-other, b-1-first/' "$CH/d/b-2-second/task.md"
STUB_PRED=gone full_cycle
assert_eq "start-next " "$CYCLE_ACTION $T_LANDWAIT" "same-repo plus cross-repo: no fan-in, no land wait"
assert_eq "$(git -C "$CH/repo" rev-parse build/b-1-first)" "$(git -C "$CH/repo" rev-parse -q --verify build/b-2-second)" "same-repo plus cross-repo: based on build/<same-repo pred>"
git -C "$CH/repo" remote remove origin
assert_eq ready "$(pred_verdict "yes|done|no|foreign|x" yes)" "cross-repo: done is enough inside a fan-in too"

# failure: worktree add fails (branch already exists) -> paused + ping, no launch
make_chain "done | Now: all green"
git -C "$CH/repo" branch build/b-2-second
STUB_PRED=gone chain_cycle
assert_eq paused "$(status_word "$(nxt_status)")" "chain failure: worktree add fails -> Status paused"
assert_has "chain start failed" "$(nxt_status)" "chain failure: Now says chain start failed"
assert_eq "" "$(cat "$CH/launched" 2>/dev/null)" "chain failure: launch.sh not run"
assert_has "mine send t5 chain start failed" "$(cat "$CH/sent")" "chain failure: the user is pinged"
chain_cycle
assert_eq skip "$CYCLE_ACTION" "chain failure: paused task is skipped, no loop"

# failure: launch.sh missing, and launch.sh exits non-zero
make_chain "done | Now: all green"; rm "$CH/d/b-2-second/launch.sh"
STUB_PRED=gone chain_cycle
assert_eq paused "$(status_word "$(nxt_status)")" "chain failure: missing launch.sh -> paused"
assert_has "launch.sh" "$(nxt_status)" "chain failure: Now names launch.sh"
make_chain "done | Now: all green"; printf '#!/bin/bash\nexit 3\n' > "$CH/d/b-2-second/launch.sh"
STUB_PRED=gone chain_cycle
assert_eq paused "$(status_word "$(nxt_status)")" "chain failure: launch.sh exit != 0 -> paused"
assert_has "mine send t5" "$(cat "$CH/sent")" "chain failure: launch failure pings"

# cancel: pred stopped, pred never launched, pred missing
make_chain "done | Now: stopped"
STUB_PRED=gone chain_cycle
assert_eq chain-cancel "$CYCLE_ACTION" "chain cancel: pred stopped"
assert_eq done "$(status_word "$(nxt_status)")" "chain cancel: Status done"
assert_has "cancelled, b-1-first stopped, never launched" "$(nxt_status)" "chain cancel: Now names the predecessor and why"
assert_eq 1 "$(wc -l < "$CH/sent" | tr -d ' ')" "chain cancel: pinged once"
chain_cycle
assert_eq skip "$CYCLE_ACTION" "chain cancel: done task is skipped, no second ping"
make_chain "done | Now: cancelled, b-0 stopped, never launched"
STUB_PRED=gone chain_cycle
assert_has "cancelled, b-1-first never launched, never launched" "$(nxt_status)" "chain cancel: pred never launched"
make_chain "done | Now: x"; rm "$CH/d/b-1-first/task.md"
STUB_PRED=gone chain_cycle
assert_has "cancelled, b-1-first missing, never launched" "$(nxt_status)" "chain cancel: pred task.md missing"
assert_eq 0 "$(git -C "$CH/repo" branch --list build/b-2-second | wc -l | tr -d ' ')" "chain cancel: no branch made"

# ---- chained task goal: intake.sh's goal for a chained build rebases onto build/<pred-id>
INTAKE="$PWD/intake.sh"; LEAD_MD="../../agents/lead.md"
BUILD_GOAL="$(cat goal-build.txt)"
CH_GOAL="$( (. "$INTAKE" && goal_text build '<id>' '<delegations folder>' '<pred-id>' '') )"
CH_STOP="$( (. "$INTAKE" && stop_point build '<id>' '<pred-id>' '') )"
assert_has "rebased onto local main" "$BUILD_GOAL" "build goal: rebases onto local main"
CH_NEW="rebased onto build/<pred-id>"
CH_WANT=${BUILD_GOAL//rebased onto local main/$CH_NEW}
assert_eq "$CH_WANT" "$CH_GOAL" "chained goal: nothing else changes"
assert_has "rebased onto build/<pred-id>" "$CH_GOAL" "chained goal: rebases onto build/<pred-id>"
assert_eq 0 "$(printf '%s' "$CH_GOAL" | grep -c 'current main\|origin/main')" "chained goal: no current main / origin/main"
assert_eq 1 "$([ "${#CH_GOAL}" -lt 4000 ] && echo 1 || echo 0)" "chained goal: under 4000 chars"
assert_has "rebased onto build/<pred-id> (nothing pushed)" "$CH_STOP" "chained stop point: names build/<pred-id>"
assert_has "rebase onto" "$(tr '\n' ' ' < "$LEAD_MD" | tr -s ' ')" "lead.md: has chained rebase sentence"
assert_has 'rebase onto `build/<pred-id>` instead' "$(tr '\n' ' ' < "$LEAD_MD" | tr -s ' ')" "lead.md: chained rebase names build/<pred-id>"

# ---- chained launch.sh: the setup runs in the worktree, not in the watcher's cwd (start_next runs `bash launch.sh` from its own cwd)
# the launch.sh intake.sh writes for a queued build with a repo setup
LS_D="$CH/ls-delegations"; mkdir -p "$LS_D/b-0101-pred" "$CH/ls-repo"
printf '# b-0101-pred p\n\nStatus: plan | Now: x\nType: build | Lead: t-b-0101-pred\nRepo: %s | Worktree: x\n' "$CH/ls-repo" > "$LS_D/b-0101-pred/task.md"
printf '# t\n## Goal (the user'"'"'s words)\ng\n## Done when\nd\n## Done means\n| Done means | Proves | Check |\n|---|---|---|\n| w | a | `true` |\n' \
  | DELEGATIONS_DIR="$LS_D" HARLO_PING=board WATCHER_POLL_SEC=0.01 bash "$INTAKE" new b-0101-ls --type build --repo "$CH/ls-repo" --after b-0101-pred --setup 'repo setup "$x"' >/dev/null
LS_TPL="$(cat "$LS_D/b-0101-ls/launch.sh" 2>/dev/null)"
DELEG_EXPR='${DELEGATIONS_DIR:-$HOME/.harlo/delegations}'
LS_WT="$CH/ls-worktree"; LS_REC="$CH/ls-setup-pwd"; mkdir -p "$LS_WT" "$CH/ls-elsewhere"
LS_CD="$(printf '%s\n' "$LS_TPL" | sed -n '1p')"
LS_SETUP="$(printf '%s\n' "$LS_TPL" | sed -n '2p')"
LS_PIN="$(printf '%s\n' "$LS_TPL" | sed -n '3p')"
LS_LAUNCH="$(printf '%s\n' "$LS_TPL" | sed -n '4p')"
assert_has 'cd "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-0101-ls/worktree" || exit 1' "$LS_CD" "launch.sh: first line cds into the worktree"
assert_eq 'repo setup "$x"' "$LS_SETUP" "launch.sh: second line is the repo setup"
assert_has 'pin.sh' "$LS_PIN" "launch.sh: third line pins the harness"
assert_has '|| exit 1' "$LS_PIN" "launch.sh: a pin failure stops the launch"
LS_LINE="$(DELEGATIONS_DIR="$LS_D" bash "$INTAKE" launch-line b-0101-ls build)"
assert_eq "${LS_LINE#HC_SESSION=*hc-session.sh*\" }" "${LS_LAUNCH#HC_SESSION=*hc-session.sh*\" }" "launch.sh: fourth line is the launch line"
assert_has '--name t-b-0101-ls ' "$LS_LAUNCH" "launch.sh: fourth line launches this task's lead"
assert_has '--cwd "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-0101-ls/worktree"' "$LS_LINE" "build launch line: still has --cwd <worktree>"
printf '%s\n' "${LS_CD%%#*}" | sed "s#\"$DELEG_EXPR/b-0101-ls/worktree\"#$LS_WT#" > "$CH/ls-launch.sh"
printf 'pwd -P > %s\ntrue\n' "$LS_REC" >> "$CH/ls-launch.sh"
( cd "$CH/ls-elsewhere" && bash "$CH/ls-launch.sh" )
assert_eq "$(cd "$LS_WT" && pwd -P)" "$(cat "$LS_REC" 2>/dev/null)" "launch.sh: setup ran in the worktree, started from another cwd"

# the pin runs before the launch line, and a failing pin stops the launch: the written pin line with a stub pin.sh
LS_HOME="$CH/ls-home"; mkdir -p "$LS_HOME/.claude/skills/delegate"
printf '#!/bin/bash\necho pin >> "%s/order"\n[ -z "${PIN_FAIL:-}" ]\n' "$CH" > "$LS_HOME/.claude/skills/delegate/pin.sh"
printf '%s\n' "${LS_PIN%%#*}" | sed "s#\"$DELEG_EXPR/b-0101-ls\"#\"$CH/ls-task\"#" > "$CH/ls-pin.sh"
printf 'echo launch >> "%s/order"\n' "$CH" >> "$CH/ls-pin.sh"
rm -f "$CH/order"; HOME="$LS_HOME" bash "$CH/ls-pin.sh"
assert_eq "pin launch" "$(tr '\n' ' ' < "$CH/order" | sed 's/ $//')" "launch.sh: the pin runs before the launch line"
rm -f "$CH/order"; PIN_FAIL=1 HOME="$LS_HOME" bash "$CH/ls-pin.sh"
assert_eq "pin" "$(tr '\n' ' ' < "$CH/order" | sed 's/ $//')" "launch.sh: a failing pin stops the launch"

git -C "$CH/repo" worktree prune
# ---- start_next over a task graph: After: as a real list, Inputs, base ref ----
GR="$CH/gr"
git init -q -b main "$GR"
git -C "$GR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$GR" branch build/b1 && git -C "$GR" checkout -q build/b1 \
  && git -C "$GR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m b1-work && git -C "$GR" checkout -q main
git -C "$GR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m main-work
# mk_task <id> <Status value> <type>
mk_task() {
  mkdir -p "$CH/d/$1"
  printf '# %s\n\nStatus: %s\nType: %s | Iteration: 0/8 | Lead: t-%s | Ping: t5 | Ping-session: mine\n' "$1" "$2" "$3" "$1" > "$CH/d/$1/task.md"
}
# mk_succ <After value> [type]: queued task s with the After list
mk_succ() {
  git -C "$GR" worktree remove --force "$CH/wt-s" 2>/dev/null; git -C "$GR" branch -D build/s >/dev/null 2>&1
  rm -rf "$CH/d/s" "$CH/wt-s" "$CH/launched"; mkdir -p "$CH/d/s"
  printf '# s\n\nStatus: queued | Now: waits | Next: start | Blocked on: - | Updated: 2026-01-01 00:00\nType: %s | Iteration: 0/8 | Lead:  | Ping: t5 | Ping-session: mine\nRepo: %s | Worktree: %s/wt-s | After: %s\n\n## Goal\nx\n' "${2:-build}" "$GR" "$CH" "$1" > "$CH/d/s/task.md"
  printf '#!/bin/bash\necho ran >> "%s/launched"\n' "$CH" > "$CH/d/s/launch.sh"
}
# one watcher pass over s with the facts read_task gathers (what check_cycle does)
graph_cycle() {
  read_task "$CH/d/s"
  CYCLE_ACTION="$(classify status="$T_STATUS" lead="$T_LEAD" term="$T_TERM" prog="$T_PROG" recent="$T_RECENT" \
    predexists="$T_PRED_EXISTS" predstatus="$T_PRED_STATUS" prednow="$T_PRED_NOW" predworking="$T_PRED_WORKING" root="$T_PRED_ROOT" \
    ${T_PRED_ARGS[@]+"${T_PRED_ARGS[@]}"})"
  act "$CYCLE_ACTION" >"$CH/act.out" 2>&1
}
head_of() { git -C "$GR" rev-parse "$1" 2>/dev/null; }
rm -rf "$CH/d"; mkdir -p "$CH/d"
mk_task r1 "done | Now: report written" research
mk_task b1 "done | Now: all green" build
mk_task b2 "landed | Now: all green" build
mk_task b3 "landed | Now: all green" build

# After: r1, b1 (a research and a build pred): reads both, based on build/b1, report in ## Inputs
mk_succ "r1, b1"
STUB_PRED=gone graph_cycle
assert_eq start-next "$CYCLE_ACTION" "graph: After: r1, b1 both done -> start-next"
assert_eq "$(head_of build/b1)" "$(head_of build/s)" "graph: research + one build pred -> worktree from build/b1"
assert_eq "" "$(git -C "$GR" branch --list build/r1)" "graph: no build/<research pred> branch used or made"
assert_eq 1 "$(launched_s)" "graph: launched"
assert_eq "- r1: $CH/d/r1/artifacts/report.md" "$(grep '^- r1:' "$CH/d/s/task.md")" "graph: research pred report path in ## Inputs"
assert_eq 1 "$(grep -c '^## Inputs' "$CH/d/s/task.md")" "graph: one ## Inputs section"
assert_eq "s" "$(head -n 1 "$CH/d/s/task.md" | cut -c3-)" "graph: task.md otherwise intact (H1)"
assert_eq "t-s" "$(task_field "$CH/d/s/task.md" Lead)" "graph: Lead: written"

# a line already in ## Inputs is not duplicated, an existing section gets the line appended
mk_succ "r1, b1"
printf '\n## Inputs\n- other: /x/report.md\n\n## Plan\nz\n' >> "$CH/d/s/task.md"
STUB_PRED=gone graph_cycle
assert_eq "- other: /x/report.md
- r1: $CH/d/r1/artifacts/report.md" "$(grep '^- ' "$CH/d/s/task.md")" "graph: Inputs line appended to the existing section"
assert_eq "## Plan" "$(grep '^## Plan' "$CH/d/s/task.md")" "graph: the section after ## Inputs is kept"
mk_succ "r1"
printf '\n## Inputs\n- r1: %s/d/r1/artifacts/report.md\n' "$CH" >> "$CH/d/s/task.md"
STUB_PRED=gone graph_cycle
assert_eq 1 "$(grep -c '^- r1:' "$CH/d/s/task.md")" "graph: an Inputs line already there is not duplicated"

# the report's place: artifacts/report.md, else the older report.md (neither: the cases above, the new place)
input_line() { printf '# s\n' > "$CH/inputs.md"; add_input "$CH/inputs.md" r1; grep '^- r1:' "$CH/inputs.md"; }
echo r > "$CH/d/r1/report.md"
assert_eq "- r1: $CH/d/r1/report.md" "$(input_line)" "graph: Inputs names the older report.md when that is where it is"
mkdir "$CH/d/r1/artifacts"; echo r > "$CH/d/r1/artifacts/report.md"
assert_eq "- r1: $CH/d/r1/artifacts/report.md" "$(input_line)" "graph: Inputs prefers artifacts/report.md"
rm "$CH/d/r1/report.md"
assert_eq "- r1: $CH/d/r1/artifacts/report.md" "$(input_line)" "graph: Inputs names artifacts/report.md"
rm -r "$CH/d/r1/artifacts"

# research pred only: no build pred -> worktree from main (no origin), report in Inputs
mk_succ "r1"
STUB_PRED=gone graph_cycle
assert_eq "$(head_of main)" "$(head_of build/s)" "graph: only a research pred -> worktree from main (no origin)"
assert_eq "- r1: $CH/d/r1/artifacts/report.md" "$(grep '^- r1:' "$CH/d/s/task.md")" "graph: only a research pred: report in Inputs"

# research successor: no worktree, Inputs still written
mk_succ "r1" research
STUB_PRED=gone graph_cycle
assert_eq "" "$([ -d "$CH/wt-s" ] && echo yes)" "graph: research successor gets no worktree"
assert_eq 1 "$(launched_s)" "graph: research successor launched"

# fan-in of two build preds: both landed -> local main
mk_succ "b2, b3"
STUB_PRED=gone graph_cycle
assert_eq start-next "$CYCLE_ACTION" "graph: After: b2, b3 both landed -> start-next"
assert_eq "$(head_of main)" "$(head_of build/s)" "graph: two build preds -> worktree from local main"

# fan-in, one only done: wait, nothing started
mk_task b3 "done | Now: all green" build
mk_succ "b2, b3"
STUB_PRED=gone graph_cycle
assert_eq land-wait "$CYCLE_ACTION" "graph: fan-in with a done, not landed pred -> land-wait"
assert_eq "" "$(launched_s)" "graph: fan-in wait: no launch"
assert_eq "" "$(git -C "$GR" branch --list build/s)" "graph: fan-in wait: no branch"
mk_task b3 "landed | Now: all green" build

# After: - (a root): from main with no origin
mk_succ "-"
STUB_PRED=gone graph_cycle
assert_eq start-next "$CYCLE_ACTION" "graph: After: - -> start-next"
assert_eq "$(head_of main)" "$(head_of build/s)" "graph: root -> worktree from main when there is no origin"
git -C "$GR" worktree remove --force "$CH/wt-s" 2>/dev/null

# root with an origin: from origin/main after launch-checks.sh main fetched it
git clone -q --bare "$GR" "$CH/origin.git"
git -C "$GR" remote add origin "$CH/origin.git"
git -C "$GR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "local-only"
git -C "$GR" worktree remove --force "$CH/wt-s" 2>/dev/null; git -C "$GR" branch -D build/s >/dev/null 2>&1
mk_succ "-"
STUB_PRED=gone graph_cycle
assert_eq "$(git -C "$GR" rev-parse origin/main)" "$(head_of build/s)" "graph: root with an origin -> worktree from origin/main"
git -C "$GR" worktree remove --force "$CH/wt-s" 2>/dev/null

PATH="$OLD_PATH"; DELEGATIONS_DIR="$OLD_DELEGATIONS_DIR"
rm -rf "$CH"

# ---- every check cycle sweeps done leads (close-done-leads.sh, stubbed) -----------------
# Board-started tasks run /delegate headless, so his UserPromptSubmit hook never fires for them.
SW="$(mktemp -d)" || exit 1
mkdir -p "$SW/d"
cat > "$SW/close.sh" <<STUB
#!/bin/bash
echo "sweep \$* stdin-bytes=\$(cat | wc -c | tr -d ' ')" >> "$SW/calls"
echo "stdout noise"
echo "stderr noise" >&2
exit "\${SWEEP_EXIT:-0}"
STUB
OLD_DD="$DELEGATIONS_DIR"; OLD_CDL="${CLOSE_DONE_LEADS_SH:-}"
DELEGATIONS_DIR="$SW/d"; CLOSE_DONE_LEADS_SH="$SW/close.sh"
: > "$SW/calls"
check_cycle > "$SW/out" 2> "$SW/err"
assert_eq 1 "$(grep -c sweep "$SW/calls")" "a check cycle runs the done-leads sweep once"
assert_eq "sweep --sweep stdin-bytes=0" "$(cat "$SW/calls")" "the sweep is the script's --sweep mode, with an empty stdin (the real script is tested in test-close-done-leads.sh)"
assert_eq 0 "$ACTIVE" "an empty task folder: no active task"
assert_eq "" "$(cat "$SW/out")" "the sweep's stdout never reaches the watcher's log (errors go to stderr only)"
case "$(cat "$SW/err")" in *"stderr noise"*) ok "the sweep's stderr passes through to stderr" ;; *) bad "the sweep's stderr passes through to stderr" ;; esac
case "$(cat "$SW/err")" in *"stdout noise"*) ok "the sweep's stdout is sent to stderr" ;; *) bad "the sweep's stdout is sent to stderr" ;; esac
check_cycle > /dev/null 2>&1
assert_eq 2 "$(grep -c sweep "$SW/calls")" "each cycle sweeps again"
SWEEP_EXIT=7 check_cycle > /dev/null 2>&1
assert_eq "0" "$?" "a failing sweep never stops the cycle"
assert_eq 3 "$(grep -c sweep "$SW/calls")" "the failing sweep still ran"
CLOSE_DONE_LEADS_SH="$SW/missing.sh"
check_cycle > /dev/null 2>&1
assert_eq "0" "$?" "a missing sweep script never stops the cycle"
mkdir -p "$SW/d/b-1-x" "$SW/bin"
printf '#!/bin/bash\necho {}\n' > "$SW/bin/hc"; chmod +x "$SW/bin/hc"   # read_task asks hc about the lead: a stub, never the real sessions
OLD_SW_PATH="$PATH"; PATH="$SW/bin:$PATH"
printf '# b-1-x t\n\nStatus: done | Now: x | Next: - | Blocked on: - | Updated: 2026-12-01 10:00\nType: build | Lead: t-b-1-x\n' > "$SW/d/b-1-x/task.md"
CLOSE_DONE_LEADS_SH="$SW/close.sh"; : > "$SW/calls"
check_cycle > /dev/null 2>&1
assert_eq 1 "$(grep -c sweep "$SW/calls")" "the sweep also runs in the cycle that finds the last task done (before the watcher exits)"
assert_eq 0 "$ACTIVE" "all tasks done: not active, the watcher may exit"
PATH="$OLD_SW_PATH"

DELEGATIONS_DIR="$OLD_DD"; CLOSE_DONE_LEADS_SH="$OLD_CDL"
rm -rf "$SW"

# ---- the intake dispatch: every DISPATCH_EVERY_SEC, beside the CHECK_EVERY_MIN checks --------
ID="$(mktemp -d)" || exit 1
mkdir -p "$ID/bin" "$ID/q" "$ID/d"
cat > "$ID/dispatch.sh" <<STUB
#!/bin/bash
echo "dispatch" >> "$ID/calls"
echo "dispatch stdout noise"
exit "\${DISPATCH_EXIT:-0}"
STUB
cat > "$ID/bin/hc" <<STUB
#!/bin/bash
echo "\$HC_SESSION \$*" >> "$ID/hc.log"
if [ "\$1" = ls ]; then
  case "\$*" in
    *--all*) cat "$ID/all.json" 2>/dev/null || echo '{"terminals":[]}' ;;
    *) cat "$ID/live.json" 2>/dev/null || echo '{"terminals":[]}' ;;
  esac
fi
exit 0
STUB
chmod +x "$ID/bin/hc"
OLD_ENV_DD="$DELEGATIONS_DIR"; OLD_ENV_INTAKE="$INTAKE_DIR"; OLD_ENV_DISPATCH="${DISPATCH_SH:-}"; OLD_ENV_PATH="$PATH"
DELEGATIONS_DIR="$ID/d"; INTAKE_DIR="$ID/q"; DISPATCH_SH="$ID/dispatch.sh"; PATH="$ID/bin:$PATH"

assert_eq 15 "$(bash -c '. ./delegation-watch.sh; echo "$DISPATCH_EVERY_SEC"')" "DISPATCH_EVERY_SEC defaults to 15"
assert_eq "$PWD/dispatch.sh" "$(bash -c 'unset DISPATCH_SH; . ./delegation-watch.sh; cd "$(dirname "$DISPATCH_SH")" && echo "$PWD/$(basename "$DISPATCH_SH")"')" "DISPATCH_SH defaults to the dispatch.sh next to the watcher"

# check_due: the other checks stay on CHECK_EVERY_MIN
CHECK_EVERY_MIN=5
check_due 1000 1299; assert_eq 1 "$?" "check_due: 299 s after the last check is not due"
check_due 1000 1300; assert_eq 0 "$?" "check_due: 300 s (CHECK_EVERY_MIN) after the last check is due"

# run_dispatch: one call to dispatch.sh, output to stderr, never stops the loop
: > "$ID/calls"
run_dispatch > "$ID/out" 2> "$ID/err"
assert_eq 1 "$(grep -c dispatch "$ID/calls")" "run_dispatch runs dispatch.sh once"
assert_eq "" "$(cat "$ID/out")" "run_dispatch keeps stdout clean"
DISPATCH_EXIT=1 run_dispatch > /dev/null 2>&1
assert_eq 0 "$?" "a failing dispatch never stops the loop"
DISPATCH_SH="$ID/missing.sh" run_dispatch > /dev/null 2>&1
assert_eq 0 "$?" "a missing dispatch script never stops the loop"

# intake_busy: a pending Request, or a live intake, keeps the watcher alive
rm -f "$ID/live.json"
intake_busy; assert_eq 1 "$?" "no Request, no intake: not busy"
echo '{"terminals":[{"name":"intake-b-1213-x","address":"t4","state":"live"}]}' > "$ID/live.json"
intake_busy; assert_eq 0 "$?" "a live intake: busy"
echo '{"terminals":[{"name":"intake-b-1213-x","address":"t4","state":"finished","exit_code":0}]}' > "$ID/live.json"
intake_busy; assert_eq 1 "$?" "a finished intake is not busy"
rm -f "$ID/live.json"
printf 'Source: cli\n\nhello\n' > "$ID/q/20261213-100000-1.md"
intake_busy; assert_eq 0 "$?" "a pending Request: busy"
mkdir -p "$ID/q/sent"; rm "$ID/q/20261213-100000-1.md"; printf 'x' > "$ID/q/sent/20261213-100000-1.md"
intake_busy; assert_eq 1 "$?" "a dispatched Request (in sent/) is not pending"

# the loop itself: dispatch every tick, the checks on their own cadence, no idle exit while busy
run_main() {  # args: <dispatches to wait for>; env: DISPATCH_EVERY_SEC, CHECK_EVERY_MIN; prints main's exit status or "alive"
  # Waits until main has dispatched that many times (it did not leave by then) or has exited, for 10 s at most.
  : > "$ID/calls"
  # own process group (perl setpgrp; no setsid on macOS): killing the group takes main's children too
  ( exec perl -e 'setpgrp(0,0); exec "bash", "-c", ". ./delegation-watch.sh; main"' < /dev/null > "$ID/main.out" 2>&1 ) &
  local pid=$! i
  for i in $(seq 1 100); do
    sleep 0.1
    kill -0 "$pid" 2>/dev/null || break
    [ "$(grep -c dispatch "$ID/calls")" -ge "$1" ] && break
  done
  if kill -0 "$pid" 2>/dev/null; then kill -TERM -- "-$pid" 2>/dev/null; sleep 0.2; kill -KILL -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null; echo alive
  else wait "$pid"; echo "exit $?"; fi
}
export DELEGATIONS_DIR INTAKE_DIR DISPATCH_SH PATH WATCH_DIR="$ID/watch"
rm -f "$ID/q/sent"/*; rm -f "$ID/live.json"
out="$(DISPATCH_EVERY_SEC=0.1 CHECK_EVERY_MIN=5 run_main 2)"
assert_eq alive "$out" "with the checks 5 min apart the watcher keeps looping (no idle exit between checks)"
n="$(grep -c dispatch "$ID/calls")"
[ "$n" -ge 2 ] && ok "the loop dispatches every DISPATCH_EVERY_SEC (got $n calls)" || bad "the loop dispatches every DISPATCH_EVERY_SEC (got $n calls)"

printf 'Source: cli\n\nhello\n' > "$ID/q/20261213-100000-1.md"
out="$(DISPATCH_EVERY_SEC=0.1 CHECK_EVERY_MIN=0 run_main 2)"
assert_eq alive "$out" "no task active but a Request pending: the watcher does not exit"
rm -f "$ID/q/20261213-100000-1.md"
out="$(DISPATCH_EVERY_SEC=0.1 CHECK_EVERY_MIN=0 run_main 1000)"
assert_eq "exit 0" "$out" "no task, no Request, no live intake: the watcher exits"

# ---- reload: the watcher picks up its own changed code -----------------------------------------
assert_eq none "$(reload_step a a a)" "reload_step: unchanged code -> none"
assert_eq wait "$(reload_step a b a)" "reload_step: a change seen for the first time -> wait"
assert_eq wait "$(reload_step a c b)" "reload_step: still changing -> wait"
assert_eq load "$(reload_step a b b)" "reload_step: the same change twice -> load"

# every file the watcher sources, also through another one, is in WATCH_CODE
sourced=""; todo=delegation-watch.sh
while [ -n "$todo" ]; do
  f="${todo%% *}"; todo="${todo#"$f"}"; todo="${todo# }"
  case " $sourced " in *" $f "*) continue ;; esac
  sourced="$sourced $f"
  todo="$todo $(sed -nE 's,^[[:space:]]*(\.|source) .*/([a-z-]+\.sh)".*,\2,p' "$f" | tr '\n' ' ')"; todo="${todo# }"
done
assert_eq "$(printf '%s\n' $sourced | sort | tr '\n' ' ')" "$(printf '%s\n' $WATCH_CODE | sort | tr '\n' ' ')" "WATCH_CODE names every sourced file"

# an emptied sourced file, or one cut before its last function, fails the load
RT="$ID/trial"; mkdir "$RT"
for f in $WATCH_CODE; do
  [ "$f" != delegation-watch.sh ] || continue
  cp ./*.sh "$RT/"; : > "$RT/$f"
  assert_eq 1 "$(bash -c '. "$1"' x "$RT/delegation-watch.sh" >/dev/null 2>&1; echo $?)" "an emptied $f fails the load"
  cut="$(grep -nE '^[a-z_]+\(\)' "$f" | grep -v ':main()' | tail -n 1 | cut -d: -f1)"
  head -n "$((cut - 1))" "$f" > "$RT/$f"
  assert_eq "0 1" "$(bash -n "$RT/$f"; echo $?) $(bash -c '. "$1"' x "$RT/delegation-watch.sh" >/dev/null 2>&1; echo $?)" "$f cut before its last function parses, but fails the load"
done

# a real watcher on a scratch copy of the code; a live intake keeps it from leaving
RL="$ID/code"; mkdir "$RL"; cp ./*.sh "$RL/"
echo '{"terminals":[{"name":"intake-b-1213-x","address":"t4","state":"live"}]}' > "$ID/live.json"
# waits up to 15 s for <count> lines with <text> in the watcher's output; prints the count found
rl_wait() {
  local i n=0
  for i in $(seq 1 150); do
    n="$(grep -c -- "$1" "$ID/rl.out")"; [ "$n" -lt "$2" ] || break
    sleep 0.1
  done
  echo "$n"
}
# waits until the watcher dispatched <n> more times, 15 s at most; prints yes or no
rl_ticks() {
  local i from; from="$(grep -c dispatch "$ID/calls")"
  for i in $(seq 1 150); do
    [ "$(grep -c dispatch "$ID/calls")" -lt $((from + $1)) ] || { echo yes; return; }
    sleep 0.1
  done
  echo no
}
: > "$ID/calls"
DISPATCH_EVERY_SEC=0.1 CHECK_EVERY_MIN=5 bash "$RL/delegation-watch.sh" < /dev/null > "$ID/rl.out" 2>&1 &
rl_pid=$!
rl_ticks 3 >/dev/null
assert_eq 0 "$(grep -c reloading "$ID/rl.out")" "reload: unchanged code does not reload"
n=0
for f in $WATCH_CODE; do
  n=$((n + 1))
  # a new top-level line in the file, before the main call of the main script
  { echo "[ \"\$0\" = reload-check ] || echo \"new code $n in \$\$\""; cat "$RL/$f"; } > "$RL/new" && mv "$RL/new" "$RL/$f"
  assert_eq "$n" "$(rl_wait reloading "$n")" "reload: a change in $f reloads"
  assert_eq yes "$([ "$(rl_wait "new code $n in $rl_pid" 1)" -ge 1 ] && echo yes || echo no)" "reload: the new $f runs, in the same process"
  rl_ticks 1 >/dev/null   # it has read all its files before the next edit
done
rl_ticks 3 >/dev/null
assert_eq "$n" "$(grep -c reloading "$ID/rl.out")" "reload: no further change, no further reload"

# broken code: old code goes on, said once per broken version; a fix reloads
cp "$RL/pr-watch.sh" "$ID/good.sh"
echo 'if [ 1 = ; then' >> "$RL/pr-watch.sh"
assert_eq 1 "$(rl_wait "does not load" 1)" "reload: a syntax error is reported"
assert_eq yes "$(rl_ticks 3)" "reload: the old code keeps dispatching"
assert_eq 1 "$(grep -c "does not load" "$ID/rl.out")" "reload: reported once"
{ cat "$ID/good.sh"; echo '# fixed'; } > "$RL/new" && mv "$RL/new" "$RL/pr-watch.sh"
assert_eq "$((n + 1))" "$(rl_wait reloading $((n + 1)))" "reload: the fixed code reloads"
rl_ticks 1 >/dev/null   # the reloaded watcher runs: it has read its files

# a broken main script never replaces the running one, and is loaded once it is whole again
rl_main="$(cat "$RL/delegation-watch.sh")"
rl_put() { cat > "$RL/new" && mv "$RL/new" "$RL/delegation-watch.sh"; }
: | rl_put
assert_eq 2 "$(rl_wait "does not load" 2)" "reload: an emptied main script is not loaded"
assert_eq yes "$(rl_ticks 2)" "reload: the watcher outlives an emptied main script"
printf '%s\n' "$rl_main" | sed '/^if \[ "${BASH_SOURCE\[0\]}" = "$0" \]; then$/,$d' | rl_put
assert_eq 3 "$(rl_wait "does not load" 3)" "reload: a main script cut off before its last block is not loaded"
assert_eq yes "$(rl_ticks 2)" "reload: the watcher outlives a cut-off main script"
printf '%s\n' "$rl_main" | rl_put   # whole again, the code that runs
: > "$RL/new" && mv "$RL/new" "$RL/handoff-gate.sh"
assert_eq 4 "$(rl_wait "does not load" 4)" "reload: an emptied sourced file is not loaded"
assert_eq yes "$(rl_ticks 2)" "reload: the watcher outlives an emptied sourced file"
cp ./handoff-gate.sh "$RL/new" && mv "$RL/new" "$RL/handoff-gate.sh"
# it sources a file that is not there yet: loaded once that file is added, with no other change
printf '%s\n' "$rl_main" | awk '/^# ---- main loop/ { print ". \"$WATCH_CODE_DIR/extra.sh\" || exit 1" } { print }' | rl_put
assert_eq 5 "$(rl_wait "does not load" 5)" "reload: a missing sourced file is reported"
assert_eq yes "$(rl_ticks 3)" "reload: the watcher goes on without it"
assert_eq 5 "$(grep -c "does not load" "$ID/rl.out")" "reload: the missing file is reported once"
echo ':' > "$RL/extra.sh"
assert_eq "$((n + 2))" "$(rl_wait reloading $((n + 2)))" "reload: adding the missing file reloads"
assert_eq yes "$(rl_ticks 1)" "reload: the watcher runs on after it"
kill "$rl_pid" 2>/dev/null; wait "$rl_pid" 2>/dev/null

# the time of the last check survives a reload: with it long past, the first tick runs the check and leaves (nothing is active)
rm -f "$ID/live.json"
DISPATCH_EVERY_SEC=0.1 CHECK_EVERY_MIN=5 bash ./delegation-watch.sh "$(($(date +%s) - 300))" < /dev/null > "$ID/rl.out" 2>&1 &
rl_pid=$!
assert_eq 1 "$(rl_wait "no active task, exiting" 1)" "reload: the next check stays on time"
kill "$rl_pid" 2>/dev/null; wait "$rl_pid" 2>/dev/null

# ---- the idle exit takes the intake lock (a request.sh may be publishing) -----------------------
. ./hc-session.sh
LK="$(mktemp -d)" || exit 1
OLD_LK_INTAKE="$INTAKE_DIR"; INTAKE_DIR="$LK/q"; mkdir -p "$INTAKE_DIR"
DISPATCH_SH="$ID/dispatch.sh"; PATH="$ID/bin:$PATH"
rm -f "$ID/live.json"
idle_exit_ok; assert_eq 0 "$?" "idle_exit_ok: nothing pending, no lock: the watcher may leave"
read -r kind pid < "$INTAKE_DIR/.lock/owner"
assert_eq "watcher $$" "$kind $pid" "the exiting watcher keeps the lock, owner = itself (a dead owner once it exits)"
rm -rf "$INTAKE_DIR/.lock"
printf 'Source: cli\n\nhi\n' > "$INTAKE_DIR/20261213-100000-1.md"
idle_exit_ok; assert_eq 1 "$?" "idle_exit_ok: a Request is pending: the watcher stays"
assert_eq "no" "$([ -e "$INTAKE_DIR/.lock" ] && echo yes || echo no)" "a watcher that stays releases the lock"
rm -f "$INTAKE_DIR"/*.md
echo '{"terminals":[{"name":"intake-b-1213-x","address":"t4","state":"live"}]}' > "$ID/live.json"
idle_exit_ok; assert_eq 1 "$?" "idle_exit_ok: an intake is live: the watcher stays"
assert_eq "no" "$([ -e "$INTAKE_DIR/.lock" ] && echo yes || echo no)" "a watcher that stays for a live intake releases the lock"
rm -f "$ID/live.json"
# a request.sh holding the lock: the watcher waits, then sees the Request published under it
mkdir -p "$INTAKE_DIR/.lock"; sleep 5 & holder=$!
echo "request $holder" > "$INTAKE_DIR/.lock/owner"
( sleep 0.3; printf 'Source: cli\n\npublished\n' > "$INTAKE_DIR/20261213-100001-1.md"; rm -rf "$INTAKE_DIR/.lock" ) &
idle_exit_ok; assert_eq 1 "$?" "idle_exit_ok waits for a publishing request.sh and then stays (the Request was published under its lock)"
kill "$holder" 2>/dev/null; wait 2>/dev/null
rm -f "$INTAKE_DIR"/*.md
INTAKE_DIR="$OLD_LK_INTAKE"; rm -rf "$LK"

# ---- finished intakes are removed by address; failed ones stay for the board ------------------
mkdir -p "$ID/d/b-1213-ok"; : > "$ID/d/b-1213-ok/task.md"   # the intake that made its task; intake-b-1213-notask made none
echo '{"terminals":[
 {"name":"intake-b-1213-ok","address":"t1","state":"finished","exit_code":0},
 {"name":"intake-b-1213-notask","address":"t6","state":"finished","exit_code":0},
 {"name":"intake-b-1213-bad","address":"t2","state":"finished","exit_code":3},
 {"name":"intake-b-1213-run","address":"t3","state":"live"},
 {"name":"intake-b-1213-killed","address":"t5","state":"finished"}]}' > "$ID/all.json"
: > "$ID/hc.log"
reap_intakes
assert_eq "scratch rm t1" "$(grep ' rm ' "$ID/hc.log" | sed 's/^[^ ]* /scratch /' | paste -sd'|' -)" "reap_intakes removes only the terminal that exited 0 and left a task.md, by address (one with no task is kept for the board)"
case "$(grep ' ls ' "$ID/hc.log" | head -1)" in *"ls --json --all --label role=intake") ok "it lists finished role=intake terminals" ;; *) bad "it lists finished role=intake terminals: $(grep ' ls ' "$ID/hc.log" | head -1)" ;; esac
case "$(grep ' rm ' "$ID/hc.log")" in *"intake-"*) bad "no removal by name" ;; *) ok "no removal by name" ;; esac
rm -f "$ID/all.json"
: > "$ID/hc.log"; reap_intakes; assert_eq 0 "$?" "reap_intakes with nothing finished does nothing"
assert_eq 0 "$(grep -c ' rm ' "$ID/hc.log")" "and removes nothing"

# ---- a task paused by its intake is not a dead or stalled lead --------------------------------
PZ="$(mktemp -d)" || exit 1
for now in "intake question" "can't launch: repo not trusted"; do
  id="b-1213-$(echo "$now" | tr -c 'a-z' '-' | cut -c1-8)"
  mkdir -p "$PZ/$id"
  printf '# %s t\n\nStatus: paused | Now: %s | Next: x | Blocked on: - | Updated: 2026-12-01 10:00\nType: build | Iteration: 0/8 | Lead: t-%s | Ping: board | Ping-session: leads\n' "$id" "$now" "$id" > "$PZ/$id/task.md"
done
OLD_PZ_DD="$DELEGATIONS_DIR"; OLD_PZ_WD="$WATCH_DIR"; DELEGATIONS_DIR="$PZ"; WATCH_DIR="$PZ/.watch"; mkdir -p "$WATCH_DIR"
: > "$ID/hc.log"; : > "$ID/pings"
ping() { echo "ping $*" >> "$ID/pings"; }   # the watcher's ping path, recorded instead of sent
check_cycle > /dev/null 2>&1
assert_eq 0 "$ACTIVE" "paused tasks (intake question, can't launch): not active, the watcher may leave"
assert_eq 0 "$(wc -l < "$ID/pings" | tr -d ' ')" "no dead or stalled ping for a task paused by its intake (there is no lead yet)"
assert_eq 0 "$(ls "$WATCH_DIR" | wc -l | tr -d ' ')" "and no dead/stalled bookkeeping is kept for them"
unset -f ping
assert_action skip "paused by an intake question -> skip, whatever the lead terminal says" $HEALTHY status=paused term=missing deadc=2 prog= recent=no
DELEGATIONS_DIR="$OLD_PZ_DD"; WATCH_DIR="$OLD_PZ_WD"; rm -rf "$PZ"

# ---- a paused task blocked by another task (Blocked by:, On unblock:) -------------------------
# blocker_state (pure): running | done | landed | stopped, from the predecessor facts read_pred gathers.
# B: a blocker mid-work; each case overrides the facts it is about.
B="predexists=yes predstatus=implement prednow=x predlead=t-b-1 predterm=live predtype=build"
assert_eq running "$(blocker_state $B)"                                   "blocker_state: implementing, lead live -> running"
assert_eq running "$(blocker_state $B predstatus=queued predlead= predterm=missing)" "blocker_state: queued (no lead yet) -> running"
assert_eq running "$(blocker_state $B predstatus=paused predterm=missing)" "blocker_state: paused -> running (not a dead lead)"
assert_eq "done" "$(blocker_state $B predstatus=pr predlead= predterm=missing)" "blocker_state: pr -> done (not merged yet)"
assert_eq running "$(blocker_state $B predstatus=launching predterm=missing)" "blocker_state: launching -> running"
assert_eq running "$(blocker_state $B predterm=missing)"                  "blocker_state: lead terminal gone, first check -> running"
assert_eq running "$(blocker_state $B predterm=missing deadc=1)"          "blocker_state: lead terminal gone, 1 dead check -> running"
assert_eq stopped "$(blocker_state $B predterm=missing deadc=2)"          "blocker_state: lead terminal gone, 2 dead checks -> stopped"
assert_eq stopped "$(blocker_state $B predterm=finished deadc=2)"         "blocker_state: lead terminal finished, 2 dead checks -> stopped"
assert_eq stopped "$(blocker_state predexists=no)"                        "blocker_state: no task.md -> stopped"
assert_eq done "$(blocker_state $B predstatus=done)"                      "blocker_state: done -> done"
assert_eq done "$(blocker_state $B predstatus=landing)"                   "blocker_state: landing -> done"
assert_eq done "$(blocker_state $B predstatus=done predterm=missing)"     "blocker_state: done, lead gone -> done (a finished lead is normal)"
assert_eq landed "$(blocker_state $B predstatus=landed predterm=missing)" "blocker_state: landed -> landed"
assert_eq landed "$(blocker_state $B predstatus=done predtype=research)"  "blocker_state: done research -> landed (research never lands)"
assert_eq stopped "$(blocker_state $B predstatus=done prednow=stopped)"   "blocker_state: done, Now stopped -> stopped"
assert_eq stopped "$(blocker_state $B predstatus=landed prednow='cancelled, b-0 stopped, never launched')" "blocker_state: never launched -> stopped"
assert_eq stopped "$(blocker_state $B predstatus=done predtype=research prednow=stopped)" "blocker_state: stopped research -> stopped"

# blocked_action (pure): resume | ask | none. Args: state mode leadlive acted
assert_eq resume "$(blocked_action landed resume yes no)"  "blocked_action: landed + resume + lead live -> resume"
assert_eq ask    "$(blocked_action landed resume no no)"   "blocked_action: landed + resume, lead not live -> ask"
assert_eq ask    "$(blocked_action landed ask yes no)"     "blocked_action: landed + ask -> ask"
assert_eq ask    "$(blocked_action landed '' yes no)"      "blocked_action: landed, no On unblock -> ask"
assert_eq ask    "$(blocked_action stopped resume yes no)" "blocked_action: stopped + resume -> ask, never resume"
assert_eq ask    "$(blocked_action stopped ask yes no)"    "blocked_action: stopped + ask -> ask"
assert_eq none   "$(blocked_action running resume yes no)" "blocked_action: running -> none"
assert_eq none   "$(blocked_action done resume yes no)"    "blocked_action: merely done -> none"
assert_eq none   "$(blocked_action landed resume yes yes)" "blocked_action: already acted -> none"
assert_eq none   "$(blocked_action stopped ask yes yes)"   "blocked_action: stopped, already acted -> none"

# the cycle: stub hc (get -> live when the name is in STUB_LIVE, calls logged) and a recording ping
BL="$(mktemp -d)" || exit 1
mkdir -p "$BL/d/b-1-fix" "$BL/d/b-2-wait" "$BL/bin" "$BL/w"
cat > "$BL/bin/hc" <<STUB
#!/bin/bash
echo "\$HC_SESSION \$*" >> "$BL/hc.log"
if [ "\$1" = get ]; then
  case " \$STUB_LIVE " in *" \$2 "*) echo '{"state":"live","status":{"state":"idle"}}' ;; *) echo '{"error":"not found"}' ;; esac
fi
STUB
chmod +x "$BL/bin/hc"
OLD_BL_PATH="$PATH"; OLD_BL_DD="$DELEGATIONS_DIR"; OLD_BL_WD="$WATCH_DIR"; OLD_BL_CDL="${CLOSE_DONE_LEADS_SH:-}"
PATH="$BL/bin:$PATH"; DELEGATIONS_DIR="$BL/d"; WATCH_DIR="$BL/w"; CLOSE_DONE_LEADS_SH="$BL/missing.sh"
ping() { echo "ping $*" >> "$BL/pings"; }
blocker_task() { # <Status line rest, e.g. "landed | Now: ok"> [Type]
  printf '# b-1-fix t\n\nStatus: %s | Next: - | Blocked on: - | Updated: 2026-12-01 10:00\nType: %s | Lead: t-b-1-fix | Ping: board | Ping-session: leads\n' "$1" "${2:-build}" > "$BL/d/b-1-fix/task.md"
}
waiter_task() { # <extra header fields, e.g. "| Blocked by: b-1-fix | On unblock: ask">
  printf '# b-2-wait t\n\nStatus: paused | Now: waiting on b-1-fix | Next: rebase and re-run checks | Blocked on: - | Updated: 2026-12-01 10:00\nType: build | Lead: t-b-2-wait | Ping: board | Ping-session: leads %s\n' "$1" > "$BL/d/b-2-wait/task.md"
}
bl_cycle() { : > "$BL/hc.log"; : > "$BL/pings"; STUB_LIVE="$1" check_cycle > /dev/null 2>&1; }
bl_sends() { grep -c ' send ' "$BL/hc.log"; }
bl_pings() { wc -l < "$BL/pings" | tr -d ' '; }

blocker_task "landed | Now: all green"
waiter_task '| Blocked by: b-1-fix | On unblock: resume "rebase onto main and re-run the checks"'
bl_cycle "t-b-2-wait"
assert_eq 1 "$(bl_sends)" "blocked: landed + resume + lead live -> one message sent to the lead"
assert_has "leads send t-b-2-wait rebase onto main and re-run the checks" "$(cat "$BL/hc.log")" "blocked: the message goes to the paused lead in the leads session, quotes stripped"
assert_eq 0 "$(bl_pings)" "blocked: resume sends no ping"
bl_cycle "t-b-2-wait"
assert_eq 0 "$(bl_sends)" "blocked: second cycle, same blocker state -> nothing more is sent"
assert_eq 0 "$ACTIVE" "blocked: acted on, paused: not active"

rm -f "$BL/w/"*
bl_cycle ""
assert_eq 0 "$(bl_sends)" "blocked: landed + resume, lead not live -> nothing sent"
assert_eq 1 "$(bl_pings)" "blocked: landed + resume, lead not live -> asks with a ping"
assert_has "b-1-fix" "$(cat "$BL/pings")" "blocked: the ping names the blocker"
assert_has "rebase and re-run checks" "$(cat "$BL/pings")" "blocked: the ping carries the task's Next"
bl_cycle ""
assert_eq 0 "$(bl_pings)" "blocked: the ask ping is sent once"

rm -f "$BL/w/"*
waiter_task '| Blocked by: b-1-fix | On unblock: ask'
bl_cycle "t-b-2-wait"
assert_eq 1 "$(bl_pings)" "blocked: landed + ask -> one ping"
assert_eq 0 "$(bl_sends)" "blocked: landed + ask -> nothing sent to the lead"

rm -f "$BL/w/"* "$BL/d/b-2-wait/timeline.log"
waiter_task $'\nBlocked by: b-1-fix\nOn unblock: ask'
bl_cycle ""; bl_cycle ""
assert_eq "status paused task b-1-fix, status paused user" "$(cut -f2-4 "$BL/d/b-2-wait/timeline.log" | tr '\t' ' ' | paste -sd, - | sed 's/,/, /g')" "blocked: after the ask ping the timeline says it waits for the user"

rm -f "$BL/w/"*
blocker_task "done | Now: stopped"
waiter_task '| Blocked by: b-1-fix | On unblock: resume "go"'
bl_cycle "t-b-2-wait"
assert_eq 1 "$(bl_pings)" "blocked: blocker stopped + resume -> ask ping"
assert_eq 0 "$(bl_sends)" "blocked: blocker stopped + resume -> never resume"
rm -f "$BL/w/"*; rm -rf "$BL/d/b-1-fix"
bl_cycle "t-b-2-wait"
assert_eq 1 "$(bl_pings)" "blocked: blocker task gone -> ask ping"
assert_eq 0 "$(bl_sends)" "blocked: blocker task gone -> nothing sent"

# a blocker at work whose lead terminal is not live: stopped only on the 2nd consecutive dead check
mkdir -p "$BL/d/b-1-fix"; rm -f "$BL/w/"*
blocker_task "implement | Now: working"
waiter_task '| Blocked by: b-1-fix | On unblock: resume "go"'
bl_cycle "t-b-2-wait"
assert_eq 0 "$(( $(bl_sends) + $(bl_pings) ))" "blocked: blocker lead not live, first check -> running, nothing"
bl_cycle "t-b-2-wait t-b-1-fix"
assert_eq 0 "$(( $(bl_sends) + $(bl_pings) ))" "blocked: blocker lead live again -> still nothing"
bl_cycle "t-b-2-wait"
assert_eq 0 "$(( $(bl_sends) + $(bl_pings) ))" "blocked: a live check resets the dead count -> one dead check is nothing"
bl_cycle "t-b-2-wait"
assert_eq 1 "$(grep -c "blocker stopped" "$BL/pings")" "blocked: 2 consecutive dead checks -> stopped, one ask ping"
assert_eq 0 "$(bl_sends)" "blocked: stopped blocker -> never resume"
bl_cycle "t-b-2-wait"
assert_eq 0 "$(grep -c "blocker stopped" "$BL/pings")" "blocked: the stopped ask is sent once"

rm -f "$BL/w/"*
blocker_task "implement | Now: working"
bl_cycle "t-b-2-wait t-b-1-fix"
assert_eq 0 "$(( $(bl_sends) + $(bl_pings) ))" "blocked: blocker running -> nothing"
assert_eq 1 "$ACTIVE" "blocked: blocker running -> the watcher stays alive"
blocker_task "done | Now: all green"
bl_cycle "t-b-2-wait"
assert_eq 0 "$(( $(bl_sends) + $(bl_pings) ))" "blocked: blocker merely done -> nothing"
assert_eq 1 "$ACTIVE" "blocked: blocker done, waiting to land -> the watcher stays alive"
blocker_task "landed | Now: all green"
bl_cycle "t-b-2-wait"
assert_eq 1 "$(bl_sends)" "blocked: the same blocker, running -> done -> landed, acts once on landing"
bl_cycle "t-b-2-wait"
assert_eq 0 "$(( $(bl_sends) + $(bl_pings) ))" "blocked: and not again"

# a new Blocked by: value acts afresh
mkdir -p "$BL/d/b-3-other"
printf '# b-3-other t\n\nStatus: landed | Now: ok | Next: - | Blocked on: - | Updated: 2026-12-01 10:00\nType: build | Lead: t-b-3-other | Ping: board | Ping-session: leads\n' > "$BL/d/b-3-other/task.md"
waiter_task '| Blocked by: b-3-other | On unblock: resume "go on"'
bl_cycle "t-b-2-wait"
assert_eq 1 "$(bl_sends)" "blocked: a new Blocked by: value acts afresh"
# resumed, the task leaves paused with the stale Blocked by:/On unblock: lines still in task.md, then
# pauses again for another reason: the record is kept, so nothing is sent or pinged a second time
printf '# b-2-wait t\n\nStatus: implement | Now: x | Next: y | Blocked on: - | Updated: 2026-12-01 10:00\nType: build | Lead: t-b-2-wait | Ping: board | Ping-session: leads | Blocked by: b-3-other | On unblock: resume "go on"\n' > "$BL/d/b-2-wait/task.md"
bl_cycle "t-b-2-wait"
waiter_task '| Blocked by: b-3-other | On unblock: resume "go on"'
bl_cycle "t-b-2-wait"
assert_eq 0 "$(( $(bl_sends) + $(bl_pings) ))" "blocked: left paused and paused again with the stale lines -> nothing acted twice"
# the lead deleted the lines (the record goes), then pauses on the same blocker again: acts afresh
printf '# b-2-wait t\n\nStatus: implement | Now: x | Next: y | Blocked on: - | Updated: 2026-12-01 10:00\nType: build | Lead: t-b-2-wait | Ping: board | Ping-session: leads\n' > "$BL/d/b-2-wait/task.md"
bl_cycle "t-b-2-wait"
waiter_task '| Blocked by: b-3-other | On unblock: resume "go on"'
bl_cycle "t-b-2-wait"
assert_eq 1 "$(bl_sends)" "blocked: Blocked by: line removed, then paused on the same blocker again -> acts afresh"

# a legacy paused task (no Ping-session:) has its lead in the default session
printf '# b-2-wait t\n\nStatus: paused | Now: w | Next: n | Blocked on: - | Updated: 2026-12-01 10:00\nType: build | Lead: t-b-2-wait | Ping: board | Blocked by: b-3-other | On unblock: resume "go on"\n' > "$BL/d/b-2-wait/task.md"
rm -f "$BL/w/"*
bl_cycle "t-b-2-wait"
assert_has "default send t-b-2-wait go on" "$(cat "$BL/hc.log")" "blocked: a legacy task's lead is messaged in the default session"

unset -f ping
PATH="$OLD_BL_PATH"; DELEGATIONS_DIR="$OLD_BL_DD"; WATCH_DIR="$OLD_BL_WD"; CLOSE_DONE_LEADS_SH="$OLD_BL_CDL"
rm -rf "$BL"


# ---- the lead cap (task-graph.md §4.4): pure decision, Created order, then a cycle over real task folders ----
assert_eq "start a
start b
wait c" "$(printf 'a\nb\nc\n' | cap_decide 1 3)" "cap: count 1, cap 3, 3 ready -> the 2 first start, the third waits"
assert_eq "wait a
wait b" "$(printf 'a\nb\n' | cap_decide 3 3)" "cap: count at the cap -> none start"
assert_eq "wait a" "$(printf 'a\n' | cap_decide 5 3)" "cap: count over the cap (leads started elsewhere) -> none start"
assert_eq "start a
start b
start c" "$(printf 'a\nb\nc\n' | cap_decide 0 5)" "cap: MAX_LEADS 5 lets all three start"
assert_eq "" "$(printf '' | cap_decide 0 3)" "cap: nothing ready -> no output"
assert_eq "o
m
n" "$(printf '2026-12-02 09:00\tm\n2026-12-01 10:00\to\n2026-12-02 09:00\tn\n' | ready_order)" "cap: ready_order sorts by Created, ties by id, prints ids"

CP="$(mktemp -d)" || exit 1
mkdir -p "$CP/d" "$CP/bin" "$CP/w"
# stub hc: `ls` lists the STUB_LEADS names as live role=lead terminals (an intake-started one included), calls logged
cat > "$CP/bin/hc" <<STUB
#!/bin/bash
echo "\$HC_SESSION \$*" >> "$CP/hc.log"
if [ "\$1" = ls ]; then
  printf '{"terminals":['
  case "\$*" in *role=intake*) [ -z "\$STUB_INTAKE" ] || printf '{"name":"intake-x","state":"live","labels":{"role":"intake"}}'; printf ']}\\n'; exit 0 ;; esac
  sep=""; for n in \$STUB_LEADS; do printf '%s{"name":"%s","state":"live","labels":{"role":"lead","started":"intake"}}' "\$sep" "\$n"; sep=","; done
  printf ']}\n'
fi
if [ "\$1" = get ]; then
  case " \$STUB_LEADS " in *" \$2 "*) echo '{"state":"live","status":{"state":"working"}}' ;; *) echo '{"error":"nf"}' ;; esac
fi
STUB
chmod +x "$CP/bin/hc"
OLD_CP_PATH="$PATH"; OLD_CP_DD="$DELEGATIONS_DIR"; OLD_CP_WD="$WATCH_DIR"; OLD_CP_CDL="${CLOSE_DONE_LEADS_SH:-}"
PATH="$CP/bin:$PATH"; DELEGATIONS_DIR="$CP/d"; WATCH_DIR="$CP/w"; CLOSE_DONE_LEADS_SH="$CP/missing.sh"
ping() { echo "ping $*" >> "$CP/pings"; }
# cp_task <id> <Created>: a queued research root task whose launch.sh records its start
cp_task() {
  mkdir -p "$CP/d/$1"
  printf '# %s\n\nStatus: queued | Now: waits | Next: start | Blocked on: - | Updated: 2026-01-01 00:00\nType: research | Iteration: 0/8 | Lead:  | Ping: t5 | Ping-session: leads | Created: %s\nRepo: - | After: -\n\n## Goal\nx\n' "$1" "$2" > "$CP/d/$1/task.md"
  printf '#!/bin/bash\necho %s >> "%s/launched"\n' "$1" "$CP" > "$CP/d/$1/launch.sh"
}
cp_task q-new "2026-12-03 09:00"; cp_task q-old "2026-12-01 09:00"; cp_task q-mid "2026-12-02 09:00"
rm -f "$CP/launched"
STUB_LEADS="t-x t-y" check_cycle >/dev/null 2>&1
assert_eq "q-old" "$(cat "$CP/launched" 2>/dev/null)" "cap cycle: 2 live leads, MAX_LEADS 3 -> only the oldest ready task starts"
assert_eq "waiting for a lead slot" "$(status_line < "$CP/d/q-mid/task.md" | sed -n 's/.*Now: \([^|]*\) |.*/\1/p')" "cap cycle: a ready task over the cap gets Now: waiting for a lead slot"
assert_eq queued "$(status_word "$(status_line < "$CP/d/q-new/task.md")")" "cap cycle: the waiting task stays queued"
assert_eq "" "$(task_field "$CP/d/q-new/task.md" Lead)" "cap cycle: the waiting task has no Lead"
cp "$CP/d/q-new/task.md" "$CP/before.md"
rm -f "$CP/launched"
STUB_LEADS="t-x t-y t-q-old" check_cycle >/dev/null 2>&1
assert_eq "" "$(cat "$CP/launched" 2>/dev/null)" "cap cycle: 3 live leads (one started by an intake) -> nothing starts"
assert_eq "$(cat "$CP/before.md")" "$(cat "$CP/d/q-new/task.md")" "cap cycle: the Status line is not rewritten when it already says waiting"
rm -f "$CP/launched"
MAX_LEADS=4 STUB_LEADS="t-x t-y t-q-old" check_cycle >/dev/null 2>&1
assert_eq "q-mid" "$(cat "$CP/launched" 2>/dev/null)" "cap cycle: MAX_LEADS=4 with 3 live -> one more starts, the older waiting one first"
assert_eq "t-q-mid" "$(task_field "$CP/d/q-mid/task.md" Lead)" "cap cycle: the started task has its Lead"
# a ready task with no launch.sh yet: held while an intake is live, failed as today without one
rm -rf "$CP/d"/*; rm -f "$CP/launched"
cp_task h-one "2026-12-01 09:00"; cp_task h-two "2026-12-02 09:00"; rm "$CP/d/h-one/launch.sh"
STUB_INTAKE=1 STUB_LEADS="t-x t-y" check_cycle >/dev/null 2>&1
assert_eq "waiting for its intake" "$(status_line < "$CP/d/h-one/task.md" | sed -n 's/.*Now: \([^|]*\) |.*/\1/p')" "hold: no launch.sh and a live intake -> Now: waiting for its intake"
assert_eq queued "$(status_word "$(status_line < "$CP/d/h-one/task.md")")" "hold: the held task stays queued"
assert_eq "h-two" "$(cat "$CP/launched" 2>/dev/null)" "hold: the held task takes no lead slot (the other one starts with 2 live leads)"
cp "$CP/d/h-one/task.md" "$CP/before.md"
STUB_INTAKE=1 check_cycle >/dev/null 2>&1
assert_eq "$(cat "$CP/before.md")" "$(cat "$CP/d/h-one/task.md")" "hold: the Status line is written once"
rm -f "$CP/launched"
printf '#!/bin/bash\necho h-one >> "%s/launched"\n' "$CP" > "$CP/d/h-one/launch.sh"
STUB_INTAKE=1 check_cycle >/dev/null 2>&1
assert_eq "h-one" "$(cat "$CP/launched" 2>/dev/null)" "hold: once launch.sh exists the task starts"
rm "$CP/d/h-one/launch.sh"
bash "$HERE/task-field.sh" set-line "$CP/d/h-one/task.md" Status "Status: queued | Now: waits | Next: start | Blocked on: - | Updated: 2026-01-01 00:00"; bash "$HERE/task-field.sh" set "$CP/d/h-one/task.md" Lead ""
check_cycle >/dev/null 2>&1
assert_eq paused "$(status_word "$(status_line < "$CP/d/h-one/task.md")")" "hold: no launch.sh and no live intake -> chain_failed pauses it"

# ---- land wait, cancel and hold (task-graph.md §4.5, §4.6) ----------------------------
# pure: classify returns land-wait when only landwait predecessors keep a fan-in queued
B=build
assert_action land-wait "fan-in: both build preds done, not landed -> land-wait" $QL pred="yes|done|no|$B|ok" pred="yes|done|no|$B|ok"
assert_action land-wait "fan-in: one landed, one landing -> land-wait" $QL pred="yes|landed|no|$B|ok" pred="yes|landing|no|$B|ok"
assert_action land-wait "fan-in: a ready research pred does not hide the land wait" $QL pred="yes|done|no|$B|ok" pred="yes|done|no|$B|ok" pred="yes|done|no|research|r"
assert_action start-next "fan-in: all build preds landed -> start-next" $QL pred="yes|landed|no|$B|ok" pred="yes|landed|no|$B|ok"
assert_action wait "fan-in: a pred still implementing beats land-wait" $QL pred="yes|done|no|$B|ok" pred="yes|implement|yes|$B|x"
assert_action chain-cancel "fan-in: a stopped pred beats land-wait" $QL pred="yes|done|no|$B|ok" pred="yes|done|no|$B|stopped by user"
assert_action start-next "single build pred done -> no land wait" $QL pred="yes|done|no|$B|ok"
# land_wait_decide: ping only when the set of not-yet-landed ids changes
assert_eq ping "$(land_wait_decide "" "a, b")" "land_wait_decide: no record -> ping"
assert_eq none "$(land_wait_decide "a, b" "a, b")" "land_wait_decide: same set -> none"
assert_eq ping "$(land_wait_decide "a, b" "b")" "land_wait_decide: set shrank -> ping"
# cancel_why
assert_eq stopped "$(cancel_why yes "stopped by user")" "cancel_why: stopped"
assert_eq "never launched" "$(cancel_why yes "x never launched")" "cancel_why: never launched"
assert_eq missing "$(cancel_why no "")" "cancel_why: missing"
assert_eq "never launched" "$(cancel_why yes "cancelled, a stopped, never launched")" "cancel_why: a cancelled pred -> never launched"
assert_action chain-cancel "a cancelled pred (done, Now cancelled...) cancels the successor" $QL pred="yes|done|no|$B|cancelled, a stopped, never launched"
assert_action wait "a paused pred holds the successor" $QL pred="yes|paused|no|$B|chain start failed: x"
assert_action wait "a pred paused on can't launch holds the successor" $QL pred="yes|paused|no|$B|can't launch: worktree setup failed"
assert_action start-next "done with a failed verdict counts as done" $QL pred="yes|done|no|$B|failed: 2 checks red"

# integration over real task folders
LW="$CP/lw"; mkdir -p "$LW"
OLD_LW_DD="$DELEGATIONS_DIR"; DELEGATIONS_DIR="$LW"; : > "$CP/pings"
g_task() { # <id> <status|Now> <type> <after> [created]
  mkdir -p "$LW/$1"
  printf '# %s\n\nStatus: %s | Next: x | Blocked on: - | Updated: 2026-01-01 00:00\nType: %s | Iteration: 0/8 | Lead:  | Ping: t5 | Ping-session: leads | Created: %s\nRepo: - | After: %s\n\n## Goal\nx\n' "$1" "$2" "$3" "${5:-2026-12-01 09:00}" "$4" > "$LW/$1/task.md"
  printf '#!/bin/bash\necho %s >> "%s/launched"\n' "$1" "$CP" > "$LW/$1/launch.sh"
}
g_set() { bash "$HERE/task-field.sh" set-line "$LW/$1/task.md" Status "Status: $2 | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"; }
g_now() { status_line < "$LW/$1/task.md" | sed -n 's/.*Now: \([^|]*\) |.*/\1/p'; }
g_pings() { grep -c -- "$1" "$CP/pings"; }

# fan-in land wait: pings once, again only when the set changes (the fan-in is research here: no worktree to make)
g_task fa "done | Now: ok" build -; g_task fb "done | Now: ok" build -; g_task fc "landed | Now: ok" build -
g_task fin "queued | Now: starts after fa, fb, fc" research "fa, fb, fc"
rm -f "$CP/launched"
STUB_LEADS="" check_cycle >/dev/null 2>&1
assert_eq "waits for you to land fa, fb" "$(g_now fin)" "land wait: Now names the not-yet-landed preds"
assert_eq queued "$(status_word "$(status_line < "$LW/fin/task.md")")" "land wait: Status stays queued"
assert_eq 1 "$(g_pings "fin waits for you to land fa, fb")" "land wait: pinged once"
assert_eq "" "$(cat "$CP/launched" 2>/dev/null)" "land wait: nothing starts"
cp "$LW/fin/task.md" "$CP/fin.before"
STUB_LEADS="" check_cycle >/dev/null 2>&1
assert_eq 1 "$(g_pings "fin waits for you to land")" "land wait: second cycle, same set -> no second ping"
assert_eq "$(cat "$CP/fin.before")" "$(cat "$LW/fin/task.md")" "land wait: Status line not rewritten when the set is unchanged"
g_set fa "landed | Now: ok"
STUB_LEADS="" check_cycle >/dev/null 2>&1
assert_eq "waits for you to land fb" "$(g_now fin)" "land wait: set changed -> Now updated"
assert_eq 1 "$(g_pings "fin waits for you to land fb\$")" "land wait: set changed -> pinged again"
g_set fb "landed | Now: ok"
STUB_LEADS="" check_cycle >/dev/null 2>&1
assert_eq fin "$(cat "$CP/launched" 2>/dev/null)" "land wait: all landed -> the fan-in starts"

# a stopped root a -> b -> c: the cancel reaches every descendant, one level per pass
rm -rf "$LW"; mkdir -p "$LW"; : > "$CP/pings"
g_task a "done | Now: stopped by user" build -
g_task b "queued | Now: starts after a" build a
g_task c "queued | Now: starts after b" build b
STUB_LEADS="" check_cycle >/dev/null 2>&1; STUB_LEADS="" check_cycle >/dev/null 2>&1
assert_eq done "$(status_word "$(status_line < "$LW/b/task.md")")" "cancel chain: b done"
assert_eq "cancelled, a stopped, never launched" "$(g_now b)" "cancel chain: b cancelled because a was stopped"
assert_eq done "$(status_word "$(status_line < "$LW/c/task.md")")" "cancel chain: c done"
assert_eq "cancelled, b never launched, never launched" "$(g_now c)" "cancel chain: c cancelled because b was cancelled"
STUB_LEADS="" check_cycle >/dev/null 2>&1
assert_eq 1 "$(g_pings "chain cancelled: b,")" "cancel chain: b pinged once"
assert_eq 1 "$(g_pings "chain cancelled: c,")" "cancel chain: c pinged once"

# a paused pred holds its successor while an unrelated root starts
rm -rf "$LW"; mkdir -p "$LW"; : > "$CP/pings"; rm -f "$CP/launched"
g_task p "paused | Now: chain start failed: x" build -
g_task h "queued | Now: starts after p" build p
g_task u "queued | Now: waits" research - "2026-12-02 09:00"
STUB_LEADS="" check_cycle >/dev/null 2>&1
assert_eq u "$(cat "$CP/launched" 2>/dev/null)" "hold: the unrelated root starts"
assert_eq queued "$(status_word "$(status_line < "$LW/h/task.md")")" "hold: the successor of a paused pred stays queued"
assert_eq 0 "$(g_pings "chain cancelled")" "hold: no cancel ping"
DELEGATIONS_DIR="$OLD_LW_DD"
unset -f ping
PATH="$OLD_CP_PATH"; DELEGATIONS_DIR="$OLD_CP_DD"; WATCH_DIR="$OLD_CP_WD"; CLOSE_DONE_LEADS_SH="$OLD_CP_CDL"
rm -rf "$CP"
DELEGATIONS_DIR="$OLD_ENV_DD"; INTAKE_DIR="$OLD_ENV_INTAKE"; DISPATCH_SH="$OLD_ENV_DISPATCH"; PATH="$OLD_ENV_PATH"
rm -rf "$ID"

# ---- helper check: an idle lead with a stuck helper is woken (records: helpers.sh, test-helpers.sh) --
# Records are written here with fixed epochs; `date +%s` is replaced, so a cycle runs at a chosen minute.
HW="$(mktemp -d)" || exit 1
mkdir -p "$HW/d" "$HW/bin"
cat > "$HW/bin/hc" <<STUB
#!/bin/bash
case "\$1" in
  get) printf '{"state":"%s","status":{"state":"%s"}}\n' "\$(cat "$HW/term")" "\$(cat "$HW/prog")" ;;
  send) [ -f "$HW/send-fails" ] && exit 1
        printf 'SEND %s\n%s\n' "\$2" "\$3" >> "$HW/sends" ;;
esac
exit 0
STUB
chmod +x "$HW/bin/hc"
OLD_HW_DD="$DELEGATIONS_DIR"; OLD_HW_WD="$WATCH_DIR"; OLD_HW_CDL="${CLOSE_DONE_LEADS_SH:-}"; OLD_HW_PATH="$PATH"
DELEGATIONS_DIR="$HW/d"; WATCH_DIR="$HW/d/.watch"; CLOSE_DONE_LEADS_SH="$HW/no-sweep"; PATH="$HW/bin:$PATH"
T0=2000000
date() { if [ "${1:-}" = +%s ]; then echo "$FAKE_NOW"; else command date "$@"; fi; }
ping() { echo "$1" >> "$HW/pings"; }

HWT="$HW/d/b-1-h"; HWR="$HWT/helpers/t-b-1-h"
# a scratch task, no records, a live lead that hc calls working (as it does while only a helper runs)
hw_reset() {  # [<phase word>]
  rm -rf "$HW/d" "$HW/send-fails"; mkdir -p "$HWR" "$WATCH_DIR"; : > "$HW/sends"; : > "$HW/pings"
  printf '# b-1-h t\n\nStatus: %s | Now: x | Next: - | Blocked on: - | Updated: 2026-12-01 10:00\nType: build | Lead: t-b-1-h | Ping: t1 | Ping-session: default\n' \
    "${1:-implement}" > "$HWT/task.md"
  echo live > "$HW/term"; echo working > "$HW/prog"
}
hw_rec() {  # <agent id> <field>...: one record line; a time field is given in minutes after T0 as @<min>
  local file="$HWR/$1" f line="" sep=""; shift
  for f in "$@"; do
    case "$f" in @*) f=$((T0 + ${f#@} * 60)) ;; esac
    line="$line$sep$f"; sep="$(printf '\t')"
  done
  printf '%s\n' "$line" >> "$file"
}
hw_helper() {  # <agent id> <type> <description> <start min>: a running helper
  hw_rec "$1" name "$2" "$3"; hw_rec "$1" start "@$4"
}
hw_idle() {  # <listed id>...
  { printf 'idle\t%s\n' "$T0"; [ $# -eq 0 ] || printf '%s\n' "$@"; } > "$HWR/turn"
}
hw_at() { FAKE_NOW=$((T0 + $1 * 60)); check_cycle >/dev/null 2>&1; }   # <minutes after T0>
hw_sends() { grep -c '^SEND ' "$HW/sends"; }
hw_has() { case "$(cat "$HW/sends")" in *"$1"*) ok "$2" ;; *) bad "$2: no '$1' in: $(cat "$HW/sends")" ;; esac; }
# every message names its helpers, asks why the lead is idle and whether there is anything to do
hw_asks() {  # <name>...
  local n
  hw_has "From harlo, not the user: why are you idle?" "message asks why the lead is idle"
  hw_has "Is there anything else you can do now?" "message asks whether there is anything to do"
  for n in "$@"; do hw_has "$n" "message names $n"; done
}

# the timeline log (timeline.sh): a Status no hook logged, but never work on a finished task
hw_reset; hw_at 0; assert_eq "status implement - 2026-12-01 10:00" "$(cut -f2- "$HWT/timeline.log" | tr '\t' ' ')" "timeline: the check logs a Status, marked late"
hw_reset done; hw_at 0; assert_eq no "$([ -e "$HWT/timeline.log" ] && echo yes || echo no)" "timeline: a done task gets no sync"

hw_reset; hw_helper a1 implementor "Go code" 0; hw_rec a1 do @0 u1 Bash "Run the tests"; hw_idle a1
hw_at 9; assert_eq 0 "$(hw_sends)" "helper: silent 9 min, quiet"
hw_at 12; assert_eq 1 "$(hw_sends)" "helper: silent 12 min, one message"
hw_has 'SEND t-b-1-h' "helper: the message goes to the lead's terminal"
hw_asks 'Implementor "Go code" has been silent for 12 min, running: Bash "Run the tests" (12 min).'
hw_at 13; assert_eq 1 "$(hw_sends)" "helper: the next check says nothing"
hw_at 23; assert_eq 1 "$(hw_sends)" "helper: not yet twice the silence"
hw_at 24; assert_eq 2 "$(hw_sends)" "helper: reminded at twice the silence"
hw_at 36; hw_at 47; assert_eq 2 "$(hw_sends)" "helper: the next reminder is further away"
hw_at 48; assert_eq 3 "$(hw_sends)" "helper: reminded again at twice that"
hw_rec a1 did @50 u1
# active again after 9 min of silence: no silent finding, and its start long ago is said once
hw_at 59; assert_eq 4 "$(hw_sends)" "helper: active again, one long message"
hw_has 'Implementor "Go code" has been running for 59 min, last: Bash "Run the tests".' "helper: after new activity it is long, not silent"
hw_at 60; assert_eq 5 "$(hw_sends)" "helper: new activity starts over, silent after 10 min again"
hw_has 'Implementor "Go code" has been silent for 10 min, last: Bash "Run the tests".' "helper: the new episode's message"

hw_reset; hw_helper a1 verifier "Real run" 0; hw_rec a1 do @14 u1 Edit ""; hw_idle a1
hw_at 14; assert_eq 0 "$(hw_sends)" "helper: active for 14 min, quiet"
hw_at 16; assert_eq 1 "$(hw_sends)" "helper: active for 16 min, one message"
hw_asks 'Verifier "Real run" has been running for 16 min'
hw_rec a1 do @19 u2 Edit ""
hw_at 20; assert_eq 1 "$(hw_sends)" "helper: long is said once"

hw_reset; hw_helper a1 implementor "Go code" 0; hw_helper a2 verifier "Real run" 0; hw_idle a1 a2
hw_at 11; assert_eq 1 "$(hw_sends)" "helper: two silent helpers, one message"
hw_asks 'Implementor "Go code"' 'Verifier "Real run"'

hw_reset
hw_helper a1 implementor "returned" 0; hw_rec a1 do @0 h1 SubagentHandback ""; hw_rec a1 stop @0; hw_rec a1 did @0 h1
hw_helper a2 implementor "stopped by the lead" -1   # before the turn that stopped it ended
HWR="$HWT/helpers/t-b-1-h-old"; mkdir -p "$HWR"; hw_helper a3 implementor "earlier lead" 0; HWR="$HWT/helpers/t-b-1-h"
hw_idle a1 a3
hw_at 30; assert_eq 0 "$(hw_sends)" "helper: returned, stopped and earlier lead's helpers are quiet"

hw_reset; hw_helper a1 implementor "Go code" 0; echo working > "$HWR/turn"
hw_at 12; assert_eq 0 "$(hw_sends)" "helper: a working lead is not woken"
hw_idle a1
echo blocked > "$HW/prog"; hw_at 12; assert_eq 0 "$(hw_sends)" "helper: a lead with an open question is not woken"
: > "$HW/prog"; hw_at 12; assert_eq 0 "$(hw_sends)" "helper: no hc status, not woken"
echo error > "$HW/prog"; hw_at 12; assert_eq 0 "$(hw_sends)" "helper: hc error, not woken"
echo idle > "$HW/prog"; echo finished > "$HW/term"; hw_at 12; assert_eq 0 "$(hw_sends)" "helper: no live terminal, nothing sent"
echo live > "$HW/term"; hw_at 12; assert_eq 1 "$(hw_sends)" "helper: hc idle, woken"
hw_reset; hw_helper a1 implementor "Go code" 0; hw_idle a1; echo "done" > "$HW/prog"
hw_at 12; assert_eq 1 "$(hw_sends)" "helper: hc done (turn finished), woken"
hw_reset paused; hw_helper a1 implementor "Go code" 0; hw_idle a1
hw_at 12; assert_eq 0 "$(hw_sends)" "helper: a paused task is quiet"

hw_reset; hw_helper a1 implementor "Go code" 0; hw_idle a1
hw_at 12; assert_eq 1 "$(hw_sends)" "helper: first process wakes"
export DELEGATIONS_DIR WATCH_DIR CLOSE_DONE_LEADS_SH
FAKE_NOW=$((T0 + 13 * 60)) bash -c '. ./delegation-watch.sh; date() { if [ "${1:-}" = +%s ]; then echo "$FAKE_NOW"; else command date "$@"; fi; }; check_cycle' >/dev/null 2>&1
assert_eq 1 "$(hw_sends)" "helper: a fresh process repeats nothing"
FAKE_NOW=$((T0 + 24 * 60)) bash -c '. ./delegation-watch.sh; date() { if [ "${1:-}" = +%s ]; then echo "$FAKE_NOW"; else command date "$@"; fi; }; check_cycle' >/dev/null 2>&1
assert_eq 2 "$(hw_sends)" "helper: a fresh process goes on with the reminders"

hw_reset; hw_helper a1 implementor "Go code" 0; hw_idle a1; : > "$HW/send-fails"
hw_at 12; assert_eq 0 "$(hw_sends)" "helper: the send fails"
rm -f "$HW/send-fails"
hw_at 13; assert_eq 1 "$(hw_sends)" "helper: a failed send is retried"
assert_eq "" "$(cat "$HW/pings")" "helper: nothing goes to the user"

hw_reset; hw_helper a1 implementor "Go code" 0; hw_idle a1; echo idle > "$HW/prog"
touch -t 202001010000 "$HWT/task.md"
hw_at 1
assert_eq "stalled: b-1-h, last Status: implement" "$(cut -d'|' -f1 "$HW/pings" | sed 's/ *$//')" "helper: fresh records do not count as a recent file change"

unset -f date ping
DELEGATIONS_DIR="$OLD_HW_DD"; WATCH_DIR="$OLD_HW_WD"; CLOSE_DONE_LEADS_SH="$OLD_HW_CDL"; PATH="$OLD_HW_PATH"
rm -rf "$HW"

echo
echo "test-delegation-watch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]