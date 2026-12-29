#!/bin/bash
#
# run-intake.sh — step eval runner of the intake (docs/delegation/intake-queue.md, Step evals of the
# intake). Runs the real headless intake on each Request file as dispatch.sh does, stops before any
# lead starts, and collects what the intake wrote for a grader.
#
#   QT_DIR=<sealed folder> run-intake.sh <requests dir> <results dir> [--repeat N]
#
# A Request file is `Repo: <absolute path or ->`, an optional `Stub: <name>` (HARLO_SPLIT becomes
# quality/<name>.sh, e.g. split-cycle-once), a blank line, the body. Per file and run (default 3):
# a scratch DELEGATIONS_DIR, INTAKE_DIR and leads session, a stub `hc` first on PATH (logs its calls,
# says every launch succeeded), the intake in the foreground with the command of dispatch.sh
# (intake_command, plus the eval-only hook that denies the real delegations folder), then the results
# copied to <results dir>/<case>/run-<n>/ (every task folder the run made, a split's included) and the run's worktree,
# branch and task folder removed. Env EVAL_SKILL_DIR=<a skills/delegate folder> runs the intake on that folder
# (a scratch plugin harlo-eval, --plugin-dir, prompt /harlo-eval:delegate); unset, the installed skill runs. Exit 2 unless QT_DIR is set and no cwd is inside or above it.
# Sourcing this file only defines the functions; main runs only when executed.

set -u
RUNNER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$RUNNER_DIR/eval-lib.sh" || { echo "run-intake: cannot source eval-lib.sh" >&2; exit 1; }
EVAL_NAME=run-intake
EVAL_SUBJECT=intake

# ---- pure ---------------------------------------------------------------------------------

# Export HARLO_SPLIT as quality/<name>.sh when the Request has a `Stub: <name>` header, else unset it
# (skills/delegate/split.md: HARLO_SPLIT swaps the split script). Arg: <request file>
stub_env() {
  local stub
  stub="$(request_field "$1" Stub)"
  unset HARLO_SPLIT
  [ -z "$stub" ] || export HARLO_SPLIT="$RUNNER_DIR/$stub.sh"
}

# Print the prompt to run: with EVAL_SKILL_DIR set, the plugin's skill (`/harlo-eval:delegate ...`) in place
# of the installed `/delegate ...`. Arg: <prompt>
skill_prompt() {
  if [ -n "${EVAL_SKILL_DIR:-}" ]; then printf '/harlo-eval:%s' "${1#/}"; else printf '%s' "$1"; fi
}

# ---- impure ------------------------------------------------------------------------------

# Build a scratch plugin whose skills/delegate is a symlink to a skills/delegate folder, so the intake runs
# that folder's SKILL.md and scripts (${CLAUDE_SKILL_DIR} resolves inside the plugin). Args: <skill dir> <plugin dir>
make_skill_plugin() {
  mkdir -p "$2/.claude-plugin" "$2/skills" || return 1
  printf '{"name":"harlo-eval","version":"0.0.0","description":"eval copy of the delegate skill"}\n' > "$2/.claude-plugin/plugin.json"
  ln -sfn "$(cd "$1" && pwd)" "$2/skills/delegate"
}

# One run. Args: <case name> <request file> <n> <results dir> <scratch root>
run_one() {
  local name="$1" req="$2" n="$3" results="$4" scratch="$5"
  local plugin_args=() repo body base id ids cwd prompt uuid tdir start rc secs void dest qtraw verdict settings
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
  stub_env "$req"
  prompt="$(skill_prompt "$(intake_prompt "$run/request.md" "$id")")"
  if [ -n "${EVAL_SKILL_DIR:-}" ]; then
    make_skill_plugin "$EVAL_SKILL_DIR" "$run/plugin" || return 1
    plugin_args=(--plugin-dir "$run/plugin")
  fi
  uuid="$(uuidgen | tr '[:upper:]' '[:lower:]')"
  intake_settings > "$run/settings.json" || return 1
  settings="$(eval_settings "$run/settings.json")" && [ -n "$settings" ] || return 1   # empty would drop the deny hook
  INTAKE_SETTINGS="$settings" PATH="$run/bin:$PATH" intake_command "$prompt" --session-id "$uuid" ${plugin_args[@]+"${plugin_args[@]}"}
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
  ids="$(run_ids "$DELEGATIONS_DIR" "$id")"; ids="$(echo $ids)"
  CUR_IDS="$ids"
  copy_tasks "$dest" "$ids"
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
  cleanup_all "$repo" "$DELEGATIONS_DIR" "$ids"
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
  local req name n rc=0
  parse_eval_args "requests dir" "$@" || exit 2
  eval_setup || exit $?
  for req in "$EVAL_IN"/*; do
    [ -f "$req" ] || continue
    name="$(basename "$req")"; name="${name%.*}"
    for n in $(seq 1 "$EVAL_REPEAT"); do
      run_one "$name" "$req" "$n" "$EVAL_OUT" "$SCRATCH"
      eval_step $? "$name run-$n" || rc=1
    done
  done
  exit $rc
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
