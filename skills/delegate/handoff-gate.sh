#!/bin/bash
#
# handoff-gate.sh — cap and no-progress gate on a lead's handoff launch.
# Design: docs/delegation/long-running.md (Iteration cap, no progress).
#
# Two ways to run it; both exit 2 with the block reason on stderr when the
# launch must not happen, else exit 0:
#   hook mode (no args): a PreToolUse hook on the lead's Bash calls; stdin is
#     the hook JSON. Acts only on a command with `hc run` and `--label role=lead`
#     (the successor launch): task id from `--label task=<id>`, task.md under
#     DELEGATIONS_DIR, successor number m from `--name t-<id>-<m>` (0 without a
#     suffix). Anything else exits 0 silently.
#   direct mode: handoff-gate.sh <task.md> [successor name]
# Fails open (exit 0, note on stderr) when task.md or the task label is missing:
# a broken gate must not strand a lead.
#
# Also the one home of the task.md parsers; delegation-watch.sh sources it.
# Sourcing this file only defines the functions; main runs only when executed,
# so test-handoff-gate.sh can drive gate_reason with fixture values.

set -u

DEFAULT_CAP="${DEFAULT_CAP:-8}"                    # cap when task.md has no Iteration: n/cap

# ---- pure parsers (stdin = task.md) -------------------------------------------

# Print the text after `Status: ` on the first line that starts with it.
status_line() {
  awk '/^Status:/ { sub(/^Status: */, ""); print; exit }'
}

# Print the phase word of a status line: its first word, without the `|`.
# Args: <status line>
status_word() {
  local line="$1"
  printf '%s\n' "${line%%[ |]*}"
}

# Print the value of one `<name>: <value>` field from the `Type:` header line
# only (the Restart section and Status `Now:` text mention lead names too).
# Args: <field name>, e.g. Lead, Ping, Iteration. Prints nothing if absent.
header_field() {
  awk -v k="$1" '
    /^Type:/ {
      n = split($0, part, / *\| */)
      for (i = 1; i <= n; i++)
        if (index(part[i], k ": ") == 1) { print substr(part[i], length(k) + 3); break }
      exit
    }'
}

# Print yes when the last 2 data rows of `## Handoffs` after the last
# `continued (his)` row are equal in findings count, report hash and meeting
# hash (2 handoffs that changed nothing), else no. A `continued (his)` row is
# his "continue" answer to a no-progress ping: it resets the count.
# Columns: | n | time | phase | findings | report hash | meeting hash |
handoffs_noprog() {
  awk '
    /^## / { in_table = ($0 ~ /^## Handoffs/); next }
    in_table && /^\|/ {
      if ($0 ~ /^\|[-| :]*$/) next                 # |---|---| separator
      if ($0 ~ /continued \(his\)/) { prev = ""; cur = ""; rows = 0; next }
      split($0, col, / *\| */)
      if (col[2] == "n") next                       # header row
      prev = cur; cur = col[5] "|" col[6] "|" col[7]; rows++
    }
    END { print ((rows >= 2 && prev == cur) ? "yes" : "no") }'
}

# ---- gate (pure) -----------------------------------------------------------------

# Print the successor number m of a lead name t-<id>-<m>; 0 for t-<id> (the
# first lead), no name or anything else. Strips the exact t-<id> prefix: ids
# can end in a digit (r-1204-roles-2), so trailing digits alone would mislead.
# Args: <task id> <lead name or "">
successor_number() {
  local id="$1" name="$2" m
  m="${name#t-"$id"-}"
  case "$m" in ''|*[!0-9]*) echo 0 ;; *) echo "$m" ;; esac
}

# Print the block reason for launching successor m, or nothing to allow it.
# Stdin: task.md. Args: <successor number m>.
#   cap: m > cap (cap from `Iteration: n/cap` in the Type: header, missing or
#   invalid => DEFAULT_CAP). Handoff step 3 bumps Iteration before the launch,
#   so m, not n, is the number to check: m > cap is "launching lead's n >= cap".
#   no progress: handoffs_noprog says yes. Cap is checked first.
gate_reason() {
  local m="$1" task iter cap cause=""
  task="$(cat)"
  iter="$(printf '%s\n' "$task" | header_field Iteration)"
  cap="$DEFAULT_CAP"
  case "$iter" in */*) cap="${iter#*/}" ;; esac
  case "$cap" in ''|*[!0-9]*) cap="$DEFAULT_CAP" ;; esac
  case "$m" in ''|*[!0-9]*) m=0 ;; esac
  if [ "$m" -gt "$cap" ]; then
    cause="cap: Iteration would go past the cap ($m/$cap)"
  elif [ "$(printf '%s\n' "$task" | handoffs_noprog)" = yes ]; then
    cause="no progress: the last 2 handoffs changed nothing"
  fi
  [ -n "$cause" ] || return 0
  printf 'handoff blocked by handoff-gate.sh (%s): do not hand off. Set Iteration:, Lead: and the ## Restart line back to your own values; send a need-you ping that says what is stuck, with Q: continue or stop?; set Status: paused; end your turn.\n' "$cause"
}

# ---- impure: decide for one task.md, exit like a PreToolUse hook ---------------
# Args: <task.md> <task id> <successor name or "">. Exits 2 with the reason on
# stderr when blocked, else 0. Missing task.md: note on stderr, exit 0.
decide() {
  local file="$1" id="$2" name="$3" reason
  if [ ! -f "$file" ]; then
    echo "handoff-gate: no task.md at $file, launch allowed" >&2
    exit 0
  fi
  reason="$(gate_reason "$(successor_number "$id" "$name")" < "$file")"
  [ -n "$reason" ] || exit 0
  printf '%s\n' "$reason" >&2
  exit 2
}

# Hook mode: stdin is the PreToolUse JSON; acts only on a lead launch.
hook() {
  local cmd id name
  command -v jq >/dev/null || { echo "handoff-gate: jq not on PATH, launch allowed" >&2; exit 0; }
  # one line: a launch may be split with `\` continuations
  cmd="$(jq -r '.tool_input.command // empty' | sed 's/\\$//' | tr '\n' ' ')"
  case "$cmd" in *"hc run"*) ;; *) exit 0 ;; esac
  case "$cmd" in *"--label role=lead"*) ;; *) exit 0 ;; esac
  id="$(printf '%s\n' "$cmd" | sed -n 's/.*--label task=\([^ ]*\).*/\1/p')"
  name="$(printf '%s\n' "$cmd" | sed -n 's/.*--name \([^ ]*\).*/\1/p')"
  if [ -z "$id" ]; then
    echo "handoff-gate: lead launch without --label task=<id>, launch allowed" >&2
    exit 0
  fi
  decide "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/$id/task.md" "$id" "$name"
}

main() {
  if [ "$#" -eq 0 ]; then hook; fi
  decide "$1" "$(basename "$(dirname "$1")")" "${2:-}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
