# <id> <task title>

Status: plan | Now: <what I am doing> | Next: <next step> | Blocked on: - | Updated: <YYYY-MM-DD HH:MM>
Type: research | Iteration: 0/8 | Lead: t-<id> | Ping: <target>
Repo: - | Worktree: -

## Goal (his words)
<his words, verbatim>

## Done when
It's done when you can <decision or action he can take> from the report.

## Done means
| Done means | Proves |
|---|---|
| <checkable property of report.md, from his words> | <the part of Done when it proves> |

(build: rows are properties of the change and add a `| Check |` column: a command, pass = exit 0, or `verifier: <what to observe>`)

## Stop point
report ready (nothing published; send only the pings to me)

## Plan

## Decisions I made
(if a meeting was held, meeting.md next to this file records the positions; the decision is here)

## Findings

## Verdict

## Open questions (need you)

## Polish skipped (why)

## Follow-ups

## Handoffs
| n | time | phase | findings | report hash | meeting hash |
|---|---|---|---|---|---|

## Restart
(only if no lead of this task is live and delegation-watch is live; the name, in --name and HARLO_LEAD=, is the one in Lead: +1)
hc run --bg --outlive-parent --parent delegation-watch --name t-<id>-1 --label task=<id> --label role=lead --label type=research --cwd ~/.harlo/delegations/<id> env HARLO_LEAD=t-<id>-1 claude --agent lead --settings '{"autoCompactEnabled":true}' "$(cat ~/.harlo/delegations/<id>/goal.txt)"

## Resume goal
(record only: the /goal text the lead re-armed with on resume; empty otherwise)
