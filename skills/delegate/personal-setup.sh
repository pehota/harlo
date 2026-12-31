#!/bin/bash
#
# personal-setup.sh — prints the settings that switch the user's personal Claude Code setup off for a harlo
# process. Sourced by pin.sh (a lead and its roles) and dispatch.sh (a headless intake); sourcing only defines
# functions. Reads only $HOME/.claude and the files its CLAUDE.md imports, writes nothing.
# Test: test-pin.sh. Design: docs/delegation/long-running.md §3.2, The personal setup switched off.

# Keep-list, left on in the render. dev-toolkit: its hook guards prod-db. ticket, delegate: the lead's skills.
KEEP_PLUGINS="dev-toolkit"
KEEP_SKILLS="ticket delegate"
# Off by name. The built-in plugin brings the skill plugin-authoring, which disableBundledSkills leaves on.
OFF_BUILTIN_PLUGINS="cc-plugin-plugin-authoring@builtin"
OFF_MCP_SERVERS="sequential-thinking"

in_list() { case " $2 " in *" $1 "*) return 0 ;; *) return 1 ;; esac; }

# claude_md_files <file>: prints <file> and, recursively, every existing file it @imports.
# An import is a line whose first token starts with @; relative paths resolve against the importing file.
claude_md_files() {
  local file="$1" line first path dir
  [ -f "$file" ] || return 0
  in_list "$file" "$SEEN" && return 0
  SEEN="$SEEN$file "
  echo "$file"
  dir="$(dirname "$file")"
  set -f
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line#"${line%%[![:space:]]*}"}"
    first="${line%%[[:space:]]*}"
    case "$first" in @?*) ;; *) continue ;; esac
    path="${first#@}"
    case "$path" in "~/"*) path="$HOME/${path#\~/}" ;; /*) ;; *) path="$dir/$path" ;; esac
    claude_md_files "$(cd "$(dirname "$path")" 2>/dev/null && printf '%s/%s' "$(pwd)" "$(basename "$path")")"
  done < "$file"
  set +f
}

# synced_names <synced dir> <skills|plugins> <key prefix>: prints "<prefix><name>" per entry of every
# <synced dir>/<account>/manifest.json (.skills[].name or .plugins[].name). Only manifests are read, never
# the folder listing: the folders also hold .staging, .bucket-* and names like some-plugin~g2.
# A missing folder or manifest gives nothing; an invalid manifest fails.
synced_names() {
  local dir="$1" kind="$2" prefix="$3" m
  for m in "$dir"/*/manifest.json; do
    [ -f "$m" ] || continue
    jq -r --arg k "$kind" --arg p "$prefix" '(.[$k] // [])[] | $p + .name' "$m" || return 1
  done
}

# command_names <commands dir>: prints the command key per .md file: <name> at the top level,
# <ns>:<name> one subdirectory down. Symlinks count; dot-entries and other files are skipped.
command_names() {
  local dir="$1" f d
  for f in "$dir"/*.md; do
    [ -f "$f" ] && basename "$f" .md
  done
  for d in "$dir"/*/; do
    [ -d "$d" ] || continue
    for f in "${d}"*.md; do
      [ -f "$f" ] && echo "$(basename "$d"):$(basename "$f" .md)"
    done
  done
}

# personal_setup_off [<kept instruction file names>]: prints {enabledPlugins, skillOverrides, claudeMdExcludes,
# disableBundledSkills, deniedMcpServers}. The names (space-separated basenames) are left out of claudeMdExcludes.
# skillOverrides does not reach a marketplace plugin's skills, so a kept plugin keeps all of its skills.
# Fails on invalid JSON.
personal_setup_off() {
  local keep_md="${1:-}" settings="$HOME/.claude/settings.json" plugins synced skills excludes name f
  if [ -f "$settings" ]; then
    plugins="$(jq -c --arg keep "$KEEP_PLUGINS" '
      (.enabledPlugins // {}) | to_entries
      | map(select((.key | split("@")[0]) as $n | ($keep | split(" ") | index($n)) == null))
      | map({key, value: false}) | from_entries' "$settings")" || return 1
  else
    plugins="{}"
  fi
  synced="$(synced_names "$HOME/.claude/plugins/synced" plugins '')" || return 1
  plugins="$(jq -n -c --argjson p "$plugins" --arg synced "$synced" --arg builtin "$OFF_BUILTIN_PLUGINS" '
    $p + ([($synced | split("\n")[] | select(length > 0) + "@synced"), ($builtin | split(" ")[])]
      | map({key: ., value: false}) | from_entries)')" || return 1
  skills=""
  for f in "$HOME/.claude/skills"/*/; do
    [ -f "${f}SKILL.md" ] || continue
    name="$(basename "$f")"
    in_list "$name" "$KEEP_SKILLS" && continue
    skills="$skills$name"$'\n'
  done
  skills="$skills$(synced_names "$HOME/.claude/skills/synced" skills 'anthropic-skills:')"$'\n' || return 1
  skills="$skills$synced"$'\n'
  skills="$skills$(command_names "$HOME/.claude/commands")"$'\n'
  skills="$(printf '%s' "$skills" | jq -R -s -c 'split("\n") | map(select(length > 0) | {key: ., value: "off"}) | from_entries')" || return 1
  SEEN=" "
  excludes="$(claude_md_files "$HOME/.claude/CLAUDE.md" | jq -R -s -c --arg keep "$keep_md" '
    split("\n") | map(select(length > 0) | select((split("/") | last) as $n | ($keep | split(" ") | index($n)) == null))')" || return 1
  jq -n -c --argjson p "$plugins" --argjson s "$skills" --argjson e "$excludes" --arg mcp "$OFF_MCP_SERVERS" \
    '{enabledPlugins: $p, skillOverrides: $s, claudeMdExcludes: $e, disableBundledSkills: true,
      deniedMcpServers: ($mcp | split(" ") | map({serverName: .}))}'
}
