#!/bin/bash
# harlo-hook: PreToolUse Bash
# env-guard.sh: PreToolUse hook (matcher Bash) that denies reading .env content.
# Why: the Read deny rule (`Read(*.env)`) does not cover Bash; in QT-01 runs 1-4 the verifier
# loaded projects/service/.env with dotenv every time and then reported it read none.
# Allowed: `cp -n <src>/.env <dst>/.env` (copy without reading, the cfc-verify-ui setup step).
# ponytail: a string match on the command; a script that builds the path at runtime gets past it.
# It stops accidents, as the push fence does.
cmd="$(jq -r '.tool_input.command // empty')"
[ -n "$cmd" ] || exit 0

# The one allowed form: cp -n of an env file, nothing else in the command.
if printf '%s' "$cmd" | grep -Eq '^[[:space:]]*cp -n [^;&|`$()]+\.env[^;&|`$()]*[[:space:]]+[^;&|`$()]+\.env[^;&|`$()]*[[:space:]]*$'; then
  exit 0
fi

env_file='(^|[^A-Za-z0-9_.-])\.env(rc)?(\.[A-Za-z0-9_-]+)?([^A-Za-z0-9_-]|$)'
example='\.env\.(example|sample|template)'
loads='dotenv|--env-file|env-cmd|direnv (exec|allow)'

hit=""
if printf '%s' "$cmd" | grep -Eq "$loads"; then hit="loads an env file"; fi
if printf '%s' "$cmd" | sed -E "s/$example//g" | grep -Eq "$env_file"; then hit="names a .env file"; fi
[ -n "$hit" ] || exit 0

jq -n --arg r "Blocked: this command $hit. .env files hold secrets and are the user's to read. Copy one into a worktree only with \`cp -n <src>/.env <dst>/.env\`. If you need a value from it, stop and ask the user (a need-you ping) instead of reading it." \
  '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
