#!/bin/bash
#
# lead-hooks.sh — a lead session's own hooks. Design: docs/delegation/long-running.md §3.6.
#
#   lead-hooks.sh start    SessionStart hook: kill every live lead terminal of
#                          this task except this lead (handoff leftovers), only
#                          when task.md's Lead: names this lead.
#   lead-hooks.sh blocked  Notification hook (permission_prompt): send
#                          "blocked: <id>, last Status: <status line>" to Ping:.
#   lead-hooks.sh status   PostToolUse hook (Bash, Edit, Write; PostToolUseFailure for Bash): a `pr` that this
#                          lead wrote into its task.md, other than the line that ends a pull request round,
#                          becomes `implement`, and the lead is told (exit 2: stderr reaches it). In a new phase it
#                          measures the lead's context once; a full one: the lead is told to hand off (exit 2).
#
#   lead-hooks.sh answer   UserPromptSubmit hook: while the task is paused, who answered goes into its timeline.log.
#
# start also logs the first lead's start and blocked the permission dialog, status the Status the lead wrote
# (timeline.sh). Stdin is the hook JSON; start ignores it. Env: HARLO_LEAD (this lead's hc
# name, set on its launch line), DELEGATIONS_DIR (default ~/.harlo/delegations).
# The task id is this lead's hc label task=<id> (status: from HARLO_LEAD, no hc call). Logs go to stderr;
# always exits 0, but for those two messages, so a broken hook never breaks the lead's session.
# Sourcing this file only defines the functions; main runs only when executed,
# so test-lead-hooks.sh can drive leftover_targets with fixture values.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"

# timeline_sync and the other timeline.log functions live in timeline.sh.
LEAD_HOOKS_DIR="${BASH_SOURCE[0]%/*}"
[ "$LEAD_HOOKS_DIR" != "${BASH_SOURCE[0]}" ] || LEAD_HOOKS_DIR=.
. "$LEAD_HOOKS_DIR/timeline.sh" 2>/dev/null || timeline_sync() { :; }

# ---- status guard: before the sources and in plain bash, because it runs after every tool call --------------------
# True when <lead> is the Lead: of <task.md> and its Status is a `pr` that no script leaves there while Lead: names a
# lead: pr.sh empties Lead: before a waiting `pr`, and a returned `publish round <n>` has its round line.
# `publishing round` stands while pr.sh moves the round line, so that number is not compared. Sets GUARD_STATUS (the whole line), GUARD_ROUND and GUARD_LEAD. Args: <task.md> <lead>
wrong_pr() {
  local line now
  GUARD_STATUS=""; GUARD_ROUND=""; GUARD_LEAD=""
  while IFS= read -r line; do
    case "$line" in
      "## "*) break ;;
      "Status:"*) [ -n "$GUARD_STATUS" ] || GUARD_STATUS="$line" ;;
      "PR round: "*) GUARD_ROUND="${line#PR round: }" ;;
      "Type:"*"| Lead: "*) GUARD_LEAD="${line#*| Lead: }"; GUARD_LEAD="${GUARD_LEAD%%[ |]*}" ;;
    esac
  done < "$1"
  [ "$GUARD_LEAD" = "$2" ] || return 1
  case "$GUARD_STATUS" in "Status: pr"|"Status: pr"[\ \|]*) ;; *) return 1 ;; esac
  case "$GUARD_STATUS" in *"| Now: "*) now="${GUARD_STATUS#*| Now: }"; now="${now%% |*}" ;; *) now="" ;; esac
  case "$now" in
    "publishing round "*) return 1 ;;
    "publish round $GUARD_ROUND") [ -z "$GUARD_ROUND" ] || return 1 ;;
  esac
  return 0
}

# Puts the phase to implement, only while the Status is still the wrong line. Needs wrong_pr. Args: <task.md>
correct_pr() {
  TIMELINE_LATE=no TASK_FIELD_WAIT_SEC=2 bash "$(dirname "${BASH_SOURCE[0]}")/task-field.sh" \
    set-line "$1" Status "Status: implement${GUARD_STATUS#Status: pr}" "$GUARD_STATUS"
}

# True when the phase of the task is new to this check and one in which its lead works. Needs wrong_pr and
# timeline_sync. Not "this call logged the new phase": the watcher or a helper's call may have logged it first.
context_due() {
  [ "$GUARD_LEAD" = "$HARLO_LEAD" ] && [ -z "${TL_MEASURED-yes}" ] || return 1
  case "$TL_PHASE" in paused|done|pr|landing|landed) return 1 ;; esac
}

# Measures the lead's context, once per phase, and tells a full lead to hand off (returns 2). Stdin: the hook
# JSON. A helper's call is left out: the message would reach the helper. Args: <task dir>
context_check() {
  local role transcript said
  { IFS= read -r role; IFS= read -r transcript; } < <(jq -r '.agent_type // "", .transcript_path // ""' 2>/dev/null)
  case "$role" in ''|lead) ;; *) return 0 ;; esac
  timeline_measured "$1"
  [ -f "$transcript" ] || return 0
  said="$(bash "$LEAD_HOOKS_DIR/context-used.sh" "$transcript" 2>/dev/null)"
  [ $? -eq 1 ] && [ -n "$said" ] || return 0
  echo "lead-hooks.sh: the phase is now $TL_PHASE and your context is full: $said. Hand off now, before you start new work: agents/lead.md, 'Hand off at phase boundaries', from the exit conditions on. If a background run or a helper of yours still works, first wait for its result and write it down, then hand off, so that nothing running is lost." >&2
  return 2
}

status_guard() {
  local dir="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}" id="${HARLO_LEAD:-}" file role
  id="${id#t-}"
  # t-<id>, or t-<id>-<n> after a handoff
  for file in "$dir/$id/task.md" "$dir/${id%-[0-9]*}/task.md"; do
    [ -n "$id" ] && [ -f "$file" ] || continue
    wrong_pr "$file" "$HARLO_LEAD" || {
      timeline_sync "$file"
      context_due || continue
      context_check "${file%/*}"; return
    }
    # a role's call would tell the role: the lead's own call corrects it
    role="$(jq -r '.agent_type // empty' 2>/dev/null)"
    case "$role" in ''|lead) ;; *) return 0 ;; esac
    correct_pr "$file" || return 0
    echo "lead-hooks.sh corrected $file: '${GUARD_STATUS%% | Next:*}' is now 'Status: implement'. Only pr.sh and the watcher write Status pr; with it the board and the watcher take your work for finished." >&2
    if [ -n "$GUARD_ROUND" ]; then
      echo "While you work on PR round $GUARD_ROUND use plan, implement, check, verify, commit, review or paused. Write pr once, as the line that ends the round: 'Status: pr | Now: publish round $GUARD_ROUND | Next: publish | Blocked on: - | Updated: <time>'. Read task.md again before you edit it." >&2
    else
      echo "This task has no PR round: use plan, implement, check, verify, commit, review or paused, and end the build with 'Status: done'; the user decides about a pull request. Read task.md again before you edit it." >&2
    fi
    return 2
  done
  cat >/dev/null
}
if [ "${BASH_SOURCE[0]}" = "$0" ] && [ "${1:-}" = status ]; then status_guard; exit; fi

# The task.md parsers (status_line, header_field) live in handoff-gate.sh.
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 0
# hc_leads, task_field, HARLO_LEADS_SESSION live in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 0
# helper_lead_of lives in helpers.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers.sh" || exit 0

# ---- leftover guard (pure) -------------------------------------------------------
# Print the live lead terminals to kill: every name except self, but nothing
# when self is empty or task.md's Lead: is not self. Same safety rule as the
# watcher's close rule: never kill the last lead that might carry the task.
# Args: <Lead: value> <self> <live lead name>...
leftover_targets() {
  local lead="$1" self="$2" name; shift 2
  [ -n "$self" ] && [ "$lead" = "$self" ] || return 0
  for name in "$@"; do [ "$name" = "$self" ] || printf '%s\n' "$name"; done
}

# ---- impure ----------------------------------------------------------------------

# Print this lead's task id: its hc label task=<id>, or nothing. The lead is
# in the leads session, or in the default session when launched before the
# leads session existed (its task.md has no Ping-session:, so it is not known yet).
task_id() {
  local session id=""
  for session in "$HARLO_LEADS_SESSION" default; do
    id="$(HARLO_LEADS_SESSION="$session" hc_leads get "$HARLO_LEAD" --json 2>/dev/null | jq -r '.labels.task // empty' 2>/dev/null)"
    [ -z "$id" ] || break
  done
  printf '%s\n' "$id"
}

# Prints the folder of the task whose Lead: is this lead, without asking hc.
lead_dir() {
  local id="${HARLO_LEAD:-}" dir
  id="${id#t-}"
  for dir in "$DELEGATIONS_DIR/$id" "$DELEGATIONS_DIR/${id%-[0-9]*}"; do
    [ -n "$id" ] && helper_lead_of "$dir/task.md" "$HARLO_LEAD" && { printf '%s\n' "$dir"; return 0; }
  done
  return 1
}

# UserPromptSubmit: who answered a paused task. Args: <hook json>
answer() {
  local dir prompt
  dir="$(lead_dir)" || return 0
  timeline_sync "$dir/task.md" late
  timeline_read "$dir/task.md" && [ "$TL_PHASE" = paused ] || return 0
  prompt="$(jq -r '.prompt // empty' <<< "$1")" || return 0
  timeline_giver "$prompt"
  [ -z "$TL_GIVER" ] || timeline_answer "$dir" "$TL_GIVER"
}

# SessionStart: log the first lead's start, kill this task's leftover leads.
start() {
  local id file name names=() dir
  [ -n "${HARLO_LEAD:-}" ] || exit 0
  ! dir="$(lead_dir)" || timeline_started "$dir" "$HARLO_LEAD"
  id="$(task_id)"
  file="$DELEGATIONS_DIR/$id/task.md"
  if [ -z "$id" ] || [ ! -f "$file" ]; then
    echo "lead-hooks start: no task.md for $HARLO_LEAD (task '$id'), nothing closed" >&2
    exit 0
  fi
  while IFS= read -r name; do [ -n "$name" ] && names+=("$name"); done <<< "$(live_leads "$file" "$id")"
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if hc_for_task "$file" kill "$name" >/dev/null 2>&1; then
      echo "lead-hooks start: $id: closed leftover lead $name" >&2
    else
      echo "lead-hooks start: $id: kill of $name failed" >&2
    fi
  done <<< "$(leftover_targets "$(header_field Lead < "$file")" "$HARLO_LEAD" ${names[@]+"${names[@]}"})"
  exit 0
}

# Notification (permission_prompt): log the wait, tell him the lead waits on a prompt. Args: <hook json>
blocked() {
  local id file ping dir
  [ -n "${HARLO_LEAD:-}" ] || exit 0
  ! dir="$(lead_dir)" || timeline_dialog "$dir" "$(jq -r '.agent_id // empty' <<< "$1" 2>/dev/null)"
  id="$(task_id)"
  file="$DELEGATIONS_DIR/$id/task.md"
  if [ -z "$id" ] || [ ! -f "$file" ]; then
    echo "lead-hooks blocked: no task.md for $HARLO_LEAD (task '$id'), no ping" >&2
    exit 0
  fi
  ping="$(header_field Ping < "$file")"
  if [ -z "$ping" ]; then
    echo "lead-hooks blocked: $id: no Ping: in task.md, no ping" >&2
    exit 0
  fi
  bash "$(dirname "${BASH_SOURCE[0]}")/ping.sh" "$id" "blocked: $id, last Status: $(status_line < "$file")" >/dev/null 2>&1 \
    || echo "lead-hooks blocked: $id: ping to $ping failed" >&2
  exit 0
}

main() {
  local input
  input="$(cat)"                                   # the hook JSON
  case "${1:-}" in
    start) start ;;
    blocked) blocked "$input" ;;
    answer) answer "$input" >/dev/null 2>&1 ;;     # stdout of this hook would reach the lead
    *) echo "usage: lead-hooks.sh start|blocked|status|answer" >&2; exit 0 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
