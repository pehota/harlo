#!/bin/bash
#
# dispatch.sh — hands the oldest Request of the intake queue to the Coordinator
# (docs/delegation/intake-queue.md). Run only by the watcher, so there is one dispatcher.
#
#   dispatch.sh                     one call sends at most one Request
#   dispatch.sh --start-coordinator start the Coordinator when it is not live (the board's `c`)
#
# A call: no Request -> nothing. Coordinator not live -> start it, nothing more (it is sent to on
# a later call). Coordinator status not idle or done (working, blocked, starting) -> nothing.
# Else claim the oldest Request by moving it into INTAKE_DIR/sent/ (a failed move means it is gone:
# nothing), `hc send coordinator "/delegate <body>"` (plus a blank line and `Repo: <path>` when the
# Request has one) and, when the send fails, move the Request back and exit 1. Every move is `ln` then
# `rm`: unlike mv it never replaces a file, so no Request is ever lost to a name clash.
# Env: INTAKE_DIR, HARLO_LEADS_SESSION (hc-session.sh), HARLO_COORDINATOR_CMD (what the
# Coordinator runs, default `claude`; tests and smoke runs stub it).

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/hc-session.sh" || { echo "dispatch: cannot source hc-session.sh" >&2; exit 1; }
HARLO_COORDINATOR_CMD="${HARLO_COORDINATOR_CMD:-claude}"
DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"

# ---- pure parsers of a Request file ------------------------------------------------

# Print the value of a header line (`Key: value` before the first blank line). Args: <file> <Key>
request_field() {
  awk -v k="$2" '
    /^$/ { exit }
    index($0, k ": ") == 1 { print substr($0, length(k) + 3); exit }' "$1"
}

# Print the body: everything after the first blank line (the caller's $(...) drops the final newlines). Arg: <file>
request_body() {
  awk 'body { print } /^$/ && !body { body = 1 }' "$1"
}

# Print the text sent to the Coordinator. Arg: <file>
send_text() {
  local repo
  repo="$(request_field "$1" Repo)"
  printf '/delegate %s' "$(request_body "$1")"
  [ -z "$repo" ] || printf '\n\nRepo: %s' "$repo"
}

# Print the oldest Request file (by name) or nothing. No file reads.
oldest_request() {
  local f
  for f in "$INTAKE_DIR"/*.md; do
    [ -f "$f" ] && { printf '%s\n' "$f"; return 0; }
  done
  return 0
}

# ---- impure --------------------------------------------------------------------------

# Print the Coordinator's hc state and status: "<state> <status>" (state missing when unknown).
coordinator_state() {
  local st
  st="$(hc_leads get coordinator --json 2>/dev/null \
    | jq -r '[(.state // "missing"), (.status.state // "")] | join(" ")' 2>/dev/null)"
  printf '%s\n' "${st:-missing }"
}

# Start the Coordinator in the leads session. A second start fails on the name (hc keeps it
# unique among live terminals), so there is never a second one. It runs in the delegations folder,
# which /delegate already needs trusted (a trust dialog on the home folder lasts one session only
# and would block every start), with the env /delegate in it needs: `hc run` drops ours.
start_coordinator() {
  mkdir -p "$DELEGATIONS_DIR" || return 1
  set_env_args INTAKE_DIR HARLO_LEADS_SESSION DELEGATIONS_DIR
  # shellcheck disable=SC2086   # the command is split on purpose: HARLO_COORDINATOR_CMD="cmd arg"
  hc_leads run --bg --no-parent --name coordinator --label role=coordinator --cwd "$DELEGATIONS_DIR" env ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} $HARLO_COORDINATOR_CMD >/dev/null
}

# Start the Coordinator when it is not live, then wait until it is (a few checks).
ensure_coordinator() {
  local st i
  st="$(coordinator_state)"
  [ "${st%% *}" != live ] || return 0
  start_coordinator || return 1
  for i in 1 2 3 4 5 6 7 8 9 10; do
    st="$(coordinator_state)"
    [ "${st%% *}" != live ] || return 0
    sleep 0.5
  done
  return 1
}

dispatch_once() {
  local req st state status name text claimed back
  req="$(oldest_request)"
  [ -n "$req" ] || return 0
  st="$(coordinator_state)"; state="${st%% *}"; status="${st#* }"
  if [ "$state" != live ]; then
    start_coordinator || { echo "dispatch: could not start the coordinator" >&2; return 1; }
    return 0
  fi
  case "$status" in idle|done) ;; *) return 0 ;; esac
  name="$(basename "$req")"
  mkdir -p "$INTAKE_DIR/sent" || return 1
  # Claim: fails when the file is gone (someone else claimed it) or the name is taken in sent/;
  # neither ever replaces a file the way mv does.
  claimed="$INTAKE_DIR/sent/$name"
  claim_file "$req" "$claimed" || return 0
  text="$(send_text "$claimed")"
  if ! hc_leads send coordinator "$text" >/dev/null; then
    # Back into the queue under the lowest free name of its stamp: a Request that took its name
    # meanwhile is never overwritten.
    if back="$(place_file "$claimed" "$INTAKE_DIR" "$name")"; then
      echo "dispatch: sending to the coordinator failed, $(basename "$back") is back in the queue" >&2
    else
      echo "dispatch: sending to the coordinator failed and the Request could not be moved back: $claimed" >&2
    fi
    return 1
  fi
  return 0
}

main() {
  command -v hc >/dev/null && command -v jq >/dev/null || { echo "dispatch: needs hc and jq on PATH" >&2; exit 1; }
  case "${1:-}" in
    --start-coordinator) ensure_coordinator || { echo "dispatch: the coordinator did not come up" >&2; exit 1; }; exit 0 ;;
    '') dispatch_once; exit $? ;;
    *) echo "usage: dispatch.sh [--start-coordinator]" >&2; exit 2 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
