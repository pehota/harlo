---
Status: accepted (supersedes part of ADR 0003)
---

# The intake may split a Request into a task graph; code owns the graph

An intake that reads a Request naming work too big or too mixed for one lead may split it
into units. It emits a **split plan**, a JSON list of units with their type, dependencies,
the files each touches and the inputs each needs. `split.sh` checks the plan in code
(ids, cycles, unknown references, inputs made upstream, a dependency added where two
otherwise unordered units touch one file), computes every id and writes one queued task
folder per unit. The watcher starts a queued task once all of its predecessors are done,
with at most `MAX_LEADS` leads live at once. The model proposes the graph; code decides
whether it is valid and when each node runs. The default stays one task: a Request is
split only when each unit can be reviewed and landed on its own.

This replaces two rules of ADR 0003: "one task per Request" (now: one task or one
graph per Request) and "an intake never invents an id" (still true: the intake names
units by key, `split.sh` computes their ids with the dispatcher's `slug_of` and
`free_id`). One headless intake per Request, questions as task state and the board as
ping target stay as ADR 0003 says.

The approach follows an external DAG orchestrator design note: a structured-output
planner paired with a deterministic validator and scheduler, contract nodes before
fan-out, and escalation of only the blocked subgraph.

## Considered Options

- **No split; one lead per Request.** Kept as the default. A Request naming several
  independent changes then runs serially in one worktree and one review.
- **The lead splits its own task mid-run.** Rejected: a split after a lead started
  wastes that lead's context, and the graph would be written by the context judged
  against it.
- **The intake writes the graph and the ids itself.** Rejected: cycle checks, id
  clashes and reference checks are deterministic and belong in tested code.
- **Fan-in from stacked branches** (the watcher rebases B and C onto a temporary base for
  D). Rejected: it adds merge machinery and conflicts the user never sees. A task with
  two or more build predecessors waits until they are landed on local main and branches
  from main; the user's land is the barrier.
- **A generic domain router** (job type mapped to a registered worker). Rejected while
  harlo has two task types with different lifecycles (worktree, checks and land versus
  sources and report).

## Consequences

- `After:` holds a list of task ids. A queued task with `After: -` is a root of a graph
  and starts under the same cap.
- A task with one build predecessor keeps the existing chain rule: it branches from
  `build/<pred>` once the predecessor is done. Two or more build predecessors: it waits
  for all of them to be landed and branches from local main; the watcher pings once
  that it waits for the user's land.
- A research predecessor passes its `report.md` path as an input to its successor's
  task.md. Research units that feed one conclusion meet in a synthesize research task.
- A predecessor stopped, never launched or cancelled cancels its descendants
  transitively; a paused predecessor only holds them back, and unrelated branches run on.
- An invalid plan gets one repair attempt by the intake, then the task pauses as
  `can't launch`.
- Deferred: graph patching after the split (`request.sh --unblocks` already adds a
  node), a per-node token cap, an epic card, owner nodes as a third task type (the
  trigger for turning the `Type:` branches into a type-to-handler table).
