#!/bin/bash
#
# land.sh — lands a finished build task on the repo's local main.
# Design: docs/delegation/build-tasks.md (worktree lifecycle).
#
# Usage: land.sh <task-id>
#
# Reads Type, Status, Repo and Worktree from <DELEGATIONS_DIR>/<id>/task.md.
# Refuses loudly (stderr, exit 1) and changes nothing when the task.md is
# missing, the task is not a build, its Status is not `done`, the repo's main
# checkout is dirty or not on `main`, the task worktree is dirty, or the rebase
# conflicts (the rebase is aborted, main ends where it was).
# Otherwise: `git rebase build/<id>` in the main checkout (trunk-based, never a
# merge), removes the worktree (the branch stays), sets
# `Status: landed | Now: landed on main, not pushed`, prints the push command.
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

# Refuses unless the task is a build task in Status done. Args: <task.md>
check_task() {
  local task_md="$1" type phase
  [ -f "$task_md" ] || refuse "no task.md at $task_md"
  type="$(header_field Type < "$task_md")"
  [ "$type" = build ] || refuse "not a build task (Type: ${type:-none})"
  phase="$(status_word "$(status_line < "$task_md")")"
  [ "$phase" = done ] || refuse "Status is '${phase:-none}', not done"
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

# Rebases main onto build/<id>; on a conflict aborts and refuses. Args: <repo> <id>
rebase_main() {
  local repo="$1" id="$2" out
  out="$(git -C "$repo" rebase "build/$id" 2>&1)" || {
    git -C "$repo" rebase --abort >/dev/null 2>&1
    refuse "rebase onto build/$id failed, main unchanged: $(printf '%s' "$out" | tail -n 1)"
  }
}

# Replaces the first Status: line, atomically. Args: <task.md> <repo>
set_landed() {
  local task_md="$1" repo="$2"
  local line="Status: landed | Now: landed on main, not pushed | Next: git -C $repo push | Blocked on: - | Updated: $(date '+%Y-%m-%d %H:%M')"
  awk -v new="$line" '/^Status:/ && !done { print new; done = 1; next } { print }' "$task_md" > "$task_md.tmp" \
    && mv "$task_md.tmp" "$task_md"
}

main() {
  [ "$#" -eq 1 ] || { echo "usage: land.sh <task-id>" >&2; exit 2; }
  local id="$1" task_md repo worktree
  task_md="$DELEGATIONS_DIR/$id/task.md"
  check_task "$task_md"
  repo="$(task_field "$task_md" Repo)"
  worktree="$(task_field "$task_md" Worktree)"
  check_trees "$repo" "$worktree"
  rebase_main "$repo" "$id"
  git -C "$repo" worktree remove "$worktree" || refuse "landed on main, but removing $worktree failed; task.md not updated"
  set_landed "$task_md" "$repo"
  echo "landed build/$id on main in $repo, removed worktree $worktree, branch build/$id kept"
  echo "not pushed. Push with: git -C $repo push"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
