#!/bin/bash
#
# deliver-lib.sh — what the two ways to deliver a done build share: land.sh (local main) and pr.sh (a pull
# request). The tree checks, the Status writes and what becomes of the landed branch. The worktree is removed by
# cleanup.sh, which this sources for worktree_registered.
# Design: docs/delegation/pull-requests.md §5, docs/delegation/build-tasks.md §9.
#
# Sourced only. The caller sets DELIVER_CMD (land or pr), the prefix of every refusal.

DELIVER_HERE="${BASH_SOURCE[0]%/*}"; [ "$DELIVER_HERE" != "${BASH_SOURCE[0]}" ] || DELIVER_HERE=.
. "$DELIVER_HERE/handoff-gate.sh" || exit 1
. "$DELIVER_HERE/hc-session.sh" || exit 1
. "$DELIVER_HERE/cleanup.sh" || exit 1

DELIVER_TASK_FIELD="$DELIVER_HERE/task-field.sh"
DELIVER_CLEANUP="$DELIVER_HERE/cleanup.sh"

refuse() {
  echo "$DELIVER_CMD: refused: $*" >&2
  exit 1
}

# ---- tree checks: each refuses (exit 1) with the reason ----------------------------------------

# Args: <repo> <worktree>
check_dirs() {
  [ -d "$1" ] || refuse "repo not found: $1"
  [ -d "$2" ] || refuse "worktree not found: $2"
}

# The repo's main checkout is on main and clean. Args: <repo> [<git status --untracked-files mode>]
check_main_checkout() {
  local repo="$1" branch
  branch="$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null)"
  [ "$branch" = main ] || refuse "$repo is on '${branch:-no branch}', not main"
  [ -z "$(git -C "$repo" status --porcelain ${2:+"--untracked-files=$2"})" ] || refuse "main checkout $repo is dirty"
}

# Args: <worktree>
check_clean_worktree() {
  [ -z "$(git -C "$1" status --porcelain)" ] || refuse "worktree $1 is dirty"
}

# ---- Status writes, through task-field.sh (lock, tmp, mv) --------------------------------------

# Replaces the first Status: line with the given full line. Args: <task.md> <line>
set_status_line() {
  bash "$DELIVER_TASK_FIELD" set-line "$1" Status "$2"
}

# The full Status line, stamped now. Args: <phase> <Now text> <Next text> [<Blocked on>]
format_status() {
  printf '%s\n' "Status: $1 | Now: $2 | Next: $3 | Blocked on: ${4:--} | Updated: $(date '+%Y-%m-%d %H:%M')"
}

# Args: <task.md> <phase> <Now text> <Next text> [<Blocked on>]
set_status() {
  set_status_line "$1" "$(format_status "${@:2}")"
}

# ---- the landed branch -------------------------------------------------------------------------

# Records what of build/<id> is delivered, a `Landed: <sha>` header line: cleanup.sh deletes the
# branch only while its tip is that commit, scorecard.sh diffs against it once the branch is gone.
# Written before `Status: landed`. Args: <task.md> <sha>
record_landed() {
  bash "$DELIVER_TASK_FIELD" put-line "$1" Landed "Landed: $2"
}

# The success line on what becomes of build/<id>; nothing when it is deleted already. Args: <repo> <task.md> <id>
branch_line() {
  local tip
  tip="$(git -C "$1" rev-parse -q --verify "refs/heads/build/$3")" || return 0
  if [ "$tip" = "$(own_line "$2" Landed)" ]; then
    echo "The branch build/$3 is deleted after its scorecard and any task built on it."
  else
    echo "Kept the branch build/$3."
  fi
}
