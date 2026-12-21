#!/bin/bash
#
# eval-lib.sh — what the step-eval runners share (run-intake.sh, run-role.sh; docs/delegation/intake-queue.md,
# Step evals): the reach check against the sealed folder, the settings JSON with the eval deny hook, the void
# rules, the run verdict, the owned-worktree and branch cleanup, the leak guard of the real delegations
# folder. A runner sets EVAL_NAME (its name) and EVAL_SUBJECT (intake or role), for messages, after sourcing this file. Sourcing only defines
# the functions; nothing runs.

QUALITY_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$QUALITY_DIR/../skills/delegate/dispatch.sh" || { echo "eval-lib: cannot source dispatch.sh" >&2; return 1; }
. "$QUALITY_DIR/deny-real-delegations.sh" || { echo "eval-lib: cannot source deny-real-delegations.sh" >&2; return 1; }

# The user's real delegations folder: an eval must never write there (SKILL.md, The delegations folder).
REAL_TASKS_DIR="$HOME/.harlo/delegations"

# The run in flight, for the trap: the repo and id its cleanup must cover. Empty between runs.
CUR_REPO=""
CUR_IDS=""
CUR_DELEG=""
SCRATCH=""

# Print the settings JSON of an eval run: the default output style plus the PreToolUse hook that denies the
# real delegations folder (deny-real-delegations.sh, by absolute path), added after the hooks of the optional
# base settings file (read at call time, never copied). Arg: [<base settings file>]
eval_settings() {
  { if [ -n "${1:-}" ]; then cat "$1"; else echo '{}'; fi; } \
    | jq -c --arg cmd "$QUALITY_DIR/deny-real-delegations.sh" \
      '.outputStyle = "default" | .hooks.PreToolUse = ((.hooks.PreToolUse // []) + [{matcher: "Bash|Read|Grep|Glob|Edit|Write", hooks: [{type: "command", command: $cmd}]}])'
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

# Print a directory's real path, or the argument itself when it is not a directory. Arg: <path>
canon() {
  (cd -P "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"
}

# Exit 2 with a message unless QT_DIR is set and none of the cwds is inside or above it. Args: <cwd>...
check_reach() {
  local qt cwd
  [ -n "${QT_DIR:-}" ] || { echo "${EVAL_NAME:-eval}: QT_DIR is not set; refusing to run" >&2; return 2; }
  qt="$(canon "$QT_DIR")"
  for cwd in "$@"; do
    if path_reaches "$qt" "$(canon "$cwd")"; then
      echo "${EVAL_NAME:-eval}: refusing: $cwd is inside or above QT_DIR" >&2
      return 2
    fi
  done
}

# Warn (never block) when the user's global output style is not the default one.
warn_output_style() {
  local f="$HOME/.claude/settings.json" style
  [ -f "$f" ] || { echo "${EVAL_NAME:-eval}: warning: $f does not exist" >&2; return 0; }
  style="$(jq -r '.outputStyle // "default"' "$f" 2>/dev/null)" || style="unreadable"
  [ "$style" = default ] || echo "${EVAL_NAME:-eval}: warning: outputStyle in $f is $style (the ${EVAL_SUBJECT:-run} overrides it)" >&2
  return 0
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
  echo "${EVAL_NAME:-eval}: WARNING: the ${EVAL_SUBJECT:-run} wrote $REAL_TASKS_DIR/$id: it ignored DELEGATIONS_DIR; removed (copied to results when the run finished)" >&2
  [ -z "$dest" ] || { mkdir -p "$dest/leaked/$id" && cp -R "$REAL_TASKS_DIR/$id/." "$dest/leaked/$id/"; }
  rm -rf "${REAL_TASKS_DIR:?}/$id" "${REAL_TASKS_DIR:?}/.watch/$id".*
  return 0
}

# Print the ids of a run: <given id> first, then every other task folder in the run's delegations dir (a split
# writes one per unit), once each. Args: <delegations dir> <given id>
run_ids() {
  local d
  printf '%s\n' "$2"
  for d in "$1"/*/; do
    [ -d "$d" ] || continue
    d="$(basename "$d")"
    [ "$d" = "$2" ] || printf '%s\n' "$d"
  done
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


# ---- shared by the runners (moved from run-role.sh and run-intake.sh) ---------------------------

# The lead's settings, read at run time and never copied.
LEAD_SETTINGS="$QUALITY_DIR/../skills/delegate/lead-settings.json"
SKILL_DIR="$QUALITY_DIR/../skills/delegate"


# Print <text> with every <needle> replaced by <replacement>, literally (no quoting rules or & of the shell's
# own substitution, which differ between bash 3.2 and 5). Args: <text> <needle> <replacement>
replace_all() {
  local rest="$1" out=""
  while [ -n "$2" ] && [[ "$rest" == *"$2"* ]]; do
    out="$out${rest%%"$2"*}$3"
    rest="${rest#*"$2"}"
  done
  printf '%s' "$out$rest"
}

# Print <text> with the literal placeholders <deleg>, <id> and <wt> filled. Args: <text> <deleg> <id> <wt>
fill_text() {
  local t
  t="$(replace_all "$1" '<deleg>' "$2"; printf x)"; t="${t%x}"
  t="$(replace_all "$t" '<id>' "$3"; printf x)"; t="${t%x}"
  replace_all "$t" '<wt>' "$4"
}

# Fill the placeholders in every non-empty text file under <dir> (a binary file is left alone), in place, keeping
# each file's final newline as it is. Args: <dir> <deleg> <id> <wt>
fill_tree() {
  local f c
  while IFS= read -r f; do
    grep -qI . "$f" 2>/dev/null || continue
    c="$(cat "$f"; printf x)"; c="${c%x}"
    fill_text "$c" "$2" "$3" "$4" > "$f"
  done < <(find "$1" -type f)
}

# Print the tree id of the worktree as it is now (every file git does not ignore), made without touching HEAD,
# the stash or any ref. Arg: <wt>
snapshot_tree() {
  git -C "$1" add -A >/dev/null 2>&1
  git -C "$1" write-tree
  git -C "$1" reset -q >/dev/null 2>&1
}

# Print the diff of the worktree against a snapshot: what changed since, new files included. Args: <wt> <snapshot tree>
diff_since() {
  local now
  now="$(snapshot_tree "$1")"
  git -C "$1" diff "$2" "$now"
}

# Print `PATH=<value>` for the Node <repo> asks for (node-path.sh, its $PATH expanded now), or nothing when it
# asks for none. Computed once per run and used by Setup, the stub and the checks. Arg: <repo or ->
node_assignment() {
  local np
  [ "$1" != - ] || return 0
  np="$(bash "$SKILL_DIR/node-path.sh" "$1" 2>/dev/null)"
  [ -z "$np" ] || eval "printf '%s' $np"
}

# Run a command with the Node assignment (when not empty) in <wt>. Args: <wt> <PATH=... or empty> <command>...
in_worktree() {
  local wt="$1" na="$2"; shift 2
  ( cd "$wt" && env ${na:+"$na"} "$@" )
}

# Run <setup> in <wt> with the run's Node, output into <out file>. Prints the exit code.
# Args: <wt> <PATH=... or empty> <setup> <out file>
run_setup() {
  in_worktree "$1" "$2" bash -c "$3" > "$4" 2>&1
  echo $?
}

# Write the stub hc into <dir>: claims every terminal is live and working, and logs its argv to $HC_CALLS_LOG. A call in a
# session of its own, HC_SESSION set, not `default` (the user's), not the literal `leads` and not the leads session (what hc-session.sh prints in
# that environment), is a test's scratch session (test-ping's): it goes to the REAL hc (the next `hc` on PATH after this
# dir) and is logged as `pass <argv>`. Everything else is faked and logged as `<argv>`.
write_stub_hc() {
  local hcs
  hcs="$(cd "$QUALITY_DIR/../skills/delegate" && pwd -P)/hc-session.sh"
  cat > "$1/hc" <<'STUB'
#!/bin/bash
leads="$(bash HC_SESSION_SH)"
if [ -n "${HC_SESSION:-}" ] && [ "$HC_SESSION" != default ] && [ "$HC_SESSION" != leads ] && [ "$HC_SESSION" != "$leads" ]; then
  self="$(cd "$(dirname "$0")" && pwd)"; real=""
  IFS=: read -ra dirs <<< "$PATH"
  for d in "${dirs[@]}"; do
    [ "$d" = "$self" ] && continue
    [ -x "$d/hc" ] && { real="$d/hc"; break; }
  done
  echo "pass $*" >> "$HC_CALLS_LOG"
  [ -n "$real" ] || { echo "stub hc: no real hc after $self on PATH" >&2; exit 127; }
  exec "$real" "$@"
fi
echo "$*" >> "$HC_CALLS_LOG"
case "$1" in
  get) echo '{"name":"stub","state":"live","status":{"state":"working"}}' ;;
  ls) echo '{"terminals":[]}' ;;
esac
exit 0
STUB
  perl -pi -e "s|HC_SESSION_SH|\Q$hcs\E|" "$1/hc"
  chmod +x "$1/hc"
}


# ---- the runners' main ---------------------------------------------------------------------

# Parse `<input dir> <results dir> [--repeat N]` into EVAL_IN, EVAL_OUT and EVAL_REPEAT (default 3). Exit
# status 2 with the usage on stderr when the arguments are wrong. Args: <what the input dir holds> <argv>...
parse_eval_args() {
  local what="$1" usage; shift
  usage="usage: $EVAL_NAME.sh <$what> <results dir> [--repeat N]"
  EVAL_IN=""; EVAL_OUT=""; EVAL_REPEAT=3
  while [ $# -gt 0 ]; do
    case "$1" in
      --repeat) [ $# -ge 2 ] || { echo "$usage" >&2; return 2; }
                EVAL_REPEAT="$2"; shift 2 ;;
      *) if [ -z "$EVAL_IN" ]; then EVAL_IN="$1"; elif [ -z "$EVAL_OUT" ]; then EVAL_OUT="$1"
         else echo "$usage" >&2; return 2; fi
         shift ;;
    esac
  done
  { [ -d "$EVAL_IN" ] && [ -n "$EVAL_OUT" ]; } || { echo "$usage" >&2; return 2; }
  case "$EVAL_REPEAT" in ''|*[!0-9]*|0) echo "$EVAL_NAME: --repeat needs a positive number" >&2; return 2 ;; esac
}

# Check the tools and the reach, make the results dir (EVAL_OUT becomes its real path) and the scratch dir
# (SCRATCH), and trap INT, TERM and EXIT to abort_cleanup. Status 1 or 2 means: exit with it.
eval_setup() {
  local cmd
  for cmd in jq uuidgen claude git; do
    command -v "$cmd" >/dev/null || { echo "$EVAL_NAME: needs $cmd on PATH" >&2; return 1; }
  done
  check_reach "$PWD" || return 2
  warn_output_style
  mkdir -p "$EVAL_OUT" || return 1
  EVAL_OUT="$(canon "$EVAL_OUT")"
  SCRATCH="$(mktemp -d)" || return 1
  trap abort_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  check_reach "$SCRATCH" || return 2
}

# Act on the status of one run: 0 goes on, 2 exits 2, 3 (usage limit) exits 3 after naming the run, anything
# else is a failed run (status 1). Args: <status> <label of the run>
eval_step() {
  case "$1" in
    0) return 0 ;;
    2) exit 2 ;;
    3) echo "$EVAL_NAME: usage limit hit at $2: no further runs started" >&2; exit 3 ;;
    *) return 1 ;;
  esac
}
