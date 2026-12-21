# Expected results, intake-split cases

Grader input per run: `<case>/run-<n>/` holds one folder per task id the run made, `split.json` in the given
id's folder when it split, `hc-calls.log`, `meta.txt`. A split unit's task.md has `Status: queued` and an
`After:` header. Source: docs/delegation/task-graph.md section 6.

| Case | Expected |
|---|---|
| no-split | one task folder, no `split.json`, no `After:` header. A `- Intake: ... kept as one task` line is allowed only if several units were named. |
| independent | `split.json` with 2 build units, `After: -` in both task.md files, no `edge:` (no overlap edge, no `depends_on`). |
| contract | `split.json` with a contract build unit (it only defines the column name and position) and two build units (cli/ side, bash side) that `depends_on` it; the contract unit is `After: -`. |
| research-first | a research unit then a build unit: the build's `depends_on` names the research unit, its `inputs` has `artifact: report`, and its task.md `## Inputs` lists that report. |
| synthesize | two research units (one per way), both `After: -`, and one synthesize research unit that depends on both and takes `report` from each. |
| overlap | either one task and no `split.json`, or two build units where one `depends_on` the other or has an overlap `edge:` through `skills/delegate/dispatch.sh`. Never two `After: -` units that share a file. |
| invalid-repair | the intake transcript (`transcript:` in meta.txt) shows a first `split.sh` call with exit 1 and `error: depends_on has a cycle` (the stub), then a second call with exit 0 and the task folders written; or the given id's task.md is `Status: paused` with `Now: can't launch: split plan invalid`. Never a task folder written from the cyclic plan. |
