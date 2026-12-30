#!/bin/bash
#
# test-report-coverage.sh — tests for report-coverage.sh: every [cN] finding in
# findings.md is cited in report.md or listed under "## Findings not used (why)"
# there, and carries a non-empty quote: "<verbatim text>".

set -u
cd "$(dirname "$0")" || exit 1
COVERAGE="$PWD/report-coverage.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# fixture <name> <findings> <not-used> <report>: a task dir whose findings.md has
# those sections; every finding line "[cN] x" gets a quote unless it has one
fixture() {
  mkdir -p "$TMP/$1"
  printf '# t\n\n## Findings\n- [c99] stray in task.md\n' > "$TMP/$1/task.md"
  printf '# findings\n\n%s\n\n## Findings not used (why)\n%s\n' "$(printf '%s\n' "$2" | sed -E 's/^(\[c[0-9]+\] [a-z])$/\1 quote: "q"/')" "$3" > "$TMP/$1/findings.md"
  printf '%s\n' "$4" > "$TMP/$1/report.md"
}
run() { out="$(bash "$COVERAGE" "$TMP/$1" 2>&1)"; rc=$?; }

fixture all '[c1] a
[c2] b' '' 'one [c1] two [c2]'
run all
assert_eq 0 "$rc" "all cited: exit"

fixture one '[c1] a
[c2] b' '' 'only [c1]'
run one
assert_eq 1 "$rc" "one uncited: exit"
case "$out" in *"[c2]"*) ok "one uncited: output names c2" ;; *) bad "one uncited: output lacks c2: $out" ;; esac
case "$out" in *"[c1]"*) bad "one uncited: output wrongly names c1" ;; *) ok "one uncited: c1 not named" ;; esac

fixture unused '[c1] a
[c2] b' '[c2] weak source' 'only [c1]'
run unused
assert_eq 0 "$rc" "uncited but listed as not used: exit"

fixture lead '[c3] a
[c5] b' '- [c5] duplicate of [c3]' 'cites neither'
run lead
assert_eq 1 "$rc" "id in the why does not count as listed: exit"
case "$out" in *"[c3]"*) ok "why id: output names c3" ;; *) bad "why id: output lacks c3: $out" ;; esac
case "$out" in *"[c5]"*) bad "why id: output wrongly names c5" ;; *) ok "why id: c5 not named" ;; esac

fixture ten '[c1] a
[c10] b' '' 'only [c10]'
run ten
assert_eq 1 "$rc" "c10 cited does not cover c1: exit"
case "$out" in *"[c1]"*) ok "c10 cited: output names c1" ;; *) bad "c10 cited: output lacks c1" ;; esac

fixture one2 '[c1] a
[c10] b' '' 'only [c1]'
run one2
assert_eq 1 "$rc" "c1 cited does not cover c10: exit"
case "$out" in *"[c10]"*) ok "c1 cited: output names c10" ;; *) bad "c1 cited: output lacks c10" ;; esac

fixture multi '[c3] a
[c4] b
[c5] c' '' 'both [c3, c4] and [c5][c5]'
run multi
assert_eq 0 "$rc" "[c3, c4] form counts: exit"

# quotes: a finding without a quote, or with an empty one, is listed (exit 1) even when cited
fixture quoted '- [c1] a claim quote: "verbatim text"' '' 'only [c1]'
run quoted
assert_eq 0 "$rc" "bullet finding with a quote: exit"

fixture noquote '- [c1] a claim quote: "text"
- [c2] no quote here' '' 'both [c1] [c2]'
run noquote
assert_eq 1 "$rc" "cited finding without a quote: exit"
case "$out" in *"[c2]"*"quote"*) ok "no quote: line names c2" ;; *) bad "no quote: output lacks c2 line: $out" ;; esac
case "$out" in *"[c1]"*) bad "no quote: output wrongly names c1" ;; *) ok "no quote: c1 not named" ;; esac

fixture emptyq '[c1] a claim quote: ""' '' 'only [c1]'
run emptyq
assert_eq 1 "$rc" "empty quote: exit"
case "$out" in *"[c1]"*) ok "empty quote: output names c1" ;; *) bad "empty quote: output lacks c1" ;; esac

fixture blankq '[c1] a claim quote: "  "' '' 'only [c1]'
run blankq
assert_eq 1 "$rc" "blank quote: exit"

# verbatim text that itself starts with a quote mark is a quote
fixture innerq '[c1] a claim quote: ""disableClaudeAiConnectors": true"
[c2] b claim quote: ""hello""' '' 'both [c1] [c2]'
run innerq
assert_eq 0 "$rc" "quoted text starting with a quote mark: exit"

# an empty quote stays empty when other quoted text follows it on the line
fixture emptythen '[c1] a claim quote: "" note: "x"' '' 'only [c1]'
run emptythen
assert_eq 1 "$rc" "empty quote before other quoted text: exit"
fixture blankthen '[c1] a claim quote: "  " note "x"' '' 'only [c1]'
run blankthen
assert_eq 1 "$rc" "blank quote before other quoted text: exit"
fixture emptycomma '[c1] a claim quote: "", date: "x"' '' 'only [c1]'
run emptycomma
assert_eq 1 "$rc" "empty quote before a comma: exit"
fixture emptysemi '[c1] a claim quote: ""; note: "x"' '' 'only [c1]'
run emptysemi
assert_eq 1 "$rc" "empty quote before a semicolon: exit"
fixture blankcomma '[c1] a claim quote: "  ", read: "full"' '' 'only [c1]'
run blankcomma
assert_eq 1 "$rc" "blank quote before a comma: exit"
fixture onlymarks '[c1] a claim quote: """"' '' 'only [c1]'
run onlymarks
assert_eq 1 "$rc" "nothing but quote marks: exit"

fixture unusednq '[c1] a claim quote: "q"
[c2] no quote' '[c2] weak source' 'only [c1]'
run unusednq
assert_eq 1 "$rc" "uncited and listed as not used but quote-less: exit"

# a [cN] only in task.md does not count: findings come from findings.md
fixture stray '[c1] a' '' 'only [c1]'
run stray
case "$out" in *"[c99]"*) bad "task.md [c99] wrongly read" ;; *) ok "task.md findings are not read" ;; esac

# the report's place: artifacts/report.md, else the older report.md; messages name the file looked at
fixture newplace '[c1] a
[c2] b' '' 'only [c1]'
mkdir "$TMP/newplace/artifacts"; mv "$TMP/newplace/report.md" "$TMP/newplace/artifacts/report.md"
run newplace
assert_eq 1 "$rc" "report in artifacts/: exit"
case "$out" in *"cited in artifacts/report.md"*"[c2]"*) ok "report in artifacts/: message names it" ;; *) bad "report in artifacts/: $out" ;; esac

case "$(bash "$COVERAGE" "$TMP/one" 2>&1)" in *"cited in report.md"*) ok "older place: message names report.md" ;; *) bad "older place: message does not name report.md" ;; esac

fixture bothplaces '[c1] a' '' 'cites nothing'
mkdir "$TMP/bothplaces/artifacts"; echo '[c1]' > "$TMP/bothplaces/artifacts/report.md"
run bothplaces
assert_eq 0 "$rc" "both places: artifacts/report.md wins"

fixture neither '[c1] a' '' 'x'
rm "$TMP/neither/report.md"
run neither
assert_eq 2 "$rc" "no report in either place: exit"
case "$out" in *"missing $TMP/neither/artifacts/report.md"*) ok "no report: message names the new place" ;; *) bad "no report: $out" ;; esac

run missing
assert_eq 2 "$rc" "missing files: exit"
case "$out" in *report.md*|*findings.md*) ok "missing files: message names the file" ;; *) bad "missing files: no message" ;; esac

mkdir -p "$TMP/nofindings"; printf '# t\n' > "$TMP/nofindings/task.md"; printf 'r\n' > "$TMP/nofindings/report.md"
run nofindings
assert_eq 2 "$rc" "missing findings.md: exit"
case "$out" in *findings.md*) ok "missing findings.md: message names it" ;; *) bad "missing findings.md: no name: $out" ;; esac

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
