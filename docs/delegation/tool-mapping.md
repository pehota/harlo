# Delegation: tool mapping on Claude Code + hc

Maps the target system ([target-system.md](target-system.md)) onto **Claude Code** (skills, plugins,
agents, Workflow, connectors) and **hc** only. No other tooling.

**Revision 3 (2026-12-03): steer first.** His decision: "I do not want to restrict the agent too
much, just steer it." Revision 2 (gate CLI, guard hook, record/session/lookup hooks, task CLI,
per-task settings, crontab tick, slot session) is dropped. Its parts are listed under
[Deferred](#9-deferred), each with the trigger that would bring it back.

Final decisions carried in: /goal on every delegated task; escalation policy PARKED (only the
"need you" message format is given); org and people facts come from connectors (read at intake; leads have none); tooling =
Claude Code + hc only.

## 1. TL;DR

1. **He types `/delegate <his words>`.** **Answered 2026-12-03:** PASS. `hc run --bg --name goaltest --cwd <scratch> claude "/goal ..."` wrote the file, `hc get` showed `{app: claude-code, state: done}` in about 20s, no dialog.
2. **hc hosts the lead:** **Answered 2026-12-03:** Trust on `~/.harlo/delegations` covers subfolders. Children in `~/.harlo/delegations/scratch` never showed blocked.
3. **The lead steers itself from one role file:** **Answered 2026-12-03:** PASS. State of a headless claude is visible via `hc get`.
4. **He is pinged only twice at most:** `hc send` to his session with `done: ...` or `need you: ...`. Board = `hc ls` + task files.
5. **No new fences.** Only fences he already has stay. A light check is added only when evidence shows an instruction keeps being ignored, one at a time, with his OK.

## 2. Shape

```
 HIS SESSION (hc terminal, e.g. "me")
   /delegate <his words>
     |  skill: look up facts (repo docs, connectors), derive Done when + Done means from his words,
     |  write the fixed /goal + task file. Asks only on two readings or a blocker only he can fix
     v
   hc run --bg --outlive-parent --parent delegation-watch --name t-<id> --label task=<id> --label role=lead --label type=<type> \
          env HARLO_DELEGATE=<task dir>/harness HARLO_LEAD=t-<id> claude --agent lead --permission-mode auto --settings <task dir>/harness/lead-settings.json "/goal Deliver the research task in <id>/task.md ... | stop at ... | ping: me"
     |  every hc call here runs in the leads session (§6 Leads session): HC_SESSION="$(bash .../hc-session.sh)" hc ...
     |  watcher first: hc run --bg --no-parent --name delegation-watch bash .../delegation-watch.sh
     |  --outlive-parent: the lead survives the /delegate session ending. --parent delegation-watch:
     |  hc's blocked/error/exit notes go to the watcher, not his session; his session gets only
     |  done / need-you / blocked / dead / no-progress pings (long-running.md D11). `env HARLO_LEAD=t-<id>`:
     |  the lead's own name, per process (D13). `HARLO_DELEGATE`: the task's pinned harness, a copy of `skills/delegate` at the HEAD commit of the checkout, made by `pin.sh` before the first launch (long-running.md §3.2). `--settings <task dir>/harness/lead-settings.json`: the lead's hooks (§6 Hooks).
     |  The watcher only pings dead, hung, stalled or never-started leads and starts queued chained tasks (Several units); hooks close leftover and done leads (D12).
     |  he sees: "Delegated <id>: <title>", Done when, Done means table, how to stop it (info only)
     v
 LEAD (hc terminal t-<id>, Claude Code, auto mode set by the launch line)   <-- he can `hc attach` and steer
   |-- reads/writes ~/.harlo/delegations/<id>/task.md  (C1: goal, status, decisions, findings, questions)
   |-- Agent tool ---> researcher | implementor          (do the work)
   |-- Agent tool ---> researchers in parallel          (fan-out, sourced JSON back)
   |-- Agent tool ---> refuter | verifier               (INDEPENDENT check, never edits)
   |-- connectors (read) for org and people facts
   `-- at stop point or blocker:
         hc send me "done: <summary> <path>"
         hc send me "need you: <brief> <question> rec: <one rec>"
                                    |
 BOARD (pull, any time)             v
   hc ls --label role=lead            lead alive? idle / working / blocked, phase label
   grep -H '^Status:' ~/.harlo/delegations/*/task.md   phase + next + blocked on, per task
```

## 3. Component table

| Target component | Realised by steering on Claude Code + hc | Enforced by code? |
|---|---|---|
| **/goal contract** | `/delegate` skill derives Done when and a Done means table from his words and writes them into task.md next to his words. The /goal is one fixed text that points at task.md (meet its Done when and every Done means row, refuter PASS, plus the done, paused, handed-off and stopped exits), the stop point and the ping target. No approval step: he sees Done when and the table after launch and stops the lead if they are wrong. Sent as the lead's first message; the lead quotes Done when and the rows into its conversation, and /goal keeps it working until its evaluator, which reads only the transcript, sees them met | /goal loop only (built-in Stop hook). It does not check facts |
| **C1 Task record** | `~/.harlo/delegations/<id>/task.md`, one markdown file, kept current by the lead (goal, status, decisions, findings, verdict, open questions). Research output and scratch files sit next to it, in the same folder. Build output lives in the repo | No. Instructed |
| **C2 Runtime** | hc hosts the lead (`hc run --bg --outlive-parent --parent delegation-watch`). The lead runs the lifecycle from its role file: plan, roles, verify, stop. hc shows liveness. Budgets (max 2 review rounds) are instructions | hc process only |
| **C3 Gate checker** | An **independent role verdict** (refuter for research, verifier for build) written into the task file as `Verdict: PASS/FAIL, checked by <role>, what was checked`. The lead may not write "done" without it. Instructed, not enforced. Judges have no Edit/Write tools in their role file | Only the role's tool list (no Edit/Write) |
| **C4 Knowledge lookup** | Lead instruction: look up before asking, in order: task file, earlier task files, repo docs, skill and tool inventory, pages the intake saved from connectors, then him. Facts he states go into the task file | No |
| **C5 Board + slot** | Board = `hc ls --label role=lead` (status + `phase` label the lead sets with `hc label`) + the `Status:` line of each task file. Slot = his own hc session: the lead sends `done:` or `need you:` with plain `hc send` (no `--if idle`: that flag refuses whenever his session is working, which is most of the time). The ping lands as a user prompt in his Claude session, and that session will act on it. If his session is working, it arrives as a tagged message inserted mid-turn (not lost, not duplicated), and his session's Claude will see it. The task file keeps the durable copy | No |
| **lead** | `~/Work/mine/harlo/agents/lead.md`, linked as `~/.claude/agents/lead.md`, run as the main thread (`claude --agent lead`) | No |
| **roles** | `~/Work/mine/harlo/agents/{researcher,refuter,implementor,verifier}.md`, linked into `~/.claude/agents/`, as subagents | Tool lists per role |
| **profiles** | Two worked shapes in the lead role file: research and build. Others (triage, design, comms, review, standing) are prose hints in the same file until used | No |

## 4. Worked example A: research task

**His exact first message** (in his hc session `me`):

```
/delegate research: is moving our formatter from prettier to oxfmt worth it? use cases,
benchmarks, migration effort. report with sources. only bring blockers.
```

| # | Step | Concrete command or feature |
|---|---|---|
| 1 | Draft | `/delegate` skill: id `r-1202`, type research. Looks up repo docs and earlier task files (`grep -ril oxfmt ~/.harlo/delegations`). Derives Done when and the Done means table from his words, writes the fixed /goal (template in §6) and creates `~/.harlo/delegations/r-1202/task.md` from the template |
| 2 | Ask only if needed | His words have one reading and no blocker only he can fix, so no question. (Two readings that lead to different research, or a login, grant or paid source only he can give, would be one AskUserQuestion: brief, question, one rec) |
| 3 | Start, info | `bash ~/.claude/skills/delegate/pin.sh ~/.harlo/delegations/r-1202`, then `HC_SESSION="$(bash ~/.claude/skills/delegate/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch --name t-r-1202 --label task=r-1202 --label role=lead --label type=research --cwd ~/.harlo/delegations/r-1202 env HARLO_DELEGATE=$HOME/.harlo/delegations/r-1202/harness HARLO_LEAD=t-r-1202 claude --agent lead --permission-mode auto --settings $HOME/.harlo/delegations/r-1202/harness/lead-settings.json "/goal ..."` (watcher started first with `--no-parent`; `~/.harlo/delegations` is trusted once, so /goal and hooks work). Then /delegate prints the info block (below). The lead's first step after reading task.md: quote Done when and every Done means row |
| 4 | Plan | Lead splits into 4 sub-questions, writes them under `## Plan` as `- [ ]` steps, plus the closing steps (report, refuter), sets `Status: execute`; a step is marked `- [~] ` when its work starts |
| 5 | Fan-out | 4 parallel Agent calls, one `researcher` each. Each returns `{claim, source, quote, date}`. Lead copies them into `findings.md` (next to task.md) as one line each, `- [cN] <claim> source: <url> quote: "<verbatim text>"` |
| 6 | Report | Lead writes `~/.harlo/delegations/r-1202/artifacts/report.md` from the findings only, one source ref per number or quote |
| 6b | Coverage | Lead runs `skills/delegate/report-coverage.sh <task dir>` before the refuter. It reads findings.md and prints each `[cN]` that the report does not cite and `## Findings not used (why)` (in findings.md) does not list, and each finding without a non-empty `quote:` (exit 1; 0 when covered, 2 on a missing file). Each is used in the report or listed with a one-line why, one line per unused finding starting with its `[cN]` (only that leading id counts); re-run until 0 |
| 7 | Independent check | `refuter` subagent (opus, read-only) checks the report against the sources, Done when and each Done means row. Blocking findings -> one fix round. Max 2 rounds, plus one per `User change:`; after a last-round FAIL the lead may finish only by removing or source-correcting every blocking claim (`no PASS after the last fix`). Lead saves the verdict in full as `verdict-<round>.md` and adds one `Verdict:` line per round to `## Verdict` in task.md |
| 8 | Stop | Lead sets `Status: done`, then `hc send me "done: ..."`. /goal evaluator sees the verdict, status and ping in the transcript and clears |
| 9 | Board meanwhile | `hc ls --label task=r-1202` shows the lead working. `grep -H '^Status:' ~/.harlo/delegations/*/task.md` shows the phase |

**What he sees after launch** (info only, no approval):

```
Delegated r-1202: oxfmt vs prettier
Done when: It's done when you can decide whether to move our formatter from prettier to oxfmt from the report.

| Done means | Proves |
|---|---|
| Covers the use cases we format (languages, editor and CI use) | the decision fits how we use the formatter |
| Benchmarks prettier vs oxfmt, at least one at our repo size | the speed gain is real for us |
| Estimates the migration effort (config, plugins, CI changes) | the cost side of the decision |
| Ends with a recommendation and lists only blockers as open questions | he can decide without reading the details |
| Every claim has a source | he can trust the decision basis |

Wrong? Stop it: hc send t-r-1202 "stop". I'll ping you when it's done or needs you.
```

**The /goal the lead receives** (the same fixed text for every task):

```
/goal Deliver the research task in ~/.harlo/delegations/r-1202/task.md.
Start or continue from task.md: read it first; it is the only memory. Its Done when line and every Done means row are quoted in this conversation (at any point).
Done means: artifacts/report.md in that folder meets the task's Done when and every Done means row, each named as met in the refuter's Checked line; every claim has a source; a refuter verdict PASS is quoted in this conversation (or a last-round FAIL with each blocking claim removed or source-corrected, and "no PASS after the last fix" in the done ping); task.md says Status: done; a line "cleanup: <id> (done): <n> removed, <m> left" from cleanup.sh run, run after that Status, is quoted here; and the done ping was sent, or hc send refused it and the refusal plus the ping text are quoted here and in task.md.
Paused exit (also counts as met): a "need you" ping was sent (or refused, refusal quoted) and its text is quoted in this conversation and in task.md, and task.md says Status: paused.
Handed-off exit (also counts as met): task.md Lead: names another lead and this conversation quotes either a `started:` line for that lead from launch-checks.sh (after this lead's own handoff) or that lead's hc state live (when it found the task already owned).
Stopped exit (also counts as met): the user sent "stop"; task.md says Status: done | Now: stopped, and that line is quoted in this conversation.
Stop at: report ready. Do not publish anything; send only the pings to me.
Ping: hc send me.
```

**The one ping:**

```
done: r-1202 oxfmt vs prettier. Done when: It's done when you can decide whether to move our formatter
from prettier to oxfmt from the report. Worth it for speed (X times faster on our repo size [c3]), not yet for
plugin parity (Y of our Z prettier plugins have no equivalent [c7]). Refuter PASS, round 1.
1 follow-up (task file). Report: ~/.harlo/delegations/r-1202/artifacts/report.md. 2 decisions I made, 1 open question in the task file.
```

(X, Y, Z, N are placeholders, not research results.)

**Task file at the end (sample):**

```markdown
# r-1202 Is moving our formatter from prettier to oxfmt worth it?

Status: done | Next: - | Blocked on: - | Updated: 2026-12-03 12:15
Type: research | Lead: hc t-r-1202 | Ping: me

## Goal (the user's words)
is moving our formatter from prettier to oxfmt worth it? use cases, benchmarks, migration effort.
report with sources. only bring blockers.

## Done when
It's done when you can decide whether to move our formatter from prettier to oxfmt from the report.

## Done means
| Done means | Proves |
|---|---|
| Covers the use cases we format (languages, editor and CI use) | the decision fits how we use the formatter |
| Benchmarks prettier vs oxfmt, at least one at our repo size | the speed gain is real for us |
| Estimates the migration effort (config, plugins, CI changes) | the cost side of the decision |
| Ends with a recommendation and lists only blockers as open questions | he can decide without reading the details |
| Every claim has a source | he can trust the decision basis |

## Stop point
report ready (nothing published; send only the pings to me)

## Plan
- [x] Feature parity
- [x] Benchmarks
- [x] Migration effort
- [x] Adoption and maintenance
- [x] Report
- [x] Refuter

## Decisions I made
- D1 Skipped Datadog (needs auth, not needed for this question). Reversible.
- D2 Benchmarked on public numbers plus one local run on this repo. Reversible.

## Findings
(in findings.md: `- [c3] ... source: <url> quote: "..."`, and its `## Findings not used (why)`)

## Verdict
Verdict: PASS round 1 (verdict-1.md)

## Open questions (need you)
- none blocking. Q1 (non-blocking): run a trial on one package? rec: yes, as a build task.

## Polish skipped (why)
- Add a cost table: skipped (not asked). Applied polish is under Decisions I made.

## Follow-ups
- Build task "migrate one package to oxfmt" if he says yes to Q1.

## Resume goal
(record only: the /goal text the lead re-armed with on resume; empty otherwise)
```

**Done means:** a role that did not write the report (refuter) says PASS against Done when and every
Done means row, every claim has a source, the task file says done, and the done ping arrived. Not "the lead said so". This is steered: the
lead is told not to claim done without the verdict; no code stops it.

## 5. Worked example B: build task (differences only)

> Superseded where they differ by [build-tasks.md](build-tasks.md) (worktree by default, stop at a commit, ported checks and reviewer, polish rules).

**His first message:** `/delegate build: fix the CSV export timeout on the reports page. done when it works on prod. only bring blockers.`

| Step | Research | Build |
|---|---|---|
| Lead cwd | `~/.harlo/delegations/<id>` | `~/.harlo/delegations/<id>/worktree`, the repo's linked worktree on `build/<id>`: Claude Code loads the repo's settings, hooks, permissions, env, project skills, agents, CLAUDE.md and `.mcp.json` for the lead and every subagent. `--add-dir=$HOME/.harlo/delegations/<id>` gives access to task.md and scratch files. Trust is the repo's (carries over from the main checkout) |
| Workspace | none | A worktree per task on `build/<id>`, made by `/delegate` before the launch from `origin/main` (fetched first; the main checkout is not touched), unless the repo's docs or his words say otherwise ([build-tasks.md §9](build-tasks.md)) |
| Baseline | none | `verifier` captures the failing state on the literal target first (prod URL via Chrome DevTools MCP or WebFetch; `curl` is denied by his settings). Written in `findings.md` as baseline |
| Pipeline | researchers, refuter (a meeting when the triage asks: lensed researchers, then rounds) | the lead's choice; every check and a fresh review pass on the final commit ([build-tasks.md §4](build-tasks.md)) |
| Existing fence | none | dod plugin's Stop gate runs in git repos as today |
| Before push | n/a | Local or staging check is written as `PROXY`, never done |
| Push | n/a | **Stays his.** Precondition for every task: the lead is launched with the git push fence (open question 6). Lead commits locally, then `hc send me "need you: commit abc ready on main. Push? rec: push, verifier PROXY ok"`, quotes it, writes `Status: paused`, and ends its turn. The /goal paused exit counts as met, so /goal stops driving the lead |
| After push | n/a | He pushes and answers the lead (`harlo task answer <id> "pushed"` or attach). The lead re-arms its /goal from the task file (Resume, §6), watches the pipeline, then `verifier` checks the LITERAL prod URL vs baseline |
| Stop point | report ready | after post-push verify on prod |
| Pings | 1 | 2 (push ask, done) |

Prod unreachable after push: status `PROXY` with the exact manual step for him, never done.

## 6. What he builds

All files, no scripts. Smallest shape.

| Item | Path | Shape |
|---|---|---|
| `/delegate` skill | `~/Work/mine/harlo/skills/delegate/SKILL.md` | See below |
| Task file template | `~/Work/mine/harlo/skills/delegate/task-template.md` | Sections as in the sample above |
| Role files (5) | `~/Work/mine/harlo/agents/{lead,researcher,refuter,implementor,verifier}.md` | See table below. `~/.claude/agents` is empty today |
| Links into `~/.claude` | `./install.sh`, which runs `harlo install`: every folder of `skills/`, every file of `agents/` and every hook of `hooks/`, plus `~/.local/bin/harlo` ([machines.md](machines.md) §5) | Sources stay in the harlo repo; Claude Code reads the links |
| Other machines | `harlo machine add\|ls\|login\|rm`, `harlo version\|install\|update\|ls\|show\|attach\|pings seen\|watcher start\|new\|answer\|retry\|request\|intake\|land\|pr\|push\|trust --machine <name>` ([machines.md](machines.md)) | `hc exec` for short calls, a named hc terminal there for long work and logins, plain ssh when the two hc cannot talk |
| State folder | `~/.harlo/delegations/<id>/` (task.md, artifacts/report.md, scratch) | All delegation state and temp files, nothing elsewhere |
| Trusted folder | `~/.harlo/delegations` | Trust once (open question 2); `/delegate` checks it before every launch |
| hc templates | optional | Skip: `hc run` with `claude --agent <role>` is one line |

### `/delegate` skill

What it asks: nothing by default. One AskUserQuestion (1-2 line brief, the question, exactly one
safe rec) only when his words have two readings that lead to different work (the clarity test from
the dod plugin's define step), or a blocker only he can fix exists (login, grant, paid source,
his-hands steps such as push). No approval step: he sees what "done" means after launch and stops
the lead if it is wrong.

Steps:
1. Pick type from his words: research, or build (his words start with `build:` or clearly ask to
   change code in a repo). Anything else (triage, design, comms, review): "not supported yet", stop.
   Id `r-<MMDD>-<slug>` (research) or `b-<MMDD>-<slug>` (build).
2. Look up: earlier task files, repo docs, connectors for org facts. Never ask what a lookup answers.
   Build: the repo his words name, else the current folder's git top-level (absolute path); its
   CLAUDE.md, README, package.json scripts, Makefile and test config give the Check commands. No
   repo: a blocker to ask about.
3. Derive from his words (modelled on the dod plugin's `works_when` and `proves`):
   - **Done when**: one sentence, "It's done when you can <decision or action he can take> from the
     report", plain words, no internals.
   - **Done means**: a table `| Done means | Proves |`; each row a checkable property of the result
     (coverage, sources, comparison, recommendation constraints from his words), Proves names the
     part of Done when it proves. No process rows (verdict, Status, ping): the /goal has them.
   - **Build**: Done when names what he can do once the change lands. Done means is
     `| Done means | Proves | Check |`, rows are properties of the change, and each Check is a real
     repo command (pass = exit 0) or `verifier: <what to observe>`. At least one command row (tests
     or build); a repo with none says so in a verifier row. Details: [build-tasks.md §5](build-tasks.md).
4. Write the fixed /goal of the type to goal.txt (build: [build-tasks.md §7](build-tasks.md)). Create `~/.harlo/delegations/<id>/task.md` from the template:
   his words verbatim under `## Goal (the user's words)`, then `## Done when` and the `## Done means` table.
   Build: Type `build`, `Repo: <abs path> | Worktree: <task folder>/worktree`, the Check column, Stop point
   `all changes committed on build/<id>, rebased onto local main (nothing pushed)`, and a Restart
   line with `--label type=build`. Every launch line, research and build, carries
   `env ... GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=<task dir>/harness/git-hooks`
   (the pinned `harness/git-hooks`: its pre-push hook refuses every push to a non-local remote; the repo's own other hooks still run)
   (open question 6).
5. Ask only if step 3 found two readings or a blocker only he can fix. His answer is appended to
   `## Goal (the user's words)`; goal.txt changes only when the answer asks for, withdraws or redirects a send
   (research: its `Stop at:` and `Done means:` lines and the Stop point follow his latest words). Declined: `Status: done | Now: declined, never
   launched`, no launch.
6. Check that `~/.harlo/delegations` is trusted (`launch-checks.sh trust`: `~/.claude.json`
   `.projects[<path>].hasTrustDialogAccepted` is `true` for the folder's real path (`pwd -P`) or any
   parent of it). Not trusted: no launch, `Status: done | Now:
   delegations folder not trusted, never launched`, and he runs
   `launch-checks.sh accept <id>`, accepts, and delegates again. A build runs `launch-checks.sh trust <repo>`, which also checks the repo and a
   submodule's git folder ([build-tasks.md](build-tasks.md) §9). Without it a build lead stops at the "Adding a new directory" dialog for its
   `--add-dir` task folder: the terminal is live, `.status` stays null and the watcher takes no action.
7. Start the watcher first if not live (`--no-parent`), then pin the harness (`pin.sh <task dir>`, which keeps an existing pin; a failure stops the launch), then run the `HC_SESSION="$(bash ~/.claude/skills/delegate/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch ...` launch line. On success print the info block (§4: `Delegated <id>: <title>`, Done when, the Done means table (build: with the Check column), `Wrong? Stop it: HC_SESSION=leads hc send t-<id> "stop". I'll ping you when it's done or needs you.`). On a failed launch show the hc error and the exact retry command (context only when he must act); when the lead exited at once, also the `launch-checks.sh started` output with the `hc read` of its screen.
8. Success means the lead works, not that its terminal is live: `launch-checks.sh started t-<id>` re-reads
   `hc get` on each `hc events` line, for at most 60 s (`START_WAIT_SEC`), until `.status.state` is
   `working` or `done` (exit 0). `blocked`, `error`, an exited terminal or no status in time is a failed
   launch: he gets the lead's screen (`hc read`) and, while the terminal is live, `harlo lead attach <id>`
   instead of retry lines. The check never answers a dialog and never kills; task.md stays as it is.
   Phase words around the launch: task.md is written with `Status: launching` (step 4; no terminal
   exists until step 7, so the board shows `… setting up`, or `⧗ setup stuck → check /delegate` after
   15 min, and the watcher skips it); right after `hc run` succeeds `/delegate` sets `Status: plan`.
   Every never-launched exit (steps 5-6, a failed first launch of a chain) writes `Status: done | Now: ..., never launched`.
   A finished build is `done` until he asks his session "land <id>", which runs
   `skills/delegate/land.sh <id>`: it sets `Status: landing`, rebases local main onto `build/<id>` (or the build onto main, when main has pushed commits it lacks),
   writes `Status: landed`, then removes the worktree; an interrupted land is rerun to finish (the board's
   Needs you shows a done or landing build until then; `landing` and `landed` count as finished
   wherever `done` does) ([build-tasks.md](build-tasks.md) §9).

**After the launch.** `/delegate` owns the outcome, not just the launch: its goal is to get his tasks to
done in the best way the situation allows, so it does not end its turn while useful work remains. Waiting
time goes to whatever moves the tasks forward (its own judgement). Boundaries: never touch a running lead's
worktree, branch or task state (the lead owns them; two writers break resume); leave worktrees and launches
to the watcher (it owns the chain); nothing in his main checkout (his own work lives there); results go to the
task folder, not the delegator's context (the lead reads only the task folder); only work a later step will
use, no polling. It applies to every delegation, not only chains.

**Checks (build).** `/delegate` writes only the Done means rows (the user's properties, each a command or a
`verifier:` row); it discovers and writes no gate. The lead writes a `## Scoped checks` section into task.md
from the diff, running each as it goes: the touched project's own granular scripts (`- \`<cmd>\` — <reason>` per line);
`run-checks.sh` runs it with the Done means rows, and the reviewer treats a gap in it as blocking. The lead also runs
`run-checks.sh --full`, which must pass on the final code.
"Full" is the repo CLAUDE.md `## Verify` (`- <name>: <cmd>` lines) when it has one, else the lead's
`## Full check` in task.md (each touched project's own composite check, never a focused run, one
`- \`<cmd>\` — <reason>` line each, [build-tasks.md §5.1](build-tasks.md)), else `full: none`; the info block tells at launch, when the repo declares no `## Verify`, that the lead
picks the checks. A failing part is re-run alone on the base commit (the
merge-base with local main, a temporary worktree, cached in `base.md`) and labelled `failing on main` (a
need-you ping: he fixes main or accepts) or `broken by the change` (max 2 fix attempts, each followed by
the checks and the full check, then a need-you ping). Details: [build-tasks.md §5.1](build-tasks.md).

**Several units.** When his words name several units of work (several tickets, or tasks listed
separately), steps 1-8 run per unit: one task each, with its own id, task.md, goal.txt, Done when, Done
means and lead. One unit stays one task, unchanged. How they run is decided, never asked:

- `one lead` in his words keeps everything in one task. `parallel` forces parallel.
- Otherwise from his words and a repo lookup (the files each unit touches, whether one builds on
  another). Independent: **parallel**, each task with its own worktree from `origin/main` and its own
  launch. Dependent or overlapping: **chained**, in build order.

```mermaid
flowchart LR
  A["/delegate: several units"] --> B{"independent?"}
  B -->|yes| P["parallel: each task launched now,<br/>worktree from origin/main"]
  B -->|no| C["chained: first task launched now"]
  C --> Q["later tasks: Status queued,<br/>no lead, no worktree, launch.sh"]
  Q -->|"watcher: predecessor done, landing or landed, its lead not working"| S["worktree from build/pred (other repo: origin/main),<br/>launch.sh, fresh lead"]
  Q -->|"predecessor stopped or never launched"| X["cancelled (done, never launched)"]
```

A queued task is written without a lead or worktree: `Repo: <repo> | Worktree: <path> | After: <pred id>`
on the Repo line, `Status: queued | Now: waiting for <pred id> | Blocked on: <pred id>`, empty `Lead:`, and
`<task folder>/launch.sh` (the repo setup and this task's launch line; a build task's launch.sh `cd`s into its worktree first, so the setup runs in the worktree). The watcher starts it
([long-running.md](long-running.md) §3.6, Chain start), so each later lead has a fresh context. If the
first launch fails, every queued task of the chain is set to `Status: done | Now: cancelled, <first id>
never launched`. Stopping a queued task = stopping its predecessor. The board shows a queued task in
Plan with row 1 its Now text, or `starts after <pred id>` when Now is empty (no `→`). A done build that was stopped, declined or never launched is in Done as dim `✗ <Now up to its first comma>` (e.g. `✗ declined`), no `→`.

The info block (step 9) prints one block per task, with one line above them: `Parallel: <why>` or
`Chained: <id1> -> <id2>: <why>`. A queued task's stop line is `Starts after <pred id> is done.
Stopping <pred id> cancels it.` Each lead pings on its own, done and need-you per task.

A chained build task's goal.txt and stop point say `rebased onto build/<pred id>` instead of the single-task `rebased onto local main`, matching the lead's rebase in the commit phase.

/goal template: one fixed text for every task, under 4,000 chars. It does not repeat his words; it
points at task.md. Because the evaluator reads only the transcript, the lead quotes Done when and
every Done means row into its conversation at start (and again after a compaction re-read).

```
/goal Deliver the research task in ~/.harlo/delegations/<id>/task.md.
Start or continue from task.md: read it first; it is the only memory. Its Done when line and every Done means row are quoted in this conversation (at any point).
Done means: artifacts/report.md in that folder meets the task's Done when and every Done means row, each named as met in the refuter's Checked line; every claim has a source; a refuter verdict PASS is quoted in this conversation (or a last-round FAIL with each blocking claim removed or source-corrected, and "no PASS after the last fix" in the done ping); task.md says Status: done; a line "cleanup: <id> (done): <n> removed, <m> left" from cleanup.sh run, run after that Status, is quoted here; and the done ping was sent, or hc send refused it and the refusal plus the ping text are quoted here and in task.md.
Paused exit (also counts as met): a "need you" ping was sent (or refused, refusal quoted) and its text is quoted in this conversation and in task.md, and task.md says Status: paused.
Handed-off exit (also counts as met): task.md Lead: names another lead and this conversation quotes either a `started:` line for that lead from launch-checks.sh (after this lead's own handoff) or that lead's hc state live (when it found the task already owned).
Stopped exit (also counts as met): the user sent "stop"; task.md says Status: done | Now: stopped, and that line is quoted in this conversation.
Stop at: report ready. Do not publish anything; send only the pings to me.
Ping: hc send <his session>.
```

(Build tasks, deferred: "research task" and report.md become the build result on its literal target
with an independent verifier verdict, and the stop point reserves push, deploy, merge, secrets and
anything sent in his name.)

**Stop command.** He sends `stop` to the lead (`hc send t-<id> "stop"`, as printed in the info
block). A lead that is `Lead:` sets `Status: done | Now: stopped`, quotes it and ends its
turn (the stopped exit); his session's next-prompt sweep closes it (§6 Hooks). A lead that already handed off
forwards `stop` to the live lead named in `Lead:`. Limit: the info block names `t-<id>`, the first
lead, which plans the task and is the lead while he reads the block. After its first handoff the
lead is `t-<id>-<n>`, and a send to `t-<id>` fails with an hc error (loud, not lost); the live name
is in `hc ls --label task=<id>`.

Why the paused exit: while the condition is "not yet met", /goal keeps the lead working and feeds
the evaluator's reason in as guidance (https://code.claude.com/docs/en/goal). Without it, a lead
that asked "Push?" is pushed by its own /goal to finish the post-push verify, and push has no code
fence today. The paused exit lets the lead end its turn and wait.
The handed-off exit does the same for a lead whose successor (or another live lead named in
`Lead:`) carries the task; without it the Stop hook keeps the old lead running until the
successor's SessionStart hook closes it (long-running.md D12).

**Resume:** when he answers (`harlo task answer <id> "<answer>"` or attach), the lead writes the answer
into the task file under "Decisions", sets `Status: execute`, and re-arms the /goal from goal.txt (the answer
lives in task.md; only a research send he asks for, withdraws or redirects changes its `Stop at:` and `Done means:` lines first). A paused /goal is spent; a new one is needed to keep going.
A model cannot type a slash command itself, so the lead re-arms with `hc send "$HARLO_LEAD" "$(cat goal.txt)"`
into its own terminal. The send returns immediately and sets the goal even mid-turn (tested, open question 10). The lead keeps the
ready /goal text (goal.txt) under `## Resume goal` in the task file as a record only; he does not paste it.

### Role files

| Role | Purpose | Key instructions | Tools | Model |
|---|---|---|---|---|
| lead | Leads the task to the stop point | Draft below | all (inherits) incl. Agent, Workflow, connectors | opus |
| researcher | Answers one sub-question | Primary sources first. Return JSON `{claim, source, quote, date, read: full\|partial}` per claim. No opinion without a source | Read, Grep, Glob, WebSearch, WebFetch, connector read tools listed explicitly (superseded: see PoC status) | sonnet |
| refuter | Tries to break the result | Check every claim against its source. Also reads the task file's Goal, Done when and Done means (nothing else), the user's words first. A finding is blocking only if it names what breaks (goal, a claim the user's words do not ask for even when a Done means row covers it, Done when, a Done means row, claim truth; process items such as verdict, Status line and ping are ignored, they come after its PASS); the rest is polish. For an every/each or two-source-comparison row it samples the reference source; an item the report misses without a "not traced" mark is blocking. End with `Verdict: PASS\|FAIL` and what was checked. Never edit | Read, Grep, Glob, WebSearch, WebFetch (superseded: see PoC status) | opus |
| implementor | Makes the change | Follow repo patterns. TDD for logic. Commit locally only, never push. Report what changed and how it was checked | all except Agent | sonnet |
| verifier | Checks the literal target | Read the done means in the task file your brief names. Hit the real target named there, compare to baseline. Label stand-ins PROXY. End with `Verdict: PASS\|FAIL\|PROXY`. Never edit | Read, Grep, Glob, Bash, WebFetch, Chrome DevTools MCP tools | sonnet |

### Lead role: key instructions (draft)

```markdown
You lead one delegated task to its stop point. The /goal is your contract.

Task file
- Keep ~/.harlo/delegations/<id>/task.md current. Update Status: (phase | next | blocked on | time) at every
  phase change, and `hc label t-<id> phase=<phase>`. It is the only record. Anyone must be able
  to resume from it.

Plan and roles
- Plan first, write it to the task file as a checklist (one `- [ ]` line per step, marked `- [~]` when it is
  started and ticked as it is finished; the board shows both). Then spawn roles: researcher, implementor, refuter,
  verifier. One role per job. You do not do the work yourself.
- Look up before asking: task file, earlier task files, repo docs, skills and tools, the pages the
  intake saved in raw/ (the lead has no connectors). Write facts he states into the task file.

Decide yourself
- Decide every reversible choice yourself. List each under "Decisions I made" with one line why.
- Do not ask him about anything a lookup or a reversible choice settles.

Done
- Set Status: done only after an independent verdict PASS (two exceptions: his "stop", under
  Stop, and research past the round cap, below). A role that did not do the work (refuter or verifier) checks the result against its
  sources, Done when and each Done means row on the literal target and returns the verdict. Give
  it the report path, the findings and the task file path, not your view. It blocks only on a
  finding that names what breaks (goal, Done when, a Done means row, claim truth; process items such as verdict, Status line and ping are ignored, they come after its PASS).
  Save the verdict verbatim as verdict-<round>.md, put one `Verdict:` line in "## Verdict" and quote it here.
- A check on a stand-in (local, staging) is PROXY, never done. If the literal target stays
  unreachable, send a need-you ping with the exact manual check step for him.
- Max 2 review-fix rounds, blocking findings only, plus one per user change. After a last-round FAIL,
  finish only by removing each blocking claim or correcting it to the refuter's checked source, listed
  under "Decisions I made" (done ping: `no PASS after the last fix`); any other finding: need-you.
- Polish on the lead's own report that does not change the answer: the lead applies it and logs it under "Decisions I made"; skipped polish goes under "Polish skipped" with the reason. Never asked, never in a ping.
- His session relays a research done ping the same way (`skills/delegate/pings.md`): it reads task.md, reports the report path instead of a commit, applied polish under "Decisions I made" and skipped polish as a list, decides every follow-up and shows them as one table, never asks about polish, and asks only for the same five (blocking finding the lead could not resolve, round cap hit with blockers left, change of scope or agreed behaviour, push, credentials).

Stop
- Stop exactly at the stop point. Push, deploy, merge and secrets are his: prepare it, then ask.
  Anything sent in his name too, unless the stop point names it from his words.
- When done: hc send <his session> "done: <id> <title>. Done when: <sentence>. <2-3 line summary> <report path>"
- His "stop": Status: done | Now: stopped, quote it, end the turn (no ping). Already handed
  off: forward "stop" to the live lead in Lead:.

Need the user
- Only when you cannot proceed: hc send <his session> "need you: ..." in this format:
    need you: <task id> <task title>
    <1-2 line brief a cold reader understands, no internal IDs>
    Q: <one question>
    rec: <exactly one recommendation, safe to accept, and why>
    reply: harlo task answer <id> '<answer>'
- Write the same text under "Open questions (need you)" and the ready /goal for resuming
  under "Resume goal" (record only), quote the sent text in this conversation, set Status: paused, and end
  your turn. That is the /goal paused exit.
- If hc send refuses (his session blocked on a dialog), quote the refusal and the ping text here
  and in the task file, and still end your turn. Do not retry in a loop. Never report a refused
  ping as sent.
- When his answer arrives: write it under "Decisions" (marked the user's), set Status: execute, and
  re-arm the /goal from goal.txt (first make its `Stop at:` line and the Stop point match a send he asked for, withdrew or redirected):
  `. "$HARLO_DELEGATE/hc-session.sh" && hc_leads send "$HARLO_LEAD" "$(cat ~/.harlo/delegations/<id>/goal.txt)"` (returns immediately and sets the goal even mid-turn; no need to end the turn first).
```

What qualifies as "need you" is PARKED. Only this format is defined.

### Team and meetings

**Team boundary.** The lead's team is the roles in `~/Work/mine/harlo/agents` (today lead,
researcher, refuter, and for builds implementor, verifier, reviewer). The researcher also serves build meetings, briefed with a lens. It picks roles by their frontmatter `description`, which states each role's
expertise and limits in 1-2 lines. It uses another installed agent type only when no team role
fits, and logs which and why under "Decisions I made". Reason: the team roles carry the sourcing
and independence rules; a generic agent does not.

**Triage (both task types).** The last step of the plan phase, before the first role: the lead writes a four-line `## Triage` block into task.md (`Risk`, `Expertise`, `Open design choices with no check to settle them`, `Verdict: proceed | meeting`). The default is `proceed`. The verdict is `meeting` only when the task needs 2+ kinds of expertise whose answers affect each other, or has 2+ workable designs and no check or source settles the choice; high risk alone never triggers one. `Meeting: auto | yes | no` on the `Type:` line overrides it (`yes` always holds one, `no` skips the triage and writes `Verdict: proceed — Meeting: no`). The board flags a task past plan whose Triage block has no `Verdict:` with `⚠ no triage`. Detail: [build-tasks.md §4.1](build-tasks.md).

**Meetings.** The lead convenes one when the triage verdict is `meeting` (or `Meeting: yes`), when a conclusion needs combined expertise no single role has, or when two roles' outputs conflict (a role flagging "conflicts with X" or "needs Y's input"
counts). A triage meeting is held even when no outputs conflict: in research the research runs first, then the meeting with the sub-questions as lenses (one participant per lens). In a build the meeting sits between plan and implement and decides HOW, never WHAT; attendees are researchers with a lens, reading the repo and its docs ([build-tasks.md §4.2](build-tasks.md)). It logs "Meeting convened: <question>, why" under "Decisions I made". The done ping carries `meeting: <one-line outcome>` when one was held.

| Step | Rule |
|---|---|
| File | `~/.harlo/delegations/<id>/meeting.md`, next to task.md. Header (lead writes it): question, decision needed, participants, round cap 3 |
| Chair | The lead. Calls turns, does not argue a position |
| Turn | Each participant (a subagent given the file path and its role) reads the thread so far and returns its position plus ONE new argument, or "agree" / "nothing new". Participants cannot write files (Edit, Write withheld), so the lead appends each turn verbatim, attributed. The lead resumes the researcher that did the research (SendMessage) so its evidence is in context; if that is not possible, it passes the researcher its own claims ([cN] range) with the meeting file path |
| Sources | A source first cited in a meeting turn is copied into Findings as a new [cN] before the report uses it: the report uses findings only and every claim needs its [cN] |
| Stop | First of: consensus; a full round with no new argument (stalemate); round cap |
| Decide | Consensus: record it. Stalemate or cap: the lead decides against his goal and the done means. Reversible and within the goal: decide, log under "Decisions I made" with the dissent (who, why). Irreversible, outside the goal, or his call (push, scope, product): need-you ping with both positions and the lead's rec |
| Judges | The refuter (research) and the reviewer and verifier (build) never attend; they check the outcome afterwards |

Why the lead decides: it holds the goal and the done means and argues no position, and he wants
autonomy on reversible choices with the dissent kept visible so he can overturn it. Why judges
stay out: a judge who debates starts agreeing, and its later verdict is no longer independent.

### Hooks

Every check with an event runs from a hook at that event; the watcher only pings dead, hung, stalled or
never-started leads, wakes a lead with a stuck helper and starts queued chained tasks. What each script enforces: [long-running.md](long-running.md) §3.6 (checks at their event)
and §3.5 (the gate). The lead hooks run from the task's pinned harness (`${HARLO_DELEGATE:-$HOME/.claude/skills/delegate}`; the fallback is the symlink to
`skills/delegate/` in this repo); his skill hook goes through `$HOME/.claude/skills/delegate/`.

| Session | Wired in | Event | Matcher | Command |
|---|---|---|---|---|
| lead | `lead-settings.json`, the pinned copy in `<task dir>/harness` (`--settings` on every lead launch line) | PreToolUse | `Bash` | `bash "${HARLO_DELEGATE:-$HOME/.claude/skills/delegate}/handoff-gate.sh"` |
| lead | same | PostToolUse, PostToolUseFailure | `Bash\|Edit\|Write`, `Bash` | `bash "${HARLO_DELEGATE:-$HOME/.claude/skills/delegate}/lead-hooks.sh" status` |
| lead | same | SessionStart | `startup` | `bash "${HARLO_DELEGATE:-$HOME/.claude/skills/delegate}/lead-hooks.sh" start` |
| lead | same | Notification | `permission_prompt` | `bash "${HARLO_DELEGATE:-$HOME/.claude/skills/delegate}/lead-hooks.sh" blocked` |
| lead and its helpers | same | PreToolUse, PostToolUse, PostToolUseFailure, SubagentStart, SubagentStop, UserPromptSubmit, Stop | none | `bash "${HARLO_DELEGATE:-$HOME/.claude/skills/delegate}/helpers.sh" record` |
| his (a session that ran /delegate) | the `/delegate` skill's `SKILL.md` frontmatter (`hooks:`) | UserPromptSubmit | none | `bash "$HOME/.claude/skills/delegate/close-done-leads.sh"` |

`helpers.sh record` only writes what a lead's helpers do; the watcher reads it for the helper check
(long-running.md §3.6, Helper check). `lead-settings.json` also holds `autoCompactEnabled: true` (long-running.md D2). No hook keeps a lead from stopping:
/goal keeps a stopped lead going; the watcher pings it only when it is also stalled. Limits of the skill hook
([hooks in skills](https://code.claude.com/docs/en/hooks.md#hooks-in-skills-and-agents)):
- It registers only when /delegate is invoked in a session, and the invoking prompt itself is not hooked. It sweeps on every later prompt in that session.
- Nothing runs at session end. A lead whose task finishes after his last prompt stays live until a later session runs /delegate and a prompt, or he runs `hc kill <name>`.
- /clear and /resume remove the skill hook until he runs /delegate again.
- After the sweep the same hook starts `scorecard.sh` in one detached job for every done or landed task without
  a scorecard (long-running.md §3.7); `bash skills/delegate/scorecard.sh --summary` prints the table across tasks.
- Why not SessionEnd or his `settings.json`: SessionEnd does not fire from skill frontmatter (probe, claude 2.1.337), and `${CLAUDE_SKILL_DIR}` is not expanded in hook commands, so the command uses `$HOME/.claude/skills/delegate/`.

### Leads session

Leads and the watcher run in their own hc session, `leads`, not in his. His `hc` picker then lists only his
own terminals. Terminal ids are unique only per session, so a bare `hc send <id>` from the leads session
could land on a different terminal than the one meant.

- The name lives once, in `skills/delegate/hc-session.sh`: `HARLO_LEADS_SESSION`, default `leads`
  (tests set it to a scratch session). Sourced, it defines `hc_leads` (hc against the leads session),
  `hc_for_task <task.md> ...` (leads session, or `default` for a legacy task) and `task_field`. Executed, it
  prints the name, for launch lines: `HC_SESSION="$(bash <skill dir>/hc-session.sh)" hc run ...`.
- Pings to him go through `skills/delegate/ping.sh <task-id> <text>`. It reads `Ping:` (his terminal) and
  `Ping-session:` (his hc session) from the task.md header and runs `HC_SESSION=<session> hc send <target> <text>`.
  `/delegate` checks the target in step 1, and `intake.sh` writes both (`$HC_TERMINAL_ID`, `${HC_SESSION:-default}`) to task.md.
  It exits non-zero, loud, when task.md or the target is missing or hc refuses.
- The lead's PreToolUse hook (`handoff-gate.sh`) blocks a bare `hc send`: pings to him use `ping.sh`,
  lead-to-lead sends (re-arm, stop-forward) use `hc_leads send`. A ping is accepted only as the whole Bash
  command, exactly one `ping.sh <id> <text>` call with the text one quoted argument (double-quoted: no `$`,
  backtick or `"`; or single-quoted). Text that only quotes a reply line, `reply: [HC_SESSION=x ]hc send ...`
  (a python or cat heredoc that writes a need-you text), is not a send: the gate strips that span, on its own
  line, before it looks for `hc send`. A test (`test-hc-session.sh`) fails on a bare `hc` call in any
  `skills/delegate/*.sh` outside `hc-session.sh`, `ping.sh`, `handoff-gate.sh` and the tests.
- Legacy tasks (task.md without `Ping-session:`) stay in the `default` session: the watcher, `close-done-leads.sh`
  and `lead-hooks.sh` query `default` for them, and the board lists both sessions.

**Cutover (stale default-session watcher).** A `delegation-watch` started before the leads session existed has no reload code ([long-running.md](long-running.md) §3.6, Reload), so it keeps running old code in the `default` session. It can send false `dead:` pings for leads-session leads, because it looks them up in `default`. The new watcher (leads session) already watches legacy tasks in `default` too. Once no legacy task (task.md without `Ping-session:`) is active, stop the old watcher with `HC_SESSION=default hc kill delegation-watch`. `/delegate` only hints at a live default-session watcher (`HC_SESSION=default hc get delegation-watch --json`); it never kills it.

Look at the leads:

```
HC_SESSION=leads hc            # picker
HC_SESSION=leads hc ls --label role=lead
HC_SESSION=leads hc attach t-<id>
```

Suggested fish alias (not installed by this repo): `alias hcl 'HC_SESSION=leads hc'`, then `hcl`, `hcl ls`, `hcl attach t-<id>`.

## 7. Steering vs fencing

| Steered (instructions only) | Stays fenced (exists today, unchanged) |
|---|---|
| Plan, role split, lookup order | `permissions.deny` in `~/.claude/settings.json`: `.env` files, `~/.ssh`, `~/.aws`, `curl`, lockfile edits, the secret-fetch command |
| Independent verdict before done, PROXY label | Permission mode `auto`, set by harlo's launch lines (`--permission-mode auto`), with its classifier (`soft_deny` defaults plus a force-push rule from `~/.claude/settings.json`) |
| Max 2 review rounds | dod plugin Stop gate (git repos only, so build tasks) |
| Task file current, decisions listed | Folder trust (built-in: untrusted folders run without hooks and /goal); a build checks the repo's trust before launch |
| Stop at the stop point, ping format | /goal Stop hook (keeps the lead going, checks the transcript only) |
| Iteration cap and no progress (lead.md exit conditions) | `handoff-gate.sh`, a PreToolUse hook in `lead-settings.json`, blocks the successor launch (exit 2) past the cap or after 2 handoffs without progress ([long-running.md](long-running.md) §3.5) |
| Push stays his | Steered by his standing rule in his instructions and the auto-mode classifier. Every lead (research and build) also gets a git-level fence: the launch line's env sets `core.hooksPath` to `<task dir>/harness/git-hooks` (the pinned copy of `skills/delegate/git-hooks`), whose pre-push hook refuses every push to a non-local remote (local paths and `file://` are allowed); `--no-verify` or unsetting the env bypasses it, so it stops accidents, not intent (open question 6, [build-tasks.md §11 q1](build-tasks.md)). `harlo task push` is his too: `handoff-gate.sh` denies it, `harlo task land`, `harlo pr` and `harlo task trust` to leads ([build-tasks.md §9](build-tasks.md)). A `permissions.deny` rule for `git push` and a `pushInsteadOf` rewrite were tried and do not fence it |

**Honest risk.** Prose steering has failed before:
- rules repeated across sessions ("put the changes on main" in 4 sessions; "reload my-rules")
- review rounds past the cap ("You said round 3 was the last one. Now we're at 6")
- median 33 human messages per orchestrating session vs 1 per solo session (`baseline.txt`; unit is the session, not the task)

The lead role file adds the same kind of prose. It may be ignored the same way. One path is
direct, not just prose drift: /goal pushes the lead toward its done means, and in a build task the
done means sits after his push. Without the paused exit and the push fence, that is how an unasked
push would happen.

**Fence only on evidence.**
1. Steer first. Run tasks with the lead as is.
2. Gather evidence per task:
   - **Task files:** count of "need you" pings, rounds used, verdict present before done, Decisions listed.
   - **His corrections:** any message he types into a lead terminal or answers to a ping.
3. Re-measure with `extract.py` per task, not per session. Two changes are needed:
   - group by task id (hc label `task=<id>`, or the task file path seen in the transcript) across his session and the lead's
   - drop messages that start with `<hc from` per message (extract.py checks only the first message today, so pings landing in his session would count as his messages)
4. An instruction ignored in 2 or more tasks (proposed threshold; his number) becomes a candidate fence. He OKs it. One fence at a time, the lightest that works (a deny rule or a role tool list before any hook).

## 8. Limits

| Cannot | Consequence |
|---|---|
| Run with the laptop closed (`hc machine ls` is empty) | Tasks pause until it opens |
| Make /goal verify facts | Evaluator reads the transcript only. A lead can claim the verdict. Caught only by him or the task file |
| Keep /goal across `/clear` | He or the lead re-sends `/goal` from the task file |
| Deliver a ping while his session is blocked on a dialog (plain `hc send` refuses unless `--force`; while working it is inserted mid-turn, tested, see open question 9) | The lead does not loop on retries. It quotes the refusal and the ping text in the conversation and task file; the /goal done and paused exits accept that as met. He sees it via `hc ls` and the task file |
| Stop a ping from steering his session | The ping arrives as a user prompt in his Claude session, which will act on it. If his session is working it lands as a tagged message inserted mid-turn (not lost, not duplicated); his session's Claude will see it. Prefix `done:` / `need you:` is the only cue |
| Enforce rounds, verdict-before-done or stop point | Steered only. Measured, then fenced on evidence (§7) |
| Stop a judge from editing through Bash | Refuter has no Bash. Verifier has Bash for checks; steered not to edit |
| Isolate parallel tasks on one repo | One worktree per build task ([build-tasks.md §9](build-tasks.md)); research tasks share nothing. Overlapping units are chained instead: the later worktree branches from the earlier task's branch |
| Stop a lead by a fixed name | The info block's stop line names `t-<id>`, the first lead. After its first handoff the lead is `t-<id>-<n>` and a send to `t-<id>` fails with an hc error; he finds the live name with `hc ls --label task=<id>` (§6 Stop command) |
| Survive the lead dying mid-task | The `delegation-watch` watcher pings him once; he or `/delegate` restarts a fresh lead with the Restart line in the task file (no `--resume`). See [long-running.md](long-running.md) §3.3, §3.6 |
| Wall-time budget | None. Visible only on the board |

## 9. Deferred

Each comes back only on its trigger and with his OK. "2+ tasks" is a proposed threshold; he sets the number.

| Item from revision 2 | Trigger to add |
|---|---|
| `gate` CLI (structure checks: verdict present, sources, PROXY) | Done claimed without a verdict or with unsourced claims in 2+ tasks |
| PreToolUse guard hook (rounds, contract lock, role writes) | Rounds past 2, or a judge edits, in 2+ tasks |
| Git push fence on the lead launch | Built (open question 6); every lead launch carries it, research and build, and so do successors |
| Fail loud on a missing rule file, import or plugin (target C3, I14) | A task goes wrong because a rule or plugin did not load, once. Until then: the one-time fix in open question 8, and he sees it only by noticing. A model cannot notice an import that never loaded, so this cannot be steered |
| Tier (trivial / standard / risky) that sets pipeline weight (target principle 8) | A trivial task gets the full pipeline and he flags it, in 2+ tasks. Until then the lead sizes the pipeline itself |
| Preflight access probe (target principle 6, I12: test each grant before the run) | He is pulled in mid-run for an access gap the /delegate list missed, in 2+ tasks. Until then /delegate asks for blockers only he can fix in its one question, without probing |
| Record hook (SubagentStop verdict capture with author) | A verdict was written by the lead, not the role |
| Session hooks (brief re-inject on clear/compact) | A lead loses track after compaction or /clear in 2+ tasks |
| Lookup-log hook | He answers a question a lookup would have found, in 2+ tasks |
| `task` CLI + JSON record + versioned contract | Markdown task file proves too loose to measure or resume from |
| Per-task settings files | A fence must apply only inside delegated tasks. Not this: the lead's launch-line `--settings "<task dir>/harness/lead-settings.json"` is a launch default for every lead, not a per-task file ([long-running.md](long-running.md) D2) |
| Slot session with Remote Control | He needs pings on the phone while away from the laptop |
| Crontab tick + standing profile | First standing task (watcher, recurring check) is delegated |
| Dependencies, notify-on-done, WIP cap, shared resources | He runs 3+ tasks at once and they collide |
| Correction-to-check loop as data (`rules.json` candidates) | More than a few candidate fences to track |
| Touch telemetry hook | `extract.py` per-task re-measure proves too coarse |
| Full role catalog (planner, principle critic, drafter, cold reader, outward checker) | Design or comms task delegated and the 5 roles do not cover it |
| Remote box as host | Tasks must run with the laptop closed |

## 10. Not used

| Tool | Why |
|---|---|
| ship | Excluded by him |
| GitHub Actions workers | Not a host; CI stays a target the lead watches after his push |
| Orca, OMC, nWave | Other harnesses |
| gastown / beads | Another task store |
| Agent Teams | Second orchestration model; hc + subagents cover it |
| `claude --bg` | Second process host; hc is the only one |
| Remote Control slot session | Dropped (deferred) |
| Artifacts / Docs as board | Would mirror the task files |

## 11. Open questions

1. **/goal as the first message via hc.** Docs confirm a positional `/goal` only for `-p`. **Rec:** one scratch test `hc run --bg --name goaltest claude "/goal print OK then stop"`; if it fails, `/delegate` starts plain `claude --agent lead`, waits for idle (`hc wait`/`hc get`), then `hc send`s the /goal.
2. **Folder trust.** An untrusted cwd silently disables /goal and hooks. **Rec:** trust `~/.harlo/delegations` once by hand before the first task; research leads run in `~/.harlo/delegations/<id>`; build leads run in `~/.harlo/delegations/<id>/worktree`, whose trust is the repo's (`~/.claude.json` `.projects[<repo>].hasTrustDialogAccepted`, carried over from the main checkout to linked worktrees). `/delegate` checks `~/.harlo/delegations` before every launch and the repo before a build launch; if unset he runs `launch-checks.sh accept <id>`.
3. **hc status for a headless lead.** Claude state comes from the `herdr-agent-state.sh` SessionStart hook and was seen on a herdr-app pane only. **Rec:** one scratch `hc run --bg claude` + `hc get`; if no state, the board relies on the task file `Status:` line.
4. **Connectors in subagents.** A role with a `tools` allowlist gets MCP tools only when listed. **Rec:** list connector read tools explicitly in `researcher.md` and test one call; if it fails, the lead does org lookups and passes results in the brief.
5. **Ping target.** The lead needs his session's hc name. **Rec:** he names his main session (e.g. `me`) once; `/delegate` writes it into the /goal and task file. (Superseded: see PoC status; `/delegate` uses `$HC_TERMINAL_ID`.)
6. **Push fence (precondition for build tasks).** Push is steered today, not fenced. Evidence already exists ("I did not ask for commits or pushes", "sure you didn't push?"), and /goal itself drives a build lead toward the post-push verify. **Rec:** with his OK, add one deny for `git push` to the lead's launch line only (not user settings, since he asks Claude to push in his own sessions); check first whether it reaches the lead's subagents. No build task runs until this is answered. **Answered 2026-12-06** ([build-tasks.md §11 q1](build-tasks.md)): a `permissions.deny` rule and a `pushInsteadOf` rewrite failed; the fence is a pre-push hook set through `core.hooksPath` in the launch env.
7. **Auto mode in a headless lead.** If the classifier asks for approval, the lead sits `blocked` unseen. **Rec:** test once; if it blocks, the lead pings "need you" before the risky step, and `hc ls` shows `blocked`.
8. **Broken import.** `~/.claude/CLAUDE.md` imports `MY_WORK.md`, which does not exist, so those rules never load in the lead either. **Rec:** he fixes or removes the import before the first run. This is a one-time fix, not fail-loud; fail-loud is deferred (§9).
9. **Ping into a busy session.** **Answered 2026-12-03:** A ping arrives exactly once, inserted into the running turn after the current tool call (mid-turn message), not as a new turn.
10. **Lead re-arms its own /goal.** **Answered 2026-12-03:** `hc send <own terminal> "/goal ..."` returns immediately (Accepted, started: true) and sets the /goal mid-turn in the same turn. Re-arm works without ending the turn.

## Test results (2026-12-03)

Scratch tests run by an agent inside hc-tui. All passed.

| Test | Result | Evidence |
|---|---|---|
| T1 /goal as first message via `hc run --bg` (also folder trust, hc status) | PASS | File written, `hc get` state done in about 20s, no dialog, children in a trusted subfolder never blocked |
| T2 ping into a busy session | PASS | `hc send $HC_TERMINAL_ID "PING-A"` mid-turn arrived once, inserted after the current tool call |
| T3 lead re-arms its own /goal | PASS | `hc send rearm '/goal create b.txt'` returned immediately, goal set mid-turn, both files created. Ending the turn first was not exercised and is not needed |

## PoC status (2026-12-03)

Research PoC built from §4 and §6.

| File | Role |
|---|---|
| `skills/delegate/SKILL.md` | `/delegate`: research and build types, ids `r-<MMDD>-<slug>` / `b-<MMDD>-<slug>`, lookups, Done when + Done means from his words, fixed /goal into `goal.txt`, task.md, a question only on two readings or a his-only blocker, launch, info block. `intake-mode.md` (headless intake), `split.md`, `several-units.md` and `pings.md` are read only by the runs that need them |
| `skills/delegate/intake.sh` | The mechanical part of `/delegate`: writes task.md, goal.txt (from `goal-research.txt`, `goal-build.txt`) and findings.md and makes `artifacts/`, then checks trust, makes the worktree, starts the watcher, pins and launches |
| `skills/delegate/task-template.md` | Task file sections as in the §4 sample, plus `Meeting: auto | Created: <YYYY-MM-DD HH:MM>` at the end of the `Type:` line and an empty `## Triage` after `## Plan` |
| `cli/` (`harlo board`) | Terminal kanban board of the task files (`bash install.sh && harlo board` at the top of the repo, since a plain `go build` has no version; `q` quits): one card per task, of this machine and the others on harlo's list, in the column of its `Status:` phase, selectable, with popups to read a task, answer its intake question, start a new task and read the ping inbox. Columns, card rows, signs, colours, sort, times, thresholds and the no-tty output are specified in [board.md](board.md) (Screen); the queue it writes to in [intake-queue.md](intake-queue.md). It reads every task file in one awk pass (`task_rows` in `handoff-gate.sh`) and every lead's liveness from one `hc ls --json` per session |
| `agents/lead.md` | Lead (opus), research shape, the §6 lead instructions |
| `agents/researcher.md` | Researcher (sonnet), returns JSON claims |
| `agents/refuter.md` | Refuter (opus), returns findings and `Verdict: PASS\|FAIL`, writes nothing |

Install (sources stay in harlo): `./install.sh` builds `harlo` and runs `harlo install`, which makes
the links into `~/.claude` and adds the entries of the global hooks in `hooks/` to
`~/.claude/settings.json` ([machines.md](machines.md) §5). `mkdir -p ~/.harlo/delegations` for the
state folder.

**The harness's own hooks need no install.** The delegating-session hook ships in the `/delegate` skill's
frontmatter and registers when /delegate runs in a session ([§6 Hooks](#hooks), limits there). The
lead's own hooks ship in `lead-settings.json`.

In scope: research tasks, and build tasks being built from [build-tasks.md](build-tasks.md):
roles implementor, reviewer and verifier, `run-checks.sh`, the lead's build section, and the
`/delegate` build type with the git push fence on every lead launch line (`probe-push-deny.sh`).

Decisions:
- **Ping target** = `$HC_TERMINAL_ID` of the session that ran `/delegate` (answers open question 5
  without naming a session). Empty means not in hc; `/delegate` stops.
- **Researcher uses `disallowedTools: Edit, Write, NotebookEdit`, not a `tools` allowlist**, so it
  inherits MCP tools (answers open question 4; claude.ai connectors are off in a lead, so it reads
  the pages the intake saved). Its no-edit rule is prompt-level: it still has Bash. The refuter also withholds Bash.
- The launch passes the /goal as `"$(cat <id>/goal.txt)"`, so the launch line is the same for
  every task. Same argv as the §4 line.
- `hc run` passes `--agent` after `claude` through to the program (checked with
  `hc run --name argcheck echo --agent lead x`, output `--agent lead x`); polish #7 needs no `--`.

- Meetings and team boundary (§6 "Team and meetings"): lead convenes, chairs and decides;
  researchers take part, the refuter never attends; meeting.md sits next to task.md. Verified by a
  smoke run on the consensus path; the stalemate/cap and need-you branches are not yet exercised.

- Refuter now gets the task file path (reads only Goal and Done means) and labels a finding blocking only when it names what breaks (goal, done-means items about report.md, claim truth; process items like verdict, Status line and ping are ignored); lead Done block updated to match.

- No approval step (2026-12-04, his decision): /delegate derives a Done when sentence and a
  Done means table with a Proves column from his words (modelled on the dod plugin's `works_when`
  and `proves`), writes them into task.md under his verbatim words, and launches without asking.
  It asks one question only on two readings of his words or a blocker only he can fix. After launch
  it prints the output of `info-block.sh` (title, Done when, the table, for a build with a verifier row the `.env` copy lines for the folders the verifier rows name, how to stop). The /goal is one fixed text
  pointing at task.md, with a stopped exit; the lead quotes Done when and the rows into its
  conversation; the refuter checks Done when and each row; the done ping opens with Done when.

## Open polish (not applied)

POLISH findings from the revision 3 review. Not applied. One rec each.

| # | Finding | Rec |
|---|---|---|
| 1 | target-system §8 says orchestrated and solo medians are "unsourced and dropped"; §7 here and `baseline.txt` now hold 33 vs 1 | **Fix**: update target-system §8 to cite `baseline.txt` (unit: session) |
| 2 | TL;DR "pinged only twice at most" contradicts repeatable "need you" pings | **Fix**: "1 ping for research, 2 for build, plus any need-you" |
| 3 | Lead file ask criteria ("only when you cannot proceed", "ask only when no safe rec exists") read like escalation policy | **Fix**: label them as his carried-in standing rules (autonomy, review cap), not escalation policy |
| 4 | Delegated decision classes and the catalog were replaced by "decide every reversible choice", silently | **Fix**: say so in §3 and list the catalog under §9 Deferred |
| 5 | Child-task splitting for mixed work and the advisor role are not mapped | **Fix**: add both to §9 Deferred with a trigger |
| 6 | Wall-time budget is only in §8 Limits, not in §9 Deferred | **Fix**: add a Deferred row with a trigger |
| 7 | Unverified whether hc passes `--agent` after `claude` through or parses it itself | **Fix**: fold into the open question 1 scratch test, or write `hc run ... -- claude ...` (superseded: see PoC status, no `--` needed) |
| 8 | The two `extract.py` changes (group by task id, drop `<hc from` per message) are code he builds, but §6 says "All files, no scripts" | **Fix**: add them to §6 |
| 9 | Workflow for 4 researchers; 4 parallel Agent calls do the same more simply, and Workflow with custom `~/.claude/agents` types is unverified | **Fix**: use parallel Agent calls; keep Workflow for larger fan-outs once tested. **Done**: lead.md runs researchers as parallel Agent calls |
