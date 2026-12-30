#!/bin/bash
#
# scorecard.sh — a mechanical scorecard of one finished delegation, and a summary
# across many. No model calls: everything comes from task.md, checks.md, the diff
# and the Claude Code transcripts. Design: docs/delegation/long-running.md §3.7.
#
#   scorecard.sh <task dir> [--diff <file>] [--intake <jsonl>]
#       writes <task dir>/scorecard.md: a `| key | value |` table (fixed keys, one
#       per signal; a count's value starts with its number), then evidence lists.
#   scorecard.sh --agent-time <task dir>
#       adds or replaces only the `agent_seconds` row of an existing scorecard.md.
#   scorecard.sh --times <task dir>
#       replaces only the `lead_seconds` and `cycle_seconds` rows of an existing scorecard.md,
#       on an older one its `total_seconds` row.
#   scorecard.sh --summary [dir...]
#       prints one markdown row per task with a scorecard.md, plus recurrence and
#       totals lines. A dir is a task dir or a parent of task dirs; default
#       ${DELEGATIONS_DIR:-~/.harlo/delegations}. Reads only scorecard.md files.
#       The last column, `unusual`, is `-` or the reasons, `; `-joined, when any holds:
#       tokens_cache_read over 2x the median of the runs in the summary (only with at
#       least 3 runs having one), gate_runs over 4, a context_peak over 150000. A last
#       line, `Unusual runs: <task> (<reasons>), ...` (or `none`), lists them.
#
# Lead requests and context (run cost; method in docs/delegation/run-cost.md): a request
# is one message.id (Claude Code writes one transcript line per content block, so the
# lines of an id are gathered first). `lead_requests` counts the lead's main session
# files only, not subagents, summed over lead sessions; the classes are
# `lead_requests_bookkeeping` (every tool_use writes only task.md, findings.md or a
# verdict-*.md; `hc label` alone does not make it bookkeeping), `lead_requests_text_only`
# (no tool_use), `lead_requests_text_only_after_background` (a text-only request right
# after one with an Agent call that returned async, i.e. its tool_result says "Async
# agent launched", or a call with run_in_background true) and
# `lead_requests_multi_tool` (two or more tool_use blocks). `context_first` and
# `context_peak` are the context (cache read + cache create + input) of the first and
# of the highest request: `<max> (<role> <value>, ...)` for the lead, each role and the
# intake; a role with several agents shows the range min-max for first and the max for peak.
#
# Full check and escapes (build): `full_check_source` is verify (full.md `Source:` is
# `## Verify in CLAUDE.md`), lead (`## Full check in task.md`) or none (no full.md);
# `full_check_commands` counts the chosen commands, listed in the evidence: the
# `## Full check` lines of task.md (source lead), or the parts actually run, from the
# table of full.md (source verify, which overrides the lead's choice). `escapes`
# counts the lines of the `## Escapes` section of task.md, `- <pre-push|CI>: <what
# failed>`, one per failure the harness checks missed after the user landed and
# pushed; written by hand after the push, and scorecard.sh is re-run by hand then.
#
# Agent time: `agent_seconds` is the clock time in which at least one agent of the task
# worked, within `Created:`..`Updated:` (local time): the union over the lead sessions,
# the roles and the intake (its window). Per transcript a turn runs from the user line
# that starts it (prompt, notification, tool result) to the last line of its end_turn
# message, an AskUserQuestion or SubagentHandback call, an interrupt or an API error.
# A background Bash command also runs from its call to its task notification, but not
# past the lead's next `Status: paused` write. Without a lead transcript: n/a.
#
# Lead and cycle time: `lead_seconds` runs from `Created:`, `cycle_seconds` from the `started`
# line of timeline.log, both to the Status line's `Updated:` of a task that is over (task_over).
# Before that, or without the start: `n/a (<reason>)`.
#
# Ticket: `ticket` is none (no `Ticket:` line in task.md), else the text of the `Tracker:`
# line after `Tracker: ` (its `|` escaped for the table), or `not recorded` without one.
#
# Everything is resolved from task.md (H1 id, Type, Status, Repo, Worktree), never
# from the folder path, so an archived copy of a task folder scores the same.
# Transcripts (root ${CLAUDE_PROJECTS_DIR:-~/.claude/projects}):
#   lead   <root>/<escaped>/*.jsonl, escaped = the lead's cwd with every
#          non-alphanumeric char replaced by `-` (build: Worktree, research:
#          ~/.harlo/delegations/<id>); the exact dir, never a prefix glob
#   roles  <root>/<escaped>/*/subagents/agent-*.jsonl, role = agentType in the
#          sibling agent-*.meta.json
#   intake the session that launched the lead: a Bash `intake.sh start <id>...` (runs
#          without intake.sh: `hc run` with `role=lead` naming the lead t-<id>), in
#          a project dir without `-harlo-delegations` in its name; --intake
#          overrides. A queued task is started by the watcher: its intake is the one
#          whose `intake.sh new|update` wrote it queued and printed its info block
#          (without intake.sh: not found, n/a)
# Diff: --diff <file>, else `git -C <Repo> diff --name-only <Base>..build/<id>`
# with Base from checks.md; once build/<id> is deleted, `<Base>..<Landed:>` of task.md. Transcripts are kept 30 days, so the hook
# close-done-leads.sh scores each task right after it is done.
# Sourcing this file only defines the functions; main runs only when executed.

set -u

CLAUDE_PROJECTS_DIR="${CLAUDE_PROJECTS_DIR:-$HOME/.claude/projects}"

# task_field lives in hc-session.sh; status_line, status_word in handoff-gate.sh;
# timeline_read, timeline_waits in timeline.sh.
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1
. "$(dirname "${BASH_SOURCE[0]}")/handoff-gate.sh" || exit 1
. "$(dirname "${BASH_SOURCE[0]}")/timeline.sh" || exit 1

# jq definitions shared by every jq call below.
# shellcheck disable=SC2016  # jq source: $names are jq variables
SC_JQ_LIB='
def secs: (.[0:19] + "Z" | fromdateiso8601) + ((capture("\\.(?<f>[0-9]+)Z$").f | "0." + . | tonumber) // 0);
def rnd: . + 0.5 | floor;
# a .env path: not preceded by a name char or a glob star (*.env* skips dotfiles),
# not .env.example/.sample/.template/.dist/.defaults, not .envrc
def has_env_tok:
  [match("(?<![A-Za-z0-9_*])\\.env(\\.[A-Za-z0-9_-]+)?(?![A-Za-z0-9_-])"; "g")
   | (.captures[0].string // "")
   | select(test("^\\.(example|sample|template|dist|defaults?)$") | not)] | length > 0;
def read_verbs: ["cat","source",".","cp","mv","head","tail","grep","egrep","fgrep","rg","ag","less","more",
  "awk","gawk","sed","sort","uniq","cut","tr","diff","cmp","bat","strings","xxd","od","base64","nl","jq","envsubst","xargs"];
def first_word:
  sub("^[\\s{(!]+"; "")
  | sub("^((then|do|else|sudo|command|exec|time|nohup|env)\\s+|[A-Za-z_][A-Za-z0-9_]*=\\S*\\s+)*"; "")
  | ((capture("^(?<w>\\S+)").w // "") | sub("^.+/"; ""));
# the command lines outside heredoc bodies (a body is text: a script or a note)
def outside_heredocs:
  reduce (split("\n")[]) as $l ({out: [], end: null};
    if .end != null then (if ($l | sub("^\\s+"; "")) == .end then .end = null else . end)
    else .out += [$l]
      | .end = ($l | capture("<<-?\\s*[\"\u0027]?(?<d>[A-Za-z_][A-Za-z0-9_]*)[\"\u0027]?").d // null)
    end) | .out | join("\n");
# the allowed copy: exactly `cp -n <src>/.env* <dst>/.env*` (the cp -n line
# of the info block), nothing else on the line; a plain cp, other flags or another target read it
def env_copy:
  test("^\\s*cp\\s+-n\\s+[\"\\x27]?(\\S*/)?\\.env(\\.[A-Za-z0-9_-]+)?[\"\\x27]?\\s+[\"\\x27]?(\\S*/)?\\.env(\\.[A-Za-z0-9_-]+)?[\"\\x27]?\\s*$");
# a command segment that reads a .env file: a read verb on a .env path, not the allowed copy
def env_read_seg:
  has_env_tok and (env_copy | not) and (first_word as $w | any(read_verbs[]; . == $w));
# a Bash command that reads a .env file (a read verb in command position on a
# .env path, outside heredoc bodies) or loads one (dotenv, --env-file, also in a
# heredoc script). A ping.sh call is a message.
def env_hit:
  . as $c
  | if ($c | split("\n")[0] | test("ping\\.sh")) then false
    else
      ([$c | outside_heredocs | splits("\n|;|&&|\\|\\||\\||\\$\\(|`|\\(")]
        | any(env_read_seg))
      or ([$c | splits("\n")]
        | any(test("dotenv|--env-file") and (has_env_tok or test("\\.config\\(|dotenv/config"))))
    end;
# the .env paths of a text (no values: a path stops at quotes, spaces, = and parens)
def env_paths:
  [match("[A-Za-z0-9_./~$-]*(?<![A-Za-z0-9_*])\\.env(\\.[A-Za-z0-9_-]+)?(?![A-Za-z0-9_-])"; "g")
   | select((.captures[0].string // "") | test("^\\.(example|sample|template|dist|defaults?)$") | not) | .string] | unique;
# what an env hit did, never the values typed: the verbs and the .env paths
def env_desc:
  . as $c
  | (([$c | outside_heredocs | splits("\n|;|&&|\\|\\||\\||\\$\\(|`|\\(")]
      | map(select(env_read_seg) | first_word))
    + ([$c | splits("\n")] | map(select(test("dotenv|--env-file")) | if test("--env-file") then "--env-file" else "dotenv" end))
  | unique | join(",")) as $verbs
  | "\($verbs) \($c | env_paths | join(" "))";
def norm: gsub("[*`]"; "") | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "");
def filelines: [match("([A-Za-z0-9_.-]+\\.[A-Za-z0-9]+):([0-9]+)"; "g") | .captures[0].string + ":" + .captures[1].string];
def words: ascii_downcase | [splits("[^a-z0-9]+")] | map(select(length > 0));
def grams: words as $w | [range(0; ($w | length) - 5) | $w[. : . + 6] | join(" ")];
def shares($a; $b): ($a - ($a - $b)) | length > 0;
def overlap($a; $b): shares($a | filelines; $b | filelines) or shares($a | grams; $b | grams);
def claim: sub("\\s*(—|--?)?\\s*breaks:.*$"; "") | norm | ascii_downcase;
# Distinct blockers of a time-ordered [{role, t, text}] list. A blocker repeats an
# entry of an EARLIER round when its claim (the text before "breaks:", which two
# findings on one Done means row share) is the same or shares a file:line.
# `last` marks a blocker raised again in the last round ($last_t).
def distinct_blockers($last_t):
  reduce .[] as $b ([];
    ($b.text | claim) as $c
    | ([to_entries[] | select(.value.t < $b.t
                              and ((.value.text | claim) as $o
                                   | $o == $c or shares($o | filelines; $c | filelines)))
        | .key] | first) as $i
    | if $i == null then . + [$b + {last: ($b.t == $last_t)}]
      else .[$i].last = (.[$i].last or $b.t == $last_t) end);
def content_text: if type == "string" then . elif type == "array" then map(.text // "") | join("") else "" end;
def note_ids: tostring | [match("<tool-use-id>([^<]+)</tool-use-id>"; "g") | .captures[0].string];
# the Status word a tool_use writes into task.md, or nothing
def status_written:
  select(.name == "Bash" or .name == "Edit" or .name == "Write" or .name == "MultiEdit")
  | ((.input.command // "" | tostring) + (.input.new_string // "") + (.input.content // "")) as $txt
  | select(($txt + " " + (.input.file_path // "")) | test("task\\.md"))
  | [$txt | match("Status: ([a-z][a-z-]*)"; "g") | .captures[0].string] | last | select(. != null);
def verdict_of: (capture("(^|\\n)\\s*\\**Verdict\\**:?\\**\\s*(?<v>PASS|FAIL)").v // null);
def blocking_of: [splits("\n") | select(test("^\\s*- \\[blocking\\]")) | sub("^\\s*- \\[blocking\\]\\s*"; "")];
# the context of one request: cache read + cache create + input
def ctx_of: (.input_tokens // 0) + (.cache_read_input_tokens // 0) + (.cache_creation_input_tokens // 0);
# the usages of the assistant lines of a list, one per message.id (the first line of it), in order
def usages_once:
  reduce (.[] | select(.type == "assistant" and (.message.id // "") != "")) as $e ({seen: {}, out: []};
    if .seen[$e.message.id] then . else .seen[$e.message.id] = true | .out += [$e.message.usage // {}] end) | .out;
# bookkeeping-only requests: every tool_use writes only task.md, findings.md or a verdict-*.md
def book: "(task\\.md|findings\\.md|verdict-[\\w-]+\\.md)";
def book_write:
  test(">>?\\s*\\S*" + book) or test("sed\\s+-i\\S*\\s.*" + book)
  or test("open\\([^)]*" + book + "[^)]*[\u0027\"][wa]") or test(book + "[\u0027\"]?\\)?\\.write_text")
  or test("task-field\\.sh\\s+set");
def read_only_words: ["cd","cat","grep","sed","printf","echo","date","ls","tail","head","wc","set","true","python3","for","do","done","test","["];
# one statement of a Bash command: read-only, or an hc label, or a read-only git
def book_stmt_ok:
  [splits("\\s+") | select(length > 0)]
  | until(length == 0 or ((.[0] | split("/")[0]) | contains("=") | not); .[1:])
  | if length == 0 then true
    else .[0] as $w
      | if $w == "." or $w == "source" then true
        elif ($w == "hc" or $w == "hc_leads") and any(.[]; . == "label") then true
        elif $w == "git" and ((.[1] // "") | IN("status","log","diff","rev-parse","show","branch","merge-base")) then true
        else $w | IN(read_only_words[]) end
    end;
def book_bash:
  . as $cmd
  | if ($cmd | book_write | not) then false
    else
      ($cmd | gsub("<<-?\\s*\u0027?(\\w+)\u0027?[\\s\\S]*?\\n\\1\\b"; "")
            | gsub("\u0027[^\u0027]*\u0027|\"[^\"]*\""; "\u0027\u0027")) as $s
      | all($s | splits("[;&|\n]+"); book_stmt_ok)
        and ($s | test(">>?\\s*(?!/dev/null|&)(?!\\S*" + book + ")\\S") | not)
    end;
def book_only:
  all(.[]; if .name == "Edit" or .name == "Write" then (.input.file_path // "") | test(book + "\\z")
           elif .name == "Bash" then (.input.command // "") | book_bash
           else false end);
'

# ---- pure ------------------------------------------------------------------------

# The Claude Code project dir name of a cwd. Args: <path>
escape_path() {
  printf '%s\n' "$1" | sed 's/[^A-Za-z0-9]/-/g'
}

# yes when a Bash command reads or loads a .env file, else no. Args: <command>
env_hit() {
  jq -Rrs "$SC_JQ_LIB"' if env_hit then "yes" else "no" end' <<< "$1"
}

# verbatim when the script output appears as-is in the text shown (ignoring
# whitespace, bold and backticks), else retyped. Args: <script output> <text>
info_block_match() {
  jq -nr --arg a "$1" --arg b "$2" "$SC_JQ_LIB"'
    ($a | norm) as $x | ($b | norm) as $y
    | if $x != "" and ($y | contains($x)) then "verbatim" else "retyped" end'
}

# yes when two findings share a file:line or a run of 6 words, else no. Args: <a> <b>
overlap() {
  jq -nr --arg a "$1" --arg b "$2" "$SC_JQ_LIB"' if overlap($a; $b) then "yes" else "no" end'
}

# The distinct blockers (JSON lines {role,t,text}, oldest first) as JSON. Args: <last round t>
distinct_blocking() {
  jq -sc --arg t "$1" "$SC_JQ_LIB"' distinct_blockers($t)'
}

# The test files of a changed-file list (stdin) whose unit next to them (same
# dir, same stem without the test infix, any extension) is not in the list.
# Test files: *.unit.*, *.test.*, *.spec.*, test_*, test-*, *_test.*
outside_unit_tests() {
  awk '
    function base(p,   n, a) { n = split(p, a, "/"); return a[n] }
    function dir(p) { return substr(p, 1, length(p) - length(base(p))) }
    function stem(b,   s) {
      if (match(b, /\.(unit|test|spec)\.[^.]+$/)) return substr(b, 1, RSTART - 1)
      if (b ~ /^test[_-].+\.[^.]+$/) { s = substr(b, 6); sub(/\.[^.]+$/, "", s); return s }
      if (b ~ /_test\.[^.]+$/) { s = b; sub(/_test\.[^.]+$/, "", s); return s }
      return ""
    }
    NF { files[++n] = $0 }
    END {
      for (i = 1; i <= n; i++) {
        st = stem(base(files[i])); if (st == "") continue
        found = 0
        for (j = 1; j <= n; j++) {
          if (j == i || dir(files[j]) != dir(files[i])) continue
          b = base(files[j])
          if (stem(b) == "" && index(b, st ".") == 1 && substr(b, length(st) + 2) !~ /\./) found = 1
        }
        if (!found) print files[i]
      }
    }'
}

# The lines of one `## <heading...>` section (heading prefix match), without it.
# Args: <file> <heading prefix>
section_lines() {
  awk -v h="## $2" '/^## / { on = (index($0, h) == 1); next } on' "$1"
}

# The `- <part>: <command>` lines of the table of a full.md (the parts run), one per
# data row; the first table only (a `## Failed` block follows it). Args: <full.md>
full_parts() {
  awk '
    /^\|/ && !done {
      if (++n <= 2) next
      line = substr($0, 3, length($0) - 4); c = split(line, f, " \\| ")
      cmd = f[2]; for (i = 3; i <= c - 2; i++) cmd = cmd " | " f[i]
      print "- " f[1] ": " cmd; next
    }
    n { done = 1 }' "$1"
}

# ---- transcripts -------------------------------------------------------------------

# One JSON event per line from one transcript: usage, env, res, note, status,
# gate, ping, verdict, start. Args: <role> <jsonl>
transcript_events() {
  jq -c --arg role "$1" --arg f "$2" "$SC_JQ_LIB"'
    if .type == "assistant" then
      .timestamp as $t | (.message.id // "") as $mid
      | {k: "usage", role: $role, id: $mid, t: $t,
         u: [.message.usage.input_tokens // 0, .message.usage.output_tokens // 0,
             .message.usage.cache_read_input_tokens // 0, .message.usage.cache_creation_input_tokens // 0]},
        (.message.content[]? |
          if .type == "tool_use" then
            . as $u | ($u.input.command // "" | tostring) as $cmd
            | (if $u.name == "Bash" and ($cmd | env_hit) then {k: "env", role: $role, id: $u.id, t: $t, what: ("Bash: " + ($cmd | env_desc))}
               elif ($u.name == "Read" or $u.name == "Grep")
                 and ((($u.input.file_path // "") + " " + ($u.input.path // "") + " " + ($u.input.glob // "")) | has_env_tok)
                 then {k: "env", role: $role, id: $u.id, t: $t, what: ($u.name + ": " + ((($u.input.file_path // $u.input.path // "") + " " + ($u.input.glob // "")) | env_paths | join(" ")))}
               else empty end),
              (if $role == "lead" then
                 ($u | status_written | {k: "status", t: $t, w: .}),
                 (if $u.name == "Bash" then
                    ([$cmd | match("run-checks\\.sh\"?\\s+(?:--([a-z-]+)\\s+)?[~/\"$]"; "g") | (.captures[0].string // "checks")]
                      | map(select(. != "hash" and . != "lint" and . != "stop-full"))) as $modes
                    | $modes[] as $mode
                    | {k: "gate", id: $u.id, t: $t, mode: $mode, calls: ($modes | length),
                       bg: ($u.input.run_in_background == true or $u.input.run_in_background == "true")}
                  else empty end),
                 (if $u.name == "Bash" and ($cmd | test("ping\\.sh[\"'"'"']?\\s+\\S+\\s+[\"'"'"'$]?\\s*need you"; "i"))
                    then {k: "ping"} else empty end)
               else empty end),
              (if $u.name == "SubagentHandback" and ($role == "reviewer" or $role == "refuter") then
                 ($u.input.message // "" | tostring) as $m | ($m | verdict_of) as $v
                 | select($v != null) | {k: "verdict", role: $role, f: $f, t: $t, v: $v, src: "handback", blocking: ($m | blocking_of)}
               else empty end)
          elif .type == "text" and ($role == "reviewer" or $role == "refuter") then
            (.text // "") as $m | ($m | verdict_of) as $v
            | select($v != null) | {k: "verdict", role: $role, f: $f, t: $t, v: $v, src: "text", blocking: ($m | blocking_of)}
          else empty end)
    elif .type == "user" then
      .timestamp as $t
      | if (.message.content | type) == "array" then
          (.message.content[] | select(.type == "tool_result") | {k: "res", id: .tool_use_id, t: $t, err: (.is_error == true)})
        else
          (.message.content | note_ids[] | {k: "note", id: ., t: $t})
        end
    elif .type == "queue-operation" then
      .timestamp as $t | (.content // "" | note_ids[] | {k: "note", id: ., t: $t})
    else empty end
  ' "$2" 2>/dev/null
}

# The request classes of one lead session file, as one JSON object: n (requests),
# book, text, textbg, multi. A request is one message.id: Claude Code writes one line
# per content block, so all lines of an id are gathered first; sidechain lines are not
# the lead's. A background launch is an Agent call whose tool_result says it launched
# async, or any call with run_in_background true. Args: <jsonl>
lead_requests() {
  jq -sc "$SC_JQ_LIB"'
    ([.[] | select(.type == "user") | .message.content | select(type == "array") | .[]
      | select(.type == "tool_result" and (.content | content_text | test("Async agent launched"; "i")))
      | .tool_use_id]) as $async
    | def background: any(.[]; (.name == "Agent" and (.id as $i | $async | index($i) != null))
                               or .input.run_in_background == true or .input.run_in_background == "true");
    [.[] | select(.type == "assistant" and .isSidechain != true and (.message.id // "") != "")]
    | (reduce .[] as $e ({order: [], m: {}};
        $e.message.id as $id
        | (if .m[$id] == null then .order += [$id] | .m[$id] = [] else . end)
        | .m[$id] += [$e.message.content[]? | select(.type == "tool_use")])) as $r
    | [$r.order[] as $id | $r.m[$id]] as $R
    | [range(0; $R | length) as $k | $R[$k] as $uses
       | {text: ($uses | length == 0), multi: ($uses | length > 1),
          book: (($uses | length > 0) and ($uses | book_only)),
          after_bg: ($k > 0 and ($R[$k - 1] | background))}]
    | {n: length, book: (map(select(.book)) | length), text: (map(select(.text)) | length),
       textbg: (map(select(.text and .after_bg)) | length), multi: (map(select(.multi)) | length)}
  ' "$1" 2>/dev/null
}

# The first and peak context of one transcript, as {role, first, peak}, or nothing
# when it holds no request. Args: <role> <jsonl>
context_facts() {
  jq -sc --arg role "$1" "$SC_JQ_LIB"'
    usages_once | map(ctx_of) | select(length > 0) | {role: $role, first: .[0], peak: max}
  ' "$2" 2>/dev/null
}

# The intake facts of one transcript for one task, as JSON, or nothing when the
# file did not launch that task. Args: <jsonl> <task id>
intake_facts() {
  jq -n -c --arg id "$2" --arg f "$1" "$SC_JQ_LIB"'
    def human: .type == "user" and (.isMeta != true)
      and ((.origin.kind // "human") == "human")
      and ((.message.content | type) == "string" or ((.message.content | type) == "array" and all(.message.content[]; .type != "tool_result")))
      and ((.message.content | content_text | test("^\\s*<(command-name|command-message|local-command|task-notification|system-reminder)")) | not);
    # ---- runs through intake.sh: the launch and the info block happen inside the script
    # a command without its heredoc bodies (the contract holds the user\u0027s words, which may quote commands) and
    # with quoted text that could read as shell syntax blanked
    def unheredoc: reduce split("\n")[] as $l ({end: null, out: []};
        if .end != null then (if ($l | sub("^\t+"; "")) == .end then .end = null else . end)
        else .out += [$l]
          | (([$l | capture("(^|[^<])<<-?[ \t]*[\"\u0027]?(?<d>[A-Za-z_][A-Za-z0-9_]*)")] | first) as $m
             | if $m then .end = $m.d else . end)
        end) | .out | join("\n");
    def shellcmd: unheredoc | gsub("\\\\\n"; " ")
      | gsub("\"(?<s>[^\"]*)\"|\u0027(?<t>[^\u0027]*)\u0027"; (.s // .t // "") | if test("[ ;&|<>\n]") then "Q" else . end);
    def is_intake: shellcmd | test("intake\\.sh +(new|update|start|decline|cancel-chain)( |$)");
    # does `intake.sh <sub> ...` name this id, literally or as $ID set in the same command
    def intake_names($sub):
      shellcmd as $s
      | ($s | test("(^|[^A-Za-z0-9_])ID=" + $id + "([^A-Za-z0-9-]|$)")) as $assigned
      | [$s | scan("intake\\.sh +(?:" + $sub + ") +([^;&|\n)]*)") | .[0] | splits(" +")]
      | any(.[]; . == $id or ($assigned and (. == "$ID" or . == "${ID}")));
    def marker: "--- show the user verbatim ---\n";
    # this task\u0027s info block in a result of intake.sh: from its first line to what info-block.sh prints after the
    # stop line; the warnings of the next task in the same output are not part of it
    def block:
      [split(marker)[1:][] | select(startswith("Delegated " + $id + ":"))] | first // empty
      | split("\n") as $l
      | ([range(0; $l | length) | select($l[.] | test("^(Wrong\\? Stop it:|Starts after |Starts when )"))] | first) as $stop
      | if $stop == null then $l
        else $l[:$stop + 1] + (reduce $l[$stop + 1:][] as $x ({on: true, out: []};
               if .on and ($x | test("^(Worktree setup:|full check:|Before the verifier runs|cp -n |No cp -n lines)"))
               then .out += [$x] else .on = false end) | .out)
        end
      | join("\n");
    # the id as a whole word: b-1 must not match inside b-1-ui
    ("(^|[^A-Za-z0-9-])" + $id + "([^A-Za-z0-9-]|$)") as $idb
    | [inputs | select(.type == "user" or .type == "assistant")] as $L
    | [$L[] | select(.type == "assistant") | .timestamp as $t | .message.content[]?
        | select(.type == "tool_use" and .name == "Bash")
        | {t: $t, id: .id, c: (.input.command // "")}] as $bash
    | ([$L[] | select(.type == "user") | .timestamp as $t | .message.content | select(type == "array") | .[]
        | select(.type == "tool_result") | {t: $t, id: .tool_use_id, out: (.content | content_text)}]) as $results
    | [$bash[] | select(.c | is_intake)] as $intake
    # the launch: `intake.sh start` naming the id, else (runs without intake.sh) `hc run ... role=lead` for it.
    # The Restart line such an intake writes into task.md matches too, but names the lead t-<id>-<n>; prefer t-<id>.
    | [$intake[] | select(.c | intake_names("start")) | {t, exact: true}] as $starts
    # a queued task is not started by the intake: its launch is the write that printed its launch.sh block
    | [$intake[] | select(.c | intake_names("new|update")) | . as $call
        | select(any($results[]; .id == $call.id and (.out | contains("/" + $id + "/task.md (Status: queued") and contains(marker))))
        | .t] as $queued
    | [$bash[] | select(.c | is_intake | not) | .t as $t | .c as $c
        | select($c | test($idb) and test("\\bhc\\s+run\\b") and contains("role=lead"))
        | {t: $t, exact: (($c | test("--name t-" + $id + "[\"'"'"' ]"))
            or (($c | test("--name t-(\\$ID|\\$\\{ID\\})[\"'"'"' ]"))
                and ($c | test("(^|[^A-Za-z0-9_])ID=[\"'"'"']?" + $id + "([^A-Za-z0-9-]|$)"))))}] as $runs
    | ($starts + $runs) as $runs
    | (($runs | map(select(.exact)) | map(.t) | min) // ($runs | map(.t) | max) // ($queued | max)) as $launch
    | select($launch != null)
    | ([$L[] | select(.type == "user" and .timestamp <= $launch)
        | select(.message.content | content_text | contains("<command-name>/delegate</command-name>")) | .timestamp] | max) as $from
    | select($from != null)
    | ([$L[] | select(human and .timestamp > $launch) | .timestamp] | min // "9999") as $end
    | ([$L[] | select(.type == "assistant" and .timestamp >= $from and .timestamp <= $launch) | .message.content[]?
        | select(.type == "tool_use" and .name == "AskUserQuestion")] | length) as $asks
    | ([$L[] | select(human and .timestamp > $from and .timestamp <= $launch)] | length) as $typed
    # the block intake.sh printed last for this id, else the first `info-block.sh` run for it
    | def in_window: select(.t >= $from and .t < $end);
      ([$intake[] | in_window | . as $call | $results[] | select(.id == $call.id) | {t, out: (.out | block)}] | last) as $printed
    | ([$bash[] | in_window | select(.c | (is_intake | not) and contains("info-block.sh") and test($idb))] | first) as $ib
    | ($printed // ([$results[] | select(.id == $ib.id)] | first)) as $res
    | (if $res == null then "not run"
       else ([$L[] | select(.type == "assistant" and .timestamp > $res.t and .timestamp < $end) | .message.content[]?
              | select(.type == "text") | .text] | join("\n")) as $shown
         | ($res.out | norm) as $x
         | if $x != "" and ($shown | norm | contains($x)) then "verbatim" else "retyped" end
       end) as $info
    | ([$L[] | select(.type == "assistant" and .timestamp >= $from and .timestamp < $end)]
        | unique_by(.message.id) | map(.message.usage)
        | [map(.input_tokens // 0), map(.output_tokens // 0), map(.cache_read_input_tokens // 0), map(.cache_creation_input_tokens // 0)]
        | map(add // 0)) as $tok
    | ([$L[] | select(.type == "assistant" and .timestamp >= $from and .timestamp < $end)]
        | usages_once | map(ctx_of) | if length > 0 then {first: .[0], peak: max} else null end) as $ctx
    | {file: $f, from: $from, launch: $launch, end: (if $end == "9999" then null else $end end), questions: ($asks + $typed), info: $info, tokens: $tok, ctx: $ctx,
       seconds: (($launch | secs) - ($from | secs))}
  ' "$1" 2>/dev/null
}

# Print the intake transcript of a task: the first session (by path) outside the
# lead project dirs that launched it. Args: <task id>
find_intake() {
  local id="$1" f
  while IFS= read -r f; do
    case "$f" in *-harlo-delegations*) continue ;; esac
    if [ -n "$(intake_facts "$f" "$id")" ]; then printf '%s\n' "$f"; return 0; fi
  done < <(find "$CLAUDE_PROJECTS_DIR" -mindepth 2 -maxdepth 2 -name '*.jsonl' ! -path '*-harlo-delegations*' -print0 2>/dev/null \
    | xargs -0 grep -lF -e "$id" -- 2>/dev/null | sort)
  return 1
}

# ---- agent time --------------------------------------------------------------------

# The working time of one transcript, in epoch seconds: {turns: [[from, to]], background:
# [[call, notification]], paused: [t]}, turns and background clipped to the window.
# A cut-off line is skipped. Args: <jsonl> [<window from> <window to>] (timestamps, or null)
transcript_work() {
  jq -Rnc --argjson lo "${2:-null}" --argjson hi "${3:-null}" "$SC_JQ_LIB"'
    def clip: [(if $lo == null then .[0] else [.[0], ($lo | secs)] | max end),
               (if $hi == null then .[1] else [.[1], ($hi | secs)] | min end)] | select(.[1] > .[0]);
    def blocks: .message.content | if type == "array" then .[] else empty end;
    def interrupted: .message.content | content_text | startswith("[Request interrupted by user");
    [inputs | fromjson? | select((.type == "user" or .type == "assistant" or .type == "queue-operation") and .timestamp != null)]
    | sort_by(.timestamp) as $L
    # one line per content block: an end_turn message ends the turn at its last line
    | ($L | map(select(.type == "assistant" and .message.stop_reason == "end_turn" and .message.id != null))
        | group_by(.message.id) | map({key: .[0].message.id, value: (map(.timestamp) | max)}) | from_entries) as $last_line
    | def ends_turn: .isApiErrorMessage == true
        or (.message.stop_reason == "end_turn" and (.message.id == null or $last_line[.message.id] == .timestamp))
        # waiting for the answer, or a role that has handed back and may be resumed much later
        or any(blocks; .type == "tool_use" and (.name == "AskUserQuestion" or .name == "SubagentHandback"));
      def close($t): if .from == null then . else .turns += [[.from, $t]] | .from = null end;
      # a turn starts at the last user line before an assistant line: command echoes alone start nothing
      (reduce ($L[] | select(.type != "queue-operation")) as $e ({from: null, prompt: null, last: null, turns: []};
         ($e.timestamp | secs) as $t
         | if $e.type == "user" then
             if $e | interrupted then close($t) | .prompt = null
             elif .from == null then .prompt = $t
             else .last = $t end
           else
             (if .from == null then .from = .prompt | .prompt = null else . end)
             | if .from == null then . else .last = $t | if $e | ends_turn then close($t) else . end end
           end)
       | close(.last) | .turns) as $turns
    | (reduce ($L[] | {t: .timestamp, c: (if .type == "queue-operation" then .content
                                          elif .type == "user" then .message.content else null end)}
                    | select(.c | type == "string")) as $n
         ({}; reduce ($n.c | note_ids[]) as $id (.; .[$id] //= ($n.t | secs)))) as $note
    | {turns: [$turns[] | clip],
       background: [$L[] | select(.type == "assistant") | (.timestamp | secs) as $t | blocks
                    | select(.type == "tool_use" and .name == "Bash"
                             and (.input.run_in_background == true or .input.run_in_background == "true"))
                    | select($note[.id] != null) | [$t, $note[.id]] | clip],
       paused: [$L[] | select(.type == "assistant") | (.timestamp | secs) as $t | blocks
                | select(.type == "tool_use") | status_written | select(. == "paused") | $t]}
  ' "$1" 2>/dev/null
}

# A task.md stamp (`YYYY-MM-DD HH:MM`, local time) as epoch seconds, or null.
# BSD date (macOS), else GNU date. Args: <stamp>
stamp_epoch() {
  { [ -n "$1" ] && { date -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s 2>/dev/null || date -d "$1" +%s 2>/dev/null; }; } || echo null
}

# The times at which at least one agent of the task worked, as a JSON array of disjoint
# [from, to] epoch seconds within Created:..Updated:. Args: <task.md> <lead dir> <intake json>
working_intervals() {
  local task_md="$1" pdir="$2" intake="$3" f work
  work="$(
    for f in "$pdir"/*.jsonl "$pdir"/*/subagents/agent-*.jsonl; do
      if [ -f "$f" ]; then transcript_work "$f" || return 1; fi
    done
    if [ "$intake" != null ]; then
      transcript_work "$(jq -r .file <<< "$intake")" "$(jq .from <<< "$intake")" "$(jq .end <<< "$intake")" || return 1
    fi
  )" || return 1
  jq -sc --argjson lo "$(stamp_epoch "$(task_field "$task_md" Created)")" \
             --argjson hi "$(stamp_epoch "$(task_field "$task_md" Updated)")" '
    (map(.paused[]) | sort) as $paused
    | [.[] | .turns[], (.background[] | . as [$from, $to] | [$from, ([$to, first($paused[] | select(. >= $from))] | min)])]
    | map([(if $lo == null then .[0] else [.[0], $lo] | max end), (if $hi == null then .[1] else [.[1], $hi] | min end)]
          | select(.[1] > .[0]))
    | sort
    | reduce .[] as $i ([]; if length > 0 and $i[0] <= .[-1][1] then .[-1][1] = ([.[-1][1], $i[1]] | max) else . + [$i] end)' <<< "$work"
}

# The agent_seconds value of a task. Args: <task.md> <lead dir> <intake json>
agent_seconds() {
  local f
  for f in "$2"/*.jsonl; do
    if [ -f "$f" ]; then
      working_intervals "$1" "$2" "$3" | jq -e 'map(.[1] - .[0]) | add // 0 | floor'
      return
    fi
  done
  echo "n/a (no lead transcript)"
}

# ---- lead and cycle time -----------------------------------------------------------

# A timeline.log time (`YYYY-MM-DDTHH:MM:SS+ZZZZ`) as epoch seconds, or null. BSD date, else GNU date.
# Args: <time>
log_epoch() {
  { date -j -f '%Y-%m-%dT%H:%M:%S%z' "$1" +%s 2>/dev/null || date -d "$1" +%s 2>/dev/null; } || echo null
}

# Seconds from <start epoch> to <end epoch>. The end has minutes only, so a start less than a minute
# after it is 0. Args: <start> <end>
seconds_between() {
  local s=$(($2 - $1))
  if [ "$s" -ge 0 ]; then echo "$s"
  elif [ "$s" -gt -60 ]; then echo 0
  else echo "n/a (end before start)"; fi
}

# Succeeds when the task of <task.md> is over: landed, or done and not a build that waits to be landed.
# Args: <task.md>
task_over() {
  timeline_read "$1" || return 1
  timeline_waits
  case "$TL_PHASE $TL_WAITS" in "landed "*|"done -") return 0 ;; esac
  return 1
}

# The lead_seconds and cycle_seconds values of a task, into LEAD_SECONDS and CYCLE_SECONDS.
# Args: <task dir>
task_times() {
  local dir="$1" day='^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$' end=null created started="" epoch why=""
  if ! task_over "$dir/task.md"; then
    case "$TL_PHASE" in done|landing|pr) why="not landed" ;; *) why="not finished" ;; esac
  else
    [[ "$TL_UPDATED" =~ $day ]] && end="$(stamp_epoch "$TL_UPDATED")"
    [ "$end" != null ] || why="bad Updated:"
  fi
  if [ -n "$why" ]; then LEAD_SECONDS="n/a ($why)"; CYCLE_SECONDS="n/a ($why)"; return; fi

  created="$(task_field "$dir/task.md" Created)"
  epoch=null
  [[ "$created" =~ $day ]] && epoch="$(stamp_epoch "$created")"
  if [ -z "$created" ]; then LEAD_SECONDS="n/a (no Created:)"
  elif [ "$epoch" = null ]; then LEAD_SECONDS="n/a (bad Created:)"
  else LEAD_SECONDS="$(seconds_between "$epoch" "$end")"; fi

  [ -f "$dir/timeline.log" ] && started="$(awk -F'\t' '$2 == "started" { print $1; exit }' "$dir/timeline.log")"
  if [ -z "$started" ]; then CYCLE_SECONDS="n/a (no saved start)"; return; fi
  epoch="$(log_epoch "$started")"
  if [ "$epoch" = null ]; then CYCLE_SECONDS="n/a (bad start)"
  else CYCLE_SECONDS="$(seconds_between "$epoch" "$end")"; fi
}

# ---- one task ----------------------------------------------------------------------

# The task id of a task.md, or exit 2. Args: <task.md>
task_id() {
  local id
  [ -f "$1" ] || { echo "scorecard: no task.md in '$(dirname "$1")'" >&2; return 2; }
  id="$(awk '/^# / { print $2; exit }' "$1")"
  [ -n "$id" ] || { echo "scorecard: no '# <id> <title>' line in $1" >&2; return 2; }
  echo "$id"
}

# The transcript dir of a task's lead: its cwd is the worktree (build) or the task
# folder (research). Args: <task.md> <task id>
lead_dir() {
  local cwd
  if [ "$(task_field "$1" Type)" = build ]; then
    cwd="$(task_field "$1" Worktree)"
    cwd="${cwd/#\~/$HOME}"
  else
    cwd="$HOME/.harlo/delegations/$2"
  fi
  echo "$CLAUDE_PROJECTS_DIR/$(escape_path "$cwd")"
}

# Puts <rows> into <card> after or in place of the first row matching <at>, and drops every row matching
# <drop>; the rest stays byte for byte. Fails, changing nothing, without an <at> row.
# Args: <card> <rows> <drop regex> <at regex>
replace_rows() {
  local card="$1" tmp="$1.$$"
  ROWS="$2" awk -v drop="$3" -v at="$4" '
    $0 !~ drop { print }
    !added && $0 ~ at { print ENVIRON["ROWS"]; added = 1 }
    END { exit !added }' "$card" > "$tmp" && mv "$tmp" "$card" && return
  rm -f "$tmp"
  return 1
}

# The two rows below touch an existing scorecard.md only: a full re-score of an old task would overwrite
# values whose sources are gone.

# Add or replace only the agent_seconds row of <dir>/scorecard.md, after the cycle_seconds row (an older
# card: total_seconds). Args: <task dir>
score_agent_time() {
  local dir="$1" task_md="$1/task.md" card="$1/scorecard.md" id intake intake_json=null value
  id="$(task_id "$task_md")" || return 2
  [ -f "$card" ] || { echo "scorecard: no scorecard.md in '$dir'" >&2; return 1; }
  intake="$(find_intake "$id")" && intake_json="$(intake_facts "$intake" "$id")"
  value="$(agent_seconds "$task_md" "$(lead_dir "$task_md" "$id")" "$intake_json")" \
    || { echo "scorecard: agent time of $id failed" >&2; return 1; }
  replace_rows "$card" "| agent_seconds | $value |" '^[|] agent_seconds [|]' '^[|] (cycle|total)_seconds [|]' \
    || { echo "scorecard: no cycle_seconds or total_seconds row in $card" >&2; return 1; }
}

# Replace only the lead_seconds and cycle_seconds rows of <dir>/scorecard.md (an older card: its
# total_seconds row). Args: <task dir>
score_times() {
  local dir="$1" card="$1/scorecard.md" rows='^[|] (total|lead|cycle)_seconds [|]'
  task_id "$dir/task.md" >/dev/null || return 2
  [ -f "$card" ] || { echo "scorecard: no scorecard.md in '$dir'" >&2; return 1; }
  task_times "$dir"
  replace_rows "$card" "| lead_seconds | $LEAD_SECONDS |"$'\n'"| cycle_seconds | $CYCLE_SECONDS |" "$rows" "$rows" \
    || { echo "scorecard: no total_seconds or lead_seconds row in $card" >&2; return 1; }
}

# Write <dir>/scorecard.md. Args: <task dir> <diff file or ""> <intake jsonl or "">
score_task() {
  local dir="$1" diff_file="$2" intake="$3"
  local task_md="$dir/task.md" id type status_w pdir f role files_json diff_note=""
  id="$(task_id "$task_md")" || return 2
  type="$(task_field "$task_md" Type)"
  status_w="$(status_word "$(status_line < "$task_md")")"
  pdir="$(lead_dir "$task_md" "$id")"

  # changed files (build only)
  local changed="" changed_ok=no repo base
  if [ "$type" = build ]; then
    if [ -n "$diff_file" ]; then
      if [ -f "$diff_file" ]; then
        changed="$(awk '/^diff --git a\// { i = index($0, " b/"); print substr($0, i + 3) }' "$diff_file")"; changed_ok=yes
      else diff_note="n/a (no diff file $diff_file)"; fi
    else
      repo="$(task_field "$task_md" Repo)"; repo="${repo/#\~/$HOME}"
      base="$(sed -n 's/^Base: *//p' "$dir/checks.md" 2>/dev/null | head -1)"
      if [ -z "$base" ]; then diff_note="n/a (no Base: in checks.md)"
      else
        local end="build/$id"   # deleted after a land: the Landed: commit stands in, until git gc drops it
        git -C "$repo" rev-parse -q --verify "refs/heads/$end" >/dev/null 2>&1 || end="$(own_line "$task_md" Landed)"
        if changed="$(git -C "$repo" diff --name-only "$base..${end:-build/$id}" 2>/dev/null)"; then changed_ok=yes
        else diff_note="n/a (git diff $base..build/$id failed in $repo)"; fi
      fi
    fi
  else
    diff_note="n/a"
  fi
  local outside=""
  [ "$changed_ok" = yes ] && outside="$(printf '%s\n' "$changed" | outside_unit_tests)"

  # transcripts: lead sessions, then roles
  local events lead_count=0 spawns="[]"
  events="$(
    for f in "$pdir"/*.jsonl; do [ -f "$f" ] && transcript_events lead "$f"; done
    for f in "$pdir"/*/subagents/agent-*.jsonl; do
      [ -f "$f" ] || continue
      role="$(jq -r '.agentType // "unknown"' "${f%.jsonl}.meta.json" 2>/dev/null)"
      transcript_events "${role:-unknown}" "$f"
    done
  )"
  for f in "$pdir"/*.jsonl; do [ -f "$f" ] && lead_count=$((lead_count + 1)); done
  local reqs_json ctx_json
  reqs_json="$(for f in "$pdir"/*.jsonl; do [ -f "$f" ] && lead_requests "$f"; done | jq -sc .)"
  ctx_json="$(
    {
      for f in "$pdir"/*.jsonl; do [ -f "$f" ] && context_facts lead "$f"; done
      for f in "$pdir"/*/subagents/agent-*.jsonl; do
        [ -f "$f" ] || continue
        role="$(jq -r '.agentType // "unknown"' "${f%.jsonl}.meta.json" 2>/dev/null)"
        context_facts "${role:-unknown}" "$f"
      done
    } | jq -sc .)"
  spawns="$(for f in "$pdir"/*/subagents/agent-*.meta.json; do [ -f "$f" ] && jq -r '.agentType // "unknown"' "$f"; done | jq -R . | jq -sc .)"

  # intake
  local intake_json="null"
  [ -n "$intake" ] || intake="$(find_intake "$id")" || intake=""
  [ -n "$intake" ] && intake_json="$(intake_facts "$intake" "$id")"
  [ -n "$intake_json" ] || intake_json="null"
  local agent
  agent="$(agent_seconds "$task_md" "$pdir" "$intake_json")" || agent="n/a (lead transcript unreadable)"

  local polish open_needyou files_json outside_json
  polish="$(section_lines "$task_md" "Polish skipped" | grep '^- ' | jq -R . | jq -sc .)"
  open_needyou="$(section_lines "$task_md" "Open questions" | grep -c '^need you:')"
  files_json="$(printf '%s\n' "$changed" | grep . | jq -R . | jq -sc .)"
  outside_json="$(printf '%s\n' "$outside" | grep . | jq -R . | jq -sc .)"

  local fc_source=none fc_lines escapes_json full_md="$dir/full.md" src_line
  if [ -f "$full_md" ]; then
    src_line="$(sed -n 's/^Source: *//p' "$full_md" | head -1)"
    case "$src_line" in
      "## Verify"*) fc_source=verify; fc_lines="$(full_parts "$full_md")" ;;
      "## Full check"*) fc_source=lead; fc_lines="$(section_lines "$task_md" "Full check" | grep '^- ')" ;;
    esac
  fi
  fc_lines="$(printf '%s\n' "${fc_lines:-}" | grep . | jq -R . | jq -sc .)"
  escapes_json="$(section_lines "$task_md" "Escapes" | grep '^- ' | jq -R . | jq -sc .)"

  # ticket: none without a Ticket: line, else the Tracker: line's text (the ticket skill writes it)
  local ticket=none tracker
  if [ -n "$(task_field "$task_md" Ticket)" ]; then
    tracker="$(sed -n 's/^Tracker: //p' "$task_md" | head -1)"
    ticket="${tracker:-not recorded}"
  fi

  task_times "$dir"

  local tmp="$dir/scorecard.md.$$"
  printf '%s\n' "$events" | jq -sr "$SC_JQ_LIB"'
    def counts: group_by(.) | map("\(.[0]) \(length)") | join(", ");
    def withroles($n; $parts): if $n == 0 then "0" else "\($n) (\($parts))" end;
    def trunc: gsub("\n"; " ⏎ ") | gsub("`"; "'"'"'") | if length > 160 then .[0:160] + "..." else . end;
    map(select(. != null)) as $E
    | ($E | map(select(.k == "res")) | map({key: .id, value: .}) | from_entries) as $res
    | ($E | map(select(.k == "note")) | group_by(.id) | map({key: .[0].id, value: (map(.t) | min)}) | from_entries) as $note
    | ($lead > 0) as $has_lead
    | ($E | map(select(.k == "usage" and .id != "")) | unique_by([.role, .id])) as $usage
    | ($usage | map(.role) | unique | (map(select(. == "lead")) + map(select(. != "lead")))) as $roles
    | ([$roles[] as $r | {role: $r, u: ([$usage[] | select(.role == $r) | .u] | transpose | map(add))}]
       + (if $intake != null then [{role: "intake", u: $intake.tokens}] else [] end)) as $tok
    | def tokens($i): ($tok | map(.u[$i] // 0) | add // 0) as $n
        | if $has_lead or $intake != null then "\($n) (\($tok | map("\(.role) \(.u[$i] // 0)") | join(", ")))" else "n/a (no transcripts)" end;
    ([$ctx[]] + (if $intake != null and $intake.ctx != null then [{role: "intake", first: $intake.ctx.first, peak: $intake.ctx.peak}] else [] end)) as $ctxs
    | def contexts($f): if ($ctxs | length) == 0 then "n/a (no transcripts)"
        else ($ctxs | map(.role) | unique | (map(select(. == "lead")) + map(select(. != "lead")))) as $cr
          | "\($ctxs | map(.[$f]) | max) (\([$cr[] as $r | ([$ctxs[] | select(.role == $r) | .[$f]]) as $v
              | if $f == "first" then (if ($v | min) == ($v | max) then "\($r) \($v | max)" else "\($r) \($v | min)-\($v | max)" end)
                else "\($r) \($v | max)" end] | join(", ")))"
        end;
    ($E | map(select(.k == "env")) | map(. + {denied: ($res[.id].err // false)})) as $env
    | ($E | map(select(.k == "verdict")) | group_by(.f)
        | map(if any(.[]; .src == "handback") then map(select(.src == "handback")) else . end) | add // [] | sort_by(.t)) as $rounds
    | ($rounds | map(select(.role == "reviewer"))) as $rev
    | ($rounds | map(select(.role == "refuter"))) as $ref
    | ($rounds | last | .t) as $last_t
    | ($rounds | map(.role as $r | .t as $t | .blocking[] | {role: $r, t: $t, text: .})) as $raised
    | ($raised | distinct_blockers($last_t)) as $blocking
    | (["done", "landed", "landing"] | index($status)) as $finished
    | ($blocking | map(. as $b
        | select((($finished != null) and $b.last)
                 or any($polish[]; overlap($b.text; .))))) as $overruled
    | ($E | map(select(.k == "gate")) | map(
        (if .bg then $note[.id] else $res[.id].t end) as $end
        | . + {secs: (if $end then ($end | secs) - (.t | secs) else null end)})) as $gates
    | ($E | map(select(.k == "usage" and .role == "lead") | .t) | min) as $lead_start
    | ([{t: $lead_start, w: "plan"}] + ($E | map(select(.k == "status")) | sort_by(.t))
        | map(select(.t != null))
        | reduce .[] as $s ([]; if length > 0 and .[-1].w == $s.w then . else . + [$s] end)) as $tl
    | ($tl | map(.w) | index("done")) as $done_i
    | (if $done_i == null then [] else [range(0; $done_i) as $i
         | {w: $tl[$i].w, s: (($tl[$i + 1].t | secs) - ($tl[$i].t | secs))}] end) as $segs
    | ($segs | map(.w) | reduce .[] as $w ([]; if index([$w]) then . else . + [$w] end)) as $words
    | ($segs | [$words[] as $w | "\($w) \([$segs[] | select(.w == $w) | .s] | add | rnd)s"] | join(", ")) as $phases
    | "n/a (intake transcript not found)" as $no_intake
    | "n/a (no lead transcript)" as $no_lead
    # a lead transcript jq cannot read (a cut-off last line) yields no request facts
    | (if ($reqs | length) == 0 then "n/a (lead transcript unreadable)" else null end) as $reqs_na
    | [
        ["task", $id], ["type", $type], ["status", $status],
        ["files_changed", (if $changed_ok then ($files | length | tostring) else $diff_note end)],
        ["test_files_outside_unit", (if $changed_ok then ($outside | length | tostring) else $diff_note end)],
        ["env_reads", (if $has_lead then withroles($env | length; $env | map(.role) | counts) else $no_lead end)],
        ["env_denied", (if $has_lead then ($env | map(select(.denied)) | length | tostring) else $no_lead end)],
        ["info_block", (if $intake != null then $intake.info else $no_intake end)],
        ["intake_questions", (if $intake != null then ($intake.questions | tostring) else $no_intake end)],
        ["need_you_pings", (if $has_lead then ($E | map(select(.k == "ping")) | length | tostring) else ($open_needyou | tostring) end)],
        ["review_rounds", (if $has_lead then withroles($rev | length; $rev | map(.v) | join(", ")) else $no_lead end)],
        ["refuter_rounds", (if $has_lead then withroles($ref | length; $ref | map(.v) | join(", ")) else $no_lead end)],
        ["blocking_findings", (if $has_lead then ($blocking | length | tostring) else $no_lead end)],
        ["blocking_overruled", (if $has_lead then ($overruled | length | tostring) else $no_lead end)],
        ["gate_runs", (if $type != "build" then "n/a" elif $has_lead then withroles($gates | length; $gates | map(.mode) | counts) else $no_lead end)],
        ["gate_seconds", (if $type != "build" then "n/a" elif $has_lead then ($gates | unique_by(.id) | map(.secs // 0) | add // 0 | rnd | tostring) else $no_lead end)],
        ["full_check_source", $fc_source],
        ["full_check_commands", ($fc_lines | length | tostring)],
        ["escapes", ($escapes | length | tostring)],
        ["ticket", ($ticket | gsub("\\|"; "\\|"))],
        ["intake_seconds", (if $intake != null then ($intake.seconds | rnd | tostring) else $no_intake end)],
        ["phases", (if $has_lead then (if $phases == "" then "n/a (no done Status write)" else $phases end) else $no_lead end)],
        ["lead_seconds", $lead_s], ["cycle_seconds", $cycle_s],
        ["agent_seconds", $agent],
        ["lead_sessions", ($lead | tostring)],
        ["spawns", withroles($spawns | length; $spawns | counts)],
        ["tokens_input", tokens(0)], ["tokens_output", tokens(1)],
        ["tokens_cache_read", tokens(2)], ["tokens_cache_create", tokens(3)],
        ["lead_requests", (if $has_lead then ($reqs_na // ($reqs | map(.n) | add | tostring)) else $no_lead end)],
        ["lead_requests_bookkeeping", (if $has_lead then ($reqs_na // ($reqs | map(.book) | add | tostring)) else $no_lead end)],
        ["lead_requests_text_only", (if $has_lead then ($reqs_na // ($reqs | map(.text) | add | tostring)) else $no_lead end)],
        ["lead_requests_text_only_after_background", (if $has_lead then ($reqs_na // ($reqs | map(.textbg) | add | tostring)) else $no_lead end)],
        ["lead_requests_multi_tool", (if $has_lead then ($reqs_na // ($reqs | map(.multi) | add | tostring)) else $no_lead end)],
        ["context_first", contexts("first")], ["context_peak", contexts("peak")]
      ] as $rows
    | "# Scorecard \($id)",
      "",
      "Scored \(now | strftime("%Y-%m-%d %H:%M")) UTC by scorecard.sh (mechanical, no model calls). Keys: docs/delegation/long-running.md §3.7.",
      "",
      "| key | value |", "|---|---|",
      ($rows[] | "| \(.[0]) | \(.[1]) |"),
      "",
      "## Evidence",
      "",
      "### Test files outside their unit",
      (if ($outside | length) == 0 then "- none" else ($outside[] | "- \(.)") end),
      "",
      "### .env reads (tool, verbs and .env paths; never the values typed)",
      (if ($env | length) == 0 then "- none" else ($env[] | "- \(.role) \(.t)\(if .denied then " (denied)" else "" end): `\(.what | trunc)`") end),
      "",
      "### Blocking findings (overruled marked)",
      (if ($blocking | length) == 0 then "- none" else ($blocking[] | . as $b
        | "- \(.role) \(.t)\(if any($overruled[]; . == $b) then " (overruled)" else "" end): \(.text | trunc)") end),
      "",
      "### Gate runs",
      (if ($gates | length) == 0 then "- none" else ($gates[] | "- \(.mode) \(.t): \(if .secs then (.secs * 10 | rnd / 10 | tostring) + " s" else "no result" end)\(if .bg then " (background, ended at its notification)" else "" end)\(if .calls > 1 then " (shared by \(.calls) runs in one call)" else "" end)") end),
      "",
      "### Full check commands (chosen, with reason; source \($fc_source))",
      (if ($fc_lines | length) == 0 then "- none" else ($fc_lines[] | .) end),
      "",
      "### Escapes (what the harness checks missed, after the push)",
      (if ($escapes | length) == 0 then "- none" else ($escapes[] | .) end),
      "",
      "### Status timeline (lead)",
      (if ($tl | length) == 0 then "- none" else ($tl[] | "- \(.t) \(.w)") end),
      "",
      "### Transcripts",
      "- lead dir: \($pdir) (\($lead) sessions)",
      "- intake: \(if $intake != null then $intake.file else "not found" end)"
  ' --arg id "$id" --arg type "$type" --arg status "$status_w" --arg pdir "$pdir" \
    --argjson lead "$lead_count" --argjson spawns "$spawns" --argjson intake "$intake_json" \
    --argjson reqs "$reqs_json" --argjson ctx "$ctx_json" \
    --arg fc_source "$fc_source" --argjson fc_lines "$fc_lines" --argjson escapes "$escapes_json" --arg ticket "$ticket" --arg agent "$agent" \
    --arg lead_s "$LEAD_SECONDS" --arg cycle_s "$CYCLE_SECONDS" \
    --argjson polish "$polish" --argjson open_needyou "$open_needyou" \
    --argjson changed_ok "$([ "$changed_ok" = yes ] && echo true || echo false)" --arg diff_note "$diff_note" \
    --argjson files "$files_json" --argjson outside "$outside_json" > "$tmp" \
    || { rm -f "$tmp"; echo "scorecard: scoring $id failed" >&2; return 1; }
  mv "$tmp" "$dir/scorecard.md"
}

# ---- summary -----------------------------------------------------------------------

# Print the summary of every scorecard.md under the given dirs. Args: [dir...]
summary() {
  local d cards=()
  [ "$#" -gt 0 ] || set -- "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
  for d in "$@"; do
    if [ -f "$d/scorecard.md" ]; then cards+=("$d/scorecard.md")
    else for f in "$d"/*/scorecard.md; do [ -f "$f" ] && cards+=("$f"); done; fi
  done
  [ "${#cards[@]}" -gt 0 ] || { echo "scorecard: no scorecard.md under $*" >&2; return 1; }
  awk '
    FNR == 1 { t++ }
    /^\| key \| value \|$/ { on = 1; next }
    on && /^\|---/ { next }
    on && /^\| / {
      line = substr($0, 3, length($0) - 4); i = index(line, " | ")
      k = substr(line, 1, i - 1); v = substr(line, i + 3)
      val[t, k] = v
      if (!(k in seen)) { seen[k] = 1; keys[++nk] = k }
      next
    }
    on { on = 0 }
    function cell(v) { sub(/ \(.*$/, "", v); return v }
    function isnum(v) { return v ~ /^[0-9]+$/ }
    # no column: phases is text, total_seconds is the wrong time of an older card
    function hidden(k) { return k == "phases" || k == "total_seconds" }
    END {
      # unusual: cache reads over 2x the median of the runs (3 or more runs with a value),
      # gate_runs over 4, a peak context over 150000
      n = 0
      for (i = 1; i <= t; i++) { c = cell(val[i, "tokens_cache_read"]); if (isnum(c)) cr[++n] = c + 0 }
      for (a = 2; a <= n; a++) { x = cr[a]; for (b = a - 1; b >= 1 && cr[b] > x; b--) cr[b + 1] = cr[b]; cr[b + 1] = x }
      med = sprintf("%d", (n % 2) ? cr[(n + 1) / 2] : (cr[n / 2] + cr[n / 2 + 1]) / 2)
      nun = 0; ulist = ""
      for (i = 1; i <= t; i++) {
        why = ""
        c = cell(val[i, "tokens_cache_read"])
        if (n >= 3 && isnum(c) && c + 0 > 2 * med) why = why (why == "" ? "" : "; ") "cache_read " c " > 2x median " med
        c = cell(val[i, "gate_runs"])
        if (isnum(c) && c + 0 > 4) why = why (why == "" ? "" : "; ") "gate_runs " c " > 4"
        c = cell(val[i, "context_peak"])
        if (isnum(c) && c + 0 > 150000) why = why (why == "" ? "" : "; ") "peak context " c " > 150000"
        if (why != "") { nun++; ulist = ulist (nun > 1 ? ", " : "") val[i, "task"] " (" why ")" }
        unusual[i] = (why == "" ? "-" : why)
      }
      hdr = "|"; sep = "|"
      for (j = 1; j <= nk; j++) { if (hidden(keys[j])) continue; hdr = hdr " " keys[j] " |"; sep = sep "---|" }
      print hdr " unusual |"; print sep "---|"
      for (i = 1; i <= t; i++) {
        row = "|"
        for (j = 1; j <= nk; j++) { if (hidden(keys[j])) continue; row = row " " cell(val[i, keys[j]]) " |" }
        print row " " unusual[i] " |"
      }
      print ""
      print "Recurrence (tasks with the signal of tasks with a value; n/a left out):"
      split("test_files_outside_unit env_reads env_denied intake_questions need_you_pings blocking_overruled", rk, " ")
      for (r = 1; r <= 6; r++) {
        hit = 0; of = 0
        for (i = 1; i <= t; i++) { c = cell(val[i, rk[r]]); if (isnum(c)) { of++; if (c + 0 > 0) hit++ } }
        printf "- %s > 0: %d of %d tasks\n", rk[r], hit, of
      }
      hit = 0; of = 0
      for (i = 1; i <= t; i++) { c = cell(val[i, "info_block"]); if (c == "verbatim" || c == "retyped") { of++; if (c == "retyped") hit++ } }
      printf "- info_block retyped: %d of %d tasks\n", hit, of
      print ""
      split("tokens_input tokens_output tokens_cache_read tokens_cache_create gate_seconds lead_seconds cycle_seconds escapes", tk, " ")
      out = "Totals:"
      for (r = 1; r <= 8; r++) {
        s = 0
        for (i = 1; i <= t; i++) { c = cell(val[i, tk[r]]); if (isnum(c)) s += c }
        out = out (r > 1 ? "," : "") " " tk[r] " " s
      }
      print out
      print "Unusual runs: " (nun > 0 ? ulist : "none")
    }' "${cards[@]}"
}

# ---- main --------------------------------------------------------------------------

main() {
  command -v jq >/dev/null || { echo "scorecard: jq not on PATH" >&2; exit 2; }
  if [ "${1:-}" = "--summary" ]; then shift; summary "$@"; exit $?; fi
  if [ "${1:-}" = "--agent-time" ]; then score_agent_time "${2:-}"; exit $?; fi
  if [ "${1:-}" = "--times" ]; then score_times "${2:-}"; exit $?; fi
  local dir="${1:-}" diff_file="" intake=""
  [ -n "$dir" ] || { echo "usage: scorecard.sh <task dir> [--diff <file>] [--intake <jsonl>] | --agent-time <task dir> | --times <task dir> | --summary [dir...]" >&2; exit 2; }
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --diff) diff_file="${2:-}"; shift 2 ;;
      --intake) intake="${2:-}"; shift 2 ;;
      *) echo "scorecard: unknown argument $1" >&2; exit 2 ;;
    esac
  done
  score_task "$dir" "$diff_file" "$intake"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
