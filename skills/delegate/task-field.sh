#!/bin/bash
#
# task-field.sh — the one script writer of task.md header fields (a lock, then a copy in the same
# folder, then mv). Design: docs/delegation/build-tasks.md (task.md writers).
#
#   task-field.sh set <task.md> <field> <value>       replace the value of `<field>: ` in the header
#   task-field.sh set-line <task.md> <field> <line> [<old line>]   replace the first header line that starts
#                                                     `<field>:`; with <old line> only while it is still that
#   task-field.sh put-line <task.md> <field> <line>   the same, or insert it under the Status line when there is none
#   task-field.sh drop-line <task.md> <field>         delete that line (none there: exit 0)
#   task-field.sh batch <task.md> <operation>...      several of the above under one lock and one mv, in order,
#                                                     each `set|set-line|put-line <field> <value>` (no <old line>)
#                                                     or `drop-line <field>`; one fails: nothing is written
#
# The header is every line before the first `## ` heading. `set` finds the first `|`-separated
# `<field>: <value>` segment (Lead on the Type line, the phase word of the Status line) and keeps the
# rest of the line byte for byte; a value with `|` or a newline is refused (exit 2). `set-line` is for a
# whole line, e.g. the Status line. Nothing to replace: exit 1, task.md untouched. Writers in parallel
# wait for the lock (mkdir, bash 3.2 and macOS safe: no flock); a lock held by a dead pid is taken over;
# one held over TASK_FIELD_WAIT_SEC (10; tenths allowed, e.g. 0.2; 0 gives up at once) seconds is an
# error (exit 1). task.md is swapped by mv, so it is never half-written; a reader that opened the old
# file keeps the old content.
# A Status that changes goes into the task's timeline.log (timeline.sh); TIMELINE_LATE=no skips the look before
# the write.
# Exit 0 written, 1 nothing written, 2 usage.

set -u

TASK_FIELD_WAIT_SEC="${TASK_FIELD_WAIT_SEC:-10}"
LOCK=""

TF_HERE="${BASH_SOURCE[0]%/*}"; [ "$TF_HERE" != "${BASH_SOURCE[0]}" ] || TF_HERE=.
. "$TF_HERE/timeline.sh" 2>/dev/null || timeline_sync() { :; }

release_lock() {
  [ -n "$LOCK" ] || return 0
  rm -rf "$LOCK"
  LOCK=""
}

# Args: <task.md>. Takes <task.md>.lock, waiting up to TASK_FIELD_WAIT_SEC (polls every 0.05 s, so 20 tries
# a second; the count is worked out only when the lock is busy).
take_lock() {
  local lock="$1.lock" tries=0 max="" holder
  while ! mkdir "$lock" 2>/dev/null; do
    holder="$(cat "$lock/pid" 2>/dev/null)"
    if [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; then
      # a writer removes its pid before it exits: a pid that is gone or new by now means the lock changed hands
      [ "$(cat "$lock/pid" 2>/dev/null)" = "$holder" ] || continue
      rm -f "$lock/pid"; rmdir "$lock" 2>/dev/null   # its writer died
      continue
    fi
    [ -n "$max" ] || max="$(awk -v s="$TASK_FIELD_WAIT_SEC" 'BEGIN { printf "%d", s * 20 }')"
    tries=$((tries + 1))
    [ "$tries" -le "$max" ] || { echo "task-field: lock $lock held for ${TASK_FIELD_WAIT_SEC}s, nothing written" >&2; return 1; }
    sleep 0.05
  done
  echo "$$" > "$lock/pid"
  LOCK="$lock"
}

# Puts the operations into the environment for OPS_PROG: TF_N, and TF_OP<i> TF_FIELD<i> TF_VALUE<i> TF_OLD<i>.
# Fails on a list that is not whole operations. Args: <operation>...
export_ops() {
  local i=0 args value
  while [ "$#" -gt 0 ]; do
    case "$1" in
      set|set-line|put-line) args=3 ;;
      drop-line) args=2 ;;
      *) return 1 ;;
    esac
    [ "$#" -ge "$args" ] && [ -n "$2" ] || return 1
    i=$((i + 1))
    value=""; [ "$args" -eq 2 ] || value="$3"
    export "TF_OP$i=$1" "TF_FIELD$i=$2" "TF_VALUE$i=$value" "TF_OLD$i="
    shift "$args"
  done
  export TF_N="$i"
  [ "$i" -gt 0 ]
}

# Refuses (2) a value that would break the header.
check_values() {
  local i=1 op value
  while [ "$i" -le "$TF_N" ]; do
    op="TF_OP$i"; value="TF_VALUE$i"
    case "${!value}" in *$'\n'*) echo "task-field: a value must be one line" >&2; return 2 ;; esac
    if [ "${!op}" = set ]; then
      case "${!value}" in *"|"*) echo "task-field: a value cannot contain |" >&2; return 2 ;; esac
    fi
    i=$((i + 1))
  done
}

# awk: applies the operations in order to the lines of the file, then prints them. The header ends at the first
# `## ` heading. Operation <i> finds nothing to replace: exit 10 + <i>, nothing printed.
OPS_PROG='
function header_end(   i) {
  for (i = 1; i <= len; i++) if (line[i] ~ /^## /) return i - 1
  return len
}
# The first header line that starts with <prefix> and, when <old> is given, is <old>; 0 when none.
function find(prefix, old,   i, end) {
  end = header_end()
  for (i = 1; i <= end; i++)
    if (index(line[i], prefix) == 1 && (old == "" || line[i] "" == old)) return i
  return 0
}
function set_segment(field, value,   i, j, n, end, seg, out, s, lead, body, trail, found) {
  end = header_end()
  for (i = 1; i <= end && !found; i++) {
    n = split(line[i], seg, "|"); out = ""
    for (j = 1; j <= n; j++) {
      s = seg[j]; lead = s; sub(/[^ ].*$/, "", lead); body = substr(s, length(lead) + 1)
      if (!found && (body == field ":" || index(body, field ": ") == 1)) {
        trail = (body ~ / $/ && j < n) ? " " : ""
        s = lead field ": " value trail; found = 1
      }
      out = out (j > 1 ? "|" : "") s
    }
    line[i] = out
  }
  return found
}
function apply(op, field, value, old,   at, i) {
  if (op == "set") return set_segment(field, value)
  at = find(field ":", old)
  if (op == "drop-line") {
    if (at) { for (i = at; i < len; i++) line[i] = line[i + 1]; len-- }
    return 1
  }
  if (at) { line[at] = value; return 1 }
  if (op != "put-line" || !(at = find("Status:", ""))) return 0
  for (i = len; i > at; i--) line[i + 1] = line[i]
  line[at + 1] = value; len++
  return 1
}
{ line[++len] = $0 }
END {
  for (o = 1; o <= ENVIRON["TF_N"] + 0; o++)
    if (!apply(ENVIRON["TF_OP" o], ENVIRON["TF_FIELD" o], ENVIRON["TF_VALUE" o], ENVIRON["TF_OLD" o])) exit 10 + o
  for (i = 1; i <= len; i++) print line[i]
}'

# Rewrites <task.md> by the exported operations. Args: <task.md>
rewrite() {
  local task_md="$1" tmp="$1.tmp.$$" rc failed
  take_lock "$task_md" || return 1
  if cp -p "$task_md" "$tmp" && awk "$OPS_PROG" "$task_md" > "$tmp"; then
    mv "$tmp" "$task_md" && { release_lock; return 0; }   # tmp is gone, nothing to remove
    rc=$?
  else
    rc=$?
    failed=TF_FIELD1; [ "$rc" -le 10 ] || failed="TF_FIELD$((rc - 10))"
    rc=1
    echo "task-field: ${!failed} not found in the header of $task_md, nothing written" >&2
  fi
  rm -f "$tmp"
  release_lock
  return "$rc"
}

main() {
  local cmd="${1:-}" task_md="${2:-}" ok=""
  case "$cmd" in
    set|put-line) [ "$#" -eq 4 ] && export_ops "$cmd" "$3" "$4" && ok=yes ;;
    set-line) { [ "$#" -eq 4 ] || [ "$#" -eq 5 ]; } && export_ops "$cmd" "$3" "$4" && export TF_OLD1="${5:-}" && ok=yes ;;
    drop-line) [ "$#" -eq 3 ] && export_ops "$cmd" "$3" && ok=yes ;;
    batch) [ "$#" -gt 2 ] && export_ops "${@:3}" && ok=yes ;;
  esac
  [ -n "$ok" ] || { echo "usage: task-field.sh set|set-line|put-line <task.md> <field> <value>, or drop-line <task.md> <field>" >&2; return 2; }
  [ -f "$task_md" ] || { echo "task-field: no task.md at $task_md" >&2; return 1; }
  check_values || return
  trap release_lock EXIT
  # a Status somebody else wrote and nobody logged, before it is gone
  [ "${TIMELINE_LATE:-}" = no ] || timeline_sync "$task_md" late
  rewrite "$task_md" || return
  timeline_sync "$task_md"
}

main "$@"
