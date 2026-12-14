#!/bin/bash
#
# deny-real-delegations.sh — eval-only PreToolUse hook (matcher Bash|Read|Grep|Glob|Edit|Write) of the
# step-eval intake (docs/delegation/intake-queue.md, Step evals of the intake). Denies (exit 2, reason on
# stderr) a command, path or pattern that names the user's real delegations folder, because the intake
# found prior tasks there that contain the expected answers. In prod that read is legitimate: only
# run-intake.sh passes this hook, through INTAKE_SETTINGS. Real home = the hook's $HOME.
# The `${DELEGATIONS_DIR:-...}` form is cut out before matching: it expands to the scratch folder.
# A string match: it stops the accident, not a script that builds the path at runtime.
# Sourcing this file only defines the function; the hook runs only when executed.

# The one jq filter that picks what is checked from a tool input object: the command, the paths and the
# pattern, never prose (a description, file content, a prompt). The hook and run-intake.sh's void_real both use it.
CHECKED_FIELDS_JQ='[.command, .file_path, .path, .pattern, .notebook_path] | map(select(type == "string")) | join("\n")'

# Succeed when <text> names the real delegations folder as ~/, $HOME/, ${HOME}/ (also quote-closed:
# "$HOME"/) or <home>/.harlo/delegations.
# Args: <text> <home>
names_real_delegations() {
  printf '%s' "$1" | sed 's/\${DELEGATIONS_DIR:-[^}]*}//g' \
    | grep -qF -e '~/.harlo/delegations' -e '$HOME/.harlo/delegations' -e '${HOME}/.harlo/delegations' \
         -e '$HOME"/.harlo/delegations' -e '${HOME}"/.harlo/delegations' -e "$2/.harlo/delegations"
}

deny_real_delegations_main() {
  local text
  text="$(jq -r ".tool_input | $CHECKED_FIELDS_JQ" 2>/dev/null)" || {
    echo "deny-real-delegations: jq is missing or failed: the eval guard is off for this call (failing open)" >&2
    exit 0
  }
  names_real_delegations "$text" "$HOME" || exit 0
  echo 'Blocked: this eval run must not read the real delegations folder. Use "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}" instead.' >&2
  exit 2
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  deny_real_delegations_main
fi
