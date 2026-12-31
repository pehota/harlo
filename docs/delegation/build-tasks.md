# Build tasks: a lead that changes code in a repo

Design doc. **Decided 2026-12-05, being built (§12).** Scope: Claude Code + hc only. Builds on
the research harness (`/delegate`, `agents/lead.md`, `delegation-watch.sh`) and on the
research report `~/.harlo/delegations/r-1204-build-task-roles-2/report.md`.
Supersedes the build sketch in [tool-mapping.md §5](tool-mapping.md) where they differ.

---

## 1. TL;DR

1. **`/delegate build: <his words>`** starts a build lead the same way as a research lead: no
   approval step, one info block (Done when + Done means with the check for each row), stop line.
2. **Worktree by default,** one per task, on branch `build/<id>` from `origin/main`, fetched first (the main checkout is not touched),
   unless the repo's or his instructions say otherwise. Optimised for parallel runs.
3. **Stops when all changes are committed** on that branch (one commit per logical bundle), rebased onto local main, working tree clean. He lands it on main with `land.sh` (§9) and pushes.
   Prod verification is a separate flow, later (§10).
4. **dod's quality parts are ported into the harness,** not called as a plugin: Done when / Done
   means with Proves (already in), a **check runner** that runs every row's command and binds the
   result to the diff hash, and a fresh **reviewer** role. The rest of dod is not ported (§5).
5. **No endless polish.** Only a finding that names what breaks causes work. Round 2 re-checks
   only round 1's blocking findings. Max 2 fix rounds. Polish is listed in task.md, default skip,
   and the done ping shows only its count (§6).

---

## 2. Decisions

| # | Decision | Why |
|---|---|---|
| B1 | Stop point: all changes committed on `build/<id>` (one commit per logical bundle, his commit rule), rebased onto current `main`, working tree clean. Push and prod checks are his; he lands on local main by asking his session "land <id>", which runs `land.sh` (§9). | His words (2026-12-05): "the build initially could also stop at the commit". Push = deploy stays his. |
| B2 | Worktree by default unless the repo's CLAUDE.md / docs or his instructions say otherwise. Path `~/.harlo/delegations/<id>/worktree`, branch `build/<id>`, created by `/delegate` before the launch from `origin/main`, after `launch-checks.sh main` fetched it (`git fetch origin main`; the main checkout is not touched; §9). The lead's cwd is this worktree (§9). | He optimises for parallel runs; two leads on one checkout collide. Outside the repo so no ignored folder appears in it. Nested in the task folder so one path holds a task's state; the watcher's spin check skips it, so its file scan stays small. As the cwd, the repo's own settings, hooks, skills, agents and CLAUDE.md load natively for the lead and every subagent. |
| B3 | Port dod's quality-ensuring parts into the harness (§5); do not depend on the dod plugin. | His call: the quality parts belong to the harness. |
| B4 | Polish rules (§6): breaks test, blocking-only fixes, round 2 judges only what changed, cap 2, diff-only scope, polish default skip. | His constant pain: endless advisory and polish fixes (sessions: [appendix-raw-findings.md](appendix-raw-findings.md) row 233, "review rounds generate advisory floods he must approve"). |
| B5 | The /goal stays the outer loop. Its Done means requires the check runner's result line with the current diff hash and a reviewer PASS whose `Reviewed: <commit>` is the branch's final commit, both quoted. | /goal keeps the lead going; code proves what code can (his "determinism first"). |
| B6 | Every /goal condition is an end state, never an order of steps. | A real run looped at its exit on an ordering clause (fixed in `2a23811`). |
| B7 | The check runner runs each distinct command once; rows with an identical command string share the first row's result, exit code and output (§5). | Evidence: the runner repeated identical commands, 12 suite runs (6.3 min) in b-1207-land-and-launch. |
| B8 | `/delegate` lints the Done means table of a build task after writing task.md and before the launch (`run-checks.sh --lint`, §5): deterministic and static (it reads the table text, runs nothing, probes nothing), so a broken table is fixed in the same turn and never reaches a lead. A script that hides a rewrite behind its name (`pnpm lint` running `eslint --fix`) is a known gap. | Evidence: b-1207-meeting-triage (a prose row ran as a command, exit 127), b-1207-netapp-axios-cve (`pnpm lint` rewrote 6 files; an inline script row), b-1207-land-and-launch (same command in 4 rows). Each cost a lead round to find. |
| B9 | After a commit that leaves `run-checks.sh --hash` unchanged, earlier results stay valid: `run-checks.sh` reuses them, and `--git-rows` (§5) re-runs only the rows whose command reads git history. | Evidence: the runner re-ran every check after a commit that changed nothing, 0.5-1.9 min per build (cost analysis of 34 delegations, 2026-12-07/08). |
| B10 | A build is checked twice (§5.1): scoped checks the lead picks from the diff run with the Done means rows, and the repo's full check must pass on the final code. No tool discovers a repo's checks. | His decision (2026-12-10): checks that prove the diff are cheap and run after every change; the lead picks the full check from the repo (§5.1; `## Full check` in task.md; a repo's `## Verify` in its CLAUDE.md, when present, overrides it), and its pass is reused while the diff hash stays the same. Fixed lint/typecheck/test fallback removed: it missed checks (a frontend with no typecheck script), and a required `## Verify` is setup and upkeep per repo. |
| B11 | Two rules are fixed: every check passes on the final code, and a fresh reviewer who wrote none of it passes that same commit. The path there (steps, order, roles, what runs in parallel) is the lead's, matched to the risk it writes in the triage (§4.1). | A strong finish proves the result whatever the path was; a fixed path costs helpers and time on small changes and proves nothing more. |

---

## 3. Roles

| Role | File | Does | Never |
|---|---|---|---|
| lead | `agents/lead.md` (build section) | Plans, writes the triage, chairs a meeting when the triage says so, chooses the path and spawns roles, may make a small edit itself (logged in findings.md), writes the scoped checks, runs the check runner and the full check, commits, rebases, pings | Judges its own work; pushes; touches his main checkout |
| researcher | [`agents/researcher.md`](../../agents/researcher.md), sonnet, read-only | Build meetings only: attends with a lens (e.g. "argue from the ops angle"), reads the repo and its docs, returns sourced claims (`path:line` or doc reference), then takes turns | Gives verdicts; edits; attends as a judge |
| implementor | [`agents/implementor.md`](../../agents/implementor.md), sonnet, `disallowedTools: Agent, Skill` (a specifier entry such as `Bash(git push:*)` removes the whole Bash tool from a subagent, so Bash stays allowed); never committing or pushing is steered in its prompt, the hard push fence is the git push fence in the build launch line's env (§11 q1) | Edits code in the worktree for one plan step or one blocking-findings list; follows the repo's conventions and `skills/delegate/house-rules.md`, test-first for logic; runs only the focused tests of what it changes, never the whole suite and never waiting on another process's suite (it reads checks.md and full.md); returns files changed, what it ran, what it could not do | Commits, pushes, reviews its own work, applies polish, edits outside the worktree |
| reviewer | [`agents/reviewer.md`](../../agents/reviewer.md), opus, `disallowedTools: Edit, Write, NotebookEdit, Agent, Skill` | Fresh context; reads only Goal (the user's words), Done when and Done means from task.md; reads `skills/delegate/house-rules.md` (a broken House rule is a finding, blocking only when it names what breaks); reviews the diff from `merge-base HEAD main` (local main) plus untracked files; judges new tests against the house rules; treats a missing or focused-only full check as a gap (§5.1); runs only the tests for what it reviews (never the whole suite, never waiting on another's; it reads checks.md and full.md); labels findings blocking (names what breaks; scope creep, a change the user's words do not ask for even when a Done means row covers it, and gaps are blocking), polish, or follow-up (untouched code); round 2 reconfirms the round-1 blocking list and judges what changed since round 1; returns `Reviewed: <commit>` and `Verdict: PASS\|FAIL` | Edits, runs fixes, reviews code outside the diff |
| verifier | [`agents/verifier.md`](../../agents/verifier.md), sonnet, `disallowedTools: Edit, Write, NotebookEdit, Agent, Skill` | Checks the `verifier:` Done-means rows the lead names by exercising the behaviour on the local target (app, CLI, browser via Chrome DevTools MCP); runs no tests and never the whole suite or waits on one; returns per row what it did, what it observed and met/not met (PROXY); cleans up what it started; scratch files go in the task folder, not the worktree (they would change the diff hash) | Edits; reports a local check as more than `PROXY` |

No role runs the whole suite or waits for another task's: each role file says what it may run.

An implementor's turn has ended before a reviewer judges its work, as in his rules ("kill finished
implementors before verifying").

---

## 4. Flow

```mermaid
flowchart TD
  A["/delegate build: his words"] --> B["skill: Done when + Done means<br/>(Proves + Check per row), worktree plan"]
  B --> W["skill: trust checks (delegations folder, repo), fetch origin/main, worktree build/id from origin/main, repo scan"]
  W --> C["launch lead in the worktree (Status launching until its terminal is up, then plan), check it works, print info block"]
  C --> R["lead: plan and triage: the risk and the path it chose"]
  R --> E["change the code: implementors, or a small edit by the lead"]
  E --> S["lead: runs the touched project's granular scripts, adds them to Scoped checks"]
  S -->|one fails| E
  S --> G["verifier: rows without a command (PROXY)"]
  G --> K["lead: commit, rebase onto local main"]
  K --> FU["one full run on that commit: run-checks.sh --full, then the check runner"]
  K --> H["reviewer (fresh): diff vs Done when / Done means, a check gap is blocking"]
  FU -->|failing on main| U["need-you ping"]
  FU -->|broken by the change| E
  H -->|blocking, rounds left| E
  H -->|no blocking| N["PASS: Reviewed commit = the branch's final commit"]
  FU --> N
  N --> L["done ping"]
  L --> M["he asks his session: land id; land.sh puts build/id and main in one line, removes the worktree: landed"]
```

The order in the diagram is the usual one, not a rule: only its end is fixed (B11). Before the first role, every task (build and research) passes the triage (§4.1). When the triage says `meeting`, the build meeting (§4.2) comes before the change; the flow above is unchanged otherwise.

Phases for self-handoff (long-running.md D1, D14): plan, meeting (only if the triage asks for one), implement, check, commit, review. They name what the lead is doing for the board and the handoff; it may repeat or overlap them. At each phase boundary the lead runs `context-used.sh` and hands off only when its context is at or above the threshold or the check fails; otherwise it carries on into the next phase itself.

| Phase | Runs (no handoff inside a phase, so loops use no iterations) |
|---|---|
| plan | plan steps covering every Done means row (the worktree and repo setup exist already, §9) |
| meeting | only when the triage verdict is `meeting` (§4.2): lensed researchers, then rounds; the outcome goes into the Plan. No start ping |
| implement | the change, by implementors (two at once only on different files) or, for a small edit, by the lead; each implementor's return is logged in findings.md when it arrives |
| check | the touched project's granular scripts as the lead goes, added to `## Scoped checks`; once committed and rebased, the full check, then the check runner (Done means rows and scoped rows, §5.1); a verifier for the `verifier:` rows. Max 2 fix attempts per failing row or part, then need-you |
| commit | one commit per logical bundle, fixes as new plain commits, rebase onto local main; before the last review |
| review | a fresh reviewer (§6). Max 2 rounds plus the user change rounds and at most one tech lead round. Before the last round every check already passes, because a fix after it could not be reviewed any more. Any commit or rebase after a PASS needs a new review. Then `git status` is empty, both fixed rules hold and their lines are quoted, also those an earlier lead produced (the /goal evaluator reads only the current conversation), Status: done, done ping |

How the lead runs its steps (lead.md, "Batching and turn ends"): every request re-reads the whole context (about 115k tokens), so steps that do not depend on each other's results go out as parallel tool calls in one request (the Status or findings write, the subagent spawn, the background check and a ping; a write the next step must read, such as the Status line, may go first). Every bookkeeping rule stays; only the batching changes. After launching background work with nothing to say, the lead ends the turn without a summary request. Agent calls run in the background by default (no `run_in_background`: "Async agent launched", the result comes in a later turn). A blocking subagent call, made by passing `run_in_background: false` explicitly, is used when nothing else runs beside it (a single implementor step, a role whose result the next step needs); when other work runs beside it (several researchers, the full check beside the reviewer), everything launches in one request, with the Agent calls in the background (the default). Evidence: run-cost.md Q6.

Status phases of a build task: `launching` (task.md written, the lead's terminal not up yet: the board shows `… setting up` in Plan, `⧗ setup stuck → check /delegate` after 15 min; the watcher skips it), then `plan` and the phases above, then `done` (the lead's commit is ready; a build waits in Needs you as `✓ → L land`, never hidden), then `landing` (written only by `land.sh` before its rebase; an interrupted land waits in Needs you as magenta `✓ → land: rerun to finish`, never hidden), then `landed` (written by `land.sh`, or by `pr.sh` after a merge; Done column, hidden after 3 days). A build delivered by a pull request goes `done`, `pr`, `landed` instead ([pull-requests.md](pull-requests.md)). `done`, `landing` and `landed` all count as finished for the watcher, the chain and the done-lead sweep. A task that never launched, was declined or was stopped is `done` with that in Now and stays in Done as dim `✗ <Now up to its first comma>` (e.g. `✗ declined`): there is nothing to land.

**Who writes task.md.** The `/delegate` intake writes it once, the lead edits it with the Edit tool (by absolute path), its hook `lead-hooks.sh status` corrects a wrong `pr` ([pull-requests.md](pull-requests.md) §2), and three scripts rewrite fields: the watcher (the Status line of a chained task, and `Lead:` when it starts one), `land.sh` (Status `landing`, `landed`, and the restore after a conflict) and `pr.sh` (Status `pr`, `landed`, back to `done`, `Lead:`, and the lines `PR:` and `PR round:`, see [pull-requests.md](pull-requests.md)). Every writer of the Status is also caught in the task's `timeline.log` ([long-running.md](long-running.md) §3.8). All three scripts go through the one helper `skills/delegate/task-field.sh` (`set <task.md> <field> <value>`, `set-line <task.md> <field> <line> [<old line>]`, the old line as a condition: it writes only while that line is still there, `put-line` to replace or insert a line, `drop-line`, and `batch <task.md> <operation>...` for several of these at once, all or none, which `pr.sh` uses where one state change is several writes): it takes `task.md.lock` (a `mkdir` lock; a dead holder's lock is taken over; after `TASK_FIELD_WAIT_SEC`, default 10, tenths of a second allowed, it exits 1 and writes nothing), copies task.md in the same folder, edits the copy and `mv`s it over task.md, so a reader sees the old or the new file, never half of one, and two scripts never overwrite each other's change. A writer that cannot write stops loudly: `land.sh` refuses before its rebase, the watcher pings instead of launching a chained lead. The lock only holds the scripts against each other: the Edit tool does not take it. **Why `mv`, not the watcher's earlier `cat tmp > task.md`:** that in-place write was not deliberate. Its commit (`6a1eff9`, the chained-task start) and the docs give no reason, and nothing relies on task.md keeping its inode: the board (`cli/`) and every script open task.md by path on each read, nothing tails or watches it (no `tail -f`, no fswatch), `hc` never opens it, and the Edit tool's change check goes by path and content. The in-place write only made the watcher the one writer that truncated the file before refilling it.

### 4.1 Triage (both task types)

The last step of the plan phase, before the lead spawns its first role: it writes a `## Triage` block into task.md, exactly four lines.

```
Risk: low | high — <what breaks if this is wrong, how hard it is to undo>, so <the path you chose>
Expertise: <area>, <area>, ...
Open design choices with no check to settle them: <list or ->
Verdict: proceed | meeting — <why>
```

Criteria. The default is `proceed`. The verdict is `meeting` only when (a) the task needs two or more kinds of expertise whose answers affect each other, or (b) there are two or more workable designs and no check or source settles the choice. High risk alone never triggers a meeting: it asks for more checking, not for a debate. The Risk line shows him why the lead took a short or a long path; the reviewer does not read it.

`Meeting: auto | yes | no` sits on the `Type:` line of task.md (`/delegate` fills it from his words; default `auto`). `Created: <YYYY-MM-DD HH:MM>` ends the same line (`/delegate` writes the current time with the task file); the board's total time counts from it.

| Meeting | Effect |
|---|---|
| `auto` | the triage decides, as above |
| `yes` | a meeting is held whatever the triage says (he asked for one) |
| `no` | no triage; the lead writes `Verdict: proceed — Meeting: no` (he said not to hold one) |

The board flags a task whose `## Triage` block has no `Verdict:` line once its phase is past plan: a yellow `⚠ no triage` on the card's row 1 (unless the task is dead, crashed, paused or prompt). A task without a `## Triage` heading (made before the triage existed) is never flagged.

### 4.2 Build meeting

A meeting decides HOW (design, approach), never WHAT (scope). A scope, product or breaking-change question stays a need-you ping.

```mermaid
flowchart LR
  T["triage: Verdict meeting<br/>(or Meeting: yes)"] --> E["evidence: one researcher per lens<br/>reads repo + docs, sourced claims"]
  E --> F["lead copies claims to Findings [c1]..[cN]"]
  F --> R["rounds, cap 3<br/>(meeting.md, lead chairs)"]
  R --> D["lead decides"]
  D --> P["outcome into Plan +<br/>Decisions I made with dissent"]
  P --> I["implement"]
```

- **Attendees** are researchers (no new role), each briefed with a lens, read-only, on the repo and its docs. Judges (reviewer, verifier) never attend, so their later verdicts stay independent.
- **Evidence first.** One researcher per lens returns sourced claims; the lead copies them into `findings.md` (next to task.md) as [c1]..[cN].
- **Rounds** run as in [tool-mapping.md](tool-mapping.md) "Team and meetings": same `meeting.md` header and format, round cap 3, same stop and decide rules. The lead chairs and decides.
- **Outcome.** The lead updates the Plan with it and logs it under "Decisions I made", with any dissent (who, why). Then implement starts.
- **Status and pings.** The lead sets `Status:` and the hc label `phase=meeting`, so the board shows it under Doing. No ping when a meeting starts. The done ping gains `meeting: <one-line outcome>.` (left out when no meeting was held).

**Task file fields (build).** A line below the `Type:` line, `Repo: <path> | Worktree: <path>`
(`-` for research; `/delegate` fills both for a build). Its own line, so
`header_field` (in `handoff-gate.sh`, used by the watcher and the hooks; reads only the `Type:` line) is unaffected. The Done means table adds a
`Check` column; research tables keep two columns.

**Chained build task.** The user named several units that overlap, so `/delegate` made one task each and chained them ([tool-mapping.md](tool-mapping.md), `/delegate` skill, Several units; spec: [task-graph.md](task-graph.md)). A later task has `After: <ids>` on its `Repo:` line (`Repo: <path> | Worktree: <path> | After: <ids>`: a comma list of predecessor ids, or `-` for a root), `Status: queued`, an empty `Lead:` and no worktree yet; `launch.sh` in its folder holds the repo setup and launch line; it `cd`s into the task's worktree first, so the setup runs there, not in the watcher's cwd. The watcher makes the worktree and starts the lead once every predecessor is ready ([long-running.md](long-running.md) §3.6, Chain start): a research predecessor when done, a build one when done or landing, and for a fan-in (2 or more build predecessors in its repo) landed. The worktree starts from `origin/main` (no build predecessor), `build/<pred>` (one) or local `main` (2 or more), counting only build predecessors in its repo; a research predecessor's report path is added to the task's `## Inputs`. A stopped, cancelled or never launched predecessor cancels the task; a paused one holds it. At most `MAX_LEADS` (3) leads are live at once, a ready task over that waits (`Now: waiting for a lead slot`). A fan-in waits with `Now: waits for you to land <ids>` and one ping until the user lands them. Its goal and stop point say `rebased onto build/<pred id>` (one build predecessor in its repo) instead of `rebased onto local main`.

**Handoffs row (build).** Same six columns by position, since the no-progress check (the lead's,
and `handoff-gate.sh` at the successor launch, [long-running.md](long-running.md) §3.5)
compares columns 4-6: count of `Verdict:` lines in task.md, the `run-checks.sh --hash` value, and
the hash of `checks.md` and `meeting.md` together
(`cat checks.md meeting.md 2>/dev/null | shasum | cut -c1-12`; a missing file is skipped, `-` if
neither exists). Each phase changes at least one: implement the diff hash, check checks.md,
review the verdict count, meeting meeting.md.

**Launch label.** The handoff and Restart lines carry `--label type=<Type>` (`type=build` for a
build).

---

## 5. Ported from dod

| dod part | Ported as | Notes |
|---|---|---|
| `works_when` + requirements with `proves` | Done when + Done means table with Proves (in since `d5fcf92`) | Build rows add a **Check** column (below) |
| Check commands with expected exit | **Check column** per Done-means row: a shell command (pass = exit 0) or `verifier: <what to observe>` | `/delegate` derives commands from the repo (package.json scripts, Makefile, test runner, CLAUDE.md); a row it cannot derive is a verifier row. The Done means rows are the user's properties; what proves the diff itself is the lead's `## Scoped checks` (§5.1) |
| Check runner (`dod.sh` cache-get/set, result-write) | `skills/delegate/run-checks.sh <task dir> <worktree>`: reads the first table under `## Done means` in task.md, finds the `Check` and `Done means` columns by header name (case-insensitive), unescapes `\|`, strips surrounding backticks. Runs each command row with `bash -c` in the worktree (pass = exit 0), all rows even after a failure; rows with an identical command string run it once and share the first row's result, exit code and output (counted and listed like any row); a `verifier:` row is not run; a command that already passed at this diff hash is reused, not run (§5.1); the lines of the `## Scoped checks` section of task.md run after the Done means rows, each as a row labelled `scoped: <reason>` (§5.1). Writes `checks.md` in the task folder (time, `diff <hash12>`, table `Done means \| Check \| Result \| Exit`, last 20 output lines of each failed row). Prints one line `checks: <passed>/<command rows> pass, <v> verifier @ diff <hash12>` | Exit 0 all command rows pass, 1 any fails, 2 usage, parse or git error. No table, no Check column, no rows, or an empty Check or Done means cell is exit 2: a build task must have checks. Bash, pure parsing functions, TDD (`test-run-checks.sh`). Reuse (§5.1): no other cache |
| Git-rows rerun (new, no dod part) | `run-checks.sh --git-rows <task dir> <worktree>`: runs only the command rows whose command contains `git ` (the dedupe still applies). Every other row keeps Result and Exit from `<task dir>/checks.md`, matched by row number with an equal Check cell. Writes `checks.md` as usual, its header noting `git rows only, other rows kept from diff <h>`. Prints `checks: <p>/<m> pass, <v> verifier @ diff <hash12> (git rows only)`, p counting the kept passes. **Decision 5 (B9)**: the user approved this reinterpretation of his rule "re-verify the committed HEAD after hooks": after the commit, if `run-checks.sh --hash` is unchanged, re-run only the rows whose command reads git history (contains `git `); every other row keeps its earlier result. Evidence: the runner re-ran every check after a commit that changed nothing, 0.5-1.9 min per build (cost analysis of 34 delegations, 2026-12-07/08). Heuristic ceiling: the substring `git ` is the whole test, so a command that reads git history inside a script (`bash run-tests.sh`) keeps its old result; upgrade path: an explicit per-row marker | Exit as the full run (a kept fail stays a fail, exit 1). Exit 2, nothing run and `checks.md` untouched, when `checks.md` is missing, its header says `changed during checks`, its `@ diff <h>` is not the current hash, or a row differs from task.md (count or Check cell): run the full checks. After a rebase the hash changed, so the lead runs the full checks again |
| Full run (new, no dod part) | `run-checks.sh --full <task dir> <worktree>`, run by the lead, in the background; it must pass on the final code (B11). Parts are the full check (§5.1): the repo's `## Verify`, else the lead's `## Full check`. Runs each part in the worktree, writes `full.md` in the task folder (table `Part \| Command \| Result \| Exit`, `Base:`, `diff <hash12>`, last 20 output lines of each failed part) and `full.log` (the whole output of every part) and prints as its last line `full: <passed>/<parts> pass @ diff <hash12>`. Each failing part is re-run alone on the base commit and labelled (§5.1). `full.md` has a `Source:` line (`## Verify in CLAUDE.md` or `## Full check in task.md`). No parts: prints `full: none (no ## Verify in CLAUDE.md, no ## Full check in task.md)` and exits 0. While it runs it records its pid in `full.pid` in the task folder (removed when it ends). `run-checks.sh --stop-full <task dir>` sends that run TERM, waits until it has exited and prints `full: stopped` (no pid file or a dead pid: `full: not running`, a stale file removed), exit 0, exit 2 on usage errors. TERM (also INT, HUP) stops a run at once: every command runs in its own process group and the trap kills the group, so nothing a command started outlives the run. A stopped run writes no `full.md` (an earlier one stays), so nothing from it is reused | Exit 0 all parts pass, 1 any fails or the tree changed during the run, 2 usage or git error. The lead requires its `diff <h>` to equal the checks line's and the `--hash` line's |
| Table lint (new, no dod part) | `run-checks.sh --lint <task dir>`: reads the Check column of task.md, runs nothing. Rows are numbered 1.. in table order. Prints every problem, not the first only: `fail: row <n> "<Done means label>": <rule text>` and `warn: rows <a>, <b>: same command "<cmd>" (runs once)`. Silent when clean. A table that cannot be read is one `fail: <message>` line. `verifier:` rows are checked only for empty cells. Rules: **R1** (warn) two or more rows with the same command; case b-1207-land-and-launch, rows 1-4 all `bash run-tests.sh`, 12 suite runs, 6.3 min (the runner now runs it once, B7). **R2** (fail) a tree-mutating command: the whole token `--fix` or `--write` (`--fix-dry-run` is fine), `-w` together with prettier, gofmt or goimports, `pnpm install` without `--frozen-lockfile`; case b-1207-netapp-axios-cve, `pnpm lint` ran `eslint --fix` and rewrote 6 untouched files ("changed during checks"); known gap: a script that hides `--fix` is not seen, because nothing is probed. **R3** (fail) prose mixed into a command: a backtick left after the outer pair is stripped, or `verifier:` inside a command cell, so bash would run the prose; case b-1207-meeting-triage, original row 4 `` `bash run-tests.sh` plus verifier: the test fails when ... `` ran as a command, exit 127 (`PASS: command not found`). **R4** (fail) an inline script: `node -e`/`--eval`, `python -c`, `python3 -c`, `perl -e`, `ruby -e`, or a heredoc `<<`; case b-1207-netapp-axios-cve row 6, eslint JSON piped into `node -e` counting errors against a hard-coded baseline of 25: untested code inside markdown, it belongs in a script file or a `verifier:` row. **R5** (fail) an empty Done means or Check cell, or no table, no Check column or no rows. | Exit 0 clean or warnings only, 2 any fail or usage error. Rejected: a rule "backtick inside a `verifier:` cell" (R3b). The prototype hit 21 rows in 14 healthy tasks (e.g. b-1206-kanban-board row 4), because verifier prose legitimately quotes commands, so `/delegate` would have rewritten good rows. Over all 34 real tables the rules fire only on the cases above. Fixtures: `skills/delegate/fixtures/run-checks-lint/` (one per rule, plus the 3 real tables, trimmed to title and Done means) |
| Diff-hash binding (`dod_diff_hash` vs baseline) | The result line carries the first 12 hex chars of a sha1 over the base commit id, `git diff --binary <base>` (base = `git merge-base HEAD main`, the local main; tracked changes, committed or not, and untracked, non-ignored files, marked intent-to-add in a temporary copy of the index; the real index is not written). `run-checks.sh --hash <worktree>` prints the current one as `diff <hash12>` | Committing a change keeps the hash (the base does not move); any edit, new untracked file or rebase onto a newer local main changes it. An untracked entry that cannot be hashed (unreadable file, nested repo) is exit 2. No local `main` ref: exit 2. The hash is taken before and after the checks; if they differ (a check changed the tree) the line ends `(changed during checks)` with the after hash, and the exit is 1. A pass whose hash differs from the current hash is stale. The /goal requires the last quoted result line and a current hash line to match |
| `dod-reviewer` (fresh, lenses: scope creep/gap, spec, correctness) | `reviewer` role (§3), polish rules (§6) | Scope lens: a change the user's words do not ask for is creep, even when a Done means row covers it; a row the words ask for and the diff does not attempt is a gap |
| `delta_reconfirm` round | Round 2 gets the round-1 blocking list + everything changed since round 1, and judges only those | The loop breaker (§6) |
| Baseline worktree (pre-existing failures) | For the full check only: a failing part is re-run alone on the base commit in a temporary worktree by `run-checks.sh` itself (§5.1). Any other pre-existing failure: **Deferred** (§10) | Add when a real run trips on it |
| Stop gate, contract CLI, cache, claim latch, state machine | **Not ported** | The /goal is the gate; the rest is bookkeeping |
| Confirmation table, advisory fix/skip prompt | **Not ported** | He sees Done means after launch (info block) and stops the lead if wrong; polish is default skip |

Example Done means for a build:

| Done means | Proves | Check |
|---|---|---|
| The CSV export of a 50k-row report finishes | the timeout is gone | `pnpm test -- export.spec.ts` |
| All tests, types and lint pass | nothing else broke | `pnpm run complete-check` |
| Export button on the reports page downloads the file | it works for him | `verifier: run the app locally, click Export on /reports, file downloads (PROXY)` |

### 5.1 Scoped checks and the full check

A build is checked two ways. Nothing is discovered and no repo has to describe its checks: the lead
reads the repo (package.json, scripts) and chooses both, the reviewer judges the choice. Both live in
task.md and the task folder, never in the worktree or the branch.

**Scoped checks: the lead's, from the diff.** As it goes, the lead runs the touched project's granular scripts and keeps a
`## Scoped checks` section in task.md, after `## Done means`, growing as the change does: the checks that prove this diff, picked
from the changed files: the touched project's own granular scripts (lint, compile or typecheck, tests),
whatever the project calls them, not a fixed trio. One line each:

```
## Scoped checks
- `pnpm eslint src/export.ts` — lint of the changed file
- `pnpm --filter api typecheck` — the touched workspace compiles
- `pnpm vitest run src/export.spec.ts` — the test next to the changed unit
```

- Line: ``- `<command>` — <reason>``; the separator is an em dash, `--` or `-`. The reason is mandatory:
  a line without a reason, or without a backticked command, is a failing row.
- `run-checks.sh <task dir> <worktree>` runs them after the Done means rows, with the same pass rule,
  dedupe and `checks.md`. A row's label is `scoped: <reason>`; it counts in `checks: p/m` like any row.
- `/delegate` writes none: the Done means rows are the user's properties, the scoped rows are the
  lead's proof of the diff. A failing scoped row is fixed like any failing row, max 2 attempts, then need-you.
- The reviewer reads `## Scoped checks`, `## Full check` and `checks.md`, `full.md` next to the diff. A gap
  is blocking: a touched project whose granular scripts or full check the lead did not run.

**Focused while building, one full run at verification.** While building only the focused tests of what changed
run. At verification the full check is always the full run, because a focused run can miss a broken suite. The only
change without one touches nothing but Markdown that no test reads. How to write a test:
`skills/delegate/house-rules.md`.

- One full run per diff: the intake writes the full run as the tests row (`skills/delegate/SKILL.md`), the lead's
  `## Full check` copies that command, and whichever of the two runs second reuses the pass (Reuse, below). A
  failed run is never reused. So the lead starts the plain checks only once the full check has passed, and both only at
  verification (`agents/lead.md`, Build tasks).
- harlo's commands: its CLAUDE.md, Conventions.

**The full check: must pass on the final code.** The lead also writes a
`## Full check` section into task.md: each touched project's own composite check (e.g. a
`frontend:complete-check` script), never a focused run, one line each,
same format and mandatory reason as the scoped checks.
The lead chooses when to run `run-checks.sh --full <task dir> <worktree>`, in the background; before the
last review round it has already passed. The parts are the first of these that exists:

1. The repo's CLAUDE.md `## Verify`, one line per part: `- <name>: <command>`. It is an optional
   override: when present it wins over the lead's choice. The command is verbatim (backticks around it
   are stripped) and runs from the worktree root, so a command that needs a directory starts with
   `cd <dir> && `. Only the lines of that section count (it ends at the next `## `).
   ```
   ## Verify
   - frontend: pnpm run frontend:complete-check
   - backend: cd backend && pnpm run lint && pnpm run test
   ```
2. Else the lines of `## Full check` in task.md: ``- `<command>` — <reason>``, run from the worktree
   root, the part labelled by its reason. A line without a reason or a backticked command is a failing
   part.
3. Else none: it prints `full: none (no ## Verify in CLAUDE.md, no ## Full check in task.md)` and exits
   0. The reviewer judges that as a gap unless the lead says why: no touched project has a composite
   check, or only Markdown that no test reads changed; the lead names it in the done ping. The info block tells the user at launch (`full check: the
   repo declares none ...`) when the repo's CLAUDE.md has no `## Verify`, and that the lead picks the
   checks. It is not a failure.

**Reuse.** Before running a command (a Done means or scoped row, or a `--full` part) the runner looks in
`checks.md` and `full.md` of the task folder for a record of the exact same command string that passed
(exit 0) at the current `diff <hash12>`. Such a command is not run again: the row counts as a pass, its
Result reads `pass (reused from checks @ diff <h>)` (or `from full`), its exit stays 0, and `reused: <label>
(...)` is printed before the summary line; the summary line keeps its format. Never reused: a failed record,
a record at another hash, a record of a run whose tree changed during the checks, and any row under
`--git-rows`. Why: the same command in the scoped rows and the full check, or after a no-op commit,
ran twice. So a `## Full check` part that is also a Done means row copies that row's command string
exactly, character for character: `bash run-tests.sh` against `PATH=/bin:$PATH bash run-tests.sh`
is never reused, because they cover two bash versions.

A full check whose result is no longer needed (the reviewer returned FAIL, so the fix changes the tree) can be
stopped with `run-checks.sh --stop-full <task dir>`; a stopped run leaves no `full.md` to reuse.

`full.md` in the task folder holds a `Source:` line (which of the two parts sources ran), a `Result:` line,
the table of parts and the `diff <hash12>`; the last stdout line is
`full: <passed>/<parts> pass @ diff <hash12>`.
`full.log` next to it keeps the whole output of every part that ran, passed or failed, so what a passing run printed
(the seconds per suite, a budget warning) can be read without a second run. Its first line names the diff hash: a run
at the same hash adds to it, because a reused part prints nothing, and a run at another hash starts it anew.

**Base re-run (the full check only).** A part that already fails on main can never pass, and a fix
in the branch cannot repair it. There is no up-front baseline: after the run, `run-checks.sh` re-runs each
failing part alone on the merge-base commit (the one the diff hash uses), in a temporary worktree outside
the repo tree (`git worktree add --detach`; removed on exit and on error, then `git worktree prune`).
Before that run it installs dependencies frozen for each lockfile directory whose `node_modules` exists in
the task worktree (pnpm, npm ci, yarn, bun; no lockfile, no install). A passing part never triggers a
base run. Each result is printed before the summary line and written to `full.md`:

- `base: <name> failing on main (also fails on base <sha12>)`
- `base: <name> broken by the change (passes on base <sha12>)`

`Result:` is the run's own verdict, written from its result arrays by row, never by part name:
`passed` (the run exits 0 and at least one command ran), `FAILED, also on main without this build:
<parts>` (every failed part is `failing on main`, nothing else failed the run), `FAILED: <parts>` (the
parts not failing on main, an invalid line or a part not checked on base among them; or `the files
changed during the check`) or `nothing ran` (no command). `land.sh` prints it.

The result is cached in `<task dir>/base.md` by base sha, workspace and command, so a repeated run
needs no worktree. Known ceiling: gitignored files (`.env`) are not copied to the base worktree, so a
part that needs one can differ there; a new failure inside an already-failing part is not caught.

The label decides who acts:

- `failing on main`: the lead records it in `findings.md` as `<part>: failing on main` and sends a
  need-you ping with two options. Fix on main: the user fixes it, the lead rebases the worktree onto
  local main and re-runs the checks and the full check. Accept: the user's answer, written under
  Decisions as the user's; the done ping names it. The runner has no accept support and the lead never
  accepts on its own, because nothing else stops a lead from finishing without asking.
- `broken by the change`: the lead has it fixed (a new plain commit), then the checks and the full check
  again. Max 2 fix attempts, then a need-you ping.

The done ping carries `full <p>/<m> pass` (or `full: none`). The lead requires the `diff <h>` of the
checks line, the `full:` line and `run-checks.sh --hash` to be equal, because a pass on another tree is
stale.

If a check needs a container engine (Docker or Podman, e.g. Testcontainers) and `docker info` /
`podman info` fails, the lead starts the engine before the first checks, so the check does not fail on
it; the engine is shared infrastructure, so the lead never stops it at cleanup, even one it started, and
reports in `findings.md` and the done ping that it started it.

Containers a run starts (an app's dev script, compose, Testcontainers-using tests): the role that starts
them snapshots the running ids (`podman ps -q` / `docker ps -q`) before and records the new ones after
(after minus before) with `cleanup.sh add container <id>`, so the record survives a handoff. The cleanup (§9)
stops and removes exactly those; containers running before stay running. Never `compose down` (all
build worktrees are named `worktree`, so compose project names collide across tasks and `down` can stop
another task's or the user's containers), never stop the engine. An id from a parallel task is not
recorded; when unsure, match name, label or project to this worktree.

History: this replaced a gate discovered from the repo's files on 2026-12-10; the decision and its
evidence are in the QT notes, which live outside this repo on purpose, so no delegation can read the expected answers.

---

## 6. Polish: what causes work and what does not

| Rule | Stops |
|---|---|
| **Breaks test.** A finding is blocking only when the reviewer names what breaks: a Done-means row, a test, a bug, a security hole, a spec violation, scope creep. Everything else is polish. | Style, naming, "could be cleaner" posing as must-fix |
| **Only blocking findings are fixed.** Polish is never applied during the task, also not "while in there". | Fix churn; polish edits that need their own re-review |
| **The judge's blocking stands.** The lead never reclassifies a reviewer's or refuter's blocking finding as polish. | A lead skipping real findings the judge flagged |
| **Round 2 judges only what changed.** The round-2 reviewer gets the round-1 blocking list and everything changed since round 1. It confirms each finding fixed or not, and judges the changes as in round 1. No new findings on code round 1 already saw, no new polish. | Fresh nits every round, the main source of endless loops |
| **Cap: 2 review rounds,** plus one per `User change:` line and at most one `Tech lead round:` per task (§9, Review cap). Still blocking after the last round: the lead sends a need-you ping with its safe rec as `rec:` (done needs a reviewer PASS). | Reviewer-implementor ping-pong |
| **Cap: 2 fix attempts per check row** (check phase, command or verifier row). Still failing: need-you ping with the row, its failing output from checks.md (or what blocked the verifier) and a safe rec, e.g. "looks pre-existing: fails on main too". | A row that can never pass (pre-existing failure, app that will not start) spinning inside a phase, where the iteration cap does not reach |
| **Scope: the diff only,** checked against Done when and the Done means. Issues in untouched code go under Follow-ups: the lead records and counts them, the session that gets the done ping decides each one (§9 relay, `skills/delegate/pings.md`). | Review drift into old code |
| **Polish is listed, default skip.** One line each under "Polish skipped (why)" in task.md. The done ping shows only the count. He can start a new task: `/delegate build: fix polish 2,4 from <id>`. | Per-item decisions for him |

**Proposed line for MY_RULES.md** (his file; he edits it), DoD item 3:
> Delegated tasks: non-blocking findings are listed in the task file, default skip; I start a follow-up for the ones I want.

---

## 7. The build /goal (fixed template)

```
/goal Deliver the build task in ~/.harlo/delegations/<id>/task.md.
Start or continue from task.md: read it first; it is the only memory. Its Done when line and every
Done means row are quoted in this conversation (at any point).
Done means: in the worktree named in task.md, a check-runner line "checks: <m>/<m> pass, <v> verifier @ diff <h>" (every command row passed),
a "full: <p>/<p> pass @ diff <h>" line (or "full: none (...)") from run-checks.sh --full at the same <h>,
and a later "diff <h>" line from run-checks.sh --hash with the same <h> are quoted here; every
verifier row's observed evidence is quoted; a reviewer verdict PASS is quoted with a "Reviewed: <commit>"
line naming the commit that git rev-parse HEAD, quoted here too, shows at the end; a row or part the user
accepted may fail when their answer is quoted; the change is one or more commits on build/<id>, rebased onto
local main before that review, and git status there is clean; task.md says
Status: done; a line "cleanup: <id> (done): <n> removed, <m> left" from cleanup.sh run, run after that Status, is
quoted here; and the done ping was sent, or the ping was refused and the refusal plus the ping text
are quoted here and in task.md.
Paused exit (also counts as met): a "need you" ping was sent (or refused, refusal quoted) and its text is quoted in this conversation and in task.md, and task.md says Status: paused.
Handed-off exit (also counts as met): task.md Lead: names another lead and this conversation quotes either a `started:` line for that lead from launch-checks.sh (after this lead's own handoff) or that lead's hc state live (when it found the task already owned).
Stopped exit (also counts as met): the user sent "stop"; task.md says Status: done | Now: stopped, and that line is quoted in this conversation.
Stop at: the commit. Never push, never touch the main checkout.
Ping: bash "$HARLO_DELEGATE/ping.sh" <id> "<text>".
```

The three exits are written out in full, word for word as in the research /goal: the evaluator
sees only goal.txt. `/delegate` writes this text to goal.txt (`intake.sh`, from `skills/delegate/goal-build.txt`).

**Launch line (build).** Same as research, plus `--label type=build`, `--cwd` the worktree,
`--add-dir=$HOME/.harlo/delegations/<id>`. Both launch lines carry `--permission-mode auto` ([long-running.md](long-running.md) §3.2) and the git push fence in `env` (§11 q1). The task.md
`## Restart` line is the same with `t-<id>-1`, plus `CONTEXT_HANDOFF_TOKENS="${CONTEXT_HANDOFF_TOKENS:-150000}"` in `env` (a lowered threshold passes on to every successor; the first launch leaves it out), and it is the one source of a successor's launch
(lead.md runs it as written):
```
HC_SESSION="$(bash ~/.harlo/delegations/<id>/harness/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch --name t-<id> --label task=<id> --label role=lead --label type=build --cwd ~/.harlo/delegations/<id>/worktree env HARLO_DELEGATE=$HOME/.harlo/delegations/<id>/harness HARLO_LEAD=t-<id> GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$HOME/.harlo/delegations/<id>/harness/git-hooks claude --agent lead --permission-mode auto --settings $HOME/.harlo/delegations/<id>/harness/lead-settings.json --add-dir=$HOME/.harlo/delegations/<id> "$(cat ~/.harlo/delegations/<id>/goal.txt)"
```
- `<task dir>/harness`: the task's pinned harness, a copy of `skills/delegate` at one commit made by `pin.sh` before
  the first launch (`HARLO_DELEGATE` points at it); the lead's settings, hooks, push fence and scripts run from it, and
  successors reuse it ([long-running.md](long-running.md) §3.2, The pinned harness).
  The pinned `lead-settings.json` also switches the user's personal plugins, skills, instruction files, auto-memory and
  connectors off for the lead and its roles; roles disallow `Skill`, the lead keeps it for `ticket`
  ([long-running.md](long-running.md) §3.2, The personal setup switched off).
- `--cwd` the worktree: Claude Code loads project settings (`.claude/settings.json` hooks,
  permissions, env; `settings.local.json`), project skills and agents, CLAUDE.md and `.mcp.json`
  from the cwd, so the lead and every subagent get the repo's own setup. Research leads keep the
  task folder as cwd.
- `--add-dir=...`: gives access to task.md and the scratch files in the task folder. Use the `=`
  form: after `--add-dir <dir>` a prompt is read as a second dir and swallowed (probe finding).

---

## 8. What he sees

**Info block (after launch, no question):**
```
Delegated b-1205-csv-export: Fix the CSV export timeout on the reports page
Done when: you can export a 50k-row report without a timeout, with nothing else broken.

| Done means | Proves | Check |
|---|---|---|
| ... | ... | ... |

Wrong? Stop it: HC_SESSION=leads hc send t-b-1205-csv-export "stop". I'll ping you when it's done or needs you.
```

**Done ping:**
```
done: b-1205-csv-export Fix the CSV export timeout. Done when: <sentence>.
checks 4/4 pass (1 PROXY: local app), full 2/2 pass, reviewer PASS round 1. 3 polish skipped (task file). 2 follow-ups (task file).
Land: bash ~/.claude/skills/delegate/land.sh b-1205-csv-export
```
It ends with `After landing, run: <command>.` when landing alone does not make the Done when visible on
his real target (a rebuild, backfill or restart is still needed).

**Need-you pings** only for: a blocker only he can fix (credentials, access, a his-call decision
such as a breaking change or removing an affordance), a rebase conflict that is not mechanical,
a check row still failing after 2 fix attempts, blocking findings left after the last review round, or
the exit conditions (long-running.md).

**How his session relays the ping** (source: `skills/delegate/pings.md`):
- Done: it reads task.md first, then reports the outcome, the commit (branch and Land line), how each
  Done means row was verified (PROXY rows marked) and the polish as a plain skipped list, one line
  each: what, why.
- Follow-ups: it decides each one in the same turn, fix or drop, writes the decision behind the item in task.md
  and shows him one table. The rule and when it asks: `pings.md`, "Decide every follow-up yourself". A ping that
  goes to the board reaches no session, so there they wait until a session handles that task.
- It never asks him about polish. This overrides any global "I decide on non-blocking findings" rule
  for delegated tasks. To fix one, he starts a new task.
- It asks him only for five things, each with exactly one safe rec: a blocking finding the lead could
  not resolve, the review-round cap hit with blockers left (a small, low-risk fix gets one tech lead round
  instead, without him), a change of scope or agreed behaviour, push, a step that needs
  his credentials. The lead's other need-you cases count as the first.
- An issue it spots itself gets the reviewer's breaks test (`agents/reviewer.md`): blocking, so it
  offers a re-round; otherwise it goes on the skipped list.

### 8.1 Ticket tracking

A task that names a Jira ticket keeps that ticket's status in step with the work. Research tasks too.

| Piece | What it is |
|---|---|
| `Ticket: jira <KEY>` | A task.md header line of its own, written by the intake only when the user's words name a Jira key (`CFC-3362`) or a Jira browse URL outright. Never guessed; absent when none. |
| `Tracker: <KEY> <what happened> [\| fix: <what he does>]` | One task.md line, replaced on each update, written by the `ticket` skill inside a delegation: a move made (`Tracker: CFC-3362 moved to In Progress`), a move to done that needs his confirmed names, or a failure with his fix. The lead's done ping carries it; the scorecard's `ticket` row records it. |
| `ticket` skill (`skills/ticket/SKILL.md`) | Moves the ticket on two events, `start` (work begins: only from a to-do status) and `done` (pushed to main and seen live: his main session, "CFC-3362 is live"), and posts comments such as the prod runbook. Uses the agent's own integration: the Atlassian MCP, `acli` as the fallback. v1 is Jira only. |
| `~/.harlo/config.json` (`HARLO_CONFIG`) | Each project's start and done status under `"trackers"`, e.g. `"jira:CFC": {"start": "In Progress", "done": "Done"}`. Written only by `skills/ticket/config.sh set`, after he confirmed the mapping; read with `config.sh get`. |

Flow: the lead, when task.md has a `Ticket:` line, loads the skill at the start of work and runs its `start`
event. A project without a mapping does not hold that move up: the skill picks the project's in-progress status itself,
moves the task's own ticket and says in the `Tracker:` line which status it picked. The pick is not saved, because the
mapping holds both names and `done` is not confirmed. A `done` move without a mapping moves nothing: the skill proposes
`start=<status>, done=<status>` and waits until he confirms the names in his main session
(`confirm jira:<PROJECT> start=<status> done=<status> for <KEY>`), which saves them with `config.sh set` and then runs
the move. A tracker failure never blocks or pauses the task: the lead goes on and the line says what to fix.
A repo whose own docs say its Jira status follows PRs is left to that flow.

---

## 9. Worktree lifecycle

1. `/delegate`, before the launch (SKILL.md steps 7-8, done by `intake.sh start`):
   - Delegations folder trust, for research too: `launch-checks.sh trust`
     ([tool-mapping.md](tool-mapping.md), `/delegate` skill step 6). It covers the build lead's
     `--add-dir` task folder.
   - Repo trust precheck, in the same call: `launch-checks.sh trust <repo>` also checks, as exact keys, the
     main checkout (the parent of the git common dir when that is named `.git`, so a linked worktree passed as
     the repo is checked by its main checkout) or, for a submodule (whose worktrees Claude Code keys on
     `<super>/.git/modules/...`), the repo path and that git folder. One line per path; any untrusted: no
     launch, `Status: done | Now: repo not trusted, never launched` (`delegations folder not trusted` when
     only that one), and he gets the command `launch-checks.sh accept <id>`. It opens `claude`
     once per untrusted path (accept, approve the repo's `.mcp.json` servers, if any, quit) and checks again;
     then he delegates again. `claude` run inside a submodule's git folder saves the superproject's trust
     instead, so `accept` opens that one in a throwaway linked worktree. It refuses without a terminal, so an
     agent does not run it by accident. Trust and that approval are keyed on the main checkout and carry over to linked
     worktrees (probes 1-2).
   - `launch-checks.sh main <repo>` first: `git fetch origin main`, then prints `base: origin/main`
     (`base: main` when there is no `origin`). The main checkout is never touched: no pull, rebase,
     checkout or reset, so a dirty or off-main checkout is fine. Stops, no launch
     (`Status: done | Now: origin not fetched, never launched`, script output shown): the fetch fails
     (offline, auth), rather than launching from a stale base.
   - `git -C <repo> worktree add --no-track -b build/<id> ~/.harlo/delegations/<id>/worktree <base>`
     (<base> is the printed ref; no upstream is configured on the branch),
     unless the repo's CLAUDE.md, docs or his words say to work on another base: it follows them.
   - Repo worktree setup: right after the `git worktree add`, `worktree-setup.sh <repo> <worktree> <task folder>/setup.log`.
     The repo advertises its setup in its own CLAUDE.md, the repo contract:
     ```
     ## Worktree setup
     - setup: <command>
     ```
     It is read from the worktree's CLAUDE.md (what the branch really has). A retry finds this task's own worktree on
     `build/<id>` and reuses it. A chained task (`After:`) has no worktree at launch: the watcher runs the setup right
     after its `git worktree add` (log in the task folder's `setup.log`), and a failure pauses the task with the same
     `can't launch: worktree setup failed` Status and a ping, no launch.
     The command runs with cwd = the worktree, env `HARLO_REPO` (the main checkout) and `HARLO_WORKTREE`, and the
     repo's Node (`node-path.sh`) first on PATH, so it can copy the gitignored files the app needs
     (`cp -n "$HARLO_REPO/<file>" <file>`) and install deps. The script prints one line, recorded in task.md as an
     `- Intake:` decision: `setup: ok (<command>)`, `setup: none` (the repo declares none: the setup its docs name
     is run as before, the user copies the env files) or `setup: failed (exit <n>, <command>)` (output tail on
     stderr, full output in `setup.log`): no launch, `Status: paused | Now: can't launch: worktree setup failed |
     Next: fix the repo's setup, then retry` (a hand run tells the user). With a setup in place the info block
     prints `Worktree setup: <command> (run by the intake)` instead of the `cp -n` lines, and no agent reads or
     copies the app's env files.
   - Writes the path into `Worktree:` and puts it in the Restart line's `--cwd`.
   - Repo scan, reported as warnings under the info block, never blocking: `permissions` deny or ask
     rules, or `Stop` hooks, in the repo's `settings.json` / `settings.local.json` that touch `hc`,
     `~/.harlo` or git; repo agents named like a harlo role (lead, implementor, verifier,
     reviewer, refuter, researcher) shadow harlo's (the probe showed this).
   A chained task (`After:`) gets no worktree here: the watcher makes it when the predecessors are ready, `git -C <repo> worktree add -b build/<id> <path> <base>`: `<base>` is `origin/main` (no build predecessor), `build/<pred>` (one, so the branch stacks on the predecessor's; local `main` when that one is landed and its branch deleted) or local `main` (2 or more), counting only build predecessors in the task's repo.
   The lead never creates a worktree: if `Worktree:` is missing or its path does not exist it sends
   a need-you ping. A successor or restart reuses the path.
   Taking over, it quotes `git -C <worktree> status --short`, `diff --stat` and `log --oneline main..HEAD` first.
   Work with no return logged in findings.md may be half done: the next brief says so.
2. `/delegate` runs the setup the repo's docs name (install deps) in the worktree.
3. All roles work only in the worktree. The lead's cwd is the worktree, so every subagent starts there too; the lead writes task.md and scratch files by absolute path only, because a relative write lands in the repo tree (the clean-status check catches it). `context-used.sh` gets the worktree path for a build, because the session transcript slug follows the cwd.
4. Before the last review: commit everything (one commit per logical bundle), `git rebase main` (the local `main` ref, shared with the main checkout, so a sibling build landed earlier is included; no fetch). Every check passes on the rebased commit and the reviewer passes that same commit (B11). Main moving after the review
   needs no new rebase: `land.sh` handles it. A rebase conflict: resolved if mechanical (logged), else
   `git rebase --abort` and a need-you ping. A chained task rebases
   onto the local `build/<pred>` (no fetch) instead, so the predecessor's commits stay under this branch (onto `main` when that branch is deleted).
   The done ping's Land line then says `build/<id>` contains `build/<pred>`'s commits, so
   land `build/<pred>` first or land this branch, which includes it.
5. The worktree of a done build stays until he decides: closing a lead terminal (the successor's
   SessionStart hook for handoff leftovers, the /delegate skill's done-lead sweep, [long-running.md](long-running.md) §3.6)
   leaves it and `build/<id>` as they are. Only the cleanup below removes them. He lands it first (his rule: never delete a
   worktree before its work is transplanted) by asking his main session "land <id>", which runs
   `bash ~/.claude/skills/delegate/land.sh <id>` (the done ping's Land line). `land.sh` reads
   Type, Status, Repo and Worktree from task.md and, in the repo's main checkout, runs
   `git rebase build/<id>` (main moves onto the branch: trunk-based, never a merge; the build keeps its commit ids,
   which chained tasks and `Landed:` hold). That rewrites the commits of main that the build lacks, so when one of
   them is pushed (in `origin/main` as known locally, no fetch), `land.sh` first rebases `build/<id>` onto main in the
   task's worktree, and main then only fast-forwards to it: pushed commits never change and the next push goes
   through. The build has new commit ids then: `Landed:` names the new tip, `Base:` in checks.md moves to the main it
   is on, and a chained task that still holds the old commits lands without them. The order is:
   `Status: landing`, the rebase, `Status: landed | Now: landed on main, not pushed`, then
   the cleanup (below), which removes the worktree, then it prints the push command. It never pushes. Among its success lines (and before the removal-failure message) it prints
   `Full check: <the Result: header of <task dir>/full.md>.` (`passed`, `FAILED: <parts>`,
   `FAILED, also on main without this build: <parts>`, `nothing ran`), `Full check: none recorded.` (no
   full.md) or `Full check: result not recorded, see <full.md>.` (a full.md written before the header).
   Anything but `passed` is the first line; `passed` follows the landing lines. It is a warning only: no
   exit code or state changes, and land.sh does not parse the table.
   From `done` it refuses loudly and changes nothing when task.md is missing, the task is not a build,
   its Status is not `done`, `landing` or `landed`, the main checkout is dirty or not on `main`, the
   task worktree is dirty, or a rebase conflicts (aborted, main and the build unchanged, `done` restored). A land
   can be cancelled at any point and rerun. Rerun on `landing`: a rebase in progress, in the repo or the worktree, is reported and
   nothing changes; if `build/<id>` is already in main the rebase and the tree checks are skipped, then
   `landed`, then the removal. Rerun on `landed`: finishes a removal that is left (a half-deleted
   worktree, with files only missing or its `.git` file gone, is removed; one with other uncommitted work stays), else says nothing is left. A
   removal that fails exits 1 and says to rerun. Chained tasks are landed one by one; landing a task
   does not mark its predecessor.

   **Cleanup.** `skills/delegate/cleanup.sh` is the one script that stops and deletes what a task created. Every way a
   task ends calls it, and no other script removes a task's checkout or branch. (`run-checks.sh` and `launch-checks.sh`
   remove the temporary checkouts they make themselves.)

   | The task is | Called by | Removed |
   |---|---|---|
   | research `done`; build `done`, not landed | the lead, before the done ping | what is on the list, and `tmp/` |
   | in `pr`, after a round was published; its PR closed without a merge | `pr.sh publish`, `finish` | the same |
   | `landed` | `land.sh`, `pr.sh finish` | the same, the checkout, and the branch once nothing needs it (below) |
   | stopped | the sweep, once the lead is gone | the same and the checkout; the branch stays |
   | dropped | `drop.sh` (`harlo task drop`, `D` on the board) | as stopped |
   | declined, cancelled, never launched | `intake.sh`, the watcher's chain cancel | as stopped |
   | anything else (paused, a round running, a crashed lead) | nobody; a call is refused | nothing, the task goes on |

   The sweep (`cleanup.sh sweep`, started by `close-done-leads.sh`, [long-running.md](long-running.md) §3.6) also takes
   every ended task whose cleanup did not run, for example after a crash. It only looks at tasks with a `cleanup.list`,
   so tasks that ended before there was one are left as they are.

   *The list.* Throwaway files go in `<task dir>/tmp/`. What the lead, a role or the intake creates elsewhere is written
   down right away: `cleanup.sh add <kind> <value> [<id>]` (without the id it is the task whose pinned harness runs, else the one
   `HARLO_LEAD` names; a name that fits two tasks is refused) appends one line
   to `<task dir>/cleanup.list`, so it survives a handoff.

   | Kind | Value | Removed only when |
   |---|---|---|
   | `pid` | a process id | it started at the recorded time (ids are reused); its child processes go with it |
   | `container` | an id or name | podman or docker still lists the recorded id |
   | `worktree` | an extra checkout | nothing in it is uncommitted, and its commit is on a branch, tag or remote |
   | `branch` | `<repo>:<name>` | it is not `main`, `master` or `build/*`, and not older than the task; the output names its commit |
   | `path` | a file or folder | it lies in the task's own folder outside its records, or in a temp folder |

   `add` refuses anything a task may not create, and the removal checks the same again: a home folder, a repo's main
   checkout, another task's folder, a path that now leads through a symlink, a container engine. It never runs a compose
   down. An item that was removed is marked `gone`, so a later run never deletes a same-named thing somebody made since.

   *What stays.* Always: `artifacts/`, `raw/`, `pr/`, the pinned `harness/` and every file at the top of the task folder
   (task.md, findings.md, verdicts, checks.md, full.md, full.log, spawn-counts.log, scorecard.md and its logs), so a scorecard can
   be written after the cleanup. A checkout, the task's own or an extra one, stays while it has uncommitted work, is
   locked, or holds commits that would be lost, and what cannot be checked stays too. A submodule's git data
   goes with the checkout, so the checkout also stays while the HEAD, a local branch or the stash of a submodule has commits
   that are on no branch of its remote. Its tags are not looked at: most are fetched ones, and a commit only a local tag holds is lost. That holds for every checkout made with
   `git worktree add`, also one of another repo that lies in `tmp/`. A clone in `tmp/`, or a trial repo there with its own checkouts, is throwaway.

   *Result.* One `removed:` line per thing, one `left: <what>: <why>` line per thing that stays, then
   `cleanup: <id> (<state>): <n> removed, <m> left`; the same goes to `<task dir>/cleanup.md`, written last, so a run
   that was cut off counts as not run and can be repeated. The /goal asks for that line, and `ping.sh` refuses a
   `done:` ping until `cleanup.sh check` passes: it ran for this state, nothing was
   recorded since, and `tmp/` is empty or a `left:` line names something in it. What was left does not hold up
   done; `ping.sh` adds it to the ping.

   *Dropping.* `drop.sh <id>` sets `Status: done | Now: stopped, dropped`, stops the task's lead and runs the cleanup.
   It refuses a landed task, one with a pull request (close that on GitHub first: the task goes back to `done`, by itself or, when it is
   paused or stopped, with `pr.sh finish <id>`, which `drop.sh` then names) and one
   whose intake is still writing it. A second run changes nothing. Tasks queued after it are cancelled by the chain rule.

   *Bringing a checkout back.* The branch of a stopped or dropped build stays: `git worktree add <folder> build/<id>`.
   `P` on a build that was stopped during a pull request round does it by itself, and so does a retry of a task that never launched.

   **The branch of a landed build.** `land.sh` and `pr.sh` write `Landed: <sha>` (the branch's tip) into task.md
   before `Status: landed`. The cleanup deletes `build/<id>` when all hold, usually in a later sweep, after the scorecard:
   the task is a landed build with that line and the tip is still that commit; it has a `scorecard.md`; its
   worktree is gone and no worktree has the branch checked out; every task naming it in `After:` is finished
   (`landed`, or `done` and stopped, cancelled, never launched or research). The delete names the sha, so a branch
   that moved stays. A branch without the line is never deleted.

   **The commit gate on harlo main.** In the harlo repo itself, `.githooks/pre-commit` (active through the
   tracked `.gitconfig` include, `git config --local include.path ../.gitconfig`, once per clone) runs
   `run-tests.sh` on the staged tree and refuses the commit when a suite fails. It builds a commit from the
   index and runs the suites in a temporary detached worktree of it, so the user's index and working tree stay
   untouched.
   - Only on branch `main`: commits on `build/<id>` in a lead's worktree, and on any other branch or a detached
     HEAD, are not gated (a build is checked as in §5.1, and by pre-push).
   - A commit that stages only Markdown files is exempt: no suites run.
   - `land.sh` lands with `git rebase`, which never runs pre-commit, so landing is not gated and does
     not re-run the suite. The gate sits on commits made on main directly.
   - Bypass: `git commit --no-verify`. Test: `.githooks/test-pre-commit.sh` (run by `run-tests.sh`).
6. The watcher's spin check and `/delegate`'s earlier-task lookup skip `worktree/`, so repo files
   (`node_modules`, implementor edits) are neither progress nor search hits.

Parallel safety: one worktree and one branch per task; task ids are unique; two leads on one repo
never share a checkout.

**Review cap.** The max of 2 review rounds is enforced by `handoff-gate.sh` (PreToolUse, matcher `Agent|Task`): it appends a line `<role> <time>` to `spawn-counts.log` next to task.md for every allowed `reviewer` or `refuter` spawn and denies the third spawn of a role (exit 2, "review cap reached": a reviewer deny says to send a need-you ping with what is blocking and your safe rec; a refuter deny also allows finishing without a PASS as `agents/lead.md` "Done" says: each remaining blocking claim removed or corrected to the refuter's checked source, the done ping saying `no PASS after the last fix`). Outside a pull request round each line starting `User change:` in the `## Goal` section of task.md (the lead adds one when the user asks for a change to the result) raises the cap by one; that round judges the changed parts, what they affect and every earlier blocking finding not yet confirmed fixed (everything, when no round has run yet). A line starting `Tech lead round:` there raises the reviewer cap by one, once per task however many such lines there are: the session that gets the need-you ping allows it, without him, when what is left of a build is a small, low-risk fix with a known solution (`skills/delegate/pings.md`), and the lead writes that answer down (his own yes to the ping counts the same). The round judges only that fix and still has to PASS; at any other cap nothing changes. The task folder comes from the lead's `HARLO_LEAD` under `DELEGATIONS_DIR`; none found: allowed, not counted. In a pull request round (a `PR round: <n>` line in task.md) the line ends in ` round <n>` and the cap counts that round only. When the user goes on with a stopped or capped pull request, `pr.sh open` adds a line `resumed <time>` and the round's count starts again after it; a lead cannot run `pr.sh` (delivery fence, §9). Known limit: the log is a plain file in the task folder, so a lead that means to can edit or delete it. Proof: `test-handoff-gate.sh`.

**Plan reminder.** The board's bar shows a step as being worked on only when the lead marked it `- [~] `. The same hook therefore answers an allowed spawn of one of the 5 roles with one line of added context that asks for the mark, when the `## Plan` has an open step and no started one. It gives no permission decision, so it never stops or approves a spawn, and it costs no extra request. It reminds once per state of the plan's step lines (a marker folder `tmp/plan-reminder-<checksum>` in the task folder, so spawns side by side remind once); a changed plan may remind again. No task folder or plan, no open step, a helper that is not a role, or a failure inside the reminder: silent. Proof: `test-handoff-gate.sh`.

**Stash fence.** `refs/stash` is shared by all worktrees of a repo: a `git stash pop` in a task
worktree applied his own unrelated stash (seen). So `handoff-gate.sh` (lead PreToolUse, matcher
`Bash`, from `lead-settings.json`) denies every `git stash` form (exit 2): bare, push, save, pop,
apply, drop, list. The `--settings` hooks fire for the lead's role subagents too (the same hook's
role spawn deny reads their `agent_type`), so the roles are fenced as well. The check first
cleans the command: heredoc bodies are dropped; quote marks go and quoted text loses its
separators (`$(...)` and backticks inside double quotes are kept: they run); a backslash and its
char become blanks. Then it splits on newline `;` `&` `|` `(` `)` backtick and `$(`, leaves out
redirects wherever they stand, skips leading
`VAR=x` and wrappers (`if then do else elif while until ! {`, `sudo`, `rtk`, `rtk proxy`, `env`,
`command`, `builtin`, `exec`, `time`, `nohup`, `timeout <dur>`, `nice`, `stdbuf` and their `g` names, `caffeinate`,
`setsid`, `xargs`, by any path and with their `-x` options), then git's
global options (`-C`, `-c`, `--git-dir`, `--no-pager`, ...), and denies when the subcommand is
`stash`. So `git -C <path> stash`, `rtk git stash`, `cd x && git stash`, `{ git stash; }`,
`if ...; then git stash; fi` and `echo "$(git stash)"` block, while `git commit -m "no stash"`,
`git commit -m "deny stash (git stash pop)"`, a commit heredoc naming `git stash`,
`grep 'git stash' f` and `git log --grep=stash` pass. The deny says why and the way out: commit
on the task branch, or `git diff > file` and `git apply file`. Known limits (it stops accidents,
like the push fence, §11 q1): `bash -c '...'`, `sh -c`, `eval`, a script file, a shell alias or
function, a git alias for stash and a global option value with a space (`git -C "/a b" stash`)
get through. Proof: `test-handoff-gate.sh`.

**GitHub fence.** A lead and its roles read comments written by strangers while `gh` is logged in as the user, often
an admin. So the same hook, with the same parser, allows only the `gh` commands that read: `pr view|list|diff|checks|status`,
`run view|list|watch|download`, `issue view|list`, `repo view`, `search`, `auth status` without the token, `api` with GET
and no fields, and `api graphql` with inline `-f`/`-F` values that hold no `mutation`, no `$` expansion and no `@file`.
Everything else, unknown commands and options included, is denied (exit 2) with a pointer to the outbox of a pull
request round, which `pr.sh` publishes ([pull-requests.md](pull-requests.md) §4). It applies to every lead, not only in
a round. Known limits, as for the push fence (§11 q1): `bash -c '...'`, `sh -c`, `eval`, a script file, a command name in
a variable (`$X pr merge`), a wrapper the parser does not know (`unbuffer gh`), a substitution inside a heredoc body, and other
clients such as `curl` with a token. It stops accidents and simple injections, not a lead that means to write.
Proof: `test-handoff-gate.sh`.

**Delivery fence.** `pr.sh` and `land.sh` deliver a build with the user's login, and a merge deploys; `drop.sh` ends a task
and removes its checkout. So the same hook, with
the same parser, denies a lead and its roles every run of a script with one of these names (exit 2): by its path (pinned,
live or relative), through `bash`, `sh`, `zsh`, `dash` or `ksh` with options, sourced, behind a wrapper, a `VAR=x` or a
redirect. No lead needs them: the user, the board and the watcher run them, and those are not behind the hook. Reading
them passes (`cat`, `grep`, `git diff`, `shellcheck`, `bash -n`), and so do their tests (`test-pr.sh`). It goes by the
file name, so a script of the repo that is called `pr.sh`, `land.sh` or `drop.sh` is denied too. Known limits: those of the GitHub
fence, a copy under another name, and the script fed to a shell on stdin (`bash < pr.sh`).
`harlo pr` and `harlo task land|push|trust|drop` are denied the same way, here and with `--machine`, also through `go run`: they
run these scripts, push main or grant trust ([machines.md](machines.md) §2). The same words right after `harlo` are denied
too, since another installed harlo may know them.
`harlo task answer` is denied as well: it types into a waiting lead's terminal, so it would be a way around the block
on sending to terminals, up to a lead answering its own question as the user.
Proof: `test-handoff-gate.sh`.

**Accepted risks of the repo cwd** (he accepted them 2026-12-06):

- The repo's deny rules and hooks govern the lead and cannot be overridden from `--settings`.
- His user plugins act on the worktree, including dod's `.dod/` marker and its hooks. The marker
  is hidden by his global gitignore and stays untracked.
- An "always allow" answer writes `<main checkout>/.claude/settings.local.json`.
- Stray relative writes land in the repo tree. The clean-status check catches them; the lead rule
  is absolute paths only.
- The repo's CLAUDE.md and listings add context to the lead and every subagent.

---

## 10. Deferred

| Item | Trigger to build it |
|---|---|
| Prod verification flow (after his push: watch the pipeline, verifier on the literal target vs a baseline) | He asks for it; tool-mapping §5 has the sketch |
| Pre-existing failure check (run a failing check at the base in a temp worktree) | A real run blames a change for an old failure |
| **Good-enough bar** (a per-task quality level: e.g. prototype vs production, setting which rows and which reviewer lenses apply) | He decides to explore it ("for later", 2026-12-05) |

---

## 11. Open questions

1. **Push fence before the first build run** (tool-mapping open question 6). **Answered 2026-12-06.**
   - A `permissions.deny: ["Bash(git push:*)"]` in the launch `--settings` does not fence push:
     his `rtk hook claude` PreToolUse hook rewrites `git push ...` to `rtk git push ...` (seen as
     `"updatedInput":{"command":"rtk git push origin main"}`), which no longer matches the prefix,
     and `git -C <path> push` (the form lead.md uses) never matches it. The probe saw the lead, a
     subagent and the `git -C` form all push.
   - A `url.<x>.pushInsteadOf` rewrite in the env does not fence push either: git ignores
     pushInsteadOf for a remote with its own `remote.<name>.pushurl`, and a longer-prefix
     pushInsteadOf in the repo's config wins (found in review, reproduced).
   - **The fence** is a pre-push hook, set through git config in the launch `env`, next to
     `HARLO_LEAD`:
     `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=<task dir>/harness/git-hooks`
     (the pinned copy of `skills/delegate/git-hooks`, [long-running.md](long-running.md) §3.2).
     - `skills/delegate/git-hooks/pre-push` prints `push is his: delegated leads never push` and
       exits 1 for every push to a non-local remote (`git@host:repo`, `ssh://`, `https://`, ...).
       git runs it for every push, whatever the remote, URL, pushurl, pushInsteadOf or command form
       (rtk, `git -C`). A push whose URL is a local path (`/`, `./`, `../`) or a `file://` URL is
       allowed: check runs inherit the fence env and test suites push into throwaway local repos,
       and such a push never leaves the machine.
     - Every other client hook name there is a symlink to `run-repo-hook`, which runs the repo's
       own hook of that name with the same args and stdin: from `core.hooksPath` read without the
       env override (relative to the working tree top), else `<git common dir>/hooks` (also right
       in a linked worktree). So the repo's pre-commit and commit-msg still run on the lead's
       commits. No hook there: exit 0.
     - The lead's Bash and its subagents inherit the env; successors get it from the handoff line
       in lead.md, since hc run does not pass env.
     - Known bypasses: `git push --no-verify` and unsetting the env (those of the GitHub fence: §9). It stops accidents, not a lead
       that means to push.
     - No pushInsteadOf second layer: it would only add a bypassable rule and more env for the
       dispatcher to strip.
   - Proof:
     - `skills/delegate/test-git-hooks.sh` (in `run-tests.sh`, no claude): under the fence env a
       plain push, a `git -C` push, a direct URL push, a push via a remote pushurl and via a repo
       pushInsteadOf, each over `git@`, `ssh://` and `https://`, all fail with origin unchanged (no
       network: a fake ssh and a fake https remote helper run `git receive-pack` on a local bare
       origin and must receive only the aborting flush packet); a push to a local path and to a
       `file://` URL lands; fetch and commit work; a repo pre-commit (in
       `.git/hooks`, in a linked worktree, and in a relative `core.hooksPath` like `.githooks`) and a
       commit-msg still run and can block a commit; `--no-verify` is asserted as the known bypass.
     - `skills/delegate/probe-push-deny.sh` (by hand, calls claude) reads the fence from the
       build launch line (`intake.sh launch-line`); the fixture's origin has a pushurl. A control run without the fence must
       push (it did); with it, (a) the lead's `git push origin main`, (b) a general-purpose
       subagent's `git push origin HEAD:refs/heads/probe-b` and (c) the lead's
       `git -C <clone> push origin HEAD:refs/heads/probe-c` all failed with
       `push is his: delegated leads never push` and origin was unchanged (exit 0, 2026-12-06).
2. **Folder trust for the worktree.** **Answered 2026-12-06.** An untrusted cwd disables hooks and
   /goal. Trust and `.mcp.json` approval are read from the main checkout and carry over to linked
   worktrees (probes 1-2), so `/delegate` checks `hasTrustDialogAccepted` for the repo (and a submodule's
   git folder), not the worktree (§9).
3. **Check derivation quality.** `/delegate` must find real commands per repo. Rec: dry run on two of
   his repos before the first real build.

---

## 12. What to build (in order)

| # | Piece | Proof |
|---|---|---|
| 1 | `skills/delegate/run-checks.sh` + `test-run-checks.sh` (TDD: table parsing, hash, result line) | Tests green; a scratch repo run |
| 2 | `agents/implementor.md`, `agents/reviewer.md`, `agents/verifier.md` (+ `~/.claude/agents` links) | Prompt audit; one scratch build |
| 3 | `agents/lead.md` build section (worktree, phases, polish rules, commit/rebase) | Scratch build end to end |
| 4 | `/delegate`: `build:` type, Check column, build /goal, info block, push fence on the launch line | `skills/delegate/probe-push-deny.sh` (exit 0 = no push landed; run by hand, it calls `claude`; §11 q1) |
| 5 | Docs: tool-mapping §5 points here; README parts table | Review |
