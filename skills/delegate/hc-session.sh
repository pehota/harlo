#!/bin/bash
#
# hc-session.sh — the one home of the hc session the leads run in.
# Design: docs/delegation/tool-mapping.md (leads session).
#
# Leads and the watcher run in their own hc session, so they stay out of the
# user's `hc` picker. Terminal ids are unique only per session, so every hc
# call about a lead goes through hc_leads / hc_for_task and every ping to the
# user goes through ping.sh.
#
# Sourced: defines HARLO_LEADS_SESSION, INTAKE_DIR, HARLO_PERMISSION_MODE, task_field, pred_ids,
# live_names, live_leads, restore_worktree,
# other_repo, repo_preds, chain_pred, report_path, write_atomic, hc_leads,
# watcher_state, wait_watcher, session_for_task, hc_for_task.
# Executed: prints the leads session name, for launch lines:
#   HC_SESSION="$(bash <dir>/hc-session.sh)" hc run ...

HARLO_LEADS_SESSION="${HARLO_LEADS_SESSION:-leads}"   # overridable so tests use a scratch session

# The intake queue: one file per Request (docs/delegation/intake-queue.md). request.sh, dispatch.sh,
# the watcher and the board all read this one default.
INTAKE_DIR="${INTAKE_DIR:-$HOME/.harlo/intake}"

# The --permission-mode of every Claude session harlo starts (an intake, a lead). Nobody watches these sessions.
# Without the flag they take the mode of the machine's own settings, and where that is not auto a headless intake
# is refused and a lead stops at its first prompt. Never bypassPermissions or dontAsk. The Restart lines of
# task-template.md have it as text; test-task-template.sh compares them with this value.
HARLO_PERMISSION_MODE=auto

# Print the value of `<Field>: <value>` from the first header line of task.md
# that carries it. Header fields are `|`-separated, several to a line.
# Exit 2 when the file cannot be read. Args: <task.md> <field>
task_field() {
  local line rest seg
  [ -r "$1" ] || { echo "task_field: cannot read $1" >&2; return 2; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in *"$2: "*) ;; *) continue ;; esac
    rest="$line|"
    while [ -n "$rest" ]; do
      seg="${rest%%|*}"; rest="${rest#*|}"
      seg="${seg#"${seg%%[! ]*}"}"; seg="${seg%"${seg##*[! ]}"}"   # trim spaces
      case "$seg" in "$2: "*) printf '%s\n' "${seg#"$2: "}"; return 0 ;; esac
    done
  done < "$1"
}

# The ids of a queued task's predecessors (After: list, `-` gives none), one per line. Args: <task.md>
pred_ids() {
  task_field "$1" After | tr -d ' ' | tr ',' '\n' | grep -v -e '^-$' -e '^$'
}

# True when a build task and its predecessor are in different repos. Args: <task.md> <predecessor's task.md>
other_repo() {
  local mine theirs
  [ "$(task_field "$1" Type)" = build ] || return 1
  mine="$(task_field "$1" Repo)"; theirs="$(task_field "$2" Repo)"
  mine="${mine/#\~/$HOME}"; theirs="${theirs/#\~/$HOME}"
  [ -n "$mine" ] && [ -n "$theirs" ] && [ "${mine%/}" != "${theirs%/}" ]
}

# The build predecessors in the task's own repo, one id per line; one in another repo only orders the task.
# Args: <task.md> <delegations folder>
repo_preds() {
  local id md
  for id in $(pred_ids "$1"); do
    md="$2/$id/task.md"
    [ ! -f "$md" ] || [ "$(task_field "$md" Type)" != build ] || other_repo "$1" "$md" || echo "$id"
  done
}

# The one predecessor whose branch a build task starts from and rebases onto. Nothing with none or several, or
# when it is landed and its branch is deleted: its commits are on local main. Args: as repo_preds
chain_pred() {
  local pred repo
  pred="$(repo_preds "$1" "$2")"
  case "$pred" in ''|*[[:space:]]*) return 0 ;; esac
  repo="$(task_field "$1" Repo)"
  [ "$(task_field "$2/$pred/task.md" Status)" != landed ] \
    || git -C "${repo/#\~/$HOME}" rev-parse -q --verify "refs/heads/build/$pred" >/dev/null 2>&1 || return 0
  echo "$pred"
}

# Where a task's research report is: artifacts/report.md, else the report.md of an older task folder; with
# neither, artifacts/report.md. The only place bash has this rule. Args: <task dir>
report_path() {
  if [ ! -f "$1/artifacts/report.md" ] && [ -f "$1/report.md" ]; then
    printf '%s\n' "$1/report.md"
  else
    printf '%s\n' "$1/artifacts/report.md"
  fi
}

# Write stdin to a file through a temp file in its folder and mv it over. Arg: <file>
write_atomic() {
  local tmp dir="${1%/*}"
  [ "$dir" != "$1" ] || dir=.
  tmp="$(mktemp "$dir/.tmp.XXXXXX")" || return 1
  cat > "$tmp" && mv "$tmp" "$1" || { rm -f "$tmp"; return 1; }
}

# `hc run` starts a terminal without the caller's env. ENV_ARGS gets VAR=value for each named
# variable that is set and not empty, to put after `env` in a start line. Args: <VAR>...
ENV_ARGS=()
set_env_args() {
  local v
  ENV_ARGS=()
  for v in "$@"; do
    [ -z "${!v:-}" ] || ENV_ARGS+=("$v=${!v}")
  done
}

# The intake lock: a directory INTAKE_DIR/.lock holding `owner` = "<kind> <pid>". request.sh holds it
# from publishing a Request to the end of its watcher check; the watcher holds it for its last
# look at the queue before it exits, and then keeps it: the dead owner marks a watcher that left
# (INTAKE_LOCK_PREV is "watcher" after taking such a lock over). A lock whose owner is dead is stale
# and is taken over. Returns 1 when it cannot get the lock within <seconds>.
# Args: <kind: request|watcher> <seconds>
intake_lock_acquire() {
  local kind="$1" tries=$(( $2 * 5 )) lock="$INTAKE_DIR/.lock" okind pid
  INTAKE_LOCK_PREV=""
  mkdir -p "$INTAKE_DIR" || return 1
  while :; do
    if mkdir "$lock" 2>/dev/null; then
      echo "$kind $$" > "$lock/owner"
      return 0
    fi
    okind=""; pid=""
    read -r okind pid < "$lock/owner" 2>/dev/null || true
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
      INTAKE_LOCK_PREV="$okind"
      rm -rf "$lock"
      continue
    fi
    tries=$(( tries - 1 ))
    [ "$tries" -gt 0 ] || return 1
    sleep 0.2
  done
}

intake_lock_release() {
  rm -rf "$INTAKE_DIR/.lock"
}

# Claim a file by moving it: `ln` then `rm`. Unlike mv it never replaces a file, and with two claimers
# of one source exactly one `ln` succeeds. Returns 1 when the source is gone or the target exists.
# Args: <source> <target>
claim_file() {
  ln "$1" "$2" 2>/dev/null || return 1
  rm -f "$1"
}

# Move a Request file under the lowest free name of its stamp, never replacing a file: `ln` fails
# when the target exists (mv replaces). Prints the final path; returns 1 when the source is gone or
# the move failed for another reason. Args: <source file> <target dir> <name YYYYMMDD-HHMMSS-<n>.md>
place_file() {
  local src="$1" dir="$2" name="$3" stamp n final
  stamp="${name%-*}"; n="${name##*-}"; n="${n%.md}"
  case "$n" in ''|*[!0-9]*) n=1 ;; esac
  while :; do
    final="$dir/$stamp-$n.md"
    if ln "$src" "$final" 2>/dev/null; then
      rm -f "$src"
      printf '%s\n' "$final"
      return 0
    fi
    [ -e "$src" ] || return 1       # the source is gone: someone else claimed it
    [ -e "$final" ] || return 1     # ln failed for another reason
    n=$(( n + 1 ))
  done
}

# hc against the leads session.
hc_leads() { HC_SESSION="$HARLO_LEADS_SESSION" hc "$@"; }

# The delegation-watch terminal's state: live, finished or missing.
watcher_state() { hc_leads get delegation-watch --json 2>/dev/null | jq -r '.state // "missing"' 2>/dev/null; }

# Waits for the watcher to be live, 10 checks, WATCHER_POLL_SEC (0.5; tests shorten it) apart. Returns 1 when it
# does not come up.
wait_watcher() {
  local i
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(watcher_state)" != live ] || return 0
    sleep "${WATCHER_POLL_SEC:-0.5}"
  done
  return 1
}

# The hc session one task's lead runs in: a task.md with a Ping-session: field
# was launched into the leads session; one without it is a legacy task, still
# in the default session.
session_for_task() {
  if [ -n "$(task_field "$1" "Ping-session" 2>/dev/null)" ]; then
    printf '%s\n' "$HARLO_LEADS_SESSION"
  else
    echo default
  fi
}

# hc for one task, in the session its lead runs in.
hc_for_task() {
  local task_md="$1"
  shift
  HC_SESSION="$(session_for_task "$task_md")" hc "$@"
}

# Prints the names of the live terminals of an `hc ... ls --json` command. Returns 1 when hc gives no list,
# so a caller never takes "cannot tell" for "none". Args: <hc command>...
live_names() {
  local out
  out="$("$@" 2>/dev/null)" || return 1
  printf '%s' "$out" | jq -e 'type == "object" and (has("error") | not)' >/dev/null 2>&1 || return 1
  printf '%s' "$out" | jq -r '.terminals // [] | .[] | select(.state=="live") | .name // empty'
}

# The live terminals labelled task=<id> role=lead, in the session of the task. Args: <task.md> <task id>
live_leads() {
  live_names hc_for_task "$1" ls --json --label "task=$2" --label role=lead
}

# Brings back a task's checkout that a cleanup removed, from its branch build/<id>, and deletes the cleanup's
# marker: the task goes on. The caller runs the repo's worktree setup. Args: <task dir> <repo> <worktree>
restore_worktree() {
  local repo="$2" wt="$3"
  # a folder deleted by hand is still registered: drop only this one registration
  [ -e "$wt" ] || git -C "$repo" worktree remove "$wt" >/dev/null 2>&1
  git -C "$repo" worktree add "$wt" "build/$(basename "$1")" || return 1
  [ ! -e "$1/cleanup.md" ] || rm -f "$1/cleanup.md"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  printf '%s\n' "$HARLO_LEADS_SESSION"
fi
