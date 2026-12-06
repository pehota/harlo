# Long-running delegated tasks: context freshness, stalls, exit conditions

Design doc. **Decided 2026-12-03/04, final; D14 (handoff only when the context is full) added 2026-12-05.** Scope: Claude Code + hc only. The lead runs in its own hc terminal on the laptop (sleep disabled, no remote box). Steer first (lead.md), fence only where evidence exists (the watcher, from a8a94999).

---

## 1. TL;DR

1. **Fresh context = Ralph loop by self-handoff when the context is full.** At each phase boundary the lead updates task.md and measures its context (`context-used.sh`). Below the threshold (150k tokens) it carries on into the next phase; at or above it, or when the check fails, it launches a fresh copy of itself in a new hc terminal and ends its turn; the watcher closes the old terminal. task.md is the only memory. No wrapper script; every lead stays interactive and steerable in hc.
2. **Auto-compact ON for leads only** (launch-line `--settings`), as a safety net for one huge phase. His own sessions keep it off.
3. **Status at every step.** The lead rewrites `Status:` after each subagent result, meeting turn and handoff, so the board shows what it is doing now.
4. **One small bash watcher** (`delegation-watch`, the first code in the harness) catches silent stalls: nudge once, then ping him. It also pings on "working but no file changed for 30 min". It is the parent of every lead (`--parent delegation-watch`), so hc's per-handoff exit notes land in its terminal, not his session. His session gets only done / need-you / stalled pings. It also owns lead lifecycle: only the current lead of an unfinished task stays alive (D12).
5. **Exit conditions:** 8 handoffs per task, or 2 handoffs in a row with no progress, then a need-you ping "continue / stop?".
6. **Dropped:** `--resume`, time budget. **Not built:** anything for usage limits (0 hits in 571 transcripts).

```
 plan ──► research ──► meeting ──► report ──► verify ──► done ping
  │  ▲      │  ▲         │  ▲        │  ▲       │
  └──┘      └──┘         └──┘        └──┘       └─ an arrow = new lead, fresh context,
 lead 0   lead 1       lead 2      lead 3    lead 4      when context-used.sh says full (or fails);
                                                         else the same lead goes on (task.md carries everything)

 delegation-watch (every 5 min) ──► stopped? nudge, then ping │ spinning? ping │ over cap? ping
 delegation-watch = parent of every lead: hc exit/blocked/error notes ──► watcher terminal (ignored)
 his session receives only: done / need-you / stalled pings (hc send to the Ping target)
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
| A4 Silent stall, goal still set | goal.md documents states where the goal stays set, nothing errors or exits, and the lead sits idle: (a) pause after 3 automatic retries (the overnight network loss above); (b) "Goal paused" on an API rate limit or a hook that ended the turn; (c) "no tool use for several turns in a row": the loop returns control with the goal still set. Idle check-ins for background subagents are capped at 3 per goal between prompts, then pause | Not yet observed in a lead | Same outcome as a8a94999: idle, nobody knows. Only an outside observer (the watcher) catches it, because the lead takes no turn |
| No restore on hooks | SessionStart runs herdr-agent-state.sh, the claude-weekly headline.sh and the Orca hook; PostCompact runs only the Orca hook. Nothing re-injects a brief (`settings.json:76-95, 197-207`) | n/a | After /clear or compaction, nothing brings task state back |

**Long sessions are the norm:** 33 of 205 sessions lasted 24h or more and 6 lasted 7 days or more. Wall-clock span is not active time: 2cbbb722 had 5 messages over 13.6 days. Delegated lead runs so far: 1-10 min, peak 60k-203k tokens.

### (B) Session and usage limits

| Failure mode | Evidence | Frequency | What breaks |
|---|---|---|---|
| 5h or weekly usage limit hit mid-run | **None.** 0 usage-limit, 429 or overloaded errors in 571 main transcripts. A grep for "You've hit your limit" or "usage limit reached" matched nothing | 0 | Not a pain point |
| Limit is account-wide | Docs: session and weekly limits are shared across models and with subagents | n/a | If a lead hits a limit, his own session hits it too, so he sees the banner himself |
| 5h limit | Docs: an interactive session auto-continues at reset (max 3 continuations); /goal pauses, not clears | n/a | Covered natively |
| Weekly limit (reset more than 24h away) | Docs: auto-continue does not start; the usage-limit options menu opens | 0 | Lead sits blocked; the watcher's "stopped" rule catches it |

### Unknowns still open

| # | Unknown | Settled by |
|---|---|---|
| U1 | Does Claude Code report OSC 7501 `error`/`blocked` on "Prompt is too long", a usage limit or a paused goal? If yes, hc's note lands in the watcher terminal (the lead's parent) and is ignored; the watcher catches it by polling `hc get` (state row 3) | V1 |
| U2 | Does /goal survive a *successful* auto-compaction? Docs: cleared only when auto-compaction could not clear the overflow, so probably yes | V3 |
| U5 | Does the hc pty count as interactive for usage-limit auto-continue? Inferred yes (no `--bg`/`-p` on claude) | Passive, first real limit |
| U6 | Do subagents auto-compact when the user setting is off? | Passive |
| U7 | Does `--settings '{"autoCompactEnabled":true}'` beat the user setting and the `~/.claude.json:7` copy? Docs precedence says CLI beats user; untested | **V0, gates decision 2** |
| U10 | How a lead behaves past 1h: no delegated run has lasted more than 10 min | First long real run |
| U11 | Moot (D12): the lead no longer kills itself; the watcher closes leftover leads with `hc kill <name>` | n/a |
| U12 | What `.status.state` hc shows for a lead whose /goal paused (A4): `idle`, `done`, or null | V1 |

U9 (1M window) is settled: model-config.md, Opus 4.7+ runs 1M by default. U8 (can a lead see its own context size) is settled: yes, from its own transcript (D14).

---

## 3. Decided design

### 3.1 Decisions (final)

| # | Decision | Why |
|---|---|---|
| D1 | Context freshness = **Ralph loop by self-handoff at phase boundaries** (plan → research → meeting → report → verify), only when the context is full (D14) | Only a fresh context fixes rot (A2). Phase boundaries are where task.md is complete anyway |
| D2 | **Auto-compact ON for leads only**, via the launch line `--settings '{"autoCompactEnabled":true}'`. His sessions keep global off (deliberate) | Safety net for one huge phase; stops the a8a94999 death |
| D3 | **`--resume` dropped.** task.md keeps a ready restart line instead | Resuming a full or dead context buys nothing; task.md is the record |
| D4 | **Time budget dropped** | An arbitrary block, not visibility or control |
| D5 | Lead **re-reads task.md after any compaction** before continuing | Compaction summary may drop task state |
| D6 | Lead updates **`Status:` at every step** (each subagent result, meeting turn, handoff). Time from `date` | Board shows what it does now, not only the phase |
| D7 | **Stall watcher**: one bash script in its own hc terminal `delegation-watch` | Evidence a8a94999 (6h silent). A stalled lead takes no turn, so only an outside observer catches it |
| D8 | **Exit conditions**: cap 8 handoffs, no-progress = 2 handoffs in a row; then need-you "continue / stop?". Lead.md steers, watcher fences | Ralph loops need a stop; no runaway |
| D9 | **Usage limits: build nothing** | 0 hits in 571 transcripts; native auto-continue at the 5h reset |
| D10 | **Deferred with triggers**: StopFailure ping hook, SessionStart re-inject hook | No evidence yet |
| D11 | **Every lead is launched with `--parent delegation-watch`** (first lead, each successor, any restart); `--outlive-parent` stays on every lead | hc types blocked/error/exit notes into the parent. With his session as parent, each planned handoff exit (up to 8 per task) would land in his conversation, mid-turn. With the watcher as parent they go to the watcher terminal and are ignored. The watcher already detects dead/stuck leads by polling `hc get` and pings him once with the Restart line. His session receives only done / need-you / stalled pings (sent by the lead or watcher via `hc send` to the `Ping:` terminal) |
| D12 | **Close rule: only the current lead of an unfinished task stays alive.** The watcher closes (`hc kill`) every other live terminal labelled `task=<id> role=lead` (handoff leftovers, duplicates) at its next check, and all of a done task's leads `CLOSE_AFTER_DONE_MIN` (10) after it first saw `Status: done`. If the lead named in `Lead:` is not live, it closes nothing. The lead no longer kills itself: after the handoff (or the done ping) it ends its turn | A real run left done and handed-off lead terminals open. The watcher is the parent of every lead, so it owns their lifecycle with one rule. Never closing while `Lead:` is not live keeps the last lead that might carry the task and the handoff window (Lead: written before the successor launches) safe. The label filter limits kills to harness-launched leads |
| D13 | **Lead identity = `HARLO_LEAD`**, set on the launch command only (`env HARLO_LEAD=<name> claude ...`, never exported). The lead compares it with `Lead:` and uses it wherever it means "me" | `$HC_TERMINAL_ID` is an hc address (e.g. `t39`), not the name in `Lead:`, so the identity check never matched cleanly. Several leads run in parallel, so identity must be per process, not per shell. hc accepts a name wherever it takes an address |
| D14 | **Handoff only when the context is full.** At a phase boundary the lead runs `context-used.sh <lead cwd>` (research: the task folder; build: its worktree): exit 0 (below `CONTEXT_HANDOFF_TOKENS`, default 150000) carries on into the next phase in the same lead, with no Handoffs row and no Iteration change; exit 1 (at or above) or 2 (cannot measure) hands off. Auto-compact (D2) stays the net inside a phase | A handoff at every boundary cost a new lead per phase even for small tasks (runs peaked at 60k-203k tokens). The lead's own transcript shows its context size (U8). A failed measurement hands off: it costs one handoff, never a bloated lead. Subagent work does not fill the lead's context, only their reports do |

### 3.2 Names and the launch line

**Rule: the lead terminal is `t-<id>` for the first lead, `t-<id>-<n>` after handoff n** (n = 1..8, the new `Iteration` value).

Why a suffix, not reuse: `hc run --name` must be unique among *live* terminals, and the old lead launches its successor *before* it exits. `t-<id>` is still taken at that moment. Reuse would need the old lead to exit first, and then nobody is left to launch the successor.

Length: hc names are max 32 chars. `t-` (2) + `r-MMDD-` (7) + slug + collision `-N` (2) + handoff `-N` (2). **Slug max drops from 21 to 19.**

**One goal text for every lead.** goal.txt is a fixed text, the same for every task and iteration: it tells the lead to start or continue from task.md and to meet the task's Done when and every Done means row. The first launch, every handoff and every restart use the same file. The /goal evaluator reads only the conversation, never task.md, so every lead quotes Done when and the Done means rows into its conversation right after reading task.md (and again after a compaction re-read); the evaluator judges against those quotes.

**Launch line** (research; first lead, handoff and restart differ only in the name, which appears in `--name` and in `HARLO_LEAD=`; the Restart line and so every handoff line also pass the threshold on, below, the first launch leaves it out; a build launch, its Restart line and every handoff line also carry the git push fence in `env`: `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=<skill dir>/git-hooks`, [build-tasks.md §11 q1](build-tasks.md). A build line differs in `type=build`, `--cwd ~/.harlo/delegations/<id>/worktree` and `--add-dir=$HOME/.harlo/delegations/<id>` after the `--settings` argument, [build-tasks.md §7](build-tasks.md)):

```
hc run --bg --outlive-parent --parent delegation-watch \
  --name <t-<id> | t-<id>-<n>> \
  --label task=<id> --label role=lead --label type=research \
  --cwd ~/.harlo/delegations/<id> \
  env HARLO_LEAD=<t-<id> | t-<id>-<n>> \
  claude --agent lead --settings '{"autoCompactEnabled":true}' \
  "$(cat ~/.harlo/delegations/<id>/goal.txt)"
```

| Flag | Why |
|---|---|
| `--parent delegation-watch` | Without it a successor's parent is the old lead, which exits. hc types blocked/error/exit notes into the parent: parent = his session would put every planned handoff exit (up to 8 per task) into his conversation mid-turn. Parent = watcher: notes go to the watcher terminal and are ignored. Same value for first lead, successor and restart. The watcher must be live before the launch (3.6) |
| `--outlive-parent` | Children end with their parent unless this is set. Keep it on every lead: it survives his session ending **and a watcher crash** |
| `--label task=<id>` | Every lead of a task carries it; `hc ls --label task=<id>` lists the chain |
| `--settings ...` | D2. Leads only |
| `CONTEXT_HANDOFF_TOKENS="${CONTEXT_HANDOFF_TOKENS:-150000}"` | Restart line only (so every successor's launch, since the Restart line is its one source), in the same `env`. hc run does not pass the caller's env, so this carries a lowered threshold (D14, scratch tests) from lead to successor; unset, it stays 150000. The first launch leaves it out (default) |
| `--cwd` | Research: the task folder. Build: the repo's worktree in the task folder, so Claude Code loads the repo's settings, hooks, skills, agents, CLAUDE.md and `.mcp.json` for the lead and its subagents |
| `--add-dir=$HOME/.harlo/delegations/<id>` | Build only: access to task.md and scratch files outside the cwd. Keep the `=` form: after `--add-dir <dir>` the prompt is swallowed as a second dir |
| `env HARLO_LEAD=<name>` | D13. The lead's own name, for its process only (not exported), so parallel leads never mix |

His terminal is not the parent of any lead. The ping target (`Ping:` in task.md, `$HC_TERMINAL_ID` of the session that ran /delegate) is only the `hc send` destination for done / need-you / stalled pings.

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
 │ phase done ─► context-used.sh         │
 │   below threshold ─► next phase, same │
 │   lead; full or failed ─► self-handoff│
 └───────────────────────────────────────┘
   ▼
 ┌─ lead t-<id>-1 (fresh context) ───────┐
 │ read task.md ─► phase "research" ...  │   compaction inside a phase?
 │ phase done, full ─► self-handoff      │   ─► auto-compact ─► re-read task.md ─► go on
 └───────────────────────────────────────┘
   ▼   ... a new lead only when context-used.sh says full (or fails) ...
 ┌─ lead t-<id>-4 ───────────────────────┐
 │ verify ─► refuter PASS ─► Status: done│
 │ done ping ─► idle; closed after grace │
 └───────────────────────────────────────┘
```

**Handoff trigger** (`skills/delegate/context-used.sh <lead cwd>`). Claude Code writes each session's transcript to `~/.claude/projects/<slug>/<session id>.jsonl`, slug = the session's cwd with every `/` and `.` (any non-alphanumeric char) replaced by `-`. A research lead's cwd is its task dir, a build lead's is the worktree `<task dir>/worktree` (pass that path: with the task dir a build lead gets exit 2), and each lead is a new session, so the newest top-level `*.jsonl` there is the current lead; subagents write into per-session subdirs. Context = `input_tokens + cache_read_input_tokens + cache_creation_input_tokens` of the last assistant line with a `message.usage` block (missing keys count 0). The script needs only the path, not the folder. It prints `context: <n> tokens (threshold <t>)` and exits 0 when n < t, 1 when n >= t, 2 when the project dir, a jsonl or a usage number is missing (reason on stderr). The lead quotes the line.

| Config | Default | Meaning |
|---|---|---|
| `CONTEXT_HANDOFF_TOKENS` | 150000 | Hand off at or above this; must be a number (else exit 2) |
| `CLAUDE_PROJECTS_DIR` | `~/.claude/projects` | Where the transcripts are (tests point it at fixtures) |

Fewer handoffs mean fewer Handoffs rows, so the no-progress check (3.5) fires less; it still runs whenever a handoff happens, and the iteration cap is unchanged.

**Self-handoff, in order** (lead.md), when the trigger says full or fails:

| Step | Action | On failure |
|---|---|---|
| 0 | Phase done: write the phase result to task.md, run `context-used.sh`, quote its line. Exit 0: go on into the next phase, no handoff, no Handoffs row | Exit 2: hand off (steps 1-5) |
| 1 | Check exit conditions (3.5). If either fires: need-you ping "continue / stop?", Status: paused, end turn. No handoff | n/a |
| 2 | Append a row to `## Handoffs`: n, time, phase done, Findings count ([cN] total), `shasum` of report.md (or `-`), `shasum` of meeting.md (or `-`) | n/a |
| 3 | In task.md: `Iteration: n/cap`, `Lead: t-<id>-<n>`, `Status: <next phase> \| Now: handoff to t-<id>-<n> \| ...`, copy the Restart line (it is step 4's launch line), then rewrite it in task.md with the new name (in `--name` and `HARLO_LEAD=`) | n/a |
| 4 | Run the Restart line copied in step 3, unchanged: it carries the whole launch (name `t-<id>-<n>`, `--parent delegation-watch`, `--outlive-parent`, `--cwd`, and for a build `--add-dir`) | Revert Lead, Iteration and the Restart line, need-you ping with the hc error, Status: paused. **Do not end the turn** |
| 5 | `hc get t-<id>-<n> --json`: `.state == "live"`, then end the turn. The watcher closes the old terminal at its next check (D12) | Same as step 4 |

Step 3 runs before the launch so task.md never names a dead lead while a live one works: the watcher reads `Lead:`.

**Restart line** (task.md, always ready, for him or /delegate after a dead-lead ping; the one source of a successor's launch, research or build): the launch line with the name in `Lead:` +1 suffix (in `--name` and `HARLO_LEAD=`), so it never collides with a live or just-finished terminal.

### 3.4 Lead behaviour changes (steer)

| Rule | Text in lead.md (meaning) |
|---|---|
| Start | First step of every lead: read task.md fully. It is the only memory. Then quote Done when and every Done means row (the /goal evaluator reads only the conversation). Your name is `$HARLO_LEAD`; it must match `Lead:`. If `Lead:` names another live terminal, another lead owns the task: do not work, end the turn (the watcher closes this terminal) |
| Own name | Every `t-<id>` in lead.md that means "me" is `$HARLO_LEAD` (D13): `hc label`, the need-you `reply:` line, the re-arm `hc send`, the restart takeover suffix. Empty (launched by hand): the name from `hc get "$HC_TERMINAL_ID" --json` `.name` |
| Status every step | `Status: <phase> \| Now: <what I am doing> \| Next: ... \| Blocked on: ... \| Updated: <date>` after each subagent result, meeting turn, handoff and phase change |
| Compaction | Saw a "continued from a previous conversation" summary, or unsure where you are: re-read task.md before the next step |
| Handoff | At each phase boundary: `context-used.sh`; self-handoff (3.3) on exit 1 or 2, else carry on. Not after done or paused |
| Exit conditions | 3.5, checked before every handoff |

### 3.5 Exit conditions

| Condition | Rule | Steer (lead.md) | Fence (watcher) |
|---|---|---|---|
| Iteration cap | `Iteration: n/cap`, cap default 8, or the cap his /delegate words name; raised later by his "continue". A lead with n == cap must not hand off | Need-you "continue / stop?" with what is stuck, Status: paused | n > cap ⇒ ping him |
| No progress | Last 2 rows of `## Handoffs` after the last `continued (his)` row equal in Findings count, report.md hash and meeting.md hash (2 handoffs that changed none). A meeting phase adds no [cN] but changes meeting.md, so it counts as progress | Same ping, before the handoff | Same check on the table ⇒ ping him |
| Review rounds | Max 2 refuter review-fix rounds (existing) | Existing lead.md Done rule | n/a |
| Stall | 1 nudge per stall episode, then ping (3.6) | n/a | Watcher |

**"stop" from him** = the lead sets `Status: done | Now: stopped by him` (the /goal stopped exit); the watcher skips the task and closes its leads after `CLOSE_AFTER_DONE_MIN`. **"continue" from him** = he raises the cap (`Iteration: n/new cap`), clears the no-progress check by answering, or runs the Restart line for a lead that sat at the cap (the restarted lead's suffix k is above the cap, so it sets `Iteration: k/k` and appends a `continued (his)` row, so neither a cap nor a no-progress ping fires for his own restart); the lead re-arms per the existing "Need him" rule. After a no-progress ping the lead also appends `| - | <time> | continued (his) | - | - | - |` to `## Handoffs`. Both the lead and the watcher count only rows after the last such row, so the next equal row does not ping him again at once; it takes 2 more equal rows.

### 3.6 Watcher `delegation-watch`

**Lifecycle:** /delegate starts it **before launching the lead**, if `hc get delegation-watch --json` is not live, and waits until `.state` is `live`. It runs in its own hc terminal started with `--no-parent` (from /delegate or a lead handoff it would otherwise be a child of his session or of a lead): no hc note from the watcher, exit or crash, reaches him. A dead watcher is restarted by the next /delegate or the next lead handoff. It is the parent of every lead. Children end with their parent unless `--outlive-parent`; leads carry that flag, so a watcher crash does not kill them. Until a restart, leads run unwatched. Between checks it reads and discards its terminal input (`read -t`, not `sleep`), so hc notes typed into it never fill the pty input.

**Exit-when-idle applies only when no task is active and no close is pending.** Active = a task folder with a `Lead:` and Status not done/paused. Close pending = a done task whose lead terminals are still live inside `CLOSE_AFTER_DONE_MIN`; the watcher stays up to close them. The watcher must not exit while any such lead is live. A paused lead still idle survives the watcher's exit through `--outlive-parent`. When his answer resumes a paused task, the lead first checks the watcher is live and restarts it as in handoff step 4 (it exits while every task is paused).

**Config block** (top of the script, one place):

| Name | Default | Meaning |
|---|---|---|
| `CHECK_EVERY_MIN` | 5 | Loop interval |
| `NUDGE_AFTER_CHECKS` | 1 | Idle checks before the nudge |
| `PING_AFTER_NUDGE_MIN` | 10 | Still stopped this long after the nudge ⇒ ping |
| `SPIN_MIN` | 30 | Working but no file in the folder changed for this long ⇒ ping. Covers one long subagent call |
| `DEFAULT_CAP` | 8 | Used when task.md has no `Iteration:` line |
| `CLOSE_AFTER_DONE_MIN` | 10 | Grace before a done task's lead terminals are closed: time to read the done ping or look at the terminal |

**Inputs per task folder** (only folders under `~/.harlo/delegations/` that contain task.md; `.watch/` and `.dod/` are skipped by that rule):

| Input | Source |
|---|---|
| Status word | First word after `Status:` in task.md |
| Lead name, ping target | `Lead:` and `Ping:` in task.md |
| Terminal state | `hc get <lead> --json` `.state`: `live` / `finished` / missing |
| Program state | same, `.status.state`: `idle` / `working` / `done` / `blocked` / `error` / null |
| Recent progress | `find <folder> -type f -mmin -$SPIN_MIN` non-empty (macOS has no `stat -c`) |
| Iteration, Handoffs | `Iteration:` line, last 2 rows of `## Handoffs` |
| Live lead terminals | `hc ls --json --label task=<id> --label role=lead`, names with `.state == "live"` (close rule) |
| Nudged-at | `~/.harlo/delegations/.watch/<id>.nudged` (epoch), `.pinged` (episode marker), `.idle` and `.dead` (consecutive stopped / dead checks), `.lead` (last seen `Lead:`; a change, handoff or his restart, clears `.pinged`/`.idle`/`.nudged`/`.dead` so a restart past the cap is watched as a new episode), `.done` (epoch of the first check that saw Status done; removed when not done, kept by skip) |

**State table** (first matching row wins):

| # | State | Condition | Action | Then |
|---|---|---|---|---|
| 1 | skip | Status `done` or `paused`, or no `Lead:` | nothing; clear `.watch/<id>.*` except `.done` | not counted as "left to watch" |
| 2 | dead | `.state` finished or missing on 2 consecutive checks (`.dead`; 1 can be the handoff window or a one-off empty `hc get`), Status not done/paused | ping: `"dead: <id>, last Status: <line>. Restart: <command>"`, the command read from the `## Restart` section of task.md (`no Restart line in task.md` if absent) | once per episode (`.pinged`) |
| 3 | blocked / error | `.status.state` blocked or error | ping: `"blocked: <id>, last Status: <line>"`. hc's own note goes to the watcher terminal (the parent) and is ignored | once per episode |
| 4 | stopped, first | `.status.state` idle, done or null, no `.nudged` | `hc send <lead> "Continue from task.md; if blocked, send need-you."`; write `.nudged` | nudge once per episode |
| 5 | stopped, after nudge | same, `.nudged` older than `PING_AFTER_NUDGE_MIN` | ping: `"stalled: <id>, last Status: <line>"` | once per episode |
| 6 | over cap / no progress | Iteration n > cap, or last 2 Handoffs rows after the last `continued (his)` row equal (findings, report hash, meeting hash), and Status not paused | ping: `"cap: <id> at <n>/<cap>"` or `"no progress: <id>, 2 handoffs without new findings"` | once per episode |
| 7 | spinning | `.status.state` working, no file changed in `SPIN_MIN` | ping: `"no progress: <id>, last Status: <line>"` | once per episode |
| 8 | healthy | `.status.state` working, recent file change | clear `.nudged`/`.pinged` (episode over) | n/a |

All pings: `hc send <Ping target> "<text>"`. Episode = from the first non-healthy check until the next healthy one.

**Close step** (D12, every task with a task.md, after the state-table action and independent of it): stamp or clear `.done`, list the live lead terminals, then `hc kill` each name the pure `close_targets <status> <lead> <done_min> <name>...` prints:

| Status | `Lead:` among the live names | Closed |
|---|---|---|
| done | any | all, once `.done` is `CLOSE_AFTER_DONE_MIN` old; none before |
| not done (incl. paused) | yes | every name except `Lead:` (handoff leftovers, duplicates) |
| not done (incl. paused) | no, or no `Lead:` | none: never the last lead that might carry the task |

Each close is logged in the watcher terminal; a failed `hc kill` goes to stderr. The pure `close_pending` keeps the watcher alive while a done task's leads wait out the grace.

**Shape** (his "bash first, pure functions" style):

```
main loop (impure)          pure                         impure
read_task <dir>  ──► facts ──► classify <facts> ──► action ──► act <action>
hc get --json                (no I/O; state table above)      hc send / .watch files
hc ls --json ──► names ──► close_targets (pure) ──► names ──► hc kill (close step)
```

`classify` takes plain values and prints one action word (`skip|dead|ping-blocked|nudge|ping-stalled|ping-cap|ping-noprog|ping-spin|clear|none`). The script runs `main` only when executed, not when sourced, so the test file can source it and drive `classify` with a case table (one case per row above, plus null status and missing Iteration).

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
| T | `classify` logic | `bash run-tests.sh` | `PASS test-delegation-watch.sh` |
| V0 | `--settings` beats his user setting (U7) | Scratch lead with `--settings '{"autoCompactEnabled":true}' --autocompact 100000` and a /goal; feed it past 100k | compact_boundary with `trigger: auto` in the jsonl |
| V1 | hc notes on failure and the A4 status word (U1, U12) | (a) Force "Prompt is too long" with auto-compact off. (b) Make a /goal pause without exit (goal answered without tool use for several turns, or a Stop hook ending the turn). `hc get <t> --json` after each | Record `.status.state` for each. Pass (a) if an hc note lands in the watcher terminal (the parent) and none in his session; it feeds row 3. (b) feeds row 4 of the state table |
| V2 | **Forced stall** (rows 4-5) | Scratch task, lead with a /goal that ends its turn and idles (e.g. "write Status: research, then wait for my reply"); watcher with `CHECK_EVERY_MIN=1`, `PING_AFTER_NUDGE_MIN=2` | One nudge in the lead terminal; one "stalled:" ping in the ping terminal ~2 min later; no repeat |
| V3 | **Forced spinning** (row 7) + compaction re-read (D5, U2) | Lead whose researcher runs `sleep` longer than `SPIN_MIN=2`; second run with `--autocompact 100000` and a long goal | "no progress:" ping once; after compaction a visible Read of task.md, goal still active |
| V4 | **Forced handoff** (3.3, D12) | Scratch task with two tiny phases | Old lead ends its turn (/goal handed-off exit) and is closed at the next watcher check; then exactly one live lead (`hc ls --label task=<id>`); successor named `t-<id>-1`; parent of both leads = `delegation-watch` (`hc get --json`); watcher live before the first lead started; task.md Iteration 1/8, Lead and Handoffs row match; the exit note lands in the watcher terminal and **no hc note reaches the ping terminal (his session)** during the handoff |
| V4b | Watcher crash (`--outlive-parent` on leads) | Scratch task with a live lead; `hc kill delegation-watch` | Lead stays live; no hc note reaches his session (the watcher has no parent); the next /delegate or handoff restarts the watcher |
| V5 | **Forced iteration cap** (3.5) | Same as V4 with cap 2 and 4 tiny phases | Lead stops after handoff 2 with a need-you "continue / stop?"; Status: paused; no third lead. Then edit task.md to 3/2 on a live lead: watcher pings "cap:" |
| V6 | No-progress rule | Scratch task whose phases add no findings; then a meeting-only phase; then "continue" | Need-you after the 2nd unchanged handoff row; a meeting-only phase (meeting.md changed) does not ping; after "continue" a `continued (his)` row is appended and the next equal row does not ping |
| V7 | Status every step (D6) | Next real /delegate run | Status `Updated:` changes after each subagent result in the task.md history |
| V8 | Usage-limit path (U5) | Cannot be forced cheaply. Passive on the first real limit | Auto-continue fired, or a blocked note landed |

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
| P7 | Usage-limit details: the wrap-up allowance past the 5h limit counts toward the weekly limit; auto-continue still stops on permission prompts (covered only if hc reports that as blocked, V1) | Skip |
| P9 | problem-space and earlier drafts described SessionStart as "herdr and a nudge"; it is herdr-agent-state.sh, headline.sh and the Orca hook. Corrected in §2 here | Skip elsewhere |

---

## Details

- **Docs used:** code.claude.com/docs/en/ settings-reference (autocompactenabled, autocontinueatusagelimit), errors (prompt-is-too-long, session limit, automatic retries), goal, context-window (what survives compaction), model-config (auto-compact window, 1M default), hooks (sessionstart, precompact, stopfailure), interactive-mode (usage-limit wait), sub-agents, cli-reference.
- **hc facts used:** `hc run --help` (`--name` unique among live terminals, 1-32 of `a-z 0-9 - _`; `--parent`; `--outlive-parent`), `hc schema` (terminal `.state` live/finished; `.status.state` idle/working/done/blocked/error, null if never reported).
- **Harness files:** `/Users/localadmin/Work/mine/harlo/agents/lead.md`, `/Users/localadmin/Work/mine/harlo/agents/researcher.md`, `/Users/localadmin/Work/mine/harlo/skills/delegate/SKILL.md`, `/Users/localadmin/Work/mine/harlo/skills/delegate/task-template.md`, `/Users/localadmin/Work/mine/harlo/docs/delegation/target-system.md`, `/Users/localadmin/Work/mine/harlo/docs/delegation/tool-mapping.md`, `/Users/localadmin/Work/mine/harlo/run-tests.sh`.
- **Not covered:** subagent-level context failures (subagent transcripts were excluded from the error scan), the full count of /clear uses, the 8 bare "resume" messages with unknown cause.
