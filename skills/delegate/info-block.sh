#!/bin/bash
#
# info-block.sh <task dir> — print the /delegate step 9 info block for a task.
#
# Rendered from <task dir>/task.md: title, Done when, the Done means table
# (lines copied verbatim), the stop line (a queued chained task, Status queued
# with After: <pred>, gets `Starts after <pred> is done...` instead), and, for a build with a `verifier:`
# Check row, one `cp -n` line per gitignored .env file of the Repo main
# checkout (the worktree has none; the verifier needs them), only for the files
# whose repo-relative folder a verifier row names as a whole path token (`.` or
# `./` for the repo root). No folder named: no cp lines, one line listing the
# folders that hold such files.
# A build whose repo CLAUDE.md declares a worktree setup (`## Worktree setup`, see worktree-setup.sh)
# gets one line `Worktree setup: <command> (run by the intake)` (`(runs when the watcher makes the worktree)`
# while the worktree does not exist yet, a chained task) instead of the cp lines and their hint.
# A build whose repo CLAUDE.md (the Worktree's, else the Repo's) declares no full check
# (no `- <name>: <cmd>` line under `## Verify`, read with verify_parts from run-checks.sh)
# gets one line saying so and that the lead picks each touched project's own composite check or the repo's focused run.
# The stop line is text only; the guard in test-hc-session.sh forbids a bare
# hc call here, so the command name is held in a variable.

set -u
setup=""
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1
. "$(dirname "${BASH_SOURCE[0]}")/run-checks.sh" || exit 1
. "$(dirname "${BASH_SOURCE[0]}")/worktree-setup.sh" || exit 1

dir="${1:-}"
task_md="$dir/task.md"
[ -f "$task_md" ] || { echo "usage: info-block.sh <task dir> (no task.md in '$dir')" >&2; exit 2; }

# The lines of one `## <heading>` section, without the heading.
section() {
  awk -v h="## $2" '/^## / { on = ($0 == h); next } on' "$1"
}

# Repo-relative paths of gitignored .env / .env.* files in a repo checkout.
ignored_env_files() {
  git -C "$1" ls-files --others --ignored --exclude-standard --directory 2>/dev/null |
    awk -F/ '$NF == ".env" || $NF ~ /^\.env\./'
}

# Whole-token words of the verifier rows' Check text, one per line: backticks,
# quotes, trailing punctuation and `/` stripped (a lone `.` is kept).
verifier_tokens() {
  printf '%s\n' "$1" | grep -E '(^|[^\\])\| *verifier:' |
    sed -E 's/^.*(^|[^\\])\| *verifier:/ /' | tr -s ' \t' '\n\n' |
    sed -E "s/[\`\"'(]//g; s/[,;:)!?]+\$//; s#/+\$##; /^\.\$/! s/\.+\$//" | awk 'NF'
}

id="$(head -1 "$task_md" | sed 's/^# //; s/ .*//')"
title="$(head -1 "$task_md" | sed 's/^# [^ ]* *//')"
done_when="$(section "$task_md" "Done when" | awk 'NF { print; exit }')"
table="$(section "$task_md" "Done means" | grep '^|')"
cli="hc"

echo "Delegated $id: $title"
echo "Done when: $done_when"
printf '%s\n' "$table"
pred="$(task_field "$task_md" After)"
if [ "$(task_field "$task_md" Status)" = "queued" ] && [ -n "$pred" ]; then
  echo "Starts after $pred is done. Stopping $pred cancels it."
else
  echo "Wrong? Stop it: HC_SESSION=$HARLO_LEADS_SESSION $cli send t-$id \"stop\". I'll ping you when it's done or needs you."
fi

if [ "$(task_field "$task_md" Type)" = "build" ]; then
  claude_dir="$(task_field "$task_md" Worktree)"
  worktree_exists=yes
  { [ -z "$claude_dir" ] || [ "$claude_dir" = "-" ] || [ ! -d "$claude_dir" ]; } && worktree_exists=no
  [ "$worktree_exists" = no ] && claude_dir="$(task_field "$task_md" Repo)"
  claude_md="$claude_dir/CLAUDE.md"
  setup=""
  [ -f "$claude_md" ] && setup="$(setup_command < "$claude_md")"
  if [ -n "$setup" ]; then
    if [ "$worktree_exists" = no ]; then
      echo "Worktree setup: $setup (runs when the watcher makes the worktree)"
    else
      echo "Worktree setup: $setup (run by the intake)"
    fi
  fi
  if [ ! -f "$claude_md" ] || [ -z "$(verify_parts < "$claude_md")" ]; then
    echo "full check: the repo declares none (no ## Verify in CLAUDE.md); at the end the lead picks each touched project's own composite check, or the repo's focused run (task.md ## Full check, one-line reason each)"
  fi
fi

if [ -z "$setup" ] && [ "$(task_field "$task_md" Type)" = "build" ] && printf '%s\n' "$table" | grep -Eq '(^|[^\\])\| *verifier:'; then
  repo="$(task_field "$task_md" Repo)"
  worktree="$(task_field "$task_md" Worktree)"
  files="$(ignored_env_files "$repo")"
  if [ -n "$files" ]; then
    tokens="$(verifier_tokens "$table")"
    folders="$(printf '%s\n' "$files" | while IFS= read -r f; do dirname "$f"; done | sort -u)"
    selected="$(printf '%s\n' "$files" | while IFS= read -r f; do
      printf '%s\n' "$tokens" | grep -Fxq -- "$(dirname "$f")" && echo "$f"
    done)"
    if [ -n "$selected" ]; then
      echo "Before the verifier runs, copy:"
      printf '%s\n' "$selected" | while IFS= read -r f; do
        echo "cp -n $repo/$f $worktree/$f"
      done
    else
      echo "No cp -n lines: name the app folder in the verifier row, one of: $(printf '%s\n' "$folders" | paste -sd, - | sed 's/,/, /g')"
    fi
  fi
fi
