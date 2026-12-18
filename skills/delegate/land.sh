#!/bin/bash
#
# land.sh — lands a finished build task on the repo's local main.
# Design: docs/delegation/build-tasks.md (worktree lifecycle).
#
# Usage: land.sh <task-id>
#
# Reads Type, Status, Repo and Worktree from <DELEGATIONS_DIR>/<id>/task.md.
# A land can be cancelled at any point and rerun: Status goes
# done -> landing -> landed, and the worktree is removed last.
# From `done`: refuses loudly (stderr, exit 1) and changes nothing when the
# task.md is missing, the task is not a build, its Status is not done, landing
# or landed, the repo's main checkout is dirty or not on `main`, the task
# worktree is dirty, or the rebase conflicts (the rebase is aborted, main ends
# where it was and the Status line is restored byte for byte).
# Otherwise: sets `Status: landing`, runs `git rebase build/<id>` in the main
# checkout (trunk-based, never a merge), sets
# `Status: landed | Now: landed on main, not pushed`, then removes the worktree
# (the branch stays) and prints the push command. It never pushes.
# Rerun on `landing`: a rebase in progress in the repo is reported and nothing
# changes; if build/<id> is already in main the rebase and the tree checks are
# skipped; then landed, then the removal.
# Rerun on `landed`: finishes a removal that is left (a half-deleted worktree is
# removed with --force, only because build/<id> is in main, so no committed work
# is lost; one that lost its .git file is deleted as a directory and pruned, only
# then and only if it is the registered worktree path; a registered worktree
# whose directory is gone is pruned), else says
# nothing is left. A removal that fails exits 1 and says to rerun.
# It never pushes.
#
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations).
#
# Sourcing this file only defines the functions; main runs only when executed.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"

. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 1
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1

refuse() {
  echo "land: refused: $*" >&2
  exit 1
}

# Refuses unless the task is a build task in Status done, landing or landed;
# prints the phase. Args: <task.md>
check_task() {
  local task_md="$1" type phase
  [ -f "$task_md" ] || refuse "no task.md at $task_md"
  type="$(header_field Type < "$task_md")"
  [ "$type" = build ] || refuse "not a build task (Type: ${type:-none})"
  phase="$(status_word "$(status_line < "$task_md")")"
  case "$phase" in
    done|landing|landed) echo "$phase" ;;
    *) refuse "Status is '${phase:-none}', not done" ;;
  esac
}

# Refuses unless the repo's main checkout is clean and on main, and the task
# worktree is clean. Args: <repo> <worktree>
check_trees() {
  local repo="$1" worktree="$2" branch
  [ -d "$repo" ] || refuse "repo not found: $repo"
  [ -d "$worktree" ] || refuse "worktree not found: $worktree"
  branch="$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null)"
  [ "$branch" = main ] || refuse "$repo is on '${branch:-no branch}', not main"
  [ -z "$(git -C "$repo" status --porcelain)" ] || refuse "main checkout $repo is dirty"
  [ -z "$(git -C "$worktree" status --porcelain)" ] || refuse "worktree $worktree is dirty"
}

# Rebases main onto build/<id>; on a conflict aborts and returns 1. Args: <repo> <id>
rebase_main() {
  local repo="$1" id="$2" out
  out="$(git -C "$repo" rebase "build/$id" 2>&1)" || {
    git -C "$repo" rebase --abort >/dev/null 2>&1
    REBASE_ERR="$(printf '%s' "$out" | tail -n 1)"
    return 1
  }
}

# True when build/<id> is already in main. Args: <repo> <id>
in_main() {
  git -C "$1" merge-base --is-ancestor "build/$2" main
}

# True when a rebase is running in the repo. Args: <repo>
rebase_running() {
  local repo="$1" name path
  for name in rebase-merge rebase-apply; do
    path="$(git -C "$repo" rev-parse --git-path "$name")"
    case "$path" in /*) ;; *) path="$repo/$path" ;; esac
    [ -d "$path" ] && return 0
  done
  return 1
}

# Replaces the first Status: line with the given full line, through task-field.sh (lock, tmp, mv).
# Args: <task.md> <line>
set_status_line() {
  bash "$(dirname "${BASH_SOURCE[0]}")/task-field.sh" set-line "$1" Status "$2"
}

set_landing() {
  set_status_line "$1" "Status: landing | Now: landing build/$2, rerun land to finish | Next: bash skills/delegate/land.sh $2 | Blocked on: - | Updated: $(date '+%Y-%m-%d %H:%M')"
}

set_landed() {
  set_status_line "$1" "Status: landed | Now: landed on main, not pushed | Next: git -C $2 push | Blocked on: - | Updated: $(date '+%Y-%m-%d %H:%M')"
}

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

# Removes the worktree and whatever is left of it. Plain remove first; --force
# only when build/<id> is in main (no committed work is lost); a directory
# without its .git file is deleted and pruned, also only when build/<id> is in
# main. Missing dir: prune. Returns 1 when it is still there.
# Args: <repo> <worktree> <id>
remove_worktree() {
  local repo="$1" worktree="$2" id="$3"
  if [ -d "$worktree" ]; then
    git -C "$repo" worktree remove "$worktree" 2>/dev/null \
      || { in_main "$repo" "$id" && git -C "$repo" worktree remove --force "$worktree"; } \
      || { [ ! -e "$worktree/.git" ] && in_main "$repo" "$id" && remove_gitless_dir "$repo" "$worktree"; }
  fi
  [ -d "$worktree" ] || git -C "$repo" worktree prune
  [ ! -d "$worktree" ] && ! worktree_registered "$repo" "$worktree"
}

# Prints the last full check's result line from <task dir>/full.md. The `Result:` header is written by
# `run-checks.sh --full` from its own results (see there); nothing is re-derived here.
# No file (also after `full: none`): none recorded. A file from before the header: not recorded.
# Args: <full.md path>
full_check_line() {
  local result
  [ -f "$1" ] || { echo "Full check: none recorded."; return 0; }
  result="$(sed -n 's/^Result: //p' "$1" | head -n 1)"
  if [ -n "$result" ]; then echo "Full check: $result."; else echo "Full check: result not recorded, see $1."; fi
}

# Last step of a land: removes the worktree, exit 1 with the state on failure.
finish_removal() {
  local repo="$1" worktree="$2" id="$3"
  local full passed="Full check: passed."
  full="$(full_check_line "$DELEGATIONS_DIR/$id/full.md")"
  remove_worktree "$repo" "$worktree" "$id" || {
    echo "$full"   # the build is landed already
    echo "land: build/$id is landed on main and Status is landed." >&2
    echo "land: removing $worktree failed." >&2
    echo "land: rerun land to finish the removal." >&2
    exit 1
  }
  [ "$full" = "$passed" ] || echo "$full"   # a warning is the first line the popup shows
  echo "Landed build/$id on main in $repo."
  echo "Removed the worktree $worktree."
  echo "Kept the branch build/$id."
  [ "$full" != "$passed" ] || echo "$full"
  echo "Not pushed."
  echo "Push with: git -C $repo push"
}

main() {
  [ "$#" -eq 1 ] || { echo "usage: land.sh <task-id>" >&2; exit 2; }
  local id="$1" task_md repo worktree phase original
  task_md="$DELEGATIONS_DIR/$id/task.md"
  phase="$(check_task "$task_md")" || exit 1
  repo="$(task_field "$task_md" Repo)"
  worktree="$(task_field "$task_md" Worktree)"

  if [ "$phase" = landed ]; then
    if [ -d "$worktree" ] || worktree_registered "$repo" "$worktree"; then
      finish_removal "$repo" "$worktree" "$id"
    else
      echo "Build build/$id is already landed."
      echo "Its worktree is removed, nothing is left to do."
    fi
    exit 0
  fi

  original="$(awk '/^Status:/ { print; exit }' "$task_md")"
  if [ "$phase" = landing ]; then
    rebase_running "$repo" && refuse "a rebase is running in $repo.
land: finish or abort it, then rerun land.
land: build/$id is not landed yet."
  fi
  if [ "$phase" = landing ] && in_main "$repo" "$id"; then
    : # the rebase already ran; only landed and the removal are left
  else
    check_trees "$repo" "$worktree"
    if [ "$phase" = done ]; then
      set_landing "$task_md" "$id" || refuse "could not write Status landing to $task_md, nothing changed"
    fi
    rebase_main "$repo" "$id" || {
      [ "$phase" = done ] && set_status_line "$task_md" "$original"
      refuse "rebase onto build/$id failed, main unchanged: $REBASE_ERR"
    }
  fi
  set_landed "$task_md" "$repo" || { echo "land: could not write Status landed to $task_md, rerun land to finish." >&2; exit 1; }
  finish_removal "$repo" "$worktree" "$id"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
