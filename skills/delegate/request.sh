#!/bin/bash
#
# request.sh — the only way into the intake queue (docs/delegation/intake-queue.md).
#
#   request.sh "<text>" [--repo <path>] [--source <name>] [--id <id> [--answer]] [--unblocks <task-id>]
#
# Writes one Request file into INTAKE_DIR (default ~/.harlo/intake): `Id:`, `Repo:`, `Answer:`, `Unblocks:`, `Source:`
# and `Created:` lines (those that apply), a blank line, then the text verbatim. There is no type: the
# intake decides research or build from the words, and --repo is optional. --id makes a follow-up to an
# existing task: an answer to its open question (--answer) or a retry after a stop (text "-"); the repo
# comes from the task unless given. A Request file that still has a `Type:` header (an old file, a loop's)
# is accepted, the header is ignored.
# The file is written under a temp name and published under its final name
# `<YYYYMMDD-HHMMSS>-<n>.md`, so a reader never sees half a file. Then it makes sure the watcher is
# live in the leads session (the start line of SKILL.md step 8, with the env the watcher needs), since
# only the watcher dispatches Requests. --repo is stored as an absolute path. The intake lock
# (hc-session.sh) covers publish and watcher check, so a watcher about to exit cannot strand the
# Request. Prints the Request's path.
# Exit 2: empty text, a --repo that is not a directory, --answer without --id, an --id whose task folder
# does not exist, or a follow-up the task cannot take (below) (message on stderr).
# A follow-up is refused (exit 2) unless the task is paused on what it answers (`Now: intake question` for
# --answer, `Now: can't launch ...` for a retry), no intake-<id> terminal is live and no Request for the id
# is pending. --unblocks <task-id> says the new task is what a paused task waits for: the task folder must
# exist and be paused (exit 2 otherwise), and the Request carries `Unblocks: <task-id>`, which the intake
# turns into `Blocked by: <new id>` in that task's task.md. It cannot be combined with --id (a follow-up
# works on an existing task, --unblocks makes a new one): exit 2. Env: INTAKE_DIR, HARLO_LEADS_SESSION (hc-session.sh), DELEGATIONS_DIR.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/hc-session.sh" || { echo "request: cannot source hc-session.sh" >&2; exit 1; }
DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"

# Refuse a follow-up the task cannot take, with the reason on stderr (the board shows it). The task must be
# paused: Now `intake question` for an answer, Now starting `can't launch` for a retry (task_field reads the
# Status line); no live intake-<id> terminal may exist; no pending Request may name the id.
# Args: <id> <task.md> <answer yes|"">
check_follow_up() {
  local id="$1" task_md="$2" answer="$3" status now want f live
  status="$(task_field "$task_md" Status)"
  now="$(task_field "$task_md" Now)"
  if [ -n "$answer" ]; then want="intake question"; else want="can't launch"; fi
  if [ "$status" != paused ] || { [ -n "$answer" ] && [ "$now" != "intake question" ]; } || { [ -z "$answer" ] && [ "${now#"can't launch"}" = "$now" ]; }; then
    echo "request: task $id is not paused with Now: $want (Status: ${status:-?}, Now: ${now:-?})" >&2
    return 1
  fi
  live="$(hc_leads ls --json --label role=intake 2>/dev/null | jq -r --arg n "intake-$id" '.terminals[]? | select(.state == "live" and .name == $n) | .name' 2>/dev/null)"
  if [ -n "$live" ]; then
    echo "request: the intake of $id is still running ($live)" >&2
    return 1
  fi
  for f in "$INTAKE_DIR"/*.md; do
    [ -f "$f" ] || continue
    if awk -v id="$id" '/^$/ { exit } $0 == "Id: " id { found = 1 } END { exit !found }' "$f"; then
      echo "request: a Request for $id is already pending ($(basename "$f"))" >&2
      return 1
    fi
  done
  return 0
}

# Print the Request file content: header lines for each non-empty value, a blank line, the text.
# Args: <id> <repo> <answer yes|""> <unblocks> <source> <created> <text>
request_content() {
  [ -z "$1" ] || printf 'Id: %s\n' "$1"
  [ -z "$2" ] || printf 'Repo: %s\n' "$2"
  [ -z "$3" ] || printf 'Answer: %s\n' "$3"
  [ -z "$4" ] || printf 'Unblocks: %s\n' "$4"
  printf 'Source: %s\nCreated: %s\n\n%s\n' "$5" "$6" "$7"
}

# Publish the temp file under the lowest free name of this second, never replacing a Request
# (not one in the queue, not one already in sent/). `ln` fails when the name exists and is atomic
# (mv -n is a check then a rename, which two parallel writers can both pass); the file appears
# complete or not at all. Prints the final path. Args: <temp file> <stamp YYYYMMDD-HHMMSS>
place_request() {
  local tmp="$1" stamp="$2" n=1 final
  while :; do
    final="$INTAKE_DIR/$stamp-$n.md"
    if [ ! -e "$INTAKE_DIR/sent/$stamp-$n.md" ] && ln "$tmp" "$final" 2>/dev/null; then
      rm -f "$tmp"
      printf '%s\n' "$final"
      return 0
    fi
    [ -e "$final" ] || [ -e "$INTAKE_DIR/sent/$stamp-$n.md" ] || return 1   # ln failed for another reason
    n=$((n + 1))
  done
}

# Start the watcher with the env it needs: `hc run` starts it without ours, and a watcher that does
# not see INTAKE_DIR, the leads session and the rest would strand the Request or dispatch through
# the wrong session. Same start line as SKILL.md step 8, plus `env`. Returns 1 when it fails.
start_watcher() {
  set_env_args INTAKE_DIR HARLO_LEADS_SESSION DISPATCH_EVERY_SEC DELEGATIONS_DIR CHECK_EVERY_MIN MAX_INTAKES PATH
  hc_leads run --bg --no-parent --name delegation-watch env ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} bash "$HERE/delegation-watch.sh" >/dev/null
}

# Make sure a watcher is live, then wait until it is (a few checks). <restarted> = yes: the watcher
# that held the lock is exiting or gone, so hc may still list it as live for a moment: try to
# start a new one until the name is free. Returns 1 when it does not come up.
ensure_watcher() {
  local restarted="$1" state i
  if [ "$restarted" = yes ]; then
    for i in 1 2 3 4 5 6 7 8 9 10; do
      start_watcher 2>/dev/null && break
      sleep 0.5
    done
  else
    state="$(hc_leads get delegation-watch --json 2>/dev/null | jq -r '.state // "missing"' 2>/dev/null)"
    [ "$state" = live ] || start_watcher || return 1
  fi
  for i in 1 2 3 4 5 6 7 8 9 10; do
    state="$(hc_leads get delegation-watch --json 2>/dev/null | jq -r '.state // "missing"' 2>/dev/null)"
    [ "$state" != live ] || return 0
    sleep 0.5
  done
  return 1
}

main() {
  local text="" have_text=no repo="" source="cli" id="" answer="" unblocks="" tmp path locked=no restarted task_md
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo)   [ $# -ge 2 ] || { echo "request: --repo needs a path" >&2; exit 2; }; repo="$2"; shift 2 ;;
      --source) [ $# -ge 2 ] || { echo "request: --source needs a name" >&2; exit 2; }; source="$2"; shift 2 ;;
      --id)     [ $# -ge 2 ] || { echo "request: --id needs a task id" >&2; exit 2; }; id="$2"; shift 2 ;;
      --answer) answer=yes; shift ;;
      --unblocks) [ $# -ge 2 ] || { echo "request: --unblocks needs a task id" >&2; exit 2; }; unblocks="$2"; shift 2 ;;
      *) if [ "$have_text" = no ]; then text="$1"; have_text=yes; shift
         else echo "request: unexpected argument: $1" >&2; exit 2; fi ;;
    esac
  done
  case "$text" in *[![:space:]]*) ;; *) echo "request: the text is empty" >&2; exit 2 ;; esac
  [ -z "$answer" ] || [ -n "$id" ] || { echo "request: --answer needs --id" >&2; exit 2; }
  if [ -n "$unblocks" ]; then
    [ -z "$id" ] || { echo "request: --unblocks cannot be combined with --id (a follow-up works on an existing task, --unblocks makes a new one)" >&2; exit 2; }
    case "$unblocks" in */*|.*) echo "request: not a task id: $unblocks" >&2; exit 2 ;; esac
    task_md="$DELEGATIONS_DIR/$unblocks/task.md"
    [ -f "$task_md" ] || { echo "request: no task $unblocks (no $task_md)" >&2; exit 2; }
    [ "$(task_field "$task_md" Status)" = paused ] || { echo "request: task $unblocks is not paused (Status: $(task_field "$task_md" Status))" >&2; exit 2; }
  fi
  if [ -n "$id" ]; then
    case "$id" in */*|.*) echo "request: not a task id: $id" >&2; exit 2 ;; esac
    task_md="$DELEGATIONS_DIR/$id/task.md"
    [ -f "$task_md" ] || { echo "request: no task $id (no $task_md)" >&2; exit 2; }
    command -v hc >/dev/null && command -v jq >/dev/null || { echo "request: needs hc and jq on PATH" >&2; exit 1; }
    check_follow_up "$id" "$task_md" "$answer" || exit 2
    if [ -z "$repo" ]; then
      repo="$(task_field "$task_md" Repo)"
      [ "$repo" != "-" ] || repo=""
    fi
  fi
  [ -z "$repo" ] || [ -d "$repo" ] || { echo "request: --repo is not a directory: $repo" >&2; exit 2; }
  [ -z "$repo" ] || repo="$(cd "$repo" && pwd -P)"   # absolute: the intake runs from another folder
  command -v hc >/dev/null && command -v jq >/dev/null || { echo "request: needs hc and jq on PATH" >&2; exit 1; }
  mkdir -p "$INTAKE_DIR" || exit 1
  tmp="$(mktemp "$INTAKE_DIR/.request.XXXXXX")" || exit 1   # not *.md: readers never see it
  chmod 644 "$tmp"
  request_content "$id" "$repo" "$answer" "$unblocks" "$source" "$(date '+%Y-%m-%d %H:%M')" "$text" > "$tmp" || { rm -f "$tmp"; exit 1; }
  # The lock covers publishing and the watcher check: the watcher takes it for its last look at the
  # queue before it exits, so it cannot leave between the two (the Request would be stranded).
  if intake_lock_acquire request 30; then
    locked=yes
    trap 'intake_lock_release' EXIT
  else
    echo "request: could not get the intake lock, going on without it" >&2
  fi
  path="$(place_request "$tmp" "$(date '+%Y%m%d-%H%M%S')")" || { rm -f "$tmp"; exit 1; }
  restarted=no
  [ "$locked" != yes ] || [ "$INTAKE_LOCK_PREV" != watcher ] || restarted=yes   # a watcher left with the lock
  # The Request is queued whatever happens next; a missing watcher is reported, not hidden.
  ensure_watcher "$restarted" || echo "request: the watcher is not live and could not be started: $path waits" >&2
  printf '%s\n' "$path"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
