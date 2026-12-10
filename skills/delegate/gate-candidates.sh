#!/bin/bash
#
# gate-candidates.sh <repo> — every command the repo could use as its mechanical gate,
# from tracked files only. One candidate per line, tab-separated:
#   <workspace>  <source file>  <command>  <rule>
# workspace = dir relative to the repo root ('.' = root). Commands from a non-root
# workspace are prefixed 'cd <ws> && '. Nothing detected prints a single 'none' line:
# never a guessed command. Classifying the candidates is not this script's job.
#
# Modes:
#   gate-candidates.sh <repo>                        the candidates (above)
#   gate-candidates.sh --validate <repo> <json>      the classified candidates as a gate proposal
#   gate-candidates.sh --gate <repo>                 the repo's gate, from the first source that has one
#
# --validate: <json> is the classifier's answer, one entry per command:
#   {"commands": [{"command": "<verbatim candidate>", "category": "<category>", "needs_services": false}]}
#   category: lint, format, typecheck, test, build, e2e or other. A command that is not
#   verbatim in the repo's candidates is dropped (its workspace comes from the candidate,
#   never from the classifier). One gate per workspace: an umbrella command (script name
#   check or complete-check, or <x>:check / <x>:complete-check with <x> an existing dir,
#   which names the workspace) alone wins over its parts; else the workspace's build, lint,
#   format, typecheck, test commands joined with ' && ' in that order ('cd <ws> && ' once
#   in front for a non-root workspace). e2e, other and needs_services:true are not in the
#   gate. Prints a '## Verify' section ('- <ws>: <cmd>' lines) and a '## Not in the gate'
#   section. Exits 1 when no gate line is left.
#   Exception: a root umbrella whose package.json body is a '&&' chain of '<pm> run <x>:check' /
#   '<x>:complete-check' aliases (each alias a root script) is expanded one level: an alias segment
#   '<pm> run --filter <y> <check|complete-check>' (or '<pm> --filter <y> run ...'), y the dir basename of a
#   non-root workspace with its own umbrella gate line, is covered by that gate; every other segment is
#   kept. The root gate line is the kept segments joined with ' && ' (none kept: no root gate line, not its
#   parts either) and the umbrella is listed under '## Not in the gate' as '- .: <cmd> (chains workspace
#   gates)'. A top-level segment that is not such an alias, or a missing alias: no exception.
#
# --gate resolves in order, and prints 'source: ...' first, then the '- <ws>: <cmd>' lines:
#   1. the repo's CLAUDE.md '## Verify' section (backticks around the command stripped)
#   2. the proposal file ${GATE_PROPOSALS_DIR:-$HOME/.harlo/gate-proposals}/<dir name>-<hash>.md
#      (<hash>: the first 12 hex digits of the sha1 of the repo's full physical path). It records what
#      it was made from, as two header lines before '## Verify': 'harlo: <12 hex>' (the sha1 of this
#      script's content) and 'manifests: <12 hex>' (a sha1 over the manifests, lockfiles and workflows
#      discovery reads, path plus content, sorted). It is reused only when both equal the current
#      values. A proposal missing either line or with a mismatch is stale: it is rediscovered and
#      replaced atomically (temp file in the same dir, then mv), and 'source:' says why. When that
#      rediscovery fails the old file stays, but it is not used.
#   3. discovery: candidates -> ${GATE_CLASSIFY_CMD:-claude -p --model haiku} (the prompt and
#      the candidates on stdin, JSON on stdout) -> --validate -> the proposal file, written
#      with noclobber when no file exists, never overwritten (a file that appears meanwhile is used instead).
#      The proposal file holds the same '## Verify' section, so one parser reads both 1 and 2.
#
# --gate failure: when 1-3 yield no gate (no candidates, the classifier failed, the time box was hit, no
# gate left after validation, a write failure) --gate exits 1, prints nothing on stdout (no gate line, no
# 'source:' line) and prints 'discovery failed: <why>' on stderr (progress lines may precede it). For a
# stale proposal it also says on stderr that the old proposal at <path> was not used. The caller stops: it
# never reads a proposal file itself instead.
# GATE_KEEP_PROPOSAL=1 is the one exception: only run-checks.sh sets it, for a running legacy task.md, and
# the intake never does. When 1-3 yield no gate, an existing proposal file's gate lines are printed as they
# are (header-less or stale), 'source:' saying it was kept, and the exit is 0.
#
# Rules (comma-joined in the last column), ported from the dod plugin:
#   script / target / manifest / ci   where the candidate came from
#   build-prereq                      a build step: must run green first
#   test-fallback                     the first test match per workspace, in order:
#                                     package.json test, Makefile test, cargo test, pytest
#   e2e                               an e2e script, or playwright test with a config
#   package manager from the lockfile: pnpm-lock.yaml, yarn.lock, bun.lockb/bun.lock, else npm
#
# Dropped: a script or target with a colon segment start, dev, serve or watch (e.g. dev:local, build:watch; package.json, Makefile,
# justfile, pyproject.toml scripts; for hatch the name after the env) never exits, so it is no candidate.
# Also dropped: a package.json script body or a CI run line with a watch flag (--watch, --watchAll, any
# --watch...; --watch=false, --watchAll=false and --no-watch exit and stay), or, in any && / || / ; segment,
# a run of a never-exiting script: <npm|pnpm|yarn|bun> [run] [flags, e.g. --filter X, -F X, -w X,
# --workspace X] <name> (e.g. pnpm run test:watch, npm run dev). Makefile, justfile and pyproject bodies are not read.
#
# Installed workspaces only: a workspace with a package.json is read only when it is installed, i.e.
# the nearest dir at or above it with a lockfile (tracked or on disk) has a node_modules dir; with no
# lockfile up to the root, the workspace's own or the root's node_modules decides. A workspace that is
# not installed yields no candidates. A workspace without package.json is always read.
#
# CI workflow `run:` lines: the workspace is the step's working-directory, else the job's
# defaults.run.working-directory (else the workflow's), else the dir of a leading `cd <dir> && `
# (stripped from the command, then re-prefixed like any workspace command), else '.'. A CI line is
# emitted only when its workspace has no other candidate (package.json script, Makefile/justfile
# target or any other manifest source): the manifest owns it. A line for a workspace no manifest
# covers stays. Any candidate whose command holds `${{` or `$GITHUB_` is dropped: bash cannot run it.
#
# Time box: GATE_DISCOVERY_TIMEOUT, whole seconds, default 180 (anything else: exit 2). It covers the
# file scan and, in --gate, the classifier call (killed with its process group). When it is hit the
# script prints nothing on stdout, names the box and the phase on stderr, and exits 1; --gate then
# writes no proposal. The clock ticks in whole seconds, so a box of N >= 1 fires after N real seconds and up to
# about 1 s later; box 0 fires at once.
#
# stderr: progress lines prefixed 'gate-candidates: ' (the scan every 500 files and at its end, the
# classifier call at start and end). stdout is unchanged by them.

set -u
# harlo_hash: this script's own content, one of the two inputs a proposal records (see --gate 2).
harlo_hash="$(shasum <"${BASH_SOURCE[0]}" | cut -c1-12)"
usage="usage: gate-candidates.sh <repo> | --validate <repo> <classified.json> | --gate <repo>"
mode=candidates
case "${1:-}" in --validate) mode=validate; shift ;; --gate) mode=gate; shift ;; esac
repo="${1:?$usage}"
classified=""
if [ "$mode" = validate ]; then
  classified="${2:?$usage}"
  case "$classified" in /*) ;; *) classified="$PWD/$classified" ;; esac
fi
timeout_s="${GATE_DISCOVERY_TIMEOUT:-180}"
case "$timeout_s" in ''|*[!0-9]*) echo "gate-candidates: GATE_DISCOVERY_TIMEOUT must be whole seconds, got '$timeout_s'" >&2; exit 2 ;; esac
# ponytail: whole-second clock ($SECONDS): the box fires once more than N ticks have passed, so never
# before N real seconds and up to about 1 s late; box 0 fires at once; no sub-second box.
started=$SECONDS
time_up() { [ "$timeout_s" -eq 0 ] || [ $((SECONDS - started)) -gt "$timeout_s" ]; }
cd "$repo" || exit 1
all_files="$(git ls-files)" || exit 1
# Only the files the rules read: manifests, lockfiles, CI workflows (keeps `tracked` cheap on big repos).
FILES="$(grep -E '(^|/)(package\.json|Makefile|justfile|Cargo\.toml|pyproject\.toml|setup\.py|playwright\.config\..*|package-lock\.json|pnpm-lock\.yaml|yarn\.lock|bun\.lockb|bun\.lock)$|^\.github/workflows/.*\.ya?ml$' <<<"$all_files")"

tracked() { grep -qxF -- "$1" <<<"$FILES"; }
in_ws() { if [ "$1" = . ]; then echo "$2"; else echo "$1/$2"; fi; }
cd_prefix() { if [ "$1" = . ]; then :; else printf 'cd %s && ' "$1"; fi; }
emit() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; }
progress() { echo "gate-candidates: $1" >&2; }
time_box_hit() { echo "gate-candidates: time box GATE_DISCOVERY_TIMEOUT=${timeout_s}s hit during $1; nothing written" >&2; }

# never_exits <name>: a script or target that serves or watches forever is no gate command.
never_exits() {
  case ":$1:" in *:start:*|*:dev:*|*:serve:*|*:watch:*) return 0 ;; esac
  return 1
}

# body_watches <body>: a script body or CI line that watches or serves forever: a --watch flag
# (--watch=false, --watchAll=false and --no-watch exit), or, in any && / || / ; segment,
# `<npm|pnpm|yarn|bun> [run] [flags] <name>` with a never-exiting <name>.
body_watches() {
  local body="$1" seg w name skip
  if grep -qE -- '(^|[[:space:]])--watch[A-Za-z]*([[:space:]]|$|=true)' <<<"$body"; then return 0; fi
  body="${body//&&/;}"; body="${body//||/;}"
  while IFS= read -r seg; do
    read -ra w <<<"$seg"
    case "${w[0]:-}" in npm|pnpm|yarn|bun) ;; *) continue ;; esac
    name=""; skip=0
    for w in "${w[@]:1}"; do
      if [ "$skip" -eq 1 ]; then skip=0; continue; fi
      case "$w" in
        --filter|-F|-w|--workspace) skip=1 ;;
        -*|run|run-script) ;;
        *) name="$w"; break ;;
      esac
    done
    if [ -n "$name" ] && never_exits "$name"; then return 0; fi
  done < <(tr ';' '\n' <<<"$body")
  return 1
}

# ws_installed <ws>: a package.json workspace is installed when the nearest dir at or above it
# with a lockfile (tracked or on disk) has a node_modules dir; with no lockfile up to the root,
# the workspace's own or the root's node_modules decides. A workspace without package.json passes.
ws_installed() {
  local ws="$1" dir="$1" lock
  tracked "$(in_ws "$ws" package.json)" || return 0
  while :; do
    for lock in package-lock.json pnpm-lock.yaml yarn.lock bun.lockb bun.lock; do
      if tracked "$(in_ws "$dir" "$lock")" || [ -f "$(in_ws "$dir" "$lock")" ]; then
        [ -d "$(in_ws "$dir" node_modules)" ]; return
      fi
    done
    if [ "$dir" = . ]; then break; fi
    dir="$(dirname "$dir")"
  done
  [ -d "$(in_ws "$ws" node_modules)" ] || [ -d node_modules ]
}

# pm_for <ws>: the package manager, from the lockfile in the workspace, else at the root.
pm_for() {
  local dir lock
  for dir in "$1" .; do
    for lock in pnpm-lock.yaml:pnpm yarn.lock:yarn bun.lockb:bun bun.lock:bun; do
      if tracked "$(in_ws "$dir" "${lock%%:*}")"; then echo "${lock##*:}"; return; fi
    done
  done
  echo npm
}

# make_targets <file>: plain target names (no assignments, no dot targets, no rule lists).
make_targets() {
  awk '/^[A-Za-z0-9_][A-Za-z0-9_-]*[ \t]*:/ { t = $0; sub(/[ \t]*:.*/, "", t); rest = substr($0, length(t) + 1); sub(/^[ \t]*/, "", rest); if (substr(rest, 2, 1) != "=") print t }' "$1"
}

# just_targets <file>: recipe names (parameters allowed, assignments not).
just_targets() {
  awk '/^[A-Za-z0-9_][A-Za-z0-9_-]*([ \t][^:=]*)?:/ && $0 !~ /:=/ { t = $0; sub(/[ \t:].*/, "", t); print t }' "$1"
}

# pyproject_scripts <file>: "<tool command>" per pdm/poe/hatch script.
pyproject_scripts() {
  awk '
    /^\[/ {
      sect = $0; gsub(/[\[\] \t]/, "", sect); kind = ""; name = ""
      if (sect == "tool.pdm.scripts") kind = "pdm"
      else if (sect == "tool.poe.tasks") kind = "poe"
      else if (sect ~ /^tool\.pdm\.scripts\./) { kind = "pdm-one"; name = substr(sect, 18) }
      else if (sect ~ /^tool\.poe\.tasks\./) { kind = "poe-one"; name = substr(sect, 16) }
      else if (sect ~ /^tool\.hatch\.envs\..+\.scripts$/) { kind = "hatch"; env = sect; sub(/^tool\.hatch\.envs\./, "", env); sub(/\.scripts$/, "", env) }
      if (kind == "pdm-one") print "pdm run " name
      if (kind == "poe-one") print "poe " name
      next
    }
    kind != "" && /^[A-Za-z0-9_-]+[ \t]*=/ {
      n = $0; sub(/[ \t]*=.*/, "", n)
      if (kind == "pdm") print "pdm run " n
      if (kind == "poe") print "poe " n
      if (kind == "hatch") print "hatch run " env ":" n
    }' "$1"
}

# ci_runs <file>: "<ws><TAB><command>" per `run:` command, single line or block, verbatim. The
# workspace is the step's working-directory, else the job's defaults.run.working-directory (else
# the workflow's), else the dir of a leading `cd <dir> && ` (stripped from the command), else '.'.
ci_runs() {
  awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    function norm(d) { gsub(/^["\x27]|["\x27]$/, "", d); sub(/^\.\//, "", d); sub(/\/+$/, "", d); return (d == "" ? "." : d) }
    function flush(   i, ws, c) {
      for (i = 1; i <= n; i++) {
        c = cmds[i]; ws = stepwd != "" ? stepwd : (jobwd != "" ? jobwd : globwd)
        if (ws == "" && c ~ /^cd [^ ;&|]+ && /) { ws = c; sub(/^cd /, "", ws); sub(/ .*/, "", ws); sub(/^cd [^ ]+ && /, "", c) }
        print (ws == "" ? "." : norm(ws)) "\t" c
      }
      n = 0; stepwd = ""
    }
    block && NF && indent($0) > keyind { l = $0; sub(/^ +/, "", l); cmds[++n] = l; next }
    block && !NF { next }
    { block = 0 }
    /^jobs:/ { injobs = 1 }
    injobs && NF && indent($0) <= 2 && $0 !~ /^ *- / { flush(); instep = 0; jobwd = "" }
    instep && NF && indent($0) <= stepind && $0 !~ /^ *- / { flush(); instep = 0 }
    /^ *- / { flush(); instep = 1; stepind = indent($0) }
    /^[ -]*working-directory:/ {
      l = $0; sub(/^[ -]*working-directory:[ \t]*/, "", l)
      if (instep) stepwd = l; else if (injobs) jobwd = l; else globwd = l
    }
    /^[ -]*run:/ {
      l = $0; keyind = indent(l); sub(/^[ -]*run:[ \t]*/, "", l)
      if (l == "|" || l == ">" || l ~ /^[|>][-+]?$/) { block = 1; keyind = indent($0); if ($0 ~ /^ *- /) keyind += 2 }
      else if (l != "") cmds[++n] = l
    }
    END { flush() }' "$1" | tr '\t' ' ' | sed 's/ /\t/'
}

# test_source <ws>: which source is the test fallback, first match in order.
test_source() {
  local ws="$1"
  if tracked "$(in_ws "$ws" package.json)" && [ -n "$(jq -r '.scripts.test // empty' "$(in_ws "$ws" package.json)")" ]; then echo pkg
  elif tracked "$(in_ws "$ws" Makefile)" && make_targets "$(in_ws "$ws" Makefile)" | grep -qx test; then echo make
  elif tracked "$(in_ws "$ws" Cargo.toml)"; then echo cargo
  elif tracked "$(in_ws "$ws" pyproject.toml)" || tracked "$(in_ws "$ws" setup.py)"; then echo pytest
  fi
}

script_rule() {
  local name="$1" ws="$2" rule=script
  if [ "$name" = build ]; then rule="$rule,build-prereq"; fi
  if grep -qE '(^|[:_-])e2e($|[:_-])' <<<"$name"; then rule="$rule,e2e"; fi
  if [ "$name" = test ] && [ "$(test_source "$ws")" = pkg ]; then rule="$rule,test-fallback"; fi
  echo "$rule"
}

package_json() {
  local ws="$1" file="$2" pm name
  pm="$(pm_for "$ws")"
  jq -r '.scripts // {} | to_entries[] | [.key, (.value | tostring)] | @tsv' "$file" | while IFS=$'\t' read -r name body; do
    if never_exits "$name" || body_watches "$body"; then continue; fi
    emit "$ws" "$file" "$(cd_prefix "$ws")$pm run $name" "$(script_rule "$name" "$ws")"
  done
}

targets() {
  local ws="$1" file="$2" tool="$3" name rule
  while IFS= read -r name; do
    if never_exits "$name"; then continue; fi
    rule=target
    if [ "$name" = build ]; then rule="$rule,build-prereq"; fi
    if [ "$tool" = make ] && [ "$name" = test ] && [ "$(test_source "$ws")" = make ]; then rule="$rule,test-fallback"; fi
    emit "$ws" "$file" "$(cd_prefix "$ws")$tool $name" "$rule"
  done < <("${tool}_targets" "$file")
}

cargo_toml() {
  local ws="$1" file="$2"
  emit "$ws" "$file" "$(cd_prefix "$ws")cargo build" "manifest,build-prereq"
  emit "$ws" "$file" "$(cd_prefix "$ws")cargo test" "manifest$([ "$(test_source "$ws")" = cargo ] && echo ,test-fallback)"
}

pyproject_toml() {
  local ws="$1" file="$2" cmd name
  while IFS= read -r cmd; do
    name="${cmd##* }"
    case "$cmd" in "hatch run "*) name="${name#*:}" ;; esac
    if never_exits "$name"; then continue; fi
    emit "$ws" "$file" "$(cd_prefix "$ws")$cmd" script
  done < <(pyproject_scripts "$file")
  if [ "$(test_source "$ws")" = pytest ]; then emit "$ws" "$file" "$(cd_prefix "$ws")pytest" test-fallback; fi
}

setup_py() {
  local ws="$1" file="$2"
  if [ "$(test_source "$ws")" = pytest ] && ! tracked "$(in_ws "$ws" pyproject.toml)"; then
    emit "$ws" "$file" "$(cd_prefix "$ws")pytest" test-fallback
  fi
}

playwright_config() { emit "$1" "$2" "$(cd_prefix "$1")playwright test" e2e; }

ci_file() {
  local file="$1" ws cmd
  while IFS=$'\t' read -r ws cmd; do
    if body_watches "$cmd"; then continue; fi
    emit "$ws" "$file" "$(cd_prefix "$ws")$cmd" ci
  done < <(ci_runs "$file")
}

# all_candidates: scans the manifest files under the time box; returns 124 when the box is hit.
# A workspace not installed (ws_installed) yields nothing, CI lines count as workspace '.'.
all_candidates() {
  local file ws base n=0 total last_ws="" ok=0
  total="$(grep -c . <<<"$FILES")"
  while IFS= read -r file; do
    if [ -z "$file" ]; then continue; fi
    if time_up; then time_box_hit "the scan ($n of $total files)"; return 124; fi
    n=$((n + 1))
    if [ $((n % 500)) -eq 0 ]; then progress "scanned $n of $total files"; fi
    ws="$(dirname "$file")"; base="$(basename "$file")"
    case "$file" in .github/workflows/*) ws=. ;; esac
    # git lists a workspace's files together, so the last answer is reused (no per-ws map in bash 3.2).
    if [ "$ws" != "$last_ws" ]; then last_ws="$ws"; ok=0; if ws_installed "$ws"; then ok=1; fi; fi
    if [ "$ok" -eq 0 ]; then continue; fi
    case "$file" in
      .github/workflows/*.yml|.github/workflows/*.yaml) ci_file "$file"; continue ;;
    esac
    case "$base" in
      package.json) package_json "$ws" "$file" ;;
      Makefile) targets "$ws" "$file" make ;;
      justfile) targets "$ws" "$file" just ;;
      Cargo.toml) cargo_toml "$ws" "$file" ;;
      pyproject.toml) pyproject_toml "$ws" "$file" ;;
      setup.py) setup_py "$ws" "$file" ;;
      playwright.config.*) playwright_config "$ws" "$file" ;;
    esac
  done <<<"$FILES"
  progress "scanned $n of $total files"
}

# drop_ci_noise: stdin candidates without a command that holds a GitHub-only expression (${{ or
# $GITHUB_, bash cannot run it), and without a CI line (rule ci) for a workspace that has a
# non-CI candidate: the manifest owns it.
drop_ci_noise() {
  local all; all="$(cat)"
  awk -F'\t' 'NR == FNR { if ($4 != "ci") manifest[$1] = 1; next }
    index($3, "${{") || index($3, "$GITHUB_") { next }
    $4 == "ci" && ($1 in manifest) { next }
    { print }' <(echo "$all") <(echo "$all")
}

print_candidates() {
  local raw found
  raw="$(all_candidates)" || return 1
  found="$(awk -F'\t' '!seen[$0]++' <<<"$raw" | drop_ci_noise)"
  if [ -n "$found" ]; then echo "$found"; else echo none; fi
}

# valid_rows <candidates> <json>: "<ws> <command> <category> <needs_services>" per classified
# command that is verbatim in the candidates.
valid_rows() {
  jq -r '.commands[] | [.command, .category, ((.needs_services // false) | tostring)] | join("\t")' "$2" |
    awk -F'\t' 'NR == FNR { if (NF >= 4 && !($3 in ws)) ws[$3] = $1; next }
      ($1 in ws) { print ws[$1] "\t" $1 "\t" $2 "\t" $3 }' <(printf '%s\n' "$1") -
}

# gate_rows: stdin valid_rows; "G <ws> <umbrella 0 | part rank> <cmd>" or "X <ws> <cmd> <reason>".
gate_rows() {
  local ws cmd cat needs name umbrella rank
  while IFS=$'\t' read -r ws cmd cat needs; do
    name="${cmd##* }"; umbrella=""
    case "$name" in
      check|complete-check) umbrella="$ws" ;;
      *:check|*:complete-check) if [ -d "${name%:*}" ]; then umbrella="${name%:*}"; fi ;;
    esac
    if [ "$needs" = true ]; then emit X "$ws" "$cmd" "needs services"; continue; fi
    if [ "$cat" = e2e ]; then emit X "$ws" "$cmd" e2e; continue; fi
    if [ -n "$umbrella" ]; then emit G "$umbrella" 0 "$cmd"; continue; fi
    case "$cat" in
      build) rank=1 ;; lint) rank=2 ;; format) rank=3 ;; typecheck) rank=4 ;; test) rank=5 ;;
      *) emit X "$ws" "$cmd" "$cat"; continue ;;
    esac
    if [ "$ws" != . ]; then cmd="${cmd#"cd $ws && "}"; fi
    emit G "$ws" "$rank" "$cmd"
  done
}

# trim: stdin, one line, without surrounding whitespace.
trim() { sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'; }

# chain_remainder <rows> <cands>: for a root umbrella whose package.json body is a && chain of
# '<pm> run <x>:<check|complete-check>' aliases, expands each alias one level (its body from the same
# root package.json, split on &&) and prints the segments the workspace gates do not cover, one per line,
# in order, deduplicated. A segment '<pm> run --filter <y> <check|complete-check>' (or '<pm> --filter <y>
# run ...') is covered when y is the basename of a non-root workspace with its own umbrella gate row.
# Fails (no root change) when there is no root umbrella, a top-level segment is not such an alias or the
# alias does not exist.
chain_remainder() {
  local rows="$1" cands="$2" cmd src body seg alias abody aseg kept=""
  cmd="$(awk -F'\t' '$1 == "G" && $2 == "." && $3 == 0 { print $4; exit }' <<<"$rows")"
  if [ -z "$cmd" ]; then return 1; fi
  src="$(c="$cmd" awk -F'\t' 'BEGIN { c = ENVIRON["c"] } $1 == "." && $3 == c { print $2; exit }' <<<"$cands")"
  if [ -z "$src" ]; then return 1; fi
  body="$(jq -r --arg n "${cmd##* }" '.scripts[$n] // empty' "$src")"
  if [ -z "$body" ]; then return 1; fi
  while IFS= read -r seg; do
    seg="$(trim <<<"$seg")"
    [[ "$seg" =~ ^(npm|pnpm|yarn|bun)\ run\ ([^[:space:]:]+):(complete-)?check$ ]] || return 1
    alias="${BASH_REMATCH[2]}:${BASH_REMATCH[3]}check"
    abody="$(jq -r --arg n "$alias" '.scripts[$n] // empty' "$src")"
    if [ -z "$abody" ]; then return 1; fi
    while IFS= read -r aseg; do
      aseg="$(trim <<<"$aseg")"
      if [ -z "$aseg" ]; then continue; fi
      # ponytail: matches by dir basename; package.json name matching deferred.
      if [[ "$aseg" =~ ^(npm|pnpm|yarn|bun)\ (run\ --filter|--filter)\ ([^[:space:]]+)\ (run\ )?(complete-)?check$ ]] &&
        y="${BASH_REMATCH[3]}" awk -F'\t' 'BEGIN { y = ENVIRON["y"] } $1 == "G" && $3 == 0 && $2 != "." { n = split($2, p, "/"); if (p[n] == y) f = 1 } END { exit !f }' <<<"$rows"; then
        continue
      fi
      if ! grep -qxF -- "$aseg" <<<"$kept"; then kept="${kept:+$kept$'\n'}$aseg"; fi
    done < <(sed 's/&&/\n/g' <<<"$abody")
  done < <(sed 's/&&/\n/g' <<<"$body")
  if [ -n "$kept" ]; then printf '%s\n' "$kept"; fi
}

validate() {
  local rows rest gate cands="${CANDS:-}"
  if [ -z "$cands" ]; then cands="$(print_candidates)" || return 1; fi
  rows="$(valid_rows "$cands" "$classified" | gate_rows)" || return 1
  if rest="$(chain_remainder "$rows" "$cands")"; then
    # joined by awk: a '&' in a ${x//pat/repl} replacement means the match under bash >= 5.2
    rest="$(awk 'NR > 1 { printf " && " } { printf "%s", $0 }' <<<"$rest")"
    rows="$(rest="$rest" awk -F'\t' 'BEGIN { rest = ENVIRON["rest"] } $1 == "G" && $2 == "." && $3 == 0 { print "X\t.\t" $4 "\tchains workspace gates"; if (rest != "") print "G\t.\t1\t" rest; next } $1 == "G" && $2 == "." { next } { print }' <<<"$rows")"
  fi
  gate="$(awk -F'\t' '$1 == "G" {
      ws = $2
      if (!(ws in seen)) { seen[ws] = 1; order[n++] = ws }
      if ($3 == 0) { if (!(ws in umbrella)) umbrella[ws] = $4; next }
      if (!((ws, $4) in dup)) { dup[ws, $4] = 1; parts[ws, $3] = (((ws, $3) in parts) ? parts[ws, $3] " && " : "") $4 }
    }
    END {
      for (i = 0; i < n; i++) {
        ws = order[i]; cmd = ""
        if (ws in umbrella) cmd = umbrella[ws]
        else {
          for (r = 1; r <= 5; r++) if ((ws, r) in parts) cmd = cmd (cmd == "" ? "" : " && ") parts[ws, r]
          if (ws != ".") cmd = "cd " ws " && " cmd
        }
        print "- " ws ": " cmd
      }
    }' <<<"$rows")"
  echo "## Verify"
  if [ -n "$gate" ]; then echo "$gate"; fi
  echo
  echo "## Not in the gate"
  awk -F'\t' '$1 == "X" { print "- " $2 ": " $3 " (" $4 ")" }' <<<"$rows"
  [ -n "$gate" ]
}

# verify_lines <file>: the '- <ws>: <cmd>' lines of the file's '## Verify' section.
verify_lines() {
  # shellcheck disable=SC2016
  awk '/^## Verify[ \t]*$/ { in_verify = 1; next } /^## / { in_verify = 0 } in_verify && /^- / { print }' "$1" |
    sed -E 's/[[:space:]]+$//; s/^(- [^:]*): `(.*)`$/\1: \2/'
}

classify_input() {
  echo "Classify each candidate command of this repo. Answer with JSON only, no prose, in the shape"
  echo '{"commands":[{"command":"<verbatim candidate command>","category":"lint|format|typecheck|test|build|e2e|other","needs_services":false}]}'
  echo "needs_services is true when the command needs a database, a network service or a running server."
  echo "Candidates, tab-separated: workspace, source file, command, rule."
  printf '%s\n' "$1"
}

# classify <candidates> <json file>: the classifier call under the time box; returns 124 when hit.
# Runs in its own process group (set -m) so the box kills the classifier and its children;
# the wait is a poll in this shell, so no watchdog process exists to orphan.
classify() {
  local pid
  progress "classifier call starts on $(grep -c . <<<"$1") candidates"
  set -m
  ( set -o pipefail; classify_input "$1" | bash -c "${GATE_CLASSIFY_CMD:-claude -p --model haiku}" | sed '/^```/d' >"$2" ) &
  pid=$!
  set +m
  trap 'kill -TERM -- "-$pid" 2>/dev/null; exit 130' INT TERM
  while kill -0 "$pid" 2>/dev/null; do
    if time_up; then
      kill -TERM -- "-$pid" 2>/dev/null; wait "$pid" 2>/dev/null; trap - INT TERM
      time_box_hit "the classifier call"; return 124
    fi
    sleep 0.1
  done
  wait "$pid"; local rc=$?
  trap - INT TERM
  progress "classifier call done"
  return $rc
}

# manifests_hash: the first 12 hex of a hash over the FILES set, path plus content, sorted.
manifests_hash() {
  local f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf '%s\t%s\n' "$f" "$(shasum <"$f" 2>/dev/null | cut -c1-40)"
  done <<<"$FILES" | LC_ALL=C sort | shasum | cut -c1-12
}

# header_value <file> <key>: the value of the file's '<key>: <value>' header line, empty when absent.
header_value() { sed -n "s/^$2: //p" "$1" | head -n 1; }

# print_gate <source> <lines>
print_gate() { echo "source: $1"; echo "$2"; }

# <dir name>-<hash of the full physical path>: two repos never share one, a symlinked path still does.
# Args: <proposals dir>
proposal_path() {
  local real; real="$(pwd -P)"
  echo "$1/$(basename "$real")-$(printf '%s\n' "$real" | shasum | cut -c1-12).md"
}

# GATE_KEEP_PROPOSAL=1 (a running legacy task): when --gate finds nothing, the existing proposal file's
# gate lines are used as they are, header-less or stale.
keep_proposal() {
  local proposal lines
  [ -n "${GATE_KEEP_PROPOSAL:-}" ] || return 1
  proposal="$(proposal_path "${GATE_PROPOSALS_DIR:-$HOME/.harlo/gate-proposals}")"
  [ -f "$proposal" ] && lines="$(verify_lines "$proposal")" && [ -n "$lines" ] || return 1
  print_gate "proposal $proposal (kept for a running task, not regenerated)" "$lines"
}

# gate_failed: --gate found no gate. Nothing on stdout, one 'discovery failed: <why>' line on stderr,
# and, for a stale proposal, a line saying it was not used. Exit 1.
gate_failed() {
  echo "discovery failed: ${fail_reason:-unknown}" >&2
  if [ -n "$stale_proposal" ]; then echo "the old proposal at $stale_proposal was not used" >&2; fi
  return 1
}

gate() {
  local lines dir proposal cands json
  fail_reason=""; stale_proposal=""
  if [ -f CLAUDE.md ] && lines="$(verify_lines CLAUDE.md)" && [ -n "$lines" ]; then
    print_gate "CLAUDE.md ## Verify" "$lines"; return
  fi
  dir="${GATE_PROPOSALS_DIR:-$HOME/.harlo/gate-proposals}"
  proposal="$(proposal_path "$dir")"
  local manifests stale=""
  manifests="$(manifests_hash)"
  if [ -f "$proposal" ]; then
    if [ "$(header_value "$proposal" harlo)" != "$harlo_hash" ]; then stale="harlo changed"
    elif [ "$(header_value "$proposal" manifests)" != "$manifests" ]; then stale="manifests changed"
    elif ! lines="$(verify_lines "$proposal")" || [ -z "$lines" ]; then stale="no gate lines"
    fi
    if [ -z "$stale" ]; then
      print_gate "proposal $proposal (reused, no discovery)" "$lines"; return
    fi
  fi
  if [ -n "$stale" ]; then stale_proposal="$proposal"; fi
  cands="$(print_candidates)" || { fail_reason="time box hit (GATE_DISCOVERY_TIMEOUT=${timeout_s}s) during the scan"; return 1; }
  if [ "$cands" = none ]; then fail_reason="no gate candidates in $PWD"; return 1; fi
  json="$(mktemp)"
  classify "$cands" "$json"; local rc=$?
  if [ "$rc" -eq 124 ]; then rm -f "$json"; fail_reason="time box hit (GATE_DISCOVERY_TIMEOUT=${timeout_s}s) during the classifier call"; return 1; fi
  if [ "$rc" -ne 0 ]; then rm -f "$json"; fail_reason="classifier failed"; return 1; fi
  classified="$json"; CANDS="$cands"
  local proposal_text
  proposal_text="$(validate)" || { rm -f "$json"; fail_reason="no gate left after validation"; return 1; }
  rm -f "$json"
  mkdir -p "$dir"
  local file_text
  file_text="$(printf 'harlo: %s\nmanifests: %s\n\n%s' "$harlo_hash" "$manifests" "$proposal_text")"
  if [ -n "$stale" ]; then
    local tmp_proposal; tmp_proposal="$(mktemp "$dir/.proposal.XXXXXX")"
    printf '%s\n' "$file_text" >"$tmp_proposal" && mv -f "$tmp_proposal" "$proposal" || { rm -f "$tmp_proposal"; fail_reason="cannot write the proposal $proposal"; return 1; }
    print_gate "proposal $proposal (stale: $stale, rediscovered)" "$(verify_lines "$proposal")"
  elif (set -C; printf '%s\n' "$file_text" >"$proposal") 2>/dev/null; then
    print_gate "discovered, proposal written to $proposal" "$(verify_lines "$proposal")"
  else
    print_gate "proposal $proposal (appeared meanwhile, not overwritten)" "$(verify_lines "$proposal")"
  fi
}

case "$mode" in
  candidates) print_candidates ;;
  validate) validate ;;
  gate) gate || keep_proposal || gate_failed ;;
esac
