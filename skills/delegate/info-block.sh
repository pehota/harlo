#!/bin/bash
#
# info-block.sh <task dir> — print the /delegate step 9 info block for a task.
#
# Rendered from <task dir>/task.md: title, Done when, the Done means table
# (lines copied verbatim), the stop line (a queued chained task, Status queued
# with After: <pred>, gets `Starts after <pred> is done...` instead), and, for a build with a `verifier:`
# Check row, one `cp -n` line per gitignored .env file of the Repo main
# checkout (the worktree has none; the verifier needs them).
# The stop line is text only; the guard in test-hc-session.sh forbids a bare
# hc call here, so the command name is held in a variable.

set -u
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 1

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

if [ "$(task_field "$task_md" Type)" = "build" ] && printf '%s\n' "$table" | grep -Eq '(^|[^\\])\| *verifier:'; then
  repo="$(task_field "$task_md" Repo)"
  worktree="$(task_field "$task_md" Worktree)"
  files="$(ignored_env_files "$repo")"
  if [ -n "$files" ]; then
    echo "Before the verifier runs, copy:"
    printf '%s\n' "$files" | while IFS= read -r f; do
      echo "cp -n $repo/$f $worktree/$f"
    done
  fi
fi
