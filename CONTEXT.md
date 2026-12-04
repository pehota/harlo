# harlo

A delegation harness: `/delegate` hands one task to a background lead agent
that works alone and pings the user only when done or when it needs him.
Sources: `skills/delegate/`, `agents/`, `docs/delegation/`.

## Language

**Task**:
One delegated piece of work with an id `r-<MMDD>-<slug>` and a folder
`~/.harlo/delegations/<id>/`. Research only for now: answer a question with a
sourced report.

**/goal**:
The lead's contract, one fixed text for every task: deliver the task in
task.md (meet its Done when and every Done means row, refuter PASS), the done,
paused, handed-off and stopped exits, the stop point and the ping target. Kept
in `goal.txt`, under 4,000 characters. Its evaluator reads only the
conversation, so the lead quotes Done when and the Done means rows there.

**Done when / Done means**:
Derived by `/delegate` from the user's words and kept in task.md next to them.
Done when is one sentence: "It's done when you can <decision or action> from
the report". Done means is a table of checkable properties of report.md, each
with what it proves about Done when. Shown to the user after launch as
information, not for approval.

**task.md**:
The task file and the lead's only memory: Status line, Iteration, Lead, Ping,
plan, findings, decisions, verdict, handoffs and the Restart line.

**Lead**:
The main thread of the task's background hc terminal (`t-<id>`, later
`t-<id>-<n>`). Plans, picks roles, chairs meetings, keeps task.md current and
sends the pings. Does not do the research and never certifies its own result.

**Researcher**:
Answers one sub-question from primary sources and returns sourced claims as
JSON. Read-only.

**Refuter**:
Judges the report independently against its sources, the goal, the Done when
and each Done means row. Returns Verdict PASS or FAIL. The lead may set the
task done only on a PASS, or when the user sends "stop".
Never attends a meeting.

**Meeting**:
Convened by the lead when no single role can reach a conclusion alone. The lead
chairs it in `meeting.md`, at most 3 rounds, and decides the outcome.

**Phase**:
One step of a research task: plan, research, meeting (only if needed), report,
verify.

**Handoff**:
At each phase boundary the lead hands the task to a fresh copy of itself
(`t-<id>-<n>`), which carries on from task.md. Logged in `## Handoffs`.

**Iteration / cap**:
`Iteration: n/cap` in task.md counts handoffs. At the cap (default 8) the lead
stops and asks "continue or stop?"; a "continue" raises the cap.

**Ping**:
A message the lead or watcher sends to the user's hc terminal (`hc send`): done,
need-you or stalled.

**Need-you**:
The ping sent when the lead cannot proceed without the user. The task goes to
`Status: paused`.

**Watcher**:
`delegation-watch`, its own hc terminal. Checks every task on a fixed interval;
nudges a stopped lead once, then pings the user; closes lead terminals that are
no longer the current lead of an unfinished task.
