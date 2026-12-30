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

# ---- status: a lead wrote `pr`, which only pr.sh and the watcher may, but for the line that ends a round ------
P="$TMP/d/b-2-pr/task.md"; mkdir -p "$TMP/d/b-2-pr"
# Writes the task.md. Args: <status text> <PR round or ""> [<Lead>]
pr_task() {
  { printf '# b-2-pr T\n\nStatus: %s | Next: n | Blocked on: - | Updated: 2026-12-22 20:00\n' "$1"
    [ -z "$2" ] || printf 'PR round: %s\n' "$2"
    printf 'PR: https://x/pull/1\nType: build | Iteration: 2/10 | Lead: %s | Ping: board\n\n## Goal\nStatus: pr | Now: his words\nPR round: 9\n' "${3-t-b-2-pr-2}"; } > "$P"
  cp "$P" "$TMP/before"
}
# Runs the hook as t-b-2-pr-2; sets RC ERR. Args: [<hook json>]
guard() {
  : > "$HC_LOG"
  printf '%s' "${1:-{\"tool_name\":\"Bash\",\"agent_type\":\"lead\"\}}" | PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" HARLO_LEAD=t-b-2-pr-2 DELEGATIONS_DIR="$TMP/d" \
    bash ./lead-hooks.sh status > "$TMP/out" 2> "$TMP/err"; RC=$?
  ERR="$(cat "$TMP/err")"
}
assert_untouched() { guard "${2:-}"; assert_eq "0||" "$RC|$ERR|$(diff "$TMP/before" "$P")" "status: $1: left alone, silent"; }
for now in "read round 1 comments" "implement PR round 1" "waiting for review" "opening PR" "publish round 2" "publish round 1, replies done"; do
  pr_task "pr | Now: $now" 1; guard
  assert_eq "2 $(sed "3s/^Status: pr /Status: implement /" "$TMP/before" | shasum)" "$RC $(shasum < "$P")" "status: 'pr | Now: $now' in round 1: phase implement, everything else kept"
done
case "$ERR" in *"pr | Now: publish round 1, replies done"*"plan, implement, check, verify, commit, review"*"Status: pr | Now: publish round 1 |"*) ok "status: the lead is told what was wrong, the phases and the line that ends the round" ;; *) bad "status: message: $ERR" ;; esac
assert_eq "" "$(cat "$TMP/out" "$HC_LOG")" "status: nothing on stdout, no hc call"
cp "$P" "$TMP/before"; assert_untouched "a corrected one"
pr_task "pr | Now: reviewing" ""; guard
assert_eq "2 implement" "$RC $(sed -n 's/^Status: \([a-z]*\).*/\1/p' "$P" | head -n 1)" "status: 'pr' without a round is corrected too"
case "$ERR" in *"Status: done"*) ok "status: without a round: the build ends at done" ;; *) bad "status: message without a round: $ERR" ;; esac
for ok_line in "pr | Now: publish round 1" "pr | Now: publishing round 1" "implement | Now: pr comments" "plan | Now: lead starting" "review | Now: x" "paused | Now: reply held" "done | Now: stopped"; do
  pr_task "$ok_line" 1; assert_untouched "'$ok_line'"
done
# what pr.sh leaves between its writes: the next round's number under the old Status, no round line, no Lead
pr_task "pr | Now: publishing round 1" 2; assert_untouched "publish holds a reply: the round line is one ahead"
pr_task "pr | Now: publishing round 1" ""; assert_untouched "publish is done: the round line goes first"
for now in "waiting for review" "opening PR" "approved, ready to merge" "merged, update main" "can't read PR"; do
  pr_task "pr | Now: $now" "" ""; assert_untouched "'$now' written by pr.sh or the watcher (no Lead)"
done
pr_task "pr | Now: waiting for review" 2 t-b-2-pr-3; assert_untouched "another lead's task"
pr_task "pr | Now: x" 1; assert_untouched "a role's call: its lead's own call corrects it" '{"tool_name":"Bash","agent_type":"implementor"}'
# the lead's name is not cut wrongly: t-<id> of a task whose id ends in a number
mkdir -p "$TMP/d/b-2-pr-2"; printf '# x\n\nStatus: implement | Now: x\nType: build | Lead: t-other\n' > "$TMP/d/b-2-pr-2/task.md"
pr_task "pr | Now: x" 1; guard; assert_eq 2 "$RC" "status: a task folder named like the lead does not hide the lead's own"; rm -r "$TMP/d/b-2-pr-2"
# pr.sh wrote between the look and the correction: its Status stays
pr_task "pr | Now: x" 1; (. ./lead-hooks.sh; wrong_pr "$P" t-b-2-pr-2; sed -i.bak '3s/.*/Status: pr | Now: publish round 1/' "$P"; correct_pr "$P") 2>/dev/null
assert_eq "Status: pr | Now: publish round 1" "$(sed -n 3p "$P")" "status: a Status that changed meanwhile is not overwritten"
assert_eq "" "$(HARLO_LEAD='' bash ./lead-hooks.sh status </dev/null 2>&1)" "status: no HARLO_LEAD: silent"

# wired: after Bash (failed ones too), Edit and Write; the pinned settings and scripts do it
mkdir -p "$TMP/home/.claude" "$TMP/repo/skills/delegate"; cp -R ./*.sh lead-settings.json git-hooks "$TMP/repo/skills/delegate/"
(unset $(git rev-parse --local-env-vars); cd "$TMP/repo" && git init -q && git add -A && git -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null commit -qm x)
HOME="$TMP/home" bash "$TMP/repo/skills/delegate/pin.sh" "$TMP/d/b-2-pr" >/dev/null 2>&1
S="$TMP/d/b-2-pr/harness/lead-settings.json"
assert_eq "Bash|Edit|Write Bash" "$(jq -r '[.hooks.PostToolUse[0].matcher, .hooks.PostToolUseFailure[0].matcher] | join(" ")' "$S")" "status: the pinned settings run it after Bash, Edit and Write"
pr_task "pr | Now: read round 1 comments" 1
echo '{}' | HARLO_DELEGATE="$TMP/d/b-2-pr/harness" HARLO_LEAD=t-b-2-pr-2 DELEGATIONS_DIR="$TMP/d" bash -c "$(jq -r '.hooks.PostToolUse[0].hooks[0].command' "$S")" 2>/dev/null
assert_eq "2 Status: implement | Now: read round 1 comments" "$? $(sed -n '3s/ | Next.*//p' "$P")" "status: the pinned hook corrects"

# ---- the timeline log: start, dialog, answer and the Status the lead wrote (timeline.sh) ----------------------
L="$TMP/d/b-1-x/timeline.log"
logged() { cut -f2- "$L" | tr '\t' '|'; }
# Runs a hook mode as the lead with a hook input. Args: <mode> <json>
feed() { printf '%s' "$2" | PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" HARLO_LEAD=t-b-1-x DELEGATIONS_DIR="$TMP/d" FAKE_TASK= FAKE_LS='{}' bash ./lead-hooks.sh "$1" 2>/dev/null; }
rm -f "$L" "$TMP/d/b-1-x/timeline.dialog"; task_md t-b-1-x
feed start '{}'; feed status '{}'
assert_eq "started|t-b-1-x
status|implement|-" "$(logged)" "timeline: the start without hc, and the Status after a tool call"
feed blocked '{"agent_id":"a1"}'
assert_eq "wait|permission dialog a1" "$(logged | tail -n 1) $(cat "$TMP/d/b-1-x/timeline.dialog")" "timeline: a permission dialog, without the ping's hc"
sed -i.bak 's/^Status: implement/Status: paused/' "$TMP/d/b-1-x/task.md"
out="$(feed answer '{"prompt":"SECRETANSWER"}')"
assert_eq "0 status|paused|user|2026-12-06 20:00 answer|user" "$?$out $(logged | tail -n 2 | paste -sd' ' -)" "timeline: an answer to a paused task, nothing on stdout"
assert_eq "answer" "$(jq -r '.hooks.UserPromptSubmit[0].hooks[0].command' lead-settings.json | awk '{ print $NF }')" "timeline: the settings run it on a prompt"
rm -f "$TMP/d/b-2-pr/timeline.log"
pr_task "pr | Now: read round 1 comments" 1; guard '{"tool_name":"Bash","agent_type":"implementor"}'; guard
assert_eq "status|implement|-" "$(cut -f2- "$TMP/d/b-2-pr/timeline.log" | tr '\t' '|')" "timeline: a wrong pr is never logged, its correction is"

echo "# pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
