#!/bin/bash
#
# lead-hooks.sh — a lead session's own hooks. Design: docs/delegation/long-running.md §3.6.
#
#   lead-hooks.sh start    SessionStart hook: kill every live lead terminal of
#                          this task except this lead (handoff leftovers), only
#                          when task.md's Lead: names this lead.
#   lead-hooks.sh blocked  Notification hook (permission_prompt): send
#                          "blocked: <id>, last Status: <status line>" to Ping:.
#
# Stdin is the hook JSON; both modes ignore it. Env: HARLO_LEAD (this lead's hc
# name, set on its launch line), DELEGATIONS_DIR (default ~/.harlo/delegations).
# The task id is this lead's hc label task=<id>. Logs go to stderr; always
# exits 0, so a broken hook never breaks the lead's session.
# Sourcing this file only defines the functions; main runs only when executed,
# so test-lead-hooks.sh can drive leftover_targets with fixture values.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"

# The task.md parsers (status_line, header_field) live in handoff-gate.sh.
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 0
# hc_leads, task_field, HARLO_LEADS_SESSION live in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 0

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

# Print the names of live terminals labelled task=<id> role=lead, in the
# session of the task. Args: <task.md> <task id>
live_leads() {
  hc_for_task "$1" ls --json --label "task=$2" --label role=lead 2>/dev/null \
    | jq -r '.terminals[] | select(.state=="live") | .name // empty' 2>/dev/null
}

# SessionStart: kill this task's leftover leads.
start() {
  local id file name names=()
  [ -n "${HARLO_LEAD:-}" ] || exit 0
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

# Notification (permission_prompt): tell him the lead waits on a prompt.
blocked() {
  local id file ping
  [ -n "${HARLO_LEAD:-}" ] || exit 0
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
  cat >/dev/null                                   # drain the hook JSON
  case "${1:-}" in
    start) start ;;
    blocked) blocked ;;
    *) echo "usage: lead-hooks.sh start|blocked" >&2; exit 0 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
