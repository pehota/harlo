#!/bin/bash
#
# pin.sh <task dir> — pin the harness for one task; prints the absolute path of the pin.
#
# The pin is a copy of skills/delegate at the live checkout's HEAD commit, in <task dir>/harness,
# with a COMMIT file holding the full sha. The lead and its roles run the harness scripts from it
# (HARLO_DELEGATE), so a commit to the checkout mid-task never changes what a running task executes.
# The pinned lead-settings.json is rendered with the user's personal Claude Code setup switched off, so
# harlo processes (launched with --settings <harness>/lead-settings.json) start without it: every plugin of
# $HOME/.claude/settings.json -> false, every skill dir of $HOME/.claude/skills -> "off", plus "off" for every
# synced claude.ai skill (key anthropic-skills:<name>, so a repo's own skill of that name stays visible),
# synced plugin (bare name) and user command, the synced names read from each account's manifest.json, and
# claudeMdExcludes = $HOME/.claude/CLAUDE.md plus every file its @imports reach (exact paths, recursive).
# Accepted risk: a skill synced after the pin shows in that task's lead listing (context only).
# The keep-list below is left on. Nothing is written to $HOME/.claude; the live lead-settings.json is untouched.
# An existing <task dir>/harness is kept (successors and restarts reuse it). The checkout is found
# from this script's own location; only the HEAD commit is read, never the working tree.
# Exits 1, loud, on a missing task dir, a script outside a git checkout or a failed render (no harness left).
# Design: docs/delegation/long-running.md.

set -u

# Keep-list, left on in the render. dev-toolkit: its hook guards prod-db. ticket, delegate: the lead's skills.
KEEP_PLUGINS="dev-toolkit"
KEEP_SKILLS="ticket delegate"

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

# render_settings <lead-settings.json>: merges the personal parts into it, in place.
render_settings() {
  local target="$1" settings="$HOME/.claude/settings.json" plugins skills excludes name f
  if [ -f "$settings" ]; then
    plugins="$(jq -c --arg keep "$KEEP_PLUGINS" '
      (.enabledPlugins // {}) | to_entries
      | map(select((.key | split("@")[0]) as $n | ($keep | split(" ") | index($n)) == null))
      | map({key, value: false}) | from_entries' "$settings")" || return 1
  else
    plugins="{}"
  fi
  skills=""
  for f in "$HOME/.claude/skills"/*/; do
    [ -f "${f}SKILL.md" ] || continue
    name="$(basename "$f")"
    in_list "$name" "$KEEP_SKILLS" && continue
    skills="$skills$name"$'\n'
  done
  skills="$skills$(synced_names "$HOME/.claude/skills/synced" skills 'anthropic-skills:')"$'\n' || return 1
  skills="$skills$(synced_names "$HOME/.claude/plugins/synced" plugins '')"$'\n' || return 1
  skills="$skills$(command_names "$HOME/.claude/commands")"$'\n'
  skills="$(printf '%s' "$skills" | jq -R -s -c 'split("\n") | map(select(length > 0) | {key: ., value: "off"}) | from_entries')" || return 1
  SEEN=" "
  excludes="$(claude_md_files "$HOME/.claude/CLAUDE.md" | jq -R -s -c 'split("\n") | map(select(length > 0))')" || return 1
  jq --argjson p "$plugins" --argjson s "$skills" --argjson e "$excludes" \
    '. + {enabledPlugins: $p, skillOverrides: $s, claudeMdExcludes: $e}' "$target" > "$target.new" \
    && mv "$target.new" "$target"
}

task_dir="${1:-}"
[ -n "$task_dir" ] || { echo "usage: pin.sh <task dir>" >&2; exit 2; }
[ -d "$task_dir" ] || { echo "pin.sh: no task dir $task_dir" >&2; exit 1; }
task_dir="$(cd "$task_dir" && pwd -P)"

if [ -d "$task_dir/harness" ]; then
  echo "$task_dir/harness"
  exit 0
fi

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
checkout="$(git -C "$here" rev-parse --show-toplevel 2>/dev/null)" \
  || { echo "pin.sh: $here is not inside a git checkout" >&2; exit 1; }
commit="$(git -C "$checkout" rev-parse HEAD)" || { echo "pin.sh: no HEAD commit in $checkout" >&2; exit 1; }

tmp="$(mktemp -d "$task_dir/.harness.XXXXXX")" || exit 1
git -C "$checkout" archive "$commit" skills/delegate | tar -x -C "$tmp" --strip-components=2 \
  || { rm -rf "$tmp"; echo "pin.sh: export of skills/delegate at $commit failed" >&2; exit 1; }
printf '%s\n' "$commit" > "$tmp/COMMIT"
render_settings "$tmp/lead-settings.json" \
  || { rm -rf "$tmp"; echo "pin.sh: rendering $tmp/lead-settings.json from $HOME/.claude failed" >&2; exit 1; }

# mv into an existing directory would nest; a directory that appeared meanwhile means another process won.
if [ -d "$task_dir/harness" ] || ! mv -n "$tmp" "$task_dir/harness" 2>/dev/null || [ -e "$tmp" ]; then
  rm -rf "$tmp"
fi
[ -d "$task_dir/harness" ] || { echo "pin.sh: could not create $task_dir/harness" >&2; exit 1; }
echo "$task_dir/harness"
