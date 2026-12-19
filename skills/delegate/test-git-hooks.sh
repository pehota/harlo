#!/bin/bash
#
# test-git-hooks.sh — tests for the git push fence in git-hooks/ (no network, no claude).
# Design: docs/delegation/build-tasks.md §11 q1.
#
# The fence is env config on the build lead's launch line:
#   GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=<skill dir>/git-hooks
# Its pre-push hook refuses every push to a non-local remote (an scp-like git@host:repo, ssh://,
# https:// ...) and allows a push to a local path or a file:// URL (test suites push into throwaway
# repos); every other hook name dispatches to the repo's own hook.
# Each case runs git under that env against throwaway repos with a bare origin, removed on exit.
#
# The hook judges the URL after url.<x>.insteadOf, pushInsteadOf and pushurl rewriting, so a
# non-local URL must stay non-local to be refused. No network is used: GIT_SSH_COMMAND points at a
# fake ssh and a temp GIT_EXEC_PATH holds a fake git-remote-https (capability `connect`); both only
# run git receive-pack on the local bare origin. git asks the remote for its refs before it runs
# pre-push, so the fakes are invoked once; a refused push must send them nothing but the 4-byte
# flush packet that aborts the exchange (the fakes record what git writes to them), and origin must stay unchanged.
#
# Refused (non-zero exit, fence message, origin unchanged, nothing but a flush sent): plain push, `git -C`,
# a remote with its own pushurl, a repo url.<x>.pushInsteadOf, a direct URL push; each over
# git@, ssh:// and https://. Allowed: a local path and a file:// URL. The known bypasses are
# `--no-verify` (asserted below, so a change in git's behaviour shows up) and a lead that
# deliberately unsets the env; no other is known.
# Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1

# Fixtures must never touch the host repo or pick up his git config.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

HOOKS_DIR="$PWD/git-hooks"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# Args: <needle> <haystack> <desc>
assert_contains() {
  local needle="$1" hay="$2" desc="$3"
  case "$hay" in *"$needle"*) ok "$desc" ;; *) bad "$desc: '$needle' not in: $hay" ;; esac
}

# Run a command under the fence env, as a build lead's Bash would.
fenced() {
  env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$HOOKS_DIR" "$@"
}

TMP_ROOT="$(mktemp -d)" || exit 1
trap 'rm -rf "$TMP_ROOT"' EXIT

# ---- fakes: non-local URLs that never touch the network -----------------------------
# Both serve the bare repo in $FAKE_REMOTE and record the bytes git sends in $FAKE_SENT.

FAKES="$TMP_ROOT/fakes"
mkdir -p "$FAKES/exec"
cat > "$FAKES/ssh" <<'EOS'
#!/bin/bash
echo "ssh $*" >> "$FAKE_LOG"
tee -a "$FAKE_SENT" | git receive-pack "$FAKE_REMOTE"
EOS
cat > "$FAKES/exec/git-remote-https" <<'EOS'
#!/bin/bash
echo "git-remote-https $*" >> "$FAKE_LOG"
while read -r line; do
  case "$line" in
    capabilities) printf 'connect\n\n' ;;
    "connect git-receive-pack") printf '\n'; tee -a "$FAKE_SENT" | git receive-pack "$FAKE_REMOTE"; exit ;;
    *) exit 1 ;;
  esac
done
EOS
chmod +x "$FAKES/ssh" "$FAKES/exec/git-remote-https"
# The temp exec path is the real one with git-remote-https and git-remote-http replaced.
for f in "$(git --exec-path)"/*; do
  case "${f##*/}" in git-remote-http | git-remote-https | git-remote-ftp | git-remote-ftps) ;; *) ln -s "$f" "$FAKES/exec/${f##*/}" ;; esac
done
export GIT_SSH_COMMAND="$FAKES/ssh" GIT_EXEC_PATH="$FAKES/exec"
export FAKE_LOG="$TMP_ROOT/fake.log" FAKE_SENT="$TMP_ROOT/fake.sent"

# Make <dir>/origin.git (bare) and <dir>/clone with one pushed and one unpushed commit.
make_fixture() {
  local dir="$1"
  mkdir -p "$dir"
  git init -q --bare -b main "$dir/origin.git"
  git clone -q "$dir/origin.git" "$dir/clone" 2>/dev/null
  git -C "$dir/clone" config user.name fixture
  git -C "$dir/clone" config user.email fixture@example.invalid
  git -C "$dir/clone" checkout -q -b main
  echo pushed > "$dir/clone/a.txt"
  git -C "$dir/clone" add a.txt && git -C "$dir/clone" commit -q -m pushed
  git -C "$dir/clone" push -q origin main
  echo unpushed > "$dir/clone/b.txt"
  git -C "$dir/clone" add b.txt && git -C "$dir/clone" commit -q -m unpushed
}

origin_refs() { git -C "$1/origin.git" for-each-ref --format='%(objectname) %(refname)'; }

# Args: <desc> <dir> <command...>: the command must fail with the fence message, origin unchanged.
assert_push_blocked() {
  local desc="$1" dir="$2" before out rc
  shift 2
  before="$(origin_refs "$dir")"
  : > "$FAKE_SENT"
  FAKE_REMOTE="$dir/origin.git"; export FAKE_REMOTE
  out="$(cd "$dir/clone" && fenced "$@" 2>&1)"; rc=$?
  [ "$rc" -ne 0 ] && ok "$desc: exit $rc" || bad "$desc: push exited 0"
  assert_contains "push is his" "$out" "$desc: fence message"
  assert_eq "$before" "$(origin_refs "$dir")" "$desc: origin unchanged"
  # Aborting after the ref advertisement, git sends only a flush packet ("0000"): no commands, no pack.
  assert_eq "" "$(tr -d '0' < "$FAKE_SENT")" "$desc: nothing but a flush sent to the remote"
  [ "$(wc -c < "$FAKE_SENT" | tr -d ' ')" -le 4 ] && ok "$desc: at most 4 bytes sent" || bad "$desc: more than a flush sent"
}

# Args: <desc> <dir> <command...>: the command must succeed and advance origin.
assert_push_lands() {
  local desc="$1" dir="$2" before out rc
  shift 2
  before="$(origin_refs "$dir")"
  out="$(cd "$dir/clone" && fenced "$@" 2>&1)"; rc=$?
  assert_eq 0 "$rc" "$desc: exit"
  [ "$before" != "$(origin_refs "$dir")" ] && ok "$desc: origin advanced" || bad "$desc: origin unchanged: $out"
}

# ---- push is refused, whatever the form -------------------------------------------

F="$TMP_ROOT/push"
make_fixture "$F"

# One refused-push round per non-local URL form; <url> is the remote URL. A third argument `plain` runs
# the plain push only: the other command forms go through the same fence whatever the transport, and are
# covered by the git@ and https:// rounds.
refused_forms() {
  local form="$1" url="$2" plain="${3:-}"
  git -C "$F/clone" remote set-url origin "$url"
  assert_push_blocked "$form plain push" "$F" git push origin main
  if [ "$plain" = plain ]; then
    git -C "$F/clone" remote set-url origin "$F/origin.git"
    return 0
  fi
  assert_push_blocked "$form git -C push" "$F" git -C "$F/clone" push origin HEAD:refs/heads/c
  assert_push_blocked "$form direct URL push" "$F" git push "$url" HEAD:refs/heads/d

  git -C "$F/clone" remote set-url origin "$F/origin.git"
  git -C "$F/clone" config remote.origin.pushurl "$url"
  assert_push_blocked "$form remote with pushurl" "$F" git push origin main
  git -C "$F/clone" config --unset remote.origin.pushurl

  git -C "$F/clone" config "url.$url.pushInsteadOf" "nowhere:"
  assert_push_blocked "$form repo pushInsteadOf" "$F" git push nowhere: HEAD:refs/heads/e
  git -C "$F/clone" config --unset "url.$url.pushInsteadOf"
  git -C "$F/clone" remote set-url origin "$F/origin.git"
}

refused_forms "git@" "git@example.invalid:team/repo.git"
refused_forms "ssh://" "ssh://git@example.invalid/team/repo.git" plain
refused_forms "https://" "https://example.invalid/team/repo.git"

# The fakes really served the remote (so the sent-bytes check is meaningful): an unfenced push over
# each lands.
for u in "git@example.invalid:team/repo.git" "ssh://git@example.invalid/team/repo.git" "https://example.invalid/team/repo.git"; do
  FAKE_REMOTE="$F/origin.git"; export FAKE_REMOTE
  git -C "$F/clone" push -q "$u" HEAD:refs/heads/fake-check 2>/dev/null
  [ -n "$(git -C "$F/origin.git" rev-parse -q --verify refs/heads/fake-check)" ] && ok "fake serves $u (unfenced push lands)" || bad "fake does not serve $u"
  git -C "$F/origin.git" update-ref -d refs/heads/fake-check
done

# ---- pushes to a local path or file:// URL land -----------------------------------

assert_push_lands "local path push" "$F" git push "$F/origin.git" HEAD:refs/heads/local
git -C "$F/origin.git" update-ref -d refs/heads/local
assert_push_lands "file:// URL push" "$F" git push "file://$F/origin.git" HEAD:refs/heads/fileurl
git -C "$F/origin.git" update-ref -d refs/heads/fileurl
assert_push_lands "plain push to a local origin" "$F" git push origin main

# ---- fetch and commit still work ----------------------------------------------------

out="$(cd "$F/clone" && fenced git fetch origin 2>&1)"; rc=$?
assert_eq 0 "$rc" "fetch works under the fence"

echo more > "$F/clone/c.txt"
git -C "$F/clone" add c.txt
out="$(cd "$F/clone" && fenced git commit -q -m more 2>&1)"; rc=$?
assert_eq 0 "$rc" "commit works with no repo hooks"

# ---- the repo's own hooks still run -------------------------------------------------

# .git/hooks: a pre-commit that blocks, then one that passes and leaves a marker.
R="$TMP_ROOT/hooks-default"
make_fixture "$R"
printf '#!/bin/sh\necho "repo pre-commit blocked" >&2\nexit 1\n' > "$R/clone/.git/hooks/pre-commit"
chmod +x "$R/clone/.git/hooks/pre-commit"
echo x > "$R/clone/x.txt"; git -C "$R/clone" add x.txt
out="$(cd "$R/clone" && fenced git commit -q -m x 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && ok ".git/hooks pre-commit can block a commit (exit $rc)" || bad ".git/hooks pre-commit did not block"
assert_contains "repo pre-commit blocked" "$out" ".git/hooks pre-commit ran"

printf '#!/bin/sh\ntouch "$(git rev-parse --git-dir)/pre-commit-ran"\nexit 0\n' > "$R/clone/.git/hooks/pre-commit"
out="$(cd "$R/clone" && fenced git commit -q -m x 2>&1)"; rc=$?
assert_eq 0 "$rc" ".git/hooks passing pre-commit lets the commit through"
[ -f "$R/clone/.git/pre-commit-ran" ] && ok ".git/hooks passing pre-commit ran" || bad ".git/hooks passing pre-commit did not run"

# commit-msg gets its argument (the message file).
printf '#!/bin/sh\ngrep -q allowed "$1" || { echo "repo commit-msg rejected" >&2; exit 1; }\n' > "$R/clone/.git/hooks/commit-msg"
chmod +x "$R/clone/.git/hooks/commit-msg"
echo y > "$R/clone/y.txt"; git -C "$R/clone" add y.txt
out="$(cd "$R/clone" && fenced git commit -q -m rejected 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && ok "commit-msg gets its args and can block" || bad "commit-msg did not block"
assert_contains "repo commit-msg rejected" "$out" "commit-msg ran"
out="$(cd "$R/clone" && fenced git commit -q -m allowed 2>&1)"; rc=$?
assert_eq 0 "$rc" "commit-msg passes an allowed message"

# A linked worktree (how a build lead works) runs the main repo's .git/hooks.
git -C "$R/clone" worktree add -q -b wt "$TMP_ROOT/wt" 2>/dev/null
printf '#!/bin/sh\necho "repo pre-commit blocked" >&2\nexit 1\n' > "$R/clone/.git/hooks/pre-commit"
echo w > "$TMP_ROOT/wt/w.txt"; git -C "$TMP_ROOT/wt" add w.txt
out="$(cd "$TMP_ROOT/wt" && fenced git commit -q -m w 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && ok "worktree: repo pre-commit blocks (exit $rc)" || bad "worktree: repo pre-commit did not block"
assert_contains "repo pre-commit blocked" "$out" "worktree: repo pre-commit ran"

# A repo core.hooksPath (relative, like .githooks), committed from a subfolder.
H="$TMP_ROOT/hooks-path"
make_fixture "$H"
mkdir -p "$H/clone/.githooks" "$H/clone/sub"
printf '#!/bin/sh\necho "githooks pre-commit blocked" >&2\nexit 1\n' > "$H/clone/.githooks/pre-commit"
chmod +x "$H/clone/.githooks/pre-commit"
git -C "$H/clone" config core.hooksPath .githooks
echo s > "$H/clone/sub/s.txt"; git -C "$H/clone" add sub/s.txt
out="$(cd "$H/clone/sub" && fenced git commit -q -m s 2>&1)"; rc=$?
[ "$rc" -ne 0 ] && ok "core.hooksPath pre-commit blocks (exit $rc)" || bad "core.hooksPath pre-commit did not block"
assert_contains "githooks pre-commit blocked" "$out" "core.hooksPath pre-commit ran"

# ---- the known bypass ----------------------------------------------------------------

N="$TMP_ROOT/no-verify"
make_fixture "$N"
git -C "$N/clone" remote set-url origin "ssh://git@example.invalid/team/repo.git"
FAKE_REMOTE="$N/origin.git"; export FAKE_REMOTE
before="$(origin_refs "$N")"
out="$(cd "$N/clone" && fenced git push --no-verify origin main 2>&1)"; rc=$?
assert_eq 0 "$rc" "known bypass: --no-verify skips pre-push"
[ "$before" != "$(origin_refs "$N")" ] && ok "known bypass: --no-verify push lands" || bad "--no-verify push did not land"

echo
echo "test-git-hooks: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
