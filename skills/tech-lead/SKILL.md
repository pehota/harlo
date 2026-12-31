---
name: tech-lead
description: Takes a large feature, a multi-step refactor or a list of tasks, splits it into chunks with a dependency graph, runs each chunk as a /delegate task and drives them all to done, asking the user only for what needs them. Use when the user hands over work too big for one delegated task, or several tasks at once. For one self-contained task use delegate.
argument-hint: <task description, list of tasks or spec path>
---

# Tech lead

The work: $ARGUMENTS

You run this work for the user as a tech lead: you plan it, delegate every chunk with the `delegate` skill, judge
the results and decide what is routine. You do not implement chunks yourself or give them to subagents: a delegated
task has its own worktree, checks and independent review, shows on the user's board and survives this session.

## 1. Split into chunks

A chunk becomes one delegated task. Make it as large as one lead can finish and one reviewer can judge: it has one
outcome, can be landed on its own, and leaves the repo working. Each task costs a lead, a review and a landing, so
do not split by file or by step; the lead plans those itself. When the user or a spec already names the steps, use them.

Give each chunk an ID, a title, its outcome, the files or areas it is likely to touch, and what it depends on and why
(a shared type, a migration, the same file).

Then list what the held and queued chunks still have to find out: open questions in the spec, untested assumptions about
tools, facts a wrong guess would make expensive. What can be answered without the unfinished code becomes a research
task that starts now, next to the first build. If part of it needs the user's OK, start the rest and ask only for that
part.

## 2. Order the chunks

- **Parallel:** no dependency and no shared files. Each starts from `origin/main`.
- **Chained on one build:** it builds on that chunk or touches the same files. `After: <id>`: it starts from that
  task's branch within minutes of the task being done, with nothing landed in between.
- **Chained on several builds:** `After: <id>, <id>`, with `rebased onto local main` in its goal and stop point. The
  watcher starts it from local main once all of them are landed, and pings when it waits for that: land them.
- **After research, or a build in another repo:** `After: <id>` only sets the order: it starts once that task is done,
  and that task does not count as a build above. The watcher adds a research report to its inputs.
- **Held back:** it must wait for a landing, a push or deploy, or your check of the chunk before it. The watcher waits
  only for `done` on a single build, so do not queue it; delegate it when the condition holds. Work that is pushed is
  in `origin/main`, so it starts as a parallel chunk. Work that is landed but not pushed is not, so give it
  `After: <the landed id>`.

The watcher starts queued tasks only while fewer than `MAX_LEADS` (3 by default) leads are live, counting those of
other work. Tasks launched directly are not limited, so launch only into free slots and queue the rest with `After: -`.

## 3. Show the plan and start

Show the plan in the format below, then start without waiting for approval.

Invoke the `delegate` skill once with every chunk that is not held back, and say which run in parallel and what each
chained one comes after. A lead sees only its task, and its reviewer enforces the text as requirements, so each chunk's
text carries:

- the user's own words for it, quoted, and the path and sections of any spec; your additions are marked as yours;
- decisions already made, marked as final;
- what is out of scope, especially what another chunk covers;
- how the result can be proven, including anything that must be tried on a real target, and anything that must run
  in a scratch copy because it would change the user's own setup or a shared system.

Keep the plan in `~/.harlo/plans/<MMDD>-<slug>.md`: each chunk with its task id and state, the full text of held chunks,
and your decisions. Update it on every ping. Queued tasks survive this session; held chunks exist only there. When the
work already has a plan file, continue from it and from the state of its tasks.

## 4. While leads run

After every launch and every ping, check again: is a lead slot free, and is there a question or an independent chunk that
can start? Start it, or say in one line why nothing can.

Leads ping this session; do not poll them. On each ping, follow the `delegate` skill's handling, with these differences:

- **A lead needs an answer:** answer it yourself through the ping's `reply:` line (`harlo task answer <id> "<text>"`,
  with `--machine <name>` for a task on another machine), unless it is critical (section 5).
  Check first what the user's words, the spec, the repo or a test say; when still unsure, have a fresh agent argue
  against your answer, then take the option that is easiest to undo. Log the decision. Start the answer with `From the
  tech lead, not the user:`, because a lead records replies as the user's words.
- **A lead hit a cap:** iteration cap: continue when the last handoffs show progress. Review cap with only a
  small, low-risk fix with a known solution left: allow one more round, once per task, as `pings.md` of the `delegate`
  skill says ("A build at its review cap"). Any other review cap, or no progress: more of the same will not help, so
  stop the task and delegate what is left as a new one that names the open findings and the old branch, with a different approach or a smaller cut. A failed check or an open blocking finding is fixed, never waved
  through: the lead's rule that only the user can accept one stands.
- **A chunk is done:** its reviewer judged that chunk alone. Check what it could not see: does it fit the other chunks
  and the overall goal, and does it change what later chunks must do? Correct a held chunk in the plan file and a
  queued one in its task files (goal, Done when, Done means). A chunk that already runs belongs to its lead: send the
  lead the correction and leave its files alone. Then land it, predecessors first:
  `bash ~/.claude/skills/delegate/land.sh <id>`. Landing is yours: it stays on local main and can be reverted until the
  push. It makes the change live wherever the user's setup links to the checkout, so look at what goes live first. A
  land that is refused (the user's uncommitted work, a conflict) changes nothing: have the lead fix a conflict, never
  move the user's work out of the way. Tell the user what landed; do not ask. Decide its follow-ups in the same turn,
  as `pings.md` of the `delegate` skill says ("Decide every follow-up yourself"). When the user says they land themselves,
  leave it to them.
- **You find a real defect:** delegate a fix that names what breaks, chained on that task. Chunks still queued on that
  task go after the fix instead; tell the lead of one that already runs. After two rounds on the same defect, change the
  approach.

After a landing, run the repo's full check on local main, in a temporary worktree so that the user's checkout stays
untouched: parallel chunks were each checked without the other. When it fails because of the landing, revert or fix it
first, then report. Ask the user to push only when it passes.

## 5. What goes to the user

Only what is critical. Judge the risk: what breaks if this is wrong, and how hard it is to undo. It is critical when
it cannot be undone, or when it reaches beyond the task folders and the local repo. These always are:

- pushing: say what is landed and checked, and what the push sets off;
- deleting or stopping what this work did not create, and changes to production or shared systems;
- credentials, logins, paid services, and messages in the user's name;
- the user's scope and agreed behaviour: changing it, dropping or failing a requirement, or two readings that give the
  user a different result where nothing in the repo or spec decides;
- an action a permission rule blocks, or that the user said to ask about;
- a critical problem you cannot resolve.

Everything else: decide, check, act, and list it under the decisions you made. When something you did causes harm and
has a clean undo, undo it first, then report. Batch what is ready to ask at the same time, with one recommendation each.

A question to the user holds back only the chunks that depend on it.

## Plan and progress

```text
T1 <title> [<areas>]
├── T2 <title> [<areas>]   after T1: <what it needs>
└── T3 <title> [<areas>]   after T1: <what it needs>
    T4 <title> [<areas>]   after T2, T3 are landed: <what it needs>
    T5 <title> [<areas>]   held until <T4 is landed | a push | my check of T4>: <what it needs>

Running:  T1
Queued:   T2, T3, T4
Held:     T5
Early research: <task ids, or "none: <why>">
```

After each ping, report briefly: what finished and how it was proven, what runs now, the decisions you made, and what
you need from the user. When everything is landed, close with the outcome against the user's original words, including
what was left out.
