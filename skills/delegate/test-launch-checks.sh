#!/bin/bash
#
# test-launch-checks.sh — unit tests for launch-checks.sh (no real hc needed).
# Sources the script (main does not run when sourced) and asserts the pure
# start verdict, then runs both subcommands as a script: `trust` against a
# fixture ~/.claude.json, `started` with a fake `hc` on PATH that logs its
# calls. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
. ./launch-checks.sh || { echo "cannot source launch-checks.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}
assert_has() {
  local needle="$1" hay="$2" desc="$3"
  case "$hay" in *"$needle"*) ok "$desc" ;; *) bad "$desc: '$needle' not in '$hay'" ;; esac
}

# ---- start verdict (pure): <hc .state> <hc .status.state> ---------------------
assert_eq started "$(start_verdict live working)" "live working -> started"
assert_eq started "$(start_verdict live "done")" "live, turn finished -> started"
assert_eq wait "$(start_verdict live "")" "live without status (startup or a dialog) -> wait"
assert_eq wait "$(start_verdict live idle)" "idle, nothing worked yet -> wait"
assert_eq failed "$(start_verdict live blocked)" "blocked -> failed"
assert_eq failed "$(start_verdict live error)" "error -> failed"
assert_eq failed "$(start_verdict finished "")" "exited -> failed"
assert_eq failed "$(start_verdict missing "")" "no such terminal -> failed"

TMP="$(cd "$(mktemp -d)" && pwd -P)"   # resolved: trust is looked up by real path
trap 'rm -rf "$TMP"' EXIT

# ---- trust, run as a script against a fixture ~/.claude.json ------------------
mkdir -p "$TMP/.harlo/delegations"
run_trust() {  # args: <claude.json content> [home]; sets OUT and CODE
  local home="${2:-$TMP}"
  printf '%s\n' "$1" > "$home/.claude.json"
  OUT="$(HOME="$home" bash ./launch-checks.sh trust 2>&1)"
  CODE=$?
}

run_trust "{\"projects\":{\"$TMP/.harlo/delegations\":{\"hasTrustDialogAccepted\":true}}}"
assert_eq 0 "$CODE" "trusted delegations folder -> exit 0"

run_trust "{\"projects\":{\"$TMP/.harlo/delegations\":{\"hasTrustDialogAccepted\":false}}}"
assert_eq 1 "$CODE" "trust not accepted -> exit 1"
assert_has "not trusted: $TMP/.harlo/delegations" "$OUT" "untrusted output names the folder"

run_trust "{\"projects\":{\"$TMP/.harlo/delegations/r-1-x\":{\"hasTrustDialogAccepted\":true}}}"
assert_eq 1 "$CODE" "only a task folder trusted -> exit 1"

run_trust "{\"projects\":{\"$TMP/.harlo\":{\"hasTrustDialogAccepted\":true}}}"
assert_eq 0 "$CODE" "trusted parent folder -> exit 0"

run_trust "{\"projects\":{\"$TMP/.harlo\":{\"hasTrustDialogAccepted\":true},\"$TMP/.harlo/delegations\":{\"hasTrustDialogAccepted\":false}}}"
assert_eq 0 "$CODE" "trusted parent, folder entry not accepted -> exit 0"

mkdir -p "$TMP/linked-home" "$TMP/real-harlo/delegations"
ln -s "$TMP/real-harlo" "$TMP/linked-home/.harlo"
run_trust "{\"projects\":{\"$TMP/real-harlo/delegations\":{\"hasTrustDialogAccepted\":true}}}" "$TMP/linked-home"
assert_eq 0 "$CODE" "symlinked ~/.harlo, trust under the real path -> exit 0"

run_trust "{\"projects\":{\"$TMP/elsewhere\":{\"hasTrustDialogAccepted\":true}}}" "$TMP/linked-home"
assert_eq 1 "$CODE" "symlinked ~/.harlo, only an unrelated folder trusted -> exit 1"

run_trust 'not json'
assert_eq 1 "$CODE" "unreadable claude.json -> exit 1"

# ---- started, run as a script with a fake hc ----------------------------------
mkdir -p "$TMP/bin"
HC_LOG="$TMP/hc.log"
# Fake hc. HC_GETS holds one `<state> <status>` line per `get` call, the last one
# repeating; `-` means status null. `events` prints HC_EVENTS lines, then stays
# open (HC_EVENTS_OPEN=1) or ends.
cat > "$TMP/bin/hc" <<'EOF'
#!/bin/bash
echo "$*" >> "$HC_LOG"
echo "$HC_SESSION" >> "$HC_LOG.sessions"
case "$1" in
  get)
    n="$(grep -c '^get' "$HC_LOG")"
    line="$(sed -n "${n}p" "$HC_GETS")"
    [ -n "$line" ] || line="$(tail -n 1 "$HC_GETS")"
    read -r state status <<< "$line"
    if [ "$state" = missing ]; then echo '{"error":{"message":"no such terminal"}}'; exit 1; fi
    if [ "$status" = "-" ]; then status=null; else status="{\"app\":\"claude-code\",\"state\":\"$status\"}"; fi
    echo "{\"name\":\"t-r-1-x\",\"state\":\"$state\",\"status\":$status,\"turn\":0}"
    ;;
  events)
    i=0
    while [ "$i" -lt "$HC_EVENTS" ]; do echo '{"method":"event"}'; i=$((i + 1)); done
    [ "$HC_EVENTS_OPEN" = 1 ] && exec sleep 4
    ;;
  read) echo "Adding a new directory:" ;;
esac
exit 0
EOF
chmod +x "$TMP/bin/hc"

# task folders: t-r-1-x launched into the leads session, t-r-2-old is a legacy task
mkdir -p "$TMP/deleg/r-1-x" "$TMP/deleg/r-2-old"
printf '# r-1-x T\n\nStatus: working | Ping-session: leads\n' > "$TMP/deleg/r-1-x/task.md"
printf '# r-2-old T\n\nStatus: working\n' > "$TMP/deleg/r-2-old/task.md"

run_started() {  # args: <gets> <event lines> <stream stays open 0|1> [lead name]; sets OUT, CODE, SECS
  : > "$HC_LOG"; : > "$HC_LOG.sessions"
  printf '%b\n' "$1" > "$TMP/gets"
  local begin
  begin="$(date +%s)"
  OUT="$(PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" HC_GETS="$TMP/gets" HC_EVENTS="$2" HC_EVENTS_OPEN="$3" \
    DELEGATIONS_DIR="$TMP/deleg" START_WAIT_SEC=2 bash ./launch-checks.sh started "${4:-t-r-1-x}" 2>&1)"
  CODE=$?
  SECS=$(( $(date +%s) - begin ))
}
only_reads() {  # args: <desc>; the check never answers a dialog and never kills
  assert_eq "" "$(grep -vE '^(get|events|read) ' "$HC_LOG")" "$1: only get, events and read are called"
}

run_started 'live working' 1 1
assert_eq 0 "$CODE" "already working -> exit 0"
assert_has "started: t-r-1-x" "$OUT" "says started"
only_reads "healthy"

run_started 'live -\nlive -\nlive working' 3 1
assert_eq 0 "$CODE" "working after some events -> exit 0"
assert_eq 3 "$(grep -c '^get' "$HC_LOG")" "re-checks once per event and stops at working"

run_started 'live -' 1 1
assert_eq 1 "$CODE" "live terminal that never reports (dialog) -> exit 1"
if [ "$SECS" -le 3 ]; then ok "wait is bounded by START_WAIT_SEC (=${SECS}s)"; else bad "wait not bounded: ${SECS}s"; fi
assert_has "not started: t-r-1-x" "$OUT" "says not started"
assert_has "Adding a new directory:" "$OUT" "shows the lead's screen"
assert_eq "read t-r-1-x" "$(grep '^read' "$HC_LOG")" "reads the lead's screen once"
only_reads "dialog"
assert_eq "leads" "$(sort -u "$HC_LOG.sessions")" "get, events and read all run in the leads session"

run_started 'live -' 1 1 t-r-2-old
assert_eq 1 "$CODE" "legacy lead at a dialog -> exit 1"
assert_eq "default" "$(sort -u "$HC_LOG.sessions")" "legacy task (no Ping-session): get, events and read run in the default session"

run_started 'live working' 1 1 t-r-1-x-2
assert_eq "leads" "$(sort -u "$HC_LOG.sessions")" "successor t-<id>-<n> finds its task, runs in the leads session"

run_started 'finished -' 1 1
assert_eq 1 "$CODE" "exited lead -> exit 1"
if [ "$SECS" -le 1 ]; then ok "exited lead fails at once"; else bad "exited lead waited ${SECS}s"; fi

run_started 'live -' 0 0
assert_eq 1 "$CODE" "event stream ends with no status -> exit 1"

run_started 'live -\nlive working' 1 0
assert_eq 0 "$CODE" "last look after the stream ends still counts"

OUT="$(bash ./launch-checks.sh started 2>&1)"
assert_eq 2 "$?" "started without a name -> usage, exit 2"

# ---- main <repo>, run as a script against fixture repos -----------------------
# Identity and signing come from the environment, never the user's global config.
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }
commit_file() {  # args: <repo> <file> <content> <message>
  printf '%s\n' "$3" > "$1/$2"
  g -C "$1" add "$2" && g -C "$1" commit -q -m "$4"
}
new_fixture() {  # args: <name>; a non-bare origin and its clone: FX_ORIGIN, FX_LOCAL
  FX_ORIGIN="$TMP/fx-$1/origin"; FX_LOCAL="$TMP/fx-$1/local"
  mkdir -p "$FX_ORIGIN"
  g init -q "$FX_ORIGIN"
  commit_file "$FX_ORIGIN" a.txt base base
  g clone -q "$FX_ORIGIN" "$FX_LOCAL"
}
run_main() {  # args: <repo>; sets OUT, CODE
  OUT="$(bash ./launch-checks.sh main "$1" 2>&1)"
  CODE=$?
}
head_of() { g -C "$1" rev-parse HEAD; }

new_fixture ff
commit_file "$FX_ORIGIN" b.txt b "origin move"
run_main "$FX_LOCAL"
assert_eq 0 "$CODE" "main: only origin moved -> exit 0"
assert_eq "$(head_of "$FX_ORIGIN")" "$(head_of "$FX_LOCAL")" "main: only origin moved -> fast-forwarded to origin"
assert_has "$(head_of "$FX_LOCAL")" "$OUT" "main: output names the new HEAD"

new_fixture both
commit_file "$FX_ORIGIN" b.txt b "origin move"
commit_file "$FX_LOCAL" c.txt c "local only"
local_patch="$(g -C "$FX_LOCAL" show --format= HEAD)"
run_main "$FX_LOCAL"
assert_eq 0 "$CODE" "main: both moved -> exit 0"
g -C "$FX_LOCAL" merge-base --is-ancestor "$(head_of "$FX_ORIGIN")" HEAD && ok "main: origin commit is an ancestor of local HEAD" || bad "main: origin commit not an ancestor"
assert_eq "$(head_of "$FX_ORIGIN")" "$(g -C "$FX_LOCAL" rev-parse HEAD~1)" "main: local commit sits right on top of origin"
assert_eq "$local_patch" "$(g -C "$FX_LOCAL" show --format= HEAD)" "main: local commit's patch is preserved"

new_fixture conflict
commit_file "$FX_ORIGIN" a.txt origin-side "origin edits a"
commit_file "$FX_LOCAL" a.txt local-side "local edits a"
before="$(head_of "$FX_LOCAL")"
run_main "$FX_LOCAL"
assert_eq 1 "$CODE" "main: rebase conflict -> exit 1"
assert_has "a.txt" "$OUT" "main: conflict output names the file"
assert_eq "$before" "$(head_of "$FX_LOCAL")" "main: conflict leaves HEAD at the old commit"
assert_eq "" "$(g -C "$FX_LOCAL" status --porcelain)" "main: conflict leaves a clean tree"
[ ! -d "$FX_LOCAL/.git/rebase-merge" ] && [ ! -d "$FX_LOCAL/.git/rebase-apply" ] && ok "main: conflict leaves no rebase in progress" || bad "main: rebase still in progress"

new_fixture unreachable
g -C "$FX_LOCAL" remote set-url origin "$TMP/fx-unreachable/missing"
before="$(head_of "$FX_LOCAL")"
run_main "$FX_LOCAL"
assert_eq 1 "$CODE" "main: origin unreachable -> exit 1"
assert_has "missing" "$OUT" "main: unreachable origin shows git's error"
case "$OUT" in *conflicts*) bad "main: unreachable origin reported as a conflict" ;; *) ok "main: unreachable origin is not reported as a conflict" ;; esac
assert_eq "$before" "$(head_of "$FX_LOCAL")" "main: unreachable origin leaves HEAD as it was"

new_fixture dirty
commit_file "$FX_ORIGIN" b.txt b "origin move"
printf 'changed\n' >> "$FX_LOCAL/a.txt"
before="$(head_of "$FX_LOCAL")"; status_before="$(g -C "$FX_LOCAL" status --porcelain)"
run_main "$FX_LOCAL"
assert_eq 1 "$CODE" "main: dirty tree -> exit 1"
assert_has "a.txt" "$OUT" "main: dirty output prints the file"
assert_eq "$before" "$(head_of "$FX_LOCAL")" "main: dirty leaves HEAD unchanged"
assert_eq "$status_before" "$(g -C "$FX_LOCAL" status --porcelain)" "main: dirty leaves the tree unchanged"

new_fixture branch
commit_file "$FX_ORIGIN" b.txt b "origin move"
g -C "$FX_LOCAL" checkout -q -b other
before="$(head_of "$FX_LOCAL")"
run_main "$FX_LOCAL"
assert_eq 1 "$CODE" "main: not on main -> exit 1"
assert_has "other" "$OUT" "main: not-on-main output names the branch"
assert_eq "$before" "$(head_of "$FX_LOCAL")" "main: not-on-main leaves HEAD unchanged"
assert_eq other "$(g -C "$FX_LOCAL" symbolic-ref --short HEAD)" "main: not-on-main stays on its branch"

new_fixture noorigin
g -C "$FX_LOCAL" remote remove origin
before="$(head_of "$FX_LOCAL")"
run_main "$FX_LOCAL"
assert_eq 0 "$CODE" "main: no origin -> exit 0"
assert_has "skip" "$OUT" "main: no origin prints a skip line"
assert_eq "$before" "$(head_of "$FX_LOCAL")" "main: no origin leaves HEAD unchanged"

OUT="$(bash ./launch-checks.sh main 2>&1)"
assert_eq 2 "$?" "main without a repo -> usage, exit 2"

echo "# pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
