#!/bin/bash
#
# split.sh — checks a split plan, the intake's task graph as JSON (docs/delegation/task-graph.md §2-3).
#
#   split.sh <plan.json> <given id>
#
# Checks, in this order, every failure reported (not only the first):
#   1. the file parses as JSON and matches the field table (types, patterns, repos, files of research units),
#   2. keys are unique and every depends_on and inputs.from names a key,
#   3. depends_on has no cycle (tsort),
#   4. every input comes from an ancestor, with the artifact matching the type of that unit,
#   5. file-overlap edges: two build units of one repo that share a file and have no path between them get an
#      edge from the one listed first to the one listed later, recomputed after each added edge. Never fails.
# Unparseable JSON stops the checks. Checks 3 and 4 run over the references that are valid.
# Ids: the units in topological order over depends_on plus the overlap edges (ties: plan order). The first takes
# the given id (its folder exists); every other `free_id "<MMDD>-<slug of its title>"`, ids given earlier in the
# run counting as taken. An id that does not fit an hc name is one more `error:` line, listed with the others.
# Only when every check passed it writes, per unit, DELEGATIONS_DIR/<id>/task.md (the header: status queued,
# Goal, Inputs; temp file + mv) next to an empty artifacts/ folder, and DELEGATIONS_DIR/<given id>/split.json (the plan plus an `ids` map key -> id).
# Stdout: exit 1: one `error: <what>` line per failed check, nothing written; exit 0: one
# `<key> <id> after <id>,<id>|-` line per unit in topological order, then one
# `edge: <from> -> <to> (shared: <path>)` line per overlap edge. Exit 2: usage or write error, message on stderr.
# Env: DELEGATIONS_DIR (required, an existing directory), SPLIT_MMDD (default today's MMDD, for tests),
# HARLO_PING (default board), HARLO_PING_SESSION (default default).
# Sourcing this file only defines the functions; main runs only when executed.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SPLIT_DELEGATIONS_DIR="${DELEGATIONS_DIR-}"
# shellcheck source=dispatch.sh
. "$HERE/dispatch.sh" || { echo "split: cannot source dispatch.sh" >&2; exit 2; }
. "$HERE/timeline.sh" || { echo "split: cannot source timeline.sh" >&2; exit 2; }
[ -z "$SPLIT_DELEGATIONS_DIR" ] || DELEGATIONS_DIR="$SPLIT_DELEGATIONS_DIR"

# jq prelude shared by the checks: the units of the plan whatever its shape (never fails on a bad plan),
# the graph key -> keys it depends on (valid references only), and the ancestors of a key.
JQ_PRELUDE='
def units: if type == "object" and (.units | type) == "array" then .units else [] end;
def keyof: if type == "object" and (.key | type) == "string" then .key else null end;
def strs: if type == "array" then map(select(type == "string")) else [] end;
def graph:
  units as $us | ([$us[] | keyof | select(. != null)]) as $keys
  | reduce ($us[] | select(keyof != null)) as $u ({};
      .[$u.key] += ([$u.depends_on | strs[] | select(. != $u.key and (. as $d | $keys | any(.[]; . == $d)))]));
def ancestors($g; $k):
  {seen: [], todo: ($g[$k] // [])}
  | until(.todo | length == 0;
      .todo[0] as $n | .todo |= .[1:]
      | if (.seen | any(.[]; . == $n)) then . else .seen += [$n] | .todo += ($g[$n] // []) end)
  | .seen;
'

# Check 1: JSON shape. Arg: <plan.json>
check_fields() {
  jq -r "$JQ_PRELUDE"'
    . as $plan
    | def resolved: if (.repo | type) == "string" and .repo != "" then .repo
                    elif ($plan | type) == "object" and ($plan.repo | type) == "string" and $plan.repo != "" then $plan.repo
                    else null end;
    def nonempty: type == "string" and test("\\S");
    def unit_errors($i):
      . as $u
      | if type != "object" then ["unit \($i + 1) must be an object"] else
        ("unit \($i + 1)" + (if (.key | type) == "string" then " (\(.key))" else "" end)) as $l
        | (if (.key | type) != "string" then ["\($l): key must be a string"]
           elif (.key | test("^[a-z0-9-]+$") | not) then ["\($l): key must match [a-z0-9-]+"] else [] end)
        + (if (.type == "research" or .type == "build") then [] else ["\($l): type must be research or build"] end)
        + (if (.title | nonempty) then [] else ["\($l): title must be a non-empty string"] end)
        + (if (.words | nonempty) then [] else ["\($l): words must be a non-empty string"] end)
        + (if has("repo") and (.repo | type) != "string" then ["\($l): repo must be a string"] else [] end)
        + (if (.depends_on | type) == "array" and (.depends_on | all(.[]; type == "string")) then []
           else ["\($l): depends_on must be an array of keys"] end)
        + (if (.files | type) == "array" and (.files | all(.[]; type == "string")) then []
           else ["\($l): files must be an array of paths"] end)
        + (if .type == "research" and (.files | type) == "array" and (.files | length) > 0
           then ["\($l): a research unit must have empty files"] else [] end)
        + (if (.inputs | type) == "array"
              and (.inputs | all(.[]; type == "object" and (.from | type) == "string" and (.artifact == "report" or .artifact == "branch")))
           then [] else ["\($l): inputs must be an array of {from, artifact} with artifact report or branch"] end)
        + (if .type == "build" and (resolved == null) and ((has("repo") | not) or (.repo | type) == "string")
           then ["\($l): a build unit needs a repo (on the unit or the plan)"] else [] end)
        end;
    (if type != "object" then ["the plan must be a JSON object"] else
       (if has("repo") and (.repo | type) != "string" then ["repo must be a string"] else [] end)
       + (if (.units | type) != "array" then ["units must be an array"]
          elif (.units | length) < 2 then ["units must have at least 2 entries (a plan of one unit is no split)"] else [] end)
       + [units | to_entries[] | .key as $i | .value | unit_errors($i)[]]
     end)[] | "error: " + .' "$1"
  local repo
  jq -r "$JQ_PRELUDE"'[(if type == "object" then .repo else null end)] + [units[] | if type == "object" then .repo else null end]
         | map(select(type == "string" and . != "")) | unique[]' "$1" 2>/dev/null \
    | while IFS= read -r repo; do
        [ -d "$repo" ] || echo "error: repo $repo is not an existing directory"
      done
}

# Check 2: unique keys, references name keys. Arg: <plan.json>
check_refs() {
  jq -r "$JQ_PRELUDE"'
    units as $us
    | ([$us[] | keyof | select(. != null)]) as $keys
    | ([$keys | group_by(.)[] | select(length > 1) | "duplicate key \(.[0])"]
       + [$us[] | select(keyof != null) | .key as $k
          | (.depends_on | strs[]) as $d
          | if $d == $k then "unit \($k): depends_on names itself"
            elif ($keys | any(.[]; . == $d)) then empty
            else "unit \($k): depends_on names unknown key \($d)" end]
       + [$us[] | select(keyof != null) | .key as $k
          | (.inputs | if type == "array" then .[] else empty end | select(type == "object" and (.from | type) == "string") | .from) as $f
          | select($keys | any(.[]; . == $f) | not)
          | "unit \($k): inputs.from names unknown key \($f)"])[]
    | "error: " + .' "$1" 2>/dev/null
}

# Check 3: no cycle in depends_on. Arg: <plan.json>
check_cycle() {
  local edges out
  edges="$(jq -r "$JQ_PRELUDE"'graph | to_entries[] | .key as $k | "\($k) \($k)", (.value[] | "\(.) \($k)")' "$1" 2>/dev/null)"
  # BSD tsort reports a cycle on stderr and exits 0, GNU tsort exits 1: either counts
  if ! out="$(printf '%s\n' "$edges" | tsort 2>&1 >/dev/null)" || printf '%s' "$out" | grep -qiE 'cycle|loop'; then
    echo "error: depends_on has a cycle"
  fi
}

# Check 4: inputs come from an ancestor, artifact matches the type. Arg: <plan.json>
check_inputs() {
  jq -r "$JQ_PRELUDE"'
    units as $us | graph as $g
    | [$us[] | select(keyof != null) | .key as $k
       | (.inputs | if type == "array" then .[] else empty end
          | select(type == "object" and (.from | type) == "string")) as $in
       | ([$us[] | select(keyof == $in.from)][0]) as $src
       | select($src != null)
       | if (ancestors($g; $k) | any(.[]; . == $in.from) | not)
         then "unit \($k): input from \($in.from) is not an ancestor (not reachable through depends_on)"
         else ({research: "report", build: "branch"}[$src.type // ""]) as $want
              | if $want != null and $in.artifact != $want
                then "unit \($k): input from \($in.from) must be artifact \($want), it is \($in.artifact)"
                else empty end
         end][]
    | "error: " + .' "$1" 2>/dev/null
}

# Check 5: print the overlap edges of a valid plan as `<from>\t<to>\t<shared path>`, one per line. Arg: <plan.json>
overlap_edges() {
  jq -r "$JQ_PRELUDE"'
    . as $plan
    | [units | .[] | . + {repo_resolved: (.repo // $plan.repo)}] as $us
    | reduce ([range(0; $us | length) as $i | range($i + 1; $us | length) as $j | [$i, $j]][]) as $p ({g: graph, edges: []};
        $us[$p[0]] as $a | $us[$p[1]] as $b
        | ([$a.files[] | select(. as $f | $b.files | any(.[]; . == $f))][0]) as $shared
        | if $a.type == "build" and $b.type == "build" and $a.repo_resolved == $b.repo_resolved and $shared != null
             and (ancestors(.g; $b.key) | any(.[]; . == $a.key) | not)
             and (ancestors(.g; $a.key) | any(.[]; . == $b.key) | not)
          then .g[$b.key] += [$a.key] | .edges += [[$a.key, $b.key, $shared]]
          else . end)
    | .edges[] | @tsv' "$1"
}

# Print every error of a plan, one `error: <what>` line each. Arg: <plan.json>
plan_errors() {
  local plan="$1"
  if ! jq empty "$plan" >/dev/null 2>&1; then
    echo "error: $plan is not valid JSON"
    return 0
  fi
  check_fields "$plan"
  check_refs "$plan"
  check_cycle "$plan"
  check_inputs "$plan"
}

# The units of a valid plan in topological order over depends_on plus the overlap edges (ties: plan order),
# one compact JSON object per line: key, type, title, words, repo (resolved, "-" when none), preds (keys:
# depends_on, then added edges, no duplicates), inputs. Args: <plan.json> <edges as JSON [[from, to], ...]>
ordered_units() {
  jq -c "$JQ_PRELUDE"'
    def has_all($done): all(.[]; . as $p | $done | any(.[]; . == $p));
    . as $plan | units as $raw
    | ([$raw[] | .key as $k | {key, type, title, words, inputs,
         repo: (if (.repo | type) == "string" and .repo != "" then .repo
                elif ($plan.repo | type) == "string" and $plan.repo != "" then $plan.repo else "-" end),
         preds: (reduce (.depends_on[], ($edges[] | select(.[1] == $k) | .[0])) as $p ([]; if any(.[]; . == $p) then . else . + [$p] end))}]) as $us
    | reduce range(0; $us | length) as $_ ({done: [], out: []};
        . as $s
        | ([$us[] | select(.key as $k | $s.done | any(.[]; . == $k) | not) | select(.preds | has_all($s.done))][0]) as $u
        | .done += [$u.key] | .out += [$u])
    | .out[]' --argjson edges "$2" "$1"
}

# Write the TSV `<key>\t<id>` of the ordered units to a file; print an `error:` line (return 1) for each id that
# does not fit. The first unit takes the given id, every other `free_id "<MMDD>-<slug of its title>"`; an id
# given earlier in the run is taken. Args: <ordered units file> <given id> <MMDD> <TSV file>
assign_ids() {
  local units="$1" given="$2" mmdd="$3" tsv="$4" line key title id first=1 rc=0
  while IFS= read -r line; do
    key="$(printf '%s' "$line" | jq -r .key)"
    title="$(printf '%s' "$line" | jq -r .title)"
    if [ "$first" -eq 1 ]; then
      id="$given"
      first=0
    elif ! id="$(free_id "$mmdd-$(slug_of "$title")")"; then
      echo "error: unit $key: no id fits (intake-<id> is over $NAME_MAX characters)"
      rc=1
      continue
    fi
    LIVE_NAMES="$(printf '%s\nintake-%s' "${LIVE_NAMES:-}" "$id")"
    printf '%s\t%s\n' "$key" "$id" >> "$tsv"
  done < "$units"
  return "$rc"
}

# Print the task.md of one ordered unit. Args: <unit JSON> <ids JSON {key: id}> <now>
task_md() {
  jq -r --argjson ids "$2" --arg now "$3" --arg dir "$DELEGATIONS_DIR" --arg ping "${HARLO_PING:-board}" \
    --arg session "${HARLO_PING_SESSION:-default}" '
    $ids[.key] as $id
    | (.preds | map($ids[.]) | join(", ")) as $after
    | "# \($id) \(.title)\n",
      "Status: queued | Now: waiting for \(if $after == "" then "a lead slot" else $after end) | Next: plan | Blocked on: \(if $after == "" then "-" else $after end) | Updated: \($now)",
      "Type: \(.type) | Iteration: 0/8 | Lead: | Ping: \($ping) | Ping-session: \($session) | Meeting: auto | Created: \($now)",
      "Repo: \(.repo) | Worktree: \(if .type == "build" then "\($dir)/\($id)/worktree" else "-" end) | After: \(if $after == "" then "-" else $after end)\n",
      "## Goal (the user'"'"'s words)", .words + "\n",
      "## Inputs",
      (.inputs[] | "- \($ids[.from]): \(if .artifact == "report" then "\($dir)/\($ids[.from])/artifacts/report.md" else "build/\($ids[.from])" end)")' <<< "$1"
}

main() {
  command -v jq >/dev/null && command -v tsort >/dev/null || { echo "split: needs jq and tsort on PATH" >&2; exit 2; }
  [ $# -eq 2 ] || { echo "usage: split.sh <plan.json> <given id>" >&2; exit 2; }
  [ -f "$1" ] || { echo "split: no plan file $1" >&2; exit 2; }
  [ -n "$SPLIT_DELEGATIONS_DIR" ] && [ -d "$SPLIT_DELEGATIONS_DIR" ] || { echo "split: DELEGATIONS_DIR is not set to a directory" >&2; exit 2; }
  local plan="$1" given="$2" errors edges ids_tsv ids_json units id unit now mmdd from to shared
  errors="$(plan_errors "$plan")"
  if [ -n "$errors" ]; then
    printf '%s\n' "$errors"
    exit 1
  fi
  edges="$(overlap_edges "$plan")"
  units="$(mktemp)" && ids_tsv="$(mktemp)" || { echo "split: cannot make a temp file" >&2; exit 2; }
  trap 'rm -f "$units" "$ids_tsv"' EXIT
  ordered_units "$plan" "$(printf '%s' "$edges" | jq -R -s -c 'split("\n") | map(select(. != "") | split("\t"))')" > "$units"
  mmdd="${SPLIT_MMDD:-$(date +%m%d)}"
  errors="$(assign_ids "$units" "$given" "$mmdd" "$ids_tsv")"
  if [ -n "$errors" ]; then
    printf '%s\n' "$errors"
    exit 1
  fi
  ids_json="$(jq -R -s -c 'split("\n") | map(select(. != "") | split("\t") | {(.[0]): .[1]}) | add' "$ids_tsv")"
  now="$(date '+%Y-%m-%d %H:%M')"
  while IFS= read -r unit; do
    id="$(printf '%s' "$ids_json" | jq -r --arg k "$(printf '%s' "$unit" | jq -r .key)" '.[$k]')"
    mkdir -p "$DELEGATIONS_DIR/$id/artifacts" "$DELEGATIONS_DIR/$id/tmp" && : >> "$DELEGATIONS_DIR/$id/cleanup.list" && task_md "$unit" "$ids_json" "$now" | write_atomic "$DELEGATIONS_DIR/$id/task.md" \
      || { echo "split: cannot write $DELEGATIONS_DIR/$id/task.md" >&2; exit 2; }
    timeline_sync "$DELEGATIONS_DIR/$id/task.md"
  done < "$units"
  jq --argjson ids "$ids_json" '. + {ids: $ids}' "$plan" | write_atomic "$DELEGATIONS_DIR/$given/split.json" \
    || { echo "split: cannot write $DELEGATIONS_DIR/$given/split.json" >&2; exit 2; }
  while IFS= read -r unit; do
    printf '%s' "$unit" | jq -r --argjson ids "$ids_json" '"\(.key) \($ids[.key]) after \(if (.preds | length) == 0 then "-" else (.preds | map($ids[.]) | join(",")) end)"'
  done < "$units"
  printf '%s\n' "$edges" | while IFS="$(printf '\t')" read -r from to shared; do
    [ -n "$from" ] && echo "edge: $from -> $to (shared: $shared)"
  done
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
