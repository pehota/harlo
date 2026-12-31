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
# Off too: each synced plugin's id (<name>@synced), Claude Code's bundled skills and the MCP server sequential-thinking.
# Accepted risk: a skill synced after the pin shows in that task's lead listing (context only).
# The keep-list in personal-setup.sh is left on. Nothing is written to $HOME/.claude; the live lead-settings.json is untouched.
# An existing <task dir>/harness is kept (successors and restarts reuse it). The checkout is found
# from this script's own location; only the HEAD commit is read, never the working tree.
# Exits 1, loud, on a missing task dir, a script outside a git checkout or a failed render (no harness left).
# Design: docs/delegation/long-running.md.

set -u

PIN_HERE="${BASH_SOURCE[0]%/*}"; [ "$PIN_HERE" != "${BASH_SOURCE[0]}" ] || PIN_HERE=.
. "$PIN_HERE/personal-setup.sh" || { echo "pin.sh: cannot source personal-setup.sh" >&2; exit 1; }

# render_settings <lead-settings.json>: merges the personal parts into it, in place.
render_settings() {
  local target="$1" off
  off="$(personal_setup_off)" || return 1
  jq --argjson off "$off" '. + $off' "$target" > "$target.new" && mv "$target.new" "$target"
}

task_dir="${1:-}"
[ -n "$task_dir" ] || { echo "usage: pin.sh <task dir>" >&2; exit 2; }
[ -d "$task_dir" ] || { echo "pin.sh: no task dir $task_dir" >&2; exit 1; }
task_dir="$(cd "$task_dir" && pwd -P)"

if [ -d "$task_dir/harness" ]; then
  echo "$task_dir/harness"
  exit 0
fi

here="$(cd "$PIN_HERE" && pwd -P)"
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
