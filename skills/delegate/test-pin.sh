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
# The render: pin.sh merges the user's personal Claude Code setup into the pinned lead-settings.json
# (every plugin -> false, every skill dir -> "off", every CLAUDE.md file -> claudeMdExcludes), minus
# the keep-list. The cases run against a fake HOME with a fake settings.json, skills and a CLAUDE.md
# with @imports (relative, absolute, ~/, nested, missing); the committed static keys survive, a
# settings file without enabledPlugins gives only the built-in one, invalid JSON fails loud and leaves no harness.
# Also "off" entries for the synced claude.ai skills (key anthropic-skills:<name>) and plugins (bare name),
# named only from each synced manifest.json (decoy dirs on disk never appear), and for the user commands
# (<name>, namespaced <ns>:<name>); missing folders give none, an invalid manifest fails loud with no
# harness; the committed lead-settings.json has no syncClaudeAiSkills key.
# Also off: the bundled skills (disableBundledSkills), the built-in plugin that brings the skill
# plugin-authoring, each synced plugin's id (<name>@synced) and the MCP server sequential-thinking.
# Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1

# Fixtures must never touch the host repo or pick up the lead's push-fence git config.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

PIN_SRC="$PWD/pin.sh"
SRC_DIR="$PWD"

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
cp "$SRC_DIR/personal-setup.sh" "$D/personal-setup.sh"
printf 'echo one\n' > "$D/script.sh"
printf '#!/bin/bash\necho hook\n' > "$D/git-hooks/run-repo-hook"
chmod +x "$D/git-hooks/run-repo-hook"
ln -s run-repo-hook "$D/git-hooks/pre-commit"
printf 'outside\n' > "$REPO/other.txt"
printf '{"autoCompactEnabled": true, "autoMemoryEnabled": false, "permissions": {"deny": ["mcp__claude-artifacts"]}, "hooks": {"SessionStart": []}}\n' > "$D/lead-settings.json"

# Fake HOME: the render reads only $HOME/.claude.
FAKE="$TMP_ROOT/home"
mkdir -p "$FAKE/.claude/skills/ticket" "$FAKE/.claude/skills/delegate" "$FAKE/.claude/skills/alpha" \
  "$FAKE/.claude/skills/nomd" "$FAKE/.claude/skills/.hidden" "$FAKE/.claude/sub" "$FAKE/elsewhere/beta" "$FAKE/abs"
for s in ticket delegate alpha .hidden; do printf 'x\n' > "$FAKE/.claude/skills/$s/SKILL.md"; done
printf 'x\n' > "$FAKE/elsewhere/beta/SKILL.md"
ln -s "$FAKE/elsewhere/beta" "$FAKE/.claude/skills/beta"
cat > "$FAKE/.claude/settings.json" <<EOF2
{"theme": "dark", "enabledPlugins": {"dev-toolkit@some-market": true, "other@some-market": true, "dev-toolkit-extra@some-market": true, "third@elsewhere": false}}
EOF2
cat > "$FAKE/.claude/CLAUDE.md" <<EOF2
# mine
@sub/rel.md
@$FAKE/abs/a.md
@~/home-import.md
@missing.md
not an import @sub/ignored.md
EOF2
printf '@deep.md\n' > "$FAKE/.claude/sub/rel.md"
printf 'deep\n' > "$FAKE/.claude/sub/deep.md"
printf 'abs\n' > "$FAKE/abs/a.md"
printf 'home\n' > "$FAKE/home-import.md"
export HOME="$FAKE"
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
cp "$SRC_DIR/personal-setup.sh" "$TMP_ROOT/nogit/personal-setup.sh"
GIT_CEILING_DIRECTORIES="$TMP_ROOT" bash "$TMP_ROOT/nogit/pin.sh" "$TMP_ROOT/tasks/T4" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 1 "$rc" "script outside a git checkout -> exit 1"

S="$H1/lead-settings.json"
jq -e . "$S" >/dev/null && ok "rendered lead-settings.json is valid JSON" || bad "rendered lead-settings.json is valid JSON"
assert_eq "true" "$(jq -r '.autoCompactEnabled' "$S")" "committed static key autoCompactEnabled survives"
assert_eq "false" "$(jq -r '.autoMemoryEnabled' "$S")" "committed static key autoMemoryEnabled survives"
assert_eq "mcp__claude-artifacts" "$(jq -r '.permissions.deny[0]' "$S")" "committed permissions.deny survives"
assert_eq "array" "$(jq -r '.hooks.SessionStart|type' "$S")" "committed hooks survive"

assert_eq "" "$(jq -r '.enabledPlugins | keys[] | select(startswith("dev-toolkit@"))' "$S")" "keep-list: dev-toolkit@<marketplace> is not in enabledPlugins"
assert_eq "cc-plugin-plugin-authoring@builtin dev-toolkit-extra@some-market other@some-market third@elsewhere" "$(jq -r '.enabledPlugins | keys | join(" ")' "$S")" "every other plugin key is listed, and the built-in plugin with a skill"
assert_eq "true" "$(jq -r '.disableBundledSkills' "$S")" "the bundled skills are off"
assert_eq '[{"serverName":"sequential-thinking"}]' "$(jq -c '.deniedMcpServers' "$S")" "only sequential-thinking is denied: chrome-devtools and db-mcp stay"
assert_eq "true" "$(jq -r '[.enabledPlugins[]] | all(. == false) | tostring' "$S")" "every listed plugin is false"
assert_eq "alpha beta" "$(jq -r '.skillOverrides | keys | join(" ")' "$S")" "skillOverrides: every skill dir (or symlink to one) except ticket, delegate, dot-dirs, dirs without SKILL.md"
assert_eq "true" "$(jq -r '[.skillOverrides[]] | all(. == "off") | tostring' "$S")" "every skill override is off"

expected_excludes="$FAKE/.claude/CLAUDE.md
$FAKE/.claude/sub/rel.md
$FAKE/.claude/sub/deep.md
$FAKE/abs/a.md
$FAKE/home-import.md"
assert_eq "$expected_excludes" "$(jq -r '.claudeMdExcludes[]' "$S")" "claudeMdExcludes: CLAUDE.md plus its @imports, recursively, existing files only"
case "$(jq -r '.claudeMdExcludes[]' "$S")" in *[\*\?\[]*) bad "claudeMdExcludes holds no glob characters" ;; *) ok "claudeMdExcludes holds no glob characters" ;; esac
case "$(jq -r '[.enabledPlugins, .skillOverrides, .claudeMdExcludes] | tostring' "$S")" in *"~"*|*'$HOME'*) bad "no ~ or \$HOME text left in the render" ;; *) ok "no ~ or \$HOME text left in the render" ;; esac
assert_eq "0" "$(jq -r '[.claudeMdExcludes[] | select(startswith("'"$FAKE"'/") | not)] | length' "$S")" "rendered paths are absolute paths under the fake HOME"

# No enabledPlugins, and no settings file at all: an empty map.
HOME_NP="$TMP_ROOT/home-noplugins"
mkdir -p "$HOME_NP/.claude" "$TMP_ROOT/tasks/NP" "$TMP_ROOT/tasks/NS"
printf '{"theme": "dark"}\n' > "$HOME_NP/.claude/settings.json"
HOME="$HOME_NP" bash "$D/pin.sh" "$TMP_ROOT/tasks/NP" >/dev/null
assert_eq '{"cc-plugin-plugin-authoring@builtin":false}' "$(jq -c '.enabledPlugins' "$TMP_ROOT/tasks/NP/harness/lead-settings.json")" "settings without enabledPlugins -> only the built-in plugin"
assert_eq "[]" "$(jq -c '.claudeMdExcludes' "$TMP_ROOT/tasks/NP/harness/lead-settings.json")" "no CLAUDE.md -> claudeMdExcludes []"
assert_eq "{}" "$(jq -c '.skillOverrides' "$TMP_ROOT/tasks/NP/harness/lead-settings.json")" "no skills dir -> skillOverrides {}"
rm "$HOME_NP/.claude/settings.json"
HOME="$HOME_NP" bash "$D/pin.sh" "$TMP_ROOT/tasks/NS" >/dev/null
assert_eq '{"cc-plugin-plugin-authoring@builtin":false}' "$(jq -c '.enabledPlugins' "$TMP_ROOT/tasks/NS/harness/lead-settings.json")" "missing settings file -> only the built-in plugin"

# The render is not redone on a re-pin.
printf '{"enabledPlugins": {"late@m": true}}\n' > "$FAKE/.claude/settings.json"
bash "$D/pin.sh" "$TMP_ROOT/tasks/T1" >/dev/null
assert_eq "cc-plugin-plugin-authoring@builtin dev-toolkit-extra@some-market other@some-market third@elsewhere" "$(jq -r '.enabledPlugins | keys | join(" ")' "$S")" "re-pin keeps the rendered harness"

# Invalid JSON in the user's settings: loud failure, no harness, no temp dir.
HOME_BAD="$TMP_ROOT/home-bad"
mkdir -p "$HOME_BAD/.claude" "$TMP_ROOT/tasks/BAD"
printf '{not json\n' > "$HOME_BAD/.claude/settings.json"
HOME="$HOME_BAD" bash "$D/pin.sh" "$TMP_ROOT/tasks/BAD" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
assert_eq 1 "$rc" "invalid settings.json -> exit 1"
[ -s "$TMP_ROOT/err" ] && ok "invalid settings.json -> message on stderr" || bad "invalid settings.json -> message on stderr"
assert_eq "" "$(ls -A "$TMP_ROOT/tasks/BAD")" "invalid settings.json -> no harness and no temp dir"

# Synced claude.ai skills and plugins (names only from each manifest.json, never from the folder
# listing) and user commands: skillOverrides "off" entries. Decoy dirs on disk must not appear.
HOME_SY="$TMP_ROOT/home-synced"
mkdir -p "$TMP_ROOT/tasks/SY" "$HOME_SY/.claude/skills/synced/acct/.staging" "$HOME_SY/.claude/skills/synced/acct/.bucket-x" \
  "$HOME_SY/.claude/skills/synced/acct/docx~g2" "$HOME_SY/.claude/skills/synced/acct2" \
  "$HOME_SY/.claude/plugins/synced/acct/.staging" "$HOME_SY/.claude/plugins/synced/acct/.bucket-y" \
  "$HOME_SY/.claude/plugins/synced/acct/synced-plugin~g2" \
  "$HOME_SY/.claude/commands/team" "$HOME_SY/.claude/commands/.hid" "$HOME_SY/.claude/commands/.dot" "$HOME_SY/elsewhere/ns2"
printf '{"skills": [{"name": "docx"}, {"name": "pdf"}]}\n' > "$HOME_SY/.claude/skills/synced/acct/manifest.json"
printf '{"skills": [{"name": "xlsx"}]}\n' > "$HOME_SY/.claude/skills/synced/acct2/manifest.json"
printf '{"plugins": [{"name": "synced-plugin"}]}\n' > "$HOME_SY/.claude/plugins/synced/acct/manifest.json"
printf 'x\n' > "$HOME_SY/.claude/commands/top.md"
printf 'x\n' > "$HOME_SY/elsewhere/linked.md"
ln -s "$HOME_SY/elsewhere/linked.md" "$HOME_SY/.claude/commands/lnk.md"
printf 'x\n' > "$HOME_SY/.claude/commands/notes.txt"
printf 'x\n' > "$HOME_SY/.claude/commands/.dotfile.md"
printf 'x\n' > "$HOME_SY/.claude/commands/team/some-command.md"
printf 'x\n' > "$HOME_SY/.claude/commands/team/readme.txt"
printf 'x\n' > "$HOME_SY/.claude/commands/.hid/secret.md"
printf 'x\n' > "$HOME_SY/elsewhere/ns2/inner.md"
ln -s "$HOME_SY/elsewhere/ns2" "$HOME_SY/.claude/commands/ns2"
HOME="$HOME_SY" bash "$D/pin.sh" "$TMP_ROOT/tasks/SY" >/dev/null
SY="$TMP_ROOT/tasks/SY/harness/lead-settings.json"
assert_eq "anthropic-skills:docx anthropic-skills:pdf anthropic-skills:xlsx lnk ns2:inner synced-plugin team:some-command top" \
  "$(jq -r '.skillOverrides | keys | join(" ")' "$SY")" "skillOverrides: synced skills (prefixed), synced plugins (bare), commands; no decoy dirs"
assert_eq "true" "$(jq -r '[.skillOverrides[]] | all(. == "off") | tostring' "$SY")" "every synced and command override is off"

assert_eq "cc-plugin-plugin-authoring@builtin synced-plugin@synced" "$(jq -r '.enabledPlugins | keys | join(" ")' "$SY")" "enabledPlugins: a synced plugin by its id"
assert_eq "true" "$(jq -r '[.enabledPlugins[]] | all(. == false) | tostring' "$SY")" "the synced plugin is false"

# Missing synced folders and commands folder: no entries, pin succeeds (the main fake HOME has none).
assert_eq "alpha beta" "$(jq -r '.skillOverrides | keys | join(" ")' "$TMP_ROOT/tasks/T2/harness/lead-settings.json")" "no synced or commands folders -> no extra entries"

# Invalid manifest JSON: loud failure, no harness (skills and plugins alike).
for kind in skills plugins; do
  HOME_MB="$TMP_ROOT/home-badmanifest-$kind"
  mkdir -p "$HOME_MB/.claude/$kind/synced/acct" "$TMP_ROOT/tasks/MB-$kind"
  printf '{not json\n' > "$HOME_MB/.claude/$kind/synced/acct/manifest.json"
  HOME="$HOME_MB" bash "$D/pin.sh" "$TMP_ROOT/tasks/MB-$kind" >/dev/null 2>"$TMP_ROOT/err"; rc=$?
  assert_eq 1 "$rc" "invalid synced $kind manifest -> exit 1"
  [ -s "$TMP_ROOT/err" ] && ok "invalid synced $kind manifest -> message on stderr" || bad "invalid synced $kind manifest -> message on stderr"
  assert_eq "" "$(ls -A "$TMP_ROOT/tasks/MB-$kind")" "invalid synced $kind manifest -> no harness and no temp dir"
done

# The committed lead-settings.json must not carry syncClaudeAiSkills (it deletes the user's synced plugin).
assert_eq "false" "$(jq 'has("syncClaudeAiSkills")' "$SRC_DIR/lead-settings.json")" "lead-settings.json has no syncClaudeAiSkills key"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
