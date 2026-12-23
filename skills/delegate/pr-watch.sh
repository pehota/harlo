#!/bin/bash
#
# pr-watch.sh — the watcher's part of pull request delivery: for every task in Status `pr` it decides what is
# due and runs pr.sh for it. Sourced by delegation-watch.sh, which gives it ping, read_task and
# live_lead_count. Design: docs/delegation/pull-requests.md §6.
#
# Runs on every dispatch tick (pr_tick). poll, publish and finish run in the background, one job per task in
# its own process group, because a pre-push hook takes minutes; the next tick picks up the result. Starting a
# round is short and runs in the tick.
#
# Shape: pr_step (pure: what to start) and pr_outcome (pure: what a result means), the rest is impure.
# Files in WATCH_DIR: <id>.prjob ("<kind> <pid> <epoch>"), .prout, .prerr, .prrc (its output and exit code),
# .prtry (epoch of the last try), .prfail ("<kind:word> <times in a row>"), .prback ("<round> <times sent back>
# <pending yes|no>"), .prpinged (what the last ping was about).

PR_SH="${PR_SH:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pr.sh}"
PR_POLL_MAX_SEC="${PR_POLL_MAX_SEC:-600}"          # a poll or finish running longer is killed (a hung network call)
PR_PUBLISH_MAX_SEC="${PR_PUBLISH_MAX_SEC:-3600}"   # the same for a publish, which runs the repo's pre-push hook

# ---- pure --------------------------------------------------------------------------------------

# What to start for a task in `pr` with no job running: round | publish | poll | none. A step that failed is
# tried again only when due. Args: <Now> <due yes|no> <failed yes|no> <sent back, waits for a lead yes|no>
pr_step() {
  local step
  case "$1" in
    "opening PR") step=round ;;
    "publish round "*) if [ "$4" = yes ]; then step=round; else step=publish; fi ;;
    "publishing round "*) step=publish ;;
    *) if [ "$2" = yes ]; then echo poll; else echo none; fi; return ;;
  esac
  if [ "$3" = yes ] && [ "$2" != yes ]; then echo none; else echo "$step"; fi
}

# What the result of a job means:
#   ok        fine, forget earlier failures      start-round  a lead for the next round
#   finish    merged or closed: clean up         ping         tell the user once, go on polling
#   again     failed, try again when due         cant-read    the same, and show it: 3 failed polls in a row
#   back      the round goes back to its lead    pause        only the user can go on
#   capped    no more rounds until the user looked
# Args: <kind poll|publish|finish> <word: verdict or exit code> <times in a row, this one included>
#       <times this round was sent back before>
pr_outcome() {
  case "$1:$2" in
    poll:round) echo start-round ;;
    poll:merged|poll:closed) echo finish ;;
    poll:diverged) echo ping ;;
    poll:capped) echo capped ;;
    poll:lost) if [ "$4" -lt 1 ]; then echo back; else echo pause; fi ;;
    poll:ready|poll:wait|poll:busy) echo ok ;;
    poll:*) if [ "$3" -ge 3 ]; then echo cant-read; else echo again; fi ;;
    publish:done|publish:gone) echo ok ;;
    publish:invalid) if [ "$4" -lt 1 ]; then echo back; else echo pause; fi ;;
    publish:hook) if [ "$4" -lt 2 ]; then echo back; else echo pause; fi ;;
    publish:blocked) echo pause ;;
    publish:*) if [ "$3" -ge 3 ]; then echo pause; else echo again; fi ;;
    finish:0) echo ok ;;
    *) echo ping ;;
  esac
}

# Yes when <seconds> passed between two epochs. Args: <last epoch or ""> <now> <seconds>
pr_due() {
  if [ -z "$1" ] || [ $(( $2 - $1 )) -ge "$3" ]; then echo yes; else echo no; fi
}

# ---- jobs --------------------------------------------------------------------------------------

# Args: <id> <kind>
pr_job_start() {
  local base="$WATCH_DIR/$1" pid
  rm -f "$base.prrc"
  date +%s > "$base.prtry"
  {
    set -m   # its own process group, so a hung job is killed with everything under it
    # shellcheck disable=SC2016  # expands in the job
    nohup bash -c 'bash "$1" "$2" "$3" > "$4.prout" 2> "$4.prerr"; echo "$?" > "$4.prrc"' pr-job "$PR_SH" "$2" "$1" "$base" </dev/null >/dev/null &
    pid=$!
    set +m
  } 2>/dev/null
  echo "$2 $pid $(date +%s)" > "$base.prjob"
}

# Prints none, running or finished. A job past its time limit is killed and counts as finished (exit 124);
# one that is gone without a result (a reboot) is forgotten. Args: <id>
pr_job_state() {
  local base="$WATCH_DIR/$1" kind="" pid="" since="" max="$PR_POLL_MAX_SEC"
  [ -f "$base.prjob" ] || { echo none; return; }
  read -r kind pid since < "$base.prjob"
  if [ -f "$base.prrc" ]; then echo finished; return; fi
  if ps -p "$pid" -o command= 2>/dev/null | grep -q ' pr-job '; then
    [ "$kind" != publish ] || max="$PR_PUBLISH_MAX_SEC"
    [ "$(pr_due "$since" "$(date +%s)" "$max")" = yes ] || { echo running; return; }
    kill -TERM -- "-$pid" 2>/dev/null; sleep 1; kill -KILL -- "-$pid" 2>/dev/null
    : > "$base.prout"; echo "pr: killed after $max seconds" > "$base.prerr"; echo 124 > "$base.prrc"
    echo finished; return
  fi
  if [ -f "$base.prrc" ]; then echo finished; return; fi
  rm -f "$base.prjob"
  echo none
}

# Succeeds while a job's result is still to be read (the watcher stays alive for it).
pr_jobs_open() {
  local f
  for f in "$WATCH_DIR"/*.prjob; do [ ! -f "$f" ] || return 0; done
  return 1
}

# ---- acting (T_* of read_task) -----------------------------------------------------------------

# Forgets everything about the task's pull request. Args: <id>
pr_forget() {
  rm -f "$WATCH_DIR/$1".pr{try,fail,back,pinged,out,err,rc,job}
}

# Pings once per subject, until it is forgotten. Args: <subject> <text>
pr_ping() {
  local rec="$WATCH_DIR/$T_ID.prpinged"
  [ "$(cat "$rec" 2>/dev/null)" != "$1" ] || return 0
  ping "$2" && printf '%s\n' "$1" > "$rec"
}

# Starts the lead of the next round, or sends the current one back to its lead. No free lead slot: nothing
# changes and the next tick (round 0, a round sent back) or poll tries again; a lead that is still there needs no slot.
pr_start_round() {
  local out live round backs base="$WATCH_DIR/$T_ID"
  if [ -z "$T_LEAD" ] || [ "$T_TERM" != live ]; then
    live="$(live_lead_count)" || return 0
    [ "$live" -lt "$MAX_LEADS" ] || return 0
  fi
  if out="$(PR_LOCK_WAIT_SEC=0 bash "$PR_SH" round "$T_ID" 2>&1 </dev/null)"; then
    echo "$(date '+%F %T') $T_ID: $out"
    rm -f "$base.prfail" "$base.prpinged"
    if [ -f "$base.prback" ]; then
      read -r round backs _ < "$base.prback"
      echo "$round $backs no" > "$base.prback"
    fi
    return 0
  fi
  case "$out" in *"another pr.sh is running"*) return 0 ;; esac
  echo "round 1" > "$base.prfail"; date +%s > "$base.prtry"
  pr_ping "round" "need you: $T_ID: could not start a lead for its pull request: ${out#pr: refused: }. The watcher tries again every $CHECK_EVERY_MIN min."
}

# A reason as the Next of a Status line. Args: <text>
pr_short() { printf '%s' "$1" | tr '|\n' '/ ' | cut -c1-100; }

# No more rounds until the user looked: pr.sh open goes on. No lead runs. Args: <reason>
pr_capped() {
  set_status paused "PR rounds stopped" "$(pr_short "$1")" "your call" || return 0
  pr_forget "$T_ID"
  ping "need you: $T_ID: harlo stopped working on its pull request $(own_line "$T_DIR/task.md" PR): $1. rec: read the last comments and checks there, and comment on GitHub what you want done differently. Then press P on its card on the board (or run: bash $PR_SH open $T_ID)"
}

# Stops the round for the user: publish cannot go on by itself. Its lead stays for the answer, and with the
# answer the round count starts again. Args: <reason> <round>
pr_pause() {
  local reply="its lead is gone, restart it with the Restart line in $T_DIR/task.md"
  [ "$T_TERM" != live ] || reply="answer it: HC_SESSION=$T_SESSION hc attach $T_LEAD"
  set_status paused "PR publish failed" "$(pr_short "$1")" "your call" || return 0
  [[ "$2" =~ ^[0-9]+$ ]] && mkdir -p "$T_DIR/pr" && echo "$(($2 + 1))" > "$T_DIR/pr/go-on"
  rm -f "$WATCH_DIR/$T_ID.prfail" "$WATCH_DIR/$T_ID.prback"
  ping "need you: $T_ID: its pull request round could not be published: $1. Details: $T_DIR/pr/problem.txt. rec: let the lead look at it. $reply"
}

# Reads the result of a finished job and acts on it.
pr_harvest() {
  local base="$WATCH_DIR/$T_ID" kind word reason="" rc key times=0 backs=0 round="" old=""
  read -r kind _ < "$base.prjob"
  rc="$(cat "$base.prrc")"
  case "$kind" in
    finish)
      word="$rc"
      reason="$(sed -n 's/^pr: //p' "$base.prerr" | head -n 1)"
      [ -n "$reason" ] || reason="$(tail -n 1 "$base.prout")" ;;
    *)
      word="$(tail -n 1 "$base.prout" | jq -r '.verdict // .publish // empty' 2>/dev/null)"
      reason="$(tail -n 1 "$base.prout" | jq -r '.reason // empty' 2>/dev/null)"
      [ -n "$word" ] || { word=failed; reason="$(tail -n 1 "$base.prerr")"; } ;;
  esac
  reason="$(printf '%s' "$reason" | tr '\n' ' ' | cut -c1-300)"
  key="$kind:$word"
  [ ! -f "$base.prfail" ] || read -r old times < "$base.prfail"
  [ "$old" = "$key" ] || times=0
  times=$((times + 1))
  if [ "$kind" = publish ] || [ "$word" = lost ]; then
    round="$(status_now "$T_STATUS_LINE")"; round="${round##* }"
    [ ! -f "$base.prback" ] || read -r old backs _ < "$base.prback"
    [ ! -f "$base.prback" ] || [ "$old" = "$round" ] || backs=0
  fi
  rm -f "$base.prjob" "$base.prrc"
  echo "$(date '+%F %T') $T_ID: $key${reason:+ ($reason)}"
  # over, by this finish or by the user meanwhile (merged on the board): never write over that Status. A
  # finish that had to keep the worktree is not tried again, so the user hears it here.
  if [ "$T_STATUS" = landed ] || [ "$T_STATUS" = "done" ]; then
    [ "$kind:$word" = finish:0 ] || [ "$kind" != finish ] || ping "need you: $T_ID: its pull request is over, but not cleaned up: $reason"
    pr_forget "$T_ID"
    return 0
  fi
  case "$(pr_outcome "$kind" "$word" "$times" "$backs")" in
    # .prtry stays after a publish, so the first poll waits its turn: after a push or a CI rerun GitHub may still
    # show the old head or no checks, a false ready or diverged. A publish that did neither says poll_now
    ok) rm -f "$base.prfail" "$base.prpinged"
      if [ "$kind" = publish ]; then
        rm -f "$base.prback"
        [ "$(tail -n 1 "$base.prout" | jq -r .poll_now 2>/dev/null)" != true ] || rm -f "$base.prtry"
      fi ;;
    start-round) rm -f "$base.prfail"; pr_start_round ;;
    finish) rm -f "$base.prfail"; pr_job_start "$T_ID" finish ;;
    ping)
      if [ "$kind" = finish ]; then pr_ping "$key $reason" "need you: $T_ID: its pull request is over, but not cleaned up: $reason"
      else rm -f "$base.prfail"; pr_ping "$key" "need you: $T_ID: $reason. Make both sides equal in $T_DIR/worktree; the watcher goes on by itself."; fi ;;
    again) echo "$key $times" > "$base.prfail" ;;
    cant-read)
      echo "$key $times" > "$base.prfail"
      case "$(status_now "$T_STATUS_LINE")" in "can't read PR") ;; *) set_status pr "can't read PR" "gh auth status" ;; esac
      pr_ping "$key" "need you: $T_ID: cannot read its pull request: $reason. Check: gh auth status. The watcher goes on trying." ;;
    back) rm -f "$base.prfail"; echo "$round $((backs + 1)) yes" > "$base.prback" ;;
    pause) pr_pause "$reason" "$round" ;;
    capped) pr_capped "$reason" ;;
  esac
  return 0
}

# One task. Args: <id>
pr_task() {
  local base="$WATCH_DIR/$1" due failed=no pending=no last=""
  read_task "$DELEGATIONS_DIR/$1"
  case "$(pr_job_state "$1")" in
    running) return 0 ;;
    finished) pr_harvest; return 0 ;;
  esac
  [ "$T_STATUS" = pr ] || return 0
  [ ! -f "$base.prtry" ] || last="$(cat "$base.prtry")"
  due="$(pr_due "$last" "$(date +%s)" $((CHECK_EVERY_MIN * 60)))"
  [ ! -f "$base.prfail" ] || failed=yes
  [ ! -f "$base.prback" ] || ! grep -q ' yes$' "$base.prback" || pending=yes
  case "$(pr_step "$(status_now "$T_STATUS_LINE")" "$due" "$failed" "$pending")" in
    round) pr_start_round ;;
    publish) pr_job_start "$1" publish ;;
    poll) pr_job_start "$1" poll ;;
  esac
  return 0
}

# Every task in `pr`, and every task with a job. Never fails: the watcher's loop goes on.
pr_tick() {
  local id
  for id in $( { grep -lE '^Status: pr( |$)' "$DELEGATIONS_DIR"/*/task.md 2>/dev/null | sed 's,/task\.md$,,'
                 ls "$WATCH_DIR"/*.prjob 2>/dev/null | sed 's,\.prjob$,,'; } | sed 's,.*/,,' | sort -u ); do
    if [ -f "$DELEGATIONS_DIR/$id/task.md" ]; then pr_task "$id"; else pr_forget "$id"; fi
  done
  return 0
}
