#!/bin/bash
#
# test-lead-hooks.sh — unit tests for lead-hooks.sh (no real hc needed).
# Sources the script (main does not run when sourced) and asserts the pure
# leftover guard, then runs `start` and `blocked` as a script against fixture
# task folders with a fake `hc` on PATH that logs its calls. Exits non-zero on
# any failure.

set -u
cd "$(dirname "$0")" || exit 1
. ./lead-hooks.sh || { echo "cannot source lead-hooks.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# ---- leftover guard (pure) ---------------------------------------------------
nl='
'
assert_eq "t-x${nl}t-x-1" "$(leftover_targets t-x-2 t-x-2 t-x t-x-1 t-x-2)" "Lead: == self kills every other lead, not self"
assert_eq "" "$(leftover_targets t-x-1 t-x-2 t-x-1 t-x-2)" "Lead: != self kills nothing"
assert_eq "" "$(leftover_targets "" t-x-2 t-x-1 t-x-2)" "empty Lead: kills nothing"
assert_eq "" "$(leftover_targets t-x-2 "" t-x-1 t-x-2)" "empty self kills nothing"
assert_eq "" "$(leftover_targets "" "" t-x-1)" "empty Lead: and self kill nothing"
assert_eq "" "$(leftover_targets t-x-2 t-x-2 t-x-2)" "only self live kills nothing"
assert_eq "" "$(leftover_targets t-x-2 t-x-2)" "no live leads kills nothing"

# ---- start and blocked, run as a script with a fake hc -----------------------
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/d/b-1-x"
HC_LOG="$TMP/hc.log"
# Fake hc: `get` prints the labels of FAKE_TASK, `ls` prints FAKE_LS, kill/send log.
cat > "$TMP/bin/hc" <<'EOF'
#!/bin/bash
echo "$*" >> "$HC_LOG"
echo "$HC_SESSION $*" >> "$HC_LOG.sessions"
case "$1" in
  get)  # FAKE_GET_SESSION: the only session that knows this lead
        [ "$HC_SESSION" = "${FAKE_GET_SESSION:-leads}" ] && printf '{"labels":{"task":"%s","role":"lead"}}\n' "$FAKE_TASK" ;;
  ls)   printf '%s\n' "$FAKE_LS" ;;
esac
exit 0
EOF
chmod +x "$TMP/bin/hc"

TASK_SESSION_FIELD=" | Ping-session: mine"   # a task launched into the leads session; "" = legacy task
task_md() {  # write the fixture task.md; args: <Lead: value>
  cat > "$TMP/d/b-1-x/task.md" <<EOF
# b-1-x Some task

Status: implement | Now: step 2 | Next: step 3 | Blocked on: - | Updated: 2026-12-06 20:00
Type: build | Iteration: 1/8 | Lead: $1 | Ping: t9$TASK_SESSION_FIELD
EOF
}

run_hook() {  # args: <mode> <HARLO_LEAD>; prints exit code, hc calls go to HC_LOG
  : > "$HC_LOG"; : > "$HC_LOG.sessions"
  echo '{"hook_event_name":"x"}' | PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" HARLO_LEAD="$2" \
    DELEGATIONS_DIR="$TMP/d" FAKE_TASK="$FAKE_TASK" FAKE_LS="$FAKE_LS" FAKE_GET_SESSION="${FAKE_GET_SESSION:-leads}" \
    bash ./lead-hooks.sh "$1" >"$TMP/out" 2>/dev/null
  echo $?
}

FAKE_TASK=b-1-x
FAKE_LS='{"terminals":[{"name":"t-b-1-x","state":"live"},{"name":"t-b-1-x-1","state":"live"},{"name":"t-b-1-x-old","state":"exited"}]}'

task_md t-b-1-x-1
assert_eq 0 "$(run_hook start t-b-1-x-1)" "start exits 0"
assert_eq "kill t-b-1-x" "$(grep '^kill' "$HC_LOG")" "start kills the live leftover only (not self, not exited)"
assert_eq "" "$(cat "$TMP/out")" "start prints nothing on stdout"
assert_eq "leads get t-b-1-x-1 --json|leads ls --json --label task=b-1-x --label role=lead|leads kill t-b-1-x" "$(paste -sd'|' - < "$HC_LOG.sessions")" "start asks and kills in the leads session"

# legacy lead: still in the default session, its task.md has no Ping-session:
TASK_SESSION_FIELD=""
task_md t-b-1-x-1
FAKE_GET_SESSION=default
assert_eq 0 "$(run_hook start t-b-1-x-1)" "legacy start exits 0"
assert_eq "default kill t-b-1-x" "$(grep ' kill ' "$HC_LOG.sessions")" "legacy start finds the lead and kills the leftover in the default session"
FAKE_GET_SESSION=leads
TASK_SESSION_FIELD=" | Ping-session: mine"

task_md t-b-1-x
assert_eq 0 "$(run_hook start t-b-1-x-1)" "start with Lead: != self exits 0"
assert_eq "" "$(grep '^kill' "$HC_LOG")" "start with Lead: != self kills nothing"

assert_eq 0 "$(run_hook start "")" "start without HARLO_LEAD exits 0"
assert_eq "" "$(cat "$HC_LOG")" "start without HARLO_LEAD calls no hc"

FAKE_TASK=b-9-missing
assert_eq 0 "$(run_hook start t-b-1-x-1)" "start with no task.md exits 0"
assert_eq "" "$(grep '^kill' "$HC_LOG")" "start with no task.md kills nothing"

FAKE_TASK=b-1-x
assert_eq 0 "$(run_hook blocked t-b-1-x)" "blocked exits 0"
assert_eq "mine send t9 blocked: b-1-x, last Status: implement | Now: step 2 | Next: step 3 | Blocked on: - | Updated: 2026-12-06 20:00" \
  "$(grep ' send ' "$HC_LOG.sessions")" "blocked pings through ping.sh, in the user's session from Ping-session:"
assert_eq "send t9 blocked: b-1-x, last Status: implement | Now: step 2 | Next: step 3 | Blocked on: - | Updated: 2026-12-06 20:00" \
  "$(grep '^send' "$HC_LOG")" "blocked sends the status line to Ping:"

# legacy task: no Ping-session: -> the ping goes to the default session
TASK_SESSION_FIELD=""
task_md t-b-1-x
FAKE_GET_SESSION=default
run_hook blocked t-b-1-x >/dev/null
assert_eq "default send" "$(grep ' send ' "$HC_LOG.sessions" | cut -d' ' -f1,2)" "legacy blocked pings the default session"
FAKE_GET_SESSION=leads

FAKE_TASK=b-9-missing
assert_eq 0 "$(run_hook blocked t-b-1-x)" "blocked with no task.md exits 0"
assert_eq "" "$(grep '^send' "$HC_LOG")" "blocked with no task.md sends nothing"

echo "# pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
