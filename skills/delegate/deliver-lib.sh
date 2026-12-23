#!/bin/bash
#
# deliver-lib.sh — what the two ways to deliver a done build share: land.sh (local main) and pr.sh (a pull
# request). The tree checks, the Status writes, the landed branch and the worktree removal.
# Design: docs/delegation/pull-requests.md §5, docs/delegation/build-tasks.md §9.
#
# Sourced only. The caller sets DELIVER_CMD (land or pr), the prefix of every refusal.

. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 1
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1

DELIVER_TASK_FIELD="$(dirname "${BASH_SOURCE[0]}")/task-field.sh"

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

# Args: <task.md> <phase> <Now text> <Next text> [<Blocked on>]
set_status() {
  set_status_line "$1" "Status: $2 | Now: $3 | Next: $4 | Blocked on: ${5:--} | Updated: $(date '+%Y-%m-%d %H:%M')"
}

# ---- the landed branch -------------------------------------------------------------------------

# Records what of build/<id> is delivered, a `Landed: <sha>` header line: close-done-leads.sh deletes the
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

# ---- worktree removal --------------------------------------------------------------------------

# True when git still lists the worktree. Args: <repo> <worktree>
worktree_registered() {
  local repo="$1" worktree="$2" physical
  physical="$(cd "$(dirname "$worktree")" 2>/dev/null && pwd -P)/$(basename "$worktree")"
  git -C "$repo" worktree list --porcelain | grep -qxF -e "worktree $worktree" -e "worktree $physical"
}

# Removes a half-deleted worktree directory that has lost its .git file (git
# refuses to remove it then). Only the exact registered worktree path, never
# the repo itself or a parent of it. Args: <repo> <worktree>
remove_gitless_dir() {
  local repo="$1" worktree="$2" physical_repo physical_wt
  [ -n "$worktree" ] || return 1
  physical_repo="$(cd "$repo" && pwd -P)" || return 1
  physical_wt="$(cd "$worktree" && pwd -P)" || return 1
  [ "$physical_wt" != / ] || return 1
  case "$physical_repo/" in "$physical_wt/"*) return 1 ;; esac
  worktree_registered "$repo" "$worktree" || return 1
  rm -rf "$worktree"
}

# Removes the worktree and whatever is left of it. Plain remove first (git refuses it on a dirty one);
# --force, and deleting a directory that lost its .git file, only when the caller's proof that no work is
# lost holds: a command, run as given. Missing dir: prune. Returns 1 when it is still there.
# Args: <repo> <worktree> <proof command> [<arg>...]
remove_worktree() {
  local repo="$1" worktree="$2"
  shift 2
  if [ -d "$worktree" ]; then
    git -C "$repo" worktree remove "$worktree" 2>/dev/null \
      || { "$@" && git -C "$repo" worktree remove --force "$worktree"; } \
      || { [ ! -e "$worktree/.git" ] && "$@" && remove_gitless_dir "$repo" "$worktree"; }
  fi
  [ -d "$worktree" ] || git -C "$repo" worktree prune
  [ ! -d "$worktree" ] && ! worktree_registered "$repo" "$worktree"
}
