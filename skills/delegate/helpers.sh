#!/bin/bash
#
# helpers.sh — what a lead's helpers (subagents) do, so the watcher can wake an idle lead whose helper is
# stuck or forgot to report. The one home of the record format.
# Design: docs/delegation/long-running.md §3.6 (helper check).
#
#   helpers.sh record   hook of a lead session (lead-settings.json: PreToolUse, PostToolUse,
#                       PostToolUseFailure, SubagentStart, SubagentStop, UserPromptSubmit, Stop).
#                       Stdin is the hook JSON; env HARLO_LEAD, DELEGATIONS_DIR (default ~/.harlo/delegations).
#                       Always exits 0 and prints nothing: it never blocks or changes a tool call.
#
# Records, in <task dir>/helpers/<lead name>/ (so an earlier lead's helpers are never read), tab-separated,
# appended one line per write (several helpers write at once):
#   turn        `working`, or `idle <epoch>` (the lead's turn ended) and then one line per background
#               task still running: its id (a helper's agent id, a shell's task id)
#   <agent id>  name <type> <description>      the lead's Agent call returned
#               start <epoch>                  also when it is resumed
#               do <epoch> <tool_use_id> <tool> <description>
#               did <epoch> <tool_use_id> [<background task id>]     also when the call failed
#               stop <epoch>
# Only these fields of a hook input are stored: no command, output, prompt or transcript path.
#
# Sourcing this file only defines the functions (the watcher reads the records with helper_findings).

# timeline_go_on lives in timeline.sh.
HELPERS_DIR="${BASH_SOURCE[0]%/*}"
[ "$HELPERS_DIR" != "${BASH_SOURCE[0]}" ] || HELPERS_DIR=.
. "$HELPERS_DIR/timeline.sh" 2>/dev/null || timeline_go_on() { :; }

# ---- the hook ----------------------------------------------------------------------------------

# Prints the file to write (`turn` or an agent id) and then its record; nothing when the input is not recorded.
HELPER_RECORD_JQ='
def clean: if type == "string" then gsub("[[:cntrl:]]"; " ") | gsub("\""; "\u0027") | .[0:80] else "" end;
(now | floor) as $t
| (.agent_id // "") as $agent
| .hook_event_name as $event
| if $agent != "" then
    if (.agent_type // "") == "" or $agent == "turn" then empty   # an internal agent of Claude Code
    elif $event == "SubagentStart" then $agent, "start\t\($t)"
    elif $event == "SubagentStop" then $agent, "stop\t\($t)"
    elif $event == "PreToolUse" then
      $agent, "do\t\($t)\t\(.tool_use_id | clean)\t\(.tool_name | clean)\t\(.tool_input.description? // "" | clean)"
    elif $event == "PostToolUse" or $event == "PostToolUseFailure" then
      (.tool_response | .backgroundTaskId? // .taskId? // "" | clean) as $bg   # Bash, Monitor
      | $agent, "did\t\($t)\t\(.tool_use_id | clean)" + (if $bg == "" then "" else "\t\($bg)" end)
    else empty end
  elif $event == "Stop" then "turn", "idle\t\($t)", (.background_tasks[]?.id | clean)
  elif $event == "PostToolUse" and (.tool_name == "Agent" or .tool_name == "Task")
       and (.tool_response.agentId? // "") != "" then
    .tool_response.agentId, "name\t\(.tool_input.subagent_type | clean)\t\(.tool_input.description | clean)"
  elif $event == "PreToolUse" or $event == "PostToolUse" or $event == "PostToolUseFailure"
       or $event == "UserPromptSubmit" then "turn", "working"
  else empty end'

# True when <lead> is the Lead: of <task.md>. Plain bash: see lead-hooks.sh.
helper_lead_of() {
  local line lead
  [ -f "$1" ] || return 1
  while IFS= read -r line; do
    case "$line" in
      "## "*) return 1 ;;
      "Type:"*"| Lead: "*) lead="${line#*| Lead: }"; [ "${lead%%[ |]*}" = "$2" ]; return ;;
    esac
  done < "$1"
  return 1
}

# Prints the records folder of a lead (t-<id>, or t-<id>-<n> after a handoff), made on its first record.
helper_folder() {
  local dir="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}" lead="$1" id task
  case "$lead" in ''|*/*) return 1 ;; esac
  id="${lead#t-}"
  for task in "$dir/$id" "$dir/${id%-[0-9]*}"; do
    [ ! -d "$task/helpers/$lead" ] || { printf '%s\n' "$task/helpers/$lead"; return 0; }
  done
  for task in "$dir/$id" "$dir/${id%-[0-9]*}"; do
    helper_lead_of "$task/task.md" "$lead" || continue
    mkdir -p "$task/helpers/$lead" && printf '%s\n' "$task/helpers/$lead"
    return
  done
  return 1
}

# Records one hook input from stdin.
helper_record() {
  local folder out file record now="" input task
  folder="$(helper_folder "${HARLO_LEAD:-}")" || { cat >/dev/null; return 0; }
  task="${folder%/helpers/*}"
  if [ -e "$task/timeline.dialog" ]; then   # a permission dialog is open: the agent it stopped may work again
    input="$(cat)"
    timeline_go_on "$task" "$(jq -r '.agent_id // empty' <<< "$input")"
    out="$(jq -r "$HELPER_RECORD_JQ" <<< "$input")" || return 0
  else
    out="$(jq -r "$HELPER_RECORD_JQ")" || return 0
  fi
  case "$out" in *$'\n'*) ;; *) return 0 ;; esac
  file="${out%%$'\n'*}"
  record="${out#*$'\n'}"
  case "$file" in ''|*[!A-Za-z0-9_-]*) return 0 ;; esac
  if [ "$file" != turn ]; then
    printf '%s\n' "$record" >> "$folder/$file"
  elif [ "$record" != working ]; then
    printf '%s\n' "$record" > "$folder/turn"
  else
    [ ! -f "$folder/turn" ] || IFS= read -r now < "$folder/turn"
    [ "$now" = working ] || printf 'working\n' > "$folder/turn"
  fi
}

# ---- the reader --------------------------------------------------------------------------------

# Prints the wake-up message when a lead's records call for one, else nothing, and writes to <new said>
# what will have been said once it is sent (the caller moves it over <said> only after a send that worked).
# Pure: records, now, limits and the last wake-ups in. Nothing unless the lead's turn has ended. A helper
# is looked at while the lead's turn end lists it as running or it started since, or when it ended its turn
# without a report and the same holds for its own background command. Silent: no record for <silent min>, said again
# after twice the silence; long: active and started <long min> ago, said once per start.
# Args: <records dir> <now epoch> <silent min> <long min> <said file> <new said file>
# A said line: <agent id> <epoch of the last record> <seconds of silence said> <start epoch of the long finding>
helper_findings() {
  local dir="$1" said="$5" file files=()
  [ -f "$dir/turn" ] || return 0
  [ -f "$said" ] || said=/dev/null
  for file in "$dir"/*; do [ "$file" = "$dir/turn" ] || files+=("$file"); done
  [ -e "${files[0]:-}" ] || return 0
  awk -F'\t' -v now="$2" -v silentmin="$3" -v longmin="$4" -v turnfile="$dir/turn" -v saidfile="$said" -v newfile="$6" '
    function min(secs) { return int(secs / 60) }
    function call(a, i) { return tool[a, i] (desc[a, i] == "" ? "" : " \"" desc[a, i] "\"") }
    # the last call; a parallel one that began at most 10 s before it and still runs beats a finished one
    function action(a,    i, n) {
      n = calls[a]
      if (!((a, use[a, n]) in done)) return n
      for (i = n - 1; i >= 1; i--)
        if (!((a, use[a, i]) in done) && began[a, n] - began[a, i] <= 10) return i
      return n
    }
    function last_action(a,    i) {
      if (!calls[a]) return "no action yet"
      i = action(a)
      if ((a, use[a, i]) in done) return "last: " call(a, i)
      return "running: " call(a, i) " (" min(now - began[a, i]) " min)"
    }
    FILENAME == turnfile {
      if (FNR == 1) { idle = ($1 == "idle"); ended = $2 }
      else listed[$1] = 1
      next
    }
    FILENAME == saidfile { quiet[$1] = $2; after[$1] = $3; longsaid[$1] = $4; next }
    FNR == 1 { a = FILENAME; sub(/.*\//, "", a); order[++helpers] = a }
    $1 == "name" { type[a] = $2; what[a] = $3; next }
    $2 > last[a] + 0 { last[a] = $2 }
    $1 == "start" { state[a] = "start"; started[a] = $2; handback[a] = 0 }
    $1 == "stop" { state[a] = "stop" }
    $1 == "do" {
      n = ++calls[a]; began[a, n] = $2; use[a, n] = $3; tool[a, n] = $4; desc[a, n] = $5; byuse[a, $3] = n
      if ($4 == "SubagentHandback") handback[a] = 1
    }
    $1 == "did" { done[a, $3] = 1; if ($4 != "") { bgs[a]++; bg[a, bgs[a]] = $4; bgat[a, bgs[a]] = $2; bguse[a, bgs[a]] = $3 } }
    END {
      if (!idle) exit
      for (h = 1; h <= helpers; h++) {
        a = order[h]
        if (a in quiet) { said_quiet = quiet[a]; said_after = after[a]; said_long = longsaid[a] }
        else { said_quiet = "-"; said_after = 0; said_long = "-" }
        # out are helpers and commands the last turn end does not list, unless they started since: a helper that
        # goes on by itself, or stops to wait for its own command, gives the lead no turn and so no new list
        waits = ""
        if (state[a] == "stop" && !handback[a])
          for (i = 1; i <= bgs[a]; i++) if ((bg[a, i] in listed) || bgat[a, i] >= ended) waits = i
        runs = state[a] == "start" && ((a in listed) || started[a] >= ended)
        if (waits == "" && !runs) { keep(a); continue }
        silence = now - last[a]
        found = ""
        if (silence >= silentmin * 60) {
          if (said_quiet != last[a] "" || silence >= 2 * said_after) {
            said_quiet = last[a]; said_after = silence
            if (waits != "") {
              i = byuse[a, bguse[a, waits]]
              found = "ended its turn " min(silence) " min ago without a report and waits for its background command" (desc[a, i] == "" ? "" : " \"" desc[a, i] "\"")
            } else found = "has been silent for " min(silence) " min, " last_action(a)
          }
        } else if (waits == "" && now - started[a] >= longmin * 60 && said_long != started[a] "") {
          said_long = started[a]
          found = "has been running for " min(now - started[a]) " min, " last_action(a)
        }
        if (found != "") {
          who = type[a] == "" ? "Helper " substr(a, 1, 8) : toupper(substr(type[a], 1, 1)) substr(type[a], 2)
          if (what[a] != "") who = who " \"" what[a] "\""
          lines[++count] = who " " found "."
        }
        if (said_quiet != "-" || said_long != "-") print a "\t" said_quiet "\t" said_after "\t" said_long > newfile
      }
      if (!count) exit
      head = "From harlo, not the user: why are you idle?"
      ask = "Is there anything else you can do now?"
      if (count == 1) { print head " " lines[1] " Look at it first, then decide: wait, nudge or restart. " ask; exit }
      print head
      for (i = 1; i <= count; i++) print lines[i]
      print "Look at each one first, then decide: wait, nudge or restart. " ask
    }
    function keep(a) { if (a in quiet) print a "\t" quiet[a] "\t" after[a] "\t" longsaid[a] > newfile }
  ' "$dir/turn" "$said" "${files[@]}"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -u
  [ "${1:-}" = record ] || { echo "usage: helpers.sh record" >&2; exit 0; }
  # a hook: whatever fails, exit 0 and print nothing
  trap 'exit 0' EXIT
  exec >/dev/null 2>&1
  helper_record
fi
