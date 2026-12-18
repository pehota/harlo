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
| Q1 | Do parallel leads in one repo slow each other's full suite? | 1218-build-ship-core-tw; ship batch of 2026-12-18 | Repo marks a check `serial` under `## Verify`; run-checks.sh takes a per-repo lock for it only |
| Q2 | Does one implementor step grow past ~150k context, and what share of tokens does it take? | 1218-build-ship-core-tw: 210k peak, 58% of cache reads | lead.md: split a plan step that touches more than ~15 files |
| Q3 | How much of every run is the fixed per-agent start context? | 1218-build-ship-core-tw: ~44k per subagent, 65k lead, ~34% of cache reads | Measure what the 44k is made of, then trim role settings |
| Q4 | How often does the Full check repeat a Done-means row at the same diff? | 1218-build-ship-core-tw: once, 700 s | **Decided 2026-12-18:** run-checks.sh reuses a pass at the same diff hash (queued) |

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
