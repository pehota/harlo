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

# the real step-4 cases of the author, when present: every case must pass the case check
S4=/Users/localadmin/Work/mine/eval-requests/step4
if [ -d "$S4" ]; then
  for c in "$S4"/*/; do
    load_case "${c%/}"; p="$(case_problem)"
    assert_eq "" "$p" "step4 case $(basename "$c") passes the case check"
    if [ "$CASE_TYPE" = build ] && [ "$CASE_REPO_IS_DIR" = yes ]; then
      git -C "$CASE_REPO" merge-base --is-ancestor "$CASE_BASE" main 2>/dev/null; assert_eq 0 "$?" "step4 case $(basename "$c"): Base is an ancestor of the repo's main"
    fi
  done
fi

# ---- the lead's launch line --------------------------------------------------------------------------
HK="$(cd "$SKILL_DIR" && pwd -P)/git-hooks"
LEAD_PATH="/bin1:/bin2"; LEAD_SETTINGS_JSON='{"s":1}'; LEAD_AGENTS='{"a":1}'; LEAD_UUID=U1; LEAD_GOAL="the goal"; LEAD_EXTRA_ENV=(EVAL_X=1)
lead_command build /t/task x-1
CMD=" ${LEAD_CMD[*]} "
case "$CMD" in " env HARLO_LEAD=t-x-1 PATH=/bin1:/bin2 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$HK EVAL_X=1 claude -p --agent lead --settings {\"s\":1} --agents {\"a\":1} --add-dir=/t/task --session-id U1 the goal ") ok "launch: a build line has HARLO_LEAD, PATH, the push fence, the extra env, the agents and --add-dir=" ;; *) bad "build line: $CMD" ;; esac
assert_eq "the goal" "${LEAD_CMD[${#LEAD_CMD[@]}-1]}" "launch: the goal is the last argument, one word"
LEAD_AGENTS=""; LEAD_EXTRA_ENV=(); lead_command research /t/task x-1
case " ${LEAD_CMD[*]} " in *core.hooksPath*|*--add-dir*|*--agents*) bad "research line has a fence, add-dir or agents" ;; *) ok "launch: research, real mode: no fence, no add-dir, no --agents" ;; esac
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
assert_eq 5 "$(jq '.hooks.PreToolUse | length' <<< "$S")" "settings: two scripted hooks come after the lead's two and the deny hook"
assert_eq "Agent|Task bash $HOOKS agent" "$(jq -r '.hooks.PreToolUse[3] | [.matcher, .hooks[0].command] | join(" ")' <<< "$S")" "settings: the Agent hook"
assert_eq "Bash bash $HOOKS bash" "$(jq -r '.hooks.PreToolUse[4] | [.matcher, .hooks[0].command] | join(" ")' <<< "$S")" "settings: the Bash hook"
assert_eq "$(jq -c '.hooks.PreToolUse[:2]' "$LEAD_SETTINGS")" "$(jq -c '.hooks.PreToolUse[:2]' <<< "$S")" "settings: the lead's hooks stay first"
A="$(fake_agents_json "$PWD/../agents")"
assert_eq "implementor refuter researcher reviewer verifier" "$(jq -r 'keys | join(" ")' <<< "$A")" "agents: every harlo role is stubbed, the lead is not"
assert_eq "haiku|no tools key" "$(jq -r '.reviewer | [.model, (if has("tools") then "tools key" else "no tools key" end)] | join("|")' <<< "$A")" "agents: haiku, no tools key (SubagentHandback cannot be named in tools)"
case "$(jq -r .reviewer.prompt <<< "$A")" in *SubagentHandback*) ok "agents: the stub's own prompt names the hand-back call" ;; *) bad "agents prompt: $(jq -r .reviewer.prompt <<< "$A")" ;; esac
FP="$(fake_agent_prompt $'line 1\n  indented 2')"
case "$FP" in *"call the SubagentHandback tool once"*"with \`message\` set to the text between the two marker lines"*) ok "stub prompt: call SubagentHandback with the text as message" ;; *) bad "stub prompt: $FP" ;; esac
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
agent_in implementor 'impl brief' | bash "$HOOKS" agent > /dev/null
assert_eq "one
two" "$(cat "$GR/a.txt")" "agent hook: implementor-1.patch is applied to the worktree, uncommitted"
agent_in implementor 'impl brief 2' | bash "$HOOKS" agent > /dev/null
assert_eq "one
two
three" "$(cat "$GR/a.txt")" "agent hook: implementor-2.patch is a delta on the current worktree"
git -C "$GR" checkout -q a.txt
case "$(cat "$T/h/state/spawns.log")" in *"role=implementor n=1 served=implementor-1.md patch=applied"*) ok "agent hook: the applied patch is logged" ;; *) bad "patch log" ;; esac
agent_in implementor 'impl brief 3' | bash "$HOOKS" agent > /dev/null
assert_eq "one" "$(cat "$GR/a.txt")" "agent hook: a spawn with no patch file changes nothing"
assert_eq "" "$(agent_in general-purpose x | bash "$HOOKS" agent)" "agent hook: another agent type passes through"
assert_eq "" "$(jq -nc '{tool_input:{prompt:"x"}}' | bash "$HOOKS" agent)" "agent hook: no subagent_type passes through"
( unset EVAL_STATE; agent_in researcher x | bash "$HOOKS" agent >/dev/null 2>&1 ); assert_eq 2 "$?" "agent hook: outside a scripted run it denies, loudly"
# a call the gate denies is not counted, served or patched
before_n="$(cat "$T/h/state/count-implementor")"; before_log="$(cat "$T/h/state/spawns.log")"
jq -nc '{tool_input:{subagent_type:"implementor", prompt:"x", model:"opus"}}' | bash "$HOOKS" agent > "$T/o.json"
assert_eq "" "$(cat "$T/o.json")" "agent hook: a harlo role with model is passed on untouched (the gate denies it)"
assert_eq "$before_n" "$(cat "$T/h/state/count-implementor")" "agent hook: a denied call is not counted"
assert_eq "$before_log" "$(cat "$T/h/state/spawns.log")" "agent hook: a denied call is not logged"
assert_eq "one" "$(cat "$GR/a.txt")" "agent hook: a denied call applies no patch"
jq -nc '{agent_type:"reviewer", tool_input:{subagent_type:"researcher", prompt:"x"}}' | bash "$HOOKS" agent > "$T/o.json"
assert_eq "" "$(cat "$T/o.json")" "agent hook: a spawn made inside a role is passed on untouched"
assert_eq 2 "$(cat "$T/h/state/count-researcher")" "agent hook: a spawn made inside a role is not counted"
jq -nc '{agent_type:"lead", tool_input:{subagent_type:"researcher", prompt:"x", model:""}}' | bash "$HOOKS" agent | jq -e .hookSpecificOutput > /dev/null; assert_eq 0 "$?" "agent hook: an empty model, called by the lead, is served"
# parallel spawns: one intact entry each in spawns.log, numbers never reused
rm -rf "$T/h2"; mkdir -p "$T/h2/state" "$T/h2/scripted"
for i in 1 2 3 4 5 6; do printf 'R%s\n' "$i" > "$T/h2/scripted/researcher-$i.md"; done
BIG="$(head -c 6000 /dev/zero | tr '\0' 'b')"
for i in 1 2 3 4 5 6; do ( EVAL_SCRIPTED="$T/h2/scripted" EVAL_STATE="$T/h2/state" agent_in researcher "brief-$i $BIG" | EVAL_SCRIPTED="$T/h2/scripted" EVAL_STATE="$T/h2/state" bash "$HOOKS" agent > /dev/null ) & done; wait
assert_eq 6 "$(grep -c '^=== spawn ' "$T/h2/state/spawns.log")" "parallel spawns: six entries"
assert_eq 6 "$(grep -c '^=== end ===$' "$T/h2/state/spawns.log")" "parallel spawns: six intact entries, none interleaved"
assert_eq "1 2 3 4 5 6" "$(sed -n 's/^=== spawn [0-9]*: role=researcher n=\([0-9]*\) .*/\1/p' "$T/h2/state/spawns.log" | sort -n | tr '\n' ' ' | sed 's/ $//')" "parallel spawns: six different n"
assert_eq 6 "$(awk '/^=== spawn /{h=1; next} /^=== end ===$/{h=0} h && /^brief-[0-9]+ b{6000}$/{c++} END{print c+0}' "$T/h2/state/spawns.log")" "parallel spawns: every brief is whole after its header"
# parallel hooks never reuse a number
rm -rf "$T/par"; for i in 1 2 3 4 5 6; do ( next_count "$T/par" k > "$T/par-$i.out" ) & done; wait
assert_eq "1 2 3 4 5 6" "$(cat "$T"/par-*.out | sort -n | tr '\n' ' ' | sed 's/ $//')" "counter: six parallel callers get six different numbers"

# ---- the Bash hook ----------------------------------------------------------------------------------------
bash_in() { jq -nc --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c, description:"d", timeout:5000}}'; }
O="$(bash_in "$RC /d/x /w" | bash "$HOOKS" bash)"
assert_eq "bash $(printf '%q' "$HOOKS") fake-checks plain" "$(jq -r .hookSpecificOutput.updatedInput.command <<< "$O")" "bash hook: a plain run is replaced by fake-checks plain"
assert_eq "d|5000" "$(jq -r '.hookSpecificOutput.updatedInput | [.description, .timeout] | join("|")' <<< "$O")" "bash hook: the other fields are kept"
assert_eq "bash $(printf '%q' "$HOOKS") fake-checks full" "$(bash_in "$RC --full /d/x /w" | bash "$HOOKS" bash | jq -r .hookSpecificOutput.updatedInput.command)" "bash hook: --full"
assert_eq "" "$(bash_in "$RC --hash /w" | bash "$HOOKS" bash)" "bash hook: --hash alone passes through untouched"
O="$(bash_in "$RC /d/x /w; $RC --hash /w" | bash "$HOOKS" bash)"
assert_eq deny "$(jq -r .hookSpecificOutput.permissionDecision <<< "$O")" "bash hook: plain; --hash is denied"
case "$(jq -r .hookSpecificOutput.permissionDecisionReason <<< "$O")" in *"run run-checks.sh alone"*) ok "bash hook: the reason tells the lead to run it alone" ;; *) bad "reason: $O" ;; esac
assert_eq deny "$(bash_in "git add -A && $RC --full /d/x /w" | bash "$HOOKS" bash | jq -r .hookSpecificOutput.permissionDecision)" "bash hook: git && run-checks --full is denied"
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
assert_eq "diff $REALHASH" "$(bash "$SKILL_DIR/run-checks.sh" --hash "$FR")" "fake checks: the hash is what the real --hash prints"
bash "$HOOKS" fake-checks plain > /dev/null; assert_eq 0 "$?" "fake checks: the 2nd plain call serves checks-2.txt"
assert_eq 1 "$(grep -c '^| row' "$T/h/task/checks.md")" "fake checks: checks.md is rewritten by each call"
bash "$HOOKS" fake-checks plain > /dev/null 2> "$T/err.txt"; assert_eq 2 "$?" "fake checks: past the last file exits 2"
case "$(cat "$T/err.txt")" in *"SCRIPT RAN OUT"*) ok "fake checks: ran-out is said on stderr" ;; *) bad "no ran-out message" ;; esac
OUT="$(bash "$HOOKS" fake-checks full)"; rc=$?
assert_eq 1 "$rc" "fake full: exit code"
assert_eq $'full: 0/1 pass @ diff '"$REALHASH"$'\nbase: part failing on main (also fails on base '"${FBASE:0:12})" "$OUT" "fake full: output, <base12> filled, base note printed"
FM="$(cat "$T/h/task/full.md")"
case "$FM" in *"Source: ## Full check in task.md"$'\nbase: part failing on main (also fails on base '"${FBASE:0:12}"$')\n\n| Part | Check | Result | Exit |\n|---|---|---|---|\n| part | `z` | fail | 1 |\n\n## Failed: part\n\n`z` exit 1, last 20 lines:\n\n```text\n```') ok "fake full: full.md has the Source line, the note, the part row and its Failed section" ;; *) bad "full.md: $FM" ;; esac
bash "$HOOKS" fake-checks full > /dev/null; assert_eq 0 "$?" "fake full: the 2nd call serves full-2.txt"
assert_eq no "$([ -e "$T/h/task/full.md" ] && echo yes || echo no)" "fake full: no rows (full: none) removes full.md"
case "$(cat "$T/h/state/checks.log")" in *"=== checks n=1 served=checks-1.txt ==="*"=== checks n=3 served=ran-out ==="*"=== full n=1 served=full-1.txt ==="*) ok "fake checks: checks.log records every call" ;; *) bad "checks.log: $(cat "$T/h/state/checks.log")" ;; esac
printf 'x\nout\n' > "$T/h/scripted/checks-4.txt"
bash "$HOOKS" fake-checks plain >/dev/null 2>"$T/err.txt"; assert_eq 2 "$?" "fake checks: a first line that is no exit code exits 2"
case "$(cat "$T/err.txt")" in *"not an exit code"*) ok "fake checks: says so" ;; *) bad "err: $(cat "$T/err.txt")" ;; esac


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

echo
echo "test-run-lead: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
