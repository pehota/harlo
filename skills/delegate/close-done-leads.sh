#!/bin/bash
#
# close-done-leads.sh — closes the lead terminals of done, landed, landing or waiting `pr` tasks and
# starts their scorecards and the cleanup sweep. Design: docs/delegation/long-running.md §3.6.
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
# A done or landed task whose scorecard.md has no agent_seconds row (scored before there was one) gets only
# that row (`scorecard.sh --agent-time`), the same way, with agent-time.log as the marker.
# A task that is over (timeline_over: a build once landed) whose card has an agent_seconds row but no number
# in lead_seconds gets its lead and cycle time (`scorecard.sh --times`), with times.log as the marker.
# Last it starts `cleanup.sh sweep` detached (see there): it cleans every ended task that is not clean yet and
# deletes the branches of landed builds that nothing needs.
# Never prints to stdout (UserPromptSubmit stdout joins his context); logs go
# to stderr; always exits 0, so it never blocks his prompt.
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations), SCORECARD_SH (default the
# scorecard.sh next to this file), CLEANUP_SH (default the cleanup.sh there); tests stub both.
# Sourcing this file only defines the functions; main runs only when executed,
# so test-close-done-leads.sh can drive done_kill and lead_task directly.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
SCORECARD_SH="${SCORECARD_SH:-$(dirname "${BASH_SOURCE[0]}")/scorecard.sh}"
CLEANUP_SH="${CLEANUP_SH:-$(dirname "${BASH_SOURCE[0]}")/cleanup.sh}"

# The task.md parsers (status_line, status_word) live in handoff-gate.sh.
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 0
# hc_leads, HARLO_LEADS_SESSION live in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 0
# timeline_over lives in timeline.sh.
. "$(dirname "${BASH_SOURCE[0]}")/timeline.sh" || exit 0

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
  local file dir ids=()
  for file in "$DELEGATIONS_DIR"/*/task.md; do
    [ -f "$file" ] && { dir="${file%/*}"; ids+=("${dir##*/}"); }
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

# Run scorecard.sh over task dirs, one after another, in one detached job; each dir's output goes to its
# <log>. The logs are created before the job starts (the started markers), so the next prompt does not
# start the same task again. Nothing reaches the hook's stdout. Args: <log name> <scorecard flag or ""> <dir>...
start_scoring() {
  local log="$1" flag="$2" dir todo=()
  shift 2
  for dir in "$@"; do
    : > "$dir/$log" 2>/dev/null && todo+=("$dir")
  done
  [ ${#todo[@]} -gt 0 ] || return 0
  # shellcheck disable=SC2016  # $1 and $@ expand in the job, not here
  nohup bash -c 'sc="$1" log="$2" flag="$3"; shift 3; for d in "$@"; do bash "$sc" ${flag:+"$flag"} "$d" >> "$d/$log" 2>&1; done' \
    _ "$SCORECARD_SH" "$log" "$flag" "${todo[@]}" </dev/null >/dev/null 2>&1 &
}

# yes when the task in <dir> is finished, so scored (score_due). Args: <task dir>
score_due_in() {
  score_due "$(status_word "$(status_line < "$1/task.md")")"
}

# Score every finished task without scorecard.md or scorecard.log.
score_done_tasks() {
  local file dir todo=()
  for file in "$DELEGATIONS_DIR"/*/task.md; do
    [ -f "$file" ] || continue
    dir="${file%/*}"
    if [ -e "$dir/scorecard.md" ] || [ -e "$dir/scorecard.log" ]; then continue; fi
    [ "$(score_due_in "$dir")" = yes ] || continue
    todo+=("$dir")
  done
  [ ${#todo[@]} -gt 0 ] || return 0
  start_scoring scorecard.log "" "${todo[@]}"
  echo "close-done-leads: scoring ${#todo[@]} finished task(s) in the background" >&2
}

# Runs `scorecard.sh <flag>` once (marker <log>) for the tasks whose scorecard has no line matching
# <pattern> and whose dir passes <due>. One grep over the cards not yet tried: the sweep runs every
# watcher cycle. Args: <log> <flag> <pattern> <due function> <what is added>
backfill() {
  local log="$1" flag="$2" pattern="$3" due="$4" what="$5" card dir cards=() todo=()
  for card in "$DELEGATIONS_DIR"/*/scorecard.md; do
    dir="${card%/*}"
    if [ -f "$card" ] && [ -f "$dir/task.md" ] && [ ! -e "$dir/$log" ]; then cards+=("$card"); fi
  done
  [ ${#cards[@]} -gt 0 ] || return 0
  while IFS= read -r card; do
    [ -n "$card" ] || continue
    dir="${card%/*}"
    "$due" "$dir" && todo+=("$dir")
  done <<< "$(grep -L "$pattern" "${cards[@]}")"
  [ ${#todo[@]} -gt 0 ] || return 0
  start_scoring "$log" "$flag" "${todo[@]}"
  echo "close-done-leads: adding $what to ${#todo[@]} scorecard(s) in the background" >&2
}

# Succeeds when the task in <dir> gets its agent time. Args: <task dir>
agent_time_due() {
  [ "$(score_due_in "$1")" = yes ]
}

# Succeeds when the task in <dir> gets its lead and cycle time. Not before its card has the agent time:
# both jobs rewrite the card, and at once one would lose the other's row. Args: <task dir>
times_due() {
  timeline_over "$1/task.md" && grep -q '^| agent_seconds |' "$1/scorecard.md"
}

# Add what a finished task's scorecard lacks: its agent time, then its lead and cycle time.
backfill_scorecards() {
  backfill agent-time.log --agent-time '^| agent_seconds |' agent_time_due "agent time"
  backfill times.log --times '^| lead_seconds | [0-9]' times_due "lead and cycle time"
}

# Starts `cleanup.sh sweep` detached: it cleans every ended task that is not clean yet (a lead stopped by the
# user, a crash between an end and its cleanup) and deletes the landed branches that nothing needs.
start_cleanup() {
  DELEGATIONS_DIR="$DELEGATIONS_DIR" nohup bash "$CLEANUP_SH" sweep </dev/null >/dev/null 2>&1 &
}

main() {
  local json event
  command -v jq >/dev/null || { echo "close-done-leads: jq not on PATH" >&2; exit 0; }
  if [ "${1:-}" = --sweep ]; then   # the watcher's call: no hook JSON, sweep and score now
    sweep
    score_done_tasks
    backfill_scorecards
    start_cleanup
    exit 0
  fi
  json="$(cat)"
  event="$(printf '%s\n' "$json" | jq -r '.hook_event_name // empty' 2>/dev/null)"
  if [ "$event" = UserPromptSubmit ]; then
    sweep
    score_done_tasks
    backfill_scorecards
    start_cleanup
  fi
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
