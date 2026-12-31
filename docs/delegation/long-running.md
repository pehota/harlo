# Long-running delegated tasks: context freshness, stalls, exit conditions

Design doc. **Decided 2026-12-03/04, final; D14 (handoff only when the context is full) added 2026-12-05; D12 rewritten 2026-12-06 (the watcher keeps only what no event sends, every other check runs from a hook at its event).** Scope: Claude Code + hc only. The lead runs in its own hc terminal on the laptop (sleep disabled, no remote box). Steer first (lead.md), fence only where evidence exists (the watcher, from a8a94999).

---

## 1. TL;DR

1. **Fresh context = Ralph loop by self-handoff when the context is full.** At each phase boundary the lead updates task.md, and a hook measures its context (`context-used.sh`). Below the threshold (150k tokens) it carries on into the next phase; at or above it the hook tells it to hand off, and it launches a fresh copy of itself in a new hc terminal and ends its turn; the successor's SessionStart hook closes the old terminal. task.md is the only memory. No wrapper script; every lead stays interactive and steerable in hc.
2. **Auto-compact ON for leads only** (launch-line `--settings` with `lead-settings.json`), as a safety net for one huge phase. His own sessions keep it off. The same file sets `outputStyle: default` (see D2).
3. **Status at every step.** The lead rewrites `Status:` after each subagent result, meeting turn and handoff, so the board shows what it is doing now.
4. **One small bash watcher** (`delegation-watch`) catches only the cases that send no event: a dead lead (terminal gone on 2 checks in a row), a hung lead (working, but no task file changed for 30 min) and a stalled lead (idle or done, no task file changed for 30 min). It pings him once per episode. It also wakes an idle lead whose helper is silent or running long (3.6, Helper check). It is the parent of every lead (`--parent delegation-watch`), so hc's per-handoff exit notes land in its terminal, not his session. It never kills a terminal.
5. **Every other check runs from a hook at its event** (D12, 3.6): cap and no progress at the handoff launch, leftover leads at the successor's start, a permission prompt, done leads at his done prompt and at his session end. A stopped lead is kept going by /goal; one that stays idle with no file change is pinged as stalled.
6. **Exit conditions:** 8 handoffs per task, or 2 handoffs in a row with no progress, then a need-you ping "continue / stop?". A hook blocks the handoff launch if the lead misses one.
7. **Dropped:** `--resume`, time budget. **Not built:** anything for usage limits (0 hits in 571 transcripts).

```
 plan ──► research ──► meeting ──► report ──► verify ──► done ping
  │  ▲      │  ▲         │  ▲        │  ▲       │
  └──┘      └──┘         └──┘        └──┘       └─ an arrow = new lead, fresh context,
 lead 0   lead 1       lead 2      lead 3    lead 4      when the hook says its context is full;
                                                         else the same lead goes on (task.md carries everything)

 delegation-watch (every 5 min) ──► dead (2 checks)? ping with Restart line │ hung (working, no file change 30 min)? ping │ stalled (idle, no file change 30 min)? ping
                             └─► lead idle, helper silent 10 min or running 15 min? message to the lead
 hooks at their event ──► handoff launch: cap / no progress block │ lead start: kill leftovers │
                          permission prompt: blocked ping │ his done prompt / session end: close done leads
 delegation-watch = parent of every lead: hc exit/blocked/error notes ──► watcher terminal (ignored)
 his session receives only: done / need-you / blocked / dead / no-progress pings (ping.sh -> hc send to the Ping target in the Ping-session)
```

---

## 2. Problem space (evidence)

```
long run ──► context grows ──► (A1) window full ──► stops / goal cleared ──► silent idle
                         └──► (A2) rot: focus drifts, old detail dominates
          ──► (A3) restart / crash / /clear ──► state only in transcript ──► lost
          ──► (A4) goal paused, nothing errors or exits ──► silent idle
          ──► (B)  usage limit ──► requests blocked until reset ──► auto-continue (native)
```

### (A) Context freshness

| Failure mode | Evidence (source) | Frequency | What breaks for him |
|---|---|---|---|
| A1 Window full, work dies silently | a8a94999: in-session cron watching Teams; context peaked at 976,086 tokens; 63 consecutive "Prompt is too long" from 02:42 to 08:32 UTC, about 6h dead, no alert (`~/.claude/projects/...core-services/a8a94999-*.jsonl`) | 1 observed | Standing work stops and nobody knows |
| A1 Near-window manual compaction | 4 compactions, all manual, in 9ec82156 (516k→32k), 951b442b (534k→28k, 628k→33k) and 6a0ffc12 (506k→24k) (compact_boundary metadata) | 3 sessions | He has to notice and run /compact himself. He protects state by hand: "write down the follow ups in a file. I am going to compress the context" (6a0ffc12 U86) |
| A1 root cause | `autoCompactEnabled: false` in `~/.claude/settings.json:323` and `~/.claude.json:7` (deliberate for his own sessions). With it off, the session stops at the window with "Context limit reached · /compact or /clear" (docs: errors.md). /goal is cleared by "a context overflow that auto-compaction couldn't clear" (docs: goal.md) | Global | Applied to every lead before this design |
| A2 Context rot (not size) | "pick this design topic up in a new session. You're too focused on the latest delivery run" (da19f54b U100, 101 msgs over 5 days); "the main context fills up too quickly" (728fc7e0 U2) | 2 explicit | Quality drops before size does. Compaction does not fix this; a fresh context does |
| A3 State lives in the transcript | 14 handoff requests in 13 sessions; 9 sessions opened with a pasted handoff; chains 2959ceee→cdea60ba and 9ec82156→49bb1377→5b56ec1a | Main survival mechanism | He is the continuity layer |
| A3 Re-briefing after loss | Agents: "I cleared the context of the implementor session. You need to remind it how to work" (64d837a3 U29), "I had to restart the test session. Instruct it again" (ac5a61a4 U87). Himself: 17 "where are we / remind me" messages in 11 sessions | Frequent | His time and attention |
| A3 Sleep or network kills work in flight | 9 "computer went to sleep mid-response" errors; 951b442b watcher hit ENOTFOUND 11 times overnight; 12 bare "resume" messages in 11 sessions, at least 3 directly after a sleep error | Common in his sessions | Mostly fixed for leads (sleep disabled); network loss remains and ends in A4 |
| A4 Silent stall, goal still set | goal.md documents states where the goal stays set, nothing errors or exits, and the lead sits idle: (a) pause after 3 automatic retries (the overnight network loss above); (b) "Goal paused" on an API rate limit or a hook that ended the turn; (c) "no tool use for several turns in a row": the loop returns control with the goal still set. Idle check-ins for background subagents are capped at 3 per goal between prompts, then pause | Not yet observed in a lead | Same outcome as a8a94999: idle, nobody knows. Only an outside observer catches it, because the lead takes no turn. The watcher catches a dead lead, a hung (working) lead and a stalled (idle, no file change) lead (3.6) |
| No restore on hooks | SessionStart runs herdr-agent-state.sh, the claude-weekly headline.sh and the Orca hook; PostCompact runs only the Orca hook. Nothing re-injects a brief (`settings.json:76-95, 197-207`) | n/a | After /clear or compaction, nothing brings task state back |

**Long sessions are the norm:** 33 of 205 sessions lasted 24h or more and 6 lasted 7 days or more. Wall-clock span is not active time: 2cbbb722 had 5 messages over 13.6 days. Delegated lead runs so far: 1-10 min, peak 60k-203k tokens.

### (B) Session and usage limits

| Failure mode | Evidence | Frequency | What breaks |
|---|---|---|---|
| 5h or weekly usage limit hit mid-run | **None.** 0 usage-limit, 429 or overloaded errors in 571 main transcripts. A grep for "You've hit your limit" or "usage limit reached" matched nothing | 0 | Not a pain point |
| Limit is account-wide | Docs: session and weekly limits are shared across models and with subagents | n/a | If a lead hits a limit, his own session hits it too, so he sees the banner himself |
| 5h limit | Docs: an interactive session auto-continues at reset (max 3 continuations); /goal pauses, not clears | n/a | Covered natively |
| Weekly limit (reset more than 24h away) | Docs: auto-continue does not start; the usage-limit options menu opens | 0 | Lead sits blocked. Nothing catches it today: the watcher pings only dead, hung, stalled or never-started leads (3.6). He sees it on the board |

### Unknowns still open

| # | Unknown | Settled by |
|---|---|---|
| U1 | Does Claude Code report OSC 7501 `error`/`blocked` on "Prompt is too long", a usage limit or a paused goal? If yes, hc's note lands in the watcher terminal (the lead's parent) and is ignored; the watcher does not act on `blocked`/`error` (3.6); a permission prompt is pinged by the lead's Notification hook | V1 |
| U2 | Does /goal survive a *successful* auto-compaction? Docs: cleared only when auto-compaction could not clear the overflow, so probably yes | V3 |
| U5 | Does the hc pty count as interactive for usage-limit auto-continue? Inferred yes (no `--bg`/`-p` on claude) | Passive, first real limit |
| U6 | Do subagents auto-compact when the user setting is off? | Passive |
| U7 | Does `--settings '{"autoCompactEnabled":true}'` beat the user setting and the `~/.claude.json:7` copy? Docs precedence says CLI beats user; untested | **V0, gates decision 2** |
| U10 | How a lead behaves past 1h: no delegated run has lasted more than 10 min | First long real run |
| U11 | Moot (D12): the lead no longer kills itself; the successor's SessionStart hook closes leftover leads with `hc kill <name>` | n/a |
| U12 | What `.status.state` hc shows for a lead whose /goal paused (A4): `idle`, `done`, or null | V1 |

U9 (1M window) is settled: model-config.md, Opus 4.7+ runs 1M by default. U8 (can a lead see its own context size) is settled: yes, from its own transcript (D14).

---

## 3. Decided design

### 3.1 Decisions (final)

| # | Decision | Why |
|---|---|---|
| D1 | Context freshness = **Ralph loop by self-handoff at phase boundaries** (plan → research → meeting → report → verify), only when the context is full (D14) | Only a fresh context fixes rot (A2). Phase boundaries are where task.md is complete anyway |
| D2 | **Auto-compact ON for leads only**, via the launch line `--settings "<task dir>/harness/lead-settings.json"` (the pinned harness, 3.2); the file holds `autoCompactEnabled: true`, `outputStyle: default` and the lead hooks (3.6), incl. the Agent role-model deny (3.6, "Checks at their event"). `--settings` takes "Path to a settings JSON file or an inline JSON string" ([CLI](https://code.claude.com/docs/en/cli-reference.md)). His sessions keep global off (deliberate). `outputStyle: default` because his global Explanatory style made leads write `★ Insight` blocks (66 across leads in the 34-delegation cost analysis, 2026-12-07/08); nobody reads a lead's output live, so the blocks are pure cost | Safety net for one huge phase; stops the a8a94999 death. One file keeps the lead's settings and hooks together, the same on every launch line |
| D3 | **`--resume` dropped.** task.md keeps a ready restart line instead | Resuming a full or dead context buys nothing; task.md is the record |
| D4 | **Time budget dropped** | An arbitrary block, not visibility or control |
| D5 | Lead **re-reads task.md after any compaction** before continuing | Compaction summary may drop task state |
| D6 | Lead updates **`Status:` at every step** (each subagent result, meeting turn, handoff). Time from `date` | Board shows what it does now, not only the phase |
| D7 | **Liveness watcher**: one bash script in its own hc terminal `delegation-watch`; it catches only dead, hung, stalled and never-started leads, and wakes an idle lead for a stuck helper (D12) | Evidence a8a94999 (6h silent). A dead, hung or stalled lead sends no event, so only an outside observer catches it |
| D8 | **Exit conditions**: cap 8 handoffs, no-progress = 2 handoffs in a row; then need-you "continue / stop?". Lead.md steers; `handoff-gate.sh`, a PreToolUse hook, fences at the handoff launch (3.5) | Ralph loops need a stop; no runaway. Prose alone can be skipped by the model |
| D9 | **Usage limits: build nothing** | 0 hits in 571 transcripts; native auto-continue at the 5h reset |
| D10 | **Deferred with triggers**: StopFailure ping hook, SessionStart re-inject hook | No evidence yet |
| D11 | **Every lead is launched with `--parent delegation-watch`** (first lead, each successor, any restart); `--outlive-parent` stays on every lead. His session is never a lead's parent. The watcher is parent only: it does not close lead terminals (D12) | hc types blocked/error/exit notes into the parent. With his session as parent, each planned handoff exit (up to 8 per task) would land in his conversation, mid-turn. With the watcher as parent they go to the watcher terminal and are ignored. The watcher detects dead, hung, stalled and never-started leads by polling `hc get` and pings him once (a dead ping carries the Restart line). His session receives only done / need-you / blocked / dead / no-progress / stalled / not-started pings (sent by the lead, a lead hook or the watcher via `hc send` to the `Ping:` terminal) |
| D12 | **Each check runs from a hook at its event; the watcher keeps only what no event sends: liveness and the helper check** (3.6). Cap and no progress: `handoff-gate.sh` (PreToolUse on the lead's Bash) blocks the successor launch. Handoff leftovers: the successor's SessionStart hook (`lead-hooks.sh start`) kills every other live terminal labelled `task=<id> role=lead`, only when task.md's `Lead:` equals its own `$HARLO_LEAD`. Permission prompt: the lead's Notification hook (`lead-hooks.sh blocked`) pings him. Done leads: the `/delegate` skill's UserPromptSubmit hook (`close-done-leads.sh`, in its frontmatter) sweeps on every prompt in a session that ran /delegate and kills the live leads of every done task (so the done ping and "stop"-ed tasks are both covered); no SessionEnd. Leads of unfinished or paused tasks are never killed: they outlive his session. A stopped lead gets no Stop hook: /goal keeps it going, and the watcher pings it as stalled only when it stays idle with no file change. The watcher pings him for dead, hung, stalled and never-started leads only; a stuck helper goes to the lead, not to him; its own checks never kill. It also runs the same `close-done-leads.sh --sweep` once per cycle, for tasks whose headless `/delegate` never fires the hook. The lead never kills itself: after the handoff (or the done ping) it ends its turn | In 11 real tasks the 5-min watcher sent 0 pings, and its 2 nudges were in watcher test runs: it polled for things that already send an event, and cap and no progress were prose the model could skip. Only a dead, hung or stalled lead sends no event. The `Lead:` guard is the earlier close rule's safety: never kill the last lead that might carry the task (Lead: is written before the successor launches). `done` only, so a "stop"-ed task (Status done, no done ping) is closed by the next prompt's sweep. SessionEnd and his `settings.json` are not used: SessionEnd does not fire from skill frontmatter (probe, claude 2.1.337) and `${CLAUDE_SKILL_DIR}` is not expanded in hook commands. The label filter limits kills to harness-launched leads |
| D13 | **Lead identity = `HARLO_LEAD`**, set on the launch command only (`env HARLO_LEAD=<name> claude ...`, never exported). The lead compares it with `Lead:` and uses it wherever it means "me" | `$HC_TERMINAL_ID` is an hc address (e.g. `t39`), not the name in `Lead:`, so the identity check never matched cleanly. Several leads run in parallel, so identity must be per process, not per shell. hc accepts a name wherever it takes an address |
| D14 | **Handoff only when the context is full.** When the lead's phase changed, its hook `lead-hooks.sh status` measures the context with `context-used.sh`: below `CONTEXT_HANDOFF_TOKENS` (default 150000) it says nothing and the same lead carries on into the next phase, with no Handoffs row and no Iteration change; at or above it the hook tells the lead to hand off. A failed measurement is silent. Auto-compact (D2) stays the net inside a phase | A handoff at every boundary cost a new lead per phase even for small tasks (runs peaked at 60k-203k tokens). The lead's own transcript shows its context size (U8). A hook and not a rule in lead.md: 58 of 84 lead sessions never ran the script by themselves, and one reached 336,288 tokens over seven phase changes. Subagent work does not fill the lead's context, only their reports do |
| D15 | **Leads and the watcher run in the hc session `leads`** (`skills/delegate/hc-session.sh`), not in his. Every lead launch, the watcher launch and each hc call about a lead use that session; every ping to him goes through `ping.sh <task-id> <text>`, which reads `Ping:` and `Ping-session:` from task.md. Legacy tasks (no `Ping-session:`) stay in `default` | Keeps his `hc` picker free of leads; terminal ids are unique only per session, so a bare `hc send` from the leads session could hit the wrong terminal. Detail: tool-mapping.md §6 Leads session |
| D16 | **A lead's scratch `claude -p` probe runs on `--model haiku`**, unless the probe tests lead behaviour (`agents/lead.md`, scratch rules) | The 34-delegation cost analysis (2026-12-07/08) found leads' scratch probes running on the lead's own expensive model. A probe that only checks tool or CLI behaviour needs no Opus |

### 3.2 Names and the launch line

**Rule: the lead terminal is `t-<id>` for the first lead, `t-<id>-<n>` after handoff n** (n = 1..8, the new `Iteration` value).

Why a suffix, not reuse: `hc run --name` must be unique among *live* terminals, and the old lead launches its successor *before* it exits. `t-<id>` is still taken at that moment. Reuse would need the old lead to exit first, and then nobody is left to launch the successor.

Length: hc names are max 32 chars. `t-` (2) + `r-MMDD-` (7) + slug + collision `-N` (2) + handoff `-N` (2). **Slug max drops from 21 to 19.**

**One goal text for every lead.** goal.txt is a fixed text, the same for every task and iteration: it tells the lead to start or continue from task.md and to meet the task's Done when and every Done means row. The first launch, every handoff and every restart use the same file. The /goal evaluator reads only the conversation, never task.md, so every lead quotes Done when and the Done means rows into its conversation right after reading task.md (and again after a compaction re-read); the evaluator judges against those quotes.

**Launch line** (research; first lead, handoff and restart differ only in the name, which appears in `--name` and in `HARLO_LEAD=`; every line also sets `HARLO_DELEGATE=<task dir>/harness`, the pinned harness below; the Restart line and so every handoff line also pass the threshold on, below, the first launch leaves it out; every launch line, research or build, its Restart line and every handoff line also carry the git push fence in `env`: `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=<task dir>/harness/git-hooks`, [build-tasks.md §11 q1](build-tasks.md). A build line differs in `type=build`, `--cwd ~/.harlo/delegations/<id>/worktree` and `--add-dir=$HOME/.harlo/delegations/<id>` after the `--settings` argument, [build-tasks.md §7](build-tasks.md)):

```
HC_SESSION="$(bash ~/.harlo/delegations/<id>/harness/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch \
  --name <t-<id> | t-<id>-<n>> \
  --label task=<id> --label role=lead --label type=research \
  --cwd ~/.harlo/delegations/<id> \
  env HARLO_DELEGATE=~/.harlo/delegations/<id>/harness HARLO_LEAD=<t-<id> | t-<id>-<n>> \
  claude --agent lead --permission-mode auto --settings ~/.harlo/delegations/<id>/harness/lead-settings.json \
  "$(cat ~/.harlo/delegations/<id>/goal.txt)"
```

| Flag | Why |
|---|---|
| `--parent delegation-watch` | Without it a successor's parent is the old lead, which exits. hc types blocked/error/exit notes into the parent: parent = his session would put every planned handoff exit (up to 8 per task) into his conversation mid-turn. Parent = watcher: notes go to the watcher terminal and are ignored. Same value for first lead, successor and restart. The watcher must be live before the launch (3.6) |
| `--outlive-parent` | Children end with their parent unless this is set. Keep it on every lead: it survives his session ending **and a watcher crash** |
| `--label task=<id>` | Every lead of a task carries it; `hc ls --label task=<id>` lists the chain |
| `--permission-mode auto` | Nobody watches a lead, so its mode must not depend on `permissions.defaultMode` in the machine's `~/.claude/settings.json`: where that is not `auto`, a lead stops at its first permission prompt. The flag overrides the setting for this one session, so the user's own sessions keep their mode. Deny rules, hooks and the push fence still apply. The intake's command line carries it too ([intake-queue.md](intake-queue.md)). One home: `HARLO_PERMISSION_MODE` in `hc-session.sh`; the Restart lines of `task-template.md` have it as text and `test-task-template.sh` compares them. A launch line without the flag, from a task made before it, runs in the machine's default mode |
| `--settings <task dir>/harness/lead-settings.json` | D2. Leads only. The pinned `lead-settings.json`: auto-compact on, `outputStyle: default`, the lead hooks (handoff gate, status guard, leftover kill at start, blocked ping; 3.6) and the personal setup switched off (3.2) |
| `CONTEXT_HANDOFF_TOKENS="${CONTEXT_HANDOFF_TOKENS:-150000}"` | Restart line only (so every successor's launch, since the Restart line is its one source), in the same `env`. hc run does not pass the caller's env, so this carries a lowered threshold (D14, scratch tests) from lead to successor; unset, it stays 150000. The first launch leaves it out (default) |
| `--cwd` | Research: the task folder. Build: the repo's worktree in the task folder, so Claude Code loads the repo's settings, hooks, skills, agents, CLAUDE.md and `.mcp.json` for the lead and its subagents |
| `--add-dir=$HOME/.harlo/delegations/<id>` | Build only: access to task.md and scratch files outside the cwd. Keep the `=` form: after `--add-dir <dir>` the prompt is swallowed as a second dir |
| `env HARLO_DELEGATE=<task dir>/harness` | The pinned harness (below). The lead's hook commands (`${HARLO_DELEGATE:-$HOME/.claude/skills/delegate}/handoff-gate.sh` and the others in `lead-settings.json`) and `agents/lead.md` call the scripts through it |
| `env HARLO_LEAD=<name>` | D13. The lead's own name, for its process only (not exported), so parallel leads never mix |

**The pinned harness.** The harness scripts a lead runs are fixed when the task first launches, so a commit to harlo main during a run never changes what that run executes.

- **What is pinned.** `pin.sh <task dir>` (run by `/delegate` before the first lead launch; a failure stops the launch) copies `skills/delegate` at the HEAD commit of the live harlo checkout into `<task dir>/harness` and writes the full sha to `<task dir>/harness/COMMIT`. The checkout is found from the script's own location and only the commit is read, so uncommitted edits in it are not pinned. It prints the path and exits 1 on a missing task dir or a script outside a git checkout.
- **Reuse.** An existing `<task dir>/harness` is kept: every successor and every restart (their launch lines carry the same `HARLO_DELEGATE`, `--settings` and fence path) runs the commit the task started on. A new task pins the then-current commit. A chained task is started by the watcher and pins when it starts, not at intake.
- **What runs from it.** The lead's `--settings` file and so its hooks (`handoff-gate.sh`, `lead-hooks.sh`), the push fence (`harness/git-hooks`), and every script `agents/lead.md` calls as `"$HARLO_DELEGATE/<script>"` (`run-checks.sh`, `ping.sh`, `report-coverage.sh`, `launch-checks.sh`, `hc-session.sh`). `HARLO_DELEGATE` empty (a lead launched by hand): the lead uses `~/.claude/skills/delegate`, the live checkout.
- **The personal setup switched off.** `pin.sh` (through `personal-setup.sh`, shared with the headless intake, [intake-queue.md](intake-queue.md)) also renders the user's personal Claude Code setup off into the pinned `lead-settings.json`, read from the user's settings and `$HOME/.claude` at pin time, so the lead and its roles start with project context only (cost: [run-cost.md](run-cost.md) Q3).
  - `enabledPlugins`: `false` for every plugin of the user's settings except the keep-list (`dev-toolkit`: its hook guards prod-db), for every synced plugin under its id (`<name>@synced`) and for the built-in plugin that brings the skill `plugin-authoring` (`cc-plugin-plugin-authoring@builtin`), which `disableBundledSkills` leaves on. `skillOverrides` does not reach the skills of a marketplace plugin, so all of dev-toolkit's skills stay listed, not only `prod-db`.
  - `disableBundledSkills: true`: Claude Code's own skills (dataviz, code-review, claude-api and so on). Built-in commands such as `/goal`, which launches the lead, still work, and so do a repo's own skills.
  - `deniedMcpServers`: `sequential-thinking`; it is matched by name and its process is never started. `chrome-devtools`, `db-mcp` and a repo's own `.mcp.json` servers stay (a repo's server named `sequential-thinking` would be off too).
  - `skillOverrides`: `"off"` for every user skill dir, every synced claude.ai skill (key `anthropic-skills:<name>`, so a repo's own skill of that name stays visible), every synced plugin (bare name) and every user command (`<name>`, `<ns>:<name>`), except the keep-list (`ticket`, `delegate`). The synced names come from each account's `manifest.json` (`.skills[].name`, `.plugins[].name`) under `~/.claude/skills/synced` and `~/.claude/plugins/synced`, never from a folder listing: those folders also hold staging and bucket entries.
  - `claudeMdExcludes`: `~/.claude/CLAUDE.md` and every file it imports (exact paths, found by walking the `@import` lines).
  - Static in the file: `autoMemoryEnabled: false`, `disableClaudeAiConnectors: true`, `permissions.deny` of `mcp__claude-artifacts`.
  - Roles (implementor, reviewer, verifier, researcher, refuter) disallow `Skill`; the lead keeps it for the `ticket` skill.
  - The user's own settings still load for harlo processes (deny rules, hooks, the `autoMode` classifier rules), except the default permission mode: the launch line sets `auto`. Harlo never uses `--setting-sources`, `--bare`, `--safe-mode`, `CLAUDE_CONFIG_DIR` or `disableAllHooks`, and nothing is written to `$HOME/.claude`, so the user's own sessions do not change. For the same reason there is no `syncClaudeAiSkills: false`: it empties the user's shared synced-plugins folder.
  - Accepted: a skill synced after the pin shows in that task's lead listing (context only; the next pin renders it off). Delegated agents no longer save to the user's second brain, and the personal simplicity plugin's hint is replaced by the YAGNI House rule.
- **Not pinned.** The agent definitions in `~/.claude/agents` and skills such as `ticket` and `delegate`: Claude Code loads them at session start from the live checkout, so a successor, which is a new session, loads the then-current text. Uncommitted edits in the checkout, for the reason above.
- **Live on purpose.** The watcher (`delegation-watch.sh`, one for all tasks), the board, `land.sh` (the user runs it from the live checkout), `close-done-leads.sh` and the intake's `/delegate` run: none belongs to one task's run, and each must follow the current harness.

His terminal is not the parent of any lead. The ping target (`Ping:` in task.md, `$HC_TERMINAL_ID` of the session that ran /delegate) is only the `hc send` destination for done / need-you / blocked / dead / no-progress pings.

### 3.3 A long task across iterations

```
 /delegate
   │ writes goal.txt, task.md (Iteration: 0/8, Lead: t-<id>)
   │ starts delegation-watch if not live, waits until live (BEFORE the lead)
   │ launches lead with --parent delegation-watch
   ▼
 ┌─ lead t-<id> ─────────────────────────┐
 │ read task.md                          │
 │ work phase "plan"; Status: every step │
 │ phase done ─► hook measures context   │
 │   below threshold ─► next phase, same │
 │   lead; full ─► self-handoff          │
 └───────────────────────────────────────┘
   ▼
 ┌─ lead t-<id>-1 (fresh context) ───────┐
 │ read task.md ─► phase "research" ...  │   compaction inside a phase?
 │ phase done, full ─► self-handoff      │   ─► auto-compact ─► re-read task.md ─► go on
 └───────────────────────────────────────┘
   ▼   ... a new lead only when the hook says the context is full ...
 ┌─ lead t-<id>-4 ───────────────────────┐
 │ verify ─► refuter PASS ─► Status: done│
 │ done ping ─► idle; closed by his hook │
 └───────────────────────────────────────┘
```

**Handoff trigger** (`lead-hooks.sh status`, which runs `skills/delegate/context-used.sh <transcript>`). The hook runs after every Bash, Edit and Write of the lead and measures only when the phase in task.md is one it has not measured yet, so once per phase; the mark is the `context measured` line of `timeline.log` (3.8), so a phase change that the watcher or a helper's call logged first still counts. It measures nothing in the phases `paused`, `done`, `pr`, `landing` and `landed`, nor when `Lead:` names another lead; a helper's call leaves it to the lead's next call. At or above the threshold the lead gets the number, the threshold and the instruction to hand off before new work, after the result of a background run or helper that still works (exit 2, stderr), again at each later phase while it is still above. A failed measurement is silent and is not tried again in that phase.

By hand the script also takes the lead's cwd. Claude Code writes each session's transcript to `~/.claude/projects/<slug>/<session id>.jsonl`, slug = the session's cwd with every `/` and `.` (any non-alphanumeric char) replaced by `-`. A research lead's cwd is its task dir, a build lead's is the worktree `<task dir>/worktree` (pass that path: with the task dir a build lead gets exit 2), and each lead is a new session, so the newest top-level `*.jsonl` there is the current lead; subagents write into per-session subdirs. Context = `input_tokens + cache_read_input_tokens + cache_creation_input_tokens` of the last assistant line with a `message.usage` block (missing keys count 0). The script needs only the path, not the folder. It prints `context: <n> tokens (threshold <t>)` and exits 0 when n < t, 1 when n >= t, 2 when the project dir, a jsonl or a usage number is missing (reason on stderr). The percentage in a lead's status line is of the model's whole context window, not of this threshold: 336,288 tokens showed as 84%, a window of about 400,000, in which the threshold of 150,000 shows as about 38%.

| Config | Default | Meaning |
|---|---|---|
| `CONTEXT_HANDOFF_TOKENS` | 150000 | Hand off at or above this; must be a number (else exit 2) |
| `CLAUDE_PROJECTS_DIR` | `~/.claude/projects` | Where the transcripts are (tests point it at fixtures) |

Fewer handoffs mean fewer Handoffs rows, so the no-progress check (3.5) fires less; it still runs whenever a handoff happens, and the iteration cap is unchanged.

**Self-handoff, in order** (lead.md), when the trigger says full:

| Step | Action | On failure |
|---|---|---|
| 0 | Phase done: write the phase result to task.md, set the Status to the next phase. The hook says nothing: go on into that phase, no handoff, no Handoffs row. It says full: quote its line, wait for the result of anything still running, then steps 1-5 | The measurement fails: silent, go on |
| 1 | Check exit conditions (3.5). If either fires: need-you ping "continue / stop?", Status: paused, end turn. No handoff | n/a (missed: step 4's gate blocks the launch) |
| 2 | Append a row to `## Handoffs`: n, time, phase done, Findings count (highest [cN] in findings.md), `shasum` of the report (or `-`), `shasum` of meeting.md (or `-`) | n/a |
| 3 | In task.md: `Iteration: n/cap`, `Lead: t-<id>-<n>`, `Status: <next phase> \| Now: handoff to t-<id>-<n> \| ...`, copy the Restart line (it is step 4's launch line), then rewrite it in task.md with the new name (in `--name` and `HARLO_LEAD=`) | n/a |
| 4 | Run the Restart line copied in step 3, unchanged: it carries the whole launch (name `t-<id>-<n>`, `--parent delegation-watch`, `--outlive-parent`, `--cwd`, `--settings` with `lead-settings.json`, and for a build `--add-dir`) | hc error: revert Lead, Iteration and the Restart line, need-you ping with the hc error, Status: paused. **Do not end the turn**. Blocked by `handoff-gate.sh` (cap or no progress, 3.5): the block reason says revert Iteration, Lead and the Restart line, send a need-you ping "continue or stop?", set Status: paused and **end the turn** |
| 5 | `launch-checks.sh started t-<id>-<n>` (waits up to 60 s for the successor's status `working` or `done`; never answers a dialog, never kills). Exit 0: quote its `started:` line, end the turn. The successor's SessionStart hook closes the old terminal (D12) | Terminal finished or missing: same as step 4 (revert, need-you ping, paused, turn goes on). Terminal live but not working (stuck, e.g. at a dialog): keep Lead, Iteration and Restart, need-you ping "look and answer its screen: harlo lead attach <id>" (also its reply line), `Status: paused \| Now: stuck start, resume <next phase>`, end the turn. Once started, the successor (named in `Lead:`) reads that marker, ensures the watcher is live, sets Status back to the phase and carries on; no other pause ends this way |

Step 3 runs before the launch so task.md never names a dead lead while a live one works: the watcher reads `Lead:`, and the successor's start hook kills leftovers only when `Lead:` names the successor. It is also why the gate checks the successor's number, not `Iteration:` (3.5).

**Restart line** (task.md, always ready, for him or /delegate after a dead-lead ping; the one source of a successor's launch, research or build): the launch line with the name in `Lead:` +1 suffix (in `--name` and `HARLO_LEAD=`), so it never collides with a live or just-finished terminal.

### 3.4 Lead behaviour changes (steer)

| Rule | Text in lead.md (meaning) |
|---|---|
| Start | First step of every lead: read task.md fully. It is the only memory. Then quote Done when and every Done means row (the /goal evaluator reads only the conversation). Your name is `$HARLO_LEAD`; it must match `Lead:`. If `Lead:` names another live terminal, another lead owns the task: do not work, end the turn (a later lead's SessionStart hook or the done-lead cleanup closes this terminal) |
| Own name | Every `t-<id>` in lead.md that means "me" is `$HARLO_LEAD` (D13): `hc label`, the re-arm `hc send`, the restart takeover suffix. Empty (launched by hand): the name from `hc get "$HC_TERMINAL_ID" --json` `.name` |
| Status every step | `Status: <phase> \| Now: <what I am doing> \| Next: ... \| Blocked on: ... \| Updated: <date>` after each subagent result, meeting turn, handoff and phase change |
| Compaction | Saw a "continued from a previous conversation" summary, or unsure where you are: re-read task.md before the next step |
| Handoff | At a phase change, when the hook says the context is full: self-handoff (3.3), after the result of a background run or helper that still works; else carry on. Not after done or paused |
| Exit conditions | 3.5, checked before every handoff |

### 3.5 Exit conditions

| Condition | Rule | Steer (lead.md) | Fence (hook) |
|---|---|---|---|
| Iteration cap | `Iteration: n/cap`, cap default 8, or the cap his /delegate words name; raised later by his "continue". A lead with n == cap must not hand off | Need-you "continue / stop?" with what is stuck, Status: paused | `handoff-gate.sh` blocks the successor launch when m > cap (m = the successor's `--name` suffix, below) |
| No progress | Last 2 rows of `## Handoffs` after the last `continued (user)` row equal in Findings count (a research task's is read from findings.md, not the typed row; a build's is compared as typed), report hash and meeting.md hash (2 handoffs that changed none). A meeting phase adds no [cN] but changes meeting.md, so it counts as progress | Same ping, before the handoff | `handoff-gate.sh` runs the same check on the table and blocks the launch |
| Review rounds | Max 2 refuter review-fix rounds (existing) | Existing lead.md Done rule | n/a |
| Stall | A stopped lead: /goal starts another turn. A dead, hung, stalled or never-started lead: the watcher pings once (3.6) | n/a | Watcher (dead, hung, stalled, not started) |

**The gate** (`skills/delegate/handoff-gate.sh`, PreToolUse hook on the lead's Bash, 3.6). It acts only on a command that contains both `hc run` and `--label role=lead` (the successor launch, handoff step 4); every other command passes silently. Task id from `--label task=<id>`, task.md at `${DELEGATIONS_DIR:-~/.harlo/delegations}/<id>/task.md`, successor number m from `--name t-<id>-<m>` (0 for a bare `t-<id>` or no `--name`). Cap from the `Type:` header's `Iteration: n/cap` (`DEFAULT_CAP`, 8, when missing or not a number). It checks the cap first (m > cap), then no progress (the rule above, from `## Handoffs`). On a block it exits 2 with the reason on stderr ("Exit with code 2 to block the action", [HOOKS](https://code.claude.com/docs/en/hooks.md)); Claude Code shows the reason to the lead and the launch does not run. The reason: `handoff blocked by handoff-gate.sh (<cause>): do not hand off. Set Iteration:, Lead: and the ## Restart line back to your own values; send a need-you ping that says what is stuck, with Q: continue or stop?; set Status: paused; end your turn.` It fails open (exit 0, a note on stderr) when task.md, the task label or `jq` is missing: a broken gate must not strand a lead. Direct mode for tests: `handoff-gate.sh <task.md> [successor name]`.

**Why m, not `Iteration:`.** Handoff step 3 already wrote `Iteration: m/cap`, `Lead:` and the Restart line into task.md before step 4 runs the launch. A check on task.md's Iteration would block the last allowed handoff (n = cap-1, so m = cap). m > cap is the same as "the launching lead's Iteration n >= cap", the lead.md rule. The same order is why the block reason tells the lead to set those three back.

**"stop" from him** = the lead sets `Status: done | Now: stopped` (the /goal stopped exit); the watcher skips the task, and his session's next-prompt sweep closes its leads (a stopped task sends no done ping). **"continue" from him** = he raises the cap (`Iteration: n/new cap`), clears the no-progress check by answering, or runs the Restart line for a lead that sat at the cap (his own Restart run is never gated: the gate lives only in lead sessions; the restarted lead's suffix k is above the cap, so it sets `Iteration: k/k` and appends a `continued (user)` row; its own next handoff, to k+1, is blocked by the cap again); the lead re-arms per the existing "Need the user" rule. After a no-progress ping the lead also appends `| - | <time> | continued (user) | - | - | - |` to `## Handoffs`. Both the lead and `handoff-gate.sh` count only rows after the last such row, so the next equal row does not block or ping again at once; it takes 2 more equal rows.

### 3.6 Watcher `delegation-watch` and checks at their event

**The split.** Every check that has an event runs from a hook at that event. The watcher keeps only the cases with no event: a dead lead, a hung lead, a stalled lead, a lead that never started and a stuck helper (Helper check, below), plus the start of a queued chained task (below).

**Lifecycle:** /delegate starts it **before launching the lead**, if `HC_SESSION="$(bash ~/.claude/skills/delegate/hc-session.sh)" hc get delegation-watch --json` is not live, and waits until `.state` is `live`. It runs in its own hc terminal started with `--no-parent` (from /delegate or a lead handoff it would otherwise be a child of his session or of a lead): no hc note from the watcher, exit or crash, reaches him. A dead watcher is restarted by the next /delegate or the next lead handoff. It is the parent of every lead (D11). Children end with their parent unless `--outlive-parent`; leads carry that flag, so a watcher crash does not kill them. Until a restart, leads run unwatched. A live one never needs a restart to run new code: it reloads itself (Reload, below). **Cutover:** a `delegation-watch` started before the leads session existed has no reload code: it keeps running old code in the `default` session and can send false `dead:` pings for leads-session leads. The new watcher (leads session) already watches legacy tasks in `default`. Once no legacy task (task.md without `Ping-session:`) is active, stop the old one with `HC_SESSION=default hc kill delegation-watch`; `/delegate` only hints at it (`HC_SESSION=default hc get delegation-watch --json`), never kills it. Between checks it reads and discards its terminal input (`read -t`, not `sleep`), so hc notes typed into it never fill the pty input. Itself it never kills a terminal: its checks only ping or send the lead a message. Once per check cycle it also runs `close-done-leads.sh --sweep` (the script next to it; `--sweep` is its no-hook mode, which sweeps and scores without reading stdin, because the script as a hook acts only on a UserPromptSubmit event, after the task pass and before the exit check, so the cycle that finds the last task done still sweeps), which closes the leads of done, landed and landing tasks and starts their scorecards (3.7). Tasks started from the board run `/delegate` headless, so the UserPromptSubmit hook below never fires for them; the watcher is their sweep. Running both is harmless. The sweep's output goes to stderr and its failure is ignored, so it never stops the watcher's loop (`CLOSE_DONE_LEADS_SH` overrides the script, for tests).

**Reload:** the watcher runs from the live checkout, so a landed or hand-made change replaces its files while it runs. Bash keeps the old code in memory, so on every dispatch tick (`DISPATCH_EVERY_SEC`), between checks, the watcher compares the checksum of its code (`delegation-watch.sh` and the files it sources: `handoff-gate.sh`, `hc-session.sh`, `pr-watch.sh`, `helpers.sh`) with the code it loaded. When the same change is there on two ticks in a row (so a landing that is still writing files is not loaded halfway), a child process loads it as a trial; when that works the watcher replaces itself with `exec`: same process id, same hc terminal, same children, so its leads and running pull request jobs carry on. The ping records, counters and jobs are files in `WATCH_DIR`; the time of the last check is handed over, so the next check stays on time. Code that does not load (a syntax error, a missing, emptied or cut-off file) is not taken: the old code keeps running, one line per broken version in the watcher's terminal says so, and the trial load is repeated on every tick until it works, so fixing the file or adding a missing one is enough. Putting the loaded code back needs no reload. The scripts it runs as commands (`dispatch.sh`, `ping.sh`, `pr.sh`, ...) are read from disk each time. Environment overrides stay those of its start.

**Never started:** a live lead stopped at a startup dialog (trust prompt) has no hooks loaded, so `lead-hooks.sh blocked` never pings. The watcher pings it (row 3): terminal live, `.status.state` null or blocked, and the watcher never saw that lead name working, idle or done, on 2 consecutive checks. `/delegate` also checks the first launch ([tool-mapping.md](tool-mapping.md), `/delegate` skill step 8); the watcher covers successor and restart launches too. A lead that did start and is then blocked stays with `lead-hooks.sh blocked` (no double ping).

**Exit when idle:** it exits when no task is active. Active = a task folder with a `Lead:` and Status not done/landed/landing/launching/paused, or Status `queued` (a queued task has no lead yet, and stays active while its predecessor is paused), or a paused task with `Blocked by:` that the watcher has not yet acted on for the blocker's current state (see Blocked tasks), or Status `pr`, or a paused task with a `PR round:` line. A paused lead still idle survives the watcher's exit through `--outlive-parent`. When his answer resumes a paused task, the lead first checks the watcher is live and restarts it as in handoff step 4 (it exits while every task is paused).

**Config block** (top of the script, one place; each overridable by an env var of the same name):

| Name | Default | Meaning |
|---|---|---|
| `CHECK_EVERY_MIN` | 5 | Loop interval |
| `SPIN_MIN` | 30 | Working but no file in the task folder changed for this long ⇒ ping. Covers one long subagent call |
| `HELPER_SILENT_MIN` | 10 | A helper with no new action for this long ⇒ wake the lead |
| `HELPER_LONG_MIN` | 15 | A helper that is not silent and started this long ago ⇒ wake the lead once |
| `DELEGATIONS_DIR` | `~/.harlo/delegations` | Task folders to read |
| `WATCH_DIR` | `$DELEGATIONS_DIR/.watch` | Episode files `<id>.pinged`, `<id>.dead`, `<id>.nostart`, `<id>.started`, `<id>.blocked`, `<id>.helpers` |

**Inputs per task folder** (only folders under `DELEGATIONS_DIR` that contain task.md; `.watch/` and `.dod/` are skipped by that rule). The task.md parsers (`status_line`, `status_word`, `header_field`) live in `handoff-gate.sh`, which the watcher sources:

| Input | Source |
|---|---|
| Status word | First word after `Status:` in task.md |
| Lead name, ping target | `Lead:` and `Ping:` on the `Type:` header line |
| Restart command | First command line of `## Restart` (for the dead ping) |
| Terminal state | `hc get <lead> --json` `.state`: `live` / `finished` / missing |
| Program state | same, `.status.state`: `idle` / `working` / `done` / `blocked` / `error` / null |
| Recent progress | `find <folder> -type f -mmin -$SPIN_MIN` non-empty, `worktree/` and `helpers/` skipped (the hook's records must not hide a hung or stalled lead; macOS has no `stat -c`) |
| Episode files | `.watch/<id>.pinged` (a ping was sent this episode), `.watch/<id>.dead` (consecutive checks with the terminal not live), `.watch/<id>.blockdead` (consecutive checks the blocker's lead of a blocked paused task was not live; removed with `.blocked`), `.watch/<id>.nostart` (consecutive checks live but never started), `.watch/<id>.started` (the lead name once seen working, idle or done; a new lead name after a handoff starts fresh), `.watch/<id>.blocked` (`<blocker> <state>`: the blocker state a blocked paused task was last acted on), `.watch/<id>.helpers` (what the lead was told per helper, see Helper check) |
| Helper records | `<folder>/helpers/<lead name>/`, written by `helpers.sh record` (Helper check) |

**State table** (first matching row wins):

| # | State | Condition | Action | Then |
|---|---|---|---|---|
| 0 | queued (chained) | Status `queued` (empty `Lead:`, `After: <ids>` on the `Repo:` line: a comma list of predecessor ids, or `-` for a root with none); checked before skip, so the watcher stays alive while a predecessor is paused. Per predecessor: its task.md exists, its Status word, its `Now:`, its `Type:` and whether its lead's terminal is live and `.status.state` working. A predecessor's verdict (`pred_verdict`): `cancel` when it has no task.md, or is `done`, `landing` or `landed` with `Now:` starting `stopped` or `cancelled` or containing `never launched`; `wait` when its Status is not `done`, `pr`, `landing` or `landed` (queued, paused and the rest hold; a research predecessor is satisfied only by `done`) or its lead is still working; `landwait` for a fan-in (2 or more build predecessors in the task's repo) build predecessor that is `done`, `pr` or `landing`, not yet `landed`; else `ready`. A `done` predecessor counts as done whatever its verdict (a failed one included) | `chain-cancel` when any predecessor's verdict is `cancel`. Else `wait` when any is `wait`. Else `land-wait` when any is `landwait`. Else `start-next` (a root: always). The ready tasks are then started within the lead cap | see Chain start |
| - | pr | Status `pr` (a pull request waits; checked before skip) | none here: `pr-watch.sh` works on the dispatch tick, see [pull-requests.md](pull-requests.md) §6; remove the episode files as in skip | active |
| 1 | skip | Status `done`, `landed`, `landing`, `launching` or `paused`, or no `Lead:` (`launching`: /delegate has not made the lead's terminal yet; it sets `plan` once the terminal is up, so a slow worktree setup is never a dead lead) | nothing; remove `.watch/<id>.pinged`, `.dead`, `.nostart` and `.started` | not counted as active |
| 2 | dead | `.state` not `live` (finished or missing) on 2 consecutive checks (`.dead`); on the first check nothing (it can be the handoff window or a one-off empty `hc get`) | ping: `"dead: <id>, last Status: <line>. Restart: <command>"`, the command from the `## Restart` section (`no Restart line in task.md` if absent) | once per episode (`.pinged`) |
| 3 | not started (`not-started`) | `.state` live, `.status.state` null or blocked, lead name not in `.started`, on 2 consecutive checks (`.nostart`); on the first check nothing (a lead still starting; healthy leads go null to working in under 1 s) | ping: `"not started: <id>, lead <lead> is live but never started working (likely at a dialog), last Status: <line>. Look: harlo lead attach <id>"` | once per episode. Seeing the lead working, idle or done writes `.started` and resets `.nostart` |
| 4 | hung (`ping-spin`) | `.status.state` working, no file changed in `SPIN_MIN` | ping: `"no progress: <id>, last Status: <line>"` | once per episode |
| 5 | stalled (`ping-stalled`) | `.status.state` idle or done (turn finished), no file changed in `SPIN_MIN` | ping: `"stalled: <id>, last Status: <line>"` (covers a /goal that ends the loop itself, §2 A4) | once per episode |
| 6 | clear | `.status.state` working, idle or done, a recent file change | remove `.pinged`, `.dead` and `.nostart` (episode over; `.started` stays) | n/a |
| 7 | none | anything else: blocked after it started, error | nothing. A permission prompt is pinged by `lead-hooks.sh blocked` | n/a |

All pings: `hc send <Ping target> "<text>"`; `.pinged` is written only when the send succeeds (no `Ping:` or a refused send goes to stderr). Episode = from the first ping until the next skip or clear. A changed `Lead:` does not reset it: after a dead ping, a restarted lead starts a new episode once it is seen working with a recent file change.

**Shape** (his "bash first, pure functions" style):

```
main loop (impure)          pure                         impure
read_task <dir>  ──► facts ──► classify <facts> ──► action ──► act <action>
hc get --json                (no I/O; state table above)      hc send / .watch files
```

`classify` takes plain values and prints one action word (`start-next|chain-cancel|wait|pr|skip|dead|not-started|ping-spin|ping-stalled|clear|none`). The script runs `main` only when executed, not when sourced, so `test-delegation-watch.sh` sources it and drives `classify` with a case table (one case per row above).

**Blocked tasks.** A lead that pauses on another task writes `Blocked by: <task-id>` and `On unblock: resume "<message>"` or `On unblock: ask` into its task.md (header fields, like `Next:`). Row 1 skips a paused task for liveness, but the watcher also reads that blocker with the facts it reads for `After:` (`read_pred`: task.md exists, Status word, `Now:`, type, the lead's terminal), and `blocker_state` (pure) turns them into one state:

| Blocker state | When |
|---|---|
| `landed` | Status `landed`; a `done` research blocker counts as landed (research never lands) |
| `done` | Status `done` or `landing`, waiting to land |
| `stopped` | no task.md; Status `done`, `landing` or `landed` with `Now:` starting `stopped` or containing `never launched` (chain-cancel's cases); or a task at work whose lead terminal was not live on 2 consecutive checks (one dead check is `running`: a handoff bumps `Lead:` before the successor is live) |
| `running` | anything else (queued, launching and paused included) |

`blocked_action` (pure) decides, once per (task, blocker, state):

| Blocker state | `On unblock:` | Action |
|---|---|---|
| `landed` | `resume "<message>"`, the paused lead's terminal live | send `<message>` to that lead's terminal (in the lead's own hc session) |
| `landed` | `ask`, no line, or `resume` with the lead's terminal not live | need-you ping: `blocker landed: <blocker> landed, <id> waits for you. Next: <Next>` |
| `stopped` | any | need-you ping: `blocker stopped: <blocker> stopped, <id> is paused on it. Next: <Next>`; never a resume |
| `running`, `done` | any | nothing (the blocked lead rebases onto local main, so it waits for `landed`) |

`.watch/<id>.blocked` holds `<blocker> <state>` once the message or ping went out; a failed send or ping is retried on the next check. A new `Blocked by:` value acts afresh. The file is kept, whatever the task's Status, until `Blocked by:` changes or the line goes away, so stale lines never act twice; the lead deletes the `Blocked by:` and `On unblock:` lines when it resumes.

**Chain start** (row 0). A chained task is one of several units the user named that build on each other ([tool-mapping.md](tool-mapping.md), `/delegate` skill, Several units; spec: [task-graph.md](task-graph.md)). `/delegate` writes it without a lead or a worktree: `Status: queued`, empty `Lead:`, `After: <ids>` on the `Repo:` line (a comma list, or `-` for a root), and `launch.sh` in the task folder (for a build task: `cd` into the task's worktree, the repo setup there, then the step 8 launch line for this task). The watcher runs it from its own cwd, so the `cd` is what makes the setup run in the worktree. The watcher is the starter, so no new process exists. The gate is "every predecessor is done (a build one also landing or landed) for real and its lead no longer working": the lead sets `Status: done`, sends the done ping, then ends its turn, so a lead that is not working has sent it. A predecessor stopped (`Now: stopped`), cancelled or never launched is not done for real. A research predecessor is satisfied by `done` alone (research never lands). A build predecessor in another repo than a build task's only orders it: done is enough, and it counts for neither the base nor a fan-in. A fan-in (2 or more build predecessors) builds from local main, so its build predecessors must be `landed`: until then it waits for the user.

The lead cap. The watcher collects the tasks that classify as `start-next` in one pass and starts them oldest `Created:` first (ties by id) while the number of live `role=lead` terminals in the leads session is below `MAX_LEADS` (default 3). Any starter counts, the watcher's own, the intake's or the user's; each start counts at once. A ready task over the cap stays `queued` and gets `Now: waiting for a lead slot` (written once), and is retried on the next check. When the live leads cannot be counted (`hc` fails or its answer is unreadable), nothing starts that pass.

| Action | What the watcher does |
|---|---|
| `start-next` | For each research predecessor, adds `- <pred>: <DELEGATIONS_DIR>/<pred>/artifacts/report.md` (an older task's `<pred>/report.md`) to the task's `## Inputs` (the section is made when missing; a line already there stays once). Build: the worktree is made from a base by the number of build predecessors in the task's repo: 0 (a root, or only research or other-repo ones): `origin/main`, the ref `launch-checks.sh main <repo>` prints after its `git fetch` (`main` when the repo has no origin); 1: `build/<pred>` (the branch stacks on the predecessor's commits; local `main` when that predecessor is landed and its branch deleted); 2 or more: local `main`. So `git -C <repo> worktree add -b build/<id> <Worktree> <base>`, then the repo's worktree setup (`worktree-setup.sh`, log `setup.log` in the task folder). Then writes `Lead: t-<id>` and `Status: plan | Now: chain start after <pred>`, runs `launch.sh`. The new lead has a fresh context. Research: no worktree step. Removes the task's land-wait record. A `start-next` task whose folder has no `launch.sh` while a `role=intake` terminal is live is not started: it stays `queued` with `Now: waiting for its intake` (a split unit whose contract the intake is still writing), off the lead cap |
| failure (`## Inputs` write, fetch of main, worktree add, no `launch.sh`, `launch.sh` exits non-zero) | `Status: paused | Now: chain start failed: <error>` and a ping `chain start failed: <id> after <pred>: <error>`; paused is skipped, so it never loops |
| failure of the worktree setup | `Status: paused | Now: can't launch: worktree setup failed` and a ping `can't launch: <id> after <pred>: worktree setup failed (log: <task dir>/setup.log)` |
| `chain-cancel` | `Status: done | Now: cancelled, <pred> <stopped\|never launched\|missing>, never launched` and a ping `chain cancelled: ...`. `<pred>` is the first predecessor that cancels (a cancelled one reads `never launched`). A cancelled task is `done` with `Now: cancelled...`, so its own queued descendants cancel on a later pass: one level per pass. This is the way to stop a queued task: stop its predecessor |
| `land-wait` | A fan-in whose other predecessors are ready but a build predecessor is `done` or `landing`, not yet `landed`: `Status: queued | Now: waits for you to land <ids>` (the not-yet-landed build predecessors) and one ping `<id> waits for you to land <ids>` per set of ids (kept in `.watch/<id>.landwait`, written after the ping went out, so a failed ping retries). The task starts on the pass after the last one is landed |
| `wait` | nothing |

Start latency is up to `CHECK_EVERY_MIN` after the predecessor's done ping.

**Helper check.** A lead ends its turn once its helpers run, so nothing wakes it when one is stuck or ends without reporting. A check by the lead itself costs a request with its whole context each time, also when all is well; so code checks, and the lead wakes only for a finding.

- *Records.* `helpers.sh record` is the lead's hook on PreToolUse, PostToolUse, PostToolUseFailure, SubagentStart, SubagentStop, UserPromptSubmit and Stop (no matcher; these hooks also fire inside background helpers). It writes small files in `<task dir>/helpers/<lead name>/`, so an earlier lead's helpers are never read: `turn` (`working`, or `idle` with the background tasks that the Stop input lists) and one file per helper (name, start, each action's start and end with the tool name and the call's description, stop). No command, output or transcript path is stored. The hook always exits 0 and prints nothing.
- *No transcript.* The check reads only these records, never a Claude Code transcript, whose format is internal.
- *Turn state.* `hc` says `working` while only a helper runs, so whether the lead is in a turn comes from its own hooks: a prompt or tool call means working, Stop means idle.
- *When it wakes.* In the normal check cycle, for a task that is not skipped, `pr` or queued: the lead's terminal is live, hc says working, idle or done (never blocked, error or null: an open question or a permission prompt) and `turn` is `idle`. A helper is **silent** when its last action line is `HELPER_SILENT_MIN` old, and **long** when it is not silent and started `HELPER_LONG_MIN` ago. The message comes with the next check, so up to `CHECK_EVERY_MIN` later.
- *Backoff.* A silent helper is told again only when the silence has doubled (10, 20, 40, 80 min); new activity starts a new episode. A long helper is told once per start.
- *Never reported:* a helper that returned, one that was stopped (the lead's last Stop does not list it), and one of an earlier lead. A helper or background command that started after that Stop counts as running: a helper that goes on by itself, or ends its turn to wait for its own command, does not always give the lead a turn, so no new list names it. A helper that ended its turn without a report while its own background command runs has not returned, so it is reported.
- *Messages.* Sent to the lead's terminal through the hc wrappers, nothing to the user. It starts `From harlo, not the user: why are you idle?`, has one line per helper and ends `Look at each one first, then decide: wait, nudge or restart. Is there anything else you can do now?` (one helper: one line, `Look at it first, then decide: wait, nudge or restart. Is there anything else you can do now?`). The lines:
  - `Implementor "Go code" has been silent for 12 min, running: Bash "Run the tests" (12 min).`
  - `... has been silent for 12 min, last: Bash "Run the tests".` (no action yet: `has been silent for 12 min, no action yet.`)
  - `... ended its turn 12 min ago without a report and waits for its background command "Run the tests".`
  - `... has been running for 17 min, last: Edit.`
- *State.* `.watch/<id>.helpers` holds, per helper of the current lead, what was said. It is written only after a send that worked, so a failed send is retried and a reload or restart repeats nothing.

What the lead does with the message is in `agents/lead.md`.

**Checks at their event** (the lead's hooks live in `skills/delegate/lead-settings.json`, passed with `--settings` (the pinned copy, `<task dir>/harness/lead-settings.json`) on every lead launch line; his session's hook lives in the `/delegate` skill's `SKILL.md` frontmatter, nothing to install: [tool-mapping.md](tool-mapping.md), Hooks. The lead hooks run `${HARLO_DELEGATE:-$HOME/.claude/skills/delegate}/<script>`, the pinned harness; his skill hook runs `$HOME/.claude/skills/delegate/`, the symlink to this repo):

| Event | Hook (where) | Script | What it enforces |
|---|---|---|---|
| Role-model override | PreToolUse, matcher `Agent\|Task` (lead) | `handoff-gate.sh` | Decision 1, a hook and not prose: a per-call `model` on the subagent tool overrides the role's frontmatter (e.g. `agents/implementor.md` has `model: sonnet`), and `hc` cannot see subagent spawns inside the lead's process. Denies (exit 2, stderr "omit model: the role's frontmatter sets it") a spawn whose `subagent_type` is one of the 5 harlo roles (implementor, verifier, reviewer, researcher, refuter) and whose `model` is non-empty; built-in helpers (e.g. general-purpose) may pick a cheaper model. Evidence: 5 Opus implementors in b-1206-watch-liveness, $5.6, 19% of implementor spend. The tool is `Agent` (older Claude Code: `Task`), hence both names. The same hook also denies (exit 2) the third `reviewer` and the third `refuter` spawn of a task, the review cap of 2 rounds (what raises it: [build-tasks.md](build-tasks.md) §9, Review cap; stderr "review cap reached", telling the lead to send a need-you ping per `agents/lead.md`): each allowed spawn appends a line `<role> <time>` to `spawn-counts.log` in the task folder (found from the lead's `HARLO_LEAD`, `t-<id>` or `t-<id>-<n>`, under `DELEGATIONS_DIR`; no task folder: allowed, not counted; verdict files are not used, a build may write none). The same hook also denies (exit 2) any Agent call whose hook input `agent_type` is one of the 5 roles (roles never spawn subagents; the roles also list `Agent` in `disallowedTools`) |
| Unmarked plan step | PreToolUse, matcher `Agent\|Task` (lead) | `handoff-gate.sh` | Blocks nothing. An allowed spawn of one of the 5 roles gets one line of added context, to mark the step `- [~] `, when the `## Plan` has an open step and no started one; once per state of the plan's step lines ([build-tasks.md §9](build-tasks.md), Plan reminder) |
| Handoff launch | PreToolUse, matcher `Bash` (lead) | `handoff-gate.sh` | Iteration cap (m > cap) and no progress on the successor launch: exit 2 with the block reason on stderr, the launch does not run (3.5) |
| Lead start | SessionStart, matcher `startup` (lead) | `lead-hooks.sh start` | Kills every live terminal labelled `task=<id> role=lead` except `$HARLO_LEAD`, only when task.md's `Lead:` equals `$HARLO_LEAD`; nothing when `HARLO_LEAD` is empty. Task id = the lead's own hc label `task=` (`hc get $HARLO_LEAD`). Never the last lead that might carry the task |
| Wrong `pr` in task.md | PostToolUse, matcher `Bash\|Edit\|Write`; PostToolUseFailure, matcher `Bash` (lead) | `lead-hooks.sh status` | Reads task.md, not the command. A Status `pr` of the lead named in `Lead:` that is not the end of its pull request round becomes `implement`, and the lead is told (exit 2, stderr). A role's call corrects nothing. See [pull-requests.md](pull-requests.md) §2 |
| Full context at a phase change | the same hook | `lead-hooks.sh status` | Blocks nothing. Once per phase it measures the lead's context and tells a full lead to hand off (exit 2, stderr): 3.3, Handoff trigger |
| Permission prompt | Notification, matcher `permission_prompt` (lead) | `lead-hooks.sh blocked` | `hc send <Ping:> "blocked: <id>, last Status: <status line>"`, on every prompt |
| Every prompt in a session that ran /delegate (also the lead's `done: <id>` ping) | UserPromptSubmit (skill frontmatter, his session) | `close-done-leads.sh` | One `hc ls --json --label role=lead`; reads Status only for tasks with a live lead and kills those leads when the Status word is `done`, `landed` or `landing`, or `pr` with a Now other than `publish round <n>` and `publishing round <n>`; covers "stop"-ed tasks, which send no done ping. Then starts the scorecard of every finished task that has none and the cleanup sweep (3.7) |
| Lead stops (ends its turn) | none | none | /goal keeps it going: "/goal is a wrapper around a session-scoped prompt-based Stop hook"; "If the model judges it not yet met, Claude starts another turn instead of returning control to you" ([GOAL](https://code.claude.com/docs/en/goal.md)) |
| Lead dies or hangs | none (no event) | `delegation-watch.sh` | State table above |
| Helper records | PreToolUse, PostToolUse, PostToolUseFailure, SubagentStart, SubagentStop, UserPromptSubmit, Stop, no matcher (lead and its helpers) | `helpers.sh record` | Nothing: it only records what the watcher's helper check reads |
| A helper is stuck | none (no event) | `delegation-watch.sh` | Helper check above |

Hook facts these rely on ([HOOKS](https://code.claude.com/docs/en/hooks.md)):
- PreToolUse: stdin `tool_input.command`; "Exit with code 2 to block the action", stderr is the reason shown to Claude. On exit 0, `hookSpecificOutput.additionalContext` on stdout adds text to Claude's context without a permission decision.
- SessionStart: "A hook process inherits the parent environment", so `HARLO_LEAD` and `DELEGATIONS_DIR` from the launch line are visible. Matcher `startup` only, not `resume`, `clear` or `compact`.
- Notification `permission_prompt`: Claude needs approval for a tool use. Leads can hit one: they run in auto mode (`--permission-mode auto`, 3.2), and "if the classifier blocks an action 3 times in a row or 20 times total, auto mode pauses and Claude Code resumes prompting" ([MODES](https://code.claude.com/docs/en/permission-modes.md)).
- UserPromptSubmit: `prompt` field; it also runs on "A message another session sends to your main conversation", which is how the lead's `hc send ... "done: <id> ..."` reaches his hook.
- Skill hooks ([hooks in skills](https://code.claude.com/docs/en/hooks.md#hooks-in-skills-and-agents)): registered when /delegate is invoked in a session; the invoking prompt is not hooked. Probe (claude 2.1.337): SessionEnd does not fire from skill frontmatter, and `${CLAUDE_SKILL_DIR}` is not expanded in hook commands, so the command uses `$HOME/.claude/skills/delegate/`.

Limits of the done sweep: nothing runs at session end, so a lead whose task finishes after his last prompt stays live until a later session runs /delegate and a prompt, or he runs `hc kill <name>`. /clear and /resume remove the skill hook until he runs /delegate again. Leads of unfinished or paused tasks are never killed. A lead name that fits two task ids (`t-b-1-2` is task `b-1` at handoff 2 and task `b-1-2`) is ambiguous: it is never killed and stays until `hc kill <name>`.

Rules every hook script follows: the leftover and done guards are pure functions with tests (`leftover_targets` in `test-lead-hooks.sh`; `done_kill`, `lead_task`, `score_due` in `test-close-done-leads.sh`; `gate_reason`, `successor_number` in `test-handoff-gate.sh`). `lead-hooks.sh` and `close-done-leads.sh` always exit 0 and log to stderr, so a broken hook never breaks a session; `helpers.sh record` also exits 0 and prints nothing (the one exception: `lead-hooks.sh status` exits 2 after a correction and for a full context, so that the lead reads it); `close-done-leads.sh` never writes stdout (UserPromptSubmit stdout joins his context). Only `handoff-gate.sh` blocks, and only with exit 2.

### 3.7 Scorecard of every finished task

`skills/delegate/scorecard.sh` scores a finished delegation mechanically (no model calls) and writes
`scorecard.md` into its task folder, so harness quality and cost can be compared over many real tasks.
QT-01 stays for what needs judgement (outcome correctness, report quality).

**Trigger.** `close-done-leads.sh`, after its lead kills, finds every task folder in `DELEGATIONS_DIR`
whose Status word is `done` or `landed` and that has neither `scorecard.md` nor `scorecard.log`. It creates
each `scorecard.log` first (the started marker, so the next prompt does not start the task again), then
starts ONE detached job (`nohup bash -c ... </dev/null >/dev/null 2>&1 &`) that scores the tasks one after
another, each appending to its own `scorecard.log`. The hook still never writes stdout and always exits 0.
Delete `scorecard.log` (and `scorecard.md`) to score a task again.

The same sweep then adds the `agent_seconds` row to the scorecard of every `done` or `landed` task that
has a `scorecard.md` without it (scored before the row existed): one detached job running
`scorecard.sh --agent-time` per task, output and started marker in `agent-time.log`. It never re-scores the
task, because a task whose transcripts or branch are gone would lose values. Cost per sweep: one `grep`
over the scorecards of the tasks without the marker.

In the same way the sweep refreshes `lead_seconds` and `cycle_seconds`: for a task that is over (landed, or
done and not a build that waits to be landed) whose scorecard.md has an `agent_seconds` row and no number in
`lead_seconds`, it runs `scorecard.sh --times`, with output and started marker in `times.log`. That gives a
build scored at `done` its times once it has landed, and an older scorecard its lead time. A card without
`agent_seconds` is taken by a later sweep, so the two jobs never rewrite one card at once. Cost per sweep: one
`grep` over the scorecards of the tasks without the marker, then a read of task.md's header for each card
without a number.

Why right after done: Claude Code deletes
transcripts after 30 days (`cleanupPeriodDays`), and most signals come from transcripts; task.md, checks.md
and the diff stay. The first sweep after install scores every old finished task once.

**Cleanup sweep.** The same sweep last starts `cleanup.sh sweep` detached. It cleans every ended task with a
`cleanup.list` that is not clean for its state yet (a stopped one once its lead is gone, one whose cleanup a crash cut off) and deletes the branches
of landed builds that nothing needs any more. What it removes and keeps: [build-tasks.md](build-tasks.md) §9, Cleanup.
Cost per sweep: a few reads per task with a list, one `awk` over every task.md and one `git for-each-ref` per repo that
has a scored, landed task with no worktree. Each task's result is in its `cleanup.md`.

**Usage.**
- `bash skills/delegate/scorecard.sh <task dir>`: score one task (also an archived copy anywhere).
- `bash skills/delegate/scorecard.sh --agent-time <task dir>`: add or replace only the `agent_seconds` row
  (after `cycle_seconds`, on an older scorecard after `total_seconds`) of an existing scorecard.md; exit 1
  without one.
- `bash skills/delegate/scorecard.sh --times <task dir>`: replace only the `lead_seconds` and `cycle_seconds`
  rows of an existing scorecard.md (on an older one, put them in place of its `total_seconds` row); every
  other byte stays; exit 1 without one.
- `--diff <file>`: use a saved diff instead of `git -C <Repo> diff --name-only <Base>..build/<id>` (once the
  branch is deleted: `<Base>..<Landed: sha>`, as long as git still has the commit).
- `--intake <jsonl>`: use this intake transcript instead of discovery.
- `bash skills/delegate/scorecard.sh --summary [dir...]`: a markdown table, one row per task with a
  scorecard.md (a dir is a task dir or a parent of task dirs; default `DELEGATIONS_DIR`), each cell the
  value's leading word, then one recurrence line per count (`env_reads > 0: 3 of 6 tasks`, n/a values left
  out of the count), `info_block retyped: x of y tasks`, and a totals line (tokens, gate, lead and cycle seconds,
  escapes). `phases` and an older scorecard's `total_seconds` are no columns and not summed.
  A last column, `unusual`, marks a run worth a manual look with its reasons: `tokens_cache_read` over 2x the
  median of the runs in the summary (only with at least 3 runs), `gate_runs` over 4, a `context_peak` over
  150000; a final `Unusual runs:` line lists them.
  It reads only scorecard.md files, never transcripts.

**Sources.** Everything is resolved from task.md, never from the folder path: the id from the H1
(`# <id> <title>`), `Type:`, `Status:`, `Repo:`, `Worktree:`, the `## Open questions (need you)` and
`## Polish skipped` sections; `Base:` from checks.md. Transcripts live under `CLAUDE_PROJECTS_DIR`
(default `~/.claude/projects`):

| Transcript | Where |
|---|---|
| lead (every session: handoffs and restarts) | `<root>/<escaped>/*.jsonl`; escaped = the lead's cwd with every non-alphanumeric char replaced by `-`; build: `Worktree:` (`~` expanded), research: `$HOME/.harlo/delegations/<id>`. The exact dir only: siblings such as `...-worktree-probe` or `...-verify-cwd` never count |
| roles | `<root>/<escaped>/*/subagents/agent-*.jsonl`; role = `agentType` of the sibling `agent-*.meta.json` |
| intake (his session that ran /delegate) | a `*.jsonl` in a project dir without `-harlo-delegations` in its name that contains the id and launched it: a Bash `intake.sh start` naming the id (heredoc bodies, such as the contract with the user's words, do not count), or, for a run without `intake.sh`, a Bash `hc run ... role=lead` for it; the id must stand alone (`b-1` never matches inside `b-1-ui`). An `hc run` launch is the one naming the lead `t-<id>`: literally, or `--name t-$ID` with `ID=<id>` in the same command; the Restart line in task.md names `t-<id>-<n>` and is not the launch. One session may launch several tasks: the window starts at the last `/delegate` turn before this launch. A queued task is started by the watcher: its launch is the last `intake.sh new` or `update` whose output wrote it `queued` and printed its info block; without `intake.sh` it has no launch in an intake and its intake values are n/a |

**Signals.** Fixed keys, in this order; a count's value starts with its number (`4 (verifier 4)`), so the
summary can parse it. `n/a (<reason>)` when a source is missing (research: no diff and no gate).

| Key | Rule |
|---|---|
| `files_changed` | Files in the diff |
| `test_files_outside_unit` | Test files (`*.unit.*`, `*.test.*`, `*.spec.*`, `test_*`, `test-*`, `*_test.*`) whose unit next to them (same dir, same stem without the test part, any single extension) is not in the diff. Evidence lists them |
| `env_reads`, `env_denied` | Per role. A Read or Grep on a `.env` path, or a Bash command that reads one: a read verb (cat, cp, source, `.`, grep, head, sed, ...) in command position (line start or after `;`, `&&`, `\|\|`, `\|`, `$(`, `(`, backtick), outside heredoc bodies, on a `.env` path; or a line with `dotenv`/`--env-file` and a `.env` path, `.config(` or `dotenv/config` (also inside a heredoc script). Not the allowed copy, a segment that is exactly `cp -n <src>/.env* <dst>/.env*` (the info block's line; a plain `cp`, other flags or another target still count). Not `.env.example`/`.sample`/`.template`/`.dist`/`.defaults`, not `.envrc`, not `process.env`, not `*.env*` (a shell glob skips dotfiles), not `ls`/`test -f` existence checks, not a `ping.sh` message. Denied: the tool_result has `is_error: true`. Implicit loads by an app at startup are not detected. Evidence: per hit the tool, the read verbs (or `dotenv`) and the `.env` paths, never the command text, so a value the agent typed (`sed s/PASSWORD=.../`, `echo KEY=val >> .env`) is never copied |
| `info_block` | In the intake, the task's info block as printed, compared with all assistant text after it until his next typed turn: the block is the one `intake.sh` last printed for the id after its `--- show the user verbatim ---` marker (the warnings above the marker are not part of it), or, for a run without `intake.sh`, the `info-block.sh <task dir>` result. `verbatim` when it appears in that text, ignoring whitespace, `*` and backticks (markdown bold and code render the same text); else `retyped`; `not run` when the intake printed none (tasks before the block existed) |
| `intake_questions` | AskUserQuestion calls plus his typed turns from the `/delegate` turn to the launch (not tool results, meta lines, command or task-notification turns) |
| `need_you_pings` | Lead Bash calls to `ping.sh <id> "need you..."`; without a lead transcript, the `need you:` lines under task.md `## Open questions (need you)` |
| `review_rounds`, `refuter_rounds` | One round per judge verdict: each `SubagentHandback` message with a `Verdict: PASS\|FAIL` line (a resumed judge hands back again, so one spawn can hold two rounds); a judge transcript without a handback counts its text blocks with a Verdict line. Only reviewer and refuter transcripts count: a lead quoting a verdict is no round. Value lists the verdicts in order |
| `blocking_findings` | Distinct `- [blocking] ...` findings in those verdicts, each counted once per task. A finding repeats an earlier one only when it comes from a LATER round and its claim (the text before ` — breaks:`, which two findings on one Done means row share) is the same after normalising case and whitespace or shares a `file:line`. Two findings in one round, or on one row in different rounds, stay two |
| `blocking_overruled` | Distinct blocking findings raised in the last judge round (also as a reconfirmation) on a finished task (no later round answered them), each counted once, plus any blocking finding that reappears under task.md `## Polish skipped`: a shared `file:line` or a run of 6 shared words. Evidence lists them |
| `gate_runs`, `gate_seconds` | Each `run-checks.sh` invocation (the path followed by its arguments) in a lead Bash call is its own entry, by mode: `checks` (no flag: the Done means and scoped checks), `full` (only `--full`), `git-rows`, `rebased`, `baseline`. `--hash`, `--lint` and `--stop-full` are no gate run (they run no gate) and add neither a run nor seconds. Seconds = result time minus call time; a `run_in_background` call ends at its `<task-notification>` (`<tool-use-id>` of the call), not at the immediate "running in background" result. Runs chained in one call share one duration, because the runner leaves no per-run timing record: the Gate runs list marks each as shared, and `gate_seconds` counts that call once |
| `full_check_source`, `full_check_commands` | Source of the full check: `verify` (full.md `Source:` is `## Verify in CLAUDE.md`), `lead` (`## Full check in task.md`) or `none` (no full.md). Commands: the count of chosen commands, listed in the evidence: the `## Full check` lines of task.md (lead), or the parts actually run, from the table of full.md (verify, which overrides the lead's choice) |
| `escapes` | Lines of the `## Escapes` section of task.md, `- <pre-push\|CI>: <what failed>`: failures the harness checks missed, found after the user landed and pushed. Written by hand after the push; re-run scorecard.sh by hand then. Evidence lists them |
| `ticket` | `none` when task.md has no `Ticket:` line; else the text of its `Tracker:` line after `Tracker: ` (what the `ticket` skill last did to the ticket, or what the user must fix), its `\|` escaped for the table; `not recorded` when no `Tracker:` line exists (build-tasks.md §Ticket tracking) |
| `intake_seconds` | `/delegate` turn to the launch |
| `phases` | Seconds per Status word, from the lead's writes to task.md (Bash sed/python or Edit/Write) whose new text holds `Status: <word>`, sorted by time across all lead sessions; `plan` runs from the lead's first message to the first write; repeated words are summed; up to the first `done` |
| `lead_seconds`, `cycle_seconds` | To the task's end from `Created:` (lead) and from the `started` line of `timeline.log`, §3.8 (cycle). The end is the Status line's `Updated:` of a task that is over: landed, or done and not a build that waits to be landed. `Created:` and `Updated:` are local time with minute precision, so a start less than a minute after the end gives 0. Never a guess: `n/a (not landed)` for a build that is done and waits, landing or in `pr`, `n/a (not finished)` for any other task not over, `n/a (no Created:)`, `n/a (no saved start)` without a `started` line, `n/a (bad Updated:)`, `n/a (bad Created:)`, `n/a (bad start)`, `n/a (end before start)` |
| `agent_seconds` | Clock time in which at least one agent of the task worked: the length of the union of the working intervals of every lead session, role transcript and the intake (its window only, as for the tokens), clipped to `Created:`..Status `Updated:` (local time, minute precision; no `Created:`: not clipped at the start), so agents working at once count once and it is never more than the task's lead time on the board. Per transcript a turn runs from the last user line before its first assistant line (prompt, notification, tool result; a command echo alone starts nothing) to the last line of its `end_turn` message, an `AskUserQuestion` call (the wait for the answer does not count), a `SubagentHandback` call (the role may be resumed much later), an interrupt or an API error message; a turn that never ends stops at its last line. A Bash command with `run_in_background` also counts from its call to its task notification while the agent idles, but not past the lead's next `Status: paused` write; without a notification only the turn counts. `n/a (no lead transcript)`, never a guess |
| `lead_sessions`, `spawns` | Lead `*.jsonl` files; role meta files by `agentType` |
| `tokens_input`, `tokens_output`, `tokens_cache_read`, `tokens_cache_create` | Sums of assistant `message.usage`, deduplicated by `message.id` (Claude Code writes one line per content block, each repeating the usage), by role; `intake` covers the intake window from the `/delegate` turn to his next typed turn after the launch |
| `lead_requests`, `lead_requests_bookkeeping`, `lead_requests_text_only`, `lead_requests_text_only_after_background`, `lead_requests_multi_tool` | Lead requests by class (definitions: [run-cost.md](run-cost.md) Method). A request is one `message.id` (all content-block lines of it gathered); lead main session files only, not subagents, summed over lead sessions. Bookkeeping-only: every tool_use writes only `task.md`, `findings.md` or a `verdict-*.md`. Text-only: no tool_use. After a background launch: the request before had an Agent call whose tool_result says it launched async ("Async agent launched"), or a call with `run_in_background` true. Multi-tool: two or more tool_use blocks. `n/a (lead transcript unreadable)` when jq cannot read the lead transcript (a cut-off last line) |
| `context_first`, `context_peak` | Context (cache read + cache create + input) of the first and of the highest request per agent: the value starts with the max over all, then `<role> <value>` for the lead, each role and the intake; a role's agents show the range `min-max` for first and the max for peak |

**Baseline.** Runs 1-3 of QT-01, backfilled with the archived diffs. The QT baseline lives outside this
repo on purpose, so no delegation can read the expected answers.

### 3.8 Timeline of a task

`<task dir>/timeline.log` keeps when each status of a task began and what or whom it waited for. It is written by
`skills/delegate/timeline.sh`, append-only, and tab separated; the first column is the time with seconds and time zone
(`YYYY-MM-DDTHH:MM:SS+ZZZZ`). It stays in the task folder with no end date: no cleanup and no landing deletes it. It
holds no command, prompt, message text or the free text of `Now:`.

| Line | Meaning |
|---|---|
| `status <phase> <waits for> [<Updated:>]` | A new status, or the same status waiting for something else. Waits for: `user`, `task <id>`, `lead slot`, `intake`, `GitHub` (CI or a review), or `-`. The last column is there when the change was caught later than it was made: the `Updated:` of the Status line |
| `started <lead>` | The first lead's session start, once; a restart or a handoff adds none |
| `wait permission dialog`, then `go on` | A permission dialog opened, and the agent it stopped works again (a helper's dialog counts as the lead's when Claude Code does not name the helper; then `go on` is only the lead's next action) |
| `context measured` | The lead's context was measured in this phase (3.3, Handoff trigger); it says nothing about the result |
| `answer <giver>` | Who answered a paused task: `user`, `tech lead` (the text starts with `From the tech lead,`) or `task <id>` (the watcher's resume message) |

The waits follow from the header of task.md: a queued task waits for its `After:` tasks, a lead slot, its intake or the
user's land; a paused one for its `Blocked by:` task until
the watcher asks the user about it (the task landed or stopped), else for the user; one in `pr` for GitHub, a lead slot or the user's
merge; a finished build (`done`, not stopped, cancelled, declined or never launched) for the user.

These are the writers of the Status line and where each is caught. A line is appended only when the phase or the
wait differs from the last one logged, so two that catch the same change write it once:

| Writer | Logged by |
|---|---|
| Scripts through `task-field.sh` (watcher, `land.sh`, `pr.sh`, `drop.sh`, intake `start`, `decline`, `cancel-chain`) | `task-field.sh`, after its write; before the write it logs a change nobody logged |
| `intake.sh new\|update`, `split.sh` | the script, after it writes task.md |
| The lead and its roles (Edit, Write, Bash) | `lead-hooks.sh status` after the tool call; a wrong `pr` is never logged, its correction is |
| Anything else (an edit by hand, an intake's Edit, a lead whose pinned harness has no `timeline.sh`) | the watcher's check of a task that is not done or landed, and `cleanup.sh run`, which every end goes through. The `done` of a lead with such an old harness is logged only when the task is landed |

Which question is answered by what:

| Question | Source |
|---|---|
| How long each status lasted; how long the task waited, in which status, for whom or what, also before the first launch and at a permission dialog | the log, for good |
| Who answered | the log, for good |
| Lead time (from `Created:` in task.md) and cycle time (from `started`) | the log and task.md, for good |
| Tokens per role | the sessions; the totals stay for good in `scorecard.md` (`tokens_input`, `tokens_output`, `tokens_cache_read`, `tokens_cache_create`, each by role) |
| Idle in the strict sense (nobody worked, also inside a working status such as `implement` or `check`) | the sessions: the log shows status and waits, not activity, and a paused task can still have helpers working |
| Longest active work | helpers: `<task dir>/helpers/<lead>/` (start, stop, role, description; no end date) or the sessions; background commands: only the sessions. Helpers run in parallel, so their times do not add up |
| Tokens per status | the sessions joined with the log by time, approximate, because a helper can span two statuses |

The sessions are Claude Code's own files (`~/.claude/projects/...`). Claude Code keeps them for 30 days by default
(`cleanupPeriodDays`); harlo makes no copy.

Cannot be answered reliably: tokens per plan step (several steps are in progress at once, helpers run in parallel); who
answered when somebody else's reply does not start with `From the tech lead,` (it is logged as the user); how long a
Request waited before its task folder existed; whether GitHub was waiting for CI or for a review.

---

## 4. What to build

| # | File | Change |
|---|---|---|
| 1 | `/Users/localadmin/Work/mine/harlo/agents/lead.md` | Task file block: Status at every step with `Now:` (D6); read task.md first; re-read after compaction (D5). Self-handoff block (3.3 steps 1-5, no self-kill: the lead ends its turn, D12). Exit conditions (3.5). Replace "me" `t-<id>` with `$HARLO_LEAD` (D13, set by `env HARLO_LEAD=...` on the launch command): `hc label`, `reply:`, re-arm. Line 110-111 "Resume goal" record stays |
| 2 | `/Users/localadmin/Work/mine/harlo/skills/delegate/SKILL.md` | Step 2: slug max 19 (was 21) and why. Step 4: goal.txt gets one line "Start or continue from task.md: read it first; it is the only memory." Step 5: fill `Iteration: 0/8` (or his cap), `Lead: t-<id>`, `Ping: <target>` (already there: the ping target record), Restart line. New step 6b, before the launch: start `delegation-watch` if not live (`hc run --bg --no-parent --name delegation-watch bash ${CLAUDE_SKILL_DIR}/delegation-watch.sh`) and wait until `hc get delegation-watch --json` shows `.state == "live"`. Step 7: launch line from 3.2 (`--parent delegation-watch`, `--outlive-parent`, `--settings`); the ping target stays in task.md as the `hc send` destination only |
| 3 | `/Users/localadmin/Work/mine/harlo/skills/delegate/task-template.md` | Add `Iteration: 0/8` to line 4. Status line gets `Now:`. New sections `## Handoffs` (table: n, time, phase, findings count, report hash, meeting hash) and `## Restart` (the ready launch line, "only if no lead of this task is live"). `## Resume goal` stays |
| 4 | `/Users/localadmin/Work/mine/harlo/skills/delegate/delegation-watch.sh` (new) | Config block, `read_task`, pure `classify`, `act`, `main` loop; exits only when no task is active (3.6); `main` guarded so sourcing does not run it. Lives next to SKILL.md so /delegate resolves it via `${CLAUDE_SKILL_DIR}` (code and its contract together) instead of the proposed `scripts/` folder, which does not exist |
| 5 | `/Users/localadmin/Work/mine/harlo/skills/delegate/test-delegation-watch.sh` (new) | Sources the script, asserts `classify` for every state-table row; ends with `[ "$FAIL" -eq 0 ]` like `test-version.sh` |
| 6 | `/Users/localadmin/Work/mine/harlo/run-tests.sh` | Add `skills/delegate/test-*.sh` to the suite glob |
| 7 | `/Users/localadmin/Work/mine/harlo/docs/delegation/tool-mapping.md` | §8 Limits: "Wall-time budget: none" stays (D4); "Survive the lead dying" points here. §9: note that `--settings` on the lead is a launch default, not the deferred "per-task settings files" |
| 8 | `/Users/localadmin/Work/mine/harlo/docs/delegation/target-system.md` | Ralph lines 141, 151: point to this doc (self-handoff, not wrapper) |

---

## 5. Verification plan

Order matters: V0 gates D2; V1 tells whether D10's hook trigger already fires. V4, V5 and V6 need a handoff at every boundary: launch the first scratch lead with `CONTEXT_HANDOFF_TOKENS=1` in its `env` (next to `HARLO_LEAD=`), so `context-used.sh` always says full (D14); successors inherit the value through the handoff launch line. All scratch runs from a scratch hc terminal with a scratch task folder; `hc kill` / `hc rm` every terminal started and remove the scratch folder after each test.

| # | Proves | How | Pass when |
|---|---|---|---|
| T | `classify` logic, the gate, the leftover and done guards | `bash run-tests.sh` | `PASS` for `test-delegation-watch.sh`, `test-handoff-gate.sh` (cap hit, cap not hit, no progress, `continued (user)` reset, non-lead `hc run` ignored), `test-lead-hooks.sh`, `test-close-done-leads.sh` (done vs paused vs unfinished) |
| V0 | `--settings` beats his user setting (U7) | Scratch lead with `--settings '{"autoCompactEnabled":true}' --autocompact 100000` and a /goal; feed it past 100k | compact_boundary with `trigger: auto` in the jsonl |
| V1 | hc notes on failure and the A4 status word (U1, U12) | (a) Force "Prompt is too long" with auto-compact off. (b) Make a /goal pause without exit (goal answered without tool use for several turns, or a Stop hook ending the turn). `hc get <t> --json` after each | Record `.status.state` for each. Pass (a) if an hc note lands in the watcher terminal (the parent) and none in his session. (The blocked and stopped rows these fed were removed from the state table on 2026-12-06; 3.6) |
| V2 | Superseded 2026-12-06: no stall nudge exists; /goal keeps a stopped lead going (D12). A lead that stays idle with no file change gets the stalled ping (state row 4) | n/a | n/a |
| V3 | **Forced spinning** (state row 4, hung) + compaction re-read (D5, U2) | Lead whose researcher runs `sleep` longer than `SPIN_MIN=2`; second run with `--autocompact 100000` and a long goal | "no progress:" ping once; after compaction a visible Read of task.md, goal still active |
| V4 | **Forced handoff, leftover kill** (3.3, D12) | Scratch task with two tiny phases, lead launched with `--settings <lead-settings.json>` | Old lead ends its turn (/goal handed-off exit) and is closed by the successor's SessionStart hook (`lead-hooks.sh start`); then exactly one live lead (`hc ls --label task=<id> --label role=lead`); successor named `t-<id>-1`; parent of both leads = `delegation-watch` (`hc get --json`); watcher live before the first lead started; task.md Iteration 1/8, Lead and Handoffs row match; the exit note lands in the watcher terminal and **no hc note reaches the ping terminal (his session)** during the handoff |
| V4b | Watcher crash (`--outlive-parent` on leads) | Scratch task with a live lead; `hc kill delegation-watch` | Lead stays live; no hc note reaches his session (the watcher has no parent); the next /delegate or handoff restarts the watcher |
| V5 | **Forced iteration cap, gate block** (3.5) | Same as V4 with cap 2 and 4 tiny phases, or a scratch lead already at its cap | Lead stops at the cap with a need-you "continue / stop?"; Status: paused; no third lead. If the lead tries the launch anyway, `handoff-gate.sh` blocks the `hc run` (its block reason quoted in the lead's conversation). (The earlier "watcher pings cap:" half is superseded: the watcher no longer checks the cap) |
| V6 | No-progress rule | Scratch task whose phases add no findings; then a meeting-only phase; then "continue" | Need-you after the 2nd unchanged handoff row (or `handoff-gate.sh` blocks that launch); a meeting-only phase (meeting.md changed) does not ping; after "continue" a `continued (user)` row is appended and the next equal row does not ping |
| V7 | Status every step (D6) | Next real /delegate run | Status `Updated:` changes after each subagent result in the task.md history |
| V8 | Usage-limit path (U5) | Cannot be forced cheaply. Passive on the first real limit | Auto-continue fired, or a blocked note landed |
| V9 | **Done-lead close** (D12) | Scratch done task and scratch unfinished task, each with a live `role=lead` terminal; pipe a UserPromptSubmit payload (`{"hook_event_name":"UserPromptSubmit","prompt":"done: <id> ..."}`) into `close-done-leads.sh` for each; then a SessionEnd payload (no kill) | `hc ls` before and after: the done task's lead is gone; the unfinished (and a paused) task's lead stays live |
| V10 | **Dead ping** (3.6 row 2) | Scratch task with a live lead, watcher with a short `CHECK_EVERY_MIN`; `hc kill` the lead | One `dead: <id>, last Status: ... Restart: ...` ping in the ping terminal after the 2nd check; no repeat |

---

## 6. Deferred, with triggers

| Item | Trigger |
|---|---|
| StopFailure ping hook (`agent_type=lead`, hc send + Status sed) | The watcher misses a stall once |
| SessionStart `compact\|clear` re-inject hook | A lead loses track after compaction in 2+ tasks |
| Usage-limit handling (weekly reset) | A limit is hit at all |

---

## 7. Open questions

1. **Doc correction in problem-space.md.** P2 says "context exhausted in 6a0ffc12"; it was a manual compaction at 506k. P2 and P10 also miss a8a94999 (6h silent death) and the auto-compact-off setting.
   **Rec:** fix the 6a0ffc12 line and add both as evidence under P2 and P10. Docs only, reversible.

---

## Open polish (carried over, not applied)

| # | Finding | Rec |
|---|---|---|
| P3 | D5 is partly native: after compaction Claude Code re-reads up to 5 recently modified files (under 5k tokens each), so task.md likely comes back on its own | Skip; the lead.md line costs nothing |
| P7 | Usage-limit details: the wrap-up allowance past the 5h limit counts toward the weekly limit; auto-continue still stops on permission prompts (the lead's Notification hook pings "blocked:" on a permission prompt, 3.6) | Skip |
| P9 | problem-space and earlier drafts described SessionStart as "herdr and a nudge"; it is herdr-agent-state.sh, headline.sh and the Orca hook. Corrected in §2 here | Skip elsewhere |

---

## Details

- **Docs used:** code.claude.com/docs/en/ settings-reference (autocompactenabled, autocontinueatusagelimit), errors (prompt-is-too-long, session limit, automatic retries), goal, context-window (what survives compaction), model-config (auto-compact window, 1M default), hooks (sessionstart, precompact, stopfailure), interactive-mode (usage-limit wait), sub-agents, cli-reference.
- **hc facts used:** `hc run --help` (`--name` unique among live terminals, 1-32 of `a-z 0-9 - _`; `--parent`; `--outlive-parent`), `hc schema` (terminal `.state` live/finished; `.status.state` idle/working/done/blocked/error, null if never reported).
- **Harness files:** `/Users/localadmin/Work/mine/harlo/agents/lead.md`, `/Users/localadmin/Work/mine/harlo/agents/researcher.md`, `/Users/localadmin/Work/mine/harlo/skills/delegate/SKILL.md`, `/Users/localadmin/Work/mine/harlo/skills/delegate/task-template.md`, `/Users/localadmin/Work/mine/harlo/docs/delegation/target-system.md`, `/Users/localadmin/Work/mine/harlo/docs/delegation/tool-mapping.md`, `/Users/localadmin/Work/mine/harlo/run-tests.sh`.
- **Not covered:** subagent-level context failures (subagent transcripts were excluded from the error scan), the full count of /clear uses, the 8 bare "resume" messages with unknown cause.
