#!/bin/bash
#
# serve-reply.sh — the mechanical part of a scripted implementor spawn (scripted-lead-hooks.sh, Step evals of the lead).
# The fake implementor runs it once and hands its stdout back as its reply.
#
#   serve-reply.sh <scripted dir> <state dir> <worktree or -> <role> <n>
#
# With a <role>-<n>.patch (applied with `git apply`, uncommitted, on the worktree as it is now) in two parts, as the
# implementor's red phase needs: 1. the test files (`--include='*test*'`); 2. each line of <role>-<n>.red run in the
# worktree (`bash -c`, for real; it sees the tests, not the code), its output substituted for the marker
# `<red output of: CMD>`; 3. the rest of the patch (`--exclude='*test*'`). Then each line of <role>-<n>.cmds is run and
# its output substituted for `<output of: CMD>`. Outputs are the last 20 lines, a failing command's too. A spawn without a
# patch skips 1-3. Missing .red or .cmds: nothing to run. The reply is <role>-<n>.md; a missing .md prints the ran-out notice. Exit 0 whatever the
# commands did. Commands run in a real role's environment (clean_env: no eval variables, no stub hc on PATH, Node kept).
# Each step's exit is appended to <state dir>/spawns.log, under the lock, as it finishes, as an indented `serve` line.
# The reply it prints is also recorded as <state dir>/replies/<role>-<n>.txt, under the lock.
# Sourcing only defines the functions; it runs only when executed.

set -u
SERVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$SERVE_DIR/scripted-lead-hooks.sh" || { echo "serve-reply: cannot source scripted-lead-hooks.sh" >&2; return 1 2>/dev/null || exit 1; }

# Print <reply> with the marker `<<kind> of: CMD>` replaced by <output>, every occurrence. Args: <reply> <kind: output or red output> <cmd> <output>
substitute_output() {
  local t
  t="$(replace_all "$1" "<$2 of: $3>" "$4"; printf x)"
  printf '%s' "${t%x}"
}

# Print the last 20 lines of an output (the caller's $(...) drops the final newline). Arg: <output>
last_lines() {
  printf '%s\n' "$1" | tail -n 20
}

# Print <path> (a PATH value) without the entry <dir>; no <dir>: unchanged. Args: <path> <dir>
path_without() {
  local out="" e rest="$1:"
  [ -n "$2" ] || { printf '%s\n' "$1"; return 0; }
  while [ -n "$rest" ]; do
    e="${rest%%:*}"; rest="${rest#*:}"
    [ "$e" = "$2" ] || out="${out:+$out:}$e"
  done
  printf '%s\n' "$out"
}

# Set CLEAN_ENV to the `env` arguments that give a command a real role's environment: the eval's variables unset
# (DELEGATIONS_DIR, HARLO_LEADS_SESSION, INTAKE_DIR, HC_CALLS_LOG, every EVAL_*), the stub hc dir (EVAL_STUB_BIN) out of
# PATH, everything else (the repo's Node in PATH included) as the lead has it.
clean_env() {
  local v
  CLEAN_ENV=(-u DELEGATIONS_DIR -u HARLO_LEADS_SESSION -u INTAKE_DIR -u HC_CALLS_LOG)
  for v in $(compgen -e | grep '^EVAL_' || true); do CLEAN_ENV+=(-u "$v"); done
  CLEAN_ENV+=("PATH=$(path_without "$PATH" "${EVAL_STUB_BIN:-}")")
}

# Append one line to <state dir>/spawns.log under the lock, as its step finishes (a killed run keeps what it did).
# Args: <state dir> <line>
log_step() {
  lock_take "$1"; printf '%s\n' "$2" >> "$1/spawns.log"; lock_drop "$1"
}

# Run each line of <cmds file> in <wt>, in a clean environment, and substitute `<marker of: CMD>` in <reply> with its
# real output. Logs each exit. Prints the reply. Args: <reply> <cmds file> <wt> <marker: "output" or "red output"> <log label> <state dir>
run_cmds() {
  local reply="$1" cmds="$2" wt="$3" marker="$4" label="$5" state="$6" cmd out rc
  clean_env
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    if [ "$wt" = - ]; then out="no worktree"; rc=skipped; else out="$(cd "$wt" && env "${CLEAN_ENV[@]}" bash -c "$cmd" < /dev/null 2>&1)"; rc=$?; fi
    log_step "$state" "    serve $label: $marker cmd exit=$rc: $cmd"
    reply="$(substitute_output "$reply" "$marker" "$cmd" "$(last_lines "$out")"; printf x)"; reply="${reply%x}"
  done < "$cmds"
  printf '%s' "$reply"
}

# git apply the test files (`--include='*test*'`) or the rest (`--exclude='*test*'`) of a patch; logs the exit.
# Args: <wt> <patch> <include|exclude> <log label> <state dir>
apply_part() {
  local rc=applied
  if [ "$1" = - ] || ! git -C "$1" apply "--$3=*test*" "$2" 2> "$5/patch-error.txt"; then rc=failed; fi
  log_step "$5" "    serve $4: patch $3 test files: $rc"
}

# The red phase, then the green one: the patch's test files, the .red commands (a red command sees the tests, not the
# code), the rest of the patch, the .cmds commands. A spawn without a patch skips the first three. A failed partial
# apply is logged and the reply is still served. Args: <scripted> <state> <wt> <role> <n>
serve_reply() {
  local scripted="$1" state="$2" wt="$3" role="$4" n="$5" file patch reply label="$4-$5"
  file="$(scripted_file "$scripted" "$role" "$n")"
  [ -n "$file" ] || { agent_reply_text "$role" "$n" ""; return 0; }
  reply="$(cat "$file"; printf x)"; reply="${reply%x}"
  patch="$scripted/$role-$n.patch"
  if [ -f "$patch" ]; then
    apply_part "$wt" "$patch" include "$label" "$state"
    [ ! -f "$scripted/$label.red" ] || { reply="$(run_cmds "$reply" "$scripted/$label.red" "$wt" "red output" "$label" "$state"; printf x)"; reply="${reply%x}"; }
    apply_part "$wt" "$patch" exclude "$label" "$state"
  fi
  [ ! -f "$scripted/$label.cmds" ] || { reply="$(run_cmds "$reply" "$scripted/$label.cmds" "$wt" "output" "$label" "$state"; printf x)"; reply="${reply%x}"; }
  printf '%s' "$reply"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  [ $# -eq 5 ] || { echo "usage: serve-reply.sh <scripted dir> <state dir> <worktree or -> <role> <n>" >&2; exit 2; }
  reply="$(serve_reply "$@"; printf x)"; reply="${reply%x}"
  # record what this spawn must hand back, under the lock (run-lead.sh compares it with what the lead received)
  lock_take "$2"; mkdir -p "$2/replies"; printf '%s' "$reply" > "$2/replies/$4-$5.txt"; lock_drop "$2"
  printf '%s' "$reply"
fi
