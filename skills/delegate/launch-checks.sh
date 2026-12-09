#!/bin/bash
#
# launch-checks.sh — the two checks /delegate runs around a lead launch
# (SKILL.md steps 7 and 8); `started` is also the lead's handoff step 5 check
# (agents/lead.md) on its successor. `trust` and `started` only read: they never answer a
# dialog and never kill a terminal. `main` is /delegate's step before the worktree is made;
# it rebases the repo's main checkout onto origin/main, the one thing here that writes.
#
#   launch-checks.sh trust           before the launch: exit 0 when
#                                    ~/.harlo/delegations (real path) or a
#                                    parent of it is trusted, else 1.
#                                    Untrusted, a build lead stops at the
#                                    --add-dir dialog.
#   launch-checks.sh started <name>  after the launch: exit 0 once the lead
#                                    reports that it works. A live terminal is
#                                    not enough: at a dialog it is live with no
#                                    status. Else exit 1 with the lead's screen.
#   launch-checks.sh main <repo>     before the worktree is made: `git pull --rebase origin
#                                    main` in the repo's main checkout, so the worktree
#                                    starts from the latest main. Exit 1 and change nothing
#                                    when the checkout is not on main or is dirty; on a
#                                    rebase conflict abort it, exit 1 naming the files. No
#                                    origin: skip, exit 0.
#
# Sourcing this file only defines the functions; main runs only when executed.

set -u

# hc_for_task, session_for_task live in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1

START_WAIT_SEC="${START_WAIT_SEC:-60}"   # longest wait for the lead's first work

# ---- pure ------------------------------------------------------------------------
# Args: <hc .state: live|finished|missing> <hc .status.state, "" = null>
# Prints started, failed or wait.
start_verdict() {
  local term="$1" prog="$2"
  [ "$term" = live ] || { echo failed; return; }
  case "$prog" in
    working|done)  echo started ;;
    blocked|error) echo failed ;;
    *)             echo wait ;;
  esac
}

# Prints an absolute path and each of its parents, one per line. Args: <path>
self_and_parents() {
  local path="$1"
  while [ "$path" != / ]; do echo "$path"; path="$(dirname "$path")"; done
  echo /
}

# Prints the task.md of the lead <name> (t-<id> or t-<id>-<n>), or nothing.
# Args: <name>
lead_task_md() {
  local dir="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}" id="${1#t-}"
  [ -f "$dir/$id/task.md" ] && { echo "$dir/$id/task.md"; return; }
  [ -f "$dir/${id%-*}/task.md" ] && echo "$dir/${id%-*}/task.md"
  return 0
}

# ---- impure ----------------------------------------------------------------------
check_trust() {
  local dir="$HOME/.harlo/delegations" real path trusted=false
  real="$(cd "$dir" && pwd -P)" || { echo "not trusted: $dir"; return 1; }
  while IFS= read -r path; do
    trusted="$(jq -r --arg r "$path" '.projects[$r].hasTrustDialogAccepted // false' "$HOME/.claude.json")"
    [ "$trusted" = false ] || break   # true, or jq failed
  done <<< "$(self_and_parents "$real")"
  if [ "$trusted" = true ]; then echo "trusted: $dir"; return 0; fi
  echo "not trusted: $dir"
  return 1
}

# Asks hc about the lead. Args: <name>. Sets L_TERM L_PROG L_VERDICT.
look() {
  local json
  json="$(hc_for_task "$L_TASK_MD" get "$1" --json 2>/dev/null)"
  L_TERM="$(printf '%s' "$json" | jq -r '.state // "missing"' 2>/dev/null)"
  L_PROG="$(printf '%s' "$json" | jq -r '.status.state // ""' 2>/dev/null)"
  [ -n "$L_TERM" ] || L_TERM=missing
  L_VERDICT="$(start_verdict "$L_TERM" "$L_PROG")"
}

# Looks again on every line of `hc events` (hc's snapshot, changes, heartbeats)
# until the verdict is in or START_WAIT_SEC is over. No sleep, no polling.
wait_started() {
  local name="$1" end left events_pid
  L_TASK_MD="$(lead_task_md "$name")"
  end=$(( $(date +%s) + START_WAIT_SEC ))
  exec 3< <(HC_SESSION="$(session_for_task "$L_TASK_MD")" exec hc events --terminal "$name" 2>/dev/null)
  events_pid="${!:-}"   # empty on bash 3.2; the stream then ends on its next write
  while left=$(( end - $(date +%s) )); [ "$left" -gt 0 ]; do
    read -t "$left" -r _ <&3 || break
    look "$name"
    [ "$L_VERDICT" = wait ] || break
  done
  exec 3<&-
  [ -z "$events_pid" ] || kill "$events_pid" 2>/dev/null
  # one last look when the time or the stream ran out
  [ "${L_VERDICT:-wait}" != wait ] || look "$name"

  if [ "$L_VERDICT" = started ]; then
    echo "started: $name ($L_PROG)"
    return 0
  fi
  echo "not started: $name (terminal $L_TERM, status ${L_PROG:-none}). Its screen:"
  hc_for_task "$L_TASK_MD" read "$name"
  return 1
}

# Brings the repo's main checkout up to origin/main. Args: <repo>
update_main() {
  local repo="$1" branch dirty out files
  branch="$(git -C "$repo" symbolic-ref --short HEAD 2>/dev/null)"
  [ "$branch" = main ] || { echo "$repo is on '${branch:-no branch}', not main"; return 1; }
  dirty="$(git -C "$repo" status --porcelain)"
  [ -z "$dirty" ] || { echo "main checkout $repo is dirty:"; echo "$dirty"; return 1; }
  git -C "$repo" remote get-url origin >/dev/null 2>&1 \
    || { echo "skip: $repo has no origin remote"; return 0; }
  out="$(git -C "$repo" pull --rebase origin main 2>&1)" || {
    files="$(git -C "$repo" diff --name-only --diff-filter=U)"
    if [ -z "$files" ]; then
      echo "git pull --rebase origin main failed, main untouched:"
      echo "$out"
      return 1
    fi
    git -C "$repo" rebase --abort >/dev/null 2>&1
    echo "rebase onto origin/main conflicts, main left as it was. Conflicting files:"
    echo "$files"
    return 1
  }
  echo "main is at $(git -C "$repo" rev-parse HEAD)"
}

# ---- main ------------------------------------------------------------------------
main() {
  case "${1:-}:${2:-}" in
    trust:)     check_trust ;;
    started:?*) wait_started "$2" ;;
    main:?*)    update_main "$2" ;;
    *)          echo "usage: launch-checks.sh trust | started <lead name> | main <repo>" >&2; return 2 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
