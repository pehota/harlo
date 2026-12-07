#!/bin/bash
#
# hc-session.sh — the one home of the hc session the leads run in.
# Design: docs/delegation/tool-mapping.md (leads session).
#
# Leads and the watcher run in their own hc session, so they stay out of the
# user's `hc` picker. Terminal ids are unique only per session, so every hc
# call about a lead goes through hc_leads / hc_for_task and every ping to the
# user goes through ping.sh.
#
# Sourced: defines HARLO_LEADS_SESSION, task_field, hc_leads, session_for_task, hc_for_task.
# Executed: prints the leads session name, for launch lines:
#   HC_SESSION="$(bash <dir>/hc-session.sh)" hc run ...

HARLO_LEADS_SESSION="${HARLO_LEADS_SESSION:-leads}"   # overridable so tests use a scratch session

# Print the value of `<Field>: <value>` from the first header line of task.md
# that carries it. Header fields are `|`-separated, several to a line.
task_field() {
  awk -v field="$2" -F'|' '
    { for (i = 1; i <= NF; i++) {
        s = $i; sub(/^ +/, "", s); sub(/ +$/, "", s)
        if (index(s, field ": ") == 1) { print substr(s, length(field) + 3); exit }
      } }
  ' "$1"
}

# hc against the leads session.
hc_leads() { HC_SESSION="$HARLO_LEADS_SESSION" hc "$@"; }

# The hc session one task's lead runs in: a task.md with a Ping-session: field
# was launched into the leads session; one without it is a legacy task, still
# in the default session.
session_for_task() {
  if [ -n "$(task_field "$1" "Ping-session" 2>/dev/null)" ]; then
    printf '%s\n' "$HARLO_LEADS_SESSION"
  else
    echo default
  fi
}

# hc for one task, in the session its lead runs in.
hc_for_task() {
  local task_md="$1"
  shift
  HC_SESSION="$(session_for_task "$task_md")" hc "$@"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  printf '%s\n' "$HARLO_LEADS_SESSION"
fi
