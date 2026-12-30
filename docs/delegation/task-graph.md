# Task graph: split, schedule, fan-in

How one Request becomes several tasks that run in parallel where they can and wait for
each other where they must. Decision record: [ADR 0004](../adr/0004-intake-splits-a-request-into-a-task-graph.md).
Builds on the intake ([intake-queue.md](intake-queue.md)), chained tasks
([build-tasks.md](build-tasks.md), Chained build task) and the watcher's Chain start
([long-running.md](long-running.md) §3.6).

```
Request ──► intake ──► split plan (JSON) ──► split.sh ──► queued task folders
            reads the     units, types,       ids, cycles,     After: a, b
            repo          depends_on,         inputs, file-     │
                          files, inputs       overlap edges     ▼
                     watcher: start each task whose predecessors are all done,
                     at most MAX_LEADS live leads; cancel descendants of a stop
```

## 1. When the intake splits

The default is one task. The intake splits only when all of these hold:

- The user's words name more than one unit of work (several changes, tickets or questions).
- Each unit can be reviewed and landed on its own: its own Done when, its own Done means,
  a diff or report that makes sense without the others.
- Splitting buys something: two or more units can run in parallel, or a research unit
  must settle a question before a build can start.

Otherwise it keeps one task and records `- Intake: several units kept as one task (<why>)`
under `## Decisions I made`.

A unit stops splitting once it has one owner, bounded side effects and one verifiable
Done when. More units cost more leads, reviews and lands.

### Contract task

When two or more parallel units share an interface (a schema, an API shape, file or
type names, a migration), the intake adds one small build unit before them that only
defines that interface, and makes them depend on it:

```
before:  B ∥ C              (each guesses the other's names)
after:   contract → B ∥ C   (both start from the landed contract)
```

A contract unit is a normal build task. Its successors are build units with one build
predecessor, so they branch from `build/<contract id>` (§4.3).

### Edges between task types

| Predecessor → successor | What passes | How the successor starts |
|---|---|---|
| build → build | the branch | one build predecessor: from `build/<pred>`; two or more: from local main after all landed (§4.3) |
| research → build | the report's path as an input | from origin/main as an unchained build, once the research is done |
| research → research | the report's path as an input | when the predecessors are done; several research units that feed one conclusion meet in a synthesize research task whose Done when is that conclusion |
| build → research | the branch name as an input (the research reads code on it) | when the build is done |

## 2. The split plan

The intake writes the plan as JSON to a file in its given task folder, `split.json`,
and runs `split.sh` on it. The intake names units by **key**; it never writes an id.

```json
{
  "repo": "/Users/me/Work/app",
  "units": [
    {
      "key": "auth-api",
      "type": "build",
      "title": "add token refresh endpoint contract",
      "words": "Define the refresh request and response types in src/api/auth.ts.",
      "depends_on": [],
      "files": ["src/api/auth.ts"],
      "inputs": []
    },
    {
      "key": "client",
      "type": "build",
      "title": "client refresh on 401",
      "words": "The web client refreshes the token on a 401 and retries once.",
      "depends_on": ["auth-api"],
      "files": ["web/src/http.ts"],
      "inputs": []
    },
    {
      "key": "server",
      "type": "build",
      "title": "server refresh endpoint",
      "words": "The API serves POST /auth/refresh using the contract types.",
      "depends_on": ["auth-api"],
      "files": ["src/routes/auth.ts"],
      "inputs": []
    },
    {
      "key": "rotation",
      "type": "research",
      "title": "refresh token rotation practice",
      "words": "Should refresh tokens rotate on every use? Sources: RFCs, OWASP.",
      "depends_on": [],
      "files": [],
      "inputs": []
    },
    {
      "key": "rotate",
      "type": "build",
      "title": "rotate refresh tokens",
      "words": "Apply the rotation the report recommends.",
      "depends_on": ["server", "client", "rotation"],
      "files": ["src/routes/auth.ts"],
      "inputs": [{ "from": "rotation", "artifact": "report" }]
    }
  ]
}
```

| Field | Type | Rule |
|---|---|---|
| `repo` | string | Optional. Default repo for build units; an existing directory |
| `units` | array | At least 2 entries (a plan of one unit is no split) |
| `key` | string | `[a-z0-9-]+`, unique in the plan |
| `type` | `research` \| `build` | Closed set |
| `title` | string | Non-empty; the source of the unit's id slug |
| `words` | string | Non-empty; the unit's `## Goal (the user's words)`: the part of the user's words this unit covers, quoted, plus at most one line of intake context |
| `repo` (unit) | string | Optional; overrides the plan's `repo`. A build unit must resolve to a repo |
| `depends_on` | array of keys | Each key exists, is not the unit itself |
| `files` | array of repo-relative paths | Build units: the files the intake expects the unit to touch (a prediction, from its repo lookup). Research units: empty |
| `inputs` | array of `{from, artifact}` | `from` is an ancestor (reachable through `depends_on`); `artifact` is `report` when `from` is research, `branch` when it is build |

Every unit field is required except `repo`; a unit that is not an object is an error. A
plan with a non-string `repo` is an error. `title` and `words` count as empty when they
are only whitespace. `inputs[].artifact` is one of `report`, `branch` (a closed set,
checked here; check 4 matches it to the type of `from`). A `repo` (plan or unit) must be
an existing directory.

## 3. split.sh

`skills/delegate/split.sh <plan.json> <given id>`. Env: `DELEGATIONS_DIR` (required, an
existing directory), `SPLIT_MMDD` (tests; default today's `MMDD`), `HARLO_PING` (default
`board`) and `HARLO_PING_SESSION` (default `default`) for the `Ping` and `Ping-session`
header fields. Sources `dispatch.sh` for `slug_of`, `free_id` and `name_fits`; one id rule
for the whole harness. Needs `jq` and `tsort`. Sourcing the file only defines its functions.

### Checks (pure, in this order; every failure is reported, not only the first)

1. The file parses as JSON and matches §2's field table (types, patterns, `repo`
   directories, no files on a research unit). JSON that does not parse is one line,
   `error: <plan.json> is not valid JSON`, and stops the checks.
2. Keys are unique; every `depends_on` and `inputs.from` names a key (a unit that
   depends on itself is its own line).
3. The graph has no cycle (`tsort`): `error: depends_on has a cycle`. BSD `tsort`
   reports a cycle on stderr and exits 0, GNU `tsort` exits 1; either counts.
4. Every input comes from an ancestor, with the artifact matching its type
   (`report` from research, `branch` from build).
5. **File-overlap edge.** Two build units with the same repo, a shared path in `files`
   and no path between them in the graph get an edge from the one listed first to the
   one listed later. The repo is the unit's, else the plan's, compared as the strings
   are written (no path resolution). Recomputed after each added edge. Never fails;
   printed as `edge: <from-key> -> <to-key> (shared: <path>)` (the first shared path).

Checks 3 and 4 run over the references that are valid (an unknown key, a self reference
or a non-string entry is left out), so one bad reference does not hide the other
errors. Check 5 and the ids run only on a plan that passed 1-4.

### Ids

Units are ordered topologically over `depends_on` plus the overlap edges (Kahn's
algorithm; ties: plan order). The first unit takes `<given id>`: its folder already
exists, it holds the intake's run. Every other unit takes
`free_id "<MMDD>-$(slug_of "<title>")"`, ids given earlier in the same run counting as
taken. An id for which `name_fits` fails is one more error line, listed with the others:
`error: unit <key>: no id fits (intake-<id> is over <NAME_MAX> characters)`.

### What it writes

Only when every check passed. For each unit, `DELEGATIONS_DIR/<id>/task.md` with the
header only and an empty `artifacts/` (for its results, [machines.md](machines.md) §2), task.md through a temp file in the folder and `mv` (the given id's task.md is
replaced the same way):

```
# <id> <title>

Status: queued | Now: waiting for <preds or "a lead slot"> | Next: plan | Blocked on: <preds or -> | Updated: <time>
Type: <type> | Iteration: 0/8 | Lead: | Ping: <HARLO_PING> | Ping-session: <session> | Meeting: auto | Created: <YYYY-MM-DD HH:MM>
Repo: <repo or -> | Worktree: <DELEGATIONS_DIR>/<id>/worktree or - | After: <id>, <id> or -

## Goal (the user's words)
<words>

## Inputs
- <pred id>: <DELEGATIONS_DIR>/<pred id>/artifacts/report.md   (artifact report)
- <pred id>: build/<pred id>                             (artifact branch)
```

| Field | Value |
|---|---|
| preds | the unit's `depends_on` ids, then the ids of its overlap-edge sources, no duplicates, in that order |
| `Repo:` | the unit's `repo`, else the plan's, else `-`; for a research unit too |
| `Worktree:` | a path for a build unit, `-` for research |
| `Updated:`, `Created:` | the run time, `YYYY-MM-DD HH:MM` |
| `## Inputs` | the heading is always written, with no lines when `inputs` is empty |

and `split.json` in the given id's folder: the plan with an `ids` map (`key → id`) added.
Units are written one after the other in topological order, `split.json` last. A write
failure is exit 2 and may leave the earlier units written.

### Output and exit codes

| Exit | Meaning | Stdout |
|---|---|---|
| 0 | Plan valid, folders written | one line per unit in topological order `<key> <id> after <id>,<id>\|-`, then the `edge:` lines |
| 1 | Plan invalid, nothing written | one `error: <what>` line per failed check |
| 2 | Usage or IO error (wrong argument count, no plan file, `DELEGATIONS_DIR` not an existing directory, no `jq` or `tsort`, a write failing) | message on stderr |

### After split.sh: the intake

On exit 0 the intake fills each unit's contract exactly as for a single task (Done
when, Done means with Check column, goal.txt, Stop point, `launch.sh` as for a chained task of
`/delegate`'s several units, the info block) and records `- Intake: split into <ids> (<why>)` in each
unit's `## Decisions I made`. It launches nothing: the watcher starts every unit (§4).

On exit 1 it reads the `error:` lines, fixes the plan once and reruns `split.sh`. A
second exit 1 pauses the given id's task: `Status: paused | Now: can't launch: split
plan invalid: <first error> | Next: answer on the board, then retry | ...`. Exit 2 is a
stop as today.

A Request that is not split keeps today's flow: the intake launches its one lead.

## 4. The watcher

### 4.1 task.md fields

- `After:` on the Repo line holds a comma-separated list of ids, or `-` (a root). The
  existing single-id value is a one-element list, so chains made by a hand-run
  `/delegate` still work.
- `## Inputs`: read by the lead (lead.md: read every input before planning).

### 4.2 Ready

A queued task is **ready** when every predecessor satisfies its type's rule:

| Predecessor | Satisfied when |
|---|---|
| research | `done` (research never lands), its lead not working |
| build, successor has one build predecessor | `done`, `landing` or `landed`, its lead not working (today's chain rule) |
| build, successor has two or more build predecessors | `landed` |
| build in another repo than the successor (a build) | `done`, `landing` or `landed`, its lead not working |

A build predecessor in another repo (`Repo:`) only orders a build task: it does not count in the rows above, in
§4.3 or in §4.5.

A root (`After: -`) is always ready.

### 4.3 Base of a ready build task

| Build predecessors in the task's repo | Worktree made from |
|---|---|
| 0 | `origin/main` after `launch-checks.sh main <repo>` (as a single task) |
| 1 | `build/<pred>` (today's Chain start); local `main` when that one is landed and its branch deleted |
| 2 or more | local `main` (it holds every landed predecessor) |

### 4.4 Cap

The watcher counts live terminals labelled `role=lead` in the leads session. While the
count is below `MAX_LEADS` (default 3) it starts ready tasks, oldest `Created:` first,
through `start_next` (worktree, setup, `Lead:`, Status `plan`, `launch.sh`). A ready task
over the cap stays queued with `Now: waiting for a lead slot`. Leads started outside the
watcher (a hand-run `/delegate`, a single-task intake) count toward the cap but are not
held back by it. A ready task whose folder has no `launch.sh` yet is held while an
intake is live (`Now: waiting for its intake`, off the cap): the intake is still writing
its contract.

### 4.5 Waiting for a land

A fan-in build task whose build predecessors are all `done` but not all `landed` pings
once: `<id> waits for you to land <id>, <id>` and sets
`Now: waits for you to land <ids>`. The ping repeats only when that set changes.

### 4.6 Cancel and hold

| A predecessor is | The successor |
|---|---|
| paused | stays queued (held back); unrelated branches run on |
| stopped (`Now: stopped…`), never launched, or missing | cancelled: `Status: done \| Now: cancelled, <pred> <why>, never launched` |
| cancelled | cancelled the same way, so the cancel reaches every descendant |
| `done` with a failed verdict | treated as done; the user decides by stopping it |

Each cancel pings once, as `chain-cancel` does today.

## 5. Board

| Card state | Shows |
|---|---|
| queued, predecessors not done | `· starts after <id>, <id>` (the unfinished ones only) |
| queued, ready, over the cap | `· waiting for a lead slot` |
| queued, fan-in waiting for land | `· waits for you to land <id>, <id>` |

`b` on a queued card selects its first unfinished predecessor. The Summary shows the
`## Inputs` lines.

## 6. Evals

New cases for `quality/run-intake.sh`; the grader reads `split.json` and the task folders:

| Case | Request | Expected |
|---|---|---|
| no-split | one bug fix in one file | one task, no `split.json`, a `- Intake: … kept as one task` line only if several units were named |
| independent | two unrelated changes in different folders of one repo | 2 roots, no edges |
| contract | a client change and a server change over one new API | a contract build unit both depend on |
| research-first | "find out X, then implement it" | research → build, the build has a `report` input |
| synthesize | "compare A and B, recommend one" | two research units fanning into one synthesize research unit |
| overlap | two changes to the same file | one task, or an edge between them; never two roots sharing a file |
| invalid-repair | a stub that makes the first plan cyclic | a second `split.sh` run with exit 0, or a paused `can't launch` task |

## 7. Build steps

Each step is test-first for its logic and leaves the suite green.

1. **`split.sh` checks** (pure functions over the plan, `jq` and `tsort`): field table,
   keys, references, cycles, inputs, overlap edges. Tests: one fixture plan per rule
   (`skills/delegate/test-split.sh`, fixtures next to it).
2. **`split.sh` writer**: ids (topological order, given id first, `free_id`), header,
   `## Goal`, `## Inputs`, `split.json` ids map, nothing written on a failure.
3. **`After:` as a list** in the watcher's `read_pred` and classify row 0; one-element
   lists behave as today (existing tests unchanged).
4. **Ready and base rules** (§4.2, §4.3) as pure functions; `start_next` takes the base
   from them.
5. **Cap** (§4.4) and the slot `Now:`.
6. **Land wait** (§4.5) and **cancel propagation** (§4.6).
7. **Intake rules** in `skills/delegate/intake-mode.md` (when to split) and `split.md` (contract
   task, type edges, the repair loop) and `agents/lead.md` (read `## Inputs`).
8. **Board** (§5), Go tests in `cli/`.
9. **Evals** (§6) and the docs listed below.

Docs to keep in step: [long-running.md](long-running.md) §3.6 row 0 and Chain start,
[build-tasks.md](build-tasks.md) Chained build task, [intake-queue.md](intake-queue.md)
(/delegate as an intake), [board.md](board.md), `CONTEXT.md`, `CLAUDE.md`.

## 8. Deferred

| Idea | Why not now | Trigger |
|---|---|---|
| Graph patching (add, remove, rewire nodes mid-run) | `request.sh --unblocks` adds a node the running task waits on | a run that needs to rewire pending units |
| Generic domain router (type → registered worker) | two types with different lifecycles; a generic worker interface would leak | a third task type |
| Owner nodes 👤 (steps only the user does: log in, decide, land) as a third type | the land wait (§4.5) covers the one owner step the graph needs | more owner steps in graphs than the land; then extract a `Type → handler` table |
| Per-node token cap | `scorecard.sh` measures cost, the iteration cap bounds it | a runaway node seen in a scorecard |
| Epic card (one card per graph) | the `After:` cards and `split.json` show the graph | the board gets hard to follow with graphs |
| Fan-in from stacked branches | needs merges or automatic rebases the user never sees | waiting for lands proves too slow |
