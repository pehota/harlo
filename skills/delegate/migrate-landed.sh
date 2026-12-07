#!/bin/bash
#
# migrate-landed.sh — one-time migration for the landed phase: run once by the
# user after landing this change.
# Design: docs/delegation/build-tasks.md (worktree lifecycle).
#
# Usage: migrate-landed.sh [--apply] [<delegations dir>]
#
# A build task in Status `done` whose Worktree path no longer exists was landed
# by hand: its first Status line's phase word `done` becomes `landed` (rest of
# the line kept, written atomically). Left alone: research, any other phase, a
# done build whose worktree is still there, and a done build that never landed
# (Now `stopped*` or `*never launched*`, the match delegation-watch.sh makes at
# chain-cancel).
# Default is a dry run: it lists what it would change and writes nothing.
# --apply writes.
#
# The dir defaults to ${DELEGATIONS_DIR:-~/.harlo/delegations}.

set -u

. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 1
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1

# Succeed when task.md is a done build, not never-landing, whose worktree is gone.
# Prints the gone worktree path. Args: <task.md>
gone_worktree() {
  local task_md="$1" type phase now worktree
  type="$(header_field Type < "$task_md")"
  phase="$(status_word "$(status_line < "$task_md")")"
  [ "$type" = build ] && [ "$phase" = done ] || return 1
  now="$(task_field "$task_md" Now)"
  case "$now" in stopped*|*"never launched"*) return 1 ;; esac
  worktree="$(task_field "$task_md" Worktree)"
  [ -n "$worktree" ] && [ ! -e "$worktree" ] || return 1
  printf '%s\n' "$worktree"
}

# Replaces the phase word on the first Status line with landed, atomically. Args: <task.md>
set_landed() {
  local task_md="$1" tmp="$1.tmp.$$"
  awk '!done && /^Status:/ { sub(/^Status: *done/, "Status: landed"); done = 1 } { print }' "$task_md" > "$tmp" || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$task_md"
}

main() {
  local apply=no dir="" arg task_md id worktree changed=0 left=0
  for arg in "$@"; do
    case "$arg" in
      --apply) apply=yes ;;
      *) dir="$arg" ;;
    esac
  done
  dir="${dir:-${DELEGATIONS_DIR:-$HOME/.harlo/delegations}}"
  [ -d "$dir" ] || { echo "migrate-landed: no such dir: $dir" >&2; exit 1; }

  for task_md in "$dir"/*/task.md; do
    [ -f "$task_md" ] || continue
    id="$(basename "$(dirname "$task_md")")"
    if worktree="$(gone_worktree "$task_md")"; then
      changed=$((changed + 1))
      if [ "$apply" = yes ]; then
        set_landed "$task_md" || { echo "migrate-landed: could not write $task_md" >&2; exit 1; }
        echo "landed: $id (worktree $worktree gone)"
      else
        echo "would land: $id (worktree $worktree gone)"
      fi
    else
      left=$((left + 1))
    fi
  done

  if [ "$apply" = yes ]; then
    echo "migrate-landed: $changed changed, $left left"
  else
    echo "migrate-landed: $changed to change, $left left, dry run: nothing written"
  fi
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
