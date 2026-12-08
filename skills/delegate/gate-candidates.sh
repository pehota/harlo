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
#
# --gate resolves in order, and prints 'source: ...' first, then the '- <ws>: <cmd>' lines:
#   1. the repo's CLAUDE.md '## Verify' section (backticks around the command stripped)
#   2. the proposal file ${GATE_PROPOSALS_DIR:-$HOME/.harlo/gate-proposals}/<dir name>-<hash>.md
#      (<hash>: the first 12 hex digits of the sha1 of the repo's full physical path)
#   3. discovery: candidates -> ${GATE_CLASSIFY_CMD:-claude -p --model haiku} (the prompt and
#      the candidates on stdin, JSON on stdout) -> --validate -> the proposal file, written
#      with noclobber and never overwritten (a file that appears meanwhile is used instead).
#      The proposal file holds the same '## Verify' section, so one parser reads both 1 and 2.
#
# Rules (comma-joined in the last column), ported from the dod plugin:
#   script / target / manifest / ci   where the candidate came from
#   build-prereq                      a build or start step: must run green first
#   test-fallback                     the first test match per workspace, in order:
#                                     package.json test, Makefile test, cargo test, pytest
#   e2e                               an e2e script, or playwright test with a config
#   package manager from the lockfile: pnpm-lock.yaml, yarn.lock, bun.lockb/bun.lock, else npm

set -u
usage="usage: gate-candidates.sh <repo> | --validate <repo> <classified.json> | --gate <repo>"
mode=candidates
case "${1:-}" in --validate) mode=validate; shift ;; --gate) mode=gate; shift ;; esac
repo="${1:?$usage}"
classified=""
if [ "$mode" = validate ]; then
  classified="${2:?$usage}"
  case "$classified" in /*) ;; *) classified="$PWD/$classified" ;; esac
fi
cd "$repo" || exit 1
FILES="$(git ls-files)" || exit 1

tracked() { grep -qxF -- "$1" <<<"$FILES"; }
in_ws() { if [ "$1" = . ]; then echo "$2"; else echo "$1/$2"; fi; }
cd_prefix() { if [ "$1" = . ]; then :; else printf 'cd %s && ' "$1"; fi; }
emit() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4"; }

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

# ci_runs <file>: every `run:` command, single line or block, verbatim.
ci_runs() {
  awk '
    function indent(s) { match(s, /^ */); return RLENGTH }
    block && NF && indent($0) > keyind { l = $0; sub(/^ +/, "", l); print l; next }
    block && !NF { next }
    { block = 0 }
    /^[ -]*run:/ {
      l = $0; keyind = indent(l); sub(/^[ -]*run:[ \t]*/, "", l)
      if (l == "|" || l == ">" || l ~ /^[|>][-+]?$/) { block = 1; keyind = indent($0); if ($0 ~ /^ *- /) keyind += 2 }
      else if (l != "") print l
    }' "$1" | tr '\t' ' '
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
  case "$name" in build|start) rule="$rule,build-prereq" ;; esac
  if grep -qE '(^|[:_-])e2e($|[:_-])' <<<"$name"; then rule="$rule,e2e"; fi
  if [ "$name" = test ] && [ "$(test_source "$ws")" = pkg ]; then rule="$rule,test-fallback"; fi
  echo "$rule"
}

package_json() {
  local ws="$1" file="$2" pm name
  pm="$(pm_for "$ws")"
  jq -r '.scripts // {} | keys_unsorted[]' "$file" | while IFS= read -r name; do
    emit "$ws" "$file" "$(cd_prefix "$ws")$pm run $name" "$(script_rule "$name" "$ws")"
  done
}

targets() {
  local ws="$1" file="$2" tool="$3" name rule
  while IFS= read -r name; do
    rule=target
    case "$name" in build|start) rule="$rule,build-prereq" ;; esac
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
  local ws="$1" file="$2" cmd
  while IFS= read -r cmd; do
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
  local file="$1" cmd
  while IFS= read -r cmd; do emit . "$file" "$cmd" ci; done < <(ci_runs "$file")
}

all_candidates() {
  local file ws base
  while IFS= read -r file; do
    ws="$(dirname "$file")"; base="$(basename "$file")"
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
}

print_candidates() {
  local found
  found="$(all_candidates | awk '!seen[$0]++')"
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

validate() {
  local rows gate
  rows="$(valid_rows "$(print_candidates)" "$classified" | gate_rows)" || return 1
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

# print_gate <source> <lines>
print_gate() { echo "source: $1"; echo "$2"; }

gate() {
  local lines dir proposal cands json
  if [ -f CLAUDE.md ] && lines="$(verify_lines CLAUDE.md)" && [ -n "$lines" ]; then
    print_gate "CLAUDE.md ## Verify" "$lines"; return
  fi
  dir="${GATE_PROPOSALS_DIR:-$HOME/.harlo/gate-proposals}"
  # <dir name>-<hash of the full physical path>: two repos never share one, a symlinked path still does.
  local real; real="$(pwd -P)"
  proposal="$dir/$(basename "$real")-$(printf '%s\n' "$real" | shasum | cut -c1-12).md"
  if [ -f "$proposal" ] && lines="$(verify_lines "$proposal")" && [ -n "$lines" ]; then
    print_gate "proposal $proposal (reused, no discovery)" "$lines"; return
  fi
  cands="$(print_candidates)"
  if [ "$cands" = none ]; then echo "no gate candidates in $PWD" >&2; return 1; fi
  json="$(mktemp)"
  if ! classify_input "$cands" | bash -c "${GATE_CLASSIFY_CMD:-claude -p --model haiku}" | sed '/^```/d' >"$json"; then
    rm -f "$json"; echo "classifier failed" >&2; return 1
  fi
  classified="$json"
  local proposal_text
  proposal_text="$(validate)" || { rm -f "$json"; echo "no gate left after validation" >&2; return 1; }
  rm -f "$json"
  mkdir -p "$dir"
  if (set -C; printf '%s\n' "$proposal_text" >"$proposal") 2>/dev/null; then
    print_gate "discovered, proposal written to $proposal" "$(verify_lines "$proposal")"
  else
    print_gate "proposal $proposal (appeared meanwhile, not overwritten)" "$(verify_lines "$proposal")"
  fi
}

case "$mode" in
  candidates) print_candidates ;;
  validate) validate ;;
  gate) gate ;;
esac
