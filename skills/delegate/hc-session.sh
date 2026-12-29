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
# Sourced: defines HARLO_LEADS_SESSION, INTAKE_DIR, task_field, pred_ids, write_atomic, hc_leads, watcher_state,
# wait_watcher, session_for_task, hc_for_task.
# Executed: prints the leads session name, for launch lines:
#   HC_SESSION="$(bash <dir>/hc-session.sh)" hc run ...

HARLO_LEADS_SESSION="${HARLO_LEADS_SESSION:-leads}"   # overridable so tests use a scratch session

# The intake queue: one file per Request (docs/delegation/intake-queue.md). request.sh, dispatch.sh,
# the watcher and the board all read this one default.
INTAKE_DIR="${INTAKE_DIR:-$HOME/.harlo/intake}"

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

# The ids of a queued task's predecessors (After: list, `-` gives none), one per line. Args: <task.md>
pred_ids() {
  task_field "$1" After | tr -d ' ' | tr ',' '\n' | grep -v -e '^-$' -e '^$'
}

# Write stdin to a file through a temp file in its folder and mv it over. Arg: <file>
write_atomic() {
  local tmp
  tmp="$(mktemp "$(dirname "$1")/.tmp.XXXXXX")" || return 1
  cat > "$tmp" && mv "$tmp" "$1" || { rm -f "$tmp"; return 1; }
}

# `hc run` starts a terminal without the caller's env. ENV_ARGS gets VAR=value for each named
# variable that is set and not empty, to put after `env` in a start line. Args: <VAR>...
ENV_ARGS=()
set_env_args() {
  local v
  ENV_ARGS=()
  for v in "$@"; do
    [ -z "${!v:-}" ] || ENV_ARGS+=("$v=${!v}")
  done
}

# The intake lock: a directory INTAKE_DIR/.lock holding `owner` = "<kind> <pid>". request.sh holds it
# from publishing a Request to the end of its watcher check; the watcher holds it for its last
# look at the queue before it exits, and then keeps it: the dead owner marks a watcher that left
# (INTAKE_LOCK_PREV is "watcher" after taking such a lock over). A lock whose owner is dead is stale
# and is taken over. Returns 1 when it cannot get the lock within <seconds>.
# Args: <kind: request|watcher> <seconds>
intake_lock_acquire() {
  local kind="$1" tries=$(( $2 * 5 )) lock="$INTAKE_DIR/.lock" okind pid
  INTAKE_LOCK_PREV=""
  mkdir -p "$INTAKE_DIR" || return 1
  while :; do
    if mkdir "$lock" 2>/dev/null; then
      echo "$kind $$" > "$lock/owner"
      return 0
    fi
    okind=""; pid=""
    read -r okind pid < "$lock/owner" 2>/dev/null || true
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
      INTAKE_LOCK_PREV="$okind"
      rm -rf "$lock"
      continue
    fi
    tries=$(( tries - 1 ))
    [ "$tries" -gt 0 ] || return 1
    sleep 0.2
  done
}

intake_lock_release() {
  rm -rf "$INTAKE_DIR/.lock"
}

# Claim a file by moving it: `ln` then `rm`. Unlike mv it never replaces a file, and with two claimers
# of one source exactly one `ln` succeeds. Returns 1 when the source is gone or the target exists.
# Args: <source> <target>
claim_file() {
  ln "$1" "$2" 2>/dev/null || return 1
  rm -f "$1"
}

# Move a Request file under the lowest free name of its stamp, never replacing a file: `ln` fails
# when the target exists (mv replaces). Prints the final path; returns 1 when the source is gone or
# the move failed for another reason. Args: <source file> <target dir> <name YYYYMMDD-HHMMSS-<n>.md>
place_file() {
  local src="$1" dir="$2" name="$3" stamp n final
  stamp="${name%-*}"; n="${name##*-}"; n="${n%.md}"
  case "$n" in ''|*[!0-9]*) n=1 ;; esac
  while :; do
    final="$dir/$stamp-$n.md"
    if ln "$src" "$final" 2>/dev/null; then
      rm -f "$src"
      printf '%s\n' "$final"
      return 0
    fi
    [ -e "$src" ] || return 1       # the source is gone: someone else claimed it
    [ -e "$final" ] || return 1     # ln failed for another reason
    n=$(( n + 1 ))
  done
}

# hc against the leads session.
hc_leads() { HC_SESSION="$HARLO_LEADS_SESSION" hc "$@"; }

# The delegation-watch terminal's state: live, finished or missing.
watcher_state() { hc_leads get delegation-watch --json 2>/dev/null | jq -r '.state // "missing"' 2>/dev/null; }

# Waits for the watcher to be live, 10 checks. Returns 1 when it does not come up.
wait_watcher() {
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(watcher_state)" != live ] || return 0
    sleep 0.5
  done
  return 1
}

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
