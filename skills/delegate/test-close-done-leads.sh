#!/bin/bash
#
# test-close-done-leads.sh — unit tests for close-done-leads.sh (no real hc needed).
# Sources the script (main does not run when sourced) and asserts the pure
# done-kill guard and the terminal-name -> task mapper, then runs the
# UserPromptSubmit sweep as a script against fixture task folders with a fake
# `hc` on PATH that logs its calls, and a fake scorecard.sh (SCORECARD_SH) for
# the background scoring of finished tasks. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
. ./close-done-leads.sh || { echo "cannot source close-done-leads.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# ---- done-kill guard (pure) --------------------------------------------------
assert_eq yes "$(done_kill "done")" "done -> kill"
assert_eq yes "$(done_kill landed)" "landed -> kill"
assert_eq yes "$(done_kill landing)" "landing -> kill (implies done)"
assert_eq yes "$(done_kill pr "waiting for review")" "pr, no round -> kill"
assert_eq yes "$(done_kill pr "opening PR")" "pr, the build's lead -> kill"
assert_eq no "$(done_kill pr "publish round 2")" "pr, a round to publish -> no kill"
assert_eq no "$(done_kill pr "publishing round 2")" "pr, publishing -> no kill"
assert_eq no "$(done_kill paused "reply held")" "reply held -> no kill"
assert_eq no "$(done_kill launching)" "launching -> no kill"
assert_eq no "$(done_kill paused)" "paused -> no kill"
assert_eq no "$(done_kill implement)" "unfinished build -> no kill"
assert_eq no "$(done_kill research)" "unfinished research -> no kill"
assert_eq no "$(done_kill "")" "empty status -> no kill"

# ---- scorecard due (pure) -----------------------------------------------------
assert_eq yes "$(score_due "done")" "done -> scored"
assert_eq yes "$(score_due landed)" "landed -> scored"
assert_eq no "$(score_due landing)" "landing -> not yet (scored once landed)"
assert_eq no "$(score_due pr)" "pr -> not yet (scored once landed)"
assert_eq no "$(score_due paused)" "paused -> not scored"

# ---- terminal name -> task (pure) --------------------------------------------
assert_eq b-1-x "$(lead_task t-b-1-x b-1-x b-2-y)" "t-<id> -> id"
assert_eq b-1-x "$(lead_task t-b-1-x-3 b-1-x b-2-y)" "t-<id>-<n> -> id"
assert_eq b-1 "$(lead_task t-b-1 b-1 b-1-2)" "exact id wins over a digit-suffixed id"
assert_eq "" "$(lead_task t-b-1-2 b-1 b-1-2)" "name matching two task ids (t-b-1-2 = b-1-2 or b-1 handoff 2) -> ambiguous, nothing"
assert_eq b-1-2 "$(lead_task t-b-1-2 b-1-2 b-5)" "unambiguous digit-ending id -> id"
assert_eq b-1 "$(lead_task t-b-1-3 b-1 b-1-2)" "t-<id>-<n> with a sibling id ending in digits"
assert_eq "" "$(lead_task t-b-1-x-y b-1-x)" "non-digit suffix -> nothing"
assert_eq "" "$(lead_task t-b-9-z b-1-x)" "unknown task -> nothing"
assert_eq "" "$(lead_task b-1-x b-1-x)" "name without t- prefix -> nothing"
assert_eq "" "$(lead_task t-b-1-x)" "no task ids -> nothing"

# ---- hook paths, run as a script with a fake hc ------------------------------
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin"
HC_LOG="$TMP/hc.log"
# Fake hc mirroring the real shape: `ls --json` terminals carry no labels;
# `--label role=lead` filters server-side; kill logs.
cat > "$TMP/bin/hc" <<'EOF'
#!/bin/bash
echo "$*" >> "$HC_LOG"
echo "$HC_SESSION $*" >> "$HC_LOG.sessions"
case "$1" in
  ls)
    # the default session holds one legacy lead of a done task
    if [ "$HC_SESSION" = default ]; then echo '{"terminals":[{"name":"t-b-6-legacy","state":"live"}]}'; exit 0; fi
    echo '{"terminals":[{"name":"t-b-1-done","state":"live"},{"name":"t-b-1-done-1","state":"exited"},{"name":"t-b-2-open","state":"live"},{"name":"t-b-3-paused","state":"live"},{"name":"t-b-4-done-2","state":"live"},{"name":"t-b-9-missing","state":"live"},{"name":"t-b-7-amb-2","state":"live"},{"name":"t-b-10-landed","state":"live"},{"name":"t-b-11-launching","state":"live"}]}'
  ;;
esac
exit 0
EOF
chmod +x "$TMP/bin/hc"

task_md() {  # args: <id> <status word>
  mkdir -p "$TMP/d/$1"
  printf '# %s Task\n\nStatus: %s | Now: x | Updated: 2026-12-06 20:00\nType: build | Iteration: 0/8 | Lead: t-%s | Ping: t9\n' \
    "$1" "$2" "$1" > "$TMP/d/$1/task.md"
}
task_md b-1-done "done"
task_md b-2-open implement
task_md b-3-paused paused
task_md b-4-done-2 "done"
task_md b-7-amb implement
task_md b-6-legacy "done"
task_md b-10-landed landed
task_md b-11-launching launching
task_md b-7-amb-2 "done"
# a chained task: queued, empty Lead:, After: on the Repo line; its leads session never lists a lead for it
mkdir -p "$TMP/d/b-8-next"
printf '# b-8-next Task\n\nStatus: queued | Now: waits for b-1-done | Updated: 2026-12-06 20:00\nType: build | Iteration: 0/8 | Lead:  | Ping: t9\nRepo: /r | Worktree: /w | After: b-1-done\n' > "$TMP/d/b-8-next/task.md"

# Fake scorer: records each task dir it scores and writes its scorecard.md.
cat > "$TMP/bin/scorecard.sh" <<'EOF'
#!/bin/bash
# With SCORE_GATE set (run_hook sets it) the scorer waits for that file, so a hook that waits for the
# scorer is caught; the wait has a deadline (10 s), then the scorer goes on.
if [ -n "${SCORE_GATE:-}" ]; then
  for _ in $(seq 1 200); do [ -e "$SCORE_GATE" ] && break; sleep 0.05; done
fi
echo "$1" >> "$SCORE_LOG"
echo "# Scorecard" > "$1/scorecard.md"
EOF
SCORE_LOG="$TMP/score.log"
SCORE_GATE="$TMP/score.release"   # absent until the test releases the scorers
: > "$SCORE_LOG"
mkdir -p "$TMP/d/b-12-scored" "$TMP/d/b-13-started"
task_md b-12-scored "done"; echo "# Scorecard" > "$TMP/d/b-12-scored/scorecard.md"
task_md b-13-started landed; : > "$TMP/d/b-13-started/scorecard.log"

run_hook() {  # args: <hook JSON>; prints exit code, hc calls go to HC_LOG
  : > "$HC_LOG"; : > "$HC_LOG.sessions"
  printf '%s\n' "$1" | PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" DELEGATIONS_DIR="$TMP/d" \
    SCORECARD_SH="$TMP/bin/scorecard.sh" SCORE_LOG="$SCORE_LOG" SCORE_GATE="$SCORE_GATE" \
    bash ./close-done-leads.sh 2>"$TMP/err" | cat > "$TMP/out"  # a pipe, as Claude Code reads it
  echo "${PIPESTATUS[1]}"
}
kills() { grep '^kill' "$HC_LOG" | sort | tr '\n' ' '; }

now_ms() { perl -MTime::HiRes=time -e 'printf "%d\n", time * 1000'; }   # milliseconds: bash $SECONDS is whole seconds and flakes across a boundary
start=$(now_ms)
assert_eq 0 "$(run_hook '{"hook_event_name":"UserPromptSubmit","prompt":"anything"}')" "prompt exits 0"
assert_eq yes "$([ $(($(now_ms) - start)) -lt 2000 ] && echo yes)" "prompt returns while the scorer is still held: scoring never blocks the hook"
assert_eq 0 "$(grep -c . "$SCORE_LOG")" "no task is scored yet: the scorer is held"
assert_eq "kill t-b-1-done kill t-b-10-landed kill t-b-4-done-2 kill t-b-6-legacy " "$(kills)" "sweep kills live leads of done and landed tasks only (not launching), in both sessions"
assert_eq "leads kill t-b-1-done|leads kill t-b-4-done-2|leads kill t-b-10-landed|default kill t-b-6-legacy" "$(grep ' kill ' "$HC_LOG.sessions" | paste -sd'|' -)" "sweep kills in the session the lead was listed in"
assert_eq 2 "$(grep -c '^ls' "$HC_LOG")" "sweep lists leads once per session"
assert_eq "leads ls --json --label role=lead|default ls --json --label role=lead" "$(grep ' ls ' "$HC_LOG.sessions" | paste -sd'|' -)" "sweep asks the leads session, then the default session, for role=lead terminals"
assert_eq "" "$(cat "$TMP/out")" "sweep prints nothing on stdout"
assert_eq "no" "$(DELEGATIONS_DIR="$TMP/d" task_done b-8-next)" "queued task is not done: its lead is never swept"
assert_eq "no" "$(done_kill queued)" "queued -> no kill"

# ---- scorecard trigger: done and landed tasks without a scorecard get one, in the background
: > "$SCORE_GATE"
scored_all() { local d; for d in b-1-done b-10-landed b-4-done-2 b-6-legacy b-7-amb-2; do [ -f "$TMP/d/$d/scorecard.md" ] || return 1; done; }
for _ in $(seq 1 200); do scored_all && break; sleep 0.05; done   # the scorer's last write is scorecard.md
assert_eq "b-1-done b-10-landed b-4-done-2 b-6-legacy b-7-amb-2 " "$(xargs -n1 basename < "$SCORE_LOG" | sort | tr '\n' ' ')" "sweep scores each done or landed task without scorecard.md or scorecard.log, once"
assert_eq yes "$([ -f "$TMP/d/b-1-done/scorecard.log" ] && echo yes)" "a scored task gets a scorecard.log (the started marker)"
assert_eq yes "$([ -f "$TMP/d/b-1-done/scorecard.md" ] && echo yes)" "the scorer ran detached and wrote scorecard.md"
assert_eq "" "$([ -f "$TMP/d/b-2-open/scorecard.log" ] && echo started)" "unfinished task is not scored"
assert_eq "" "$([ -f "$TMP/d/b-8-next/scorecard.log" ] && echo started)" "queued task is not scored"

run_hook '{"hook_event_name":"UserPromptSubmit","prompt":"done: b-1-done"}' >/dev/null
assert_eq "" "$(grep scoring "$TMP/err")" "next prompt starts no second scoring run"
assert_eq 5 "$(grep -c . "$SCORE_LOG")" "next prompt scores nothing again"
assert_eq 2 "$(grep -c '^ls' "$HC_LOG")" "done ping sweeps with one hc ls per session"

assert_eq 0 "$(run_hook '{"hook_event_name":"SessionEnd","reason":"other"}')" "SessionEnd exits 0"
assert_eq "" "$(cat "$HC_LOG")" "SessionEnd calls no hc"

assert_eq 0 "$(run_hook 'not json')" "bad JSON exits 0"
assert_eq "" "$(cat "$HC_LOG")" "bad JSON calls no hc"

# ---- --sweep: the watcher's call, no hook JSON on stdin ------------------------------
# The real script with the fake hc: the done lead is killed and its scorecard started; an
# unfinished or paused task's lead is not.
SW="$TMP/sweep"
mkdir -p "$SW/d/b-1-done" "$SW/d/b-2-open" "$SW/d/b-3-paused"
for pair in "b-1-done:done" "b-2-open:implement" "b-3-paused:paused"; do
  id="${pair%%:*}"; st="${pair#*:}"
  printf '# %s Task\n\nStatus: %s | Now: x | Updated: 2026-12-06 20:00\nType: build | Iteration: 0/8 | Lead: t-%s | Ping: t9\n' "$id" "$st" "$id" > "$SW/d/$id/task.md"
done
SW_SCORE="$SW/score.log"; : > "$SW_SCORE"
: > "$HC_LOG"; : > "$HC_LOG.sessions"
PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" DELEGATIONS_DIR="$SW/d" SCORECARD_SH="$TMP/bin/scorecard.sh" SCORE_LOG="$SW_SCORE" \
  bash ./close-done-leads.sh --sweep </dev/null > "$SW/out" 2> "$SW/err"
assert_eq 0 "$?" "--sweep exits 0"
assert_eq "kill t-b-1-done " "$(kills)" "--sweep kills the done task's lead, not the running or paused task's"
assert_eq "" "$(cat "$SW/out")" "--sweep prints nothing on stdout"
# scorecard.log exists before the fork: wait for the fake scorer's last write, scorecard.md, so no scorer
# is left running when the temp folder goes
for _ in $(seq 1 100); do [ -f "$SW/d/b-1-done/scorecard.md" ] && break; sleep 0.1; done
assert_eq yes "$([ -f "$SW/d/b-1-done/scorecard.log" ] && echo yes)" "--sweep starts the done task's scorecard (scorecard.log is the marker)"
assert_eq "" "$([ -f "$SW/d/b-2-open/scorecard.log" ] && echo started)" "--sweep does not score the running task"
assert_eq "" "$([ -f "$SW/d/b-3-paused/scorecard.log" ] && echo started)" "--sweep does not score the paused task"
: > "$HC_LOG"
PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" DELEGATIONS_DIR="$SW/d" SCORECARD_SH="$TMP/bin/scorecard.sh" SCORE_LOG="$SW_SCORE" \
  bash ./close-done-leads.sh </dev/null >/dev/null 2>&1
assert_eq "" "$(cat "$HC_LOG")" "hook mode is unchanged: empty stdin sweeps nothing"

echo "# pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
