#!/bin/bash
#
# request.sh — the only way into the intake queue (docs/delegation/intake-queue.md).
#
#   request.sh "<text>" [--repo <path>] [--source <name>]
#
# Writes one Request file into INTAKE_DIR (default ~/.harlo/intake): `Repo:`, `Source:` and
# `Created:` lines, a blank line, then the text verbatim. The file is written under a temp
# name and published under its final name `<YYYYMMDD-HHMMSS>-<n>.md`, so a reader never sees half a
# file. Then it makes sure the watcher is live in the leads session (the start line of
# SKILL.md step 8, with the env the watcher needs), since only the watcher dispatches Requests.
# --repo is stored as an absolute path. The intake lock (hc-session.sh) covers publish and watcher
# check, so a watcher about to exit cannot strand the Request. Prints the Request's path.
# Exit 2: empty text or a --repo that is not a directory (message on stderr).
# Env: INTAKE_DIR, HARLO_LEADS_SESSION (hc-session.sh).

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/hc-session.sh" || { echo "request: cannot source hc-session.sh" >&2; exit 1; }

# Print the Request file content. Args: <repo or ""> <source> <created> <text>
request_content() {
  [ -z "$1" ] || printf 'Repo: %s\n' "$1"
  printf 'Source: %s\nCreated: %s\n\n%s\n' "$2" "$3" "$4"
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
  set_env_args INTAKE_DIR HARLO_LEADS_SESSION HARLO_COORDINATOR_CMD DISPATCH_EVERY_SEC DELEGATIONS_DIR CHECK_EVERY_MIN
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
  local text="" have_text=no repo="" source="cli" tmp path locked=no restarted
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo)   [ $# -ge 2 ] || { echo "request: --repo needs a path" >&2; exit 2; }; repo="$2"; shift 2 ;;
      --source) [ $# -ge 2 ] || { echo "request: --source needs a name" >&2; exit 2; }; source="$2"; shift 2 ;;
      *) if [ "$have_text" = no ]; then text="$1"; have_text=yes; shift
         else echo "request: unexpected argument: $1" >&2; exit 2; fi ;;
    esac
  done
  case "$text" in *[![:space:]]*) ;; *) echo "request: the text is empty" >&2; exit 2 ;; esac
  [ -z "$repo" ] || [ -d "$repo" ] || { echo "request: --repo is not a directory: $repo" >&2; exit 2; }
  [ -z "$repo" ] || repo="$(cd "$repo" && pwd -P)"   # absolute: /delegate runs from another folder
  command -v hc >/dev/null && command -v jq >/dev/null || { echo "request: needs hc and jq on PATH" >&2; exit 1; }
  mkdir -p "$INTAKE_DIR" || exit 1
  tmp="$(mktemp "$INTAKE_DIR/.request.XXXXXX")" || exit 1   # not *.md: readers never see it
  chmod 644 "$tmp"
  request_content "$repo" "$source" "$(date '+%Y-%m-%d %H:%M')" "$text" > "$tmp" || { rm -f "$tmp"; exit 1; }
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
