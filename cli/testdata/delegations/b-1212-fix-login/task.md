# b-1212-fix-login Fix the login redirect loop

Status: check | Now: running full check | Next: review | Blocked on: - | Updated: 2026-12-12 14:00
Type: build | Iteration: 2/8 | Lead: t-b-1212-fix-login-2 | Ping: t89 | Ping-session: leads | Meeting: no | Created: 2026-12-12 11:55
Repo: /home/fixture/Work/mine/app | Worktree: /home/fixture/.harlo/delegations/b-1212-fix-login/worktree

## Goal (the user's words)
login redirects back to /login after SSO on Safari, fix it
and keep the legacy cookie working
for the old clients too
and do not touch the session store

## Done when
It's done when you can log in via SSO on Safari without a loop.

## Done means
| Done means | Proves | Check |
|---|---|---|
| no loop | login works | `bash run-tests.sh` |

## Plan
1. fix it

## Triage
Complexity: low
Verdict: proceed

## Decisions I made
(if a meeting was held, meeting.md records the positions)
- Intake: build, because the words ask to fix a redirect loop in a repo
- Intake: repo taken from the words, /home/fixture/Work/mine/app
- Meeting: no, one expertise

## Verdict
(one `Verdict: PASS|FAIL round <n> (verdict-<round>.md)` line per round)
Verdict: FAIL round 1 (verdict-1.md)

## Open questions (need you)
1. Keep the legacy cookie fallback? (rec: drop)

## Handoffs
| n | time | phase | findings | report hash | meeting hash |
|---|---|---|---|---|---|
