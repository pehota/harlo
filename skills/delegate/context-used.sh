#!/bin/bash
#
# context-used.sh — how full is the current lead's context?
# Design: docs/delegation/long-running.md §3.3 (handoff trigger, D14).
#
# Usage:
#   context-used.sh <lead cwd>      research: the task folder; build: its worktree
#   context-used.sh <transcript>    that session's *.jsonl (lead-hooks.sh has it from Claude Code)
#
# Claude Code writes each session's transcript to
# $CLAUDE_PROJECTS_DIR/<slug>/<session id>.jsonl, slug = the session's cwd with
# every non-alphanumeric char (`/`, `.`) replaced by `-`. A research lead's cwd
# is the task folder, a build lead's is <task folder>/worktree (pass that path).
# Each lead is a new session, so the newest *.jsonl there is the current lead (subagents write into per-session subdirs, not top-level jsonl).
# Context = input_tokens + cache_read_input_tokens + cache_creation_input_tokens
# of the last assistant message with a usage block. The dir need not exist:
# only its path is used. Prints one line:
#   context: <n> tokens (threshold <t>)
# Exit 0 n < threshold, 1 n >= threshold, 2 usage error, bad threshold, no
# project dir, no jsonl, or no usage number (reason on stderr).
#
# Shape: slug_for, usage_sum (pure) -> project_dir, newest_jsonl (impure).
# Sourcing this file only defines the functions; main runs only when executed,
# so test-context-used.sh can drive the pure parts.

set -u

CLAUDE_PROJECTS_DIR="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}"   # where Claude Code keeps transcripts
CONTEXT_HANDOFF_TOKENS="${CONTEXT_HANDOFF_TOKENS-150000}"              # hand off at or above this many tokens
TAIL_LINES=200                                                          # read this much of the transcript first

# ---- pure (args, or stdin = jsonl) ---------------------------------------------

# Print the Claude Code project folder name for an absolute path.
# Args: <absolute path>
slug_for() {
  printf '%s\n' "$1" | sed 's/[^A-Za-z0-9]/-/g'
}

# Print the context size of the last assistant line with a usage block, or
# nothing if there is none. Lines that are not JSON are skipped.
# stdin: transcript jsonl
usage_sum() {
  jq -R -r 'fromjson?
    | select(type == "object" and .type == "assistant" and (.message.usage | type) == "object")
    | .message.usage
    | (.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0)' \
    2>/dev/null | tail -n 1
}

# ---- impure ---------------------------------------------------------------------

# Print the project dir for a task dir. An existing dir is resolved with
# `pwd -P` (symlinks resolved) and, if no project dir has that slug, with
# `pwd`; a missing one is used as given (made absolute). Exit 2 when no project
# dir exists for any candidate.
# Args: <task dir>
project_dir() {
  local given="${1%/}" abs candidates c
  if [ -d "$given" ]; then
    candidates="$(cd "$given" && pwd -P)
$(cd "$given" && pwd)"
  else
    case "$given" in /*) abs="$given" ;; *) abs="$PWD/$given" ;; esac
    candidates="$abs"
  fi
  while IFS= read -r c; do
    [ -d "$CLAUDE_PROJECTS_DIR/$(slug_for "$c")" ] || continue
    printf '%s\n' "$CLAUDE_PROJECTS_DIR/$(slug_for "$c")"
    return 0
  done <<EOF
$candidates
EOF
  echo "context-used: no project dir for $given in $CLAUDE_PROJECTS_DIR (slug $(slug_for "$(printf '%s\n' "$candidates" | head -n 1)"))" >&2
  return 2
}

# Print the newest *.jsonl (by mtime) in a project dir. Exit 2 if there is none.
# Args: <project dir>
newest_jsonl() {
  local f
  # shellcheck disable=SC2012  # names are session UUIDs; ls -t is the portable mtime sort on macOS
  f="$(ls -t "$1"/*.jsonl 2>/dev/null | head -n 1)"
  [ -n "$f" ] && [ -f "$f" ] || { echo "context-used: no *.jsonl in $1" >&2; return 2; }
  printf '%s\n' "$f"
}

usage() {
  echo "usage: context-used.sh <task dir>|<transcript>" >&2
  exit 2
}

main() {
  local proj file n t="$CONTEXT_HANDOFF_TOKENS"
  [ $# -eq 1 ] && [ -n "$1" ] || usage
  case "$t" in ''|*[!0-9]*) echo "context-used: CONTEXT_HANDOFF_TOKENS must be a number, got '$t'" >&2; exit 2 ;; esac
  command -v jq >/dev/null 2>&1 || { echo "context-used: jq not found" >&2; exit 2; }

  if [ -f "$1" ]; then
    file="$1"
  else
    proj="$(project_dir "$1")" || exit 2
    file="$(newest_jsonl "$proj")" || exit 2
  fi
  # The last usage is near the end; read the whole file only when the tail has none.
  n="$(tail -n "$TAIL_LINES" "$file" | usage_sum)"
  [ -n "$n" ] || n="$(usage_sum < "$file")"
  case "$n" in ''|*[!0-9]*) echo "context-used: no usage number in $file" >&2; exit 2 ;; esac

  echo "context: $n tokens (threshold $t)"
  [ "$n" -lt "$t" ] || exit 1
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
