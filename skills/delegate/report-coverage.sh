#!/bin/bash
#
# report-coverage.sh <task dir> — checks the research findings in findings.md
# (not task.md) against the report (report_path in hc-session.sh: artifacts/report.md,
# else report.md). Prints and exits 1 for:
#   - every [cN] finding that the report never cites and that findings.md
#     "## Findings not used (why)" does not list;
#   - every [cN] finding with no quote or an empty one.
# Exit 0 when all are fine; exit 2 (message on stderr) when findings.md or
# the report is missing.
#
# Finding format: one line per finding starting with [cN] (after an optional
# "- " bullet) that carries quote: "<verbatim text>", e.g.
#   - [c3] Hooks run before the tool call. source: <url> quote: "PreToolUse runs before"
# Findings are the leading-[cN] lines outside the "## Findings not used (why)"
# section. Each line there starts with its [cN]; only that leading id counts.
# A cite in the report is [cN] or several ids in one bracket group, e.g. [c3, c4];
# [c3][c4] is two groups.

set -u

# report_path
. "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh" || exit 2

dir="${1:?usage: report-coverage.sh <task dir>}"
findings_file="$dir/findings.md"
report="$(report_path "$dir")"
for f in "$findings_file" "$report"; do
  [ -f "$f" ] || { echo "report-coverage: missing $f" >&2; exit 2; }
done

NOT_USED="## Findings not used (why)"
# section <heading>: the lines of that findings.md section, up to the next "## " heading
section() { awk -v h="$1" '/^## /{ on = ($0 == h); next } on' "$findings_file"; }
# finding_lines: the findings.md lines outside the not-used section
finding_lines() { awk -v h="$NOT_USED" '/^## /{ off = ($0 == h) } !off' "$findings_file"; }
# strip_bullet: drop leading whitespace and an optional "- " bullet
strip_bullet() { sed -E 's/^[[:space:]]*(-[[:space:]]+)?//'; }
# ids: every cN in a bracket group on stdin, one per line, unique
ids() { grep -o '\[[^]]*\]' | grep -oE '\bc[0-9]+\b' | sort -u; }
# ids_first: the cN of the leading bracket group of each line, unique
ids_first() { grep -oE '^\[[^]]*\]' | grep -oE '\bc[0-9]+\b' | sort -u; }

leading="$(finding_lines | strip_bullet | grep -E '^\[c[0-9]+')"
findings="$(printf '%s\n' "$leading" | ids_first)"
unused="$(section "$NOT_USED" | strip_bullet | ids_first)"
cited="$(ids < "$report")"

covered="$(printf '%s\n%s\n' "$cited" "$unused")"
uncited="$(printf '%s\n' "$findings" | grep -vxF -f <(printf '%s\n' "$covered") | grep -v '^$' | sort -V)"
# A quote needs a character that is neither a quote mark nor blank between the first mark after
# "quote:" and the last mark on the line: verbatim text may start with a quote mark. An opening pair
# of marks followed by a blank, `,`, `;` or the line end is an empty quote, whatever comes later.
quoteless="$(printf '%s\n' "$leading" \
  | awk '!/quote:[[:space:]]*".*[^"[:space:]].*"/ || /quote:[[:space:]]*"[[:space:]]*"([[:space:],;]|$)/' \
  | ids_first | sort -V)"

rc=0
if [ -n "$uncited" ]; then
  echo "report-coverage: findings neither cited in ${report#"$dir"/} nor listed under 'Findings not used (why)':"
  printf '[%s]\n' $uncited
  rc=1
fi
if [ -n "$quoteless" ]; then
  for id in $quoteless; do echo "report-coverage: finding [$id] has no quote: \"<verbatim text>\" (or an empty one)"; done
  rc=1
fi
exit "$rc"
