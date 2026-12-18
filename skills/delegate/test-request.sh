#!/bin/bash
#
# test-request.sh — tests for request.sh: validation, the file format, unique names, the
# atomic write, and the watcher start. A stub `hc` on PATH logs its calls; INTAKE_DIR is a
# temp folder. Never touches a real hc session or ~/.harlo. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
HERE="$PWD"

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
STUB="$TMP/stub"; mkdir -p "$STUB" "$TMP/bin" "$TMP/repo"
cat > "$TMP/bin/hc" <<'STUBHC'
#!/bin/bash
echo "$HC_SESSION $*" >> "$STUB/calls"
case "$1 $2" in
  "ls --json") if [ -f "$STUB/live.json" ]; then cat "$STUB/live.json"; else echo '{"terminals":[]}'; fi ;;
  "get delegation-watch") if [ -f "$STUB/watch.live" ]; then echo '{"state":"live"}'; else echo '{"error":"unknown"}'; fi ;;
  "run --bg")
    [ -f "$STUB/run.fail" ] && exit 1
    if [ -f "$STUB/run.failures" ] && [ "$(cat "$STUB/run.failures")" -gt 0 ]; then echo $(( $(cat "$STUB/run.failures") - 1 )) > "$STUB/run.failures"; exit 1; fi
    touch "$STUB/watch.live" ;;
esac
exit 0
STUBHC
chmod +x "$TMP/bin/hc"

export INTAKE_DIR="$TMP/q" HARLO_LEADS_SESSION="scratch-leads" STUB
run() { PATH="$TMP/bin:$PATH" bash "$HERE/request.sh" "$@"; }
reset() { rm -rf "$INTAKE_DIR" "$STUB"/*; : > "$STUB/calls"; }
files() { ls "$INTAKE_DIR"/*.md 2>/dev/null | wc -l | tr -d ' '; }

# ---- validation: exit 2, nothing written ---------------------------------------------
reset
run "" 2>/dev/null; assert_eq 2 "$?" "empty text exits 2"
run "   " 2>/dev/null; assert_eq 2 "$?" "blank text exits 2"
run 2>/dev/null; assert_eq 2 "$?" "no text exits 2"
run "x" --repo "$TMP/nope" 2>/dev/null; assert_eq 2 "$?" "a --repo that is not a directory exits 2"
run "x" --repo 2>/dev/null; assert_eq 2 "$?" "--repo without a path exits 2"
run "x" y 2>/dev/null; assert_eq 2 "$?" "a second positional argument exits 2"
assert_eq 0 "$(files)" "a refused request writes no file"
assert_eq "" "$(cat "$STUB/calls")" "a refused request touches no hc"
run "" 2> "$TMP/err"; case "$(cat "$TMP/err")" in *"text is empty"*) ok "the refusal says why on stderr" ;; *) bad "the refusal says why on stderr" ;; esac

# ---- the file ----------------------------------------------------------------------------
reset
path="$(run $'Fix the login.\n\nSecond line.' --repo "$TMP/repo" --source board)"
assert_eq 0 "$?" "a valid request exits 0"
assert_eq "yes" "$([ -f "$path" ] && echo yes)" "the printed path is the Request file"
case "$(basename "$path")" in [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9]-[0-9]*.md) ok "the name is <YYYYMMDD-HHMMSS>-<n>.md" ;; *) bad "the name is <YYYYMMDD-HHMMSS>-<n>.md: $(basename "$path")" ;; esac
assert_eq "$INTAKE_DIR" "$(dirname "$path")" "the file is in INTAKE_DIR"
assert_eq "Repo: $(cd "$TMP/repo" && pwd -P)" "$(sed -n 1p "$path")" "line 1 is Repo: (the absolute path); there is no Type: line"
assert_eq "Source: board" "$(sed -n 2p "$path")" "line 2 is Source:"
case "$(sed -n 3p "$path")" in "Created: "[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]" "[0-9][0-9]:[0-9][0-9]) ok "line 3 is Created: <YYYY-MM-DD HH:MM>" ;; *) bad "line 3 is Created: $(sed -n 3p "$path")" ;; esac
assert_eq "" "$(sed -n 4p "$path")" "a blank line ends the header"
assert_eq $'Fix the login.\n\nSecond line.' "$(sed -n '5,$p' "$path")" "the body is the text verbatim"
case "$(cat "$path")" in *"Type:"*) bad "no Type: header is written" ;; *) ok "no Type: header is written (the intake decides)" ;; esac
assert_eq "no stray temp file" "$([ -z "$(ls -A "$INTAKE_DIR" | grep -v '\.md$')" ] && echo "no stray temp file")" "no temp file is left in INTAKE_DIR"

reset
path="$(run "no repo given")"
assert_eq "Source: cli" "$(sed -n 1p "$path")" "without --repo there is no Repo line, and Source defaults to cli"
assert_eq "no repo given" "$(tail -1 "$path")" "the body of a repo-less request"

# ---- unique names, never replacing ---------------------------------------------------------
reset
for i in 1 2 3 4 5 6; do run "request $i" > /dev/null; done
assert_eq 6 "$(files)" "six requests in a row make six files (the names never collide)"
reset
for i in 1 2 3 4 5 6 7 8; do run "parallel $i" > /dev/null & done; wait
assert_eq 8 "$(files)" "eight parallel requests make eight files"
assert_eq 8 "$(cat "$INTAKE_DIR"/*.md | grep -c '^parallel')" "every parallel request body is intact"

# ---- the watcher ------------------------------------------------------------------------------
reset
run "start the watcher" > /dev/null
assert_eq 1 "$(grep -c 'run --bg --no-parent --name delegation-watch env .* bash ' "$STUB/calls")" "a missing watcher is started with the SKILL.md line plus env"
assert_eq "scratch-leads run" "$(grep ' run ' "$STUB/calls" | cut -d' ' -f1,2)" "the watcher starts in the leads session"
case "$(grep ' run ' "$STUB/calls")" in *"/delegation-watch.sh") ok "the watcher runs delegation-watch.sh next to request.sh" ;; *) bad "the watcher runs delegation-watch.sh" ;; esac
: > "$STUB/calls"
run "watcher is live" > /dev/null
assert_eq 0 "$(grep -c ' run ' "$STUB/calls")" "a live watcher is not started again"

reset; : > "$STUB/run.fail"
path="$(run "watcher cannot start" 2> "$TMP/err")"; rc=$?
assert_eq 0 "$rc" "a watcher that cannot start does not lose the request (exit 0)"
assert_eq "yes" "$([ -f "$path" ] && echo yes)" "the Request is queued anyway"
case "$(cat "$TMP/err")" in *"watcher is not live"*) ok "the missing watcher is reported on stderr" ;; *) bad "the missing watcher is reported on stderr" ;; esac


# ---- the env reaches the watcher (hc run drops ours) ---------------------------------------
reset
run "env check" > /dev/null
line="$(grep ' run ' "$STUB/calls")"
case "$line" in *" env "*"INTAKE_DIR=$INTAKE_DIR"*) ok "the watcher gets INTAKE_DIR" ;; *) bad "the watcher gets INTAKE_DIR: $line" ;; esac
case "$line" in *"HARLO_LEADS_SESSION=scratch-leads"*) ok "the watcher gets HARLO_LEADS_SESSION" ;; *) bad "the watcher gets HARLO_LEADS_SESSION: $line" ;; esac
case "$line" in *DISPATCH_EVERY_SEC=*|*MAX_INTAKES=*) bad "unset variables are not passed: $line" ;; *) ok "unset variables are not passed" ;; esac
reset
DISPATCH_EVERY_SEC=3 MAX_INTAKES=2 DELEGATIONS_DIR="$TMP/deleg" run "env check 2" > /dev/null
line="$(grep ' run ' "$STUB/calls")"
case "$line" in *"DISPATCH_EVERY_SEC=3"*) ok "a set DISPATCH_EVERY_SEC is passed" ;; *) bad "a set DISPATCH_EVERY_SEC is passed: $line" ;; esac
case "$line" in *"DELEGATIONS_DIR=$TMP/deleg"*) ok "a set DELEGATIONS_DIR is passed" ;; *) bad "a set DELEGATIONS_DIR is passed: $line" ;; esac
case "$line" in *"MAX_INTAKES=2"*) ok "a set MAX_INTAKES is passed" ;; *) bad "a set MAX_INTAKES is passed: $line" ;; esac
case "$line" in *" bash "*"/delegation-watch.sh") ok "the line ends in bash delegation-watch.sh" ;; *) bad "the line ends in bash delegation-watch.sh: $line" ;; esac

# ---- a relative --repo is stored absolute ---------------------------------------------------
reset
path="$(cd "$TMP" && run "relative repo" --repo repo)"
assert_eq "Repo: $(cd "$TMP/repo" && pwd -P)" "$(sed -n 1p "$path")" "a relative --repo is stored as an absolute path"
path="$(cd "$TMP/repo" && run "dot repo" --repo .)"
assert_eq "Repo: $(cd "$TMP/repo" && pwd -P)" "$(sed -n 1p "$path")" "--repo . is stored as the absolute path"

# ---- never reuse a name that is already in sent/ ---------------------------------------------
. ./request.sh
reset; mkdir -p "$INTAKE_DIR/sent"
: > "$INTAKE_DIR/sent/20261213-100000-1.md"; : > "$INTAKE_DIR/sent/20261213-100000-2.md"; : > "$INTAKE_DIR/20261213-100000-3.md"
echo hello > "$TMP/placeme"
assert_eq "$INTAKE_DIR/20261213-100000-4.md" "$(place_request "$TMP/placeme" 20261213-100000)" "place_request skips names in the queue and in sent/"
assert_eq "hello" "$(cat "$INTAKE_DIR/20261213-100000-4.md")" "the placed file has the content"

# ---- the intake lock --------------------------------------------------------------------------
reset
run "lock released" > /dev/null
assert_eq "no" "$([ -e "$INTAKE_DIR/.lock" ] && echo yes || echo no)" "request.sh leaves no lock behind"

reset; mkdir -p "$INTAKE_DIR/.lock"
sleep 3 & holder=$!
echo "request $holder" > "$INTAKE_DIR/.lock/owner"
( sleep 1; rm -rf "$INTAKE_DIR/.lock" ) &
start=$(date +%s)
path="$(run "waits for the lock")"
took=$(( $(date +%s) - start ))
kill "$holder" 2>/dev/null; wait 2>/dev/null
assert_eq "yes" "$([ -f "$path" ] && echo yes)" "a request waiting for a held lock still publishes"
assert_eq "yes" "$([ "$took" -ge 1 ] && echo yes)" "it waited for the holder (took ${took}s)"

# the watcher that held the lock left: the lock's owner is dead. hc may still list it as live, so a
# new one is started, retrying until the name is free.
reset; mkdir -p "$INTAKE_DIR/.lock"
sleep 0.1 & gone=$!; wait "$gone"
echo "watcher $gone" > "$INTAKE_DIR/.lock/owner"
touch "$STUB/watch.live"          # hc still says live
echo 2 > "$STUB/run.failures"     # and the first two starts fail on the name
path="$(run "restart the watcher" 2> "$TMP/err")"
assert_eq "yes" "$([ -f "$path" ] && echo yes)" "a request after a watcher left is queued"
assert_eq 3 "$(grep -c ' run ' "$STUB/calls")" "a watcher that left is restarted until the name is free (2 failures, then 1 start)"
assert_eq "no" "$([ -e "$INTAKE_DIR/.lock" ] && echo yes || echo no)" "the stale lock is replaced and released"

# a stale lock of a dead request.sh is just taken over, no restart
reset; mkdir -p "$INTAKE_DIR/.lock"
sleep 0.1 & gone=$!; wait "$gone"
echo "request $gone" > "$INTAKE_DIR/.lock/owner"
touch "$STUB/watch.live"
run "stale request lock" > /dev/null
assert_eq 0 "$(grep -c ' run ' "$STUB/calls")" "a stale lock of a dead request.sh does not restart a live watcher"


# ---- validation, the repo and Answer --------------------------------------------------------------------
reset
run "x" --repo "$TMP/nope" 2>/dev/null; assert_eq 2 "$?" "a --repo that is not a directory exits 2"
run "x" --answer 2>/dev/null; assert_eq 2 "$?" "--answer without --id exits 2"
run "x" --type research 2>/dev/null; assert_eq 2 "$?" "--type no longer exists: the old call fails loudly"
run "x" --id b-0101-none 2> "$TMP/err"; assert_eq 2 "$?" "an --id whose task folder does not exist exits 2"
case "$(cat "$TMP/err")" in *"no task b-0101-none"*) ok "the refusal names the missing task" ;; *) bad "the refusal names the missing task" ;; esac
run "x" --id ../etc 2>/dev/null; assert_eq 2 "$?" "an --id that is a path exits 2"
assert_eq 0 "$(files)" "refused requests write nothing"
path="$(run "who owns the doc")"; assert_eq 0 "$?" "no repo and no type is a valid Request"
path="$(run "change it" --repo "$TMP/repo")"; assert_eq 0 "$?" "a repo is optional and never required"

# a follow-up: the repo comes from the task
export DELEGATIONS_DIR="$TMP/deleg"
mkdir -p "$DELEGATIONS_DIR/b-1213-fix-login" "$DELEGATIONS_DIR/r-1213-who" "$DELEGATIONS_DIR/b-1213-stuck" "$DELEGATIONS_DIR/b-1213-running"
printf '# b-1213-stuck t\n\nStatus: paused | Now: can'"'"'t launch: repo not trusted | Next: x\nType: build | Iteration: 0/8 | Lead: t-b-1213-stuck\nRepo: %s | Worktree: -\n' "$TMP/repo" > "$DELEGATIONS_DIR/b-1213-stuck/task.md"
printf '# b-1213-running t\n\nStatus: implement | Now: working | Next: x\nType: build | Iteration: 1/8 | Lead: t-b-1213-running\nRepo: %s | Worktree: -\n' "$TMP/repo" > "$DELEGATIONS_DIR/b-1213-running/task.md"
printf '# b-1213-fix-login t\n\nStatus: paused | Now: intake question | Next: x\nType: build | Iteration: 0/8 | Lead: t-b-1213-fix-login\nRepo: %s | Worktree: -\n' "$TMP/repo" > "$DELEGATIONS_DIR/b-1213-fix-login/task.md"
printf '# r-1213-who t\n\nStatus: paused | Now: intake question | Next: x\nType: research | Iteration: 0/8 | Lead: t-r-1213-who\nRepo: - | Worktree: -\n' > "$DELEGATIONS_DIR/r-1213-who/task.md"
reset
path="$(run "drop it" --id b-1213-fix-login --answer --source board)"; rc=$?
assert_eq 0 "$rc" "an answer to an existing task exits 0"
assert_eq "Id: b-1213-fix-login" "$(sed -n 1p "$path")" "line 1 is Id:"
assert_eq "Repo: $(cd "$TMP/repo" && pwd -P)" "$(sed -n 2p "$path")" "the repo comes from the task"
assert_eq "Answer: yes" "$(sed -n 3p "$path")" "an answer has Answer: yes"
assert_eq "drop it" "$(tail -1 "$path")" "the body is the answer"
path="$(run "-" --id b-1213-stuck)"
case "$(cat "$path")" in *"Answer:"*) bad "a retry has no Answer:" ;; *) ok "a retry (text -) has no Answer:" ;; esac
assert_eq "-" "$(tail -1 "$path")" "a retry's body is -"
path="$(run "ok" --id r-1213-who --answer)"
assert_eq "Id: r-1213-who" "$(sed -n 1p "$path")" "a follow-up of a task without a repo"
case "$(cat "$path")" in *"Repo:"*) bad "no Repo for a task without one" ;; *) ok "no Repo line for a task whose Repo is -" ;; esac
unset DELEGATIONS_DIR


# ---- --unblocks: link the new task to a paused one -----------------------------------------------------
export DELEGATIONS_DIR="$TMP/deleg"
mkdir -p "$DELEGATIONS_DIR/b-1213-blocked"
printf '# b-1213-blocked t\n\nStatus: paused | Now: waiting for b-1213-fix | Next: x\nType: build | Iteration: 2/8 | Lead: t-b-1213-blocked\nRepo: %s | Worktree: -\n' "$TMP/repo" > "$DELEGATIONS_DIR/b-1213-blocked/task.md"
reset
path="$(run "fix the thing it waits for" --unblocks b-1213-blocked)"; rc=$?
assert_eq 0 "$rc" "--unblocks a paused task exits 0"
assert_eq "Unblocks: b-1213-blocked" "$(sed -n 1p "$path")" "the Request has an Unblocks: header"
assert_eq "fix the thing it waits for" "$(tail -1 "$path")" "the body is the text"
run "x" --unblocks b-0101-none 2> "$TMP/err"; assert_eq 2 "$?" "--unblocks a task whose folder does not exist exits 2"
case "$(cat "$TMP/err")" in *"no task b-0101-none"*) ok "the refusal names the missing task" ;; *) bad "the refusal names the missing task: $(cat "$TMP/err")" ;; esac
run "x" --unblocks b-1213-running 2> "$TMP/err"; assert_eq 2 "$?" "--unblocks a task that is not paused exits 2"
case "$(cat "$TMP/err")" in *"b-1213-running"*"not paused"*) ok "the refusal says the task is not paused" ;; *) bad "the refusal says the task is not paused: $(cat "$TMP/err")" ;; esac
run "x" --unblocks ../etc 2>/dev/null; assert_eq 2 "$?" "--unblocks a path exits 2"
run "x" --unblocks b-1213-blocked --id b-1213-stuck 2> "$TMP/err"; assert_eq 2 "$?" "--unblocks with --id exits 2"
case "$(cat "$TMP/err")" in *"--unblocks"*"--id"*) ok "the refusal names both flags" ;; *) bad "the refusal names both flags: $(cat "$TMP/err")" ;; esac
assert_eq 1 "$(files)" "refused --unblocks requests write nothing"
unset DELEGATIONS_DIR

# ---- a follow-up only for a task that waits for it ---------------------------------------------------
export DELEGATIONS_DIR="$TMP/deleg"
reset
run "x" --id b-1213-running --answer 2> "$TMP/err"; assert_eq 2 "$?" "an answer for a task that is not paused exits 2"
case "$(cat "$TMP/err")" in *"b-1213-running"*"not paused"*) ok "the refusal says the task is not paused" ;; *) bad "the refusal says the task is not paused: $(cat "$TMP/err")" ;; esac
run "-" --id b-1213-running 2>/dev/null; assert_eq 2 "$?" "a retry for a task that is not paused exits 2"
run "x" --id b-1213-stuck --answer 2> "$TMP/err"; assert_eq 2 "$?" "an answer for a task that cannot launch (no question) exits 2"
case "$(cat "$TMP/err")" in *"intake question"*) ok "the refusal names what it waits for" ;; *) bad "the refusal names what it waits for: $(cat "$TMP/err")" ;; esac
run "-" --id b-1213-fix-login 2> "$TMP/err"; assert_eq 2 "$?" "a retry for a task that waits for an answer exits 2"
case "$(cat "$TMP/err")" in *"launch"*) ok "that refusal says what it waits for" ;; *) bad "that refusal says what it waits for: $(cat "$TMP/err")" ;; esac
assert_eq 0 "$(files)" "refused follow-ups write nothing"

# a live intake of that id
echo '{"terminals":[{"name":"intake-b-1213-fix-login","state":"live"},{"name":"intake-b-1213-other","state":"finished"}]}' > "$STUB/live.json"
run "x" --id b-1213-fix-login --answer 2> "$TMP/err"; assert_eq 2 "$?" "an answer while the task's intake is running exits 2"
case "$(cat "$TMP/err")" in *"b-1213-fix-login is still running (intake-b-1213-fix-login)"*) ok "the refusal names the running intake" ;; *) bad "the refusal names the running intake: $(cat "$TMP/err")" ;; esac
echo '{"terminals":[{"name":"intake-b-1213-fix-login","state":"finished"}]}' > "$STUB/live.json"
path="$(run "x" --id b-1213-fix-login --answer)"; assert_eq 0 "$?" "a finished intake of that id does not block"
rm -f "$STUB/live.json"

# a pending Request for the same id
run "again" --id b-1213-fix-login --answer 2> "$TMP/err"; assert_eq 2 "$?" "a second answer while one is pending exits 2"
case "$(cat "$TMP/err")" in *"already pending"*) ok "the refusal says a Request is already pending" ;; *) bad "the refusal says a Request is already pending: $(cat "$TMP/err")" ;; esac
run "-" --id b-1213-stuck > /dev/null; assert_eq 0 "$?" "another task's follow-up is fine"
run "-" --id b-1213-stuck 2>/dev/null; assert_eq 2 "$?" "and a pending one blocks its own task's retry"
unset DELEGATIONS_DIR

# ---- PATH reaches the watcher (hc starts it with the core's PATH) ------------------------------------
reset
run "path check" > /dev/null
case "$(grep ' run ' "$STUB/calls")" in *" PATH=$TMP/bin:$PATH "*) ok "the watcher gets the caller's PATH" ;; *) bad "the watcher gets the caller's PATH: $(grep ' run ' "$STUB/calls")" ;; esac

echo
echo "test-request: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
