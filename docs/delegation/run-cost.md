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

## Open questions

| # | Question | Evidence so far | Candidate change |
|---|---|---|---|
| Q1 | Do parallel leads in one repo slow each other's full suite? | 1218-build-ship-core-tw; batch of 2026-12-18: ship `bun run check` took 1078 to 1773 s with 3 ship leads at once (central, make-la), against ~333 s alone | Repo marks a check `serial` under `## Verify`; run-checks.sh takes a per-repo lock for it only |
| Q2 | Does one implementor step grow past ~150k context, and what share of tokens does it take? | 1218-build-ship-core-tw: 210k peak, 58% of cache reads. Batch of 2026-12-18: no step past 117k; the largest took 30% (ship-central step 1, 46 requests) | lead.md: split a plan step that touches more than ~15 files |
| Q3 | How much of every run is the fixed per-agent start context? | 1218-build-ship-core-tw: ~34%. Batch of 2026-12-18: requests × first-request context = 68M of 105M cache reads (65%); the lead alone 572 × ~67k = 38M | Measure what the lead's ~67k and the subagents' ~44k are made of, then trim role settings |
| Q4 | How often does the Full check repeat a Done-means row at the same diff? | 1218-build-ship-core-tw: once, 700 s | **Decided 2026-12-18:** run-checks.sh reuses a pass at the same diff hash (landed with 1218-build-harlo-run-ch) |
| Q5 | Should a Done-means row run the repo's whole suite when the Full check runs it anyway? | All 12 runs of 2026-12-18 had the suite as a Done-means row. The row re-runs at every new diff (fix round, rebase), which Q4's reuse cannot skip. ship-repo-do, one Markdown file: 6 suite runs, 56 min of gates. ship-central, 3 shell files: 5 suite runs, 106 min | Intake writes no whole-suite row; Done-means rows are the targeted checks; the suite runs once as the Full check |
| Q6 | How much of the lead's cost is bookkeeping? | Batch of 2026-12-18: the lead took 48 to 84% of each run's cache reads. 146 of its 572 requests (~25%) only wrote task.md status, findings.md or a verdict file, at ~115k context each, ≈ 17M (16% of all cache reads) | lead.md: one Bash call per phase change that writes status and findings together |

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
- Waiting costs time, not tokens: each pause added one cache rewrite of 50k or more and no other requests.
- ship gates were slow because of the whole suite (Q1, Q5). harlo's run-tests.sh took 65 to 720 s.
- 4 Full check runs ended without a result (killed or restarted): repo-fi, run-ch, paused twice.
- Reviewer round 2 is cheap (2 to 14 requests) because it only reconfirms round 1's blocking list.
