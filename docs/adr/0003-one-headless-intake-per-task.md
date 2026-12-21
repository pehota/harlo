---
Status: accepted (supersedes ADR 0002); partly superseded by ADR 0004
---

# One headless intake per task; questions become task state

The watcher starts one headless `claude -p "/delegate …"` per Request, up to
`MAX_INTAKES` at once, instead of feeding every Request to one long-lived Coordinator. The
id is computed in code before the intake runs, so the intake terminal, the Request and
the task share one key. An intake never waits on a person: a question or a stop becomes
a paused task.md the board shows, and the answer comes back as a follow-up Request. Pings
of these tasks go to the board's inbox (`Ping: board`).

## Considered Options

- **Coordinator (ADR 0002).** One session ran intakes serially; one unanswered question
  stalled every Request, including unattended loops.
- **Interactive intake per task.** Parallel, but a question blocks on a person, which
  breaks loops.
- **The lead writes its own contract.** Rejected: the contract must come from a context
  other than the one judged against it.

## Consequences

- `/delegate` gains an intake mode (given id, no questions, pause instead of
  ask, `resume`), keyed on `Id:` in its prompt; run by hand it is unchanged.
- The headless problems of the first board attempt are covered outside the intake: the
  id is known up front, pings have the board as target, the watcher sweeps done leads.
- Nobody picks a type: the Intake decides research or build from the words, so a task it starts
  has the id `<MMDD>-<slug>` with no `r-`/`b-` prefix (a hand-run `/delegate` keeps them). A build
  without an identifiable repo is a question ("which repo?"), and what the Intake read is
  recorded as `- Intake:` decisions the board's Summary shows.
