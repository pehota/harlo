#!/bin/bash
#
# test-run-intake.sh — tests for run-intake.sh: the reach check (no cwd inside or above the sealed
# folder) and the cleanup decision (only what a run created). Pure functions only; never calls claude.

set -u
cd "$(dirname "$0")" || exit 1
. ./run-intake.sh || { echo "cannot source run-intake.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}
reaches() { path_reaches "$@" && echo yes || echo no; }

# ---- the reach check ---------------------------------------------------------------------
assert_eq yes "$(reaches /x/sealed /x/sealed)" "reach: equal"
assert_eq yes "$(reaches /x/sealed /x/sealed/)" "reach: equal, trailing slash on the path"
assert_eq yes "$(reaches /x/sealed/ /x/sealed)" "reach: equal, trailing slash on QT_DIR"
assert_eq yes "$(reaches /x/sealed /x/sealed/a/b)" "reach: inside"
assert_eq yes "$(reaches /x/sealed /x)" "reach: above"
assert_eq yes "$(reaches /x/sealed /)" "reach: the root is above"
assert_eq yes "$(reaches /x/sealed/ /x/)" "reach: above, trailing slashes"
assert_eq yes "$(reaches / /x/y)" "reach: everything is inside the root"
assert_eq no "$(reaches /x/sealed /x/sealed-2)" "reach: a sibling with the same prefix is not inside"
assert_eq no "$(reaches /x/sealed-2 /x/sealed)" "reach: the sibling the other way round"
assert_eq no "$(reaches /x/sealed /y/z)" "reach: unrelated"
assert_eq no "$(reaches /x/sealed /xy)" "reach: a prefix of the name is not above"

# the check as a whole: QT_DIR unset refuses, a clean set of cwds passes
out="$(QT_DIR='' check_reach /w/harlo /w/repo 2>&1)"; rc=$?
assert_eq 2 "$rc" "check_reach: QT_DIR unset exits 2"
case "$out" in *QT_DIR*) ok "check_reach: the message names QT_DIR" ;; *) bad "check_reach message: $out" ;; esac
QT_DIR=/x/sealed check_reach /w/harlo /w/repo >/dev/null 2>&1; assert_eq 0 "$?" "check_reach: clean cwds pass"
out="$(QT_DIR=/x/sealed check_reach /w/harlo /x/sealed/case 2>&1)"; rc=$?
assert_eq 2 "$rc" "check_reach: an intake cwd inside refuses"
case "$out" in *"/x/sealed/case"*) ok "check_reach: the message names the cwd" ;; *) bad "check_reach message: $out" ;; esac
QT_DIR=/x/sealed check_reach /x /w/repo >/dev/null 2>&1; assert_eq 2 "$?" "check_reach: the runner's cwd above refuses"

# ---- the cleanup decision ----------------------------------------------------------------
ids="1214-fix-login-1 1214-fix-login-2"
wts=$'/r/main\n/h/.harlo/delegations/1214-fix-login-1/worktree\n/h/.harlo/delegations/1214-fix-login-3/worktree\n/h/.harlo/delegations/1214-fix-login-2/worktree\n/h/other/1214-fix-login-1/notworktree'
brs=$'main\nbuild/1214-fix-login-1\nbuild/1214-fix-login-3\nbuild/1214-fix-login-10\nbuild/1214-fix-login-2\nfeature/build/1214-fix-login-1'
assert_eq $'/h/.harlo/delegations/1214-fix-login-1/worktree\n/h/.harlo/delegations/1214-fix-login-2/worktree' "$(owned_worktrees "$ids" "$wts")" "cleanup: only the worktrees of this run's ids"
assert_eq $'build/1214-fix-login-1\nbuild/1214-fix-login-2' "$(owned_branches "$ids" "$brs")" "cleanup: only the build/<id> branches of this run's ids"
assert_eq "" "$(owned_worktrees "" "$wts")" "cleanup: no ids, no worktree"
assert_eq "" "$(owned_branches "" "$brs")" "cleanup: no ids, no branch"

# ---- the task id and the transcript path -----------------------------------------------------
assert_eq "1214-fix-login-2" "$(run_id 1214-fix-login 2)" "run id: base and run number"
run_id 1214-abcdefghijklmnopqr 10 >/dev/null 2>&1; assert_eq 1 "$?" "run id: refuses a name over the 32-character terminal limit"
assert_eq "-Users-me-Work-my-repo" "$(transcript_dir_name /Users/me/Work/my.repo)" "transcript dir: every non-alphanumeric is a -"

# ---- the void decision ---------------------------------------------------------------------
T="$(mktemp -d)"; REPO="$T/repo"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/sub"
printf 'nothing here\n' > "$T/main.jsonl"
assert_eq no "$(void_of "$T/main.jsonl" "$T/sub" /q/sealed /q/sealed2)" "void: no hit is no"
printf 'read /q/sealed/a.md\n' > "$T/main.jsonl"
assert_eq yes "$(void_of "$T/main.jsonl" "$T/sub" /real/q/sealed /q/sealed)" "void: a hit of the raw value is yes"
assert_eq yes "$(void_of "$T/main.jsonl" "$T/sub" /q/sealed /nope)" "void: a hit of the canonical value is yes"
printf 'nothing here\n' > "$T/main.jsonl"; printf 'cat /q/sealed/x\n' > "$T/sub/agent-1.jsonl"
assert_eq yes "$(void_of "$T/main.jsonl" "$T/sub" /q/sealed)" "void: a hit only in a subagent transcript is yes"
assert_eq unknown "$(void_of "$T/missing.jsonl" "$T/sub" /q/sealed)" "void: a missing main transcript is unknown, never no"

# ---- the real delegations folder named by a tool call ---------------------------------------------
# A tool_use line (id <id>) and, optionally, its tool_result line (is_error true: the hook denied it).
tool() { printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"%s","name":"Bash","input":{"command":"%s"}}]}}\n' "${2:-t1}" "$1"; }
result() { printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":"x"}]}}\n' "$1" "$2"; }
H=/home/me
real_hit() { printf '%s\n' "$1" > "$T/real.jsonl"; void_real "$T/real.jsonl" "$T/nosub" "$H"; }
assert_eq yes "$(real_hit "$(tool 'grep -ril x ~/.harlo/delegations/')")" "real folder: the literal ~ path in a tool call is void"
assert_eq yes "$(real_hit "$(tool 'ls /home/me/.harlo/delegations/')")" "real folder: the expanded home path in a tool call is void"
assert_eq yes "$(real_hit "$(tool 'ls $HOME/.harlo/delegations')")" "real folder: a literal \$HOME path read is void"
assert_eq yes "$(real_hit "$(tool 'ls ${HOME}/.harlo/delegations')")" "real folder: a literal \${HOME} path read is void"
assert_eq no "$(real_hit "$(tool 'grep -ril x \"${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/\"')")" "real folder: the DELEGATIONS_DIR form is not void"
assert_eq no "$(real_hit "$(tool 'ls $HOME/.harlo/delegations' t9; result t9 true)")" "real folder: the same call denied by the hook (is_error) is not void"
assert_eq yes "$(real_hit "$(tool 'ls $HOME/.harlo/delegations' t9; result t9 false)")" "real folder: the same call with a normal result is void"
assert_eq yes "$(real_hit "$(tool 'ls $HOME/.harlo/delegations' t9; tool 'ls ~/.harlo/delegations' t8; result t9 true)")" "real folder: a denied call does not excuse another call"
assert_eq no "$(real_hit '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"ls \"${DELEGATIONS_DIR:-$HOME/.harlo/delegations}\"","description":"List tasks in ~/.harlo/delegations"}}]}}')" "real folder: the path only in a Bash description (the hook allows it) is not void"
assert_eq no "$(real_hit '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Write","input":{"file_path":"/tmp/x","content":"see ~/.harlo/delegations"}}]}}')" "real folder: the path only in Write content is not void"
assert_eq yes "$(real_hit '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Read","input":{"file_path":"/home/me/.harlo/delegations/a/task.md"}}]}}')" "real folder: a Read file_path is void"
assert_eq no "$(real_hit '{"type":"user","message":{"content":"the skill names ~/.harlo/delegations and /home/me/.harlo/delegations"}}')" "real folder: the path in a message that is not a tool call is not void"
mkdir -p "$T/nosub2"; tool 'cat ~/.harlo/delegations/x' > "$T/nosub2/agent-1.jsonl"; printf '{}\n' > "$T/real.jsonl"
assert_eq yes "$(void_real "$T/real.jsonl" "$T/nosub2" "$H")" "real folder: a subagent's tool call counts"

# ---- the deny hook's decision ----------------------------------------------------------------------
named() { names_real_delegations "$1" "$H" && echo yes || echo no; }
assert_eq yes "$(named 'ls ~/.harlo/delegations')" "hook: ~ form is denied"
assert_eq yes "$(named 'ls $HOME/.harlo/delegations')" "hook: \$HOME form is denied"
assert_eq yes "$(named 'ls ${HOME}/.harlo/delegations')" "hook: \${HOME} form is denied"
assert_eq yes "$(named 'ls /home/me/.harlo/delegations/x')" "hook: the absolute real home form is denied"
assert_eq yes "$(named 'ls "$HOME"/.harlo/delegations')" "hook: the quote-closed \$HOME form is denied"
assert_eq yes "$(named 'ls "${HOME}"/.harlo/delegations')" "hook: the quote-closed \${HOME} form is denied"
assert_eq yes "$(named 'ls "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}" ~/.harlo/delegations')" "hook: a real path next to the default form is denied"
assert_eq no "$(named 'ls "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/x"')" "hook: the default form is allowed"
assert_eq no "$(named 'ls "${DELEGATIONS_DIR:-/home/me/.harlo/delegations}"')" "hook: the default form with an absolute default is allowed"
assert_eq no "$(named 'ls /other/.harlo/delegations')" "hook: another home is not the real folder"
assert_eq no "$(named 'ls /tmp/x')" "hook: an unrelated command is allowed"
assert_eq "default Bash|Read|Grep|Glob|Edit|Write $PWD/deny-real-delegations.sh" "$(eval_settings | jq -r '[.outputStyle, .hooks.PreToolUse[0].matcher, .hooks.PreToolUse[0].hooks[0].command] | join(" ")')" "settings: output style default and the hook by absolute path"
INTAKE_SETTINGS="$(eval_settings)" intake_command p
assert_eq "$(eval_settings)" "${INTAKE_CMD[$(( ${#INTAKE_CMD[@]} - 3 ))]}" "settings: intake_command carries the eval settings"
hook_in() { printf '%s' "$1" | HOME="$H" bash ./deny-real-delegations.sh 2>"$T/hook.err"; echo "$?"; }
assert_eq 2 "$(hook_in '{"tool_name":"Bash","tool_input":{"command":"cat ~/.harlo/delegations/a/task.md"}}')" "hook: Bash naming the real folder exits 2"
case "$(cat "$T/hook.err")" in *'${DELEGATIONS_DIR:-$HOME/.harlo/delegations}'*) ok "hook: the reason names the default form" ;; *) bad "hook reason: $(cat "$T/hook.err")" ;; esac
assert_eq 2 "$(hook_in '{"tool_name":"Read","tool_input":{"file_path":"/home/me/.harlo/delegations/a/task.md"}}')" "hook: Read of a real path exits 2"
assert_eq 2 "$(hook_in '{"tool_name":"Grep","tool_input":{"pattern":"x","path":"~/.harlo/delegations"}}')" "hook: Grep path exits 2"
assert_eq 2 "$(hook_in '{"tool_name":"Glob","tool_input":{"pattern":"$HOME/.harlo/delegations/*/task.md"}}')" "hook: Glob pattern exits 2"
assert_eq 2 "$(hook_in '{"tool_name":"Write","tool_input":{"file_path":"/home/me/.harlo/delegations/a","content":"x"}}')" "hook: Write path exits 2"
assert_eq 2 "$(hook_in '{"tool_name":"Bash","tool_input":{"command":"ls \"$HOME\"/.harlo/delegations"}}')" "hook: the quote-closed form in a Bash command exits 2"
assert_eq 0 "$(printf 'not json' | HOME="$H" bash ./deny-real-delegations.sh 2>"$T/hook.err"; echo "$?")" "hook: a jq failure fails open (exit 0)"
case "$(cat "$T/hook.err")" in *"eval guard is off"*) ok "hook: a jq failure warns that the eval guard is off" ;; *) bad "hook jq warning: $(cat "$T/hook.err")" ;; esac
assert_eq 0 "$(printf '{}' | PATH=/nonexistent HOME="$H" /bin/bash ./deny-real-delegations.sh 2>"$T/hook.err"; echo "$?")" "hook: jq missing fails open (exit 0)"
case "$(cat "$T/hook.err")" in *"eval guard is off"*) ok "hook: jq missing warns that the eval guard is off" ;; *) bad "hook missing-jq warning: $(cat "$T/hook.err")" ;; esac
assert_eq 0 "$(hook_in '{"tool_name":"Bash","tool_input":{"command":"ls \"${DELEGATIONS_DIR:-$HOME/.harlo/delegations}\""}}')" "hook: the default form exits 0"
assert_eq 0 "$(hook_in '{"tool_name":"Write","tool_input":{"file_path":"/tmp/x","content":"~/.harlo/delegations"}}')" "hook: file content is not checked, only paths and commands"

# ---- the trap cleanup: removes this run's worktree and branch and the scratch dir, nothing else ----
git init -q "$REPO" && git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
mkdir -p "$T/d/1214-x-1" "$T/d/1214-x-9"
git -C "$REPO" worktree add -q -b build/1214-x-1 "$T/d/1214-x-1/worktree"
git -C "$REPO" worktree add -q -b build/1214-x-9 "$T/d/1214-x-9/worktree"
SCRATCH="$T/scratch"; mkdir -p "$SCRATCH"
CUR_REPO="$REPO"; CUR_IDS="1214-x-1"
abort_cleanup
assert_eq "" "$(git -C "$REPO" for-each-ref --format='%(refname:short)' refs/heads/build | grep -Fx build/1214-x-1)" "abort cleanup: this run's branch is gone"
assert_eq yes "$([ ! -d "$T/d/1214-x-1/worktree" ] && echo yes)" "abort cleanup: this run's worktree is gone"
assert_eq build/1214-x-9 "$(git -C "$REPO" for-each-ref --format='%(refname:short)' refs/heads/build)" "abort cleanup: another id's branch stays"
assert_eq yes "$([ -d "$T/d/1214-x-9/worktree" ] && echo yes)" "abort cleanup: another id's worktree stays"
assert_eq yes "$([ ! -e "$T/scratch" ] && echo yes)" "abort cleanup: the scratch dir is removed"
abort_cleanup; assert_eq 0 "$?" "abort cleanup: nothing in flight is a no-op"

# ---- cleanup by the repo the intake found: Repo: - in the Request, the repo in the task.md ------------
REPO2="$T/repo2"
git init -q "$REPO2" && git -C "$REPO2" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$REPO2" worktree add -q -b build/1214-y-1 "$T/d/1214-y-1/worktree"
git -C "$REPO2" worktree add -q -b build/1214-y-2 "$T/d/1214-y-2/worktree"
mkdir -p "$T/deleg/1214-y-1"
printf '# 1214-y-1 t\n\nRepo: %s | Worktree: %s/d/1214-y-1/worktree\n' "$REPO2" "$T" > "$T/deleg/1214-y-1/task.md"
assert_eq "$REPO2" "$(run_repos - "$T/deleg")" "run repos: Repo - plus the task.md's repo"
assert_eq "$REPO2" "$(run_repos "$REPO2" "$T/deleg")" "run repos: a repo named twice is listed once"
assert_eq "$REPO"$'\n'"$REPO2" "$(run_repos "$REPO" "$T/deleg")" "run repos: the Request's repo, then the task.md's"
cleanup_all - "$T/deleg" 1214-y-1
assert_eq build/1214-y-2 "$(git -C "$REPO2" for-each-ref --format='%(refname:short)' refs/heads/build)" "cleanup_all: Repo - run: this id's branch in the task.md repo is gone, another id's stays"
assert_eq yes "$([ -d "$T/d/1214-y-2/worktree" ] && echo yes)" "cleanup_all: another id's worktree stays"
# a worktree whose folder is already gone keeps its branch checked out until pruned
rm -rf "$T/d/1214-y-2"
cleanup_all "$REPO2" "$T/deleg" 1214-y-2
assert_eq "" "$(git -C "$REPO2" for-each-ref --format='%(refname:short)' refs/heads/build)" "cleanup_all: a worktree folder already gone does not keep its branch"

# ---- a split run: every task folder is copied and cleaned, the Stub header swaps split.sh ----------------
REPO3="$T/repo3"
git init -q "$REPO3" && git -C "$REPO3" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
mkdir -p "$T/sd/1214-s-1" "$T/sd/1214-s-2" "$T/sd/1214-s-3" "$T/sd/.watch"
git -C "$REPO3" worktree add -q -b build/1214-s-2 "$T/sd/1214-s-2/worktree"
git -C "$REPO3" worktree add -q -b build/1214-s-3 "$T/sd/1214-s-3/worktree"
printf '{"ids":{}}\n' > "$T/sd/1214-s-1/split.json"
printf '# 1214-s-2 t\n' > "$T/sd/1214-s-2/task.md"; printf '# 1214-s-3 t\n' > "$T/sd/1214-s-3/task.md"
: > "$T/sd/.split-cycle-once"
assert_eq $'1214-s-1\n1214-s-2\n1214-s-3' "$(run_ids "$T/sd" 1214-s-1)" "run ids: the given id first, then every other task folder, no dotted entry"
assert_eq "1214-s-1" "$(run_ids "$T/nosuchdir" 1214-s-1)" "run ids: an intake that wrote nothing leaves the given id"
DELEGATIONS_DIR="$T/sd" copy_tasks "$T/res" "$(run_ids "$T/sd" 1214-s-1 | paste -sd' ' -)"
assert_eq yes "$([ -f "$T/res/1214-s-1/split.json" ] && [ -f "$T/res/1214-s-2/task.md" ] && [ -f "$T/res/1214-s-3/task.md" ] && echo yes)" "copy_tasks: every unit's folder and split.json are copied"
assert_eq yes "$([ ! -e "$T/res/1214-s-2/worktree" ] && echo yes)" "copy_tasks: a worktree is not copied"
cleanup_all "$REPO3" "$T/sd" "$(run_ids "$T/sd" 1214-s-1 | paste -sd' ' -)"
assert_eq "" "$(git -C "$REPO3" for-each-ref --format='%(refname:short)' refs/heads/build)" "cleanup of all ids: every unit's branch is gone"
assert_eq yes "$([ ! -d "$T/sd/1214-s-2/worktree" ] && [ ! -d "$T/sd/1214-s-3/worktree" ] && echo yes)" "cleanup of all ids: every unit's worktree is gone"

# the stub: first call is a cyclic-plan error and writes nothing, later calls are the real split.sh
mkdir -p "$T/sp"
out="$(DELEGATIONS_DIR="$T/sp" bash ./split-cycle-once.sh "$T/none.json" 1214-x 2>&1)"; rc=$?
assert_eq "1 error: depends_on has a cycle" "$rc $out" "stub: the first call exits 1 with the cycle error"
assert_eq "" "$(ls "$T/sp")" "stub: the first call writes nothing"
out="$(DELEGATIONS_DIR="$T/sp" bash ./split-cycle-once.sh "$T/none.json" 1214-x 2>&1)"; rc=$?
case "$out" in *"error: depends_on has a cycle"*) bad "stub: the second call still reports the cycle" ;; *) ok "stub: the second call is the real split.sh ($rc: ${out%%$'\n'*})" ;; esac
assert_eq 2 "$rc" "stub: the second call exits as split.sh does for a missing plan"

# the Request headers: Stub sets HARLO_SPLIT for the run, no Stub leaves it unset
printf 'Repo: -\nStub: split-cycle-once\n\nbody\n' > "$T/req-stub.md"
assert_eq "split-cycle-once" "$(request_field "$T/req-stub.md" Stub)" "request: the Stub header is read"
assert_eq "$PWD/split-cycle-once.sh" "$(HARLO_SPLIT=x; stub_env "$T/req-stub.md"; printf '%s' "${HARLO_SPLIT-}")" "stub_env: HARLO_SPLIT is the stub script"
assert_eq "" "$(HARLO_SPLIT=x; printf 'Repo: -\n\nbody\n' > "$T/req-plain.md"; stub_env "$T/req-plain.md"; printf '%s' "${HARLO_SPLIT-}")" "stub_env: no Stub header leaves HARLO_SPLIT unset"

# ---- the intake-split cases ----------------------------------------------------------------------------
for c in no-split independent contract research-first synthesize overlap invalid-repair; do
  f="cases/intake-split/requests/$c.md"
  assert_eq yes "$([ -n "$(request_field "$f" Repo)" ] && [ -n "$(request_body "$f")" ] && echo yes)" "case $c: a Repo header and a body"
  grep -q "^## $c\$\|^| $c |" cases/intake-split/expected.md && ok "case $c: listed in expected.md" || bad "case $c: missing from expected.md"
done
assert_eq "split-cycle-once" "$(request_field cases/intake-split/requests/invalid-repair.md Stub)" "case invalid-repair: asks for the cycle stub"
assert_eq 7 "$(ls cases/intake-split/requests | wc -l | tr -d ' ')" "cases: exactly the seven of task-graph.md section 6"

# ---- the runner's noun in the messages ----------------------------------------------------------------------
mkdir -p "$T/home/.claude"; printf '{"outputStyle":"Explanatory"}' > "$T/home/.claude/settings.json"
case "$(HOME="$T/home" EVAL_SUBJECT=intake warn_output_style 2>&1)" in *"(the intake overrides it)"*) ok "messages: the intake's own wording" ;; *) bad "output style warning: $(HOME="$T/home" EVAL_SUBJECT=intake warn_output_style 2>&1)" ;; esac

# ---- a refused intake ---------------------------------------------------------------------------
printf "You've hit your 5-hour limit. Resets at 6pm\n" > "$T/out-limit"; printf 'all done\n' > "$T/out-ok"
assert_eq ok "$(run_verdict 0 "$T/out-ok")" "verdict: exit 0 is ok"
assert_eq invalid "$(run_verdict 1 "$T/out-ok")" "verdict: a non-zero exit is invalid"
assert_eq limit "$(run_verdict 1 "$T/out-limit")" "verdict: a usage-limit message stops the runner"
assert_eq limit "$(run_verdict 0 "$T/out-limit")" "verdict: the limit message counts at any exit code"

# ---- EVAL_SKILL_DIR: the intake runs on the given skill folder through a scratch plugin ----------------
mkdir -p "$T/skill-src"; : > "$T/skill-src/SKILL.md"
assert_eq "/delegate Id: a | Repo: -" "$(unset EVAL_SKILL_DIR; skill_prompt "/delegate Id: a | Repo: -")" "skill: unset keeps the installed skill's prompt"
assert_eq "/harlo-eval:delegate Id: a | Repo: -" "$(EVAL_SKILL_DIR="$T/skill-src" skill_prompt "/delegate Id: a | Repo: -")" "skill: set calls the plugin's skill"
assert_eq "/harlo-eval:delegate resume Id: a" "$(EVAL_SKILL_DIR="$T/skill-src" skill_prompt "/delegate resume Id: a")" "skill: a resume prompt too"
make_skill_plugin "$T/skill-src" "$T/plug"
assert_eq "harlo-eval" "$(jq -r .name "$T/plug/.claude-plugin/plugin.json")" "plugin: manifest name"
assert_eq "$T/skill-src/SKILL.md" "$(readlink "$T/plug/skills/delegate")/SKILL.md" "plugin: skills/delegate points at EVAL_SKILL_DIR"
INTAKE_SETTINGS="$(eval_settings)" intake_command "$(EVAL_SKILL_DIR="$T/skill-src" skill_prompt "/delegate Id: a")" --plugin-dir "$T/plug"
case " ${INTAKE_CMD[*]} " in *" -p /harlo-eval:delegate Id: a --plugin-dir $T/plug "*) ok "command: prompt and --plugin-dir are in the intake command" ;; *) bad "command: ${INTAKE_CMD[*]}" ;; esac

echo
echo "test-run-intake: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
