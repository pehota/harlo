# /delegate: split (headless intake)

`<skill folder>` is the folder this file is in. The split decision comes first, before any worktree: a split makes
none (the watcher's start of each unit does). Follow [docs/delegation/task-graph.md](../../docs/delegation/task-graph.md) §1-3:

- **Contract task**: when two or more parallel units share an interface (a schema, an API shape, file or type
  names, a migration), add one small build unit that only defines it, and make them depend on it.
- **Edges** (`depends_on`, and `inputs` for what passes): build to build passes the branch (`inputs` artifact
  `branch`); research to build and research to research pass the report, `artifacts/report.md` (artifact `report`); build to research
  passes the branch the research reads. Several research units that feed one conclusion meet in one synthesize
  research unit.
- **The plan**: write `split.json` in the given id's task folder: `repo` and `units` (at least 2), each unit with
  `key` (`[a-z0-9-]+`, never an id), `type`, `title`, `words` (the part of the user's words the unit covers, plus
  at most one line of context), `depends_on` (keys), `files` (the repo-relative paths a build unit will touch,
  from your repo lookup; none for research) and `inputs` (`{from, artifact}`, `from` an ancestor). Then run, with
  `DELEGATIONS_DIR` set to the resolved delegations folder (`HARLO_SPLIT` overrides the script path, so the eval
  runner can swap in a stub):

  ```
  bash "${HARLO_SPLIT:-<skill folder>/split.sh}" "<delegations folder>/<id>/split.json" <id>
  ```
- **Exit 0**: it printed `<key> <id> after <ids>|-` per unit and `edge:` lines, and wrote each unit's task.md
  header (`Status: queued`, `After:`, `## Goal`, `## Inputs`); the first unit in topological order has the given id.
  Fill each unit's contract as SKILL.md steps 4-5 say, one `intake.sh update <unit id>` per unit (stdin: Done when,
  Done means with the Check column, findings, decisions): it keeps split.sh's header, writes the rest of the
  template, goal.txt and the Stop point (chained after one build predecessor in its repo), lints the table, writes
  `launch.sh` last (the watcher holds a unit that has none, `Now: waiting for its intake`, while an intake is live;
  with no live intake it is a failed start) and prints the unit's info block. A repo setup the repo docs name (its
  CLAUDE.md declares none) goes in with `--setup "<cmd>"`. Record `- Intake: split into <ids> (<why>)` under each
  unit's `## Decisions I made`. Launch nothing (no `start`) and set no Status: the watcher starts every unit once
  its predecessors are done, at most `MAX_LEADS` at a time. Print one info block per unit.
- **Exit 1**: one `error:` line per failure, nothing written. Fix the plan from those lines once and rerun. A
  second exit 1: pause the given id and end:
  `intake.sh new <id> --type <type> --pause "can't launch: split plan invalid: <first error>" --next "answer on the board, then retry"`
  (stdin: title and Goal).
- **Exit 2** (usage or write error): a stop, as in intake-mode.md.
