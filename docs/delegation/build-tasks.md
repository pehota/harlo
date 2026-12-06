# Build tasks: a lead that changes code in a repo

Design doc. **Decided 2026-12-05, being built (§12).** Scope: Claude Code + hc only. Builds on
the research harness (`/delegate`, `agents/lead.md`, `delegation-watch.sh`) and on the
research report `~/.harlo/delegations/r-1204-build-task-roles-2/report.md`.
Supersedes the build sketch in [tool-mapping.md §5](tool-mapping.md) where they differ.

---

## 1. TL;DR

1. **`/delegate build: <his words>`** starts a build lead the same way as a research lead: no
   approval step, one info block (Done when + Done means with the check for each row), stop line.
2. **Worktree by default,** one per task, on branch `build/<id>` from up-to-date `origin/main`,
   unless the repo's or his instructions say otherwise. Optimised for parallel runs.
3. **Stops when all changes are committed** on that branch (one commit per logical bundle), rebased onto current main, working tree clean. He lands it on main and pushes.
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
| B1 | Stop point: all changes committed on `build/<id>` (one commit per logical bundle, his commit rule), rebased onto current `main`, working tree clean. Push, landing on main and prod checks are his. | His words (2026-12-05): "the build initially could also stop at the commit". Push = deploy stays his. |
| B2 | Worktree by default unless the repo's CLAUDE.md / docs or his instructions say otherwise. Path `~/.harlo/worktrees/<id>`, branch `build/<id>`, created from `origin/main` after a fetch. | He optimises for parallel runs; two leads on one checkout collide. Outside the repo so no ignored folder appears in it; outside the task folder so the watcher's file scan stays small. |
| B3 | Port dod's quality-ensuring parts into the harness (§5); do not depend on the dod plugin. | His call: the quality parts belong to the harness. |
| B4 | Polish rules (§6): breaks test, blocking-only fixes, reconfirm-only round 2, cap 2, diff-only scope, polish default skip. | His constant pain: endless advisory and polish fixes (sessions: [appendix-raw-findings.md](appendix-raw-findings.md) row 233, "review rounds generate advisory floods he must approve"). |
| B5 | The /goal stays the outer loop. Its Done means requires the check runner's result line with the current diff hash and a reviewer PASS, both quoted. | /goal keeps the lead going; code proves what code can (his "determinism first"). |
| B6 | Every /goal condition is an end state, never an order of steps. | A real run looped at its exit on an ordering clause (fixed in `2a23811`). |

---

## 3. Roles

| Role | File | Does | Never |
|---|---|---|---|
| lead | `agents/lead.md` (build section) | Plans, creates the worktree, spawns roles, runs the check runner, commits, rebases, pings | Writes code itself; pushes; touches his main checkout |
| implementor | [`agents/implementor.md`](../../agents/implementor.md), sonnet, no `disallowedTools` (a specifier entry such as `Bash(git push:*)` removes the whole Bash tool from a subagent); never committing or pushing is steered in its prompt, the hard push fence is the git push fence in the build launch line's env (§11 q1) | Edits code in the worktree for one plan step or one blocking-findings list; follows the repo's conventions, test-first for logic; runs the row commands (or `run-checks.sh`) it needs while working; returns files changed, what it ran, what it could not do | Commits, pushes, reviews its own work, applies polish, edits outside the worktree |
| reviewer | [`agents/reviewer.md`](../../agents/reviewer.md), opus, `disallowedTools: Edit, Write, NotebookEdit` | Fresh context; reads only Goal (his words), Done when and Done means from task.md; reviews the diff from `merge-base HEAD origin/main` plus untracked files; labels findings blocking (names what breaks; scope creep and gaps are blocking), polish, or follow-up (untouched code); round 2 reconfirms the round-1 blocking list only; returns `Verdict: PASS\|FAIL` | Edits, runs fixes, reviews code outside the diff |
| verifier | [`agents/verifier.md`](../../agents/verifier.md), sonnet, `disallowedTools: Edit, Write, NotebookEdit` | Checks the `verifier:` Done-means rows the lead names by exercising the behaviour on the local target (app, CLI, browser via Chrome DevTools MCP); returns per row what it did, what it observed and met/not met (PROXY); cleans up what it started; scratch files go in the task folder, not the worktree (they would change the diff hash) | Edits; reports a local check as more than `PROXY` |

The implementor is killed (its turn ends) before the reviewer runs, as in his rules ("kill finished
implementors before verifying"). A fix round uses a fresh implementor with the blocking list.

---

## 4. Flow

```mermaid
flowchart TD
  A["/delegate build: his words"] --> B["skill: Done when + Done means<br/>(Proves + Check per row), worktree plan"]
  B --> C["launch lead, print info block"]
  C --> D["lead: fetch, worktree build/id from origin/main"]
  D --> E["implementor: change code"]
  E --> F["check runner: every row command, result + diff hash"]
  F -->|a row fails| E
  F --> G["verifier: rows without a command (PROXY)"]
  G --> H["reviewer (fresh): diff vs Done when / Done means"]
  H -->|blocking, round < 2| I["fresh implementor: blocking list only"]
  I --> F2["check runner again"]
  F2 --> J["reviewer round 2: reconfirm round-1 blocking only"]
  J --> K
  H -->|no blocking| K["lead: commit, rebase onto main, check runner once more"]
  K --> L["done ping"]
```

Phases for self-handoff (long-running.md D1, D14): plan, implement, check, review, commit. At each phase boundary the lead runs `context-used.sh` and hands off only when its context is at or above the threshold or the check fails; otherwise it carries on into the next phase itself.

| Phase | Runs (no handoff inside a phase, so loops use no iterations) |
|---|---|
| plan | worktree (§9), repo setup, plan steps covering every Done means row |
| implement | one fresh implementor per plan step, one at a time |
| check | check runner; a failing row → fresh implementor with that row → check runner again; verifier for `verifier:` rows; a row not met loops the same way |
| review | reviewer round 1 (whole diff); blocking → fresh implementor (blocking list only) → check runner → reviewer round 2, given the round-1 blocking list and the fix implementor's Changed list as the fix |
| commit | commit, fetch, rebase, check runner, `--hash`, `git status`, quote the verifier evidence and the reviewer PASS from task.md (an earlier lead ran them; the /goal evaluator reads only the current conversation), Status: done, done ping |

**Task file fields (build).** A line below the `Type:` line, `Repo: <path> | Worktree: <path>`
(`-` for research; `/delegate` fills Repo, the lead fills Worktree). Its own line, so the
watcher's `header_field` (reads only the `Type:` line) is unaffected. The Done means table adds a
`Check` column; research tables keep two columns.

**Handoffs row (build).** Same six columns by position, since the watcher's no-progress check
compares columns 4-6: count of `Verdict:` lines in task.md, the `run-checks.sh --hash` value, and
`shasum checks.md` (or `-`). Each phase changes at least one: implement the diff hash, check
checks.md, review the verdict count.

**Launch label.** The handoff and Restart lines carry `--label type=<Type>` (`type=build` for a
build).

---

## 5. Ported from dod

| dod part | Ported as | Notes |
|---|---|---|
| `works_when` + requirements with `proves` | Done when + Done means table with Proves (in since `d5fcf92`) | Build rows add a **Check** column (below) |
| Check commands with expected exit | **Check column** per Done-means row: a shell command (pass = exit 0) or `verifier: <what to observe>` | `/delegate` derives commands from the repo (package.json scripts, Makefile, test runner, CLAUDE.md); a row it cannot derive is a verifier row |
| Check runner (`dod.sh` cache-get/set, result-write) | `skills/delegate/run-checks.sh <task dir> <worktree>`: reads the first table under `## Done means` in task.md, finds the `Check` and `Done means` columns by header name (case-insensitive), unescapes `\|`, strips surrounding backticks. Runs each command row with `bash -c` in the worktree (pass = exit 0), all rows even after a failure; a `verifier:` row is not run. Writes `checks.md` in the task folder (time, `diff <hash12>`, table `Done means \| Check \| Result \| Exit`, last 20 output lines of each failed row). Prints one line `checks: <passed>/<command rows> pass, <v> verifier @ diff <hash12>` | Exit 0 all command rows pass, 1 any fails, 2 usage, parse or git error. No table, no Check column, no rows, or an empty Check or Done means cell is exit 2: a build task must have checks. Bash, pure parsing functions, TDD (`test-run-checks.sh`). No cache |
| Diff-hash binding (`dod_diff_hash` vs baseline) | The result line carries the first 12 hex chars of a sha1 over the base commit id, `git diff --binary <base>` (base = `git merge-base HEAD origin/main`; tracked changes, committed or not) and path and content hash of each untracked, non-ignored file. `run-checks.sh --hash <worktree>` prints the current one as `diff <hash12>` | Committing a change keeps the hash (the base does not move); any edit, new untracked file or rebase onto a newer main changes it. An untracked entry that cannot be hashed (unreadable file, nested repo) is exit 2. No `origin/main`: exit 2. The hash is taken before and after the checks; if they differ (a check changed the tree) the line ends `(changed during checks)` with the after hash, and the exit is 1. A pass whose hash differs from the current hash is stale. The /goal requires the last quoted result line and a current hash line to match |
| `dod-reviewer` (fresh, lenses: scope creep/gap, spec, correctness) | `reviewer` role (§3), polish rules (§6) | Scope lens: a change outside the Done means is creep, a row not attempted is a gap |
| `delta_reconfirm` round | Round 2 gets the fix diff + round-1 blocking list only | The loop breaker (§6) |
| Baseline worktree (pre-existing failures) | **Deferred** (§10) | Add when a real run trips on it |
| Stop gate, contract CLI, cache, claim latch, state machine | **Not ported** | The /goal is the gate; the rest is bookkeeping |
| Confirmation table, advisory fix/skip prompt | **Not ported** | He sees Done means after launch (info block) and stops the lead if wrong; polish is default skip |

Example Done means for a build:

| Done means | Proves | Check |
|---|---|---|
| The CSV export of a 50k-row report finishes | the timeout is gone | `pnpm test -- export.spec.ts` |
| Existing export tests still pass | nothing else broke | `pnpm test` |
| Types and lint are clean | the change builds | `pnpm typecheck && pnpm lint` |
| Export button on the reports page downloads the file | it works for him | `verifier: run the app locally, click Export on /reports, file downloads (PROXY)` |

---

## 6. Polish: what causes work and what does not

| Rule | Stops |
|---|---|
| **Breaks test.** A finding is blocking only when the reviewer names what breaks: a Done-means row, a test, a bug, a security hole, a spec violation, scope creep. Everything else is polish. | Style, naming, "could be cleaner" posing as must-fix |
| **Only blocking findings are fixed.** Polish is never applied during the task, also not "while in there". | Fix churn; polish edits that need their own re-review |
| **Round 2 reconfirms only.** The round-2 reviewer gets the fix diff and the round-1 blocking list, confirms each fixed, and may add a blocking finding only if the fix caused it. No new polish. | Fresh nits every round, the main source of endless loops |
| **Cap: 2 review rounds.** No round 3. Still blocking after round 2: the lead sends a need-you ping with its safe rec as `rec:` (done needs a reviewer PASS). | Reviewer-implementor ping-pong |
| **Cap: 2 fix attempts per check row** (check phase, command or verifier row). Still failing: need-you ping with the row, its failing output from checks.md (or what blocked the verifier) and a safe rec, e.g. "looks pre-existing: fails on origin/main too". | A row that can never pass (pre-existing failure, app that will not start) spinning inside a phase, where the iteration cap does not reach |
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
more commits on build/<id>, rebased onto current main, and git status there is clean; task.md says
Status: done; and the done ping was sent, or hc send refused it and the refusal plus the ping text
are quoted here and in task.md.
Paused exit (also counts as met): a "need you" ping was sent (or refused, refusal quoted) and its text is quoted in this conversation and in task.md, and task.md says Status: paused.
Handed-off exit (also counts as met): task.md Lead: names another lead whose hc state live is quoted in this conversation.
Stopped exit (also counts as met): he sent "stop"; task.md says Status: done | Now: stopped by him, and that line is quoted in this conversation.
Stop at: the commit. Never push, never touch the main checkout.
Ping: hc send <target>.
```

The three exits are written out in full, word for word as in the research /goal: the evaluator
sees only goal.txt. `/delegate` writes this text to goal.txt (SKILL.md step 5).

**Launch line (build).** Same as research, plus `--label type=build` and the git push fence in
`env` (§11 q1). The task.md `## Restart` line is the same with `t-<id>-1`:
```
hc run --bg --outlive-parent --parent delegation-watch --name t-<id> --label task=<id> --label role=lead --label type=build --cwd ~/.harlo/delegations/<id> env HARLO_LEAD=t-<id> GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$(cd ~/.claude/skills/delegate && pwd -P)/git-hooks" claude --agent lead --settings '{"autoCompactEnabled":true}' "$(cat ~/.harlo/delegations/<id>/goal.txt)"
```

---

## 8. What he sees

**Info block (after launch, no question):**
```
Delegated b-1205-csv-export: Fix the CSV export timeout on the reports page
Done when: you can export a 50k-row report without a timeout, with nothing else broken.

| Done means | Proves | Check |
|---|---|---|
| ... | ... | ... |

Wrong? Stop it: hc send t-b-1205-csv-export "stop". I'll ping you when it's done or needs you.
```

**Done ping:**
```
done: b-1205-csv-export Fix the CSV export timeout. Done when: <sentence>.
checks 4/4 pass (1 PROXY: local app), reviewer PASS round 1. 3 polish skipped (task file).
Land: git -C <repo> rebase build/b-1205-csv-export && git -C <repo> push
Worktree: ~/.harlo/worktrees/b-1205-csv-export (remove after landing: git -C <repo> worktree remove <path>)
```

**Need-you pings** only for: a blocker only he can fix (credentials, access, a his-call decision
such as a breaking change or removing an affordance), a rebase conflict that is not mechanical,
a check row still failing after 2 fix attempts, blocking findings left after review round 2, or
the exit conditions (long-running.md).

---

## 9. Worktree lifecycle

1. Lead: `git -C <repo> fetch origin`, `git -C <repo> worktree add -b build/<id> ~/.harlo/worktrees/<id> origin/main`,
   and writes the path into `Worktree:`. A successor or restart whose `Worktree:` path exists reuses it.
   Taking over while Status is implement or a check fix, it always quotes `git -C <worktree> status --short`
   and `git -C <worktree> diff --stat` first. Nothing is committed before the commit phase, so the diff
   holds every finished step. The step in flight is the first Plan step (or the named check fix) with no
   implementor return logged under Findings; if the diff touches it, its implementor is briefed "steps
   1..n-1 are finished, leave them; step n may be half done: finish it".
   If the repo's CLAUDE.md, docs or his words say to work on main or another base, it follows them
   and logs that under Decisions.
2. Setup the repo needs (install deps) per the repo's docs; logged under Decisions.
3. All roles work only in the worktree. The lead's cwd is the task folder; roles get the worktree path.
4. At the stop point: commit everything (one commit per logical bundle), `git rebase origin/main` (fetch first), check runner once more on the
   rebased tree. A rebase conflict: resolved if mechanical and reversible (logged), else `git rebase --abort`
   and a need-you ping. A row failing after the rebase: fresh implementor with that row, reviewer
   round-2 reconfirm of the fix (within the cap), commit, check runner again.
5. The worktree is never removed by the harness: he lands it first (his rule: never delete a
   worktree before its work is transplanted). The done ping gives the remove command.

Parallel safety: one worktree and one branch per task; task ids are unique; two leads on one repo
never share a checkout. The watcher needs no change (it watches task folders).

---

## 10. Deferred

| Item | Trigger to build it |
|---|---|
| Prod verification flow (after his push: watch the pipeline, verifier on the literal target vs a baseline) | He asks for it; tool-mapping §5 has the sketch |
| Pre-existing failure check (run a failing check at the base in a temp worktree) | A real run blames a change for an old failure |
| **Good-enough bar** (a per-task quality level: e.g. prototype vs production, setting which rows and which reviewer lenses apply) | He decides to explore it ("for later", 2026-12-05) |
| Landing automation (fast-forward main from the branch, remove the worktree) | He finds the land step tedious |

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
2. **Folder trust for `~/.harlo/worktrees`.** An untrusted cwd disables hooks and /goal for roles run
   there. Rec: trust it once by hand, test with one scratch worktree.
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
