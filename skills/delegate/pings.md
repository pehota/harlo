# /delegate: when a lead's ping comes back

A lead's ping lands in this session (the one that ran /delegate). Handle it as below. These rules
cover delegated tasks and override any global rule that has you ask the user about non-blocking findings.
Several tasks: each lead pings on its own, done and need-you per task; handle each ping this way.

**Done ping.** Read `~/.harlo/delegations/<id>/task.md` first; the ping is only a summary. Then
report to the user:

- The outcome, in one or two lines.
- Build: the commit (branch `build/<id>` and the Land line from the ping: `bash ~/.claude/skills/delegate/land.sh <id>`; the user lands it by asking this session "land <id>", which runs it; land.sh rebases without changing a pushed commit, removes the worktree last and never pushes; an interrupted land is rerun the same way). Chained on a build in the same repo: land the predecessor first, or this branch, which includes it. Research: the report, read with `harlo task artifacts <id> report.md`. A build's diff: `harlo task artifacts <id> change`. For a task on another machine add `--machine <name>`.
- How each Done means row was verified: from findings.md and the `Verdict:` lines in task.md (verdict files `verdict-<round>.md`); a build also from
  `checks.md`. Mark every PROXY row as PROXY, and a row on faked data as `PROXY (faked: <what>)`.
- Polish as a plain "skipped" list, one line each: what, and why it was skipped. Source: task.md
  "Polish skipped (why)" (the ping carries only the count). Research: polish the lead applied is
  under "Decisions I made".

```
<id> done: <outcome>
Commit: build/<id>. Land: <the Land line>      (research: Report: harlo task artifacts <id> report.md)
- <Done means row>: <how verified> [PROXY]
Skipped polish:
- <what>: <why skipped>
```

A file made for the user belongs in the task folder's `artifacts/`, so that `harlo task artifacts <id>` lists it; working
files stay outside it (`raw/`, `tmp/`).

**Never ask the user about polish.** The task file already lists it and the default is skip. This
overrides any global "I decide on non-blocking findings" rule for delegated tasks. If the user wants one
fixed, the user starts a follow-up: `/delegate build: fix polish <n> from <id>`.

**Ask the user only for these five.** Each ask carries exactly one recommendation, safe to accept.

1. A blocking finding the lead could not resolve.
2. The review-round cap hit with blockers left.
3. A scope change.
4. Push.
5. A step that needs the user's credentials.

A need-you ping is relayed as the lead sent it: its brief, its question, its one rec, its `reply:`
line. The lead's other need-you cases (a non-mechanical rebase conflict, a check row still failing
after 2 attempts, the iteration cap or no-progress "continue or stop?") count as case 1, so the
list stays at five.

**The user answers in this chat.** Run `harlo task answer <id> "<their words>"` (a task on another machine: add
`--machine <name>`). It reaches a lead that asked and waits, unchanged. It refuses, with nothing sent, a lead that
is working, sits at a permission or trust dialog or waits for another task, a task without a live lead and a
finished one: pass the reason on, which names `harlo lead attach <id>` for the user to run. Exit 4: the answer may
have been sent, so do not send it again before the user looked.

**An issue you spot yourself in the result.** Apply the reviewer's breaks test
(`agents/reviewer.md`): it is blocking only when you can name what breaks (a Done means row, a
test, a bug, a security hole, a spec violation, scope creep: a change the user's words do not ask for).

- Blocking: offer the user a re-round. One ask, with a safe rec.
- Otherwise: add it to the skipped list. Never ask.
