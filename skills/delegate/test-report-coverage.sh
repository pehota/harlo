#!/bin/bash
#
# test-report-coverage.sh — tests for report-coverage.sh: every [cN] under task.md
# "## Findings" is cited in report.md or listed under "## Findings not used (why)".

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

# fixture <name> <findings> <not-used> <report>: a task dir with those sections
fixture() {
  mkdir -p "$TMP/$1"
  printf '# t\n\n## Findings\n%s\n\n## Findings not used (why)\n%s\n\n## Verdict\n[c99] stray\n' "$2" "$3" > "$TMP/$1/task.md"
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

run missing
assert_eq 2 "$rc" "missing files: exit"
case "$out" in *report.md*|*task.md*) ok "missing files: message names the file" ;; *) bad "missing files: no message" ;; esac

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
