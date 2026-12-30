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

. "$(dirname "${BASH_SOURCE[0]}")/timeline.sh" 2>/dev/null || timeline_sync() { :; }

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

# Rewrites <task.md> with an awk program that sees FIELD and VALUE in ENVIRON and must print every
# line, and exit 3 when it found nothing to replace. Args: <task.md> <awk program>
rewrite() {
  local task_md="$1" prog="$2" tmp="$1.tmp.$$" rc
  take_lock "$task_md" || return 1
  if cp -p "$task_md" "$tmp" && awk "$prog" "$task_md" > "$tmp"; then
    mv "$tmp" "$task_md" && { release_lock; return 0; }   # tmp is gone, nothing to remove
    rc=$?
  else
    rc=1
    echo "task-field: ${TF_FIELD:-field} not found in the header of $task_md, nothing written" >&2
  fi
  rm -f "$tmp"
  release_lock
  return "$rc"
}

# awk: stop searching at the first `## ` heading.
SET_PROG='
BEGIN { field = ENVIRON["TF_FIELD"]; value = ENVIRON["TF_VALUE"]; header = 1; found = 0 }
header && /^## / { header = 0 }
header && !found {
  n = split($0, seg, "|"); out = ""
  for (i = 1; i <= n; i++) {
    s = seg[i]; lead = s; sub(/[^ ].*$/, "", lead); body = substr(s, length(lead) + 1)
    if (!found && (body == field ":" || index(body, field ": ") == 1)) {
      trail = (body ~ / $/ && i < n) ? " " : ""
      s = lead field ": " value trail; found = 1
    }
    out = out (i > 1 ? "|" : "") s
  }
  print out; next
}
{ print }
END { if (!found) exit 3 }'

SET_LINE_PROG='
BEGIN { field = ENVIRON["TF_FIELD"]; value = ENVIRON["TF_VALUE"]; header = 1; found = 0 }
header && /^## / { header = 0 }
header && !found && index($0, field ":") == 1 && (ENVIRON["TF_OLD"] == "" || $0 "" == ENVIRON["TF_OLD"]) { print value; found = 1; next }
{ print }
END { if (!found) exit 3 }'

# Two passes over the file: the first finds the line to replace, the second writes; no Status line: exit 3.
PUT_LINE_PROG='
BEGIN { field = ENVIRON["TF_FIELD"]; value = ENVIRON["TF_VALUE"]; at = 0; status = 0
  while ((getline line < ARGV[1]) > 0) {
    n++
    if (line ~ /^## /) break
    if (!at && index(line, field ":") == 1) at = n
    if (!status && index(line, "Status:") == 1) status = n
  }
}
NR == at { print value; next }
{ print }
!at && NR == status { print value }
END { if (!at && !status) exit 3 }'

DROP_LINE_PROG='
BEGIN { field = ENVIRON["TF_FIELD"]; header = 1; found = 0 }
header && /^## / { header = 0 }
header && !found && index($0, field ":") == 1 { found = 1; next }
{ print }'

main() {
  local cmd="${1:-}" task_md="${2:-}" field="${3:-}" value="${4:-}" prog
  case "$cmd" in
    set|put-line) [ "$#" -eq 4 ] || cmd="" ;;
    set-line) [ "$#" -eq 4 ] || [ "$#" -eq 5 ] || cmd="" ;;
    drop-line) [ "$#" -eq 3 ] || cmd="" ;;
    *) cmd="" ;;
  esac
  [ -n "$cmd" ] && [ -n "$field" ] || { echo "usage: task-field.sh set|set-line|put-line <task.md> <field> <value>, or drop-line <task.md> <field>" >&2; return 2; }
  [ -f "$task_md" ] || { echo "task-field: no task.md at $task_md" >&2; return 1; }
  case "$value" in *$'\n'*) echo "task-field: a value must be one line" >&2; return 2 ;; esac
  if [ "$cmd" = set ]; then
    case "$value" in *"|"*) echo "task-field: a value cannot contain |" >&2; return 2 ;; esac
    prog="$SET_PROG"
  else
    case "$cmd" in
      set-line) prog="$SET_LINE_PROG" ;;
      put-line) prog="$PUT_LINE_PROG" ;;
      drop-line) prog="$DROP_LINE_PROG" ;;
    esac
  fi
  trap release_lock EXIT
  # a Status somebody else wrote and nobody logged, before it is gone
  [ "${TIMELINE_LATE:-}" = no ] || timeline_sync "$task_md" late
  TF_FIELD="$field" TF_VALUE="$value" TF_OLD="${5:-}" rewrite "$task_md" "$prog" || return
  timeline_sync "$task_md"
}

main "$@"
