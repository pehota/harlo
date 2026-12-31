#!/bin/bash
#
# test-dispatch.sh — tests for dispatch.sh: the Request parsers, the id rules and the prompts (pure),
# then the script itself against a temp INTAKE_DIR and DELEGATIONS_DIR with a stub `hc` on PATH that
# logs its calls. Never touches a real hc session. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
HERE="$PWD"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export DELEGATIONS_DIR="$TMP/deleg" INTAKE_DIR="$TMP/q" HARLO_LEADS_SESSION="scratch-leads"
mkdir -p "$DELEGATIONS_DIR"
. ./dispatch.sh || { echo "cannot source dispatch.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# ---- slug rule -----------------------------------------------------------------------
assert_eq "fix-login" "$(slug_of "Fix the login")" "slug: lowercased, filler words dropped, spaces to -"
assert_eq "fix-login-redirect" "$(slug_of "Fix the login redirect loop on Safari after SSO.")" "slug: at most 18 characters (hc names are at most 32), trimmed of -"
assert_eq "hello-world" "$(slug_of "  Hello,   World!! ")" "slug: runs of non-alphanumerics are one -, ends trimmed"
assert_eq "x-y-z" "$(slug_of 'x/y\z')" "slug: every non-alphanumeric is a -"
assert_eq "task" "$(slug_of "!!! ???")" "slug: nothing left is task"
assert_eq "caf" "$(slug_of "café")" "slug: non-ASCII letters are non-alphanumerics"
assert_eq "line-one-line-two" "$(slug_of $'line one\nline two')" "slug: newlines are non-alphanumerics too"
assert_eq 18 "$(slug_of "$(printf 'abcdefghij%.0s' 1 2 3 4 5)" | wc -c | tr -d ' ' | awk '{print $1-1}')" "slug: 18 characters at most"
assert_eq "the-and-of" "$(slug_of "the and of")" "slug: when every word is filler the first words are used"
assert_eq "do-it" "$(slug_of "Do it")" "slug: filler-only fallback keeps the words"
body="Research only, no code changes. How do invites work in cp-hub? List every place that sends one."
assert_eq "invites-work-cp-hu" "$(slug_of "$body")" "slug: filler dropped, then cut to the cap"
assert_eq "invites-work-cp-hub-list-every-place-sends-one" "$(SLUG_MAX=99 slug_of "$body")" "slug: uncut, the kept words are the real ones (research only no code changes how do in that are dropped)"
assert_eq "invites-work-cp-hub" "$(SLUG_MAX=19 slug_of "${body%%\?*}")" "slug: the example reads invites-work-cp-hub"
for w in research only no not the a an how "do" does what why please can could you i we our my to of in on for and or is are it this that change changes code; do
  [ "$(slug_of "$w zebra")" = "zebra" ] || bad "slug: $w is a filler word"
done
ok "slug: every filler word is dropped (the list in one place)"
assert_eq "yes" "$([ $(( 7 + $(id_base "$(printf 'x%.0s' $(seq 1 99))" 1213 | wc -c) - 1 + 2 )) -le 32 ] && echo yes)" "the longest intake name, with a -2 suffix, fits hc's 32 characters"

# ---- id base and free id ---------------------------------------------------------------
assert_eq "1213-who-owns-pcf-doc" "$(id_base "Who owns the PCF doc" 1213)" "id base: <MMDD>-<slug>, no r-/b- prefix (the intake decides the type)"
assert_eq "1213-fix-login" "$(id_base "Fix login" 1213)" "id base: the same for any words"
LIVE_NAMES=""
assert_eq "b-1213-x" "$(free_id b-1213-x)" "free id: nothing in the way"
mkdir -p "$DELEGATIONS_DIR/b-1213-x"
assert_eq "b-1213-x-2" "$(free_id b-1213-x)" "free id: a task folder takes the id, -2"
mkdir -p "$DELEGATIONS_DIR/b-1213-x-2"
assert_eq "b-1213-x-3" "$(free_id b-1213-x)" "free id: -2 taken too, -3"
LIVE_NAMES=$'intake-b-1213-y\nintake-b-1213-y-2'
assert_eq "b-1213-y-3" "$(free_id b-1213-y)" "free id: live intake-<id> terminals take ids too"
LIVE_NAMES="intake-b-1213-yy"
assert_eq "b-1213-y" "$(free_id b-1213-y)" "free id: a longer live name does not collide"
LIVE_NAMES=""

# ---- Request parsers and prompts -------------------------------------------------------------
printf 'Type: build\nRepo: /w/app\nSource: board\nCreated: 2026-12-13 17:15\n\nFix the login.\n\nSecond paragraph.\n' > "$TMP/r-new.md"
printf 'Type: research\nSource: cli\nCreated: x\n\nwho owns it\n' > "$TMP/r-norepo.md"
printf 'Type: build\nId: b-1213-fix-login\nRepo: /w/app\nAnswer: yes\nSource: board\nCreated: x\n\nkeep the cookie\n' > "$TMP/r-answer.md"
printf 'Type: build\nId: b-1213-fix-login\nRepo: /w/app\nSource: board\nCreated: x\n\n-\n' > "$TMP/r-retry.md"
assert_eq "/w/app" "$(request_field "$TMP/r-new.md" Repo)" "request_field reads a header value"
assert_eq "" "$(request_field "$TMP/r-norepo.md" Repo)" "request_field of an absent header is empty"
assert_eq "" "$(request_field "$TMP/r-new.md" Fix)" "request_field never reads the body"
printf 'Role: implementor\nSetup: pnpm install\n\nbrief\n' > "$TMP/r-setup.md"
assert_eq "pnpm install" "$(request_field "$TMP/r-setup.md" Setup)" "request_field keeps the spaces inside a value"
assert_eq $'Fix the login.\n\nSecond paragraph.' "$(request_body "$TMP/r-new.md")" "request_body is everything after the blank line, verbatim"
assert_eq $'/delegate Id: 1213-x | Repo: /w/app\n\nFix the login.\n\nSecond paragraph.' "$(intake_prompt "$TMP/r-new.md" 1213-x)" "prompt, new task: Id and Repo, no Type (a Type: header in the file is ignored)"
assert_eq $'/delegate Id: 1213-y | Repo: -\n\nwho owns it' "$(intake_prompt "$TMP/r-norepo.md" 1213-y)" "prompt, new task without a repo: Repo: -"
printf 'Repo: /w/app\nUnblocks: b-1213-blocked\nSource: cli\nCreated: x\n\nFix the dependency.\n' > "$TMP/r-unblocks.md"
assert_eq $'/delegate Id: 1213-z | Repo: /w/app | Unblocks: b-1213-blocked\n\nFix the dependency.' "$(intake_prompt "$TMP/r-unblocks.md" 1213-z)" "prompt, new task that unblocks another: Unblocks: after the Repo"
assert_eq $'/delegate resume Id: b-1213-fix-login\n\nkeep the cookie' "$(intake_prompt "$TMP/r-answer.md" b-1213-fix-login)" "prompt, answer: resume Id and the answer verbatim"
mkdir -p "$DELEGATIONS_DIR/b-1213-fix-login"
printf '# b-1213-fix-login t\n\nStatus: paused | Now: can'"'"'t launch: x\n\n## Goal (the user'"'"'s words)\nFix the login redirect loop\non Safari.\n\n## Done when\nsoon\n' > "$DELEGATIONS_DIR/b-1213-fix-login/task.md"
assert_eq $'/delegate Id: b-1213-fix-login | Repo: /w/app\n\nFix the login redirect loop\non Safari.' "$(intake_prompt "$TMP/r-retry.md" b-1213-fix-login)" "prompt, retry: the words are read again from the task's Goal section"
rm -rf "$DELEGATIONS_DIR/b-1213-fix-login" "$DELEGATIONS_DIR/b-1213-x" "$DELEGATIONS_DIR/b-1213-x-2"

# ---- the script, with a stub hc ------------------------------------------------------------------
export STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/bin"
cat > "$TMP/bin/hc" <<'STUBHC'
#!/bin/bash
echo "$HC_SESSION $*" >> "$STUB/calls"
case "$1" in
  ls)
    [ -f "$STUB/ls.fail" ] && { echo "hc: no server" >&2; exit 1; }
    if [ -f "$STUB/live.json" ]; then cat "$STUB/live.json"; else echo '{"terminals":[]}'; fi ;;
  run)
    [ -f "$STUB/run.fail" ] && { echo "hc: name taken" >&2; exit 1; }
    [ -f "$STUB/run.failfirst" ] && { rm -f "$STUB/run.failfirst"; echo "hc: first fails" >&2; exit 1; }
    n=$(ls "$STUB"/run.*.txt 2>/dev/null | wc -l | tr -d ' ')
    printf '%s\n' "$@" > "$STUB/run.$n.txt" ;;
esac
exit 0
STUBHC
chmod +x "$TMP/bin/hc"

run() { PATH="$TMP/bin:$PATH" bash "$HERE/dispatch.sh" "$@"; }
reset() { rm -rf "$INTAKE_DIR" "$STUB"/* "$DELEGATIONS_DIR"; mkdir -p "$INTAKE_DIR" "$DELEGATIONS_DIR"; : > "$STUB/calls"; }
runs() { ls "$STUB"/run.*.txt 2>/dev/null | wc -l | tr -d ' '; }
queued() { ls "$INTAKE_DIR"/*.md 2>/dev/null | xargs -n1 basename 2>/dev/null | paste -sd, -; }
in_sent() { ls "$INTAKE_DIR/sent"/*.md 2>/dev/null | xargs -n1 basename 2>/dev/null | paste -sd, -; }
add() { printf '%s' "$2" > "$INTAKE_DIR/$1"; }
live_json() {  # <n> live intake terminals
  local i first=yes out='{"terminals":['
  for i in $(seq 1 "$1"); do [ "$first" = yes ] || out="$out,"; first=no; out="$out{\"name\":\"intake-live-$i\",\"state\":\"live\"}"; done
  echo "$out]}" > "$STUB/live.json"
}
last_run() { cat "$STUB/run.$(( $(runs) - 1 )).txt"; }
today="$(date +%m%d)"

reset
run; assert_eq 0 "$?" "empty queue: exit 0"
assert_eq "" "$(cat "$STUB/calls")" "empty queue: no hc call at all"

reset; add 20261213-100000-1.md $'Repo: '"$TMP"$'\nUnblocks: b-1213-blocked\nSource: cli\n\nFix the dependency'
run; assert_eq 0 "$?" "a Request with Unblocks: dispatches"
assert_eq 1 "$(runs)" "it starts one intake"
case "$(last_run | sed -n '/^-p$/,/^--permission-mode$/p' | sed '1d;$d' | head -1)" in "/delegate Id: $today-fix-dependency | Repo: $TMP | Unblocks: b-1213-blocked") ok "the link reaches the intake prompt" ;; *) bad "the link reaches the intake prompt: $(last_run | sed -n '/^-p$/,/^--settings$/p' | sed '1d;$d' | head -1)" ;; esac
assert_eq "" "$(queued)" "and leaves the queue"

reset; add 20261213-100000-1.md $'Type: build\nRepo: '"$TMP"$'\nSource: board\nCreated: x\n\nFix the login'
run; assert_eq 0 "$?" "one Request: exit 0"
assert_eq 1 "$(runs)" "one Request starts one intake"
args="$(last_run | paste -sd' ' -)"
case "$args" in "run --bg --no-parent --name intake-$today-fix-login --label task=$today-fix-login --label role=intake --cwd $TMP env HARLO_PING=board "*" claude -p /delegate Id: $today-fix-login | Repo: $TMP "*) ok "the intake line: name, labels, cwd = the Repo, env HARLO_PING=board, claude -p" ;; *) bad "the intake line: $args" ;; esac
case "$args" in *"INTAKE_DIR=$INTAKE_DIR"*"HARLO_LEADS_SESSION=scratch-leads"*"DELEGATIONS_DIR=$DELEGATIONS_DIR"*) ok "the env overrides are passed (hc run drops ours)" ;; *) bad "the env overrides are passed: $args" ;; esac
assert_eq "scratch-leads run" "$(grep ' run ' "$STUB/calls" | cut -d' ' -f1,2)" "the intake starts in the leads session"
assert_eq "scratch-leads ls --json --label role=intake" "$(grep ' ls ' "$STUB/calls" | head -1)" "the live intakes are counted by their role label"
assert_eq "" "$(queued)" "the claimed Request leaves the queue"
assert_eq "20261213-100000-1.md" "$(in_sent)" "and is kept in sent/ as history"
assert_eq "Type: build" "$(head -1 "$INTAKE_DIR/sent/20261213-100000-1.md")" "the history copy is intact (a Type: header from an old file stays, ignored)"

reset; add 20261213-100000-1.md $'Source: cli\n\nwho owns the doc'
run
assert_eq "$DELEGATIONS_DIR" "$(last_run | sed -n '/^--cwd$/{n;p;}')" "a research Request without a repo runs in DELEGATIONS_DIR"
case "$(last_run | sed -n '/^-p$/,/^--disallowedTools$/p' | sed -n 2p)" in "/delegate Id: $today-who-owns-doc | Repo: -") ok "its prompt has Repo: -" ;; *) bad "its prompt: $(last_run | sed -n '/^-p$/,/^--disallowedTools$/p' | sed -n 2p)" ;; esac

# ids against existing folders and live terminals; two Requests with one slug
reset; mkdir -p "$DELEGATIONS_DIR/$today-same-words"
add 20261213-100000-1.md $'Type: research\nSource: cli\n\nsame words'
add 20261213-100001-1.md $'Type: research\nSource: cli\n\nsame words'
run
names="$(for f in "$STUB"/run.*.txt; do sed -n '/^--name$/{n;p;}' "$f"; done | sort | paste -sd, -)"
assert_eq "intake-$today-same-words-2,intake-$today-same-words-3" "$names" "the id gets -2/-3 against an existing folder and the intake started a moment ago"

# an answer and a retry run under the id of the task
reset; mkdir -p "$DELEGATIONS_DIR/b-1213-fix-login"
printf '# b-1213-fix-login t\n\nStatus: paused | Now: x\n\n## Goal (the user'"'"'s words)\noriginal words\n' > "$DELEGATIONS_DIR/b-1213-fix-login/task.md"
add 20261213-100000-1.md $'Type: build\nId: b-1213-fix-login\nRepo: /w/app\nAnswer: yes\nSource: board\n\nthe answer'
run
assert_eq "intake-b-1213-fix-login" "$(last_run | sed -n '/^--name$/{n;p;}')" "an answer runs as intake-<the task's id>"
assert_eq $'/delegate resume Id: b-1213-fix-login\n\nthe answer' "$(last_run | sed -n '/^-p$/,/^--permission-mode$/p' | sed '1d;$d')" "the answer prompt: resume Id and the answer"
assert_eq "b-1213-fix-login" "$(last_run | sed -n '/^--label$/{n;p;}' | head -1 | sed 's/task=//')" "labelled task=<id>"
reset; mkdir -p "$DELEGATIONS_DIR/b-1213-fix-login"
printf '# b-1213-fix-login t\n\nStatus: paused | Now: x\n\n## Goal (the user'"'"'s words)\noriginal words\n' > "$DELEGATIONS_DIR/b-1213-fix-login/task.md"
add 20261213-100000-1.md $'Type: build\nId: b-1213-fix-login\nRepo: '"$TMP"$'\nSource: board\n\n-'
run
assert_eq $'/delegate Id: b-1213-fix-login | Repo: '"$TMP"$'\n\noriginal words' "$(last_run | sed -n '/^-p$/,/^--permission-mode$/p' | sed '1d;$d')" "a retry re-reads the words from the task"
assert_eq "intake-b-1213-fix-login" "$(last_run | sed -n '/^--name$/{n;p;}')" "a retry runs as intake-<the task's id>"

# the cap
reset
for i in 1 2 3 4 5; do add "20261213-10000$i-1.md" $'Type: research\nSource: cli\n\nrequest number '"$i"; done
run
assert_eq 3 "$(runs)" "five Requests, MAX_INTAKES 3: three intakes start"
assert_eq "20261213-100004-1.md,20261213-100005-1.md" "$(queued)" "the three oldest were taken, the rest wait"
reset; live_json 2
for i in 1 2 3; do add "20261213-10000$i-1.md" $'Type: research\nSource: cli\n\nrequest number '"$i"; done
run
assert_eq 1 "$(runs)" "two intakes already live: one more starts"
reset; live_json 3
add 20261213-100001-1.md $'Type: research\nSource: cli\n\nwaits'
run; assert_eq 0 "$?" "at the cap: exit 0"
assert_eq 0 "$(runs)" "at the cap: nothing starts"
assert_eq "20261213-100001-1.md" "$(queued)" "at the cap: the Request stays queued"
reset
for i in 1 2 3 4; do add "20261213-10000$i-1.md" $'Type: research\nSource: cli\n\nrequest number '"$i"; done
MAX_INTAKES=10 run
assert_eq 4 "$(runs)" "a larger MAX_INTAKES starts every pending Request in one call"

# a failing hc run puts the Request in failed/ with the error, and the next Request still runs
reset; add 20261213-100000-1.md $'Type: research\nSource: cli\n\nfirst'
add 20261213-100001-1.md $'Type: research\nSource: cli\n\nsecond'
: > "$STUB/run.fail"
run 2> "$TMP/err"; assert_eq 1 "$?" "hc run fails: exit 1"
assert_eq "" "$(queued)" "hc run fails: the queue is not blocked, nothing waits at its head"
assert_eq "" "$(in_sent)" "hc run fails: nothing stays in sent/"
assert_eq "20261213-100000-1.md,20261213-100001-1.md" "$(ls "$INTAKE_DIR/failed" | paste -sd, -)" "hc run fails: both Requests are in failed/"
assert_eq 2 "$(grep -c ' run ' "$STUB/calls")" "hc run fails: dispatch goes on with the next Request"
case "$(cat "$INTAKE_DIR/failed/20261213-100000-1.md")" in *$'\nError: hc: name taken\n\nfirst'*) ok "the Error: header line is in the header, the body is intact" ;; *) bad "the Error: header: $(cat "$INTAKE_DIR/failed/20261213-100000-1.md")" ;; esac
assert_eq "Type: research" "$(head -1 "$INTAKE_DIR/failed/20261213-100000-1.md")" "the other header lines are kept"
case "$(cat "$TMP/err")" in *"hc: name taken"*"failed/"*) ok "the error and the move are on stderr" ;; *) bad "stderr: $(cat "$TMP/err")" ;; esac
# the first fails, the second starts
reset; add 20261213-100000-1.md $'Type: research\nSource: cli\n\nfails'
add 20261213-100001-1.md $'Type: research\nSource: cli\n\nstarts'
echo 1 > "$STUB/run.failfirst"
PATH="$TMP/bin:$PATH" bash "$HERE/dispatch.sh" 2>/dev/null
assert_eq "20261213-100000-1.md" "$(ls "$INTAKE_DIR/failed" 2>/dev/null | paste -sd, -)" "one fails: only that Request is in failed/"
assert_eq 1 "$(runs)" "one fails: the next Request started"
assert_eq "20261213-100001-1.md" "$(in_sent)" "one fails: the started one is in sent/"

# a name that already exists in failed/ is never overwritten
reset; mkdir -p "$INTAKE_DIR/failed"; printf 'OLD failure' > "$INTAKE_DIR/failed/20261213-100000-1.md"
add 20261213-100000-1.md $'Type: research\nSource: cli\n\nnew one'
: > "$STUB/run.fail"
run 2>/dev/null
assert_eq "OLD failure" "$(cat "$INTAKE_DIR/failed/20261213-100000-1.md")" "failed/ keeps an existing file"
assert_eq "20261213-100000-2.md" "$(ls "$INTAKE_DIR/failed" | grep -v -- '-1.md' | paste -sd, -)" "the new failure takes the next free name"

# a follow-up needs no Type either
reset; mkdir -p "$DELEGATIONS_DIR/b-1213-ok"; printf '# b-1213-ok t\n\nStatus: paused | Now: x\n\n## Goal (the user'"'"'s words)\nw\n' > "$DELEGATIONS_DIR/b-1213-ok/task.md"
add 20261213-100000-1.md $'Id: b-1213-ok\nAnswer: yes\nSource: board\n\nan answer'
run; assert_eq 1 "$(runs)" "a follow-up with an Id and no Type still starts"

# the terminal name is at most 32 characters
LIVE_NAMES=""; rm -rf "$DELEGATIONS_DIR"; mkdir -p "$DELEGATIONS_DIR"
base="b-1213-abcdefghijklmnop"   # 23 characters: -9 makes 25, -10 would make 26 (+7 = 33)
assert_eq "$base" "$(free_id "$base")" "free_id: a base that fits"
for n in 2 3 4 5 6 7 8 9; do mkdir -p "$DELEGATIONS_DIR/$base-$n"; done; mkdir -p "$DELEGATIONS_DIR/$base"
out="$(free_id "$base")"; rc=$?
assert_eq "1" "$rc" "free_id fails when -9 is taken and -10 would not fit the 32-character name"
assert_eq "" "$out" "free_id prints nothing then"
long="b-1213-averyveryverylongtaskslug"   # 32 characters: intake- makes 39
reset
add 20261213-100000-1.md $'Type: build\nId: '"$long"$'\nRepo: /w\nSource: board\n\nanswer'
run 2>/dev/null; assert_eq 0 "$(runs)" "an Id whose intake name is too long starts nothing"
case "$(cat "$INTAKE_DIR/failed/20261213-100000-1.md")" in *"Error: "*"intake-$long"*"32"*) ok "the Request fails with the name and the limit in its Error" ;; *) bad "long Id error: $(cat "$INTAKE_DIR/failed/20261213-100000-1.md")" ;; esac

# the run line: no questions, the caller's PATH, the watcher's tuning
reset; add 20261213-100000-1.md $'Type: research\nSource: cli\n\nenv check'
MAX_INTAKES=2 DISPATCH_EVERY_SEC=4 CHECK_EVERY_MIN=7 run
args="$(last_run | paste -sd' ' -)"
case "$args" in *" claude -p /delegate Id: "*" --permission-mode auto --settings {\"outputStyle\":\"default\","*"} --disallowedTools AskUserQuestion") ok "the intake runs in auto mode, with outputStyle default and --disallowedTools AskUserQuestion after the prompt" ;; *) bad "disallowedTools: $args" ;; esac
case "$args" in *" PATH=$TMP/bin:$PATH "*) ok "the intake gets the caller's PATH" ;; *) bad "PATH: $args" ;; esac
case "$args" in *"MAX_INTAKES=2"*"DISPATCH_EVERY_SEC=4"*|*"DISPATCH_EVERY_SEC=4"*"MAX_INTAKES=2"*) ok "the watcher's tuning is passed to the intake" ;; *) bad "tuning: $args" ;; esac
case "$args" in *"CHECK_EVERY_MIN=7"*) ok "CHECK_EVERY_MIN is passed too" ;; *) bad "CHECK_EVERY_MIN: $args" ;; esac

# the one shared command line (the step-eval runner uses it too): extra claude args go before --settings
INTAKE_SETTINGS='{"x":1}' intake_command "the prompt" --session-id abc
assert_eq "claude -p the prompt --session-id abc --permission-mode auto --settings {\"x\":1} --disallowedTools AskUserQuestion" "$(printf '%s\n' "${INTAKE_CMD[@]}" | sed -n '/^claude$/,$p' | paste -sd' ' -)" "intake_command: the claude call, with the extra args before --settings"
assert_eq "env HARLO_PING=board" "$(printf '%s\n' "${INTAKE_CMD[@]}" | sed -n '1,2p' | paste -sd' ' -)" "intake_command: starts with env HARLO_PING=board"
(INTAKE_SETTINGS='{"outputStyle":"default","x":1}'; intake_command "p"; assert_eq '{"outputStyle":"default","x":1}' "${INTAKE_CMD[$(( ${#INTAKE_CMD[@]} - 3 ))]}" "intake_command: INTAKE_SETTINGS overrides the settings JSON")

# an intake starts without the user's personal setup, except INTAKE_KEEP_MD and the connectors
FH="$TMP/fakehome"; mkdir -p "$FH/.claude/skills/alpha" "$FH/.claude/skills/ticket" "$FH/brain/rules"
printf '{"enabledPlugins":{"pony@m":true,"dev-toolkit@m":true}}' > "$FH/.claude/settings.json"
: > "$FH/.claude/skills/alpha/SKILL.md"; : > "$FH/.claude/skills/ticket/SKILL.md"
printf '@OTHER.md\n@%s/brain/.rules.md\n' "$FH" > "$FH/.claude/CLAUDE.md"; : > "$FH/.claude/OTHER.md"
printf '@rules/profile.md\n@rules/docs-in-sync.md\n@rules/working.md\n' > "$FH/brain/.rules.md"; : > "$FH/brain/rules/docs-in-sync.md"; : > "$FH/brain/rules/profile.md"; : > "$FH/brain/rules/working.md"
IS="$(HOME="$FH" intake_settings)"
assert_eq '{"pony@m":false,"cc-plugin-plugin-authoring@builtin":false}' "$(jq -c .enabledPlugins <<< "$IS")" "intake settings: every plugin off but dev-toolkit"
assert_eq 'true [{"serverName":"sequential-thinking"}]' "$(jq -c -r '"\(.disableBundledSkills) \(.deniedMcpServers)"' <<< "$IS")" "intake settings: the bundled skills and sequential-thinking are off"
assert_eq '{"alpha":"off"}' "$(jq -c .skillOverrides <<< "$IS")" "intake settings: every user skill off but ticket and delegate"
assert_eq "$FH/.claude/OTHER.md $FH/brain/rules/working.md" "$(jq -r '.claudeMdExcludes | join(" ")' <<< "$IS")" "intake settings: profile.md, docs-in-sync.md and the import chain to them stay, the other instruction files go"
assert_eq "default false false" "$(jq -r '[.outputStyle, .autoMemoryEnabled, has("disableClaudeAiConnectors")] | map(tostring) | join(" ")' <<< "$IS")" "intake settings: default style, no auto-memory, connectors untouched"
printf 'not json' > "$FH/.claude/settings.json"
reset; add 20261213-100000-1.md $'Source: cli\n\nbroken setup'
HOME="$FH" run 2>/dev/null
assert_eq 0 "$(runs)" "unreadable personal settings start no intake"
case "$(cat "$INTAKE_DIR/failed/20261213-100000-1.md")" in *"Error: "*"personal setup"*) ok "that Request fails with the reason" ;; *) bad "personal setup error: $(cat "$INTAKE_DIR/failed/20261213-100000-1.md")" ;; esac

# a name that already exists in sent/ is never overwritten by a claim
reset; mkdir -p "$INTAKE_DIR/sent"
printf 'OLD history' > "$INTAKE_DIR/sent/20261213-100000-1.md"
add 20261213-100000-1.md $'Type: research\nSource: cli\n\nqueued one'
run
assert_eq "OLD history" "$(cat "$INTAKE_DIR/sent/20261213-100000-1.md")" "a claim never overwrites a file in sent/"
assert_eq "20261213-100000-1.md" "$(queued)" "the Request that could not be claimed stays queued"
assert_eq 0 "$(runs)" "nothing starts for a claim that failed"

# claim_file: of several claimers of one source and one target, exactly one wins
CL="$TMP/claim"; mkdir -p "$CL"; echo x > "$CL/src"
for i in 1 2 3 4 5 6; do ( claim_file "$CL/src" "$CL/dst" && echo won >> "$CL/won" ) & done; wait
assert_eq 1 "$(wc -l < "$CL/won" | tr -d ' ')" "claim_file: six claimers of one source, exactly one wins"

# two concurrent calls start exactly one intake
reset; add 20261213-100000-1.md $'Type: research\nSource: cli\n\nonly one'
( run & run & wait )
assert_eq 1 "$(runs)" "two concurrent calls start exactly one intake"
assert_eq "20261213-100000-1.md" "$(in_sent)" "two concurrent calls: the Request is in sent/ once"

# hc cannot list: nothing is claimed
reset; add 20261213-100000-1.md $'Type: research\nSource: cli\n\nhi'
: > "$STUB/ls.fail"
run 2> "$TMP/err"; assert_eq 1 "$?" "hc ls fails: exit 1"
assert_eq "20261213-100000-1.md" "$(queued)" "hc ls fails: the Request stays queued"
assert_eq 0 "$(runs)" "hc ls fails: nothing starts"

run --bogus 2>/dev/null; assert_eq 2 "$?" "an argument exits 2"

echo
echo "test-dispatch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
