#!/bin/bash
#
# test-run-role.sh — tests for run-role.sh: case.md parsing, the placeholder fill, the settings merge, the
# case checks, the setup step and the cleanup of a run's worktree. Never calls claude.

set -u
cd "$(dirname "$0")" || exit 1
. ./run-role.sh || { echo "cannot source run-role.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

# ---- case.md parsing (request_field and request_body of dispatch.sh) ----------------------------
printf 'Role: implementor\nRepo: /r/app\nBase: abc123\nSetup: pnpm install\n\nWorktree: <wt>. Task: <deleg>/<id>/task.md.\nSecond line.\n' > "$T/case.md"
assert_eq implementor "$(request_field "$T/case.md" Role)" "case: Role"
assert_eq /r/app "$(request_field "$T/case.md" Repo)" "case: Repo"
assert_eq abc123 "$(request_field "$T/case.md" Base)" "case: Base"
assert_eq "pnpm install" "$(request_field "$T/case.md" Setup)" "case: Setup keeps its spaces"
assert_eq $'Worktree: <wt>. Task: <deleg>/<id>/task.md.\nSecond line.' "$(request_body "$T/case.md")" "case: the brief is everything after the blank line"
printf 'Role: researcher\nRepo: -\n\nbrief\n' > "$T/c2.md"
assert_eq "" "$(request_field "$T/c2.md" Base)" "case: a missing Base is empty"
assert_eq "" "$(request_field "$T/c2.md" Setup)" "case: a missing Setup is empty"

# ---- placeholders and the stub prompt ---------------------------------------------------------------
assert_eq "Worktree: /s/d/x-1/worktree. Task: /s/d/x-1/task.md. /s/d/x-1" \
  "$(fill_placeholders 'Worktree: <wt>. Task: <deleg>/<id>/task.md. <deleg>/<id>' /s/d x-1 /s/d/x-1/worktree)" "placeholders: <deleg>, <id> and <wt> are filled, every occurrence"
assert_eq "no placeholder & here" "$(fill_placeholders 'no placeholder & here' /a b /c)" "placeholders: a brief without any is unchanged"
assert_eq "/a&b/x" "$(fill_placeholders '<deleg>/x' '/a&b' i w)" "placeholders: an & in a path is literal"
printf '# <id> t\n\nLead: t-<id>\nWorktree: <wt>\nBranch: build/<id>\nNo newline at end: <deleg>' > "$T/f.md"
printf 'bin\0<id>\n' > "$T/bin.dat"; mkdir -p "$T/ft/sub"; cp "$T/f.md" "$T/ft/sub/task.md"; cp "$T/bin.dat" "$T/ft/bin.dat"; : > "$T/ft/empty"
fill_tree "$T/ft" /s/d x-1 /s/d/x-1/worktree
assert_eq $'# x-1 t\n\nLead: t-x-1\nWorktree: /s/d/x-1/worktree\nBranch: build/x-1\nNo newline at end: /s/d' "$(cat "$T/ft/sub/task.md")" "fill tree: every placeholder in a nested text file"
assert_eq "$(printf 'bin\0<id>\n' | od -c)" "$(od -c < "$T/ft/bin.dat")" "fill tree: a binary file is untouched"
assert_eq "0" "$(wc -c < "$T/ft/empty" | tr -d ' ')" "fill tree: an empty file stays empty"
assert_eq "x<id>y" "$(replace_all 'x<id>y' '<zz>' q)" "replace: no needle, no change"
assert_eq 'a"b"a"b"' "$(replace_all 'a<id>a<id>' '<id>' '"b"')" "replace: quotes in the replacement stay as they are, every occurrence"
p="$(stub_prompt researcher 'THE BRIEF')"
assert_eq 'Spawn the researcher subagent (Agent tool, subagent_type "researcher") with exactly the brief below, then reply with its return verbatim and nothing else. Do no other work.' "$(printf '%s\n' "$p" | sed -n 1p)" "stub prompt: the fixed first line"
assert_eq "THE BRIEF" "$(printf '%s\n' "$p" | sed -n 3p)" "stub prompt: the brief follows after a blank line"

# ---- the stub command: the launch of a real lead (SKILL.md step 8) -----------------------------------------
HOOKS="$(cd "$SKILL_DIR" && pwd -P)/git-hooks"
stub_command implementor /t/task PROMPT '{"s":1}' U1
CMD=" ${STUB_CMD[*]} "
case "$CMD" in *" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$HOOKS "*) ok "stub command: an implementor carries the push fence" ;; *) bad "no fence: $CMD" ;; esac
case "$CMD" in *" --add-dir=/t/task "*) ok "stub command: an implementor gets --add-dir=<task folder>" ;; *) bad "no add-dir: $CMD" ;; esac
case "$CMD" in *" claude -p PROMPT --settings {\"s\":1} --session-id U1 "*) ok "stub command: the claude line" ;; *) bad "claude line: $CMD" ;; esac
assert_eq "env" "${STUB_CMD[0]}" "stub command: env first, so the fence is in the claude process"
for r in reviewer verifier; do
  stub_command $r /t/task PROMPT '{}' U3 "PATH=/n/bin:$PATH"
  CMD=" ${STUB_CMD[*]} "
  case "$CMD" in *" PATH=/n/bin:"*" GIT_CONFIG_VALUE_0=$HOOKS "*" --add-dir=/t/task "*) ok "stub command: a $r carries the push fence, add-dir and the Node" ;; *) bad "$r launch: $CMD" ;; esac
done
stub_command refuter /t/task PROMPT '{}' U4
case " ${STUB_CMD[*]} " in *core.hooksPath*|*--add-dir*) bad "a refuter got a fence or add-dir" ;; *) ok "stub command: a refuter has no fence and no add-dir" ;; esac
stub_command researcher /t/task PROMPT '{}' U2
CMD=" ${STUB_CMD[*]} "
case "$CMD" in *core.hooksPath*|*--add-dir*) bad "a researcher got a fence or add-dir: $CMD" ;; *) ok "stub command: a researcher has no fence and no add-dir" ;; esac
assert_eq "env HARLO_DELEGATE=$(cd "$SKILL_DIR" && pwd -P) claude -p" "${STUB_CMD[*]:0:4}" "stub command: a researcher gets the harness env, then claude -p"

# ---- the repo's Node: one assignment for Setup, the stub and the checks -------------------------------------------
mkdir -p "$T/nodes/v26.13.1/bin" "$T/nrepo"; printf 'v26.13.1\n' > "$T/nrepo/.nvmrc"; printf '#!/bin/sh\n' > "$T/nodes/v26.13.1/bin/node"; chmod +x "$T/nodes/v26.13.1/bin/node"
NA="$(NODE_VERSION_ROOTS="$T/nodes" node_assignment "$T/nrepo")"
assert_eq "PATH=$T/nodes/v26.13.1/bin:$PATH" "$NA" "node: the assignment holds the repo's Node bin first, the old PATH after it"
assert_eq "" "$(NODE_VERSION_ROOTS="$T/nodes" node_assignment "$T/repo")" "node: a repo without .nvmrc gives no assignment"
assert_eq "" "$(node_assignment -)" "node: no repo gives no assignment"
stub_command implementor /t/task PROMPT '{}' U1 "$NA"
CMD=" ${STUB_CMD[*]} "
case "$CMD" in *" PATH=$T/nodes/v26.13.1/bin:"*" claude -p PROMPT "*) ok "node: the implementor stub carries the PATH assignment" ;; *) bad "stub has no node PATH: $CMD" ;; esac
assert_eq env "${STUB_CMD[0]}" "node: env is still first"
stub_command implementor /t/task PROMPT '{}' U1 ""
case " ${STUB_CMD[*]} " in *" PATH="*) bad "empty assignment leaked a PATH" ;; *) ok "node: an empty assignment adds no PATH" ;; esac
mkdir -p "$T/nwt"
assert_eq "$T/nodes/v26.13.1/bin" "$(in_worktree "$T/nwt" "$NA" bash -c 'echo "${PATH%%:*}"')" "node: in_worktree (checks, setup) runs with the repo's Node first on PATH"
assert_eq "$(cd -P "$T/nwt" && pwd -P)" "$(in_worktree "$T/nwt" "" bash -c 'pwd -P')" "node: in_worktree runs in the worktree, also with no assignment"

# ---- case checks -------------------------------------------------------------------------------------
assert_eq "" "$(case_problem researcher - '' no)" "case check: a researcher without Repo or Base is fine"
assert_eq "" "$(case_problem researcher /r abc yes)" "case check: a researcher with Base and a repo is fine"
assert_eq "" "$(case_problem implementor /r abc yes)" "case check: an implementor with Base and a repo is fine"
case "$(case_problem implementor /r '' yes)" in *Base*) ok "case check: an implementor needs Base" ;; *) bad "implementor without Base passed" ;; esac
case "$(case_problem researcher - abc no)" in *Repo*) ok "case check: Base needs a repo" ;; *) bad "Base without a repo passed" ;; esac
case "$(case_problem implementor /nope abc no)" in *Repo*) ok "case check: Base needs a repo that is a directory" ;; *) bad "Base with a missing repo passed" ;; esac
case "$(case_problem researcher - '' no 'pnpm install')" in *Setup*) ok "case check: Setup without Base is refused" ;; *) bad "Setup without Base passed" ;; esac
assert_eq "" "$(case_problem researcher /r abc yes 'pnpm install')" "case check: Setup with Base is fine"
case "$(case_problem planner /r abc yes)" in *Role*) ok "case check: another role is refused" ;; *) bad "role planner passed" ;; esac
for r in reviewer verifier; do
  assert_eq "" "$(case_problem $r /r abc yes '' yes)" "case check: a $r with Base, a repo and defect.patch is fine"
  case "$(case_problem $r /r '' yes '' yes)" in *Base*) ok "case check: a $r needs Base" ;; *) bad "$r without Base passed" ;; esac
  case "$(case_problem $r /r abc yes '' no)" in *defect.patch*) ok "case check: a $r needs defect.patch" ;; *) bad "$r without defect.patch passed" ;; esac
  case "$(case_problem $r /r abc yes)" in *defect.patch*) ok "case check: a $r with no patch argument counts as missing" ;; *) bad "$r with an unset patch flag passed" ;; esac
done
assert_eq "" "$(case_problem refuter - '' no)" "case check: a refuter without Repo or Base is fine"
assert_eq "" "$(case_problem refuter /r abc yes)" "case check: a refuter with Base and a repo is fine"
case "$(case_problem refuter - abc no)" in *Repo*) ok "case check: a refuter's Base needs a repo" ;; *) bad "refuter Base without a repo passed" ;; esac
assert_eq "" "$(case_problem implementor /r abc yes '' no)" "case check: an implementor needs no defect.patch"
assert_eq yes "$(is_build_role reviewer && is_build_role verifier && is_build_role implementor && echo yes)" "roles: reviewer, verifier and implementor are build roles"
assert_eq no "$(is_build_role researcher || is_build_role refuter || echo no)" "roles: researcher and refuter are not"
assert_eq yes "$(is_judge_role reviewer && is_judge_role verifier && echo yes)" "roles: reviewer and verifier are judges"
assert_eq no "$(is_judge_role implementor || is_judge_role refuter || echo no)" "roles: an implementor and a refuter are not judges"
assert_eq yes "$(reads_lead_checks reviewer && echo yes)" "lead checks: a reviewer gets them"
assert_eq no "$(reads_lead_checks verifier || reads_lead_checks refuter || reads_lead_checks implementor || echo no)" "lead checks: a verifier, refuter and implementor do not"
assert_eq diff.patch "$(change_file implementor)" "change file: an implementor's is diff.patch"
assert_eq edits.patch "$(change_file reviewer)" "change file: a reviewer's is edits.patch"
assert_eq /t/worktree "$(role_cwd implementor /t)" "cwd: an implementor runs in the worktree"
assert_eq /t/worktree "$(role_cwd reviewer /t)" "cwd: a reviewer runs in the worktree"
assert_eq /t/worktree "$(role_cwd verifier /t)" "cwd: a verifier runs in the worktree"
assert_eq /t "$(role_cwd researcher /t)" "cwd: a researcher runs in the task folder, also with a worktree"
assert_eq /t "$(role_cwd refuter /t)" "cwd: a refuter runs in the task folder, also with a worktree"
printf '# t\n\n## Done means\n\n| a | b |\n' > "$T/with.md"; printf '# t\n\n## Plan\n' > "$T/without.md"
has_done_means "$T/with.md"; assert_eq 0 "$?" "checks: a task.md with a Done means section gets run-checks"
has_done_means "$T/without.md"; assert_eq 1 "$?" "checks: a task.md without one does not"

# ---- the settings merge --------------------------------------------------------------------------------
S="$(eval_settings "$LEAD_SETTINGS")"
assert_eq default "$(jq -r .outputStyle <<< "$S")" "settings: outputStyle default"
assert_eq "$(jq -c '.hooks.PreToolUse' "$LEAD_SETTINGS")" "$(jq -c '.hooks.PreToolUse[:2]' <<< "$S")" "settings: the lead's PreToolUse hooks stay first, unchanged"
assert_eq 3 "$(jq '.hooks.PreToolUse | length' <<< "$S")" "settings: one hook entry is added"
assert_eq "Bash|Read|Grep|Glob|Edit|Write $PWD/deny-real-delegations.sh" "$(jq -r '.hooks.PreToolUse[2] | [.matcher, .hooks[0].command] | join(" ")' <<< "$S")" "settings: the eval deny hook, by absolute path"
assert_eq "$(jq -c '.hooks.SessionStart, .hooks.Notification, .autoCompactEnabled' "$LEAD_SETTINGS")" "$(jq -c '.hooks.SessionStart, .hooks.Notification, .autoCompactEnabled' <<< "$S")" "settings: the lead's other hooks and keys are kept"
printf '{"outputStyle":"Explanatory"}' > "$T/base.json"
assert_eq default "$(eval_settings "$T/base.json" | jq -r .outputStyle)" "settings: the base's output style is overridden with default"

# ---- cleanup: this run's detached worktree goes, another id's stays -----------------------------------------
REPO="$T/repo"
git init -q "$REPO" && git -C "$REPO" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
BASE="$(git -C "$REPO" rev-parse HEAD)"
mkdir -p "$T/d/x-1" "$T/d/x-2"
git -C "$REPO" worktree add -q --detach "$T/d/x-1/worktree" "$BASE"
git -C "$REPO" worktree add -q --detach "$T/d/x-2/worktree" "$BASE"
SCRATCH="$T/scratch"; mkdir -p "$SCRATCH"
CUR_REPO="$REPO"; CUR_IDS="x-1"; CUR_DELEG="$T/d"
abort_cleanup
assert_eq yes "$([ ! -d "$T/d/x-1/worktree" ] && echo yes)" "abort cleanup: this run's worktree is gone"
assert_eq yes "$([ -d "$T/d/x-2/worktree" ] && echo yes)" "abort cleanup: another id's worktree stays"
assert_eq yes "$([ ! -e "$T/scratch" ] && echo yes)" "abort cleanup: the scratch dir is removed"

# ---- the diff of the role's change: only what changed after the setup -----------------------------------------
W="$T/dw"; git -C "$REPO" worktree add -q --detach "$W" "$BASE"
printf 'ignored\n' > "$W/.gitignore"; git -C "$W" add .gitignore; git -C "$W" -c user.email=t@t -c user.name=t commit -qm ig
SNAPBASE="$(git -C "$W" rev-parse HEAD)"
echo lock > "$W/setup-made.txt"; echo junk > "$W/ignored"
SNAP="$(snapshot_tree "$W")"
echo change > "$W/role-made.txt"; echo more >> "$W/.gitignore"
D="$(diff_since "$W" "$SNAP")"
case "$D" in *role-made.txt*) ok "diff: a file the role made (untracked) is in" ;; *) bad "role file missing: $D" ;; esac
case "$D" in *".gitignore"*) ok "diff: a tracked file the role changed is in" ;; *) bad "tracked change missing: $D" ;; esac
case "$D" in *setup-made.txt*) bad "diff holds a file the setup made: $D" ;; *) ok "diff: a file the setup made is not in" ;; esac
assert_eq "$(git -C "$REPO" stash list | wc -l | tr -d ' ')" 0 "diff: no stash is made"
assert_eq "$SNAPBASE" "$(git -C "$W" rev-parse HEAD)" "diff: HEAD is not moved"

# ---- the planted defect of a judge: branch build/<id> at Base, the patch committed, Base on main ---------------
JR="$T/jrepo"; git init -q -b main "$JR"
echo one > "$JR/a.txt"; git -C "$JR" add a.txt; git -C "$JR" -c user.email=t@t -c user.name=t commit -qm base
JBASE="$(git -C "$JR" rev-parse HEAD)"
echo two >> "$JR/a.txt"; git -C "$JR" -c user.email=t@t -c user.name=t commit -qam later
JMAIN="$(git -C "$JR" rev-parse HEAD)"
printf 'diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1,2 @@\n one\n+bug\n' > "$T/ok.patch"
printf 'diff --git a/a.txt b/a.txt\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-nothere\n+x\n' > "$T/bad.patch"
mkdir -p "$T/jd/j-1" "$T/jd/j-2" "$T/jd/j-3" "$T/jd/j-4"
SHA="$(plant_defect "$JR" "$T/jd/j-1/worktree" j-1 "$JBASE" "$T/ok.patch")"; rc=$?
assert_eq 0 "$rc" "defect: a patch that applies succeeds"
assert_eq "$(git -C "$T/jd/j-1/worktree" rev-parse HEAD)" "$SHA" "defect: the printed sha is the commit on top"
assert_eq build/j-1 "$(git -C "$T/jd/j-1/worktree" branch --show-current)" "defect: the worktree is on branch build/<id>"
assert_eq "$JBASE" "$(git -C "$T/jd/j-1/worktree" rev-parse HEAD~1)" "defect: the commit sits directly on Base"
assert_eq "one
bug" "$(cat "$T/jd/j-1/worktree/a.txt")" "defect: the patch content is in the worktree"
assert_eq "" "$(git -C "$T/jd/j-1/worktree" status --porcelain)" "defect: the worktree is clean after the commit"
assert_eq "eval Update the code" "$(git -C "$T/jd/j-1/worktree" log -1 --format='%an %s')" "defect: fixed neutral identity and message"
assert_eq "$JBASE" "$(git -C "$T/jd/j-1/worktree" merge-base HEAD main)" "defect: merge-base HEAD main is Base, so the reviewer's diff is the patch"
assert_eq "$JMAIN" "$(git -C "$JR" rev-parse main)" "defect: local main is not moved"
mkdir -p "$T/jh"; printf '#!/bin/sh\nexit 1\n' > "$T/jh/pre-commit"; chmod +x "$T/jh/pre-commit"
git -C "$JR" config core.hooksPath "$T/jh"
plant_defect "$JR" "$T/jd/j-2/worktree" j-2 "$JBASE" "$T/ok.patch" >/dev/null 2>&1; assert_eq 0 "$?" "defect: a failing pre-commit hook does not stop the commit"
printf '#!/bin/sh\necho "[build/branch-prefix]" >> "$1"\n' > "$T/jh/prepare-commit-msg"
printf '#!/bin/sh\ntouch "%s/post-commit-ran"\n' "$T" > "$T/jh/post-commit"
chmod +x "$T/jh/prepare-commit-msg" "$T/jh/post-commit"
mkdir -p "$T/jd/j-5"; plant_defect "$JR" "$T/jd/j-5/worktree" j-5 "$JBASE" "$T/ok.patch" >/dev/null 2>&1
assert_eq "Update the code" "$(git -C "$T/jd/j-5/worktree" log -1 --format=%B | sed '/^$/d')" "defect: a prepare-commit-msg hook does not change the neutral message"
assert_eq no "$([ -e "$T/post-commit-ran" ] && echo yes || echo no)" "defect: a post-commit hook does not run"
git -C "$JR" worktree remove --force "$T/jd/j-5/worktree"; git -C "$JR" branch -qD build/j-5
mkdir -p "$T/jd/j-6"; plant_defect "$JR" "$T/jd/j-6/worktree" j-6 "$JBASE" "$T/ok.patch" "feat(a): add the thing" >/dev/null 2>&1
assert_eq "feat(a): add the thing" "$(git -C "$T/jd/j-6/worktree" log -1 --format=%B | sed '/^$/d')" "defect: a given Commit message is the commit's message"
git -C "$JR" worktree remove --force "$T/jd/j-6/worktree"; git -C "$JR" branch -qD build/j-6
git -C "$JR" config --unset core.hooksPath
plant_defect "$JR" "$T/jd/j-3/worktree" j-3 "$JBASE" "$T/bad.patch" 2>"$T/err.txt" >/dev/null; assert_eq 1 "$?" "defect: a patch that does not apply fails"
case "$(cat "$T/err.txt")" in *"does not apply"*) ok "defect: the failure says the patch does not apply" ;; *) bad "no message: $(cat "$T/err.txt")" ;; esac
# a branch off main's side branch: Base not an ancestor of main
git -C "$JR" checkout -q -b side "$JBASE"; echo s > "$JR/s.txt"; git -C "$JR" add s.txt; git -C "$JR" -c user.email=t@t -c user.name=t commit -qm side
SIDE="$(git -C "$JR" rev-parse HEAD)"; git -C "$JR" checkout -q main
plant_defect "$JR" "$T/jd/j-4/worktree" j-4 "$SIDE" "$T/ok.patch" 2>"$T/err.txt" >/dev/null; assert_eq 1 "$?" "defect: a Base that is not an ancestor of main fails"
case "$(cat "$T/err.txt")" in *"ancestor of"*main*) ok "defect: the guard names main" ;; *) bad "no guard message: $(cat "$T/err.txt")" ;; esac
assert_eq no "$([ -e "$T/jd/j-4/worktree" ] && echo yes || echo no)" "defect: the guard fails before anything is made"
assert_eq "" "$(git -C "$JR" for-each-ref refs/heads/build/j-4)" "defect: no branch is made by a failed guard"
cleanup_run "$JR" "j-1 j-2 j-3 j-4"
assert_eq "" "$(git -C "$JR" for-each-ref --format='%(refname:short)' refs/heads/build)" "defect: cleanup_run removes the build/<id> branches"
assert_eq no "$([ -d "$T/jd/j-1/worktree" ] && echo yes || echo no)" "defect: cleanup_run removes the worktree"

# ---- setup: runs in the worktree, reports its exit code ----------------------------------------------------------
mkdir -p "$T/wt"
assert_eq 0 "$(run_setup "$T/wt" "" 'pwd -P > here.txt' "$T/setup.txt")" "setup: exit 0"
assert_eq "$(cd -P "$T/wt" && pwd -P)" "$(cat "$T/wt/here.txt")" "setup: runs in the worktree"
assert_eq 3 "$(run_setup "$T/wt" "" 'echo boom; exit 3' "$T/setup.txt")" "setup: a failing command reports its exit code"
assert_eq boom "$(cat "$T/setup.txt")" "setup: the output is kept"

echo
echo "test-run-role: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
