# Delegation: problem space and target system

2026-12-03: added agent strategies section.

2026-12-03: principle 3 changed to steer-first (his decision). Code-enforcement wording reworded to steer-first; unrealised parts point to tool-mapping §9 Deferred.

## TL;DR

1. **Goal (the user's words):** delegate a task, an orchestrator leads it to the end, he is pinged only for critical decisions or real blockers. Today he is the contract, registry, supervisor, oracle, hands and router for every task.
2. **Target:** one durable task record holds the truth. An agreed /goal contract on it sets goal, done-check, authority and stop point. One runtime runs a per-task lead role inside that contract. Sessions are disposable.
3. **Done is proven:** a role that did not do the work checks the literal target against a baseline. Steer first: roles and instructions do the work and judge it; code fences only what already exists or what evidence shows steering fails at. Stand-in checks are labelled PROXY.
4. **His attention:** one board that updates silently, one escalation slot that is the only thing allowed to notify him. The escalation policy is PARKED: slot and interface names only.
5. **Metrics:** today's numbers are pattern counts, not occurrences. The baseline is re-measured per task in one unit (human messages per task, by class) before any target is set. He sets every target.

## Contents

- [Problem space](#problem-space)
  - [Problems in short](#problems-in-short)
- [Works today: preserve](#works-today-preserve)
- [Verification notes](#verification-notes)
- [Merge map](#merge-map)
- [Agent strategies (why this shape)](#agent-strategies-why-this-shape)
- [Target system](#target-system)
  - [1. Principles](#1-principles)
  - [2. Components](#2-components-one-job-each)
  - [3. Lifecycle](#3-lifecycle-one-skeleton-steps-set-by-profile)
  - [4. Parallel tasks: what he sees](#4-parallel-tasks-what-he-sees)
  - [5. Knowledge flow](#5-knowledge-flow)
  - [6. Escalation slot](#6-escalation-slot-parked)
  - [7. Invariants](#7-invariants)
  - [8. Metrics](#8-metrics)
  - [9. Problem to capability traceability](#9-problem---capability-traceability)
- [Judge notes](#judge-notes)
- [Open polish (not applied)](#open-polish-not-applied)

---

## Problem space

Goal (the user's words): delegate a task, an orchestrator runs it to the end, he is pinged only for critical decisions or real blockers.
Ranked by how much each problem stops "delegate and walk away".

**Units in the Frequency column.**
- "N/8 shards": in how many of the 8 mined shards the pattern appears.
- Category names with a number (for example "approve 13"): count of intervention **pattern rows** in wf1.json (140 rows across 8 shards; sessions are duplicated across shards). These are LLM-clustered patterns, **not** counts of human messages. They show spread, not volume, and are not a metric baseline (see §8).
- "unsourced": the number came from an earlier mining step (likely a query on rows.pkl) that is not in the evidence files. Treat as unknown until re-measured.

| # | Problem | Strongest evidence | Frequency | Root cause |
|---|---|---|---|---|
| P1 | No task contract: goal, task type, allowed actions, delegated authority and stop point are missing | "per recs" appears in 60 user-message lines of the digests (38 distinct texts; digests duplicate sessions, so the unique count is not measured); autonomy re-granted in 49bb1377, 5b56ec1a, b6061990, da19f54b, 13a2b8a7; "I did not ask for commits or pushes. That was an exploratory task" (8e8ca550); "I didn't say go" (26eff9cc); "I am deciding this" (7c0403e4); he built a hook that nudges when a prompt has no stop point (wf1.json; fire count unsourced) | 8/8 shards; pattern rows: approve 13, re-prompt 11, a large share of correct 51 | No contract object that the runtime reads and enforces. /goal is used ad hoc, lives in chat and is lost on /clear |
| P2 | No durable task record above sessions. He is the registry, and context dies with the session | "nvm, that was the wrong session" (d2b5314f); hunting for the Planner session (a37acbc0); "I cleared the context of the implementor... remind it how to work" (64d837a3); "restart the test session. Instruct it again" (ac5a61a4); handoff prompts at the end of most long sessions; herdr restart lost sessions (8a813fa1) | 8/8; several concurrent sessions (share and max unsourced); sessions run up to 13 days | Task identity, owner, workspace, state, decisions and follow-ups exist only in a transcript. Background work is tied to the session process |
| P3 | No supervisor. Status has to be pulled, and the events that do arrive are noise | "how much longer? / now what? / where are we in short"; about 50 raw events once a watcher was attached (da19f54b); monitors expire every 30 min and were re-armed 25+ times (2959ceee); one notification per CI job (adcc5df7); gates seen by him first ("ship is in accept / there's an ask") | 8/8; pattern rows: status-check 10; floods in 6/8 | Each session watches its own work with short-lived pollers. Nothing condenses events into state. Background work has no finish-summary contract |
| P4 | "Done" is self-graded against proxies | "is this done and verified on prod?" (d2b5314f); "Shouldn't the label have moved to ship-failed?" (5b56ec1a); "fixed it by assumption, not by measurement" (26eff9cc); invented targets and metrics ("who set the 60s target?", "120 min limit is ours"); fabricated quote in shareable output (2cbbb722) | 7/8; pattern rows: re-validate 15 | The worker checks its own work against its own model or a stand-in. No evidence model: no source per claim, no baseline, no expected-state check on the literal target |
| P5 | Review and fix loops have no budget, process weight does not match change size, and feedback is slow | "You said round 3 was the last one. Now we're at 6" (cdea60ba); at least 8 review agents (f5f07d77); "every time you say it's a one-liner you do the full dod cycle" (f602784c); check steps up to 35 min (cdea60ba); full test runs killed (f602784c) | 7/8 over-long loops; 3/8 slow feedback; DoD waivers seen in 6f59825d, 32923947, 6a0ffc12, 145fdf8a | The round cap, "good enough" bar and change-size tiers exist only as prose. Criteria are not set up front. Non-blocking findings go to him by default. Nobody owns loop time |
| P6 | He is the oracle: knowledge is not looked up where it already exists | "token name should be <org-standard token name>" (d2b5314f); "Jira projects are AIM and NET / I created the team" (d93498ef); "ah, yes, the skill exists" (071da2ed); "We ran a planner PoC, didn't we?" (ac5a61a4); CLAUDE.md imports MY_WORK.md, which does not exist (verified), so the work rules never load | 8/8; pattern rows: re-explain 16 | No lookup step before asking or building. It should cover repo docs, earlier work, the tool and skill inventory, and org connectors (decided: org and people facts come from connectors). Facts he states are not saved. A missing context import fails silently |
| P7 | He is the hands: steps only he can do are not told apart from missing agent access | He ran prod SQL and pasted results over many rounds (951b442b); he ran e2e steps 1 to 12 by hand after Jira 401/404 (9ec82156); keychain login failed in a non-interactive shell (d2b5314f); manual Jira UI automation (6a0ffc12) | 6-8/8; pattern rows: unblock 13; split between access gaps and policy steps not measured | Nothing records per task what the agent can reach, what needs a one-time grant, and what stays with him. Blockers show up mid-run one at a time. Human-only steps are not batched |
| P8 | He routes and isolates parallel work: no roles, no protocol between agents, shared workspace | "did you ping dd-stats?" (d2b5314f); "ask the other session to notify you" (2959ceee); "you need to work in a worktree. dods won't clash" (3a25ac66); reviewer picked up another plugin's findings (26eff9cc); "I need the main repo folder" (8e8ca550); "Are you working in a worktree? / sure you didn't push?" | 6/8 | Isolation is opt-in for each instruction. No role catalog, no rule for who owns a task or who to notify, and no workspace or push state on the task. Peers know each other only through prompt text |
| P9 | Only ticket-to-PR work has a lifecycle. His other hats are run by hand | Orchestrating sessions need many more human messages than solo sessions (exact medians unsourced); research, triage, design, comms and review run as steered sessions (951b442b: 97 msgs over 8 days); the harness covers one repo with Deploy and Verify as stubs; 3 harness runs ended with no result | 8/8 | Automation was built for one task shape. No generic lifecycle with roles and done-checks per task type |
| P10 | Recurring and event-driven work runs inside long-lived chat sessions | my-tickets session up 15 days; "pause the watcher until Monday" / "Can your task be paused?" (951b442b); 299 Teams searches (a8a94999); 7 PR-watcher restarts (8e8ca550); no path to keep work running when the laptop closes (b7ce5201) | 5/8 | No trigger and scheduling layer outside conversations, with its own pause, quiet hours, restart survival and reporting |
| P11 | His questions are scattered and hard to read | Asks arrive in terminals, triage tables, tracker comments and review advisories; "I didn't see the nudge / which session?"; "What is D? ... I don't need to scroll back" (3a25ac66); "What is 41? / stage B"; "isn't it in your instructions that I am a visual person?" | 5-8/8 | No single inbox for decisions and no checked format. The escalation policy is PARKED: reserve a slot only |
| P12 | Standing rules fail silently, and corrections do not turn into enforcement or metrics | "You seem to have started skipping the dod definition" (32352371, plugin not loaded); "put the changes on main", repeated in 4 sessions; "reload my-rules" (d7302f3b); the retrospect skill has 0 uses (wf1.json); 28 harness sessions mislabelled as human | 7/8; pattern rows: remind 11 | Policy is long prose followed on a best-effort basis. No required-steps check per task type, no loud failure, no per-task telemetry, no loop from correction to check |
| P13 | Plans break his standing design principles | "Again, you're stiffening the harness" (49bb1377); "Jira is an adapter, why put it in project instructions?" (6a0ffc12); "use more code, not the agent" (adcc5df7); "over-engineered for a month of feedback?" | 7/8; a large part of the correct 51 pattern rows | Principles live in prose. No independent check of a plan against them before he sees it. Planners optimise for completeness, not minimality |
| P14 | Output for other people needs rewriting before it goes out | "too technical / it informs, doesn't decide"; "Panel 2, I do not understand" (10d50f05); "don't use their real name" (a1a7a7a8); "I mentioned ... to a colleague in person" (3fc2a325) | 7/8 | Audience, voice and privacy are not set before drafting. No cold-reader check before he sees the draft. Context from outside the session is not asked for |
| P15 | Orchestration sprawl with no target architecture (meta cause) | 7 orchestrators, 3 runtimes and 3 done-gates; Orca hooks fire on every tool call and do nothing outside Orca; 0 agent-issued hc calls in 30 days | Whole inventory | Tooling grew bottom-up, one pain point at a time, with no shared task source of truth for tools to plug into |

### Problems in short

- **P1 Task contract.** One gap with two failure modes. With no stated authority, agents ask about everything ("per recs"). With no stated scope, they overstep (commit or push on exploration work, build when he asked for a preview). /goal is the agreed fix, but today it is chat text: not persisted, not machine-read, not enforced. The contract needs: goal in his words, task type, done-check, stop point, allowed and reserved actions, delegated decision classes, and a slot for escalation policy (parked).
- **P2 Durable task record.** Task state, decisions and follow-ups live in transcripts. Restarts, /clear, compaction and sleep wipe them. He carries continuity with handoffs and his memory, and routes by pane name. Good handoffs ("FINAL, do not re-litigate") already show what the record should hold.
- **P3 Supervisor.** Status is pulled, not pushed. Raw event floods and expiring in-session pollers waste his attention and the context of the orchestrating session. Gates sit idle until he notices them. He needs a condensed state (phase, next step, blocked on, links, where the work lives) he can look at any time.
- **P4 Grounded done.** Workers grade themselves against local runs, assumptions or invented numbers. He re-checks the live target himself, which removes most of the value of delegating. Done needs evidence tied to the literal target, a source for each claim, and a baseline.
- **P5 Loop budget.** Rounds go past the 2-round cap. Each round brings up new non-blocking advisories that are sent to him. A one-liner gets the full cycle. Slow checks (up to 35 min) multiply the cost. Criteria are not set up front, so each round finds one more gap.
- **P6 Oracle.** Org, domain, environment and prior-work facts, and existing tools, are asked of him or guessed. Most are already written down or reachable through connectors. Facts he states are not saved, so the next session asks again. A broken rules import (MY_WORK.md missing) fails silently.
- **P7 Hands.** Steps reserved for him by policy (push, secrets, product calls) are legitimate. Access gaps (prod DB, tracker scopes, non-interactive login) are not, but both land on him one at a time, mid-run. The task needs capabilities declared and checked before the run.
- **P8 Router.** Parallel tasks share a checkout and collide. Agents coordinate peer to peer by name, or through him. There are no roles, no ownership and no notify-on-done rule. This caps how many tasks he can run at once.
- **P9 Other hats.** Delegation works only for the narrowest task shape. Research, triage, design, comms and review have no lifecycle, so he runs them himself. That is where most of his messages go (daily volume not yet measured from a cited source).
- **P10 Standing work.** Watchers and crons live in chat sessions that stay open for days. They die with the session, have no pause or quiet hours, and poll expensively. The idea works (75 cron cycles with 2 human messages). The hosting does not.
- **P11 Asks.** Questions come from many surfaces in free text, with internal IDs and no brief. Every unreadable ask costs him an extra round trip. Only the channel and format belong here. What should reach him is PARKED.
- **P12 Silent rules.** Every rule he adds is more prose that is again not enforced. Missing gates, unloaded plugins and stale rules fail silently. Nothing measures human touches per task, so he cannot tell whether the system is getting better.
- **P13 Design principles.** Plans over-build, push logic into prompts, mix use-case details into a generic core, and use structural names. The planner and architect hats stay with him.
- **P14 Outward output.** Drafts in his name get the voice, audience or privacy wrong. This is the riskiest output to delegate.
- **P15 Sprawl.** This is the cause behind P2, P3 and P8. Each tool owns one slice, and no target system ties them together. Context only, not a problem to fix directly.

## Works today: preserve

- Role separation per task (context brief, then implementor, fresh independent reviewer, fixer, live verifier). It catches real bugs. Cap the rounds, keep the roles.
- /goal-style grants with an explicit stop point ("report when live on prod, only bring blockers"). This is the basis of the agreed /goal decision.
- Numbered decisions, each with one recommendation. Cheap for him to answer, and the recommendations are usually right. Keep the format, ask less often.
- Handoffs with decisions marked final, a deferred list and clear ownership. This is the content a durable task record should hold.
- Adversarial cold-reader and refute audits before sharing (a fabricated quote was caught in 2cbbb722; 10 and then 7 blocking findings in 64d837a3).
- Workflow fan-out for research or analysis with structured, sourced results and little supervision (321a2888, 3a25ac66).
- Fire-and-forget on well-scoped tasks (solo sessions need very few messages, exact median unsourced; 32923947 went from ticket to prod in 7 messages).
- Peer sessions that run unattended when roles are clear (6a0ffc12 planner and implementor delivered several bundles in one afternoon).
- A scheduled monitor that asks only when a person is needed (48f8728e: 75 cycles, 2 human messages).
- A model Principal plus adversarial advisor at gates already runs headless. It is the main existing lever for routine gates and needs a budget and bounds.
- Determinism first: the LLM reasons, code does the mechanics, code checks the structured outputs.
- Verifying on the live target after his push. Keep it, drop the noise and expiry.
- Parking out-of-scope ideas as issues.
- His corrections are a usable signal for improving the system.
- Steps that stay his by choice: push and deploy, merges, secrets, product and UX calls, sign-off on anything sent in his name, pre-release manual tests.

## Verification notes

- I spot-checked session IDs against /private/tmp/claude-503/-Users-localadmin-Work/aa4cdf21-bb26-44f7-98a8-b6c1db903a89/scratchpad/wf1.json. All 10 are present: d2b5314f 67 hits, 6a0ffc12 37, 951b442b 31, 8e8ca550 31, cdea60ba 28, 9ec82156 28, 26eff9cc 27, a8a94999 10, 48f8728e 6, 2cbbb722 3.
- I also found these quotes verbatim there: "nvm, that was the wrong session", "You said round 3 was the last one", "299 Teams", "fixed it by assumption, not by measurement", "fabricated quote".
- I checked the import claim on disk: /Users/localadmin/.claude/MY_WORK.md does not exist, and /Users/localadmin/.claude/ME_WORK.md does.
- Category counts (correct 51, re-explain 16, re-validate 15, approve 13, unblock 13, remind 11, re-prompt 11, status-check 10) match wf1.json. They are pattern rows, not occurrences.
- "retrospect 0 uses" and the stop-point nudge hook are in wf1.json. "per recs": 60 user-message lines in /private/tmp/claude-503/-Users-localadmin-Work/aa4cdf21-bb26-44f7-98a8-b6c1db903a89/scratchpad/digest/*.md, 38 distinct texts.
- Session-level baseline (concurrency, per-session medians, messages per day) is sourced in `baseline.txt` next to this doc (computed by `extract.py`). Unit is session, not task, so §8 still re-measures per task. Nudge fire count and access-gap share remain unsourced.

## Merge map

| Merged | Lens A | Lens B |
|---|---|---|
| P1 | P2, P3 | P3 (authority part), P4 |
| P2 | P8 | P1, P5 |
| P3 | P1 | P2 |
| P4 | P5 | P8 (proxy part) |
| P5 | P4, P14 | P8 (loop part) |
| P6 | P7 | P9 |
| P7 | P10 | P10 |
| P8 | P9 | P6, P7 |
| P9 | none | P11 |
| P10 | P1 (part) | P12 |
| P11 | P11 | P3 (channel part) |
| P12 | P13 | P14 |
| P13 | P6 | none |
| P14 | P12 | none |
| P15 | none | P13 |

---

## Agent strategies (why this shape)

Strategies stack. Each layer runs inside the one above.

```
OUTER LOOP (/goal) — keeps going until done is visible
 └─ PLAN-AND-EXECUTE (lead) — plan → critic → execute → independent verify
     └─ ReAct (each role) — Claude Code's native loop
RALPH-style fresh context — the lead self-hands off to a fresh copy at a phase boundary when its context is full (`context-used.sh`, `CONTEXT_HANDOFF_TOKENS`, default 150000), task file = memory (long-running.md)
HUMAN-ON-THE-LOOP — he pulls the board; pinged only when needed
REFLEXION across tasks only — corrections become candidate fences with his OK
```

| Strategy | Evidence | Fit |
|---|---|---|
| Outer Loop | 11 re-prompt patterns ("continue", "keep going"), 10 status-check patterns; he used /goal ad hoc in 6 sessions | Strong: /goal |
| Plan-and-Execute | He works plan-then-go; plans over-build (P13); criteria not fixed upfront (P5) | Strong, with a principle critic before execute |
| HITL | Today's problem: "per recs" in 60 lines, approve in 8/8 shards, median 33 msgs per orchestrating session | Move to human-on-the-loop |
| Ralph Loop | Context dies on /clear, compaction, 13-day sessions (64d837a3); scheduled monitor 75 cycles / 2 human msgs (48f8728e) | Good for long builds and standing tasks; task file = progress file. Built as lead self-handoff at phase boundaries when the context is full (`context-used.sh`, default 150000 tokens), not a wrapper script: [long-running.md](long-running.md) §3.3 |
| ReAct | Default inner loop of every Claude Code agent | Implicit, nothing to design |
| Reflexion | Self-grading is a failure (P4); corrections never become lessons (P12, retrospect 0 uses) | Not within a task (independent refuter replaces self-critique); yes across tasks, human-approved |

---

## Target system

**Base: the minimal-system design (5 components). Grafts come from proof-of-done and delegate-and-walk-away.**

**In short**
- One durable **task record** holds the truth. The agreed /goal contract is a set of fields on it.
- One **runtime** runs every task through one lifecycle skeleton. A per-task **lead** role leads the work inside the contract. Sessions are disposable workers.
- **Done** is proven by a role that did not do the work, on the literal target, against a baseline when the profile has one.
- He sees **one board** (updates silently) and **one escalation slot** (the only thing that may notify him). Steer first: roles judge; code fences only what exists or what evidence demands.
- **Escalation policy is PARKED.** Only the slot and its interface names are defined.

```mermaid
flowchart LR
  G["/goal (his words)"] --> C1["C1 Task record<br/>contract, state, facts, evidence"]
  C1 --> C2["C2 Runtime<br/>lifecycle, bounds, budgets"]
  C2 --> L["lead role (per task)"]
  L --> R["role instances<br/>worker, reviewer, verifier..."]
  R --> C3["C3 Gate checker<br/>(independent role verdict)"]
  L --> C4["C4 Knowledge lookup<br/>(query only)"]
  C4 --> C1
  C2 --> C1
  C1 --> C5["C5 Board (silent)"]
  L -->|cannot resolve| S["Escalation slot<br/>(PARKED)"]
  S -->|only notifier| He((Him))
  C5 -.looks.-> He
```

---

### 1. Principles

| # | Principle | Removes |
|---|---|---|
| 1 | **The record is the truth.** Sessions, chats and panes are views of it and can be thrown away. | P2, P15 |
| 2 | **No contract, no run.** Every task starts from a /goal contract. The agent drafts the missing fields. He sees the contract (Done when, Done means) after launch and can stop the lead (steered; no code refuses a run). | P1 |
| 3 | **Steer first: roles and instructions do the work and judge it; code fences only what already exists or what evidence shows steering fails at (added one at a time with his OK).** Every judgment (principles, voice, cold reader, fact refute, done) is made by an independent role and recorded as a verdict. | P4, P5, P12, P13 |
| 4 | **Done is proven, not claimed.** It needs a check on the literal target, an independent checker, a source per claim, and a baseline when the profile defines one. A stand-in check is labelled PROXY and never counts as done. | P4 |
| 5 | **Look up before asking.** Order: record, earlier tasks, repo docs, tool and skill inventory, org connectors, then him. Facts he states are saved. | P6 |
| 6 | **Declare access before the run.** Grants and steps only he can do go in one batched ask. | P7 |
| 7 | **State is pulled from the board, never pushed per event.** Only the escalation slot may notify him. | P3 |
| 8 | **Bounded loops, weight by size.** Round and wall-time budgets plus the done criteria are set in the contract. A tier picks how heavy the pipeline is (tier deferred: the lead sizes the pipeline until evidence calls for it). Only blocking findings loop. | P5 |
| 9 | **Isolated by default.** Each task has one owner and one workspace. Tasks coordinate through the record. | P8 |
| 10 | **Authority comes from the contract.** Inside a locked contract the lead decides every decision class the contract delegates, without asking (his standing rule: autonomy after an agreed plan). Reserved actions always pause for him. A contract grant overrides any global default. What happens to a decision the contract does not cover is escalation policy (PARKED). | P1 |
| 11 | **Every correction becomes a candidate check,** added only per principle 3 (evidence, his OK). | P12 |
| 12 | **Fewest components.** A new need becomes a field, a profile, a role or a check, never a new component. | P15 |

---

### 2. Components (one job each)

| Component | Owns | Never does | Removes |
|---|---|---|---|
| **C1 Task record** | Identity, contract, phase, owner, workspace and push state, decisions (marked final), **facts (single owner: value, source, date, scope task / repo / org / personal)**, **evidence ledger** (claim, source, baseline, target, checker, proxy flag), capability manifest, schedule, dependencies and notify-on-done, follow-ups, touch telemetry, escalation slot. Also holds the **decision class catalog** (data, see below) | Execute, present | P1, P2, P8, P10, P12, P15 |
| **C2 Runtime** | Runs the lifecycle skeleton. Starts the lead and role instances in isolated workspaces. Holds the contract (allowed and reserved actions, stop point) and the budgets (rounds, wall time) as bounds the lead is steered to keep; code enforces only existing fences or ones evidence adds (principle 3). Pauses at a reserved step and resumes after his action. Turns events into record state. Wakes scheduled and triggered tasks. Survives restarts and a closed laptop. | Hold policy content, talk to him directly, judge quality | P2, P3, P5, P8, P9, P10 |
| **C3 Gate checker** (independent role verdict; code only where principle 3 allows) | Structure checks: contract fields complete; required steps per profile ran; a verdict exists from an independent role (one that did not produce the work) and that verdict passes; every claim and number has a source; done-check names the literal target; PROXY label present when the target was not hit; ask object fields present. **Steered at start:** all of these. Loud failure on a missing rule, plugin or import cannot be steered (a model cannot notice what never loaded); it is deferred (tool-mapping §9) until evidence calls for it. **Fenced in code:** only fences that already exist, plus any check evidence shows steering fails at, added one at a time with his OK (I19, I20). | Judge content, decide product questions | P4, P5, P11, P12, P13, P14 |
| **C4 Knowledge lookup** | One query interface over C1 facts and earlier records, repo docs, the tool and skill inventory, and org and people connectors. Writes facts he states to C1. Logs which sources it searched. **Stores nothing itself.** | Ask him (that goes through the escalation slot), own facts | P6, P7 |
| **C5 Board** | One view of all tasks read from C1, updated silently. Hosts the escalation slot's inbox and finish summaries. Writes his answers back to C1 as final decisions. | Notify on its own, decide what deserves a ping (PARKED) | P3, P8, P11 |

**Merged on purpose**
- Supervisor goes into C2. Whoever runs the task owns its status.
- Triggers go into C2 plus a schedule field on C1. Standing work is a task with a schedule.
- Inbox goes into C5. He has one surface.

**Roles are instances, not components.** C2 starts them per task. Catalog:
- **lead** (one per task): leads the task to its stop point. Picks and adapts the pipeline within the profile's bounds and the contract's budgets. Splits mixed-type work (for example research then build) into child tasks linked by the dependency field. Before anything goes to the escalation slot, it tries to resolve the blocker within budget: C4 lookup, an alternative path, the advisor.
- context brief, planner, **principle critic**, implementor, fresh reviewer, fixer, **evidence verifier**, researcher, refuter, drafter, **cold reader**, **outward checker** (voice, audience, privacy), advisor (the model Principal for routine gates).

**Role permissions (steered; fenced per principle 3):** reviewers and verifiers never edit. No role certifies its own output. The lead never certifies done.

**Decision class catalog (C1 data, owner: him; the lead proposes additions).** Named classes of decisions (for example scope, design choice, review finding fix/skip, naming, dependency, outward wording). The contract's delegation and every ask refer to a class from this catalog. **Contents: open item**, to be seeded from the 140 intervention pattern rows in wf1.json. Classes are data, so this adds no component.

**Task-type profiles are data.** Each holds a done-check template, required steps, which lifecycle steps apply, a default role pipeline the lead may adapt within bounds, default budgets and a tier rule.

| Type | Default pipeline | Baseline step | Done-check (literal target) |
|---|---|---|---|
| Build | brief, plan, critic, implement, review, fix, verify | yes, on the target environment | Behaviour observed on the target vs baseline. If the target is only reachable after his push, the done-check runs after the reserved step |
| Research / analysis | fan-out researchers, refuter | no | Every claim sourced, refute pass done, question answered, open questions listed |
| Triage / ops | brief, investigate, verify | yes, current failing state | Root cause reproduced with evidence, or the fix observed on prod data, or a handoff with an owner |
| Design / plan | planner, principle critic, advisor | no | Principle critic verdict passes. Open choices numbered, one rec each |
| Comms (his name) | drafter, cold reader, refuter, outward checker | no | All outward verdicts pass. He signs off. Sending stays reserved |
| Review | fresh reviewer, refuter | no | Each finding verified and labelled blocking or polish |
| Standing | trigger, run, report | per profile | Outcome recorded. Reports only when a person is needed. Pause and quiet hours respected |

**Contract fields (on C1, set by /goal)**
```
goal (his words) | type | tier (trivial / standard / risky)
done-check: literal target + evidence required + criteria fixed now
stop point: a position in the lifecycle, may sit after a reserved step
            (e.g. "after his push and the post-push verify on prod")
allowed actions
reserved actions: push, deploy, merge, secrets, product/UX, send in his name
delegated decision classes (from the catalog): delegated = lead decides
capability manifest: reachable | one-time grant | his hands only
budgets: review rounds, wall time
audience + voice + privacy (outward only) | outside context he holds (asked once)
escalation policy -> SLOT (PARKED)
```

---

### 3. Lifecycle (one skeleton, steps set by profile)

The skeleton is shared. The profile says which steps apply (for example, no baseline step for research or comms). The lead runs the steps; C2 holds the bounds.

```
 /goal (his words)        or   schedule/trigger on C1 fires (standing task)
   |
   v
[1 CONTRACT] agent drafts fields from goal + profile + C4 lookup
   |   C3: fields complete? done-check names the literal target? criteria fixed?
   |   stop point is a valid lifecycle position?
   v
[2 RULES + LOOKUP] load rules for the profile (fail-loud on missing: deferred)
   |   C4 resolves facts, logs the sources it searched
   v
[3 PREFLIGHT] list capability needs: reachable | grant | his hands (listed, not probed)
   |
   +--> ONE batched touch: agree contract + grants + his-hands steps
   |    --> C1 contract LOCKED (versioned)
   v
[4 WORKSPACE] isolated, owned by the task; branch and push state on C1
   v
[5 BASELINE] (if the profile has one) evidence verifier captures current state
   v
[6 PLAN] lead / planner --> principle critic verdict --> C3 checks verdict exists
   |   fail --> replan (budgeted)
   v
[7 EXECUTE] lead runs roles per profile: brief -> worker -> fresh reviewer -> fixer
   |   lead keeps to the contract (allowed? reserved? budget left?), steered
   |   delegated decision classes --> lead decides, logs decision on C1
   |   blocking findings loop, up to N rounds or T wall time
   |   polish findings --> batched for the finish summary
   |   events --> C2 condenses --> C1 state --> board (silent)
   v
[8 VERIFY] independent verifier: done-check on the LITERAL target (vs baseline)
   |   C3: verdict from a non-author role, source per claim, origin per number
   |   fail --> EXECUTE (same budget)
   |   target reachable only after a reserved step --> go to 9, verify again after
   |   target unreachable --> labelled PROXY + exact handoff step (not done)
   v
[9 RESERVED STEP?] push / deploy / merge / send --> PAUSE: ask via slot, run ends its turn
   |   he acts --> lead RESUMES from the record (contract re-armed)
   |   post-action verify on the live target (independent verifier)
   v
[10 STOP POINT] position set by the contract (may be before or after step 9).
   |   stop exactly here. ONE finish summary to the slot:
   |   result | evidence ledger | decisions made | polish skipped (what, why) | follow-ups
   v
 DONE   telemetry closed: touches by class, rounds, wall time, false-done event

 Any phase: blocker, or decision outside the delegated classes
            --> lead tries to resolve within budget (C4 lookup, alternative path, advisor)
            --> unresolved --> ESCALATION SLOT (policy PARKED)
 Any phase: lost session --> new worker rebuilds its brief from C1 (no re-brief)
```

Example: "/goal fix X, report when live on prod, only bring blockers". Stop point = after step 9's post-push verify. Step 8 may only reach PROXY (staging). The run pauses at 9, he pushes, the run resumes, verifies prod, then stops at 10 with one summary.

---

### 4. Parallel tasks: what he sees

- **Must absorb:** several concurrent tasks (share and max to be re-measured; old figures unsourced), tasks up to 13 days long. WIP cap: **he sets it.**
- **He routes nothing.** Coordination runs through C1 (dependency field, notify-on-done). No peer-to-peer by session name.
- **Several units in one request:** `/delegate` splits them into one task each. Independent units run in parallel. Dependent or overlapping units are chained: the later task waits (`queued`, no lead, no worktree) until its predecessor is done, then starts with a fresh context on a branch stacked on the predecessor's. "one lead" in his words keeps one task; "parallel" forces parallel.
- **Isolation:** one workspace per task. Shared resources are declared on C1, which shows conflicts before they happen.
- **He addresses tasks, not sessions.** Opening a task loads its record. Closing the view loses nothing.

**Board (one row per task, read from C1):**
```
TASK         TYPE      PHASE       NEXT              BLOCKED ON    EVIDENCE      STOP AT        WHERE      LAST CHANGE
auth-fix     build     verify      prod vs baseline  -             3/4 ok        live on prod   ws/auth    12:04
planner-poc  research  review      round 2/2         -             9/9 sourced   report         ws/poc     11:50
pr-watch     standing  paused      resume Mon        quiet hours   -             -              schedule   Fri
team-update  comms     stop point  your sign-off     YOU (1 ask)   refute ok     draft ready    draft      12:10
```

**Notification rule:** the board updates silently on state transitions. It never notifies. Only the escalation slot (asks and finish summaries) can notify him, and what it sends and when is PARKED.

---

### 5. Knowledge flow

```
 he states a fact --> C4 writes it --> C1.facts (single owner: value, source, date, scope)
                                          |
 a role needs a fact --> C4 queries, in order:
     1 this record  2 earlier records (C1)  3 repo docs  4 tool/skill inventory
     5 org connectors (teams, owners, people, projects)  6 only then: escalation slot
                                          |
 role instances get a BRIEF built from C1 (+ C4 query results), never from a transcript
                                          |
 output: decisions (final) | facts | evidence | follow-ups --> C1 --> next task
```

- **Facts have one owner: C1.** C4 is a query interface only and keeps no store.
- **Org and people facts come from connectors (decided).** An ask about them must show the empty connector lookup first (steered; a log of skipped lookups is deferred until evidence calls for it).
- **Decisions marked final** are never re-litigated. A handoff is a view of the record, not a hand-written prompt.
- **Missing context should fail loudly**: an unresolved import, an unloaded plugin or a missing required step. Today these fail silently (MY_WORK.md missing). Not realised yet: deferred until evidence calls for it (tool-mapping §9); one-time fix of the known import first.
- **/clear, compaction and restarts do no harm.** The brief is rebuilt from the record.

---

### 6. Escalation slot (PARKED)

**What is defined:** the slot exists on C1, it is the only path to him, and it has two interfaces.
- **Ask object:** what the lead sends when it cannot resolve something itself.
- **Answer object:** his reply, written to C1 as a final decision.

**What is PARKED (not designed here):** everything about what reaches him and when. That includes which decisions or events enter the slot, routing outputs, thresholds, batching windows, urgency, quiet hours for asks, and any default for decisions the contract does not cover.

**Draft ask format (PARKED with the policy; listed so the format check in C3 has something to check once unparked):**

| Field | Required |
|---|---|
| task link and phase | yes |
| decision class (from the catalog) | yes |
| brief: 1-2 lines a cold reader understands, no unexplained internal IDs | yes |
| one question, numbered options | yes |
| exactly one recommendation, safe to accept, with reason, cost, risk and reversibility | yes |
| what was looked up and tried first | yes |
| evidence links | yes |
| visual (table or diagram) when comparing states | when relevant |
| what it unblocks, and the default if unanswered | yes |

Answer: a choice plus free text. "per recs" accepts all.

---

### 7. Invariants

| # | Invariant | Held by |
|---|---|---|
| I1 | No run without a contract on C1 (steered: he sees Done when and Done means after launch and can stop the lead) | C2 |
| I2 | No action outside allowed actions. Reserved actions always pause the run for him | C2 |
| I3 | The run continues through reserved steps (pause and resume) and stops exactly at the stop point the contract sets. Pausing must release the run from its done-drive (realised as the /goal paused exit, tool-mapping §6) | C2 |
| I4 | Task state lives only in C1. Losing a session loses nothing, and resuming needs no re-brief | C1, C2 |
| I5 | Done = done-check passed on the literal target (vs baseline where the profile has one), by a role that did not do the work | C3 (verdict + author check), role permissions |
| I6 | A proxy check is labelled PROXY and never reported as done | C3, report schema |
| I7 | Every number, quote and target has a source or owner, or is marked unknown | C3 (source present); refuter role (source correct) |
| I8 | Reviewers and verifiers never edit | role permissions |
| I9 | Criteria are fixed before round 1. Round and time budgets are limits (steered first, per principle 3). Past them, the lead may only try to resolve or go to the escalation slot, never another round | C2 |
| I10 | Polish findings never interrupt him. They arrive in the finish summary as a skipped list (what, why), never as a fix/skip ask (research: lead applies own polish, see tool-mapping) | C2 |
| I11 | One owner and one workspace per task. Sharing is declared | C2 |
| I12 | Access gaps and his-hands steps are found before the run and batched into one touch (listed in the contract OK; probing deferred) | C2 preflight |
| I13 | Lookup before asking. Facts he states are saved to C1 | C4, C1 |
| I14 | A missing rule, plugin, import or required step fails before the run. Not realised: deferred with a trigger (tool-mapping §9) | C3 |
| I15 | Every ask goes through the escalation slot | C2, C5 |
| I16 | Only state transitions reach the board, silently. Only the escalation slot notifies him | C2, C5 |
| I17 | Standing work survives restarts and honours pause and quiet hours. Background work always ends with a finish summary | C2 |
| I18 | Every human touch is logged on its task with its class | C1 |
| I19 | A contract's delegated classes apply for that task and override any global default. A warn-only C3 check becomes blocking only on his explicit switch | C1, C3 |
| I20 | Each correction he makes is logged and becomes a candidate check, applied after his OK | C1, C3 |
| I21 | The lead never certifies done and acts only inside the contract's bounds and budgets | C2, role permissions |

"Held by" names the component or role that owns the invariant. Per principle 3 it is steered first; code enforces it only where a fence already exists or evidence shows steering fails.

---

### 8. Metrics

**One unit for the baseline:** human messages per task, each classified by category (correct, re-explain, re-validate, approve, unblock, remind, re-prompt, status-check, contract, reserved step). Recomputed from session logs and grouped into tasks (a task can span sessions and re-briefs).

**Why re-measure:** today's category numbers (correct 51, re-explain 16, ...) are counts of pattern rows in wf1.json, and sessions are duplicated across shards. They show where the problems are, not how often they happen. They cannot be compared with per-task targets. Earlier per-session and per-day figures (orchestrated median, solo median, messages per day, concurrency shares) are unsourced and are dropped until re-measured.

**Instrumentation comes first:** without per-task touch telemetry (I18), no target can be judged. **Every target is a proposal. He sets the number.**

**Measurement kind:** D = deterministic count from logs or the record. L = needs an LLM classifier (sample-checked by him).

| Metric | Kind | Baseline | Proposed target |
|---|---|---|---|
| Human touches per task, by class | L (class), D (count) | to measure | measured on 100% of tasks (enabler) |
| Human messages per task, by task type | D | to measure (re-computed from session logs) | single digits for orchestrated tasks: contract + grants + reserved steps. Reference: 32923947 went ticket to prod in 7 |
| Touches before the run vs during it | D | to measure | most of them in the one pre-run batch |
| **False-done events**: "done" recorded, then the same task reopened or re-verified | D (event on the record) | to measure | ~0 |
| Re-validate messages per task | L | to measure | ~0 |
| Claims without a source in delivered output | D (C3) | not measured (fabricated quote caught in 2cbbb722) | 0 |
| Correct messages per task, by cause (scope, principles, facts) | L | to measure | large drop |
| Re-explain messages per task | L | to measure | down (lookup + saved facts) |
| Remind messages per task | L | to measure | 0 (steered; fenced on evidence) |
| Approve / "per recs" messages per task | L / D (text match) | to measure | down (contract authority) |
| Re-prompt messages per task | L | to measure | down (contract authority) |
| Unblock messages mid-run per task | L | to measure | moved to preflight, ~0 mid-run |
| Status-check messages per task | L | to measure | 0 (board) |
| Review rounds over budget | D | observed: up to 6 vs cap 2 (cdea60ba) | 0 |
| Notifications reaching him per task | D | observed: ~50 raw events in one case (da19f54b) | only slot items (asks + finish summary) |
| Asks failing the format check that reach him | D | not measured | 0 |
| Task types with a lifecycle | D | 1 (ticket to PR) | 7 profiles |
| Tasks lost to restart or /clear | D | observed (8a813fa1, 64d837a3) | 0 |
| Silent rule failures | D | observed: MY_WORK.md missing; dod not loaded (32352371) | 0 (needs the deferred fail-loud check; until then counted from his corrections) |
| Harness sessions labelled as human | D | 28 | 0 (type on the record) |
| Concurrent tasks (share at 2+, 3+, max) | D | to measure | higher, with no more touches per task |

---

### 9. Problem -> capability traceability

| P | Removed by | Invariants |
|---|---|---|
| P1 Task contract | Contract fields on C1, agent-drafted (Done when, Done means) and shown to him after launch; he can stop the lead. "No contract, no run" in C2. Delegated decision classes from the catalog; lead decides them without asking | I1-I3, I19, I21 |
| P2 Durable record | C1 as source of truth. Briefs rebuilt from C1. Handoff = view of C1. C2 survives restarts | I4 |
| P3 Supervisor | C2 turns events into state. Board shows it silently. Finish summary at the stop point | I16, I17 |
| P4 Grounded done | Baseline step (per profile), independent evidence verifier on the literal target, evidence ledger, PROXY label, source per claim | I5-I8 |
| P5 Loop budget | Tier + round and time budgets + criteria fixed in the contract. Blocking-only loops. Polish batched | I9, I10 |
| P6 Oracle | C4 lookup order including org connectors, facts saved to C1; logged searches and loud failure on missing context deferred (tool-mapping §9) | I13, I14 |
| P7 Hands | Capability manifest + preflight. One batched touch before the run | I12 |
| P8 Router | One owner and workspace per task. Dependencies and notify-on-done on C1. Role catalog | I11 |
| P9 Other hats | One lifecycle skeleton + 7 task-type profiles. Lead adapts the pipeline and splits mixed-type work into child tasks | I5, I21 |
| P10 Standing work | Schedule and trigger fields on C1. C2 wakes tasks. Pause and quiet hours as fields | I17 |
| P11 Asks | One escalation slot, ask/answer interface. Format and routing PARKED | I15 |
| P12 Silent rules | C3 required steps per profile, loud failure, touch telemetry, correction-to-check loop | I14, I18, I20 |
| P13 Design principles | Principle critic role on every plan before he sees it; C3 checks its verdict exists. Planner briefed for minimality | I5, I19 |
| P14 Outward output | Audience, voice, privacy and outside context in the contract. Drafter, cold reader, refuter and outward checker roles. Sending reserved | I2, I7 |
| P15 Sprawl | Context only. C1 is the spine every tool will plug into (mapping is the next step) | - |

**Kept from today:** role separation (now budgeted), /goal grants with a stop point (now persisted in the task record and steered, including stop points after his push), numbered decisions with one rec (draft ask format, PARKED), handoffs marked final (now the C1 schema), cold-reader and refute audits (now roles whose verdicts C3 checks), sourced fan-out research (research profile), fire-and-forget on scoped tasks (trivial tier), peer roles running unattended (roles through C1), the ask-only-when-needed monitor (standing profile), the model Principal plus advisor at gates (advisor role, used by the lead before the slot), determinism first, live-target verify after his push, parking ideas as follow-ups. His reserved steps stay his.

**Trade-offs accepted**
- One extra touch up front (contract + preflight batch) in exchange for fewer touches mid-run.
- An independent verifier costs compute on every behaviour change. The trivial tier keeps it cheap, but never skips it.
- Tasks with an unreachable target close as PROXY, not done. Fewer "done" claims, but true ones.
- A lead role per task adds one LLM instance, in exchange for nobody needing to drive the run.

**Open for the next step:** map C1-C5 and the roles to existing tools or new builds. Escalation policy (PARKED). Decision class catalog contents. Metric targets and WIP cap (his call). Re-measure the baseline.

---

## Judge notes

**Scores (1-5)**

| Criterion | Delegate-and-walk-away | Proof-of-done | Minimal-system |
|---|---|---|---|
| (a) Covers P1-P15 | 5 | 5 | 5 |
| (b) Minimal human attention | 4 | 4 | **5** |
| (c) Trustworthy done | 4 | **5** (baseline, independent verifier, PROXY label, false-done metric) | 3 (literal target, but no baseline step or independence rule) |
| (d) Simplicity, fewest components | 3 (9 components + roles) | 2 (18 components) | **5** (5 components, roles and profiles as data) |
| (e) Tool-agnostic | 5 | 5 | 5 |
| **Total** | 21 | 21 | **23** |

**Winner: minimal-system.** It has the same coverage with the fewest parts. Its weak spot was done-trust, so most grafts went there. (Its original "trust ladder, propose-only first" was replaced after review: authority now comes from the per-task contract, per his autonomy-after-agreed-plan rule.)

**Grafted from proof-of-done**
- Evidence verifier role, the baseline step before work, independence rule (I5), reviewers and verifiers never edit (I8).
- PROXY label and the handoff step for an unreachable target (I6).
- Evidence ledger schema on C1.
- Wall-time budget next to the round budget. Criteria fixed before round 1.
- Ask fields: "what was looked up first", reversibility, default if unanswered (now a PARKED draft).
- Metrics: false-done, claims without a source, touches before vs during the run, silent rule failures. "Instrumentation first".
- Reliability trade-offs section.

**Grafted from delegate-and-walk-away**
- Per-type pipeline and done-check table. Role catalog including the principle critic and advisor.
- Scoped facts (task, repo, org, personal). Skipping a connector lookup is logged as a contract violation (now steered; the log is deferred, tool-mapping §9).
- Board example rows. Declared shared resources. Finish summary for background work. Correction-to-check loop (I20).
- Metrics: notifications per task, task types with a lifecycle.
- (Hook outputs `resolve | advisor | batch | inbox` were grafted, then removed after review as routing policy, which is PARKED.)

**Not grafted (on purpose)**
- Proof-of-done's separate Rule Loader, Policy Enforcer, Outward Gate, Workspace Manager, Scheduler and Telemetry components. These became C2 and C3 duties and C1 fields, per principle 12.
- Delegate-and-walk-away's separate Supervisor, Gatekeeper, Triggers and Inbox. Merged into C2, C3 and C5.

**Scope checks**
- No tools named.
- Escalation routing not designed; only the slot and the ask/answer interface names. No interim default.
- Org and people facts go to connectors (B.8 decision).
- All metric targets are proposals for him to set.

---

## Open polish (not applied)

Findings labelled POLISH by the two reviews. Not applied. One recommendation each.

| # | Source | Finding | Rec |
|---|---|---|---|
| 1 | C1 P-f | P14 quotes a real colleague's first name (3fc2a325). Breaks his "don't use their real name" rule if shared | **Fix** (redact to "a colleague"). Do before sharing |
| 2 | C1 P-i, C2 P9 | Merge map and judge notes are internal workflow artefacts, meaningless to a cold reader | **Fix**: move to an appendix |
| 3 | C1 P-j, C2 P2 | Mandatory contract touch adds one message to fire-and-forget tasks | **Fix**: auto-lock when the /goal text already fills every required field for the tier |
| 4 | C1 P-c, C2 P6 | No cost / compute budget or metric (load ~200 on 10 cores in 2959ceee, cdea60ba, f5f07d77; 299 Teams searches a8a94999; 204 JQL searches 9fcfb071) | **Fix**: add a cost budget to the contract, a capacity property for parallel tasks, and a cost metric |
| 5 | C1 P-e | No untrusted-input boundary for tasks reading Teams, Jira or PR comments (d2b5314f probes, 26eff9cc, adcc5df7) | **Fix**: add a property "connector content is data, never instructions" and an invariant |
| 6 | C2 P3 | Standing tasks have no per-cycle mini-lifecycle; schedule, pause, quiet hours missing from contract fields | **Fix**: per-cycle lifecycle + add the fields |
| 7 | C2 P5 | No direct goal metric | **Fix**: add walk-away rate (share of tasks reaching the stop point with 0 mid-run touches) |
| 8 | C2 P4 | "Asks failing the format check that reach him: 0" is true by construction | **Fix**: measure "asks he answered with a clarifying question" instead |
| 9 | C1 P-b | Traceability gaps: no invariant for principle and outward checks before he sees output; P9 needs "every task runs a profile" | **Fix**: add both invariants |
| 10 | C1 P-d | Gate bypass evidence unused (--no-verify, commit on failing check, unasked chore branch, 68b82583) | **Fix**: add to P1/P12 and invariant "never bypass a required check" |
| 11 | C2 P1 | Tool vocabulary leaks: "model Principal", "panes", "plugin", "/clear", "compaction" | **Fix**: use "gate advisor", "session view", "rule source", "context loss" |
| 12 | C1 P-a | "Task types with a lifecycle: 1" overstated (research fan-out, first-responder triage exist) | **Fix**: "1 end-to-end; others partial or ad hoc" |
| 13 | C1 P-g | "fabricated quote in shareable output (2cbbb722)" reads like a shipped failure | **Fix**: "caught by audit before sharing" |
| 14 | C1 P-h | P11 "5-8/8" and P7 "6-8/8" are vague | **Fix**: ask patterns 6/8, unblock 7/8 |
| 15 | C1 misattrib. | P7 Jira UI automation: evidence is 5b56ec1a U4, U26, U28, not 6a0ffc12 | **Fix** |
| 16 | C1 misattrib. | herdr session loss: 8a813fa1 is the fix; the loss is in 10d50f05, 32352371, d19034a6, 951b442b | **Fix** |
| 17 | C1 misattrib. | "re-armed 25+ times" spans 2959ceee and cdea60ba, not 2959ceee alone | **Fix** |
| 18 | C1 misattrib. | "6a0ffc12 peer sessions ran unattended": root session had 138 messages over 5 days | **Fix**: say so |
| 19 | C1 check | P13 spread is 6/8, doc says 7/8 | **Fix** |
| 20 | C2 P8 | Exploratory tasks change scope mid-run; only path is the slot | **Skip** for now: versioned contract covers it; revisit when the policy is unparked |
