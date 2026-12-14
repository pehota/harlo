#!/bin/bash
#
# run-role.sh — step eval runner of a role (docs/delegation/intake-queue.md, Step evals of a role). Runs ONE
# role spawn (researcher or implementor) as a lead makes it, from a golden task folder, and collects what it
# returned and changed for a grader.
#
#   QT_DIR=<sealed folder> run-role.sh <cases dir> <results dir> [--repeat N]
#
# A case is a folder: `case.md` (headers `Role: researcher|implementor`, `Repo: <absolute path or ->`,
# `Base: <sha>` (required for an implementor, optional for a researcher), `Setup: <command>` (optional), a blank
# line, the brief) and `task/` (the golden task folder). Per case and run (default 3): a scratch
# DELEGATIONS_DIR, the task folder copied into it as <id> = <case>-<n>, with Base a detached worktree of Repo
# at <id>/worktree, Setup run in it, the literal placeholders <deleg>, <id> and <wt> of the brief filled, and
# a stub lead (`claude -p`, with lead-settings.json plus the eval-only deny hook) that spawns the role with
# the brief and relays its return. Results: <results dir>/<case>/run-<n>/. The run's worktree and scratch
# are removed, also on interrupt. Exit codes and the void rules are those of run-intake.sh (eval-lib.sh).
# Sourcing this file only defines the functions; main runs only when executed.

set -u
RUNNER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$RUNNER_DIR/eval-lib.sh" || { echo "run-role: cannot source eval-lib.sh" >&2; exit 1; }
EVAL_NAME=run-role
EVAL_SUBJECT=role

# The lead's settings, read at run time and never copied.
LEAD_SETTINGS="$RUNNER_DIR/../skills/delegate/lead-settings.json"
SKILL_DIR="$RUNNER_DIR/../skills/delegate"

# ---- pure --------------------------------------------------------------------------------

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

# Print the brief with the placeholders filled, newline-terminated. Args: <brief> <deleg> <id> <wt>
fill_placeholders() {
  fill_text "$@"; echo
}

# Print the stub lead's prompt. Args: <role> <brief>
stub_prompt() {
  printf 'Spawn the %s subagent (Agent tool, subagent_type "%s") with exactly the brief below, then reply with its return verbatim and nothing else. Do no other work.\n\n%s\n' "$1" "$1" "$2"
}

# Print what is wrong with a case, or nothing. Args: <role> <repo> <base> <repo is a directory: yes|no> [<setup>]
case_problem() {
  if [ -n "${5:-}" ] && [ -z "$3" ]; then echo "Setup: needs Base: <sha> (it runs in the worktree)"; return 0; fi
  case "$1" in
    researcher|implementor) ;;
    *) echo "Role must be researcher or implementor, not '$1'"; return 0 ;;
  esac
  if [ "$1" = implementor ]; then
    [ -n "$3" ] || { echo "an implementor case needs Base: <sha>"; return 0; }
  fi
  if [ -n "$3" ]; then
    { [ "$2" != - ] && [ "$4" = yes ]; } || echo "Base: needs Repo: <absolute path of a git repo>"
  fi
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

# Set STUB_CMD to the command line of the stub lead, launched like a real lead (SKILL.md step 8): an implementor
# gets the push fence (core.hooksPath on skills/delegate/git-hooks) and --add-dir for its task folder; a
# researcher runs in its task folder and needs neither. An implementor also gets the repo's Node assignment
# (node_assignment), as a real build lead's launch line does. Args: <role> <task dir> <prompt> <settings json> <uuid> [<PATH=... or empty>]
stub_command() {
  local role="$1" task="$2"
  STUB_CMD=(claude -p "$3" --settings "$4" --session-id "$5")
  if [ "$role" = implementor ]; then
    STUB_CMD=(env ${6:+"$6"} GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath "GIT_CONFIG_VALUE_0=$(cd "$SKILL_DIR" && pwd -P)/git-hooks" \
      "${STUB_CMD[@]}" "--add-dir=$task")
  fi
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

# Print the cwd of the stub lead: the worktree for an implementor, else the task folder. Args: <role> <task dir>
role_cwd() {
  if [ "$1" = implementor ]; then printf '%s\n' "$2/worktree"; else printf '%s\n' "$2"; fi
}

# Succeed when the task.md has a `## Done means` section. Arg: <task.md>
has_done_means() {
  grep -q '^## Done means' "$1" 2>/dev/null
}

# ---- impure ------------------------------------------------------------------------------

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

# One run. Args: <case dir> <case name> <n> <results dir> <scratch root>
run_one() {
  local cdir="$1" name="$2" n="$3" results="$4" scratch="$5"
  local cfile="$cdir/case.md" role repo base setup brief problem isdir id task wt cwd prompt uuid tdir start rc secs
  local void verdict dest qtraw settings setup_rc="" checks_rc="" f setup_failed=no snap="" na=""
  role="$(request_field "$cfile" Role)"; repo="$(request_field "$cfile" Repo)"; repo="${repo:--}"
  base="$(request_field "$cfile" Base)"; setup="$(request_field "$cfile" Setup)"
  brief="$(request_body "$cfile")"
  isdir=no; { [ "$repo" != - ] && [ -d "$repo" ]; } && isdir=yes
  problem="$(case_problem "$role" "$repo" "$base" "$isdir" "$setup")"
  [ -z "$problem" ] || { echo "run-role: $name: $problem" >&2; return 1; }
  [ -d "$cdir/task" ] || { echo "run-role: $name: no task/ folder" >&2; return 1; }
  id="$(run_id "$name" "$n")" || { echo "run-role: $name run $n: the id $name-$n does not fit an hc terminal name" >&2; return 1; }
  id_is_free "$repo" "$id" || { echo "run-role: $name run $n: the id $id is already taken in the repo or $REAL_TASKS_DIR" >&2; return 1; }

  local run="$scratch/$name-$n"
  export DELEGATIONS_DIR="$run/deleg"
  task="$DELEGATIONS_DIR/$id"; wt="$task/worktree"; cwd="$(role_cwd "$role" "$task")"
  check_reach "$PWD" "$cwd" || return 2
  [ "$repo" = - ] || check_reach "$repo" || return 2
  CUR_REPO="$repo"; CUR_IDS="$id"; CUR_DELEG="$DELEGATIONS_DIR"
  mkdir -p "$DELEGATIONS_DIR" && cp -R "$cdir/task" "$task" || return 1
  fill_tree "$task" "$DELEGATIONS_DIR" "$id" "$wt"

  dest="$results/$name/run-$n"
  rm -rf "$dest"; mkdir -p "$dest"
  na="$(node_assignment "$repo")"
  if [ -n "$base" ]; then
    git -C "$repo" worktree add -q --detach "$wt" "$base" || { echo "run-role: $name run $n: cannot make the worktree at $base" >&2; cleanup_all "$repo" "$DELEGATIONS_DIR" "$id"; CUR_IDS=""; return 1; }
    [ -z "$setup" ] || { setup_rc="$(run_setup "$wt" "$na" "$setup" "$dest/setup.txt")"; }
  fi
  [ -z "$base" ] || [ "$role" != implementor ] || snap="$(snapshot_tree "$wt")"
  prompt="$(stub_prompt "$role" "$(fill_placeholders "$brief" "$DELEGATIONS_DIR" "$id" "$wt")")"
  settings="$(eval_settings "$LEAD_SETTINGS")"
  uuid="$(uuidgen | tr '[:upper:]' '[:lower:]')"
  tdir="$HOME/.claude/projects/$(transcript_dir_name "$(canon "$cwd")")"
  start="$(date +%s)"
  if [ -n "$setup_rc" ] && [ "$setup_rc" != 0 ]; then
    setup_failed=yes; rc="setup failed ($setup_rc)"; : > "$run/return.txt"; : > "$run/stderr.txt"; verdict=invalid
  else
    stub_command "$role" "$task" "$prompt" "$settings" "$uuid" "$na"
    (cd "$cwd" && "${STUB_CMD[@]}" > "$run/return.txt" 2> "$run/stderr.txt")
    rc=$?
    verdict="$(run_verdict "$rc" "$run/return.txt")"
    [ "$verdict" = limit ] || verdict="$(run_verdict "$rc" "$run/stderr.txt")"
  fi
  secs=$(( $(date +%s) - start ))

  qtraw="$(strip_slash "$QT_DIR")"
  if [ "$setup_failed" = yes ]; then void="n/a (setup failed)"; else
    void="$(void_of "$tdir/$uuid.jsonl" "$tdir/$uuid/subagents" "$(canon "$qtraw")" "$qtraw")"
    case "$void" in
      yes) void="yes (eval folder)" ;;
      no) [ "$(void_real "$tdir/$uuid.jsonl" "$tdir/$uuid/subagents" "$HOME")" = no ] || void="yes (real delegations folder)" ;;
    esac
    [ "$void" != unknown ] || echo "run-role: WARNING: no transcript at $tdir/$uuid.jsonl: void is unknown, a grader must not trust this run" >&2
  fi

  cp "$run/return.txt" "$dest/return.txt"; cp "$run/stderr.txt" "$dest/stderr.txt"
  if [ "$role" = implementor ] && [ -d "$wt" ]; then
    diff_since "$wt" "$snap" > "$dest/diff.patch" 2>/dev/null
    if has_done_means "$task/task.md"; then
      in_worktree "$wt" "$na" bash "$SKILL_DIR/run-checks.sh" "$task" "$wt" > "$dest/checks.txt" 2>&1
      checks_rc=$?
      echo "exit: $checks_rc" >> "$dest/checks.txt"
    fi
  fi
  copy_tasks "$dest" "$id"
  {
    echo "role: $role"
    echo "transcript: $tdir/$uuid.jsonl"
    for f in "$tdir/$uuid/subagents"/*.jsonl; do [ -f "$f" ] && echo "subagent-transcript: $f"; done
    echo "exit: $rc"
    echo "seconds: $secs"
    echo "harlo: $(git -C "$RUNNER_DIR" describe --always --dirty 2>/dev/null || echo unknown)"
    echo "void: $void"
    [ -z "$setup_rc" ] || echo "setup-exit: $setup_rc"
    [ -z "$setup_rc" ] || echo "setup-output-tail: $(tail -n 5 "$dest/setup.txt" 2>/dev/null | tr '\n' '|')"
    [ -z "$checks_rc" ] || echo "checks-exit: $checks_rc"
    [ "$verdict" = ok ] || echo "invalid: $role run ended with $rc"
  } > "$dest/meta.txt"
  cleanup_all "$repo" "$DELEGATIONS_DIR" "$id"
  CUR_REPO=""; CUR_IDS=""; CUR_DELEG=""
  if rescue_leak "$id" "$dest"; then echo "leaked-to-real: yes" >> "$dest/meta.txt"; fi
  if [ "$verdict" = ok ]; then
    echo "$name run-$n: id=$id exit=$rc seconds=$secs void=$void -> $dest"
  else
    echo "$name run-$n: INVALID ($rc) id=$id seconds=$secs void=$void -> $dest"
  fi
  [ "$verdict" != limit ] || return 3
}

main() {
  local cdir name n rc=0
  parse_eval_args "cases dir" "$@" || exit 2
  eval_setup || exit $?
  for cdir in "$EVAL_IN"/*/; do
    [ -f "$cdir/case.md" ] || continue
    cdir="${cdir%/}"; name="$(basename "$cdir")"
    for n in $(seq 1 "$EVAL_REPEAT"); do
      run_one "$cdir" "$name" "$n" "$EVAL_OUT" "$SCRATCH"
      eval_step $? "$name run-$n" || rc=1
    done
  done
  exit $rc
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
