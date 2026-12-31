#!/bin/bash
#
# timeline.sh — <task dir>/timeline.log: when each status of a task began and what or whom it waited for.
# Sourced only (functions). Design: docs/delegation/long-running.md §3.8.
#
# Append-only, tab separated, first column the time YYYY-MM-DDTHH:MM:SS+ZZZZ:
#   status  <phase>  <waits for, or ->  [<Updated: of the Status line, when the change was caught late>]
#   started <lead name>        the first lead's session start, once
#   wait    permission dialog  and `go on` when that agent works again
#   answer  user | tech lead | task <id>
#   context measured           the lead's context was measured in this phase (lead-hooks.sh status)
# Never a command, prompt, message text or the free text of Now.
#
# timeline_sync runs after every tool call of a lead and on every watcher check: no program and no subshell
# unless the status changed. Every function returns 0 and prints nothing: it never breaks or blocks a caller.

TL_TECH_LEAD="From the tech lead,"

# Reads the header of <task.md> into TL_PHASE TL_NOW TL_UPDATED TL_TYPE TL_AFTER TL_BLOCKED TL_ON_UNBLOCK.
# Fails without a Status line. Args: <task.md>
timeline_read() {
  local line rest
  TL_PHASE="" TL_NOW="" TL_UPDATED="" TL_TYPE="" TL_AFTER="" TL_BLOCKED="" TL_ON_UNBLOCK=""
  [ -f "$1" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "## "*) break ;;
      "Status: "*)
        [ -z "$TL_PHASE" ] || continue
        rest="${line#Status: }"; TL_PHASE="${rest%%[ |]*}"
        case "$line" in *"| Now: "*) rest="${line#*| Now: }"; TL_NOW="${rest%% |*}" ;; esac
        case "$line" in *"| Updated: "*) rest="${line#*| Updated: }"; TL_UPDATED="${rest%% |*}" ;; esac ;;
      "Type: "*) rest="${line#Type: }"; TL_TYPE="${rest%%[ |]*}" ;;
      "Repo: "*"| After: "*) rest="${line#*| After: }"; TL_AFTER="${rest%% |*}" ;;
      "Blocked by: "*) rest="${line#Blocked by: }"; TL_BLOCKED="${rest%% *}" ;;
      "On unblock: "*) TL_ON_UNBLOCK="${line#On unblock: }" ;;
    esac
  done < "$1"
  [ -n "$TL_PHASE" ]
}

# What the task read by timeline_read waits for, into TL_WAITS.
timeline_waits() {
  TL_WAITS=-
  case "$TL_PHASE" in
    queued)
      case "$TL_NOW" in
        "waiting for a lead slot"*) TL_WAITS="lead slot" ;;
        "waiting for its intake"*) TL_WAITS=intake ;;
        "waits for you to land "*) TL_WAITS=user ;;
        *) case "$TL_AFTER" in ''|-) TL_WAITS="lead slot" ;; *) TL_WAITS="task $TL_AFTER" ;; esac ;;
      esac ;;
    paused) if [ -n "$TL_BLOCKED" ]; then TL_WAITS="task $TL_BLOCKED"; else TL_WAITS=user; fi ;;
    pr)
      case "$TL_NOW" in
        "waiting for review"*|"can't read PR"*) TL_WAITS=GitHub ;;
        *"ready to merge"|"merged, update main"*) TL_WAITS=user ;;
        "opening PR"*) TL_WAITS="lead slot" ;;
      esac ;;
    done)   # a finished build waits to be landed or opened as a pull request
      case "$TL_NOW" in
        stopped*|cancelled*|declined*|*"never launched"*) ;;
        *) [ "$TL_TYPE" != build ] || TL_WAITS=user ;;
      esac ;;
  esac
}

# What the log holds: TL_LAST (`<phase><tab><waits>` of the last status line), TL_BEFORE (the one before), TL_FIRST (the first status),
# TL_MEASURED (the context was measured since the phase began), TL_STARTED and TL_ANSWERED (`|<giver>|...` since the last status line). Args: <task dir>
timeline_past() {
  local kind first second
  TL_LAST="" TL_BEFORE="" TL_FIRST="" TL_STARTED="" TL_MEASURED="" TL_ANSWERED="|"
  [ -f "$1/timeline.log" ] || return 0
  while IFS=$'\t' read -r _ kind first second _; do
    case "$kind" in
      status) [ "$first" = "${TL_LAST%%$'\t'*}" ] || TL_MEASURED=""
        TL_BEFORE="$TL_LAST"; TL_LAST="$first"$'\t'"$second"; TL_ANSWERED="|"; [ -n "$TL_FIRST" ] || TL_FIRST="$first" ;;
      started) TL_STARTED=yes ;;
      context) TL_MEASURED=yes ;;
      answer) TL_ANSWERED="$TL_ANSWERED$first|" ;;
    esac
  done < "$1/timeline.log"
}

# One line, one write. Args: <task dir> <column>...
timeline_append() {
  local dir="$1" line column
  shift
  line="$(date '+%Y-%m-%dT%H:%M:%S%z')"
  for column in "$@"; do line="$line"$'\t'"$column"; done
  printf '%s\n' "$line" >> "$dir/timeline.log"
}

# Takes <task dir>/timeline.lock: a leftover older than a minute is taken over; fails after about 1 s.
timeline_lock() {
  local lock="$1/timeline.lock" tries=0
  while ! mkdir "$lock"; do
    [ "$tries" -gt 0 ] || [ -z "$(find "$lock" -maxdepth 0 -mmin +1)" ] || rmdir "$lock"
    tries=$((tries + 1))
    [ "$tries" -le 20 ] || return 1
    sleep 0.05
  done
}

# Sets TL_NEW to the columns of the status line that is due, empty when the log is up to date.
# Args: <task dir> <task.md>
timeline_due() {
  TL_NEW=""
  timeline_read "$2" || return 0
  timeline_waits
  timeline_past "$1"
  [ "$TL_PHASE"$'\t'"$TL_WAITS" = "$TL_LAST" ] && return 0
  # its blocker is over and the user was asked (timeline_asked): task.md still names the blocker
  [ -n "$TL_BLOCKED" ] && [ "$TL_LAST" = $'paused\tuser' ] && [ "$TL_BEFORE" = "$TL_PHASE"$'\t'"$TL_WAITS" ] && return 0
  TL_NEW=yes
}

# The blocker of a paused task is over and the watcher asked the user: from now on it waits for the user.
# Args: <task dir>
timeline_asked() {
  timeline_past "$1"
  case "$TL_LAST" in $'paused\ttask '*) timeline_append "$1" status paused user 2>/dev/null ;; esac
  return 0
}

# Logs the status of <task.md> when it is not the last one logged; `late`: the change was not caught when it
# was made, so the line also carries the Status line's Updated time. Only for a file named task.md.
# Args: <task.md> [late]
timeline_sync() {
  timeline_log_status "$@" 2>/dev/null
  return 0
}

timeline_log_status() {
  local dir
  case "$1" in */task.md) dir="${1%/*}" ;; task.md) dir=. ;; *) return 0 ;; esac
  timeline_due "$dir" "$1"
  [ -n "$TL_NEW" ] || return 0
  timeline_lock "$dir" || return 0   # the next caller catches it
  timeline_due "$dir" "$1"           # again: another writer may have been here
  if [ -n "$TL_NEW" ]; then
    timeline_append "$dir" status "$TL_PHASE" "$TL_WAITS" ${2:+"${TL_UPDATED:--}"}
    [ "$TL_PHASE" = "${TL_LAST%%$'\t'*}" ] || TL_MEASURED=""
  fi
  rmdir "$dir/timeline.lock"
}

# The first lead's session start. A later lead of a task whose log begins late writes none. Args: <task dir> <lead>
timeline_started() {
  timeline_past "$1"
  [ -z "$TL_STARTED" ] || return 0
  if [ "$2" != "t-${1##*/}" ]; then
    case "$TL_FIRST" in launching|queued) ;; *) return 0 ;; esac
  fi
  timeline_append "$1" started "$2" 2>/dev/null
  return 0
}

# The lead's context was measured in this phase. Args: <task dir>
timeline_measured() {
  timeline_append "$1" context measured 2>/dev/null
  return 0
}

# An answer, once per giver and status. Args: <task dir> <giver>
timeline_answer() {
  timeline_past "$1"
  case "$TL_ANSWERED" in *"|$2|"*) return 0 ;; esac
  timeline_append "$1" answer "$2" 2>/dev/null
  return 0
}

# Who a prompt of a paused task's lead comes from, into TL_GIVER; empty for what is no answer. Needs
# timeline_read. Args: <prompt>
timeline_giver() {
  local text="$1" resume=""
  TL_GIVER=""
  text="${text#"${text%%[![:space:]]*}"}"
  case "$text" in
    "Another Claude session sent a message:"*)
      text="${text#*:}"; text="${text#"${text%%[![:space:]]*}"}"
      case "$text" in "<agent-message"*) text="${text#*>}"; text="${text#"${text%%[![:space:]]*}"}" ;; esac
      case "$text" in "$TL_TECH_LEAD"*) TL_GIVER="tech lead" ;; esac
      return 0 ;;
  esac
  case "$TL_ON_UNBLOCK" in
    "resume "*) resume="${TL_ON_UNBLOCK#resume }"; resume="${resume#\"}"; resume="${resume%\"}" ;;
  esac
  case "$text" in
    "$TL_TECH_LEAD"*) TL_GIVER="tech lead" ;;
    "<agent-message"*|"<task-notification>"*|"<system-reminder>"*|"From harlo, not the user:"*|"/goal"*|"[hc"*) ;;
    *) if [ -n "$resume" ] && [ "$text" = "$resume" ]; then TL_GIVER="task $TL_BLOCKED"; elif [ -n "$text" ]; then TL_GIVER=user; fi ;;
  esac
}

# A permission dialog opened: logged once while open; timeline.dialog holds the agent it stops (empty: the
# lead). Args: <task dir> <agent id>
timeline_dialog() {
  [ ! -e "$1/timeline.dialog" ] || return 0
  { printf '%s\n' "$2" > "$1/timeline.dialog" && timeline_append "$1" wait "permission dialog"; } 2>/dev/null
  return 0
}

# That agent works again. Args: <task dir> <agent id>
timeline_go_on() {
  local who=""
  [ -e "$1/timeline.dialog" ] || return 0
  IFS= read -r who 2>/dev/null < "$1/timeline.dialog"
  [ "$who" = "$2" ] || return 0
  rm -f "$1/timeline.dialog" && timeline_append "$1" "go on" 2>/dev/null
  return 0
}
