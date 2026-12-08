# b-1207-meeting-triage Triage step: proceed or call a meeting, for every delegated task
## Done means
| Done means | Proves | Check |
|---|---|---|
| The delegation test suites pass | nothing else broken | `bash run-tests.sh` |
| test-board.sh covers the four triage cases: Triage heading without Verdict past plan → `⚠ no triage`; with Verdict → no flag; legacy task.md without the heading → no flag; phase plan without Verdict → no flag | you can see which tasks skipped the check | `bash skills/delegate/test-board.sh` |
| board.sh on a fixture task folder (DELEGATIONS_DIR) with a Triage heading, no Verdict and phase past plan prints `⚠ no triage` on that card, in the warning colour with a tty, and no flag for the other three cases | you can see which tasks skipped the check | verifier: run board.sh against fixture task folders and observe the cards |
| A test asserts task-template.md has the `Meeting:` field and an empty `## Triage` heading | every task checks after planning | `bash run-tests.sh` plus verifier: the test fails when either line is removed from task-template.md |
| agents/lead.md has the triage step for research and build, the criteria (proceed by default, the two meeting triggers, complexity alone never), the `Meeting: auto \| yes \| no` handling, the build meeting flow (lensed researchers, evidence then rounds, cap 3, HOW not WHAT, Plan and Decisions I made updated), phase `meeting` with no start ping, and the done ping `meeting: <outcome>`; build tasks no longer say "no meeting" | every task checks and holds a meeting when needed | verifier: read agents/lead.md against decisions 1-9 |
| agents/researcher.md allows a build lead to spawn it with a lens for a meeting, still read-only; skills/delegate/SKILL.md sets `Meeting:` from the user's words (yes, no, else auto) | holds a meeting when needed | verifier: read both files against decisions 4, 7 and 8 |
| docs/delegation/build-tasks.md and tool-mapping.md (team and meetings) describe the triage and the build meeting flow so a cold reader can follow them; CLAUDE.md's board.sh line names the `⚠ no triage` flag if board behaviour text changed | every task checks after planning, you can see skips | verifier: cold read of the docs against decisions 1-10 |

