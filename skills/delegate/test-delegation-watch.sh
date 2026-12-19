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
git -C "$CH/repo" branch -f build/b-1-first "$(git -C "$CH/repo" rev-list --max-parents=0 HEAD)"   # back to the init commit

make_chain "landed | Now: all green"
STUB_PRED=gone chain_cycle
assert_eq start-next "$CYCLE_ACTION" "chain: pred landed, lead gone -> start-next"
assert_eq 1 "$(launched)" "chain: launch.sh ran after a landed pred"
make_chain "landed | Now: all green"
STUB_PRED=live chain_cycle
assert_eq wait "$CYCLE_ACTION" "chain: pred landed but lead still working -> wait"

make_chain "landing | Now: all green"
STUB_PRED=gone chain_cycle
assert_eq start-next "$CYCLE_ACTION" "chain: pred landing, lead gone -> start-next"
assert_eq 1 "$(launched)" "chain: launch.sh ran after a landing pred"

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
TASK_FIELD_WAIT_SEC=1 STUB_PRED=gone chain_cycle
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

# ---- chained task goal: SKILL.md step 5's build goal.txt with the chained substitution rebases onto build/<pred-id>
SKILL_MD="../../skills/delegate/SKILL.md"; LEAD_MD="../../agents/lead.md"
BUILD_GOAL="$(awk '/^\/goal Deliver the build task/{f=1} f{print} f&&/^```/{exit}' "$SKILL_MD")"
CH_GOAL_LINE="$(grep '^- \*\*Chained goal' "$SKILL_MD")"
CH_OLD="$(printf '%s' "$CH_GOAL_LINE" | sed -n 's/.*with `\([^`]*\)` replaced by.*/\1/p')"
CH_NEW="$(printf '%s' "$CH_GOAL_LINE" | sed -n 's/.*replaced by `\([^`]*\)`.*/\1/p')"
CH_GOAL="${BUILD_GOAL//"$CH_OLD"/"$CH_NEW"}"
CH_STOP="$(grep '^- \*\*Chained stop point' "$SKILL_MD")"
assert_has "rebased onto build/<pred-id>" "$CH_GOAL" "chained goal: rebases onto build/<pred-id>"
assert_eq 0 "$(printf '%s' "$CH_GOAL" | grep -c 'current main\|origin/main')" "chained goal: no current main / origin/main"
assert_eq 1 "$([ "${#CH_GOAL}" -lt 4000 ] && echo 1 || echo 0)" "chained goal: under 4000 chars"
assert_has "rebased onto build/<pred-id> (nothing pushed)" "$CH_STOP" "chained stop point: names build/<pred-id>"
assert_has "rebase onto" "$(tr '\n' ' ' < "$LEAD_MD" | tr -s ' ')" "lead.md: has chained rebase sentence"
assert_has 'rebase onto `build/<pred-id>` (local, no fetch)' "$(tr '\n' ' ' < "$LEAD_MD" | tr -s ' ')" "lead.md: chained rebase names build/<pred-id>"

# ---- chained launch.sh: the setup runs in the worktree, not in the watcher's cwd (start_next runs `bash launch.sh` from its own cwd)
LS_TPL="$(awk '/^- `~\/\.harlo\/delegations\/<id>\/launch\.sh`/{f=1} f&&/^ *```/{if(o)exit; o=1; next} o{sub(/^  /,""); print}' "$SKILL_MD")"
DELEG_EXPR='${DELEGATIONS_DIR:-$HOME/.harlo/delegations}'
LS_WT="$CH/ls-worktree"; LS_REC="$CH/ls-setup-pwd"; mkdir -p "$LS_WT" "$CH/ls-elsewhere"
LS_CD="$(printf '%s\n' "$LS_TPL" | sed -n '1p')"
LS_SETUP="$(printf '%s\n' "$LS_TPL" | sed -n '2p')"
LS_PIN="$(printf '%s\n' "$LS_TPL" | sed -n '3p')"
LS_LAUNCH="$(printf '%s\n' "$LS_TPL" | sed -n '4p')"
assert_has 'cd "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/<id>/worktree" || exit 1' "$LS_CD" "launch.sh template: first line cds into the worktree"
assert_has "step 7" "$LS_SETUP" "launch.sh template: second line is the step 7 repo setup"
assert_has 'pin.sh' "$LS_PIN" "launch.sh template: third line pins the harness"
assert_has '|| exit 1' "$LS_PIN" "launch.sh template: a pin failure stops the launch"
assert_has "step 8 launch line" "$LS_LAUNCH" "launch.sh template: fourth line is the step 8 launch line"
assert_has '--cwd "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/<id>/worktree"' "$(grep -- '--label type=build' "$SKILL_MD")" "step 8 build launch line: still has --cwd <worktree>"
printf '%s\n' "${LS_CD%%#*}" | sed "s#\"$DELEG_EXPR/<id>/worktree\"#$LS_WT#" > "$CH/ls-launch.sh"
printf 'pwd -P > %s\ntrue\n' "$LS_REC" >> "$CH/ls-launch.sh"
( cd "$CH/ls-elsewhere" && bash "$CH/ls-launch.sh" )
assert_eq "$(cd "$LS_WT" && pwd -P)" "$(cat "$LS_REC" 2>/dev/null)" "launch.sh: setup ran in the worktree, started from another cwd"

# the pin runs before the launch line, and a failing pin stops the launch: the template's pin line with a stub pin.sh
LS_HOME="$CH/ls-home"; mkdir -p "$LS_HOME/.claude/skills/delegate"
printf '#!/bin/bash\necho pin >> "%s/order"\n[ -z "${PIN_FAIL:-}" ]\n' "$CH" > "$LS_HOME/.claude/skills/delegate/pin.sh"
printf '%s\n' "${LS_PIN%%#*}" | sed "s#\"$DELEG_EXPR/<id>\"#\"$CH/ls-task\"#" > "$CH/ls-pin.sh"
printf 'echo launch >> "%s/order"\n' "$CH" >> "$CH/ls-pin.sh"
rm -f "$CH/order"; HOME="$LS_HOME" bash "$CH/ls-pin.sh"
assert_eq "pin launch" "$(tr '\n' ' ' < "$CH/order" | sed 's/ $//')" "launch.sh: the pin runs before the launch line"
rm -f "$CH/order"; PIN_FAIL=1 HOME="$LS_HOME" bash "$CH/ls-pin.sh"
assert_eq "pin" "$(tr '\n' ' ' < "$CH/order" | sed 's/ $//')" "launch.sh: a failing pin stops the launch"

git -C "$CH/repo" worktree prune
PATH="$OLD_PATH"; DELEGATIONS_DIR="$OLD_DELEGATIONS_DIR"
rm -rf "$CH"

# ---- every check cycle sweeps done leads (close-done-leads.sh, stubbed) -----------------
# Board-started tasks run /delegate headless, so his UserPromptSubmit hook never fires for them.
SW="$(mktemp -d)" || exit 1
mkdir -p "$SW/d"
cat > "$SW/close.sh" <<STUB
#!/bin/bash
echo "sweep" >> "$SW/calls"
echo "stdout noise"
echo "stderr noise" >&2
exit "\${SWEEP_EXIT:-0}"
STUB
OLD_DD="$DELEGATIONS_DIR"; OLD_CDL="${CLOSE_DONE_LEADS_SH:-}"
DELEGATIONS_DIR="$SW/d"; CLOSE_DONE_LEADS_SH="$SW/close.sh"
: > "$SW/calls"
check_cycle > "$SW/out" 2> "$SW/err"
assert_eq 1 "$(grep -c sweep "$SW/calls")" "a check cycle runs the done-leads sweep once"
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

# The watcher's own call (sweep_done_leads) against the REAL close-done-leads.sh: a stub hc, a
# stub scorer and a temp task folder. The done lead is killed and its scorecard started; a
# running and a paused task's leads are not.
unset CLOSE_DONE_LEADS_SH
CLOSE_DONE_LEADS_SH="$HERE/close-done-leads.sh"
mkdir -p "$SW/real/d" "$SW/real/bin"
for pair in "b-1-done:done" "b-2-open:implement" "b-3-paused:paused"; do
  id="${pair%%:*}"; st="${pair#*:}"; mkdir -p "$SW/real/d/$id"
  printf '# %s Task\n\nStatus: %s | Now: x | Updated: 2026-12-06 20:00\nType: build | Iteration: 0/8 | Lead: t-%s | Ping: t9\n' "$id" "$st" "$id" > "$SW/real/d/$id/task.md"
done
cat > "$SW/real/bin/hc" <<STUB
#!/bin/bash
echo "\$HC_SESSION \$*" >> "$SW/real/hc.log"
[ "\$1" = ls ] && [ "\$HC_SESSION" != default ] && echo '{"terminals":[{"name":"t-b-1-done","state":"live"},{"name":"t-b-2-open","state":"live"},{"name":"t-b-3-paused","state":"live"}]}'
[ "\$1" = ls ] && [ "\$HC_SESSION" = default ] && echo '{"terminals":[]}'
exit 0
STUB
printf '#!/bin/bash\necho "$1" >> "%s"\n' "$SW/real/score.log" > "$SW/real/bin/scorecard.sh"
chmod +x "$SW/real/bin/hc" "$SW/real/bin/scorecard.sh"
OLD_P2="$PATH"; PATH="$SW/real/bin:$PATH"
DELEGATIONS_DIR="$SW/real/d" SCORECARD_SH="$SW/real/bin/scorecard.sh" sweep_done_leads > /dev/null 2>&1
for _ in $(seq 1 100); do [ -f "$SW/real/d/b-1-done/scorecard.log" ] && break; sleep 0.1; done
PATH="$OLD_P2"
assert_eq "kill t-b-1-done" "$(grep ' kill ' "$SW/real/hc.log" | sed 's/^[a-z]* //' | paste -sd'|' -)" "the watcher's sweep kills the done lead and only that one (real close-done-leads.sh)"
assert_eq yes "$([ -f "$SW/real/d/b-1-done/scorecard.log" ] && echo yes)" "the watcher's sweep starts the done task's scorecard (scorecard.log appears)"
assert_eq "" "$([ -f "$SW/real/d/b-2-open/scorecard.log" ] && echo started)$([ -f "$SW/real/d/b-3-paused/scorecard.log" ] && echo started)" "running and paused tasks are not scored"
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
run_main() {  # args: <seconds to let it run>; env: DISPATCH_EVERY_SEC, CHECK_EVERY_MIN; prints main's exit status or "alive"
  : > "$ID/calls"
  # own process group (perl setpgrp; no setsid on macOS): killing the group takes main's children too
  ( exec perl -e 'setpgrp(0,0); exec "bash", "-c", ". ./delegation-watch.sh; main"' < /dev/null > "$ID/main.out" 2>&1 ) &
  local pid=$! i
  for i in $(seq 1 "$1"); do sleep 1; kill -0 "$pid" 2>/dev/null || break; done
  if kill -0 "$pid" 2>/dev/null; then kill -TERM -- "-$pid" 2>/dev/null; sleep 0.2; kill -KILL -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null; echo alive
  else wait "$pid"; echo "exit $?"; fi
}
export DELEGATIONS_DIR INTAKE_DIR DISPATCH_SH PATH WATCH_DIR="$ID/watch"
rm -f "$ID/q/sent"/*; rm -f "$ID/live.json"
out="$(DISPATCH_EVERY_SEC=1 CHECK_EVERY_MIN=5 run_main 4)"
assert_eq alive "$out" "with the checks 5 min apart the watcher keeps looping (no idle exit between checks)"
n="$(grep -c dispatch "$ID/calls")"
[ "$n" -ge 2 ] && ok "the loop dispatches every DISPATCH_EVERY_SEC (got $n calls in 4 s)" || bad "the loop dispatches every DISPATCH_EVERY_SEC (got $n calls in 4 s)"

printf 'Source: cli\n\nhello\n' > "$ID/q/20261213-100000-1.md"
out="$(DISPATCH_EVERY_SEC=1 CHECK_EVERY_MIN=0 run_main 4)"
assert_eq alive "$out" "no task active but a Request pending: the watcher does not exit"
rm -f "$ID/q/20261213-100000-1.md"
echo '{"terminals":[{"name":"intake-b-1213-x","address":"t4","state":"live"}]}' > "$ID/live.json"
out="$(DISPATCH_EVERY_SEC=1 CHECK_EVERY_MIN=0 run_main 4)"
assert_eq alive "$out" "no task active but an intake live: the watcher does not exit"
rm -f "$ID/live.json"
out="$(DISPATCH_EVERY_SEC=1 CHECK_EVERY_MIN=0 run_main 6)"
assert_eq "exit 0" "$out" "no task, no Request, no live intake: the watcher exits"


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
# a request.sh holding the lock: the watcher waits, then sees the Request published under it
mkdir -p "$INTAKE_DIR/.lock"; sleep 5 & holder=$!
echo "request $holder" > "$INTAKE_DIR/.lock/owner"
( sleep 1; printf 'Source: cli\n\npublished\n' > "$INTAKE_DIR/20261213-100001-1.md"; rm -rf "$INTAKE_DIR/.lock" ) &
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
rm -f "$BL/w/"*
waiter_task '| Blocked by: b-1-fix'
bl_cycle "t-b-2-wait"
assert_eq 1 "$(bl_pings)" "blocked: landed, no On unblock line -> ask ping"
assert_eq 0 "$(bl_sends)" "blocked: landed, no On unblock line -> nothing sent"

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

DELEGATIONS_DIR="$OLD_ENV_DD"; INTAKE_DIR="$OLD_ENV_INTAKE"; DISPATCH_SH="$OLD_ENV_DISPATCH"; PATH="$OLD_ENV_PATH"
rm -rf "$ID"

echo
echo "test-delegation-watch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]