#!/bin/bash
#
# delegation-watch.sh — liveness watcher for delegated lead agents: it catches
# only a dead, hung, stalled or never-started lead, the cases that send no event
# of their own.
# Design: docs/delegation/long-running.md §3.6 (state table, config, inputs).
#
# Runs in its own hc terminal `delegation-watch` in the leads hc session (see
# hc-session.sh), started by /delegate before the first lead:
#   HC_SESSION="$(bash <skill dir>/hc-session.sh)" hc run --bg --no-parent --name delegation-watch bash <skill dir>/delegation-watch.sh
# It stays the --parent of every lead (D11): his session must never be a
# lead's parent, or planned handoff exits would land in his conversation.
# No parent itself: no hc note from it reaches anyone; a dead watcher is
# restarted by the next /delegate or the next lead handoff.
# Every CHECK_EVERY_MIN minutes it reads each task folder under DELEGATIONS_DIR
# that holds a task.md, asks hc about the lead in `Lead:` (hc_for_task: leads
# session, or the default session for a legacy task without `Ping-session:`), and pings
# the `Ping:` terminal (through ping.sh) once per episode when the lead is dead (terminal not
# live on 2 checks in a row; the ping carries the Restart line), hung
# (working, but no task-folder file changed in SPIN_MIN), stalled (idle,
# no task-folder file changed in SPIN_MIN) or never started (terminal live, but
# no status or blocked on 2 checks in a row and the watcher never saw that lead
# working, idle or done: likely stopped at a trust dialog, where the lead's hooks
# are not loaded). It never kills a
# terminal. A live lead whose turn has ended is also woken, by a message into its terminal, when a helper of
# it is silent or runs long (helpers.sh records what they do; see helper_check).
# It exits when no task is active (Lead: set, Status not done/landed/landing/launching/paused; or Status pr,
# or paused inside a pull request round)
# and nothing is queued: a pending Request in the intake queue, or a live intake (a headless
# `claude -p "/delegate ..."` terminal, role=intake), keeps it alive.
#
# Every DISPATCH_EVERY_SEC it also runs dispatch.sh, which starts one headless intake per pending
# Request (docs/delegation/intake-queue.md), and removes the finished intakes that exited 0 and left a
# task.md (a non-zero exit, or an exit 0 with no task, is kept for the board); the checks above stay on CHECK_EVERY_MIN. A task a
# headless intake paused (Now: intake question, can't launch: ...) has no lead yet and is never a
# dead or stalled one: paused is skipped.
#
# The other checks run from hooks at their event:
#   cap and no progress  handoff-gate.sh (PreToolUse on the lead's handoff `hc run`)
#   handoff leftovers    lead-hooks.sh start (SessionStart of the successor lead)
#   blocked              lead-hooks.sh blocked (Notification permission_prompt)
#   done-lead cleanup    close-done-leads.sh (/delegate skill's UserPromptSubmit hook), which also starts
#                        `cleanup.sh sweep`
# A lead that stops with a recent file change needs no ping: /goal keeps it going.
#
# A chained task (Status queued, empty Lead:, After: <pred> on the Repo line) has no
# lead yet: once its predecessor is done, landing or landed and that lead has stopped working, the
# watcher makes its worktree on top of the predecessor's branch (build tasks),
# writes the lead name and runs the task folder's launch.sh (see start_next). A
# predecessor that was stopped, never launched or is gone cancels the chain.
# A ready queued task whose folder has no launch.sh yet is held while an intake is live (split units: the intake
# is still writing the contract): it stays queued with `Now: waiting for its intake`, off the lead cap; with no live
# intake it fails as a chain failure. A queued task never skips: the watcher stays alive while the predecessor is paused.
#
# A paused task with `Blocked by: <task-id>` (its lead paused it on another task) is watched too: once
# the blocker has landed (a done research blocker counts as landed), `On unblock: resume "<msg>"` sends
# <msg> to the paused lead's live terminal, anything else pings the user; a blocker that was stopped,
# never launched, is gone or has a dead lead always pings. One action per (task, blocker, blocker state)
# (see blocked_cycle).
#
# A build delivered by a pull request (Status pr) keeps the watcher alive: every DISPATCH_EVERY_SEC it starts
# what is due for it (a round's lead, publish, poll, finish) in the background, see pr-watch.sh.
#
# When its own code changes (this file or one it sources) it reloads itself between checks, in the same
# process and terminal; code that does not load is left alone (see reload_if_changed).
#
# Shape: read_task (impure) -> classify (pure, one action word) -> act (impure).
# Sourcing this file only defines the functions; main runs only when executed,
# so test-delegation-watch.sh can drive classify with fixture values.

set -u

# ---- config (override any of these with an env var of the same name) --------
CHECK_EVERY_MIN="${CHECK_EVERY_MIN:-5}"            # interval of the checks on tasks and leads
DISPATCH_EVERY_SEC="${DISPATCH_EVERY_SEC:-15}"     # interval of the intake dispatch (dispatch.sh)
SPIN_MIN="${SPIN_MIN:-30}"                         # working or idle, no file changed this long => ping
HELPER_SILENT_MIN="${HELPER_SILENT_MIN:-10}"       # a lead's helper did nothing this long => wake the idle lead
HELPER_LONG_MIN="${HELPER_LONG_MIN:-15}"           # an active helper started this long ago => wake it once
MAX_LEADS="${MAX_LEADS:-3}"                        # live role=lead terminals: the watcher starts a ready task only below this
DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
WATCH_DIR="${WATCH_DIR:-$DELEGATIONS_DIR/.watch}"  # <id>.pinged, <id>.dead (consecutive dead checks),
                                                   # <id>.nostart (consecutive never-started checks), <id>.started (lead name seen started),
                                                   # <id>.blocked ("<blocker> <state>" a blocked paused task was last acted on),
                                                   # <id>.blockdead (consecutive checks its blocker's lead was not live),
                                                   # <id>.helpers (what the lead was told about which helper)

# ---- the code this process runs ------------------------------------------------
WATCH_CODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WATCH_CODE="delegation-watch.sh handoff-gate.sh hc-session.sh helpers.sh pr-watch.sh timeline.sh"   # this file and every file it sources

# Prints the checksum of the code on disk.
code_sum() {
  local f
  for f in $WATCH_CODE; do cat "$WATCH_CODE_DIR/$f" 2>/dev/null; done | cksum
}
LOADED_SUM="$(code_sum)"   # before the sourcing below, so an edit during the load counts as a change

# ---- pure parsers (stdin = task.md) -------------------------------------------
# Each file is checked for its last function: an emptied or cut-off file can still parse.
# status_line, status_word and header_field live in handoff-gate.sh.
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" && declare -F hook >/dev/null || { echo "cannot source handoff-gate.sh, or it is cut off" >&2; exit 1; }
# hc_for_task, task_field, HARLO_LEADS_SESSION live in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" && declare -F restore_worktree >/dev/null || { echo "cannot source hc-session.sh, or it is cut off" >&2; exit 1; }

# helper_findings lives in helpers.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh" && declare -F helper_findings >/dev/null || { echo "cannot source helpers.sh, or it is cut off" >&2; exit 1; }

# timeline_sync lives in timeline.sh.
. "$(dirname "${BASH_SOURCE[0]}")/timeline.sh" && declare -F timeline_go_on >/dev/null || { echo "cannot source timeline.sh, or it is cut off" >&2; exit 1; }

# Print the ping text for a ping action: he gets the context to act on.
# Args: <action> <id> <status line> <restart command or ""> <lead> <lead's hc session, default the leads session>
ping_text() {
  local action="$1" id="$2" status="$3" restart="$4" lead="${5:-}" session="${6:-$HARLO_LEADS_SESSION}"
  case "$action" in
    dead)      printf 'dead: %s, last Status: %s. Restart: %s\n' "$id" "$status" "${restart:-no Restart line in task.md}" ;;
    ping-spin) printf 'no progress: %s, last Status: %s\n' "$id" "$status" ;;
    ping-stalled) printf 'stalled: %s, last Status: %s\n' "$id" "$status" ;;
    not-started)  printf 'not started: %s, lead %s is live but never started working (likely at a dialog), last Status: %s. Look: HC_SESSION=%s hc attach %s\n' "$id" "$lead" "$status" "$session" "$lead" ;;
  esac
}

# Consecutive dead checks: previous + 1 while the lead's terminal is not live,
# 0 once it is. Args: <previous count or ""> <hc .state>
dead_count() {
  local prev="$1" term="$2"
  case "$prev" in ''|*[!0-9]*) prev=0 ;; esac
  if [ "$term" = live ]; then echo 0; else echo $((prev + 1)); fi
}

# Consecutive never-started checks: previous + 1 while the terminal is live,
# the lead has no status (null) or is blocked, and the watcher never saw this
# lead started; 0 otherwise. Args: <previous count or ""> <hc .state> <hc .status.state> <started yes|no>
nostart_count() {
  local prev="$1" term="$2" prog="$3" started="$4"
  case "$prev" in ''|*[!0-9]*) prev=0 ;; esac
  if [ "$term" = live ] && [ "$started" != yes ] && { [ -z "$prog" ] || [ "$prog" = blocked ]; }; then
    echo $((prev + 1))
  else
    echo 0
  fi
}

# A ping row fires once per episode; after that the row means "wait".
# Args: <pinged yes|no> <action word>
once_per_episode() {
  if [ "$1" = yes ]; then echo none; else echo "$2"; fi
}

# pr_tick and the rest of the pull request handling live in pr-watch.sh.
. "$(dirname "${BASH_SOURCE[0]}")/pr-watch.sh" && declare -F pr_tick >/dev/null || { echo "cannot source pr-watch.sh, or it is cut off" >&2; exit 1; }

# ---- classify (pure) -------------------------------------------------------------
# Input: key=value args (later keys win, so callers can override a base set):
#   status  phase word from Status:          lead    Lead: name ("" = none)
#   term    hc .state: live|finished|missing prog    hc .status.state ("" = null)
#   recent  yes|no, a task-folder file changed in SPIN_MIN
#   pinged  yes|no, a ping was sent this episode
#   deadc   consecutive checks with the terminal not live (from dead_count)
#   started yes|no, this lead was seen working, idle or done    nostartc  consecutive never-started checks (from nostart_count)
#   predexists yes|no, the predecessor's task.md exists (queued only)   predstatus  its phase word
#   prednow  its Now: text    predworking  yes|no, its lead's terminal is live and working
#   pred     one per predecessor of a list `After: a, b`: <exists yes|no>|<status>|<working yes|no>|<type research|build|foreign>|<now>
#            (when any pred= is given it replaces the single predecessor facts above; the Now text is last, it may hold `|`)
#   root     yes when After: is `-` (no predecessor): start-next
# Output: one word, first matching row of the §3.6 state table:
#   start-next   queued (chained) task: every predecessor done, landing or landed, Now not stopped or never launched,
#              its lead not working (a root has none: always)
#   chain-cancel queued task: any predecessor has no task.md, or is done, landing or landed with Now stopped, cancelled
#              or never launched (a cancelled task is done with Now cancelled...: the cancel reaches every descendant, one level per pass)
#   land-wait  queued fan-in task: every other predecessor ready, a build predecessor done or landing but not landed (§4.5)
#   wait       queued task, anything else (a predecessor not done, landing or landed, or its lead still working)
#   pr         Status pr: keeps the watcher alive, pr-watch.sh does the work on the dispatch tick
#   skip       Status done, landed, landing, launching or paused, or no Lead:
#              (launching: /delegate has not made the lead's terminal yet)
#   dead       terminal not live on 2 checks in a row (once per episode);
#              none on the first (the handoff window or a one-off empty hc get)
#   not-started  terminal live, status null or blocked, lead never seen started, on 2 checks
#              in a row (once per episode); none on the first (a lead still starting)
#   ping-spin  working, no file changed in SPIN_MIN (once per episode)
#   ping-stalled  idle or done (turn finished), no file changed in SPIN_MIN (once per episode)
#   clear      working, idle or done, a file changed (ends the episode)
#   none       anything else: blocked, error, unknown (blocked is pinged
#              by lead-hooks.sh)
# One predecessor's verdict for a queued task (spec task-graph.md §4.2): ready, wait, landwait or cancel.
# Args: <facts: exists|status|working|type|now> <many: yes when the task has 2+ build predecessors>
# A research predecessor is satisfied when done; a build one when done, in pr, landing or landed (landed only
# when many: a fan-in builds from local main). landwait = a fan-in build predecessor done or landing,
# not yet landed (classify returns land-wait when nothing else holds the task back). Type foreign = a build in
# another repo than the build task's own: done is enough, and it never counts towards a fan-in.
# A paused predecessor (also one paused by chain start failed or can't launch) is not done: wait, it holds.
pred_verdict() {
  local exists status working type now rest many="$2"
  exists="${1%%|*}"; rest="${1#*|}"; status="${rest%%|*}"; rest="${rest#*|}"
  working="${rest%%|*}"; rest="${rest#*|}"; type="${rest%%|*}"; now="${rest#*|}"
  [ "$exists" = yes ] || { echo cancel; return; }
  # landing implies done, and build/<pred> exists: land.sh sets it only on a done build. A landed one's branch
  # may be deleted already (start_next then starts from local main)
  case "$status" in
    landed) [ "$type" != research ] || { echo wait; return; } ;;
    "done") ;;
    pr) ;;             # delivered as a pull request, not merged yet: as done
    landing) [ "$type" != research ] || { echo wait; return; } ;;
    *) echo wait; return ;;
  esac
  # stopped, never launched or cancelled (a cancelled task is done with Now cancelled...): the cancel reaches every descendant
  case "$now" in stopped*|cancelled*|*"never launched"*) echo cancel; return ;; esac
  if [ "$working" = yes ]; then echo wait; return; fi
  if [ "$type" = build ] && [ "$many" = yes ] && [ "$status" != landed ]; then echo landwait; return; fi
  echo ready
}

# The ref a build task's worktree starts from (spec §4.3). Args: <number of build predecessors in its repo> <the build
# predecessor's id, when there is one> <the ref launch-checks.sh main printed>
base_ref() {
  case "$1" in
    0) echo "$3" ;;
    1) echo "build/$2" ;;
    *) echo main ;;
  esac
}

# Whether a land wait pings (§4.5): only when the set of not-yet-landed ids differs from the last one pinged.
# Args: <last set, "" when none> <current set>
land_wait_decide() {
  if [ "$1" = "$2" ]; then echo none; else echo ping; fi
}

# Why a queued task is cancelled. Args: <predecessor exists yes|no> <its Now text>
cancel_why() {
  [ "$1" = yes ] || { echo missing; return; }
  case "$2" in
    *"never launched"*) echo "never launched" ;;
    *) echo stopped ;;
  esac
}

classify() {
  local status="" lead="" term="" prog="" recent="no" pinged="no" deadc=0 started="no" nostartc=0
  local predexists="no" predstatus="" prednow="" predworking="no" root="no" npreds=0 nbuild=0 many=no anywait=no lwait=no v rec
  local kv
  for kv in "$@"; do
    case "$kv" in
      status=*) status="${kv#*=}" ;;  lead=*)   lead="${kv#*=}" ;;
      term=*)   term="${kv#*=}" ;;    prog=*)   prog="${kv#*=}" ;;
      recent=*) recent="${kv#*=}" ;;  pinged=*) pinged="${kv#*=}" ;;
      deadc=*)  deadc="${kv#*=}" ;;  started=*) started="${kv#*=}" ;;
      nostartc=*) nostartc="${kv#*=}" ;;
      predexists=*) predexists="${kv#*=}" ;;  predstatus=*) predstatus="${kv#*=}" ;;
      prednow=*) prednow="${kv#*=}" ;;        predworking=*) predworking="${kv#*=}" ;;
      root=*) root="${kv#*=}" ;;
      pred=*) npreds=$((npreds + 1))
              case "$kv" in *"|research|"*|*"|foreign|"*) ;; *) nbuild=$((nbuild + 1)) ;; esac ;;
    esac
  done
  [ "$nbuild" -lt 2 ] || many=yes
  case "$deadc" in ''|*[!0-9]*) deadc=0 ;; esac
  case "$nostartc" in ''|*[!0-9]*) nostartc=0 ;; esac

  # 0 queued (chained): before skip, so the watcher stays alive while the predecessor is paused
  if [ "$status" = queued ]; then
    if [ "$root" = yes ]; then echo start-next; return; fi
    if [ "$npreds" -eq 0 ]; then
      v="$(pred_verdict "$predexists|$predstatus|$predworking|build|$prednow" no)"
    else
      v=ready
      for kv in "$@"; do
        case "$kv" in
          pred=*)
            case "$(pred_verdict "${kv#pred=}" "$many")" in
              cancel) v=cancel; break ;;
              wait) anywait=yes ;;
              landwait) lwait=yes ;;
            esac ;;
        esac
      done
      [ "$v" = cancel ] || { [ "$anywait" = yes ] && v=wait; }
      [ "$v" != ready ] || [ "$lwait" != yes ] || v=landwait
    fi
    case "$v" in cancel) echo chain-cancel ;; wait) echo wait ;; landwait) echo land-wait ;; *) echo start-next ;; esac
    return
  fi
  # a waiting pull request has no lead to watch; its rounds have normal phases
  if [ "$status" = pr ]; then echo pr; return; fi
  # 1 skip: finished, launching or paused task, or no lead to watch
  if [ "$status" = "done" ] || [ "$status" = landed ] || [ "$status" = landing ] || [ "$status" = launching ] || [ "$status" = paused ] || [ -z "$lead" ]; then echo skip; return; fi
  # 2 dead: the lead's terminal is gone on 2 checks in a row; on the first, wait
  if [ "$term" != live ]; then
    if [ "$deadc" -ge 2 ]; then once_per_episode "$pinged" dead; else echo none; fi
    return
  fi
  # 3 never started: live terminal, no status or blocked, never seen working; on the first check wait
  if [ "$started" != yes ] && { [ -z "$prog" ] || [ "$prog" = blocked ]; }; then
    if [ "$nostartc" -ge 2 ]; then once_per_episode "$pinged" not-started; else echo none; fi
    return
  fi
  # 4-5 working: hung without file changes, or healthy (ends the episode)
  if [ "$prog" = working ]; then
    if [ "$recent" = yes ]; then echo clear; else once_per_episode "$pinged" ping-spin; fi
    return
  fi
  # 6-7 idle or done (turn finished): stalled without file changes, or just between turns (ends the episode)
  if [ "$prog" = idle ] || [ "$prog" = "done" ]; then
    if [ "$recent" = yes ]; then echo clear; else once_per_episode "$pinged" ping-stalled; fi
    return
  fi
  # 8 blocked (started), error or unknown
  echo none
}

# ---- blocked paused tasks (pure) ---------------------------------------------------------
# The state of the task a paused task is blocked on, from the facts read_pred gathers. Input: key=value args
#   predexists yes|no   predstatus  its phase word   prednow  its Now: text
#   predlead  its Lead: name   predterm  hc .state of that terminal   predtype  build|research
#   deadc  consecutive checks with that terminal not live (dead_count)
# Output: one word. The stopped cases are chain-cancel's (Now stopped or never launched, no task.md), plus a
# lead whose terminal has been gone for 2 consecutive checks while the task is still at work (a handoff
# bumps Lead: before the successor is live, so one dead check is not stopped).
#   landed   Status landed, or done research (research never lands)
#   done     Status done, pr or landing: waiting to land
#   stopped  see above         running  anything else (queued, launching and paused included)
blocker_state() {
  local predexists="no" predstatus="" prednow="" predlead="" predterm="" predtype="" deadc=0
  local kv
  for kv in "$@"; do
    case "$kv" in
      predexists=*) predexists="${kv#*=}" ;;  predstatus=*) predstatus="${kv#*=}" ;;
      prednow=*) prednow="${kv#*=}" ;;        predlead=*) predlead="${kv#*=}" ;;
      predterm=*) predterm="${kv#*=}" ;;      predtype=*) predtype="${kv#*=}" ;;
      deadc=*) deadc="${kv#*=}" ;;
    esac
  done
  if [ "$predexists" != yes ]; then echo stopped; return; fi
  case "$predstatus" in
    done|pr|landed|landing)
      case "$prednow" in stopped*|*"never launched"*) echo stopped; return ;; esac
      if [ "$predstatus" = landed ] || { [ "$predstatus" = done ] && [ "$predtype" = research ]; }; then echo landed; else echo done; fi ;;
    queued|launching|paused) echo running ;;
    *) if [ -n "$predlead" ] && [ "$predterm" != live ] && [ "$deadc" -ge 2 ] 2>/dev/null; then echo stopped; else echo running; fi ;;
  esac
}

# What to do for a blocked paused task: resume | ask | none. Act once per (task, blocker, state), so
# `acted` yes means this state was handled. A resume needs the paused lead's terminal live and never
# follows a stopped blocker. Args: <blocker state> <On unblock mode: resume|ask|""> <paused lead live yes|no> <acted yes|no>
blocked_action() {
  local state="$1" mode="$2" leadlive="$3" acted="$4"
  if [ "$acted" = yes ]; then echo none; return; fi
  case "$state" in
    landed) if [ "$mode" = resume ] && [ "$leadlive" = yes ]; then echo resume; else echo ask; fi ;;
    stopped) echo ask ;;
    *) echo none ;;
  esac
}

# ---- impure: read one task folder -------------------------------------------------
# Args: <task dir>. Sets T_DIR T_ID T_STATUS_LINE T_STATUS T_LEAD T_PING T_RESTART
# T_TERM T_PROG T_RECENT T_SESSION, and for a queued task T_PRED T_PRED_EXISTS T_PRED_STATUS
# T_PRED_NOW T_PRED_WORKING, and for a paused task T_BLOCKED T_ONUNBLOCK T_NEXT (the facts of its blocker
# in T_PRED*). Calls hc only when there is a lead to ask about.
read_task() {
  local dir="${1%/}" task json
  task="$(< "$dir/task.md")"
  T_DIR="$dir"
  T_ID="${dir##*/}"
  T_STATUS_LINE="$(printf '%s\n' "$task" | status_line)"
  T_STATUS="$(status_word "$T_STATUS_LINE")"
  T_LEAD="$(printf '%s\n' "$task" | header_field Lead)"
  T_PING="$(printf '%s\n' "$task" | header_field Ping)"
  T_RESTART=""   # only a ping about a lead shows it, and a finished task gets none
  case "$T_STATUS" in done|landed) ;; *) T_RESTART="$(printf '%s\n' "$task" | restart_line)" ;; esac
  # the lead's hc session, for the user's attach command: legacy tasks (no Ping-session:) live in default
  T_SESSION="$HARLO_LEADS_SESSION"
  [ -n "$(task_field "$dir/task.md" Ping-session)" ] || T_SESSION=default
  T_TERM="missing"; T_PROG=""; T_RECENT="no"; T_PRED_ARGS=(); T_PRED_ROOT=no
  [ "$T_STATUS" = queued ] && read_preds "$dir"
  T_BLOCKED=""; T_ONUNBLOCK=""; T_NEXT=""
  if [ "$T_STATUS" = paused ]; then
    T_BLOCKED="$(task_field "$dir/task.md" "Blocked by")"
    if [ -n "$T_BLOCKED" ]; then
      read_pred "$dir" "Blocked by"
      T_ONUNBLOCK="$(task_field "$dir/task.md" "On unblock")"
      T_NEXT="$(task_field "$dir/task.md" Next)"
    fi
  fi
  [ -n "$T_LEAD" ] || return 0
  case "$T_STATUS" in done|landed|landing|launching|paused) return 0 ;; esac
  # hc get prints an error object (no .state) for an unknown name.
  json="$(hc_for_task "$dir/task.md" get "$T_LEAD" --json 2>/dev/null)"
  T_TERM="$(printf '%s' "$json" | jq -r '.state // "missing"' 2>/dev/null)"
  T_PROG="$(printf '%s' "$json" | jq -r '.status.state // ""' 2>/dev/null)"
  [ -n "$T_TERM" ] || T_TERM="missing"
  # skip the build worktree (node_modules, implementor edits): the lead's own files are the signal; and
  # helpers/ and timeline.*, which the lead's hooks and the log write
  [ -n "$(find "$dir" \( -path "$dir/worktree" -o -path "$dir/helpers" \) -prune -o -type f ! -name 'timeline.*' -mmin -"$SPIN_MIN" -print 2>/dev/null | head -n 1)" ] && T_RECENT="yes"
  return 0
}

# Gathers the facts of every predecessor of a queued task (After: on its Repo line, a comma-separated list
# of ids or `-`): T_PRED_ARGS (one classify `pred=` arg each), T_PRED_ROOT (yes for `-`), and the single-pred
# T_PRED* facts of the first predecessor that cancels the chain, else of the first one. Args: <task dir>
read_preds() {
  local list id culprit="" first="" ids="" nbuild=0 facts
  T_PRED_ARGS=(); T_PRED_ROOT=no; T_LANDWAIT=""
  list="$(task_field "$1/task.md" After | tr -d ' ')"
  if [ "$list" = "-" ]; then T_PRED_ROOT=yes; read_pred "$1"; return 0; fi
  for id in $(printf '%s' "$list" | tr ',' ' '); do
    [ -n "$first" ] || first="$id"
    read_pred_id "$id"
    [ "$T_PRED_TYPE" != build ] || ! other_repo "$1/task.md" "$DELEGATIONS_DIR/$id/task.md" || T_PRED_TYPE=foreign
    facts="$T_PRED_EXISTS|$T_PRED_STATUS|$T_PRED_WORKING|$T_PRED_TYPE|$T_PRED_NOW"
    T_PRED_ARGS+=("pred=$facts")
    [ "$T_PRED_TYPE" != build ] || nbuild=$((nbuild + 1))
    ids="$ids$id $facts"$'\n'
    [ -n "$culprit" ] || [ "$(pred_verdict "$T_PRED_EXISTS|$T_PRED_STATUS|$T_PRED_WORKING|$T_PRED_TYPE|$T_PRED_NOW" no)" != cancel ] || culprit="$id"
  done
  # the not-yet-landed build predecessors of a fan-in (what a land wait names)
  if [ "$nbuild" -ge 2 ]; then
    while read -r id facts; do
      [ -n "$id" ] || continue
      [ "$(pred_verdict "$facts" yes)" != landwait ] || T_LANDWAIT="${T_LANDWAIT:+$T_LANDWAIT, }$id"
    done < <(printf '%s' "$ids")
  fi
  read_pred_id "${culprit:-$first}"
  return 0
}

# Gathers the predecessor facts of a queued task with a single After: id, or the blocker facts of a
# paused one (Blocked by:), into T_PRED T_PRED_EXISTS T_PRED_STATUS T_PRED_NOW T_PRED_WORKING
# T_PRED_TYPE T_PRED_LEAD T_PRED_TERM (the lead terminal's hc .state, missing when unknown).
# Args: <task dir> [<header field, default After>]
read_pred() {
  read_pred_id "$(task_field "$1/task.md" "${2:-After}")"
}

# The facts of one predecessor, see read_pred. Args: <task id>
read_pred_id() {
  local pred_md pred_line pred_lead="" json
  T_PRED="$1"
  T_PRED_EXISTS=no; T_PRED_STATUS=""; T_PRED_NOW=""; T_PRED_WORKING=no
  T_PRED_TYPE=""; T_PRED_LEAD=""; T_PRED_TERM=missing
  pred_md="$DELEGATIONS_DIR/$T_PRED/task.md"
  [ -n "$T_PRED" ] && [ -f "$pred_md" ] || return 0
  T_PRED_EXISTS=yes
  pred_line="$(status_line < "$pred_md")"
  T_PRED_STATUS="$(status_word "$pred_line")"
  T_PRED_NOW="${pred_line#*Now: }"; T_PRED_NOW="${T_PRED_NOW%% | *}"
  [ "$T_PRED_NOW" != "$pred_line" ] || T_PRED_NOW=""
  T_PRED_TYPE="$(header_field Type < "$pred_md")"
  pred_lead="$(header_field Lead < "$pred_md")"
  T_PRED_LEAD="$pred_lead"
  [ -n "$pred_lead" ] || return 0
  json="$(hc_for_task "$pred_md" get "$pred_lead" --json 2>/dev/null)"
  T_PRED_TERM="$(printf '%s' "$json" | jq -r '.state // "missing"' 2>/dev/null)"
  [ -n "$T_PRED_TERM" ] || T_PRED_TERM=missing
  [ "$T_PRED_TERM" = live ] \
    && [ "$(printf '%s' "$json" | jq -r '.status.state // ""' 2>/dev/null)" = working ] \
    && T_PRED_WORKING=yes
  return 0
}

# ---- impure: carry out one action ---------------------------------------------------
# Args: <action> (from classify). Uses the T_* facts of the task just read.
# Returns 0 when the ping went out, 1 when there is no Ping: or ping.sh refused, so a caller that records
# "pinged" (`ping ... && echo > rec`) retries on the next cycle.
ping() {
  local text="$1"
  if [ -z "$T_PING" ]; then
    echo "$(date '+%F %T') $T_ID: no Ping: in task.md, cannot send: $text" >&2
    return 1
  fi
  if bash "$(dirname "${BASH_SOURCE[0]}")/ping.sh" "$T_ID" "$text" >/dev/null; then
    touch "$WATCH_DIR/$T_ID.pinged"
    echo "$(date '+%F %T') $T_ID: pinged $T_PING: $text"
  else
    echo "$(date '+%F %T') $T_ID: ping.sh to $T_PING refused: $text" >&2
    return 1
  fi
}

# Wakes the lead of the task just read when helpers.sh finds a silent or long-running helper: a message into
# its terminal, nothing to the user. Never a lead with a question or a permission prompt open (blocked), and
# helper_findings is quiet while the lead is in a turn: hc says working also while only a helper runs.
# `.watch/<id>.helpers` is written only after a send that worked, so a failed one is retried.
helper_check() {
  local rec="$WATCH_DIR/$T_ID.helpers" msg
  [ "$T_TERM" = live ] || return 0
  case "$T_PROG" in working|idle|done) ;; *) return 0 ;; esac
  msg="$(helper_findings "$T_DIR/helpers/$T_LEAD" "$(date +%s)" "$HELPER_SILENT_MIN" "$HELPER_LONG_MIN" "$rec" "$rec.new")"
  if [ -n "$msg" ]; then
    if hc_for_task "$T_DIR/task.md" send "$T_LEAD" "$msg" >/dev/null 2>&1; then
      mv "$rec.new" "$rec"
      echo "$(date '+%F %T') $T_ID: woke $T_LEAD: $(printf '%s' "$msg" | tr '\n' ' ')"
    else
      echo "$(date '+%F %T') $T_ID: could not send the helper message to $T_LEAD" >&2
    fi
  fi
  rm -f "$rec.new"
}

# Acts on a paused task blocked on another task (T_BLOCKED, T_ONUNBLOCK, T_NEXT and the blocker facts
# T_PRED* just read). The record `.watch/<id>.blocked` ("<blocker> <state>") makes it once per blocker
# state, and a new `Blocked by:` value acts afresh; it is written only after the message or ping went
# out, so a failure retries on the next cycle. Keeps the watcher alive (ACTIVE=1) until it has acted.
blocked_cycle() {
  local state mode msg="" leadlive=no acted=no action text rec="$WATCH_DIR/$T_ID.blocked" next="${T_NEXT:--}"
  local deadf="$WATCH_DIR/$T_ID.blockdead" deadc prev=""
  [ -f "$deadf" ] && prev="$(cat "$deadf")"
  deadc="$(dead_count "$prev" "$T_PRED_TERM")"
  echo "$deadc" > "$deadf"
  state="$(blocker_state deadc="$deadc" predexists="$T_PRED_EXISTS" predstatus="$T_PRED_STATUS" prednow="$T_PRED_NOW" \
    predlead="$T_PRED_LEAD" predterm="$T_PRED_TERM" predtype="$T_PRED_TYPE")"
  mode="${T_ONUNBLOCK%% *}"
  if [ "$mode" = resume ]; then
    msg="${T_ONUNBLOCK#resume}"; msg="${msg#"${msg%%[! ]*}"}"; msg="${msg%\"}"; msg="${msg#\"}"
    [ -n "$msg" ] || mode=ask
  fi
  [ "$next" != - ] || next="answer the ping"
  [ -f "$rec" ] && [ "$(cat "$rec")" = "$T_BLOCKED $state" ] && acted=yes
  if [ "$state" = landed ] && [ "$mode" = resume ] && [ "$acted" = no ] \
    && [ "$(hc_for_task "$T_DIR/task.md" get "$T_LEAD" --json 2>/dev/null | jq -r '.state // ""' 2>/dev/null)" = live ]; then
    leadlive=yes
  fi
  action="$(blocked_action "$state" "$mode" "$leadlive" "$acted")"
  [ "$acted" = yes ] || ACTIVE=1
  case "$action" in
    resume)
      if hc_for_task "$T_DIR/task.md" send "$T_LEAD" "$msg" >/dev/null 2>&1; then
        echo "$T_BLOCKED $state" > "$rec"
        echo "$(date '+%F %T') $T_ID: $T_BLOCKED landed, resumed $T_LEAD: $msg"
      else
        echo "$(date '+%F %T') $T_ID: could not send the resume message to $T_LEAD" >&2
      fi ;;
    ask)
      if [ "$state" = landed ]; then text="blocker landed: $T_BLOCKED landed, $T_ID waits for you. Next: $next"
      else text="blocker stopped: $T_BLOCKED stopped, $T_ID is paused on it. Next: $next"; fi
      ping "$text" && echo "$T_BLOCKED $state" > "$rec" && timeline_asked "$T_DIR" ;;
  esac
}

# rm -f, but starts rm only when one of the files is there: most tasks have none, every check. Args: <file>...
drop_files() {
  local file
  for file in "$@"; do
    [ ! -e "$file" ] || { rm -f "$@"; return; }
  done
}

# Outside a blocked pause: keeps the record `.watch/<id>.blocked` while task.md still names the blocker
# it was written for, so stale `Blocked by:` lines never act twice; removes it (and the dead count)
# when the line is gone or names another blocker.
forget_blocked_unless_same() {
  local rec="$WATCH_DIR/$T_ID.blocked" cur
  cur="$(task_field "$T_DIR/task.md" "Blocked by")"
  if [ -n "$cur" ] && [ -f "$rec" ] && [ "$(cut -d' ' -f1 "$rec")" = "$cur" ]; then return 0; fi
  drop_files "$rec" "$WATCH_DIR/$T_ID.blockdead"
}

# Replaces the Status: line of the task just read, through task-field.sh (lock, tmp, mv). Args: <phase> <Now text> <Next text> [<Blocked on>]
set_status() {
  local line="Status: $1 | Now: $2 | Next: $3 | Blocked on: ${4:--} | Updated: $(date '+%Y-%m-%d %H:%M')"
  bash "$(dirname "${BASH_SOURCE[0]}")/task-field.sh" set-line "$T_DIR/task.md" Status "$line"
}

# The cleanup of a task that ended without a lead. The end stands whatever it says, so it is only logged.
clean_up() {
  local out
  out="$(DELEGATIONS_DIR="$DELEGATIONS_DIR" bash "$(dirname "${BASH_SOURCE[0]}")/cleanup.sh" run "$T_ID" 2>&1)" || true
  [ -z "$out" ] || printf '%s\n' "$out" | sed "s/^/$(date '+%F %T') $T_ID: /"
}

# True when the task was dropped while its start ran (Status done): then it is cleaned up, not paused or launched.
dropped_meanwhile() {
  [ "$(status_word "$(status_line < "$T_DIR/task.md")")" = "done" ] || return 1
  echo "$(date '+%F %T') $T_ID: dropped while it was starting, not launched"
  clean_up
}

# Chain start failed: pause the task so it never loops, ping the user. Args: <short error>
chain_failed() {
  ! dropped_meanwhile || return 0
  local err
  err="$(printf '%s' "$1" | head -n 1 | tr '|' '/' | cut -c1-100)"
  set_status paused "chain start failed: $err" "-"
  ping "chain start failed: $T_ID after $T_PRED: $err"
}

# Adds `- <pred>: <its report, report_path>` to the `## Inputs` section of a task.md (made when
# missing, a line already there is kept once), copy then mv like task-field.sh. Args: <task.md> <pred id>
add_input() {
  local md="$1" line tmp
  line="- $2: $(report_path "$DELEGATIONS_DIR/$2")"
  grep -qxF -- "$line" "$md" && return 0
  tmp="$md.tmp.$$"
  if grep -q '^## Inputs[[:space:]]*$' "$md"; then
    awk -v line="$line" '
      function flush() { if (held) { print line; held = 0 } printf "%s", blanks; blanks = "" }
      /^## / { if (inin) flush(); inin = ($0 ~ /^## Inputs[ \t]*$/); if (inin) held = 1 }
      inin && !/^## / { if ($0 ~ /^[ \t]*$/) { blanks = blanks $0 "\n"; next } else { printf "%s", blanks; blanks = "" } }
      { print }
      END { if (inin) flush() }' "$md" > "$tmp"
  else
    { cat "$md"; printf '\n## Inputs\n%s\n' "$line"; } > "$tmp"
  fi
  mv "$tmp" "$md"
}

# Starts a queued task whose predecessors are ready: a research predecessor's report is added to `## Inputs`;
# a build task gets its worktree from base_ref (§4.3) and the repo's worktree setup (worktree-setup.sh; a
# failure pauses the task, no launch), then Lead: and Status are written and launch.sh runs.
start_next() {
  local type repo worktree out base id preds nbuild origin_ref=""
  type="$(header_field Type < "$T_DIR/task.md")"
  for id in $(pred_ids "$T_DIR/task.md"); do
    [ "$(header_field Type < "$DELEGATIONS_DIR/$id/task.md")" != research ] || add_input "$T_DIR/task.md" "$id" \
      || { chain_failed "could not write ## Inputs in task.md"; return; }
  done
  if [ "$type" = build ]; then
    repo="$(task_field "$T_DIR/task.md" Repo)"; worktree="$(task_field "$T_DIR/task.md" Worktree)"
    preds="$(repo_preds "$T_DIR/task.md" "$DELEGATIONS_DIR")"; nbuild="$(printf '%s' "$preds" | grep -c .)"
    if [ "$nbuild" -eq 0 ]; then
      out="$(bash "$(dirname "${BASH_SOURCE[0]}")/launch-checks.sh" main "$repo" 2>&1)" \
        || { chain_failed "fetch main: $out"; return; }
      origin_ref="$(printf '%s\n' "$out" | sed -n 's/^base: //p' | tail -n 1)"
    fi
    base="$(base_ref "$nbuild" "$preds" "$origin_ref")"
    # a landed predecessor whose branch is deleted already: its commits are on local main
    [ "$nbuild" -ne 1 ] || [ -n "$(chain_pred "$T_DIR/task.md" "$DELEGATIONS_DIR")" ] || base=main
    out="$(git -C "$repo" worktree add -b "build/$T_ID" "$worktree" "$base" 2>&1)" \
      || { chain_failed "worktree add: $out"; return; }
    out="$(bash "$(dirname "${BASH_SOURCE[0]}")/worktree-setup.sh" "$repo" "$worktree" "$T_DIR/setup.log" 2>&1)" \
      || { ! dropped_meanwhile || return 0
           set_status paused "can't launch: worktree setup failed" "fix the repo's setup, then retry"
           ping "can't launch: $T_ID after $T_PRED: worktree setup failed (log: $T_DIR/setup.log)"; return; }
  fi
  [ -f "$T_DIR/launch.sh" ] || { chain_failed "no launch.sh in $T_DIR"; return; }
  ! dropped_meanwhile || return 0
  bash "$(dirname "${BASH_SOURCE[0]}")/task-field.sh" set "$T_DIR/task.md" Lead "t-$T_ID" \
    && set_status plan "chain start after $T_PRED" plan \
    || { ping "chain start failed: $T_ID after $T_PRED: could not write task.md (see the watcher log)"; return; }
  out="$(bash "$T_DIR/launch.sh" 2>&1)" || { chain_failed "launch.sh exit $?: $out"; return; }
  echo "$(date '+%F %T') $T_ID: chain started after $T_PRED"
}

# Cancels a queued task whose predecessor was stopped, never launched, cancelled or is gone.
chain_cancel() {
  local why
  why="$(cancel_why "$T_PRED_EXISTS" "$T_PRED_NOW")"
  set_status done "cancelled, $T_PRED $why, never launched" "-"
  clean_up
  ping "chain cancelled: $T_ID, $T_PRED $why, never launched"
}

# A fan-in waiting for the user to land its build predecessors (§4.5): Now says which, one ping per set of
# ids (kept in <id>.landwait, written after the ping went out so a failure retries). Status stays queued.
land_wait() {
  local rec="$WATCH_DIR/$T_ID.landwait" last=""
  [ -f "$rec" ] && last="$(cat "$rec")"
  [ "$(land_wait_decide "$last" "$T_LANDWAIT")" = ping ] || return 0
  set_status queued "waits for you to land $T_LANDWAIT" "a land"
  ping "$T_ID waits for you to land $T_LANDWAIT" && printf '%s\n' "$T_LANDWAIT" > "$rec"
}

act() {
  local action="$1" base="$WATCH_DIR/$T_ID"
  case "$action" in
    skip|pr)        drop_files "$base.pinged" "$base.dead" "$base.nostart" "$base.started" ;;
    clear)          rm -f "$base.pinged" "$base.dead" "$base.nostart" ;;
    dead|ping-spin|ping-stalled|not-started) ping "$(ping_text "$action" "$T_ID" "$T_STATUS_LINE" "$T_RESTART" "$T_LEAD" "$T_SESSION")" ;;
    start-next)     rm -f "$base.landwait"; start_next ;;
    chain-cancel)   chain_cancel ;;
    land-wait)      land_wait ;;
    wait|none)      : ;;
    *)              echo "$(date '+%F %T') $T_ID: unknown action '$action'" >&2 ;;
  esac
}

# ---- impure: consecutive dead checks, kept in <id>.dead -----------------------------
# Prints the new count.
count_dead() {
  local file="$WATCH_DIR/$T_ID.dead" prev=""
  [ -f "$file" ] && prev="$(cat "$file")"
  dead_count "$prev" "$T_TERM" | tee "$file"
}

# ---- impure: never-started tracking, kept in <id>.started and <id>.nostart ----------
# Records the lead name once it is seen working, idle or done, so a new lead
# name after a handoff starts fresh. Prints yes|no: was this lead seen started.
lead_started() {
  local file="$WATCH_DIR/$T_ID.started"
  case "$T_PROG" in working|idle|done) [ "$T_TERM" = live ] && printf '%s' "$T_LEAD" > "$file" ;; esac
  if [ -f "$file" ] && [ "$(cat "$file")" = "$T_LEAD" ]; then echo yes; else echo no; fi
}

# Prints the new consecutive never-started count.
count_nostart() {
  local file="$WATCH_DIR/$T_ID.nostart" prev=""
  [ -f "$file" ] && prev="$(cat "$file")"
  nostart_count "$prev" "$T_TERM" "$T_PROG" "$1" | tee "$file"
}

# Waits <secs> while reading and discarding stdin, so hc notes typed into this
# terminal never fill the pty input. read returns 1 on timeout and on EOF alike
# (bash 3.2); on EOF the rest of the interval is slept, so a closed stdin is no
# busy loop. A fraction of a second (the tests' short tick) is only slept, with
# no drain: bash 3.2 read -t takes integers.
wait_draining() {
  case "$1" in *.*) sleep "$1"; return 0 ;; esac
  local end=$(( $(date +%s) + $1 )) left
  while left=$(( end - $(date +%s) )); [ "$left" -gt 0 ]; do
    read -t "$left" -r _ && continue
    left=$(( end - $(date +%s) ))
    [ "$left" -gt 0 ] && sleep "$left"
  done
  return 0
}

# The sweep that closes the leads of done tasks and starts their scorecards. His
# UserPromptSubmit hook runs it too, but it never fires for tasks the board started
# (/delegate runs headless there), so the watcher runs it once per cycle. Running it
# twice is harmless. Its stdout goes to stderr (the log stays the watcher's own) and its
# failure is ignored: it must never stop the watcher's loop.
CLOSE_DONE_LEADS_SH="${CLOSE_DONE_LEADS_SH:-$(dirname "${BASH_SOURCE[0]}")/close-done-leads.sh}"
sweep_done_leads() {
  bash "$CLOSE_DONE_LEADS_SH" --sweep </dev/null >&2 || true
  return 0
}

# One watcher pass over every task: read, classify, act; then the done-leads sweep. Sets
# ACTIVE to 1 when any task still needs watching, else 0. Never returns non-zero.
# Ready ids in start order: stdin lines `<Created>\t<id>`, oldest Created first, ties by id.
ready_order() {
  sort -t "$(printf '\t')" -k1,1 -k2,2 | cut -f2-
}

# The lead cap (task-graph.md §4.4). Args: <live leads> <cap>; stdin the ready ids, oldest first. Prints
# `start <id>` while the count is below the cap (each start counts), then `wait <id>`.
cap_decide() {
  local count="$1" cap="$2" id
  while read -r id; do
    [ -n "$id" ] || continue
    if [ "$count" -lt "$cap" ]; then echo "start $id"; count=$((count + 1)); else echo "wait $id"; fi
  done
}

# Prints the number of live terminals labelled role=lead in the leads session (any starter counts); fails
# when hc or its answer is unreadable, so the caller starts nothing blind.
live_lead_count() {
  local json
  json="$(hc_leads ls --json --label role=lead 2>/dev/null)" || return 1
  printf '%s' "$json" | jq -er '[.terminals[] | select(.state == "live")] | length' 2>/dev/null
}

# Starts the ready tasks (dirs, one per line on stdin, in start order) within MAX_LEADS; a task over the
# cap stays queued and gets `Now: waiting for a lead slot` once. Leads started elsewhere are only counted.
start_ready() {
  local dirs count line verb id dir
  dirs="$(cat)"
  [ -n "$dirs" ] || return 0
  count="$(live_lead_count)" || { echo "$(date '+%F %T') cannot count live leads, starting none" >&2; return 0; }
  printf '%s\n' "$dirs" | cap_decide "$count" "$MAX_LEADS" | while read -r verb id; do
    dir="$DELEGATIONS_DIR/$id"
    read_task "$dir"
    if [ "$verb" = start ]; then act start-next
    else
      case "$T_STATUS_LINE" in *"Now: waiting for a lead slot |"*) ;; *) set_status queued "waiting for a lead slot" "a lead slot" ;; esac
    fi
  done
}

# Succeeds while a role=intake terminal is live; asks hc once per check cycle (INTAKE_LIVE caches it).
intake_live() {
  if [ -z "${INTAKE_LIVE:-}" ]; then
    local n
    n="$(hc_leads ls --json --label role=intake 2>/dev/null | jq -r '[.terminals[] | select(.state == "live")] | length' 2>/dev/null)"
    [ "${n:-0}" -gt 0 ] && INTAKE_LIVE=yes || INTAKE_LIVE=no
  fi
  [ "$INTAKE_LIVE" = yes ]
}

check_cycle() {
  local dir action pinged deadc started nostartc ready=""
  ACTIVE=0; INTAKE_LIVE=""
  for dir in "$DELEGATIONS_DIR"/*/; do
    [ -f "$dir/task.md" ] || continue
    read_task "$dir"
    # a Status that no script and no lead hook logged
    case "$T_STATUS" in done|landed) ;; *) timeline_sync "${dir%/}/task.md" late ;; esac
    pinged="no"; deadc=0; started="no"; nostartc=0
    if [ -n "$T_LEAD" ] && [ "$T_STATUS" != "done" ] && [ "$T_STATUS" != landed ] \
      && [ "$T_STATUS" != landing ] && [ "$T_STATUS" != launching ] && [ "$T_STATUS" != paused ] && [ "$T_STATUS" != pr ]; then
      deadc="$(count_dead)"
      started="$(lead_started)"
      nostartc="$(count_nostart "$started")"
      [ -f "$WATCH_DIR/$T_ID.pinged" ] && pinged="yes"
    fi
    action="$(classify status="$T_STATUS" lead="$T_LEAD" term="$T_TERM" prog="$T_PROG" \
      recent="$T_RECENT" pinged="$pinged" deadc="$deadc" started="$started" nostartc="$nostartc" \
      predexists="${T_PRED_EXISTS:-no}" predstatus="${T_PRED_STATUS:-}" prednow="${T_PRED_NOW:-}" predworking="${T_PRED_WORKING:-no}" root="${T_PRED_ROOT:-no}" \
      ${T_PRED_ARGS[@]+"${T_PRED_ARGS[@]}"})"
    if [ "$action" = start-next ] && [ ! -f "$dir/launch.sh" ] && intake_live; then
      # the intake is still writing this task's contract and launch.sh: hold it, off the lead cap
      case "$T_STATUS_LINE" in *"Now: waiting for its intake |"*) ;; *) set_status queued "waiting for its intake" "its launch.sh" ;; esac
    elif [ "$action" = start-next ]; then
      ready="$ready$(printf '%s\t%s' "$(header_field Created < "$dir/task.md")" "$T_ID")"$'\n'
    else act "$action"; fi
    # only a lead that is being watched: none for a queued, finished, paused or waiting task
    case "$action" in skip|pr|start-next|chain-cancel|land-wait|wait) ;; *) helper_check ;; esac
    [ "$action" = skip ] || ACTIVE=1
    # a paused round of a pull request goes on with a publish, which only the watcher starts
    if [ "$T_STATUS" = paused ] && [ -n "$(own_line "$T_DIR/task.md" "PR round")" ]; then ACTIVE=1; fi
    if [ "$T_STATUS" = paused ] && [ -n "$T_BLOCKED" ]; then blocked_cycle; else forget_blocked_unless_same; fi
  done
  [ -z "$ready" ] || printf '%s' "$ready" | ready_order | start_ready
  pr_jobs_open && ACTIVE=1
  sweep_done_leads
  return 0
}

# ---- the intake queue (docs/delegation/intake-queue.md) -------------------------------
DISPATCH_SH="${DISPATCH_SH:-$(dirname "${BASH_SOURCE[0]}")/dispatch.sh}"

# Start the intakes of the pending Requests. The watcher is the one dispatcher.
# Output goes to stderr and a failure is ignored: it must never stop the watcher's loop.
run_dispatch() {
  bash "$DISPATCH_SH" </dev/null >&2 || true
  return 0
}

# Remove the finished role=intake terminals that exited 0 and left their task (DELEGATIONS_DIR/<id>/task.md,
# the id being the name without `intake-`), by address (names are not unique over time). A non-zero exit
# stays, and so does an exit 0 that made no task: the board shows both with their output. Never fails.
reap_intakes() {
  local name addr
  hc_leads ls --json --all --label role=intake 2>/dev/null \
    | jq -r '.terminals[] | select(.state != "live" and .exit_code == 0) | [.name // "", .address // ""] | @tsv' 2>/dev/null \
    | while IFS=$'\t' read -r name addr; do
        [ -n "$addr" ] && [ -f "$DELEGATIONS_DIR/${name#intake-}/task.md" ] || continue
        hc_leads rm "$addr" >/dev/null 2>&1 || true
      done
  return 0
}

# Succeed while the intake keeps the watcher alive: a Request is pending in INTAKE_DIR (not in
# sent/), or a headless intake is running.
intake_busy() {
  local f live
  for f in "$INTAKE_DIR"/*.md; do
    [ -f "$f" ] && return 0
  done
  live="$(hc_leads ls --json --label role=intake 2>/dev/null | jq -r '[.terminals[] | select(.state == "live")] | length' 2>/dev/null)"
  [ "${live:-0}" -gt 0 ]
}

# Succeed when the watcher may leave: it takes the intake lock, looks at the queue once more and,
# when nothing is pending, keeps the lock and returns (the caller exits at once: the lock's dead
# owner tells request.sh that a watcher left, so it starts a new one even while hc still lists this
# terminal as live). A request.sh that holds the lock is publishing: wait for it, then look again.
# Fail (stay alive) when a Request is pending or the lock cannot be had.
idle_exit_ok() {
  intake_lock_acquire watcher 30 || return 1
  if intake_busy; then
    intake_lock_release
    return 1
  fi
  return 0
}

# Succeed when the checks on tasks are due: CHECK_EVERY_MIN after the last one. Args: <last epoch> <now epoch>
check_due() {
  [ $(( $2 - $1 )) -ge $(( CHECK_EVERY_MIN * 60 )) ]
}

# ---- reload (docs/delegation/long-running.md §3.6, Reload) -----------------------------
SEEN_SUM="$LOADED_SUM"   # the code on disk at the previous tick
REPORTED_SUM=""          # changed code that did not load and was reported

# What to do about the code on disk: none | wait | load. A change must look the same on two ticks in a row, so a
# landing that is still writing files is never loaded halfway. Args: <loaded> <on disk> <previous tick>
reload_step() {
  if [ "$2" = "$1" ]; then echo none
  elif [ "$2" != "$3" ]; then echo wait
  else echo load; fi
}

# Replaces this process with the changed code (exec: same pid, terminal, children and stdin). Everything but the
# time of the last check is in files, so that is the one thing handed over. First a child process loads the code:
# a syntax error, a missing file or a cut-off one (no call of main) keeps the old code running. It is tried again on
# every tick, because the fix may be a file this process does not know yet. Args: <last check epoch>
reload_if_changed() {
  local sum step err
  sum="$(code_sum)"
  step="$(reload_step "$LOADED_SUM" "$sum" "$SEEN_SUM")"
  SEEN_SUM="$sum"
  [ "$step" = load ] || return 0
  # shellcheck disable=SC2016  # expands in the child
  if err="$("$BASH" -c '. "$1" && { grep -q "^ *main " "$1" || { echo "no call of main"; exit 1; }; }' reload-check "$WATCH_CODE_DIR/delegation-watch.sh" 2>&1 </dev/null)"; then
    [ "$(code_sum)" = "$sum" ] || return 0   # changed again during the trial: the next ticks look at it
    echo "$(date '+%F %T') delegation-watch: code changed, reloading"
    exec "$BASH" "$WATCH_CODE_DIR/delegation-watch.sh" "$1"
  fi
  [ "$sum" != "$REPORTED_SUM" ] || return 0
  REPORTED_SUM="$sum"
  echo "$(date '+%F %T') delegation-watch: changed code does not load, keeping the old code: $(printf '%s\n' "$err" | head -n 1)" >&2
}

# ---- main loop -----------------------------------------------------------------------
# Waits first: /delegate starts the watcher just before it launches the lead.
# Args: [<epoch of the last check>], given by a reload so the next check stays on time.
main() {
  # Without jq every lead would read as missing and get a false dead ping.
  if ! command -v hc >/dev/null || ! command -v jq >/dev/null; then
    echo "delegation-watch needs hc and jq on PATH" >&2; exit 1
  fi
  mkdir -p "$WATCH_DIR" || exit 1
  local last now
  echo "$(date '+%F %T') delegation-watch: checking $DELEGATIONS_DIR every $CHECK_EVERY_MIN min, dispatching $INTAKE_DIR every $DISPATCH_EVERY_SEC s"
  last="${1:-$(date +%s)}"
  while true; do
    reload_if_changed "$last"
    wait_draining "$DISPATCH_EVERY_SEC"
    run_dispatch
    reap_intakes
    pr_tick
    now="$(date +%s)"
    check_due "$last" "$now" || continue
    last="$now"
    check_cycle
    if [ "$ACTIVE" -eq 0 ] && ! intake_busy && idle_exit_ok; then
      echo "$(date '+%F %T') delegation-watch: no active task, exiting"
      exit 0
    fi
  done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
