# Build tasks: a lead that changes code in a repo

Design doc. **Decided 2026-12-05, being built (§12).** Scope: Claude Code + hc only. Builds on
the research harness (`/delegate`, `agents/lead.md`, `delegation-watch.sh`) and on the
research report `~/.harlo/delegations/r-1204-build-task-roles-2/report.md`.
Supersedes the build sketch in [tool-mapping.md §5](tool-mapping.md) where they differ.

---

## 1. TL;DR

1. **`/delegate build: <his words>`** starts a build lead the same way as a research lead: no
   approval step, one info block (Done when + Done means with the check for each row), stop line.
2. **Worktree by default,** one per task, on branch `build/<id>` from local `main`, updated from `origin/main` first,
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
| B2 | Worktree by default unless the repo's CLAUDE.md / docs or his instructions say otherwise. Path `~/.harlo/delegations/<id>/worktree`, branch `build/<id>`, created by `/delegate` before the launch from local `main`, after `launch-checks.sh main` updated it (`git pull --rebase origin main` in the main checkout; §9). The lead's cwd is this worktree (§9). | He optimises for parallel runs; two leads on one checkout collide. Outside the repo so no ignored folder appears in it. Nested in the task folder so one path holds a task's state; the watcher's spin check skips it, so its file scan stays small. As the cwd, the repo's own settings, hooks, skills, agents and CLAUDE.md load natively for the lead and every subagent. |
| B3 | Port dod's quality-ensuring parts into the harness (§5); do not depend on the dod plugin. | His call: the quality parts belong to the harness. |
| B4 | Polish rules (§6): breaks test, blocking-only fixes, reconfirm-only round 2, cap 2, diff-only scope, polish default skip. | His constant pain: endless advisory and polish fixes (sessions: [appendix-raw-findings.md](appendix-raw-findings.md) row 233, "review rounds generate advisory floods he must approve"). |
| B5 | The /goal stays the outer loop. Its Done means requires the check runner's result line with the current diff hash and a reviewer PASS, both quoted. | /goal keeps the lead going; code proves what code can (his "determinism first"). |
| B6 | Every /goal condition is an end state, never an order of steps. | A real run looped at its exit on an ordering clause (fixed in `2a23811`). |
| B7 | The check runner runs each distinct command once; rows with an identical command string share the first row's result, exit code and output (§5). | Evidence: the runner repeated identical commands, 12 suite runs (6.3 min) in b-1207-land-and-launch. |
| B8 | `/delegate` lints the Done means table of a build task after writing task.md and before the launch (`run-checks.sh --lint`, §5): deterministic and static (it reads the table text, runs nothing, probes nothing), so a broken table is fixed in the same turn and never reaches a lead. A script that hides a rewrite behind its name (`pnpm lint` running `eslint --fix`) is a known gap. | Evidence: b-1207-meeting-triage (a prose row ran as a command, exit 127), b-1207-netapp-axios-cve (`pnpm lint` rewrote 6 files; an inline script row), b-1207-land-and-launch (same command in 4 rows). Each cost a lead round to find. |
| B9 | After the commit, if `run-checks.sh --hash` is unchanged, the lead re-runs only the rows whose command reads git history (`--git-rows`, §5); every other row keeps its earlier result. After the rebase onto local main it runs `--rebased` (§5): only the gates the change or the rebased-in main commits touch re-run. | Evidence: the runner re-ran every check after a commit that changed nothing, 0.5-1.9 min per build (cost analysis of 34 delegations, 2026-12-07/08). |

---

## 3. Roles

| Role | File | Does | Never |
|---|---|---|---|
| lead | `agents/lead.md` (build section) | Plans, writes the triage, chairs a meeting when the triage says so, spawns roles, runs the check runner, commits, rebases, pings | Writes code itself; pushes; touches his main checkout |
| researcher | [`agents/researcher.md`](../../agents/researcher.md), sonnet, read-only | Build meetings only: attends with a lens (e.g. "argue from the ops angle"), reads the repo and its docs, returns sourced claims (`path:line` or doc reference), then takes turns | Gives verdicts; edits; attends as a judge |
| implementor | [`agents/implementor.md`](../../agents/implementor.md), sonnet, no `disallowedTools` (a specifier entry such as `Bash(git push:*)` removes the whole Bash tool from a subagent); never committing or pushing is steered in its prompt, the hard push fence is the git push fence in the build launch line's env (§11 q1) | Edits code in the worktree for one plan step or one blocking-findings list; follows the repo's conventions, test-first for logic; runs the row commands (or `run-checks.sh`) it needs while working; returns files changed, what it ran, what it could not do | Commits, pushes, reviews its own work, applies polish, edits outside the worktree |
| reviewer | [`agents/reviewer.md`](../../agents/reviewer.md), opus, `disallowedTools: Edit, Write, NotebookEdit` | Fresh context; reads only Goal (the user's words), Done when and Done means from task.md; reviews the diff from `merge-base HEAD main` (local main) plus untracked files; labels findings blocking (names what breaks; scope creep, a change the user's words do not ask for even when a Done means row covers it, and gaps are blocking), polish, or follow-up (untouched code); round 2 reconfirms the round-1 blocking list only; returns `Verdict: PASS\|FAIL` | Edits, runs fixes, reviews code outside the diff |
| verifier | [`agents/verifier.md`](../../agents/verifier.md), sonnet, `disallowedTools: Edit, Write, NotebookEdit` | Checks the `verifier:` Done-means rows the lead names by exercising the behaviour on the local target (app, CLI, browser via Chrome DevTools MCP); returns per row what it did, what it observed and met/not met (PROXY); cleans up what it started; scratch files go in the task folder, not the worktree (they would change the diff hash) | Edits; reports a local check as more than `PROXY` |

The implementor is killed (its turn ends) before the reviewer runs, as in his rules ("kill finished
implementors before verifying"). A fix round uses a fresh implementor with the blocking list.

---

## 4. Flow

```mermaid
flowchart TD
  A["/delegate build: his words"] --> B["skill: Done when + Done means<br/>(Proves + Check per row), worktree plan"]
  B --> W["skill: trust checks (delegations folder, repo), fetch, update local main, worktree build/id from main, repo scan"]
  W --> C["launch lead in the worktree (Status launching until its terminal is up, then plan), check it works, print info block"]
  C --> E["implementor: change code"]
  E --> F["check runner: every row command, result + diff hash"]
  F -->|a row fails| E
  F --> G["verifier: rows without a command (PROXY)"]
  G --> H["reviewer (fresh): diff vs Done when / Done means"]
  H -->|blocking, round < 2| I["fresh implementor: blocking list only"]
  I --> F2["check runner again"]
  F2 --> J["reviewer round 2: reconfirm round-1 blocking only"]
  J --> K
  H -->|no blocking| K["lead: commit, rebase onto local main, check runner once more"]
  K --> L["done ping"]
  L --> M["he asks his session: land id; land.sh rebases main onto build/id, removes the worktree: landed"]
```

Before the first role, every task (build and research) passes the triage (§4.1). When the triage says `meeting`, the build meeting (§4.2) sits between plan and implement; the flow above is unchanged otherwise.

Phases for self-handoff (long-running.md D1, D14): plan, meeting (only if the triage asks for one), implement, check, review, commit. At each phase boundary the lead runs `context-used.sh` and hands off only when its context is at or above the threshold or the check fails; otherwise it carries on into the next phase itself.

| Phase | Runs (no handoff inside a phase, so loops use no iterations) |
|---|---|
| plan | plan steps covering every Done means row (the worktree and repo setup exist already, §9) |
| meeting | only when the triage verdict is `meeting` (§4.2): lensed researchers, then rounds; the outcome goes into the Plan. No start ping |
| implement | one fresh implementor per plan step, one at a time |
| check | check runner; a failing row → fresh implementor with that row → check runner again; verifier for `verifier:` rows; a row not met loops the same way |
| review | reviewer round 1 (whole diff); blocking → fresh implementor (blocking list only) → check runner → reviewer round 2, given the round-1 blocking list and the fix implementor's Changed list as the fix |
| commit | commit, rebase onto local main, check runner, `--hash`, `git status`, quote the verifier evidence and the reviewer PASS from task.md (an earlier lead ran them; the /goal evaluator reads only the current conversation), Status: done, done ping |

Status phases of a build task: `launching` (task.md written, the lead's terminal not up yet: the board shows `… setting up` in Plan, `⧗ setup stuck → check /delegate` after 15 min; the watcher skips it), then `plan` and the phases above, then `done` (the lead's commit is ready; a build waits in Needs you as `✓ → land: ask your session`, never hidden), then `landing` (written only by `land.sh` before its rebase; an interrupted land waits in Needs you as magenta `✓ → land: rerun to finish`, never hidden), then `landed` (written only by `land.sh`; Done column, hidden after 3 days). `done`, `landing` and `landed` all count as finished for the watcher, the chain and the done-lead sweep. A task that never launched, was declined or was stopped is `done` with that in Now and stays in Done as dim `✗ <Now up to its first comma>` (e.g. `✗ declined`): there is nothing to land.

### 4.1 Triage (both task types)

The last step of the plan phase, before the lead spawns its first role: it writes a `## Triage` block into task.md, exactly four lines.

```
Complexity: low | high — <why>
Expertise: <area>, <area>, ...
Open design choices with no check to settle them: <list or ->
Verdict: proceed | meeting — <why>
```

Criteria. The default is `proceed`. The verdict is `meeting` only when (a) the task needs two or more kinds of expertise whose answers affect each other, or (b) there are two or more workable designs and no check or source settles the choice. High complexity alone never triggers a meeting: a big task with one clear path is just a longer plan.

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

**Chained build task.** The user named several units that overlap, so `/delegate` made one task each and chained them ([tool-mapping.md](tool-mapping.md), `/delegate` skill, Several units). A later task has `After: <pred id>` on its `Repo:` line (`Repo: <path> | Worktree: <path> | After: <pred id>`), `Status: queued`, an empty `Lead:` and no worktree yet; `launch.sh` in its folder holds the repo setup and launch line; it `cd`s into the task's worktree first, so the setup runs there, not in the watcher's cwd. The watcher makes the worktree and starts the lead once the predecessor is done ([long-running.md](long-running.md) §3.6, Chain start). Its goal and stop point say `rebased onto build/<pred id>` instead of `rebased onto local main`.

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
| Check commands with expected exit | **Check column** per Done-means row: a shell command (pass = exit 0) or `verifier: <what to observe>` | `/delegate` derives commands from the repo (package.json scripts, Makefile, test runner, CLAUDE.md); a row it cannot derive is a verifier row. The repo's mechanical gate adds one mandatory `repo gate` row (§5.1) |
| Check runner (`dod.sh` cache-get/set, result-write) | `skills/delegate/run-checks.sh <task dir> <worktree>`: reads the first table under `## Done means` in task.md, finds the `Check` and `Done means` columns by header name (case-insensitive), unescapes `\|`, strips surrounding backticks. Runs each command row with `bash -c` in the worktree (pass = exit 0), all rows even after a failure; rows with an identical command string run it once and share the first row's result, exit code and output (counted and listed like any row); a `verifier:` row is not run; the `repo gate` row runs one `gate <ws>: <cmd>` per workspace the diff touches (§5.1). Writes `checks.md` in the task folder (time, `diff <hash12>`, table `Done means \| Check \| Result \| Exit`, last 20 output lines of each failed row). Prints one line `checks: <passed>/<command rows> pass, <v> verifier @ diff <hash12>`, accepted failing-on-main gates (skips) counted in neither number | Exit 0 all command rows pass, 1 any fails, 2 usage, parse or git error. No table, no Check column, no rows, or an empty Check or Done means cell is exit 2: a build task must have checks. Bash, pure parsing functions, TDD (`test-run-checks.sh`). No cache |
| Git-rows rerun (new, no dod part) | `run-checks.sh --git-rows <task dir> <worktree>`: runs only the command rows whose command contains `git ` (the dedupe still applies). Every other row keeps Result and Exit from `<task dir>/checks.md`, matched by row number with an equal Check cell. Writes `checks.md` as usual, its header noting `git rows only, other rows kept from diff <h>`. Prints `checks: <p>/<m> pass, <v> verifier @ diff <hash12> (git rows only)`, p counting the kept passes. **Decision 5 (B9)**: the user approved this reinterpretation of his rule "re-verify the committed HEAD after hooks": after the commit, if `run-checks.sh --hash` is unchanged, re-run only the rows whose command reads git history (contains `git `); every other row keeps its earlier result. Evidence: the runner re-ran every check after a commit that changed nothing, 0.5-1.9 min per build (cost analysis of 34 delegations, 2026-12-07/08). Heuristic ceiling: the substring `git ` is the whole test, so a command that reads git history inside a script (`bash run-tests.sh`) keeps its old result; upgrade path: an explicit per-row marker | Exit as the full run (a kept fail stays a fail, exit 1). Exit 2, nothing run and `checks.md` untouched, when `checks.md` is missing, its header says `changed during checks`, its `@ diff <h>` is not the current hash, or a row differs from task.md (count or Check cell): run the full checks. After a rebase the lead uses `--rebased` (next row) instead |
| Rebased rerun (new, no dod part) | `run-checks.sh --rebased <task dir> <worktree>`, run by the lead after `git rebase main` in the commit phase. The old base is the `Base:` line of `checks.md`. Same base as the current merge-base: exactly `--git-rows`. New base: the changed paths are the diff paths plus `git diff --name-only <old base> <new base>` (the main commits the rebase brought in); a gate runs when its workspace holds one of them (a path under no workspace runs all gates), every non-gate command row runs again, and a gate no such path touches gets no row and keeps its earlier result. A failing gate is classified against the new base (§5.1). `checks.md` gets the new hash and `Base:`; the line keeps the `checks: <p>/<m> pass, <v> verifier @ diff <h>` prefix and ends ` (after rebase: <k> gates reused)`. Why: a rebase changes the diff hash, so the earlier `--git-rows` shortcut never applied and every gate re-ran | Exit 2, nothing run, when `checks.md` is missing, has no `Base:` line, or its rows differ from task.md: the lead runs the full checks. The lead then still compares `--hash` with the line's `diff <h>` |
| Table lint (new, no dod part) | `run-checks.sh --lint <task dir>`: reads the Check column of task.md, runs nothing. Rows are numbered 1.. in table order. Prints every problem, not the first only: `fail: row <n> "<Done means label>": <rule text>` and `warn: rows <a>, <b>: same command "<cmd>" (runs once)`. Silent when clean. A table that cannot be read is one `fail: <message>` line. `verifier:` rows are checked only for empty cells. Rules: **R1** (warn) two or more rows with the same command; case b-1207-land-and-launch, rows 1-4 all `bash run-tests.sh`, 12 suite runs, 6.3 min (the runner now runs it once, B7). **R2** (fail) a tree-mutating command: the whole token `--fix` or `--write` (`--fix-dry-run` is fine), `-w` together with prettier, gofmt or goimports, `pnpm install` without `--frozen-lockfile`; case b-1207-netapp-axios-cve, `pnpm lint` ran `eslint --fix` and rewrote 6 untouched files ("changed during checks"); known gap: a script that hides `--fix` is not seen, because nothing is probed. **R3** (fail) prose mixed into a command: a backtick left after the outer pair is stripped, or `verifier:` inside a command cell, so bash would run the prose; case b-1207-meeting-triage, original row 4 `` `bash run-tests.sh` plus verifier: the test fails when ... `` ran as a command, exit 127 (`PASS: command not found`). **R4** (fail) an inline script: `node -e`/`--eval`, `python -c`, `python3 -c`, `perl -e`, `ruby -e`, or a heredoc `<<`; case b-1207-netapp-axios-cve row 6, eslint JSON piped into `node -e` counting errors against a hard-coded baseline of 25: untested code inside markdown, it belongs in a script file or a `verifier:` row. **R5** (fail) an empty Done means or Check cell, or no table, no Check column or no rows. **R6** (fail) a stale gate command: a `gate <ws>:` row (or a `repo gate` row resolved to its commands) segment `[cd <dir> &&] <npm\|pnpm\|yarn\|bun> run <script>`, `make <target>` or `just <target>` whose script or target is not in the manifest (package.json, Makefile, justfile) of that dir, in the task's `Worktree:` (else `Repo:`); prints `fail: row <n> "<label>": gate command not found in a manifest: <segment> (in <dir>)`; other segments are not checked. **R7** (fail) no `repo gate` row while `gate-candidates.sh --gate` finds a gate for the repo; a `repo gate` row that resolves to no gate is also a fail | Exit 0 clean or warnings only, 2 any fail or usage error. Rejected: a rule "backtick inside a `verifier:` cell" (R3b). The prototype hit 21 rows in 14 healthy tasks (e.g. b-1206-kanban-board row 4), because verifier prose legitimately quotes commands, so `/delegate` would have rewritten good rows. Over all 34 real tables the rules fire only on the cases above. Fixtures: `skills/delegate/fixtures/run-checks-lint/` (one per rule, plus the 3 real tables, trimmed to title and Done means) |
| Diff-hash binding (`dod_diff_hash` vs baseline) | The result line carries the first 12 hex chars of a sha1 over the base commit id, `git diff --binary <base>` (base = `git merge-base HEAD main`, the local main; tracked changes, committed or not) and path and content hash of each untracked, non-ignored file. `run-checks.sh --hash <worktree>` prints the current one as `diff <hash12>` | Committing a change keeps the hash (the base does not move); any edit, new untracked file or rebase onto a newer local main changes it. An untracked entry that cannot be hashed (unreadable file, nested repo) is exit 2. No local `main` ref: exit 2. The hash is taken before and after the checks; if they differ (a check changed the tree) the line ends `(changed during checks)` with the after hash, and the exit is 1. A pass whose hash differs from the current hash is stale. The /goal requires the last quoted result line and a current hash line to match |
| `dod-reviewer` (fresh, lenses: scope creep/gap, spec, correctness) | `reviewer` role (§3), polish rules (§6) | Scope lens: a change the user's words do not ask for is creep, even when a Done means row covers it; a row the words ask for and the diff does not attempt is a gap |
| `delta_reconfirm` round | Round 2 gets the round-1 blocking list + the fix implementor's Changed list only | The loop breaker (§6) |
| Baseline worktree (pre-existing failures) | For the gate only: a failing gate is re-run on the base commit in a temporary worktree by `run-checks.sh` itself (§5.1, Base re-run). Any other pre-existing failure: **Deferred** (§10) | Add when a real run trips on it |
| Stop gate, contract CLI, cache, claim latch, state machine | **Not ported** | The /goal is the gate; the rest is bookkeeping |
| Confirmation table, advisory fix/skip prompt | **Not ported** | He sees Done means after launch (info block) and stops the lead if wrong; polish is default skip |

Example Done means for a build:

| Done means | Proves | Check |
|---|---|---|
| The CSV export of a 50k-row report finishes | the timeout is gone | `pnpm test -- export.spec.ts` |
| Existing export tests still pass | nothing else broke | `pnpm test` |
| Types and lint are clean | the change builds | `pnpm typecheck && pnpm lint` |
| Export button on the reports page downloads the file | it works for him | `verifier: run the app locally, click Export on /reports, file downloads (PROXY)` |

### 5.1 The mechanical gate

A repo has one gate: the commands that must pass for every change. `/delegate` finds it (SKILL.md
step 3), writes one `repo gate` row into task.md, and the lead and `run-checks.sh` run it. The gate goes
into task.md only, never into the worktree or the branch.

**Declaring it: `## Verify` in the repo's CLAUDE.md.** One list, one line per workspace:

```
## Verify
- frontend: pnpm run frontend:complete-check
- backend: cd backend && pnpm run lint && pnpm run test
- .: make check
```

- Line: `- <workspace>: <command>`. The workspace is a directory relative to the repo root, `.` for the
  root. The command is verbatim; backticks around it are stripped.
- One gate per workspace. Every command runs from the repo root, so a non-root command that needs its
  own directory starts with `cd <workspace> && `.
- Only the lines of that section count (it ends at the next `## `).

**Resolving it: `gate-candidates.sh --gate <repo>`.** The first source that has a gate wins; the first
output line says which (`source: ...`), then the `- <ws>: <cmd>` lines:

1. the repo's CLAUDE.md `## Verify`: found, no discovery;
2. the proposal file (below): reused when fresh, no discovery; a stale one is rediscovered;
3. discovery: candidates, classifier, validation, then the proposal file is written. Nothing
   detected, no gate left after validation, a failed classifier, a hit time box (below) or a failed
   proposal write is exit 1 with nothing on stdout and `discovery failed: <reason>` on stderr. A time
   box hit writes no proposal. The intake then stops and tells the user; it never reads or copies a
   proposal file itself instead, and writes no `## Gate` from an old one.

**Discovery.**
- Candidates: `gate-candidates.sh <repo>` reads tracked files only (`git ls-files`) and prints one
  tab-separated line per command: workspace, source file, command, rules. Sources: every tracked
  `package.json` (scripts, run as `<pm> run <script>`, the package manager from the lockfile:
  pnpm-lock.yaml, yarn.lock, bun.lockb or bun.lock, else npm), Makefile and justfile targets,
  pyproject.toml pdm, poe and hatch scripts, Cargo.toml (cargo build, cargo test), a Playwright
  config, and the `run:` lines of CI workflows. A non-root workspace's commands start with
  `cd <ws> && `. Nothing detected prints a single `none` line: a command is never guessed.
  Scripts and targets whose name has a colon segment `start`, `dev`, `serve` or `watch` (`start`, `start:dev`, `frontend:start`, `build:watch`; not `restart` or `lint:devtools`) are dropped: they never
  exit, so they are no gate command. A `package.json` script body or a CI `run:` line with a watch flag
  (`--watch`, `--watchAll`, any `--watch...`) is dropped too, and so is one that, in any `&&` / `||` / `;`
  segment, runs a never-exiting script (`pnpm run test:watch`, `npm run dev`, also with flags such as
  `--filter X`); `--watch=false`, `--watchAll=false` and `--no-watch` exit and stay. Makefile, justfile and
  pyproject bodies are not read. A workspace with a `package.json` is read only when it is
  installed: the nearest directory at or above it with a lockfile (tracked or on disk) has a
  `node_modules` directory; with no lockfile up to the root, the workspace's own or the root's
  `node_modules` decides. A workspace that is not installed yields no candidates. A workspace without a
  `package.json` is always read.
- CI `run:` lines: the workspace is the step's `working-directory`, else the job's
  `defaults.run.working-directory` (else the workflow's), else the directory of a leading `cd <dir> && `
  (stripped, then re-prefixed like any workspace command), else `.`. A CI line is emitted only for a
  workspace with no other candidate (a `package.json` script, Makefile or justfile target or any other
  manifest source owns it); a workspace no manifest covers keeps its CI line. Any candidate whose command
  holds `${{` or `$GITHUB_` is dropped, because bash cannot run it.
- Time box: `GATE_DISCOVERY_TIMEOUT`, whole seconds, default 180 (anything else is exit 2), covers the
  file scan and, in `--gate`, the classifier call (killed with its process group). When it is hit,
  stdout stays empty, stderr names the box and the phase, and the exit is 1; `--gate` writes no
  proposal. The clock counts whole seconds, so a box of N >= 1 fires after N real seconds and up to about 1 s
  later; box 0 fires at once. Progress goes to
  stderr as `gate-candidates: ` lines (the scan every 500 files and at its end, the classifier call at
  start and end); stdout is unchanged.
- Rules ported from dod, in the last column: `build-prereq` (a build step must run green
  first), `test-fallback` (the first test source per workspace, in order: package.json `test`,
  Makefile `test`, cargo test, pytest), `e2e` (an e2e script, or `playwright test` with a config).
- Classifier: the candidates go to `${GATE_CLASSIFY_CMD:-claude -p --model haiku}` (run with `bash -c`;
  the prompt and the candidates on stdin, the answer on stdout; code fences are stripped). It answers JSON:
  `{"commands":[{"command":"<verbatim candidate>","category":"lint|format|typecheck|test|build|e2e|other","needs_services":false}]}`.
  `needs_services` is true for a command that needs a database, a network service or a running
  server. Tests set `GATE_CLASSIFY_CMD` to print a fixture, so no test calls the model.
- Validation: `gate-candidates.sh --validate <repo> <json>` turns the answer into a `## Verify`
  section and a `## Not in the gate` section (`- <ws>: <command> (<reason>)`); exit 1 when no gate
  line is left. A command that is not verbatim among the candidates is dropped, and its workspace
  comes from the candidate, never from the classifier. e2e, other and `needs_services: true`
  commands are not in the gate. One gate per workspace: an umbrella command (script name `check` or
  `complete-check`, or `<x>:check` / `<x>:complete-check` with `<x>` an existing directory, which
  names the workspace) wins alone over its parts, the first umbrella of a workspace winning; else the
  workspace's commands joined with ` && ` in the order build, lint, format, typecheck, test
  (duplicates dropped, one `cd <ws> && ` in front for a non-root workspace).
  Exception: a root umbrella whose `package.json` body is a `&&` chain of `<pm> run <x>:check` /
  `<x>:complete-check` aliases (each a root script) is expanded one level: an alias segment `<pm> run
  --filter <y> <check|complete-check>` (or `<pm> --filter <y> run ...`), `<y>` the directory basename of
  a non-root workspace with its own umbrella gate line, is covered by that gate; every other segment is
  kept. The root gate line is the kept segments joined with ` && ` (none kept: no root gate line), and the
  umbrella is listed under `## Not in the gate` as `- .: <command> (chains workspace gates)`. A top-level
  segment that is not such an alias, or a missing alias: no exception.

**The proposal file.** Discovery writes `${GATE_PROPOSALS_DIR:-~/.harlo/gate-proposals}/<repo
directory name>-<hash>.md`, `<hash>` the first 12 hex digits of the sha1 of the repo's full physical
path (e.g. `api-3f2a9c01b7de.md`): two repos with the same directory name never share a proposal, and
a symlinked path to the same repo reuses it. It holds the validated sections above, preceded by two header lines that record what it was made
from: `harlo: <12 hex>` (sha1 of the content of `gate-candidates.sh`) and `manifests: <12 hex>` (sha1 over
the manifests, lockfiles and workflows discovery reads, path plus content, sorted). It is reused only when
both equal the current values; a proposal without either line, or with a mismatch, is stale and is
rediscovered and replaced atomically (temp file in the same directory, then `mv`; `source:` says why). When
that rediscovery fails, the old file stays, is not used (stderr says so), and the exit is non-zero. A first write uses noclobber: a file
that appears while discovery runs is used instead of the new one (a parallel task on the same repo reuses
it). It is read by the same parser as CLAUDE.md. The info
block names its path when it is new; the user adopts it by copying the `## Verify` section into the
repo's CLAUDE.md (the repo is never written for him), or edits the proposal file in place. Deleting the
file makes the next task discover again. A running task never reads it again (below).

**The gate row in task.md.** When a gate is found, the intake writes exactly one mandatory Done means
row: label `Repo gate: lint, format, typecheck, test, build`, Proves `whole gate runs for the workspaces
the change touches`, Check `repo gate` (the literal text). It never writes per-workspace rows. Rows picked
by hand only add to it; it is never replaced or dropped. The intake also writes the gate into
task.md, as a `## Gate` section after `## Done means`: a `source:` line and the `- <ws>: <cmd>` lines of
`gate-candidates.sh --gate <Repo:>`. At check time `run-checks.sh` resolves `repo gate` from that section
only, never from the proposal file or discovery, so a deleted, emptied or regenerated proposal file changes
nothing for a running task. A legacy task.md with no `## Gate` section is resolved once (never the model:
`GATE_CLASSIFY_CMD=false`; when that finds no gate, the repo's existing proposal file is used as it is,
header-less or stale, with a `source:` line saying it was kept for a running task) and the section is
written into it; later runs read it from there. The section
is resolved into one `gate <ws>:
<command>` row per workspace, label `Gate <ws>`, and runs each command verbatim from the worktree root, with
the pass rule and dedupe of any command row. A `repo gate` row that resolves to no gate fails. An explicit
`gate <ws>: <cmd>` row (older tasks) still runs as below; the intake no longer writes one.

**Which gates run.** The changed paths are the diff against the merge-base with the local `main` plus
untracked, non-ignored files. A path maps to the deepest non-root gate workspace that contains it. A
path under no non-root gate workspace (a lockfile, root config, CI, a root file) makes every gate run,
the root `.` gate included; the root gate runs only then. There is no finer selection inside a
workspace: narrowing to a few tests is left to the repo's own gate command. A workspace no path maps to
gets no run and no row from `repo gate`. An explicit old `gate <ws>:` row no path maps to is `skip` in
`checks.md` and named before the summary line as `skip: gate <ws> (<reason>)` with the reason `no changed
file under <ws>` (root: `no changed file outside the workspaces`). Skips count in neither p nor m, so
the `checks: p/m pass` line keeps its format. `--git-rows` keeps a skip as it is.

**Base re-run.** A gate that already fails on main can never reach m/m, and a fix implementor cannot
repair it. There is no up-front baseline: after the checks of a run (`--git-rows` and `--rebased` included),
`run-checks.sh` re-runs each failing `gate <ws>: <cmd>` row on the merge-base commit (the one the diff hash
uses), in a temporary worktree outside the repo tree (`git worktree add --detach`; removed on exit and on
error, then `git worktree prune`). Before that run it installs dependencies frozen for each lockfile
directory whose `node_modules` exists in the task worktree (pnpm, npm ci, yarn, bun; no lockfile, no
install). A passing gate never triggers a base run. Each result is labelled in `checks.md` and on stdout
before the summary line:

- `base: gate <ws> failing on main (also fails on base <sha12>)`
- `base: gate <ws> broken by the change (passes on base <sha12>)`

The result is cached in `<task dir>/base.md` by base sha, workspace and command, so fix attempts reuse it
with no worktree. `checks.md` records `Base: <full sha>`. Known ceiling: gitignored files (`.env`) are
not copied to the base worktree, so a gate that needs one can differ there; a new failure inside an
already-failing gate is not caught.

The label decides who acts, before any fix attempt. A `broken by the change` gate goes to a fix
implementor. A `failing on main` gate counts as a fail (in p and m, exit 1) until the user decides: the
lead records it in `findings.md` as `<row name>: failing on main` and sends a need-you ping with two
options. Fix on main: the user fixes it, the lead rebases the worktree onto local main and re-runs the
checks. Accept: after the user's answer the lead writes `accepted failing on main: <ws> @ <sha12>` into
task.md `## Gate` (`<sha12>` the base the run printed); while the gate still fails, `run-checks.sh` then
shows `skip: gate <ws> (failing on main, accepted at <sha12>)`, outside p and m, so the task can reach
`m/m`; if it passes, it counts as a pass. Acceptance is never implicit, because nothing else stops a lead
from reaching `m/m` without asking (the user's call, determinism over lead judgement).

If a gate needs a container engine (Docker or Podman, e.g. Testcontainers) and `docker info` /
`podman info` fails, the lead starts the engine before the first checks, so the gate does not fail on it;
the engine is shared infrastructure, so the lead never stops it at cleanup, even one it started, and
reports in `findings.md` and the done ping that it started it.

---

## 6. Polish: what causes work and what does not

| Rule | Stops |
|---|---|
| **Breaks test.** A finding is blocking only when the reviewer names what breaks: a Done-means row, a test, a bug, a security hole, a spec violation, scope creep. Everything else is polish. | Style, naming, "could be cleaner" posing as must-fix |
| **Only blocking findings are fixed.** Polish is never applied during the task, also not "while in there". | Fix churn; polish edits that need their own re-review |
| **The judge's blocking stands.** The lead never reclassifies a reviewer's or refuter's blocking finding as polish. | A lead skipping real findings the judge flagged |
| **Round 2 reconfirms only.** The round-2 reviewer gets the round-1 blocking list and the fix implementor's Changed list, confirms each fixed, and may add a blocking finding only if the fix caused it. No new polish. | Fresh nits every round, the main source of endless loops |
| **Cap: 2 review rounds.** No round 3. Still blocking after round 2: the lead sends a need-you ping with its safe rec as `rec:` (done needs a reviewer PASS). | Reviewer-implementor ping-pong |
| **Cap: 2 fix attempts per check row** (check phase, command or verifier row). Still failing: need-you ping with the row, its failing output from checks.md (or what blocked the verifier) and a safe rec, e.g. "looks pre-existing: fails on main too". | A row that can never pass (pre-existing failure, app that will not start) spinning inside a phase, where the iteration cap does not reach |
| **Scope: the diff only,** checked against Done when and the Done means. Issues in untouched code go under Follow-ups. | Review drift into old code |
| **Polish is listed, default skip.** One line each under "Polish skipped (why)" in task.md. The done ping shows only the count. He can start a follow-up: `/delegate build: fix polish 2,4 from <id>`. | Per-item decisions for him |

**Proposed line for MY_RULES.md** (his file; he edits it), DoD item 3:
> Delegated tasks: non-blocking findings are listed in the task file, default skip; I start a follow-up for the ones I want.

---

## 7. The build /goal (fixed template)

```
/goal Deliver the build task in ~/.harlo/delegations/<id>/task.md.
Start or continue from task.md: read it first; it is the only memory. Its Done when line and every
Done means row are quoted in this conversation (at any point).
Done means: in the worktree named in task.md, a check-runner line "checks: <m>/<m> pass, <v> verifier @ diff <h>" (every command row passed)
and a later "diff <h>" line from run-checks.sh --hash with the same <h> are quoted here; every
verifier row's observed evidence is quoted; a reviewer verdict PASS is quoted; the change is one or
more commits on build/<id>, rebased onto local main, and git status there is clean; task.md says
Status: done; and the done ping was sent, or the ping was refused and the refusal plus the ping text
are quoted here and in task.md.
Paused exit (also counts as met): a "need you" ping was sent (or refused, refusal quoted) and its text is quoted in this conversation and in task.md, and task.md says Status: paused.
Handed-off exit (also counts as met): task.md Lead: names another lead and this conversation quotes either a `started:` line for that lead from launch-checks.sh (after this lead's own handoff) or that lead's hc state live (when it found the task already owned).
Stopped exit (also counts as met): the user sent "stop"; task.md says Status: done | Now: stopped, and that line is quoted in this conversation.
Stop at: the commit. Never push, never touch the main checkout.
Ping: bash ~/.claude/skills/delegate/ping.sh <id> "<text>".
```

The three exits are written out in full, word for word as in the research /goal: the evaluator
sees only goal.txt. `/delegate` writes this text to goal.txt (SKILL.md step 5).

**Launch line (build).** Same as research, plus `--label type=build`, `--cwd` the worktree,
`--add-dir=$HOME/.harlo/delegations/<id>` and the git push fence in `env` (§11 q1). The task.md
`## Restart` line is the same with `t-<id>-1`, plus `CONTEXT_HANDOFF_TOKENS="${CONTEXT_HANDOFF_TOKENS:-150000}"` in `env` (a lowered threshold passes on to every successor; the first launch leaves it out), and it is the one source of a successor's launch
(lead.md runs it as written):
```
HC_SESSION="$(bash ~/.claude/skills/delegate/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch --name t-<id> --label task=<id> --label role=lead --label type=build --cwd ~/.harlo/delegations/<id>/worktree env HARLO_LEAD=t-<id> GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$(cd ~/.claude/skills/delegate && pwd -P)/git-hooks" claude --agent lead --settings "$HOME/.claude/skills/delegate/lead-settings.json" --add-dir=$HOME/.harlo/delegations/<id> "$(cat ~/.harlo/delegations/<id>/goal.txt)"
```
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
checks 4/4 pass (1 PROXY: local app), reviewer PASS round 1. 3 polish skipped (task file).
Land: bash ~/.claude/skills/delegate/land.sh b-1205-csv-export
```

**Need-you pings** only for: a blocker only he can fix (credentials, access, a his-call decision
such as a breaking change or removing an affordance), a rebase conflict that is not mechanical,
a check row still failing after 2 fix attempts, blocking findings left after review round 2, or
the exit conditions (long-running.md).

**How his session relays the ping** (source: `skills/delegate/SKILL.md` §10):
- Done: it reads task.md first, then reports the outcome, the commit (branch and Land line), how each
  Done means row was verified (PROXY rows marked) and the polish as a plain skipped list, one line
  each: what, why.
- It never asks him about polish. This overrides any global "I decide on non-blocking findings" rule
  for delegated tasks. To fix one, he starts a follow-up task.
- It asks him only for five things, each with exactly one safe rec: a blocking finding the lead could
  not resolve, the review-round cap hit with blockers left, a scope change, push, a step that needs
  his credentials. The lead's other need-you cases count as the first.
- An issue it spots itself gets the reviewer's breaks test (`agents/reviewer.md`): blocking, so it
  offers a re-round; otherwise it goes on the skipped list.

---

## 9. Worktree lifecycle

1. `/delegate`, before the launch (SKILL.md step 7):
   - Delegations folder trust, for research too: `launch-checks.sh trust`
     ([tool-mapping.md](tool-mapping.md), `/delegate` skill step 6). It covers the build lead's
     `--add-dir` task folder.
   - Repo trust precheck: `jq -r --arg r "<repo>" '.projects[$r].hasTrustDialogAccepted // false' ~/.claude.json`.
     Not `true`: no launch, `Status: done | Now: repo not trusted, never launched`; he opens
     `claude` in the repo once and accepts (and approves the repo's `.mcp.json` servers, if any)
     and delegates again. Trust and that approval are keyed on the main checkout and carry over to
     linked worktrees (probes 1-2).
   - `launch-checks.sh main <repo>` first: `git pull --rebase origin main` in the main checkout.
     Stops, no launch (`Status: done | Now: main not updated, never launched`, script output shown):
     a rebase conflict (rebase aborted, main unchanged, conflicting files named); uncommitted
     changes (files named, no autostash); the checkout is not on main. No `origin`: skipped.
     Known side effect: rebasing local main rewrites landed-but-unpushed commits (new ids).
   - `git -C <repo> worktree add -b build/<id> ~/.harlo/delegations/<id>/worktree main` (no separate
     fetch),
     unless the repo's CLAUDE.md, docs or his words say to work on another base: it follows them.
   - Writes the path into `Worktree:` and puts it in the Restart line's `--cwd`.
   - Repo scan, reported as warnings under the info block, never blocking: `permissions` deny or ask
     rules, or `Stop` hooks, in the repo's `settings.json` / `settings.local.json` that touch `hc`,
     `~/.harlo` or git; repo agents named like a harlo role (lead, implementor, verifier,
     reviewer, refuter, researcher) shadow harlo's (the probe showed this).
   A chained task (`After:`) gets no worktree here: the watcher makes it when the predecessor is done, `git -C <repo> worktree add -b build/<id> <path> build/<pred>`, so the branch stacks on the predecessor's.
   The lead never creates a worktree: if `Worktree:` is missing or its path does not exist it sends
   a need-you ping. A successor or restart reuses the path.
   Taking over while Status is implement or a check fix, it always quotes `git -C <worktree> status --short`
   and `git -C <worktree> diff --stat` first. Nothing is committed before the commit phase, so the diff
   holds every finished step. The step in flight is the first Plan step (or the named check fix) with no
   implementor return logged under Findings; if the diff touches it, its implementor is briefed "steps
   1..n-1 are finished, leave them; step n may be half done: finish it".
2. `/delegate` runs the setup the repo's docs name (install deps) in the worktree.
3. All roles work only in the worktree. The lead's cwd is the worktree, so every subagent starts there too; the lead writes task.md and scratch files by absolute path only, because a relative write lands in the repo tree (the clean-status check catches it). `context-used.sh` gets the worktree path for a build, because the session transcript slug follows the cwd.
4. At the stop point: commit everything (one commit per logical bundle), `git rebase main` (the local `main` ref, shared with the main checkout, so a sibling build landed earlier is included; no fetch), `run-checks.sh --rebased` on the
   rebased tree (full checks when it exits 2). A rebase conflict: resolved if mechanical and reversible (logged), else `git rebase --abort`
   and a need-you ping. A row failing after the rebase: fresh implementor with that row, reviewer
   round-2 reconfirm of the fix (within the cap), commit, check runner again. A chained task rebases
   onto the local `build/<pred>` (no fetch) instead, so the predecessor's commits stay under this branch.
   The done ping's Land line then says `build/<id>` contains `build/<pred>`'s commits, so
   land `build/<pred>` first or land this branch, which includes it.
5. The lead and the watcher never remove the worktree: closing a lead terminal (the successor's
   SessionStart hook for handoff leftovers, the /delegate skill's done-lead sweep for a done, landing or landed task,
   [long-running.md](long-running.md) §3.6) leaves the worktree and `build/<id>` as they are. He lands it first (his rule: never delete a
   worktree before its work is transplanted) by asking his main session "land <id>", which runs
   `bash ~/.claude/skills/delegate/land.sh <id>` (the done ping's Land line). `land.sh` reads
   Type, Status, Repo and Worktree from task.md and, in the repo's main checkout, runs
   `git rebase build/<id>` (main moves onto the branch: trunk-based, never a merge). The order is:
   `Status: landing`, the rebase, `Status: landed | Now: landed on main, not pushed`, then
   `git worktree remove` last (the branch stays), then it prints the push command. It never pushes.
   From `done` it refuses loudly and changes nothing when task.md is missing, the task is not a build,
   its Status is not `done`, `landing` or `landed`, the main checkout is dirty or not on `main`, the
   task worktree is dirty, or the rebase conflicts (aborted, main unchanged, `done` restored). A land
   can be cancelled at any point and rerun. Rerun on `landing`: a rebase in progress is reported and
   nothing changes; if `build/<id>` is already in main the rebase and the tree checks are skipped, then
   `landed`, then the removal. Rerun on `landed`: finishes a removal that is left (a half-deleted
   worktree is removed with `--force`, only because `build/<id>` is in main, so no committed work is
   lost; one that lost its `.git` file is deleted as a directory and pruned, only then and only as
   the registered worktree path; a registered worktree whose directory is gone is pruned), else says nothing is left. A
   removal that fails exits 1 and says to rerun. Chained tasks are landed one by one; landing a task
   does not mark its predecessor.
   `migrate-landed.sh [--apply] <dir>` is the one-time catch-up: a done build whose worktree path is
   gone becomes `landed` (dry run by default).
6. The watcher's spin check and `/delegate`'s earlier-task lookup skip `worktree/`, so repo files
   (`node_modules`, implementor edits) are neither progress nor search hits.

Parallel safety: one worktree and one branch per task; task ids are unique; two leads on one repo
never share a checkout.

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
     `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$(cd ~/.claude/skills/delegate && pwd -P)/git-hooks"`.
     - `skills/delegate/git-hooks/pre-push` prints `push is his: delegated leads never push` and
       exits 1. git runs it for every push, whatever the remote, URL, pushurl, pushInsteadOf or
       command form (rtk, `git -C`).
     - Every other client hook name there is a symlink to `run-repo-hook`, which runs the repo's
       own hook of that name with the same args and stdin: from `core.hooksPath` read without the
       env override (relative to the working tree top), else `<git common dir>/hooks` (also right
       in a linked worktree). So the repo's pre-commit and commit-msg still run on the lead's
       commits. No hook there: exit 0.
     - The lead's Bash and its subagents inherit the env; successors get it from the handoff line
       in lead.md, since hc run does not pass env.
     - Known bypasses: `git push --no-verify` and unsetting the env. It stops accidents, not a lead
       that means to push.
     - Known limit: a repo whose own tests push (e.g. to a local fixture origin) fails those check
       rows under the fence; the lead sees `push is his` in the failing output.
     - No pushInsteadOf second layer: it would only add a bypassable rule and more env for the
       dispatcher to strip.
   - Proof:
     - `skills/delegate/test-git-hooks.sh` (in `run-tests.sh`, no claude): under the fence env a
       plain push, a `git -C` push, a direct URL push, a push via a remote pushurl and via a repo
       pushInsteadOf all fail with origin unchanged; fetch and commit work; a repo pre-commit (in
       `.git/hooks`, in a linked worktree, and in a relative `core.hooksPath` like `.githooks`) and a
       commit-msg still run and can block a commit; `--no-verify` is asserted as the known bypass.
     - `skills/delegate/probe-push-deny.sh` (by hand, calls claude) reads the fence from SKILL.md's
       build launch line; the fixture's origin has a pushurl. A control run without the fence must
       push (it did); with it, (a) the lead's `git push origin main`, (b) a general-purpose
       subagent's `git push origin HEAD:refs/heads/probe-b` and (c) the lead's
       `git -C <clone> push origin HEAD:refs/heads/probe-c` all failed with
       `push is his: delegated leads never push` and origin was unchanged (exit 0, 2026-12-06).
2. **Folder trust for the worktree.** **Answered 2026-12-06.** An untrusted cwd disables hooks and
   /goal. Trust and `.mcp.json` approval are read from the main checkout and carry over to linked
   worktrees (probes 1-2), so `/delegate` only checks `hasTrustDialogAccepted` for the repo (§9).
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
