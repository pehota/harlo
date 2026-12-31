# harlo

A delegation harness: `/delegate` hands one task to a background lead agent
that works alone and pings the user only when done or when it needs him.
Sources: `skills/delegate/`, `agents/`, `docs/delegation/`.

## Language

**Task**:
One delegated piece of work with an id and a folder
`~/.harlo/delegations/<id>/`. Research: answer a question
with a sourced report. Build: change code in his repo in a
worktree, committed on `build/<id>`, never pushed. The id has two shapes: a
task run by hand through `/delegate` is `r-<MMDD>-<slug>` (research) or
`b-<MMDD>-<slug>` (build); a task an Intake starts is `<MMDD>-<slug>`, with no prefix,
because the Intake decides research or build from the user's words.

**/goal**:
The lead's contract, one fixed text for every task: deliver the task in
task.md (meet its Done when and every Done means row, refuter PASS for research or the round-cap finish, reviewer PASS on the final commit for build), the done,
paused, handed-off and stopped exits, the stop point and the ping target. Kept
in `goal.txt`, under 4,000 characters. Its evaluator reads only the
conversation, so the lead quotes Done when and the Done means rows there.

**Done when / Done means**:
Derived by `/delegate` from the user's words and kept in task.md next to them.
Done when is one sentence: "It's done when you can <decision or action> from
the report" (a build: "It's done when you can <what he can do once the change lands>"). Done means is a table of checkable
properties of the report (a build: of the change, each with a Check: a command or
`verifier:`), each with what it proves about Done when. Shown to the user after launch as
information, not for approval.

**task.md**:
The task file and the lead's only memory: Status line, Iteration, Lead, Ping,
plan, findings, decisions, verdict, handoffs and the Restart line.

**Machine**:
A computer that runs its own complete harlo and is in harlo's machine list, under its
hc machine name; the computer the user sits at is one too. A task runs on one machine,
which holds its only folder; other machines read it there and never copy it.

**Task address**:
`<machine>/<id>`, e.g. `small-mack/b-1212-fix-login`: names a task across
machines. The id alone is unique only on its machine; it names the task's folder,
branch and lead terminal there.

**Offline**:
A machine whose harlo the Board cannot use now: unreachable, logged out of SSH, or
without harlo. Its tasks may still be running.

**Reconnecting**:
A machine the Board has just lost and hc is trying to reach again: not yet offline.

**Compatible**:
Two harlo versions with the same compatibility number (the major version). The Board shows and acts on a compatible
machine's tasks and warns about the difference; an incompatible machine's tasks are not shown.

**hc pin**:
The one hc version harlo is tested with. A machine with another version gets a warning.

**Board**:
The user's terminal view of every task on every machine, one column per phase. Selecting a task
opens its current lead's chat, or its summary when it has no live lead. New tasks
start from it as Requests.

**Summary**:
The Board's view of one task, computed from task.md: status, lead, plan steps,
the user's words, Done when, open questions, last verdict, checks. Never stored.

**Artifact**:
A result of a task that the user or an agent reads: a file in the task folder's `artifacts/`
(the research report is `artifacts/report.md`; an older task has it as `report.md` beside `task.md`), or the code change of a build. Task state and
working files are not artifacts. `harlo task artifacts` lists and prints them
([machines.md](docs/delegation/machines.md) §2). A split plan's `artifact` names the one a later task
reads: `report`, or `branch`, which holds the code change.

**Intake**:
The headless `/delegate` run that turns one Request into a task: it decides research or
build from the user's words, writes the contract (Done when, Done means), records what it read
as `- Intake:` decisions and launches the lead. One per Request, started by the
watcher; it never waits on a person: a question or a launch blocker pauses the task
instead.

**Request**:
An ask for a task that does not exist yet: the user's words and an optional repo (no type:
the Intake decides), as one file in the intake queue. It becomes a task when its Intake runs. Not a queued task (a chained task waiting for the one before it).

**Split plan**:
The JSON an Intake writes (`split.json`) when it splits one Request into several tasks:
units by key, each with its type, `depends_on`, the files it expects to touch and its
inputs. `split.sh` checks it and computes the ids; see
[task-graph.md](docs/delegation/task-graph.md).

**Task graph**:
The tasks of one split plan and their `After:` edges. A task starts when every task in
its `After:` list is done; a stop cancels its descendants, a pause only holds them back.

**PR round**:
One pass of a fresh lead over an open pull request: it judges the new comments and CI
failures, has fixes made, and drafts the replies a script then publishes. See
[pull-requests.md](docs/delegation/pull-requests.md).

**Unit**:
One piece of a split plan, which becomes one task. A unit's `## Inputs` lists what it
reads from the tasks before it: a predecessor's branch or its research report.

**Fan-in**:
A task with several predecessors in its `After:` list. With two or more build
predecessors in its repo it waits until all of them are landed and branches from local main.

**Contract task**:
A small build task the Intake puts before parallel units that share an interface
(schema, API, names), so they start from the same definition.

**Intake queue**:
The folder of pending Requests, `~/.harlo/intake/`, oldest first. Anything adds to
it through `request.sh`; only the watcher takes from it.

**Lead**:
The main thread of the task's background hc terminal (`t-<id>`, later
`t-<id>-<n>`). Plans, picks roles, chairs meetings, keeps task.md current and
sends the pings. Does not do the research, may make a small code edit in a build
and never certifies its own result.

**Implementor**:
Build tasks. Makes the code change for one plan step or one blocking-findings
list in the worktree. Never commits.

**Verifier**:
Build tasks. Checks the `verifier:` Done means rows by using the change locally.
Evidence is labelled PROXY. Read-only.

**Reviewer**:
Build tasks. The build's refuter: judges the diff independently against the Done
means and returns Verdict PASS or FAIL. The build is done only on its PASS on the
final commit. Read-only.

**Worktree**:
A build task's checkout of his repo on branch `build/<id>`, at
`~/.harlo/delegations/<id>/worktree`, made by `/delegate` before the launch. It is
the build lead's cwd, so the repo's own settings, hooks, skills, agents and CLAUDE.md
load natively. The lead commits there and never pushes.

**Cleanup**:
What `skills/delegate/cleanup.sh` does when a task ends, however it ends: it empties the task's `tmp/` and removes what is on
its cleanup list (`cleanup.list`: the programs, containers, checkouts, branches and temp folders the task created
elsewhere), and with a landed or stopped build the worktree too. Results and records stay
([build-tasks.md](docs/delegation/build-tasks.md) §9).

**Dropped**:
A task the user no longer wants, ended with `harlo task drop` or `D` on the board: `Status: done | Now: stopped, dropped`.
Its lead is stopped and its cleanup runs; the branch stays.

**run-checks.sh / checks.md**:
`skills/delegate/run-checks.sh` runs the command rows of Done means and the
lead's scoped checks (`## Scoped checks` in task.md, picked from the diff) in the
worktree and writes `checks.md` in the task folder. Its summary line binds the
result to a diff hash. `--full` runs the repo's full check, which must pass on
the final code (`## Verify` in its CLAUDE.md when it has one, else the lead's `## Full check`
in task.md, else none) and writes `full.md`.

**Push fence**:
`skills/delegate/git-hooks/` (the task's pinned copy, `<task dir>/harness/git-hooks`), set as `core.hooksPath` in a lead's launch
env. Its `pre-push` refuses every push to a non-local remote (local paths and `file://` are allowed). Stops accidents, not a deliberate bypass.

**Researcher**:
Answers one sub-question from primary sources and returns sourced claims as
JSON. Read-only.

**Refuter**:
Judges the report independently against its sources, the goal, the Done when
and each Done means row. Returns Verdict PASS or FAIL. The lead may set the
task done only on a PASS, when the user sends "stop", or after a last-round
FAIL whose blocking claims it removes or corrects to the checked source.
Never attends a meeting.

**Meeting**:
Convened by the lead when no single role can reach a conclusion alone. The lead
chairs it in `meeting.md`, at most 3 rounds, and decides the outcome.

**Phase**:
One step of a task. Research: plan, research, meeting (only if needed), report,
verify. Build: plan, implement, check, commit, review.

**Handoff**:
At a phase boundary the lead hands the task to a fresh copy of itself
(`t-<id>-<n>`), which carries on from task.md, only when its context is full:
`skills/delegate/context-used.sh` exits 1 (at or above `CONTEXT_HANDOFF_TOKENS`,
default 150000) or 2 (cannot measure). Below the threshold (exit 0) the same lead
carries on. Logged in `## Handoffs`.

**Iteration / cap**:
`Iteration: n/cap` in task.md counts handoffs. At the cap (default 8) the lead
stops and asks "continue or stop?"; a "continue" raises the cap.

**Ping**:
A message the lead or watcher sends to the task's `Ping:` target: done, need-you or
stalled. A session target gets it through `hc send`; the target `board` (tasks started
by an Intake) gets it as a line in the board's inbox, and the board rings.

**Need-you**:
The ping sent when the lead cannot proceed without the user. The task goes to
`Status: paused`. The user answers with `harlo task answer <id> "<text>"`.

**Watcher**:
`delegation-watch`, its own hc terminal. Checks every task on a fixed interval;
nudges a stopped lead once, then pings the user; closes lead terminals that are
no longer the current lead of an unfinished task. Each cycle it also runs
`close-done-leads.sh --sweep` (the same script as the hook, run without hook JSON): it closes the leads of done tasks, starts their
scorecards and cleans up ended tasks, which matters when no session with that hook gets a prompt. Every
15 s it starts an Intake for each pending Request, a few at a time. When its own code
changes it reloads itself between checks, in the same process and terminal.
