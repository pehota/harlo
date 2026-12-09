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

# findings and verdicts live beside task.md: a pointer under ## Findings, one Verdict: line per round
findings_body="$(awk '/^## /{sec = ($0 == "## Findings"); next} sec && NF' "$TEMPLATE")"
if [ "$(printf '%s\n' "$findings_body" | grep -c .)" -eq 1 ]; then ok "template: ## Findings has a one-line body"; else bad "template: ## Findings body is not one line: $findings_body"; fi
case "$findings_body" in *findings.md*) ok "template: the ## Findings pointer names findings.md" ;; *) bad "template: ## Findings does not name findings.md" ;; esac
if grep -q '^## Findings not used (why)' "$TEMPLATE"; then bad "template: task.md still has ## Findings not used (why)"; else ok "template: no ## Findings not used (why) in task.md"; fi
verdict_body="$(awk '/^## /{sec = ($0 == "## Verdict"); next} sec' "$TEMPLATE")"
case "$verdict_body" in *"one "*"Verdict:"*"per round"*"verdict-<round>.md"*) ok "template: ## Verdict describes one Verdict: line per round to verdict-<round>.md" ;; *) bad "template: ## Verdict comment lacks the per-round pointer: $verdict_body" ;; esac
if printf '%s\n' "$verdict_body" | grep -q '^Verdict:'; then bad "template: a real Verdict: line sits under ## Verdict"; else ok "template: no Verdict: line under ## Verdict"; fi

# build tasks hold the gate in a ## Gate section right after the Done means table (run-checks.sh reads it there)
if awk '/^## Done means$/{d=1;next} /^## /{ if (d && $0=="## Gate") f=1; d=0 } END{exit !f}' "$TEMPLATE"; then ok "template: ## Gate follows ## Done means"; else bad "template: ## Gate does not directly follow ## Done means"; fi
gate_body="$(awk '/^## /{sec = ($0 == "## Gate"); next} sec' "$TEMPLATE")"
case "$gate_body" in *"source: "*"- <ws>: <cmd>"*) ok "template: ## Gate has the source: line and a - <ws>: <cmd> line" ;; *) bad "template: ## Gate lacks source: or - <ws>: <cmd>: $gate_body" ;; esac

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
