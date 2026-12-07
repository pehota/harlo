#!/bin/bash
#
# test-close-done-leads.sh — unit tests for close-done-leads.sh (no real hc needed).
# Sources the script (main does not run when sourced) and asserts the pure
# done-kill guard and prompt parser, then runs the UserPromptSubmit and
# SessionEnd paths as a script against fixture task folders with a fake `hc`
# on PATH that logs its calls. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
. ./close-done-leads.sh || { echo "cannot source close-done-leads.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# ---- done-kill guard (pure) --------------------------------------------------
assert_eq yes "$(done_kill "done")" "done -> kill"
assert_eq no "$(done_kill paused)" "paused -> no kill"
assert_eq no "$(done_kill implement)" "unfinished build -> no kill"
assert_eq no "$(done_kill research)" "unfinished research -> no kill"
assert_eq no "$(done_kill "")" "empty status -> no kill"

# ---- prompt parser (pure) ----------------------------------------------------
assert_eq b-1206-x "$(done_id "done: b-1206-x")" "done: <id> -> id"
assert_eq r-1204-y "$(done_id "done: r-1204-y report at ~/x/report.md")" "done: <id> with trailing text -> id"
assert_eq "" "$(done_id "need you: b-1206-x")" "need you: -> nothing"
assert_eq "" "$(done_id "done:b-1206-x")" "done:<id> without space -> nothing"
assert_eq "" "$(done_id "  done: b-1206-x")" "done: not at the start -> nothing"
assert_eq "" "$(done_id "done: ")" "done: without id -> nothing"
assert_eq "" "$(done_id "")" "empty prompt -> nothing"

# ---- hook paths, run as a script with a fake hc ------------------------------
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
HC_LOG="$TMP/hc.log"
# Fake hc mirroring the real shape: `ls --json` terminals carry no labels, and
# `--label k=v` filters server-side; kill logs.
cat > "$TMP/bin/hc" <<'EOF'
#!/bin/bash
echo "$*" >> "$HC_LOG"
case "$1" in
  ls)
    task=""
    for a in "$@"; do case "$a" in task=*) task="${a#task=}";; esac; done
    case "$task" in
      b-1-done) echo '{"terminals":[{"name":"t-b-1-done","state":"live","status":"working"},{"name":"t-b-1-done-1","state":"exited","status":"idle"}]}' ;;
      b-2-open) echo '{"terminals":[{"name":"t-b-2-open","state":"live","status":"working"}]}' ;;
      b-3-paused) echo '{"terminals":[{"name":"t-b-3-paused","state":"live","status":"working"}]}' ;;
      *) echo '{"terminals":[]}' ;;
    esac
  ;;
esac
exit 0
EOF
chmod +x "$TMP/bin/hc"

task_md() {  # args: <id> <status word>
  mkdir -p "$TMP/d/$1"
  printf '# %s Task\n\nStatus: %s | Now: x | Updated: 2026-12-06 20:00\nType: build | Iteration: 0/8 | Lead: t-%s | Ping: t9\n' \
    "$1" "$2" "$1" > "$TMP/d/$1/task.md"
}
task_md b-1-done "done"
task_md b-2-open implement
task_md b-3-paused paused

run_hook() {  # args: <hook JSON>; prints exit code, hc calls go to HC_LOG
  : > "$HC_LOG"
  printf '%s\n' "$1" | PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" DELEGATIONS_DIR="$TMP/d" \
    bash ./close-done-leads.sh >"$TMP/out" 2>/dev/null
  echo $?
}
kills() { grep '^kill' "$HC_LOG" | sort | tr '\n' ' '; }

assert_eq 0 "$(run_hook '{"hook_event_name":"UserPromptSubmit","prompt":"done: b-1-done"}')" "prompt for a done task exits 0"
assert_eq "kill t-b-1-done " "$(kills)" "prompt for a done task kills its live lead only"
assert_eq "" "$(cat "$TMP/out")" "prompt path prints nothing on stdout"

assert_eq 0 "$(run_hook '{"hook_event_name":"UserPromptSubmit","prompt":"done: b-2-open"}')" "prompt for an unfinished task exits 0"
assert_eq "" "$(kills)" "prompt for an unfinished task kills nothing"

run_hook '{"hook_event_name":"UserPromptSubmit","prompt":"done: b-3-paused"}' >/dev/null
assert_eq "" "$(kills)" "prompt for a paused task kills nothing"

run_hook '{"hook_event_name":"UserPromptSubmit","prompt":"done: b-9-missing"}' >/dev/null
assert_eq "" "$(kills)" "prompt for a missing task kills nothing"

run_hook '{"hook_event_name":"UserPromptSubmit","prompt":"need you: b-1-done"}' >/dev/null
assert_eq "" "$(cat "$HC_LOG")" "non-matching prompt calls no hc"

assert_eq 0 "$(run_hook '{"hook_event_name":"SessionEnd","reason":"other"}')" "SessionEnd exits 0"
assert_eq "kill t-b-1-done " "$(kills)" "SessionEnd kills live leads of done tasks only"
assert_eq 1 "$(grep -c '^ls.*task=' "$HC_LOG")" "SessionEnd lists leads once per done task"

assert_eq 0 "$(run_hook 'not json')" "bad JSON exits 0"
assert_eq "" "$(cat "$HC_LOG")" "bad JSON calls no hc"

echo "# pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
