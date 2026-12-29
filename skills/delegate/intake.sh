#!/bin/bash
#
# intake.sh — the mechanical steps of /delegate: write a task (task.md, goal.txt, findings.md, a queued
# task's launch.sh) and start its lead.
#
#   intake.sh new <id> --type research|build [options] < contract
#   intake.sh update <id> [same options] < partial contract (or nothing)
#   intake.sh start <id>... [--base <ref>] [--setup "<cmd>"]
#   intake.sh decline <id>
#   intake.sh cancel-chain <first id>
#   intake.sh launch-line <id> research|build
#
# Options of new and update:
#   --repo <path>        stored as the absolute git top level
#   --after <pred ids>   queued, no lead: one id, a comma list (`<id>, <id>`) or `-` (a root the watcher
#                        starts when a lead slot is free); launch.sh is written and the info block printed
#   --setup "<cmd>"      with --after: the repo setup line of launch.sh
#   --meeting yes|no     --cap <n>    --ticket <KEY>
#   --send "<action>"    research: the Stop at exception, in goal.txt and the Stop point; --no-send drops it
#   --unblocks <id>      headless: the paused task this one unblocks
#   --pause "<Now>" --next "<Next>"   headless stop: needs only the title and the Goal
#
# The contract (stdin) is `# <title>`, then these exact headings, in this order:
#   ## Goal (the user's words)    ## Done when    ## Done means (the table only)
#   ## Decisions I made           ## Findings     ## Open questions (need you)
# and, for update, `## Answer` (appended to the Goal; put it last). No other line splits a section, and the
# user's text under Goal or Answer may hold these headings too. All words are copied byte for byte.
# update keeps what the contract and the options do not give; Decisions and Findings lines are appended.
#
# Mode: HARLO_PING set = headless (ping target $HARLO_PING, the leads session); else a hand run (ping target
# $HC_TERMINAL_ID, session ${HC_SESSION:-default}; no target: refused).
# Delegations folder: ${DELEGATIONS_DIR:-$HOME/.harlo/delegations}.
# Exit 0 ok, 1 refused or failed (the output says what to do), 2 usage.
# Sourcing this file only defines functions; intake_main runs only when executed.

set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/hc-session.sh" || exit 1
# run_setup, on_signal. Its main() is not used.
. "$HERE/worktree-setup.sh" || exit 1

CLI="hc"   # test-hc-session.sh forbids a bare call in this folder; the texts below only name the command
# Kept literal in the launch lines: they expand in the shell that runs them.
DELEG_EXPR='${DELEGATIONS_DIR:-$HOME/.harlo/delegations}'
LIVE_SKILL_EXPR='$HOME/.claude/skills/delegate'   # for launch.sh, which runs later, outside the skill
SEND_PREFIX="report ready, then only this, once, after the refuter's PASS: "
SEND_SUFFIX=". Publish nothing else; send only the pings to me."

usage() {
  [ -z "${1:-}" ] || echo "intake: $1" >&2
  echo "usage: intake.sh new <id> --type research|build [--repo p] [--after id] [--setup cmd] [--meeting yes|no] [--cap n] [--ticket KEY] [--send action] [--unblocks id] [--pause now --next next] < contract | update <id> [same options] < contract | start <id>... [--base ref] [--setup cmd] | decline <id> | cancel-chain <id> | launch-line <id> research|build" >&2
  exit 2
}
refuse() { printf 'intake: %s\n' "$@" >&2; exit 1; }
now() { date '+%Y-%m-%d %H:%M'; }
headless() { [ -n "${HARLO_PING:-}" ]; }

delegations_dir() {
  local d="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
  case "$d" in /*) ;; *) d="$PWD/$d" ;; esac
  printf '%s\n' "${d%/}"
}

check_id() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9_-]*$ ]] || refuse "bad task id '$1'"
}

# ---- pure text ---------------------------------------------------------------------
# Replaces every <placeholder> with a value taken as plain text. Args: <text> <placeholder> <value>
fill() {
  local rest="$1" out=""
  while [ "$rest" != "${rest#*"$2"}" ]; do
    out="$out${rest%%"$2"*}$3"
    rest="${rest#*"$2"}"
  done
  printf '%s' "$out$rest"
}

# The /goal of a task. A chained build (<pred>) rebases onto the predecessor's branch; a research send
# action changes the `Stop at:` and `Done means:` lines. Args: <type> <id> <delegations folder> <pred|""> <send|"">
goal_text() {
  local text line
  text="$(cat "$HERE/goal-$1.txt")" || return 1
  text="$(fill "$text" "<id>" "$2")"
  text="$(fill "$text" "<delegations folder>" "$3")"
  [ -z "$4" ] || text="$(fill "$text" "rebased onto local main" "rebased onto build/$4")"
  if [ -z "$5" ]; then printf '%s\n' "$text"; return; fi
  printf '%s\n' "$text" | while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      "Stop at: "*) line="Stop at: $SEND_PREFIX$5$SEND_SUFFIX" ;;
      "Done means: "*) line="${line%.}; the Stop at action's link or output is quoted, or why it was not done (condition not met, or no PASS)" ;;
    esac
    printf '%s\n' "$line"
  done
}

# The Stop point of task.md. Args: <type> <id> <pred|""> <send|"">
stop_point() {
  if [ "$1" = build ]; then
    printf 'all changes committed on build/%s, rebased onto %s (nothing pushed)\n' "$2" "${3:+build/}${3:-local main}"
  elif [ -n "$4" ]; then
    printf '%s\n' "$SEND_PREFIX$4$SEND_SUFFIX"
  else
    echo "report ready (nothing published; send only the pings to me)"
  fi
}

# The lead's launch line. Flags, each with its reason:
#   env HARLO_DELEGATE=<task>/harness   the pinned harness: a commit to the checkout mid-task never changes a
#                                       running task (docs/delegation/long-running.md §3.2)
#   HARLO_LEAD=t-<id>                   the lead's own name, for its process only, so parallel leads never mix
#   GIT_CONFIG_* core.hooksPath         push is the user's: the pre-push hook there refuses non-local remotes. It
#                                       stops accidents, not a deliberate --no-verify (probe-push-deny.sh checks it)
#   --parent delegation-watch           hc types a lead's blocked/exit notes into its parent; every planned
#                                       handoff would otherwise land in the user's session
#   --outlive-parent                    the lead keeps running when the watcher or this session ends
#   --settings <harness>/...            the lead's own settings and hooks, the user's personal setup switched off
#   --cwd <worktree> (build)            the repo's .claude settings and hooks load only from the cwd
#   --add-dir=<task> (build)            task.md and reports stay writable; keep the `=` form and an absolute
#                                       path: `--add-dir <dir> "<goal>"` reads the goal as a second dir
# Args: <id> <type> <hc-session.sh path, as shell text> <PATH="..." assignment|"">
launch_line() {
  local d="$DELEG_EXPR/$1" cwd add="" node="${4:+$4 }"
  cwd="$d"
  if [ "$2" = build ]; then cwd="$d/worktree"; add="--add-dir=\"$d\" "; fi
  printf 'HC_SESSION="$(bash %s)" %s run --bg --outlive-parent --parent delegation-watch --name t-%s --label task=%s --label role=lead --label type=%s --cwd "%s" env %sHARLO_DELEGATE="%s/harness" HARLO_LEAD=t-%s GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="%s/harness/git-hooks" claude --agent lead --settings "%s/harness/lead-settings.json" %s"$(cat "%s/goal.txt")"\n' \
    "$3" "$CLI" "$1" "$1" "$2" "$cwd" "$node" "$d" "$1" "$d" "$d" "$add" "$d"
}

# The launch line as a run of this skill prints and runs it. Args: <id> <type> <node env|"">
live_launch_line() {
  launch_line "$1" "$2" "$(printf '%q' "$HERE/hc-session.sh")" "$3"
}

# The `## Restart` command: task-template.md's line of this type, filled. Args: <type> <id> <dir> <node env|"">
restart_line() {
  local line
  line="$(grep -e "--label type=$1 .*--agent lead" "$HERE/task-template.md" | head -n 1)"
  [ -z "$4" ] || line="${line%% env *} env $4 ${line#* env }"
  line="$(fill "$line" "<delegations folder>" "$3")"
  fill "$line" "<id>" "$2"
}

# The /goal texts are goal-research.txt and goal-build.txt. Whoever edits them, or goal_text, keeps:
#   - one text for every task of a type, never the user's words (they are in task.md; the lead quotes Done when
#     and the Done means rows at start): the /goal evaluator reads only the conversation
#   - "start or continue", no iteration named: the same goal.txt starts the first lead, every successor and
#     any restart
#   - every condition is an end state checkable at any time, never an order of steps: a missed order cannot be
#     fixed later, so the goal could never be met and the lead would loop at its exit

# ---- sections of a markdown file -----------------------------------------------------
# A parsed file is a folder: head (the lines before the first section), names (`<slug> <heading line>` in
# order) and one body file per slug.
slug_of_heading() {
  case "$1" in
    "## Goal (the user's words)") echo goal ;;
    "## Done when") echo done_when ;;
    "## Done means") echo done_means ;;
    "## Decisions I made") echo decisions ;;
    "## Findings") echo findings ;;
    "## Open questions (need you)") echo questions ;;
    "## Answer") echo answer ;;
    "## Inputs") echo inputs ;;
    "## Stop point") echo stop ;;
    "## Restart") echo restart ;;
    *) printf '%s\n' "${1#\#\# }" | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9\n' _ ;;
  esac
}

# Prints `<line number>\t<heading>` for the lines of <file> that split it. The user's words (Goal, Answer) run
# to the last `## Done when` after them, so their own headings stay theirs. In a task.md every other `## `
# line splits; in a contract only the exact contract headings. Args: <file> <task|contract|answer>
heading_lines() {
  LC_ALL=C MODE="$2" awk '
    { L[NR] = $0
      if ($0 == "## Done when") dw = NR
      if ($0 == "## Inputs") inputs = NR }
    function is_heading(s) {
      if (ENVIRON["MODE"] == "task") return s ~ /^## /
      if (s == "## Answer") return ENVIRON["MODE"] == "answer"
      return s == "## Goal (the user\047s words)" || s == "## Done when" || s == "## Done means" || s == "## Decisions I made" || s == "## Findings" || s == "## Open questions (need you)"
    }
    # an `## Inputs` of task.md: only `- ` lines and blanks up to Done when
    function inputs_block(i,   j) {
      for (j = i + 1; j < dw; j++) if (L[j] != "" && L[j] !~ /^- /) return 0
      return 1
    }
    END {
      end = dw ? dw : (ENVIRON["MODE"] == "task" ? inputs : 0)
      for (i = 1; i <= NR; i++) {
        if (!is_heading(L[i])) continue
        if (user && i < end && !(ENVIRON["MODE"] == "task" && L[i] == "## Inputs" && inputs_block(i))) continue
        user = (L[i] == "## Goal (the user\047s words)" || L[i] == "## Answer")
        print i "\t" L[i]
      }
    }' "$1"
}

# Args: <file> <out folder> <task|contract|answer>
split_sections() {
  local out="$2" at heading slug list
  mkdir -p "$out" || return 1
  : > "$out/names"
  : > "$out/head"
  list="$(heading_lines "$1" "$3")"
  LC_ALL=C LIST="$list" OUT="$out" awk '
    BEGIN { n = split(ENVIRON["LIST"], l, "\n"); for (i = 1; i <= n; i++) { split(l[i], p, "\t"); at[p[1]] = i }; f = ENVIRON["OUT"] "/head" }
    NR in at { f = ENVIRON["OUT"] "/part" at[NR]; printf "" > f; next }
    { print > f }' "$1"
  local i=0
  while IFS="$(printf '\t')" read -r at heading; do
    [ -n "$at" ] || continue
    i=$((i + 1))
    slug="$(slug_of_heading "$heading")"
    if [ -f "$out/$slug" ]; then
      cat "$out/part$i" >> "$out/$slug"
    else
      mv "$out/part$i" "$out/$slug"
      printf '%s %s\n' "$slug" "$heading" >> "$out/names"
    fi
  done <<EOF
$list
EOF
}

# Args: <parsed folder>
join_sections() {
  local slug heading
  cat "$1/head"
  while read -r slug heading <&4; do
    printf '%s\n' "$heading"
    cat "$1/$slug"
  done 4< "$1/names"
}

# The file without its leading and trailing blank lines. Args: <file>
trimmed() {
  [ -f "$1" ] || return 0
  LC_ALL=C awk 'NF { for (i = 0; i < blank; i++) print ""; blank = 0; print; seen = 1; next } seen { blank++ }' "$1"
}
has_text() { [ -f "$1" ] && grep -q '[^[:space:]]' "$1"; }

# A section body: the content, then one blank line. Args: <file with the content> <body file>
set_body() {
  if has_text "$1"; then { trimmed "$1"; echo; } > "$2.new"; else echo > "$2.new"; fi
  mv "$2.new" "$2"
}

# Appends the new lines to a section, after what it holds. Args: <file with the lines> <body file> [<separator blank: yes>]
append_body() {
  { trimmed "$2"; [ -z "${3:-}" ] || ! has_text "$2" || echo; trimmed "$1"; } > "$2.all"
  set_body "$2.all" "$2"
  rm -f "$2.all"
}

# The empty task.md body of one type, parsed, from task-template.md. Args: <type> <out folder>
skeleton() {
  local out="$2" slug heading
  split_sections "$HERE/task-template.md" "$out" task || return 1
  : > "$out/names.kept"
  while read -r slug heading; do
    case "$1:$slug" in research:scoped_checks|research:full_check|research:escapes) continue ;; esac
    printf '%s %s\n' "$slug" "$heading" >> "$out/names.kept"
    case "$slug" in
      goal|done_when|stop|questions) echo > "$out/$slug" ;;
      done_means)
        if [ "$1" = build ]; then grep '^(build only' "$out/$slug" > "$out/$slug.new"; mv "$out/$slug.new" "$out/$slug"; else echo > "$out/$slug"; fi ;;
      restart) { grep '^(only if' "$out/$slug"; echo; } > "$out/$slug.new"; mv "$out/$slug.new" "$out/$slug" ;;
    esac
  done < "$out/names"
  mv "$out/names.kept" "$out/names"
}

# Puts a section after another one. Args: <parsed folder> <slug> <heading> <after slug> <body file>
insert_section() {
  [ -f "$5" ] || return 0
  awk -v after="$4" -v line="$2 $3" '{ print } $1 == after { print line }' "$1/names" > "$1/names.new" && mv "$1/names.new" "$1/names"
  cp "$5" "$1/$2"
}

# ---- files ---------------------------------------------------------------------------
# Writes stdin to a file through a temp file in its folder and mv. Arg: <file>
write_atomic() {
  local tmp
  tmp="$(mktemp "$(dirname "$1")/.tmp.XXXXXX")" || return 1
  cat > "$tmp" && mv "$tmp" "$1" || { rm -f "$tmp"; return 1; }
}

field_edit() { bash "$HERE/task-field.sh" "$@"; }

# Args: <task.md> <whole Status line without the time>
set_status() {
  field_edit set-line "$1" Status "$2 | Updated: $(now)" || refuse "could not write the Status line of $1"
}

FINDINGS_HINT='(each [cN] finding that report.md does not cite, one line, starting with its [cN], then the reason; a research finding is one line `- [cN] <claim> source: <url> quote: "<verbatim text>"`)'

# Creates findings.md, or adds lines above its `## Findings not used` section. Args: <file> <id> <lines file> <new|add>
write_findings() {
  local f="$1" at
  if [ "$4" = new ] && { has_text "$3" || [ ! -f "$f" ]; }; then
    { printf '# %s findings\n\n' "$2"
      has_text "$3" && { trimmed "$3"; echo; }
      printf '## Findings not used (why)\n%s\n' "$FINDINGS_HINT"; } | write_atomic "$f"
    return
  fi
  has_text "$3" || return 0
  [ -f "$f" ] || { write_findings "$f" "$2" "$3" new; return; }
  at="$(grep -n '^## Findings not used (why)' "$f" | tail -n 1 | cut -d: -f1)"
  if [ -z "$at" ]; then
    { cat "$f"; echo; trimmed "$3"; } | write_atomic "$f"
    return
  fi
  head -n $((at - 1)) "$f" > "$f.head"
  { trimmed "$f.head"; trimmed "$3"; echo; tail -n +"$at" "$f"; } | write_atomic "$f"
  rm -f "$f.head"
}

# ---- chain ---------------------------------------------------------------------------
# --after as the header holds it: `-`, or ids joined by `, `. Args: <value>
after_list() {
  local rest="${1// /}" id out=""
  [ "$rest" != - ] || { echo -; return 0; }
  rest="$rest,"
  while [ -n "$rest" ]; do
    id="${rest%%,*}"; rest="${rest#*,}"
    check_id "$id"
    out="$out${out:+, }$id"
  done
  printf '%s\n' "$out"
}

pred_ids() { task_field "$1" After | tr -d ' ' | tr ',' '\n' | grep -v -e '^-$' -e '^$'; }
real_dir() { (cd "$1" 2>/dev/null && pwd -P) || printf '%s\n' "$1"; }

# The predecessor whose branch a build task rebases onto: the one build predecessor of the same repo, unless
# it is landed and its branch is gone. Prints nothing otherwise. Args: <task.md> <repo> <delegations folder>
chain_pred() {
  local id found="" n=0 pred_md repo
  repo="$(real_dir "$2")"
  for id in $(pred_ids "$1"); do
    pred_md="$3/$id/task.md"
    [ -f "$pred_md" ] || continue
    [ "$(task_field "$pred_md" Type)" = build ] || continue
    [ "$(real_dir "$(task_field "$pred_md" Repo)")" = "$repo" ] || continue
    n=$((n + 1)); found="$id"
  done
  [ "$n" -eq 1 ] || return 0
  if [ "$(task_field "$3/$found/task.md" Status)" = landed ] \
    && ! git -C "$2" rev-parse -q --verify "refs/heads/build/$found" >/dev/null 2>&1; then
    return 0
  fi
  echo "$found"
}

# ---- repo scan and node ----------------------------------------------------------------
# Sets NODE_ENV (the PATH="..." of the repo's Node, or empty) and NODE_WARNING. Args: <repo>
node_env() {
  local err="$TMPD/node.err"
  NODE_ENV="$(bash "$HERE/node-path.sh" "$1" 2>"$err")"
  NODE_WARNING="$(cat "$err")"
}

# One line per thing in the repo's Claude setup that could hinder a lead; the model judges them. Args: <repo>
repo_scan() {
  local f j name
  for f in settings.json settings.local.json; do
    [ -f "$1/.claude/$f" ] || continue
    if j="$(jq -c '{deny: .permissions.deny, ask: .permissions.ask, stop: .hooks.Stop} | with_entries(select(.value != null and .value != []))' "$1/.claude/$f" 2>/dev/null)"; then
      [ "$j" = "{}" ] || echo "- .claude/$f: $j (warn the user if a rule or hook could block $CLI, writes under ~/.harlo, or git)"
    else
      echo "- .claude/$f: not readable as JSON, check its deny/ask rules and Stop hooks"
    fi
  done
  [ -d "$1/.claude/agents" ] || return 0
  find "$1/.claude/agents" -name '*.md' | sort | while IFS= read -r f; do
    name="$(awk '/^name:/ { sub(/^name:[ \t]*/, ""); gsub(/["\047 \t\r]/, ""); print; exit }' "$f")"
    [ -n "$name" ] || name="$(basename "$f" .md)"
    case "$name" in
      lead|implementor|verifier|reviewer|refuter|researcher) echo "- ${f#"$1/"}: the repo agent '$name' shadows harlo's $name" ;;
    esac
  done
}

# Args: <repo>
warnings_of() {
  node_env "$1"
  [ -z "$NODE_WARNING" ] || echo "- $NODE_WARNING"
  repo_scan "$1"
}

print_block() { # <task dir> <warnings>
  [ -z "$2" ] || printf 'warnings:\n%s\n' "$2"
  echo "--- show the user verbatim ---"
  # a root (`After: -`) waits for no task, only for the watcher
  bash "$HERE/info-block.sh" "$1" \
    | awk '$0 == "Starts after - is done. Stopping - cancels it." { $0 = "Starts when a lead slot is free." } { print }'
}

# ---- new and update -------------------------------------------------------------------
parse_options() {
  O_TYPE="" O_REPO="" O_AFTER="" O_SETUP="" O_MEETING="" O_CAP="" O_TICKET="" O_SEND="" O_NOSEND="" O_UNBLOCKS="" O_PAUSE="" O_NEXT=""
  while [ $# -gt 0 ]; do
    if [ "$1" = --no-send ]; then O_NOSEND=yes; shift; continue; fi
    [ $# -ge 2 ] && [ -n "$2" ] || usage "$1 needs a value"
    case "$1" in
      --type) O_TYPE="$2" ;;
      --repo) O_REPO="$2" ;;
      --after) O_AFTER="$2" ;;
      --setup) O_SETUP="$2" ;;
      --meeting) O_MEETING="$2" ;;
      --cap) O_CAP="$2" ;;
      --ticket) O_TICKET="$2" ;;
      --send) O_SEND="$2" ;;
      --unblocks) O_UNBLOCKS="$2" ;;
      --pause) O_PAUSE="$2" ;;
      --next) O_NEXT="$2" ;;
      *) usage "unknown option $1" ;;
    esac
    shift 2
  done
  case "$O_TYPE" in ""|research|build) ;; *) usage "only research and build are supported for now (got '$O_TYPE'); tell the user that and stop" ;; esac
  case "$O_MEETING" in ""|yes|no) ;; *) usage "--meeting takes yes or no" ;; esac
  case "$O_CAP" in *[!0-9]*) usage "--cap takes a number" ;; esac
  [ -z "$O_TICKET" ] || [[ "$O_TICKET" =~ ^[A-Z][A-Z0-9_]+-[0-9]+$ ]] || usage "--ticket takes a Jira key like ABC-12"
  local v
  for v in "$O_SETUP" "$O_SEND" "$O_PAUSE" "$O_NEXT" "$O_REPO"; do
    case "$v" in *$'\n'*) usage "an option value must be one line" ;; esac
  done
  case "$O_PAUSE$O_NEXT" in *"|"*) usage "--pause and --next cannot contain |" ;; esac
  [ -z "$O_PAUSE" ] || [ -n "$O_NEXT" ] || usage "--pause needs --next"
  if ! headless && [ -n "$O_PAUSE$O_UNBLOCKS" ]; then usage "--pause and --unblocks are for a headless intake (HARLO_PING set)"; fi
  [ -z "$O_UNBLOCKS" ] || check_id "$O_UNBLOCKS"
  [ -z "$O_AFTER" ] || O_AFTER="$(after_list "$O_AFTER")" || exit 1
}

abs_repo() {
  local d
  d="$(cd "$1" 2>/dev/null && pwd)" || refuse "no repo folder at '$1'"
  git -C "$d" rev-parse --show-toplevel 2>/dev/null || printf '%s\n' "$d"
}

# A hand run picks its own id: <r|b>-<MMDD>-<slug>, slug at most 19 characters (plus a -2..-9 collision
# suffix), so the longest lead name t-<id>-<n> fits hc's 32. Args: <id> <type> <delegations folder>
check_hand_id() {
  local id="$1" prefix=r slug n
  [ "$2" = build ] && prefix=b
  [[ "$id" =~ ^$prefix-[0-9]{4}-[a-z0-9][a-z0-9_-]*$ ]] \
    || refuse "a $2 task id is $prefix-<MMDD>-<slug> (lowercase words joined by -), got '$id'"
  slug="${id#??????}"; slug="${slug#-}"
  case "$slug" in *-[2-9]) slug="${slug%-?}" ;; esac
  [ "${#slug}" -le 19 ] || refuse "the slug '$slug' is over 19 characters: the lead name would not fit hc's 32"
  [ -f "$3/$id/task.md" ] || return 0
  local base="$id"
  case "$base" in *-[2-9]) base="${base%-?}" ;; esac
  for n in 2 3 4 5 6 7 8 9; do
    [ -e "$3/$base-$n" ] || refuse "task $id already exists; the next free id is $base-$n"
  done
  refuse "task $id already exists and -2 to -9 are taken: pick another slug"
}

# The head of a new task.md. Args: <id> <title> <type> <delegations folder> <target> <session>
new_head() {
  printf '# %s %s\n\n' "$1" "$2"
  printf 'Status: launching | Now: setting up | Next: launch | Blocked on: - | Updated: %s\n' "$(now)"
  printf 'Type: %s | Iteration: 0/8 | Lead: t-%s | Ping: %s | Ping-session: %s | Meeting: auto | Created: %s\n' \
    "$3" "$1" "$5" "$6" "$(now)"
  printf 'Repo: - | Worktree: -\n\n'
}

# Applies the options to the head of task.md. Args: <head file> <id> <type> <delegations folder> <title|"">
edit_head() {
  local head="$1" id="$2" type="$3" dir="$4" repo after wt="-" line iteration
  if [ -n "$5" ]; then
    T="# $id $5" LC_ALL=C awk 'NR == 1 { print ENVIRON["T"]; next } { print }' "$head" > "$head.new" && mv "$head.new" "$head"
  fi
  [ -z "$O_TYPE" ] || field_edit set "$head" Type "$type" || refuse "no Type field in the header"
  [ -z "$O_MEETING" ] || field_edit set "$head" Meeting "$O_MEETING" || refuse "no Meeting field in the header"
  if [ -n "$O_CAP" ]; then
    iteration="$(task_field "$head" Iteration)"
    field_edit set "$head" Iteration "${iteration%%/*}/$O_CAP" || refuse "no Iteration field in the header"
  fi
  repo="$(task_field "$head" Repo)"
  [ -z "$O_REPO" ] || repo="$(abs_repo "$O_REPO")" || exit 1
  [ -n "$repo" ] || repo="-"
  after="$(task_field "$head" After)"
  [ -z "$O_AFTER" ] || after="$O_AFTER"
  [ "$type" = build ] && [ "$repo" != - ] && wt="$dir/$id/worktree"
  line="Repo: $repo | Worktree: $wt${after:+ | After: $after}"
  field_edit set-line "$head" Repo "$line" || refuse "no Repo line in the header"
  if [ -n "$O_TICKET" ]; then
    T="Ticket: jira $O_TICKET" awk '/^Ticket:/ { next } { print } /^Repo:/ { print ENVIRON["T"] }' "$head" > "$head.new" && mv "$head.new" "$head"
  fi
}

# `Blocked by: <new id>` in the task this one unblocks; prints the decision line. Args: <new id> <task id> <dir>
unblock() {
  local md="$3/$2/task.md"
  if [ ! -f "$md" ]; then
    echo "- Intake: the task to unblock, $2 is gone: no Blocked by written there"
  elif [ "$(task_field "$md" Status)" != paused ]; then
    echo "- Intake: the task to unblock, $2 is not paused now: no Blocked by written there"
  else
    field_edit put-line "$md" "Blocked by" "Blocked by: $1" || refuse "could not write Blocked by in $md"
    echo "- Intake: this task unblocks $2, wrote Blocked by: $1 there"
  fi
}

# Writes launch.sh of a queued task; the watcher runs it from its own cwd once the predecessors are done.
# The setup line is --setup, else the one an earlier launch.sh has. Args: <task dir> <id> <type> <node env|"">
write_launch_sh() {
  local f="$1/launch.sh" setup="$O_SETUP"
  [ -n "$setup" ] || [ ! -f "$f" ] || setup="$(awk '/skills\/delegate\/pin\.sh/ { exit } !/^cd "/' "$f")"
  {
    if [ "$3" = build ]; then
      printf 'cd "%s/%s/worktree" || exit 1\n' "$DELEG_EXPR" "$2"
      [ -z "$setup" ] || printf '%s\n' "$setup"
    fi
    # the pin runs when the task starts, not at intake
    printf 'bash "%s/pin.sh" "%s/%s" || exit 1\n' "$LIVE_SKILL_EXPR" "$DELEG_EXPR" "$2"
    launch_line "$2" "$3" "\"$LIVE_SKILL_EXPR/hc-session.sh\"" "$4"
  } | write_atomic "$f"
}

# What of the old task.md survives a rebuild (a split unit's first fill, or a changed type).
# Args: <parsed old> <type> <out folder>
rebuild() {
  skeleton "$2" "$3" || return 1
  cp "$1/head" "$3/head"
  local slug
  for slug in goal done_when; do
    [ ! -f "$1/$slug" ] || set_body "$1/$slug" "$3/$slug"
  done
  if [ -f "$1/done_means" ]; then
    grep '^|' "$1/done_means" > "$TMPD/table"
    set_table "$TMPD/table" "$3/done_means"
  fi
  if [ -f "$1/decisions" ]; then
    grep -v '^(if a meeting' "$1/decisions" > "$TMPD/decided"
    append_body "$TMPD/decided" "$3/decisions"
  fi
  [ ! -f "$1/questions" ] || set_body "$1/questions" "$3/questions"
  insert_section "$3" inputs "## Inputs" goal "$1/inputs"
}

# A new Done means table; the template's note below it stays. Args: <table file> <body file>
set_table() {
  has_text "$1" || return 0
  grep '^(build' "$2" > "$2.note" 2>/dev/null
  if [ -s "$2.note" ]; then { trimmed "$1"; echo; cat "$2.note"; } > "$2"; else set_body "$1" "$2"; fi
  rm -f "$2.note"
}

# Args: new|update <id> [options]
write_task() {
  local mode="$1" id="$2"; shift 2
  check_id "$id"
  parse_options "$@"
  local dir tdir md type title="" c t old_status="" old_now="" target session repo pred="" send="" status goal asked="" node="" warnings="" decision
  dir="$(delegations_dir)"; tdir="$dir/$id"; md="$tdir/task.md"
  c="$TMPD/contract"; t="$TMPD/task"

  if [ -t 0 ]; then : > "$TMPD/in"; else cat > "$TMPD/in"; fi
  if [ "$mode" = update ]; then split_sections "$TMPD/in" "$c" answer; else split_sections "$TMPD/in" "$c" contract; fi
  title="$(awk 'NF { if (sub(/^# +/, "")) print; exit }' "$c/head")"
  [ -z "$(awk 'NF { n++; if (n > 1 || $0 !~ /^# /) print }' "$c/head")" ] \
    || refuse "text outside a section; the headings must be exactly: ## Goal (the user's words), ## Done when, ## Done means, ## Decisions I made, ## Findings, ## Open questions (need you)$([ "$mode" = update ] && echo ', ## Answer')"

  if [ "$mode" = new ]; then
    [ -n "$O_TYPE" ] || usage "new needs --type research|build"
    type="$O_TYPE"
    headless || check_hand_id "$id" "$type" "$dir"
    [ -n "$title" ] || refuse "the contract starts with a '# <title>' line"
    has_text "$c/goal" || refuse "the contract needs a ## Goal (the user's words) section"
    if headless; then
      target="$HARLO_PING"; session="$HARLO_LEADS_SESSION"
    else
      target="${HC_TERMINAL_ID:-}"; session="${HC_SESSION:-default}"
      [ -n "$target" ] || refuse "HC_TERMINAL_ID is empty: tell the user /delegate must run inside an hc terminal, and stop (without it the lead has nowhere to send the done ping)"
    fi
    skeleton "$type" "$t" || refuse "cannot read task-template.md"
    new_head "$id" "$title" "$type" "$dir" "$target" "$session" > "$t/head"
  else
    [ -f "$md" ] || refuse "no task.md at $md (use new)"
    old_status="$(task_field "$md" Status)"; old_now="$(task_field "$md" Now)"
    case "$old_status:$old_now" in
      launching:*|queued:*|"paused:intake question"|"paused:can't launch"*|done:*"never launched") ;;
      *) refuse "task $id is Status: $old_status | Now: $old_now. A lead owns a running task's files: two writers break resume. Nothing written" ;;
    esac
    split_sections "$md" "$TMPD/old" task
    type="${O_TYPE:-$(task_field "$TMPD/old/head" Type)}"
    if [ -f "$TMPD/old/done_when" ] && [ "$type" = "$(task_field "$TMPD/old/head" Type)" ]; then
      t="$TMPD/old"
    else
      rebuild "$TMPD/old" "$type" "$t" || refuse "cannot rebuild $md"
    fi
    # the send action stays unless an option changes it
    if [ -f "$TMPD/old/stop" ]; then
      send="$(trimmed "$TMPD/old/stop")"
      case "$send" in "$SEND_PREFIX"*"$SEND_SUFFIX") send="${send#"$SEND_PREFIX"}"; send="${send%"$SEND_SUFFIX"}" ;; *) send="" ;; esac
    fi
  fi
  [ -z "$O_SEND" ] || send="$O_SEND"
  [ -z "$O_NOSEND" ] || send=""
  if [ "$type" = build ]; then
    [ -z "$O_SEND" ] || usage "--send is for research; a build stops at the commit"
    send=""
  fi
  local pre
  [ "${O_AFTER:--}" = - ] || for pre in ${O_AFTER//,/ }; do
    [ "$pre" != "$id" ] || refuse "--after $pre: a task cannot wait for itself"
    [ -f "$dir/$pre/task.md" ] || refuse "--after $pre: no such task ($dir/$pre/task.md); create the predecessor first"
  done

  edit_head "$t/head" "$id" "$type" "$dir" "$([ "$mode" = update ] && printf '%s' "$title")"

  has_text "$c/goal" && set_body "$c/goal" "$t/goal"
  has_text "$c/answer" && append_body "$c/answer" "$t/goal" blank
  has_text "$c/done_when" && set_body "$c/done_when" "$t/done_when"
  has_text "$c/done_means" && set_table "$c/done_means" "$t/done_means"
  has_text "$c/decisions" && append_body "$c/decisions" "$t/decisions"
  if has_text "$c/questions"; then
    set_body "$c/questions" "$t/questions"; asked=yes
  elif [ "$old_status:$old_now" = "paused:intake question" ] && [ -z "$O_PAUSE" ]; then
    echo > "$t/questions"
  fi

  # ---- what the task still needs
  repo="$(task_field "$t/head" Repo)"
  local after queued=""
  after="$(task_field "$t/head" After)"
  if [ -n "$O_PAUSE" ]; then
    status="Status: paused | Now: $O_PAUSE | Next: $O_NEXT | Blocked on: -"
  elif [ -n "$asked" ] && headless; then
    status="Status: paused | Now: intake question | Next: answer it on the board | Blocked on: -"
  else
    has_text "$t/done_when" || refuse "the contract needs a ## Done when section"
    grep -q '^|' "$t/done_means" || refuse "the contract needs a ## Done means section holding the table"
    if [ "$type" = build ] && [ "$repo" = - ]; then
      refuse "a build needs --repo <path>. None known: ask the user which repo (headless: a ## Open questions (need you) line 'Q: which repo? rec: <one>')"
    fi
    if [ -n "$after" ]; then
      queued=yes
      local blocked="$after" waiting="$after"
      [ "$after" = - ] && waiting="a lead slot"
      status="Status: queued | Now: waiting for $waiting | Next: plan | Blocked on: $blocked"
      local line
      line="$(grep -m 1 '^Type:' "$t/head")"
      line="$(fill "$line" "Lead: t-$id |" "Lead: |")"
      field_edit set-line "$t/head" Type "$line" || refuse "no Type line in the header"
    else
      status="Status: launching | Now: setting up | Next: launch | Blocked on: -"
    fi
  fi
  case "$old_status:$status" in
    queued:"Status: queued"*|launching:"Status: launching"*) ;;
    *) field_edit set-line "$t/head" Status "$status | Updated: $(now)" || refuse "no Status line in the header" ;;
  esac

  # ---- regenerated: goal, Stop point, Restart
  if [ "$type" = build ] && [ "$repo" != - ]; then
    pred="$(chain_pred "$t/head" "$repo" "$dir")"
    node_env "$repo"; node="$NODE_ENV"
  fi
  goal="$(goal_text "$type" "$id" "$dir" "$pred" "$send")" || refuse "cannot read goal-$type.txt"
  [ "$(printf '%s\n' "$goal" | wc -c)" -le 4000 ] \
    || refuse "goal.txt would be over 4,000 characters and /goal rejects longer conditions: shorten --send"
  stop_point "$type" "$id" "$pred" "$send" > "$TMPD/stop"
  set_body "$TMPD/stop" "$t/stop"
  { grep '^(only if' "$t/restart"; restart_line "$type" "$id" "$dir" "$node"; printf '\n\n'; } > "$TMPD/restart"
  cp "$TMPD/restart" "$t/restart"

  mkdir -p "$tdir" || refuse "cannot make $tdir"
  if [ "$mode" = new ]; then
    write_findings "$tdir/findings.md" "$id" "$c/findings" new || refuse "cannot write findings.md"
  else
    write_findings "$tdir/findings.md" "$id" "$c/findings" add || refuse "cannot write findings.md"
  fi
  printf '%s\n' "$goal" | write_atomic "$tdir/goal.txt" || refuse "cannot write goal.txt"
  # nothing may start the old launch.sh while the task changes
  [ -n "$queued" ] || rm -f "$tdir/launch.sh"
  join_sections "$t" | write_atomic "$md" || refuse "cannot write $md"

  if [ -n "$O_UNBLOCKS" ]; then
    decision="$(unblock "$id" "$O_UNBLOCKS" "$dir")" || exit 1
    if ! grep -qxF -e "$decision" "$t/decisions"; then
      printf '%s\n' "$decision" > "$TMPD/decision"
      append_body "$TMPD/decision" "$t/decisions"
      join_sections "$t" | write_atomic "$md" || refuse "cannot write $md"
    fi
  fi

  echo "written: $md (${status%% | Next*})"
  case "$status" in
    "Status: paused"*) echo "paused: do not launch; end the intake"; return 0 ;;
  esac
  if [ "$type" = build ]; then
    local lint
    if ! lint="$(bash "$(cd "$HERE" && pwd -P)/run-checks.sh" --lint "$tdir" 2>&1)"; then
      printf '%s\n' "$lint"
      echo "lint failed, do not launch. Fix the table with: intake.sh update $id (the whole table under ## Done means on stdin), which lints again. Ask the user only if the fix changes what a row proves."
      return 1
    fi
    [ -z "$lint" ] || printf '%s\n' "$lint"
  fi
  if [ -z "$queued" ]; then
    echo "next: intake.sh start $id"
    return 0
  fi
  write_launch_sh "$tdir" "$id" "$type" "$node" || refuse "cannot write $tdir/launch.sh"
  [ "$type" != build ] || warnings="$(warnings_of "$repo")"
  print_block "$tdir" "$warnings"
}

# ---- start ---------------------------------------------------------------------------
# The queued tasks that wait, directly or through others, for <id>. Args: <id> <delegations folder>
queued_behind() {
  local found=" $1 " again=yes md id p
  while [ -n "$again" ]; do
    again=""
    for md in "$2"/*/task.md; do
      [ -f "$md" ] || continue
      grep -q '^Status: queued' "$md" || continue
      id="$(basename "$(dirname "$md")")"
      case "$found" in *" $id "*) continue ;; esac
      for p in $(pred_ids "$md"); do
        case "$found" in *" $p "*) found="$found$id "; echo "$id"; again=yes; break ;; esac
      done
    done
  done
}

chain_hint() { # <id>
  [ -z "$(queued_behind "$1" "$DD")" ] || echo "Tasks are queued behind it: run intake.sh cancel-chain $1 so nothing starts later."
}

# A stop before the launch: sets the Status line so the watcher does not report a dead lead.
# Args: <id> <hand reason> <headless reason> <headless next step>
stop_launch() {
  local md="$DD/$1/task.md" reason
  if headless; then
    reason="$(printf '%s' "$3" | tr '\n|' '  ')"
    set_status "$md" "Status: paused | Now: can't launch: $reason | Next: $4, then retry | Blocked on: -"
    echo "Status set to paused (can't launch: $reason). Do not launch; end the intake."
  else
    set_status "$md" "Status: done | Now: $2, never launched | Next: - | Blocked on: -"
    echo "Status set to done ($2, never launched); the task folder stays as a record."
  fi
  chain_hint "$1"
}

# Args: <id> <repo|"">
check_start_trust() {
  local out reason="repo not trusted" accept
  out="$(bash "$HERE/launch-checks.sh" trust ${2:+"$2"} 2>&1)" && return 0
  accept="bash ~/.claude/skills/delegate/launch-checks.sh accept $1"
  if [ "$(printf '%s\n' "$out" | grep -v '^trusted: ')" = "not trusted: $HOME/.harlo/delegations" ]; then
    reason="delegations folder not trusted"
  fi
  echo "not launched: $1: $reason"
  printf '%s\n' "$out"
  echo "Show the user the 'not trusted:' lines and this command to run in a terminal: $accept"
  echo "It opens claude once for each untrusted path: they accept trust (and approve the repo's .mcp.json servers, if it has one), quit, and /delegate again. The repo's trust carries over to the worktree. Never run that command or edit ~/.claude.json yourself."
  stop_launch "$1" "$reason" "$reason" "run: $accept"
  return 1
}

# Sets BASE; fetches once per repo per run. Args: <id> <repo>
fetch_base() {
  local out key="|$2="
  case "$MAIN_DONE" in
    *"$key"*) BASE="${MAIN_DONE##*"$key"}"; BASE="${BASE%%|*}"; return 0 ;;
  esac
  if ! out="$(bash "$HERE/launch-checks.sh" main "$2" 2>&1)"; then
    echo "not launched: $1: origin not fetched"
    printf '%s\n' "$out"
    echo "Show the user git's fetch error above, ask them to fix it and /delegate again."
    local why
    why="$(printf '%s\n' "$out" | grep -m 1 '^fatal:')"
    [ -n "$why" ] || why="$(printf '%s\n' "$out" | tail -n 1)"
    stop_launch "$1" "origin not fetched" "origin not fetched: $why" "fix the fetch of origin main"
    return 1
  fi
  BASE="$(printf '%s\n' "$out" | sed -n 's/^base: //p' | tail -n 1)"
  MAIN_DONE="$MAIN_DONE$key$BASE"
}

# Args: <task.md> <line>
record_decision() {
  split_sections "$1" "$TMPD/rec.$$" task
  if ! grep -qxF -e "$2" "$TMPD/rec.$$/decisions" 2>/dev/null; then
    printf '%s\n' "$2" > "$TMPD/line"
    append_body "$TMPD/line" "$TMPD/rec.$$/decisions"
    join_sections "$TMPD/rec.$$" | write_atomic "$1"
  fi
  rm -rf "$TMPD/rec.$$"
}

# The worktree and its setup. Args: <id> <repo> <worktree>
prepare_worktree() {
  local id="$1" repo="$2" wt="$3" out rc=0 log="$DD/$1/setup.log"
  fetch_base "$id" "$repo" || return 1
  [ -z "$S_BASE" ] || BASE="$S_BASE"
  if ! { [ -d "$wt" ] && [ "$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null)" = "build/$id" ]; }; then
    if ! out="$(git -C "$repo" worktree add --no-track -b "build/$id" "$wt" "$BASE" 2>&1)"; then
      echo "not launched: $id: worktree add failed"
      printf '%s\n' "$out"
      echo "Show the user git's error above, ask them to fix it and /delegate again."
      stop_launch "$id" "worktree add failed" "worktree add failed" "fix the worktree"
      return 1
    fi
  fi
  out="$(bash "$HERE/worktree-setup.sh" "$repo" "$wt" "$log" 2>&1)" || rc=1
  if [ "$rc" -eq 0 ] && [ "$out" = "setup: none" ] && [ -n "$S_SETUP" ]; then
    run_setup "$repo" "$wt" "$log" "$S_SETUP"; rc=$?
    if [ "$rc" -eq 0 ]; then
      out="setup: ok ($S_SETUP)"
    else
      out="$(echo "setup: failed (exit $rc, $S_SETUP)"; tail -n 20 "$log")"
      rc=1
    fi
  fi
  record_decision "$DD/$id/task.md" "- Intake: $(printf '%s\n' "$out" | grep -m 1 '^setup:')"
  [ "$rc" -ne 0 ] || return 0
  echo "not launched: $id: worktree setup failed"
  printf '%s\n' "$out"
  echo "Show the user the output above (full log: $log), ask them to fix it and /delegate again."
  stop_launch "$id" "worktree setup failed" "worktree setup failed" "fix the repo's setup"
  return 1
}

watcher_state() { hc_leads get delegation-watch --json 2>/dev/null | jq -r '.state // "missing"' 2>/dev/null; }

watcher_line() {
  printf 'HC_SESSION="$(bash %q)" %s run --bg --no-parent --name delegation-watch bash %q\n' \
    "$HERE/hc-session.sh" "$CLI" "$HERE/delegation-watch.sh"
}

# Every lead is launched as the watcher's child, so it must be live first. --no-parent: its exit note would
# otherwise land in this session. A live one reloads itself when its code changes: never restart it.
ensure_watcher() {
  local out i
  [ "$(watcher_state)" != live ] || return 0
  out="$(hc_leads run --bg --no-parent --name delegation-watch bash "$HERE/delegation-watch.sh" 2>&1)" \
    || { printf '%s\n' "$out"; return 1; }
  for i in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(watcher_state)" != live ] || return 0
    sleep 0.5
  done
  echo "delegation-watch did not come up"
  return 1
}

old_watcher_hint() {
  [ "$HARLO_LEADS_SESSION" != default ] || return 0
  [ "$(HARLO_LEADS_SESSION=default watcher_state)" = live ] || return 0
  echo "- an old delegation-watch from before the leads session runs in the default session; it cannot reload itself and can send false 'dead:' pings. Tell the user once; once no legacy task (task.md without Ping-session:) is active, the user can stop it with: HC_SESSION=default $CLI kill delegation-watch (never kill it yourself)"
}

# The lines the user can retry a failed launch with. Args: <id> <launch line> [<watcher line>]
retry_lines() {
  echo "Show the user the error above and these lines to retry (leave task.md as it is):"
  [ -z "${3:-}" ] || printf '%s\n' "$3"
  printf 'bash %q %q || exit 1\n' "$HERE/pin.sh" "$DD/$1"
  printf '%s\n' "$2"
}

# Args: <id>
start_one() {
  local id="$1" tdir="$DD/$1" md="$DD/$1/task.md" status nowf type repo="" wt line out rc warnings="" node=""
  [ -f "$md" ] || { echo "not launched: $id: no task.md at $md"; return 1; }
  status="$(task_field "$md" Status)"; nowf="$(task_field "$md" Now)"
  case "$status:$nowf" in
    launching:*|"paused:can't launch"*) ;;
    done:*"declined, never launched"|done:*cancelled*) echo "not launched: $id: it is $nowf"; return 1 ;;
    done:*"never launched") ;;
    queued:*)
      out="$(task_field "$md" After)"
      if [ "$out" = - ]; then out="a lead slot is free"; else out="$out is done"; fi
      echo "$id is queued: the watcher starts it once $out"; return 0 ;;
    *) echo "not launched: $id: Status is $status, only a launching task (or a retry of a failed one) is started"; return 1 ;;
  esac
  type="$(task_field "$md" Type)"
  if [ "$type" = build ]; then
    repo="$(task_field "$md" Repo)"; wt="$(task_field "$md" Worktree)"
  fi
  [ -s "$tdir/goal.txt" ] || { echo "not launched: $id: no goal.txt (run intake.sh update $id)"; return 1; }
  check_start_trust "$id" "$repo" || return 1
  if [ -n "$repo" ]; then
    prepare_worktree "$id" "$repo" "$wt" || return 1
    warnings="$(warnings_of "$repo")"
    node_env "$repo"; node="$NODE_ENV"
  fi
  [ "$status" = launching ] || set_status "$md" "Status: launching | Now: setting up | Next: launch | Blocked on: -"
  line="$(live_launch_line "$id" "$type" "$node")"

  if [ -z "$WATCHER_OK" ]; then
    if ! out="$(ensure_watcher)"; then
      echo "launch failed: $id: the watcher did not start"
      printf '%s\n' "$out"
      retry_lines "$id" "$line" "$(watcher_line)"
      chain_hint "$id"
      return 1
    fi
    WATCHER_OK=yes
  fi
  # the pin: the task's own copy of this folder; a restart or a successor reuses it
  if ! out="$(bash "$HERE/pin.sh" "$tdir" 2>&1)"; then
    echo "launch failed: $id: could not pin the harness; do not run the launch line without it"
    printf '%s\n' "$out"
    retry_lines "$id" "$line"
    chain_hint "$id"
    return 1
  fi
  out="$(DELEGATIONS_DIR="$DD" bash -c "$line" 2>&1)"; rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "launch failed: $id: $CLI run exit $rc"
    printf '%s\n' "$out"
    retry_lines "$id" "$line"
    chain_hint "$id"
    return 1
  fi
  # the terminal is up: the board and the watcher judge it as a lead from here on
  set_status "$md" "Status: plan | Now: lead starting | Next: plan | Blocked on: -"
  # a live terminal is not enough: a lead stopped at a dialog is live too
  if ! out="$(DELEGATIONS_DIR="$DD" bash "$HERE/launch-checks.sh" started "t-$id" 2>&1)"; then
    echo "launch failed: $id: the lead did not start"
    printf '%s\n' "$out"
    case "$out" in
      *"terminal live"*)
        echo "The terminal is up, so its name is taken: give the user no lines to retry. Show them the output above; they can look and answer there with: HC_SESSION=$HARLO_LEADS_SESSION $CLI attach t-$id"
        echo "Never answer a dialog on the lead's screen and never kill its terminal: both are the user's. Leave task.md as it is." ;;
      *)
        echo "The screen above shows why it exited."
        retry_lines "$id" "$line" ;;
    esac
    chain_hint "$id"
    return 1
  fi
  if [ -z "$HINTED" ]; then
    out="$(old_watcher_hint)"
    [ -z "$out" ] || warnings="$warnings${warnings:+$'\n'}$out"
    HINTED=yes
  fi
  print_block "$tdir" "$warnings"
}

cmd_start() {
  local ids="" id rc=0
  S_BASE="" S_SETUP="" MAIN_DONE="" WATCHER_OK="" HINTED="" BASE=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --base) [ $# -ge 2 ] || usage "--base needs a value"; S_BASE="$2"; shift 2 ;;
      --setup) [ $# -ge 2 ] || usage "--setup needs a value"; S_SETUP="$2"; shift 2 ;;
      -*) usage "unknown option $1" ;;
      *) check_id "$1"; ids="$ids $1"; shift ;;
    esac
  done
  [ -n "$ids" ] || usage "start needs a task id"
  trap 'on_signal 15' TERM; trap 'on_signal 2' INT; trap 'on_signal 1' HUP
  for id in $ids; do start_one "$id" || rc=1; done
  return "$rc"
}

# ---- small ones ------------------------------------------------------------------------
cmd_decline() {
  [ $# -eq 1 ] || usage "decline <id>"
  check_id "$1"
  local md="$DD/$1/task.md"
  [ -f "$md" ] || refuse "no task.md at $md"
  case "$(task_field "$md" Status)" in
    launching|queued|paused|done) ;;
    *) refuse "task $1 has a lead (Status $(task_field "$md" Status)): nothing written" ;;
  esac
  set_status "$md" "Status: done | Now: declined, never launched | Next: - | Blocked on: -"
  echo "declined: $1"
  chain_hint "$1"
}

cmd_cancel_chain() {
  [ $# -eq 1 ] || usage "cancel-chain <first id>"
  check_id "$1"
  local id ids
  ids="$(queued_behind "$1" "$DD")"
  [ -n "$ids" ] || { echo "no queued task behind $1"; return 0; }
  for id in $ids; do
    set_status "$DD/$id/task.md" "Status: done | Now: cancelled, $1 never launched | Next: - | Blocked on: -"
    echo "cancelled: $id"
  done
}

cmd_launch_line() {
  [ $# -eq 2 ] || usage "launch-line <id> research|build"
  case "$2" in research|build) ;; *) usage "launch-line <id> research|build" ;; esac
  check_id "$1"
  local repo node=""
  if [ "$2" = build ] && [ -f "$DD/$1/task.md" ]; then
    repo="$(task_field "$DD/$1/task.md" Repo)"
    [ ! -d "$repo" ] || { node_env "$repo"; node="$NODE_ENV"; }
  fi
  live_launch_line "$1" "$2" "$node"
}

intake_main() {
  local cmd="${1:-}"
  [ $# -gt 0 ] && shift
  DD="$(delegations_dir)"
  TMPD="$(mktemp -d "${TMPDIR:-/tmp}/intake.XXXXXX")" || refuse "cannot make a temp folder"
  trap 'rm -rf "$TMPD"' EXIT
  case "$cmd" in
    new|update) [ $# -ge 1 ] || usage "$cmd needs a task id"; write_task "$cmd" "$@" ;;
    start) cmd_start "$@" ;;
    decline) cmd_decline "$@" ;;
    cancel-chain) cmd_cancel_chain "$@" ;;
    launch-line) cmd_launch_line "$@" ;;
    *) usage ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  intake_main "$@"
fi
