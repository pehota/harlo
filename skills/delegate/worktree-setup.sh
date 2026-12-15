#!/bin/bash
#
# worktree-setup.sh <repo> <worktree> [<log file>] — run the repo's own worktree setup.
#
# A repo advertises it in its CLAUDE.md (the <worktree>'s: what the branch really has) as a section
#   ## Worktree setup
#   - setup: <command>
# The command runs with cwd = <worktree>, env HARLO_REPO=<repo> and HARLO_WORKTREE=<worktree>, and
# the repo's Node (node-path.sh) first on PATH, so it can e.g. `cp -n "$HARLO_REPO/<file>" <file>`.
# Stdin is /dev/null; a time limit of WORKTREE_SETUP_TIMEOUT_SEC (default 600) stops it: `setup: failed (timeout <n>s, <command>)`.
# A missing worktree: `setup: failed (no worktree <path>)`, reason on stderr.
# Its full output (stdout and stderr) goes to the log file when one is given.
# Prints exactly one line on stdout:
#   setup: ok (<command>)                     exit 0
#   setup: none                               exit 0, the repo declares none
#   setup: failed (exit <n>, <command>)       exit 1, the last 20 lines of output on stderr
# Shape: setup_command (pure) -> run_setup, main (impure). Sourcing only defines the functions.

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

# Args: <repo> <worktree> <output file> <command>. Runs the command with stdin from /dev/null and the
# time limit WORKTREE_SETUP_TIMEOUT_SEC (default 600); prints nothing, returns its exit code, 124 on a timeout.
run_setup() {
  local repo="$1" worktree="$2" out="$3" cmd="$4" node_env pid ticks=0 grace limit
  limit=$(( ${WORKTREE_SETUP_TIMEOUT_SEC:-600} * 10 ))
  node_env="$(bash "$(dirname "${BASH_SOURCE[0]}")/node-path.sh" "$repo")"
  # Own process group (set -m for the start only): a timeout signals the whole group, so the command's
  # children and grandchildren go with it and nothing runs after it. Job messages are kept off the output.
  set -m
  (
    [ -n "$node_env" ] && eval "export $node_env"
    export HARLO_REPO="$repo" HARLO_WORKTREE="$worktree"
    cd "$worktree" && exec bash -c "$cmd" < /dev/null > "$out" 2>&1
  ) 2>/dev/null &
  pid=$!
  set +m
  {
    while kill -0 "$pid" 2>/dev/null; do
      if [ "$ticks" -ge "$limit" ]; then
        kill -TERM -- "-$pid" 2>/dev/null
        grace=0
        while kill -0 -- "-$pid" 2>/dev/null && [ "$grace" -lt 10 ]; do sleep 0.1; grace=$((grace + 1)); done
        kill -KILL -- "-$pid" 2>/dev/null
        wait "$pid" 2>/dev/null
        return 124
      fi
      sleep 0.1; ticks=$((ticks + 1))
    done
    wait "$pid"
  } 2>/dev/null
}

main() {
  local repo="${1:?usage: worktree-setup.sh <repo> <worktree> [<log file>]}" worktree="${2:?usage: worktree-setup.sh <repo> <worktree> [<log file>]}" log="${3:-}"
  local cmd out rc
  [ -d "$worktree" ] || { echo "setup: failed (no worktree $worktree)"; echo "worktree-setup: no worktree at $worktree" >&2; return 1; }
  cmd=""
  [ -f "$worktree/CLAUDE.md" ] && cmd="$(setup_command < "$worktree/CLAUDE.md")"
  [ -n "$cmd" ] || { echo "setup: none"; return 0; }
  out="${log:-$(mktemp)}"
  run_setup "$repo" "$worktree" "$out" "$cmd"; rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "setup: ok ($cmd)"
  elif [ "$rc" -eq 124 ]; then
    echo "setup: failed (timeout ${WORKTREE_SETUP_TIMEOUT_SEC:-600}s, $cmd)"
    tail -n 20 "$out" >&2
  else
    echo "setup: failed (exit $rc, $cmd)"
    tail -n 20 "$out" >&2
  fi
  [ -z "$log" ] && rm -f "$out"
  [ "$rc" -eq 0 ]
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
