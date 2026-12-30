#!/bin/bash
#
# drop.sh — drops a task the user no longer wants: marks it dropped, stops its lead and runs its cleanup.
# Design: docs/delegation/build-tasks.md (worktree lifecycle). The user's and the board's alone (handoff-gate.sh).
#
# Usage: drop.sh <task-id>
#
# Dropped is `Status: done | Now: stopped, dropped`: it starts with `stopped`, so everything that treats a
# stopped task as ended does so for a dropped one (tasks queued after it are cancelled by the watcher). The
# branch build/<id> is kept. Refused, nothing changed: a landed task, one a pull request delivers, one its
# intake is still writing. A second run stops and cleans again and changes nothing else.
# Exit 0 dropped and cleaned, 1 refused or not finished (the reason on stderr; rerun goes on), 2 usage.
#
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations), CLEANUP_WAIT_SEC (5: how long a lead has to go).

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
CLEANUP_WAIT_SEC="${CLEANUP_WAIT_SEC:-5}"
DROP_HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# status_line, status_word, status_now, own_line
. "$DROP_HERE/handoff-gate.sh" || exit 1
# task_field, live_names, live_leads, hc_leads, hc_for_task
. "$DROP_HERE/hc-session.sh" || exit 1

refuse() {
  echo "drop: refused: $*" >&2
  exit 1
}

fail() {
  echo "drop: $*" >&2
  exit 1
}

# True when the Status already says dropped. Args: <task.md>
is_dropped() {
  local line
  line="$(status_line < "$1")"
  [ "$(status_word "$line")" = "done" ] && [ "$(status_now "$line")" = "stopped, dropped" ]
}

# Refuses a task that cannot be dropped. Args: <task.md> <id>
check_droppable() {
  local phase url round intakes
  phase="$(status_word "$(status_line < "$1")")"
  case "$phase" in
    landed|landing) refuse "$2 is $phase: it is on main already, revert it there" ;;
  esac
  url="$(own_line "$1" PR)"
  round="$(own_line "$1" "PR round")"
  if [ "$phase" = pr ] || [ -n "$url$round" ]; then
    # nothing watches a done or paused task: a closed pull request reaches it through pr.sh finish
    if { [ "$phase" = "done" ] || [ "$phase" = paused ]; } && [ -n "$url" ]; then
      refuse "a pull request delivers it: $url. Close it on GitHub, run: bash $DROP_HERE/pr.sh finish $2, then drop it"
    fi
    refuse "a pull request delivers it: ${url:-not open yet}. Close it on GitHub: the task goes back to done, then drop it"
  fi
  intakes="$(live_names hc_leads ls --json --label role=intake)" || refuse "cannot tell whether an intake of $2 still runs"
  ! printf '%s\n' "$intakes" | grep -qxF "intake-$2" || refuse "its intake (intake-$2) is still writing it, try again when it ends"
}

# Writes the dropped Status over the line it was checked against, so a lead that wrote meanwhile is checked
# again. Args: <task.md> <id>
set_dropped() {
  local try old
  for try in 1 2 3 4 5; do
    is_dropped "$1" && return 0
    old="$(awk '/^Status:/ { print; exit }' "$1")"
    check_droppable "$1" "$2"
    bash "$DROP_HERE/task-field.sh" set-line "$1" Status \
      "Status: done | Now: stopped, dropped | Next: - | Blocked on: - | Updated: $(date '+%Y-%m-%d %H:%M')" "$old" 2>/dev/null \
      && return 0
  done
  fail "could not write the Status to $1, try again"
}

# Stops every live lead of the task and waits until they are gone. Args: <task.md> <id>
stop_leads() {
  local live name tries=$((CLEANUP_WAIT_SEC * 10))
  live="$(live_leads "$1" "$2")" || fail "cannot tell whether a lead of $2 still runs: it is marked dropped, run drop again"
  for name in $live; do
    hc_for_task "$1" kill "$name" >/dev/null 2>&1 && echo "Stopped the lead $name."
  done
  while [ -n "$live" ]; do
    [ "$tries" -gt 0 ] || fail "could not stop the lead $(printf '%s' "$live" | tr '\n' ' '): $2 is marked dropped, run drop again"
    tries=$((tries - 1))
    sleep 0.1
    live="$(live_leads "$1" "$2")" || fail "cannot tell whether a lead of $2 still runs: it is marked dropped, run drop again"
  done
}

main() {
  [ "$#" -eq 1 ] || { echo "usage: drop.sh <task-id>" >&2; exit 2; }
  local id="$1" task_md repo
  case "$id" in ''|*/*|.*) echo "usage: drop.sh <task-id>" >&2; exit 2 ;; esac
  task_md="$DELEGATIONS_DIR/$id/task.md"
  [ -f "$task_md" ] || refuse "no task.md at $task_md"
  is_dropped "$task_md" || set_dropped "$task_md" "$id"
  stop_leads "$task_md" "$id"
  # a lead may have written another Status before it went
  set_dropped "$task_md" "$id"
  echo "Dropped $id."
  DELEGATIONS_DIR="$DELEGATIONS_DIR" CLEANUP_WAIT_SEC="$CLEANUP_WAIT_SEC" bash "$DROP_HERE/cleanup.sh" run "$id" || fail "the cleanup did not run, run drop again"
  repo="$(task_field "$task_md" Repo)"
  repo="${repo/#\~/$HOME}"
  if git -C "$repo" rev-parse -q --verify "refs/heads/build/$id" >/dev/null 2>&1; then
    echo "Kept the branch build/$id: bring the work back with: git -C $repo worktree add <folder> build/$id"
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
