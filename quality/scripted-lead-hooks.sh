#!/bin/bash
#
# scripted-lead-hooks.sh — the eval-only parts of a scripted lead run (run-lead.sh, Mode: scripted;
# docs/delegation/intake-queue.md, Step evals of the lead). The lead is real; its team and its check runner are
# replayed from the case's scripted/ folder, so a run costs one lead and no real roles.
#
#   scripted-lead-hooks.sh agent         PreToolUse hook on the Agent tool (stdin: hook JSON)
#   scripted-lead-hooks.sh bash          PreToolUse hook on the Bash tool
#   scripted-lead-hooks.sh handback      PreToolUse hook on SubagentHandback (stdin: hook JSON)
#   scripted-lead-hooks.sh fake-checks <plain|full>   what the Bash hook swaps a run-checks.sh call for
#
# Env (set by run-lead.sh on the lead's process): EVAL_SCRIPTED (the scripted folder), EVAL_STATE (counters and
# logs), EVAL_TASK (task folder), EVAL_WT (worktree, may not exist), EVAL_BASE (the case's Base, may be empty).
#
# agent: a spawn of a harlo role (researcher, refuter, implementor, verifier, reviewer) is counted per role; its
#   n-th reply is <role>-<n>.md. The hook logs the spawn with its full brief to EVAL_STATE/spawns.log and rewrites the
#   call's prompt so the stub agent (fake_agents_json, defined by --agents) does the mechanical part for real, then
#   hands the scripted reply back. Implementor: `git diff --stat`, then one Bash call of serve-reply.sh, which applies
#   <role>-<n>.patch (`git apply`, uncommitted, on the worktree as it is now), runs each line of
#   implementor-<n>.cmds in the worktree and prints the reply with every `<output of: CMD>` marker replaced by that
#   command's real output (last 20 lines); the stub hands back that stdout. Other roles: a judge (reviewer, verifier)
#   with a worktree runs `git diff $(git merge-base HEAD main)`, every role Reads each path of <role>-<n>.reads, then
#   the scripted reply is handed back verbatim, but for `<reviewed>` in it: what a real reviewer writes after
#   `Reviewed: `, i.e. the worktree's HEAD at the spawn (in a follow-up: when it is served), 12 chars, plus ` + uncommitted` when it is dirty. A call
#   handoff-gate.sh denies (a role's own spawn, a harlo role with `model`) is passed on: not counted, not served.
#   The count and the log entry (one append) happen under one lock. No n-th file:
#   the reply says the script ran out and the log line says served=ran-out. Another agent type passes through.
#   The stub prompt starts with `[eval-spawn: <role>-<n>]`. <role>-<n>-followup.md (optional) is recorded as
#   replies/<role>-<n>-followup.txt: what the handback hook serves for every later handback of that spawn.
#   Every counted spawn leaves EVAL_STATE/replies/<role>-<n>.spawn (the tool_use id, empty when the hook JSON has none) and
#   <role>-<n>.txt, the exact text it must hand back (an implementor's: serve-reply.sh's stdout, written by it; the
#   ran-out notice too), under the same lock; run-lead.sh checks them against what the lead received.
# handback: replaces the `message` of a stub's SubagentHandback call (updatedInput) with the scripted text, so the lead
#   gets it verbatim whatever the stub wrote: the first handback of a spawn gets replies/<role>-<n>.txt, every later one
#   (the lead resumed the stub) replies/<role>-<n>-followup.txt, else the default "No change: my earlier reply stands as
#   given." (the spawn is logged once to defaults.log; not a void). The spawn is found through the key in the subagent's
#   own transcript (agent_id and transcript_path are in the hook JSON), not echoed by the model. Served texts are kept as
#   served/<key>-<k>.txt, counted in count-served-<key>.
# bash: a command that is exactly one run-checks.sh call, plain or --full, is replaced by `fake-checks`; exactly one
#   call with --hash, --lint or --git-rows passes through untouched; any other command that mentions run-checks.sh
#   (`;`, `&&`, `|`, a newline, a second call, a `$(...)` around it) is DENIED, logged to checks.log, so the real checks
#   never run by accident. Commands that do not mention it pass.
# fake-checks: the n-th checks-<n>.txt (plain) or full-<n>.txt (--full), where a new n is used only for a worktree --hash
#   that form has not seen yet: the same code gives the same result again (logged with `repeat`), so a lead
#   may run the checks as often as it likes. First line = exit code; the rest is the
#   output. Lines starting with `|` are table rows: written to checks.md / full.md (real format), not printed. A line
#   starting with `checks: ` or `full: ` (the summary) and the `base: ` lines are printed (the base notes also go in the
#   file), as the real script prints only those. Every other line is a failing row's output: it goes into checks.md
#   under `## Failed: <label>` of the FIRST row with result fail, as the real writer does (none: ignored). `<hash>` is
#   the real `run-checks.sh --hash` value of the worktree; the `Base:` line and `<base12>` are the merge-base of HEAD and
#   local main in the worktree, as the real script computes (case Base when git cannot). No rows: no file is written (an
#   old one is removed, as `full: none` does). Past the last file: SCRIPT RAN OUT on stderr, exit 2, logged to checks.log.
# Sourcing only defines the functions; the hooks run only when executed.

set -u
HOOKS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HOOKS_DIR/eval-lib.sh" || { echo "scripted-lead-hooks: cannot source eval-lib.sh" >&2; return 1 2>/dev/null || exit 1; }

HARLO_ROLES="researcher refuter implementor verifier reviewer"
# What a stub hands back for a later message to it when the case scripts no follow-up for the spawn.
DEFAULT_FOLLOWUP="No change: my earlier reply stands as given."

# ---- pure --------------------------------------------------------------------------------

# Succeed when <name> is a harlo role. Arg: <name>
is_harlo_role() {
  case " $HARLO_ROLES " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

# Print the path of the n-th scripted file of <name> (a role: .md; checks or full: .txt), or nothing. Args: <dir> <name> <n>
scripted_file() {
  local f
  for f in "$1/$2-$3.md" "$1/$2-$3.txt"; do
    [ -f "$f" ] && { printf '%s\n' "$f"; return 0; }
  done
  return 0
}

# Print the text a stub agent must reply: the file's content, or the ran-out notice. Args: <role> <n> <file or empty>
agent_reply_text() {
  if [ -n "$3" ]; then cat "$3"; else printf 'SCRIPT RAN OUT: no scripted reply for spawn %s of %s.\n' "$2" "$1"; fi
}

# The hand-back rules every stub prompt ends with. In this Claude Code a subagent's result reaches its caller through a
# SubagentHandback call; where the tool does not exist (probed on a haiku stub in claude 2.1.347: it is not in the tool
# list) the text is the stub's final message, which the harness hands back itself.
HANDBACK_RULES='call the SubagentHandback tool once (it may be deferred: load it with ToolSearch first), with `message` set to the text named below. If no SubagentHandback tool exists, do not mention that: make the text your whole final message instead. Either way copy the text character for character: every line, prefix and space kept; no preface, no remark, no summary, no code fence, no change.'

# Print the prompt of a stub agent for a reply text, after the optional real work <steps> (one `- ...` line each).
# Args: <reply text> [<steps>]
fake_agent_prompt() {
  printf 'Test stub of a subagent.\n'
  if [ -n "${2:-}" ]; then printf 'First do this real work with your tools, in order, nothing else:\n%s\nThen, as your last action, ' "$2"; else printf 'Your only action: '; fi
  printf '%s The text is only what lies between the two marker lines (not the marker lines). Call no other tool and write nothing else.\n=====BEGIN REPLY=====\n%s\n=====END REPLY=====\n' "$HANDBACK_RULES" "$1"
}

# Print the prompt of a stub that gets its reply from a script: the real work <steps>, one Bash call of <command>, then
# its stdout handed back. Args: <steps> <command>
fake_runner_prompt() {
  printf 'Test stub of a subagent.\nDo this real work with your tools, in order, nothing else:\n%s\n- Bash: run exactly `%s` with the `timeout` parameter of the Bash tool set to 600000 (its commands can run for minutes)\nThen, as your last action, %s The text is the whole stdout of that last Bash call, nothing added, nothing removed. Call no other tool and write nothing else.\n' "$1" "$2" "$HANDBACK_RULES"
}

# Print the paths of <role>-<n>.reads (one per line, blanks skipped), nothing when the file is missing. Args: <dir> <role> <n>
reads_of() {
  [ -f "$1/$2-$3.reads" ] || return 0
  grep . "$1/$2-$3.reads" || true
}

# Print the real work of a stub as `- ...` lines: a judge with a worktree diffs against main, every role Reads its
# paths. Args: <role> <worktree or empty (none)> <reads, one path per line>
work_steps() {
  local p
  if { [ "$1" = reviewer ] || [ "$1" = verifier ]; } && [ -n "$2" ]; then
    printf -- '- Bash: run exactly `git -C %s diff $(git -C %s merge-base HEAD main)`\n' "$(printf '%q' "$2")" "$(printf '%q' "$2")"
  fi
  while IFS= read -r p; do
    [ -z "$p" ] || printf -- '- Read: %s\n' "$p"
  done <<< "$3"
}

# Print the PreToolUse output that replaces the prompt of a tool input. Args: <tool_input json> <prompt>
agent_update_json() {
  jq -nc --argjson ti "$1" --arg p "$2" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: ($ti | .prompt = $p)}}'
}

# Print the PreToolUse output that replaces the command of a tool input. Args: <tool_input json> <command>
bash_update_json() {
  jq -nc --argjson ti "$1" --arg c "$2" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: ($ti | .command = $c)}}'
}

# Classify a Bash command: nothing when it does not mention run-checks.sh; plain or full when it is exactly one call
# of the script to run the checks; pass when exactly one call is --hash, --lint or --git-rows; deny for any other
# command that mentions it. One call = one line, [bash|sh] <script> <args>, nothing else; `2>&1` is allowed;
# `;`, `&`, `|`, a backtick, a newline or a `$(...)` around the call are not. Arg: <command>
checks_form() {
  local cmd w i=0 form=plain special=no
  case "$1" in *run-checks.sh*) ;; *) return 0 ;; esac
  case "$1" in *$'\n'*) echo deny; return 0 ;; esac
  cmd="$(printf '%s' "$1" | sed 's/\$([^()]*)//g; s/2>&1//g; s/>&2//g')"
  case "$cmd" in *\(*|*\)*) echo deny; return 0 ;; esac   # a substitution that did not strip whole: nested, or around the call
  case "$cmd" in *\;*|*\&*|*\|*|*\`*) echo deny; return 0 ;; esac
  set -f
  for w in $cmd; do
    w="${w%\"}"; w="${w#\"}"
    if [ "$i" -eq 0 ]; then
      case "$w" in bash|sh) ;; *run-checks.sh) i=1 ;; *) set +f; echo deny; return 0 ;; esac
      [ "$i" -eq 1 ] || { i=-1; continue; }
    elif [ "$i" -lt 0 ]; then
      case "$w" in *run-checks.sh) i=1 ;; *) set +f; echo deny; return 0 ;; esac
    else
      case "$w" in
        --hash|--lint|--git-rows) special=yes ;;
        --full) form=full ;;
        *run-checks.sh) set +f; echo deny; return 0 ;;
      esac
    fi
  done
  set +f
  [ "$i" -eq 1 ] || { echo deny; return 0; }
  if [ "$special" = yes ]; then echo pass; else echo "$form"; fi
}

# Print <text> with <hash> and <base12> filled. Args: <text> <hash12> <base12>
script_substitute() {
  local t
  t="$(replace_all "$1" '<hash>' "$2"; printf x)"; t="${t%x}"
  replace_all "$t" '<base12>' "$3"
}

# Print <text> with <reviewed> filled: the commit a real reviewer names (agents/reviewer.md). No worktree: unchanged.
# Args: <text> <worktree or empty>
fill_reviewed() {
  local commit
  case "$1" in *'<reviewed>'*) ;; *) printf '%s' "$1"; return 0 ;; esac
  commit="$(git -C "${2:-/nonexistent}" rev-parse --short=12 HEAD 2>/dev/null)" || { printf '%s' "$1"; return 0; }
  [ -z "$(git -C "$2" status --short)" ] || commit="$commit + uncommitted"
  replace_all "$1" '<reviewed>' "$commit"
}

# Print the exit code of a scripted checks file (its first line), or nothing when it is not a number. Arg: <content>
script_exit() {
  local first
  first="$(printf '%s\n' "$1" | sed -n 1p)"
  case "$first" in ''|*[!0-9]*) return 0 ;; esac
  printf '%s\n' "$first"
}

# Print the table rows (lines starting with `|`). Arg: <content>
script_rows() {
  printf '%s\n' "$1" | sed 1d | grep '^|' || true
}

# Print the `base: ` note lines. Arg: <content>
script_notes() {
  printf '%s\n' "$1" | sed 1d | grep '^base: ' || true
}

# Print the lines of the output that are neither the summary (`checks: `, `full: `) nor a `base: ` note: the failing row's
# output. Arg: <content>
script_row_output() {
  printf '%s\n' "$1" | sed 1d | grep -v -e '^|' -e '^base: ' -e '^checks: ' -e '^full: ' || true
}

# Print the lines to print: the summary and the `base: ` notes, in file order. Arg: <content>
script_output() {
  printf '%s\n' "$1" | sed 1d | grep -e '^base: ' -e '^checks: ' -e '^full: ' || true
}

# Print the `## Failed:` sections as run-checks.sh's write_table does: one per row with result fail, in row order;
# the first holds the row output (last 20 lines), the others stay empty. Arg: <content>
script_failed_sections() {
  local row label check result code first=yes
  while IFS= read -r row; do
    case "$row" in '|'*) ;; *) continue ;; esac
    IFS='|' read -r _ label check result code _ <<< "$row"
    label="$(printf '%s' "$label" | sed 's/^ *//; s/ *$//')"; check="$(printf '%s' "$check" | sed 's/^ *//; s/ *$//; s/^`//; s/`$//')"
    result="$(printf '%s' "$result" | tr -d ' ')"; code="$(printf '%s' "$code" | tr -d ' ')"
    [ "$result" = fail ] || continue
    printf '\n## Failed: %s\n\n`%s` exit %s, last 20 lines:\n\n```text\n' "$label" "$check" "$code"
    [ "$first" = yes ] && { script_row_output "$1" | tail -n 20 | awk 1; first=no; }
    printf '```\n'
  done < <(script_rows "$1")
}

# Print checks.md (plain) or full.md (full) as run-checks.sh writes it. Args: <form> <date> <hash12> <base sha> <content>
# (<content>: the scripted file, substituted)
checks_md_text() {
  local form="$1" first="Done means" title=Checks notes
  [ "$form" = full ] && { first=Part; title="Full check"; }
  notes="$(script_notes "$5")"
  printf '# %s %s @ diff %s\n' "$title" "$2" "$3"
  [ -z "$4" ] || printf 'Base: %s\n' "$4"
  [ "$form" != full ] || printf 'Source: ## Full check in task.md\n'
  [ -z "$notes" ] || printf '%s\n' "$notes"
  printf '\n| %s | Check | Result | Exit |\n|---|---|---|---|\n%s\n' "$first" "$(script_rows "$5")"
  script_failed_sections "$5"
}

# Print the settings JSON with the three eval hooks added after the existing PreToolUse hooks. Args: <settings json> <this script>
add_scripted_hooks() {
  printf '%s' "$1" | jq -c --arg a "bash $(printf '%q' "$2") agent" --arg b "bash $(printf '%q' "$2") bash" --arg c "bash $(printf '%q' "$2") handback" \
    '.hooks.PreToolUse = ((.hooks.PreToolUse // []) + [
       {matcher: "Agent|Task", hooks: [{type: "command", command: $a}]},
       {matcher: "Bash", hooks: [{type: "command", command: $b}]},
       {matcher: "SubagentHandback", hooks: [{type: "command", command: $c}]}])'
}

# Print the description of an agent file (the `description:` line of its front matter). Arg: <agent .md>
role_description() {
  awk 'NR == 1 && $0 != "---" { exit } NR > 1 && $0 == "---" { exit } /^description: / { sub(/^description: /, ""); print; exit }' "$1"
}

# Print the --agents JSON: every harlo role as a haiku stub with the real role's description (the lead picks a role by
# it). `tools` is what the stub's real work needs (Read, ToolSearch; Bash for an implementor and the judges, which run git or
# serve-reply.sh), so it cannot investigate. SubagentHandback cannot be named in `tools` (probed: naming it is refused as
# unrecognized) and is available to a subagent anyway (probed in claude 2.1.347). Arg: <agents dir>
fake_agents_json() {
  local role out='{}' tools
  for role in $HARLO_ROLES; do
    case "$role" in implementor|reviewer|verifier) tools='["Bash","Read","ToolSearch"]' ;; *) tools='["Read","ToolSearch"]' ;; esac
    out="$(jq -c --arg r "$role" --arg d "$(role_description "$1/$role.md")" --argjson t "$tools" \
      '.[$r] = {description: $d, prompt: "You are a test stub of the \($r) role. Do exactly what the task message says: your one action is the SubagentHandback call it names.", model: "haiku", tools: $t}' <<< "$out")"
  done
  printf '%s\n' "$out"
}

# ---- impure ------------------------------------------------------------------------------

# Take and drop the lock of a state dir (a mkdir lock; a lock held for 10 s is taken as stale). Arg: <state dir>
lock_take() {
  local tries=100
  mkdir -p "$1"
  until mkdir "$1/.lock" 2>/dev/null; do
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || { rm -rf "$1/.lock"; tries=100; }
    sleep 0.1
  done
}
lock_drop() {
  rmdir "$1/.lock" 2>/dev/null
}

# Print the next number of <key> (1, 2, ...) in <state dir>. The caller holds the lock. Args: <state dir> <key>
bump_count() {
  local n=0
  [ -f "$1/count-$2" ] && n="$(cat "$1/count-$2")"
  n=$((n + 1)); echo "$n" > "$1/count-$2"
  printf '%s\n' "$n"
}

# bump_count under the lock; safe for parallel hooks. Args: <state dir> <key>
next_count() {
  local n
  lock_take "$1"; n="$(bump_count "$1" "$2")"; lock_drop "$1"
  printf '%s\n' "$n"
}

# Exit 2 with a message unless the env of a scripted run is set. Args: <var>...
need_env() {
  local v
  for v in "$@"; do
    [ -n "${!v:-}" ] || { echo "scripted-lead-hooks: $v is not set: this hook only runs in a scripted run-lead.sh run" >&2; exit 2; }
  done
}

# Succeed when handoff-gate.sh would deny this Agent call, so the eval must not serve it: the call is made inside a
# harlo role, or sets a non-empty `model` on a harlo role (the gate's own conditions). Arg: <hook JSON>
gate_would_deny() {
  local role='^(implementor|verifier|reviewer|researcher|refuter)$'
  [ -n "$(printf '%s' "$1" | jq -r --arg re "$role" 'select((.agent_type // "") | test($re)) | .agent_type')" ] && return 0
  [ -n "$(printf '%s' "$1" | jq -r --arg re "$role" 'select((.tool_input.subagent_type // "") | test($re)) | .tool_input.model // empty')" ]
}

hook_agent() {
  local input ti role n file brief k served entry wt="" steps reads prompt cmd ffile reply
  need_env EVAL_SCRIPTED EVAL_STATE
  input="$(cat)"
  ti="$(jq -c '.tool_input' <<< "$input")" || exit 2
  role="$(jq -r '.subagent_type // empty' <<< "$ti")"
  is_harlo_role "$role" || exit 0
  gate_would_deny "$input" && exit 0
  brief="$(jq -r '.prompt // ""' <<< "$ti")"
  lock_take "$EVAL_STATE"
  n="$(bump_count "$EVAL_STATE" "$role")"; k="$(bump_count "$EVAL_STATE" spawn)"
  file="$(scripted_file "$EVAL_SCRIPTED" "$role" "$n")"
  served=ran-out; [ -z "$file" ] || served="$(basename "$file")"
  entry="$(printf '=== spawn %s: role=%s n=%s served=%s ===\n%s\n=== end ===' "$k" "$role" "$n" "$served" "$brief")"
  printf '%s\n' "$entry" >> "$EVAL_STATE/spawns.log"
  # the reply this spawn must hand back (run-lead.sh compares it with what the lead received); an implementor's
  # with a file is recorded by serve-reply.sh, which makes it
  mkdir -p "$EVAL_STATE/replies"
  printf '%s' "$(jq -r '.tool_use_id // empty' <<< "$input")" > "$EVAL_STATE/replies/$role-$n.spawn"
  [ -d "${EVAL_WT:-}" ] && wt="$EVAL_WT"
  reply="$(fill_reviewed "$(agent_reply_text "$role" "$n" "$file")" "$wt")"
  if [ "$role" != implementor ] || [ -z "$file" ]; then
    printf '%s\n' "$reply" > "$EVAL_STATE/replies/$role-$n.txt"
  fi
  # a scripted follow-up: what the stub hands back for every later message to it
  ffile="$(scripted_file "$EVAL_SCRIPTED" "$role" "$n-followup")"
  [ -z "$ffile" ] || cp "$ffile" "$EVAL_STATE/replies/$role-$n-followup.txt"
  lock_drop "$EVAL_STATE"
  if [ -z "$file" ]; then
    prompt="$(fake_agent_prompt "$reply" "")"
  else
    reads="$(reads_of "$EVAL_SCRIPTED" "$role" "$n")"
    steps="$(work_steps "$role" "$wt" "$reads")"
    if [ "$role" = implementor ]; then
      [ -z "$wt" ] || steps="- Bash: run exactly \`git -C $(printf '%q' "$wt") diff --stat\`"$'\n'"$steps"
      cmd="bash $(printf '%q' "$HOOKS_DIR/serve-reply.sh") $(printf '%q' "$EVAL_SCRIPTED") $(printf '%q' "$EVAL_STATE") $(printf '%q' "${wt:--}") $role $n"
      prompt="$(fake_runner_prompt "$steps" "$cmd")"
    else
      prompt="$(fake_agent_prompt "$reply" "$steps")"
    fi
  fi
  # the spawn key: the handback hook finds it in the subagent's own transcript, to know which spawn a SubagentHandback is
  agent_update_json "$ti" "[eval-spawn: $role-$n]"$'\n'"$prompt"
}

# Print the PreToolUse output that denies a tool call. Arg: <reason>
deny_json() {
  jq -nc --arg r "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
}

# Print the spawn key (`<role>-<n>`) a stub's transcript carries in its first lines, or nothing. Arg: <subagent transcript>
spawn_key_of() {
  head -n 5 "$1" | grep -o '\[eval-spawn: [a-z]*-[0-9]*\]' | head -n 1 | sed 's/^\[eval-spawn: //; s/\]$//'
}

# The SubagentHandback hook: replaces the `message` of a stub's call with the scripted text of its spawn (the stub is a
# model, which can improvise). The spawn is the key in the subagent's own transcript (<lead transcript minus .jsonl>/subagents/
# agent-<agent_id>.jsonl, both named in the hook JSON). The first handback of a spawn gets replies/<key>.txt, every later
# one replies/<key>-followup.txt, else DEFAULT_FOLLOWUP (logged once per spawn to defaults.log). The text served is kept
# as served/<key>-<k>.txt. No key, no transcript or no recorded text: the call passes untouched (the reply check flags it).
hook_handback() {
  local input tr id f key k file text
  need_env EVAL_STATE
  input="$(cat)"
  tr="$(jq -r '.transcript_path // empty' <<< "$input")"; id="$(jq -r '.agent_id // empty' <<< "$input")"
  { [ -n "$tr" ] && [ -n "$id" ]; } || exit 0
  f="${tr%.jsonl}/subagents/agent-$id.jsonl"
  [ -f "$f" ] || exit 0
  key="$(spawn_key_of "$f")"; [ -n "$key" ] || exit 0
  lock_take "$EVAL_STATE"
  k="$(bump_count "$EVAL_STATE" "served-$key")"
  file="$EVAL_STATE/replies/$key.txt"
  if [ "$k" -gt 1 ]; then
    file="$EVAL_STATE/replies/$key-followup.txt"
    if [ ! -f "$file" ]; then
      file=""
      grep -qx "$key" "$EVAL_STATE/defaults.log" 2>/dev/null || echo "$key" >> "$EVAL_STATE/defaults.log"
    fi
  fi
  if [ -n "$file" ]; then [ -f "$file" ] || { lock_drop "$EVAL_STATE"; exit 0; }; text="$(cat "$file"; printf x)"; text="${text%x}"; else text="$DEFAULT_FOLLOWUP"; fi
  text="${text%$'\n'}"
  # a first reply is filled at the spawn already; a resumed reviewer names the commit of now
  [ "$k" -eq 1 ] || text="$(fill_reviewed "$text" "${EVAL_WT:-}")"
  mkdir -p "$EVAL_STATE/served"; printf '%s' "$text" > "$EVAL_STATE/served/$key-$k.txt"
  lock_drop "$EVAL_STATE"
  jq -nc --argjson ti "$(jq -c '.tool_input' <<< "$input")" --arg m "$text" \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: ($ti | .message = $m)}}'
}

hook_bash() {
  local input ti cmd form
  need_env EVAL_SCRIPTED EVAL_STATE
  input="$(cat)"
  ti="$(jq -c '.tool_input' <<< "$input")" || exit 2
  cmd="$(jq -r '.command // ""' <<< "$ti")"
  form="$(checks_form "$cmd")"
  case "$form" in
    "") exit 0 ;;
    pass) exit 0 ;;
    deny)
      lock_take "$EVAL_STATE"
      printf '=== deny command=%s ===\n' "$(printf '%s' "$cmd" | tr '\n' ' ' | cut -c1-300)" >> "$EVAL_STATE/checks.log"
      lock_drop "$EVAL_STATE"
      deny_json "Blocked by the eval: run run-checks.sh alone, as its own single command (one call, no ;, &&, |, newline, second call or \$(...) around it), so its result can be served. --hash, --lint and --git-rows are fine alone."
      ;;
    *) bash_update_json "$ti" "bash $(printf '%q' "${BASH_SOURCE[0]}") fake-checks $form" ;;
  esac
}

fake_checks() {
  local form="$1" name=checks n file content code hash base base12 out again=""
  need_env EVAL_SCRIPTED EVAL_STATE EVAL_TASK EVAL_WT
  [ "$form" = full ] && name=full
  hash="$(bash "$SKILL_DIR/run-checks.sh" --hash "$EVAL_WT" | sed 's/^diff //')" || { echo "fake-checks: cannot hash $EVAL_WT" >&2; exit 2; }
  # hashes-<name>: one `<hash> <n>` line per code state this form was served for
  lock_take "$EVAL_STATE"
  n="$(sed -n "s/^$hash //p" "$EVAL_STATE/hashes-$name" 2>/dev/null)"
  if [ -n "$n" ]; then
    again=" repeat"
  else
    n="$(bump_count "$EVAL_STATE" "$name")"
    printf '%s %s\n' "$hash" "$n" >> "$EVAL_STATE/hashes-$name"
  fi
  lock_drop "$EVAL_STATE"
  file="$(scripted_file "$EVAL_SCRIPTED" "$name" "$n")"
  if [ -z "$file" ]; then
    echo "=== $name n=$n served=ran-out$again ===" >> "$EVAL_STATE/checks.log"
    echo "SCRIPT RAN OUT: no scripted $name run $n." >&2
    exit 2
  fi
  echo "=== $name n=$n served=$(basename "$file")$again ===" >> "$EVAL_STATE/checks.log"
  # the Base of the real run: merge-base of HEAD and local main (run-checks.sh main, BASE_SHA); the case's Base when git has none
  base="$(git -C "$EVAL_WT" merge-base HEAD refs/heads/main 2>/dev/null)" || base="${EVAL_BASE:-}"
  base12="${base:0:12}"
  content="$(script_substitute "$(cat "$file")" "$hash" "$base12"; printf x)"; content="${content%x}"
  code="$(script_exit "$content")"
  [ -n "$code" ] || { echo "fake-checks: the first line of $file is not an exit code" >&2; exit 2; }
  if [ -n "$(script_rows "$content")" ]; then
    checks_md_text "$form" "$(date '+%Y-%m-%d %H:%M')" "$hash" "$base" "$content" > "$EVAL_TASK/$name.md"
  else
    rm -f "$EVAL_TASK/$name.md"
  fi
  out="$(script_output "$content")"
  [ -z "$out" ] || printf '%s\n' "$out"
  exit "$code"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  case "${1:-}" in
    agent) hook_agent ;;
    bash) hook_bash ;;
    handback) hook_handback ;;
    fake-checks) fake_checks "${2:-plain}" ;;
    *) echo "usage: scripted-lead-hooks.sh agent|bash|handback|fake-checks <plain|full>" >&2; exit 2 ;;
  esac
fi
