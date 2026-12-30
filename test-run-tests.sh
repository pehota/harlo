#!/bin/bash
#
# test-run-tests.sh — tests for run-tests.sh: which tests it chooses for a changed file (its functions, called
# in one shared scratch repo) and a few whole runs of it on stub suites. The scratch scripts have made-up
# names, so this file never counts as a reader of a real script.

set -u
cd "$(dirname "$0")" || exit 1
RUNNER="$PWD/run-tests.sh"
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() { if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi; }
assert_has() { case "$2" in *"$1"*) ok "$3" ;; *) bad "$3: no '$1' in: $2" ;; esac; }
assert_lacks() { case "$2" in *"$1"*) bad "$3: '$1' in: $2" ;; *) ok "$3" ;; esac; }

T="$(mktemp -d)" || exit 1
trap 'rm -rf "$T"' EXIT
R="$T/repo"
mkdir -p "$R/skills/delegate/fixtures/shapes/round" "$R/cli" "$R/docs" "$R/agents"
cp "$RUNNER" "$R/"
cd "$R" || exit 1
D=skills/delegate

put() { printf '#!/bin/bash\ncd "$(dirname "$0")" || exit 1\n' >"$1"; printf '%s\n' "${@:2}" >>"$1"; }  # <script> <line>...
text() { printf '%s\n' "${@:2}" >"$1"; }  # <file> <line>...
put $D/leaf.sh 'echo leaf'
put $D/test-leaf.sh 'bash ./leaf.sh >/dev/null'
put $D/top.sh '# hub.sh is only spoken of here' 'bash "$HERE/leaf.sh"'
put $D/test-top.sh '# leaf.sh only in a comment' 'bash ./top.sh'
put $D/lib.sh 'lib() { :; }'
put $D/one.sh '. "$HERE/lib.sh"'
put $D/test-one.sh 'bash ./one.sh'
put $D/hub.sh 'hub() { :; }'
for u in u1 u2 u3 u4; do put "$D/$u.sh" '. "$HERE/hub.sh"'; done
put $D/lonely.sh 'echo nobody tests this'
put $D/test-shapes.sh 'ls fixtures/shapes'
text $D/fixtures/shapes/round/data.txt 'round'
put $D/reader.sh 'cat ../../cli/a.go'
put $D/test-reader.sh 'bash ./reader.sh'
put $D/deep.sh 'echo deep'
put $D/fixtures/stubs.sh 'bash "$HERE/deep.sh"' 'ONE="$HERE/one.sh"'
put $D/test-stubbed.sh '. ./fixtures/stubs.sh'
for i in 1 2 3 4 5 6 7; do put "$D/test-deep$i.sh" 'bash ./deep.sh'; done
put $D/test-flow.sh 'bash ./one.sh && bash ./top.sh'
put $D/test-slow.sh 'sleep 1'
text docs/notes.md 'notes'
text agents/role.md 'a role'
text cli/go.mod 'module scratch' '' 'go 1.21'
text cli/a.go 'package main' '' 'func alpha() string { return "leaf.sh" }' '' 'type w int' '' 'func (w) paint() {}' '' 'func main() {}'
text cli/a_test.go 'package main' '' 'import "testing"' '' 'func TestAlpha(t *testing.T) {' '	alpha()' '}'
text cli/c_test.go 'package main' '' 'import "testing"' '' 'func TestGamma(t *testing.T) {' '	alpha()' '}' '' \
  'func draw() {' '	alpha()' '}' '' 'func TestDelta(t *testing.T) {' '}' '' \
  'func TestEpsilon(t *testing.T) {' '	draw()' '}' '' 'func TestZeta(t *testing.T) {' '	x.paint()' '}'
text cli/b.go 'package main' '' 'func beta() {}'
text cli/b_test.go 'package main' '' 'import "testing"' '' \
  'func TestBeta(t *testing.T) {' '	beta()' '}' '' 'func TestBetaToo(t *testing.T) {' '	beta()' '}' '' \
  'func TestBetaThree(t *testing.T) {' '	beta()' '}' '' \
  'func TestBetaFour(t *testing.T) {' '	beta()' '}' '' 'func TestBetaFive(t *testing.T) {' '	beta()' '}' '' \
  'func TestBetaSix(t *testing.T) {' '	beta()' '}'
text test-budgets.txt '# seconds' 'default 100' 'test-slow.sh 0'
git init -q -b main && git add -A && git -c user.name=t -c user.email=t@t commit -qm base || exit 1

# shellcheck source=run-tests.sh
. "$R/run-tests.sh" || exit 1

field() { choose "$1" | cut -d'|' -f"$2"; }  # <file> <2 suites|3 go|4 whole suite reason>

assert_eq "test-leaf.sh" "$(field $D/test-leaf.sh 2)" "a changed suite runs itself"
assert_eq "test-leaf.sh test-top.sh" "$(field $D/leaf.sh 2)" "a script: the suite naming it and its caller's suite, no comment mention"
assert_eq "TestAlpha" "$(field $D/leaf.sh 3)" "a script named in a Go file: only that file's own test file"
assert_has "test-stubbed.sh" "$(field $D/lib.sh 2)" "a library without a suite: also through a fixture that runs its user"
assert_lacks "test-flow.sh" "$(field $D/leaf.sh 2)" "a script with its own suite: not the suites that run its user"
assert_has "test-stubbed.sh" "$(field $D/deep.sh 2)" "a suite sourcing a fixture script that names it"
assert_eq "" "$(field $D/deep.sh 4)" "a suite reached through a fixture does not count towards the 8"
assert_has "test-one.sh" "$(field $D/lib.sh 2)" "a library without a suite: its caller's suite"
assert_has "test-flow.sh" "$(field $D/lib.sh 2)" "a library without a suite: also the suites that run its user"
assert_has "used by 4" "$(field $D/hub.sh 4)" "a script 4 others use needs the whole suite"
assert_has "no test" "$(field $D/lonely.sh 4)" "a script no test names needs the whole suite"
assert_has "runner" "$(field run-tests.sh 4)" "the runner needs the whole suite"
assert_has "no rule" "$(field elsewhere/x.bin 4)" "a file no rule covers needs the whole suite"
assert_eq "test-shapes.sh" "$(field $D/fixtures/shapes/round/data.txt 2)" "a fixture: the suite naming its folder"
assert_eq "||" "$(choose docs/notes.md | cut -d'|' -f2-4)" "a doc no suite reads: no test"
assert_eq "||" "$(choose agents/role.md | cut -d'|' -f2-4)" "a text file no suite reads: no test"
assert_eq "TestAlpha TestEpsilon TestGamma TestZeta" "$(field cli/a.go 3 | tr ' ' '\n' | sort | paste -sd ' ' -)" \
  "a Go file: its test file and the tests calling what it declares, also through a helper or a method"
assert_eq "test-reader.sh" "$(field cli/a.go 2)" "a Go file a script reads: that script's suite too"
assert_eq "ALL" "$(field cli/b.go 3)" "a Go area with most tests: all Go tests"
assert_eq "TestAlpha" "$(field cli/a_test.go 3)" "a Go test file: its own tests"
assert_eq "ALL" "$(field cli/go.mod 3)" "go.mod: all Go tests"
assert_eq "ALL" "$(field cli/gone.go 3)" "a deleted Go file: all Go tests"

# ---- whole runs ----
run() { OUT="$(bash "$R/run-tests.sh" "$@" 2>&1)"; RC=$?; }

run leaf slow
assert_eq 0 "$RC" "named suites pass: exit 0, also over budget"
assert_has "PASS  test-leaf.sh  " "$OUT" "a short name runs its suite"
assert_lacks "test-top.sh" "$OUT" "only the named suites run"
assert_has "WARN  test-slow.sh took " "$OUT" "over budget: warning"
assert_has "its budget is 0 s (test-budgets.txt)" "$OUT" "the warning names the budget"
assert_has "slowest: test-slow.sh " "$OUT" "the slowest suites are named"

run nothing-like-this
assert_eq 2 "$RC" "unknown name: exit 2"
assert_has "test-leaf.sh" "$OUT" "unknown name: the known names are listed"
run test-leaf.sh:part
assert_eq 2 "$RC" "a part of a suite that has none: exit 2"

echo 'exit 7' >>$D/leaf.sh
run --changed --list
assert_eq 0 "$RC" "--list: exit 0"
assert_has "$D/leaf.sh -> test-leaf.sh test-top.sh" "$OUT" "--list names the chosen tests"
assert_lacks "PASS" "$OUT" "--list runs nothing"
run --changed
assert_eq 1 "$RC" "a failing chosen suite: non-zero exit"
assert_has "FAIL  test-top.sh  " "$OUT" "--changed runs the chosen suites"
assert_has "cli (go test, 1 tests)  " "$OUT" "a focused Go run is labelled by its number of tests"

git checkout -q $D/leaf.sh
put $D/new.sh 'echo untracked'
echo ':' >>$D/hub.sh
run --changed
assert_eq 3 "$RC" "whole suite needed: exit 3"
assert_has "whole suite needed: $D/hub.sh: " "$OUT" "the file that needs it is named"
assert_has "whole suite needed: $D/new.sh: " "$OUT" "an untracked file counts"
assert_lacks "PASS" "$OUT" "whole suite needed: nothing runs"

git checkout -q $D/hub.sh && rm $D/new.sh
run --changed
assert_eq 0 "$RC" "nothing changed: exit 0"
assert_has "no changed file needs a test" "$OUT" "nothing changed: said so"

echo
echo "test-run-tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
