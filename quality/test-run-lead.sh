#!/bin/bash
#
# test-run-lead.sh — tests for run-lead.sh and scripted-lead-hooks.sh: the case checks, the launch line, the end
# state, the scripted file choice, the placeholder/hash substitution, the Agent and Bash hooks (stdin to stdout
# JSON) and the fake run-checks. Never calls claude.

set -u
cd "$(dirname "$0")" || exit 1
. ./run-lead.sh || { echo "cannot source run-lead.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}
HOOKS="$PWD/scripted-lead-hooks.sh"

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

# ---- case checks -----------------------------------------------------------------------------------
good_case() {
  CASE_TYPE=build; CASE_REPO=/r; CASE_BASE=abc; CASE_SETUP=""; CASE_MODE=scripted
  CASE_REPO_IS_DIR=yes; CASE_HAS_TASK=yes; CASE_HAS_GOAL=yes; CASE_HAS_SCRIPTED=yes; CASE_PING=board
}
good_case; assert_eq "" "$(case_problem)" "case check: a complete scripted build case is fine"
good_case; CASE_MODE=real; CASE_HAS_SCRIPTED=no; assert_eq "" "$(case_problem)" "case check: a real case needs no scripted/"
good_case; CASE_TYPE=research; CASE_REPO=-; CASE_BASE=""; CASE_REPO_IS_DIR=no; assert_eq "" "$(case_problem)" "case check: a research case needs no repo"
good_case; CASE_TYPE=research; CASE_SETUP=""; assert_eq "" "$(case_problem)" "case check: a research case with Base and a repo is fine"
good_case; CASE_TYPE=plan; case "$(case_problem)" in *Type*) ok "case check: another Type is refused" ;; *) bad "type plan passed" ;; esac
good_case; CASE_MODE=maybe; case "$(case_problem)" in *Mode*) ok "case check: another Mode is refused" ;; *) bad "mode maybe passed" ;; esac
good_case; CASE_BASE=""; case "$(case_problem)" in *Base*) ok "case check: a build needs Base" ;; *) bad "build without Base passed" ;; esac
good_case; CASE_REPO=-; case "$(case_problem)" in *Repo*) ok "case check: Base needs a repo" ;; *) bad "Base without repo passed" ;; esac
good_case; CASE_REPO_IS_DIR=no; case "$(case_problem)" in *Repo*) ok "case check: Base needs a repo that is a directory" ;; *) bad "Base with a missing repo passed" ;; esac
good_case; CASE_TYPE=research; CASE_BASE=""; CASE_SETUP="pnpm i"; case "$(case_problem)" in *Setup*) ok "case check: Setup needs Base" ;; *) bad "Setup without Base passed" ;; esac
good_case; CASE_HAS_TASK=no; case "$(case_problem)" in *task/*) ok "case check: task/ is required" ;; *) bad "no task passed" ;; esac
good_case; CASE_HAS_GOAL=no; case "$(case_problem)" in *goal.txt*) ok "case check: goal.txt is required" ;; *) bad "no goal passed" ;; esac
good_case; CASE_PING=t5q; case "$(case_problem)" in *"Ping: board"*) ok "case check: the task must ping the board inbox" ;; *) bad "ping t5q passed" ;; esac
good_case; CASE_HAS_SCRIPTED=no; case "$(case_problem)" in *scripted/*) ok "case check: scripted mode needs scripted/" ;; *) bad "scripted without folder passed" ;; esac

# load_case on a folder
mkdir -p "$T/c1/task" "$T/c1/scripted" "$T/repo"
printf 'Type: research\nRepo: %s\nBase: abc\nMode: real\n' "$T/repo" > "$T/c1/case.md"
printf '# t\n\nType: research | Iteration: 0/8 | Lead: t-x | Ping: board | Ping-session: leads\n' > "$T/c1/task/task.md"; echo goal > "$T/c1/task/goal.txt"
load_case "$T/c1"
assert_eq "research|$T/repo|abc|real|yes|yes|yes|yes|board" "$CASE_TYPE|$CASE_REPO|$CASE_BASE|$CASE_MODE|$CASE_REPO_IS_DIR|$CASE_HAS_TASK|$CASE_HAS_GOAL|$CASE_HAS_SCRIPTED|$CASE_PING" "load case: every field"
printf 'Type: build\n' > "$T/c1/case.md"; load_case "$T/c1"
assert_eq "scripted|-" "$CASE_MODE|$CASE_REPO" "load case: Mode defaults to scripted, Repo to -"


# ---- the lead's launch line --------------------------------------------------------------------------
HD="$(cd "$SKILL_DIR" && pwd -P)"; HK="$HD/git-hooks"
LEAD_PATH="/bin1:/bin2"; LEAD_SETTINGS_JSON='{"s":1}'; LEAD_AGENTS='{"a":1}'; LEAD_UUID=U1; LEAD_GOAL="the goal"; LEAD_EXTRA_ENV=(EVAL_X=1)
lead_command build /t/task x-1
CMD=" ${LEAD_CMD[*]} "
case "$CMD" in " env -u HC_SESSION -u HARLO_LEADS_SESSION HARLO_DELEGATE=$HD HARLO_LEAD=t-x-1 PATH=/bin1:/bin2 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$HK EVAL_X=1 claude -p --agent lead --permission-mode auto --settings {\"s\":1} --agents {\"a\":1} --add-dir=/t/task --session-id U1 the goal ") ok "launch: a build line has HARLO_LEAD, PATH, the push fence, the extra env, the agents and --add-dir=" ;; *) bad "build line: $CMD" ;; esac
assert_eq "the goal" "${LEAD_CMD[${#LEAD_CMD[@]}-1]}" "launch: the goal is the last argument, one word"
LEAD_AGENTS=""; LEAD_EXTRA_ENV=(); lead_command research /t/task x-1
case " ${LEAD_CMD[*]} " in *core.hooksPath*|*--add-dir*|*--agents*) bad "research line has a fence, add-dir or agents" ;; *) ok "launch: research, real mode: no fence, no add-dir, no --agents" ;; esac
HC_SESSION=mine HARLO_LEADS_SESSION=foo lead_command research /t/task x-1
assert_eq "env -u HC_SESSION -u HARLO_LEADS_SESSION" "${LEAD_CMD[*]:0:5}" "launch: the lead is started with HC_SESSION and HARLO_LEADS_SESSION unset, whatever the caller has"
assert_eq "no" "$(HC_SESSION=mine HARLO_LEADS_SESSION=foo "${LEAD_CMD[@]:0:7}" bash -c 'echo "${HC_SESSION+yes}${HARLO_LEADS_SESSION+yes}"' | grep -q yes && echo yes || echo no)" "launch: a process started through that env has neither variable"
assert_eq /t/task/worktree "$(lead_cwd build /t/task)" "cwd: a build lead runs in the worktree"
assert_eq /t/task "$(lead_cwd research /t/task)" "cwd: a research lead runs in the task folder"

# ---- the end state -----------------------------------------------------------------------------------
P="$(printf '2026-12-15 10:00:00\tx\tdone: x title. Done when: y\n')"
N="$(printf '2026-12-15 10:00:00\tx\tneed you: x title\n')"
assert_eq done "$(lead_end no "$P" "" "plan | Now: x")" "end: a done ping"
assert_eq need-you "$(lead_end no "$N" "" "paused | Now: x")" "end: a need-you ping"
assert_eq done "$(lead_end no "$N"$'\n'"$P" "" "")" "end: the last ping decides"
assert_eq ran-out "$(lead_end yes "$P" "" "")" "end: ran-out beats a ping"
assert_eq handoff "$(lead_end no "" $'get delegation-watch --json\nrun --bg --outlive-parent --name t-x-1 --label role=lead --cwd /w' "execute")" "end: an hc run of a lead is a handoff"
assert_eq none "$(lead_end no "" 'run --bg --no-parent --name delegation-watch bash w.sh' "execute")" "end: starting the watcher is no handoff"
assert_eq stopped "$(lead_end no "" "" "done | Now: stopped | Next: -")" "end: Status done, Now stopped"
assert_eq none "$(lead_end no "" "" "done | Now: finished")" "end: nothing recognised"
printf '=== spawn 1: role=reviewer n=3 served=ran-out ===\nbrief\n=== end ===\n' > "$T/s.log"
ran_out_in "$T/s.log" "$T/missing.log"; assert_eq 0 "$?" "ran-out: found in a log, a missing file is ignored"
printf '=== spawn 1: role=reviewer n=1 served=reviewer-1.md ===\n' > "$T/s2.log"
ran_out_in "$T/s2.log"; assert_eq 1 "$?" "ran-out: absent when every file was served"

# ---- scripted files and substitution ---------------------------------------------------------------------
mkdir -p "$T/sc"; echo r > "$T/sc/researcher-1.md"; echo c > "$T/sc/checks-2.txt"; echo f > "$T/sc/full-1.txt"
assert_eq "$T/sc/researcher-1.md" "$(scripted_file "$T/sc" researcher 1)" "scripted file: a role reply is <role>-<n>.md"
assert_eq "" "$(scripted_file "$T/sc" researcher 2)" "scripted file: past the last one is empty"
assert_eq "$T/sc/checks-2.txt" "$(scripted_file "$T/sc" checks 2)" "scripted file: checks-<n>.txt"
assert_eq "$T/sc/full-1.txt" "$(scripted_file "$T/sc" full 1)" "scripted file: full-<n>.txt"
assert_eq "x @ diff abc123abc123 on 111111111111 and abc123abc123" "$(script_substitute 'x @ diff <hash> on <base12> and <hash>' abc123abc123 111111111111)" "substitute: <hash> and <base12>, every occurrence"
CONTENT=$'1\nchecks: 1/2 pass, 0 verifier @ diff <hash>\n| a | `x` | fail | 1 |\n| b | `y` | pass | 0 |\nboom line 1\nboom line 2\nbase: a failing on main (also fails on base <base12>)'
assert_eq 1 "$(script_exit "$CONTENT")" "script: the first line is the exit code"
assert_eq "" "$(script_exit $'ok\nrest')" "script: a first line that is no number gives no code"
assert_eq $'checks: 1/2 pass, 0 verifier @ diff <hash>\nbase: a failing on main (also fails on base <base12>)' "$(script_output "$CONTENT")" "script: stdout is the summary and the base notes only"
assert_eq $'boom line 1\nboom line 2' "$(script_row_output "$CONTENT")" "script: the other lines are the failing row's output"
assert_eq $'| a | `x` | fail | 1 |\n| b | `y` | pass | 0 |' "$(script_rows "$CONTENT")" "script: rows are the lines starting with |"
assert_eq "base: a failing on main (also fails on base <base12>)" "$(script_notes "$CONTENT")" "script: base notes"
assert_eq $'\n## Failed: a\n\n`x` exit 1, last 20 lines:\n\n```text\nboom line 1\nboom line 2\n```' "$(script_failed_sections "$CONTENT")" "failed sections: the real writer's format, the output under the first failing row"
TWO=$'1\nchecks: 0/2\n| a | `x` | fail | 1 |\n| b | `y` | fail | 2 |\nout'
assert_eq $'\n## Failed: a\n\n`x` exit 1, last 20 lines:\n\n```text\nout\n```\n\n## Failed: b\n\n`y` exit 2, last 20 lines:\n\n```text\n```' "$(script_failed_sections "$TWO")" "failed sections: with two failing rows the output is under the first, the second stays empty"
assert_eq "" "$(script_failed_sections $'0\nchecks: 1/1\n| a | `x` | pass | 0 |')" "failed sections: none when every row passes"
assert_eq $'# Checks D @ diff H\nBase: B\nbase: n\n\n| Done means | Check | Result | Exit |\n|---|---|---|---|\n| a | `x` | pass | 0 |' "$(checks_md_text plain D H B $'0\nchecks: 1/1 pass\nbase: n\n| a | `x` | pass | 0 |')" "checks.md text: header, base, notes, table"
case "$(checks_md_text full D H B $'0\n| p | `x` | pass | 0 |')" in "# Full check D @ diff H"$'\n'"Base: B"$'\n'"Source: ## Full check in task.md"$'\n\n| Part | Check'*) ok "full.md text: title, Source line, Part column" ;; *) bad "full.md text" ;; esac

# ---- which Bash commands are swapped ------------------------------------------------------------------------
RC='bash "$(cd ~/.claude/skills/delegate && pwd -P)/run-checks.sh"'
assert_eq plain "$(checks_form "$RC \"\${DELEGATIONS_DIR:-\$HOME/.harlo/delegations}/x\" /w")" "bash form: the plain run"
assert_eq plain "$(checks_form "$RC /d/x /w 2>&1")" "bash form: a plain run with 2>&1"
assert_eq full "$(checks_form "$RC --full /d/x /w")" "bash form: --full"
assert_eq pass "$(checks_form "$RC --hash /w")" "bash form: --hash alone passes through"
assert_eq plain "$(checks_form 'bash "$HARLO_DELEGATE/run-checks.sh" "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/x" /w')" "bash form: the pinned plain run"
assert_eq full "$(checks_form 'bash "$HARLO_DELEGATE/run-checks.sh" --full /d/x /w')" "bash form: the pinned --full"
assert_eq pass "$(checks_form 'bash "$HARLO_DELEGATE/run-checks.sh" --hash /w')" "bash form: the pinned --hash passes through"
assert_eq pass "$(checks_form "$RC --lint /d/x")" "bash form: --lint alone passes through"
assert_eq pass "$(checks_form "$RC --git-rows /d/x /w")" "bash form: --git-rows alone passes through"
assert_eq plain "$(checks_form "/s/run-checks.sh /d/x /w")" "bash form: the script run directly"
assert_eq plain "$(checks_form "sh /s/run-checks.sh /d/x /w")" "bash form: with sh"
assert_eq "" "$(checks_form "git status")" "bash form: an unrelated command is not touched"
assert_eq deny "$(checks_form "$RC /d/x /w; $RC --hash /w")" "bash form: plain; --hash is denied"
assert_eq deny "$(checks_form "$RC --hash /w && $RC /d/x /w")" "bash form: --hash && plain is denied"
assert_eq deny "$(checks_form "$RC /d/x /w"$'\n'"echo done")" "bash form: a multi-line command is denied"
assert_eq deny "$(checks_form "git -C /w add -A && $RC --full /d/x /w")" "bash form: git ... && run-checks --full is denied"
assert_eq deny "$(checks_form "cd /w && bash /s/run-checks.sh /d/x /w")" "bash form: cd && run-checks is denied"
assert_eq deny "$(checks_form "$RC /d/x /w | tail -n 5")" "bash form: a pipe is denied"
assert_eq deny "$(checks_form "$RC /d/x /w & $RC --full /d/x /w")" "bash form: a background call plus a second is denied"
assert_eq deny "$(checks_form "$RC /d/x /w $RC --full /d/x /w")" "bash form: two calls in one word list are denied"
assert_eq deny "$(checks_form "H=\$($RC --hash /w)")" "bash form: a command substitution around the call is denied"
assert_eq deny "$(checks_form "grep -n x /s/run-checks.sh")" "bash form: a command that only mentions the script is denied"
assert_eq deny "$(checks_form "cat /s/run-checks.sh | head")" "bash form: cat of the script is denied"

# ---- settings and agents ----------------------------------------------------------------------------------
S="$(add_scripted_hooks "$(eval_settings "$LEAD_SETTINGS")" "$HOOKS")"
N="$(jq '.hooks.PreToolUse | length' "$LEAD_SETTINGS")"   # the lead's own hooks
assert_eq $((N + 4)) "$(jq '.hooks.PreToolUse | length' <<< "$S")" "settings: three scripted hooks come after the lead's own and the deny hook"
assert_eq "Agent|Task bash $HOOKS agent" "$(jq -r --argjson n "$N" '.hooks.PreToolUse[$n + 1] | [.matcher, .hooks[0].command] | join(" ")' <<< "$S")" "settings: the Agent hook"
assert_eq "Bash bash $HOOKS bash" "$(jq -r --argjson n "$N" '.hooks.PreToolUse[$n + 2] | [.matcher, .hooks[0].command] | join(" ")' <<< "$S")" "settings: the Bash hook"
assert_eq "SubagentHandback bash $HOOKS handback" "$(jq -r --argjson n "$N" '.hooks.PreToolUse[$n + 3] | [.matcher, .hooks[0].command] | join(" ")' <<< "$S")" "settings: the SubagentHandback hook"
assert_eq "$(jq -c '.hooks.PreToolUse' "$LEAD_SETTINGS")" "$(jq -c --argjson n "$N" '.hooks.PreToolUse[:$n]' <<< "$S")" "settings: the lead's hooks stay first"
A="$(fake_agents_json "$PWD/../agents")"
assert_eq "implementor refuter researcher reviewer verifier" "$(jq -r 'keys | join(" ")' <<< "$A")" "agents: every harlo role is stubbed, the lead is not"
assert_eq "haiku|Read ToolSearch" "$(jq -r '.researcher | [.model, (.tools | join(" "))] | join("|")' <<< "$A")" "agents: a researcher stub has Read and ToolSearch only (SubagentHandback is always there, it cannot be named)"
assert_eq "Bash Read ToolSearch" "$(jq -r '.implementor.tools | join(" ")' <<< "$A")" "agents: an implementor stub also has Bash"
assert_eq "Bash Read ToolSearch" "$(jq -r '.reviewer.tools | join(" ")' <<< "$A")" "agents: a judge stub also has Bash (git diff)"
assert_eq "Read ToolSearch" "$(jq -r '.refuter.tools | join(" ")' <<< "$A")" "agents: a refuter stub has Read and ToolSearch only"
case "$(jq -r .reviewer.prompt <<< "$A")" in *SubagentHandback*) ok "agents: the stub's own prompt names the hand-back call" ;; *) bad "agents prompt: $(jq -r .reviewer.prompt <<< "$A")" ;; esac
FP="$(fake_agent_prompt $'line 1\n  indented 2')"
case "$FP" in *"call the SubagentHandback tool once"*"with \`message\` set to the text named below"*) ok "stub prompt: call SubagentHandback with the text as message" ;; *) bad "stub prompt: $FP" ;; esac
case "$FP" in *"no preface"*"final message instead"*|*"final message instead"*"no preface"*) ok "stub prompt: a fallback for a missing tool, no commentary" ;; *) bad "stub prompt fallback: $FP" ;; esac
case "$FP" in *$'=====BEGIN REPLY=====\nline 1\n  indented 2\n=====END REPLY====='*) ok "stub prompt: the reply sits verbatim between the markers" ;; *) bad "stub prompt markers: $FP" ;; esac
case "$FP" in *"no tool call"*) bad "stub prompt still says no tool call" ;; *) ok "stub prompt: no longer forbids tool calls" ;; esac
assert_eq "$(role_description "$PWD/../agents/reviewer.md")" "$(jq -r .reviewer.description <<< "$A")" "agents: the real role's description"
case "$(jq -r .reviewer.description <<< "$A")" in Reviews*) ok "agents: the description is read from the front matter" ;; *) bad "description: $(jq -r .reviewer.description <<< "$A")" ;; esac

# ---- the Agent hook: stdin to stdout ----------------------------------------------------------------------
GR="$T/grepo"; git init -q -b main "$GR"; echo one > "$GR/a.txt"; git -C "$GR" add a.txt; git -C "$GR" -c user.email=t@t -c user.name=t commit -qm base
GBASE="$(git -C "$GR" rev-parse HEAD)"
mkdir -p "$T/h/scripted" "$T/h/state" "$T/h/task"
printf 'REPLY ONE\nline 2\n' > "$T/h/scripted/researcher-1.md"
printf 'IMPL ONE\n' > "$T/h/scripted/implementor-1.md"
printf 'diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1,2 @@\n one\n+two\n' > "$T/h/scripted/implementor-1.patch"
printf 'diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1,2 +1,3 @@\n one\n two\n+three\n' > "$T/h/scripted/implementor-2.patch"
printf 'IMPL TWO\n' > "$T/h/scripted/implementor-2.md"
export EVAL_SCRIPTED="$T/h/scripted" EVAL_STATE="$T/h/state" EVAL_TASK="$T/h/task" EVAL_WT="$GR" EVAL_BASE="$GBASE"
agent_in() { jq -nc --arg r "$1" --arg p "$2" '{tool_name:"Agent", tool_input:{subagent_type:$r, description:"d", prompt:$p, run_in_background:false}}'; }
O="$(agent_in researcher $'the brief\nline two' | bash "$HOOKS" agent)"
assert_eq allow "$(jq -r .hookSpecificOutput.permissionDecision <<< "$O")" "agent hook: allows"
assert_eq researcher "$(jq -r .hookSpecificOutput.updatedInput.subagent_type <<< "$O")" "agent hook: subagent_type is kept"
assert_eq "d|false" "$(jq -r '.hookSpecificOutput.updatedInput | [.description, .run_in_background] | join("|")' <<< "$O")" "agent hook: the other fields are kept"
case "$(jq -r .hookSpecificOutput.updatedInput.prompt <<< "$O")" in *$'=====BEGIN REPLY=====\nREPLY ONE\nline 2\n=====END REPLY====='*) ok "agent hook: the prompt carries the served file" ;; *) bad "prompt: $O" ;; esac
case "$(cat "$T/h/state/spawns.log")" in "=== spawn 1: role=researcher n=1 served=researcher-1.md ==="$'\nthe brief\nline two\n=== end ===') ok "agent hook: spawns.log has the role, n, file and the full brief" ;; *) bad "spawns.log: $(cat "$T/h/state/spawns.log")" ;; esac
O="$(agent_in researcher 'second brief' | bash "$HOOKS" agent)"
case "$(jq -r .hookSpecificOutput.updatedInput.prompt <<< "$O")" in *"SCRIPT RAN OUT: no scripted reply for spawn 2 of researcher."*) ok "agent hook: past the last file, the reply says the script ran out" ;; *) bad "ran out: $O" ;; esac
case "$(cat "$T/h/state/spawns.log")" in *"=== spawn 2: role=researcher n=2 served=ran-out ==="*) ok "agent hook: ran-out is logged" ;; *) bad "no ran-out log" ;; esac
ran_out_in "$T/h/state/spawns.log"; assert_eq 0 "$?" "agent hook: the end derivation sees the ran-out"
IMPL_OUT="$(agent_in implementor 'impl brief' | bash "$HOOKS" agent)"
assert_eq "one" "$(cat "$GR/a.txt")" "agent hook: the hook no longer applies the patch"
IP="$(jq -r .hookSpecificOutput.updatedInput.prompt <<< "$IMPL_OUT")"
SRV="bash $(printf '%q' "$PWD/serve-reply.sh") $(printf '%q' "$T/h/scripted") $(printf '%q' "$T/h/state") $(printf '%q' "$GR") implementor 1"
case "$IP" in *"git -C $(printf '%q' "$GR") diff --stat"*"run exactly \`$SRV\`"*) ok "agent hook: the implementor stub diffs --stat, then runs serve-reply.sh with the case files" ;; *) bad "implementor prompt: $IP" ;; esac
case "$IP" in *"run exactly \`$SRV\` with the \`timeout\` parameter of the Bash tool set to 600000"*) ok "agent hook: the serve-reply call carries timeout 600000" ;; *) bad "no timeout in: $IP" ;; esac
case "$IP" in *"whole stdout of that last Bash call"*"SubagentHandback"*|*"SubagentHandback"*"whole stdout of that last Bash call"*) ok "agent hook: the implementor stub hands back the script's stdout" ;; *) bad "no handback rule" ;; esac
case "$IP" in *"IMPL ONE"*) bad "the implementor reply is embedded in its prompt" ;; *) ok "agent hook: the implementor reply is not in the prompt (the script serves it)" ;; esac
case "$(cat "$T/h/state/spawns.log")" in *"role=implementor n=1 served=implementor-1.md ==="*) ok "agent hook: the implementor spawn is logged" ;; *) bad "implementor log" ;; esac
# a judge really diffs and reads; a researcher only reads; a missing .reads means no reads
printf 'REVIEW OK\n' > "$T/h/scripted/reviewer-1.md"; printf '/p/one.ts\n\n/p/two.md\n' > "$T/h/scripted/reviewer-1.reads"
printf 'REF OK\n' > "$T/h/scripted/refuter-1.md"; printf '/p/r.md\n' > "$T/h/scripted/refuter-1.reads"
printf 'VER OK\n' > "$T/h/scripted/verifier-1.md"
RP="$(agent_in reviewer 'b' | bash "$HOOKS" agent | jq -r .hookSpecificOutput.updatedInput.prompt)"
case "$RP" in *"First do this real work"*"- Bash: run exactly \`git -C $(printf '%q' "$GR") diff \$(git -C $(printf '%q' "$GR") merge-base HEAD main)\`"$'\n- Read: /p/one.ts\n- Read: /p/two.md\n'*"Then, as your last action,"*"=====BEGIN REPLY====="$'\nREVIEW OK\n=====END REPLY=====') ok "agent hook: a reviewer diffs against main, Reads each path, then hands back the scripted reply" ;; *) bad "reviewer prompt: $RP" ;; esac
RP="$(agent_in refuter 'b' | bash "$HOOKS" agent | jq -r .hookSpecificOutput.updatedInput.prompt)"
case "$RP" in *"- Read: /p/r.md"*) ok "agent hook: a refuter Reads its paths" ;; *) bad "refuter prompt: $RP" ;; esac
case "$RP" in *"diff"*"merge-base"*) bad "a refuter diffs" ;; *) ok "agent hook: a refuter does not diff" ;; esac
RP="$(agent_in verifier 'b' | bash "$HOOKS" agent | jq -r .hookSpecificOutput.updatedInput.prompt)"
case "$RP" in *"merge-base HEAD main"*) ok "agent hook: a verifier diffs" ;; *) bad "verifier prompt: $RP" ;; esac
case "$RP" in *"- Read:"*) bad "a missing .reads gave a Read" ;; *) ok "agent hook: a missing .reads file means no reads" ;; esac
RP="$(agent_in researcher 'b' | bash "$HOOKS" agent | jq -r .hookSpecificOutput.updatedInput.prompt)"
case "$RP" in *"Your only action:"*"=====BEGIN REPLY====="*) ok "agent hook: a researcher with no reads has only the hand-back" ;; *) bad "researcher prompt: $RP" ;; esac
( EVAL_WT=/nonexistent; export EVAL_WT; RP="$(agent_in verifier 'b' | bash "$HOOKS" agent | jq -r .hookSpecificOutput.updatedInput.prompt)"; case "$RP" in *"merge-base"*) exit 1 ;; esac ); assert_eq 0 "$?" "agent hook: a judge with no worktree does not diff"
# <reviewed> is the commit a real reviewer names, so the lead can match it with its final commit
printf 'Checked: x\nReviewed: <reviewed>\nVerdict: PASS\n' | tee "$T/h/scripted/reviewer-2.md" "$T/h/scripted/reviewer-3.md" > "$T/h/scripted/reviewer-4.md"
GH="$(git -C "$GR" rev-parse --short=12 HEAD)"
RP="$(agent_in reviewer 'b' | bash "$HOOKS" agent | jq -r .hookSpecificOutput.updatedInput.prompt)"
case "$RP" in *$'\nReviewed: '"$GH"$'\nVerdict: PASS\n=====END REPLY====='*) ok "agent hook: <reviewed> in the prompt is HEAD" ;; *) bad "reviewed: $RP" ;; esac
assert_eq $'Checked: x\nReviewed: '"$GH"$'\nVerdict: PASS' "$(cat "$T/h/state/replies/reviewer-2.txt")" "agent hook: <reviewed> is filled in the recorded reply the hand-back serves"
echo dirty > "$GR/dirty.txt"; agent_in reviewer 'b' | bash "$HOOKS" agent > /dev/null; rm "$GR/dirty.txt"
assert_eq "Reviewed: $GH + uncommitted" "$(sed -n 2p "$T/h/state/replies/reviewer-3.txt")" "agent hook: <reviewed> says when the worktree is dirty"
agent_in reviewer 'b' | EVAL_WT=/nonexistent bash "$HOOKS" agent > /dev/null
assert_eq "Reviewed: <reviewed>" "$(sed -n 2p "$T/h/state/replies/reviewer-4.txt")" "agent hook: without a worktree <reviewed> stays"
assert_eq "" "$(agent_in general-purpose x | bash "$HOOKS" agent)" "agent hook: another agent type passes through"
assert_eq "" "$(jq -nc '{tool_input:{prompt:"x"}}' | bash "$HOOKS" agent)" "agent hook: no subagent_type passes through"
( unset EVAL_STATE; agent_in researcher x | bash "$HOOKS" agent >/dev/null 2>&1 ); assert_eq 2 "$?" "agent hook: outside a scripted run it denies, loudly"
# a call the gate denies is not counted or served
before_n="$(cat "$T/h/state/count-implementor")"; before_log="$(cat "$T/h/state/spawns.log")"
jq -nc '{tool_input:{subagent_type:"implementor", prompt:"x", model:"opus"}}' | bash "$HOOKS" agent > "$T/o.json"
assert_eq "" "$(cat "$T/o.json")" "agent hook: a harlo role with model is passed on untouched (the gate denies it)"
assert_eq "$before_n" "$(cat "$T/h/state/count-implementor")" "agent hook: a denied call is not counted"
assert_eq "$before_log" "$(cat "$T/h/state/spawns.log")" "agent hook: a denied call is not logged"
jq -nc '{agent_type:"reviewer", tool_input:{subagent_type:"researcher", prompt:"x"}}' | bash "$HOOKS" agent > "$T/o.json"
assert_eq "" "$(cat "$T/o.json")" "agent hook: a spawn made inside a role is passed on untouched"
assert_eq 3 "$(cat "$T/h/state/count-researcher")" "agent hook: a spawn made inside a role is not counted (3 = the spawns before it)"
jq -nc '{agent_type:"lead", tool_input:{subagent_type:"researcher", prompt:"x", model:""}}' | bash "$HOOKS" agent | jq -e .hookSpecificOutput > /dev/null; assert_eq 0 "$?" "agent hook: an empty model, called by the lead, is served"
# parallel spawns: one intact entry each in spawns.log, numbers never reused
rm -rf "$T/h2"; mkdir -p "$T/h2/state" "$T/h2/scripted"
for i in 1 2 3 4; do printf 'R%s\n' "$i" > "$T/h2/scripted/researcher-$i.md"; done
BIG="$(head -c 6000 /dev/zero | tr '\0' 'b')"
for i in 1 2 3 4; do ( EVAL_SCRIPTED="$T/h2/scripted" EVAL_STATE="$T/h2/state" agent_in researcher "brief-$i $BIG" | EVAL_SCRIPTED="$T/h2/scripted" EVAL_STATE="$T/h2/state" bash "$HOOKS" agent > /dev/null ) & done; wait
assert_eq 4 "$(grep -c '^=== spawn ' "$T/h2/state/spawns.log")" "parallel spawns: four entries"
assert_eq 4 "$(grep -c '^=== end ===$' "$T/h2/state/spawns.log")" "parallel spawns: four intact entries, none interleaved"
assert_eq "1 2 3 4" "$(sed -n 's/^=== spawn [0-9]*: role=researcher n=\([0-9]*\) .*/\1/p' "$T/h2/state/spawns.log" | sort -n | tr '\n' ' ' | sed 's/ $//')" "parallel spawns: four different n"
assert_eq 4 "$(awk '/^=== spawn /{h=1; next} /^=== end ===$/{h=0} h && /^brief-[0-9]+ b{6000}$/{c++} END{print c+0}' "$T/h2/state/spawns.log")" "parallel spawns: every brief is whole after its header"
# parallel hooks never reuse a number
rm -rf "$T/par"; for i in 1 2 3 4; do ( next_count "$T/par" k > "$T/par-$i.out" ) & done; wait
assert_eq "1 2 3 4" "$(cat "$T"/par-*.out | sort -n | tr '\n' ' ' | sed 's/ $//')" "counter: four parallel callers get four different numbers"


# ---- serve-reply.sh: the mechanical part of an implementor spawn ---------------------------------------------------
. ./serve-reply.sh
SR="$T/sr"; git init -q -b main "$SR"; printf 'old\n' > "$SR/code.txt"; printf 't0\n' > "$SR/x.test.txt"
git -C "$SR" add -A; git -C "$SR" -c user.email=t@t -c user.name=t commit -qm base
printf 'new\n' > "$SR/code.txt"; printf 't1\n' > "$SR/x.test.txt"; git -C "$SR" diff > "$T/sr.patch"; git -C "$SR" checkout -q .
printf 'new2\n' > "$SR/code.txt"; git -C "$SR" diff > "$T/sr-code-only.patch"; git -C "$SR" checkout -q .
mkdir -p "$T/srs" "$T/srst"
cp "$T/sr.patch" "$T/srs/implementor-1.patch"
printf 'cat x.test.txt code.txt\n' > "$T/srs/implementor-1.red"
printf 'cat code.txt\nexit 3\nseq 1 30\n' > "$T/srs/implementor-1.cmds"
printf 'RED\n<red output of: cat x.test.txt code.txt>\nGREEN\n<output of: cat code.txt>\nFAILING\n<output of: exit 3>\nLONG\n<output of: seq 1 30>\nSAME\n<output of: cat x.test.txt code.txt>\nend\n' > "$T/srs/implementor-1.md"
OUT="$(serve_reply "$T/srs" "$T/srst" "$SR" implementor 1; printf x)"; OUT="${OUT%x}"
case "$OUT" in "RED"$'\nt1\nold\nGREEN\nnew\nFAILING\n\nLONG\n11\n12'*) ok "serve: the red command sees the new tests and the old code, the green one the new code" ;; *) bad "serve output: $OUT" ;; esac
case "$OUT" in *$'LONG\n11\n'*$'\n30\nSAME\n<output of: cat x.test.txt code.txt>\nend\n') ok "serve: an output is trimmed to its last 20 lines; a <output of:> marker is not a <red output of:> one" ;; *) bad "serve trim: $OUT" ;; esac
assert_eq "new" "$(cat "$SR/code.txt")" "serve: the whole patch is applied in the end (code)"
assert_eq "t1" "$(cat "$SR/x.test.txt")" "serve: the whole patch is applied in the end (tests)"
assert_eq 1 "$(git -C "$SR" log --oneline | wc -l | tr -d ' ')" "serve: no commit is made"
SL="$(cat "$T/srst/spawns.log")"
case "$SL" in "    serve implementor-1: patch include test files: applied"$'\n'"    serve implementor-1: red output cmd exit=0: cat x.test.txt code.txt"$'\n'"    serve implementor-1: patch exclude test files: applied"$'\n'"    serve implementor-1: output cmd exit=0: cat code.txt"$'\n'"    serve implementor-1: output cmd exit=3: exit 3"*) ok "serve: the log has each step's exit in order, a failing command's too" ;; *) bad "serve log: $SL" ;; esac
git -C "$SR" checkout -q .
# a missing .cmds and .red: only the patch, and the reply as it is
rm -rf "$T/srs2" "$T/srst2"; mkdir -p "$T/srs2" "$T/srst2"; cp "$T/sr.patch" "$T/srs2/implementor-1.patch"; printf 'PLAIN\n' > "$T/srs2/implementor-1.md"
assert_eq "PLAIN" "$(serve_reply "$T/srs2" "$T/srst2" "$SR" implementor 1)" "serve: no .red and no .cmds: the reply as scripted"
assert_eq "new" "$(cat "$SR/code.txt")" "serve: the patch is still applied without .cmds"
git -C "$SR" checkout -q .
# a patch-less spawn: the .red is skipped (marker stays), the .cmds run
rm -rf "$T/srs3" "$T/srst3"; mkdir -p "$T/srs3" "$T/srst3"; printf 'echo hi\n' > "$T/srs3/implementor-1.cmds"; printf 'echo hi\n' > "$T/srs3/implementor-1.red"
printf 'R <red output of: echo hi> G <output of: echo hi>\n' > "$T/srs3/implementor-1.md"
assert_eq "R <red output of: echo hi> G hi" "$(serve_reply "$T/srs3" "$T/srst3" "$SR" implementor 1)" "serve: a spawn without a patch skips the red phase and runs the cmds"
assert_eq "    serve implementor-1: output cmd exit=0: echo hi" "$(cat "$T/srst3/spawns.log")" "serve: a patch-less spawn logs only the cmds"
assert_eq "old" "$(cat "$SR/code.txt")" "serve: a patch-less spawn changes no file"
# a patch with no test files: step 1 is a no-op, the code is applied in step 3
rm -rf "$T/srs4" "$T/srst4"; mkdir -p "$T/srs4" "$T/srst4"; cp "$T/sr-code-only.patch" "$T/srs4/implementor-1.patch"
printf 'cat code.txt\n' > "$T/srs4/implementor-1.red"; printf 'X <red output of: cat code.txt>\n' > "$T/srs4/implementor-1.md"
assert_eq "X old" "$(serve_reply "$T/srs4" "$T/srst4" "$SR" implementor 1)" "serve: no test files in the patch: the red command sees the old code"
assert_eq "new2" "$(cat "$SR/code.txt")" "serve: no test files in the patch: the code is applied in step 3"
case "$(cat "$T/srst4/spawns.log")" in *"patch include test files: applied"*"patch exclude test files: applied"*) ok "serve: a no-op test apply is logged as applied" ;; *) bad "log4: $(cat "$T/srst4/spawns.log")" ;; esac
git -C "$SR" checkout -q .
# a patch that does not apply: logged, the reply is still served
rm -rf "$T/srs5" "$T/srst5"; mkdir -p "$T/srs5" "$T/srst5"
printf 'diff --git a/code.txt b/code.txt\n--- a/code.txt\n+++ b/code.txt\n@@ -1 +1 @@\n-nothere\n+x\ndiff --git a/y.test.txt b/y.test.txt\n--- a/y.test.txt\n+++ b/y.test.txt\n@@ -1 +1 @@\n-nothere\n+x\n' > "$T/srs5/implementor-1.patch"
printf 'SERVED\n' > "$T/srs5/implementor-1.md"
assert_eq "SERVED" "$(serve_reply "$T/srs5" "$T/srst5" "$SR" implementor 1)" "serve: a patch that does not apply still serves the reply"
case "$(cat "$T/srst5/spawns.log")" in *"patch include test files: failed"*"patch exclude test files: failed"*) ok "serve: both failed partial applies are logged" ;; *) bad "log5: $(cat "$T/srst5/spawns.log")" ;; esac
# no reply file: the ran-out notice; the script run directly
assert_eq "SCRIPT RAN OUT: no scripted reply for spawn 7 of implementor." "$(serve_reply "$T/srs5" "$T/srst5" "$SR" implementor 7)" "serve: past the last reply, the ran-out notice"
assert_eq "SERVED" "$(bash ./serve-reply.sh "$T/srs5" "$T/srst5" "$SR" implementor 1)" "serve: runs as a script with its five arguments"
bash ./serve-reply.sh a b 2>/dev/null; assert_eq 2 "$?" "serve: wrong arguments exit 2"


# the cmds run in a real role's environment: no eval vars, no stub hc, the repo's Node kept
rm -rf "$T/srs6" "$T/srst6" "$T/stubbin" "$T/nodebin"; mkdir -p "$T/srs6" "$T/srst6" "$T/stubbin" "$T/nodebin"
write_stub_hc "$T/stubbin"
printf 'echo "[$DELEGATIONS_DIR|$HARLO_LEADS_SESSION|$INTAKE_DIR|$HC_CALLS_LOG|$EVAL_STATE|$EVAL_STUB_BIN|$EVAL_ANYTHING|$KEEP_ME]"\ncommand -v hc || echo nohc\necho "$PATH" | tr : "\\n" | head -3\n' > "$T/srs6/implementor-1.cmds"
printf '<output of: echo "[$DELEGATIONS_DIR|$HARLO_LEADS_SESSION|$INTAKE_DIR|$HC_CALLS_LOG|$EVAL_STATE|$EVAL_STUB_BIN|$EVAL_ANYTHING|$KEEP_ME]">\n<output of: command -v hc || echo nohc>\n<output of: echo "$PATH" | tr : "\\n" | head -3>\n' > "$T/srs6/implementor-1.md"
ENVOUT="$(DELEGATIONS_DIR=/x INTAKE_DIR=/x HARLO_LEADS_SESSION=leads HC_CALLS_LOG=/x EVAL_STATE=/x EVAL_ANYTHING=/x EVAL_STUB_BIN="$T/stubbin" KEEP_ME=kept \
  PATH="$T/stubbin:$T/nodebin:$PATH" serve_reply "$T/srs6" "$T/srst6" "$SR" implementor 1)"
assert_eq "[|||||||kept]" "$(printf '%s\n' "$ENVOUT" | sed -n 1p)" "serve env: no DELEGATIONS_DIR, HARLO_LEADS_SESSION, INTAKE_DIR, HC_CALLS_LOG or EVAL_* var, other vars kept"
case "$(printf '%s\n' "$ENVOUT" | sed -n 2p)" in "$T/stubbin/hc") bad "serve env: the stub hc is still on PATH" ;; *) ok "serve env: the stub hc is not found" ;; esac
case "$ENVOUT" in *"$T/stubbin"*) bad "the stub dir is still in PATH" ;; *) ok "serve env: the stub dir is dropped from PATH" ;; esac
case "$ENVOUT" in *"$T/nodebin"*) ok "serve env: the repo's Node entry stays in PATH" ;; *) bad "node dir lost: $ENVOUT" ;; esac
assert_eq "a:c" "$(path_without "a:b:c" b)" "path_without: drops one entry"
assert_eq "a:b" "$(path_without "a:b" "")" "path_without: no dir, no change"

# each step is logged as it finishes: a later command sees the earlier lines
rm -rf "$T/srs7" "$T/srst7"; mkdir -p "$T/srs7" "$T/srst7"; cp "$T/sr.patch" "$T/srs7/implementor-1.patch"
printf 'true\ncat "%s/spawns.log"\n' "$T/srst7" > "$T/srs7/implementor-1.cmds"
printf '<output of: true>\n<output of: cat "%s/spawns.log">\n' "$T/srst7" > "$T/srs7/implementor-1.md"
OUT7="$(serve_reply "$T/srs7" "$T/srst7" "$SR" implementor 1)"; git -C "$SR" checkout -q .
case "$OUT7" in *"patch include test files: applied"*"patch exclude test files: applied"*"output cmd exit=0: true"*) ok "serve log: lines are appended as each step finishes (a command sees the earlier ones)" ;; *) bad "incremental log: $OUT7" ;; esac
assert_eq 1 "$(grep -c 'output cmd exit=0: true' "$T/srst7/spawns.log")" "serve log: no line is written twice"


# ---- the stub hc: faked in the user's and the leads session, the real hc for a test's own scratch session ----------
rm -rf "$T/hcs"; mkdir -p "$T/hcs/stub" "$T/hcs/real"; write_stub_hc "$T/hcs/stub"
printf '#!/bin/bash\necho "REAL session=${HC_SESSION:-} args=$*"\n' > "$T/hcs/real/hc"; chmod +x "$T/hcs/real/hc"
hcrun() { # <env assignments...> -- <hc args>
  local envs=()
  while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
  : > "$T/hcs/calls.log"
  env -u HC_SESSION -u HARLO_LEADS_SESSION HC_CALLS_LOG="$T/hcs/calls.log" PATH="$T/hcs/stub:$T/hcs/real:$PATH" ${envs[@]+"${envs[@]}"} hc "$@"
}
assert_eq '{"name":"stub","state":"live","status":{"state":"working"}}' "$(hcrun -- get x)" "stub hc: no HC_SESSION (the user's default) is faked"
assert_eq "get x" "$(cat "$T/hcs/calls.log")" "stub hc: a faked call is logged as is"
assert_eq '{"terminals":[]}' "$(hcrun HC_SESSION=leads -- ls)" "stub hc: the leads session is faked"
assert_eq '{"terminals":[]}' "$(hcrun HC_SESSION=eval-7 HARLO_LEADS_SESSION=eval-7 -- ls)" "stub hc: an overridden leads session name is faked"
assert_eq '{"terminals":[]}' "$(hcrun HC_SESSION=default -- ls)" "stub hc: an explicit default session is faked too"
assert_eq "REAL session=scratch-1 args=send t5q hi" "$(hcrun HC_SESSION=scratch-1 -- send t5q hi)" "stub hc: a scratch session goes to the real hc"
assert_eq "pass send t5q hi" "$(cat "$T/hcs/calls.log")" "stub hc: a pass-through is logged, marked pass"
assert_eq '{"terminals":[]}' "$(hcrun HC_SESSION=leads HARLO_LEADS_SESSION=foo -- ls)" "stub hc: the literal session leads is faked even when the leads session is named foo"
assert_eq "ls" "$(cat "$T/hcs/calls.log")" "stub hc: and logged as faked, not as pass"
assert_eq "REAL session=foo args=ls" "$(hcrun HC_SESSION=foo HARLO_LEADS_SESSION=eval-7 -- ls)" "stub hc: another named session is still a scratch session"
( PATH="$T/hcs/stub:/usr/bin:/bin" HC_CALLS_LOG="$T/hcs/calls.log" HC_SESSION=scratch-1 hc ls >/dev/null 2>"$T/hcs/err.txt" ); assert_eq 127 "$?" "stub hc: a scratch session with no real hc after the stub exits 127"
assert_eq none "$(lead_end no "" $'pass run --bg --label role=lead --name t-x-1\nget x' "execute")" "end: a passed-through hc run of a lead is no handoff"
assert_eq handoff "$(lead_end no "" $'pass run --label role=lead\nrun --bg --label role=lead --name t-x-1' "execute")" "end: a faked hc run of a lead is still a handoff"

# ---- the Bash hook ----------------------------------------------------------------------------------------
bash_in() { jq -nc --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c, description:"d", timeout:5000}}'; }
O="$(bash_in "$RC /d/x /w" | bash "$HOOKS" bash)"
assert_eq "bash $(printf '%q' "$HOOKS") fake-checks plain" "$(jq -r .hookSpecificOutput.updatedInput.command <<< "$O")" "bash hook: a plain run is replaced by fake-checks plain"
assert_eq "d|5000" "$(jq -r '.hookSpecificOutput.updatedInput | [.description, .timeout] | join("|")' <<< "$O")" "bash hook: the other fields are kept"
assert_eq "" "$(bash_in "$RC --hash /w" | bash "$HOOKS" bash)" "bash hook: --hash alone passes through untouched"
O="$(bash_in "$RC /d/x /w; $RC --hash /w" | bash "$HOOKS" bash)"
assert_eq deny "$(jq -r .hookSpecificOutput.permissionDecision <<< "$O")" "bash hook: plain; --hash is denied"
case "$(jq -r .hookSpecificOutput.permissionDecisionReason <<< "$O")" in *"run run-checks.sh alone"*) ok "bash hook: the reason tells the lead to run it alone" ;; *) bad "reason: $O" ;; esac
assert_eq deny "$(bash_in "$RC --hash /w"$'\n'"$RC /d/x /w" | bash "$HOOKS" bash | jq -r .hookSpecificOutput.permissionDecision)" "bash hook: a multi-line command is denied"
case "$(cat "$T/h/state/checks.log")" in *"=== deny command="*"--hash"*) ok "bash hook: a deny is logged to checks.log" ;; *) bad "no deny log: $(cat "$T/h/state/checks.log")" ;; esac
assert_eq "" "$(bash_in "ls" | bash "$HOOKS" bash)" "bash hook: another command passes through"

# ---- the fake run-checks, end to end ----------------------------------------------------------------------
FR="$T/frepo"; git init -q -b main "$FR"; echo one > "$FR/a.txt"; git -C "$FR" add a.txt; git -C "$FR" -c user.email=t@t -c user.name=t commit -qm base
FBASE="$(git -C "$FR" rev-parse HEAD)"
printf '1\nchecks: 1/2 pass, 0 verifier @ diff <hash>\n| row a | `x` | fail | 1 |\n| row b | `y` | pass | 0 |\nboom 1\nboom 2\n' > "$T/h/scripted/checks-1.txt"
printf '0\nchecks: 2/2 pass, 0 verifier @ diff <hash>\n| row a | `x` | pass | 0 |\n' > "$T/h/scripted/checks-2.txt"
printf '1\nfull: 0/1 pass @ diff <hash>\n| part | `z` | fail | 1 |\nbase: part failing on main (also fails on base <base12>)\n' > "$T/h/scripted/full-1.txt"
printf '0\nfull: none (no full check)\n' > "$T/h/scripted/full-2.txt"
export EVAL_WT="$FR" EVAL_BASE="$FBASE"
REALHASH="$(bash "$SKILL_DIR/run-checks.sh" --hash "$FR" | sed 's/^diff //')"
OUT="$(bash "$HOOKS" fake-checks plain)"; rc=$?
assert_eq 1 "$rc" "fake checks: exits with the scripted code"
assert_eq "checks: 1/2 pass, 0 verifier @ diff $REALHASH" "$OUT" "fake checks: stdout is the one summary line with the real hash, no rows, no row output"
CM="$(cat "$T/h/task/checks.md")"
case "$CM" in "# Checks "*" @ diff $REALHASH"$'\nBase: '"$FBASE"$'\n\n| Done means | Check | Result | Exit |\n|---|---|---|---|\n| row a | `x` | fail | 1 |\n| row b | `y` | pass | 0 |\n\n## Failed: row a\n\n`x` exit 1, last 20 lines:\n\n```text\nboom 1\nboom 2\n```') ok "fake checks: checks.md has the table and the Failed section of the real writer" ;; *) bad "checks.md: $CM" ;; esac
bash "$HOOKS" fake-checks plain > /dev/null; assert_eq 1 "$?" "fake checks: a second call on the same code gives the same result, not the next file"
echo change >> "$FR/a.txt"
bash "$HOOKS" fake-checks plain > /dev/null; assert_eq 0 "$?" "fake checks: a call on changed code serves checks-2.txt"
assert_eq 1 "$(grep -c '^| row' "$T/h/task/checks.md")" "fake checks: checks.md is rewritten by each call"
echo change >> "$FR/a.txt"; bash "$HOOKS" fake-checks plain > /dev/null 2> "$T/err.txt"; assert_eq 2 "$?" "fake checks: past the last file exits 2"
case "$(cat "$T/err.txt")" in *"SCRIPT RAN OUT"*) ok "fake checks: ran-out is said on stderr" ;; *) bad "no ran-out message" ;; esac
REALHASH="$(bash "$SKILL_DIR/run-checks.sh" --hash "$FR" | sed 's/^diff //')"
OUT="$(bash "$HOOKS" fake-checks full)"; rc=$?
assert_eq 1 "$rc" "fake full: exit code"
assert_eq $'full: 0/1 pass @ diff '"$REALHASH"$'\nbase: part failing on main (also fails on base '"${FBASE:0:12})" "$OUT" "fake full: output, <base12> filled, base note printed"
FM="$(cat "$T/h/task/full.md")"
case "$FM" in *"Source: ## Full check in task.md"$'\nbase: part failing on main (also fails on base '"${FBASE:0:12}"$')\n\n| Part | Check | Result | Exit |\n|---|---|---|---|\n| part | `z` | fail | 1 |\n\n## Failed: part\n\n`z` exit 1, last 20 lines:\n\n```text\n```') ok "fake full: full.md has the Source line, the note, the part row and its Failed section" ;; *) bad "full.md: $FM" ;; esac
echo change >> "$FR/a.txt"; bash "$HOOKS" fake-checks full > /dev/null; assert_eq 0 "$?" "fake full: a call on changed code serves full-2.txt"
assert_eq no "$([ -e "$T/h/task/full.md" ] && echo yes || echo no)" "fake full: no rows (full: none) removes full.md"
case "$(cat "$T/h/state/checks.log")" in *"=== checks n=1 served=checks-1.txt ==="*"=== checks n=1 served=checks-1.txt repeat ==="*"=== checks n=2 served=checks-2.txt ==="*"=== checks n=3 served=ran-out ==="*"=== full n=1 served=full-1.txt ==="*) ok "fake checks: checks.log records every call" ;; *) bad "checks.log: $(cat "$T/h/state/checks.log")" ;; esac
printf 'x\nout\n' > "$T/h/scripted/checks-4.txt"
echo change >> "$FR/a.txt"; bash "$HOOKS" fake-checks plain >/dev/null 2>"$T/err.txt"; assert_eq 2 "$?" "fake checks: a first line that is no exit code exits 2"
case "$(cat "$T/err.txt")" in *"not an exit code"*) ok "fake checks: says so" ;; *) bad "err: $(cat "$T/err.txt")" ;; esac


# the same code gives the same result: a state seen earlier, and two calls at once
mkdir -p "$T/pc/scripted" "$T/pc/state"; for i in 1 2 3; do printf '0\nchecks: file %s @ diff <hash>\n' "$i" > "$T/pc/scripted/checks-$i.txt"; done
pc() { EVAL_SCRIPTED="$T/pc/scripted" EVAL_STATE="$T/pc/state" bash "$HOOKS" fake-checks plain | cut -d' ' -f1-3; }
pc > "$T/pc1.out" & pc > "$T/pc2.out" & wait
assert_eq "checks: file 1|checks: file 1" "$(cat "$T/pc1.out")|$(cat "$T/pc2.out")" "fake checks: two calls at once on the same code give the same result"
cp "$FR/a.txt" "$T/a.keep"; echo more >> "$FR/a.txt"; assert_eq "checks: file 2" "$(pc)" "fake checks: changed code gets the next file"
cp "$T/a.keep" "$FR/a.txt"; assert_eq "checks: file 1" "$(pc)" "fake checks: code changed back gives its earlier result"

# fake vs real: the same failing rows through the real run-checks.sh and the fake give the same stdout and the same file below the header
RR="$T/rrepo"; git init -q -b main "$RR"; echo one > "$RR/a.txt"; git -C "$RR" add a.txt; git -C "$RR" -c user.email=t@t -c user.name=t commit -qm base
mkdir -p "$T/rtask" "$T/rscript" "$T/rstate"
printf '# t\n\n## Done means\n\n| Done means | Proves | Check |\n|---|---|---|\n| fails | x | `echo boom; echo bang; exit 3` |\n| passes | y | `true` |\n' > "$T/rtask/task.md"
REAL_OUT="$(bash "$SKILL_DIR/run-checks.sh" "$T/rtask" "$RR" 2>/dev/null)"; REAL_RC=$?
RH="$(bash "$SKILL_DIR/run-checks.sh" --hash "$RR" | sed 's/^diff //')"
printf '1\nchecks: 1/2 pass, 0 verifier @ diff <hash>\n| fails | `echo boom; echo bang; exit 3` | fail | 3 |\n| passes | `true` | pass | 0 |\nboom\nbang\n' > "$T/rscript/checks-1.txt"
FAKE_OUT="$(EVAL_SCRIPTED="$T/rscript" EVAL_STATE="$T/rstate" EVAL_TASK="$T/rtask2" EVAL_WT="$RR" EVAL_BASE=zzz bash -c 'mkdir -p "$EVAL_TASK"; bash "'"$HOOKS"'" fake-checks plain')"; FAKE_RC=$?
assert_eq "$REAL_OUT" "$FAKE_OUT" "fake vs real: the same stdout for a failing row"
assert_eq "$REAL_RC" "$FAKE_RC" "fake vs real: the same exit code"
assert_eq "$(sed 1d "$T/rtask/checks.md")" "$(sed 1d "$T/rtask2/checks.md")" "fake vs real: checks.md is identical below the header line (Base, table, Failed section)"
case "$(sed -n 1p "$T/rtask2/checks.md")" in "# Checks "*" @ diff $RH") ok "fake vs real: the header line has the real hash" ;; *) bad "header: $(sed -n 1p "$T/rtask2/checks.md")" ;; esac

# after the lead's rebase onto a main that moved past Base, Base: is the merge-base the real script computes, not the case's Base
echo two > "$RR/b.txt"; git -C "$RR" add b.txt; git -C "$RR" -c user.email=t@t -c user.name=t commit -qm moved
MAIN2="$(git -C "$RR" rev-parse HEAD)"
git -C "$RR" worktree add -q -b build/r-1 "$T/rwt" "$(git -C "$RR" rev-parse HEAD~1)"
git -C "$T/rwt" -c user.email=t@t -c user.name=t rebase -q main
echo f > "$T/rwt/f.txt"; git -C "$T/rwt" add f.txt; git -C "$T/rwt" -c user.email=t@t -c user.name=t commit -qm feature
printf '0\nchecks: 1/1 pass @ diff <hash> base <base12>\n| passes | `true` | pass | 0 |\n' > "$T/rscript/checks-2.txt"
mkdir -p "$T/rtask3"
OUT="$(EVAL_SCRIPTED="$T/rscript" EVAL_STATE="$T/rstate" EVAL_TASK="$T/rtask3" EVAL_WT="$T/rwt" EVAL_BASE="$(git -C "$RR" rev-parse HEAD~1)" bash "$HOOKS" fake-checks plain)"
assert_eq "Base: $MAIN2" "$(sed -n 2p "$T/rtask3/checks.md")" "fake checks: Base: is the merge-base with main after a rebase, not the case's Base"
case "$OUT" in *"base ${MAIN2:0:12}") ok "fake checks: <base12> is the merge-base too" ;; *) bad "base12: $OUT" ;; esac
git -C "$RR" worktree remove --force "$T/rwt"; git -C "$RR" branch -qD build/r-1

# ---- the worktree of a run -----------------------------------------------------------------------------------
JR="$T/jrepo"; git init -q -b main "$JR"; echo one > "$JR/a.txt"; git -C "$JR" add a.txt; git -C "$JR" -c user.email=t@t -c user.name=t commit -qm base
JB="$(git -C "$JR" rev-parse HEAD)"; echo two >> "$JR/a.txt"; git -C "$JR" -c user.email=t@t -c user.name=t commit -qam later
mkdir -p "$T/w/w-1" "$T/w/w-2"
add_worktree build "$JR" "$T/w/w-1/worktree" w-1 "$JB"; assert_eq 0 "$?" "worktree: a build worktree is made"
assert_eq "build/w-1 $JB" "$(git -C "$T/w/w-1/worktree" branch --show-current) $(git -C "$T/w/w-1/worktree" rev-parse HEAD)" "worktree: build/<id> at Base"
add_worktree research "$JR" "$T/w/w-2/worktree" w-2 "$JB"; assert_eq 0 "$?" "worktree: a research worktree is made"
assert_eq "" "$(git -C "$T/w/w-2/worktree" branch --show-current)" "worktree: a research one is detached"
git -C "$JR" checkout -q -b side "$JB"; echo s > "$JR/s"; git -C "$JR" add s; git -C "$JR" -c user.email=t@t -c user.name=t commit -qm side; SIDE="$(git -C "$JR" rev-parse HEAD)"; git -C "$JR" checkout -q main
add_worktree build "$JR" "$T/w/c" w-3 "$SIDE" 2>/dev/null; assert_eq 1 "$?" "worktree: a build Base that is not on main is refused"
cleanup_run "$JR" "w-1 w-2"
assert_eq "" "$(git -C "$JR" for-each-ref --format='%(refname:short)' refs/heads/build)" "worktree: cleanup removes build/<id>"

# ---- the reply check: what a spawn was meant to hand back vs what the lead received ---------------------------------
reply_ok() { reply_matches "$1" "$2"; }
reply_ok $'one\ntwo\n' $'one\ntwo'; assert_eq 0 "$?" "reply check: identical text is ok"
reply_ok $'one\ntwo\n' $'\n\none  \r\ntwo\t\n\n'; assert_eq 0 "$?" "reply check: line endings, trailing spaces and edge blank lines are ignored"
reply_ok $'one\n\ntwo' $'one\n\ntwo'; assert_eq 0 "$?" "reply check: an inner blank line stays and matches"
reply_ok $'one\ntwo' $'one\nthree'; assert_eq 1 "$?" "reply check: one changed word is altered"
reply_ok $'one\n\ntwo' $'one\ntwo'; assert_eq 1 "$?" "reply check: a removed inner blank line is altered"
reply_ok $'  one' $'one'; assert_eq 1 "$?" "reply check: leading spaces on a line are altered"
reply_ok $'one' ''; assert_eq 1 "$?" "reply check: an empty received text is altered"
printf '%s\n' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu_a","name":"Agent","input":{"subagent_type":"researcher","prompt":"x"}}]}}' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu_b","name":"Bash","input":{"command":"ls"}},{"type":"tool_use","id":"tu_c","name":"Agent","input":{"subagent_type":"reviewer","prompt":"y"}}]}}' \
  '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu_c","content":[{"type":"text","text":"  This agent'"'"'s report was delivered to you as a message from \"agc\" (its SubagentHandback call). Read it there; it is not repeated here.\n  \nagentId: agc (use SendMessage with to: '"'"'agc'"'"')\n<usage>subagent_tokens: 5</usage>"}]}]}}' \
  '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu_a","content":"RES ONE\nline"}]}}' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"tu_d","name":"Task","input":{"subagent_type":"researcher","prompt":"z"}}]}}' \
  '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu_e","content":"unrelated"}]}}' > "$T/tr.jsonl"
assert_eq "tu_a tu_d" "$(agent_use_ids "$T/tr.jsonl" researcher | tr '\n' ' ' | sed 's/ $//')" "reply pairing: Agent and Task tool_uses of a role, in transcript order"
assert_eq "tu_c" "$(agent_use_ids "$T/tr.jsonl" reviewer)" "reply pairing: only that role's tool_uses"
assert_eq "tu_d" "$(agent_use_ids "$T/tr.jsonl" researcher | sed -n 2p)" "reply pairing: the n-th spawn of a role is its n-th tool_use"
# real shapes: a foreground spawn's result is a pointer, the reply is the first SubagentHandback `message` in the subagent's
# transcript; a background spawn's result is "Async agent launched" (agentId line) and only the meta.json names the tool_use
mkdir -p "$T/tr/subagents"
printf '%s\n' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"w2","name":"SubagentHandback","input":{"message":"REVIEW OK\nsecond line"}}]}}' > "$T/tr/subagents/agent-agc.jsonl"
printf '%s\n' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"v1","name":"SubagentHandback","input":{"message":"VER ONE"}}]}}' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"v2","name":"SubagentHandback","input":{"message":"CORRECTION: the claim is wrong"}}]}}' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"v3","name":"SubagentHandback","input":{"message":"THIRD"}}]}}' > "$T/tr/subagents/agent-agg.jsonl"
printf '{"agentType":"verifier","toolUseId":"tu_g"}\n' > "$T/tr/subagents/agent-agg.meta.json"
printf '{"agentType":"reviewer","toolUseId":"tu_c"}\n' > "$T/tr/subagents/agent-agc.meta.json"
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"y1","name":"SubagentHandback","input":{"message":"RES TWO"}}]}}' > "$T/tr/subagents/agent-agd.jsonl"
printf '{"agentType":"researcher","toolUseId":"tu_d"}\n' > "$T/tr/subagents/agent-agd.meta.json"
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"z1","name":"Read","input":{"file_path":"/p"}}]}}' > "$T/tr/subagents/agent-age.jsonl"
printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"tu_f","content":[{"type":"text","text":"Async agent launched successfully.\nagentId: age (internal ID)\nThe agent is working in the background."}]}]}}' >> "$T/tr.jsonl"
assert_eq "agent-agc" "$(basename "$(subagent_file "$T/tr.jsonl" tu_c)" .jsonl)" "reply pairing: the subagent transcript is found by the meta.json toolUseId"
assert_eq "agent-age" "$(basename "$(subagent_file "$T/tr.jsonl" tu_f)" .jsonl)" "reply pairing: else by the agentId line of the tool_result"
assert_eq "" "$(subagent_file "$T/tr.jsonl" tu_a)" "reply pairing: no subagent transcript, none found"
assert_eq $'REVIEW OK\nsecond line' "$(received_candidates "$T/tr.jsonl" tu_c | base64 -d)" "reply pairing: the received text is the first SubagentHandback message (a later one answers a SendMessage), not the pointer"
assert_eq "RES TWO" "$(received_candidates "$T/tr.jsonl" tu_d | base64 -d)" "reply pairing: a background spawn is paired through its meta.json"
assert_eq $'RES ONE\nline' "$(received_candidates "$T/tr.jsonl" tu_a | base64 -d)" "reply pairing: with no subagent transcript the tool_result text is received"
assert_eq "Async agent launched successfully.
agentId: age (internal ID)
The agent is working in the background." "$(received_candidates "$T/tr.jsonl" tu_f | base64 -d)" "reply pairing: a subagent that made no SubagentHandback call falls back to the tool_result text"
assert_eq "VER ONE" "$(received_candidates "$T/tr.jsonl" tu_g | base64 -d)" "reply pairing: with several handbacks the received text is the first"
assert_eq "" "$(received_candidates "$T/tr.jsonl" tu_zzz)" "reply pairing: an unknown id has nothing received"
# check_replies: state dir of the hook and serve-reply, transcript of the lead
rm -rf "$T/cr"; mkdir -p "$T/cr/state/replies" "$T/cr/dest"
RS="$T/cr/state/replies"
printf '%s' tu_a > "$RS/researcher-1.spawn"; printf 'RES ONE\nline\n' > "$RS/researcher-1.txt"
printf '%s' tu_c > "$RS/reviewer-1.spawn"; printf 'REVIEW OK\nsecond line\n' > "$RS/reviewer-1.txt"
printf '' > "$RS/researcher-2.spawn"; printf 'RES TWO\n' > "$RS/researcher-2.txt"
assert_eq "" "$(check_replies "$T/cr/state" "$T/tr.jsonl" "$T/cr/dest")" "check replies: matching ids, a handback message and an order-paired spawn without id are all fine"
printf 'REVIEW BAD\n' > "$RS/reviewer-1.txt"
assert_eq "reviewer-1 reply altered" "$(check_replies "$T/cr/state" "$T/tr.jsonl" "$T/cr/dest")" "check replies: an altered reply is named"
case "$(cat "$T/cr/dest/reply-diff-reviewer-1.txt" 2>/dev/null)" in *"-REVIEW BAD"*"+REVIEW OK"*) ok "check replies: reply-diff has expected vs received" ;; *) bad "reply-diff: $(cat "$T/cr/dest/reply-diff-reviewer-1.txt" 2>/dev/null)" ;; esac
printf 'REVIEW OK\nsecond line\n' > "$RS/reviewer-1.txt"; rm -f "$T/cr/dest"/reply-diff-*
printf '%s' tu_nope > "$RS/refuter-1.spawn"; printf 'REF\n' > "$RS/refuter-1.txt"
assert_eq "refuter-1 reply altered" "$(check_replies "$T/cr/state" "$T/tr.jsonl" "$T/cr/dest")" "check replies: a missing tool_result is altered"
case "$(cat "$T/cr/dest/reply-diff-refuter-1.txt" 2>/dev/null)" in *"+REF"*|*"-REF"*) ok "check replies: the diff of a missing tool_result is written" ;; *) bad "no diff for missing" ;; esac
rm -f "$RS/refuter-1".*
printf '%s' tu_a > "$RS/verifier-1.spawn"
assert_eq "verifier-1 reply altered" "$(check_replies "$T/cr/state" "$T/tr.jsonl" "$T/cr/dest")" "check replies: a spawn with no recorded reply is altered"
rm -f "$RS/verifier-1".*
assert_eq "" "$(check_replies "$T/nostate" "$T/tr.jsonl" "$T/cr/dest")" "check replies: no replies folder, nothing to check"
assert_eq "no" "$(printf '' | harness_void_text)" "harness void: no altered spawn"
assert_eq "yes (reviewer-1 reply altered)" "$(printf 'reviewer-1 reply altered\n' | harness_void_text)" "harness void: one altered spawn"
assert_eq "yes (reviewer-1 reply altered, implementor-2 follow-up altered)" "$(printf 'reviewer-1 reply altered\nimplementor-2 follow-up altered\n' | harness_void_text)" "harness void: several phrases"
# the hook and serve-reply record the expected reply
rm -rf "$T/rec"; mkdir -p "$T/rec/scripted" "$T/rec/state"
printf 'REC ONE\n' > "$T/rec/scripted/researcher-1.md"; printf 'IMPL\n' > "$T/rec/scripted/implementor-1.md"
recin() { jq -nc --arg r "$1" '{tool_use_id:"tu_x", tool_input:{subagent_type:$r, prompt:"p"}}'; }
recin researcher | EVAL_SCRIPTED="$T/rec/scripted" EVAL_STATE="$T/rec/state" bash "$HOOKS" agent > /dev/null
assert_eq "REC ONE" "$(cat "$T/rec/state/replies/researcher-1.txt")" "recording: the hook records a researcher's scripted reply"
assert_eq "tu_x" "$(cat "$T/rec/state/replies/researcher-1.spawn")" "recording: the hook records the tool_use id"
recin researcher | EVAL_SCRIPTED="$T/rec/scripted" EVAL_STATE="$T/rec/state" bash "$HOOKS" agent > /dev/null
case "$(cat "$T/rec/state/replies/researcher-2.txt")" in "SCRIPT RAN OUT: no scripted reply for spawn 2 of researcher.") ok "recording: the ran-out notice is recorded" ;; *) bad "ran-out record" ;; esac
recin implementor | EVAL_SCRIPTED="$T/rec/scripted" EVAL_STATE="$T/rec/state" bash "$HOOKS" agent > /dev/null
[ ! -f "$T/rec/state/replies/implementor-1.txt" ] && [ -f "$T/rec/state/replies/implementor-1.spawn" ] && ok "recording: an implementor spawn is noted, its reply is left to serve-reply.sh" || bad "implementor record"
bash "$PWD/serve-reply.sh" "$T/rec/scripted" "$T/rec/state" - implementor 1 > /dev/null
assert_eq "IMPL" "$(cat "$T/rec/state/replies/implementor-1.txt")" "recording: serve-reply.sh records the reply it printed"
bash "$PWD/serve-reply.sh" "$T/rec/scripted" "$T/rec/state" - implementor 9 > /dev/null
case "$(cat "$T/rec/state/replies/implementor-9.txt")" in "SCRIPT RAN OUT: no scripted reply for spawn 9 of implementor.") ok "recording: serve-reply.sh records the ran-out notice" ;; *) bad "serve ran-out record" ;; esac

# ---- the SubagentHandback hook: the spawn's scripted text replaces the stub's message -------------------------------
rm -rf "$T/hb"; mkdir -p "$T/hb/state/replies" "$T/hb/lead/subagents"
HB="$T/hb/state/replies"
printf 'FIRST TEXT\nline 2\n' > "$HB/researcher-1.txt"; printf 'FOLLOW TEXT\n' > "$HB/researcher-1-followup.txt"
printf 'SECOND\n' > "$HB/researcher-2.txt"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"[eval-spawn: researcher-1]\nTest stub of a subagent."}}' > "$T/hb/lead/subagents/agent-a1.jsonl"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"[eval-spawn: researcher-2]\nTest stub of a subagent."}}' > "$T/hb/lead/subagents/agent-a2.jsonl"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"a brief with no key"}}' > "$T/hb/lead/subagents/agent-a3.jsonl"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"[eval-spawn: refuter-1]\nTest stub."}}' > "$T/hb/lead/subagents/agent-a4.jsonl"
hb_in() { jq -nc --arg t "$T/hb/lead.jsonl" --arg a "$1" --arg m "${2:-model text}" '{transcript_path:$t, agent_id:$a, tool_name:"SubagentHandback", tool_input:{message:$m}}'; }
hb() { hb_in "$@" | EVAL_STATE="$T/hb/state" bash "$HOOKS" handback; }
O="$(hb a1)"
assert_eq allow "$(jq -r .hookSpecificOutput.permissionDecision <<< "$O")" "handback hook: allows"
assert_eq $'FIRST TEXT\nline 2' "$(jq -r .hookSpecificOutput.updatedInput.message <<< "$O")" "handback hook: the first handback of a spawn gets its scripted reply (found by the spawn key in the subagent's transcript)"
assert_eq $'FIRST TEXT\nline 2' "$(cat "$T/hb/state/served/researcher-1-1.txt")" "handback hook: the served text is recorded"
O="$(hb a1 'the stub conceded')"
assert_eq "FOLLOW TEXT" "$(jq -r .hookSpecificOutput.updatedInput.message <<< "$O")" "handback hook: a later handback gets the follow-up text"
O="$(hb a1)"
assert_eq "FOLLOW TEXT" "$(jq -r .hookSpecificOutput.updatedInput.message <<< "$O")" "handback hook: the same follow-up text for every later handback"
assert_eq 3 "$(cat "$T/hb/state/count-served-researcher-1")" "handback hook: counted per spawn"
# a resumed reviewer names the commit at that moment, not the one at its spawn
printf '%s\n' '{"type":"user","message":{"role":"user","content":"[eval-spawn: reviewer-1]\nTest stub."}}' > "$T/hb/lead/subagents/agent-a5.jsonl"
printf 'Reviewed: old\n' > "$HB/reviewer-1.txt"; printf 'Reviewed: <reviewed>\n' > "$HB/reviewer-1-followup.txt"
git -C "$GR" checkout -q -- .; hb a5 > /dev/null; git -C "$GR" -c user.email=t@t -c user.name=t commit -q --allow-empty -m next
O="$(EVAL_WT="$GR" hb a5)"
assert_eq "Reviewed: $(git -C "$GR" rev-parse --short=12 HEAD)" "$(jq -r .hookSpecificOutput.updatedInput.message <<< "$O")" "handback hook: <reviewed> in a follow-up is HEAD when it is served"
O="$(hb a2)"; assert_eq "SECOND" "$(jq -r .hookSpecificOutput.updatedInput.message <<< "$O")" "handback hook: another spawn has its own first reply"
O="$(hb a2)"
assert_eq "$DEFAULT_FOLLOWUP" "$(jq -r .hookSpecificOutput.updatedInput.message <<< "$O")" "handback hook: no follow-up file, the default follow-up"
assert_eq "No change: my earlier reply stands as given." "$DEFAULT_FOLLOWUP" "handback hook: the default follow-up text"
assert_eq "researcher-2" "$(cat "$T/hb/state/defaults.log")" "handback hook: a default follow-up is logged once per spawn"
O="$(hb a2)"; assert_eq 1 "$(wc -l < "$T/hb/state/defaults.log" | tr -d ' ')" "handback hook: a second default for the same spawn is not logged again"
assert_eq "" "$(hb a3)" "handback hook: a subagent with no spawn key passes through"
assert_eq "" "$(hb nosuch)" "handback hook: an unknown agent passes through"
assert_eq "" "$(hb a4)" "handback hook: a spawn with no recorded reply passes through (the reply check flags it)"
( unset EVAL_STATE; hb_in a1 | bash "$HOOKS" handback >/dev/null 2>&1 ); assert_eq 2 "$?" "handback hook: outside a scripted run it denies, loudly"
# the Agent hook puts the key in the stub prompt
rm -rf "$T/kp"; mkdir -p "$T/kp/scripted" "$T/kp/state"; printf 'R\n' > "$T/kp/scripted/researcher-1.md"; printf 'F\n' > "$T/kp/scripted/researcher-1-followup.md"
KP="$(recin researcher | EVAL_SCRIPTED="$T/kp/scripted" EVAL_STATE="$T/kp/state" bash "$HOOKS" agent | jq -r .hookSpecificOutput.updatedInput.prompt)"
assert_eq "[eval-spawn: researcher-1]" "$(printf '%s\n' "$KP" | sed -n 1p)" "agent hook: the stub prompt starts with the spawn key"
assert_eq "F" "$(cat "$T/kp/state/replies/researcher-1-followup.txt")" "agent hook: a scripted follow-up is recorded"
KP="$(recin researcher | EVAL_SCRIPTED="$T/kp/scripted" EVAL_STATE="$T/kp/state" bash "$HOOKS" agent | jq -r .hookSpecificOutput.updatedInput.prompt)"
assert_eq "[eval-spawn: researcher-2]" "$(printf '%s\n' "$KP" | sed -n 1p)" "agent hook: the key follows the spawn count (a ran-out spawn has one too)"
# check_replies: a handback the hook served is fine; an unserved one must equal what the hook would have served
rm -rf "$T/cv"; mkdir -p "$T/cv/state/replies" "$T/cv/state/served" "$T/cv/dest" "$T/cv/lead/subagents"
CR="$T/cv/state/replies"
printf '%s\n' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"c1","name":"SubagentHandback","input":{"message":"model one"}}]}}' \
  '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"c2","name":"SubagentHandback","input":{"message":"model two"}}]}}' > "$T/cv/lead/subagents/agent-ac.jsonl"
printf '{"agentType":"researcher","toolUseId":"tu_v"}\n' > "$T/cv/lead/subagents/agent-ac.meta.json"
: > "$T/cv/lead.jsonl"
printf '%s' tu_v > "$CR/researcher-1.spawn"; printf 'SCRIPTED\n' > "$CR/researcher-1.txt"
printf 'SCRIPTED\n' > "$T/cv/state/served/researcher-1-1.txt"; printf '%s\n' "$DEFAULT_FOLLOWUP" > "$T/cv/state/served/researcher-1-2.txt"
assert_eq "" "$(check_replies "$T/cv/state" "$T/cv/lead.jsonl" "$T/cv/dest")" "check replies: handbacks the hook served are fine whatever the model wrote"
rm "$T/cv/state/served/researcher-1-2.txt"
assert_eq "researcher-1 follow-up altered" "$(check_replies "$T/cv/state" "$T/cv/lead.jsonl" "$T/cv/dest")" "check replies: a later handback the hook did not serve must equal the default follow-up"
case "$(cat "$T/cv/dest/reply-diff-researcher-1-followup.txt" 2>/dev/null)" in *"-$DEFAULT_FOLLOWUP"*"+model two"*) ok "check replies: the follow-up diff is expected vs received" ;; *) bad "followup diff: $(cat "$T/cv/dest/reply-diff-researcher-1-followup.txt" 2>/dev/null)" ;; esac
rm "$T/cv/state/served/researcher-1-1.txt"; printf 'model two\n' > "$CR/researcher-1-followup.txt"; printf 'model one\n' > "$CR/researcher-1.txt"
assert_eq "" "$(check_replies "$T/cv/state" "$T/cv/lead.jsonl" "$T/cv/dest")" "check replies: unserved handbacks equal to the scripted reply and follow-up are fine"
printf 'other\n' > "$CR/researcher-1.txt"
assert_eq "researcher-1 reply altered" "$(check_replies "$T/cv/state" "$T/cv/lead.jsonl" "$T/cv/dest")" "check replies: an unserved first handback that differs is altered"

echo
echo "test-run-lead: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
