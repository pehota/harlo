#!/bin/bash
#
# test-config.sh — tests for config.sh, the only writer of harlo's config file
# (${HARLO_CONFIG:-~/.harlo/config.json}): get and set of a tracker mapping.
# Every case uses a scratch HARLO_CONFIG under a temp dir, never the real file.

set -u
cd "$(dirname "$0")" || exit 1
CONFIG_SH="$PWD/config.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() { if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi; }

export HARLO_CONFIG="$TMP/sub/dir/config.json"
cfg() { bash "$CONFIG_SH" "$@"; }

# ---- get on a missing file ------------------------------------------------------------
out="$(cfg get jira:CFC)"; rc=$?
assert_eq 1 "$rc" "get, no file: exit 1"
assert_eq "" "$out" "get, no file: nothing on stdout"

# ---- set creates the file and its dir --------------------------------------------------
cfg set jira:CFC "In Progress" "Done"; rc=$?
assert_eq 0 "$rc" "set, no file: exit 0"
if [ -f "$HARLO_CONFIG" ]; then ok "set creates the file and its dir"; else bad "set did not create $HARLO_CONFIG"; fi
assert_eq '{"start":"In Progress","done":"Done"}' "$(cfg get jira:CFC)" "get after set prints the mapping (compact)"
cfg get jira:CFC >/dev/null; assert_eq 0 "$?" "get, entry present: exit 0"
assert_eq "" "$(find "$(dirname "$HARLO_CONFIG")" -name '*.tmp*' -o -name 'config.json.*')" "no temp file left"

# ---- get of another key ----------------------------------------------------------------
out="$(cfg get jira:RAT)"; rc=$?
assert_eq 1 "$rc" "get, no entry: exit 1"
assert_eq "" "$out" "get, no entry: nothing on stdout"

# ---- set keeps every other key, overwrites its own entry ---------------------------------
printf '{"other":{"a":1},"trackers":{"jira:CFC":{"start":"In Progress","done":"Done"}}}\n' > "$HARLO_CONFIG"
cfg set jira:RAT "In Progress" "Acceptance"
assert_eq '{"a":1}' "$(jq -c .other "$HARLO_CONFIG")" "set keeps a non-tracker key"
assert_eq '{"start":"In Progress","done":"Done"}' "$(cfg get jira:CFC)" "set keeps another tracker entry"
assert_eq '{"start":"In Progress","done":"Acceptance"}' "$(cfg get jira:RAT)" "set adds the new entry"
cfg set jira:CFC "Doing" "Closed"
assert_eq '{"start":"Doing","done":"Closed"}' "$(cfg get jira:CFC)" "set overwrites its own entry"
assert_eq 2 "$(jq '.trackers | length' "$HARLO_CONFIG")" "overwrite adds no entry"

# ---- statuses with special characters stay verbatim -------------------------------------
cfg set jira:QA 'Ready "for" QA\x' 'Done & dusted'
assert_eq 'Ready "for" QA\x' "$(cfg get jira:QA | jq -r .start)" "quotes and backslash kept verbatim"

# ---- validation: bad key, empty or multi-line status, bad usage -> exit 2, file unchanged ----
before="$(cat "$HARLO_CONFIG")"
reject() {
  local why="$1"; shift
  local err rc
  err="$(cfg "$@" 2>&1 >/dev/null)"; rc=$?
  assert_eq 2 "$rc" "$why: exit 2"
  if [ -n "$err" ]; then ok "$why: says why on stderr"; else bad "$why: no stderr message"; fi
  if [ "$(cat "$HARLO_CONFIG")" = "$before" ]; then ok "$why: file unchanged"; else bad "$why: file changed"; fi
}
reject "github key (v1 is Jira only)" set github:org/repo "In Progress" "Done"
reject "lowercase project" set jira:cfc "In Progress" "Done"
reject "no tracker prefix" set CFC "In Progress" "Done"
reject "empty start" set jira:CFC "" "Done"
reject "empty done" set jira:CFC "In Progress" ""
reject "newline in a status" set jira:CFC "In
Progress" "Done"
reject "missing done arg" set jira:CFC "In Progress"
reject "extra arg" set jira:CFC "In Progress" "Done" more
reject "unknown command" del jira:CFC
reject "no command"
reject "get without key" get
reject "get with a bad key" get jira:cfc

# ---- a corrupt file: set refuses and changes nothing; get fails ----------------------------
printf '{not json' > "$HARLO_CONFIG"
err="$(cfg set jira:CFC "In Progress" "Done" 2>&1 >/dev/null)"; rc=$?
assert_eq 2 "$rc" "corrupt file: set exit 2"
case "$err" in *"$HARLO_CONFIG"*) ok "corrupt file: stderr names the file" ;; *) bad "corrupt file: stderr does not name the file: $err" ;; esac
assert_eq '{not json' "$(cat "$HARLO_CONFIG")" "corrupt file: unchanged by set"
out="$(cfg get jira:CFC 2>/dev/null)"; rc=$?
assert_eq 2 "$rc" "corrupt file: get exit 2"
assert_eq "" "$out" "corrupt file: get prints nothing on stdout"
printf '[1,2]\n' > "$HARLO_CONFIG"
cfg set jira:CFC "In Progress" "Done" 2>/dev/null; rc=$?
assert_eq 2 "$rc" "a non-object file: set exit 2"
assert_eq '[1,2]' "$(cat "$HARLO_CONFIG")" "a non-object file: unchanged"

# ---- default path is ~/.harlo/config.json ------------------------------------------------
HOME="$TMP/home" HARLO_CONFIG='' bash "$CONFIG_SH" set jira:CFC "In Progress" "Done"
if [ -f "$TMP/home/.harlo/config.json" ]; then ok "unset HARLO_CONFIG -> \$HOME/.harlo/config.json"; else bad "default path not used"; fi

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
