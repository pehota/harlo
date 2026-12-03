# Prompt audit: delegation drafts in tool-mapping.md

Status: F1-F5 applied 2026-12-03 (plus F2 wording at the second location).

## Assumptions (Step 0)

- **Scope:** the draft prompts in `docs/delegation/tool-mapping.md`: the lead /goal example in §4 (lines 90-99), and in §6 the `/delegate` skill steps (194-207), the /goal template with the paused exit and resume text (209-233), the role-files table (235-243) and the "Lead role: key instructions (draft)" block (245-293). The rest of the doc is design prose. It is read only to check these drafts against it. No user-level files are in scope.
- **Target models:** lead and refuter pin opus, so Claude Opus 5.5. Researcher, implementor and verifier pin sonnet, so Claude Sonnet 5.5. The `/delegate` skill runs in his main session on Claude Opus 5.5.
- **Provenance (Step 2):** there is no git history, so `git blame` is not possible. The drafts are dated 2026-12-03 and contain none of the dated idioms the skill lists: no scratchpad, step-by-step, prefill or retired model names. Every finding below rests on the repository text, not on dating.
- **Kept on purpose, so not findings:** the /goal "visible in the transcript" wording, because it is the /goal evaluator's contract (https://code.claude.com/docs/en/goal). The "need you" format, including its line limits, because it is his deliberate format and format-sensitive. The cap of 2 review rounds, because it is his rule. "Never edit" on the judges, push and secrets prohibitions, and "do not retry in a loop", because each is a reasoned constraint. The repeated "look up before asking" lines, because they agree with each other (keep-list 8).

## Summary

The drafts are sound. Everything found is a place where two passages of the same design disagree. A model that follows them literally cannot satisfy both, and a disagreement does not show up as weak prose. Highest impact:

1. **The lead block contradicts the /goal on who writes "done" and the verdict.** It says "Never write done yourself" and that the judge "writes the verdict". But the /goal requires task.md to say `Status: done`, which only the lead can set. The judges also have no Edit or Write tools. Read literally, the lead can never reach its own done exit.
2. **The §4 example /goal forbids its own done ping.** It says "Do not publish or send anything", while its done means requires the done ping to be sent.
3. **PROXY has no exit.** A build lead whose final check can only be PROXY meets neither /goal exit, done or paused, so /goal keeps driving it.

**Counts per group**

| Group | Findings |
|---|---|
| 1 Dated prompt text | 0 |
| 2 Brittle skill and configuration files | 4 |
| 3 Tool descriptions (subagent definition contract) | 1 |
| 4 Request config and architecture | not applicable (no request code). Roster check: 0, since the four roles differ by job and tool list |

## Findings

### F1: Lead "Done" rule contradicts the /goal and the judges' tool lists

| Field | Content |
|---|---|
| Location | `tool-mapping.md:266-267` |
| Evidence | "Never write done yourself. A role that did not do the work (refuter or verifier) checks the result against the done means on the literal target and writes the verdict. Quote it here." |
| Pattern | Group 2: instruction files that contradict each other |
| Why obsolete | The /goal done means (lines 94 and 215) requires "task.md says Status: done", and §4 step 8 (line 85) has the lead set it. The lead is the only writer, because the judges have no Edit or Write tools (lines 60, 241 and 243), and §4 step 7 (line 84) says "Lead writes `## Verdict`". Opus 5.5 reads "never write done" literally, so the lead is blocked from its own done exit. Line 60 already holds the intended rule: no done without the verdict. |
| Confidence | High (the repository contradicts it) |
| Action | rewrite: "Set Status: done only after an independent verdict PASS. A role that did not do the work (refuter or verifier) checks the result against the done means on the literal target and returns the verdict. Copy it verbatim under `## Verdict` and quote it here." |

### F2: The §4 example /goal forbids the ping its own done means requires

| Field | Content |
|---|---|
| Location | `tool-mapping.md:98` |
| Evidence | "Stop at: report ready. Do not publish or send anything." |
| Pattern | Group 2: instruction files that contradict each other (within one /goal) |
| Why obsolete | Lines 93-95 of the same /goal require "the done ping was sent", and the paused exit requires a sent "need you" ping. "Send anything" covers `hc send`. The template (line 219) scopes this correctly with "Reserved for him: ...". The task-file sample at line 128 ("nothing published or sent") repeats the phrase. It is outside the named scope, so it gets no hunk here. Align it if F2 is taken. |
| Confidence | High (the repository contradicts it) |
| Action | rewrite: "Stop at: report ready. Do not publish anything; send only the pings to me." |

### F3: A PROXY-only result has no /goal exit

| Field | Content |
|---|---|
| Location | `tool-mapping.md:268` |
| Evidence | "A check on a stand-in (local, staging) is PROXY, never done." |
| Pattern | Group 2: instruction files that contradict each other |
| Why obsolete | Line 178 says that when prod is unreachable after a push, the result is "status PROXY with the exact manual step for him, never done". The /goal (lines 214-218) accepts only Status: done or a sent need-you with Status: paused. The lead block never routes PROXY to either exit, so /goal keeps feeding "not met" back to a lead that has nothing left to do. |
| Confidence | Medium |
| Action | rewrite: add "If the literal target stays unreachable, send a need-you ping with the exact manual check step for him." |

### F4: The lead file never fills `## Resume goal`, which the resume fallback depends on

| Field | Content |
|---|---|
| Location | `tool-mapping.md:285-286` |
| Evidence | "Write the same text under "Open questions (need you)", quote the sent text in this conversation, set Status: paused, and end your turn." |
| Pattern | Group 2: instruction files that contradict each other (the doc's resume design against the lead file) |
| Why obsolete | Lines 232-233 make the `## Resume goal` text the fallback, because self re-arming is untested (open question 10). The task template (lines 153-154) says it is "filled while paused". The lead block never asks the lead to fill it, so the fallback would be empty when needed. |
| Confidence | Medium |
| Action | add: "and the ready /goal for resuming under "Resume goal"" in the paused step |

### F5: The verifier refers to done means it cannot see

| Field | Content |
|---|---|
| Location | `tool-mapping.md:243` |
| Evidence | "Hit the real target named in done means, compare to baseline." |
| Pattern | Group 3: under-described, contract and behaviour mismatch (applied to a subagent definition) |
| Why obsolete | A subagent receives its definition and the lead's brief, not the lead's conversation or /goal. On Sonnet 5.5, "named in done means" then points at text it was never given. The done means sits in task.md (line 124), which the verifier can read because it has the Read tool. |
| Confidence | Medium |
| Action | rewrite: "Read the done means in the task file your brief names. Hit the real target named there, compare to baseline." |

### Low-confidence flags (no edit proposed)

- **`tool-mapping.md:256-257`, "researcher (Workflow for 3+ in parallel)".** This is a tool-choice heuristic, and Workflow with custom `~/.claude/agents` types is unverified. Open polish #9 already tracks it. Flag only.

## Proposed diff (not applied)

One finding per hunk. The F1 and F3 hunks are adjacent (lines 266-267 and 268) but do not overlap, so either can be taken alone.

F2:

```diff
--- a/docs/delegation/tool-mapping.md
+++ b/docs/delegation/tool-mapping.md
@@ -97,3 +97,3 @@
 text is quoted in this conversation and in task.md, and task.md says Status: paused.
-Stop at: report ready. Do not publish or send anything.
+Stop at: report ready. Do not publish anything; send only the pings to me.
 Task file: ~/.harlo/delegations/r-1202/task.md. Ping: hc send me.
```

F5:

```diff
--- a/docs/delegation/tool-mapping.md
+++ b/docs/delegation/tool-mapping.md
@@ -243,1 +243,1 @@
-| verifier | Checks the literal target | Hit the real target named in done means, compare to baseline. Label stand-ins PROXY. End with `Verdict: PASS\|FAIL\|PROXY`. Never edit | Read, Grep, Glob, Bash, WebFetch, Chrome DevTools MCP tools | sonnet |
+| verifier | Checks the literal target | Read the done means in the task file your brief names. Hit the real target named there, compare to baseline. Label stand-ins PROXY. End with `Verdict: PASS\|FAIL\|PROXY`. Never edit | Read, Grep, Glob, Bash, WebFetch, Chrome DevTools MCP tools | sonnet |
```

F1:

```diff
--- a/docs/delegation/tool-mapping.md
+++ b/docs/delegation/tool-mapping.md
@@ -265,3 +265,4 @@
 Done
-- Never write done yourself. A role that did not do the work (refuter or verifier) checks the
-  result against the done means on the literal target and writes the verdict. Quote it here.
+- Set Status: done only after an independent verdict PASS. A role that did not do the work
+  (refuter or verifier) checks the result against the done means on the literal target and
+  returns the verdict. Copy it verbatim under "## Verdict" and quote it here.
```

F3:

```diff
--- a/docs/delegation/tool-mapping.md
+++ b/docs/delegation/tool-mapping.md
@@ -268,1 +268,2 @@
-- A check on a stand-in (local, staging) is PROXY, never done.
+- A check on a stand-in (local, staging) is PROXY, never done. If the literal target stays
+  unreachable, send a need-you ping with the exact manual check step for him.
```

F4:

```diff
--- a/docs/delegation/tool-mapping.md
+++ b/docs/delegation/tool-mapping.md
@@ -285,2 +285,3 @@
-- Write the same text under "Open questions (need you)", quote the sent text in this
-  conversation, set Status: paused, and end your turn. That is the /goal paused exit.
+- Write the same text under "Open questions (need you)" and the ready /goal for resuming
+  under "Resume goal", quote the sent text in this conversation, set Status: paused, and end
+  your turn. That is the /goal paused exit.
```

**Echo check after the diff:** line 60 ("may not write done without it"), lines 84-85 (the lead writes the verdict and sets done) and lines 157-159 already agree with F1. Line 128 ("nothing published or sent") is the only remaining echo of F2, in the task-file sample, which is out of scope.
