#!/bin/bash
#
# test-helpers.sh — tests for helpers.sh: the hook that records what a lead's helpers do (hook input in,
# record lines out) and the reader that turns records into the wake-up message. No hc, no sleeps.
# Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
HERE="$PWD"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc"; else bad "$desc: expected '$expected' got '$got'"; fi
}

. ./helpers.sh || { echo "cannot source helpers.sh" >&2; exit 1; }

T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT
export HOME="$T/home" DELEGATIONS_DIR="$T/d"
mkdir -p "$HOME" "$DELEGATIONS_DIR"
TAB="$(printf '\t')"

mk_task() {  # <id> <lead>
  mkdir -p "$DELEGATIONS_DIR/$1"
  printf '# %s t\n\nStatus: implement | Now: x | Next: - | Blocked on: - | Updated: 2026-01-01 00:00\nType: build | Iteration: 0/8 | Lead: %s | Ping: t1\n\n## Goal\n' \
    "$1" "$2" > "$DELEGATIONS_DIR/$1/task.md"
}
mk_task b-1-x t-b-1-x
LEAD=t-b-1-x
R="$DELEGATIONS_DIR/b-1-x/helpers/$LEAD"

# Feed one hook input; every call must exit 0 and print nothing.
NOISY=0
hook() {  # <json>
  local out rc
  out="$(printf '%s' "$1" | HARLO_LEAD="$LEAD" bash "$HERE/helpers.sh" record 2>&1)"; rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] || { NOISY=$((NOISY + 1)); echo "noisy: rc=$rc out=$out input=${1:0:120}"; }
}
ev() {  # <event> <agent id or ""> [<extra json fields>]
  local who=""
  [ -z "$2" ] || who=",\"agent_id\":\"$2\",\"agent_type\":\"implementor\""
  printf '{"hook_event_name":"%s","session_id":"s","transcript_path":"/x/SECRETPATH.jsonl"%s%s}' "$1" "$who" "${3:+,$3}"
}
tool() {  # <tool> <tool_use_id> [<description>] [<more json fields>]
  printf '"tool_name":"%s","tool_use_id":"%s","tool_input":{"command":"SECRETCOMMAND"%s}%s' \
    "$1" "$2" "${3:+,\"description\":\"$3\"}" "${4:+,$4}"
}
agent_done() {  # <agent id> <description>: PostToolUse of the lead's Agent call
  ev PostToolUse "" "\"tool_name\":\"Agent\",\"tool_input\":{\"description\":\"$2\",\"subagent_type\":\"implementor\",\"prompt\":\"SECRETPROMPT\"},\"tool_response\":{\"agentId\":\"$1\",\"status\":\"async_launched\"}"
}
# the record lines of one file without their epochs
lines() { awk -F'\t' -v OFS='\t' '$1 != "name" { $2 = "T" } { print }' "$1"; }
reset() { rm -rf "$DELEGATIONS_DIR/b-1-x/helpers"; rm -f "$T/said" "$T/said.new"; }
findings() {  # <seconds from now> [<records dir>]
  helper_findings "${2:-$R}" "$(($(date +%s) + $1))" 10 15 "$T/said" "$T/said.new"
}

# ---- the record lines --------------------------------------------------------------------
hook "$(ev UserPromptSubmit "" '"prompt":"SECRETPROMPT"')"
assert_eq working "$(cat "$R/turn")" "the lead's prompt: working"
hook "$(ev PreToolUse "" "$(tool Agent u0 "Go code")")"
hook "$(ev SubagentStart a1)"
hook "$(agent_done a1 "Go code")"
hook "$(ev PreToolUse a1 "$(tool Bash u1 "Run the tests")")"
hook "$(ev PostToolUse a1 "$(tool Bash u1 "Run the tests" '"tool_response":{"stdout":"SECRETOUTPUT"}')")"
hook "$(ev PreToolUse a1 "$(tool Bash u2 "Serve")")"
hook "$(ev PostToolUse a1 "$(tool Bash u2 "Serve" '"tool_response":{"backgroundTaskId":"bg7"}')")"
hook "$(ev PreToolUse a1 "$(tool Edit u3)")"
hook "$(ev PostToolUseFailure a1 "$(tool Edit u3 "" '"error":"SECRETOUTPUT"')")"
hook "$(ev SubagentStop a1 '"last_assistant_message":"SECRETOUTPUT"')"
assert_eq "start${TAB}T
name${TAB}implementor${TAB}Go code
do${TAB}T${TAB}u1${TAB}Bash${TAB}Run the tests
did${TAB}T${TAB}u1
do${TAB}T${TAB}u2${TAB}Bash${TAB}Serve
did${TAB}T${TAB}u2${TAB}bg7
do${TAB}T${TAB}u3${TAB}Edit${TAB}
did${TAB}T${TAB}u3
stop${TAB}T" "$(lines "$R/a1")" "one line per event of a helper"
assert_eq "" "$(grep -rl SECRET "$DELEGATIONS_DIR/b-1-x/helpers")" "no command, output, prompt or transcript path is stored"
hook "$(ev Stop "" '"background_tasks":[{"id":"a1","type":"subagent","status":"running"},{"id":"bg7","type":"shell","status":"running"}]')"
assert_eq "idle${TAB}T
a1
bg7" "$(awk -F'\t' -v OFS='\t' 'NR == 1 { $2 = "T" } { print }' "$R/turn")" "the lead's turn end: idle and the background ids"
hook "$(ev PreToolUse "" "$(tool Read u9)")"
assert_eq working "$(cat "$R/turn")" "the lead's tool call: working"
touch -t 202001010000 "$R/turn"; touch -t 202101010000 "$T/ref"
hook "$(ev PostToolUse "" "$(tool Read u9 "" '"tool_response":"text"')")"
assert_eq "" "$(find "$R/turn" -newer "$T/ref")" "turn is not rewritten while it already says working"

# ---- what is ignored ---------------------------------------------------------------------
reset
hook "$(printf '{"hook_event_name":"SubagentStop","agent_id":"internal1","agent_type":""}')"
assert_eq "" "$(ls "$R" 2>/dev/null)" "an internal agent (empty agent_type) is not recorded"
hook "$(ev PreToolUse "../../evil" "$(tool Bash u1 x)")"
hook "$(ev SubagentStart turn)"
assert_eq "" "$(ls "$R" 2>/dev/null)$(find "$T" -name evil)" "an id that is no plain file name is not recorded"
hook 'not json {'
hook ''
hook '[1,2]'
hook '{"hook_event_name":"SomethingElse"}'
assert_eq "" "$(ls "$R" 2>/dev/null)" "broken and unknown input writes nothing"
reset
out="$(ev UserPromptSubmit "" | env -u HARLO_LEAD bash "$HERE/helpers.sh" record 2>&1)"
assert_eq "0:" "$?:$out" "no HARLO_LEAD: exit 0, no output"
for who in t-b-1-none t-b-1-x-2 "../x"; do
  out="$(ev UserPromptSubmit "" | HARLO_LEAD="$who" bash "$HERE/helpers.sh" record 2>&1)"
  assert_eq "0:" "$?:$out" "$who (no task whose Lead: it is): exit 0, no output"
done
assert_eq "" "$(find "$DELEGATIONS_DIR" -name helpers)" "nothing is written for them"
out="$(ev UserPromptSubmit "" | HARLO_LEAD=t-b-1-x DELEGATIONS_DIR="$T/nowhere" bash "$HERE/helpers.sh" record 2>&1)"
assert_eq "0:" "$?:$out" "no delegations folder: exit 0, no output"

mk_task b-1-y t-b-1-y-3
LEAD=t-b-1-y-3; hook "$(ev UserPromptSubmit "")"
assert_eq working "$(cat "$DELEGATIONS_DIR/b-1-y/helpers/t-b-1-y-3/turn")" "a successor lead t-<id>-<n> records in its task"
mk_task b-1-z-2 t-b-1-z-2
LEAD=t-b-1-z-2; hook "$(ev UserPromptSubmit "")"
assert_eq working "$(cat "$DELEGATIONS_DIR/b-1-z-2/helpers/t-b-1-z-2/turn")" "a task id that ends in -2 records in its own folder"
LEAD=t-b-1-x

# ---- hostile text ------------------------------------------------------------------------
reset
long="$(printf 'x%.0s' $(seq 1 300))"
hook "$(ev PreToolUse a1 "$(tool Bash u1 'a\nb\tc \"d\" \u001b[31m')")"
hook "$(ev PreToolUse a1 "$(tool Bash u2 "$long")")"
assert_eq 2 "$(grep -c . "$R/a1")" "newlines in a description stay one line"
assert_eq "a b c 'd'  [31m" "$(sed -n 1p "$R/a1" | cut -f5)" "control characters become spaces, double quotes single"
assert_eq 80 "$(sed -n 2p "$R/a1" | cut -f5 | awk '{ print length($0) }')" "a long description is cut at 80"

# ---- several writers at once --------------------------------------------------------------
reset
hook "$(ev UserPromptSubmit "")"
for i in $(seq 1 30); do
  ( ev PreToolUse "a$((i % 2))" "$(tool Bash "u$i" "call $i")" | HARLO_LEAD="$LEAD" bash "$HERE/helpers.sh" record ) &
done
wait
assert_eq 30 "$(cat "$R/a0" "$R/a1" | grep -cE "^do${TAB}[0-9]+${TAB}u[0-9]+${TAB}Bash${TAB}call [0-9]+$")" "30 writers at once: 30 whole lines"

# ---- a returned helper: SubagentStop, then PostToolUse of SubagentHandback ----------------
reset
hook "$(ev SubagentStart a1)"; hook "$(agent_done a1 "Go code")"
hook "$(ev PreToolUse a1 "$(tool SubagentHandback h1)")"
hook "$(ev SubagentStop a1)"
hook "$(ev PostToolUse a1 "$(tool SubagentHandback h1 "" '"tool_response":{"success":true}')")"
hook "$(ev Stop "" '"background_tasks":[{"id":"a1","type":"subagent","status":"running"}]')"
assert_eq "" "$(findings 3600)" "a returned helper is never reported, even when the list still names it"

# ---- waits on its own background command without a report, from hook input to message -------
reset
hook "$(ev SubagentStart a1)"; hook "$(agent_done a1 "Go code")"
hook "$(ev PreToolUse a1 "$(tool Bash u1 "Run the tests")")"
hook "$(ev PostToolUse a1 "$(tool Bash u1 "Run the tests" '"tool_response":{"backgroundTaskId":"bg7"}')")"
hook "$(ev SubagentStop a1)"
hook "$(ev Stop "" '"background_tasks":[{"id":"bg7","type":"shell","status":"running"}]')"
assert_eq "" "$(findings 300)" "waiting for 5 min: quiet"
assert_eq "From harlo, not the user: why are you idle? Implementor \"Go code\" ended its turn 12 min ago without a report and waits for its background command \"Run the tests\". Look at it first, then decide: wait, nudge or restart. Is there anything else you can do now?" \
  "$(findings 725)" "waiting for 12 min: the message"
printf 'idle\t%s\n' "$(($(date +%s) + 5))" > "$R/turn"
assert_eq "" "$(findings 725)" "a later turn end no longer lists its command: quiet"
hook "$(ev Stop "" '"background_tasks":[]')"
# a helper goes on by itself when its command ends: the lead gets no turn, so no new list names it
hook "$(ev SubagentStart a1)"
assert_eq "From harlo, not the user: why are you idle? Implementor \"Go code\" has been silent for 12 min, last: Bash \"Run the tests\". Look at it first, then decide: wait, nudge or restart. Is there anything else you can do now?" \
  "$(findings 725)" "resumed after the lead's turn end, then silent: the message"

# its command began after the lead's turn end (or was moved to the background then): no list names it
reset
hook "$(ev SubagentStart a1)"; hook "$(agent_done a1 "Go code")"
hook "$(ev PreToolUse a1 "$(tool Bash u1 "Run the tests")")"
hook "$(ev Stop "" '"background_tasks":[{"id":"a1","type":"subagent","status":"running"}]')"
hook "$(ev PostToolUse a1 "$(tool Bash u1 "Run the tests" '"tool_response":{"backgroundTaskId":"bg7"}')")"
hook "$(ev SubagentStop a1)"
assert_eq "yes" "$(findings 725 | grep -q 'Implementor "Go code" ended its turn 12 min ago without a report and waits for its background command "Run the tests"' && echo yes)" "a command that began after the lead's turn end: the message"

# the same with a Monitor, whose input names the task taskId
reset
hook "$(ev SubagentStart a1)"; hook "$(agent_done a1 "Go code")"
hook "$(ev PreToolUse a1 "$(tool Monitor u1 "Wait for the lock")")"
hook "$(ev PostToolUse a1 "$(tool Monitor u1 "Wait for the lock" '"tool_response":{"taskId":"mon7"}')")"
hook "$(ev SubagentStop a1)"
hook "$(ev Stop "" '"background_tasks":[{"id":"mon7","type":"monitor","status":"running"}]')"
assert_eq "From harlo, not the user: why are you idle? Implementor \"Go code\" ended its turn 12 min ago without a report and waits for its background command \"Wait for the lock\". Look at it first, then decide: wait, nudge or restart. Is there anything else you can do now?" \
  "$(findings 725)" "waiting on a Monitor for 12 min: the message"

# ---- the reader ----------------------------------------------------------------------------
NOW=1000000
rec() {  # <file> <field>...: one record line
  local f="$1"; shift; mkdir -p "$R"
  (IFS="$TAB"; printf '%s\n' "$*") >> "$R/$f"
}
idle() { mkdir -p "$R"; { printf 'idle\t%s\n' "$NOW"; [ $# -eq 0 ] || printf '%s\n' "$@"; } > "$R/turn"; }
at() { echo $((NOW - $1)); }
read_now() { helper_findings "$R" "$NOW" 10 15 "$T/said" "$T/said.new"; }
one() { printf 'From harlo, not the user: why are you idle? %s Look at it first, then decide: wait, nudge or restart. Is there anything else you can do now?' "$1"; }

reset; idle a1
rec a1 name implementor "Go code"; rec a1 start "$(at 720)"
assert_eq "$(one 'Implementor "Go code" has been silent for 12 min, no action yet.')" "$(read_now)" "no action yet"
rec a1 do "$(at 720)" u1 Bash "Run the tests"
assert_eq "$(one 'Implementor "Go code" has been silent for 12 min, running: Bash "Run the tests" (12 min).')" "$(read_now)" "a running action"
rec a1 did "$(at 700)" u1
assert_eq "$(one 'Implementor "Go code" has been silent for 11 min, last: Bash "Run the tests".')" "$(read_now)" "between actions"

reset; idle a1
rec a1 start "$(at 700)"; rec a1 do "$(at 700)" u1 Edit ""
assert_eq "$(one 'Helper a1 has been silent for 11 min, running: Edit (11 min).')" "$(read_now)" "no name line, no description"

reset; idle a1
rec a1 name implementor "Go code"; rec a1 start "$(at 700)"
rec a1 do "$(at 700)" u1 Bash "Slow"; rec a1 do "$(at 695)" u2 Read "Quick"; rec a1 did "$(at 690)" u2
assert_eq "$(one 'Implementor "Go code" has been silent for 11 min, running: Bash "Slow" (11 min).')" "$(read_now)" "parallel calls: the unfinished one is named"
reset; idle a1
rec a1 name implementor "Go code"; rec a1 start "$(at 900)"
rec a1 do "$(at 800)" u1 Bash "Old"; rec a1 do "$(at 700)" u2 Read "Quick"; rec a1 did "$(at 690)" u2
assert_eq "$(one 'Implementor "Go code" has been silent for 11 min, last: Read "Quick".')" "$(read_now)" "an unfinished call that began long before is not named"

reset; idle a1 a2
rec a1 name implementor "Go code"; rec a1 start "$(at 720)"
rec a2 name verifier "Real run"; rec a2 start "$(at 1020)"; rec a2 do "$(at 5)" u1 Edit ""
assert_eq 'From harlo, not the user: why are you idle?
Implementor "Go code" has been silent for 12 min, no action yet.
Verifier "Real run" has been running for 17 min, running: Edit (0 min).
Look at each one first, then decide: wait, nudge or restart. Is there anything else you can do now?' "$(read_now)" "several helpers: one message, one line each"
mv "$T/said.new" "$T/said"
assert_eq "" "$(read_now)" "what was said is not said again"
assert_eq "" "$(helper_findings "$R" "$((NOW + 300))" 10 15 "$T/said" "$T/said.new" | grep 'running for')" "long: once per start"

reset; idle
rec a1 start "$(at 720)"
assert_eq "" "$(read_now)" "started before the lead's turn end and not listed (stopped): quiet"

reset
rec a1 start "$(at 720)"
assert_eq "" "$(read_now)" "no turn record: quiet"
echo working > "$R/turn"
assert_eq "" "$(read_now)" "a working lead: quiet"
assert_eq "" "$(helper_findings "$T/nowhere" "$NOW" 10 15 "$T/said" "$T/said.new" 2>&1)" "no records folder: quiet"

# an open permission dialog (timeline.sh) closes when the agent it stopped works again
printf 'a1\n' > "$DELEGATIONS_DIR/b-1-x/timeline.dialog"
hook "$(ev PostToolUse a2 "$(tool Bash u5)")"; hook "$(ev PostToolUse a1 "$(tool Bash u6)")"
assert_eq "go on" "$(cut -f2- "$DELEGATIONS_DIR/b-1-x/timeline.log")" "timeline: go on, from the agent that was stopped"
assert_eq "did${TAB}T${TAB}u6" "$(lines "$R/a1" | tail -n 1)" "timeline: the record is written as ever"

assert_eq 0 "$NOISY" "every hook call exited 0 without output"

echo
echo "test-helpers: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
