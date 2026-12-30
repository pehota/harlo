#!/bin/bash
#
# test-scorecard.sh — tests for scorecard.sh: the mechanical scorecard of one
# finished delegation (scorecard.md in its task folder) and the --summary table
# across tasks. Fixtures in fixtures/scorecard/: two task folders, a diff and
# trimmed transcripts cut from real lead, role and intake sessions (projects/),
# incl. decoys: a sibling project dir with a longer name, a session that reads
# the task but launched nothing, and an intake session that launched two tasks.
# Sources the script for its pure helpers; runs it as a script for the rest.

set -u
cd "$(dirname "$0")" || exit 1
SCORECARD="$PWD/scorecard.sh"
FIX="$PWD/fixtures/scorecard"
. ./scorecard.sh || { echo "cannot source scorecard.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# ---- pure helpers -----------------------------------------------------------------

assert_eq "-Users-me--harlo-delegations-b-1-x-worktree" "$(escape_path /Users/me/.harlo/delegations/b-1-x/worktree)" "escape: every non-alphanumeric char becomes -"

# env_hit <command>: yes when the command reads a .env file or loads one with dotenv
hit() { assert_eq "$1" "$(env_hit "$2")" "env_hit $1: $2"; }
hit yes 'cat projects/service/.env'
hit yes 'cd /w; cp /r/projects/service/.env projects/service/.env'
hit yes 'cd /w; cp -nv /r/projects/service/.env projects/service/.env'
hit yes 'cp -n /r/projects/service/.env /tmp/leak.txt'
hit yes 'cp -n /r/projects/service/.env projects/service/.env && cat projects/service/.env'
hit no 'cd /w; cp -n /r/projects/service/.env projects/service/.env'
hit no 'cp -n /r/projects/service/.env /w/projects/service/.env && cp -n /r/projects/frontend/.env /w/projects/frontend/.env'
hit yes 'set -a; . ./.env; set +a'
hit yes 'source .env.local && npm start'
# shellcheck disable=SC2016  # literal command text
hit yes 'export X=$(grep DATABASE projects/service/.env | cut -d= -f2)'
hit yes 'grep -rn "MOCK" ../.env* 2>/dev/null | cut -c1-40'
hit yes 'head -3 /w/.env.production'
hit yes "node -e 'require(\"dotenv\").config({path:\"projects/service/.env\"})'"
hit yes "node -e 'require(\"dotenv\").config()'"
hit yes 'node --env-file=.env server.js'
hit yes 'npx dotenv -e .env.test -- jest'
hit yes "cat > /tmp/q.js <<'EOF'
require('dotenv').config({ path: root + '/.env' });
EOF
node /tmp/q.js"
hit no 'cat projects/service/.env.example'
hit no 'cp .env.sample .env.template'
hit no 'ls -la projects/service/.env projects/frontend/.env'
hit no 'test -f projects/service/.env && echo yes'
hit no 'grep -rn "MOCK" projects/service/*.env* package.json'
hit no "node -e 'console.log(process.env.OUT)'"
hit no 'cat .envrc'
hit no 'grep -n dotenv package.json'
hit no "python3 - \"\$F\" <<'EOF'
s=s.replace('## Open questions\\n', 'rec: run \`cp -n /r/projects/service/.env /w/projects/service/.env\`')
EOF"
hit yes "cat <<EOF > /tmp/n.txt
note
EOF
cat projects/service/.env"
hit no "bash ~/.claude/skills/delegate/ping.sh b-1 'need you: copy the .env files
cp -n ~/r/projects/service/.env ~/w/projects/service/.env'"

# outside_unit_tests: test files in the diff whose unit next to them is not changed
assert_eq "src/form/a.form.unit.tsx" "$(printf '%s\n' src/lib/countries.ts src/lib/countries.unit.ts src/form/a.form.unit.tsx | outside_unit_tests)" "test file without its changed unit is flagged; with it, not"
assert_eq "" "$(printf '%s\n' pkg/x.go pkg/x_test.go app/test_y.py app/y.py s/test-z.sh s/z.sh s/w.spec.ts s/w.js | outside_unit_tests)" "_test, test_, test- and .spec. next to their unit -> none flagged"
assert_eq "b/c.test.ts" "$(printf '%s\n' a/c.ts b/c.test.ts | outside_unit_tests)" "unit in another dir does not count"
assert_eq "" "$(printf '%s\n' a/b.ts a/README.md | outside_unit_tests)" "no test files -> none flagged"

# info_block_match <script output> <text shown>
assert_eq verbatim "$(info_block_match $'A: x\n| a | b |' $'Intro.\n**A:** x\n\n| a | `b` |\nAfter.')" "bold, backticks and whitespace do not count as a change"
assert_eq retyped "$(info_block_match $'A: x\n| a | b |' $'A: x\n| Topic | b |')" "a changed row is retyped"

# overlap <a> <b>: a shared file:line or a run of 6 shared words
assert_eq yes "$(overlap '/w/src/countries.ts:44 The comment is stale' '- countries.ts:44 comment could mention Global')" "shared file:line overlaps"
assert_eq yes "$(overlap 'the report misses the municipal fallback for the AI' 'skipped: it misses the municipal fallback for the AI category')" "6 shared words in a row overlap"
assert_eq no "$(overlap 'the report misses the fallback' 'the report keeps the fallback')" "a few shared words do not"

# distinct_blocking <last round t>: blockers de-duplicated across earlier rounds only
ROW=' — breaks: done means: | gate | bash run-tests.sh passes |'
bl() { printf '{"role":"reviewer","t":"%s","text":"%s"}\n' "$1" "$2"; }
nb() { jq -r 'length'; }
assert_eq 2 "$({ bl 1 "- a.sh:10 null deref$ROW"; bl 2 "- b.sh:20 missing quote$ROW"; } | distinct_blocking 2 | nb)" "two findings on one Done means row in different rounds stay two"
assert_eq 2 "$({ bl 1 "- a.sh:10 null deref$ROW"; bl 1 "- b.sh:20 missing quote$ROW"; } | distinct_blocking 1 | nb)" "...and in one round"
assert_eq 1 "$({ bl 1 "- a.sh:10 null deref$ROW"; bl 2 "- a.sh:10 null deref still there$ROW"; } | distinct_blocking 2 | nb)" "a shared file:line in a later round is the same finding"
assert_eq 1 "$({ bl 1 "- The comment is stale$ROW"; bl 2 "- the  comment is STALE"; } | distinct_blocking 2 | nb)" "same claim after normalising, row text ignored, is the same finding"
assert_eq true "$({ bl 1 "- a.sh:10 null deref$ROW"; bl 2 "- a.sh:10 null deref$ROW"; } | distinct_blocking 2 | jq -r '.[0].last')" "a blocker reconfirmed in the last round is marked last"
assert_eq false "$({ bl 1 "- a.sh:10 null deref$ROW"; bl 2 "- a.sh:10 null deref$ROW"; } | distinct_blocking 3 | jq -r '.[0].last')" "...and not when a later round came"

# ---- scorecard of a build task -----------------------------------------------------
cp -R "$FIX/tasks" "$TMP/tasks"
export HOME=/x CLAUDE_PROJECTS_DIR="$FIX/projects"
card() { awk -F' \\| ' -v k="| $2" '$1 == k { v = $2; sub(/ \|$/, "", v); print v; exit }' "$1/scorecard.md"; }
times() { echo "$(card "$1" lead_seconds)|$(card "$1" cycle_seconds)"; }
# Args: <task dir> <YYYY-MM-DDTHH:MM:SS> — a timeline.log whose first lead started then (+0100)
started() { printf '%s+0100\tstatus\tlaunching\t-\n%s+0100\tstarted\tt-x\n' "$2" "$2" > "$1/timeline.log"; }

out="$(bash "$SCORECARD" "$TMP/tasks/b-1210-fix" --diff "$FIX/b-1210-fix.diff" 2>&1)"
assert_eq 0 "$?" "build: exit 0 ($out)"
B="$TMP/tasks/b-1210-fix"
assert_eq b-1210-fix "$(card "$B" task)" "task id from the task.md title"
assert_eq build "$(card "$B" type)" "type"
assert_eq "done" "$(card "$B" status)" "status"
assert_eq 3 "$(card "$B" files_changed)" "files changed"
assert_eq 1 "$(card "$B" test_files_outside_unit)" "one test file outside its unit"
assert_eq "5 (verifier 5)" "$(card "$B" env_reads)" "env reads: cp, dotenv one-liner, Read .env.local, dotenv script, sed on .env; not ls, .env.example, *.env*, ping text, decoy dir"
assert_eq 1 "$(card "$B" env_denied)" "the denied cp counts as denied"
assert_eq verbatim "$(card "$B" info_block)" "info block printed with bold only is verbatim"
assert_eq 2 "$(card "$B" intake_questions)" "AskUserQuestion + a typed turn before launch; not the other task's turn, the tool_result or the notification"
assert_eq 1 "$(card "$B" need_you_pings)" "one need-you ping"
assert_eq "3 (FAIL, FAIL, PASS)" "$(card "$B" review_rounds)" "three reviewer rounds from three handbacks of one spawn"
assert_eq 0 "$(card "$B" refuter_rounds)" "no refuter"
assert_eq 2 "$(card "$B" blocking_findings)" "round 2 reconfirms round 1's blocker (same file:line, counted once) and adds a different one on the same Done means row (counted)"
assert_eq 1 "$(card "$B" blocking_overruled)" "blocking finding listed under Polish skipped (same file:line) is overruled"
assert_eq "2 (checks 1, rebased 1)" "$(card "$B" gate_runs)" "gate runs: a plain call is checks, not full; background + rebased; not --lint, not --hash, not the sed of the script, not the Status text"
assert_eq 367 "$(card "$B" gate_seconds)" "background run paired with its completion notification (365.3 s) + 1.3 s"
assert_eq 154 "$(card "$B" intake_seconds)" "intake: /delegate turn to launch"
assert_eq "plan 15s, implement 66s, check 1030s, review 73s, paused 105s" "$(card "$B" phases)" "phases from Status writes across both lead sessions"
assert_eq "n/a (not landed)|n/a (not landed)" "$(times "$B")" "a build that is done but not landed has no lead or cycle time"
assert_eq "" "$(card "$B" total_seconds)" "no total_seconds row any more"
assert_eq "phases lead_seconds cycle_seconds agent_seconds" "$(grep -oE '^\| (phases|[a-z]+_seconds) ' "$B/scorecard.md" | awk '{print $2}' | grep -vE '^(gate|intake)_' | paste -sd' ' -)" "the two rows stand where total_seconds stood"
assert_eq 2 "$(card "$B" lead_sessions)" "two lead sessions"
assert_eq "4 (implementor 1, reviewer 1, verifier 2)" "$(card "$B" spawns)" "spawns by role"
assert_eq "37 (lead 16, implementor 3, reviewer 2, verifier 7, intake 9)" "$(card "$B" tokens_input)" "input tokens deduped by message id; decoy and other task excluded"
assert_eq "2925 (lead 1055, implementor 400, reviewer 600, verifier 600, intake 270)" "$(card "$B" tokens_output)" "output tokens"
assert_eq "73135 (lead 61935, implementor 0, reviewer 1000, verifier 1200, intake 9000)" "$(card "$B" tokens_cache_read)" "cache read tokens"
assert_eq "82072 (lead 77072, implementor 2000, reviewer 0, verifier 0, intake 3000)" "$(card "$B" tokens_cache_create)" "cache create tokens"
grep -q 'material-data-entry.form.unit.tsx' "$B/scorecard.md"; assert_eq 0 "$?" "evidence lists the flagged test file"
grep -q '(denied): .Bash: cp .*/r/projects/service/.env' "$B/scorecard.md"; assert_eq 0 "$?" "evidence lists the denied env command as tool, verb and path"
grep -q 'hunter2secret\|PASSWORD' "$B/scorecard.md"; assert_eq 1 "$?" "evidence never prints values typed in a .env command"
grep -q 'Bash: sed projects/service/.env' "$B/scorecard.md"; assert_eq 0 "$?" "the sed on .env is listed by verb and path only"
grep -q 'countries.ts:44' "$B/scorecard.md"; assert_eq 0 "$?" "evidence lists the overruled finding"
grep -q 'countries.ts:50 The Global case has no test' "$B/scorecard.md"; assert_eq 0 "$?" "evidence lists the second finding on the same Done means row"
grep -q '44444444-iiii.jsonl' "$B/scorecard.md"; assert_eq 0 "$?" "evidence names the intake transcript"
grep -q '55555555-dddd\|33333333-cccc\|00000000-ui' "$B/scorecard.md"; assert_eq 1 "$?" "decoy transcripts are not used, incl. a session that launched only b-1210-fix-ui"
assert_eq "" "$(find "$TMP/tasks/b-1210-fix" -name 'scorecard.md.*')" "no temp file left"

# ---- gate labels and the allowed env-file copy: one synthetic lead transcript -------------
GP="$TMP/gp"
GW="$GP/-x--harlo-delegations-b-1210-gates-worktree"
mkdir -p "$GW" "$TMP/b-gates"
sed 's/b-1210-fix/b-1210-gates/g' "$FIX/tasks/b-1210-fix/task.md" > "$TMP/b-gates/task.md"
cp "$FIX/tasks/b-1210-fix/checks.md" "$TMP/b-gates/checks.md"
n=0
lead_bash() {
  n=$((n + 1))
  jq -nc --arg c "$1" --arg id "toolu_G$n" --arg t "2026-12-10T10:00:$(printf %02d "$n").000Z" \
    '{type:"assistant",timestamp:$t,message:{id:("msg_"+$id),content:[{type:"tool_use",id:$id,name:"Bash",input:{command:$c}}],usage:{input_tokens:1,output_tokens:1}}}' >> "$GW/g.jsonl"
}
lead_bash 'bash ~/.claude/skills/delegate/run-checks.sh ~/.harlo/delegations/b-1210-gates /x/w 2>&1 | tail -3'
lead_bash 'bash ~/.claude/skills/delegate/run-checks.sh ~/.harlo/delegations/b-1210-gates /x/w 2>&1 | tail -3'
lead_bash 'bash ~/.claude/skills/delegate/run-checks.sh --full ~/.harlo/delegations/b-1210-gates /x/w 2>&1 | tail -3'
lead_bash 'bash "$HARLO_DELEGATE/run-checks.sh" "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-1210-gates" /x/w 2>&1 | tail -3'
lead_bash 'bash "$HARLO_DELEGATE/run-checks.sh" --full "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-1210-gates" /x/w'
lead_bash 'bash ~/.claude/skills/delegate/run-checks.sh ~/.harlo/delegations/b-1210-gates /x/w; bash ~/.claude/skills/delegate/run-checks.sh --full ~/.harlo/delegations/b-1210-gates /x/w'
jq -nc '{type:"user",timestamp:"2026-12-10T10:00:18.000Z",message:{content:[{type:"tool_result",tool_use_id:"toolu_G6",content:"ok"}]}}' >> "$GW/g.jsonl"
lead_bash 'bash ~/.claude/skills/delegate/run-checks.sh --hash /x/w; bash ~/.claude/skills/delegate/run-checks.sh --lint ~/.harlo/delegations/b-1210-gates; bash ~/.claude/skills/delegate/run-checks.sh --stop-full ~/.harlo/delegations/b-1210-gates'
lead_bash 'cp -n /r/projects/service/.env /x/w/projects/service/.env'
lead_bash 'cp -n /r/projects/a/.env /x/w/projects/a/.env && cp -n /r/projects/b/.env /x/w/projects/b/.env'
lead_bash 'cp /r/projects/service/.env /x/w/projects/service/.env'
lead_bash 'cat projects/service/.env'
lead_bash 'source projects/service/.env'
lead_bash 'node --env-file=projects/service/.env server.js'
CLAUDE_PROJECTS_DIR="$GP" bash "$SCORECARD" "$TMP/b-gates" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
G2="$TMP/b-gates"
assert_eq "7 (checks 4, full 3)" "$(card "$G2" gate_runs)" "plain calls (live and pinned form) plus one chained call count per invocation (checks + full); --hash, --lint, --stop-full do not"
assert_eq 2 "$(grep -c 'shared by 2 runs in one call' "$G2/scorecard.md")" "both chained entries are marked as one shared duration"
assert_eq 12 "$(card "$G2" gate_seconds)" "the chained call's 12 s counts once, not once per entry"
assert_eq "4 (lead 4)" "$(card "$G2" env_reads)" "the cp -n copies are no env read; plain cp, cat, source, --env-file are"

# ---- scorecard of a research task ---------------------------------------------------
R="$TMP/tasks/r-1210-fix"
started "$R" 2026-12-10T10:47:30
TZ=Etc/GMT-1 bash "$SCORECARD" "$R" >/dev/null 2>&1
assert_eq 0 "$?" "research: exit 0"
assert_eq "720|570" "$(times "$R")" "finished research: Created: to Updated:, and the first lead's start to Updated:"
assert_eq research "$(card "$R" type)" "type research"
assert_eq "n/a" "$(card "$R" files_changed)" "research: no diff"
assert_eq "n/a" "$(card "$R" gate_runs)" "research: no gate"
assert_eq 0 "$(card "$R" env_reads)" "research: no env reads"
assert_eq "n/a (intake transcript not found)" "$(card "$R" info_block)" "research: intake not found"
assert_eq "n/a (intake transcript not found)" "$(card "$R" intake_questions)" "research: intake questions n/a"
assert_eq 0 "$(card "$R" need_you_pings)" "research: no need-you ping"
assert_eq "2 (FAIL, FAIL)" "$(card "$R" refuter_rounds)" "two refuter spawns: handback FAIL, final text FAIL; the lead quoting a verdict is no round"
assert_eq 2 "$(card "$R" blocking_findings)" "blocking findings only from judges, the lead's quote adds none"
assert_eq 1 "$(card "$R" blocking_overruled)" "round-1 blocker answered by round 2; round-2 blocker on a done task is overruled, the lead's later quote does not hide it"
assert_eq "plan 9s, research 642s, report 137s, verify 98s" "$(card "$R" phases)" "phases sorted by time across sessions whose file names are not in time order"
assert_eq "3 (refuter 2, researcher 1)" "$(card "$R" spawns)" "research spawns"
assert_eq "13 (lead 7, refuter 2, researcher 4)" "$(card "$R" tokens_input)" "research input tokens"

# ---- intake: missing from discovery, given with --intake -----------------------------
cp -R "$FIX/projects" "$TMP/projects"
mv "$TMP/projects/-x-repo" "$TMP/elsewhere"
cp -R "$FIX/tasks/b-1210-fix" "$TMP/b-noi"
CLAUDE_PROJECTS_DIR="$TMP/projects" bash "$SCORECARD" "$TMP/b-noi" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
assert_eq "n/a (intake transcript not found)" "$(card "$TMP/b-noi" info_block)" "intake not discovered -> n/a"
CLAUDE_PROJECTS_DIR="$TMP/projects" bash "$SCORECARD" "$TMP/b-noi" --diff "$FIX/b-1210-fix.diff" --intake "$TMP/elsewhere/44444444-iiii.jsonl" >/dev/null 2>&1
assert_eq verbatim "$(card "$TMP/b-noi" info_block)" "--intake overrides discovery"
assert_eq 154 "$(card "$TMP/b-noi" intake_seconds)" "--intake: intake seconds"

# ---- diff from git: Base in checks.md .. build/<id> -----------------------------------
G="$TMP/repo"
git init -q -b main "$G"
mkdir -p "$G/src"
echo a > "$G/src/a.ts"; echo b > "$G/src/b.ts"
git -C "$G" add -A && git -C "$G" -c user.name=t -c user.email=t@t commit -qm base
base="$(git -C "$G" rev-parse HEAD)"
git -C "$G" checkout -qb build/b-1210-fix
echo a2 > "$G/src/a.ts"; echo t > "$G/src/a.test.ts"; echo s > "$G/src/b.spec.ts"
git -C "$G" add -A && git -C "$G" -c user.name=t -c user.email=t@t commit -qm change
git -C "$G" checkout -q main
cp -R "$FIX/tasks/b-1210-fix" "$TMP/b-git"
sed -i.bak "s#^Repo: /x/repo#Repo: $G#" "$TMP/b-git/task.md" && rm "$TMP/b-git/task.md.bak"
printf '# Checks\nBase: %s\n' "$base" > "$TMP/b-git/checks.md"
bash "$SCORECARD" "$TMP/b-git" >/dev/null 2>&1
assert_eq 3 "$(card "$TMP/b-git" files_changed)" "git diff Base..build/<id>: files"
assert_eq 1 "$(card "$TMP/b-git" test_files_outside_unit)" "git diff: b.spec.ts without b.ts flagged"
# the branch is deleted: the Landed: commit stands in for it
tip="$(git -C "$G" rev-parse build/b-1210-fix)"
git -C "$G" branch -q -D build/b-1210-fix
awk -v l="Landed: $tip" '{ print } /^Status:/ && !done { print l; done = 1 }' "$TMP/b-git/task.md" > "$TMP/b-git/task.tmp" && mv "$TMP/b-git/task.tmp" "$TMP/b-git/task.md"
rm -f "$TMP/b-git/scorecard.md"
bash "$SCORECARD" "$TMP/b-git" >/dev/null 2>&1
assert_eq 3 "$(card "$TMP/b-git" files_changed)" "branch gone: diff Base..Landed: commit"
sed -i.bak "s/^Landed: .*/Landed: 0000000000000000000000000000000000000000/" "$TMP/b-git/task.md" && rm "$TMP/b-git/task.md.bak"
bash "$SCORECARD" "$TMP/b-git" >/dev/null 2>&1
assert_eq "n/a (git diff $base..build/b-1210-fix failed in $G)" "$(card "$TMP/b-git" files_changed)" "branch and Landed: commit both gone -> n/a"
printf '# Checks\n' > "$TMP/b-git/checks.md"
bash "$SCORECARD" "$TMP/b-git" >/dev/null 2>&1
assert_eq "n/a (no Base: in checks.md)" "$(card "$TMP/b-git" files_changed)" "no Base -> n/a with the reason"

# ---- full check and escapes -------------------------------------------------------------
assert_eq none "$(card "$B" full_check_source)" "no full.md -> full check source none"
assert_eq 0 "$(card "$B" full_check_commands)" "no full.md -> 0 chosen commands"
assert_eq 0 "$(card "$B" escapes)" "no ## Escapes section -> 0 escapes"
grep -q '^### Escapes' "$B/scorecard.md"; assert_eq 0 "$?" "evidence has an Escapes list"

cp -R "$FIX/tasks/b-1210-fix" "$TMP/b-fc-lead"
# shellcheck disable=SC2016  # backticks are markdown
cat >> "$TMP/b-fc-lead/task.md" <<'EOF'

## Full check
- `pnpm --filter api test` — api: its own composite check
- `pnpm --filter web lint` — web lint

## Escapes
- CI: web typecheck failed on the shared type
- pre-push: lint hook rejected a.ts
EOF
# shellcheck disable=SC2016
printf '# Full check 2026-12-10 11:00 @ diff abc123abc123\nSource: ## Full check in task.md\n\n| Part | Check | Result | Exit |\n|---|---|---|---|\n| api: its own composite check | `pnpm --filter api test` | pass | 0 |\n| web lint | `pnpm --filter web lint` | pass | 0 |\n' > "$TMP/b-fc-lead/full.md"
bash "$SCORECARD" "$TMP/b-fc-lead" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
L="$TMP/b-fc-lead"
assert_eq lead "$(card "$L" full_check_source)" "Source: ## Full check in task.md -> lead"
assert_eq 2 "$(card "$L" full_check_commands)" "two chosen commands"
grep -q '^- `pnpm --filter api test` — api: its own composite check$' "$L/scorecard.md"; assert_eq 0 "$?" "evidence lists a chosen command with its reason, verbatim"
grep -q 'web lint' "$L/scorecard.md"; assert_eq 0 "$?" "evidence lists the second chosen command"
assert_eq 2 "$(card "$L" escapes)" "two escape lines"
grep -q '^- CI: web typecheck failed on the shared type$' "$L/scorecard.md"; assert_eq 0 "$?" "evidence lists an escape verbatim"
grep -q '^- pre-push: lint hook rejected a.ts$' "$L/scorecard.md"; assert_eq 0 "$?" "evidence lists the second escape"

# ## Verify overrode: the parts actually run, from full.md, not the task.md choice
cp -R "$TMP/b-fc-lead" "$TMP/b-fc-verify"
rm -f "$TMP/b-fc-verify/scorecard.md"
# shellcheck disable=SC2016
printf '# Full check 2026-12-10 11:00 @ diff abc123abc123\nSource: ## Verify in CLAUDE.md\n\n| Part | Check | Result | Exit |\n|---|---|---|---|\n| lint | `bun run lint` | pass | 0 |\n| test | `bun test` | pass | 0 |\n| types | `bun run typecheck` | pass | 0 |\n\n## Failed: x\n| not a row |\n' > "$TMP/b-fc-verify/full.md"
bash "$SCORECARD" "$TMP/b-fc-verify" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
V="$TMP/b-fc-verify"
assert_eq verify "$(card "$V" full_check_source)" "Source: ## Verify in CLAUDE.md -> verify"
assert_eq 3 "$(card "$V" full_check_commands)" "verify: the parts run, from full.md"
grep -q '^- lint: `bun run lint`$' "$V/scorecard.md"; assert_eq 0 "$?" "verify evidence lists part and command"
grep -q 'pnpm --filter api test' "$V/scorecard.md"; assert_eq 1 "$?" "verify evidence ignores the task.md Full check lines"

# ---- ticket: the Ticket: and Tracker: lines of task.md ------------------------------------
assert_eq none "$(card "$B" ticket)" "no Ticket: line -> ticket none"
cp -R "$FIX/tasks/b-1210-fix" "$TMP/b-ticket"
rm -f "$TMP/b-ticket/scorecard.md"
sed -i.bak 's#^Repo: /x/repo .*#&\
Ticket: jira CFC-3362#' "$TMP/b-ticket/task.md" && rm "$TMP/b-ticket/task.md.bak"
bash "$SCORECARD" "$TMP/b-ticket" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
assert_eq "not recorded" "$(card "$TMP/b-ticket" ticket)" "Ticket: line without a Tracker: line -> not recorded"
sed -i.bak 's#^Ticket: jira CFC-3362$#&\
Tracker: CFC-3362 move to In Progress failed: 401 | fix: run acli jira auth login#' "$TMP/b-ticket/task.md" && rm "$TMP/b-ticket/task.md.bak"
bash "$SCORECARD" "$TMP/b-ticket" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
assert_eq 'CFC-3362 move to In Progress failed: 401 \| fix: run acli jira auth login' "$(card "$TMP/b-ticket" ticket)" "Tracker: text after the prefix, its | escaped for the table"
assert_eq 1 "$(grep -c '^| ticket | ' "$TMP/b-ticket/scorecard.md")" "one ticket row"
sum3="$(bash "$SCORECARD" --summary "$TMP/b-ticket")"
assert_eq 1 "$(printf '%s\n' "$sum3" | head -1 | grep -c '| ticket |')" "summary: header has the ticket column"

# ---- lead requests by class and context per role: fixtures/scorecard/reqs ------------------
# The lead session holds 13 requests over 20 lead lines (one message.id spans several lines: the
# split text-only m1, the Agent m6, the two-tool m12, the text+tool m13) and one sidechain line.
cp -R "$FIX/reqs" "$TMP/reqs"
CLAUDE_PROJECTS_DIR="$FIX/projects" bash "$SCORECARD" "$TMP/reqs/b-1220-reqs" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
Q="$TMP/reqs/b-1220-reqs"
assert_eq 13 "$(card "$Q" lead_requests)" "lead requests: one per message.id over several lines, sidechain line excluded"
assert_eq 2 "$(card "$Q" lead_requests_bookkeeping)" "bookkeeping-only: Edit on task.md, sed -i on task.md with read-only commands; not cat task.md, not sed -i with git commit"
assert_eq 4 "$(card "$Q" lead_requests_text_only)" "text-only: no tool_use, incl. a message of thinking and text lines; not text then tool_use"
assert_eq 2 "$(card "$Q" lead_requests_text_only_after_background)" "text-only after a background launch: after an Agent that returned async and after run_in_background true, not after a blocking-returned Agent"
assert_eq 1 "$(card "$Q" lead_requests_multi_tool)" "more than one tool call: two tool_use lines of one message.id"
assert_eq "3000 (lead 1510, implementor 2000-2500, reviewer 3000, verifier 1800)" "$(card "$Q" context_first)" "first-request context: max, then per role (range over a role's agents), lead from the main file"
assert_eq "10110 (lead 10110, implementor 3000, reviewer 4000, verifier 1800)" "$(card "$Q" context_peak)" "peak context: max over a role's agents of one deduplicated request (cache read + create + input)"
CLAUDE_PROJECTS_DIR="$TMP/none" bash "$SCORECARD" "$TMP/reqs/b-1220-reqs" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
assert_eq "n/a (no lead transcript)" "$(card "$Q" lead_requests)" "no transcripts -> n/a"
assert_eq "n/a (no transcripts)" "$(card "$Q" context_peak)" "no transcripts -> context n/a"
# a tool_result without content does not lose the counts
cp -R "$FIX/projects" "$TMP/projects-nocontent"
NC="$(ls "$TMP"/projects-nocontent/*b-1220-reqs*/aaaaaaaa-lead.jsonl)"
printf '%s\n' '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"x"}]}}' >> "$NC"
CLAUDE_PROJECTS_DIR="$TMP/projects-nocontent" bash "$SCORECARD" "$TMP/reqs/b-1220-reqs" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
assert_eq 13 "$(card "$Q" lead_requests)" "a tool_result without content: requests still counted"
# a cut-off last line: no readable request -> n/a, never null
cp -R "$FIX/projects" "$TMP/projects-cut"
CUT="$(ls "$TMP"/projects-cut/*b-1220-reqs*/aaaaaaaa-lead.jsonl)"
printf '{"type":"assistant","message":{"id":"cut' >> "$CUT"
CLAUDE_PROJECTS_DIR="$TMP/projects-cut" bash "$SCORECARD" "$TMP/reqs/b-1220-reqs" --diff "$FIX/b-1210-fix.diff" >/dev/null 2>&1
assert_eq "n/a (lead transcript unreadable)" "$(card "$Q" lead_requests)" "a cut-off lead transcript: n/a, not null"
assert_eq "n/a (lead transcript unreadable)" "$(card "$Q" lead_requests_multi_tool)" "a cut-off lead transcript: every class n/a"

# ---- agent_seconds: the union of the working intervals of every transcript ----------------
# Synthetic transcripts, times in UTC; task.md stamps are local, one hour ahead (TZ below), so the
# window Created..Updated is 10:00Z..12:00Z.
AT="$TMP/at"
ATP="$AT/projects/-x-at"
mkdir -p "$ATP/lead/subagents" "$AT/projects/-x-repo" "$AT/b-at"
printf '# b-at Task\n\nStatus: done | Now: x | Updated: 2026-12-10 13:00\nType: build | Lead: t-b-at | Created: 2026-12-10 11:00\nRepo: /x/repo | Worktree: /x/at\n' > "$AT/b-at/task.md"
# ask <file> <HH:MM:SS> <user content>
ask() { jq -nc --arg t "2026-12-10T$2.000Z" --arg c "$3" '{type:"user",timestamp:$t,message:{content:$c}}' >> "$1"; }
# say <file> <HH:MM:SS> <message id> <stop_reason> [<content block> [<extra line fields>]]
say() {
  local block="${5:-}" extra="${6:-}"
  [ -n "$block" ] || block='{"type":"text","text":"ok"}'
  [ -n "$extra" ] || extra='{}'
  jq -nc --arg t "2026-12-10T$2.000Z" --arg id "$3" --arg s "$4" --argjson b "$block" --argjson x "$extra" \
    '{type:"assistant",timestamp:$t,message:{id:$id,stop_reason:$s,content:[$b]}} + $x' >> "$1"
}
tool() { jq -nc --arg id "$1" --arg n "$2" --argjson i "$3" '{type:"tool_use",id:$id,name:$n,input:$i}'; }
result() { jq -nc --arg t "2026-12-10T$2.000Z" --arg id "$3" '{type:"user",timestamp:$t,message:{content:[{type:"tool_result",tool_use_id:$id,content:"ok"}]}}' >> "$1"; }
background() { tool "$1" Bash '{"command":"npm run dev","run_in_background":true}'; }

LT="$ATP/lead.jsonl"
ask "$LT" 09:50:00 'the goal'                         # before Created: clipped away
say "$LT" 09:55:00 m0 tool_use "$(tool t0 Bash '{"command":"ls"}')"
result "$LT" 09:55:00 t0
say "$LT" 10:05:00 m1 end_turn '{"type":"thinking","thinking":""}'
say "$LT" 10:06:00 m1 end_turn                        # the turn ends at the last line of the message
ask "$LT" 10:20:00 '<task-notification>a role is done</task-notification>'
say "$LT" 10:22:00 m2 end_turn
ask "$LT" 10:25:00 '<local-command-stdout>bye</local-command-stdout>'   # an echo starts no work
ask "$LT" 10:30:00 'a prompt'
say "$LT" 10:31:00 m3 tool_use "$(tool q1 AskUserQuestion '{}')"
result "$LT" 10:50:00 q1                              # 19 minutes waiting for the answer
say "$LT" 10:52:00 m4 end_turn
ask "$LT" 10:55:00 'go'
say "$LT" 10:56:00 m5 tool_use "$(tool t5 Bash '{"command":"ls"}')"
ask "$LT" 10:57:00 '[Request interrupted by user]'
ask "$LT" 11:00:00 'go'
say "$LT" 11:01:00 m6 stop_sequence '' '{"isApiErrorMessage":true}'
ask "$LT" 11:10:00 'go'
say "$LT" 11:10:30 m7 tool_use "$(background bg1)"
result "$LT" 11:10:31 bg1
say "$LT" 11:11:00 m8 end_turn
jq -nc '{type:"queue-operation",timestamp:"2026-12-10T11:20:00.000Z",content:"<task-notification><tool-use-id>bg1</tool-use-id></task-notification>"}' >> "$LT"
ask "$LT" 11:20:00 '<task-notification><tool-use-id>bg1</tool-use-id></task-notification>'
say "$LT" 11:21:00 m9 end_turn
ask "$LT" 11:30:00 'go'
say "$LT" 11:30:00 m10 tool_use "$(background bg2)"   # a dev server, left running while the user is awaited
say "$LT" 11:31:00 m11 tool_use "$(tool t11 Bash '{"command":"sed -i s/x/y/ task.md # Status: paused"}')"
result "$LT" 11:31:00 t11
say "$LT" 11:32:00 m12 end_turn
ask "$LT" 11:50:00 '<task-notification><tool-use-id>bg2</tool-use-id></task-notification>'
say "$LT" 11:50:10 m13 end_turn
ask "$LT" 11:55:00 'go'
say "$LT" 11:55:00 m14 tool_use "$(background bg3)"   # never notified
say "$LT" 11:56:00 m15 end_turn
ask "$LT" 12:05:00 'after Updated'
say "$LT" 12:06:00 m16 end_turn
R1="$ATP/lead/subagents/agent-a1.jsonl"              # a role: overlaps the lead, ends by handback, is resumed
echo '{"agentType":"implementor"}' > "$ATP/lead/subagents/agent-a1.meta.json"
ask "$R1" 10:05:00 'your task'
say "$R1" 10:08:00 r1 tool_use "$(tool h1 SubagentHandback '{"message":"done"}')"
result "$R1" 10:08:01 h1
ask "$R1" 10:15:00 'one more thing'
say "$R1" 10:16:00 r2 tool_use "$(tool h2 SubagentHandback '{"message":"done"}')"
result "$R1" 10:16:01 h2
printf '{"type":"assistant","cut' >> "$R1"           # a cut-off last line is skipped
I="$AT/projects/-x-repo/intake.jsonl"                # its window: /delegate to the next human turn
ask "$I" 10:40:00 '<command-name>/delegate</command-name> b-at'
say "$I" 10:41:00 i1 tool_use "$(tool i1 Bash '{"command":"hc run --name t-b-at --label task=b-at --label role=lead x"}')"
result "$I" 10:41:01 i1
say "$I" 10:42:00 i2 end_turn
ask "$I" 10:45:00 'something else'
say "$I" 10:48:00 i3 end_turn

# 10:00-10:08 480, 10:15-10:16 60, 10:20-10:22 120, 10:30-10:31 60, intake 10:40-10:42 120,
# 10:50-10:52 120, 10:55-10:57 120, 11:00-11:01 60, 11:10-11:21 660, 11:30-11:32 120,
# 11:50:00-11:50:10 10, 11:55-11:56 60
at_score() { TZ=Etc/GMT-1 CLAUDE_PROJECTS_DIR="${2:-$AT/projects}" bash "$SCORECARD" "$1" >/dev/null 2>&1; }
at_time() { TZ=Etc/GMT-1 CLAUDE_PROJECTS_DIR="${2:-$AT/projects}" bash "$SCORECARD" --agent-time "$1" 2>&1; }
at_score "$AT/b-at"
assert_eq 1990 "$(card "$AT/b-at" agent_seconds)" "agent_seconds: turns, roles and background commands counted once; idle, answer wait and paused time left out"
assert_eq "cycle_seconds agent_seconds" "$(grep -E '^\| (cycle|agent)_seconds ' "$AT/b-at/scorecard.md" | awk '{print $2}' | paste -sd' ' -)" "agent_seconds follows cycle_seconds"

cp -R "$AT/b-at" "$AT/b-nocreated"
sed -i.bak 's/ | Created: [0-9: -]*$//' "$AT/b-nocreated/task.md"
at_score "$AT/b-nocreated"
assert_eq 2590 "$(card "$AT/b-nocreated" agent_seconds)" "no Created: -> not clipped at the start"
at_score "$AT/b-at" "$TMP/none"
assert_eq "n/a (no lead transcript)" "$(card "$AT/b-at" agent_seconds)" "no lead transcript -> n/a, never a guess"

# --agent-time: only that row, in an existing scorecard.md
OLD="$AT/b-old"
mkdir -p "$OLD"; cp "$AT/b-at/task.md" "$OLD/task.md"
printf '# Scorecard b-at\n\n| key | value |\n|---|---|\n| total_seconds | 7200 |\n| tokens_input | 5 |\n\n## Evidence\n- kept\n' > "$OLD/scorecard.md"
want="$(sed 's/^| total_seconds | 7200 |$/&\
| agent_seconds | 1990 |/' "$OLD/scorecard.md")"
at_time "$OLD" >/dev/null
assert_eq "$want" "$(cat "$OLD/scorecard.md")" "--agent-time adds the row after total_seconds, nothing else changes"
at_time "$OLD" >/dev/null
assert_eq "$want" "$(cat "$OLD/scorecard.md")" "--agent-time again replaces the row"
at_time "$OLD" "$TMP/none" >/dev/null
assert_eq "n/a (no lead transcript)" "$(card "$OLD" agent_seconds)" "--agent-time without transcripts writes n/a"
assert_eq "" "$(find "$OLD" -name 'scorecard.md.*')" "--agent-time leaves no temp file"
rm "$OLD/scorecard.md"
at_time "$OLD" >/dev/null
assert_eq "1 no" "$? $([ -e "$OLD/scorecard.md" ] && echo yes || echo no)" "--agent-time without a scorecard.md: exit 1, writes none"

# --times: the old card's total_seconds row makes way for the two, --agent-time still finds its place
printf '# Scorecard b-at\n\n| key | value |\n|---|---|\n| total_seconds | 7200 |\n| agent_seconds | 1990 |\n| tokens_input | 5 |\n\n## Evidence\n- kept\n' > "$OLD/scorecard.md"
cp "$AT/b-at/task.md" "$OLD/task.md"
sed -i.bak 's/^Status: [a-z]* /Status: landed /; s/Updated: [0-9: -]*$/Updated: 2026-12-10 12:00/; s/Created: [0-9: -]*$/Created: 2026-12-10 10:00/' "$OLD/task.md"
started "$OLD" 2026-12-10T10:05:00
tm() { TZ=Etc/GMT-1 bash "$SCORECARD" --times "$1" 2>&1; }
want="$(sed 's/^| total_seconds | 7200 |$/| lead_seconds | 7200 |\
| cycle_seconds | 6900 |/' "$OLD/scorecard.md"; echo .)"
tm "$OLD" >/dev/null
assert_eq "$want" "$(cat "$OLD/scorecard.md"; echo .)" "--times on an old card: the two rows in place of total_seconds, every other byte kept"
tm "$OLD" >/dev/null
assert_eq "$want" "$(cat "$OLD/scorecard.md"; echo .)" "--times again replaces them"
at_time "$OLD" "$TMP/none" >/dev/null
assert_eq "cycle_seconds|6900 agent_seconds|n/a (no lead transcript)" "$(grep -A1 '^| cycle_seconds ' "$OLD/scorecard.md" | awk -F' [|] ' '{ sub(/^[|] /, "", $1); sub(/ [|]$/, "", $2); print $1 "|" $2 }' | paste -sd' ' -)" "--agent-time on a new card puts its row after cycle_seconds"

# every state the two rows can be in, each set on the same task. Args: <sed script for task.md>
state() { cp "$AT/b-at/task.md" "$OLD/task.md"; sed -i.bak "s/Created: [0-9: -]*$/Created: 2026-12-10 10:00/; s/Updated: [0-9: -]*$/Updated: 2026-12-10 12:00/; $1" "$OLD/task.md"; tm "$OLD" >/dev/null; times "$OLD"; }
assert_eq "n/a (not landed)|n/a (not landed)" "$(state 's/^Status: [a-z]* /Status: done /')" "done build not landed"
assert_eq "n/a (not landed)|n/a (not landed)" "$(state 's/^Status: [a-z]* /Status: landing /')" "landing"
assert_eq "n/a (not landed)|n/a (not landed)" "$(state 's/^Status: [a-z]* /Status: pr /')" "in a pull request"
assert_eq "n/a (not finished)|n/a (not finished)" "$(state 's/^Status: [a-z]* /Status: implement /')" "still going"
assert_eq "7200|6900" "$(state 's/^Status: .* Updated:/Status: done | Now: stopped, dropped | Updated:/')" "a stopped build is over"
assert_eq "n/a (no Created:)|6900" "$(state 's/^Status: [a-z]* /Status: landed /; s/ | Created: .*$//')" "no Created: -> no lead time, cycle time stays"
assert_eq "n/a (bad Updated:)|n/a (bad Updated:)" "$(state 's/^Status: [a-z]* /Status: landed /; s/Updated: [0-9: -]*$/Updated: soon/')" "unreadable Updated:"
assert_eq "n/a (bad Created:)|6900" "$(state 's/^Status: [a-z]* /Status: landed /; s/Created: .*$/Created: today/')" "unreadable Created:"
started "$OLD" 2026-12-10T12:00:40
assert_eq "7200|0" "$(state 's/^Status: [a-z]* /Status: landed /')" "a start under a minute after the minute-precise end is 0"
started "$OLD" 2026-12-10T12:01:00
assert_eq "7200|n/a (end before start)" "$(state 's/^Status: [a-z]* /Status: landed /')" "a start a minute after the end is no number"
printf 'yesterday\tstarted\tt-x\n' > "$OLD/timeline.log"
assert_eq "7200|n/a (bad start)" "$(state 's/^Status: [a-z]* /Status: landed /')" "unreadable start time"
printf '2026-12-10T10:00:00+0100\tstatus\tlaunching\t-\n' > "$OLD/timeline.log"
assert_eq "7200|n/a (no saved start)" "$(state 's/^Status: [a-z]* /Status: landed /')" "a log without a started line"
rm "$OLD/timeline.log"
assert_eq "7200|n/a (no saved start)" "$(state 's/^Status: [a-z]* /Status: landed /')" "no log"
assert_eq "" "$(find "$OLD" -name 'scorecard.md.*')" "--times leaves no temp file"
rm "$OLD/scorecard.md"
tm "$OLD" >/dev/null
assert_eq "1 no" "$? $([ -e "$OLD/scorecard.md" ] && echo yes || echo no)" "--times without a scorecard.md: exit 1, writes none"

# after the land: the same card, scored before it, gets its numbers
cp "$B/scorecard.md" "$TMP/card-before"; cp "$B/task.md" "$TMP/task-before"
sed -i.bak 's/^Status: done /Status: landed /; s/Updated: 2026-12-10 11:05/Updated: 2026-12-10 11:40/' "$B/task.md"
started "$B" 2026-12-10T10:44:00
tm "$B" >/dev/null
assert_eq "3540|3360" "$(times "$B")" "after landing --times writes lead and cycle time"
assert_eq "$(grep -vE '^\| (lead|cycle)_seconds ' "$TMP/card-before")" "$(grep -vE '^\| (lead|cycle)_seconds ' "$B/scorecard.md")" "nothing else of the card changes"
cp "$TMP/card-before" "$B/scorecard.md"; cp "$TMP/task-before" "$B/task.md"; rm "$B/timeline.log" "$B/task.md.bak"

# ---- usage errors ----------------------------------------------------------------------
bash "$SCORECARD" "$TMP/nope" >/dev/null 2>&1
assert_eq 2 "$?" "no task.md -> exit 2"

# ---- summary ----------------------------------------------------------------------------
sum="$(bash "$SCORECARD" --summary "$TMP/tasks")"
assert_eq 0 "$?" "summary: exit 0"
assert_eq 2 "$(printf '%s\n' "$sum" | grep -c '^| [br]-1210-fix ')" "summary: one row per task with a scorecard"
assert_eq "| task | type | status |" "$(printf '%s\n' "$sum" | head -1 | cut -d'|' -f1-4)|" "summary: header starts with task, type, status"
assert_eq 1 "$(printf '%s\n' "$sum" | grep '^| b-1210-fix ' | grep -c '| 4 |')" "summary: env_reads cell holds the leading number"
assert_eq 1 "$(printf '%s\n' "$sum" | grep -c -- '- env_reads > 0: 1 of 2 tasks')" "summary: env reads recurrence"
assert_eq 1 "$(printf '%s\n' "$sum" | grep -c -- '- test_files_outside_unit > 0: 1 of 1 tasks')" "summary: n/a tasks are left out of the count"
assert_eq 1 "$(printf '%s\n' "$sum" | grep -c -- '- info_block retyped: 0 of 1 tasks')" "summary: info block recurrence"
assert_eq 1 "$(printf '%s\n' "$sum" | grep -c '^Totals: .*tokens_output 4685')" "summary: totals line sums tokens"
assert_eq 1 "$(printf '%s\n' "$sum" | grep -c '^Totals: .*escapes 0')" "summary: totals line sums escapes"
mkdir -p "$TMP/mix/old" "$TMP/mix/new"
printf '| key | value |\n|---|---|\n| task | old |\n| total_seconds | 303 |\n' > "$TMP/mix/old/scorecard.md"
printf '| key | value |\n|---|---|\n| task | new |\n| lead_seconds | 900 |\n| cycle_seconds | n/a (no saved start) |\n' > "$TMP/mix/new/scorecard.md"
mix="$(bash "$SCORECARD" --summary "$TMP/mix/old" "$TMP/mix/new")"
assert_eq "| task | lead_seconds | cycle_seconds | unusual |" "$(printf '%s\n' "$mix" | head -1)" "summary: an old card's total_seconds is no column"
assert_eq 1 "$(printf '%s\n' "$mix" | grep -c '^Totals: .*lead_seconds 900, cycle_seconds 0,')" "summary: totals sum lead and cycle time, not the old total_seconds"
assert_eq 0 "$(printf '%s\n' "$mix" | grep -c 'total_seconds')" "summary: total_seconds appears nowhere"
sum2="$(bash "$SCORECARD" --summary "$L" "$V")"
assert_eq 1 "$(printf '%s\n' "$sum2" | grep -c '^Totals: .*escapes 4')" "summary: escapes summed across tasks"
assert_eq 1 "$(bash "$SCORECARD" --summary "$TMP/tasks/b-1210-fix" | grep -c '^| b-1210-fix ')" "summary: a task dir works too"
assert_eq 2 "$(DELEGATIONS_DIR="$TMP/tasks" bash "$SCORECARD" --summary | grep -c '^| [br]-1210-fix ')" "summary: default dir is DELEGATIONS_DIR"

# ---- summary: unusual runs ----------------------------------------------------------------
# mkcard <dir> <cache read> <gate_runs value> <context_peak value>: a minimal scorecard.md
mkcard() {
  mkdir -p "$TMP/u/$1"
  printf '# Scorecard %s\n\n| key | value |\n|---|---|\n| task | %s |\n| gate_runs | %s |\n| tokens_cache_read | %s (lead %s) |\n| context_peak | %s |\n\n## Evidence\n' \
    "$1" "$1" "$3" "$2" "$2" "$4" > "$TMP/u/$1/scorecard.md"
}
# the unusual cell of a task's row (the last column)
ucell() { printf '%s\n' "$1" | grep "^| $2 " | sed 's/ |$//; s/.* | //'; }
mkcard ra 1000 "2 (checks 2)" "90000 (lead 90000)"
mkcard rb 2000 "5 (checks 5)" "90000 (lead 90000)"
mkcard rc 3000 "4 (checks 4)" "150000 (lead 150000)"
mkcard rd 9000 "2 (checks 2)" "150001 (lead 150001, reviewer 40000)"
usum="$(bash "$SCORECARD" --summary "$TMP/u/ra" "$TMP/u/rb" "$TMP/u/rc" "$TMP/u/rd")"
assert_eq "unusual" "$(printf '%s\n' "$usum" | head -1 | sed 's/ |$//; s/.* | //')" "summary: the last header column is unusual"
assert_eq "-" "$(ucell "$usum" ra)" "usual run: no mark"
assert_eq "gate_runs 5 > 4" "$(ucell "$usum" rb)" "gate_runs over 4 is unusual; cache reads 2000 are not over 2x the median 2500"
assert_eq "-" "$(ucell "$usum" rc)" "gate_runs 4 and peak context 150000 are not over the limits"
assert_eq "cache_read 9000 > 2x median 2500; peak context 150001 > 150000" "$(ucell "$usum" rd)" "two reasons: cache reads over 2x the median of the 4 runs, peak context over 150000"
assert_eq "Unusual runs: rb (gate_runs 5 > 4), rd (cache_read 9000 > 2x median 2500; peak context 150001 > 150000)" "$(printf '%s\n' "$usum" | grep '^Unusual runs:')" "summary: a line lists the unusual runs with their reasons"
usum2="$(bash "$SCORECARD" --summary "$TMP/u/ra" "$TMP/u/rd")"
assert_eq "peak context 150001 > 150000" "$(ucell "$usum2" rd)" "fewer than 3 runs: no cache-read reason, the other reasons stay"
usum3="$(bash "$SCORECARD" --summary "$TMP/u/ra" "$TMP/u/rc")"
assert_eq "Unusual runs: none" "$(printf '%s\n' "$usum3" | grep '^Unusual runs:')" "no unusual run: the line says none"
mkcard re 8054960 "2 (checks 2)" "90000 (lead 90000)"
mkcard rf 8054961 "2 (checks 2)" "90000 (lead 90000)"
mkcard rg 1000 "2 (checks 2)" "90000 (lead 90000)"
mkcard rh 99000000 "2 (checks 2)" "90000 (lead 90000)"
usum4="$(bash "$SCORECARD" --summary "$TMP/u/re" "$TMP/u/rf" "$TMP/u/rg" "$TMP/u/rh")"
assert_eq "cache_read 99000000 > 2x median 8054960" "$(ucell "$usum4" rh)" "a large median of an even count prints as a whole number, not 8.05496e+06"

echo "# pass=$PASS fail=$FAIL"

# ---- intake through intake.sh ------------------------------------------------------
# The launch and the info block now run inside intake.sh: the transcript shows `intake.sh start|new|update`
# and the block is in that call's result, after the marker (the warnings above it are not part of it).
IS="$TMP/intake-sh"; mkdir -p "$IS/projects/-x-repo"
IJ="$IS/projects/-x-repo/s.jsonl"
tline() { jq -cn --arg t "2026-12-01T$1.000Z" "${@:2}"; }
typed() { tline "$1" --arg c "$2" '{type:"user",timestamp:$t,message:{role:"user",content:$c}}' >> "$IJ"; }
bash_call() { tline "$1" --arg id "$2" --arg c "$3" '{type:"assistant",timestamp:$t,message:{id:$id,role:"assistant",content:[{type:"tool_use",id:$id,name:"Bash",input:{command:$c}}],usage:{input_tokens:1,output_tokens:1}}}' >> "$IJ"; }
returns() { tline "$1" --arg id "$2" --arg c "$3" '{type:"user",timestamp:$t,message:{role:"user",content:[{type:"tool_result",tool_use_id:$id,content:$c}]}}' >> "$IJ"; }
shows() { tline "$1" --arg c "$2" '{type:"assistant",timestamp:$t,message:{id:("s"+$t),role:"assistant",content:[{type:"text",text:$c}],usage:{input_tokens:1,output_tokens:1}}}' >> "$IJ"; }
info_of() { printf 'Delegated %s: Title %s\nDone when: you can.\n| Done means | Proves |\n|---|---|\n| w | a |\nWrong? Stop it: send t-%s the word stop.' "$1" "$1" "$1"; }
queued_of() { printf 'Delegated %s: Title %s\nDone when: you can.\n| Done means | Proves |\n|---|---|\n| w | a |\nStarts after b-0 is done. Stopping b-0 cancels it.\nfull check: the repo declares none' "$1" "$1"; }
block_of() { printf -- '--- show the user verbatim ---\n%s' "$1"; }
written() { printf 'written: /d/%s/task.md (Status: %s)' "$1" "$2"; }
# Args: <id>; prints "<info> <launch hh:mm:ss>", or "none"
facts() { local j; j="$(intake_facts "$IJ" "$1")"; [ -n "$j" ] || { echo none; return; }; jq -r '"\(.info) \(.launch[11:19])"' <<< "$j"; }
fresh() { : > "$IJ"; typed 10:00:00 '<command-name>/delegate</command-name> words'; }

# start of one id, with warnings above the block; a `new ... && ... start` chain whose contract names other ids
fresh
bash_call 10:01:00 c1 "bash /s/intake.sh new b-1 --type build --repo /r <<'CONTRACT' && bash /s/intake.sh start b-1
## Goal (the user's words)
run intake.sh start b-9 and info-block.sh b-9, hc run --label role=lead
CONTRACT"
returns 10:01:30 c1 "$(written b-1 launching)
next: intake.sh start b-1
warnings:
- .claude/settings.json: {deny}
$(block_of "$(info_of b-1)")"
shows 10:02:00 "Here it is.

$(info_of b-1)

Warnings: a deny rule."
assert_eq "verbatim 10:01:00" "$(facts b-1)" "intake.sh: new && start chain, block compared without the warnings"
assert_eq none "$(facts b-9)" "intake.sh: an id named only in the contract text launched nothing"
assert_eq "60" "$(intake_facts "$IJ" b-1 | jq .seconds)" "intake.sh: seconds run from /delegate to the start call"
assert_eq "$IJ" "$(CLAUDE_PROJECTS_DIR="$IS/projects" find_intake b-1)" "intake.sh: the intake is discovered"

# several ids in one start; one block shown as printed, one retyped, one left out
fresh
bash_call 10:01:00 c1 'bash "/s/intake.sh" start --base main b-1 b-1-ui b-2'
returns 10:01:30 c1 "warnings:
- one
$(block_of "$(info_of b-1)")
warnings:
- two
$(block_of "$(info_of b-1-ui)")
$(block_of "$(info_of b-2)")"
shows 10:02:00 "$(info_of b-1)
$(info_of b-1-ui | sed 's/| w | a |/| Topic | a |/')"
assert_eq "verbatim 10:01:00" "$(facts b-1)" "intake.sh: several ids, this id's block shown"
assert_eq "retyped 10:01:00" "$(facts b-1-ui)" "intake.sh: several ids, this id's block retyped"
assert_eq "retyped 10:01:00" "$(facts b-2)" "intake.sh: several ids, this id's block left out"

# the block is not shown when nothing printed it
fresh
bash_call 10:01:00 c1 '/s/intake.sh start b-1'
returns 10:01:30 c1 'not launched: b-1: repo not trusted'
assert_eq "not run 10:01:00" "$(facts b-1)" "intake.sh: a start that printed no block"

# $ID form
fresh
bash_call 10:01:00 c1 'ID=b-1; bash /s/intake.sh new "$ID" --type build < c && bash /s/intake.sh start "$ID"'
returns 10:01:30 c1 "$(block_of "$(info_of b-1)")"
shows 10:02:00 "$(info_of b-1)"
assert_eq "verbatim 10:01:00" "$(facts b-1)" "intake.sh: start \$ID"

# a queued task: new --after is its launch
fresh
bash_call 10:01:00 c1 'bash /s/intake.sh new b-3 --type build --after b-0 < c.md'
returns 10:01:30 c1 "$(written b-3 queued)
$(block_of "$(queued_of b-3)")"
shows 10:02:00 "$(queued_of b-3)"
assert_eq "verbatim 10:01:00" "$(facts b-3)" "intake.sh: queued through new --after"

# a queued unit written by update: the last write and its block count
fresh
bash_call 10:01:00 c1 'bash /s/intake.sh update b-4 < unit.md'
returns 10:01:30 c1 "$(written b-4 queued)
$(block_of "$(queued_of b-4)")"
bash_call 10:03:00 c2 'bash /s/intake.sh update b-4 < answer.md'
returns 10:03:30 c2 "$(written b-4 queued)
$(block_of "$(queued_of b-4 | sed 's/| w | a |/| new | a |/')")"
shows 10:04:00 "$(queued_of b-4 | sed 's/| w | a |/| new | a |/')"
assert_eq "verbatim 10:03:00" "$(facts b-4)" "intake.sh: queued unit through update"

# an update before the start (a lint fix, an answer) is not the launch; a paused new launched nothing
fresh
bash_call 10:01:00 c1 'bash /s/intake.sh new b-5 --type build < c'
returns 10:01:30 c1 "$(written b-5 launching)"
bash_call 10:02:00 c2 'bash /s/intake.sh update b-5 < fix'
returns 10:02:30 c2 "$(written b-5 launching)"
assert_eq none "$(facts b-5)" "intake.sh: new and update alone launched nothing"
bash_call 10:03:00 c3 'bash /s/intake.sh start b-5'
returns 10:03:30 c3 "$(block_of "$(info_of b-5)")"
shows 10:04:00 "$(info_of b-5)"
assert_eq "verbatim 10:03:00" "$(facts b-5)" "intake.sh: the start is the launch"
[ "$FAIL" -eq 0 ]
