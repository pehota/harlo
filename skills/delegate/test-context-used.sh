#!/bin/bash
#
# test-context-used.sh — tests for context-used.sh (no network).
# Sources the script (main does not run when sourced) for the pure parts
# (slug_for, usage_sum), then runs the whole script against fixture
# transcripts in a temp CLAUDE_PROJECTS_DIR, removed on exit.
# Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1

. ./context-used.sh || { echo "cannot source context-used.sh" >&2; exit 1; }
SCRIPT="$PWD/context-used.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

TMP_ROOT="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP_ROOT"' EXIT

# ---- slug_for -------------------------------------------------------------------

assert_eq "-Users-localadmin--harlo-delegations-b-1205-smoke" \
  "$(slug_for /Users/localadmin/.harlo/delegations/b-1205-smoke)" "slug_for: slashes and the dot of .harlo"
assert_eq "-a-b-c-d" "$(slug_for /a.b/c.d)" "slug_for: dots inside names"
assert_eq "-tmp-x" "$(slug_for /tmp/x)" "slug_for: plain path"

# ---- usage_sum ------------------------------------------------------------------

THREE_FIELDS_FIXTURE='{"type":"assistant","message":{"usage":{"input_tokens":4,"cache_read_input_tokens":108239,"cache_creation_input_tokens":572,"output_tokens":99}}}'
assert_eq 108815 "$(printf '%s\n' "$THREE_FIELDS_FIXTURE" | usage_sum)" "usage_sum: sum of the three input fields, output ignored"

MISSING_FIELDS_FIXTURE='{"type":"assistant","message":{"usage":{"input_tokens":10}}}'
assert_eq 10 "$(printf '%s\n' "$MISSING_FIELDS_FIXTURE" | usage_sum)" "usage_sum: missing fields count as 0"

LAST_WINS_FIXTURE='{"type":"assistant","message":{"usage":{"input_tokens":900000}}}
{"type":"user","message":{"content":"hi"}}
{"type":"assistant","message":{"usage":{"input_tokens":5,"cache_read_input_tokens":20}}}
{"type":"user","message":{"usage":{"input_tokens":777777}}}
{"type":"system","message":{"usage":{"input_tokens":666666}}}
{"type":"assistant","message":{"content":"no usage here"}}
{"type":"cost-state"}'
assert_eq 25 "$(printf '%s\n' "$LAST_WINS_FIXTURE" | usage_sum)" "usage_sum: last assistant with usage wins; user/system/no-usage lines ignored"

GARBAGE_FIXTURE='not json at all
{"type":"assistant","message":{"usage":{"input_tokens":7}}}
{broken'
assert_eq 7 "$(printf '%s\n' "$GARBAGE_FIXTURE" | usage_sum)" "usage_sum: garbage lines skipped, not fatal"

assert_eq "" "$(printf 'garbage\n' | usage_sum)" "usage_sum: no usage -> prints nothing"
assert_eq "" "$(printf '' | usage_sum)" "usage_sum: empty input -> prints nothing"

# ---- whole script ---------------------------------------------------------------

export CLAUDE_PROJECTS_DIR="$TMP_ROOT/projects"
TASK=/Users/nobody/.harlo/delegations/b-0101-fixture   # need not exist: only its slug is used
PROJ="$CLAUDE_PROJECTS_DIR/-Users-nobody--harlo-delegations-b-0101-fixture"
mkdir -p "$PROJ"

# Args: <file> <input_tokens>
write_transcript() {
  printf '{"type":"user","message":{"content":"go"}}\n{"type":"assistant","message":{"usage":{"input_tokens":%s}}}\n' "$2" > "$1"
}

# Args: <threshold or ->; prints "<rc>|<stdout>"
run() {
  local out rc
  if [ "$1" = - ]; then
    out="$(env -u CONTEXT_HANDOFF_TOKENS bash "$SCRIPT" "$TASK" 2>/dev/null)"; rc=$?
  else
    out="$(CONTEXT_HANDOFF_TOKENS="$1" bash "$SCRIPT" "$TASK" 2>/dev/null)"; rc=$?
  fi
  printf '%s|%s' "$rc" "$out"
}

write_transcript "$PROJ/old.jsonl" 999999
write_transcript "$PROJ/new.jsonl" 100
touch -t 202601010000 "$PROJ/old.jsonl"
touch -t 202601020000 "$PROJ/new.jsonl"
mkdir -p "$PROJ/new"   # per-session subagent dir: never read as a transcript
assert_eq "0|context: 100 tokens (threshold 150000)" "$(run -)" "e2e: newest jsonl chosen, default threshold"

assert_eq "0|context: 100 tokens (threshold 101)" "$(run 101)" "e2e: below threshold -> exit 0"
assert_eq "1|context: 100 tokens (threshold 100)" "$(run 100)" "e2e: at threshold -> exit 1"
assert_eq "1|context: 100 tokens (threshold 50)" "$(run 50)" "e2e: above threshold -> exit 1"

assert_eq "2|" "$(run 15k)" "e2e: non-numeric threshold -> exit 2"
assert_eq "2|" "$(run '')" "e2e: empty threshold -> exit 2"

printf 'garbage\n' > "$PROJ/newest.jsonl"
touch -t 202601030000 "$PROJ/newest.jsonl"
assert_eq "2|" "$(run -)" "e2e: garbage newest jsonl -> exit 2"
: > "$PROJ/newest.jsonl"
touch -t 202601030000 "$PROJ/newest.jsonl"
assert_eq "2|" "$(run -)" "e2e: empty newest jsonl -> exit 2"

rm -f "$PROJ"/*.jsonl
assert_eq "2|" "$(run -)" "e2e: project dir without jsonl -> exit 2"
rm -rf "$PROJ"
assert_eq "2|" "$(run -)" "e2e: no project dir -> exit 2"

# Usage lines older than the tail window are still found.
mkdir -p "$PROJ"
{ printf '{"type":"assistant","message":{"usage":{"input_tokens":42}}}\n'
  for _ in $(seq 1 300); do printf '{"type":"user","message":{"content":"x"}}\n'; done
} > "$PROJ/long.jsonl"
assert_eq "0|context: 42 tokens (threshold 150000)" "$(run -)" "e2e: usage before the tail window -> whole file read"

# An existing task dir given relative and with a trailing slash maps to the same slug.
REAL_TASK="$TMP_ROOT/delegations/r-0101-real"
mkdir -p "$REAL_TASK"
REAL_PROJ="$CLAUDE_PROJECTS_DIR/$(slug_for "$(cd "$REAL_TASK" && pwd -P)")"
mkdir -p "$REAL_PROJ"
write_transcript "$REAL_PROJ/s.jsonl" 3
out="$(cd "$TMP_ROOT" && env -u CONTEXT_HANDOFF_TOKENS bash "$SCRIPT" delegations/r-0101-real/ 2>/dev/null)"; rc=$?
assert_eq "0|context: 3 tokens (threshold 150000)" "$rc|$out" "e2e: relative task dir with trailing slash resolved"

# A build lead's cwd is the worktree inside the task folder: it gets its own project dir, never the task dir's.
WT_TASK=/Users/nobody/.harlo/delegations/b-0102-build
WT_PROJ="$CLAUDE_PROJECTS_DIR/$(slug_for "$WT_TASK/worktree")"
TASK_PROJ="$CLAUDE_PROJECTS_DIR/$(slug_for "$WT_TASK")"
mkdir -p "$WT_PROJ" "$TASK_PROJ"
write_transcript "$WT_PROJ/s.jsonl" 7
write_transcript "$TASK_PROJ/s.jsonl" 999
out="$(env -u CONTEXT_HANDOFF_TOKENS bash "$SCRIPT" "$WT_TASK/worktree" 2>/dev/null)"; rc=$?
assert_eq "0|context: 7 tokens (threshold 150000)" "$rc|$out" "e2e: worktree under a task folder -> its own transcript, not the task dir's"

out="$(env -u CONTEXT_HANDOFF_TOKENS bash "$SCRIPT" "$TASK_PROJ/s.jsonl" 2>/dev/null)"; rc=$?
assert_eq "0|context: 999 tokens (threshold 150000)" "$rc|$out" "e2e: a transcript is read itself"

bash "$SCRIPT" >/dev/null 2>&1; rc=$?
assert_eq 2 "$rc" "usage: no args -> exit 2"

echo
echo "test-context-used: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
