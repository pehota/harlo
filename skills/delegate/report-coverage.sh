#!/bin/bash
#
# report-coverage.sh <task dir> — lists every [cN] under task.md "## Findings"
# that report.md never cites and that task.md "## Findings not used (why)" does
# not list. Each line there starts with its [cN]; only that leading id counts. Prints the uncited ids, exit 1; exit 0 when all are covered; exit 2
# (message on stderr) when task.md or report.md is missing.
# A cite is [cN] or several ids in one bracket group, e.g. [c3, c4]; [c3][c4] is two groups.

set -u

dir="${1:?usage: report-coverage.sh <task dir>}"
task="$dir/task.md"
report="$dir/report.md"
for f in "$task" "$report"; do
  [ -f "$f" ] || { echo "report-coverage: missing $f" >&2; exit 2; }
done

# section <heading>: the lines of that task.md section, up to the next "## " heading
section() { awk -v h="## $1" '/^## /{ on = ($0 == h); next } on' "$task"; }
# ids: every cN in a bracket group on stdin, one per line, unique
ids() { grep -o '\[[^]]*\]' | grep -oE '\bc[0-9]+\b' | sort -u; }

ids_first() { grep -oE '^\[[^]]*\]' | grep -oE '\bc[0-9]+\b' | sort -u; }

findings="$(section "Findings" | ids)"
# only the leading [cN] of each line counts (after an optional "- " bullet), not ids in the why
unused="$(section "Findings not used (why)" | sed -E 's/^[[:space:]]*(-[[:space:]]+)?//' | ids_first)"
cited="$(ids < "$report")"

covered="$(printf '%s\n%s\n' "$cited" "$unused")"
uncited="$(printf '%s\n' "$findings" | grep -vxF -f <(printf '%s\n' "$covered") | grep -v '^$' | sort -V)"

[ -z "$uncited" ] && exit 0
echo "report-coverage: findings neither cited in report.md nor listed under 'Findings not used (why)':"
printf '[%s]\n' $uncited
exit 1
