#!/bin/bash
#
# test-split.sh — tests for split.sh (the checks of a split plan). One fixture plan per rule under
# fixtures/split/; the placeholder @REPO@ (and @REPO2@) becomes a temp directory, since repo must exist.

set -u
cd "$(dirname "$0")" || exit 1
SPLIT="$PWD/split.sh"
FIX="$PWD/fixtures/split"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/repo" "$TMP/repo2" "$TMP/d"
export DELEGATIONS_DIR="$TMP/d"

# Start from a DELEGATIONS_DIR that holds only the given id's folder, with the files of an earlier run in it.
reset_dir() {
  rm -rf "${DELEGATIONS_DIR:?}"/* "${DELEGATIONS_DIR:?}"/.[!.]*
  mkdir -p "$DELEGATIONS_DIR/0101-given"
  echo old > "$DELEGATIONS_DIR/0101-given/task.md"
  echo old > "$DELEGATIONS_DIR/0101-given/split.json"
}

# Run split.sh on a fixture; sets OUT, ERR and RC. Args: <fixture name>
run_fixture() {
  sed -e "s|@REPO2@|$TMP/repo2|g" -e "s|@REPO@|$TMP/repo|g" "$FIX/$1.json" > "$TMP/plan.json"
  OUT="$(SPLIT_MMDD=1221 bash "$SPLIT" "$TMP/plan.json" 0101-given 2>"$TMP/err")"
  RC=$?
  ERR="$(cat "$TMP/err")"
}

# A fixture that fails: exit 1, every expected error line present, nothing written. Args: <fixture> <expected line>...
expect_errors() {
  local name="$1" line before after lines
  shift
  reset_dir
  before="$(find "$DELEGATIONS_DIR" -type f | sort | xargs cat | cksum; find "$DELEGATIONS_DIR" | sort)"
  run_fixture "$name"
  after="$(find "$DELEGATIONS_DIR" -type f | sort | xargs cat | cksum; find "$DELEGATIONS_DIR" | sort)"
  assert_eq 1 "$RC" "$name: exit code"
  for line in "$@"; do
    printf '%s\n' "$OUT" | grep -qxF "error: $line" && ok "$name: lists '$line'" || bad "$name: missing 'error: $line' in: $OUT"
  done
  lines="$(printf '%s\n' "$OUT" | grep -c .)"
  assert_eq "$#" "$lines" "$name: number of lines"
  assert_eq "$before" "$after" "$name: DELEGATIONS_DIR unchanged"
}

expect_errors bad-json "$TMP/plan.json is not valid JSON"
expect_errors not-object "the plan must be a JSON object"
expect_errors missing-field "unit 1 (a): title must be a non-empty string"
expect_errors wrong-type \
  "unit 1 (a): depends_on must be an array of keys" \
  "unit 2 (b): files must be an array of paths" \
  "unit 2 (b): inputs must be an array of {from, artifact} with artifact report or branch" \
  "unit b: input from a is not an ancestor (not reachable through depends_on)"
expect_errors one-unit "units must have at least 2 entries (a plan of one unit is no split)"
expect_errors bad-key "unit 1 (Bad_Key): key must match [a-z0-9-]+"
expect_errors duplicate-key "duplicate key a"
expect_errors bad-type "unit 1 (a): type must be research or build"
expect_errors empty-title-words "unit 1 (a): title must be a non-empty string" "unit 2 (b): words must be a non-empty string"
expect_errors no-repo "unit 1 (a): a build unit needs a repo (on the unit or the plan)"
expect_errors repo-not-dir "repo $TMP/repo/missing is not an existing directory"
expect_errors unknown-depends "unit a: depends_on names unknown key ghost"
expect_errors self-depends "unit a: depends_on names itself"
expect_errors unknown-input "unit a: inputs.from names unknown key ghost"
expect_errors cycle "depends_on has a cycle"
expect_errors input-not-ancestor "unit b: input from a is not an ancestor (not reachable through depends_on)"
expect_errors artifact-mismatch "unit b: input from a must be artifact report, it is branch"
expect_errors research-files "unit 1 (a): a research unit must have empty files"
# one plan with a bad field, an unknown id, a cycle and a bad input: all listed
expect_errors multi-error \
  "unit 2 (b): title must be a non-empty string" \
  "unit b: depends_on names unknown key ghost" \
  "depends_on has a cycle" \
  "unit d: input from c is not an ancestor (not reachable through depends_on)"

# edge lines of the last run
edges_of() { printf '%s\n' "$OUT" | grep '^edge: '; }

run_ok() { reset_dir; run_fixture "$1"; }

# a valid plan: the folders, every header line, Goal and Inputs, the ids map, the stdout lines
run_ok valid
assert_eq 0 "$RC" "valid: exit code"
assert_eq "" "$ERR" "valid: no stderr"
D="$DELEGATIONS_DIR"
assert_eq "0101-given
1221-client-refresh
1221-rotate-tokens
1221-rotation-practice" "$(ls "$D")" "valid: one folder per unit"
assert_eq "auth-api 0101-given after -
client 1221-client-refresh after 0101-given
rotation 1221-rotation-practice after -
rotate 1221-rotate-tokens after 1221-client-refresh,1221-rotation-practice" "$OUT" "valid: one line per unit in topological order, no edges"
assert_eq "0101-given 1221-client-refresh 1221-rotate-tokens 1221-rotation-practice" \
  "$(cd "$D" && ls -d */artifacts | sed 's|/artifacts$||' | tr '\n' ' ' | sed 's/ $//')" "valid: every unit has an artifacts/ folder"
assert_eq "$(cd "$D" && ls -d */artifacts | sed 's|/artifacts$||')" "$(cd "$D" && ls -d */tmp | sed 's|/tmp$||')" "valid: every unit has a tmp/ folder"
assert_eq "$(cd "$D" && ls -d */artifacts | sed 's|/artifacts$||')" "$(cd "$D" && ls */cleanup.list | sed 's|/cleanup.list$||')" "valid: every unit has a cleanup.list"
assert_eq "4 status" "$(cat "$D"/*/timeline.log | grep -c .) $(cut -f2 "$D"/*/timeline.log | sort -u)" "valid: every unit's first status is in its timeline.log"
T="$D/0101-given/task.md"
assert_eq "# 0101-given token refresh contract" "$(sed -n 1p "$T")" "valid: H1 of the given id (task.md replaced)"
assert_eq "" "$(sed -n 2p "$T")" "valid: blank after H1"
sed -n 3p "$T" | grep -Eq '^Status: queued \| Now: waiting for a lead slot \| Next: plan \| Blocked on: - \| Updated: [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$' \
  && ok "valid: Status line of a root" || bad "valid: Status line of a root: $(sed -n 3p "$T")"
sed -n 4p "$T" | grep -Eq '^Type: build \| Iteration: 0/8 \| Lead: \| Ping: board \| Ping-session: default \| Meeting: auto \| Created: [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}$' \
  && ok "valid: Type line" || bad "valid: Type line: $(sed -n 4p "$T")"
assert_eq "Repo: $TMP/repo | Worktree: $D/0101-given/worktree | After: -" "$(sed -n 5p "$T")" "valid: Repo line of a build root"
assert_eq "
## Goal (the user's words)
Define the refresh types.

## Inputs" "$(sed -n '6,$p' "$T")" "valid: Goal and no Inputs lines"
T="$D/1221-rotate-tokens/task.md"
assert_eq "# 1221-rotate-tokens rotate tokens" "$(sed -n 1p "$T")" "valid: H1 of a later unit"
sed -n 3p "$T" | grep -Eq '^Status: queued \| Now: waiting for 1221-client-refresh, 1221-rotation-practice \| Next: plan \| Blocked on: 1221-client-refresh, 1221-rotation-practice \| Updated: ' \
  && ok "valid: Status line of a fan-in" || bad "valid: Status line of a fan-in: $(sed -n 3p "$T")"
assert_eq "Repo: $TMP/repo | Worktree: $D/1221-rotate-tokens/worktree | After: 1221-client-refresh, 1221-rotation-practice" "$(sed -n 5p "$T")" "valid: After lists both predecessors"
assert_eq "## Inputs
- 1221-rotation-practice: $D/1221-rotation-practice/artifacts/report.md
- 0101-given: build/0101-given" "$(sed -n '/^## Inputs/,$p' "$T")" "valid: report and branch inputs"
T="$D/1221-rotation-practice/task.md"
assert_eq "Repo: $TMP/repo | Worktree: - | After: -" "$(sed -n 5p "$T")" "valid: Repo line of a research unit"
sed -n 4p "$T" | grep -q '^Type: research | Iteration: 0/8 | Lead: ' && ok "valid: research Type line" || bad "valid: research Type line"
assert_eq "0101-given 1221-client-refresh 1221-rotate-tokens 1221-rotation-practice" \
  "$(jq -r '.ids | [.["auth-api"], .client, .rotate, .rotation] | join(" ")' "$D/0101-given/split.json")" "valid: split.json ids map"
assert_eq "4" "$(jq '.units | length' "$D/0101-given/split.json")" "valid: split.json keeps the plan"
[ -z "$(find "$D" -name '.tmp.*')" ] && ok "valid: no temp files left" || bad "valid: temp files left"

# the ping env and the default date
reset_dir
HARLO_PING=x HARLO_PING_SESSION=y bash "$SPLIT" "$TMP/plan.json" 0101-given >/dev/null 2>&1
sed -n 4p "$D/0101-given/task.md" | grep -q 'Ping: x | Ping-session: y |' && ok "ping env is written" || bad "ping env is not written"
[ -d "$D/$(date +%m%d)-client-refresh" ] && ok "default MMDD is today" || bad "default MMDD is not today"

# overlap edge: b waits for a (added to After and to the output); same titles get -2, -3
run_ok overlap
assert_eq 0 "$RC" "overlap: exit code"
assert_eq "edge: a -> b (shared: src/y.ts)" "$(edges_of)" "overlap: one edge, research and disjoint units left alone"
assert_eq "a 0101-given after -
b 1221-t after 0101-given
c 1221-t-2 after -
r 1221-t-3 after -
edge: a -> b (shared: src/y.ts)" "$OUT" "overlap: same title gets -2, -3, the edge line is last"
assert_eq "Repo: $TMP/repo | Worktree: $D/1221-t/worktree | After: 0101-given" "$(sed -n 5p "$D/1221-t/task.md")" "overlap: After holds the added edge"
assert_eq "1221-t-3" "$(jq -r .ids.r "$D/0101-given/split.json")" "overlap: ids map holds the -3"

# a folder that holds the base id makes -2
reset_dir
mkdir "$D/1221-client-refresh"
run_fixture valid
assert_eq 0 "$RC" "taken base: exit code"
[ -f "$D/1221-client-refresh-2/task.md" ] && ok "taken base: -2 written" || bad "taken base: no -2 folder"
assert_eq "" "$(ls "$D/1221-client-refresh")" "taken base: the taken folder is untouched"

# an id that is too long (a date prefix of 10 digits) fails, nothing written
reset_dir
cat > "$TMP/plan.json" <<EOF
{"repo":"$TMP/repo","units":[
{"key":"a","type":"research","title":"t","words":"w","depends_on":[],"files":[],"inputs":[]},
{"key":"b","type":"research","title":"alpha beta gamma delta epsilon zeta","words":"w","depends_on":["a"],"files":[],"inputs":[]}]}
EOF
before="$(find "$D" | sort)"
OUT="$(SPLIT_MMDD=1221999999 bash "$SPLIT" "$TMP/plan.json" 0101-given 2>&1)"; RC=$?
assert_eq 1 "$RC" "long id: exit code"
assert_eq "error: unit b: no id fits (intake-<id> is over 32 characters)" "$OUT" "long id: one error line"
assert_eq "$before" "$(find "$D" | sort)" "long id: nothing written"
assert_eq "old" "$(cat "$D/0101-given/task.md")" "long id: given task.md untouched"

# a, b, c share f.ts and c depends on b: a -> b is added, then a reaches c through b, so no a -> c
run_ok overlap-recompute
assert_eq 0 "$RC" "overlap-recompute: exit code"
assert_eq "edge: a -> b (shared: f.ts)" "$(edges_of)" "overlap-recompute: no edge for a pair connected by an added edge"

run_ok overlap-other-repo
assert_eq 0 "$RC" "overlap-other-repo: exit code"
assert_eq "" "$(edges_of)" "overlap-other-repo: units of different repos get no edge"

run_ok overlap-has-path
assert_eq 0 "$RC" "overlap-has-path: exit code"
assert_eq "" "$(edges_of)" "overlap-has-path: a path between the units means no edge"

# usage and IO errors: exit 2, message on stderr, nothing on stdout
sed "s|@REPO@|$TMP/repo|g" "$FIX/valid.json" > "$TMP/plan.json"
bash "$SPLIT" >"$TMP/out" 2>"$TMP/err"; assert_eq 2 "$?" "no args: exit code"
[ -s "$TMP/err" ] && ok "no args: message on stderr" || bad "no args: no message on stderr"
bash "$SPLIT" "$TMP/missing.json" 0101-given >"$TMP/out" 2>"$TMP/err"; assert_eq 2 "$?" "missing plan file: exit code"
[ -s "$TMP/err" ] && ok "missing plan file: message on stderr" || bad "missing plan file: no message on stderr"
env -u DELEGATIONS_DIR bash "$SPLIT" "$TMP/plan.json" 0101-given >"$TMP/out" 2>"$TMP/err"; assert_eq 2 "$?" "DELEGATIONS_DIR unset: exit code"
DELEGATIONS_DIR="$TMP/nodir" bash "$SPLIT" "$TMP/plan.json" 0101-given >"$TMP/out" 2>"$TMP/err"; assert_eq 2 "$?" "DELEGATIONS_DIR not a directory: exit code"
assert_eq "" "$(cat "$TMP/out")" "usage errors: nothing on stdout"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
