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
export CLEANUP_SH=/usr/bin/true   # only the cases below that say so start a sweep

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
if [ "$1" = --times ]; then
  echo "$2" >> "$SCORE_LOG.times"
  exit 0
fi
if [ "$1" = --agent-time ]; then
  echo "$2" >> "$SCORE_LOG.agent"
  echo "| agent_seconds | 7 |" >> "$2/scorecard.md"
  exit 0
fi
echo "$1" >> "$SCORE_LOG"
printf '# Scorecard\n| agent_seconds | 5 |\n' > "$1/scorecard.md"
EOF
SCORE_LOG="$TMP/score.log"
SCORE_GATE="$TMP/score.release"   # absent until the test releases the scorers
: > "$SCORE_LOG"
mkdir -p "$TMP/d/b-12-scored" "$TMP/d/b-13-started"
task_md b-12-scored "done"; echo "# Scorecard" > "$TMP/d/b-12-scored/scorecard.md"
task_md b-13-started landed; : > "$TMP/d/b-13-started/scorecard.log"
# scored before agent_seconds existed: only that row is added; the unfinished one is left alone
task_md b-14-old landed; echo "# Scorecard" > "$TMP/d/b-14-old/scorecard.md"
task_md b-15-reopened implement; echo "# Scorecard" > "$TMP/d/b-15-reopened/scorecard.md"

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

# ---- backfill: an old scorecard gets the agent_seconds row, once
backfilled() { local d; for d in b-12-scored b-14-old; do grep -q '^| agent_seconds |' "$TMP/d/$d/scorecard.md" || return 1; done; }
for _ in $(seq 1 200); do backfilled && break; sleep 0.05; done
assert_eq "b-12-scored b-14-old " "$(xargs -n1 basename < "$SCORE_LOG.agent" | sort | tr '\n' ' ')" "backfill runs --agent-time for finished scorecards without the row only, once each over repeated hook runs"
assert_eq yes "$([ -f "$TMP/d/b-14-old/agent-time.log" ] && echo yes)" "backfill leaves a started marker"
grep -v '^| agent_seconds' "$TMP/d/b-14-old/scorecard.md" > "$TMP/card" && cp "$TMP/card" "$TMP/d/b-14-old/scorecard.md"
run_hook '{"hook_event_name":"UserPromptSubmit","prompt":"x"}' >/dev/null
assert_eq "" "$(grep 'agent time' "$TMP/err")" "the marker stops a second backfill even while the row is missing"
assert_eq "" "$(cat "$TMP/out")" "backfill: nothing on stdout"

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

# ---- lead and cycle time: refreshed once a task is over, after its agent time is there ------------------
TI="$TMP/times"
TI_SCORE="$TI/score.log"
# Args: <id> <status and Now> <type> [<scorecard row>...]
timed() {
  mkdir -p "$TI/d/$1"
  printf '# %s Task\n\nStatus: %s | Updated: 2026-12-06 20:00\nType: %s | Iteration: 0/8 | Lead: t-%s | Ping: t9\n' "$1" "$2" "$3" "$1" > "$TI/d/$1/task.md"
  : > "$TI/d/$1/scorecard.log"
  local card="$TI/d/$1/scorecard.md"
  shift 3
  printf '%s\n' "# Scorecard" "$@" > "$card"
}
agent='| agent_seconds | 5 |'
na='| lead_seconds | n/a (not landed) |'
timed landed "landed | Now: x" build "$na" "$agent"
timed old "landed | Now: x" build '| total_seconds | 303 |' "$agent"
timed research "done | Now: report written" research '| total_seconds | 303 |' "$agent"
timed stopped "done | Now: stopped, dropped" build "$na" "$agent"
timed numbered "landed | Now: x" build '| lead_seconds | 900 |' "$agent"
timed unlanded "done | Now: ready to land" build "$na" "$agent"
timed running "implement | Now: x" build "$na" "$agent"
timed no-agent "landed | Now: x" build "$na"; : > "$TI/d/no-agent/agent-time.log"
ti_sweep() {
  PATH="$TMP/bin:$PATH" HC_LOG="$HC_LOG" DELEGATIONS_DIR="$TI/d" SCORECARD_SH="$TMP/bin/scorecard.sh" SCORE_LOG="$TI_SCORE" \
    bash ./close-done-leads.sh --sweep </dev/null > "$TI/out" 2> "$TI/err"
}
timed_runs() { for _ in $(seq 1 200); do [ "$(grep -c . "$TI_SCORE.times" 2>/dev/null)" -ge "$1" ] && break; sleep 0.05; done
  xargs -n1 basename < "$TI_SCORE.times" | sort | tr '\n' ' '; }
ti_sweep
assert_eq "landed old research stopped " "$(timed_runs 4)" "sweep refreshes the times of each task that is over and has no number yet"
assert_eq "landed old research stopped " "$(cd "$TI/d" && ls -- */times.log | sed 's,/.*,,' | tr '\n' ' ')" "only those get the times.log marker: not a done unlanded build, a running task or a card without agent time"
ti_sweep
assert_eq "" "$(grep 'cycle time' "$TI/err")" "a second sweep refreshes nothing again"
assert_eq "" "$(cat "$TI/out")" "times backfill: nothing on stdout"
echo "$agent" >> "$TI/d/no-agent/scorecard.md"
ti_sweep
assert_eq "landed no-agent old research stopped " "$(timed_runs 5)" "a card gets its times in a later sweep, once it has agent time"

# ---- the branch of a landed build is deleted once nothing needs it --------------------------------
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
BR="$TMP/branches"; REPO="$BR/repo"
git init -q -b main "$REPO"; git -C "$REPO" commit -q --allow-empty -m init
TIP="$(git -C "$REPO" rev-parse main)"

# A scored build task with branch build/<id> at main and no worktree. Args: <id> [<status>] [<Landed sha, - = no line>]
landed_task() {
  local id="$1" status="${2:-landed | Now: landed on main, not pushed}" sha="${3:-$TIP}"
  mkdir -p "$BR/d/$id"
  git -C "$REPO" branch -f "build/$id" main
  { printf '# %s Task\n\nStatus: %s | Updated: 2026-12-06 20:00\n' "$id" "$status"
    [ "$sha" = - ] || echo "Landed: $sha"
    printf 'Type: build | Iteration: 0/8 | Lead: t-%s | Ping: t9\nRepo: %s | Worktree: %s/wt-%s | After: -\n' "$id" "$REPO" "$BR" "$id"
  } > "$BR/d/$id/task.md"
  : > "$BR/d/$id/scorecard.md"
}
# A task that names <pred> in After:. Args: <id> <status> <pred list> [<type>]
dependent() {
  mkdir -p "$BR/d/$1"
  printf '# %s Task\n\nStatus: %s | Updated: 2026-12-06 20:00\nType: %s | Iteration: 0/8 | Lead:  | Ping: t9\nRepo: %s | Worktree: %s/wt-%s | After: %s\n' \
    "$1" "$2" "${4:-build}" "$REPO" "$BR" "$1" "$3" > "$BR/d/$1/task.md"
  : > "$BR/d/$1/scorecard.md"
}
has_branch() { git -C "$REPO" rev-parse -q --verify "refs/heads/build/$1" >/dev/null && echo yes || echo no; }
# the branches are deleted by the cleanup sweep, which close-done-leads.sh starts detached
delete_pass() { DELEGATIONS_DIR="$BR/d" bash ./cleanup.sh sweep >"$BR/out" 2>"$BR/err"; }

landed_task gone
git -C "$REPO" config branch.build/gone.remote origin
landed_task no-score; rm "$BR/d/no-score/scorecard.md"; : > "$BR/d/no-score/scorecard.log"   # scoring started, no card yet
landed_task moved
git -C "$REPO" branch -f build/moved "$(git -C "$REPO" commit-tree -p main -m more 'main^{tree}')"
landed_task no-line "" -
landed_task has-wt-dir; mkdir "$BR/wt-has-wt-dir"
landed_task checked-out; git -C "$REPO" worktree add -q "$BR/elsewhere" build/checked-out
landed_task not-landed "done | Now: all green"
i=0
for status in "queued | Now: waits" "implement | Now: x" "done | Now: all green" "pr | Now: waiting for review" \
  "landing | Now: x" "paused | Now: x" "odd-word | Now: x"; do
  i=$((i + 1)); landed_task "held-$i"; dependent "dep-held-$i" "$status" "held-$i"
done
i=0
for status in "landed | Now: x" "done | Now: stopped" "done | Now: cancelled, a stopped, never launched" \
  "done | Now: declined, never launched" "done | Now: repo not trusted, never launched"; do
  i=$((i + 1)); landed_task "free-$i"; dependent "dep-free-$i" "$status" "free-$i"
done
landed_task read; dependent dep-read "done | Now: report written" read research
landed_task fan-a; landed_task fan-b; dependent dep-fan "queued | Now: waits" "fan-a, fan-b"

delete_pass
assert_eq 0 "$?" "branches: the sweep exits 0"
assert_eq no "$(has_branch gone)" "branches: a landed and scored build loses its branch"
assert_eq 1 "$(grep -c '^removed: branch .*:build/gone (was ' "$BR/out")" "branches: one line per deleted branch"
assert_eq "" "$(git -C "$REPO" config --get branch.build/gone.remote)" "branches: its config section goes too"
assert_eq yes "$(has_branch no-score)" "branches: kept while the scorecard is missing"
assert_eq yes "$(has_branch moved)" "branches: kept when the tip moved"
assert_eq yes "$(has_branch no-line)" "branches: kept without a Landed: line"
assert_eq yes "$(has_branch has-wt-dir)" "branches: kept while the task's worktree is there"
assert_eq yes "$(has_branch checked-out)" "branches: kept while a worktree has it checked out"
assert_eq yes "$(has_branch not-landed)" "branches: kept for a task that is not landed"
for i in 1 2 3 4 5 6 7; do assert_eq yes "$(has_branch "held-$i")" "branches: kept while a dependent is unfinished ($(sed -n 's/^Status: \([^ ]*\).*/\1/p' "$BR/d/dep-held-$i/task.md"))"; done
for i in 1 2 3 4 5; do assert_eq no "$(has_branch "free-$i")" "branches: deleted with a finished dependent ($(sed -n 's/^Status: \(.*\) | Updated.*/\1/p' "$BR/d/dep-free-$i/task.md"))"; done
assert_eq no "$(has_branch read)" "branches: a done research dependent is finished"
assert_eq "yes yes" "$(has_branch fan-a) $(has_branch fan-b)" "branches: every id of an After: list is held"

dependent dep-fan "landed | Now: x" "fan-a, fan-b"
delete_pass
assert_eq "no no" "$(has_branch fan-a) $(has_branch fan-b)" "branches: deleted once the dependent landed"
delete_pass
assert_eq "" "$(cat "$BR/out" "$BR/err")" "branches: a pass over deleted branches says nothing"

# ---- the cleanup sweep is started from the watcher's call and from the hook, detached ------------------------
cat > "$TMP/bin/cleanup.sh" <<'EOF'
#!/bin/bash
# waits for CLEAN_GATE, so a caller that waits for the sweep is caught
for _ in $(seq 1 200); do [ -e "$CLEAN_GATE" ] && break; sleep 0.05; done
echo "$1 $DELEGATIONS_DIR" >> "$CLEAN_LOG"
EOF
export CLEAN_LOG="$TMP/clean.log" CLEAN_GATE="$TMP/clean.release" HC_LOG   # the stub hc logs next to HC_LOG
swept() { for _ in $(seq 1 200); do [ "$(grep -c . "$CLEAN_LOG" 2>/dev/null)" -ge "$1" ] && return 0; sleep 0.05; done; return 1; }
for call in --sweep hook; do
  : > "$CLEAN_LOG"; rm -f "$CLEAN_GATE"
  if [ "$call" = hook ]; then
    printf '{"hook_event_name":"UserPromptSubmit"}\n' | PATH="$TMP/bin:$PATH" DELEGATIONS_DIR="$BR/d" CLEANUP_SH="$TMP/bin/cleanup.sh" \
      SCORECARD_SH="$TMP/bin/scorecard.sh" SCORE_LOG="$SCORE_LOG" bash ./close-done-leads.sh 2>"$BR/err" | cat > "$BR/out"
  else
    PATH="$TMP/bin:$PATH" DELEGATIONS_DIR="$BR/d" CLEANUP_SH="$TMP/bin/cleanup.sh" \
      SCORECARD_SH="$TMP/bin/scorecard.sh" SCORE_LOG="$SCORE_LOG" bash ./close-done-leads.sh --sweep </dev/null 2>"$BR/err" | cat > "$BR/out"
  fi
  assert_eq "" "$(cat "$CLEAN_LOG" "$BR/out")" "cleanup ($call): the call returns while the sweep is held, silent on stdout"
  : > "$CLEAN_GATE"; swept 1
  assert_eq "sweep $BR/d" "$(cat "$CLEAN_LOG")" "cleanup ($call): the sweep is started on the same delegations folder"
done

echo "# pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
