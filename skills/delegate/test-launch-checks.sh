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

# ---- trust <repo>: the repo and, for a submodule, its git folder ---------------
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
tg() { git -c commit.gpgsign=false -c init.defaultBranch=main -c protocol.file.allow=always "$@"; }
PLAIN="$TMP/repos/plain"; SUB_SRC="$TMP/repos/sub-src"
SUPER="$TMP/repos/su per's"   # a space and a quote must survive
for r in "$PLAIN" "$SUB_SRC" "$SUPER"; do
  mkdir -p "$r"; tg init -q "$r"; tg -C "$r" commit -q --allow-empty -m base
done
tg -C "$SUPER" submodule add -q "$SUB_SRC" projects/sub >/dev/null 2>&1
SUB="$SUPER/projects/sub"
SUB_GIT="$SUPER/.git/modules/projects/sub"
DELEG="$TMP/.harlo/delegations"

trusted() {  # args: <path>...; a claude.json trusting exactly those
  local p out="" sep=""
  for p in "$@"; do out="$out$sep\"$p\":{\"hasTrustDialogAccepted\":true}"; sep=,; done
  printf '{"projects":{%s}}' "$out"
}
run_repo_trust() {  # args: <repo> <trusted path>...; sets OUT and CODE
  local repo="$1"; shift
  trusted "$@" > "$TMP/.claude.json"
  OUT="$(HOME="$TMP" bash ./launch-checks.sh trust "$repo" 2>&1)"
  CODE=$?
}

run_repo_trust "$PLAIN" "$DELEG" "$PLAIN"
assert_eq 0 "$CODE" "trust repo: folder and repo trusted -> exit 0"
assert_eq "trusted: $DELEG
trusted: $PLAIN" "$OUT" "trust repo: a normal repo has two paths"

run_repo_trust "$PLAIN"
assert_eq 1 "$CODE" "trust repo: nothing trusted -> exit 1"
assert_eq "not trusted: $DELEG
not trusted: $PLAIN" "$OUT" "trust repo: every untrusted path is listed"

run_repo_trust "$PLAIN" "$DELEG" "$TMP/repos"
assert_eq 1 "$CODE" "trust repo: a trusted parent of the repo does not count -> exit 1"

run_repo_trust "$SUB" "$DELEG" "$SUB"
assert_eq 1 "$CODE" "trust submodule: its git folder untrusted -> exit 1"
assert_eq "trusted: $DELEG
trusted: $SUB
not trusted: $SUB_GIT" "$OUT" "trust submodule: three paths, the git folder named"

# ---- accept <task id>, as the user runs it ---------------------------------------
FIX='bash ~/.claude/skills/delegate/launch-checks.sh accept'
task() { mkdir -p "$DELEG/$1"; printf '%s\n' "# $1 T" "Type: build | Lead: -" "Repo: $2 | Worktree: -" > "$DELEG/$1/task.md"; }
task 1225-sub "$SUB"; task 1225-plain "$PLAIN"; task 1225-research -
ln -s "$SUPER" "$TMP/repos/link"; task 1225-link "$TMP/repos/link/projects/sub"
tg -C "$SUB" worktree add -q --detach "$TMP/repos/sub-wt"; task 1225-subwt "$TMP/repos/sub-wt"

# a fake claude that saves trust as the real one does: a linked worktree under its git folder, a cwd
# inside a submodule's git folder under the superproject, else its cwd
mkdir -p "$TMP/stub" "$TMP/wt-tmp" "$TMP/.claude/skills"
ln -s "$PWD" "$TMP/.claude/skills/delegate"
cat > "$TMP/stub/claude" <<'EOS'
#!/bin/bash
key="$(pwd -P)"
gitdir="$(git rev-parse --path-format=absolute --git-dir 2>/dev/null)"
common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)"
[ "$gitdir" = "$common" ] || key="$common"
case "$PWD" in */.git/modules/*) key="${PWD%%/.git/modules/*}" ;; esac
[ -t 0 ] || key="no terminal"
printf '%s\n' "$key" >> "$CLAUDE_LOG"
[ -z "${CLAUDE_DECLINE:-}" ] || exit 0
jq --arg k "$key" '.projects[$k].hasTrustDialogAccepted = true' "$HOME/.claude.json" > "$HOME/c.tmp" && mv "$HOME/c.tmp" "$HOME/.claude.json"
EOS
chmod +x "$TMP/stub/claude"
# pty.spawn never returns on macOS python 3.9 when its stdin is at EOF, so read the terminal here
PTY_RUN='
import os, pty, signal, sys
signal.alarm(20)
pid, fd = pty.fork()
if pid == 0: os.execvp(sys.argv[1], sys.argv[1:])
while True:
    try: data = os.read(fd, 1024)
    except OSError: break
    if not data: break
    os.write(1, data)
sys.exit(os.WEXITSTATUS(os.waitpid(pid, 0)[1]))'
run_fix() {  # args: <shell command> <pasted fix>; on a pseudo terminal; sets OUT and CODE
  : > "$TMP/claude.log"
  OUT="$(HOME="$TMP" PATH="$TMP/stub:$PATH" TMPDIR="$TMP/wt-tmp" CLAUDE_LOG="$TMP/claude.log" \
    python3 -c "$PTY_RUN" $1 -c "$2" </dev/null 2>&1)"
  CODE=$?
}
# fish without the user's config: it puts the real claude in front of the fake one
for sh in bash "fish --no-config"; do
  command -v "${sh%% *}" >/dev/null || continue
  trusted > "$TMP/.claude.json"
  run_fix "$sh" "$FIX 1225-sub"
  assert_eq 0 "$CODE" "$sh: accept, nothing trusted before -> all trusted, exit 0"
  assert_eq "$DELEG
$SUB
$SUB_GIT" "$(cat "$TMP/claude.log")" "$sh: claude opened once per untrusted path"
  assert_eq 2 "$(tg -C "$SUB" worktree list | wc -l | tr -d ' ')" "$sh: no throwaway worktree left registered"
  assert_eq "" "$(ls "$TMP/wt-tmp")" "$sh: no temporary folder left"
done
accept_from() {  # args: <task id> <trusted path>...
  local id="$1"; shift
  trusted "$@" > "$TMP/.claude.json"
  run_fix bash "$FIX $id"
}
accept_from 1225-sub "$DELEG" "$SUB"
assert_eq "$SUB_GIT" "$(cat "$TMP/claude.log")" "accept: trusted paths are not opened again"
CLAUDE_DECLINE=1 accept_from 1225-sub "$DELEG" "$SUB"
assert_eq 1 "$CODE" "accept: declined -> exit 1"
assert_has "not trusted: $SUB_GIT" "$OUT" "accept: declined -> still named"
accept_from 1225-plain "$DELEG"
assert_eq "0 $PLAIN" "$CODE $(cat "$TMP/claude.log")" "accept: a normal repo opens in its main checkout"
accept_from 1225-research
assert_eq "0 $DELEG" "$CODE $(cat "$TMP/claude.log")" "accept: research opens only the delegations folder"
mkdir -p "$TMP/repos/no-git"; task 1225-folder "$TMP/repos/no-git"
sed -i.bak 's/^Type: build/Type: research/' "$DELEG/1225-folder/task.md"
accept_from 1225-folder
assert_eq "0 $DELEG" "$CODE $(cat "$TMP/claude.log")" "accept: research with a plain folder as Repo opens only the delegations folder"
accept_from 1225-link "$DELEG"
assert_eq 0 "$CODE" "accept: a submodule under a symlinked path -> exit 0"
accept_from 1225-subwt "$DELEG"
assert_eq "0 $SUB_GIT" "$CODE $(cat "$TMP/claude.log")" "accept: a submodule's linked worktree needs only the git folder"
accept_from 1225-none "$DELEG"
assert_eq "2 " "$CODE $(cat "$TMP/claude.log")" "accept: unknown task -> exit 2, claude not opened"

: > "$TMP/claude.log"
OUT="$(HOME="$TMP" PATH="$TMP/stub:$PATH" CLAUDE_LOG="$TMP/claude.log" bash ./launch-checks.sh accept 1225-sub </dev/null 2>&1)"
assert_eq "2 " "$? $(cat "$TMP/claude.log")" "accept without a terminal -> refused, claude not opened"

run_repo_trust "$SUB" "$DELEG" "$SUB" "$SUB_GIT"
assert_eq 0 "$CODE" "trust submodule: all three trusted -> exit 0"

# a linked worktree is keyed on its main checkout
tg -C "$PLAIN" worktree add -q -b wt "$TMP/repos/plain-wt" >/dev/null 2>&1
run_repo_trust "$TMP/repos/plain-wt" "$DELEG" "$TMP/repos/plain-wt"
assert_eq 1 "$CODE" "trust linked worktree: only the worktree path trusted -> exit 1"
assert_eq "trusted: $DELEG
not trusted: $PLAIN" "$OUT" "trust linked worktree: names the main checkout"
run_repo_trust "$TMP/repos/plain-wt" "$DELEG" "$PLAIN"
assert_eq 0 "$CODE" "trust linked worktree: main checkout trusted -> exit 0"

mkdir -p "$TMP/repos/nogit"
run_repo_trust "$TMP/repos/nogit" "$DELEG" "$TMP/repos/nogit"
assert_eq 1 "$CODE" "trust: not a git repo -> exit 1"
assert_has "not a git repo: $TMP/repos/nogit" "$OUT" "trust: says it is not a git repo"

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
    DELEGATIONS_DIR="$TMP/deleg" START_WAIT_SEC="${START_WAIT_SEC:-2}" bash ./launch-checks.sh started "${4:-t-r-1-x}" 2>&1)"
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

START_WAIT_SEC=1 run_started 'live -' 1 1
assert_eq 1 "$CODE" "live terminal that never reports (dialog) -> exit 1"
if [ "$SECS" -le 3 ]; then ok "wait is bounded by START_WAIT_SEC (=${SECS}s)"; else bad "wait not bounded: ${SECS}s"; fi
assert_has "not started: t-r-1-x" "$OUT" "says not started"
assert_has "Adding a new directory:" "$OUT" "shows the lead's screen"
assert_eq "read t-r-1-x" "$(grep '^read' "$HC_LOG")" "reads the lead's screen once"
only_reads "dialog"
assert_eq "leads" "$(sort -u "$HC_LOG.sessions")" "get, events and read all run in the leads session"

run_started 'live -' 1 0 t-r-2-old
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

# main only fetches: the main checkout is never touched, the base for the worktree is printed.
new_fixture ahead
commit_file "$FX_ORIGIN" b.txt b "origin move"
head_before="$(head_of "$FX_LOCAL")"; branch_before="$(g -C "$FX_LOCAL" symbolic-ref --short HEAD)"
a_before="$(cat "$FX_LOCAL/a.txt")"
run_main "$FX_LOCAL"
assert_eq 0 "$CODE" "main: origin ahead -> exit 0"
assert_has "base: origin/main" "$OUT" "main: origin ahead prints base: origin/main"
assert_eq "$(head_of "$FX_ORIGIN")" "$(g -C "$FX_LOCAL" rev-parse refs/remotes/origin/main)" "main: origin/main ref is fetched"
assert_eq "$head_before" "$(head_of "$FX_LOCAL")" "main: local HEAD unchanged"
assert_eq "$branch_before" "$(g -C "$FX_LOCAL" symbolic-ref --short HEAD)" "main: local branch unchanged"
assert_eq "" "$(g -C "$FX_LOCAL" status --porcelain)" "main: clean tree stays clean"
assert_eq "$a_before" "$(cat "$FX_LOCAL/a.txt")" "main: tracked file content unchanged"

new_fixture aheaddirty
commit_file "$FX_ORIGIN" b.txt b "origin move"
printf 'changed\n' >> "$FX_LOCAL/a.txt"
head_before="$(head_of "$FX_LOCAL")"; status_before="$(g -C "$FX_LOCAL" status --porcelain)"
a_before="$(cat "$FX_LOCAL/a.txt")"
run_main "$FX_LOCAL"
assert_eq 0 "$CODE" "main: dirty checkout -> exit 0"
assert_has "base: origin/main" "$OUT" "main: dirty checkout prints base: origin/main"
assert_eq "$head_before" "$(head_of "$FX_LOCAL")" "main: dirty checkout HEAD unchanged"
assert_eq "$status_before" "$(g -C "$FX_LOCAL" status --porcelain)" "main: dirty file stays dirty"
assert_eq "$a_before" "$(cat "$FX_LOCAL/a.txt")" "main: dirty file content unchanged"

new_fixture otherbranch
commit_file "$FX_ORIGIN" b.txt b "origin move"
g -C "$FX_LOCAL" checkout -q -b other
run_main "$FX_LOCAL"
assert_eq 0 "$CODE" "main: checkout on another branch -> exit 0"
assert_eq other "$(g -C "$FX_LOCAL" symbolic-ref --short HEAD)" "main: other branch stays checked out"

new_fixture noorigin
g -C "$FX_LOCAL" remote remove origin
before="$(head_of "$FX_LOCAL")"
run_main "$FX_LOCAL"
assert_eq 0 "$CODE" "main: no origin -> exit 0"
assert_has "base: main" "$OUT" "main: no origin prints base: main"
assert_eq "$before" "$(head_of "$FX_LOCAL")" "main: no origin leaves HEAD unchanged"

new_fixture unreachable
g -C "$FX_LOCAL" remote set-url origin "$TMP/fx-unreachable/missing"
before="$(head_of "$FX_LOCAL")"
run_main "$FX_LOCAL"
assert_eq 1 "$CODE" "main: fetch fails -> exit 1"
assert_has "missing" "$OUT" "main: fetch failure shows git's error"
assert_has "do not launch" "$OUT" "main: fetch failure says do not launch"
assert_eq "$before" "$(head_of "$FX_LOCAL")" "main: fetch failure leaves HEAD as it was"

# A worktree made the way SKILL.md step 7 makes it starts at origin/main, with no upstream.
new_fixture wt
commit_file "$FX_ORIGIN" b.txt b "origin move"
run_main "$FX_LOCAL"
base="${OUT##*base: }"
g -C "$FX_LOCAL" worktree add -q --no-track -b build/x "$TMP/fx-wt/worktree" "$base"
assert_eq "$(head_of "$FX_ORIGIN")" "$(head_of "$TMP/fx-wt/worktree")" "worktree: starts at origin/main"
g -C "$TMP/fx-wt/worktree" rev-parse --abbrev-ref '@{u}' >/dev/null 2>&1 && bad "worktree: has an upstream" || ok "worktree: no upstream configured"

OUT="$(bash ./launch-checks.sh main 2>&1)"
assert_eq 2 "$?" "main without a repo -> usage, exit 2"

echo "# pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
