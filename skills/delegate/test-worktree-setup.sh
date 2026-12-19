#!/bin/bash
#
# test-worktree-setup.sh — tests for worktree-setup.sh: the `## Worktree setup` section parser
# (pure) and the run (result line, exit code, log, cwd and env the command sees), on temp repos.

set -u
cd "$(dirname "$0")" || exit 1
SETUP="$PWD/worktree-setup.sh"
. "$SETUP"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
eq()  { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3: expected '$1', got '$2'"; fi; }

MARK=$((300000 + $$))   # unique per run: a sleep marker no other run shares
TMP="$(mktemp -d)"
LEFT=""   # pid files of processes the tests start; killed on exit whatever happened
leftovers() { local f; for f in $LEFT; do [ -s "$f" ] && kill -9 "$(cat "$f")" 2>/dev/null; done; pkill -9 -f "sleep $MARK" 2>/dev/null; rm -rf "$TMP"; }
trap leftovers EXIT

# ---- setup_command (pure, stdin = CLAUDE.md) ----
eq "bash scripts/wt.sh" "$(printf '# X\n\n## Worktree setup\n- setup: bash scripts/wt.sh\n\n## Verify\n- t: x\n' | setup_command)" "section present"
eq "" "$(printf '# X\n\n## Verify\n- t: x\n' | setup_command)" "section absent"
eq "" "$(printf '## Verify\n- setup: bash nope.sh\n' | setup_command)" "setup line in another section is ignored"
eq "bash a.sh --x  y" "$(printf '## Worktree setup  \n-   setup:   bash a.sh --x  y  \n' | setup_command)" "extra spaces trimmed, inner kept"
eq "cp -n a b" "$(printf '## Worktree setup\n- setup: `cp -n a b`\n' | setup_command)" "backticks stripped"
eq "" "$(printf '## Worktree setup\n- other: x\n- setup:\n' | setup_command)" "empty command is none"
eq "bash first.sh" "$(printf '## Intro\n## Worktree setup\nprose\n- setup: bash first.sh\n- setup: bash second.sh\n## After\n' | setup_command)" "prose around, first line wins"

# ---- run ----
mkrepo() { # <name> <claude.md body>
  R="$TMP/$1"; W="$TMP/$1-wt"; L="$TMP/$1.log"
  rm -rf "$R" "$W"; mkdir -p "$R" "$W"
  printf '%s\n' "$2" > "$W/CLAUDE.md"
  printf '## Worktree setup\n- setup: echo main-checkout-setup\n' > "$R/CLAUDE.md"   # must never be used
}
run() { OUT="$(bash "$SETUP" "$R" "$W" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }

mkrepo none '# Demo'
run "$L"
eq "0|setup: none" "$RC|$OUT" "none: line and exit 0"
[ ! -e "$L" ] && ok "none: no log" || bad "none: no log"

mkrepo okr '## Worktree setup
- setup: echo "cwd=$PWD repo=$HARLO_REPO wt=$HARLO_WORKTREE"; echo "path=${PATH%%:*}"'
run "$L"
eq "0|setup: ok (echo \"cwd=\$PWD repo=\$HARLO_REPO wt=\$HARLO_WORKTREE\"; echo \"path=\${PATH%%:*}\")" "$RC|$OUT" "ok: one line, exit 0"
eq "" "$ERR" "ok: nothing on stderr"
eq "cwd=$W repo=$R wt=$W" "$(sed -n 1p "$L")" "command sees cwd, HARLO_REPO, HARLO_WORKTREE"

# one source: the worktree's CLAUDE.md decides, not the main checkout's
mkrepo none2 '# Demo'
run "$L"
eq "0|setup: none" "$RC|$OUT" "worktree declares none, main declares one: none"
mkrepo ws '## Worktree setup
- setup: echo from-worktree'
run "$L"
eq "0|setup: ok (echo from-worktree)" "$RC|$OUT" "worktree's setup runs, not the main checkout's"
rm "$W/CLAUDE.md"
run "$L"
eq "0|setup: none" "$RC|$OUT" "no CLAUDE.md in the worktree: none"
mkrepo okr '## Worktree setup
- setup: echo "cwd=$PWD repo=$HARLO_REPO wt=$HARLO_WORKTREE"; echo "path=${PATH%%:*}"'
run "$L"

# the repo's Node first on PATH
mkdir -p "$TMP/nvm/v20.1.0/bin"; touch "$TMP/nvm/v20.1.0/bin/node"; chmod +x "$TMP/nvm/v20.1.0/bin/node"
echo 20 > "$R/.nvmrc"
NODE_VERSION_ROOTS="$TMP/nvm" run "$L"
eq "path=$TMP/nvm/v20.1.0/bin" "$(sed -n 2p "$L")" "repo's Node is first on PATH"

# no log argument: runs, no file
mkrepo nolog '## Worktree setup
- setup: touch ran.txt'
run
eq "0|setup: ok (touch ran.txt)" "$RC|$OUT" "no log file: ok"
[ -f "$W/ran.txt" ] && ok "no log file: command ran in the worktree" || bad "no log file: command ran in the worktree"

mkrepo bad '## Worktree setup
- setup: echo one; echo two >&2; echo three; exit 3'
run "$L"
eq "1|setup: failed (exit 3, echo one; echo two >&2; echo three; exit 3)" "$RC|$OUT" "failed: line and exit 1"
eq "one
two
three" "$(cat "$L")" "failed: log holds the full output"
eq "one
two
three" "$ERR" "failed: output tail on stderr"

mkrepo long '## Worktree setup
- setup: for i in $(seq 1 30); do echo line$i; done; exit 1'
run "$L"
eq "20|line30|line11" "$(printf '%s\n' "$ERR" | wc -l | tr -d ' ')|$(printf '%s\n' "$ERR" | tail -1)|$(printf '%s\n' "$ERR" | head -1)" "failed: stderr is the last 20 lines"

# stdin is /dev/null: a command that reads stdin ends at once instead of waiting on the caller's stdin
mkrepo stdin '## Worktree setup
- setup: cat; echo eof-seen'
START=$SECONDS
OUT="$(exec 0< <(sleep 5); bash "$SETUP" "$R" "$W" "$L" 2>/dev/null)"; RC=$?
eq "0|eof-seen" "$RC|$(cat "$L")" "stdin: the command sees EOF, not the caller's stdin"
[ $((SECONDS - START)) -lt 4 ] && ok "stdin: returned without waiting on the caller" || bad "stdin: returned without waiting on the caller"

# time limit: WORKTREE_SETUP_TIMEOUT_SEC (default 540)
mkrepo slow '## Worktree setup
- setup: echo started; sleep 30'
START=$SECONDS
WORKTREE_SETUP_TIMEOUT_SEC=1 run "$L"
eq "1|setup: failed (timeout 1s, echo started; sleep 30)" "$RC|$OUT" "timeout: line and exit 1"
[ $((SECONDS - START)) -lt 10 ] && ok "timeout: stopped at the limit" || bad "timeout: stopped at the limit"
eq "started" "$(cat "$L")" "timeout: output so far is in the log"
eq "started" "$ERR" "timeout: output tail on stderr"

# a step after the slow one never runs, a grandchild is gone, a command that ignores TERM still ends
mkrepo after '## Worktree setup
- setup: sleep 30; touch after.txt'
WORKTREE_SETUP_TIMEOUT_SEC=1 run "$L"
eq "1|setup: failed (timeout 1s, sleep 30; touch after.txt)" "$RC|$OUT" "timeout: the next step's command line"
eq "" "$(cat "$L")" "timeout: no job-control message in the log"
eq "" "$ERR" "timeout: no job-control message on stderr"
sleep 1
[ ! -e "$W/after.txt" ] && ok "timeout: the step after the slow one never ran" || bad "timeout: the step after the slow one never ran"

mkrepo grand '## Worktree setup
- setup: bash -c "sleep 30 & echo \$! > gc.pid; wait"; touch late.txt'
WORKTREE_SETUP_TIMEOUT_SEC=1 run "$L"
GC="$(cat "$W/gc.pid" 2>/dev/null)"
sleep 1
if [ -n "$GC" ] && ! kill -0 "$GC" 2>/dev/null; then ok "timeout: the grandchild is gone"; else bad "timeout: the grandchild ($GC) is still running"; kill "$GC" 2>/dev/null; fi
[ ! -e "$W/late.txt" ] && ok "timeout: nothing runs after the group is stopped" || bad "timeout: nothing runs after the group is stopped"

mkrepo trap '## Worktree setup
- setup: trap "" TERM; echo $$ > tp.pid; sleep 30'
START=$SECONDS
WORKTREE_SETUP_TIMEOUT_SEC=1 run "$L"
eq "1|setup: failed (timeout 1s, trap \"\" TERM; echo \$\$ > tp.pid; sleep 30)" "$RC|$OUT" "timeout: a command that traps TERM is reported"
[ $((SECONDS - START)) -lt 6 ] && ok "timeout: a command that traps TERM ends shortly after the limit" || bad "timeout: a command that traps TERM ends shortly after the limit"
TP="$(cat "$W/tp.pid" 2>/dev/null)"
if [ -n "$TP" ] && ! kill -0 "$TP" 2>/dev/null; then ok "timeout: the TERM-ignoring command is gone"; else bad "timeout: the TERM-ignoring command ($TP) is still running"; kill -9 "$TP" 2>/dev/null; fi

# processes that leave the original process group are still stopped by a timeout (found by parent pid)
gone() { # <pid file> <label>
  local f="$1" pid i
  LEFT="$LEFT $f"
  pid="$(cat "$f" 2>/dev/null)"
  for i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$pid" 2>/dev/null || break; sleep 0.2; done
  if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then ok "$2: gone"; else bad "$2: pid '$pid' still running"; fi
}
mkrepo own1 '## Worktree setup
- setup: bash -c "set -m; sleep 30 & echo \$! > $HARLO_WORKTREE/own1.pid; wait"'
WORKTREE_SETUP_TIMEOUT_SEC=1 run "$L"
eq "1" "$RC" "own group via set -m: timeout, exit 1"
gone "$W/own1.pid" "own group via set -m: the background job"
mkrepo own2 '## Worktree setup
- setup: perl -e "setpgrp(0,0); open F, \">own2.pid\"; print F \$\$; close F; exec \"sleep\", \"30\""; true'
WORKTREE_SETUP_TIMEOUT_SEC=1 run "$L"
eq "1" "$RC" "setpgrp child: timeout, exit 1"
gone "$W/own2.pid" "setpgrp child"
if command -v timeout >/dev/null 2>&1; then
  mkrepo own3 '## Worktree setup
- setup: timeout 60 bash -c "echo \$\$ > own3.pid; sleep 30"; true'
  WORKTREE_SETUP_TIMEOUT_SEC=1 run "$L"
  eq "1" "$RC" "timeout(1) wrapper: timeout, exit 1"
  gone "$W/own3.pid" "timeout(1) wrapper: the wrapped bash"
fi

# TERM to worktree-setup.sh itself stops the setup and its children, exits 128+15
mkrepo sig '## Worktree setup
- setup: bash -c "sleep 30 & echo \$! > kid.pid; echo \$\$ > top.pid; wait"'
bash "$SETUP" "$R" "$W" "$L" > "$TMP/sig.out" 2>/dev/null &
SPID=$!
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -s "$W/kid.pid" ] && [ -s "$W/top.pid" ] && break; sleep 0.2; done
LEFT="$LEFT $W/kid.pid $W/top.pid"
kill -TERM "$SPID"
wait "$SPID"; RC=$?
eq "143" "$RC" "TERM to the script: exit 143"
eq "" "$(cat "$TMP/sig.out")" "TERM to the script: no result line"
gone "$W/kid.pid" "TERM to the script: the setup's child"
gone "$W/top.pid" "TERM to the script: the setup itself"

# a setup that traps TERM and starts its next step in a new group: the step started during the grace is stopped too
mkrepo again '## Worktree setup
- setup: trap "echo got" TERM; for i in 1 2 3 4 5 6; do perl -e "setpgrp(0,0); exec \"sleep\", \"'"$MARK"'\""; done'
WORKTREE_SETUP_TIMEOUT_SEC=1 run "$L"
eq "1" "$RC" "TERM trapped, next step in a new group: timeout, exit 1"
sleep 1
eq "" "$(pgrep -f "sleep $MARK")" "TERM trapped, next step in a new group: nothing left running"

# a signal with no log file removes the temp output file
mkdir "$TMP/tmpd"
mkrepo sigtmp '## Worktree setup
- setup: echo $$ > top.pid; sleep 30'
TMPDIR="$TMP/tmpd" bash "$SETUP" "$R" "$W" > /dev/null 2>&1 &
SPID=$!
for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do [ -s "$W/top.pid" ] && break; sleep 0.2; done
LEFT="$LEFT $W/top.pid"
eq "1" "$(ls "$TMP/tmpd" | wc -l | tr -d ' ')" "signal, no log: the temp file exists while the setup runs"
kill -TERM "$SPID"; wait "$SPID"
eq "0" "$(ls "$TMP/tmpd" | wc -l | tr -d ' ')" "signal, no log: the temp output file is removed"

# a worktree that does not exist
mkrepo gone '## Worktree setup
- setup: echo hi'
rm -rf "$W"
run "$L"
eq "1|setup: failed (no worktree $W)" "$RC|$OUT" "no worktree: line and exit 1"
eq "worktree-setup: no worktree at $W" "$ERR" "no worktree: clear stderr reason"

[ "$FAIL" -eq 0 ]
