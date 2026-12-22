#!/bin/bash
#
# close-done-leads.sh — closes the lead terminals of done, landed, landing or waiting `pr` tasks and
# starts their scorecards. Design: docs/delegation/long-running.md §3.6.
# Runs two ways. As the `delegate` skill's UserPromptSubmit hook (skill frontmatter),
# live in his session once /delegate has been used in it: it reads the hook JSON on stdin
# and sweeps only for a UserPromptSubmit event. And from the watcher (delegation-watch.sh,
# once per check cycle) as `close-done-leads.sh --sweep`: no stdin, it sweeps and scores
# at once. The watcher's run covers tasks the board started (headless /delegate), for
# which the hook never fires. Running both is harmless.
#
# On every prompt (so also on a lead's `done: <id>` ping) it sweeps: ONE
# `hc ls --json --label role=lead` call per hc session (the leads session, plus
# the default session for leads launched before the leads session existed), maps each live lead terminal to its
# task by name (`t-<id>` or `t-<id>-<n>`; `hc ls --json` terminals carry no
# labels), reads Status: only for those tasks, and kills the live leads of
# done, landed or landing tasks (covers "stop"-ed tasks too, which send no done ping).
# Never kills leads of unfinished, launching or paused tasks: they outlive his session.
# After the kills it starts scorecard.sh (long-running.md §3.7) for every done or
# landed task without scorecard.md or scorecard.log: one detached background job
# that scores them one after another, output to each task's scorecard.log. The
# log is the started marker: delete it to score the task again.
# Never prints to stdout (UserPromptSubmit stdout joins his context); logs go
# to stderr; always exits 0, so it never blocks his prompt.
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations), SCORECARD_SH (default the
# scorecard.sh next to this file; tests stub it).
# Sourcing this file only defines the functions; main runs only when executed,
# so test-close-done-leads.sh can drive done_kill and lead_task directly.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
SCORECARD_SH="${SCORECARD_SH:-$(dirname "${BASH_SOURCE[0]}")/scorecard.sh}"

# The task.md parsers (status_line, status_word) live in handoff-gate.sh.
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 0
# hc_leads, HARLO_LEADS_SESSION live in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 0

# ---- pure ------------------------------------------------------------------------

# Print yes when a task may lose its leads, else no. A task in `pr` has no round running, so its leads are
# finished, except while a round's publish is not through: a held reply, a failed pre-push hook or an invalid
# outbox goes back to that lead. Publish ends in another Now (or another phase), so no lead stays behind.
# Args: <status word> [<Now text>]
done_kill() {
  case "$1" in
    done|landed|landing) echo yes ;;
    pr) case "${2:-}" in "publish round "*|"publishing round "*) echo no ;; *) echo yes ;; esac ;;
    *) echo no ;;
  esac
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

# Print yes when <dir>/<id>/task.md exists and its Status lets its leads go (done_kill), else no.
# Args: <task id>
task_done() {
  local file="$DELEGATIONS_DIR/$1/task.md" line
  [ -f "$file" ] || { echo no; return; }
  line="$(status_line < "$file")"
  done_kill "$(status_word "$line")" "$(status_now "$line")"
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

# Print yes when a task with this status word gets a scorecard, else no.
# Args: <status word>
score_due() {
  case "$1" in done|landed) echo yes ;; *) echo no ;; esac
}

# Start one detached job that scores every finished task without scorecard.md
# or scorecard.log. The log is created here, before the job starts, so the next
# prompt does not start the same task again. Nothing reaches the hook's stdout.
score_done_tasks() {
  local file dir todo=()
  for file in "$DELEGATIONS_DIR"/*/task.md; do
    [ -f "$file" ] || continue
    dir="$(dirname "$file")"
    if [ -e "$dir/scorecard.md" ] || [ -e "$dir/scorecard.log" ]; then continue; fi
    [ "$(score_due "$(status_word "$(status_line < "$file")")")" = yes ] || continue
    : > "$dir/scorecard.log" 2>/dev/null || continue
    todo+=("$dir")
  done
  [ ${#todo[@]} -gt 0 ] || return 0
  # shellcheck disable=SC2016  # $1 and $@ expand in the job, not here
  nohup bash -c 'sc="$1"; shift; for d in "$@"; do bash "$sc" "$d" >> "$d/scorecard.log" 2>&1; done' \
    _ "$SCORECARD_SH" "${todo[@]}" </dev/null >/dev/null 2>&1 &
  echo "close-done-leads: scoring ${#todo[@]} finished task(s) in the background" >&2
}

main() {
  local json event
  command -v jq >/dev/null || { echo "close-done-leads: jq not on PATH" >&2; exit 0; }
  if [ "${1:-}" = --sweep ]; then   # the watcher's call: no hook JSON, sweep and score now
    sweep
    score_done_tasks
    exit 0
  fi
  json="$(cat)"
  event="$(printf '%s\n' "$json" | jq -r '.hook_event_name // empty' 2>/dev/null)"
  if [ "$event" = UserPromptSubmit ]; then
    sweep
    score_done_tasks
  fi
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
