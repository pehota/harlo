#!/bin/bash
#
# worktree-setup.sh <repo> <worktree> [<log file>] — run the repo's own worktree setup.
#
# A repo advertises it in its CLAUDE.md (the <worktree>'s: what the branch really has) as a section
#   ## Worktree setup
#   - setup: <command>
# The command runs with cwd = <worktree>, env HARLO_REPO=<repo> and HARLO_WORKTREE=<worktree>, and
# the repo's Node (node-path.sh) first on PATH, so it can e.g. `cp -n "$HARLO_REPO/<file>" <file>`.
# Stdin is /dev/null; a time limit of WORKTREE_SETUP_TIMEOUT_SEC (default 540; whole seconds or tenths, e.g. 0.3)
# stops it: `setup: failed (timeout <n>s, <command>)`. Any other value refuses: `setup: failed (exit 2, <command>)`, exit 1,
# the setup is not run.
# A missing worktree: `setup: failed (no worktree <path>)`, reason on stderr.
# Its full output (stdout and stderr) goes to the log file when one is given.
# Prints exactly one line on stdout:
#   setup: ok (<command>)                     exit 0
#   setup: none                               exit 0, the repo declares none
#   setup: failed (exit <n>, <command>)       exit 1, the last 20 lines of output on stderr
# A timeout, or a TERM, INT or HUP sent to this script (exit 128+signal), stops the setup the same way
# (stop_setup): its process tree is collected by parent pid before the first TERM, then the process group and
# those pids get TERM. After a 1 s grace the set is frozen (STOP) and collected again until it stops growing
# (a step the setup started meanwhile, even in a new group, is added, never replacing the set), then KILL.
# Remaining limit: a process that left the group AND was already reparented (its parent gone) before the
# first collection is not found and escapes. The default limit is below the 600 s
# a caller's Bash tool can wait, so the script always ends the setup and prints its own line.
# Shape: setup_command (pure) -> run_setup, report_setup, main (impure). Sourcing only defines the functions.

set -u

# The command of the first `- setup: <command>` line under `## Worktree setup` (stdin = CLAUDE.md);
# backticks around it and surrounding spaces are stripped; nothing when absent or empty.
setup_command() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^## / { in_sec = ($0 ~ /^## Worktree setup[ \t]*$/); next }
    !in_sec { next }
    /^[ \t]*-[ \t]+setup:/ {
      cmd = $0; sub(/^[ \t]*-[ \t]+setup:/, "", cmd); cmd = trim(cmd)
      if (cmd ~ /^`.*`$/) cmd = trim(substr(cmd, 2, length(cmd) - 2))
      print cmd; exit
    }'
}

SETUP_PID=""   # the running setup, for the signal traps
TMP_OUT=""     # the temp output file when no log was given, removed on a signal

# Every descendant pid of the given pids, one per line (walks the whole tree by parent pid).
descendants() {
  local p c
  for p in "$@"; do
    for c in $(pgrep -P "$p" 2>/dev/null); do echo "$c"; descendants "$c"; done
  done
}

# Stops the setup started as process-group leader <pid> and everything below it: TERM, a 1 s grace, KILL,
# to the group and to the descendants collected before the first signal; never to any other pid.
stop_setup() {
  local pid="$1" pids p grace=0 alive=yes more
  pids="$pid $(descendants "$pid")"
  kill -TERM -- "-$pid" 2>/dev/null
  for p in $pids; do kill -TERM "$p" 2>/dev/null; done
  while [ "$alive" = yes ] && [ "$grace" -lt 10 ]; do
    alive=no
    kill -0 -- "-$pid" 2>/dev/null && alive=yes
    for p in $pids; do kill -0 "$p" 2>/dev/null && alive=yes; done
    [ "$alive" = yes ] && sleep 0.1
    grace=$((grace + 1))
  done
  # Freeze what we know, so it can start nothing new, and collect what it started during the grace.
  more=yes
  while [ "$more" = yes ]; do
    more=no
    for p in $pids; do kill -STOP "$p" 2>/dev/null; done
    for p in $(descendants $pids); do
      case " $pids " in *" $p "*) ;; *) pids="$pids $p"; more=yes ;; esac
    done
  done
  kill -KILL -- "-$pid" 2>/dev/null
  for p in $pids; do kill -KILL "$p" 2>/dev/null; done
  wait "$pid" 2>/dev/null
}

# Trap handler: stop the setup, exit 128+<signal number>.
on_signal() {
  [ -n "$SETUP_PID" ] && stop_setup "$SETUP_PID"
  [ -n "$TMP_OUT" ] && rm -f "$TMP_OUT"
  exit $((128 + $1))
}

# The time limit in ticks of 0.1 s: <seconds> is digits with at most one dot and one decimal digit (0.3 is
# 3 ticks, 08 is 80). Anything else (abc, 1m, 2.55, empty) prints nothing and returns 1. Integer arithmetic
# only: bash 3.2 has no floats and no EPOCHREALTIME.
# Args: <seconds>
timeout_ticks() {
  local sec="$1" whole frac=0
  [[ "$sec" =~ ^([0-9]+\.?[0-9]?|\.[0-9])$ ]] || return 1
  whole="${sec%%.*}"
  case "$sec" in *.*) frac="${sec#*.}" ;; esac
  echo $(( 10#${whole:-0} * 10 + 10#${frac:-0} ))
}

# Args: <repo> <worktree> <output file> <command>. Runs the command with stdin from /dev/null and the
# time limit WORKTREE_SETUP_TIMEOUT_SEC (default 540); prints nothing, returns its exit code, 124 on a timeout.
run_setup() {
  local repo="$1" worktree="$2" out="$3" cmd="$4" node_env pid ticks=0 limit
  limit="$(timeout_ticks "${WORKTREE_SETUP_TIMEOUT_SEC:-540}")" || {
    echo "worktree-setup: invalid WORKTREE_SETUP_TIMEOUT_SEC '${WORKTREE_SETUP_TIMEOUT_SEC}' (seconds, tenths allowed, e.g. 30 or 0.3); the setup was not run" >&2
    return 2
  }
  node_env="$(bash "$(dirname "${BASH_SOURCE[0]}")/node-path.sh" "$repo")"
  # Own process group (set -m for the start only), so the group can be signalled as a whole.
  # Job messages are kept off the output. The braces send stderr to /dev/null before the fork: under load the
  # child's own setpgid can fail (EPERM, a bash race, harmless) and bash prints that before any redirection
  # of the subshell applies, which leaked a stray line into the caller's stderr.
  {
    set -m
    (
      [ -n "$node_env" ] && eval "export $node_env"
      export HARLO_REPO="$repo" HARLO_WORKTREE="$worktree"
      cd "$worktree" && exec bash -c "$cmd" < /dev/null > "$out" 2>&1
    ) &
    pid=$!
    set +m
  } 2>/dev/null
  SETUP_PID="$pid"
  {
    while kill -0 "$pid" 2>/dev/null; do
      if [ "$ticks" -ge "$limit" ]; then
        stop_setup "$pid"
        SETUP_PID=""
        return 124
      fi
      sleep 0.1; ticks=$((ticks + 1))
    done
    wait "$pid"
  } 2>/dev/null
}

# Runs <command> as the setup and prints the one `setup:` line (ok or failed, the output tail on stderr).
# Args: <repo> <worktree> <log file|""> <command>
report_setup() {
  local repo="$1" worktree="$2" log="$3" cmd="$4" out rc
  if [ -n "$log" ]; then out="$log"; else out="$(mktemp "${TMPDIR:-/tmp}/worktree-setup.XXXXXX")"; TMP_OUT="$out"; fi
  trap 'on_signal 15' TERM; trap 'on_signal 2' INT; trap 'on_signal 1' HUP
  run_setup "$repo" "$worktree" "$out" "$cmd"; rc=$?
  SETUP_PID=""
  if [ "$rc" -eq 0 ]; then
    echo "setup: ok ($cmd)"
  elif [ "$rc" -eq 124 ]; then
    echo "setup: failed (timeout ${WORKTREE_SETUP_TIMEOUT_SEC:-540}s, $cmd)"
    tail -n 20 "$out" >&2
  else
    echo "setup: failed (exit $rc, $cmd)"
    tail -n 20 "$out" >&2
  fi
  [ -z "$log" ] && rm -f "$out"
  [ "$rc" -eq 0 ]
}

main() {
  local repo="${1:?usage: worktree-setup.sh <repo> <worktree> [<log file>]}" worktree="${2:?usage: worktree-setup.sh <repo> <worktree> [<log file>]}" log="${3:-}"
  local cmd
  [ -d "$worktree" ] || { echo "setup: failed (no worktree $worktree)"; echo "worktree-setup: no worktree at $worktree" >&2; return 1; }
  cmd=""
  [ -f "$worktree/CLAUDE.md" ] && cmd="$(setup_command < "$worktree/CLAUDE.md")"
  [ -n "$cmd" ] || { echo "setup: none"; return 0; }
  report_setup "$repo" "$worktree" "$log" "$cmd"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
