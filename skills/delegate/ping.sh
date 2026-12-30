#!/bin/bash
#
# ping.sh <task-id> <text> — ping the user from a lead or the watcher.
#
# Reads the ping target (`Ping:`) and the user's hc session (`Ping-session:`,
# default `default`) from the task's task.md header line, e.g.
#   Type: build | Iteration: 0/8 | Lead: t-x | Ping: t5q | Ping-session: default
# and runs `HC_SESSION=<session> hc send <target> <text>`: terminal ids are
# unique only per session, so a bare `hc send <target>` from the leads session
# could land on the wrong terminal. With `Ping: board` (tasks started by an intake) it appends
# `<YYYY-MM-DD HH:MM:SS><TAB><id><TAB><text>` to DELEGATIONS_DIR/.pings instead and exits 0.
# A text starting with `done:` is refused unless `cleanup.sh check` passes, and gets what the cleanup left.
# Exits non-zero, loud, when the task.md or
# the target is missing or hc refuses; hc's exit code and stderr pass through.
# task.md under DELEGATIONS_DIR (default ~/.harlo/delegations).

set -u
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1

id="${1:-}"
text="${2:-}"
[ -n "$id" ] && [ -n "$text" ] || { echo "usage: ping.sh <task-id> <text>" >&2; exit 2; }

task_md="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/$id/task.md"
[ -f "$task_md" ] || { echo "ping.sh: no task.md for $id ($task_md)" >&2; exit 1; }

# A task is not done before its cleanup ran; what it could not remove goes with the ping, so the user hears it.
case "$text" in
  done:*)
    here="$(dirname "${BASH_SOURCE[0]}")"
    why="$(bash "$here/cleanup.sh" check "$id" 2>&1)" \
      || { echo "ping.sh: done ping refused: ${why#cleanup: }. Run: bash $here/cleanup.sh run $id, then ping again." >&2; exit 1; }
    left="$(sed -n 's/^left: //p' "${task_md%/task.md}/cleanup.md" | awk 'NR > 1 { printf "; " } { printf "%s", $0 }')"
    [ -z "$left" ] || text="$text Not cleaned up: $left." ;;
esac

target="$(task_field "$task_md" "Ping")"
[ -n "$target" ] || { echo "ping.sh: no Ping: target in $task_md" >&2; exit 1; }

# The board is not an hc terminal: its target is a line in its inbox, DELEGATIONS_DIR/.pings, which
# the board reads on every refresh (docs/delegation/intake-queue.md). Tabs and newlines in the text
# become spaces, so one ping is one line.
if [ "$target" = board ]; then
  inbox="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/.pings"
  flat="$(printf '%s' "$text" | tr '\t\n' '  ')"
  printf '%s\t%s\t%s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$id" "$flat" >> "$inbox" || exit 1
  exit 0
fi

session="$(task_field "$task_md" "Ping-session")"

HC_SESSION="${session:-default}" hc send "$target" "$text"
