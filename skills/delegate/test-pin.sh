#!/bin/bash
#
# test-pin.sh — tests for pin.sh (no network, no claude).
# Design: docs/delegation/long-running.md.
#
# Each case runs a copy of pin.sh inside a throwaway git repo with a minimal skills/delegate
# (a script, an executable, a symlink), removed on exit. Checks: the pin holds the HEAD commit's
# files with symlink and exec bit and a COMMIT file; a later commit does not change an existing pin;
# a new task gets the new commit; an uncommitted edit is not pinned; a missing task dir and a
# script outside a git checkout fail loud.
# Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1

# Fixtures must never touch the host repo or pick up the lead's push-fence git config.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

PIN_SRC="$PWD/pin.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

TMP_ROOT="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$TMP_ROOT"' EXIT

REPO="$TMP_ROOT/repo"
D="$REPO/skills/delegate"
mkdir -p "$D/git-hooks" "$TMP_ROOT/tasks/T1" "$TMP_ROOT/tasks/T2"
cp "$PIN_SRC" "$D/pin.sh"
printf 'echo one\n' > "$D/script.sh"
printf '#!/bin/bash\necho hook\n' > "$D/git-hooks/run-repo-hook"
chmod +x "$D/git-hooks/run-repo-hook"
ln -s run-repo-hook "$D/git-hooks/pre-commit"
printf 'outside\n' > "$REPO/other.txt"
git -C "$REPO" init -q
git -C "$REPO" config user.email t@t
git -C "$REPO" config user.name t
git -C "$REPO" add -A
git -C "$REPO" commit -q -m A
SHA_A="$(git -C "$REPO" rev-parse HEAD)"

H1="$(bash "$D/pin.sh" "$TMP_ROOT/tasks/T1")"
assert_eq "$TMP_ROOT/tasks/T1/harness" "$H1" "pin prints the absolute harness path"
assert_eq "echo one" "$(cat "$H1/script.sh")" "pin holds the committed script"
assert_eq "$SHA_A" "$(cat "$H1/COMMIT")" "COMMIT is the full HEAD sha"
[ -L "$H1/git-hooks/pre-commit" ] && ok "symlink kept" || bad "symlink kept"
assert_eq "run-repo-hook" "$(readlink "$H1/git-hooks/pre-commit")" "symlink target kept"
[ -x "$H1/git-hooks/run-repo-hook" ] && ok "exec bit kept" || bad "exec bit kept"
[ ! -e "$H1/other.txt" ] && ok "only skills/delegate is exported" || bad "only skills/delegate is exported"
assert_eq "harness" "$(ls "$TMP_ROOT/tasks/T1" | tr '\n' ' ' | sed 's/ $//')" "no temp dir left in the task dir"

printf 'echo two\n' > "$D/script.sh"
git -C "$REPO" commit -q -am B
SHA_B="$(git -C "$REPO" rev-parse HEAD)"

H1b="$(bash "$D/pin.sh" "$TMP_ROOT/tasks/T1")"
assert_eq "$H1" "$H1b" "re-pin T1 prints the same path"
assert_eq "$SHA_A" "$(cat "$H1/COMMIT")" "T1 stays on commit A after a new commit"
assert_eq "echo one" "$(cat "$H1/script.sh")" "T1 script unchanged after a new commit"

H2="$(bash "$D/pin.sh" "$TMP_ROOT/tasks/T2")"
assert_eq "$SHA_B" "$(cat "$H2/COMMIT")" "T2 pins commit B"
assert_eq "echo two" "$(cat "$H2/script.sh")" "T2 holds the commit B script"

mkdir -p "$TMP_ROOT/tasks/T3"
printf 'echo dirty\n' > "$D/script.sh"
H3="$(bash "$D/pin.sh" "$TMP_ROOT/tasks/T3")"
assert_eq "echo two" "$(cat "$H3/script.sh")" "an uncommitted edit is not pinned"

bash "$D/pin.sh" "$TMP_ROOT/tasks/missing" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 1 "$rc" "missing task dir -> exit 1"
[ -s "$TMP_ROOT/err" ] && ok "missing task dir -> message on stderr" || bad "missing task dir -> message on stderr"

mkdir -p "$TMP_ROOT/nogit" "$TMP_ROOT/tasks/T4"
cp "$PIN_SRC" "$TMP_ROOT/nogit/pin.sh"
GIT_CEILING_DIRECTORIES="$TMP_ROOT" bash "$TMP_ROOT/nogit/pin.sh" "$TMP_ROOT/tasks/T4" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 1 "$rc" "script outside a git checkout -> exit 1"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
