#!/bin/bash
#
# handoff-gate.sh — cap and no-progress gate on a lead's handoff launch.
# Design: docs/delegation/long-running.md (Iteration cap, no progress).
#
# Two ways to run it; both exit 2 with the block reason on stderr when the
# launch must not happen, else exit 0:
#   hook mode (no args): a PreToolUse hook on the lead's Bash and Agent/Task
#     calls (its role subagents' too); stdin is the hook JSON. The cap gate acts
#     only on a command with `hc run` and `--label role=lead` (the successor
#     launch): task id from `--label task=<id>`, task.md under DELEGATIONS_DIR,
#     successor number m from `--name t-<id>-<m>` (0 without a suffix). The
#     denies below (git stash, bare hc send, role spawns and role models) act on
#     any call. Anything else exits 0 silently.
#   direct mode: handoff-gate.sh <task.md> [successor name]
# Fails open (exit 0, note on stderr) when task.md or the task label is missing:
# a broken gate must not strand a lead.
# Quote check (hook mode only, after cap and no progress): the hook input's
# `transcript_path` (the lead's conversation, JSONL) must hold the task's
# `## Done when` text and every `## Done means` table row in assistant text
# (whitespace-normalized, a row as its full markdown line); else exit 2 naming
# what to quote. Fails CLOSED when transcript_path is missing or unreadable:
# the check is the point of the gate, and skipping it would let the quote be
# skipped by a lead whose hook input is broken. Direct mode skips it (no
# transcript). A task.md with no Done when and no rows has nothing to quote.
# Agent/Task tool (hook mode): also denies any spawn made inside a harlo role
# (hook input `agent_type` is a role: roles never spawn subagents), a per-call
# `model` on a harlo role. Bash tool (hook mode, lead and roles alike): denies
# any `git stash` (refs/stash is shared across worktrees; see block_git_stash)
# and, in the leads session, a bare `hc send` (see block_bare_send).
#
# Also the one home of the task.md parsers; delegation-watch.sh sources it.
# Sourcing this file only defines the functions; main runs only when executed,
# so test-handoff-gate.sh can drive gate_reason with fixture values.

set -u

DEFAULT_CAP="${DEFAULT_CAP:-8}"                    # cap when task.md has no Iteration: n/cap

# ---- pure parsers (stdin = task.md) -------------------------------------------

# Print the text after `Status: ` on the first line that starts with it.
status_line() {
  awk '/^Status:/ { sub(/^Status: */, ""); print; exit }'
}

# Print the phase word of a status line: its first word, without the `|`.
# Args: <status line>
status_word() {
  local line="$1"
  printf '%s\n' "${line%%[ |]*}"
}

# Print the value of one `<name>: <value>` field from the `Type:` header line
# only (the Restart section and Status `Now:` text mention lead names too).
# Args: <field name>, e.g. Lead, Ping, Iteration. Prints nothing if absent.
header_field() {
  awk -v k="$1" '
    /^Type:/ {
      n = split($0, part, / *\| */)
      for (i = 1; i <= n; i++)
        if (index(part[i], k ": ") == 1) { print substr(part[i], length(k) + 3); break }
      exit
    }'
}

# Print one row per task.md given, fields separated by \x1f (not tab: `read`
# collapses empty tab fields): id (the task folder's name), title, Type, Lead,
# phase word, Updated, Now, first open question, its rec. One awk for any number
# of tasks. Each field follows the single-task parser of the same name
# (title_of, status_value and open_field in board.sh; status_line, status_word
# and header_field above); a missing value is an empty field.
# A done or landed task whose Updated is a strict `YYYY-MM-DD HH:MM` stamp at or
# before <cutoff> (same format, compared as text) prints no row, except a done
# build still waiting to land (type not research, Now not `stopped*` and not
# `*never launched*`); every other stamp,
# loose or malformed, is kept for the caller to judge. Paths that are not files
# (an unmatched glob) are skipped; no files, no rows.
# Args: <cutoff YYYY-MM-DD HH:MM> <task.md>...
task_rows() {
  local cutoff="$1" f files=()
  shift
  for f in "$@"; do
    [ -r "$f" ] || continue
    case "$f" in /*|./*) ;; *) f="./$f" ;; esac     # awk would read `a=b/...` as an assignment
    files+=("$f")
  done
  [ "${#files[@]}" -gt 0 ] || return 0
  awk -v cutoff="$cutoff" '
    function value(line, k,   n, part, i) {         # status_value / header_field
      n = split(line, part, / *\| */)
      for (i = 1; i <= n; i++)
        if (index(part[i], k ": ") == 1) return substr(part[i], length(k) + 3)
      return ""
    }
    function trim(s) { gsub(/^ +| +$/, "", s); return s }
    BEGIN { OFS = sprintf("%c", 31) }
    FNR == 1 { cur = FILENAME; sec = 0; typed = 0; statused = 0; qd = 0; rd = 0 }
    FNR == 1 { t = $0; sub(/^# *[^ ]* */, "", t); title[cur] = t }
    !typed && /^Type:/ { typed = 1; type[cur] = value($0, "Type"); lead[cur] = value($0, "Lead") }
    !statused && /^Status:/ { statused = 1; s = $0; sub(/^Status: */, "", s); status[cur] = s }
    /^## / { sec = ($0 ~ /^## Open questions/); next }
    sec && !qd && (i = index($0, "Q:")) {
      qd = 1; s = substr($0, i + 2); j = index(s, "rec:"); if (j) s = substr(s, 1, j - 1)
      q[cur] = trim(s)
    }
    sec && !rd && (i = index($0, "rec:")) { rd = 1; rec[cur] = trim(substr($0, i + 4)) }
    END {
      for (a = 1; a < ARGC; a++) {
        f = ARGV[a]; id = f; sub(/\/+task\.md$/, "", id); sub(/.*\//, "", id)
        s = status[f]; phase = s
        if (match(s, /[ |]/)) phase = substr(s, 1, RSTART - 1)
        upd = value(s, "Updated")
        now = value(s, "Now")
        waits = (phase == "done" && type[f] != "research" && now !~ /^stopped/ && now !~ /never launched/)
        if ((phase == "done" || phase == "landed") && !waits && upd ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]$/ && (upd "") <= (cutoff "")) continue
        print id, title[f], type[f], lead[f], phase, upd, now, q[f], rec[f]
      }
    }' "${files[@]}"
}

# Print the highest [cN] among the findings in <task dir>/findings.md (a line
# starting with [cN], after an optional "- " bullet, outside the `## Findings not
# used (why)` section); 0 when none or findings.md is missing. This is the
# research Findings count of a `## Handoffs` row.
# Args: <task dir>
findings_count() {
  local f="$1/findings.md"
  [ -f "$f" ] || { echo 0; return; }
  awk '
    /^## / { off = ($0 ~ /^## Findings not used/); next }
    !off && match($0, /^[ \t]*(-[ \t]+)?\[c[0-9]+/) {
      s = substr($0, RSTART, RLENGTH); sub(/.*c/, "", s)
      if (s + 0 > max) max = s + 0
    }
    END { print max + 0 }' "$f"
}

# Print yes when the last 2 data rows of `## Handoffs` after the last
# `continued (user)` row are equal in findings count, report hash and meeting
# hash (2 handoffs that changed nothing), else no. Arg (optional): the findings
# count from findings_count; when non-empty it replaces the last row's findings
# column, so the count comes from findings.md, not from what the lead typed; the
# previous row's typed value is then read as a number too (non-numeric = 0).
# A `continued (user)` row is his "continue" answer to a no-progress ping: it resets the count.
# Columns: | n | time | phase | findings | report hash | meeting hash |
handoffs_noprog() {
  awk -v count="${1:-}" '
    /^## / { in_table = ($0 ~ /^## Handoffs/); next }
    in_table && /^\|/ {
      if ($0 ~ /^\|[-| :]*$/) next                 # |---|---| separator
      if ($0 ~ /continued \(user\)/) { prev = ""; cur = ""; rows = 0; next }
      split($0, col, / *\| */)
      if (col[2] == "n") next                       # header row
      prevf = curf; prevrest = rest; prev = cur
      curf = col[5]; rest = col[6] "|" col[7]; cur = curf "|" rest; rows++
    }
    END {
      # like with like: the count replaces the last row, and the previous row is
      # read the same way (a typed value that is not a number, such as -, is 0)
      if (count != "" && rows) {
        cur = count "|" rest
        prev = (prevf ~ /^[0-9]+$/ ? prevf + 0 : 0) "|" prevrest
      }
      print ((rows >= 2 && prev == cur) ? "yes" : "no")
    }'
}

# HARLO_LEADS_SESSION lives in hc-session.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1

# ---- gate (pure) -----------------------------------------------------------------

# Print the successor number m of a lead name t-<id>-<m>; 0 for t-<id> (the
# first lead), no name or anything else. Strips the exact t-<id> prefix: ids
# can end in a digit (r-1204-roles-2), so trailing digits alone would mislead.
# Args: <task id> <lead name or "">
successor_number() {
  local id="$1" name="$2" m
  m="${name#t-"$id"-}"
  case "$m" in ''|*[!0-9]*) echo 0 ;; *) echo "$m" ;; esac
}

# Print the block reason for launching successor m, or nothing to allow it.
# Stdin: task.md. Args: <successor number m> [<findings count from findings_count>].
#   cap: m > cap (cap from `Iteration: n/cap` in the Type: header, missing or
#   invalid => DEFAULT_CAP). Handoff step 3 bumps Iteration before the launch,
#   so m, not n, is the number to check: m > cap is "launching lead's n >= cap".
#   no progress: handoffs_noprog says yes. Cap is checked first.
gate_reason() {
  local m="$1" count="${2:-}" task iter cap cause=""
  task="$(cat)"
  iter="$(printf '%s\n' "$task" | header_field Iteration)"
  # only a research task's findings column is a [cN] count; a build's is its Verdict: count, typed
  [ "$(printf '%s\n' "$task" | header_field Type)" = research ] || count=""
  cap="$DEFAULT_CAP"
  case "$iter" in */*) cap="${iter#*/}" ;; esac
  case "$cap" in ''|*[!0-9]*) cap="$DEFAULT_CAP" ;; esac
  case "$m" in ''|*[!0-9]*) m=0 ;; esac
  if [ "$m" -gt "$cap" ]; then
    cause="cap: Iteration would go past the cap ($m/$cap)"
  elif [ "$(printf '%s\n' "$task" | handoffs_noprog "$count")" = yes ]; then
    cause="no progress: the last 2 handoffs changed nothing"
  fi
  [ -n "$cause" ] || return 0
  printf 'handoff blocked by handoff-gate.sh (%s): do not hand off. Set Iteration:, Lead: and the ## Restart line back to your own values; send a need-you ping that says what is stuck, with Q: continue or stop?; set Status: paused; end your turn.\n' "$cause"
}

# ---- quote check (pure) ------------------------------------------------------------

# Collapse every run of whitespace to one space and trim the ends.
normalize_ws() {
  tr -s '[:space:]' ' ' | sed 's/^ //; s/ $//'
}

# Print what the lead must quote, one item per line, whitespace-normalized,
# `<kind><TAB><text>`: kind D = the `## Done when` text (its lines joined), kind
# R = each data row of the `## Done means` table (header and separator skipped).
# Stdin: task.md.
required_quotes() {
  awk '
    function norm(s) { gsub(/[ \t]+/, " ", s); sub(/^ /, "", s); sub(/ $/, "", s); return s }
    /^## / { sec = ($0 ~ /^## Done when/) ? "dw" : (($0 ~ /^## Done means/) ? "dm" : ""); hdr = 0; next }
    sec == "dw" && NF { dw = dw " " $0 }
    sec == "dm" && /^[ \t]*\|/ {
      row = norm($0)
      if (row ~ /^\|[-| :]*$/) next                # |---|---| separator
      if (!hdr) { hdr = 1; next }                   # header row
      rows[++n] = row
    }
    END {
      dw = norm(dw)
      if (dw != "") print "D\t" dw
      for (i = 1; i <= n; i++) print "R\t" rows[i]
    }'
}

# Print the text of the assistant messages of a transcript (JSONL), whitespace-
# normalized. User and tool-result messages are not assistant text. A line that
# is not JSON is skipped. Args: <transcript path>
assistant_text() {
  jq -R -r 'fromjson? | select(.type == "assistant") | (.message.content // "") | if type == "string" then . else (map(select(.type == "text") | .text) | join("\n")) end' "$1" | normalize_ws
}

# Print the block reason when the lead has not quoted the task's Done when and
# every Done means row in assistant text, or nothing to allow. Stdin: task.md.
# Args: <transcript path, "" when the hook input had none>.
quote_reason() {
  local transcript="$1" required text kind item missing=""
  required="$(required_quotes)"
  [ -n "$required" ] || return 0
  if [ -z "$transcript" ]; then
    printf 'handoff blocked by handoff-gate.sh (quote check): the hook input has no transcript_path, so the quote of Done when and the Done means rows cannot be checked. Quote the task.md `## Done when` text and every `## Done means` row verbatim in your own message, then run the launch again.\n'
    return 0
  fi
  if [ ! -r "$transcript" ] || ! text="$(assistant_text "$transcript")"; then
    printf 'handoff blocked by handoff-gate.sh (quote check): cannot read the transcript %s, so the quote of Done when and the Done means rows cannot be checked. Quote the task.md `## Done when` text and every `## Done means` row verbatim in your own message, then run the launch again.\n' "$transcript"
    return 0
  fi
  while IFS=$'\t' read -r kind item; do
    case "$text" in *"$item"*) continue ;; esac
    if [ "$kind" = D ]; then missing="$missing
Done when: $item"; else missing="$missing
$item"; fi
  done <<< "$required"
  [ -n "$missing" ] || return 0
  printf 'handoff blocked by handoff-gate.sh (quote check): before the handoff, quote the task.md `## Done when` text and every `## Done means` row verbatim (each row as its full table line) in your own message, then run the launch again. Not quoted yet:%s\n' "$missing"
}

# ---- impure: decide for one task.md, exit like a PreToolUse hook ---------------
# Args: <task.md> <task id> <successor name or ""> [<transcript path or "">].
# The fourth argument (even empty) turns the quote check on; hook mode passes it.
# Exits 2 with the reason on stderr when blocked, else 0. Missing task.md: note
# on stderr, exit 0.
decide() {
  local file="$1" id="$2" name="$3" reason
  if [ ! -f "$file" ]; then
    echo "handoff-gate: no task.md at $file, launch allowed" >&2
    exit 0
  fi
  local count=""
  # the research Findings count comes from findings.md (when the task has one), not from the typed row
  if [ -f "$(dirname "$file")/findings.md" ]; then count="$(findings_count "$(dirname "$file")")"; fi
  reason="$(gate_reason "$(successor_number "$id" "$name")" "$count" < "$file")"
  if [ -z "$reason" ] && [ "$#" -ge 4 ]; then reason="$(quote_reason "$4" < "$file")"; fi
  [ -n "$reason" ] || exit 0
  printf '%s\n' "$reason" >&2
  exit 2
}

# A lead must not call `hc send` itself: it would hit the default session and
# not the user's ping or the leads session. Applies only in the leads session
# (hc sets HC_SESSION in every terminal): a legacy lead in the default session
# is not blocked. Exits 2 when <cmd> has `hc send`
# as a word (not `hc_leads send`). Allowed: the whole command is one ping.sh call
# with the text as one quoted argument (double-quoted: no `$` or backtick, so no
# substitution can hide a send); a ping text may quote a reply line with `hc send`.
# Also allowed: a need-you text's reply line, `reply: [HC_SESSION=x ]hc send`, in
# any command (a python or cat heredoc that writes the text). `reply:` must start
# the line or follow a blank (not `x=reply:` or a quote), and only that span is
# stripped, on one line (newlines are kept until after the strip), so a real send
# on the same line, on the next line, or inside `$(...)` after `reply:` still blocks.
# Args: <command, newlines kept>
block_bare_send() {
  [ "${HC_SESSION:-}" = "$HARLO_LEADS_SESSION" ] || return 0
  local ping_call='^[[:space:]]*(bash[[:space:]]+)?[^[:space:]]*ping\.sh[[:space:]]+[^[:space:]]+[[:space:]]+('"'"'[^'"'"']*'"'"'|"[^"$`]*")[[:space:]]*$'
  local one_line
  one_line="$(printf '%s' "$1" | sed 's/\\$//' | tr '\n' ' ')"
  [[ "$one_line" =~ $ping_call ]] && return 0
  printf '%s\n' "$1" | sed -E 's/(^|[[:blank:]])reply:[[:blank:]]*(HC_SESSION=[^[:space:]]+[[:blank:]]+)?hc[[:blank:]]+send/\1/g' | sed 's/\\$//' | tr '\n' ' ' | grep -qE '(^|[^A-Za-z0-9_./-])hc +send\b' || return 0
  echo 'hc send blocked by handoff-gate.sh: to ping the user run `bash ~/.claude/skills/delegate/ping.sh <task-id> "<text>"`; for a lead-to-lead send (re-arm, stop-forward) run `. ~/.claude/skills/delegate/hc-session.sh && hc_leads send <lead> "<text>"`.' >&2
  exit 2
}

# No `git stash` in a lead or its roles: refs/stash is shared by all worktrees
# of a repo, so a pop in a task worktree can apply the user's own stash. Every
# session (the hook runs only under lead-settings.json). First the command text
# is cleaned: heredoc bodies are dropped; quote marks go and, inside quotes, the
# separators below and `<` become blanks (so a commit message or grep pattern
# naming `git stash` passes), except a `$(...)` or backtick inside double quotes,
# which runs and is kept; a backslash and the char after it become blanks. Then
# it is split on newline ; & | ( ) ` and `$(`, and a segment is a stash when,
# after leading VAR=x and wrappers (if then do else elif while until ! { sudo
# rtk proxy env command exec time nohup timeout xargs, with their -x options;
# timeout also its duration), the word is git (any path) and, past git's global
# options (-C -c --git-dir --work-tree --namespace --exec-path --config-env take
# a value), the subcommand is stash. Exits 2 on a stash.
# Args: <command, newlines kept>
GIT_STASH_AWK='
function emit(x) { out = out x; line = line x }
function blank(c) { emit(c ~ /[;&|()`<$\n]/ ? " " : c) }
function heredoc_word(   s) {
  if (!match(line, /(^|[^<])<<-?[[:space:]]*[A-Za-z_][A-Za-z0-9_]*/)) return ""
  s = substr(line, RSTART, RLENGTH); sub(/^.*<<-?[[:space:]]*/, "", s); return s
}
function wrapper(w) { return w ~ /^(if|then|do|else|elif|while|until|!|\{|sudo|rtk|proxy|env|command|exec|time|nohup|timeout|xargs)$/ }
function is_stash(s,   w, k, m, prev) {
  m = split(s, w, /[[:space:]]+/); k = 1
  while (k <= m) {
    if (w[k] == "" || w[k] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { k++; continue }
    if (!wrapper(w[k])) break
    prev = w[k]; k++
    for (; k <= m && w[k] ~ /^-/; k++) if (w[k] ~ /^-[ugpCDUskILPnsdEaS]$/) k++
    if (prev == "timeout") k++
  }
  if (k > m || w[k] !~ /^([^[:space:]]*\/)?git$/) return 0
  for (k++; k <= m && w[k] ~ /^-/; k++)
    if (w[k] ~ /^(-C|-c|--git-dir|--work-tree|--namespace|--exec-path|--config-env)$/) k++
  return w[k] == "stash"
}
{ text = text $0 "\n" }
END {
  n = length(text); i = 1; st = 0   # st: 0 plain, 1 single, 2 double, 3 $( in double, 4 backtick in double
  while (i <= n) {
    c = substr(text, i, 1); two = substr(text, i, 2)
    if (st == 0) {
      if (c == "\\") { emit("  "); i += 2; continue }
      if (c == "\047") st = 1
      else if (c == "\"") st = 2
      else if (c == "\n") {
        emit("\n"); d = heredoc_word(); line = ""
        if (d != "") while (i < n) {
          j = index(substr(text, i + 1), "\n"); if (j == 0) { i = n; break }
          l = substr(text, i + 1, j - 1); i += j
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", l); if (l == d) break
        }
      }
      else emit(c)
    } else if (st == 1) {
      if (c == "\047") st = 0; else blank(c)
    } else if (st == 2) {
      if (c == "\\") { emit("  "); i += 2; continue }
      if (c == "\"") st = 0
      else if (two == "$(") { emit("\n"); st = 3; depth = 1; i += 2; continue }
      else if (c == "`") { emit("\n"); st = 4 }
      else blank(c)
    } else if (st == 3) {
      if (c == "(") depth++
      if (c == ")" && --depth == 0) { emit("\n"); st = 2 } else emit(c)
    } else {
      if (c == "`") { emit("\n"); st = 2 } else emit(c)
    }
    i++
  }
  gsub(/\$\(|[;&|()`]/, "\n", out); k = split(out, segs, "\n")
  for (i = 1; i <= k; i++) if (is_stash(segs[i])) exit 0
  exit 1
}'
block_git_stash() {
  printf '%s\n' "$1" | awk "$GIT_STASH_AWK" || return 0
  echo 'git stash blocked by handoff-gate.sh: refs/stash is shared by all worktrees of the repo, so a stash pop or apply here can apply the user'"'"'s own stash. To park changes, commit them on the task branch, or save a patch with `git diff > file` (re-apply with `git apply file`).' >&2
  exit 2
}

# Harlo roles never spawn subagents. The hook input's `agent_type` is the
# subagent's type when the call is made inside one (Claude Code hooks docs), so
# a role name there means a role is spawning. The lead's own calls (agent_type
# lead, or absent) pass. Exits 2 on one of the 5 roles.
# Args: <hook JSON>
block_role_spawn() {
  local role
  role="$(printf '%s' "$1" | jq -r 'select((.agent_type // "") | test("^(implementor|verifier|reviewer|researcher|refuter)$")) | .agent_type')"
  [ -n "$role" ] || return 0
  echo "subagent spawn blocked by handoff-gate.sh: harlo roles do not spawn subagents ($role called the Agent tool). Do the work yourself and return what you could not do to the lead." >&2
  exit 2
}

# A harlo role's model comes from its frontmatter; a per-call `model` would
# override it (b-1206-watch-liveness: 5 Opus implementors). Exits 2 when the
# subagent tool names one of the 5 roles and sets a non-empty model.
# Args: <hook JSON>
block_role_model() {
  local role_with_model
  role_with_model="$(printf '%s' "$1" | jq -r 'select((.tool_input.subagent_type // "") | test("^(implementor|verifier|reviewer|researcher|refuter)$")) | .tool_input.model // empty')"
  [ -n "$role_with_model" ] || return 0
  echo "subagent spawn blocked by handoff-gate.sh: omit model: the role's frontmatter sets it. Spawn the role again without the model parameter." >&2
  exit 2
}

# Hook mode: stdin is the PreToolUse JSON; acts on a spawn from inside a role and a role-model override
# (Agent/Task tool) and on a lead launch or bare send (Bash tool).
hook() {
  local input tool raw_cmd cmd id name
  command -v jq >/dev/null || { echo "handoff-gate: jq not on PATH, launch allowed" >&2; exit 0; }
  input="$(cat)"
  tool="$(printf '%s' "$input" | jq -r '.tool_name // empty')"
  case "$tool" in
    Agent|Task) block_role_spawn "$input"; block_role_model "$input"; exit 0 ;;
  esac
  # one line: a launch may be split with `\` continuations
  raw_cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
  block_git_stash "$raw_cmd"
  block_bare_send "$raw_cmd"
  cmd="$(printf '%s' "$raw_cmd" | sed 's/\\$//' | tr '\n' ' ')"
  case "$cmd" in *"hc run"*) ;; *) exit 0 ;; esac
  case "$cmd" in *"--label role=lead"*) ;; *) exit 0 ;; esac
  id="$(printf '%s\n' "$cmd" | sed -n 's/.*--label task=\([^ ]*\).*/\1/p')"
  name="$(printf '%s\n' "$cmd" | sed -n 's/.*--name \([^ ]*\).*/\1/p')"
  if [ -z "$id" ]; then
    echo "handoff-gate: lead launch without --label task=<id>, launch allowed" >&2
    exit 0
  fi
  decide "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/$id/task.md" "$id" "$name" \
    "$(printf '%s' "$input" | jq -r '.transcript_path // empty')"
}

main() {
  if [ "$#" -eq 0 ]; then hook; fi
  decide "$1" "$(basename "$(dirname "$1")")" "${2:-}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
