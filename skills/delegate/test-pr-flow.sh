#!/bin/bash
#
# test-pr-flow.sh — the watcher's part of pull request delivery (pr-watch.sh): its two pure functions, what it
# does with a job's result, and one whole life of a pull request with the real watcher, pr.sh and git on
# throwaway repos, a stub gh, a stub hc and a scripted lead (fixtures/pr-stubs.sh).

set -u
cd "$(dirname "$0")" || exit 1

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi
}
assert_has() { case "$2" in *"$1"*) ok "$3" ;; *) bad "$3: '$1' not in '$2'" ;; esac; }

. ./fixtures/pr-stubs.sh
export INTAKE_DIR="$TMP/intake" WATCH_DIR="$DELEGATIONS_DIR/.watch" HCS="$TMP/hc" SCORECARD_SH="$TMP/score.sh"
mkdir -p "$INTAKE_DIR" "$WATCH_DIR" "$HCS"; : > "$HCS/live"; : > "$HCS/log"
# shellcheck disable=SC2016
echo 'echo "$1" >> "$HCS/scored"; printf "%s\n" "| lead_seconds | 0 |" "| agent_seconds | 0 |" > "$1/scorecard.md"' > "$SCORECARD_SH"
. ./delegation-watch.sh || exit 1

# ---- pure: pr_step <Now> <due> <failed> <sent back> --------------------------------------------
assert_eq round "$(pr_step "opening PR" no no no)" "step: opening PR -> round 0, at once"
assert_eq none "$(pr_step "opening PR" no yes no)" "step: opening PR, failed before -> waits"
assert_eq round "$(pr_step "opening PR" yes yes no)" "step: opening PR, failed before, due -> again"
assert_eq publish "$(pr_step "publish round 2" no no no)" "step: publish round -> at once"
assert_eq round "$(pr_step "publish round 2" no no yes)" "step: publish round, sent back -> its lead"
assert_eq none "$(pr_step "publish round 2" no yes no)" "step: publish round, failed before -> waits"
assert_eq publish "$(pr_step "publish round 2" yes yes no)" "step: publish round, failed before, due -> again"
assert_eq publish "$(pr_step "publishing round 2" no no no)" "step: a publish that died -> again"
assert_eq none "$(pr_step "waiting for review" no no no)" "step: waiting, not due -> none"
for now in "waiting for review" "approved, ready to merge" "merged, update main" "can't read PR"; do
  assert_eq poll "$(pr_step "$now" yes no no)" "step: $now, due -> poll"
done

# ---- pure: pr_outcome <kind> <word> <in a row> <sent back> -------------------------------------
while read -r want kind word times backs; do
  assert_eq "$want" "$(pr_outcome "$kind" "$word" "$times" "$backs")" "outcome: $kind $word, $times in a row, sent back $backs"
done <<'ROWS'
start-round poll round 1 0
finish poll merged 1 0
finish poll closed 1 0
ping poll diverged 1 0
ok poll ready 1 0
ok poll wait 9 0
ok poll busy 1 0
capped poll capped 1 0
back poll lost 1 0
pause poll lost 1 1
again poll error 2 0
cant-read poll error 3 0
again poll failed 1 0
ok publish done 1 0
ok publish gone 1 0
back publish invalid 1 0
pause publish invalid 1 1
back publish hook 1 1
pause publish hook 1 2
pause publish blocked 1 0
again publish retry 2 0
pause publish retry 3 0
pause publish failed 3 0
ok finish 0 1 0
ping finish 1 1 0
ROWS
assert_eq "yes no yes" "$(pr_due "" 100 60) $(pr_due 50 100 60) $(pr_due 40 100 60)" "due: never tried, too early, in time"

# ---- the hc stub -------------------------------------------------------------------------------
# $HCS/live names the live terminals; run adds one and starts $HCS/lead.sh <name> when it is there; send logs.
cat > "$TMP/bin/hc" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$HCS/log"
case "$1" in
  get) if grep -qx -- "$2" "$HCS/live"; then echo '{"state": "live", "status": {"state": "working"}}'; else echo '{"error": "nf"}'; exit 1; fi ;;
  ls)
    case "$*" in *role=intake*) echo '{"terminals": []}'; exit 0 ;; esac
    jq -R -s '{terminals: [split("\n")[] | select(. != "") | {id: ., name: ., address: ., state: "live", labels: {role: "lead", task: (ltrimstr("t-") | sub("-[0-9]+$"; ""))}}]}' "$HCS/live" ;;
  run)
    while [ $# -gt 0 ]; do [ "$1" != --name ] || name="$2"; shift; done
    echo "$name" >> "$HCS/live"
    [ ! -f "$HCS/lead.sh" ] || nohup bash "$HCS/lead.sh" "$name" </dev/null >> "$HCS/lead.log" 2>&1 & ;;
  kill) grep -vx -- "$2" "$HCS/live" > "$HCS/live.new"; mv "$HCS/live.new" "$HCS/live" ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/hc"
export HARLO_LEADS_SESSION=leads

# ---- results, with a scripted pr.sh ------------------------------------------------------------
# $TMP/answer-<sub> is its last line, $TMP/rc-<sub> its exit code; calls are logged.
cat > "$TMP/fake-pr.sh" <<STUB
echo "\$1" >> "$TMP/fake.log"; cat "$TMP/answer-\$1"; exit "\$(cat "$TMP/rc-\$1" 2>/dev/null || echo 0)"
STUB
real_pr_sh="$PR_SH"
PR_SH="$TMP/fake-pr.sh"
pings() { cat "$DELEGATIONS_DIR/.pings" 2>/dev/null | wc -l | tr -d ' '; }
# Ticks until no job is left. CHECK_EVERY_MIN=0: everything is due.
settle() {
  local i
  for i in $(seq 1 100); do pr_tick >/dev/null; pr_jobs_open || return 0; sleep 0.1; done
  bad "a job never ended"
}
# A scripted pr.sh needs only the task.md of an open pull request, no repo and no remote. Args: <id>
light_waiting() {
  ID="$1"; DIR="$DELEGATIONS_DIR/$1"; TASK="$DIR/task.md"; mkdir -p "$DIR"
  cat > "$TASK" <<TASKMD
# $1 t

Status: pr | Now: waiting for review | Next: x | Blocked on: - | Updated: 2026-01-01 00:00
Type: build | Iteration: 0/8 | Lead:  | Ping: board | Ping-session: leads
Repo: $TMP/none | Worktree: $TMP/none-wt | After: -
PR: https://github.com/o/r/pull/7

## Goal (the user's words)
x
TASKMD
}
fake_case() {
  light_waiting "$1"; set_task_status "pr | Now: $2"; : > "$TMP/fake.log"; : > "$HCS/live"; : > "$HCS/log"
  rm -f "$DELEGATIONS_DIR/.pings" "$TMP"/answer-* "$TMP"/rc-*
}
end_case() { rm -rf "$DIR"; }
once() { pr_tick >/dev/null; while [ "$(pr_job_state "$ID")" = running ]; do sleep 0.05; done; pr_tick >/dev/null; }
CHECK_EVERY_MIN=0

fake_case w-inv "publish round 1"; bash ./task-field.sh set "$TASK" Lead t-w-inv-1; echo t-w-inv-1 > "$HCS/live"
echo '{"publish": "invalid", "round": 1, "reason": "comment 5 | has no reply"}' > "$TMP/answer-publish"; echo 1 > "$TMP/rc-publish"; echo ok > "$TMP/answer-round"
once; assert_eq "1 1 yes" "$(cat "$WATCH_DIR/w-inv.prback")" "invalid: marked to go back to its lead"
pr_tick >/dev/null; assert_eq "publish round " "$(tr '\n' ' ' < "$TMP/fake.log")" "invalid: sent back once"
once; assert_eq "paused | Now: PR publish failed" "$(status_of)" "invalid again: paused"
assert_has "Next: comment 5 / has no reply | Blocked on: your call" "$(sed -n 3p "$TASK")" "invalid again: the reason, no pipe in it"
assert_eq 1 "$(pings)" "invalid again: one ping"
assert_has "answer it: harlo lead attach w-inv" "$(cat "$DELEGATIONS_DIR/.pings")" "invalid again: how to answer"
case "$(cat "$DELEGATIONS_DIR/.pings")" in *"hc attach"*|*HC_SESSION*) bad "invalid again: the ping names hc" ;; *) ok "invalid again: no hc command in the ping" ;; esac
end_case

fake_case w-retry "publish round 1"; echo '{"publish": "retry", "round": 1, "reason": "offline"}' > "$TMP/answer-publish"
once; once; assert_eq "pr | Now: publish round 1" "$(status_of)" "retry twice: still trying"
CHECK_EVERY_MIN=5; pr_tick >/dev/null; assert_eq 2 "$(grep -c . "$TMP/fake.log")" "retry: not before it is due"; CHECK_EVERY_MIN=0
once; assert_eq "paused 1" "$(status_word "$(status_line < "$TASK")") $(pings)" "retry 3 times in a row: paused, one ping"
end_case

fake_case w-err "waiting for review"; echo '{"verdict": "error", "reason": "HTTP 401"}' > "$TMP/answer-poll"
once; once; assert_eq "0 pr | Now: waiting for review" "$(pings) $(status_of)" "poll error twice: quiet"
once; once; assert_eq "1 pr | Now: can't read PR" "$(pings) $(status_of)" "poll error 3 and 4 times: shown, one ping"
end_case

fake_case w-fin "waiting for review"; echo '{"verdict": "merged", "reason": ""}' > "$TMP/answer-poll"; : > "$TMP/answer-finish"; echo 1 > "$TMP/rc-finish"
settle; settle; assert_eq "poll finish poll finish 1" "$(tr '\n' ' ' < "$TMP/fake.log")$(pings)" "finish refused twice for one reason: one ping, tried at every poll"
end_case

fake_case w-slot "waiting for review"; printf 't-a\nt-b\nt-c\n' > "$HCS/live"; echo '{"verdict": "round", "reason": ""}' > "$TMP/answer-poll"; echo no server > "$TMP/answer-round"; echo 1 > "$TMP/rc-round"
once; assert_eq "poll " "$(tr '\n' ' ' < "$TMP/fake.log")" "no free lead slot: no round starts"
assert_eq "pr | Now: waiting for review" "$(status_of)" "no free lead slot: the task waits in pr"
: > "$HCS/live"; once; once; assert_eq "poll poll round poll round 1" "$(tr '\n' ' ' < "$TMP/fake.log")$(pings)" "a slot is free: the round starts; failing twice pings once"
end_case

fake_case w-hung "waiting for review"; echo 'sleep 60 & echo $! > "'"$TMP"'/sleeper"; wait' > "$TMP/hung.sh"; PR_SH="$TMP/hung.sh"
pr_tick >/dev/null; pr_tick >/dev/null; sleep 0.5; assert_eq running "$(pr_job_state w-hung)" "a job runs: no second one, the tick returns"
PR_POLL_MAX_SEC=0; pr_tick >/dev/null
ps -p "$(cat "$TMP/sleeper")" >/dev/null 2>&1 && bad "a hung job is killed with what it started" || ok "a hung job is killed with what it started"
assert_eq "poll:failed 1" "$(cat "$WATCH_DIR/w-hung.prfail")" "a hung job counts as failed"
end_case

fake_case w-merged "waiting for review"; PR_SH="$TMP/fake-pr.sh"; PR_POLL_MAX_SEC=600; echo '{"verdict": "error", "reason": "x"}' > "$TMP/answer-poll"
echo "poll:error 2" > "$WATCH_DIR/w-merged.prfail"; pr_tick >/dev/null; while [ "$(pr_job_state w-merged)" = running ]; do sleep 0.05; done
set_task_status "landed | Now: PR merged"; pr_tick >/dev/null
assert_eq "landed | Now: PR merged" "$(status_of)" "a result that comes after the merge changes nothing"

fake_case w-left "waiting for review"; echo '{"verdict": "merged", "reason": ""}' > "$TMP/answer-poll"
echo 'bash ./task-field.sh set-line "$TASK" Status "Status: landed | Now: PR merged"; echo "pr: worktree kept: it is dirty" >&2; exit 1' > "$TMP/fake-finish"
printf 'if [ "$1" = finish ]; then . "%s"; fi\ncat "%s"\n' "$TMP/fake-finish" "$TMP/answer-poll" > "$TMP/left.sh"; PR_SH="$TMP/left.sh"; export TASK
settle; assert_has "not cleaned up: worktree kept: it is dirty" "$(cat "$DELEGATIONS_DIR/.pings")" "landed with the worktree kept: the user is told why"
assert_eq "landed 1" "$(status_word "$(status_line < "$TASK")") $(pings)" "landed with the worktree kept: one ping, stays landed"
end_case

fake_case w-cap "waiting for review"; PR_SH="$TMP/fake-pr.sh"; echo '{"verdict": "capped", "reason": "3 rounds in a row"}' > "$TMP/answer-poll"
once; once
assert_eq "paused | Now: PR rounds stopped 1" "$(status_of) $(pings)" "capped: paused, one ping"
assert_has "Next: 3 rounds in a row | Blocked on: your call" "$(sed -n 3p "$TASK")" "capped: the reason"
assert_has "press P on its card on the board (or run: bash $TMP/fake-pr.sh open w-cap)" "$(cat "$DELEGATIONS_DIR/.pings")" "capped: how to go on"
end_case

fake_case w-lost "publish round 2"; echo '{"verdict": "lost", "reason": "round 2 ended"}' > "$TMP/answer-poll"; echo ok > "$TMP/answer-round"
put_header "PR round:" "PR round: 2"; pr_job_start w-lost poll; while [ "$(pr_job_state w-lost)" = running ]; do sleep 0.05; done; pr_tick >/dev/null
assert_eq "2 1 yes" "$(cat "$WATCH_DIR/w-lost.prback")" "lost round: back to its lead"
pr_job_start w-lost poll; while [ "$(pr_job_state w-lost)" = running ]; do sleep 0.05; done; pr_tick >/dev/null
assert_eq "paused | Now: PR publish failed 1" "$(status_of) $(pings)" "lost round again: paused, one ping"
assert_eq 3 "$(cat "$DIR/pr/go-on")" "a pause for the user's answer starts the round count again"
end_case

# a round paused on a held reply keeps the watcher alive, any other paused task does not
fake_case w-held x; put_header "PR round:" "PR round: 2"; set_task_status "paused | Now: reply held"
check_cycle >/dev/null 2>&1; assert_eq 1 "$ACTIVE" "reply held: the watcher stays"
bash ./task-field.sh drop-line "$TASK" "PR round"; check_cycle >/dev/null 2>&1; assert_eq 0 "$ACTIVE" "paused without a round: it may leave"
end_case
PR_SH="$real_pr_sh"

# ---- the poll after a publish, real pr.sh, polls 5 minutes apart -------------------------------
# A round on an approved, mergeable PR that was just polled. Args: <id> <"push" or "">
published_case() {
  setup_waiting "$1"; edit view.json '.reviewDecision = "APPROVED"'
  [ -z "$2" ] || { echo x >> "$WT/f"; git -C "$WT" commit -qam more; }
  mkdir -p "$DIR/pr"; echo '{"replies": []}' > "$DIR/pr/round-1.json"
  put_header "PR round:" "PR round: 1"; set_task_status "pr | Now: publish round 1"
  date +%s > "$WATCH_DIR/$ID.prtry"
}
# Ticks until the Status holds <text>, at most <ticks> times. Args: <text> <ticks>
tick_until() {
  local i
  for i in $(seq 1 "$2"); do pr_tick >/dev/null; case "$(status_of)" in *"$1"*) return 0 ;; esac; sleep 0.1; done
}
PR_SH="$PR"; CHECK_EVERY_MIN=5
published_case q-reply ""; tick_until "ready to merge" 100
assert_eq "pr | Now: approved, ready to merge" "$(status_of)" "a round of replies only: polled at once"
end_case
published_case q-push push; tick_until "waiting for review" 100; tick_until "ready to merge" 10
assert_eq "pr | Now: waiting for review" "$(status_of)" "a round that pushed: no poll before it is due"
assert_eq "no no" "$([ -f "$DIR/pr/state.json" ] && echo yes || echo no) $(pr_jobs_open && echo yes || echo no)" "a round that pushed: no poll ran or runs"
end_case
PR_SH="$real_pr_sh"

# ---- one whole life ----------------------------------------------------------------------------
# until_status <text in the Status line> <label>
until_status() {
  local i
  for i in $(seq 1 300); do case "$(status_of)" in *"$1"*) ok "$2"; return 0 ;; esac; sleep 0.2; done
  bad "$2: still '$(status_of)'"; tail -20 "$TMP/watch.log"; return 1
}
rm -rf "$WATCH_DIR" "$DELEGATIONS_DIR/.pings"; rm -f "$HCS/scored"; : > "$HCS/live"; : > "$HCS/log"
setup flow
git -C "$WT" push -q origin "$BRANCH" 2>/dev/null
echo '[{"number": 7, "url": "https://github.com/o/r/pull/7", "baseRefName": "main", "isCrossRepository": false}]' > "$GHS/prs.json"
printf 't-flow\n' > "$HCS/live"
# the scripted lead: round 1 fixes one comment and holds one reply, round 2 (after the answer) releases it
cat > "$HCS/lead.sh" <<LEAD
cd "$WT" || exit 1
until grep -q '| Lead: '"\$1"' ' "$TASK"; do sleep 0.1; done
round="\$(sed -n 's/^PR round: //p' "$TASK" | head -n 1)"
[ -f "$DIR/pr/input-\$round.json" ] || exit 1
echo fix >> f; git commit -qam "fix the comment"
printf '%s' '{"replies": [{"comment": 21, "class": "fixed", "body": "Fixed."}, {"comment": 31, "class": "held", "body": "No, because.", "hold": true, "question": "drop the export?"}]}' > "$DIR/pr/round-\$round.json"
bash "$HARNESS/skills/delegate/task-field.sh" set-line "$TASK" Status "Status: pr | Now: publish round \$round | Next: publish | Blocked on: - | Updated: x"
LEAD
run_pr() { OUT="$(bash "$PR" "$1" "$ID" 2>&1)"; RC=$?; }
run_pr open; assert_eq "0 pr | Now: waiting for review" "$RC $(status_of)" "flow: the open pull request is adopted"

DISPATCH_EVERY_SEC=0.1 CHECK_EVERY_MIN=0 bash "$HARNESS/skills/delegate/delegation-watch.sh" </dev/null > "$TMP/watch.log" 2>&1 &
watcher=$!
trap 'kill "$watcher" 2>/dev/null; rm -rf "$TMP"' EXIT
for _ in $(seq 1 50); do [ -s "$HCS/live" ] || break; sleep 0.2; done
assert_eq "" "$(cat "$HCS/live")" "flow: the build's lead is closed"
comment inline.json 21 ann MEMBER "please fix"; comment issue.json 31 ann MEMBER "and drop the export"
until_status "reply held" "flow: a round ran, was published and holds one reply"
assert_eq "t-flow-1" "$(cat "$HCS/live")" "flow: its lead stays for the answer"
assert_eq "$(tip)" "$(remote_tip)" "flow: the fix is pushed"
assert_has "Fixed." "$(cat "$GHS/inline.json")" "flow: the reply is posted"
case "$(cat "$GHS/issue.json")" in *"No, because."*) bad "flow: the held reply is not posted" ;; *) ok "flow: the held reply is not posted" ;; esac
sleep 2; assert_eq 1 "$(grep -c '^run ' "$HCS/log")" "flow: no new round while it is held"
# the user answered, the lead releases the reply as round 2
printf '%s' '{"replies": [{"comment": 31, "class": "disagreed", "body": "No, because."}]}' > "$DIR/pr/round-2.json"
set_task_status "pr | Now: publish round 2"
until_status "waiting for review" "flow: round 2 is published"
assert_has "No, because." "$(cat "$GHS/issue.json")" "flow: the released reply is posted"
for _ in $(seq 1 50); do [ -s "$HCS/live" ] || break; sleep 0.2; done
assert_eq "" "$(cat "$HCS/live")" "flow: the round's lead is closed"
[ ! -e "$HCS/scored" ] && ok "flow: not scored while in pr" || bad "flow: not scored while in pr"
edit view.json '.reviewDecision = "APPROVED"'
until_status "approved, ready to merge" "flow: approved"
PATH="$TMP/bin:$PATH" squash_merge.sh   # merged on github.com
until_status "landed" "flow: landed"
for _ in $(seq 1 50); do [ -d "$WT" ] || break; sleep 0.2; done   # removed last, after the Status
[ ! -d "$WT" ] && ok "flow: the worktree is gone" || bad "flow: the worktree is gone"
assert_eq "$(git --git-dir="$REMOTE" rev-parse main)" "$(git -C "$REPO" rev-parse main)" "flow: main is up to date"
for _ in $(seq 1 100); do kill -0 "$watcher" 2>/dev/null || break; sleep 0.2; done
kill -0 "$watcher" 2>/dev/null && bad "flow: the watcher leaves when nothing is left" || ok "flow: the watcher leaves when nothing is left"
assert_eq "$DIR" "$(cat "$HCS/scored" 2>/dev/null)" "flow: scored once, at landed"
assert_eq "" "$(cat "$DELEGATIONS_DIR/.pings" 2>/dev/null)" "flow: the watcher sent no ping"
assert_eq 1 "$(grep -c '^run ' "$HCS/log")" "flow: one lead was started in all"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
