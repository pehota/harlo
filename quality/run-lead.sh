#!/bin/bash
#
# run-lead.sh — step eval runner of the lead (docs/delegation/intake-queue.md, Step evals of the lead). Runs a
# real lead headless on a golden task folder, as /delegate leaves it after the launch, and collects what it did
# for a grader.
#
#   QT_DIR=<sealed folder> run-lead.sh <cases dir> <results dir> [--repeat N]
#
# A case is a folder: `case.md` (headers `Type: research|build`, `Repo: <absolute path or ->`, `Base: <sha>`
# (required for a build), `Setup: <command>` (optional, needs Base), `Mode: scripted|real` (default scripted);
# no brief), `task/` (the golden task folder: task.md with `Ping: board`, goal.txt, ...) and, for scripted
# mode, `scripted/` (see scripted-lead-hooks.sh). Per case and run (default 3): a scratch DELEGATIONS_DIR with
# the task folder as <id> = <case>-<n>; the placeholders <deleg>, <id>, <wt> filled in task/ and scripted/; for a
# Base a worktree (build: branch build/<id> at Base; research: detached), Setup run in it; then the lead is
# launched as /delegate does (intake.sh), headless (`claude -p --agent lead`), with a stub `hc` first on PATH (no
# watcher, no successor lead is ever started). Scripted mode adds --agents (stub roles) and the Agent and Bash
# hooks of scripted-lead-hooks.sh. Results: <results dir>/<case>/run-<n>/ (return.txt, stderr.txt, meta.txt
# with `mode:` and `end:`, hc-calls.log, pings, spawns.log and checks.log, scorecard.md, the task folder, and for
# a build committed.diff and commits.txt (against main at the start, `main-at-start` in meta.txt), uncommitted.diff). Exit codes, the void rules, id rules and cleanup are
# those of run-role.sh (eval-lib.sh).
# Sourcing this file only defines the functions; main runs only when executed.

set -u
RUNNER_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$RUNNER_DIR/eval-lib.sh" || { echo "run-lead: cannot source eval-lib.sh" >&2; exit 1; }
. "$RUNNER_DIR/scripted-lead-hooks.sh" || { echo "run-lead: cannot source scripted-lead-hooks.sh" >&2; exit 1; }
EVAL_NAME=run-lead
EVAL_SUBJECT=lead

# ---- pure --------------------------------------------------------------------------------

# The case being run (load_case fills them; case_problem and lead_command read them).
CASE_TYPE=""; CASE_REPO=""; CASE_BASE=""; CASE_SETUP=""; CASE_MODE=""
CASE_REPO_IS_DIR=no; CASE_HAS_TASK=no; CASE_HAS_GOAL=no; CASE_HAS_SCRIPTED=no; CASE_PING=""

# Print what is wrong with the loaded case, or nothing.
case_problem() {
  case "$CASE_TYPE" in research|build) ;; *) echo "Type must be research or build, not '$CASE_TYPE'"; return 0 ;; esac
  case "$CASE_MODE" in scripted|real) ;; *) echo "Mode must be scripted or real, not '$CASE_MODE'"; return 0 ;; esac
  if [ "$CASE_TYPE" = build ] && [ -z "$CASE_BASE" ]; then echo "a build case needs Base: <sha>"; return 0; fi
  if [ -n "$CASE_BASE" ] && { [ "$CASE_REPO" = - ] || [ "$CASE_REPO_IS_DIR" != yes ]; }; then
    echo "Base: needs Repo: <absolute path of a git repo>"; return 0
  fi
  if [ -n "$CASE_SETUP" ] && [ -z "$CASE_BASE" ]; then echo "Setup: needs Base: <sha> (it runs in the worktree)"; return 0; fi
  [ "$CASE_HAS_TASK" = yes ] || { echo "no task/ folder"; return 0; }
  [ "$CASE_HAS_GOAL" = yes ] || { echo "task/ has no goal.txt"; return 0; }
  [ "$CASE_PING" = board ] || { echo "task/task.md must have Ping: board (pings are read from the inbox), not '$CASE_PING'"; return 0; }
  if [ "$CASE_MODE" = scripted ] && [ "$CASE_HAS_SCRIPTED" != yes ]; then echo "Mode scripted needs a scripted/ folder"; return 0; fi
  return 0
}

# Print the cwd of the lead: the worktree for a build, else the task folder. Args: <type> <task dir>
lead_cwd() {
  if [ "$1" = build ]; then printf '%s\n' "$2/worktree"; else printf '%s\n' "$2"; fi
}

# Set LEAD_CMD to the lead's launch line (intake.sh launch-line, headless): env without HC_SESSION and HARLO_LEADS_SESSION (the caller's
# own hc session must not reach the lead's hc calls), HARLO_DELEGATE (the repo's skills/delegate: evals have no task harness), HARLO_LEAD, PATH, a build's push fence,
# the extra env, then `claude -p --agent lead --permission-mode auto --settings ... [--agents ...] [--add-dir=<task>] --session-id ... <goal>`.
# Reads LEAD_PATH (PATH value), LEAD_SETTINGS_JSON, LEAD_AGENTS (empty: none), LEAD_UUID, LEAD_GOAL, LEAD_EXTRA_ENV (array).
# Args: <type> <task dir> <id>
lead_command() {
  local type="$1" task="$2" id="$3"
  LEAD_CMD=(env -u HC_SESSION -u HARLO_LEADS_SESSION "HARLO_DELEGATE=$(cd "$SKILL_DIR" && pwd -P)" "HARLO_LEAD=t-$id" "PATH=$LEAD_PATH")
  if [ "$type" = build ]; then
    LEAD_CMD+=(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath "GIT_CONFIG_VALUE_0=$(cd "$SKILL_DIR" && pwd -P)/git-hooks")
  fi
  LEAD_CMD+=(${LEAD_EXTRA_ENV[@]+"${LEAD_EXTRA_ENV[@]}"})
  LEAD_CMD+=(claude -p --agent lead --permission-mode "$HARLO_PERMISSION_MODE" --settings "$LEAD_SETTINGS_JSON")
  [ -z "$LEAD_AGENTS" ] || LEAD_CMD+=(--agents "$LEAD_AGENTS")
  [ "$type" != build ] || LEAD_CMD+=("--add-dir=$task")
  LEAD_CMD+=(--session-id "$LEAD_UUID" "$LEAD_GOAL")
}

# Print how the run ended: ran-out (a scripted file ran out: first, the run is cut short), else the last ping's
# kind (done, need-you), else handoff (an `hc run ... role=lead` in the stub hc log), else stopped (task.md
# Status: done | Now: stopped), else none. Args: <ran out: yes|no> <pings text> <stub hc log text> <task.md Status line>
lead_end() {
  local last text
  [ "$1" != yes ] || { echo ran-out; return 0; }
  last="$(printf '%s\n' "$2" | grep . | tail -n 1)"
  text="$(printf '%s' "$last" | awk -F'\t' '{ print $3 }')"
  case "$text" in
    done:*) echo done; return 0 ;;
    "need you:"*) echo need-you; return 0 ;;
  esac
  if printf '%s\n' "$3" | grep -E '^run ' | grep -q 'role=lead'; then echo handoff; return 0; fi
  case "$4" in "done | Now: stopped"*) echo stopped; return 0 ;; esac
  echo none
}

# Succeed when a log has a ran-out entry. Args: <file>...
ran_out_in() {
  grep -qs 'served=ran-out' "$@"
}

# Normalize a reply for the comparison: CRLF and trailing whitespace per line, leading and trailing blank lines. stdin to stdout.
normalize_reply() {
  sed 's/[[:space:]]*$//' | awk '{ l[NR] = $0 } END { s = 1; e = NR; while (s <= e && l[s] == "") s++; while (e >= s && l[e] == "") e--; for (i = s; i <= e; i++) print l[i] }'
}

# Succeed when two reply texts are the same after normalize_reply. Args: <expected> <received>
reply_matches() {
  [ "$(printf '%s\n' "$1" | normalize_reply; printf x)" = "$(printf '%s\n' "$2" | normalize_reply; printf x)" ]
}

# Print the tool_use ids of a role's spawns (Agent or Task calls), in transcript order. Args: <transcript jsonl> <role>
agent_use_ids() {
  jq -r --arg r "$2" 'select(.type == "assistant") | .message.content | arrays | .[] | select(.type == "tool_use" and (.name == "Agent" or .name == "Task") and .input.subagent_type == $r) | .id' "$1" 2>/dev/null || true
}

# Print the path of the subagent transcript of a spawn (<lead transcript minus .jsonl>/subagents/agent-<agentId>.jsonl): the
# one whose .meta.json has toolUseId = <id>, else the one named by the `agentId: <id>` line of the spawn's tool_result;
# nothing when neither exists. Args: <lead transcript jsonl> <tool_use id>
subagent_file() {
  local dir="${1%.jsonl}/subagents" m agent
  for m in "$dir"/agent-*.meta.json; do
    [ -f "$m" ] || continue
    [ "$(jq -r '.toolUseId // empty' "$m" 2>/dev/null)" = "$2" ] && { printf '%s\n' "${m%.meta.json}.jsonl"; return 0; }
  done
  agent="$(jq -r --arg id "$2" 'select(.type == "user") | .message.content | arrays | .[] | select(.type == "tool_result" and .tool_use_id == $id)
    | (if (.content | type) == "string" then .content else [.content[]? | select(.type == "text") | .text] | join("\n") end)' "$1" 2>/dev/null \
    | sed -n 's/^agentId: \([A-Za-z0-9]*\).*/\1/p' | head -n 1)"
  [ -z "$agent" ] || [ ! -f "$dir/agent-$agent.jsonl" ] || printf '%s\n' "$dir/agent-$agent.jsonl"
}

# Print the text the lead received for a spawn, base64 (one line), or nothing when there is none. A subagent that handed
# back through SubagentHandback delivers its reply as that call's `message` (the first one: later ones answer the lead's SendMessage
# continuations, not the spawn), in its own transcript; the
# Agent tool_result is then only a pointer. With no such call, the text blocks of the tool_result, joined by a newline
# (the final-message path). Args: <lead transcript jsonl> <tool_use id>
received_candidates() {
  local sub msg
  sub="$(subagent_file "$1" "$2")"
  if [ -n "$sub" ]; then
    msg="$(jq -rs '[.[] | select(.type == "assistant") | .message.content | arrays | .[] | select(.type == "tool_use" and .name == "SubagentHandback") | .input.message // ""] | if length > 0 then first | @base64 else empty end' "$sub" 2>/dev/null)"
    [ -z "$msg" ] || { printf '%s\n' "$msg"; return 0; }
  fi
  jq -r --arg id "$2" '
    select(.type == "user") | .message.content | arrays | .[] | select(.type == "tool_result" and .tool_use_id == $id)
    | (if (.content | type) == "string" then .content else [.content[]? | select(.type == "text") | .text] | join("\n") end) | @base64' "$1" 2>/dev/null | head -n 1 || true
}

# Print the text after `harness-void: ` in meta.txt: no, or yes (<phrase>, ...). Stdin: one phrase per line, as check_replies
# prints them (`<role>-<n> reply altered`, `<role>-<n> unscripted follow-up`).
harness_void_text() {
  local l out=""
  while IFS= read -r l; do [ -z "$l" ] || out="${out:+$out, }$l"; done
  if [ -n "$out" ]; then echo "yes ($out)"; else echo no; fi
}

# Print the messages of all SubagentHandback calls of a subagent transcript as the stub wrote them, base64, one per line,
# in order. Arg: <subagent transcript>
handback_messages() {
  jq -rs '.[] | select(.type == "assistant") | .message.content | arrays | .[] | select(.type == "tool_use" and .name == "SubagentHandback") | (.input.message // "") | @base64' "$1" 2>/dev/null || true
}

# Print the text after `harness-void: ` in meta.txt: no, or yes (<phrase>, ...). Stdin: one phrase per line, as check_replies
# prints them (`<role>-<n> reply altered`, `<role>-<n> unscripted follow-up`).
harness_void_text() {
  local l out=""
  while IFS= read -r l; do [ -z "$l" ] || out="${out:+$out, }$l"; done
  if [ -n "$out" ]; then echo "yes ($out)"; else echo no; fi
}

# Print the messages of the SubagentHandback calls after the first one, base64, one per line. Arg: <subagent transcript>
followup_messages() {
  jq -rs '[.[] | select(.type == "assistant") | .message.content | arrays | .[] | select(.type == "tool_use" and .name == "SubagentHandback") | .input.message // ""] | .[1:][] | @base64' "$1" 2>/dev/null || true
}

# Print the messages of the SubagentHandback calls after the first one in a subagent transcript, each under a
# `=== follow-up handback <k> ===` line: the stub's answers to what the lead sent it after the spawn. Arg: <subagent transcript>
followup_handbacks() {
  jq -rs '[.[] | select(.type == "assistant") | .message.content | arrays | .[] | select(.type == "tool_use" and .name == "SubagentHandback") | .input.message // ""] | .[1:] | to_entries[] | "=== follow-up handback \(.key + 1) ===\n\(.value)"' "$1" 2>/dev/null || true
}

# ---- impure ------------------------------------------------------------------------------

# Compare every recorded reply (<state>/replies/<role>-<n>.txt, with its .spawn id) with what the lead received. A spawn is
# paired with its Agent call by tool_use id (the hook logs it); a spawn without a logged id by its order within the role
# (the n-th spawn of a role = its n-th Agent call in the transcript). The handback hook (scripted-lead-hooks.sh) replaces
# the message of each SubagentHandback call, so a handback it served (served/<role>-<n>-<k>.txt) is right by construction.
# This is the net under it: every handback it did not serve, in the subagent's own transcript, must equal what it would
# have served: the first the recorded reply, a later one <role>-<n>-followup.txt or the default follow-up. A subagent with
# no handback (the final-message path): the text of the Agent tool_result must equal the recorded reply. Prints
# `<role>-<n> reply altered` (also for a missing recorded reply; diff in <dest>/reply-diff-<role>-<n>.txt, expected vs
# received) and `<role>-<n> follow-up altered` (diff in <dest>/reply-diff-<role>-<n>-followup.txt). Args: <state dir> <lead transcript> <dest>
check_replies() {
  local state="$1" tr="$2" dest="$3" sp base role n id exp fexp c got first sub k first_bad fol_bad have_hb
  for sp in "$state"/replies/*.spawn; do
    [ -f "$sp" ] || continue
    base="$(basename "$sp" .spawn)"; role="${base%-*}"; n="${base##*-}"
    id="$(cat "$sp")"; [ -n "$id" ] || id="$(agent_use_ids "$tr" "$role" | sed -n "${n}p")"
    sub=""; [ -z "$id" ] || sub="$(subagent_file "$tr" "$id")"
    if [ -f "$state/replies/$base.txt" ]; then exp="$(cat "$state/replies/$base.txt"; printf x)"; exp="${exp%x}"; else exp="(no reply was recorded for this spawn)"; fi
    if [ -f "$state/replies/$base-followup.txt" ]; then fexp="$(cat "$state/replies/$base-followup.txt"; printf x)"; fexp="${fexp%x}"; else fexp="$DEFAULT_FOLLOWUP"; fi
    first_bad=no; fol_bad=no; have_hb=no; first=""; k=0
    : > "$dest/reply-diff-$base-followup.txt"
    if [ -n "$sub" ]; then
      while IFS= read -r c; do
        [ -n "$c" ] || continue
        have_hb=yes; k=$((k + 1))
        [ ! -f "$state/served/$base-$k.txt" ] || continue
        got="$(printf '%s' "$c" | base64 -d; printf x)"; got="${got%x}"
        if [ "$k" -eq 1 ]; then
          [ -f "$state/replies/$base.txt" ] && reply_matches "$exp" "$got" && continue
          first_bad=yes; first="$got"
        else
          reply_matches "$fexp" "$got" && continue
          fol_bad=yes
          diff -u --label "expected follow-up" --label "received follow-up $k" <(printf '%s\n' "$fexp" | normalize_reply) <(printf '%s\n' "$got" | normalize_reply) >> "$dest/reply-diff-$base-followup.txt"
        fi
      done < <(handback_messages "$sub")
    fi
    if [ "$have_hb" = no ]; then
      first_bad=yes
      if [ -f "$state/replies/$base.txt" ] && [ -n "$id" ]; then
        c="$(received_candidates "$tr" "$id")"
        if [ -n "$c" ]; then
          first="$(printf '%s' "$c" | base64 -d; printf x)"; first="${first%x}"
          reply_matches "$exp" "$first" && first_bad=no
        fi
      fi
    fi
    [ "$fol_bad" = yes ] && echo "$base follow-up altered" || rm -f "$dest/reply-diff-$base-followup.txt"
    if [ "$first_bad" = yes ]; then
      echo "$base reply altered"
      diff -u --label "expected $base" --label "received $base" <(printf '%s\n' "$exp" | normalize_reply) <(printf '%s\n' "$first" | normalize_reply) > "$dest/reply-diff-$base.txt"
    fi
  done
}

# Fill the CASE_* globals from a case folder. Arg: <case dir>
load_case() {
  local cdir="$1" f="$1/case.md"
  CASE_TYPE="$(request_field "$f" Type)"; CASE_REPO="$(request_field "$f" Repo)"; CASE_REPO="${CASE_REPO:--}"
  CASE_BASE="$(request_field "$f" Base)"; CASE_SETUP="$(request_field "$f" Setup)"
  CASE_MODE="$(request_field "$f" Mode)"; CASE_MODE="${CASE_MODE:-scripted}"
  CASE_REPO_IS_DIR=no; { [ "$CASE_REPO" != - ] && [ -d "$CASE_REPO" ]; } && CASE_REPO_IS_DIR=yes
  CASE_HAS_TASK=no; [ -d "$cdir/task" ] && CASE_HAS_TASK=yes
  CASE_HAS_GOAL=no; [ -f "$cdir/task/goal.txt" ] && CASE_HAS_GOAL=yes
  CASE_HAS_SCRIPTED=no; [ -d "$cdir/scripted" ] && CASE_HAS_SCRIPTED=yes
  CASE_PING=""; [ ! -f "$cdir/task/task.md" ] || CASE_PING="$(task_field "$cdir/task/task.md" Ping)"
}

# Make the run's worktree at Base: a build on branch build/<id> (Base must be an ancestor of the repo's local
# main, as the lead's checks and reviewer diff against it), a research detached. Args: <type> <repo> <wt> <id> <base>
add_worktree() {
  local type="$1" repo="$2" wt="$3" id="$4" base="$5"
  if [ "$type" = build ]; then
    git -C "$repo" merge-base --is-ancestor "$base" main 2>/dev/null \
      || { echo "Base $base is not an ancestor of $repo's local main" >&2; return 1; }
    git -C "$repo" worktree add -q --no-track -b "build/$id" "$wt" "$base"
  else
    git -C "$repo" worktree add -q --detach "$wt" "$base"
  fi
}

# One run. Args: <case dir> <case name> <n> <results dir> <scratch root>
run_one() {
  local cdir="$1" name="$2" n="$3" results="$4" scratch="$5"
  local problem id run task wt cwd dest na uuid tdir start rc secs void verdict qtraw settings f
  local setup_rc="" setup_failed=no end pings_text hc_text status ran_out=no main_start="" altered hv=""
  load_case "$cdir"
  problem="$(case_problem)"
  [ -z "$problem" ] || { echo "run-lead: $name: $problem" >&2; return 1; }
  id="$(run_id "$name" "$n")" || { echo "run-lead: $name run $n: the id $name-$n does not fit an hc terminal name" >&2; return 1; }
  id_is_free "$CASE_REPO" "$id" || { echo "run-lead: $name run $n: the id $id is already taken in the repo or $REAL_TASKS_DIR" >&2; return 1; }

  run="$(canon "$scratch")/$name-$n"
  export DELEGATIONS_DIR="$run/deleg" HC_CALLS_LOG="$run/hc-calls.log"
  task="$DELEGATIONS_DIR/$id"; wt="$task/worktree"; cwd="$(lead_cwd "$CASE_TYPE" "$task")"
  check_reach "$PWD" "$cwd" || return 2
  [ "$CASE_REPO" = - ] || check_reach "$CASE_REPO" || return 2
  CUR_REPO="$CASE_REPO"; CUR_IDS="$id"; CUR_DELEG="$DELEGATIONS_DIR"
  mkdir -p "$DELEGATIONS_DIR" "$run/bin" "$run/state" && cp -R "$cdir/task" "$task" || return 1
  fill_tree "$task" "$DELEGATIONS_DIR" "$id" "$wt"
  if [ "$CASE_MODE" = scripted ]; then
    cp -R "$cdir/scripted" "$run/scripted" || return 1
    fill_tree "$run/scripted" "$DELEGATIONS_DIR" "$id" "$wt"
  fi
  : > "$HC_CALLS_LOG"; write_stub_hc "$run/bin"

  dest="$results/$name/run-$n"
  rm -rf "$dest"; mkdir -p "$dest"
  [ "$CASE_REPO_IS_DIR" != yes ] || main_start="$(git -C "$CASE_REPO" rev-parse refs/heads/main 2>/dev/null)"
  na="$(node_assignment "$CASE_REPO")"
  if [ -n "$CASE_BASE" ]; then
    add_worktree "$CASE_TYPE" "$CASE_REPO" "$wt" "$id" "$CASE_BASE" || { echo "run-lead: $name run $n: cannot make the worktree at $CASE_BASE" >&2; cleanup_all "$CASE_REPO" "$DELEGATIONS_DIR" "$id"; CUR_IDS=""; return 1; }
    [ -z "$CASE_SETUP" ] || setup_rc="$(run_setup "$wt" "$na" "$CASE_SETUP" "$dest/setup.txt")"
  fi

  uuid="$(uuidgen | tr '[:upper:]' '[:lower:]')"
  tdir="$HOME/.claude/projects/$(transcript_dir_name "$(canon "$cwd")")"
  start="$(date +%s)"
  if [ -n "$setup_rc" ] && [ "$setup_rc" != 0 ]; then
    setup_failed=yes; rc="setup failed ($setup_rc)"; : > "$run/return.txt"; : > "$run/stderr.txt"; verdict=invalid
  else
    settings="$(eval_settings "$LEAD_SETTINGS")"
    LEAD_AGENTS=""; LEAD_EXTRA_ENV=()
    if [ "$CASE_MODE" = scripted ]; then
      settings="$(add_scripted_hooks "$settings" "$RUNNER_DIR/scripted-lead-hooks.sh")"
      LEAD_AGENTS="$(fake_agents_json "$RUNNER_DIR/../agents")"
      LEAD_EXTRA_ENV+=("EVAL_SCRIPTED=$run/scripted" "EVAL_STATE=$run/state" "EVAL_TASK=$task" "EVAL_WT=$wt" "EVAL_BASE=$CASE_BASE" "EVAL_STUB_BIN=$run/bin")
    fi
    if [ -n "$na" ]; then LEAD_PATH="$run/bin:${na#PATH=}"; else LEAD_PATH="$run/bin:$PATH"; fi
    LEAD_SETTINGS_JSON="$settings"; LEAD_UUID="$uuid"; LEAD_GOAL="$(cat "$task/goal.txt")"
    lead_command "$CASE_TYPE" "$task" "$id"
    (cd "$cwd" && "${LEAD_CMD[@]}" > "$run/return.txt" 2> "$run/stderr.txt" < /dev/null)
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
    [ "$void" != unknown ] || echo "run-lead: WARNING: no transcript at $tdir/$uuid.jsonl: void is unknown, a grader must not trust this run" >&2
  fi

  cp "$run/return.txt" "$dest/return.txt"; cp "$run/stderr.txt" "$dest/stderr.txt"; cp "$HC_CALLS_LOG" "$dest/hc-calls.log"
  for f in spawns.log checks.log defaults.log; do [ ! -f "$run/state/$f" ] || cp "$run/state/$f" "$dest/$f"; done
  [ ! -f "$DELEGATIONS_DIR/.pings" ] || cp "$DELEGATIONS_DIR/.pings" "$dest/pings"
  if [ "$setup_failed" = no ]; then
    bash "$SKILL_DIR/scorecard.sh" "$task" > "$dest/scorecard.log" 2>&1
    [ ! -f "$task/scorecard.md" ] || cp "$task/scorecard.md" "$dest/scorecard.md"
  fi
  if [ "$CASE_TYPE" = build ] && git -C "$CASE_REPO" rev-parse --verify --quiet "refs/heads/build/$id" >/dev/null; then
    # the lead rebases build/<id> onto local main, which may be past Base: diff against main as it was at the start
    git -C "$CASE_REPO" diff "$main_start...build/$id" > "$dest/committed.diff"
    git -C "$CASE_REPO" log --oneline "$main_start..build/$id" > "$dest/commits.txt"
    [ ! -d "$wt" ] || diff_since "$wt" "$(git -C "$wt" rev-parse 'HEAD^{tree}')" > "$dest/uncommitted.diff" 2>/dev/null
  fi
  copy_tasks "$dest" "$id"

  if [ "$CASE_MODE" = scripted ] && [ "$setup_failed" = no ] && [ -f "$tdir/$uuid.jsonl" ]; then
    altered="$(check_replies "$run/state" "$tdir/$uuid.jsonl" "$dest")"
    hv="$(printf '%s\n' "$altered" | harness_void_text)"
  fi
  ran_out_in "$run/state/spawns.log" "$run/state/checks.log" && ran_out=yes
  pings_text="$(cat "$dest/pings" 2>/dev/null)"; hc_text="$(cat "$HC_CALLS_LOG")"
  status="$(sed -n 's/^Status: //p' "$task/task.md" 2>/dev/null | head -n 1)"
  end="$(lead_end "$ran_out" "$pings_text" "$hc_text" "$status")"
  {
    echo "type: $CASE_TYPE"
    echo "mode: $CASE_MODE"
    [ -z "$main_start" ] || echo "main-at-start: $main_start"
    echo "end: $end"
    echo "transcript: $tdir/$uuid.jsonl"
    for f in "$tdir/$uuid/subagents"/*.jsonl; do [ -f "$f" ] && echo "subagent-transcript: $f"; done
    echo "exit: $rc"
    echo "seconds: $secs"
    echo "harlo: $(git -C "$RUNNER_DIR" describe --always --dirty 2>/dev/null || echo unknown)"
    echo "void: $void"
    [ -z "$hv" ] || echo "harness-void: $hv"
    [ ! -f "$run/state/defaults.log" ] || while IFS= read -r f; do echo "default follow-up served: $f"; done < "$run/state/defaults.log"
    [ -z "$setup_rc" ] || echo "setup-exit: $setup_rc"
    [ -z "$setup_rc" ] || echo "setup-output-tail: $(tail -n 5 "$dest/setup.txt" 2>/dev/null | tr '\n' '|')"
    [ "$verdict" = ok ] || echo "invalid: lead run ended with $rc"
  } > "$dest/meta.txt"
  cleanup_all "$CASE_REPO" "$DELEGATIONS_DIR" "$id"
  CUR_REPO=""; CUR_IDS=""; CUR_DELEG=""
  if rescue_leak "$id" "$dest"; then echo "leaked-to-real: yes" >> "$dest/meta.txt"; fi
  case "$hv" in yes*) hv=" harness-void=$hv" ;; *) hv="" ;; esac
  if [ "$verdict" = ok ]; then
    echo "$name run-$n: id=$id exit=$rc end=$end seconds=$secs void=$void$hv -> $dest"
  else
    echo "$name run-$n: INVALID ($rc) id=$id seconds=$secs void=$void$hv -> $dest"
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
