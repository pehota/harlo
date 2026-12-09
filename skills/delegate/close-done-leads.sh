#!/bin/bash
#
# close-done-leads.sh — the delegating session's hook that closes the lead
# terminals of done, landed or landing tasks. Design: docs/delegation/long-running.md §3.6.
# Runs as the `delegate` skill's UserPromptSubmit hook (skill frontmatter), so
# it is live in his session once /delegate has been used in it.
#
# On every prompt (so also on a lead's `done: <id>` ping) it sweeps: ONE
# `hc ls --json --label role=lead` call per hc session (the leads session, plus
# the default session for leads launched before the leads session existed), maps each live lead terminal to its
# task by name (`t-<id>` or `t-<id>-<n>`; `hc ls --json` terminals carry no
# labels), reads Status: only for those tasks, and kills the live leads of
# done, landed or landing tasks (covers "stop"-ed tasks too, which send no done ping).
# Never kills leads of unfinished, launching or paused tasks: they outlive his session.
# Never prints to stdout (UserPromptSubmit stdout joins his context); logs go
# to stderr; always exits 0, so it never blocks his prompt.
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations).
# Sourcing this file only defines the functions; main runs only when executed,
# so test-close-done-leads.sh can drive done_kill and lead_task directly.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"

# The task.md parsers (status_line, status_word) live in handoff-gate.sh.
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 0
# hc_leads, HARLO_LEADS_SESSION live in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 0

# ---- pure ------------------------------------------------------------------------

# Print yes when a task with this status word may lose its leads, else no.
# Args: <status word>
done_kill() {
  case "$1" in done|landed|landing) echo yes ;; *) echo no ;; esac
}

# Print the task id a lead terminal name belongs to, or nothing. A name is
# `t-<id>` or `t-<id>-<n>` (n digits). A name that fits more than one task id
# is ambiguous (task `b-1` at handoff 2 is `t-b-1-2`, the same name as task
# `b-1-2`) and maps to nothing, so the sweep never kills it.
# Args: <terminal name> <task id>...
lead_task() {
  local name="$1" id found=""
  shift
  for id in "$@"; do
    if [ "$name" = "t-$id" ]; then
      :
    else
      case "$name" in
        "t-$id-"*)
          case "${name#"t-$id-"}" in
            ''|*[!0-9]*) continue ;;
          esac
          ;;
        *) continue ;;
      esac
    fi
    [ -z "$found" ] || return 0
    found="$id"
  done
  [ -z "$found" ] || echo "$found"
}

# ---- impure ----------------------------------------------------------------------

# Print yes when <dir>/<id>/task.md exists and its Status: is done, landed or landing, else no.
# Args: <task id>
task_done() {
  local file="$DELEGATIONS_DIR/$1/task.md"
  [ -f "$file" ] || { echo no; return; }
  done_kill "$(status_word "$(status_line < "$file")")"
}

# Close the live lead terminals of done, landed or landing tasks in one hc session: one `hc ls`,
# then a kill per live lead whose task is done, landed or landing. Args: <hc session> <task id>...
sweep_session() {
  local session="$1" name id
  shift
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    id="$(lead_task "$name" "$@")"
    { [ -n "$id" ] && [ "$(task_done "$id")" = yes ]; } || continue
    if HARLO_LEADS_SESSION="$session" hc_leads kill "$name" >/dev/null 2>&1; then
      echo "close-done-leads: closed lead $name (task finished, session $session)" >&2
    else
      echo "close-done-leads: kill of $name failed (session $session)" >&2
    fi
  done <<< "$(HARLO_LEADS_SESSION="$session" hc_leads ls --json --label role=lead 2>/dev/null \
    | jq -r '.terminals[] | select(.state=="live") | .name // empty' 2>/dev/null)"
}

# Sweep the leads session and the default session (legacy leads). Folders
# without a task.md are not tasks.
sweep() {
  local file ids=()
  for file in "$DELEGATIONS_DIR"/*/task.md; do
    [ -f "$file" ] && ids+=("$(basename "$(dirname "$file")")")
  done
  [ ${#ids[@]} -gt 0 ] || return 0
  sweep_session "$HARLO_LEADS_SESSION" "${ids[@]}"
  sweep_session default "${ids[@]}"
}

main() {
  local json event
  command -v jq >/dev/null || { echo "close-done-leads: jq not on PATH" >&2; exit 0; }
  json="$(cat)"
  event="$(printf '%s\n' "$json" | jq -r '.hook_event_name // empty' 2>/dev/null)"
  [ "$event" = UserPromptSubmit ] && sweep
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
