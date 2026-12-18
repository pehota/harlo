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

# build tasks hold an empty ## Scoped checks section right after the Done means table (the lead fills it)
if awk '/^## Done means$/{d=1;next} /^## /{ if (d && $0=="## Scoped checks") f=1; d=0 } END{exit !f}' "$TEMPLATE"; then ok "template: ## Scoped checks follows ## Done means"; else bad "template: ## Scoped checks does not directly follow ## Done means"; fi
scoped_body="$(awk '/^## /{sec = ($0 == "## Scoped checks"); next} sec && NF' "$TEMPLATE")"
if [ -z "$scoped_body" ]; then ok "template: ## Scoped checks is empty"; else bad "template: ## Scoped checks has a body: $scoped_body"; fi
if grep -q '<reason>' "$TEMPLATE"; then ok "template: the Scoped checks line format is documented"; else bad "template: no <reason> format comment"; fi

# the deleted gate machinery is gone from the template (literals built from parts)
g1="## ""Gate"; g2="repo ""gate"; g3="gate-""candidates"
for lit in "$g1" "$g2" "$g3"; do
  if grep -qF -- "$lit" "$TEMPLATE"; then bad "template: still names $lit"; else ok "template: no $lit"; fi
done

# build tasks hold an empty ## Full check section right after ## Scoped checks and an empty ## Escapes section
if awk '/^## Scoped checks$/{d=1;next} /^## /{ if (d && $0=="## Full check") f=1; d=0 } END{exit !f}' "$TEMPLATE"; then ok "template: ## Full check follows ## Scoped checks"; else bad "template: ## Full check does not directly follow ## Scoped checks"; fi
for sec in "Full check" "Escapes"; do
  body="$(awk -v h="## $sec" '/^## /{s = ($0 == h); next} s && NF && !/^\(/' "$TEMPLATE")"
  if grep -qx "## $sec" "$TEMPLATE" && [ -z "$body" ]; then ok "template: ## $sec exists and is empty"; else bad "template: ## $sec missing or has a body: $body"; fi
done

# the optional Ticket: line is a note under the Repo line, so a task the intake leaves without a ticket parses no Ticket field
. ./hc-session.sh
if awk '/^Repo:/{getline; exit !/^\(Ticket: jira <KEY>/}' "$TEMPLATE"; then ok "template: the Ticket note follows the Repo line"; else bad "template: no Ticket note under the Repo line"; fi
if [ -z "$(task_field "$TEMPLATE" Ticket)" ]; then ok "template: the Ticket note parses as no Ticket field"; else bad "template: the Ticket note parses as a Ticket field"; fi

# the git push fence env is identical on every launch line: each type=research line in SKILL.md and
# task-template.md carries the same fence env as the build launch line in SKILL.md
SKILL="$PWD/SKILL.md"
fence_env="$(grep 'label type=build' "$SKILL" | head -n 1 | grep -o 'GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="[^"]*git-hooks"')"
if [ -n "$fence_env" ]; then ok "launch: SKILL.md build line has the fence env"; else bad "launch: SKILL.md build launch line has no git push fence env"; fi
for f in "$SKILL" "$TEMPLATE"; do
  research_lines="$(grep 'label type=research' "$f")"
  if [ -z "$research_lines" ]; then bad "launch: no type=research launch line found in $f"; continue; fi
  missing=0
  while IFS= read -r line; do
    case "$line" in *"$fence_env"*) ;; *) missing=1 ;; esac
  done <<EOF2
$research_lines
EOF2
  if [ "$missing" -eq 0 ] && [ -n "$fence_env" ]; then ok "launch: $f research launch line carries the fence env"; else bad "launch: $f research launch line lacks the git push fence env of the build line"; fi
done

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
