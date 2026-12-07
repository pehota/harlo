#!/bin/bash
#
# test-task-template.sh — task-template.md carries the Meeting: header field and
# an empty ## Triage section (no Verdict: line under it, else every new task
# would pass the board's no-triage check from birth).

set -u
cd "$(dirname "$0")" || exit 1
TEMPLATE="$PWD/task-template.md"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

if grep -Eq '^Type:.*\| Meeting: auto( |\||$)' "$TEMPLATE"; then ok "template: Type line has Meeting: auto"; else bad "template: Type line lacks Meeting: auto"; fi
if grep -q '^## Triage$' "$TEMPLATE"; then ok "template: has the ## Triage heading"; else bad "template: no ## Triage heading"; fi

under_triage="$(awk '/^## /{sec = ($0 == "## Triage"); next} sec' "$TEMPLATE")"
case "$under_triage" in
  *Verdict:*) bad "template: a Verdict: line sits under ## Triage" ;;
  *)          ok  "template: no Verdict: line under ## Triage" ;;
esac
if awk '/^## Plan$/{p=1;next} /^## /{ if (p && $0=="## Triage") f=1; p=0 } END{exit !f}' "$TEMPLATE"; then ok "template: ## Triage follows ## Plan"; else bad "template: ## Triage does not follow ## Plan"; fi

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
