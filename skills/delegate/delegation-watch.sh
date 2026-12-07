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
# terminal. It exits when no task is active (Lead: set, Status not done/paused).
#
# The other checks run from hooks at their event:
#   cap and no progress  handoff-gate.sh (PreToolUse on the lead's handoff `hc run`)
#   handoff leftovers    lead-hooks.sh start (SessionStart of the successor lead)
#   blocked              lead-hooks.sh blocked (Notification permission_prompt)
#   done-lead cleanup    close-done-leads.sh (/delegate skill's UserPromptSubmit hook)
# A lead that stops with a recent file change needs no ping: /goal keeps it going.
#
# Shape: read_task (impure) -> classify (pure, one action word) -> act (impure).
# Sourcing this file only defines the functions; main runs only when executed,
# so test-delegation-watch.sh can drive classify with fixture values.

set -u

# ---- config (override any of these with an env var of the same name) --------
CHECK_EVERY_MIN="${CHECK_EVERY_MIN:-5}"            # loop interval
SPIN_MIN="${SPIN_MIN:-30}"                         # working or idle, no file changed this long => ping
DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
WATCH_DIR="${WATCH_DIR:-$DELEGATIONS_DIR/.watch}"  # <id>.pinged, <id>.dead (consecutive dead checks),
                                                   # <id>.nostart (consecutive never-started checks), <id>.started (lead name seen started)

# ---- pure parsers (stdin = task.md) -------------------------------------------
# status_line, status_word and header_field live in handoff-gate.sh.
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || { echo "cannot source handoff-gate.sh" >&2; exit 1; }
# hc_for_task, task_field, HARLO_LEADS_SESSION live in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || { echo "cannot source hc-session.sh" >&2; exit 1; }

# Print the first command line of the `## Restart` section (the `(...)` hint
# line and blank lines are skipped). Prints nothing if there is none.
restart_line() {
  awk '
    /^## / { in_sec = ($0 ~ /^## Restart/); next }
    in_sec && NF && !/^\(/ { print; exit }'
}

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

# ---- classify (pure) -------------------------------------------------------------
# Input: key=value args (later keys win, so callers can override a base set):
#   status  phase word from Status:          lead    Lead: name ("" = none)
#   term    hc .state: live|finished|missing prog    hc .status.state ("" = null)
#   recent  yes|no, a task-folder file changed in SPIN_MIN
#   pinged  yes|no, a ping was sent this episode
#   deadc   consecutive checks with the terminal not live (from dead_count)
#   started yes|no, this lead was seen working, idle or done    nostartc  consecutive never-started checks (from nostart_count)
# Output: one word, first matching row of the §3.6 state table:
#   skip       Status done or paused, or no Lead:
#   dead       terminal not live on 2 checks in a row (once per episode);
#              none on the first (the handoff window or a one-off empty hc get)
#   not-started  terminal live, status null or blocked, lead never seen started, on 2 checks
#              in a row (once per episode); none on the first (a lead still starting)
#   ping-spin  working, no file changed in SPIN_MIN (once per episode)
#   ping-stalled  idle or done (turn finished), no file changed in SPIN_MIN (once per episode)
#   clear      working, idle or done, a file changed (ends the episode)
#   none       anything else: blocked, error, unknown (blocked is pinged
#              by lead-hooks.sh)
classify() {
  local status="" lead="" term="" prog="" recent="no" pinged="no" deadc=0 started="no" nostartc=0
  local kv
  for kv in "$@"; do
    case "$kv" in
      status=*) status="${kv#*=}" ;;  lead=*)   lead="${kv#*=}" ;;
      term=*)   term="${kv#*=}" ;;    prog=*)   prog="${kv#*=}" ;;
      recent=*) recent="${kv#*=}" ;;  pinged=*) pinged="${kv#*=}" ;;
      deadc=*)  deadc="${kv#*=}" ;;  started=*) started="${kv#*=}" ;;
      nostartc=*) nostartc="${kv#*=}" ;;
    esac
  done
  case "$deadc" in ''|*[!0-9]*) deadc=0 ;; esac
  case "$nostartc" in ''|*[!0-9]*) nostartc=0 ;; esac

  # 1 skip: finished or paused task, or no lead to watch
  if [ "$status" = "done" ] || [ "$status" = paused ] || [ -z "$lead" ]; then echo skip; return; fi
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

# ---- impure: read one task folder -------------------------------------------------
# Args: <task dir>. Sets T_ID T_STATUS_LINE T_STATUS T_LEAD T_PING T_RESTART
# T_TERM T_PROG T_RECENT T_SESSION. Calls hc only when there is a lead to ask about.
read_task() {
  local dir="${1%/}" task json
  task="$(cat "$dir/task.md")"
  T_ID="$(basename "$dir")"
  T_STATUS_LINE="$(printf '%s\n' "$task" | status_line)"
  T_STATUS="$(status_word "$T_STATUS_LINE")"
  T_LEAD="$(printf '%s\n' "$task" | header_field Lead)"
  T_PING="$(printf '%s\n' "$task" | header_field Ping)"
  T_RESTART="$(printf '%s\n' "$task" | restart_line)"
  # the lead's hc session, for the user's attach command: legacy tasks (no Ping-session:) live in default
  T_SESSION="$HARLO_LEADS_SESSION"
  [ -n "$(task_field "$dir/task.md" Ping-session)" ] || T_SESSION=default
  T_TERM="missing"; T_PROG=""; T_RECENT="no"
  [ -n "$T_LEAD" ] || return 0
  [ "$T_STATUS" = "done" ] || [ "$T_STATUS" = paused ] && return 0
  # hc get prints an error object (no .state) for an unknown name.
  json="$(hc_for_task "$dir/task.md" get "$T_LEAD" --json 2>/dev/null)"
  T_TERM="$(printf '%s' "$json" | jq -r '.state // "missing"' 2>/dev/null)"
  T_PROG="$(printf '%s' "$json" | jq -r '.status.state // ""' 2>/dev/null)"
  [ -n "$T_TERM" ] || T_TERM="missing"
  # skip the build worktree (node_modules, implementor edits): the lead's own files are the signal
  [ -n "$(find "$dir" -path "$dir/worktree" -prune -o -type f -mmin -"$SPIN_MIN" -print 2>/dev/null | head -n 1)" ] && T_RECENT="yes"
  return 0
}

# ---- impure: carry out one action ---------------------------------------------------
# Args: <action> (from classify). Uses the T_* facts of the task just read.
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
  fi
}

act() {
  local action="$1" base="$WATCH_DIR/$T_ID"
  case "$action" in
    skip)           rm -f "$base.pinged" "$base.dead" "$base.nostart" "$base.started" ;;
    clear)          rm -f "$base.pinged" "$base.dead" "$base.nostart" ;;
    dead|ping-spin|ping-stalled|not-started) ping "$(ping_text "$action" "$T_ID" "$T_STATUS_LINE" "$T_RESTART" "$T_LEAD" "$T_SESSION")" ;;
    none)           : ;;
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

# Waits <secs> (whole seconds: bash 3.2 read -t takes integers) while reading
# and discarding stdin, so hc notes typed into this terminal never fill the
# pty input. read returns 1 on timeout and on EOF alike (bash 3.2); on EOF the
# rest of the interval is slept, so a closed stdin is no busy loop.
wait_draining() {
  local end=$(( $(date +%s) + $1 )) left
  while left=$(( end - $(date +%s) )); [ "$left" -gt 0 ]; do
    read -t "$left" -r _ && continue
    left=$(( end - $(date +%s) ))
    [ "$left" -gt 0 ] && sleep "$left"
  done
  return 0
}

# ---- main loop -----------------------------------------------------------------------
# Waits first: /delegate starts the watcher just before it launches the lead.
main() {
  # Without jq every lead would read as missing and get a false dead ping.
  if ! command -v hc >/dev/null || ! command -v jq >/dev/null; then
    echo "delegation-watch needs hc and jq on PATH" >&2; exit 1
  fi
  mkdir -p "$WATCH_DIR" || exit 1
  local dir action active pinged deadc started nostartc
  echo "$(date '+%F %T') delegation-watch: checking $DELEGATIONS_DIR every $CHECK_EVERY_MIN min"
  while true; do
    wait_draining $((CHECK_EVERY_MIN * 60))
    active=0
    for dir in "$DELEGATIONS_DIR"/*/; do
      [ -f "$dir/task.md" ] || continue
      read_task "$dir"
      pinged="no"; deadc=0; started="no"; nostartc=0
      if [ -n "$T_LEAD" ] && [ "$T_STATUS" != "done" ] && [ "$T_STATUS" != paused ]; then
        deadc="$(count_dead)"
        started="$(lead_started)"
        nostartc="$(count_nostart "$started")"
        [ -f "$WATCH_DIR/$T_ID.pinged" ] && pinged="yes"
      fi
      action="$(classify status="$T_STATUS" lead="$T_LEAD" term="$T_TERM" prog="$T_PROG" \
        recent="$T_RECENT" pinged="$pinged" deadc="$deadc" started="$started" nostartc="$nostartc")"
      act "$action"
      [ "$action" = skip ] || active=1
    done
    if [ "$active" -eq 0 ]; then
      echo "$(date '+%F %T') delegation-watch: no active task, exiting"
      exit 0
    fi
  done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
