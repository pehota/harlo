#!/bin/bash
#
# launch-checks.sh — the two checks /delegate runs around a lead launch
# (intake.sh start, SKILL.md steps 7-8); `started` is also the lead's handoff step 5 check
# (agents/lead.md) on its successor. `trust` and `started` only read: they never answer a
# dialog and never kill a terminal. `accept` is run by the user only. `main` is /delegate's step before the worktree is made;
# it fetches origin/main, the one thing here that writes (refs/remotes only).
#
#   launch-checks.sh trust [<repo>]  before the launch: one `trusted:` or `not trusted:` line per
#                                    path a lead needs, exit 1 when any is not trusted. The paths:
#                                    ~/.harlo/delegations (real path; a trusted parent counts;
#                                    untrusted, a build lead stops at the --add-dir dialog); with
#                                    a repo also, as exact keys, what Claude Code keys its
#                                    worktrees on: the main checkout (the parent of the git common
#                                    dir when that is named .git, also for a linked worktree), else
#                                    (a submodule) the repo and the common dir.
#                                    Not a git repo: says so, exit 1.
#   launch-checks.sh accept <id>     the user's fix for the task's folder and a build's Repo: opens claude once for
#                                    each untrusted path, where they accept and quit, then checks
#                                    again (its exit code). Refuses without a terminal, so an agent
#                                    does not run it by accident.
#   launch-checks.sh started <name>  after the launch: exit 0 once the lead
#                                    reports that it works. A live terminal is
#                                    not enough: at a dialog it is live with no
#                                    status. Else exit 1 with the lead's screen.
#   launch-checks.sh main <repo>     before the worktree is made: `git fetch origin main`, then
#                                    prints `base: origin/main`, the ref the worktree starts from.
#                                    Never touches the repo's main checkout. No origin: prints
#                                    `base: main`, exit 0. Fetch fails: exit 1 with git's error,
#                                    do not launch.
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
# Prints whether ~/.claude.json has trust accepted for exactly <path>. Args: <path>
accepted() {
  jq -r --arg r "$1" '.projects[$r].hasTrustDialogAccepted // false' "$HOME/.claude.json"
}

# Prints the trust line of one path; exit 1 when not trusted. Args: <path> <true|anything else>
trust_line() {
  if [ "$2" = true ]; then echo "trusted: $1"; return 0; fi
  echo "not trusted: $1"
  return 1
}

# The delegations folder: trusted itself or through a parent of its real path.
check_delegations_trust() {
  local dir="$HOME/.harlo/delegations" real path trusted=false
  real="$(cd "$dir" && pwd -P)" || { echo "not trusted: $dir"; return 1; }
  while IFS= read -r path; do
    trusted="$(accepted "$path")"
    [ "$trusted" = false ] || break   # true, or jq failed
  done <<< "$(self_and_parents "$real")"
  trust_line "$dir" "$trusted"
}

# Args: <repo or "">
check_trust() {
  local repo="$1" common="" rc=0
  if [ -n "$repo" ]; then
    common="$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" \
      || { echo "not a git repo: $repo"; return 1; }
  fi
  check_delegations_trust || rc=1
  [ -n "$repo" ] || return "$rc"
  if [ "$(basename "$common")" = .git ]; then
    repo="$(dirname "$common")"
    trust_line "$repo" "$(accepted "$repo")" || rc=1
    return "$rc"
  fi
  # a submodule; a linked worktree of one is keyed on the common dir only
  if [ "$(git -C "$repo" rev-parse --absolute-git-dir)" = "$common" ]; then
    repo="$(git -C "$repo" rev-parse --show-toplevel)"
    trust_line "$repo" "$(accepted "$repo")" || rc=1
  fi
  trust_line "$common" "$(accepted "$common")" || rc=1
  return "$rc"
}

# Opens claude where accepting saves the trust of <path>. A submodule's git folder is saved only
# from a linked worktree (inside the folder itself claude saves the superproject), so that one
# gets a throwaway worktree, removed when claude ends. Args: <path> <repo or "">
open_claude() (
  if [ -z "$2" ] || [ "$(git -C "$2" rev-parse --path-format=absolute --git-common-dir)" != "$1" ]; then
    cd "$1" && claude
    return
  fi
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/harlo.XXXXXX")" || return 1
  trap 'git -C "$2" worktree remove --force "$tmp/wt" 2>/dev/null; rmdir "$tmp"' EXIT
  git -C "$2" worktree add -q --detach "$tmp/wt" && cd "$tmp/wt" && claude
)

# Args: <task id>
accept_trust() {
  local task_md="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/$1/task.md" repo line path
  [ -f "$task_md" ] || { echo "no task $1 ($task_md)" >&2; return 2; }
  repo="$(task_field "$task_md" Repo)"
  # only a build starts in the repo, as intake.sh start checks it
  [ "$(task_field "$task_md" Type)" = build ] && [ "$repo" != - ] || repo=""
  while IFS= read -r line <&3; do
    path="${line#not trusted: }"
    [ "$path" != "$line" ] || continue
    echo "Opening claude for $path: accept the trust dialog, then quit with /exit."
    open_claude "$path" "$repo"
  done 3<<< "$(check_trust "$repo")"
  check_trust "$repo"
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

# Fetches origin/main and prints the base ref for the build worktree. Never touches the
# repo's main checkout (no pull, rebase, checkout or reset). Args: <repo>
update_main() {
  local repo="$1" out
  git -C "$repo" remote get-url origin >/dev/null 2>&1 \
    || { echo "base: main"; return 0; }
  out="$(git -C "$repo" fetch origin main 2>&1)" || {
    echo "git fetch origin main failed, do not launch:"
    echo "$out"
    return 1
  }
  echo "base: origin/main"
}

# ---- main ------------------------------------------------------------------------
main() {
  case "${1:-}:${2:-}" in
    trust:*)    check_trust "${2:-}" ;;
    accept:?*)  [ -t 0 ] || { echo "accept is run by the user, in a terminal" >&2; return 2; }
                accept_trust "$2" ;;
    started:?*) wait_started "$2" ;;
    main:?*)    update_main "$2" ;;
    *)          echo "usage: launch-checks.sh trust [<repo>] | accept <task id> | started <lead name> | main <repo>" >&2; return 2 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
