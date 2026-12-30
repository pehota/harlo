# Task state lives with its lead, readers pull it

A task's folder (`task.md`, `checks.md`, `artifacts/`, `worktree/`) lives only on the
machine that runs its lead. The Board and the Coordinator read it there on demand
(`hc exec --on <machine>`); nothing copies or syncs it. The lead writes its state for
hours, unattended, through Claude's local file tools, and `task.md` is its memory
across handoffs, so a network drop must hurt the readers (a stale or offline card),
never the writer.

## Considered Options

- **State on the Coordinator's machine, lead writes over a mount or sync.** Rejected:
  the worktree must sit with the lead anyway, so a task splits over two machines; a
  network drop or a sleeping hub stalls every remote lead with nobody watching.
- **Lead pushes reports, the Coordinator keeps the state.** Rejected: the lead still
  keeps `task.md` locally, so there are two copies; `hc send` is a best-effort paste
  into a chat with no retry, so one lost report leaves the hub wrong for good; making
  it reliable means building a queue, a daemon and a store.

## Consequences

- Pings stay push but are only a doorbell; the truth is whatever the next pull reads.
- A task is named across machines by its address `<machine>/<id>`.
- Deferred: refresh the Board on herdr-core events (`hc events`, `doc.set`) instead of
  a fixed tick; copy finished, immutable results to the hub if remote reads prove slow.
