#!/bin/bash
#
# intake.sh — the mechanical steps of /delegate: write a task (task.md, goal.txt, findings.md, a queued
# task's launch.sh) and start its lead.
#
#   intake.sh new <id> --type research|build [options] < contract
#   intake.sh update <id> [same options] < partial contract (or nothing)
#   intake.sh start <id>... [--base <ref>] [--setup "<cmd>"] [--only-setup]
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
# Delegations folder: ${DELEGATIONS_DIR:-$HOME/.harlo/delegations}, an absolute path.
# Exit 0 ok, 1 refused or failed (the output says what to do), 2 usage.
# Sourcing this file only defines functions; intake_main runs only when executed.

set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# task_field, pred_ids, write_atomic, the hc session and the watcher checks
. "$HERE/hc-session.sh" || exit 1
# report_setup, for a --setup command. Its main() is not used.
. "$HERE/worktree-setup.sh" || exit 1
# timeline_sync
. "$HERE/timeline.sh" || exit 1

CLI="hc"   # test-hc-session.sh forbids a bare call in this folder; the texts below only name the command
# Kept literal in the launch lines: they expand in the shell that runs them.
DELEG_EXPR='${DELEGATIONS_DIR:-$HOME/.harlo/delegations}'
LIVE_SKILL_EXPR='$HOME/.claude/skills/delegate'   # for launch.sh, which runs later, outside the skill
SEND_PREFIX="report ready, then only this, once, after the refuter's PASS: "
SEND_SUFFIX=". Publish nothing else; send only the pings to me."

usage() {
  [ -z "${1:-}" ] || echo "intake: $1" >&2
  echo "usage: intake.sh new <id> --type research|build [--repo p] [--after id] [--setup cmd] [--meeting yes|no] [--cap n] [--ticket KEY] [--send action] [--unblocks id] [--pause now --next next] < contract | update <id> [same options] < contract | start <id>... [--base ref] [--setup cmd] [--only-setup] | decline <id> | cancel-chain <id> | launch-line <id> research|build" >&2
  exit 2
}
refuse() { echo "intake: $1" >&2; exit 1; }
now() { date '+%Y-%m-%d %H:%M'; }
headless() { [ -n "${HARLO_PING:-}" ]; }

# ---- pure text ---------------------------------------------------------------------
# Placeholders are replaced in unquoted assignments with a quoted value: bash 3.2 and 5 then both take it
# as plain text.
# The /goal of a task. A chained build (<pred>) rebases onto the predecessor's branch; a research send
# action changes the `Stop at:` and `Done means:` lines. Args: <type> <id> <delegations folder> <pred|""> <send|"">
goal_text() {
  local text
  text="$(cat "$HERE/goal-$1.txt")" || return 1
  text=${text//"<id>"/"$2"}
  text=${text//"<delegations folder>"/"$3"}
  [ -z "$4" ] || text=${text//"rebased onto local main"/"rebased onto build/$4"}
  printf '%s\n' "$text" | LC_ALL=C SEND="${5:+$SEND_PREFIX$5$SEND_SUFFIX}" awk '
    ENVIRON["SEND"] != "" && /^Stop at: / { $0 = "Stop at: " ENVIRON["SEND"] }
    ENVIRON["SEND"] != "" && /^Done means: / { sub(/\.$/, ""); $0 = $0 "; the Stop at action\047s link or output is quoted, or why it was not done (condition not met, or no PASS)" }
    { print }'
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
#   --permission-mode auto              nobody watches the lead, and the machine's own default mode may ask
#   --settings <harness>/...            the lead's own settings and hooks, the user's personal setup switched off
#   --cwd <worktree> (build)            the repo's .claude settings and hooks load only from the cwd
#   --add-dir=<task> (build)            task.md and reports stay writable; keep the `=` form and an absolute
#                                       path: `--add-dir <dir> "<goal>"` reads the goal as a second dir
# Args: <id> <type> <PATH="..." assignment|""> [<hc-session.sh path, as shell text; default: this folder's>]
launch_line() {
  local d="$DELEG_EXPR/$1" cwd add="" node="${3:+$3 }" session="${4:-$(printf '%q' "$HERE/hc-session.sh")}"
  cwd="$d"
  if [ "$2" = build ]; then cwd="$d/worktree"; add="--add-dir=\"$d\" "; fi
  printf 'HC_SESSION="$(bash %s)" %s run --bg --outlive-parent --parent delegation-watch --name t-%s --label task=%s --label role=lead --label type=%s --cwd "%s" env %sHARLO_DELEGATE="%s/harness" HARLO_LEAD=t-%s GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="%s/harness/git-hooks" claude --agent lead --permission-mode %s --settings "%s/harness/lead-settings.json" %s"$(cat "%s/goal.txt")"\n' \
    "$session" "$CLI" "$1" "$1" "$2" "$cwd" "$node" "$d" "$1" "$d" "$HARLO_PERMISSION_MODE" "$d" "$add" "$d"
}

# The `## Restart` command: task-template.md's line of this type, filled. Args: <type> <id> <dir> <node env|"">
restart_line() {
  local line
  line="$(grep -e "--label type=$1 .*--agent lead" "$HERE/task-template.md")"
  [ -z "$4" ] || line="${line%% env *} env $4 ${line#* env }"
  line=${line//"<delegations folder>"/"$3"}
  line=${line//"<id>"/"$2"}
  printf '%s' "$line"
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
# Which lines split: in a task.md every `## ` line, in a contract only the exact contract headings (and
# `## Answer` for update). The user's words (Goal, Answer) run to the last `## Done when` after them, so their
# own headings stay theirs. Args: <file|-> <out folder> <task|new|update>
split_sections() {
  mkdir -p "$2" && : > "$2/names" && : > "$2/head" || return 1
  LC_ALL=C MODE="$3" OUT="$2" awk '
    { L[NR] = $0
      if ($0 == "## Done when") dw = NR
      if ($0 == "## Inputs") inputs = NR }
    function is_heading(s) {
      if (ENVIRON["MODE"] == "task") return s ~ /^## /
      if (s == "## Answer") return ENVIRON["MODE"] == "update"
      return s == "## Goal (the user\047s words)" || s == "## Done when" || s == "## Done means" || s == "## Decisions I made" || s == "## Findings" || s == "## Open questions (need you)"
    }
    # an `## Inputs` of task.md: only `- ` lines and blanks up to Done when
    function inputs_block(i,   j) {
      for (j = i + 1; j < dw; j++) if (L[j] != "" && L[j] !~ /^- /) return 0
      return 1
    }
    END {
      end = dw ? dw : (ENVIRON["MODE"] == "task" ? inputs : 0)
      out = ENVIRON["OUT"]; f = out "/head"
      for (i = 1; i <= NR; i++) {
        s = L[i]
        if (!is_heading(s) || (user && i < end && !(ENVIRON["MODE"] == "task" && s == "## Inputs" && inputs_block(i)))) {
          print s >> f; continue
        }
        user = (s == "## Goal (the user\047s words)" || s == "## Answer")
        # the slug: goal, done_when, done_means, decisions, open_questions, stop, restart, ...
        sub(/^## /, "", s); sub(/ \(the user.s words\)$| I made$| \(need you\)$| point$/, "", s)
        s = tolower(s); gsub(/[^a-z0-9]/, "_", s)
        close(f); f = out "/" s
        if (!(s in seen)) { seen[s] = 1; print s " " L[i] > (out "/names"); printf "" > f; close(f) }
      }
    }' "$1"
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
set_body() { { trimmed "$1"; echo; } > "$2.new" && mv "$2.new" "$2"; }

# Appends the new lines to a section, after what it holds. Args: <file with the lines> <body file> [<separator blank: yes>]
append_body() {
  { trimmed "$2"; [ -z "${3:-}" ] || ! has_text "$2" || echo; trimmed "$1"; echo; } > "$2.new" && mv "$2.new" "$2"
}

# The empty task.md body of one type, parsed, from task-template.md: sections the intake fills are blank, the
# notes a lead or the user needs stay, research has no build sections. Args: <type> <out folder> [<inputs file>]
skeleton() {
  local inputs=""
  [ ! -f "${3:-}" ] || inputs=yes
  LC_ALL=C TYPE="$1" INPUTS="$inputs" awk '
    /^## / {
      sec = $0
      skip = ENVIRON["TYPE"] == "research" && /^## (Scoped checks|Full check|Escapes)$/
      blank = /^## (Goal|Done when|Stop point|Open questions)/
      if (!skip) print
      if (blank || (sec == "## Done means" && ENVIRON["TYPE"] != "build")) print ""
      if (ENVIRON["INPUTS"] && /^## Goal/) print "## Inputs"
      next
    }
    !sec || skip || blank { next }
    sec == "## Done means" && !(ENVIRON["TYPE"] == "build" && /^\(build only/) { next }
    sec == "## Restart" { if (/^\(only if/) print $0 "\n"; next }
    { print }' "$HERE/task-template.md" > "$TMPD/skeleton" || return 1
  split_sections "$TMPD/skeleton" "$2" task
  [ -z "$inputs" ] || cp "$3" "$2/inputs"
}

# ---- files ---------------------------------------------------------------------------
# The cleanup of a task that ended before it ran. The end stands whatever it says, so it is only reported:
# what it left, or why it did not run. Args: <id>
clean_up() {
  local out
  if out="$(DELEGATIONS_DIR="$DD" bash "$HERE/cleanup.sh" run "$1" 2>&1)"; then
    printf '%s\n' "$out" | grep '^left: '
  else
    printf 'cleanup of %s did not run, the next sweep tries again: %s\n' "$1" "$out"
  fi
  return 0
}

# task-field.sh prints why it wrote nothing; then there is nothing to go on with.
field_edit() { bash "$HERE/task-field.sh" "$@" || exit 1; }

# Args: <task.md> <whole Status line without the time>
set_status() { field_edit set-line "$1" Status "$2 | Updated: $(now)"; }

FINDINGS_HINT='(each [cN] finding that artifacts/report.md does not cite, one line, starting with its [cN], then the reason; a research finding is one line `- [cN] <claim> source: <url> quote: "<verbatim text>"`)'

# findings.md: written when missing (split.sh writes none, and the lead needs it); update adds its lines above the `not used` section.
# Args: <file> <id> <lines file> <new|update>
write_findings() {
  local at
  if [ -f "$1" ] && ! has_text "$3"; then
    return 0
  elif [ "$4" = update ] && [ -f "$1" ]; then
    at="$(grep -n '^## Findings not used (why)' "$1" | tail -n 1 | cut -d: -f1)"
    : "${at:=$(( $(wc -l < "$1") + 1 ))}"   # no such heading: at the end, never lose what is there
    head -n $((at - 1)) "$1" > "$TMPD/above"
    { trimmed "$TMPD/above"; trimmed "$3"; echo; tail -n +"$at" "$1"; } | write_atomic "$1"
  else
    { printf '# %s findings\n\n' "$2"
      ! has_text "$3" || { trimmed "$3"; echo; }
      printf '## Findings not used (why)\n%s\n' "$FINDINGS_HINT"; } | write_atomic "$1"
  fi
}

# ---- repo scan and node ----------------------------------------------------------------
# The PATH="..." of the repo's Node, or nothing; its warning is kept for repo_scan. Args: <repo>
node_path() { bash "$HERE/node-path.sh" "$1" 2>"$TMPD/node.err"; }

# One line per thing in the repo's Claude setup that could hinder a lead, after node_path's warning; the model
# judges them. Args: <repo>
repo_scan() {
  local f j name
  [ ! -s "$TMPD/node.err" ] || echo "- $(cat "$TMPD/node.err")"
  for f in settings.json settings.local.json; do
    j="$(jq -c '{deny: .permissions.deny, ask: .permissions.ask, stop: .hooks.Stop} | with_entries(select(.value != null and .value != []))' "$1/.claude/$f" 2>/dev/null)" \
      || { [ ! -e "$1/.claude/$f" ] || echo "- .claude/$f: not valid JSON, read it yourself for deny, ask and Stop entries"; continue; }
    [ "$j" = "{}" ] || echo "- .claude/$f: $j (warn the user if a rule or hook could block $CLI, writes under ~/.harlo, or git)"
  done
  find "$1/.claude/agents" -name '*.md' 2>/dev/null | sort | while IFS= read -r f; do
    name="$(awk '/^name:/ { sub(/^name:[ \t]*/, ""); gsub(/["\047 \t\r]/, ""); print; exit }' "$f")"
    case "$name" in
      lead|implementor|verifier|reviewer|refuter|researcher) echo "- ${f#"$1/"}: the repo agent '$name' shadows harlo's $name" ;;
    esac
  done
}

print_block() { # <task dir> <warnings>
  [ -z "$2" ] || printf 'warnings:\n%s\n' "$2"
  echo "--- show the user verbatim ---"
  bash "$HERE/info-block.sh" "$1"
}

# ---- new and update -------------------------------------------------------------------
parse_options() {
  O_type="" O_repo="" O_after="" O_setup="" O_meeting="" O_cap="" O_ticket="" O_send="" O_no_send="" O_unblocks="" O_pause="" O_next=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --no-send) O_no_send=yes; shift ;;
      --type|--repo|--after|--setup|--meeting|--cap|--ticket|--send|--unblocks|--pause|--next)
        [ $# -ge 2 ] && [ -n "$2" ] || usage "$1 needs a value"
        printf -v "O_${1#--}" '%s' "$2"; shift 2 ;;
      *) usage "unknown option $1" ;;
    esac
  done
  case "$O_type" in ""|research|build) ;; *) usage "only research and build are supported for now (got '$O_type'); tell the user that and stop" ;; esac
  [ -z "$O_ticket" ] || [[ "$O_ticket" =~ ^[A-Z][A-Z0-9_]+-[0-9]+$ ]] || usage "--ticket takes a Jira key like ABC-12"
  # as the header holds it: `-`, or ids joined by `, `
  O_after="${O_after// /}"; O_after="${O_after//,/, }"
}

# A hand run picks its own id: <r|b>-<MMDD>-<slug>, slug at most 19 characters (plus a -2..-9 collision
# suffix), so the longest lead name t-<id>-<n> fits hc's 32. Args: <id> <type>
check_hand_id() {
  local prefix=r slug base n=2
  [ "$2" = build ] && prefix=b
  [[ "$1" =~ ^$prefix-[0-9]{4}-[a-z0-9][a-z0-9_-]*$ ]] \
    || refuse "a $2 task id is $prefix-<MMDD>-<slug> (lowercase words joined by -), got '$1'"
  slug="${1:7}"; slug="${slug%-[2-9]}"
  [ "${#slug}" -le 19 ] || refuse "the slug '$slug' is over 19 characters: the lead name would not fit hc's 32"
  [ -f "$DD/$1/task.md" ] || return 0
  base="${1%-[2-9]}"
  while [ -e "$DD/$base-$n" ]; do n=$((n + 1)); done
  refuse "task $1 already exists; the next free id is $base-$n"
}

# Refuses a task that has, or had, a lead. Args: <id> <status> <now>
check_no_lead() {
  case "$2:$3" in
    launching:*|queued:*|"paused:intake question"|"paused:can't launch"*|done:*"never launched") ;;
    *) refuse "task $1 is Status: $2 | Now: $3. A lead owns a running task's files: two writers break resume. Nothing written" ;;
  esac
}

# The head of a new task.md. `launching`: no lead terminal exists yet, so the board shows it as setting up and the
# watcher skips it. Created: the board's total time counts from it. Ping, Ping-session: read only by ping.sh. Args: <id> <title> <type> <ping target> <ping session>
new_head() {
  printf '# %s %s\n\n' "$1" "$2"
  printf 'Status: launching | Now: setting up | Next: launch | Blocked on: - | Updated: %s\n' "$(now)"
  printf 'Type: %s | Iteration: 0/8 | Lead: t-%s | Ping: %s | Ping-session: %s | Meeting: auto | Created: %s\n' \
    "$3" "$1" "$4" "$5" "$(now)"
  printf 'Repo: - | Worktree: -\n\n'
}

# Applies the options to the head of task.md. Args: <head file> <id> <type>
edit_head() {
  local head="$1" repo after wt="-"
  [ -z "$O_type" ] || field_edit set "$head" Type "$3"
  [ -z "$O_meeting" ] || field_edit set "$head" Meeting "$O_meeting"
  [ -z "$O_cap" ] || field_edit set "$head" Iteration "0/$O_cap"   # no lead has run yet
  repo="$(task_field "$head" Repo)"
  if [ -n "$O_repo" ]; then
    # any folder, as request.sh takes one: absolute, the git top level when it is in a repo
    repo="$(cd "$O_repo" 2>/dev/null && pwd)" || refuse "no repo folder at '$O_repo'"
    repo="$(git -C "$repo" rev-parse --show-toplevel 2>/dev/null || printf '%s\n' "$repo")"
  fi
  after="${O_after:-$(task_field "$head" After)}"
  [ "$3" = build ] && [ "${repo:--}" != - ] && wt="$DD/$2/worktree"
  field_edit set-line "$head" Repo "Repo: ${repo:--} | Worktree: $wt${after:+ | After: $after}"
  if [ -n "$O_ticket" ]; then
    T="Ticket: jira $O_ticket" awk '/^Ticket:/ { next } { print } /^Repo:/ { print ENVIRON["T"] }' "$head" > "$head.new" && mv "$head.new" "$head"
  fi
}

# `Blocked by: <new id>` in the task this one unblocks, and the decision that says what happened.
# Args: <new id> <task id> <delegations folder>
unblock() {
  local md="$3/$2/task.md" decision
  if [ ! -f "$md" ]; then
    decision="- Intake: the task to unblock, $2 is gone: no Blocked by written there"
  elif [ "$(task_field "$md" Status)" != paused ]; then
    decision="- Intake: the task to unblock, $2 is not paused now: no Blocked by written there"
  else
    field_edit put-line "$md" "Blocked by" "Blocked by: $1"   # `On unblock:` stays; a missing one means ask
    decision="- Intake: this task unblocks $2, wrote Blocked by: $1 there"
  fi
  record_decision "$3/$1/task.md" "$decision"
}

# Writes launch.sh of a queued task; the watcher runs it from its own cwd once the predecessors are done.
# The setup line is --setup, else the one an earlier launch.sh has. Args: <task dir> <id> <type> <node env|"">
write_launch_sh() {
  local f="$1/launch.sh" setup="$O_setup"
  [ -n "$setup" ] || [ ! -f "$f" ] || setup="$(awk '/skills\/delegate\/pin\.sh/ { exit } !/^cd "/' "$f")"
  {
    if [ "$3" = build ]; then
      printf 'cd "%s/%s/worktree" || exit 1\n' "$DELEG_EXPR" "$2"
      [ -z "$setup" ] || printf '%s\n' "$setup"
    fi
    # the pin runs when the task starts, not at intake
    printf 'bash "%s/pin.sh" "%s/%s" || exit 1\n' "$LIVE_SKILL_EXPR" "$DELEG_EXPR" "$2"
    launch_line "$2" "$3" "$4" "\"$LIVE_SKILL_EXPR/hc-session.sh\""
  } | write_atomic "$f"
}

# A split unit has only split.sh's header, and a changed type needs the other sections: the new type's
# template with the old head, Goal, Inputs and decisions. Done when and Done means come with the contract.
# Args: <parsed old> <type> <out folder>
rebuild() {
  skeleton "$2" "$3" "$1/inputs" || return 1
  cp "$1/head" "$3/head"
  set_body "$1/goal" "$3/goal"
  grep -v '^(if a meeting' "$1/decisions" 2>/dev/null > "$TMPD/decided"
  append_body "$TMPD/decided" "$3/decisions"
}

# A new Done means table; the template's note below it stays. Args: <table file> <body file>
set_table() {
  { trimmed "$1"; echo; grep '^(build' "$2"; } > "$2.new"
  mv "$2.new" "$2"
}

# Args: new|update <id> [options]
write_task() {
  local mode="$1" id="$2"; shift 2
  parse_options "$@"
  local tdir="$DD/$id" md="$DD/$id/task.md" c="$TMPD/contract" t="$TMPD/task"
  local type old_type title old_status="" old_now="" target session repo after queued="" pred="" send="" status goal asked="" node="" warnings=""

  split_sections - "$c" "$mode"   # the contract on stdin
  title="$(awk 'NF { if (sub(/^# +/, "")) print; exit }' "$c/head")"
  [ -z "$(awk 'NF { n++; if (n > 1 || $0 !~ /^# /) print }' "$c/head")" ] \
    || refuse "text outside a section; the headings must be exactly: ## Goal (the user's words), ## Done when, ## Done means, ## Decisions I made, ## Findings, ## Open questions (need you)$([ "$mode" = update ] && echo ', ## Answer')"

  if [ "$mode" = new ]; then
    [ -n "$O_type" ] || usage "new needs --type research|build"
    type="$O_type"
    headless || check_hand_id "$id" "$type"
    [ -n "$title" ] || refuse "the contract starts with a '# <title>' line"
    has_text "$c/goal" || refuse "the contract needs a ## Goal (the user's words) section"
    if headless; then
      target="$HARLO_PING"; session="$HARLO_LEADS_SESSION"
    else
      target="${HC_TERMINAL_ID:-}"; session="${HC_SESSION:-default}"
      [ -n "$target" ] || refuse "HC_TERMINAL_ID is empty: tell the user /delegate must run inside an hc terminal, and stop (without it the lead has nowhere to send the done ping)"
    fi
    skeleton "$type" "$t" || refuse "cannot read task-template.md"
    new_head "$id" "$title" "$type" "$target" "$session" > "$t/head"
  else
    [ -f "$md" ] || refuse "no task.md at $md (use new)"
    old_status="$(task_field "$md" Status)"; old_now="$(task_field "$md" Now)"
    check_no_lead "$id" "$old_status" "$old_now"
    split_sections "$md" "$TMPD/old" task
    old_type="$(task_field "$TMPD/old/head" Type)"
    type="${O_type:-$old_type}"
    if [ -f "$TMPD/old/done_when" ] && [ "$type" = "$old_type" ]; then
      t="$TMPD/old"
    else
      rebuild "$TMPD/old" "$type" "$t" || refuse "cannot rebuild $md"
    fi
    # the send action stays unless an option changes it
    send="$(trimmed "$TMPD/old/stop")"
    case "$send" in "$SEND_PREFIX"*"$SEND_SUFFIX") send="${send#"$SEND_PREFIX"}"; send="${send%"$SEND_SUFFIX"}" ;; *) send="" ;; esac
  fi
  send="${O_send:-$send}"
  [ -z "$O_no_send" ] || send=""
  if [ "$type" = build ]; then
    [ -z "$O_send" ] || usage "--send is for research; a build stops at the commit"
    send=""
  fi
  local pre
  [ "${O_after:--}" = - ] || for pre in ${O_after//,/ }; do
    [ -f "$DD/$pre/task.md" ] || refuse "--after $pre: no such task ($DD/$pre/task.md); create the predecessor first"
  done

  edit_head "$t/head" "$id" "$type"

  has_text "$c/goal" && set_body "$c/goal" "$t/goal"
  has_text "$c/answer" && append_body "$c/answer" "$t/goal" blank
  has_text "$c/done_when" && set_body "$c/done_when" "$t/done_when"
  has_text "$c/done_means" && set_table "$c/done_means" "$t/done_means"
  has_text "$c/decisions" && append_body "$c/decisions" "$t/decisions"
  if has_text "$c/open_questions"; then
    set_body "$c/open_questions" "$t/open_questions"; asked=yes
  elif [ "$old_status:$old_now" = "paused:intake question" ]; then
    echo > "$t/open_questions"
  fi

  # ---- what the task still needs
  repo="$(task_field "$t/head" Repo)"
  after="$(task_field "$t/head" After)"
  if [ -n "$O_pause" ]; then
    status="Status: paused | Now: $O_pause | Next: $O_next | Blocked on: -"
  elif [ -n "$asked" ]; then
    status="Status: paused | Now: intake question | Next: $(headless && echo "answer it on the board" || echo "answer it here") | Blocked on: -"
  else
    has_text "$t/done_when" || refuse "the contract needs a ## Done when section"
    grep -q '^|' "$t/done_means" || refuse "the contract needs a ## Done means section holding the table"
    if [ "$type" = build ] && [ "$repo" = - ]; then
      refuse "a build needs --repo <path>. None known: add a ## Open questions (need you) line 'Q: which repo? rec: <one>'; a hand run then asks the user"
    fi
    if [ -n "$after" ]; then
      queued=yes
      status="Status: queued | Now: waiting for ${after/#-/a lead slot} | Next: plan | Blocked on: $after"
      sed "/^Type:/s/| Lead: t-$id |/| Lead: |/" "$t/head" > "$t/head.new" && mv "$t/head.new" "$t/head"
    else
      status="Status: launching | Now: setting up | Next: launch | Blocked on: -"
    fi
  fi
  case "$old_status:$status" in
    queued:"Status: queued"*|launching:"Status: launching"*) ;;
    *) set_status "$t/head" "$status" ;;
  esac

  # ---- regenerated: goal, Stop point, Restart
  if [ "$type" = build ] && [ "$repo" != - ]; then
    pred="$(chain_pred "$t/head" "$DD")"
    node="$(node_path "$repo")"
  fi
  goal="$(goal_text "$type" "$id" "$DD" "$pred" "$send")" || refuse "cannot read goal-$type.txt"
  [ "$(printf '%s\n' "$goal" | wc -c)" -le 4000 ] \
    || refuse "goal.txt would be over 4,000 characters and /goal rejects longer conditions: shorten --send"
  stop_point "$type" "$id" "$pred" "$send" > "$TMPD/stop"
  set_body "$TMPD/stop" "$t/stop"
  { grep '^(only if' "$t/restart"; restart_line "$type" "$id" "$DD" "$node"; printf '\n\n'; } > "$TMPD/restart"
  cp "$TMPD/restart" "$t/restart"

  mkdir -p "$tdir" || refuse "cannot make $tdir"
  # the results go in artifacts/. Only for a new task: the lead of an older folder may run pinned scripts that
  # know only report.md at its top level
  [ "$mode" != new ] || mkdir -p "$tdir/artifacts" || refuse "cannot make $tdir/artifacts"
  # throwaway files go in tmp/, and cleanup.list names what the task makes elsewhere; only a task with a list is
  # swept. update makes them for a split unit, which has no lead yet
  mkdir -p "$tdir/tmp" && : >> "$tdir/cleanup.list" || refuse "cannot make $tdir/tmp and cleanup.list"
  write_findings "$tdir/findings.md" "$id" "$c/findings" "$mode" || refuse "cannot write findings.md"
  printf '%s\n' "$goal" | write_atomic "$tdir/goal.txt" || refuse "cannot write goal.txt"
  join_sections "$t" | write_atomic "$md" || refuse "cannot write $md"
  timeline_sync "$md"
  [ -z "$O_unblocks" ] || unblock "$id" "$O_unblocks" "$DD"

  echo "written: $md (${status%% | Next*})"
  case "$status" in
    "Status: paused"*) echo "paused: do not launch; $(headless && echo "end the intake" || echo "ask the user, then intake.sh update or decline")"; return 0 ;;
  esac
  local lint out
  if [ "$type" = build ]; then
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
  [ "$type" != build ] || warnings="$(repo_scan "$repo")"
  # only a live watcher starts it, and nothing else may be running
  out="$(ensure_watcher)" || warnings="$warnings
- the watcher did not start, so this task stays queued. Show the user this error and the line to run: $out; $(watcher_line)"
  print_block "$tdir" "$warnings"
}

# ---- start ---------------------------------------------------------------------------
# The queued tasks that wait, directly or through others, for <id>. Args: <id> <delegations folder>
queued_behind() {
  local found=" $1 " again=yes md id p
  while [ -n "$again" ]; do
    again=""
    for md in "$2"/*/task.md; do
      grep -qs '^Status: queued' "$md" || continue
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
    clean_up "$1"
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
  local out why
  case "$FETCHED" in
    *"|$2="*) BASE="${FETCHED##*"|$2="}"; BASE="${BASE%%|*}"; return 0 ;;
  esac
  if ! out="$(bash "$HERE/launch-checks.sh" main "$2" 2>&1)"; then
    echo "not launched: $1: origin not fetched"
    printf '%s\n' "$out"
    echo "Show the user git's fetch error above, ask them to fix it and /delegate again."
    why="$(printf '%s\n' "$out" | grep -m 1 '^fatal:' || printf '%s\n' "$out" | tail -n 1)"
    stop_launch "$1" "origin not fetched" "origin not fetched: $why" "fix the fetch of origin main"
    return 1
  fi
  BASE="$(printf '%s\n' "$out" | sed -n 's/^base: //p' | tail -n 1)"
  FETCHED="$FETCHED|$2=$BASE"
}

# Adds a decision line to task.md, once. Args: <task.md> <line>
record_decision() {
  split_sections "$1" "$TMPD/rec" task
  ! grep -qxF -e "$2" "$TMPD/rec/decisions" 2>/dev/null || return 0
  printf '%s\n' "$2" > "$TMPD/line"
  append_body "$TMPD/line" "$TMPD/rec/decisions"
  join_sections "$TMPD/rec" | write_atomic "$1"
}

# The worktree and its setup. Args: <id> <repo> <worktree>
prepare_worktree() {
  local id="$1" repo="$2" wt="$3" out rc=0 log="$DD/$1/setup.log" restored=""
  fetch_base "$id" "$repo" || return 1
  if [ "$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null)" != "build/$id" ]; then
    # a retry after a cleanup removed the checkout: it comes back from the branch, and is set up again
    if [ -f "$DD/$id/cleanup.md" ] && git -C "$repo" rev-parse -q --verify "refs/heads/build/$id" >/dev/null 2>&1; then
      restored=yes
      out="$(restore_worktree "$DD/$id" "$repo" "$wt" 2>&1)" || rc=1
    else
      out="$(git -C "$repo" worktree add --no-track -b "build/$id" "$wt" "${S_base:-$BASE}" 2>&1)" || rc=1
    fi
    if [ "$rc" -ne 0 ]; then
      echo "not launched: $id: worktree add failed"
      printf '%s\n' "$out"
      echo "Show the user git's error above, ask them to fix it and /delegate again."
      stop_launch "$id" "worktree add failed" "worktree add failed" "fix the worktree"
      return 1
    fi
  fi
  # done by an earlier --only-setup or try, unless the checkout is a new one
  [ -n "$restored" ] || ! grep -q '^- Intake: setup: ok (' "$DD/$id/task.md" || return 0
  out="$(bash "$HERE/worktree-setup.sh" "$repo" "$wt" "$log" 2>&1)" || rc=1
  if [ "$out" = "setup: none" ] && [ -n "$S_setup" ]; then
    report_setup "$repo" "$wt" "$log" "$S_setup" > "$TMPD/setup.out" 2>&1 || rc=1
    out="$(cat "$TMPD/setup.out")"
  fi
  record_decision "$DD/$id/task.md" "- Intake: $(printf '%s\n' "$out" | grep -m 1 '^setup:')"
  [ "$rc" -ne 0 ] || return 0
  echo "not launched: $id: worktree setup failed"
  printf '%s\n' "$out"
  echo "Show the user the output above (full log: $log), ask them to fix it and /delegate again."
  stop_launch "$id" "worktree setup failed" "worktree setup failed" "fix the repo's setup"
  return 1
}

watcher_line() {
  printf 'HC_SESSION="$(bash %q)" %s run --bg --no-parent --name delegation-watch bash %q\n' \
    "$HERE/hc-session.sh" "$CLI" "$HERE/delegation-watch.sh"
}

# Every lead is launched as the watcher's child, so it must be live first. --no-parent: its exit note would
# otherwise land in this session. A live one reloads itself when its code changes: never restart it.
ensure_watcher() {
  local out
  [ "$(watcher_state)" != live ] || return 0
  out="$(hc_leads run --bg --no-parent --name delegation-watch bash "$HERE/delegation-watch.sh" 2>&1)" \
    || { printf '%s\n' "$out"; return 1; }
  wait_watcher || { echo "delegation-watch did not come up"; return 1; }
}

old_watcher_hint() {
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
  local id="$1" tdir="$DD/$1" md="$DD/$1/task.md" status nowf type repo="" line out rc warnings="" node=""
  [ -f "$md" ] || { echo "not launched: $id: no task.md at $md"; return 1; }
  status="$(task_field "$md" Status)"; nowf="$(task_field "$md" Now)"
  case "$status:$nowf" in
    launching:*|"paused:can't launch"*) ;;
    done:*"declined, never launched"|done:*cancelled*) echo "not launched: $id: it is $nowf"; return 1 ;;
    done:*"never launched") ;;
    queued:*)
      out="$(task_field "$md" After) is done"
      echo "$id is queued: the watcher starts it once ${out/#- is done/a lead slot is free}"; return 0 ;;
    *) echo "not launched: $id: Status is $status, only a launching task (or a retry of a failed one) is started"; return 1 ;;
  esac
  type="$(task_field "$md" Type)"
  [ "$type" != build ] || repo="$(task_field "$md" Repo)"
  check_start_trust "$id" "$repo" || return 1
  if [ -n "$repo" ]; then
    prepare_worktree "$id" "$repo" "$(task_field "$md" Worktree)" || return 1
    [ -z "$S_only" ] || { echo "$id: worktree ready, $(sed -n 's/^- Intake: \(setup: .*\)/\1/p' "$md" | tail -n 1). Now: intake.sh start $id"; return 0; }
    node="$(node_path "$repo")"
  fi
  [ "$status" = launching ] || set_status "$md" "Status: launching | Now: setting up | Next: launch | Blocked on: -"
  line="$(launch_line "$id" "$type" "$node")"

  if ! out="$(ensure_watcher)"; then
    echo "launch failed: $id: the watcher did not start"
    printf '%s\n' "$out"
    retry_lines "$id" "$line" "$(watcher_line)"
    chain_hint "$id"
    return 1
  fi
  [ -n "$HINTED" ] || old_watcher_hint; HINTED=yes
  # the pin: the task's own copy of this folder; a restart or a successor reuses it
  if ! out="$(bash "$HERE/pin.sh" "$tdir" 2>&1)"; then
    echo "launch failed: $id: could not pin the harness; do not run the launch line without it"
    printf '%s\n' "$out"
    retry_lines "$id" "$line"
    chain_hint "$id"
    return 1
  fi
  out="$(bash -c "$line" 2>&1)"; rc=$?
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
  if ! out="$(bash "$HERE/launch-checks.sh" started "t-$id" 2>&1)"; then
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
  [ -z "$repo" ] || warnings="$(repo_scan "$repo")"
  print_block "$tdir" "$warnings"
}

cmd_start() {
  local id rc=0 ids=""
  S_base="" S_setup="" S_only="" FETCHED="" HINTED=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --base|--setup) [ $# -ge 2 ] || usage "$1 needs a value"; printf -v "S_${1#--}" '%s' "$2"; shift 2 ;;
      # a setup may take 540 s, so it gets a call of its own: with the launch it would pass the Bash tool's 600 s
      --only-setup) S_only=yes; shift ;;
      -*) usage "unknown option $1" ;;
      *) ids="$ids $1"; shift ;;
    esac
  done
  for id in $ids; do start_one "$id" || rc=1; done
  return "$rc"
}

# ---- small ones ------------------------------------------------------------------------
cmd_decline() { # <id>
  local md="$DD/$1/task.md"
  [ -f "$md" ] || refuse "no task.md at $md"
  check_no_lead "$1" "$(task_field "$md" Status)" "$(task_field "$md" Now)"
  set_status "$md" "Status: done | Now: declined, never launched | Next: - | Blocked on: -"
  echo "declined: $1"
  clean_up "$1"
  chain_hint "$1"
}

cmd_cancel_chain() { # <first id>
  local id ids
  ids="$(queued_behind "$1" "$DD")"
  [ -n "$ids" ] || { echo "no queued task behind $1"; return 0; }
  for id in $ids; do
    set_status "$DD/$id/task.md" "Status: done | Now: cancelled, $1 never launched | Next: - | Blocked on: -"
    echo "cancelled: $id"
    clean_up "$id"
  done
}

cmd_launch_line() { # <id> research|build
  local node=""
  [ "$2" != build ] || [ ! -f "$DD/$1/task.md" ] || node="$(node_path "$(task_field "$DD/$1/task.md" Repo)")"
  launch_line "$1" "$2" "$node"
}

intake_main() {
  local cmd="${1:-}"
  [ $# -ge 2 ] || usage   # every command takes at least one argument
  shift
  DD="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
  case "$DD" in /*) ;; *) DD="$PWD/$DD" ;; esac   # it goes into goal.txt, read from another cwd
  TMPD="$(mktemp -d "${TMPDIR:-/tmp}/intake.XXXXXX")" || refuse "cannot make a temp folder"
  trap 'rm -rf "$TMPD"' EXIT
  case "$cmd" in
    new|update) write_task "$cmd" "$@" ;;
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
