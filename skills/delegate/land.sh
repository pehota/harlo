#!/bin/bash
#
# land.sh — lands a finished build task on the repo's local main.
# Design: docs/delegation/build-tasks.md (worktree lifecycle).
#
# Usage: land.sh <task-id>
#
# Reads Type, Status, Repo and Worktree from <DELEGATIONS_DIR>/<id>/task.md.
# A land can be cancelled at any point and rerun: Status goes
# done -> landing -> landed, and the worktree is removed last, by cleanup.sh (which also removes what else the
# task made).
# The branch's tip, when it is in main, is recorded as `Landed: <sha>` before `landed`; cleanup.sh deletes the branch once
# nothing needs it.
# From `done`: refuses loudly (stderr, exit 1) and changes nothing when the
# task.md is missing, the task is not a build, its Status is not done, landing
# or landed, a pull request delivers it (Status pr, or a `PR:` header line; see pr.sh), the repo's main checkout is dirty or not on `main`, the task
# worktree is dirty, or the rebase conflicts (the rebase is aborted, main ends
# where it was and the Status line is restored byte for byte).
# Otherwise: sets `Status: landing`, runs `git rebase build/<id>` in the main
# checkout (trunk-based, never a merge; the build keeps its commit ids, which chained tasks hold), sets
# `Status: landed | Now: landed on main, not pushed`, then removes the worktree
# and prints the push command. It never pushes.
# That rebase would rewrite the commits of main that the build lacks. When one of them is pushed (in origin/main
# as known locally, no fetch), build/<id> is first rebased onto main in its worktree, and main then only
# fast-forwards to it.
# Rerun on `landing`: a rebase in progress in the repo or the worktree is reported and nothing
# changes; if build/<id> is already in main the rebase and the tree checks are
# skipped; then landed, then the removal.
# Rerun on `landed`: finishes a removal that is left (cleanup.sh: a half-deleted worktree, with only files
# missing or its .git file gone, is removed; one with other uncommitted work, or with build/<id> not landed,
# stays), else says
# nothing is left. A removal that fails exits 1 and says to rerun.
# It never pushes.
#
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations).
#
# Sourcing this file only defines the functions; main runs only when executed.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"

DELIVER_CMD=land
. "$(dirname "${BASH_SOURCE[0]}")/deliver-lib.sh" || exit 1

# Refuses unless the task is a build task in Status done, landing or landed, and is not delivered by a
# pull request; prints the phase. Args: <task.md>
check_task() {
  local task_md="$1" type phase url finish
  [ -f "$task_md" ] || refuse "no task.md at $task_md"
  type="$(header_field Type < "$task_md")"
  [ "$type" = build ] || refuse "not a build task (Type: ${type:-none})"
  phase="$(status_word "$(status_line < "$task_md")")"
  url="$(own_line "$task_md" PR)"
  finish="bash $(dirname "${BASH_SOURCE[0]}")/pr.sh finish $(basename "$(dirname "$task_md")")"
  [ "$phase" != pr ] || refuse "a pull request delivers it: ${url:-not open yet}.
land: merge it (M on the board), or close it on GitHub: the task goes back to done and L works again."
  if [ -n "$url" ]; then
    case "$phase" in
      landed) refuse "it was merged as $url.
land: finish its cleanup with: $finish" ;;
      done) refuse "a pull request delivers it: $url.
land: go on with it (P on the board), or close it on GitHub and run: $finish" ;;
      *) refuse "a pull request delivers it and a round is running (Status $phase): $url" ;;
    esac
  fi
  case "$phase" in
    done|landing|landed) echo "$phase" ;;
    *) refuse "Status is '${phase:-none}', not done" ;;
  esac
}

# Refuses unless the repo's main checkout is clean and on main, and the task
# worktree is clean. Args: <repo> <worktree>
check_trees() {
  check_dirs "$1" "$2"
  check_main_checkout "$1"
  check_clean_worktree "$2"
}

# Rebases the branch checked out in <checkout>; on a conflict aborts and returns 1. Args: <checkout> <git rebase args>...
rebase_checkout() {
  local checkout="$1" out
  shift
  out="$(git -C "$checkout" rebase "$@" 2>&1)" || {
    git -C "$checkout" rebase --abort >/dev/null 2>&1
    REBASE_ERR="$(printf '%s' "$out" | tail -n 1)"
    return 1
  }
}

# True when main has pushed commits that build/<id> lacks. Args: <repo> <id>
lacks_published() {
  local repo="$1" missing="main ^refs/heads/build/$2" origin=refs/remotes/origin/main
  git -C "$repo" rev-parse -q --verify "$origin" >/dev/null || return 1
  # shellcheck disable=SC2086
  [ "$(git -C "$repo" rev-list --count $missing --)" != "$(git -C "$repo" rev-list --count $missing "^$origin" --)" ]
}

# Rebases build/<id> onto main in its worktree. The commits of a landed predecessor are left out: they are on main,
# maybe under new ids. `Base:` in checks.md, where the build's diff starts, moves along. Args: <repo> <worktree> <id>
rebase_build() {
  local repo="$1" worktree="$2" id="$3" dir="$DELEGATIONS_DIR/$3" base pred from=""
  [ "$(git -C "$worktree" symbolic-ref --short HEAD 2>/dev/null)" = "build/$id" ] \
    || { REBASE_ERR="$worktree is not on build/$id"; return 1; }
  base="$(git -C "$repo" rev-parse main)"
  pred="$(chain_pred "$dir/task.md" "$DELEGATIONS_DIR")"
  if [ -n "$pred" ] && [ "$(status_word "$(status_line < "$DELEGATIONS_DIR/$pred/task.md")")" = landed ]; then
    from="$(git -C "$repo" merge-base --fork-point "refs/heads/build/$pred" "refs/heads/build/$id")"
    # on main under the same id: a plain rebase leaves it out, and also what main got after it
    [ -z "$from" ] || ! git -C "$repo" merge-base --is-ancestor "$from" main || from=""
  fi
  rebase_checkout "$worktree" ${from:+--onto main} "${from:-main}" || return 1
  [ ! -f "$dir/checks.md" ] || sed "s/^Base: .*/Base: $base/" "$dir/checks.md" | write_atomic "$dir/checks.md"
  return 0   # the build is rebased: a Base: that could not be written only makes the shown diff larger
}

# Puts build/<id> and main in one line without rewriting a pushed commit. Nothing to do when the build is in main
# already, for example landed with a task chained on it. Args: <repo> <worktree> <id>
land_build() {
  ! in_main "$1" "$3" || return 0
  if lacks_published "$1" "$3"; then
    rebase_build "$@" || { REBASE_ERR="rebase of build/$3 onto main failed, nothing changed: $REBASE_ERR"; return 1; }
  fi
  rebase_checkout "$1" "build/$3" || { REBASE_ERR="rebase onto build/$3 failed, main unchanged: $REBASE_ERR"; return 1; }
}

# True when build/<id> is already in main. Args: <repo> <id>
in_main() {
  git -C "$1" merge-base --is-ancestor "build/$2" main
}

# True when a rebase is running in the repo. Args: <repo>
rebase_running() {
  local repo="$1" name path
  for name in rebase-merge rebase-apply; do
    path="$(git -C "$repo" rev-parse --git-path "$name" 2>/dev/null)" || continue
    case "$path" in /*) ;; *) path="$repo/$path" ;; esac
    [ -d "$path" ] && return 0
  done
  return 1
}

set_landing() {
  set_status "$1" landing "landing build/$2, rerun land to finish" "bash skills/delegate/land.sh $2"
}

set_landed() {
  set_status "$1" landed "landed on main, not pushed" "git -C $2 push"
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

# Last step of a land: the task's cleanup, which removes the worktree; exit 1 with the state while it is there.
finish_removal() {
  local repo="$1" worktree="$2" id="$3"
  local full passed="Full check: passed." out left
  full="$(full_check_line "$DELEGATIONS_DIR/$id/full.md")"
  out="$(DELEGATIONS_DIR="$DELEGATIONS_DIR" bash "$DELIVER_CLEANUP" run "$id" 2>&1)"
  left="$(printf '%s\n' "$out" | grep -e '^left: ' -e '^cleanup: refused')"
  if [ -d "$worktree" ] || worktree_registered "$repo" "$worktree"; then
    echo "$full"   # the build is landed already
    echo "land: build/$id is landed on main and Status is landed." >&2
    echo "land: removing $worktree failed." >&2
    [ -z "$left" ] || printf '%s\n' "$left" >&2
    echo "land: rerun land to finish the removal." >&2
    exit 1
  fi
  [ "$full" = "$passed" ] || echo "$full"   # a warning is the first line the popup shows
  echo "Landed build/$id on main in $repo."
  echo "Removed the worktree $worktree."
  [ -z "$left" ] || printf '%s\n' "$left"
  branch_line "$repo" "$DELEGATIONS_DIR/$id/task.md" "$id"
  [ "$full" != "$passed" ] || echo "$full"
  echo "Not pushed."
  echo "Push with: git -C $repo push"
}

main() {
  [ "$#" -eq 1 ] || { echo "usage: land.sh <task-id>" >&2; exit 2; }
  local id="$1" task_md repo worktree phase original tip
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
    [ "$phase" = landing ] && rebase_running "$worktree" && refuse "a rebase is running in $worktree.
land: finish or abort it, then rerun land.
land: build/$id is not landed yet."
    check_trees "$repo" "$worktree"
    if [ "$phase" = done ]; then
      set_landing "$task_md" "$id" || refuse "could not write Status landing to $task_md, nothing changed"
    fi
    land_build "$repo" "$worktree" "$id" || {
      [ "$phase" = done ] && set_status_line "$task_md" "$original"
      refuse "$REBASE_ERR"
    }
  fi
  tip="$(git -C "$repo" rev-parse -q --verify "refs/heads/build/$id")"
  # recorded only when in main: a commit that reached the branch during the rebase keeps the branch
  { { ! git -C "$repo" merge-base --is-ancestor "$tip" main || record_landed "$task_md" "$tip"; } \
    && set_landed "$task_md" "$repo"; } || { echo "land: could not write Status landed to $task_md, rerun land to finish." >&2; exit 1; }
  finish_removal "$repo" "$worktree" "$id"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
