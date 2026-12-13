#!/bin/bash
#
# test-dispatch.sh — tests for dispatch.sh: the Request file parsers (pure), then the script
# itself against a temp INTAKE_DIR with a stub `hc` on PATH that logs its calls. Never touches
# a real hc session. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
HERE="$PWD"
. ./dispatch.sh || { echo "cannot source dispatch.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/bin"

# ---- pure parsers ------------------------------------------------------------------
printf 'Repo: /w/app\nSource: board\nCreated: 2026-12-13 17:15\n\nFix the login.\n\nSecond paragraph.\n' > "$TMP/r1.md"
printf 'Source: cli\nCreated: 2026-12-13 17:15\n\nno repo here\n' > "$TMP/r2.md"
assert_eq "/w/app" "$(request_field "$TMP/r1.md" Repo)" "request_field reads a header value"
assert_eq "board" "$(request_field "$TMP/r1.md" Source)" "request_field reads another header"
assert_eq "" "$(request_field "$TMP/r2.md" Repo)" "request_field of an absent header is empty"
assert_eq "" "$(request_field "$TMP/r1.md" Fix)" "request_field never reads the body"
assert_eq $'Fix the login.\n\nSecond paragraph.' "$(request_body "$TMP/r1.md")" "request_body is everything after the blank line, verbatim"
assert_eq $'/delegate Fix the login.\n\nSecond paragraph.\n\nRepo: /w/app' "$(send_text "$TMP/r1.md")" "send_text: /delegate <body>, a blank line, Repo: <path>"
assert_eq "/delegate no repo here" "$(send_text "$TMP/r2.md")" "send_text without a repo has no Repo line"

# ---- the script, with a stub hc ------------------------------------------------------
cat > "$TMP/bin/hc" <<'STUBHC'
#!/bin/bash
echo "$HC_SESSION $*" >> "$STUB/calls"
case "$1 $2" in
  "get coordinator") if [ -f "$STUB/coord.json" ]; then cat "$STUB/coord.json"; else echo '{"error":"unknown terminal"}'; fi ;;
  "send coordinator")
    sleep "$(cat "$STUB/send.sleep" 2>/dev/null || echo 0)"
    [ -f "$STUB/send.fail" ] && { echo "hc: no such terminal" >&2; exit 1; }
    printf '%s' "$3" > "$STUB/sent.$$.txt" ;;
  "run --bg") echo '{"state":"live","status":{"state":"idle"}}' > "$STUB/coord.json" ;;
esac
exit 0
STUBHC
chmod +x "$TMP/bin/hc"

export INTAKE_DIR="$TMP/q" HARLO_LEADS_SESSION="scratch-leads" DELEGATIONS_DIR="$TMP/deleg" STUB
run() { PATH="$TMP/bin:$PATH" bash "$HERE/dispatch.sh" "$@"; }
reset() { rm -rf "$INTAKE_DIR" "$STUB"/*; mkdir -p "$INTAKE_DIR"; : > "$STUB/calls"; }
sends() { ls "$STUB"/sent.*.txt 2>/dev/null | wc -l | tr -d ' '; }
queued() { ls "$INTAKE_DIR"/*.md 2>/dev/null | xargs -n1 basename 2>/dev/null | paste -sd, -; }
in_sent() { ls "$INTAKE_DIR/sent"/*.md 2>/dev/null | xargs -n1 basename 2>/dev/null | paste -sd, -; }
add() { printf '%s' "$2" > "$INTAKE_DIR/$1"; }
idle() { echo '{"state":"live","status":{"state":"idle"}}' > "$STUB/coord.json"; }

reset
run; assert_eq 0 "$?" "empty queue: exit 0"
assert_eq "" "$(cat "$STUB/calls")" "empty queue: no hc call at all"

reset; add 20261213-100000-1.md $'Source: cli\nCreated: x\n\nhello'
run; assert_eq 0 "$?" "coordinator missing: exit 0"
assert_eq "1" "$(grep -c 'run --bg --no-parent --name coordinator --label role=coordinator' "$STUB/calls")" "coordinator missing: started with the specced line"
assert_eq "scratch-leads run" "$(grep ' run ' "$STUB/calls" | cut -d' ' -f1,2)" "the coordinator starts in the leads session"
assert_eq "0" "$(sends)" "coordinator missing: nothing is sent in the same call"
assert_eq "20261213-100000-1.md" "$(queued)" "coordinator missing: the Request stays queued"

for status in working blocked ""; do
  reset; add 20261213-100000-1.md $'Source: cli\n\nhello'
  echo "{\"state\":\"live\",\"status\":{\"state\":\"$status\"}}" > "$STUB/coord.json"
  [ -n "$status" ] || echo '{"state":"live","status":null}' > "$STUB/coord.json"
  run
  assert_eq "0" "$(sends)" "coordinator ${status:-starting}: nothing sent"
  assert_eq "20261213-100000-1.md" "$(queued)" "coordinator ${status:-starting}: the Request stays queued"
  assert_eq "0" "$(grep -c ' run ' "$STUB/calls")" "coordinator ${status:-starting}: not started again"
done

reset; add 20261213-100000-1.md $'Repo: /w/app\nSource: cli\nCreated: x\n\nfirst one'
add 20261213-100001-1.md $'Source: cli\n\nsecond one'
idle
run; assert_eq 0 "$?" "idle: exit 0"
assert_eq "1" "$(sends)" "idle: exactly one Request sent"
assert_eq $'/delegate first one\n\nRepo: /w/app' "$(cat "$STUB"/sent.*.txt)" "idle: the oldest is sent, with its Repo line"
assert_eq "20261213-100000-1.md" "$(in_sent)" "idle: the sent Request is moved to sent/"
assert_eq "20261213-100001-1.md" "$(queued)" "idle: the next Request waits"
assert_eq "scratch-leads send coordinator" "$(grep ' send ' "$STUB/calls" | cut -d' ' -f1-3)" "the send goes to the coordinator in the leads session"

reset; add 20261213-100000-1.md $'Source: cli\n\nline one\nline two'
echo '{"state":"live","status":{"state":"done"}}' > "$STUB/coord.json"
run
assert_eq "1" "$(sends)" "status done also counts as idle"
assert_eq $'/delegate line one\nline two' "$(cat "$STUB"/sent.*.txt)" "a multi-line body is sent verbatim"

reset; add 20261213-100000-1.md $'Source: cli\n\nhello'
idle; : > "$STUB/send.fail"
run 2> "$TMP/err"; assert_eq 1 "$?" "send fails: exit 1"
assert_eq "20261213-100000-1.md" "$(queued)" "send fails: the Request is back in the queue"
assert_eq "" "$(in_sent)" "send fails: nothing stays in sent/"
case "$(cat "$TMP/err")" in *"sending to the coordinator failed"*) ok "send fails: the error is on stderr" ;; *) bad "send fails: the error is on stderr" ;; esac

reset; add 20261213-100000-1.md $'Source: cli\n\nhello'
idle; echo 1 > "$STUB/send.sleep"
( run & run & wait )
assert_eq "1" "$(sends)" "two concurrent calls send exactly one"
assert_eq "20261213-100000-1.md" "$(in_sent)" "two concurrent calls: the Request is in sent/ once"
assert_eq "" "$(queued)" "two concurrent calls: nothing left in the queue"

reset
run --start-coordinator; assert_eq 0 "$?" "--start-coordinator exits 0"
assert_eq "1" "$(grep -c ' run --bg --no-parent --name coordinator ' "$STUB/calls")" "--start-coordinator starts a coordinator that is not live"
assert_eq "claude" "$(grep ' run ' "$STUB/calls" | sed 's/.* env \([A-Za-z_]*=[^ ]* \)*//')" "the coordinator runs claude by default"
: > "$STUB/calls"; run --start-coordinator
assert_eq "0" "$(grep -c ' run ' "$STUB/calls")" "--start-coordinator does not start a live one"
rm -f "$STUB/coord.json"; : > "$STUB/calls"
HARLO_COORDINATOR_CMD="stub-claude --flag" run --start-coordinator
assert_eq "stub-claude --flag" "$(grep ' run ' "$STUB/calls" | sed 's/.* env \([A-Za-z_]*=[^ ]* \)*//')" "HARLO_COORDINATOR_CMD replaces the command (split on spaces)"

run --bogus 2>/dev/null; assert_eq 2 "$?" "an unknown argument exits 2"


# ---- the Coordinator starts in the delegations folder, with the env it needs --------------------
reset
run --start-coordinator
line="$(grep ' run ' "$STUB/calls")"
case "$line" in *"--cwd $TMP/deleg "*) ok "the Coordinator runs in the delegations folder (not HOME)" ;; *) bad "the Coordinator runs in the delegations folder: $line" ;; esac
assert_eq "yes" "$([ -d "$TMP/deleg" ] && echo yes)" "the delegations folder is created when missing"
case "$line" in *" env "*"INTAKE_DIR=$INTAKE_DIR"*"HARLO_LEADS_SESSION=scratch-leads"*"DELEGATIONS_DIR=$TMP/deleg"*) ok "the Coordinator gets INTAKE_DIR, HARLO_LEADS_SESSION and DELEGATIONS_DIR (hc run drops ours)" ;; *) bad "the Coordinator gets the env: $line" ;; esac
case "$line" in *"--cwd $HOME "*) bad "never HOME: $line" ;; *) ok "never HOME" ;; esac

# ---- no move replaces a file ----------------------------------------------------------------------
# a failed send moves the Request back; a new Request took its name meanwhile: neither is lost
reset; add 20261213-100000-1.md $'Source: cli\n\nfirst request'
idle; : > "$STUB/send.fail"; echo 1 > "$STUB/send.sleep"
( run 2> "$TMP/err" & sleep 0.4; printf 'Source: cli\n\nnew request, same name' > "$INTAKE_DIR/20261213-100000-1.md"; wait )
assert_eq "20261213-100000-1.md,20261213-100000-2.md" "$(queued)" "move-back collision: both Requests are in the queue"
assert_eq "Source: cli

new request, same name" "$(cat "$INTAKE_DIR/20261213-100000-1.md")" "move-back collision: the new Request is intact"
assert_eq "Source: cli

first request" "$(cat "$INTAKE_DIR/20261213-100000-2.md")" "move-back collision: the returned Request kept its words under the next name"
assert_eq "" "$(in_sent)" "move-back collision: nothing is left in sent/"
case "$(cat "$TMP/err")" in *"20261213-100000-2.md is back in the queue"*) ok "move-back collision: stderr names the new name" ;; *) bad "move-back collision: stderr names the new name: $(cat "$TMP/err")" ;; esac

# a name that already exists in sent/ is never overwritten by a claim
reset; mkdir -p "$INTAKE_DIR/sent"
printf 'OLD history' > "$INTAKE_DIR/sent/20261213-100000-1.md"
add 20261213-100000-1.md $'Source: cli\n\nqueued one'
idle
run
assert_eq "OLD history" "$(cat "$INTAKE_DIR/sent/20261213-100000-1.md")" "a claim never overwrites a file in sent/"
assert_eq "20261213-100000-1.md" "$(queued)" "the Request that could not be claimed stays queued"
assert_eq "0" "$(sends)" "nothing is sent for a claim that failed"

echo
echo "test-dispatch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
