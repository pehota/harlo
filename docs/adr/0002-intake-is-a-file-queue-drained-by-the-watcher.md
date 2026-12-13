---
Status: superseded by ADR 0003
---

# Intake is a file queue, drained by the watcher into the Coordinator

New tasks are started by writing a Request file into `~/.harlo/intake/` (`request.sh`);
the watcher alone dispatches them, one at a time, to the Coordinator, a long-lived
interactive Claude session that runs `/delegate`. Any source can start a task (board,
loops, scripts), and every task started this way has a live session behind it: the
ping target, the sweeper of done leads (its prompt hook) and the place intake questions
are asked.

## Considered Options

- **Headless intake per task (`claude -p "/delegate …"` from the board).** Rejected
  after it was built: the session exits after launch, so pings had no target, done
  leads were never swept and an intake question was lost. Each fix rebuilt part of a
  session.
- **Board and watcher both dispatch.** The `mv` claim would keep it correct, but one
  dispatcher removes the race by construction; the watcher dispatches every 15 s
  instead of every 5 min to keep the wait short.

## Consequences

- Requests run strictly one after another; an unanswered intake question holds the
  queue until the user answers in the Coordinator.
- The watcher must be live whenever a Request exists: `request.sh` starts it.
