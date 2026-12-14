#!/bin/bash
#
# run-intake.sh — step eval runner of the intake (docs/delegation/intake-queue.md, Step evals of the
# intake). Runs the real headless intake on each Request file as dispatch.sh does, stops before any
# lead starts, and collects what the intake wrote for a grader.
#
#   QT_DIR=<sealed folder> run-intake.sh <requests dir> <results dir> [--repeat N]
#
# A Request file is `Repo: <absolute path or ->`, a blank line, the body. Per file and run (default 3):
# a scratch DELEGATIONS_DIR, INTAKE_DIR and leads session, a stub `hc` first on PATH (logs its calls,
# says every launch succeeded), the intake in the foreground with the command of dispatch.sh
# (intake_command, plus the eval-only hook that denies the real delegations folder), then the results
# copied to <results dir>/<case>/run-<n>/ and the run's worktree,
# branch and task folder removed. Exit 2 unless QT_DIR is set and no cwd is inside or above it.
# Sourcing this file only defines the functions; main runs only when executed.

set -u
RUNNER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$RUNNER_DIR/../skills/delegate/dispatch.sh" || { echo "run-intake: cannot source dispatch.sh" >&2; exit 1; }
. "$RUNNER_DIR/deny-real-delegations.sh" || { echo "run-intake: cannot source deny-real-delegations.sh" >&2; exit 1; }

# The user's real delegations folder: the intake must never write there (SKILL.md, The delegations folder).
REAL_TASKS_DIR="$HOME/.harlo/delegations"

# Print the intake's settings JSON: the default output style plus the PreToolUse hook that denies the real
# delegations folder (deny-real-delegations.sh, by absolute path). Passed to intake_command as INTAKE_SETTINGS.
eval_settings() {
  jq -cn --arg cmd "$RUNNER_DIR/deny-real-delegations.sh" \
    '{outputStyle: "default", hooks: {PreToolUse: [{matcher: "Bash|Read|Grep|Glob|Edit|Write", hooks: [{type: "command", command: $cmd}]}]}}'
}

# ---- pure --------------------------------------------------------------------------------

# Print a path without trailing slashes ("/" stays). Arg: <path>
strip_slash() {
  local p="$1"
  while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  printf '%s\n' "$p"
}

# Succeed when <path> is the sealed folder, inside it or above it. Compared by whole path parts, so a
# sibling such as /x/sealed-2 is not inside /x/sealed. Args: <qt dir> <path>
path_reaches() {
  local qt p
  qt="$(strip_slash "$1")"; p="$(strip_slash "$2")"
  [ "$p" = "$qt" ] && return 0
  [ "$p" = / ] && return 0
  [ "$qt" = / ] && return 0   # everything is inside the root
  case "$qt/" in "$p/"*) return 0 ;; esac   # above
  case "$p/" in "$qt/"*) return 0 ;; esac   # inside
  return 1
}

# Print the worktree paths of <ids> (space-separated) among <paths> (one per line): <...>/<id>/worktree. Args: <ids> <paths>
owned_worktrees() {
  local id p
  for id in $1; do
    while IFS= read -r p; do
      case "$p" in */"$id"/worktree) printf '%s\n' "$p" ;; esac
    done <<< "$2"
  done
}

# Print the build/<id> branches of <ids> (space-separated) among <names> (one per line). Args: <ids> <names>
owned_branches() {
  local id
  for id in $1; do
    printf '%s\n' "$2" | grep -Fx "build/$id" || true
  done
}

# Print the task id of run <n> of a case: <base>-<n>, failing when intake-<id> would not fit an hc name
# (dispatch.sh's name_fits). Args: <id base> <n>
run_id() {
  local id="$1-$2"
  name_fits "$id" || return 1
  printf '%s\n' "$id"
}

# Print the folder name claude uses for the transcripts of a cwd. Arg: <cwd>
transcript_dir_name() {
  printf '%s\n' "$1" | LC_ALL=C tr -c 'a-zA-Z0-9\n' '-'
}

# Print yes, no or unknown: whether a run looked into the sealed folder. Searches the main transcript and
# every <uuid>/subagents/*.jsonl for each needle (fixed strings). A missing main transcript is unknown,
# never no. Args: <main transcript> <subagents dir> <needle>...
void_of() {
  local main="$1" subdir="$2" n f; shift 2
  [ -f "$main" ] || { echo unknown; return 0; }
  for n in "$@"; do
    [ -n "$n" ] || continue
    for f in "$main" "$subdir"/*.jsonl; do
      [ -f "$f" ] || continue
      grep -qF -- "$n" "$f" 2>/dev/null && { echo yes; return 0; }
    done
  done
  echo no
}

# Print yes or no: whether a tool call (a tool_use input) of the main transcript or a subagent's names the
# user's real delegations folder (names_real_delegations of the deny hook: ~, $HOME, ${HOME} or <home>), and
# was not denied. A tool_result with is_error true is the deny hook stopping the call: nothing was read, so
# it does not count. Only tool inputs count: the skill text in the transcript names the folder too. The
# ${DELEGATIONS_DIR:-...} form expands to the scratch dir, so it never counts. Args: <main transcript> <subagents dir> <home>
void_real() {
  local main="$1" subdir="$2" home="$3" f input
  for f in "$main" "$subdir"/*.jsonl; do
    [ -f "$f" ] || continue
    while IFS= read -r input; do
      names_real_delegations "$input" "$home" && { echo yes; return 0; }
    done < <(jq -rs '[.[].message.content? | arrays | .[] | select(.type == "tool_result" and .is_error == true) | .tool_use_id] as $denied
        | .[] | .message.content? | arrays | .[] | select(.type == "tool_use" and ([.id] | inside($denied) | not)) | .input | '"$CHECKED_FIELDS_JQ" "$f" 2>/dev/null)
  done
  echo no
}

# ---- impure ------------------------------------------------------------------------------

# Print a directory's real path, or the argument itself when it is not a directory. Arg: <path>
canon() {
  (cd -P "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"
}

# Exit 2 with a message unless QT_DIR is set and none of the cwds is inside or above it. Args: <cwd>...
check_reach() {
  local qt cwd
  [ -n "${QT_DIR:-}" ] || { echo "run-intake: QT_DIR is not set; refusing to run" >&2; return 2; }
  qt="$(canon "$QT_DIR")"
  for cwd in "$@"; do
    if path_reaches "$qt" "$(canon "$cwd")"; then
      echo "run-intake: refusing: $cwd is inside or above QT_DIR" >&2
      return 2
    fi
  done
}

# Warn (never block) when the user's global output style is not the default one.
warn_output_style() {
  local f="$HOME/.claude/settings.json" style
  [ -f "$f" ] || { echo "run-intake: warning: $f does not exist" >&2; return 0; }
  style="$(jq -r '.outputStyle // "default"' "$f" 2>/dev/null)" || style="unreadable"
  [ "$style" = default ] || echo "run-intake: warning: outputStyle in $f is $style (the intake overrides it)" >&2
  return 0
}

# Write the stub hc into <dir>: logs its argv to $HC_CALLS_LOG, claims every terminal is live and working.
write_stub_hc() {
  cat > "$1/hc" <<'STUB'
#!/bin/bash
echo "$*" >> "$HC_CALLS_LOG"
case "$1" in
  get) echo '{"name":"stub","state":"live","status":{"state":"working"}}' ;;
  ls) echo '{"terminals":[]}' ;;
esac
exit 0
STUB
  chmod +x "$1/hc"
}

# Print ok, invalid or limit for a finished intake: limit when its output is a usage-limit message (the
# runner stops), invalid when it exited non-zero, else ok. Args: <exit code> <output file>
run_verdict() {
  grep -qiE "hit your .* limit" "$2" 2>/dev/null && { echo limit; return 0; }
  [ "$1" = 0 ] && echo ok || echo invalid
}

# Print the repos to clean, once each: the Request's Repo (unless -) and the `Repo:` of every task.md in the
# run's delegations dir (an intake finds the repo from the words). Args: <request repo> <delegations dir>
run_repos() {
  local f r
  {
    [ "$1" = - ] || printf '%s\n' "$1"
    for f in "$2"/*/task.md; do
      [ -f "$f" ] || continue
      r="$(task_field "$f" Repo)"
      { [ -n "$r" ] && [ "$r" != - ] && [ -d "$r" ]; } && printf '%s\n' "$r"
    done
  } | awk '!seen[$0]++'
}

# cleanup_run in every repo of the run. Args: <request repo or -> <delegations dir> <ids>
cleanup_all() {
  local r
  while IFS= read -r r; do
    [ -z "$r" ] || cleanup_run "$r" "$3"
  done <<< "$(run_repos "$1" "$2")"
}

# Remove the worktrees and build/<id> branches of this run's ids, nothing else. Pruned before (a worktree
# whose folder is gone would keep its branch checked out) and after. Args: <repo or -> <ids>
cleanup_run() {
  local repo="$1" ids="$2" p b
  [ "$repo" != - ] && [ -d "$repo" ] || return 0
  git -C "$repo" worktree prune
  while IFS= read -r p; do
    [ -z "$p" ] || git -C "$repo" worktree remove --force "$p" >/dev/null 2>&1
  done <<< "$(owned_worktrees "$ids" "$(git -C "$repo" worktree list --porcelain | sed -n 's/^worktree //p')")"
  while IFS= read -r b; do
    [ -z "$b" ] || git -C "$repo" branch -D "$b" >/dev/null 2>&1
  done <<< "$(owned_branches "$ids" "$(git -C "$repo" for-each-ref --format='%(refname:short)' refs/heads/build)")"
}

# The run in flight, for the trap: the repo and id its cleanup must cover. Empty between runs.
CUR_REPO=""
CUR_IDS=""
CUR_DELEG=""
SCRATCH=""

# Trap handler (INT, TERM, EXIT): clean up the run in flight, then remove the scratch dirs. Only what this
# runner made: CUR_IDS holds ids checked free before the run.
abort_cleanup() {
  if [ -n "$CUR_IDS" ]; then
    cleanup_all "$CUR_REPO" "$CUR_DELEG" "$CUR_IDS"
    rescue_leak "$CUR_IDS" "" || true
  fi
  CUR_REPO=""; CUR_IDS=""; CUR_DELEG=""
  [ -z "$SCRATCH" ] || rm -rf "$SCRATCH"
  SCRATCH=""
}

# Succeed when nothing of this id exists yet in the repo or under the real delegations folder. Args: <repo or -> <id>
id_is_free() {
  [ ! -e "$REAL_TASKS_DIR/$2" ] || return 1
  [ "$1" = - ] || ! git -C "$1" rev-parse --verify --quiet "refs/heads/build/$2" >/dev/null
}

# Guard: this run's id exists in the real delegations folder, so the intake ignored DELEGATIONS_DIR. Warn
# loudly, copy it into <dest> (none: no copy, an interrupted run), remove it and its watcher files. Succeeds when it leaked. Args: <id> <dest>
rescue_leak() {
  local id="$1" dest="$2"
  [ -e "$REAL_TASKS_DIR/$id" ] || return 1
  echo "run-intake: WARNING: the intake wrote $REAL_TASKS_DIR/$id: it ignored DELEGATIONS_DIR; removed (copied to results when the run finished)" >&2
  [ -z "$dest" ] || { mkdir -p "$dest/leaked/$id" && cp -R "$REAL_TASKS_DIR/$id/." "$dest/leaked/$id/"; }
  rm -rf "${REAL_TASKS_DIR:?}/$id" "${REAL_TASKS_DIR:?}/.watch/$id".*
  return 0
}

# Copy the task folders of <ids> from the scratch DELEGATIONS_DIR, minus worktree/, into <dest>.
copy_tasks() {
  local dest="$1" ids="$2" id src e
  for id in $ids; do
    src="$DELEGATIONS_DIR/$id"
    [ -d "$src" ] || continue
    mkdir -p "$dest/$id"
    for e in "$src"/* "$src"/.[!.]*; do
      [ -e "$e" ] || continue
      [ "$(basename "$e")" = worktree ] || cp -R "$e" "$dest/$id/"
    done
  done
}

# One run. Args: <case name> <request file> <n> <results dir> <scratch root>
run_one() {
  local name="$1" req="$2" n="$3" results="$4" scratch="$5"
  local repo body base id cwd prompt uuid tdir start rc secs void dest qtraw verdict
  repo="$(request_field "$req" Repo)"; repo="${repo:--}"
  body="$(request_body "$req")"
  base="$(id_base "$body" "$(date +%m%d)")"
  id="$(run_id "$base" "$n")" || { echo "run-intake: $name run $n: the id $base-$n does not fit an hc terminal name" >&2; return 1; }
  id_is_free "$repo" "$id" || { echo "run-intake: $name run $n: the id $id is already taken in the repo or $REAL_TASKS_DIR" >&2; return 1; }

  local run="$scratch/$name-$n"
  export DELEGATIONS_DIR="$run/deleg" INTAKE_DIR="$run/intake" HARLO_LEADS_SESSION="eval-$$-$n" HC_CALLS_LOG="$run/hc-calls.log"
  mkdir -p "$DELEGATIONS_DIR" "$INTAKE_DIR" "$run/bin"
  : > "$HC_CALLS_LOG"
  write_stub_hc "$run/bin"

  cwd="$repo"; { [ "$repo" != - ] && [ -d "$repo" ]; } || cwd="$DELEGATIONS_DIR"
  check_reach "$PWD" "$cwd" || return 2
  CUR_REPO="$repo"; CUR_IDS="$id"; CUR_DELEG="$DELEGATIONS_DIR"

  printf 'Repo: %s\n\n%s\n' "$repo" "$body" > "$run/request.md"
  prompt="$(intake_prompt "$run/request.md" "$id")"
  uuid="$(uuidgen | tr '[:upper:]' '[:lower:]')"
  INTAKE_SETTINGS="$(eval_settings)" PATH="$run/bin:$PATH" intake_command "$prompt" --session-id "$uuid"
  tdir="$HOME/.claude/projects/$(transcript_dir_name "$(canon "$cwd")")"
  start="$(date +%s)"
  (cd "$cwd" && PATH="$run/bin:$PATH" "${INTAKE_CMD[@]}" > "$run/intake-output.txt" 2>&1)
  rc=$?
  secs=$(( $(date +%s) - start ))
  verdict="$(run_verdict "$rc" "$run/intake-output.txt")"

  qtraw="$(strip_slash "$QT_DIR")"
  void="$(void_of "$tdir/$uuid.jsonl" "$tdir/$uuid/subagents" "$(canon "$qtraw")" "$qtraw")"
  case "$void" in
    yes) void="yes (eval folder)" ;;
    no) [ "$(void_real "$tdir/$uuid.jsonl" "$tdir/$uuid/subagents" "$HOME")" = no ] || void="yes (real delegations folder)" ;;
  esac
  [ "$void" != unknown ] || echo "run-intake: WARNING: no transcript at $tdir/$uuid.jsonl: void is unknown, a grader must not trust this run" >&2
  dest="$results/$name/run-$n"
  rm -rf "$dest"; mkdir -p "$dest"
  copy_tasks "$dest" "$id"
  cp "$HC_CALLS_LOG" "$dest/hc-calls.log"
  cp "$run/intake-output.txt" "$dest/intake-output.txt"
  {
    echo "transcript: $tdir/$uuid.jsonl"
    echo "exit: $rc"
    echo "seconds: $secs"
    echo "harlo: $(git -C "$RUNNER_DIR" describe --always --dirty 2>/dev/null || echo unknown)"
    echo "void: $void"
    [ "$verdict" = ok ] || echo "invalid: intake exited $rc"
  } > "$dest/meta.txt"
  cleanup_all "$repo" "$DELEGATIONS_DIR" "$id"
  CUR_REPO=""; CUR_IDS=""; CUR_DELEG=""
  if rescue_leak "$id" "$dest"; then echo "leaked-to-real: yes" >> "$dest/meta.txt"; fi
  if [ "$verdict" = ok ]; then
    echo "$name run-$n: id=$id exit=$rc seconds=$secs void=$void -> $dest"
  else
    echo "$name run-$n: INVALID (intake exited $rc) id=$id seconds=$secs void=$void -> $dest"
  fi
  [ "$verdict" != limit ] || return 3
}

main() {
  local reqdir="" results="" repeat=3 req name n rc=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --repeat) [ $# -ge 2 ] || { echo "usage: run-intake.sh <requests dir> <results dir> [--repeat N]" >&2; exit 2; }
                repeat="$2"; shift 2 ;;
      *) if [ -z "$reqdir" ]; then reqdir="$1"; elif [ -z "$results" ]; then results="$1"
         else echo "usage: run-intake.sh <requests dir> <results dir> [--repeat N]" >&2; exit 2; fi
         shift ;;
    esac
  done
  { [ -d "$reqdir" ] && [ -n "$results" ]; } || { echo "usage: run-intake.sh <requests dir> <results dir> [--repeat N]" >&2; exit 2; }
  case "$repeat" in ''|*[!0-9]*|0) echo "run-intake: --repeat needs a positive number" >&2; exit 2 ;; esac
  for cmd in jq uuidgen claude git; do
    command -v "$cmd" >/dev/null || { echo "run-intake: needs $cmd on PATH" >&2; exit 1; }
  done
  check_reach "$PWD" || exit 2
  warn_output_style
  mkdir -p "$results" || exit 1
  results="$(canon "$results")"
  SCRATCH="$(mktemp -d)" || exit 1
  trap abort_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  check_reach "$SCRATCH" || exit 2
  for req in "$reqdir"/*; do
    [ -f "$req" ] || continue
    name="$(basename "$req")"; name="${name%.*}"
    for n in $(seq 1 "$repeat"); do
      run_one "$name" "$req" "$n" "$results" "$SCRATCH"
      case $? in
        0) ;;
        2) exit 2 ;;
        3) echo "run-intake: usage limit hit at $name run-$n: no further runs started" >&2; exit 3 ;;
        *) rc=1 ;;
      esac
    done
  done
  exit $rc
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
