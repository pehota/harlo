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
#     any call. An allowed role spawn may print a plan reminder (see
#     remind_plan_step). Anything else exits 0 silently.
#   direct mode: handoff-gate.sh <task.md> [successor name]
# Fails open (exit 0, note on stderr) when task.md or the task label is missing:
# a broken gate must not strand a lead.
# Agent/Task tool (hook mode): also denies any spawn made inside a harlo role
# (hook input `agent_type` is a role: roles never spawn subagents), a per-call
# `model` on a harlo role. Bash tool (hook mode, lead and roles alike): denies
# any `git stash` (refs/stash is shared across worktrees; see block_git_stash), every
# `gh` command that is not a known read (see block_gh_write), every run of pr.sh or land.sh and of harlo pr or
# harlo task land, push, trust, drop or answer (see block_delivery) and, in the leads session, a bare `hc send` (see block_bare_send).
#
# Also the one home of the task.md parsers; delegation-watch.sh sources it.
# Sourcing this file only defines the functions; main runs only when executed,
# so test-handoff-gate.sh can drive gate_reason with fixture values.

set -u

DEFAULT_CAP="${DEFAULT_CAP:-8}"                    # cap when task.md has no Iteration: n/cap

# ---- pure parsers (stdin = task.md) -------------------------------------------

# Print the text after `Status: ` on the first line that starts with it.
status_line() {
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      Status:*)
        line="${line#Status:}"
        printf '%s\n' "${line#"${line%%[! ]*}"}"   # without its leading spaces
        return 0 ;;
    esac
  done
}

# Print the phase word of a status line: its first word, without the `|`.
# Args: <status line>
status_word() {
  local line="$1"
  printf '%s\n' "${line%%[ |]*}"
}

# Print the text of `Now:` in a status line, nothing when there is none. Args: <status line>
status_now() {
  local now
  case "$1" in *"| Now: "*) now="${1##*"| Now: "}"; printf '%s\n' "${now%%" | "*}" ;; esac
}

# Print the value of one `<name>: <value>` field from the `Type:` header line
# only (the Restart section and Status `Now:` text mention lead names too).
# Args: <field name>, e.g. Lead, Ping, Iteration. Prints nothing if absent.
header_field() {
  local line seg
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in Type:*) ;; *) continue ;; esac
    # the spaces around a `|` belong to the separator; the last segment keeps its trailing ones
    while [[ "$line" == *"|"* ]]; do
      seg="${line%%|*}"; seg="${seg%"${seg##*[! ]}"}"
      case "$seg" in "$1: "*) printf '%s\n' "${seg#"$1: "}"; return 0 ;; esac
      line="${line#*|}"; line="${line#"${line%%[! ]*}"}"
    done
    case "$line" in "$1: "*) printf '%s\n' "${line#"$1: "}" ;; esac
    return 0
  done
}

# Print the first command line of the `## Restart` section (the `(...)` hint
# line and blank lines are skipped). Prints nothing if there is none.
restart_line() {
  awk '
    /^## / { in_sec = ($0 ~ /^## Restart/); next }
    in_sec && NF && !/^\(/ { print; exit }'
}

# Prints the value of a header line `<field>: <value>` that has a line of its own (PR, PR round), never one
# from the user's words below the first `## `. Exit 2 when the file cannot be read. Args: <task.md> <field>
own_line() {
  local line
  [ -r "$1" ] || { echo "own_line: cannot read $1" >&2; return 2; }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "## "*) return 0 ;;
      "$2: "*) printf '%s\n' "${line#"$2: "}"; return 0 ;;
    esac
  done < "$1"
}

# Print one row per task.md given, fields separated by \x1f (not tab: `read`
# collapses empty tab fields): id (the task folder's name), title, Type, Lead,
# phase word, Updated, Now, first open question, its rec. One awk for any number
# of tasks. The header fields follow the single-task parsers above (status_line,
# status_word and header_field); the title is the H1 without its id, the question
# and its rec the first `Q:` and `rec:` of the `## Open questions` section; a
# missing value is an empty field.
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
    function value(line, k,   n, part, i) {         # header_field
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
        nxt = value(s, "Next")
        blocked = value(s, "Blocked on")
        waits = (phase == "done" && type[f] != "research" && now !~ /^stopped/ && now !~ /never launched/)
        if ((phase == "done" || phase == "landed") && !waits && upd ~ /^[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]$/ && (upd "") <= (cutoff "")) continue
        print id, title[f], type[f], lead[f], phase, upd, now, q[f], rec[f], nxt, blocked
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
# A `continued (user)` row is his "continue" answer to a no-progress ping: it resets the count,
# and so does the `PR round <n>` row pr.sh appends when a round of a pull request starts.
# Columns: | n | time | phase | findings | report hash | meeting hash |
handoffs_noprog() {
  awk -v count="${1:-}" '
    /^## / { in_table = ($0 ~ /^## Handoffs/); next }
    in_table && /^\|/ {
      if ($0 ~ /^\|[-| :]*$/) next                 # |---|---| separator
      if ($0 ~ /continued \(user\)|\| *PR round [0-9]+ *\|/) { prev = ""; cur = ""; rows = 0; next }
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
GATE_HERE="${BASH_SOURCE[0]%/*}"; [ "$GATE_HERE" != "${BASH_SOURCE[0]}" ] || GATE_HERE=.
. "$GATE_HERE/hc-session.sh" || exit 1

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

# ---- impure: decide for one task.md, exit like a PreToolUse hook ---------------
# Args: <task.md> <task id> <successor name or "">.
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
  local ping_call='^[[:space:]]*(bash[[:space:]]+)?([^[:space:]]*ping\.sh|"[^"`(]*ping\.sh")[[:space:]]+[^[:space:]]+[[:space:]]+('"'"'[^'"'"']*'"'"'|"[^"$`]*")[[:space:]]*$'
  local one_line
  one_line="$(printf '%s' "$1" | sed 's/\\$//' | tr '\n' ' ')"
  [[ "$one_line" =~ $ping_call ]] && return 0
  printf '%s\n' "$1" | sed -E 's/(^|[[:blank:]])reply:[[:blank:]]*(HC_SESSION=[^[:space:]]+[[:blank:]]+)?hc[[:blank:]]+send/\1/g' | sed 's/\\$//' | tr '\n' ' ' | grep -qE '(^|[^A-Za-z0-9_./-])hc +send\b' || return 0
  echo 'hc send blocked by handoff-gate.sh: to ping the user run `bash "$HARLO_DELEGATE/ping.sh" <task-id> "<text>"`; for a lead-to-lead send (re-arm, stop-forward) run `. "$HARLO_DELEGATE/hc-session.sh" && hc_leads send <lead> "<text>"`.' >&2
  exit 2
}

# No `git stash` in a lead or its roles: refs/stash is shared by all worktrees
# of a repo, so a pop in a task worktree can apply the user's own stash. Every
# session (the hook runs only under lead-settings.json). First the command text
# is cleaned: heredoc bodies are dropped; quote marks go and, inside quotes, the
# separators below and `<` become blanks (so a commit message or grep pattern
# naming `git stash` passes) and comments are dropped; a `$(...)`, `<(...)` or backtick
# is a command of its own, read the same way; a backslash and the char after it become blanks. Then
# it is split on newline ; & | ( ) ` and `$(`, and a segment is a stash when,
# after its redirects are taken out, leading VAR=x and wrappers (see wrapper(), any
# path, with their -x options; timeout also its duration), the word is git (any path) and, past git's global
# options (-C -c --git-dir --work-tree --namespace --exec-path --config-env take
# a value), the subcommand is stash. Exits 2 on a stash.
# Args: <command, newlines kept>
SEGMENT_AWK='
function emit(x) { buf[lv] = buf[lv] x; line[lv] = line[lv] x }
function quoted(c) {
  if (gh) emit(c ~ /[[:space:];&|()`<>$]/ ? "\002" : c)
  else emit(c ~ /[;&|()`<$\n]/ ? " " : c)
}
function escaped(c) { if (!gh) emit("  "); else if (c != "\n") quoted(c) }
function open_sub(t) { emit(gh ? "$" : "\n"); lv++; buf[lv] = line[lv] = ""; st[lv] = depth[lv] = 0; tick[lv] = t }
function close_sub() { done = done buf[lv] "\n"; lv--; if (!gh) emit("\n") }
function heredoc_word(   s) {
  if (!match(line[lv], /(^|[^<])<<-?[[:space:]]*[A-Za-z_][A-Za-z0-9_]*/)) return ""
  s = substr(line[lv], RSTART, RLENGTH); sub(/^.*<<-?[[:space:]]*/, "", s); return s
}
function base(x) { sub(/^.*\//, "", x); return x }
function wrapper(x) { return base(x) ~ /^(if|then|do|else|elif|while|until|!|\{|sudo|rtk|proxy|env|command|builtin|exec|time|nohup|g?timeout|xargs|g?nice|caffeinate|g?stdbuf|setsid)$/ }
# Splits a segment into its words W[1..m], redirects left out; a "\002" after < or > is the & or | of >& and >|.
function words(s,   raw, n, k, x, head) {
  n = split(s, raw, /[[:space:]]+/); m = 0
  for (k = 1; k <= n; k++) {
    x = raw[k]
    if (!match(x, /[<>]/)) { W[++m] = x; continue }
    head = substr(x, 1, RSTART - 1); x = substr(x, RSTART)
    if (head != "" && head !~ /^([0-9]+|\{[A-Za-z_][A-Za-z0-9_]*\}|\002)$/) W[++m] = head
    sub(/^[<>]+\002?/, "", x)
    if (x == "") while (k < n && raw[++k] == "") continue   # its target is the next word
  }
}
# The index in W of the command word of a segment, 0 for none; sets xargs.
function command_at(s,   k, prev) {
  words(s); xargs = 0
  for (k = 1; k <= m; ) {
    if (W[k] == "" || W[k] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) { k++; continue }
    if (!wrapper(W[k])) return k
    prev = base(W[k]); k++
    if (prev == "xargs") xargs = 1
    for (; k <= m && W[k] ~ /^-/; k++)
      if ((W[k] ~ /^(-[ugpCDUskILPnsdEaS]|--signal|--kill-after|--adjustment)$/ || (prev == "caffeinate" && W[k] ~ /^-[tw]$/) || (prev ~ /stdbuf$/ && W[k] ~ /^-[ioe]$/)) \
        && W[k + 1] !~ /^([^[:space:]]*\/)?(git|gh|harlo)$/ && !wrapper(W[k + 1])) k++
    if (prev ~ /timeout$/) k++
  }
  return 0
}
function is_stash(s,   k) {
  k = command_at(s)
  if (!k || W[k] !~ /^([^[:space:]]*\/)?git$/) return 0
  for (k++; k <= m && W[k] ~ /^-/; k++)
    if (W[k] ~ /^(-C|-c|--git-dir|--work-tree|--namespace|--exec-path|--config-env)$/) k++
  return W[k] == "stash"
}
# The next word of gh that is not -R/--repo; "" for any other option or none. Moves K past it.
function gh_word() {
  for (; K <= m; K++) {
    if (W[K] == "" || W[K] ~ /^(-R.|--repo=)/) continue
    if (W[K] ~ /^(-R|--repo)$/) { K++; continue }
    return W[K] ~ /^-/ ? "" : W[K++]
  }
  return ""
}
function bad_field(v) {
  if (!sub(/^[^=]*=/, "", v)) return 1
  return v == "" || v ~ /^@/ || v ~ /\$/ || tolower(v) ~ /mutation/
}
function bad_header(v) { return tolower(v) !~ /^(accept|x-github-api-version):/ }
function api_writes(   x, path, fields, bad) {
  if (xargs) return 1
  while (K <= m) {
    x = W[K++]
    if (x == "") continue
    if (x ~ /^(-X|--method)$/) { if (tolower(W[K++]) != "get") return 1 }
    else if (x ~ /^(-X.|--method=)/) { sub(/^(-X|--method=)/, "", x); if (tolower(x) != "get") return 1 }
    else if (x ~ /^(-f|-F|--field|--raw-field)$/) { fields = 1; if (bad_field(W[K++])) bad = 1 }
    else if (x ~ /^(-[fF].|--(raw-)?field=)/) { fields = 1; sub(/^(-[fF]|--(raw-)?field=)/, "", x); if (bad_field(x)) bad = 1 }
    else if (x ~ /^(-H|--header)$/) { if (bad_header(W[K++])) return 1 }
    else if (x ~ /^(-H.|--header=)/) { sub(/^(-H|--header=)/, "", x); if (bad_header(x)) return 1 }
    else if (x ~ /^(-[qtp]|--(jq|template|cache|preview))$/) K++
    else if (x ~ /^(-[qtp].|--(jq|template|cache|preview)=|(-i|--include|--paginate|--slurp|--silent|--verbose)$)/) continue
    else if (x ~ /^[-$]/ || path != "") return 1
    else path = x
  }
  return bad || path == "" || (fields && path != "graphql")
}
# Everything but the reads named here is a write, unknown commands and options in front of them included.
function gh_writes(s,   group, sub_) {
  K = command_at(s)
  if (!K || W[K] !~ /^([^[:space:]]*\/)?gh$/) return 0
  K++; group = gh_word()
  if (group == "search") return 0
  if (group == "api") return api_writes()
  sub_ = gh_word()
  if (group == "auth" && sub_ == "status") {
    for (; K <= m; K++) if (W[K] ~ /^-/ && W[K] !~ /^(-a|--active|--hostname(=.*)?)$/) return 1
    return 0
  }
  return group " " sub_ !~ /^(pr (view|list|diff|checks|status)|run (view|list|watch|download)|issue (view|list)|repo view)$/
}
# Whether the harlo arguments after W[k] name a command that only the user runs: task land|push|trust|drop|answer, pr,
# or land|pr|push|trust|drop right after harlo, which another installed harlo may know. Flags may stand anywhere.
function harlo_delivers(k,   task) {
  for (k++; k <= m; k++) {
    if (W[k] ~ /^--(machine|repo)$/) k++
    else if (W[k] == "" || W[k] ~ /^-/) continue
    else if (task) return W[k] ~ /^(land|push|trust|drop|answer)$/
    else if (W[k] == "task") task = 1
    else return W[k] ~ /^(land|pr|push|trust|drop)$/
  }
  return 0
}
# go run of the harlo CLI: its folder (. or a path ending in /cli) or *.go, then the harlo arguments.
function go_delivers(k) {
  if (W[++k] == "-C") k += 2
  if (W[k] != "run") return 0
  for (k++; k <= m && W[k] ~ /^-/; k++) if (W[k] ~ /^-(C|p|tags|ldflags|gcflags|asmflags|exec|mod|modfile|overlay)$/) k++
  return W[k] ~ /^(\.\/?|([^[:space:]]*\/)?\*\.go|[^[:space:]]*\/cli\/?)$/ && harlo_delivers(k)
}
# pr.sh, land.sh or drop.sh, run by its path, by a shell (not bash -n, which only reads it) or sourced; or the same through harlo.
function runs_delivery(s,   k) {
  k = command_at(s)
  if (!k) return 0
  if (base(W[k]) == "harlo") return harlo_delivers(k)
  if (base(W[k]) == "go") return go_delivers(k)
  if (base(W[k]) ~ /^(bash|sh|zsh|dash|ksh)$/) {
    if (W[++k] == "-n") return 0
    for (; k <= m && W[k] ~ /^[-+]/; k++) if (W[k] ~ /^([-+][A-Za-z]*[oO]|--rcfile|--init-file)$/) k++
  } else if (W[k] ~ /^(\.|source)$/) k++
  return base(W[k]) ~ /^(pr|land|drop)\.sh$/
}
{ text = text $0 "\n" }
END {
  n = length(text); i = 1; lv = 0; buf[0] = line[0] = ""; st[0] = depth[0] = tick[0] = 0   # st: 0 plain, 1 single, 2 double quotes
  while (i <= n) {
    c = substr(text, i, 1); two = substr(text, i, 2); before = i > 1 ? substr(text, i - 1, 1) : "\n"
    if (st[lv] != 1 && c == "\\") { escaped(substr(text, i + 1, 1)); i += 2; continue }
    if (st[lv] == 1) { if (c == "\047") st[lv] = 0; else quoted(c) }
    else if (two == "$(" || (st[lv] == 0 && (two == "<(" || two == ">("))) { open_sub(0); i += 2; continue }
    else if (c == "`") { if (tick[lv] && st[lv] == 0) close_sub(); else open_sub(1) }
    else if (st[lv] == 2) { if (c == "\"") st[lv] = 0; else if (gh && c == "$") emit(c); else quoted(c) }
    else if (c == "\047") st[lv] = 1
    else if (c == "\"") st[lv] = 2
    else if (c == "#" && before ~ /[[:space:];&|()]/) { while (i < n && substr(text, i + 1, 1) != "\n") i++ }
    else if (c == ")" && lv && !tick[lv] && !depth[lv]) close_sub()
    else if ((c == "&" && (before ~ /[<>]/ || two == "&>")) || (c == "|" && before == ">")) emit("\002")
    else {
      if (c == "(") depth[lv]++
      if (c == ")" && depth[lv]) depth[lv]--
      emit(c)
      if (c == "\n") {
        d = heredoc_word(); line[lv] = ""
        if (d != "") while (i < n) {
          j = index(substr(text, i + 1), "\n"); if (j == 0) { i = n; break }
          l = substr(text, i + 1, j - 1); i += j
          gsub(/^[[:space:]]+|[[:space:]]+$/, "", l); if (l == d) break
        }
      }
    }
    i++
  }
  for (; lv >= 0; lv--) done = done buf[lv] "\n"
  gsub(/[;&|()`]/, "\n", done); k = split(done, segs, "\n")
  for (i = 1; i <= k; i++) if (delivery ? runs_delivery(segs[i]) : gh ? gh_writes(segs[i]) : is_stash(segs[i])) exit 0
  exit 1
}'
block_git_stash() {
  printf '%s\n' "$1" | awk -v gh=0 "$SEGMENT_AWK" || return 0
  echo 'git stash blocked by handoff-gate.sh: refs/stash is shared by all worktrees of the repo, so a stash pop or apply here can apply the user'"'"'s own stash. To park changes, commit them on the task branch, or save a patch with `git diff > file` (re-apply with `git apply file`).' >&2
  exit 2
}

# GitHub is read-only for a lead and its roles: they read comments written by strangers with the user's own login, so
# only the gh commands named in SEGMENT_AWK pass. Allowed: pr view|list|diff|checks|status, run
# view|list|watch|download, issue view|list, repo view, search, auth status without the token, `api` with GET and no
# fields, `api graphql` with inline fields that hold no mutation. The command text goes through the same parser as
# above, but words stay whole here: a blank or separator inside quotes becomes \002, a substitution leaves a `$`
# behind and is checked on its own. What the parser cannot read is denied. Exits 2 on anything else.
# Args: <command, newlines kept>
block_gh_write() {
  printf '%s\n' "$1" | awk -v gh=1 "$SEGMENT_AWK" || return 0
  echo 'gh blocked by handoff-gate.sh: leads and roles only read GitHub. A reply, a CI rerun or a push of a pull request round goes into its outbox, pr/round-<n>.json in the task folder, and pr.sh publishes it; anything else on GitHub is the user'"'"'s. Allowed: gh pr view|list|diff|checks|status, gh run view|list|watch|download, gh issue view|list, gh repo view, gh search, gh auth status, gh api <path> (GET, no fields), gh api graphql with inline -f/-F values and no mutation.' >&2
  exit 2
}

# pr.sh and land.sh deliver a build, and a merge deploys; harlo pr and harlo task land, push and trust do the same or
# grant trust, here or with --machine; drop.sh and harlo task drop end a task and remove its checkout. Only the user, the
# board and the watcher run them, none of which is behind this hook. A lead needs none: it writes the outbox, the watcher publishes. Reading them is fine.
# harlo task answer types into a waiting lead's terminal, so it would get round block_bare_send, up to a lead
# answering its own question as the user.
# The parser of the gh fence (words stay whole). Exits 2 on a run. Args: <command, newlines kept>
block_delivery() {
  printf '%s\n' "$1" | awk -v gh=1 -v delivery=1 "$SEGMENT_AWK" || return 0
  echo 'blocked by handoff-gate.sh: pr.sh, land.sh, drop.sh and harlo pr and harlo task land, push, trust, drop and answer. Landing, publishing, merging, pushing, trusting and dropping a task are the user'"'"'s, the board'"'"'s and the watcher'"'"'s (a push, a trust and a drop: the user'"'"'s alone), and a merge deploys. Answering a task is the user'"'"'s too: harlo task answer types into a waiting lead'"'"'s terminal, a way around the block on sending to terminals, up to a lead that would answer its own question as the user. A pull request round ends with its outbox, pr/round-<n>.json, and Status: pr | Now: publish round <n>; the watcher publishes it. Reading the scripts is fine.' >&2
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

# Prints how many lines of the `## Goal` section of task.md start `User change:`. Args: <task.md>
user_changes() {
  awk '/^## / { goal = /^## Goal/; next } goal && /^User change:/ { n++ } END { print n + 0 }' "$1"
}

# Prints the task folder of the running lead, from its env: HARLO_LEAD (t-<id> or
# t-<id>-<n>) under DELEGATIONS_DIR. Returns 1 when there is none.
lead_task_dir() {
  local lead="${HARLO_LEAD:-}" id dir
  [ -n "$lead" ] || return 1
  id="${lead#t-}"
  dir="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
  [ -f "$dir/$id/task.md" ] || id="${id%-[0-9]*}"
  [ -f "$dir/$id/task.md" ] || return 1
  printf '%s\n' "$dir/$id"
}

# Prints 1 when the `## Goal` section of task.md has a line starting `Tech lead round:`, however many, else 0.
# Args: <task.md>
tech_lead_round() {
  awk '/^## / { goal = /^## Goal/; next } goal && /^Tech lead round:/ { n = 1 } END { print n + 0 }' "$1"
}

# The review-round cap (agents/lead.md: max 2 rounds) in code: the first 2 reviewer
# and the first 2 refuter spawns of a task are allowed, the 3rd of each is denied
# (exit 2). Each line starting `User change:` in task.md's `## Goal` section (the
# lead adds one when the user asks for a change to the result) allows one more.
# A `Tech lead round:` line there (the tech lead allows the review of a small fix) allows one more reviewer, once
# per task. Spawns are counted in spawn-counts.log next to task.md, one line
# "<role> <time>" per allowed spawn; call this after the other denies so only an
# allowed spawn is counted. The task folder is lead_task_dir's. No task folder: allowed, nothing counted.
# In a round of a pull request (`PR round: <n>` in the header) the cap is 2 per round: its lines end in
# ` round <n>` and only those count, from the last `resumed` line on: pr.sh open writes it when the user goes on
# with a stopped pull request, whose round then starts again under its old number.
# Args: <hook JSON>
count_review_spawn() {
  local role id dir log n round cap=2 next
  role="$(printf '%s' "$1" | jq -r 'select((.tool_input.subagent_type // "") | test("^(reviewer|refuter)$")) | .tool_input.subagent_type')"
  [ -n "$role" ] || return 0
  dir="$(lead_task_dir)" || return 0
  id="${dir##*/}"
  log="$dir/spawn-counts.log"
  round="$(own_line "$dir/task.md" "PR round")"
  if [ -n "$round" ]; then n="$(awk -v role="$role" -v end=" round $round\$" '$1 == "resumed" { n = 0 } $1 == role && $0 ~ end { n++ } END { print n + 0 }' "$log" 2>/dev/null)"
  else
    n="$(grep "^$role " "$log" 2>/dev/null | grep -vc ' round [0-9]*$')"
    cap=$(( cap + $(user_changes "$dir/task.md") ))
    [ "$role" != reviewer ] || cap=$(( cap + $(tech_lead_round "$dir/task.md") ))
  fi
  if [ "${n:-0}" -ge "$cap" ]; then
    next="Send a need-you ping with what is still blocking and your safe rec, as agents/lead.md says, and end your turn."
    [ "$role" != refuter ] || next='Past the cap: remove each blocking claim or make it match the checked source, and finish as agents/lead.md "Done" says, else send a need-you ping with what is still blocking and your safe rec, and end your turn.'
    echo "subagent spawn blocked by handoff-gate.sh (review cap reached): $n $role spawns already ran for $id${round:+ in PR round $round}, the cap is $cap rounds. Do not spawn another $role. $next" >&2
    exit 2
  fi
  printf '%s %s%s\n' "$role" "$(date '+%Y-%m-%d %H:%M:%S')" "${round:+ round $round}" >> "$log"
}

# Prints the step lines (`- [ ] `, `- [~] `, `- [x] `, not indented) of the first
# `## Plan` or `## Plan <more words>` section; the rule of planSteps in cli/taskio.go.
# Stdin: task.md.
plan_steps() {
  awk '
    /^## / {
      if (plan) exit
      h = substr($0, 4); gsub(/^[[:space:]]+|[[:space:]]+$/, "", h)
      plan = (h == "Plan" || index(h, "Plan ") == 1); next
    }
    plan && /^- \[[ ~x]\] /'
}

# The board's bar shows a step as being worked on only when the lead marked it
# `- [~] `. When a role is spawned while the plan has open steps and none started,
# print added context that says so: never a permission decision, and silent on any
# failure. Once per state of the step lines: the marker is a folder in the task's
# tmp/ named by their checksum (mkdir is atomic, so spawns side by side remind
# once). Call this after the denies, so a denied spawn never reminds.
# Args: <hook JSON>
remind_plan_step() {
  local dir steps sum
  printf '%s' "$1" | jq -e '(.tool_input.subagent_type // "") | test("^(implementor|verifier|reviewer|researcher|refuter)$")' >/dev/null 2>&1 || return 0
  dir="$(lead_task_dir)" || return 0
  steps="$(plan_steps 2>/dev/null < "$dir/task.md")"
  case $'\n'"$steps" in *$'\n- [~] '*) return 0 ;; esac
  case $'\n'"$steps" in *$'\n- [ ] '*) ;; *) return 0 ;; esac
  sum="$(printf '%s\n' "$steps" | cksum)"
  mkdir -p "$dir/tmp" 2>/dev/null && mkdir "$dir/tmp/plan-reminder-${sum%% *}" 2>/dev/null || return 0
  jq -n --arg text 'No plan step is marked as started, so the board'"'"'s bar does not show this work: in your next edit of task.md, mark the step it belongs to `- [~] ` (one step per piece that runs side by side); no extra request for it.' \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", additionalContext: $text}}' 2>/dev/null
  return 0
}

# Hook mode: stdin is the PreToolUse JSON; acts on a spawn from inside a role and a role-model override
# (Agent/Task tool), reminds of the plan mark on an allowed one, and acts on a lead launch or bare send (Bash tool).
hook() {
  local input tool raw_cmd cmd id name
  command -v jq >/dev/null || { echo "handoff-gate: jq not on PATH, launch allowed" >&2; exit 0; }
  input="$(cat)"
  tool="$(printf '%s' "$input" | jq -r '.tool_name // empty')"
  case "$tool" in
    Agent|Task) block_role_spawn "$input"; block_role_model "$input"; count_review_spawn "$input"; remind_plan_step "$input"; exit 0 ;;
  esac
  # one line: a launch may be split with `\` continuations
  raw_cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
  block_git_stash "$raw_cmd"
  block_gh_write "$raw_cmd"
  block_delivery "$raw_cmd"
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
  decide "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/$id/task.md" "$id" "$name"
}

main() {
  if [ "$#" -eq 0 ]; then hook; fi
  decide "$1" "$(basename "$(dirname "$1")")" "${2:-}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
