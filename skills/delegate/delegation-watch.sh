#!/bin/bash
#
# delegation-watch.sh — stall watcher for delegated lead agents.
# Design: docs/delegation/long-running.md §3.6 (state table, config, inputs).
#
# Runs in its own hc terminal `delegation-watch`, started by /delegate before
# the first lead:
#   hc run --bg --no-parent --name delegation-watch bash <skill dir>/delegation-watch.sh
# No parent: no hc note from it reaches anyone; a dead watcher is restarted by
# the next /delegate or the next lead handoff.
# Every CHECK_EVERY_MIN minutes it reads each task folder under DELEGATIONS_DIR
# that holds a task.md, asks hc about the lead in `Lead:` (hc get), and per
# task either does nothing, nudges the lead once, or pings the `Ping:`
# terminal once per stall episode. It kills only lead terminals (hc ls labels
# task=<id> role=lead), by one close rule: only the current lead of an
# unfinished task stays alive (handoff leftovers and duplicates close at once,
# a done task's leads after CLOSE_AFTER_DONE_MIN). It exits when no task is
# active (Lead: set, Status not done/paused) and no done lead waits to close.
#
# Shape: read_task (impure) -> classify (pure, one action word) -> act (impure).
# Sourcing this file only defines the functions; main runs only when executed,
# so test-delegation-watch.sh can drive classify with fixture values.

set -u

# ---- config (override any of these with an env var of the same name) --------
CHECK_EVERY_MIN="${CHECK_EVERY_MIN:-5}"            # loop interval
NUDGE_AFTER_CHECKS="${NUDGE_AFTER_CHECKS:-1}"      # idle checks before the nudge
PING_AFTER_NUDGE_MIN="${PING_AFTER_NUDGE_MIN:-10}" # still stopped this long after the nudge => ping
SPIN_MIN="${SPIN_MIN:-30}"                         # working, no file changed this long => ping
DEFAULT_CAP="${DEFAULT_CAP:-8}"                    # cap when task.md has no Iteration: n/cap
CLOSE_AFTER_DONE_MIN="${CLOSE_AFTER_DONE_MIN:-10}" # grace before a done task's lead terminals are closed: time to read the done ping or look at the terminal
DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
WATCH_DIR="${WATCH_DIR:-$DELEGATIONS_DIR/.watch}"  # <id>.nudged (epoch), .pinged, .idle, .dead, .lead, .done (epoch)

NUDGE_TEXT="Continue from task.md; if blocked, send need-you."

# ---- pure parsers (stdin = task.md) -------------------------------------------

# Print the text after `Status: ` on the first line that starts with it.
status_line() {
  awk '/^Status:/ { sub(/^Status: */, ""); print; exit }'
}

# Print the phase word of a status line: its first word, without the `|`.
# Args: <status line>
status_word() {
  local line="$1"
  printf '%s\n' "${line%%[ |]*}"
}

# Print the value of one `<name>: <value>` field from the `Type:` header line
# only (the Restart section and Status `Now:` text mention lead names too).
# Args: <field name>, e.g. Lead, Ping, Iteration. Prints nothing if absent.
header_field() {
  awk -v k="$1" '
    /^Type:/ {
      n = split($0, part, / *\| */)
      for (i = 1; i <= n; i++)
        if (index(part[i], k ": ") == 1) { print substr(part[i], length(k) + 3); break }
      exit
    }'
}

# Print yes when the last 2 data rows of `## Handoffs` after the last
# `continued (his)` row are equal in findings count, report hash and meeting
# hash (2 handoffs that changed nothing), else no. A `continued (his)` row is
# his "continue" answer to a no-progress ping: it resets the count.
# Columns: | n | time | phase | findings | report hash | meeting hash |
handoffs_noprog() {
  awk '
    /^## / { in_table = ($0 ~ /^## Handoffs/); next }
    in_table && /^\|/ {
      if ($0 ~ /^\|[-| :]*$/) next                 # |---|---| separator
      if ($0 ~ /continued \(his\)/) { prev = ""; cur = ""; rows = 0; next }
      split($0, col, / *\| */)
      if (col[2] == "n") next                       # header row
      prev = cur; cur = col[5] "|" col[6] "|" col[7]; rows++
    }
    END { print ((rows >= 2 && prev == cur) ? "yes" : "no") }'
}

# Print the first command line of the `## Restart` section (the `(...)` hint
# line and blank lines are skipped). Prints nothing if there is none.
restart_line() {
  awk '
    /^## / { in_sec = ($0 ~ /^## Restart/); next }
    in_sec && NF && !/^\(/ { print; exit }'
}

# Print the ping text for a status-based action: he gets the context to act on.
# Args: <action> <id> <status line> <restart command or "">
ping_text() {
  local action="$1" id="$2" status="$3" restart="$4"
  case "$action" in
    dead) printf 'dead: %s, last Status: %s. Restart: %s\n' "$id" "$status" "${restart:-no Restart line in task.md}" ;;
    ping-blocked) printf 'blocked: %s, last Status: %s\n' "$id" "$status" ;;
    ping-stalled) printf 'stalled: %s, last Status: %s\n' "$id" "$status" ;;
    ping-spin)    printf 'no progress: %s, last Status: %s\n' "$id" "$status" ;;
  esac
}

# Consecutive dead checks: previous + 1 while the lead's terminal is not live,
# 0 once it is. Args: <previous count or ""> <hc .state>
dead_count() {
  local prev="$1" term="$2"
  case "$prev" in ''|*[!0-9]*) prev=0 ;; esac
  if [ "$term" = live ]; then echo 0; else echo $((prev + 1)); fi
}

# Print yes when Lead: names another terminal than at the last check (a
# handoff or his restart), else no. Args: <last seen lead or ""> <current lead>
lead_changed() {
  if [ "$1" = "$2" ]; then echo no; else echo yes; fi
}

# A ping row fires once per episode; after that the row means "wait".
# Args: <pinged yes|no> <action word>
once_per_episode() {
  if [ "$1" = yes ]; then echo none; else echo "$2"; fi
}

# ---- close rule (pure): only the current lead of an unfinished task stays alive --
# Prints the lead terminal names to close, one per line.
# Args: <status word> <Lead: name or ""> <minutes since done or ""> <live lead terminal name>...
#   done: all names once done_min >= CLOSE_AFTER_DONE_MIN, else none.
#   otherwise: if Lead: is among the names, every other name (handoff leftovers,
#   duplicates); if it is not live (not up yet, or dead), none: never close the
#   last lead that might carry the task (handoff step 3 writes Lead: before the
#   successor launches).
close_targets() {
  local status="$1" lead="$2" done_min="$3" name; shift 3
  if [ "$status" = done ]; then
    case "$done_min" in ''|*[!0-9]*) return 0 ;; esac
    [ "$done_min" -ge "$CLOSE_AFTER_DONE_MIN" ] || return 0
    for name in "$@"; do printf '%s\n' "$name"; done
    return 0
  fi
  [ -n "$lead" ] || return 0
  case " $* " in *" $lead "*) ;; *) return 0 ;; esac
  for name in "$@"; do [ "$name" = "$lead" ] || printf '%s\n' "$name"; done
}

# Prints yes while a done task's lead terminals are live inside the grace (the
# watcher must stay alive to close them), else no.
# Args: <status word> <minutes since done or ""> <live lead terminal count>
close_pending() {
  local status="$1" done_min="$2" count="$3"
  if [ "$status" != done ] || [ "$count" -eq 0 ]; then echo no; return; fi
  case "$done_min" in ''|*[!0-9]*) echo yes; return ;; esac
  if [ "$done_min" -lt "$CLOSE_AFTER_DONE_MIN" ]; then echo yes; else echo no; fi
}

# ---- classify (pure) -------------------------------------------------------------
# Input: key=value args (later keys win, so callers can override a base set):
#   status  phase word from Status:          lead    Lead: name ("" = none)
#   term    hc .state: live|finished|missing prog    hc .status.state ("" = null)
#   recent  yes|no, a file changed in SPIN_MIN
#   iter    Iteration value "n/cap", "n" or "" (missing => 0/DEFAULT_CAP)
#   noprog  yes|no from handoffs_noprog      idle    consecutive stopped checks
#   nudged  minutes since the nudge ("" = not nudged this episode)
#   pinged  yes|no, a ping was sent this episode
#   deadc   consecutive checks with the terminal not live (from dead_count)
# Output: one word, first matching row of the §3.6 state table:
#   skip|dead|ping-blocked|nudge|ping-stalled|ping-cap|ping-noprog|ping-spin|clear|none
classify() {
  local status="" lead="" term="" prog="" recent="no" iter="" noprog="no" idle=0 nudged="" pinged="no" deadc=0
  local kv
  for kv in "$@"; do
    case "$kv" in
      status=*) status="${kv#*=}" ;;  lead=*)   lead="${kv#*=}" ;;
      term=*)   term="${kv#*=}" ;;    prog=*)   prog="${kv#*=}" ;;
      recent=*) recent="${kv#*=}" ;;  iter=*)   iter="${kv#*=}" ;;
      noprog=*) noprog="${kv#*=}" ;;  idle=*)   idle="${kv#*=}" ;;
      nudged=*) nudged="${kv#*=}" ;;  pinged=*) pinged="${kv#*=}" ;;
      deadc=*)  deadc="${kv#*=}" ;;
    esac
  done

  local n="${iter%%/*}" cap="$DEFAULT_CAP"
  case "$iter" in */*) cap="${iter#*/}" ;; esac
  case "$n" in ''|*[!0-9]*) n=0 ;; esac
  case "$cap" in ''|*[!0-9]*) cap="$DEFAULT_CAP" ;; esac
  case "$deadc" in ''|*[!0-9]*) deadc=0 ;; esac

  # 1 skip: finished or paused task, or no lead to watch
  if [ "$status" = done ] || [ "$status" = paused ] || [ -z "$lead" ]; then echo skip; return; fi
  # 2 dead: the lead's terminal is gone on 2 checks in a row (1 can be the
  #   handoff window or a one-off empty hc get); on the first, wait
  if [ "$term" != live ]; then
    if [ "$deadc" -ge 2 ]; then once_per_episode "$pinged" dead; else echo none; fi
    return
  fi
  # 3 blocked / error
  case "$prog" in blocked|error) once_per_episode "$pinged" ping-blocked; return ;; esac
  # 4-5 stopped: nudge once, then ping if still stopped PING_AFTER_NUDGE_MIN later
  case "$prog" in
    idle|done|'')
      if [ -z "$nudged" ]; then
        if [ "$idle" -ge "$NUDGE_AFTER_CHECKS" ]; then echo nudge; else echo none; fi
      elif [ "$nudged" -ge "$PING_AFTER_NUDGE_MIN" ]; then once_per_episode "$pinged" ping-stalled
      else echo none; fi
      return ;;
  esac
  # 6 over cap / no progress
  if [ "$n" -gt "$cap" ]; then once_per_episode "$pinged" ping-cap; return; fi
  if [ "$noprog" = yes ]; then once_per_episode "$pinged" ping-noprog; return; fi
  # 7-8 working: spinning without file changes, or healthy (ends the episode)
  if [ "$prog" = working ]; then
    if [ "$recent" = yes ]; then echo clear; else once_per_episode "$pinged" ping-spin; fi
    return
  fi
  echo none
}

# ---- impure: read one task folder -------------------------------------------------
# Args: <task dir>. Sets T_ID T_STATUS_LINE T_STATUS T_LEAD T_PING T_ITER
# T_NOPROG T_RESTART T_TERM T_PROG T_RECENT. Calls hc only when there is a lead to ask about.
read_task() {
  local dir="${1%/}" task json
  task="$(cat "$dir/task.md")"
  T_ID="$(basename "$dir")"
  T_STATUS_LINE="$(printf '%s\n' "$task" | status_line)"
  T_STATUS="$(status_word "$T_STATUS_LINE")"
  T_LEAD="$(printf '%s\n' "$task" | header_field Lead)"
  T_PING="$(printf '%s\n' "$task" | header_field Ping)"
  T_ITER="$(printf '%s\n' "$task" | header_field Iteration)"
  T_NOPROG="$(printf '%s\n' "$task" | handoffs_noprog)"
  T_RESTART="$(printf '%s\n' "$task" | restart_line)"
  T_TERM="missing"; T_PROG=""; T_RECENT="no"
  [ -n "$T_LEAD" ] || return 0
  [ "$T_STATUS" = done ] || [ "$T_STATUS" = paused ] && return 0
  # hc get prints an error object (no .state) for an unknown name.
  json="$(hc get "$T_LEAD" --json 2>/dev/null)"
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
  if hc send "$T_PING" "$text" >/dev/null; then
    touch "$WATCH_DIR/$T_ID.pinged"
    echo "$(date '+%F %T') $T_ID: pinged $T_PING: $text"
  else
    echo "$(date '+%F %T') $T_ID: hc send to $T_PING refused: $text" >&2
  fi
}

act() {
  local action="$1" base="$WATCH_DIR/$T_ID"
  case "$action" in
    skip)         rm -f "$base.nudged" "$base.pinged" "$base.idle" "$base.dead" "$base.lead" ;;
    clear)        rm -f "$base.nudged" "$base.pinged" "$base.idle" "$base.dead" ;;
    nudge)
      if hc send "$T_LEAD" "$NUDGE_TEXT" >/dev/null; then
        date +%s > "$base.nudged"
        echo "$(date '+%F %T') $T_ID: nudged $T_LEAD"
      else
        echo "$(date '+%F %T') $T_ID: nudge to $T_LEAD refused" >&2
      fi ;;
    dead|ping-blocked|ping-stalled|ping-spin)
                  ping "$(ping_text "$action" "$T_ID" "$T_STATUS_LINE" "$T_RESTART")" ;;
    ping-cap)     ping "cap: $T_ID at $T_ITER" ;;
    ping-noprog)  ping "no progress: $T_ID, 2 handoffs without new findings" ;;
    none)         : ;;
    *)            echo "$(date '+%F %T') $T_ID: unknown action '$action'" >&2 ;;
  esac
}

# ---- impure: consecutive stopped checks, kept in <id>.idle ----------------------------
# Prints the new count: previous + 1 while the lead is stopped, else 0.
count_idle() {
  local file="$WATCH_DIR/$T_ID.idle" prev=0
  case "$T_PROG" in
    idle|done|'')
      [ -f "$file" ] && prev="$(cat "$file")"
      case "$prev" in ''|*[!0-9]*) prev=0 ;; esac
      echo $((prev + 1)) | tee "$file" ;;
    *) rm -f "$file"; echo 0 ;;
  esac
}

# Keeps <id>.dead, consecutive dead checks; prints the new count.
count_dead() {
  local file="$WATCH_DIR/$T_ID.dead" prev=""
  [ -f "$file" ] && prev="$(cat "$file")"
  dead_count "$prev" "$T_TERM" | tee "$file"
}

# A new Lead: (handoff, or his restart that takes n past the cap) starts a
# fresh episode: clears .pinged/.idle/.nudged/.dead and records the lead in
# <id>.lead. Without it a restart at n > cap would never be pinged again.
sync_lead() {
  local base="$WATCH_DIR/$T_ID" last=""
  [ -f "$base.lead" ] && last="$(cat "$base.lead")"
  [ "$(lead_changed "$last" "$T_LEAD")" = yes ] || return 0
  rm -f "$base.pinged" "$base.idle" "$base.nudged" "$base.dead"
  printf '%s\n' "$T_LEAD" > "$base.lead"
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

# Prints whole minutes since <id>.nudged, or nothing if not nudged.
nudged_minutes() {
  local file="$WATCH_DIR/$T_ID.nudged" at
  [ -f "$file" ] || return 0
  at="$(cat "$file")"
  case "$at" in ''|*[!0-9]*) return 0 ;; esac
  echo $(( ($(date +%s) - at) / 60 ))
}

# <id>.done holds the epoch of the first check that saw the task done; written
# once (so the grace does not restart), removed when the task is not done.
# The skip action keeps it, so a watcher restart does not restart the grace.
stamp_done() {
  local file="$WATCH_DIR/$T_ID.done"
  if [ "$T_STATUS" = done ]; then
    [ -f "$file" ] || date +%s > "$file"
  else
    rm -f "$file"
  fi
}

# Prints whole minutes since <id>.done, or nothing if not stamped.
done_minutes() {
  local file="$WATCH_DIR/$T_ID.done" at
  [ -f "$file" ] || return 0
  at="$(cat "$file")"
  case "$at" in ''|*[!0-9]*) return 0 ;; esac
  echo $(( ($(date +%s) - at) / 60 ))
}

# Prints the names of live terminals labelled task=<id> role=lead. The label
# filter is the safety boundary: the watcher only closes harness-launched leads.
lead_terminals() {
  hc ls --json --label "task=$1" --label role=lead 2>/dev/null \
    | jq -r '.terminals[] | select(.state=="live") | .name // empty' 2>/dev/null
}

# Applies the close rule to the task just read: hc kill each target, log it.
# Sets CLOSE_PENDING=yes while a done task's leads wait out the grace or an
# hc kill failed (the watcher stays alive and retries next check), else no.
close_leads() {
  local names=() targets name done_min reason
  while IFS= read -r name; do [ -n "$name" ] && names+=("$name"); done < <(lead_terminals "$T_ID")
  done_min="$(done_minutes)"
  CLOSE_PENDING="$(close_pending "$T_STATUS" "$done_min" "${#names[@]}")"
  [ "${#names[@]}" -gt 0 ] || return 0
  targets="$(close_targets "$T_STATUS" "$T_LEAD" "$done_min" "${names[@]}")"
  if [ "$T_STATUS" = done ]; then reason="task done ${done_min} min ago"; else reason="not the current lead $T_LEAD"; fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if hc kill "$name" >/dev/null 2>&1; then
      echo "$(date '+%F %T') $T_ID: closed $name ($reason)"
    else
      echo "$(date '+%F %T') $T_ID: hc kill $name failed ($reason), retrying next check" >&2
      CLOSE_PENDING=yes
    fi
  done <<< "$targets"
}

# ---- main loop -----------------------------------------------------------------------
# Waits first: /delegate starts the watcher just before it launches the lead.
main() {
  # Without jq every lead would read as missing and get a false dead ping.
  command -v hc >/dev/null && command -v jq >/dev/null \
    || { echo "delegation-watch needs hc and jq on PATH" >&2; exit 1; }
  mkdir -p "$WATCH_DIR" || exit 1
  local dir action active idle nudged pinged deadc
  CLOSE_PENDING=no
  echo "$(date '+%F %T') delegation-watch: checking $DELEGATIONS_DIR every $CHECK_EVERY_MIN min"
  while true; do
    wait_draining $((CHECK_EVERY_MIN * 60))
    active=0
    for dir in "$DELEGATIONS_DIR"/*/; do
      [ -f "$dir/task.md" ] || continue
      read_task "$dir"
      idle=0; nudged=""; pinged="no"; deadc=0
      if [ -n "$T_LEAD" ] && [ "$T_STATUS" != done ] && [ "$T_STATUS" != paused ]; then
        sync_lead
        deadc="$(count_dead)"
        idle="$(count_idle)"
        nudged="$(nudged_minutes)"
        [ -f "$WATCH_DIR/$T_ID.pinged" ] && pinged="yes"
      fi
      action="$(classify status="$T_STATUS" lead="$T_LEAD" term="$T_TERM" prog="$T_PROG" \
        recent="$T_RECENT" iter="$T_ITER" noprog="$T_NOPROG" idle="$idle" nudged="$nudged" pinged="$pinged" deadc="$deadc")"
      act "$action"
      [ "$action" = skip ] || active=1
      stamp_done
      close_leads
      [ "$CLOSE_PENDING" = yes ] && active=1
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
