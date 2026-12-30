#!/bin/bash
#
# test-ping.sh — tests for ping.sh. Unit cases use a stub hc; the end-to-end
# case drives real hc in two scratch sessions (never `leads` or `default`) with
# scratch XDG state/runtime dirs (short paths: hc's socket path has a length
# limit), and removes everything it started.

set -u
cd "$(dirname "$0")" || exit 1
PING="$PWD/ping.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}

TMP="$(mktemp -d)"
SA="hct$$a"
SB="hct$$b"
XD="/tmp/hx$$"
cleanup() {
  for s in "$SA" "$SB"; do
    XDG_STATE_HOME="$XD/state" XDG_RUNTIME_DIR="$XD/run" HC_SESSION="$s" hc server stop >/dev/null 2>&1
  done
  rm -rf "$TMP" "$XD"
}
trap cleanup EXIT

task_dir() { mkdir -p "$DELEGATIONS_DIR/$1"; echo "$DELEGATIONS_DIR/$1/task.md"; }
export DELEGATIONS_DIR="$TMP/d"

# ---- unit cases, stub hc -------------------------------------------------------
mkdir -p "$TMP/bin"
cat > "$TMP/bin/hc" <<'STUB'
#!/bin/bash
echo "session=${HC_SESSION:-unset} args=$*"
[ -n "${STUB_FAIL:-}" ] && { echo "hc: refused" >&2; exit 7; }
exit 0
STUB
chmod +x "$TMP/bin/hc"

printf 'Status: x\nType: build | Iteration: 0/8 | Lead: t-x | Ping: t5q\n' > "$(task_dir legacy)"
printf 'Status: x\nType: build | Iteration: 0/8 | Lead: t-x | Ping: t9 | Ping-session: mine\n' > "$(task_dir newer)"
printf 'Status: x\nType: build | Iteration: 0/8 | Lead: t-x\n' > "$(task_dir notarget)"

out="$(PATH="$TMP/bin:$PATH" bash "$PING" legacy "hi there")"
assert_eq "session=default args=send t5q hi there" "$out" "missing Ping-session defaults to default"
out="$(PATH="$TMP/bin:$PATH" HC_SESSION=leads bash "$PING" newer "hi")"
assert_eq "session=mine args=send t9 hi" "$out" "Ping-session wins over the caller's HC_SESSION"

# ---- Ping: board — a line in the board's inbox, no hc send ------------------------------------
printf 'Status: done | Now: all green\nType: research | Iteration: 0/8 | Lead: t-x | Ping: board | Ping-session: leads\n' > "$(task_dir boardtask)"
bash ./cleanup.sh run boardtask >/dev/null
rm -f "$DELEGATIONS_DIR/.pings"
out="$(PATH="$TMP/bin:$PATH" bash "$PING" boardtask "done: b-1 ready to land")"; rc=$?
assert_eq "0" "$rc" "Ping: board exits 0"
assert_eq "" "$out" "Ping: board calls no hc (the stub would print)"
line="$(cat "$DELEGATIONS_DIR/.pings")"
ts="${line%%$'\t'*}"; rest="${line#*$'\t'}"
case "$ts" in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]" "[0-9][0-9]:[0-9][0-9]:[0-9][0-9]) ok "the inbox line starts with <YYYY-MM-DD HH:MM:SS>" ;; *) bad "the inbox line starts with a timestamp: '$ts'" ;; esac
assert_eq "boardtask"$'\t'"done: b-1 ready to land" "$rest" "then <TAB><id><TAB><text>"
PATH="$TMP/bin:$PATH" bash "$PING" boardtask $'two\nlines\tand a tab' > /dev/null
assert_eq "2" "$(wc -l < "$DELEGATIONS_DIR/.pings" | tr -d ' ')" "a second ping appends one more line"
assert_eq "boardtask"$'\t'"two lines and a tab" "$(tail -1 "$DELEGATIONS_DIR/.pings" | cut -f2-)" "newlines and tabs in the text become spaces, so one ping is one line"
rm -rf "$TMP/nodir"; printf 'Status: x\nType: build | Lead: t-x | Ping: board\n' > "$(task_dir boardnosession)"
PATH="$TMP/bin:$PATH" bash "$PING" boardnosession "no session needed" >/dev/null; assert_eq "0" "$?" "Ping: board needs no Ping-session"

err="$(PATH="$TMP/bin:$PATH" bash "$PING" nope hi 2>&1 >/dev/null)"; rc=$?
if [ "$rc" -ne 0 ] && [ -n "$err" ]; then ok "missing task.md fails loud"; else bad "missing task.md: rc=$rc err='$err'"; fi
err="$(PATH="$TMP/bin:$PATH" bash "$PING" notarget hi 2>&1 >/dev/null)"; rc=$?
if [ "$rc" -ne 0 ] && [ -n "$err" ]; then ok "missing Ping target fails loud"; else bad "missing target: rc=$rc err='$err'"; fi
err="$(PATH="$TMP/bin:$PATH" STUB_FAIL=1 bash "$PING" legacy hi 2>&1 >/dev/null)"; rc=$?
assert_eq "7" "$rc" "hc refusal passes its exit code through"
assert_eq "hc: refused" "$err" "hc refusal passes its stderr through"

# ---- a done ping waits for the task's cleanup ---------------------------------------------------
done_md="$(task_dir gated)"; gated="${done_md%/task.md}"
printf 'Status: done | Now: report ready\nType: research | Iteration: 0/8 | Lead: t-x | Ping: t9 | Ping-session: mine\n' > "$done_md"
mkdir -p "$gated/tmp"; : > "$gated/cleanup.list"; echo x > "$gated/tmp/note"
gate() { out="$(PATH="$TMP/bin:$PATH" bash "$PING" gated "$1" 2>"$TMP/err")"; rc=$?; err="$(cat "$TMP/err")"; }
gate "done: gated is ready"
assert_eq "1 " "$rc $out" "done ping refused before the cleanup ran, nothing sent"
case "$err" in *"done ping refused:"*"cleanup.sh run gated, then ping again."*) ok "the refusal says what to run" ;; *) bad "the refusal says what to run: '$err'" ;; esac
gate "need you: a question"
assert_eq "session=mine args=send t9 need you: a question" "$out" "other pings are unaffected"
bash ./cleanup.sh run gated >/dev/null
gate "done: gated is ready"
assert_eq "session=mine args=send t9 done: gated is ready" "$out" "done ping allowed after the cleanup ran"
mkdir -p "$TMP/extra"
HOME="$TMP" TMPDIR="$TMP" bash ./cleanup.sh add path "$TMP/extra" gated >/dev/null
gate "done: gated is ready"
assert_eq "1 " "$rc $out" "done ping refused again after a new add"
printf 'cleanup: gated (done): 0 removed, 2 left\nleft: path /a: why a\nleft: container c1: why b\nat now\n' > "$gated/cleanup.md"
gate "done: gated is ready"
assert_eq "session=mine args=send t9 done: gated is ready Not cleaned up: path /a: why a; container c1: why b." "$out" "what the cleanup left goes with the ping"

# ---- end to end, real hc in two scratch sessions ------------------------------
if command -v hc >/dev/null 2>&1; then
  mkdir -p "$XD/state" "$XD/run"
  export XDG_STATE_HOME="$XD/state" XDG_RUNTIME_DIR="$XD/run"
  HC_SESSION="$SA" hc run --bg --name target cat >/dev/null
  printf 'Status: x\nType: build | Iteration: 0/8 | Lead: t-x | Ping: target | Ping-session: %s\n' "$SA" > "$(task_dir e2e)"
  HC_SESSION="$SB" bash "$PING" e2e "e2e-ping-$$" >/dev/null; rc=$?
  assert_eq "0" "$rc" "e2e: ping.sh from session B exits 0"
  got=""
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    got="$(HC_SESSION="$SA" hc read target 2>/dev/null | grep -c "e2e-ping-$$")"
    [ "${got:-0}" -gt 0 ] && break
    sleep 0.5
  done
  if [ "${got:-0}" -gt 0 ]; then ok "e2e: text arrived in the target terminal of session A"; else bad "e2e: text did not arrive in session A"; fi
else
  bad "e2e: hc not installed"
fi

[ "$FAIL" -eq 0 ]
