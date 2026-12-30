# <id> <task title>

Status: plan | Now: <what I am doing> | Next: <next step> | Blocked on: - | Updated: <YYYY-MM-DD HH:MM>
Type: research | Iteration: 0/8 | Lead: t-<id> | Ping: <target> | Ping-session: <session> | Meeting: auto | Created: <YYYY-MM-DD HH:MM>
Repo: - | Worktree: -
(Ticket: jira <KEY>: only when the user's words name a Jira key or browse URL; else delete this line)
(Blocked by: <task-id> and On unblock: resume "<message>" | ask: only a lead that pauses on another task writes these, under the Status line; delete this line)

## Goal (the user's words)
<the user's words, verbatim>

## Done when
It's done when you can <decision or action the user can take> from the report.

## Done means
| Done means | Proves |
|---|---|
| <checkable property of artifacts/report.md, from the user's words> | <the part of Done when it proves> |

(build: rows are properties of the change and add a `| Check |` column: a command, pass = exit 0, or `verifier: <what to observe>`)

(build only, delete for research: the lead fills this from the diff, one line each in the format: - `<cmd>` — <reason>)
## Scoped checks

## Full check
(build only, delete for research: the lead fills this when the repo's CLAUDE.md has no `## Verify`: the composite check of each touched project, or the focused run where the repo has one, one line each in the format: - `<cmd>` — <reason>)

## Escapes
(build only, delete for research: written by hand after the user landed and pushed, one line per failure the harness checks missed, in the format: - <pre-push|CI>: <what failed>; then re-run scorecard.sh)

## Stop point
report ready (nothing published; send only the pings to me)

## Plan
(one short line per step, closing steps included, one step per piece that runs side by side: `- [ ] <step>` open, `- [~] <step>` when its work starts, `- [x] <step>` done, back to `- [ ]` when the work stopped without a result; details indented below it; the board counts these lines)

## Triage
(meeting: auto | yes | no)

## Decisions I made
(if a meeting was held, meeting.md next to this file records the positions; the decision is here)

## Findings
(in findings.md next to this file)

## Verdict
(one `Verdict: PASS|FAIL round <n> (verdict-<round>.md)` line per round; the verdict in full is in verdict-<round>.md next to this file)

## Open questions (need you)

## Polish skipped (why)

## Follow-ups

## Handoffs
| n | time | phase | findings | report hash | meeting hash |
|---|---|---|---|---|---|

## Restart
(only if no lead of this task is live and delegation-watch is live; the name, in --name and HARLO_LEAD=, is the one in Lead: +1)
HC_SESSION="$(bash <delegations folder>/<id>/harness/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch --name t-<id>-1 --label task=<id> --label role=lead --label type=research --cwd <delegations folder>/<id> env HARLO_DELEGATE=<delegations folder>/<id>/harness HARLO_LEAD=t-<id>-1 CONTEXT_HANDOFF_TOKENS="${CONTEXT_HANDOFF_TOKENS:-150000}" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=<delegations folder>/<id>/harness/git-hooks claude --agent lead --permission-mode auto --settings <delegations folder>/<id>/harness/lead-settings.json "$(cat <delegations folder>/<id>/goal.txt)"
(build: delete the line above and use this one instead)
HC_SESSION="$(bash <delegations folder>/<id>/harness/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch --name t-<id>-1 --label task=<id> --label role=lead --label type=build --cwd <delegations folder>/<id>/worktree env HARLO_DELEGATE=<delegations folder>/<id>/harness HARLO_LEAD=t-<id>-1 CONTEXT_HANDOFF_TOKENS="${CONTEXT_HANDOFF_TOKENS:-150000}" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=<delegations folder>/<id>/harness/git-hooks claude --agent lead --permission-mode auto --settings <delegations folder>/<id>/harness/lead-settings.json --add-dir=<delegations folder>/<id> "$(cat <delegations folder>/<id>/goal.txt)"

## Resume goal
(record only: the /goal text the lead re-armed with on resume; empty otherwise)
