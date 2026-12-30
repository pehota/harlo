#!/bin/bash
#
# dispatch.sh — starts one headless intake per pending Request of the intake queue
# (docs/delegation/intake-queue.md). Run only by the watcher, so there is one dispatcher.
#
#   dispatch.sh
#
# One call starts as many intakes as fit: while a Request is pending and fewer than MAX_INTAKES
# (default 3) terminals labelled role=intake are live in the leads session it
#   1. claims the oldest Request by moving it into INTAKE_DIR/sent/ (a lost race: next),
#   2. computes the task id in code: the Request's `Id:` (a follow-up), else <MMDD>-<slug> (slug: the
#      words of the body without filler words; no r-/b- prefix, the intake decides research or build;
#      a hand-run /delegate keeps r-/b-), with -2, -3, ... when a task folder or a
#      live intake-<id> terminal already has the id,
#   3. starts `claude -p "/delegate ..."` as the terminal intake-<id> (labels task=<id>, role=intake) in
#      the Repo (else DELEGATIONS_DIR), with HARLO_PING=board and the env overrides `hc run` would drop,
#   4. when it cannot start (an Id too long for a terminal name, unreadable personal settings, hc run failing) moves the
#      Request into INTAKE_DIR/failed/ with an `Error: <message>` header line and goes on with the next one
#      (exit 1 at the end), so one bad Request never blocks the queue.
# Every move is `ln` then `rm`: unlike mv it never replaces a file, so no Request is lost to a name clash.
# Env: INTAKE_DIR, HARLO_LEADS_SESSION (hc-session.sh), DELEGATIONS_DIR, MAX_INTAKES.
# Sourcing this file only defines the functions; main runs only when executed, so test-dispatch.sh
# can drive the pure ones.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/hc-session.sh" || { echo "dispatch: cannot source hc-session.sh" >&2; exit 1; }
. "$HERE/personal-setup.sh" || { echo "dispatch: cannot source personal-setup.sh" >&2; exit 1; }
DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
MAX_INTAKES="${MAX_INTAKES:-3}"

# ---- pure parsers of a Request file ------------------------------------------------

# Print the value of a header line (`Key: value` before the first blank line). Args: <file> <Key>
request_field() {
  awk -v k="$2" '
    /^$/ { exit }
    index($0, k ": ") == 1 { print substr($0, length(k) + 3); exit }' "$1"
}

# Print the body: everything after the first blank line (the caller's $(...) drops the final newlines). Arg: <file>
request_body() {
  awk 'body { print } /^$/ && !body { body = 1 }' "$1"
}

# Print the user's words of a task: the `## Goal (the user's words)` section of its task.md. Arg: <task.md>
task_goal() {
  awk '/^## / { sec = ($0 ~ /^## Goal \(the user.s words\)/); next } sec { print }' "$1"
}

# ---- pure: the task id ---------------------------------------------------------------

# The most characters of a slug. hc terminal names are at most 32 characters and the intake is named
# intake-<id>, with <id> = <MMDD>-<slug> and room for a `-<n>` collision suffix:
# 32 - len("intake-") - len("<MMDD>-") - len("-<n>") = 32 - 7 - 5 - 2 = 18.
SLUG_MAX=18

# Words that say how to work or fill a sentence, not what the task is about; slugs skip them. One list.
FILLER_WORDS=" research only no not the a an how do does what why please can could you i we our my to of in on for and or is are it this that change changes code "

# Print the slug of a body: its words lowercased, the filler words dropped (all of them kept when every
# word is filler), joined by `-`, at most SLUG_MAX characters, trimmed of `-` ("task" when nothing is
# left). Arg: <body>
slug_of() {
  local all kept="" w s
  all="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9' ' ')"
  for w in $all; do
    case "$FILLER_WORDS" in *" $w "*) ;; *) kept="$kept $w" ;; esac
  done
  [ -n "$kept" ] || kept="$all"
  # shellcheck disable=SC2086   # word splitting collapses the spaces
  s="$(echo $kept | tr ' ' '-')"
  s="${s:0:$SLUG_MAX}"
  s="${s#-}"; s="${s%-}"
  printf '%s\n' "${s:-task}"
}

# Print the id base <MMDD>-<slug>. Tasks an intake starts have no r-/b- prefix: the intake decides
# research or build from the words. Args: <body> <MMDD>
id_base() {
  printf '%s-%s\n' "$2" "$(slug_of "$1")"
}

# Print the first free id from a base: the base, else base-2, base-3, ... A name is taken by a task folder
# under DELEGATIONS_DIR or by a live intake-<id> terminal (LIVE_NAMES, one name per line). Fails, printing
# nothing, when the first free id would make intake-<id> longer than an hc name allows.
# Args: <base>
free_id() {
  local base="$1" n=1 cand="$1"
  while [ -e "$DELEGATIONS_DIR/$cand" ] || printf '%s\n' "${LIVE_NAMES:-}" | grep -qx "intake-$cand"; do
    n=$(( n + 1 ))
    cand="$base-$n"
  done
  name_fits "$cand" || return 1
  printf '%s\n' "$cand"
}

# The longest hc terminal name: the intake is named intake-<id>.
NAME_MAX=32

# Succeed when intake-<id> fits an hc name. Arg: <id>
name_fits() {
  [ $(( 7 + ${#1} )) -le "$NAME_MAX" ]
}

# ---- pure: the prompt ----------------------------------------------------------------

# Print the intake prompt of a Request file with its id. A follow-up with `Answer: yes` is a resume; a
# follow-up without it is a retry, whose words are read again from the task's task.md.
# Args: <file> <id>
intake_prompt() {
  local file="$1" id="$2" repo body unblocks
  repo="$(request_field "$file" Repo)"
  if [ -n "$(request_field "$file" Id)" ]; then
    if [ "$(request_field "$file" Answer)" = yes ]; then
      printf '/delegate resume Id: %s\n\n%s' "$id" "$(request_body "$file")"
      return 0
    fi
    body="$(task_goal "$DELEGATIONS_DIR/$id/task.md")"
  else
    body="$(request_body "$file")"
  fi
  unblocks="$(request_field "$file" Unblocks)"
  printf '/delegate Id: %s | Repo: %s%s\n\n%s' "$id" "${repo:--}" "${unblocks:+ | Unblocks: $unblocks}" "$body"
}

# Print the oldest Request file (by name) or nothing.
oldest_request() {
  local f
  for f in "$INTAKE_DIR"/*.md; do
    [ -f "$f" ] && { printf '%s\n' "$f"; return 0; }
  done
  return 0
}

# ---- impure --------------------------------------------------------------------------

# Set LIVE_NAMES to the names of the live role=intake terminals of the leads session, one per line.
# Returns 1 when hc does not answer.
list_live_intakes() {
  local out
  out="$(hc_leads ls --json --label role=intake 2>/dev/null)" || return 1
  LIVE_NAMES="$(printf '%s' "$out" | jq -r '.terminals[] | select(.state == "live") | .name // empty' 2>/dev/null)" || return 1
}

# The instruction files of the user an intake keeps: its decisions follow the user's defaults (profile.md) and
# it names the docs a change makes wrong (docs-in-sync.md). The other two are the import chain that leads to them: an excluded file's imports do not load.
INTAKE_KEEP_MD="CLAUDE.md .rules.md profile.md docs-in-sync.md"

# Print an intake's settings JSON: the default output style and the user's personal setup off, as a lead gets
# them, except INTAKE_KEEP_MD and the claude.ai connectors (it reads the user's Jira and Confluence pages for
# the lead, which has none). Rendered per start, so it follows the user's current setup.
intake_settings() {
  local off
  off="$(personal_setup_off "$INTAKE_KEEP_MD")" || { echo "dispatch: cannot read the personal setup in $HOME/.claude" >&2; return 1; }
  jq -n -c --argjson off "$off" '{outputStyle: "default", autoMemoryEnabled: false} + $off'
}

# Set INTAKE_CMD to the intake's command line: env, the overrides `hc run` would drop, then claude. The one home of
# these flags: start_intake and quality/run-intake.sh both run it (which sets INTAKE_SETTINGS to intake_settings
# plus its eval-only hook; prod leaves it unset). Fails when the settings cannot be rendered. Args: <prompt> [extra claude args]
# The prompt and the extra args come before --disallowedTools (a variadic option): an intake never asks, so the tool is off.
intake_command() {
  local prompt="$1" settings="${INTAKE_SETTINGS:-}"; shift
  [ -n "$settings" ] || settings="$(intake_settings)" || return 1
  set_env_args INTAKE_DIR HARLO_LEADS_SESSION DELEGATIONS_DIR PATH DISPATCH_EVERY_SEC MAX_INTAKES CHECK_EVERY_MIN
  INTAKE_CMD=(env HARLO_PING=board ${ENV_ARGS[@]+"${ENV_ARGS[@]}"} claude -p "$prompt" "$@" \
    --permission-mode "$HARLO_PERMISSION_MODE" --settings "$settings" --disallowedTools AskUserQuestion)
}

# Start the intake of one claimed Request. Args: <claimed file> <id>
start_intake() {
  local file="$1" id="$2" repo cwd
  repo="$(request_field "$file" Repo)"
  cwd="${repo:-$DELEGATIONS_DIR}"
  [ -d "$cwd" ] || cwd="$DELEGATIONS_DIR"
  mkdir -p "$DELEGATIONS_DIR" || return 1
  # hc starts the terminal with the core's env, not ours: intake_command passes what the intake and a watcher it starts need.
  intake_command "$(intake_prompt "$file" "$id")" || return 1
  hc_leads run --bg --no-parent --name "intake-$id" --label "task=$id" --label role=intake --cwd "$cwd" \
    "${INTAKE_CMD[@]}" >/dev/null
}

# Move a claimed Request that cannot start into INTAKE_DIR/failed/ with an `Error: <message>` header line,
# under a free name (never replacing a file). The queue goes on with the next Request. Args: <claimed> <name> <message>
fail_request() {
  local claimed="$1" name="$2" msg="$3" tmp
  mkdir -p "$INTAKE_DIR/failed" || return 1
  tmp="$(mktemp "$INTAKE_DIR/failed/.fail.XXXXXX")" || return 1
  E="Error: $(printf '%s' "$msg" | tr '\n' ' ')" awk '
    !done && /^$/ { print ENVIRON["E"]; done = 1 }
    { print }
    END { if (!done) print ENVIRON["E"] }' "$claimed" > "$tmp"
  if place_file "$tmp" "$INTAKE_DIR/failed" "$name" >/dev/null; then
    rm -f "$claimed"
    echo "dispatch: $name failed: $msg (kept in failed/)" >&2
  else
    rm -f "$tmp"
    echo "dispatch: $name failed: $msg (and could not be moved to failed/: it stays in $claimed)" >&2
  fi
}

dispatch_all() {
  local req name claimed id type err rc=0
  list_live_intakes || { echo "dispatch: could not list the intakes" >&2; return 1; }
  while :; do
    req="$(oldest_request)"
    [ -n "$req" ] || return $rc
    [ "$(printf '%s\n' "$LIVE_NAMES" | grep -c .)" -lt "$MAX_INTAKES" ] || return $rc
    name="$(basename "$req")"
    mkdir -p "$INTAKE_DIR/sent" || return 1
    claimed="$INTAKE_DIR/sent/$name"
    if ! claim_file "$req" "$claimed"; then
      [ ! -e "$req" ] || return $rc   # the name is taken in sent/: leave it for a person, never spin
      continue                        # a lost race: the next Request
    fi
    id="$(request_field "$claimed" Id)"
    if [ -z "$id" ]; then
      id="$(free_id "$(id_base "$(request_body "$claimed")" "$(date +%m%d)")")" || {
        fail_request "$claimed" "$name" "no free task id that fits an hc terminal name of $NAME_MAX characters"; rc=1; continue; }
    elif ! name_fits "$id"; then
      fail_request "$claimed" "$name" "the Id $id is too long: the terminal intake-$id has $(( 7 + ${#id} )) characters, hc allows $NAME_MAX"
      rc=1; continue
    fi
    if ! err="$(start_intake "$claimed" "$id" 2>&1)"; then
      fail_request "$claimed" "$name" "$err"; rc=1; continue
    fi
    LIVE_NAMES="$(printf '%s\nintake-%s' "$LIVE_NAMES" "$id")"
  done
}

main() {
  command -v hc >/dev/null && command -v jq >/dev/null || { echo "dispatch: needs hc and jq on PATH" >&2; exit 1; }
  [ $# -eq 0 ] || { echo "usage: dispatch.sh" >&2; exit 2; }
  [ -n "$(oldest_request)" ] || exit 0   # nothing queued: no hc call at all
  dispatch_all
  exit $?
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
