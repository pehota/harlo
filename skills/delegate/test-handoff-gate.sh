#!/bin/bash
#
# test-handoff-gate.sh — unit tests for handoff-gate.sh (no hc needed).
# Sources the gate (main does not run when sourced) and asserts the task.md
# parsers, the pure gate decision (cap, no progress), and the hook and direct
# modes run as a script against fixture task folders. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
. ./handoff-gate.sh || { echo "cannot source handoff-gate.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# Assert that <text> contains <part>.
assert_has() {
  local part="$1" text="$2" desc="$3"
  case "$text" in *"$part"*) ok "$desc" ;; *) bad "$desc: '$part' not in '$text'" ;; esac
}

# ---- task.md parsers ---------------------------------------------------------
TASK_FIXTURE='# r-1204-x Some task

Status: research | Now: spawning researchers | Next: meeting | Blocked on: - | Updated: 2026-12-04 10:00
Type: research | Iteration: 2/8 | Lead: t-r-1204-x-2 | Ping: t2

## Plan
Status: is mentioned here too, and Lead: t-wrong | Ping: t-wrong | Iteration: 7/9

## Handoffs
| n | time | phase | findings | report hash | meeting hash |
|---|---|---|---|---|---|
| 1 | 2026-12-04 09:00 | plan | 0 | - | - |
| 2 | 2026-12-04 10:00 | research | 12 | - | - |

## Restart
hc run --bg --outlive-parent --parent delegation-watch --name t-r-1204-x-3 ...'

assert_eq "research | Now: spawning researchers | Next: meeting | Blocked on: - | Updated: 2026-12-04 10:00" \
  "$(printf '%s\n' "$TASK_FIXTURE" | status_line)" "status_line reads the anchored Status: line"
assert_eq research "$(status_word "research | Now: x")" "status_word drops the pipe"
assert_eq done "$(status_word "done")" "status_word without pipe"
assert_eq "" "$(status_word "")" "status_word of empty line"
assert_eq t-r-1204-x-2 "$(printf '%s\n' "$TASK_FIXTURE" | header_field Lead)" "header_field Lead from the Type: line only"
assert_eq t2 "$(printf '%s\n' "$TASK_FIXTURE" | header_field Ping)" "header_field Ping from the Type: line only"
assert_eq 2/8 "$(printf '%s\n' "$TASK_FIXTURE" | header_field Iteration)" "header_field Iteration from the Type: line only"
assert_eq "" "$(printf 'Type: research | Lead: t-a | Ping: t2\n' | header_field Iteration)" "header_field missing field -> empty"

# the header readers on edge cases: the text they print and their exit code
reader() {  # <expected output>:<exit code, in one string> <description> <stdin> <command>...
  local expected="$1" desc="$2" input="$3" got
  shift 3
  got="$(printf '%s' "$input" | { "$@"; printf ':%s' "$?"; })"
  assert_eq "$expected" "$got" "$desc"
}
NL=$'\n'
reader "a b  $NL:0" "status_line: leading spaces go, trailing stay" $'Status:    a b  \nStatus: second\n' status_line
reader "a$NL:0" "status_line: no space, last line without newline" 'Status:a' status_line
reader "$NL:0" "status_line: empty value" $'Status:\n' status_line
reader ":0" "status_line: none" $' Status: indented\nstatus: x\n' status_line
reader "b$NL:0" "status_now: the last Now:, up to the next |" "" status_now "x | Now: a | Now: b | Next: c | d"
reader "$NL:0" "status_now: empty" "" status_now "x | Now:  | Next: c"
reader ":0" "status_now: no Now:" "" status_now "x | Next: y"
reader "t-a$NL:0" "header_field: spaces around | are not part of the value" 'Type: b   |   Lead: t-a   |   Ping: t2' header_field Lead
reader "t2  $NL:0" "header_field: the last segment keeps its trailing spaces" $'Type: b || Ping: t2  \n' header_field Ping
reader " x$NL:0" "header_field: only one space after the colon is the separator" $'Type: b | Lead:  x\n' header_field Lead
reader "$NL:0" "header_field: empty value at the end of the line" $'Type: b | Lead: \n' header_field Lead
reader ":0" "header_field: empty value before a |" $'Type: b | Lead:  | Ping: t2\n' header_field Lead
reader ":0" "header_field: only the first Type: line" $'Type: b\nType: b | Lead: t-x\n' header_field Lead
reader ":0" "header_field: no Type: line" $'Lead: t-x\n' header_field Lead

OWN="$(mktemp)"
printf 'PR: \nPR round:  2 | x \n## Goal\nLanded: no\n' > "$OWN"
reader "$NL:0" "own_line: empty value, PR is not PR round" "" own_line "$OWN" PR
reader " 2 | x $NL:0" "own_line: the value as it is" "" own_line "$OWN" "PR round"
reader ":0" "own_line: nothing below the first ##" "" own_line "$OWN" Landed
printf 'PR: u' > "$OWN"
reader "u$NL:0" "own_line: last line without newline" "" own_line "$OWN" PR
rm -f "$OWN"
got="$(own_line "$OWN" PR 2>/dev/null)"; rc=$?
assert_eq ":2" "$got:$rc" "own_line: a missing file exits 2, nothing on stdout"
assert_has "$OWN" "$(own_line "$OWN" PR 2>&1)" "own_line: a missing file is named on stderr"

assert_eq no "$(printf '%s\n' "$TASK_FIXTURE" | handoffs_noprog)" "handoffs: last 2 rows differ -> no"

handoffs() {  # print a Handoffs section; each arg is "findings report meeting", or "continued"
  local r n=0 f m h
  printf '## Handoffs\n| n | time | phase | findings | report hash | meeting hash |\n|---|---|---|---|---|---|\n'
  for r in "$@"; do
    if [ "$r" = continued ]; then printf '| - | t | continued (user) | - | - | - |\n'; continue; fi
    n=$((n + 1)); read -r f h m <<<"$r"
    printf '| %s | t | p | %s | %s | %s |\n' "$n" "$f" "$h" "$m"
  done
  printf '\n## Restart\nline\n'
}
assert_eq no  "$(handoffs | handoffs_noprog)" "handoffs: no rows -> no"
assert_eq no  "$(handoffs "3 abc -" | handoffs_noprog)" "handoffs: one row -> no"
assert_eq yes "$(handoffs "3 abc m1" "3 abc m1" | handoffs_noprog)" "handoffs: all three equal -> yes"
assert_eq no  "$(handoffs "3 abc -" "4 abc -" | handoffs_noprog)" "handoffs: findings changed -> no"
assert_eq no  "$(handoffs "3 abc -" "3 def -" | handoffs_noprog)" "handoffs: report hash changed -> no"
assert_eq no  "$(handoffs "3 - -" "3 - m1" | handoffs_noprog)" "handoffs: meeting-only phase (meeting hash changed) -> no"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m2" | handoffs_noprog)" "handoffs: meeting hash changed, rest equal -> no"
assert_eq yes "$(handoffs "1 - -" "5 abc m1" "5 abc m1" | handoffs_noprog)" "handoffs: only the last 2 rows count"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m1" continued | handoffs_noprog)" "handoffs: his continue resets -> no"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m1" | sed 's/^$/| - | t | PR round 2 | - | - | - |\n/' | handoffs_noprog)" "handoffs: a new PR round resets -> no"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m1" continued "3 abc m1" | handoffs_noprog)" "handoffs: 1 equal row after continue -> no"
assert_eq yes "$(handoffs "3 abc m1" "3 abc m1" continued "3 abc m1" "3 abc m1" | handoffs_noprog)" "handoffs: 2 equal rows after continue -> yes"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m1" continued "3 abc m1" "4 abc m1" | handoffs_noprog)" "handoffs: progress after continue -> no"
assert_eq no  "$(handoffs "3 abc m1" continued continued | handoffs_noprog)" "handoffs: continue rows are not data rows -> no"
assert_eq yes "$(printf '## Handoffs\n| n | time | phase | findings | report hash |\n|---|---|---|---|---|\n| 1 | t | p | 3 | abc |\n| 2 | t | p | 3 | abc |\n' | handoffs_noprog)" "handoffs: old 5-column rows still parse"

# ---- successor_number: m from the successor's --name ---------------------------
assert_eq 3 "$(successor_number b-1206-x t-b-1206-x-3)"     "successor_number: t-<id>-3 -> 3"
assert_eq 0 "$(successor_number b-1206-x t-b-1206-x)"       "successor_number: first lead t-<id> -> 0"
assert_eq 0 "$(successor_number b-1206-x "")"               "successor_number: no name -> 0"
assert_eq 0 "$(successor_number r-1204-roles-2 t-r-1204-roles-2)" "successor_number: id ending in a digit, no suffix -> 0"
assert_eq 4 "$(successor_number r-1204-roles-2 t-r-1204-roles-2-4)" "successor_number: id ending in a digit, suffix 4 -> 4"

# ---- findings_count: the highest [cN] in <task dir>/findings.md ---------------
FC="$(mktemp -d)"
trap 'rm -rf "$FC"' EXIT
assert_eq 0 "$(findings_count "$FC")" "findings_count: no findings.md -> 0"
printf '# f\n\n## Findings not used (why)\n' > "$FC/findings.md"
assert_eq 0 "$(findings_count "$FC")" "findings_count: no findings -> 0"
printf -- '- [c1] a quote: "q"\n- [c12] b quote: "q"\n[c3] c quote: "q"\n\n## Findings not used (why)\n- [c3] dup of [c40]\n' > "$FC/findings.md"
assert_eq 12 "$(findings_count "$FC")" "findings_count: highest leading [cN] outside the not-used section (not 3, not 40)"
printf '[c2] x\nverifier said see [c99]\n' > "$FC/findings.md"
assert_eq 2 "$(findings_count "$FC")" "findings_count: only a leading [cN] counts"

# the no-progress check takes the last row's findings count from findings.md, not from the row
assert_eq yes "$(handoffs "3 abc m1" "9 abc m1" | handoffs_noprog 3)" "handoffs_noprog <count>: last row's findings replaced by the count -> equal -> yes"
assert_eq no  "$(handoffs "3 abc m1" "3 abc m1" | handoffs_noprog 4)" "handoffs_noprog <count>: count differs from the earlier row -> no"
assert_eq yes "$(handoffs "3 abc m1" "3 abc m1" | handoffs_noprog "")" "handoffs_noprog: empty count -> rows as written"
GT="$(mktemp -d)"; trap 'rm -rf "$FC" "$GT"' EXIT
{ printf 'Type: research | Lead: t-a | Ping: t2\n\n'; handoffs "3 abc m1" "9 abc m1"; } > "$GT/task.md"
assert_eq "" "$(gate_reason 1 < "$GT/task.md")" "gate_reason: rows differ as written -> allowed"
assert_has "no progress" "$(gate_reason 1 3 < "$GT/task.md")" "gate_reason <m> <count>: findings.md count makes the 2 rows equal -> blocked"

# like with like: a typed "-" in the previous row reads as 0 next to the findings.md count
assert_eq yes "$(handoffs "- abc m1" "- abc m1" | handoffs_noprog 0)" "handoffs_noprog <count>: typed - and count 0 -> equal -> yes"
assert_eq no  "$(handoffs "- abc m1" "- abc m1" | handoffs_noprog 2)" "handoffs_noprog <count>: count above the typed - -> no"
rt() { printf 'Type: research | Lead: t-a | Ping: t2\n\n'; handoffs "$@"; }
printf '# f\n' > "$GT/findings.md"
handoffs "- - -" "- - -" | { printf 'Type: build | Lead: t-a | Ping: t2\n\n'; cat; } > "$GT/task.md"
decide_rc() { ( decide "$GT/task.md" r-x t-r-x-1 ) >/dev/null 2>&1; echo $?; }
assert_eq 2 "$(decide_rc)" "decide: build, findings.md with no [cN], 2 rows of - -> blocked"
rt "- - -" "- - -" > "$GT/task.md"
assert_eq 2 "$(decide_rc)" "decide: research, typed - and findings.md with no [cN] -> blocked"
printf '[c1] a\n[c2] b\n' > "$GT/findings.md"
assert_eq 0 "$(decide_rc)" "decide: research, findings.md count above the previous row -> allowed"

# ---- gate_reason (pure): stdin task.md, arg successor number ------------------
task() {  # print a task.md; args: <Iteration value or ""> [handoffs args...]
  local iter="$1"; shift
  printf 'Status: build | Now: x\n'
  if [ -n "$iter" ]; then printf 'Type: build | Iteration: %s | Lead: t-a | Ping: t2\n\n' "$iter"
  else printf 'Type: build | Lead: t-a | Ping: t2\n\n'; fi
  handoffs "$@"
}
CAP_CAUSE="cap: Iteration would go past the cap"
NOPROG_CAUSE="no progress: the last 2 handoffs changed nothing"

assert_eq "" "$(task 7/8 | gate_reason 8)" "cap not hit: successor 8 of cap 8 -> allowed"
r="$(task 8/8 | gate_reason 9)"
assert_has "$CAP_CAUSE" "$r" "cap hit: successor 9 of cap 8 -> cap reason"
assert_has "do not hand off" "$r" "reason says do not hand off"
assert_has "Iteration:, Lead: and the ## Restart line back to your own values" "$r" "reason says to restore Iteration, Lead and Restart"
assert_has "need-you ping" "$r" "reason says to send a need-you ping"
assert_has "continue or stop?" "$r" "reason carries the question continue or stop?"
assert_has "Status: paused" "$r" "reason says Status: paused"
assert_has "end your turn" "$r" "reason says end your turn"
assert_has "$CAP_CAUSE" "$(task 11/10 | gate_reason 11)" "raised cap honoured: successor 11 of cap 10 -> blocked"
assert_eq "" "$(task "" | gate_reason 8)" "missing Iteration: successor 8 within DEFAULT_CAP 8 -> allowed"
assert_has "$CAP_CAUSE" "$(task "" | gate_reason 9)" "missing Iteration: successor 9 past DEFAULT_CAP 8 -> blocked"
assert_has "$CAP_CAUSE" "$(task 3/x | gate_reason 9)" "non-numeric cap -> DEFAULT_CAP"
assert_eq "" "$(task 3 | gate_reason 8)" "Iteration without a cap -> DEFAULT_CAP"
assert_has "$CAP_CAUSE" "$(DEFAULT_CAP=1; task "" | gate_reason 2)" "DEFAULT_CAP override honoured"
r="$(task 2/8 "3 abc m1" "3 abc m1" | gate_reason 3)"
assert_has "$NOPROG_CAUSE" "$r" "no progress: last 2 handoffs equal -> blocked under the cap"
assert_has "Status: paused" "$r" "no-progress reason carries the instructions"
assert_eq "" "$(task 2/8 "3 abc m1" "3 abc m1" continued | gate_reason 3)" "continued (user) resets no progress -> allowed"
assert_eq "" "$(task 2/8 "3 abc m1" "4 abc m1" | gate_reason 3)" "progress, under the cap -> allowed"
r="$(task 8/8 "3 abc m1" "3 abc m1" | gate_reason 9)"
assert_has "$CAP_CAUSE" "$r" "cap and no progress both hold -> cap reason first"

# ---- script modes: hook (stdin JSON) and direct (<task.md> [name]) ------------
GATE="$(pwd)/handoff-gate.sh"
FIX_DIR="$(mktemp -d)" || exit 1
ID=b-1206-gate
mkdir -p "$FIX_DIR/$ID"
task 8/8 > "$FIX_DIR/$ID/task.md"

# The real launch line shape (task-template.md Restart), successor name t-<id>-<m>.
launch() {
  printf 'hc run --bg --outlive-parent --parent delegation-watch --name t-%s-%s --label task=%s --label role=lead --label type=build --cwd ~/.harlo/delegations/%s/worktree env HARLO_LEAD=t-%s-%s CONTEXT_HANDOFF_TOKENS="${CONTEXT_HANDOFF_TOKENS:-150000}" claude --agent lead --settings %s --add-dir=$HOME/.harlo/delegations/%s "$(cat ~/.harlo/delegations/%s/goal.txt)"' \
    "$1" "$2" "$1" "$1" "$1" "$2" '"$HOME/.claude/skills/delegate/lead-settings.json"' "$1" "$1"
}
hook_json() { jq -n --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }

# Run the gate in hook mode. Sets RC, OUT, ERR.
run_hook() {
  local errf="$FIX_DIR/err"
  OUT="$(hook_json "$1" | HC_SESSION="${HOOK_SESSION-leads}" DELEGATIONS_DIR="$FIX_DIR" bash "$GATE" 2>"$errf")"; RC=$?
  ERR="$(cat "$errf")"
}
# Run one gate function in a subshell (it exits 2 to block), without the hook around it. Sets RC, OUT, ERR.
# The hook cases keep the session gating and one case of each kind; the variants of a command go here.
in_process() {   # <function> <command>
  local errf="$FIX_DIR/err"
  OUT="$( ( "$1" "$2" ) 2>"$errf")"; RC=$?
  ERR="$(cat "$errf")"
}
bare_send()  { HC_SESSION="$HARLO_LEADS_SESSION" in_process block_bare_send "$1"; }
git_stash()  { in_process block_git_stash "$1"; }

run_hook "$(launch "$ID" 9)"
assert_eq 2 "$RC" "hook: lead launch past the cap -> exit 2"
assert_has "$CAP_CAUSE" "$ERR" "hook: block reason on stderr"
assert_eq "" "$OUT" "hook: blocked -> nothing on stdout"

run_hook "$(launch "$ID" 8)"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: lead launch within the cap -> exit 0, silent"

# a node-path.sh token (a quoted PATH with a space) right after env: same name and task parsing
node_launch() { launch "$1" "$2" | sed 's| env HARLO_LEAD| env PATH="/x y/node/bin:$PATH" HARLO_LEAD|'; }
# the pinned launch (task-template.md Restart: HARLO_DELEGATE and the settings in <task dir>/harness) is judged like the live one
pinned_launch() { launch "$1" "$2" | sed "s|env HARLO_LEAD|env HARLO_DELEGATE=$FIX_DIR/$ID/harness HARLO_LEAD|; s|\"\$HOME/.claude/skills/delegate/lead-settings.json\"|$FIX_DIR/$ID/harness/lead-settings.json|"; }
run_hook "$(pinned_launch "$ID" 9)"
assert_eq 2 "$RC" "hook: pinned lead launch past the cap -> exit 2"
run_hook "$(pinned_launch "$ID" 8)"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: pinned lead launch within the cap -> exit 0, silent"
run_hook "$(node_launch "$ID" 9)"
assert_eq 2 "$RC" "hook: PATH-prefixed launch past the cap -> exit 2"
assert_has "$CAP_CAUSE" "$ERR" "hook: PATH-prefixed launch past the cap -> cap reason"
run_hook "$(node_launch "$ID" 8)"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: PATH-prefixed launch within the cap -> exit 0, silent"

run_hook "hc run --bg --name impl-1 --label task=$ID --label role=implementor claude --agent implementor"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: non-lead hc run -> ignored, exit 0, silent"

# bare `hc send` is blocked, naming ping.sh and hc_leads
run_hook 'hc send t5q "x"'
assert_eq "2|" "$RC|$OUT" "hook: bare hc send -> exit 2"
assert_has 'bash "$HARLO_DELEGATE/ping.sh" <task-id> "<text>"' "$ERR" "hook: hc send block names ping.sh"
assert_has '. "$HARLO_DELEGATE/hc-session.sh" && hc_leads send' "$ERR" "hook: hc send block names hc_leads"
bare_send 'HC_SESSION=default hc send t5q x'
assert_eq 2 "$RC" "hook: hc send with HC_SESSION prefix -> exit 2"
# a legacy lead runs in the default session (or none): not blocked
HOOK_SESSION=default run_hook 'hc send t5q "x"'
assert_eq "0||" "$RC|$OUT|$ERR" "hook: bare hc send in the default session -> exit 0"
HC_SESSION= in_process block_bare_send 'hc send t5q "x"'
assert_eq "0||" "$RC|$OUT|$ERR" "hook: bare hc send with HC_SESSION empty -> exit 0"
run_hook 'bash ~/.claude/skills/delegate/ping.sh b-1 "x"'
assert_eq "0||" "$RC|$OUT|$ERR" "hook: ping.sh call passes"
bare_send 'bash "$HARLO_DELEGATE/ping.sh" b-1 "x"'
assert_eq "0||" "$RC|$OUT|$ERR" "hook: pinned ping.sh call with a quoted variable path passes"
bare_send 'bash "$(hc send t5q x)/ping.sh" b-1 "t"'
assert_eq 2 "$RC" "hook: ping.sh path with a substitution -> exit 2"
bare_send 'bash "$HARLO_DELEGATE/ping.sh" b-1 "x" && hc send t5q y'
assert_eq 2 "$RC" "hook: pinned ping.sh then bare send -> exit 2"
bare_send 'bash "`evil`/ping.sh" b-1 "t" ; hc send t5q y'
assert_eq 2 "$RC" "hook: backtick path then bare send -> exit 2"
bare_send '. ~/.claude/skills/delegate/hc-session.sh && hc_leads send t-b-1 x'
assert_eq "0||" "$RC|$OUT|$ERR" "hook: hc_leads send passes"
bare_send 'bash ~/.claude/skills/delegate/ping.sh b-1 "done: b-1 x. Tracker: CFC-1 mapping needs you: start=In Progress, done=Done | fix: say '"'"'confirm jira:CFC start=In Progress done=Done for CFC-1'"'"' in your main session. Land: x"'
assert_eq "0||" "$RC|$OUT|$ERR" "hook: done ping carrying a Tracker line (| and single quotes inside) passes"
bare_send 'bash ~/.claude/skills/delegate/ping.sh b-1 "x" && hc send t5q y'
assert_eq 2 "$RC" "hook: ping.sh mixed with bare hc send -> exit 2"

bare_send 'bash ~/.claude/skills/delegate/ping.sh b-1 "Q: go? reply: HC_SESSION=leads hc send t-b-1-1 '"'"'yes'"'"'"'
assert_eq "0||" "$RC|$OUT|$ERR" "hook: ping.sh with double-quoted reply line naming hc send passes"
bare_send "bash ~/.claude/skills/delegate/ping.sh b-1 'Q: go? reply: HC_SESSION=leads hc send t-b-1-1 \"yes\"'"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: ping.sh with single-quoted reply line naming hc send passes"
bare_send 'bash ~/.claude/skills/delegate/ping.sh b-1 "$(hc send t5q x)"'
assert_eq 2 "$RC" "hook: ping.sh with substitution hiding hc send -> exit 2"
bare_send "bash ~/.claude/skills/delegate/ping.sh b-1 'x'; hc send t5q y"
assert_eq 2 "$RC" "hook: ping.sh then ; hc send -> exit 2"

# a need-you text ends with its reply line; written from a heredoc it counts as text
NEED_YOU='need you: t-b-1 needs a decision
brief: the gate blocks a quoted reply line
Q: go?
rec: yes
reply: HC_SESSION=leads hc send t-b-1 '"'go'"
bare_send "python3 - <<'PY'
import os, subprocess
text = '''$NEED_YOU'''
subprocess.run(['bash', os.path.expanduser('~/.claude/skills/delegate/ping.sh'), 'b-1', text])
PY"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: python heredoc calling ping.sh with a reply line naming hc send passes"
bare_send "cat >> ~/.harlo/delegations/b-1/task.md <<'EOF'
$NEED_YOU
EOF"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: cat heredoc writing a reply line naming hc send passes"
bare_send "echo \"reply: HC_SESSION=leads hc send t 'go'\"; hc send t5q y"
assert_eq 2 "$RC" "hook: reply line then ; hc send on the same line -> exit 2"
bare_send 'echo reply:
hc send t5q y'
assert_eq 2 "$RC" "hook: reply: at end of line, hc send on the next -> exit 2"
bare_send 'echo "reply: $(hc send t5q x)"'
assert_eq 2 "$RC" "hook: reply: with substitution hiding hc send -> exit 2"
bare_send 'x=reply: hc send t5q y'
assert_eq 2 "$RC" "hook: x=reply: hc send (reply: glued to an assignment) -> exit 2"
bare_send 'HC_SESSION=reply: hc send t5q y'
assert_eq 2 "$RC" "hook: HC_SESSION=reply: hc send (reply: as the session value) -> exit 2"
bare_send 'x="reply:" hc send t5q y'
assert_eq 2 "$RC" "hook: x=\"reply:\" hc send (double-quoted reply:) -> exit 2"
bare_send "x='reply:' hc send t5q y"
assert_eq 2 "$RC" "hook: x='reply:' hc send (single-quoted reply:) -> exit 2"

# Subagent spawns (tool Agent, older name Task): a harlo role with `model` is denied
agent_json() { jq -n --arg t "$1" --arg s "$2" --arg m "$3" --arg a "${AGENT_TYPE-}" '{tool_name:$t,tool_input:({subagent_type:$s,prompt:"x"} + (if $m == "" then {} else {model:$m} end))} + (if $a == "" then {} else {agent_type:$a} end)'; }
run_agent() {
  local errf="$FIX_DIR/err"
  OUT="$(agent_json "$1" "$2" "$3" | HC_SESSION=leads HARLO_LEAD="${AGENT_LEAD-}" DELEGATIONS_DIR="$FIX_DIR" bash "$GATE" 2>"$errf")"; RC=$?
  ERR="$(cat "$errf")"
}
ROLE_MSG="omit model: the role's frontmatter sets it"
for role in implementor verifier reviewer researcher refuter; do
  run_agent Agent "$role" opus
  assert_eq "2|" "$RC|$OUT" "hook: Agent $role with model -> exit 2"
  assert_has "$ROLE_MSG" "$ERR" "hook: Agent $role deny message"
done
run_agent Task implementor opus
assert_eq 2 "$RC" "hook: Task implementor with model -> exit 2"
assert_has "$ROLE_MSG" "$ERR" "hook: Task deny message"
run_agent Agent implementor ""
assert_eq "0||" "$RC|$OUT|$ERR" "hook: Agent role without model -> exit 0"

# An implementor spawn for a build task with no baseline.md is allowed (the
# up-front baseline is gone); a role-model override is still denied.
mkdir -p "$FIX_DIR/b-1209-nobase"
printf '# b T\n\nStatus: implement | Now: x | Updated: 2026-12-09 10:00\nType: build | Iteration: 0/8 | Lead: t-b-1209-nobase\nRepo: /r | Worktree: /w/b-1209-nobase\n' > "$FIX_DIR/b-1209-nobase/task.md"
AGENT_LEAD=t-b-1209-nobase run_agent Agent implementor ""
assert_eq "0||" "$RC|$OUT|$ERR" "hook: implementor, build task without baseline.md -> exit 0"
AGENT_LEAD=t-b-1209-nobase run_agent Agent implementor opus
assert_eq 2 "$RC" "hook: implementor with a model, build task without baseline.md -> still exit 2"
assert_has "$ROLE_MSG" "$ERR" "hook: role-model deny still runs for a build task lead"
run_agent Agent general-purpose haiku
assert_eq "0||" "$RC|$OUT|$ERR" "hook: Agent general-purpose with model -> exit 0"

# A call made inside a harlo role (hook input agent_type = the role) is denied:
# roles never spawn subagents. The lead's own calls (agent_type lead or none) pass.
FENCE_MSG="subagent spawn blocked by handoff-gate.sh: harlo roles do not spawn subagents"
for role in refuter researcher implementor verifier reviewer; do
  AGENT_TYPE=$role run_agent Agent general-purpose ""
  assert_eq "2|" "$RC|$OUT" "hook: Agent call inside $role -> exit 2"
  assert_has "$FENCE_MSG" "$ERR" "hook: $role spawn fence deny message"
done
AGENT_TYPE=reviewer run_agent Task general-purpose ""
assert_eq 2 "$RC" "hook: Task call inside reviewer -> exit 2"
AGENT_TYPE=lead run_agent Agent implementor ""
assert_eq "0||" "$RC|$OUT|$ERR" "hook: Agent call by agent_type lead -> exit 0"
run_agent Agent general-purpose ""
assert_eq "0||" "$RC|$OUT|$ERR" "hook: Agent call with no agent_type -> exit 0"

# Review cap: the first 2 reviewer and the first 2 refuter spawns of a task are
# allowed, the 3rd of each role is denied. Counted in spawn-counts.log next to
# task.md, only for a spawn that is allowed; other roles are not counted.
CAP_ID=b-1218-cap
mkdir -p "$FIX_DIR/$CAP_ID"
printf '# b T\n\nStatus: implement | Now: x | Updated: 2026-12-18 10:00\nType: build | Iteration: 0/8 | Lead: t-%s\nRepo: /r | Worktree: /w/%s\n' "$CAP_ID" "$CAP_ID" > "$FIX_DIR/$CAP_ID/task.md"
REVIEW_MSG="review cap reached"
for role in reviewer refuter; do
  AGENT_LEAD=t-$CAP_ID run_agent Agent "$role" ""
  assert_eq "0||" "$RC|$OUT|$ERR" "hook: first $role spawn -> exit 0"
  AGENT_LEAD=t-$CAP_ID-2 run_agent Agent "$role" ""
  assert_eq "0||" "$RC|$OUT|$ERR" "hook: second $role spawn (successor lead t-<id>-2) -> exit 0"
  AGENT_LEAD=t-$CAP_ID run_agent Agent "$role" ""
  assert_eq "2|" "$RC|$OUT" "hook: third $role spawn -> exit 2"
  assert_has "$REVIEW_MSG" "$ERR" "hook: third $role deny message"
  assert_has "agents/lead.md" "$ERR" "hook: third $role deny names lead.md"
  assert_has "need-you" "$ERR" "hook: third $role deny names the need-you ping"
done
AGENT_LEAD=t-$CAP_ID run_agent Agent implementor ""
assert_eq "0||" "$RC|$OUT|$ERR" "hook: implementor spawn after the review cap -> exit 0"
AGENT_LEAD=t-$CAP_ID run_agent Task reviewer ""
assert_eq 2 "$RC" "hook: Task reviewer past the cap -> exit 2"
assert_eq "reviewer reviewer refuter refuter" "$(awk '{print $1}' "$FIX_DIR/$CAP_ID/spawn-counts.log" | tr '\n' ' ' | sed 's/ $//')" "spawn-counts.log lists only the allowed reviewer and refuter spawns"
# a round of a pull request has its own 2 spawns; the build's do not count
printf 'Status: review | Now: x\nType: build | Lead: t-%s\nPR round: 1\n\n## Goal\nPR round: 9\n' "$CAP_ID" > "$FIX_DIR/$CAP_ID/task.md"
AGENT_LEAD=t-$CAP_ID run_agent Agent reviewer ""; assert_eq 0 "$RC" "hook: PR round 1, first reviewer after the build's two -> exit 0"
AGENT_LEAD=t-$CAP_ID run_agent Agent reviewer ""; assert_eq 0 "$RC" "hook: PR round 1, second reviewer -> exit 0"
AGENT_LEAD=t-$CAP_ID run_agent Agent reviewer ""; assert_eq 2 "$RC" "hook: PR round 1, third reviewer -> exit 2"
assert_eq 1 "$(printf '%s' "$ERR" | grep -c 'in PR round 1')" "hook: the deny names the round"
sed -i.bak 's/^PR round: 1$/PR round: 11/' "$FIX_DIR/$CAP_ID/task.md"
AGENT_LEAD=t-$CAP_ID run_agent Agent reviewer ""; assert_eq 0 "$RC" "hook: PR round 11 does not count round 1's -> exit 0"
# outside a pull request round each `User change:` line of the Goal section buys one more round
UC_ID=b-1218-change
mkdir -p "$FIX_DIR/$UC_ID"
# args: <goal section lines> <decisions lines> [extra header line]
change_task() {
  printf '# b T\n\nStatus: review | Now: x\nType: build | Lead: t-%s\n%s\n\n## Goal (the user'"'"'s words)\nfix it\n%s\n\n## Done when\nx\n\n## Decisions I made\n%s\n' \
    "$UC_ID" "${3:-}" "$1" "$2" > "$FIX_DIR/$UC_ID/task.md"
}
change_task "" "User change: not in the goal section"
for n in 1 2; do AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 0 "$RC" "hook: no User change in Goal, reviewer $n -> exit 0"; done
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 2 "$RC" "hook: a User change line outside the Goal section does not count -> exit 2"
change_task "User change: also the footer" ""
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 0 "$RC" "hook: one User change line, third reviewer -> exit 0"
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 2 "$RC" "hook: one User change line, fourth reviewer -> exit 2"
assert_has "the cap is 3" "$ERR" "hook: the deny names the raised cap"
change_task "User change: also the footer" "" "PR round: 1"
for n in 1 2; do AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 0 "$RC" "hook: PR round with a User change, reviewer $n -> exit 0"; done
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 2 "$RC" "hook: PR rounds ignore User change lines -> exit 2"
# one `Tech lead round:` line of the Goal section buys one more reviewer, once per task
TL_LINE="Tech lead round: From the tech lead, not the user: one more round for the typo"
rm "$FIX_DIR/$UC_ID/spawn-counts.log"
change_task "" "$TL_LINE"
for n in 1 2; do AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; done
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 2 "$RC" "hook: a Tech lead round line outside the Goal section does not count -> exit 2"
change_task "$TL_LINE" ""
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 0 "$RC" "hook: one Tech lead round line, third reviewer -> exit 0"
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 2 "$RC" "hook: one Tech lead round line, fourth reviewer -> exit 2"
change_task "$TL_LINE
$TL_LINE" ""
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 2 "$RC" "hook: a second Tech lead round line allows nothing more -> exit 2"
change_task "$TL_LINE
User change: also the footer" ""
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""; assert_eq 0 "$RC" "hook: a User change still adds its own round -> exit 0"
for n in 1 2; do AGENT_LEAD=t-$UC_ID run_agent Agent refuter ""; done
change_task "$TL_LINE" ""
AGENT_LEAD=t-$UC_ID run_agent Agent refuter ""; assert_eq 2 "$RC" "hook: a Tech lead round is for the reviewer, third refuter -> exit 2"
# the deny says what each role does past the cap
change_task "" ""
for n in 1 2 3; do AGENT_LEAD=t-$UC_ID run_agent Agent refuter ""; done
assert_has 'remove each blocking claim or make it match the checked source, and finish as agents/lead.md "Done" says, else' "$ERR" "hook: refuter deny names the finish without PASS"
AGENT_LEAD=t-$UC_ID run_agent Agent reviewer ""
assert_eq 0 "$(printf '%s' "$ERR" | grep -c 'blocking claim')" "hook: reviewer deny offers no finish without PASS"
# a denied spawn is not counted: a model override on a first reviewer leaves the count at 0
mkdir -p "$FIX_DIR/b-1218-deny"
printf '# b T\n\nStatus: implement | Now: x | Updated: 2026-12-18 10:00\nType: build | Iteration: 0/8 | Lead: t-b-1218-deny\n' > "$FIX_DIR/b-1218-deny/task.md"
AGENT_LEAD=t-b-1218-deny run_agent Agent reviewer opus
assert_eq 2 "$RC" "hook: reviewer with model -> exit 2"
assert_eq no "$([ -e "$FIX_DIR/b-1218-deny/spawn-counts.log" ] && echo yes || echo no)" "hook: a denied spawn is not counted"
# no task folder found: allowed, nothing counted
AGENT_LEAD=t-b-1218-none run_agent Agent reviewer ""
assert_eq "0||" "$RC|$OUT|$ERR" "hook: reviewer spawn with no task folder -> exit 0"
assert_eq no "$([ -e "$FIX_DIR/b-1218-none" ] && echo yes || echo no)" "hook: no task folder -> nothing created"

# Plan reminder: a role start while the plan has open steps and none started is
# let through with a line of added context, once per state of the plan's steps.
PLAN_ID=b-1230-plan
PLAN_DIR="$FIX_DIR/$PLAN_ID"
plan_task() {  # args: <lines below the header>...
  rm -rf "$PLAN_DIR"; mkdir -p "$PLAN_DIR"
  { printf '# b T\n\nStatus: implement | Now: x\nType: build | Lead: t-%s\n\n' "$PLAN_ID"; printf '%s\n' "$@"; } > "$PLAN_DIR/task.md"
}
spawn() { AGENT_LEAD="${AGENT_LEAD:-t-$PLAN_ID}" run_agent Agent "${1:-implementor}" "${2:-}"; }
reminded() { printf '%s' "$OUT" | jq -r '.hookSpecificOutput | select(.hookEventName == "PreToolUse" and (has("permissionDecision") | not)) | .additionalContext' 2>/dev/null; }

plan_task '## Plan' '- [ ] one' '- [ ] two'
spawn
assert_eq "0|" "$RC|$ERR" "plan: open steps, none started -> exit 0"
assert_has 'mark the step it belongs to `- [~] `' "$(reminded)" "plan: reminds, as added context without a permission decision"
spawn
assert_eq "0||" "$RC|$OUT|$ERR" "plan: second start in the same state -> silent"
printf -- '- [ ] three\n' >> "$PLAN_DIR/task.md"
spawn
assert_has '- [~] ' "$(reminded)" "plan: the plan changed, still none started -> reminds again"

plan_task '## Plan (round 2)' '- [x] one' '- [ ] two'
AGENT_LEAD=t-$PLAN_ID-2 spawn refuter
assert_has '- [~] ' "$(reminded)" "plan: successor lead t-<id>-2, heading with more words -> reminds"

# args: <label> <lines below the header>...
silent_plan() {
  local label="$1"; shift
  plan_task "$@"
  spawn
  assert_eq "0||" "$RC|$OUT|$ERR" "plan: $label -> silent"
}
silent_plan "a started step" '## Plan' '- [~] one' '- [ ] two'
silent_plan "no plan" '## Goal' 'x'
silent_plan "all steps done" '## Plan' '- [x] one'
silent_plan "open marks only outside ## Plan or indented" '## Plan' '- [x] one' '  - [ ] sub' '## Notes' '- [ ] other'

plan_task '## Plan' '- [ ] one'
spawn general-purpose
assert_eq "0||" "$RC|$OUT|$ERR" "plan: a helper that is not a role -> silent"
AGENT_TYPE=reviewer spawn
assert_eq "2|" "$RC|$OUT" "plan: a role's own call stays denied, without a reminder"
spawn implementor opus
assert_eq "2|" "$RC|$OUT" "plan: a denied spawn prints no reminder"
assert_eq no "$([ -e "$PLAN_DIR/tmp" ] && echo yes || echo no)" "plan: none of these leaves a marker"
: > "$PLAN_DIR/tmp"
spawn
assert_eq "0||" "$RC|$OUT|$ERR" "plan: no tmp folder possible -> silent"

plan_task '## Plan' '- [ ] one'
for n in 1 2; do
  agent_json Agent implementor "" | HARLO_LEAD=t-$PLAN_ID DELEGATIONS_DIR="$FIX_DIR" bash "$GATE" > "$FIX_DIR/par$n" 2>&1 &
done
wait
assert_eq 1 "$(cat "$FIX_DIR/par1" "$FIX_DIR/par2" | grep -c additionalContext)" "plan: two starts side by side remind once"

# the launch line with the HC_SESSION prefix is still gated
NEW_LAUNCH="HC_SESSION=\"\$(bash \"\$HOME/.claude/skills/delegate/hc-session.sh\")\" $(launch "$ID" 9)"
run_hook "$NEW_LAUNCH"
assert_eq 2 "$RC" "hook: HC_SESSION-prefixed lead launch past the cap -> exit 2"
assert_has "$CAP_CAUSE" "$ERR" "hook: HC_SESSION-prefixed launch -> cap reason"
run_hook "HC_SESSION=\"\$(bash \"\$HOME/.claude/skills/delegate/hc-session.sh\")\" $(launch "$ID" 8)"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: HC_SESSION-prefixed lead launch within the cap -> exit 0"

run_hook "git status"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: unrelated command -> ignored, exit 0, silent"

# git stash is denied in every form: refs/stash is shared by all worktrees of a
# repo, so a pop in a task worktree can apply the user's own stash. Any session.
STASH_MSG="git stash blocked by handoff-gate.sh: refs/stash is shared"
for c in 'git stash' 'git stash pop' 'git stash push -m wip' 'git stash save x' 'git stash apply' \
  'git stash drop' 'git stash list' 'git -C /w/b-1 stash pop' 'git -c core.x=y stash' \
  'git --no-pager -C /w stash list' 'git --git-dir=/r/.git stash' 'rtk git stash pop' \
  '/usr/bin/git stash' 'cd /w && git stash' 'git add -A; git stash' 'git stash list | head' \
  'true || git stash' 'X=1 git stash' 'env X=1 git stash' 'echo "$(git stash)"' "git 'stash'" \
  'git status
git stash pop' 'if ! git diff --quiet; then git stash; fi' '{ git stash; }' \
  'for f in x; do git stash; done' '! git stash' 'sudo git stash' 'else git stash' \
  'while true; do git stash; done' 'until false; do git stash; done' 'elif git stash' \
  'env -i git stash' 'env -u HOME git stash' 'timeout 5 git stash' 'timeout -s KILL 5 git stash' \
  'xargs git stash' 'xargs -n 1 git stash' 'rtk proxy git stash' 'sudo -u me git stash' \
  'echo "x" && git stash' 'echo "a `git stash` b"' "echo 'x'; git stash" 'git \
stash' 'git commit -F - <<EOF
x
EOF
git stash' "\"git\" stash"; do
  git_stash "$c"
  assert_eq "2|" "$RC|$OUT" "git stash: '$c' -> exit 2"
  assert_has "$STASH_MSG" "$ERR" "git stash: '$c' deny message"
done
assert_has 'git diff > file' "$ERR" "git stash: the deny names the alternative"
# through the hook: the deny in the leads session and in the default session, a heredoc (jq keeps its newlines), an allow
run_hook 'git stash pop'
assert_eq "2|" "$RC|$OUT" "hook: git stash -> exit 2"
assert_has "$STASH_MSG" "$ERR" "hook: git stash deny message"
HOOK_SESSION=default run_hook 'git stash pop'
assert_eq 2 "$RC" "hook: git stash in the default session -> exit 2"
run_hook 'git commit -F - <<EOF
x
EOF
git stash'
assert_eq 2 "$RC" "hook: git stash after a heredoc -> exit 2"
run_hook "cat > f <<'EOF'
stash pop
EOF"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: a heredoc body naming git stash -> exit 0, silent"
for c in 'git status' 'git commit -m "no stash"' 'grep stash file' 'git log --grep=stash' \
  'git log --grep stash' 'echo stash' 'git stashx' "cat > f <<'EOF'
stash pop
EOF" "grep -nE 'git stash|x' f" "git commit -F - <<'EOF'
feat: deny \`git stash\` in leads
EOF" 'git commit -m "deny stash (git stash pop, apply)"' "cat <<-EOF > f
	x; git stash
	EOF" 'git commit -m "a
b; git stash pop"' "echo 'it\$(git stash)'" 'echo "x \"; git stash\""' 'cat <<<"x; git stash"' \
  "git commit -m 'no stash' && git status"; do
  git_stash "$c"
  assert_eq "0||" "$RC|$OUT|$ERR" "git stash: '$c' -> exit 0, silent"
done
# the hc send fence (leads session only) would block this pattern on its own words
HOOK_SESSION=default run_hook "grep -nE 'hc send|git stash' f"
assert_eq "0||" "$RC|$OUT|$ERR" "hook: grep pattern naming git stash -> not a stash (default session)"

# gh: leads read GitHub, pr.sh writes to it
gh_fence() { in_process block_gh_write "$1"; }
for c in 'gh pr merge 5' 'gh pr merge 5 --admin' 'gh pr comment 5 -b x' 'gh pr review 5 --approve' 'gh pr' 'gh' 'gh auth token' \
  'gh auth status --show-token' 'gh auth status -t' 'gh auth status -at' 'gh alias set v x' 'gh release create v1' 'gh run rerun 5' \
  'gh -R o/r pr merge 5' 'gh --repo=o/r pr merge 5' 'gh pr -R o/r merge 5' '/opt/homebrew/bin/gh pr merge 5' 'rtk gh pr merge 5' \
  'rtk proxy gh pr merge 5' 'env X=1 gh pr merge 5' 'timeout 5 gh pr merge 5' 'GH_TOKEN=x gh pr merge 5' 'cd /w && gh pr merge 5' \
  'echo "$(gh pr merge 5)"' 'x=$(gh pr merge 5)' 'x=`gh pr merge 5`' '\gh pr merge 5' '"gh" pr merge 5' 'g"h" pr merge 5' 'gh p\r merge 5' \
  "# don't
gh pr merge 5" 'gh pr view 5; gh pr merge 5' 'gh pr view 5 && gh pr merge 5' 'gh pr $X 5' 'gh $(echo pr merge) 5' 'echo 5 | xargs gh pr merge' \
  'gh api -X PUT repos/o/r/pulls/5/merge' 'gh api -XPUT x' 'gh api --method=DELETE x' 'gh api --method DELETE x' 'gh api x -f body=y' \
  'gh api x -fbody=y' 'gh api x -F a=1' 'gh api x --field a=1' 'gh api x --raw-field=a=1' 'gh api x --input f' 'gh api x --input=f' 'gh api -iX PUT x' \
  'gh api "repos/$(cat r)/pulls/5" -X PUT' 'gh api repos/$(cat r)/pulls/5 -X PUT' 'gh api repos/`cat r`/x -X PUT' 'gh api x 2>&1 -X PUT' \
  'gh api x <(echo) -X PUT' 'gh api $ARGS' 'gh api "$ARGS"' 'gh api x -H "X-HTTP-Method-Override: DELETE"' 'echo "-X PUT" | xargs gh api x' \
  "gh api graphql -f query='mutation { a }'" "gh api graphql -f query='query { a } mutation b { c }'" 'gh api graphql -F query=@q' 'gh api graphql --field query=@q' \
  'gh api graphql -f query="$Q"' 'gh api graphql -f query="$(cat q)"' 'gh api graphql -f query=$Q' 'gh api graphql -f query=mut\ation' 'gh api graphql --input q' \
  "gh api repos/o/r/x -f query='{ a }'" 'gh api graphql -X DELETE -f query=x' 'if gh pr merge 5; then :; fi' \
  'time -p gh pr merge 5' 'sudo -n gh pr merge 5' 'command gh pr merge 5' '{ gh pr merge 5; }' 'for i in 1 2; do gh pr comment $i -b x; done' 'gh \
  pr merge 5' 'gh pr view 5 | xargs -I{} gh pr merge {}' 'echo "$(echo "$(gh pr merge 5)")"'; do
  gh_fence "$c"
  assert_eq "2|" "$RC|$OUT" "gh: '$c' -> exit 2"
done
assert_has "outbox" "$ERR" "gh: the deny points to the outbox"
for c in 'gh pr view 5 --json title,body' 'gh pr view 5 -R o/r' 'gh -R o/r pr view 5' 'gh --repo o/r pr diff 5' 'gh pr -R o/r checks 5' 'gh pr list' 'gh pr status' \
  'gh run view 5 --log-failed' 'gh run list' 'gh run watch 5' 'gh run download 5 -D "/tmp/a b"' 'gh issue view 5' 'gh issue list' 'gh repo view' 'gh search prs "merge x"' \
  'gh auth status' 'gh auth status --active' 'rtk gh pr view 5' '/opt/homebrew/bin/gh pr view 5' 'timeout 20 gh pr checks 5 2>&1 | tail -5' \
  'gh api user --jq .login' 'gh api --paginate "repos/$GH/pulls/5/comments?per_page=100" -q ".[] | {id, body}"' 'gh api repos/$R/pulls/5' 'gh api -X GET x' 'gh api --method=get x' \
  'gh api -H "Accept: application/vnd.github.raw+json" repos/o/r/contents/f' 'gh api "repos/$(gh repo view --json nameWithOwner -q .nameWithOwner)/pulls/5"' \
  "gh api graphql -F n=5 -f query='query(\$n: Int!) { repository(owner: \"o\", name: \"r\") { pullRequest(number: \$n) { id } } }' --jq .data" \
  "gh api graphql --paginate -f query='
query { viewer { login } }
'" 'git commit -m "gh pr merge 5"' 'echo "run gh pr merge"' 'grep -n "gh pr comment" f' 'which gh' "cat > f <<'EOF'
gh pr merge 5
EOF" 'echo ghost' 'git log # gh pr merge' \
  'gh pr view 5 > out.json' 'gh api x > out.json' 'gh api x 2>/dev/null' 'gh api x >f 2>&1' 'gh api x --jq ".[] | select(.a > 1)"' 'gh pr list | while read -r n; do gh pr view "$n"; done' \
  'x="$(gh api user --jq .login)"' '[ "$(gh pr view 5 --json state -q .state)" = OPEN ] && echo y' 'gh pr view 5 || true'; do
  gh_fence "$c"
  assert_eq "0||" "$RC|$OUT|$ERR" "gh: '$c' -> exit 0, silent"
done
# wrappers and redirects in front of the command, for each fence
DELIVERY='bash "$HARLO_DELEGATE/pr.sh" merge x'
fence_of() { case "$1" in gh*) echo gh_fence ;; git*) echo git_stash ;; *) echo delivery ;; esac; }
delivery() { in_process block_delivery "$1"; }
for c in 'gh pr merge 5' 'git stash pop' "$DELIVERY" 'harlo task land x'; do
  for before in 'gtimeout 30' 'timeout --signal KILL 30' 'nice' 'nice -n 10' 'caffeinate -t 60' 'caffeinate -i' 'stdbuf -oL' 'stdbuf -o L' '/usr/bin/env' '/usr/bin/nice -10' \
    '2>/dev/null' '2> /dev/null' '</dev/null' '>out 2>&1' '2>&1' '>&2' '&>/dev/null' '>| out' '<<<x' '{fd}>out' 'env 2>/dev/null' 'timeout 2>/dev/null 5' 'X=1 >out nice'; do
    "$(fence_of "$c")" "$before $c"; assert_eq "2|" "$RC|$OUT" "fence: '$before $c' -> exit 2"
  done
done
gh_fence 'gh 2>/dev/null pr merge 5'; assert_eq 2 "$RC" "gh: a redirect inside the command -> exit 2"
gh_fence 'gh>out pr merge 5'; assert_eq 2 "$RC" "gh: a redirect glued to the command -> exit 2"
git_stash 'git 2>/dev/null stash'; assert_eq 2 "$RC" "git stash: a redirect inside the command -> exit 2"
for c in '2>/dev/null gh pr view 5' 'nice gh pr list' 'gtimeout 30 gh pr checks 5' 'caffeinate -i gh run watch 5' 'gh 2>/dev/null pr view 5' 'gh pr view 5 >gh 2>&1' \
  'echo hi > gh' 'nice make'; do
  gh_fence "$c"; assert_eq "0||" "$RC|$OUT|$ERR" "gh: '$c' -> exit 0, silent"
done
for c in '2>/dev/null git status' 'nice git diff' 'git log > stash' 'git diff >stash'; do
  git_stash "$c"; assert_eq "0||" "$RC|$OUT|$ERR" "git stash: '$c' -> exit 0, silent"
done

# pr.sh and land.sh are the user's, the board's and the watcher's: a merge deploys
for c in '"$HARLO_DELEGATE/pr.sh" merge x' '~/.claude/skills/delegate/pr.sh open x' 'bash ~/.claude/skills/delegate/land.sh x' './pr.sh merge x' 'cd /h && bash pr.sh merge x' \
  'sh /h/harness/pr.sh publish x' '/bin/bash -x /h/pr.sh merge x' 'bash -o pipefail /h/pr.sh merge x' 'bash -- /h/pr.sh merge x' 'bash "/a b/pr.sh" merge x' "bash '/h/land.sh' x" \
  'DELEGATIONS_DIR=/d bash /h/pr.sh merge x' 'env X=1 bash /h/pr.sh merge x' 'rtk proxy bash /h/pr.sh merge x' 'nohup /h/pr.sh merge x &' 'echo x | xargs bash /h/pr.sh merge' \
  'echo "$(bash /h/pr.sh poll x)"' '. /h/pr.sh' 'source "$HARLO_DELEGATE/pr.sh"' 'if bash /h/land.sh x; then :; fi' 'bash \
  /h/pr.sh merge x' '"$HARLO_DELEGATE/drop.sh" x' 'bash ~/.claude/skills/delegate/drop.sh x' 'cat /h/pr.sh; bash /h/pr.sh merge x' 'bash </dev/null /h/pr.sh merge x' 'zsh /h/pr.sh merge x'; do
  delivery "$c"; assert_eq "2|" "$RC|$OUT" "delivery: '$c' -> exit 2"
done
assert_has "outbox" "$ERR" "delivery: the deny names the way out"
for c in 'cat /h/pr.sh' 'grep -n merge skills/delegate/pr.sh skills/delegate/land.sh' 'sed -n 1,20p pr.sh' 'git diff -- skills/delegate/pr.sh' 'git add skills/delegate/pr.sh' 'shellcheck skills/delegate/pr.sh' \
  'bash -n skills/delegate/pr.sh' 'bash skills/delegate/test-pr.sh' 'bash test-land.sh' 'bash run-tests.sh' 'bash "$HARLO_DELEGATE/run-checks.sh" --full /t /w' 'echo pr.sh' 'git commit -m "fix; bash pr.sh merge"' \
  'bash "$HARLO_DELEGATE/ping.sh" x "done: x. Land: bash ~/.claude/skills/delegate/land.sh x"' "cat > f <<'EOF'
bash pr.sh merge x
EOF" 'ls -l pr.sh > land.sh' 'bash x.sh pr.sh' '. "$HARLO_DELEGATE/hc-session.sh"' \
  'bash "$HARLO_DELEGATE/cleanup.sh" run x' 'bash "$HARLO_DELEGATE/cleanup.sh" add pid 5' 'cat /h/drop.sh' 'bash skills/delegate/test-cleanup.sh'; do
  delivery "$c"; assert_eq "0||" "$RC|$OUT|$ERR" "delivery: '$c' -> exit 0, silent"
done
# the harlo commands that deliver or trust, here and on another machine
for c in 'harlo land x' 'harlo pr open x' 'harlo pr merge x' 'harlo push x' 'harlo trust x' 'harlo land x --machine box' 'harlo --machine box land x' \
  'harlo --machine=box push x' 'harlo --json --machine box pr merge x' 'harlo --repo /r push x' 'harlo -- land x' 'harlo pr --machine box merge x' \
  '/usr/local/bin/harlo land x' '~/.local/bin/harlo push x' './cli/harlo trust x' '"/a b/harlo" land x' '"harlo" land x' 'harlo "land" x' "har'lo' pu\sh x" \
  'HARLO_ELSEWHERE=1 harlo land x' 'sudo -E harlo land x' 'caffeinate -s harlo land x' 'cd /w && harlo push x' 'echo "$(harlo land x)"' 'harlo --machine $(cat m) land x' \
  'echo x | xargs harlo land' 'harlo \
  land x' 'go run . land x' 'go run ./cli push x' 'cd cli && go run . pr merge x' 'go -C cli run . trust x' 'go run -race ./cli --machine box land x' \
  'go run /w/cli land x' 'go run github.com/pehota/harlo/cli land x' 'go run *.go land x' 'harlo drop x' 'harlo drop x --machine box' 'harlo --machine box drop x' 'go run ./cli drop x' \
  'harlo task land x' 'harlo task push x' 'harlo task trust x' 'harlo task drop x' 'harlo --machine box task land x' 'harlo --machine=box task push x' 'harlo task --machine box land x' \
  'harlo task land x --machine box' 'harlo task land --json x' 'harlo --json task --repo /r trust x' 'harlo -- task land x' 'harlo task -- drop x' '/usr/local/bin/harlo task land x' \
  '"/a b/harlo" task push x' 'harlo "task" "land" x' "harlo ta'sk' la\nd x" 'sudo -E harlo task land x' 'HARLO_ELSEWHERE=1 harlo task push x' 'cd /w && harlo task drop x' \
  'echo "$(harlo task land x)"' 'echo x | xargs harlo task land' 'harlo task \
  land x' 'go run . task land x' 'go run ./cli task push x' 'cd cli && go run . task trust x' 'go -C cli run . task drop x' 'go run -race ./cli --machine box task land x' \
  'go run github.com/pehota/harlo/cli task land x' 'go run *.go task land x' \
  'harlo task answer x land' 'harlo task answer x "trust me"' 'harlo task answer x yes --machine box' 'harlo --machine box task answer x yes' 'harlo task --machine=box answer x yes' \
  'harlo --json task answer x yes' 'harlo task -- answer x yes' '/usr/local/bin/harlo task answer x yes' '"/a b/harlo" task answer x yes' "harlo ta'sk' an\\swer x yes" \
  'sudo -E harlo task answer x yes' 'echo yes | xargs harlo task answer x' 'cd /w && harlo task answer x yes' 'echo "$(harlo task answer x yes)"' 'go run ./cli task answer x yes' 'go -C cli run . task answer x yes'; do
  delivery "$c"; assert_eq "2|" "$RC|$OUT" "delivery: '$c' -> exit 2"
done
assert_has "harlo pr and harlo task land, push, trust, drop and answer" "$ERR" "delivery: the deny names the harlo commands"
assert_has "answer its own question as the user" "$ERR" "delivery: the deny says why task answer is the user's"
assert_has "user" "$ERR" "delivery: the deny says who may"
for c in 'harlo ls' 'harlo ls --machine box --json' 'harlo show x' 'harlo version' 'harlo new "land the plane"' 'harlo new --machine box --repo /r -- "push it"' \
  'harlo answer x land' 'harlo answer x "trust me"' 'harlo --machine box retry x' 'harlo machine ls' 'harlo board' 'harlo' 'which harlo' 'command -v harlo' \
  'echo harlo land x' 'grep -n "harlo land" README.md' 'cat cli/land.go' 'git commit -m "feat: harlo push"' 'go run . ls' 'go test ./cli' 'go build ./cli' \
  'go run ./cmd/tool push' 'harlo task' 'harlo task ls' 'harlo task ls --machine box --json' 'harlo task show x' 'harlo task show land' 'harlo task new "land it"' 'harlo task new land' \
  'harlo task new --machine box --repo /r -- "push it"' 'harlo task new "answer it"' 'harlo task show answer' 'harlo --machine box task retry x' 'harlo task artifacts x drop' 'harlo lead attach x' \
  'harlo lead attach land' 'echo harlo task land x' 'grep -n "harlo task land" README.md' 'git commit -m "feat: harlo task push"' 'go run . task ls' 'go run ./cmd/tool task push' "cat > f <<'EOF'
harlo land x
harlo task land x
EOF"; do
  delivery "$c"; assert_eq "0||" "$RC|$OUT|$ERR" "delivery: '$c' -> exit 0, silent"
done
run_hook 'harlo --machine box task land x'; assert_eq "2|" "$RC|$OUT" "hook: harlo task land -> exit 2"
run_hook "harlo task answer x 'yes'"; assert_eq "2|" "$RC|$OUT" "hook: harlo task answer -> exit 2"
run_hook "bash \"\$HARLO_DELEGATE/ping.sh\" b-1 \"need you: go? reply: harlo task answer b-1 '<answer>'\""
assert_eq "0||" "$RC|$OUT|$ERR" "hook: ping.sh with the harlo reply line passes"
RC="$(jq -n '{tool_name:"Bash",agent_type:"verifier",tool_input:{command:"harlo task push x --machine box"}}' | DELEGATIONS_DIR="$FIX_DIR" bash "$GATE" >/dev/null 2>&1; echo $?)"
assert_eq 2 "$RC" "hook: harlo task push in a role -> exit 2"

run_hook 'bash "$HARLO_DELEGATE/pr.sh" merge x'; assert_eq "2|" "$RC|$OUT" "hook: pr.sh merge -> exit 2"
RC="$(jq -n '{tool_name:"Bash",agent_type:"implementor",tool_input:{command:"bash /h/land.sh x"}}' | DELEGATIONS_DIR="$FIX_DIR" bash "$GATE" >/dev/null 2>&1; echo $?)"
assert_eq 2 "$RC" "hook: land.sh in a role -> exit 2"
run_hook 'cat "$HARLO_DELEGATE/pr.sh"'; assert_eq "0||" "$RC|$OUT|$ERR" "hook: reading pr.sh -> exit 0, silent"

run_hook 'gh pr merge 5 --admin'; assert_eq "2|" "$RC|$OUT" "hook: gh pr merge -> exit 2"
RC="$(jq -n '{tool_name:"Bash",agent_type:"implementor",tool_input:{command:"gh pr comment 5 -b x"}}' | DELEGATIONS_DIR="$FIX_DIR" bash "$GATE" >/dev/null 2>&1; echo $?)"
assert_eq 2 "$RC" "hook: gh in a role -> exit 2"
run_hook 'gh pr view 5'; assert_eq "0||" "$RC|$OUT|$ERR" "hook: gh pr view -> exit 0, silent"

run_hook "$(launch b-1206-none 9)"
assert_eq "0|" "$RC|$OUT" "hook: missing task.md -> fail open, exit 0"
assert_has "task.md" "$ERR" "hook: missing task.md -> stderr note"

run_hook "hc run --bg --name t-x-9 --label role=lead claude --agent lead"
assert_eq "0|" "$RC|$OUT" "hook: no task label -> fail open, exit 0"
assert_has "task" "$ERR" "hook: no task label -> stderr note"

# No quote gate: the successor launch is allowed whatever the lead's transcript holds.
# The task has a Done when and a Done means row; the transcript is user-only (inline).
QID=b-1210-noquote
mkdir -p "$FIX_DIR/$QID"
printf 'Type: build\nIteration: 1/8\n\n## Done when\nShip it.\n\n## Done means\n| Done means | Proves | Check |\n|---|---|---|\n| a | b | `true` |\n' > "$FIX_DIR/$QID/task.md"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"hello"}}' > "$FIX_DIR/user-only.jsonl"
OUT="$(jq -n --arg c "$(launch "$QID" 1)" --arg t "$FIX_DIR/user-only.jsonl" '{tool_name:"Bash",tool_input:{command:$c},transcript_path:$t}' \
  | HC_SESSION=leads DELEGATIONS_DIR="$FIX_DIR" bash "$GATE" 2>"$FIX_DIR/err")"; RC=$?
assert_eq "0||" "$RC|$OUT|$(cat "$FIX_DIR/err")" "hook: launch with no Done when or rows quoted in the transcript -> exit 0, silent"

ERR="$(bash "$GATE" "$FIX_DIR/$ID/task.md" "t-$ID-9" 2>&1 >/dev/null)"; RC=$?
assert_eq 2 "$RC" "direct: successor past the cap -> exit 2"
assert_has "$CAP_CAUSE" "$ERR" "direct: reason on stderr"
bash "$GATE" "$FIX_DIR/$ID/task.md" "t-$ID-8" >/dev/null 2>&1; RC=$?
assert_eq 0 "$RC" "direct: successor within the cap -> exit 0"
rm -rf "$FIX_DIR"

# ---- task_rows: one row per task.md, \x1f separated ---------------------------
# Fixtures: fixtures/board, stamps relative to 2026-12-07 12:00; cutoff 3 days back.
BOARD_FIX="$PWD/fixtures/board"
CUTOFF="2026-12-04 12:00"
US=$'\x1f'
row_of() { # <id> -> its row from the whole fixture set
  task_rows "$CUTOFF" "$BOARD_FIX"/*/task.md | awk -F"$US" -v id="$1" '$1 == id'
}
ROWS="$(task_rows "$CUTOFF" "$BOARD_FIX"/*/task.md)"
assert_eq "b-1207-plan${US}Plan a thing${US}build${US}t-live1${US}plan${US}2026-12-07 11:50${US}drafting the plan${US}${US}${US}step next${US}-" \
  "$(row_of b-1207-plan)" "rows: plan task, all fields"
assert_eq "b-1207-paused-q${US}Paused with a question${US}build${US}t-dead-gone${US}paused${US}2026-12-07 08:00${US}waiting for him${US}Which option should we take for the thing?${US}Option A, because it is simplest.${US}step next${US}-" \
  "$(row_of b-1207-paused-q)" "rows: paused task carries first Q and its rec"
assert_eq "b-1207-paused-noq${US}Paused, no open question${US}build${US}t-dead-gone${US}paused${US}2026-12-07 08:30${US}waiting${US}${US}${US}step next${US}-" \
  "$(row_of b-1207-paused-noq)" "rows: paused without a question has empty Q/rec"
assert_eq "" "$(row_of b-1127-done-old)" "rows: old done task is dropped"
assert_eq "" "$(row_of b-1207-done-cut-before)" "rows: done one minute before the cutoff is dropped"
assert_eq "" "$(row_of b-1207-done-cut-exact)" "rows: done exactly at the cutoff is dropped"
assert_has "b-1207-done-cut-after" "$(row_of b-1207-done-cut-after)" "rows: done one minute after the cutoff is kept"
assert_has "b-1207-done-recent" "$(row_of b-1207-done-recent)" "rows: recent done task is kept"
assert_has "${US}2026-12-7 9:05${US}" "$(row_of b-1207-done-loose)" "rows: done with a loose stamp is kept"
assert_has "${US}2026-12-07 09:05 (UTC+1) extra${US}" "$(row_of b-1207-done-trail)" "rows: done with text after the stamp is kept"
assert_eq "b-1207-bad-nopipe${US}Malformed status, no pipe${US}build${US}t-live1${US}implement${US}${US}${US}${US}${US}${US}" \
  "$(row_of b-1207-bad-nopipe)" "rows: Status without | has the phase word and nothing else"
assert_eq "b-1207-bad-noupd${US}Missing Updated${US}build${US}t-live2${US}implement${US}${US}no updated field${US}${US}${US}x${US}" \
  "$(row_of b-1207-bad-noupd)" "rows: Status without Updated has an empty Updated"
assert_eq "b-1207-bad-empty${US}Empty status value${US}build${US}t-live3${US}${US}${US}${US}${US}${US}${US}" \
  "$(row_of b-1207-bad-empty)" "rows: empty Status: has an empty phase"
assert_eq "b-1207-no-type${US}Missing Type field${US}${US}${US}implement${US}2026-12-07 11:50${US}no type line${US}${US}${US}step next${US}-" \
  "$(row_of b-1207-no-type)" "rows: no Type line gives empty Type and Lead"
assert_eq "b-1207-no-title${US}${US}build${US}t-live1${US}implement${US}2026-12-07 11:51${US}untitled task${US}${US}${US}step next${US}-" \
  "$(row_of b-1207-no-title)" "rows: no title gives an empty title"
assert_eq "" "$(row_of b-1207-no-taskmd)" "rows: folder without task.md gives no row"
assert_eq "21" "$(printf '%s\n' "$ROWS" | wc -l | tr -d ' ')" "rows: 25 folders - 1 without task.md - 3 hidden done = 21 rows"
# Old done builds that wait for landing stay; old landed, never-landing done builds and old research drop.
OLD_DIR="$(mktemp -d)"
old_task() {   # <id> <phase> <type> <Now>: Updated 10 days before the cutoff
  mkdir -p "$OLD_DIR/$1"
  printf '# %s T\n\nStatus: %s | Now: %s | Updated: 2026-11-27 12:00\nType: %s | Lead: t-x\n' "$1" "$2" "$4" "$3" > "$OLD_DIR/$1/task.md"
}
old_task old-build    done   build    "committed abc"
old_task old-stopped  done   build    "stopped by him"
old_task old-never    done   build    "declined, never launched"
old_task old-research done   research "report ready"
old_task old-landed   landed build    "landed on main"
old_task old-launch   launching build  "setting up"
OLD_ROWS="$(task_rows "$CUTOFF" "$OLD_DIR"/*/task.md | cut -d "$US" -f1 | paste -sd' ' -)"
assert_eq "old-build old-launch" "$OLD_ROWS" "rows: old done build kept; old landed, stopped, never launched and research dropped"
rm -rf "$OLD_DIR"
assert_eq "" "$(task_rows "$CUTOFF" "$BOARD_FIX/none-*/task.md")" "rows: unmatched glob gives no rows"
assert_eq "" "$(task_rows "$CUTOFF")" "rows: no files gives no rows"
# a read of a row keeps empty fields in place (tab would collapse them)
IFS="$US" read -r r_id r_title r_type r_lead r_phase r_upd r_now r_q r_rec r_next r_blocked <<< "$(row_of b-1207-bad-nopipe)"
assert_eq "b-1207-bad-nopipe|implement||" "$r_id|$r_phase|$r_upd|$r_now" "rows: read keeps empty fields in place"
# empty task.md still gets a row; a relative path and a folder named a=b work
EMPTY_DIR="$(mktemp -d)"
mkdir "$EMPTY_DIR/t-empty" "$EMPTY_DIR/a=b"
: > "$EMPTY_DIR/t-empty/task.md"
printf '# a=b Eq title\n\nStatus: plan | Updated: 2026-12-07 10:00\n' > "$EMPTY_DIR/a=b/task.md"
assert_eq "t-empty${US}${US}${US}${US}${US}${US}${US}${US}${US}${US}" "$(task_rows "$CUTOFF" "$EMPTY_DIR/t-empty/task.md")" "rows: empty task.md prints an empty row"
assert_eq "a=b${US}Eq title${US}${US}${US}plan${US}2026-12-07 10:00${US}${US}${US}${US}${US}" "$(cd "$EMPTY_DIR" && task_rows "$CUTOFF" a=b/task.md)" "rows: relative path under a=b is not an awk assignment"
printf '# Blk\n\nStatus: paused | Now: waiting | Next: answer it | Blocked on: his decision | Updated: 2026-12-07 10:00\n' > "$EMPTY_DIR/a=b/task.md"
assert_eq "answer it${US}his decision" "$(cd "$EMPTY_DIR" && task_rows "$CUTOFF" a=b/task.md | cut -d "$US" -f10-11)" "rows: Next and Blocked on come through as the last two fields"
rm -rf "$EMPTY_DIR"
# an unreadable task.md is skipped; awk would abort the whole run on it
LOCK_DIR="$(mktemp -d)"
mkdir "$LOCK_DIR/t-ok" "$LOCK_DIR/t-locked"
printf '# t-ok Ok title\n\nStatus: plan | Updated: 2026-12-07 10:00\n' > "$LOCK_DIR/t-ok/task.md"
printf '# t-locked Locked title\n\nStatus: plan | Updated: 2026-12-07 10:00\n' > "$LOCK_DIR/t-locked/task.md"
chmod 000 "$LOCK_DIR/t-locked/task.md"
LOCK_ROWS="$(task_rows "$CUTOFF" "$LOCK_DIR"/*/task.md 2>/dev/null)"
chmod 644 "$LOCK_DIR/t-locked/task.md"
assert_eq "t-ok${US}Ok title${US}${US}${US}plan${US}2026-12-07 10:00${US}${US}${US}${US}${US}" "$LOCK_ROWS" "rows: unreadable task.md is skipped, readable task keeps its row"
rm -rf "$LOCK_DIR"

echo
echo "test-handoff-gate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
