# Run time and token cost: evidence log

Evidence collected per finished delegation, so that decisions on speed and token cost are made from several runs, not one.
**Status: collecting data. No decision made yet.** Add one section per analysed run; decide once the open questions below have evidence from several runs.

## Method

- Time: the run's `scorecard.md` (`phases`, `Gate runs`, `Status timeline`).
- Tokens: the per-role totals in `scorecard.md`, then per request from the transcripts (lead dir under `Transcripts` in the scorecard, subagents in `<session>/subagents/agent-*.jsonl`).
- Count each request once. Claude Code writes one transcript line per content block, and each line repeats the message's `usage`. Summing lines counted about 70% too much. Deduplicate by `message.id`; the result then matches `scorecard.sh` exactly.
- Per agent, record requests, cache reads, average and peak context (cache read + cache create + input of one request), and the context of the first request (the fixed overhead).

```python
# usage: python3 - <agent>.jsonl ...  -> per agent: requests, cache reads, context curve
import json, sys
for path in sys.argv[1:]:
    usage, order = {}, []
    for line in open(path):
        e = json.loads(line)
        if e.get("type") != "assistant": continue
        m = e["message"]
        if m["id"] not in usage: order.append(m["id"])
        usage[m["id"]] = m.get("usage", {})
    u = [usage[i] for i in order]
    ctx = [x.get("cache_read_input_tokens", 0) + x.get("cache_creation_input_tokens", 0) + x.get("input_tokens", 0) for x in u]
    print(path, len(u), sum(x.get("cache_read_input_tokens", 0) for x in u), ctx[0], max(ctx))
```

Lead requests by class (Q6). One `message.id` spans several transcript lines (one per content block): the script gathers all blocks of a message before classifying. Count the lead's main session file only, not `subagents/`; a run with two lead sessions (harlo-paused) has two files, so a run's requests are the sum.

- Request: one deduplicated `message.id`.
- Bookkeeping-only: every tool_use of the request writes only `task.md`, `findings.md` or a `verdict-*.md` (Edit or Write on those paths; a Bash that writes them by redirect, `sed -i` or a python rewrite, and otherwise runs only read-only commands: `cd`, `cat`, `grep`, `sed`, `date`, `ls`, `head`, `tail`, `wc`, `echo`, `printf`, read-only `git`, `python3`). `hc label` counts as bookkeeping (it writes only hc metadata) but does not make a request bookkeeping on its own: a task.md, findings.md or verdict write is required. A request that also runs `git commit`, `bash`, `run-checks`, a spawn or a ping is not bookkeeping-only. The lead in the batch used only Bash and Agent, never Edit or Write.
- Text-only: no tool_use (text and thinking only). Subset "after a background launch": the previous request had an Agent call (every Agent call of the batch returned async) or a tool call with `run_in_background`.
- More than one tool call: the request has two or more tool_use blocks.
- `--until <ISO timestamp>` counts only requests whose first line is at or before it, so a partial run can be recounted with the same cutoff.

```python
# usage: python3 - [--until <ISO timestamp>] <lead>.jsonl ...  -> per file and in total: requests, bookkeeping-only, text-only (after background launch), more than one tool call, last timestamp counted
import json, re, sys
args = sys.argv[1:]
until = None
if args[:1] == ["--until"]:
    until, args = args[1], args[2:]
BOOK = r"(task\.md|findings\.md|verdict-[\w-]+\.md)"
WRITE = [rf">>?\s*\S*{BOOK}", rf"sed\s+-i\S*\s.*{BOOK}", rf"open\([^)]*{BOOK}[^)]*['\"][wa]", rf"{BOOK}['\"]?\)?\.write_text", rf"task-field\.sh\s+set"]
READ_ONLY = {"cd", "cat", "grep", "sed", "printf", "echo", "date", "ls", "tail", "head", "wc", "set", "true", "python3", "for", "do", "done", "test", "["}
def bookkeeping_bash(cmd):
    if not any(re.search(w, cmd) for w in WRITE): return False
    stripped = re.sub(r"<<-?\s*'?(\w+)'?.*?\n\1\b", "", cmd, flags=re.S)  # heredoc bodies
    stripped = re.sub(r"'[^']*'|\"[^\"]*\"", "''", stripped, flags=re.S)   # quoted strings
    for st in re.split(r"[;&|\n]+", stripped):
        w = st.split()
        while w and ("=" in w[0].split("/")[0]): w = w[1:]   # VAR=value prefix
        if not w: continue
        if w[0] in (".", "source") or (w[0] in ("hc", "hc_leads") and "label" in w): continue  # hc label counts as bookkeeping
        if w[0] == "git" and w[1:2] and w[1] in ("status", "log", "diff", "rev-parse", "show", "branch", "merge-base"): continue  # read-only git
        if w[0] not in READ_ONLY: return False
    return not re.search(rf">>?\s*(?!/dev/null|&)(?!\S*{BOOK})\S", stripped)  # no other redirect target
def bookkeeping(uses):
    for u in uses:
        i = u["input"]
        if u["name"] in ("Edit", "Write"):
            if not re.search(BOOK + "$", i.get("file_path", "")): return False
        elif u["name"] != "Bash" or not bookkeeping_bash(i.get("command", "")): return False
    return True
def background(uses):
    return any(u["name"] == "Agent" or u["input"].get("run_in_background") for u in uses)  # every Agent call returned async in the batch
tot = [0] * 6
for path in args:
    blocks, order, ts = {}, [], {}
    for line in open(path):
        e = json.loads(line)
        if e.get("type") != "assistant" or e.get("isSidechain"): continue
        m = e["message"]
        if m["id"] not in blocks: order.append(m["id"]); ts[m["id"]] = e["timestamp"]
        blocks.setdefault(m["id"], []).extend(b for b in m["content"] if b["type"] == "tool_use")
    order = [i for i in order if until is None or ts[i] <= until]
    n = book = text = textbg = multi = 0
    prev_bg = False
    for i in order:
        uses = blocks[i]; n += 1
        if not uses:
            text += 1; textbg += prev_bg
        else:
            book += bookkeeping(uses); multi += len(uses) > 1
        prev_bg = background(uses)
    last = ts[order[-1]] if order else "-"
    print(path.split("/")[-2][-40:], n, book, text, textbg, multi, last)
    for k, v in enumerate((n, book, text, textbg, multi)): tot[k] += v
print("total requests bookkeeping-only text-only text-only-after-background multi-tool:", *tot[:5])
```

Recount: save the second python block as `lead_requests.py`, or pipe it: `awk '/^```python/{n++; f=(n==2); next} /^```/{f=0} f' run-cost.md | python3 - [--until <ISO timestamp>] <lead>.jsonl ...`.

## Open questions

| # | Question | Evidence so far | Candidate change |
|---|---|---|---|
| Q1 | Do parallel leads slow each other's full suite? | 1218-build-ship-core-tw; batch of 2026-12-18: ship `bun run check` took 1078 to 1773 s against ~333 s alone. Audit: two slow ship runs overlapped only harlo suites, so the contention is machine-wide, not per repo. Two suites at once take about as long as two in a row (631 s each against 333 s alone, ship CLAUDE.md), so a lock does not cut total wall time | **Closed 2026-12-20:** no per-repo lock; fewer suite runs (Q5, Q7) and run-tests.sh runs 4 suites at a time |
| Q2 | Does one implementor step grow past ~150k context, and what share of tokens does it take? | 1218-build-ship-core-tw: 210k peak, 58% of cache reads. Batch of 2026-12-18: no step past 117k; the largest took 30% (ship-central step 1, 46 requests) | **Closed 2026-12-20:** no split rule. No step past 117k in 12 runs since; the first run after the changes peaked at 65k. Accepted risk; revisit if a step passes 150k |
| Q3 | How much of every run is the fixed per-agent start context? | 1218-build-ship-core-tw: ~34%. Batch of 2026-12-18: requests × first-request context = 68M of 105M cache reads (65%); the lead alone 572 × ~67k = 38M. That is what every request re-reads, not what can be cut. Measured in one lead (ship-make-la): ~70k characters (~17k tokens) are the user's personal setup (skill listing 30k, global CLAUDE.md and brain rules ~30k, agent listing 9k, a SessionStart plugin hook 4k); lead.md is 38k | **Closed 2026-12-20** (see "First run after the changes"). **Landed 2026-12-19:** pin.sh renders the personal setup off in the pinned lead-settings.json; roles disallow Skill. Measure and accepted losses: Runs, "Start context before and after" |
| Q4 | How often does the Full check repeat a Done-means row at the same diff? | 1218-build-ship-core-tw: once, 700 s | **Decided 2026-12-18:** run-checks.sh reuses a pass at the same diff hash (landed with 1218-build-harlo-run-ch). Closed |
| Q5 | Does a whole-suite Done-means row cost suite runs the Full check would not? | All 12 runs of 2026-12-18 had one. Audit: the Full check also reruns after every rebase and fix round, and since same-diff reuse the row adds at most about one suite run per task; the repo-do and central examples ran before reuse. The reuse fails when the two command strings differ (harlo-push-f). The row also catches a break before review | **Closed 2026-12-20** (see "First run after the changes"). **Landed 2026-12-19:** the Full check runs exactly the row's command string. harlo's two suite rows (bash on PATH, /bin bash 3.2) cover two bash versions and stay |
| Q6 | How much of the lead's cost is bookkeeping? | Batch of 2026-12-18: the lead took 48 to 84% of each run's cache reads (61% without intake, 56% with). Audit: 141 lead requests touch task.md, findings.md or a verdict file, but 103 of them also do other work; 38 are bookkeeping only (4.4M, ~4%). 136 lead requests (24%, 16M) are text-only turn ends after a background launch. The lead puts more than one tool call in a request only 27 times of 572. Recount with the Method script: 572, 136, 27 match; bookkeeping-only is 15 (see Runs, "Lead batching before and after") | **Open:** bookkeeping-only is 0 after the change, text-only is not lower. lead.md no longer claims `run_in_background: false` blocks (it does not in a lead session, 2026-12-20). **Landed 2026-12-19:** lead.md "Batching and turn ends": send a bookkeeping write and independent work (spawn, background check, ping) in one request, and no text-only turn end after a background launch. Before and after: Runs, "Lead batching before and after" |
| Q7 | Do subagents rerun the whole suite? | Batch of 2026-12-18: implementors and reviewers ran it about 19 times; some waited on `pgrep -f run-tests.sh`, which matches other tasks' suites. A Full check started beside a review that then FAILed (ship-central, 773 s) was thrown away | **Closed 2026-12-20** (see "First run after the changes"). **Landed 2026-12-19:** subagents read checks.md and full.md; the lead stops the Full check on a FAIL |
| Q8 | How much waiting comes from the harness itself? | Batch of 2026-12-18: ~762 of 764 waiting minutes. The push fence broke ship's suite (repo-do, repo-gi); its fix went to harlo main untested and broke harlo's suite (board, harden, run-ch). Leads run the live harness, so a commit changes rules mid-run | **Closed 2026-12-20** (see "First run after the changes"). **Landed 2026-12-19:** run-tests.sh gates commits on harlo main; a run uses the harness as of its start |

## Runs

### 1218-build-ship-core-tw (2026-12-18)

Ship: wire the ADR 0017 Router and bound the Accept gate's `adjust`. 34 files changed, 1 review round (PASS), no handoff, no need-you ping.

**Time: 65 min** (16:21 to 17:26 local).

| Phase | Time | Main cost |
|---|---|---|
| plan | 27 s | |
| implement | 40 min | step 1 implementor ran `bun run check` itself (608 s) |
| check | 12 min | `bun run check` as a Done-means row (702 s) |
| commit | 16 s | |
| review | 12 min | `bun run check` as Full check (700 s) at the same diff `2b4d943b1299`, in parallel with the reviewer |

- `bun run check` ran 3 times, about 33 min of 65. ship's CLAUDE.md gives ~333 s for one suite alone and 631 s for two at once.
- Other ship leads ran their suites at the same time. The same suite on 2026-12-18 took 600 to 1056 s with 3 ship leads in parallel (morning) and 222 to 468 s with fewer (afternoon).

**Tokens: 22.1M cache reads, 107k output, 174 requests.** Cache reads are ~99% of input; cost follows requests × context size.

| Agent | Model | Requests | Avg ctx | Peak ctx | First request | Cache reads | Share |
|---|---|---|---|---|---|---|---|
| implementor step 1 (Router + field removal) | sonnet | 82 | 156k | 210k | 44k | 12.8M | 58% |
| lead | opus | 40 | 106k | 127k | 65k | 4.2M | 19% |
| reviewer | opus | 23 | 92k | 125k | 44k | 2.1M | 10% |
| implementor step 2 (adjust bound) | sonnet | 25 | 78k | 97k | 44k | 2.0M | 9% |
| verifier | sonnet | 4 | 40k | 71k | 43k | 0.2M | 1% |
| intake | | | | | | 0.9M | 4% |

- Implementor step 1 context: 44k, 123k, 173k, 194k, 210k at 0/25/50/75/100% of its requests. 75 Bash outputs (~224k characters), mostly wide `sed -n` ranges and helper scripts, plus a 24k-character read of ADR 0017. Implementors have no context limit; leads hand off at 150k.
- Fixed start context: 174 requests × ~44k ≈ 7.6M of 22.1M cache reads. Its make-up is not measured yet.
- Reviewer: six diff reads of 14k to 26k characters each; normal for 34 files.
- Model choice was not a factor: implementors and verifier were already on sonnet.

### Batch of 2026-12-18 (11 build runs)

All landed. Time is wall time from plan to done; "waiting" is the `paused` phase (the lead waited on the user or on a fix to main). Gate time is the sum of check runs and can overlap other phases. Cache reads are the scorecard's, intake included.

| Run | Files | Time (waiting) | Gate time, suite runs | Review rounds | Cache reads | Lead share | Largest subagent |
|---|---|---|---|---|---|---|---|
| harlo-push-f | 5 | 38 min | 13 min, 3 | 1 | 5.3M | 53% | reviewer 27% |
| ship-repo-fi | 3 | 40 min (2 min) | 30 min, 5 (1 killed) | 2 | 9.3M | 76% | reviewer 7% |
| harlo-skills | 9 | 62 min | 33 min, 5 | 2 | 7.4M | 67% | reviewer 13% |
| harlo-board | 10 | 88 min (60 min) | 27 min, 5 | 1 | 8.6M | 59% | reviewer 16% |
| harlo-run-ch | 6 | 111 min (47 min) | 29 min, 8 (1 killed) | 2 | 11.5M | 70% | implementor 11% |
| ship-make-la | 5 | 131 min | 71 min, 3 | 1 | 8.5M | 56% | reviewer 15% |
| ship-central | 3 | 146 min | 106 min, 5 | 2 | 14.4M | 48% | implementor step 1 30% |
| harlo-harden | 16 | 185 min (102 min) | 27 min, 5 | 1 | 13.9M | 54% | implementor step 2 17% |
| ship-repo-gi | 5 | 317 min (263 min) | 29 min, 3 | 2 | 8.4M | 65% | implementor 20% |
| ship-repo-do | 1 (Markdown) | 353 min (290 min) | 56 min, 6 | 2 | 9.8M | 84% | reviewer 10% |
| harlo-paused | 20 | overnight (machine reboot) | 34 min, 8 (2 without result) | 2 | 17.5M | 50% (2 sessions) | implementor step 2 8% |
| **Total** | | | | | **114.8M** | **61%** | |

- The lead, not an implementor, is the main cost in every run of this batch. 1218-build-ship-core-tw (implementor 58%) is the exception: 34 files.
- Lead: 24 to 68 requests per run, first request 64 to 70k, average 102 to 122k, peak 119 to 151k. Subagents start at 42 to 47k.
- Waiting cost ~3.75M cache reads (3.5%): 3 to 8 lead requests per pause (questions and resume), and a cache rewrite of ~100k only when the gap outlived the cache.
- ship gates were slow because of the whole suite (Q1, Q5). harlo's run-tests.sh took 65 to 720 s.
- 4 check runs ended without a result (killed or restarted): 3 Full checks (repo-fi, run-ch, paused) and 1 checks run (paused).
- "Suite runs" counts gate runs as scorecard.sh records them. It undercounts: one Bash call that chains `run-checks` and `run-checks --full` counts once (central, make-la); two suite rows run the suite twice per checks run; subagent suite runs are not counted.
- Reviewer round 2 is cheap (2 to 14 requests) because it only reconfirms round 1's blocking list.

### Start context before and after (2026-12-19, Q3)

One probe, not a batch: a lead on the old harness (its own task's lead session) spawned an implementor, a reviewer and a verifier that each replied ok, once before and once after the change. All in the same harlo worktree cwd. Numbers are tokens of the first request of each agent.

| Agent | Before | After |
|---|---|---|
| lead | 70,884 | 43,434 |
| implementor | ~49k (48,892 / 49,659 / 49,475) | 16,657 |
| reviewer | 44k (2026-12-18 run) | 16,477 |
| verifier | ~50k (50,086 / 51,145) | 16,256 |

Characters attached to the lead's context:

| Attachment | Before | After |
|---|---|---|
| skill listing | 33,925 (79 entries) | 13,659 (25) |
| instruction files | 44,543 | 18,677 |
| MCP server instructions | 13,988 | 0 |
| deferred tool and connector names | 26,207 | 3,990 |

Mechanism: [long-running.md](long-running.md) 3.2, "The personal setup switched off".

Accepted losses:

- Delegated agents no longer save to the user's second brain: personal instruction files and auto-memory are off.
- The personal simplicity plugin's hint is gone; the YAGNI House rule (`skills/delegate/house-rules.md`) replaces it.
- A skill synced to the account after the pin shows in that task's lead listing (context only); the next pin renders it off.
- There is no `syncClaudeAiSkills` setting: it empties the user's shared synced-plugins folder, which changes the user's own sessions. The pin renders `skillOverrides` instead.

### Lead batching before and after (2026-12-19, Q6)

Lead requests counted with the Method script (dedup by `message.id`, main session file only). Before: the batch of 2026-12-18. After: this task's own lead (1219-build-harlo-lead-s), which followed the batching rule from the task's words but ran on main's lead.md (agents load from `~/.claude/agents`). No probe run was made.

**After is partial: measured before done, up to the cutoff 2026-12-19T13:01:12.021Z** (first line of the last request counted; 11 requests, early in the run). Recount: the Method command with `--until 2026-12-19T13:01:12.021Z` on `~/.claude/projects/-Users-localadmin--harlo-delegations-1219-build-harlo-lead-s-worktree/fb60050b-daef-4f9d-91b0-f0f5098a6ba8.jsonl`. Eleven requests are too few to say the rule works.

| | Before (11 runs) | After (this lead, to cutoff) |
|---|---|---|
| Requests per run | 572; average 52, range 24 to 76 | 11 (one run, partial) |
| Bookkeeping-only | 15 (2.6%) | 0 (0%) |
| Text-only | 136 (23.8%) | 3 (27%) |
| Text-only right after a background launch | 64 (11.2%) | 2 (18%) |
| More than one tool call | 27 (4.7%) | 3 (27%) |

- Before set: the 11 runs of the batch, without 1218-build-ship-core-tw. The audit's 572 is exactly this set (with ship-core-tw, 612). A run's requests sum its lead sessions (harlo-paused: 44 + 32); "Lead: 24 to 68 requests per run" above is per session. With ship-core-tw: 612 requests, 20 bookkeeping-only, 146 text-only, 65 after a background launch, 28 with more than one tool call.
- Audit against recount: 572, 136 text-only and 27 multi-call match. The audit's "136 text-only turn ends after a background launch" is every text-only request; only 64 follow an Agent call or a `run_in_background` call. Bookkeeping-only is 15, not 38: the audit's rule is not recorded and the script's is strict (a request that also commits, runs a script or spawns is not bookkeeping-only), so 38 is not reproduced.
- In the after run, the bookkeeping write that would have been its own request (task.md Status rewrite) went out in one request with the implementor spawn, so no bookkeeping-only request. Its 3 text-only requests: 2 follow a request that spawned an implementor (one of them thinking-only), 1 follows another text-only request.

### First run after the changes (1219-build-fix-test-sui, 2026-12-19)

One run, 7 files, review PASS in round 1, no waiting. It is the first run started after Q3, Q5, Q6, Q7 and Q8 landed; harlo's run-tests.sh was still serial (~218 s) during it. Numbers from its scorecard and the Method scripts (lead session `~/.claude/projects/-Users-localadmin--harlo-delegations-1219-build-fix-test-sui-worktree/e36a07cb-e0f0-4d88-b0fb-c11058dc9fcd.jsonl`).

| | Batch of 2026-12-18 | This run |
|---|---|---|
| Cache reads per run | 5.3M to 17.5M, average 10.4M | 6.0M |
| Lead share | 48 to 84%, 61% overall | 55% |
| Lead first request | 64 to 70k | 60k |
| Subagent first request | 42 to 47k | 31 to 32k |
| Lead peak context | 119 to 151k | 130k |
| Largest subagent peak | up to 117k | 65k (reviewer) |
| Gate runs | 3 to 8 | 2 (checks 1, Full check 1, reused at the same diff) |
| Gate time | 13 to 106 min | 4 min (250 s) |
| Lead requests | 24 to 76 per run | 34 |
| Bookkeeping-only | 2.6% | 0 |
| Text-only | 23.8% | 29% (10) |
| Text-only right after a background launch | 11.2% | 12% (4) |
| More than one tool call | 4.7% | 6% (2) |

- Q3: a real subagent starts at 31 to 32k (the probe's 16.5k plus its brief and the task files it reads); the lead at 60k.
- Q5, Q7: 2 gate runs is the fewest of any run so far; no subagent suite run is recorded.
- Q6: bookkeeping-only went to 0, but text-only did not drop. Of the 10 text-only requests:
  - 5 are waits after an Agent call. The lead passed `run_in_background: false` on 4 of its 5 Agent calls, and every one still returned async ("running in the background; waiting for its return"), so the turn had to end for the result to arrive. lead.md's claim that a blocking call needs no extra turn does not hold in a lead session.
  - 1 is a progress note while it waited.
  - 4 come at the end: the done ping, then 3 answers to the `/goal` completion check, which asked again for the evidence and for the Done when and Done means text word for word (about 130k context each).

