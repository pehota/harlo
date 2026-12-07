#!/bin/bash
#
# close-done-leads.sh — the delegating session's hook that closes the lead
# terminals of done tasks. Design: docs/delegation/long-running.md §3.6.
#
# Stdin is the hook JSON; `.hook_event_name` picks the path:
#   UserPromptSubmit  on a prompt `done: <id>` (the lead's done ping), kill that
#                     task's live role=lead terminals if its Status: is done.
#   SessionEnd        kill the live role=lead terminals of every done task
#                     (covers "stop"-ed tasks, which send no done ping). One
#                     `hc ls` per done task.
# Never kills leads of unfinished or paused tasks: they outlive his session.
# Never prints to stdout (UserPromptSubmit stdout joins his context); logs go
# to stderr; always exits 0, so it never blocks his prompt.
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations).
# Sourcing this file only defines the functions; main runs only when executed,
# so test-close-done-leads.sh can drive done_kill and done_id directly.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"

# The task.md parsers (status_line, status_word) live in handoff-gate.sh.
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 0

# ---- pure ------------------------------------------------------------------------

# Print yes when a task with this status word may lose its leads, else no.
# Args: <status word>
done_kill() {
  if [ "$1" = "done" ]; then echo yes; else echo no; fi
}

# Print the task id of a `done: <id>` prompt, or nothing.
# Args: <prompt>
done_id() {
  printf '%s\n' "$1" | sed -n '1s/^done: \([^[:space:]][^[:space:]]*\).*/\1/p'
}

# ---- impure ----------------------------------------------------------------------

# Print yes when <dir>/<id>/task.md exists and its Status: is done, else no.
# Args: <task id>
task_done() {
  local file="$DELEGATIONS_DIR/$1/task.md"
  [ -f "$file" ] || { echo no; return; }
  done_kill "$(status_word "$(status_line < "$file")")"
}

# Kill the live role=lead terminals of the given task ids. One server-side
# label-filtered `hc ls` per id (`hc ls --json` terminals carry no labels).
# Args: <task id>...
kill_leads() {
  local id name
  for id in "$@"; do
    while IFS= read -r name; do
      [ -n "$name" ] || continue
      if hc kill "$name" >/dev/null 2>&1; then
        echo "close-done-leads: closed lead $name (task done)" >&2
      else
        echo "close-done-leads: hc kill $name failed" >&2
      fi
    done <<< "$(hc ls --json --label role=lead --label "task=$id" 2>/dev/null \
      | jq -r '.terminals[] | select(.state=="live") | .name // empty' 2>/dev/null)"
  done
}

main() {
  local json event id file ids=()
  command -v jq >/dev/null || { echo "close-done-leads: jq not on PATH" >&2; exit 0; }
  json="$(cat)"
  event="$(printf '%s\n' "$json" | jq -r '.hook_event_name // empty' 2>/dev/null)"
  case "$event" in
    UserPromptSubmit)
      id="$(done_id "$(printf '%s\n' "$json" | jq -r '.prompt // empty' 2>/dev/null)")"
      [ -n "$id" ] && [ "$(task_done "$id")" = yes ] && kill_leads "$id"
      ;;
    SessionEnd)
      for file in "$DELEGATIONS_DIR"/*/task.md; do
        [ -f "$file" ] || continue
        id="$(basename "$(dirname "$file")")"
        [ "$(task_done "$id")" = yes ] && ids+=("$id")
      done
      kill_leads ${ids[@]+"${ids[@]}"}
      ;;
  esac
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
