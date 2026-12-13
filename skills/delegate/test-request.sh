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
assert_eq "Repo: $(cd "$TMP/repo" && pwd -P)" "$(sed -n 1p "$path")" "line 1 is Repo: (the absolute path)"
assert_eq "Source: board" "$(sed -n 2p "$path")" "line 2 is Source:"
case "$(sed -n 3p "$path")" in "Created: "[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]" "[0-9][0-9]:[0-9][0-9]) ok "line 3 is Created: <YYYY-MM-DD HH:MM>" ;; *) bad "line 3 is Created: $(sed -n 3p "$path")" ;; esac
assert_eq "" "$(sed -n 4p "$path")" "a blank line ends the header"
assert_eq $'Fix the login.\n\nSecond line.' "$(sed -n '5,$p' "$path")" "the body is the text verbatim"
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
case "$line" in *DISPATCH_EVERY_SEC=*|*HARLO_COORDINATOR_CMD=*|*DELEGATIONS_DIR=*) bad "unset variables are not passed: $line" ;; *) ok "unset variables are not passed" ;; esac
reset
DISPATCH_EVERY_SEC=3 HARLO_COORDINATOR_CMD="stub-claude -x" DELEGATIONS_DIR="$TMP/deleg" run "env check 2" > /dev/null
line="$(grep ' run ' "$STUB/calls")"
case "$line" in *"DISPATCH_EVERY_SEC=3"*) ok "a set DISPATCH_EVERY_SEC is passed" ;; *) bad "a set DISPATCH_EVERY_SEC is passed: $line" ;; esac
case "$line" in *"DELEGATIONS_DIR=$TMP/deleg"*) ok "a set DELEGATIONS_DIR is passed" ;; *) bad "a set DELEGATIONS_DIR is passed: $line" ;; esac
case "$line" in *"HARLO_COORDINATOR_CMD=stub-claude -x"*) ok "a set HARLO_COORDINATOR_CMD is passed" ;; *) bad "a set HARLO_COORDINATOR_CMD is passed: $line" ;; esac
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

echo
echo "test-request: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
