#!/bin/bash
#
# test-install.sh — end-to-end tests of install.sh, `harlo install` and `harlo version`.
# Every case runs on a copy of this checkout in a temp git repo, with a scratch HOME and a PATH of stubs
# (hc, claude, gh, curl) and links to the few real tools, so no run can reach the real HOME, the real hc
# or the network installer.

set -u
here="$(cd "$(dirname "$0")" && pwd)" || exit 1
command -v go >/dev/null 2>&1 || { echo "SKIP - go is not installed"; exit 0; }
# shellcheck disable=SC2046
unset $(git -C "$here" rev-parse --local-env-vars)

TMP="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() { if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi; }
assert_has() { case "$2" in *"$1"*) ok "$3" ;; *) bad "$3: no '$1' in: $2" ;; esac; }

# The build reuses the real caches; everything else under HOME is the scratch one.
GOCACHE="$(go env GOCACHE)"; GOMODCACHE="$(go env GOMODCACHE)"
GOPATH="$(go env GOPATH)"; GOPROXY=off; GOTOOLCHAIN=local; GOTELEMETRY=off
export GOCACHE GOMODCACHE GOPATH GOPROXY GOTOOLCHAIN GOTELEMETRY

STUBS="$TMP/stubs"; TOOLS="$TMP/tools"
mkdir -p "$STUBS" "$TOOLS" "$TMP/home"
stub() { printf '#!/bin/sh\n%s\n' "$2" >"$STUBS/$1"; chmod +x "$STUBS/$1"; }
stub hc "echo 'hc 0.1.23'"
stub claude "echo '{\"loggedIn\": true}'"
stub gh 'exit 0'
stub curl 'exit 22'
for tool in git go jq; do ln -s "$(command -v "$tool")" "$TOOLS/$tool"; done

export HOME="$TMP/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# No hc session of the caller is asked about: the state folder is the one under the scratch HOME.
unset XDG_STATE_HOME HARLO_LEADS_SESSION HARLO_MACHINES_SESSION HARLO_ELSEWHERE
export PATH="$STUBS:$TOOLS:/usr/bin:/bin"

# A copy of the tracked and the new files, committed in its own repo.
REPO="$TMP/harlo"
mkdir "$REPO"
(cd "$here" && git ls-files -co --exclude-standard | while IFS= read -r f; do
  [ -e "$f" ] || continue
  mkdir -p "$REPO/$(dirname "$f")"
  cp -p "$f" "$REPO/$f"
done)
g() { git -C "$REPO" -c user.name=t -c user.email=t@example.invalid -c core.hooksPath=/dev/null "$@"; }
g init -q && g add -A && g commit -qm 'chore: copy' || { echo "FAIL - cannot make the test repo"; exit 1; }

# state: every link, file and the git config of the HOME and the checkout, to show what a run wrote.
state() {
  find "$HOME/.claude" "$HOME/.local" 2>/dev/null | sort | while IFS= read -r p; do
    if [ -L "$p" ]; then echo "$p -> $(readlink "$p")"; elif [ -f "$p" ]; then echo "$p $(cksum <"$p")"; else echo "$p/"; fi
  done
  cat "$REPO/.git/config"
}
inst() { OUT="$(cd / && bash "$REPO/install.sh" "$@" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }

# ---- --check before a build changes nothing ----------------------------------------------
inst --check
assert_eq 1 "$RC" "check without a binary: exit 1"
assert_has "not built" "$ERR" "check without a binary says so"
assert_eq "" "$(ls -d "$HOME/.claude" "$HOME/.local" "$REPO/cli/harlo" 2>/dev/null)" "check without a binary writes and builds nothing"

# ---- first run ---------------------------------------------------------------------------
inst
assert_eq 0 "$RC" "first run: exit 0 ($ERR)"
assert_eq true "$(printf '%s' "$OUT" | jq -r .ok)" "piped output is JSON"
assert_eq "$REPO/cli/harlo" "$(readlink "$HOME/.local/bin/harlo")" "binary linked"
for d in "$REPO"/skills/*; do
  assert_eq "$d" "$(readlink "$HOME/.claude/skills/$(basename "$d")")" "skill $(basename "$d") linked"
done
for f in "$REPO"/agents/*; do
  assert_eq "$f" "$(readlink "$HOME/.claude/agents/$(basename "$f")")" "agent $(basename "$f") linked"
done
assert_eq "env-guard.sh" "$(ls "$HOME/.claude/hooks")" "hooks linked, not their tests"
# shellcheck disable=SC2016
assert_eq 'bash "$HOME/.claude/hooks/env-guard.sh"' \
  "$(jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[].command' "$HOME/.claude/settings.json")" "settings entry"
assert_eq "../.gitconfig" "$(g config --local --get-all include.path)" "include.path"

# ---- second run and --check --------------------------------------------------------------
before="$(state)"
inst
assert_eq 0 "$RC" "second run: exit 0"
assert_eq "" "$(printf '%s' "$OUT" | jq -r '.items[] | select(.state != "ok") | .name')" "second run: all ok"
assert_eq "$before" "$(state)" "second run changed nothing"
inst --check
assert_eq 0 "$RC" "check when all is right: exit 0"

# ---- check and repair --------------------------------------------------------------------
rm "$HOME/.claude/skills/ticket" "$HOME/.claude/agents/lead.md"
ln -s "$TMP/gone/harlo/agents/lead.md" "$HOME/.claude/agents/lead.md"
before="$(state)"
inst --check
assert_eq 1 "$RC" "check with a missing and a broken link: exit 1"
assert_eq "agent:lead.md:different skill:ticket:missing" \
  "$(printf '%s' "$OUT" | jq -r '[.items[] | select(.state != "ok") | "\(.part):\(.name):\(.state)"] | sort | join(" ")')" "check names both"
assert_eq "$before" "$(state)" "check changed nothing"
inst
assert_eq 0 "$RC" "repair: exit 0"
inst --check
assert_eq 0 "$RC" "check after the repair: exit 0"

# ---- a foreign file stops install --------------------------------------------------------
rm "$HOME/.claude/agents/lead.md" "$HOME/.claude/skills/ticket"
echo mine >"$HOME/.claude/agents/lead.md"
before="$(state)"
inst
assert_eq 1 "$RC" "foreign file: exit 1"
assert_has "$HOME/.claude/agents/lead.md" "$ERR" "the blocker is named on stderr"
assert_eq "$before" "$(state)" "nothing changed, the other missing link too"
rm "$HOME/.claude/agents/lead.md"

# ---- confirmed elsewhere: --yes, and words that do not name hc -----------------------------
mkdir -p "$HOME/.local/state/herdr-core/leads"
# Leads are counted only in a session whose core takes connections. A socket path must be short.
sock="$(mktemp -d /tmp/hti.XXXXXX)"
/usr/bin/perl -MIO::Socket::UNIX -e '$s = IO::Socket::UNIX->new(Local => $ARGV[0], Listen => 5) or die; while ($s->accept) {}' "$sock/s" &
core=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S "$sock/s" ] && break; sleep 0.2; done
printf '%s\n' "$sock/s" >"$HOME/.local/state/herdr-core/leads/core.lock"
export HARLO_ELSEWHERE=1
stub hc 'case "$1" in --version) echo "hc 0.1.9" ;; ls) echo "{\"terminals\": [{\"state\": \"live\"}]}" ;; *) exit 9 ;; esac'
inst --yes --json
assert_eq 0 "$RC" "--yes with a live lead: exit 0 ($ERR)"
assert_eq "harlo setup:different" \
  "$(printf '%s' "$OUT" | jq -r '.items[] | select(.part == "harlo setup") | "\(.name):\(.state)"')" "the setup waits"
assert_has "waits for the 1 running leads" "$OUT" "it says what it waits for"
assert_eq "" "$(printf '%s %s' "$OUT" "$ERR" | grep -ciwE 'hc|herdr' | grep -v '^0$')" "nothing names hc"
unset HARLO_ELSEWHERE
kill "$core"; wait "$core" 2>/dev/null
rm -r "$HOME/.local/state" "$sock"
stub hc "echo 'hc 0.1.23'"

# ---- a symlink to install.sh, and unknown arguments --------------------------------------
ln -s "$REPO/install.sh" "$TMP/setup"
OUT="$(cd / && bash "$TMP/setup" 2>"$TMP/err")"; RC=$?
assert_eq 0 "$RC" "install.sh through a symlink ($(cat "$TMP/err"))"
inst --nope
assert_eq 2 "$RC" "unknown flag: exit 2"
assert_has "usage:" "$ERR" "usage on stderr"

# ---- missing git or Go -------------------------------------------------------------------
# A stub that fails stands for a missing tool, and for the stubs macOS ships.
for tool in go git; do
  stub "$tool" 'exit 1'
  inst
  assert_eq 1 "$RC" "$tool does not run: exit 1"
  assert_has "fix:" "$ERR" "$tool: the fix is printed"
  rm "$STUBS/$tool"
done

# ---- version -----------------------------------------------------------------------------
ver() { "$HOME/.local/bin/harlo" version --json; }
sha() { g rev-parse --short HEAD; }
inst
assert_eq "0.0.0-1-g$(sha)" "$(ver | jq -r .version)" "no tag: 0.0.0-<commits>-g<sha>"
assert_eq "$(sha)" "$(ver | jq -r .commit)" "commit is the short sha"
assert_eq 2 "$(ver | jq -r .compatibility)" "compatibility"
assert_eq "$(ver)" "$("$HOME/.local/bin/harlo" version)" "piped version is JSON"
g tag -a v1.0.0 -m v1.0.0
inst
assert_eq "1.0.0" "$(ver | jq -r .version)" "on a tag"
g commit -q --allow-empty -m 'fix: x'
inst
assert_eq "1.0.0-1-g$(sha)" "$(ver | jq -r .version)" "after a tag"

echo "test-install: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
