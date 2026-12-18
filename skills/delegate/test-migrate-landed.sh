#!/bin/bash
#
# test-migrate-landed.sh — tests for migrate-landed.sh on a fixture dir (mktemp, removed on exit).

set -u
cd "$(dirname "$0")" || exit 1
MIGRATE="$PWD/migrate-landed.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
D="$TMP/d"
mkdir -p "$TMP/wt-present"

# Writes a task.md. Args: <id> <type> <phase> <Now> <worktree path>
task() {
  mkdir -p "$D/$1"
  cat > "$D/$1/task.md" <<TASKMD
# t
Status: $3 | Now: $4 | Next: land | Blocked on: - | Updated: 2026-01-01 00:00
Type: $2 | Iteration: 0/8 | Lead: t-$1
Repo: $TMP/repo | Worktree: $5
Status: done line two stays
TASKMD
}

task b-gone     build    done   "built, checks green"          "$TMP/wt-gone"
task b-present  build    done   "built, checks green"          "$TMP/wt-present"
task r-done     research done   "report written"               "$TMP/wt-gone"
task b-stopped  build    done   "stopped by the user"          "$TMP/wt-gone"
task b-never    build    done   "declined, never launched"     "$TMP/wt-gone"
task b-review   build    review "reviewing"                    "$TMP/wt-gone"

sums() { (cd "$D" && cksum */task.md); }

# ---- dry run (default) ----------------------------------------------------------
before="$(sums)"
OUT="$(bash "$MIGRATE" "$D")"
assert_eq "$before" "$(sums)" "dry run writes nothing"
case "$OUT" in *"would land: b-gone (worktree $TMP/wt-gone gone)"*) ok "dry run lists the gone-worktree build" ;; *) bad "dry run lists b-gone: $OUT" ;; esac
assert_eq 1 "$(printf '%s\n' "$OUT" | grep -c '^would land:')" "dry run lists only one task"
case "$OUT" in *"migrate-landed: 1 to change, 5 left, dry run: nothing written"*) ok "dry run summary" ;; *) bad "dry run summary: $OUT" ;; esac

# ---- the write goes through task-field.sh: a held lock stops it, nothing is changed -------
mkdir "$D/b-gone/task.md.lock"; echo "$$" > "$D/b-gone/task.md.lock/pid"   # held by a live pid
before="$(sums)"
TASK_FIELD_WAIT_SEC=1 bash "$MIGRATE" --apply "$D" >/dev/null 2>&1; rc=$?
assert_eq 1 "$rc" "apply with a held task.md lock exits 1"
assert_eq "$before" "$(sums)" "apply with a held task.md lock writes nothing"
rm -f "$D/b-gone/task.md.lock/pid"; rmdir "$D/b-gone/task.md.lock"

# ---- --apply --------------------------------------------------------------------
others_before="$(cd "$D" && cksum b-present/task.md r-done/task.md b-stopped/task.md b-never/task.md b-review/task.md)"
OUT="$(bash "$MIGRATE" --apply "$D")"
assert_eq "" "$(ls -A "$D/b-gone" | grep -E 'task\.md\.(tmp|lock)')" "apply leaves no tmp or lock file"
case "$OUT" in *"landed: b-gone (worktree $TMP/wt-gone gone)"*) ok "apply reports the change" ;; *) bad "apply reports: $OUT" ;; esac
case "$OUT" in *"migrate-landed: 1 changed, 5 left"*) ok "apply summary" ;; *) bad "apply summary: $OUT" ;; esac
assert_eq "landed | Now: built, checks green | Next: land | Blocked on: - | Updated: 2026-01-01 00:00" \
  "$(sed -n 2p "$D/b-gone/task.md" | sed 's/^Status: //')" "apply sets landed, keeps the rest of the line"
assert_eq "Status: done line two stays" "$(sed -n 5p "$D/b-gone/task.md")" "apply leaves later Status lines"
assert_eq "$others_before" "$(cd "$D" && cksum b-present/task.md r-done/task.md b-stopped/task.md b-never/task.md b-review/task.md)" \
  "apply leaves the other five byte-identical"

OUT="$(bash "$MIGRATE" --apply "$D")"
case "$OUT" in *"0 changed, 6 left"*) ok "second apply is a no-op" ;; *) bad "second apply: $OUT" ;; esac

[ "$FAIL" -eq 0 ]
