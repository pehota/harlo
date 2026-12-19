#!/bin/bash
# Tests for .githooks/pre-commit: throwaway repos with the hook copied in and a STUB run-tests.sh
# (never the real suite). The stub fails when fail.flag is in the tree it runs on, records
# data.txt of that tree and touches $STUB_MARKER.

HOOK="$(cd "$(dirname "$0")" && pwd)/pre-commit"
FAIL=0
# Isolate from the caller's git env (a lead's push fence sets core.hooksPath through GIT_CONFIG_*) and user config.
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export STUB_MARKER="$TMP/marker"

ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; FAIL=1; }

# new_repo <name>: repo on main with one commit (hook not active yet), hook active afterwards.
new_repo() {
  local r="$TMP/$1"
  mkdir -p "$r/hooks"
  git init -q -b main "$r"
  cp "$HOOK" "$r/hooks/pre-commit"
  chmod +x "$r/hooks/pre-commit"
  cat > "$r/run-tests.sh" <<'STUB'
#!/bin/bash
cat data.txt > "$STUB_MARKER"
echo "STUB-SUITE-OUTPUT"
# the suite must not see the git commit identity env that `git commit` exports to the hook
[ -z "${GIT_AUTHOR_NAME}${GIT_AUTHOR_EMAIL}${GIT_AUTHOR_DATE}${GIT_COMMITTER_NAME}${GIT_COMMITTER_EMAIL}${GIT_COMMITTER_DATE}" ] || exit 1
[ ! -f fail.flag ]
STUB
  echo base > "$r/data.txt"
  git -C "$r" config user.name t
  git -C "$r" config user.email t@t
  git -C "$r" add -A
  git -C "$r" commit -q -m init
  git -C "$r" config core.hooksPath "$r/hooks"
  rm -f "$STUB_MARKER"
  echo "$r"
}

# failing tree on main is refused, suite output shown
r=$(new_repo fail)
echo x > "$r/fail.flag"; echo v2 > "$r/data.txt"
git -C "$r" add -A
out=$(git -C "$r" commit -m c 2>&1); rc=$?
[ "$rc" -ne 0 ] && ok "failing tree refused" || bad "failing tree refused"
echo "$out" | grep -q STUB-SUITE-OUTPUT && ok "suite output shown" || bad "suite output shown"
echo "$out" | grep -q -- '--no-verify' && ok "bypass named" || bad "bypass named"
[ "$(git -C "$r" rev-list --count HEAD)" = 1 ] && ok "no commit made" || bad "no commit made"
# index and working tree unchanged after refusal
[ "$(git -C "$r" status --porcelain)" = "$(printf 'M  data.txt\nA  fail.flag')" ] && ok "index/worktree unchanged" || bad "index/worktree unchanged"
[ -z "$(git -C "$r" worktree list | sed 1d)" ] && ok "temp worktree removed" || bad "temp worktree removed"

# passing tree accepted
r=$(new_repo pass)
echo v2 > "$r/data.txt"; git -C "$r" add -A
git -C "$r" commit -q -m c >/dev/null 2>&1 && ok "passing tree accepted" || bad "passing tree accepted"
[ -f "$STUB_MARKER" ] && ok "suite ran" || bad "suite ran"

# git's commit identity env does not leak into the suite
r=$(new_repo identity)
echo v2 > "$r/data.txt"; git -C "$r" add -A
GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@a GIT_COMMITTER_NAME=c GIT_COMMITTER_EMAIL=c@c \
  git -C "$r" commit -q -m c >/dev/null 2>&1 && ok "commit with identity env accepted" || bad "commit with identity env accepted"

# Markdown only: accepted, stub not run, skip line printed
r=$(new_repo md)
echo "# a" > "$r/a.md"; echo x > "$r/fail.flag.md"; git -C "$r" add -A
out=$(git -C "$r" commit -m c 2>&1); rc=$?
[ "$rc" -eq 0 ] && ok "markdown-only accepted" || bad "markdown-only accepted"
[ ! -f "$STUB_MARKER" ] && ok "markdown-only: suite not run" || bad "markdown-only: suite not run"
echo "$out" | grep -qi 'markdown' && ok "skip line printed" || bad "skip line printed"

# a deleted non-markdown file counts as non-markdown
r=$(new_repo del)
git -C "$r" rm -q data.txt
git -C "$r" commit -q -m c >/dev/null 2>&1
[ -f "$STUB_MARKER" ] && ok "deletion of non-md file gated" || bad "deletion of non-md file gated"

# non-main branch not gated
r=$(new_repo branch)
git -C "$r" checkout -q -b feature
echo x > "$r/fail.flag"; git -C "$r" add -A
git -C "$r" commit -q -m c >/dev/null 2>&1 && ok "non-main commit accepted" || bad "non-main commit accepted"
[ ! -f "$STUB_MARKER" ] && ok "non-main: suite not run" || bad "non-main: suite not run"

# the stub sees the staged content, not unstaged edits
r=$(new_repo staged)
echo staged > "$r/data.txt"; git -C "$r" add data.txt
echo unstaged > "$r/data.txt"
git -C "$r" commit -q -m c >/dev/null 2>&1
[ "$(cat "$STUB_MARKER" 2>/dev/null)" = staged ] && ok "suite sees staged content" || bad "suite sees staged content"
[ "$(cat "$r/data.txt")" = unstaged ] && ok "unstaged edit kept" || bad "unstaged edit kept"

# rebase on main (what land.sh does) does not run the suite. A canary: this tests git's own behaviour (a rebase
# runs no pre-commit hook), which land.sh relies on, so a git upgrade that changes it fails here.
r=$(new_repo rebase)
git -C "$r" checkout -q -b feature
echo f > "$r/f.txt"; git -C "$r" add -A; git -C "$r" commit -q --no-verify -m f
git -C "$r" checkout -q main
echo m > "$r/m.txt"; git -C "$r" add -A; git -C "$r" commit -q --no-verify -m m
rm -f "$STUB_MARKER"
git -C "$r" rebase feature >/dev/null 2>&1 && ok "rebase on main succeeds" || bad "rebase on main succeeds"
[ ! -f "$STUB_MARKER" ] && ok "rebase: suite not run" || bad "rebase: suite not run"

[ "$FAIL" -eq 0 ]
