---
name: delegate
description: Hands one task to a background lead agent in its own hc terminal, after one OK from the user. Use when the user types /delegate, or asks to delegate, hand off, or offload a task to an agent ("delegate this", "hand this off to an agent", "let an agent research X in the background"). Research tasks only for now.
argument-hint: "research: <the task in your words>"
---

# /delegate

His words: $ARGUMENTS

You turn his words into a /goal contract, get one OK, and start a lead agent in a background hc
terminal. The lead then works alone and pings him only when done or when it needs him. Your job
ends once the lead is running.

## 1. Check the type and the ping target

- Read the type from his words. This PoC supports **research** only (answer a question with a
  sourced report). If he asks for anything else (build, triage, design, comms, review), tell him
  only research is supported for now, and stop. The other roles do not exist yet.
- Resolve the ping target with Bash: `echo $HC_TERMINAL_ID`. That is this session's hc terminal,
  so the lead's pings land here. If it is empty, tell him /delegate must run inside an hc terminal,
  and stop: without it the lead has nowhere to send the done ping.

## 2. Pick the task id

`r-<MMDD>-<slug>`, e.g. `r-1203-oxfmt-vs-prettier`. The slug is a few lowercase words from his
question, joined by `-`, at most 19 characters, so the longest lead name `t-<id>-<n>` stays within
hc's 32 character limit (`a-z 0-9 - _`) even with a collision suffix: each self-handoff starts a
new lead terminal with a `-<n>` suffix (1-8). If `~/.harlo/delegations/<id>` already
exists, add `-2`, `-3` (up to `-9`).

## 3. Look up before asking

Never ask him what a lookup answers. Check, in order:

- Earlier task files: `grep -ril --exclude-dir=.dod '<keyword>' ~/.harlo/delegations` for related
  goals, findings and decisions. Reuse what is there.
- Repo docs, when his words name a repo or the current folder is one.
- Connectors (Jira, Confluence, Microsoft 365, ...) for org and people facts.

Note what you found; it goes into the task file under Findings as known context.

## 4. Fill the /goal

Write it to `~/.harlo/delegations/<id>/goal.txt` (create the folder first) with the Write tool,
not a shell echo: a shell would expand `$` or backticks in his words before the `$(cat ...)` launch. Keep it under 4,000
characters (`wc -c` the file): /goal rejects longer conditions. Everything the lead must prove
goes into the text itself, because the /goal evaluator reads only the conversation.

```
/goal <goal in his words>
Start or continue from task.md: read it first; it is the only memory.
Done means: ~/.harlo/delegations/<id>/report.md exists, every claim has a source, a refuter
verdict PASS is quoted in this conversation, task.md says Status: done, and the done ping was
sent, or hc send refused it and the refusal plus the ping text are quoted here and in task.md.
Paused exit (also counts as met): a "need you" ping was sent (or refused, refusal quoted) and its
text is quoted in this conversation and in task.md, and task.md says Status: paused.
Handed-off exit (also counts as met): task.md Lead: names another lead whose hc state live is
quoted in this conversation.
Stop at: report ready. Do not publish anything; send only the pings to me.
Task file: ~/.harlo/delegations/<id>/task.md. Ping: hc send <target>.
```

`<target>` is the value of `$HC_TERMINAL_ID` from step 1. Keep his words as he wrote them; do not
polish them into your own. The same goal.txt starts the first lead, every successor after a
self-handoff and any restart, so it says "start or continue" and names no iteration.

## 5. Create the task file

Copy [task-template.md](task-template.md) (`${CLAUDE_SKILL_DIR}/task-template.md`) to
`~/.harlo/delegations/<id>/task.md` and fill: title, Status line (`plan`), Type `research`,
`Iteration: 0/8` (or the cap he set in his OK), `Lead: t-<id>`, `Ping: <target>` (only the
`hc send` destination for done / need-you / stalled pings), Goal (his words, verbatim), Done means,
Stop point `report ready (nothing published; send only the pings to me)`, the `## Restart` line
with `<id>` filled in, and any lookup findings.

## 6. One OK

Ask exactly one question with AskUserQuestion. Show the full /goal text, with the recommended
option "OK". In the same question, list anything the task needs that the lead may not reach:
logins, connector grants, paid sources, steps only his hands can do. Derive the list from the
type and your lookups; do not probe access. He fixes them in one go.

Ask nothing else. If he edits the goal, update goal.txt and task.md, then launch. If he declines or
cancels, stop and do not launch; leave the task folder as a record, with the Status line set to
`Status: done | Now: declined, never launched`, so the watcher does not report a dead lead for it.

## 7. Start the watcher, then launch

The watcher `delegation-watch` notices a lead that stopped, spins or died, nudges it once and then
pings him. Every lead is launched as its child, so it must be live first. Check it with
`hc get delegation-watch --json`. If `.state` is not `live`, start it:

```
hc run --bg --no-parent --name delegation-watch bash ${CLAUDE_SKILL_DIR}/delegation-watch.sh
```

`--no-parent`: started from this session, the watcher would otherwise have it as parent, and its exit
or crash note would land here. No hc note from the watcher reaches him; a dead watcher is restarted
by the next /delegate or the next lead handoff.

Then re-check `hc get delegation-watch --json` until `.state` is `live` (a few checks; do not use a
bare sleep loop). If it does not come up, treat it as a failed launch (step 8).

Then run exactly this line (the /goal is read from goal.txt, so quotes or `$` in his words survive
the shell):

```
hc run --bg --outlive-parent --parent delegation-watch --name t-<id> --label task=<id> --label role=lead --label type=research --cwd ~/.harlo/delegations/<id> env HARLO_LEAD=t-<id> claude --agent lead --settings '{"autoCompactEnabled":true}' "$(cat ~/.harlo/delegations/<id>/goal.txt)"
```

- `env HARLO_LEAD=t-<id>`: the lead's own name, set for its process only (never exported), so
  parallel leads never mix. The lead compares it with `Lead:` in task.md.
- `--parent delegation-watch`: hc types a lead's blocked/error/exit notes into its parent. The lead
  hands off to a fresh copy of itself at each phase boundary, and each planned exit would otherwise
  land in this session. The watcher ignores them and reports real stalls itself.
- `--outlive-parent`: the lead keeps running if the watcher or this session ends.
- `--settings '{"autoCompactEnabled":true}'`: auto-compact on for the lead only, as a safety net for
  one huge phase; his own sessions keep it off.

## 8. Tell him

**Launch succeeded** (hc returned without error and the lead is started): print exactly this one
line and nothing else, with no paths, commands or terminal ids:

```
Delegated <id>. I'll ping you when it's done or needs you.
```

He wants context only when he has to act, and the "needs you" ping carries it.

**Launch failed** (hc error, or the watcher or the lead did not start): this is a case where he
must act. Show the hc error output and the exact lines from step 7 (with `<id>` and the skill
folder filled in) so he can retry them.
