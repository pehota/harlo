---
name: ticket
description: Keeps a Jira ticket's status in step with the work and posts comments on it. Use when work on a ticket starts (move it to the start status), when the user says a ticket "is live" or done (move it to the done status), when a delegated task.md has a `Ticket:` line, when the user says "confirm jira:<PROJECT> ...", or to post a comment or the prod runbook on the task's ticket.
---

# ticket

Moves one Jira ticket on two events, `start` and `done`, and posts comments on it. The tracker
never blocks the work: every failure becomes one line saying what happened and what the user does.

## 1. The ticket

- In a delegation (you are a lead): task.md's `Ticket: jira <KEY>` line. Else the key the user names,
  or the key in a Jira browse URL (`https://<site>/browse/<KEY>`).
- `<PROJECT>` is the key's part before the `-` (`CFC` for `CFC-3362`).
- v1 is Jira only. Any other tracker (a GitHub issue, Linear, ...): say "<ref>: tracker not supported
  yet" (in a delegation, as the Tracker line) and stop.

## 2. The integration

Use the Atlassian MCP (`mcp__claude_ai_Atlassian_MCP__*`):

| Need | Tool |
|---|---|
| status and its category | `getJiraIssue` |
| transitions offered now | `discover` "list Jira issue transitions" → `listJiraIssueTransitions` via `executeRead` |
| move | `transitionJiraIssue` with a transition id from that list |
| comment | `addOrEditJiraIssueComment` (markdown is fine) |

When those tools are absent, fall back to `acli`:

- status: `acli jira workitem view <KEY> --fields status --json`
- move: `acli jira workitem transition --key <KEY> --status "<status>" --yes`
- comment: `acli jira workitem comment create --key <KEY> --body-file <file>`

Pick every move from the transitions the ticket offers now (MCP), or use the exact status name from section 3 (acli).
A target the ticket does not offer is a failure (section 5), never a near match.

## 3. The mapping

`bash ~/.claude/skills/ticket/config.sh get jira:<PROJECT>` prints `{"start":"..","done":".."}`.

Exit 1 (no mapping yet for this project, and the event needs a move): it depends on the event.

**`start`: pick the status yourself, move, and say which one you picked.** Ask nothing. This covers only the
ticket of section 1.

1. List the project's In Progress-category statuses. MCP: the transitions the ticket offers whose target is in
   that category. `acli` cannot list transitions, so read the names from the project's own tickets:
   `acli jira workitem search --jql 'project = <PROJECT> AND statusCategory = "In Progress" ORDER BY updated DESC' --fields status --limit 50 --json`
   (no ticket found: use `In Progress`).
2. Pick the one that means work has begun: `In Progress` when it is listed, else the closest in meaning (such as
   `In Development` or `Doing`). Never a waiting, blocked, review or test status.
3. Move the ticket there. When Jira refuses the name, try the next listed one that also means work has begun;
   none left is a failure (section 5).
4. Do not save the pick: `config.sh set` stores both names, and `done` is not confirmed. The next `start` picks again.

**`done`: propose the names and move nothing.** The move waits until the user confirmed them.

1. Read the ticket's transitions and statuses. Propose `start` = the status picked as above, `done` = the status
   the project finishes work in (category Done; a project whose last step is a review or acceptance status, such as
   RAT's `Acceptance`, proposes that one).
2. Ask the user to confirm or correct the two names. Then
   `bash ~/.claude/skills/ticket/config.sh set jira:<PROJECT> "<start>" "<done>"`, then run the event.
3. In a delegation, write the Tracker line instead of asking, and carry on with the task (the lead never waits for
   the answer):
   `Tracker: <KEY> move to done needs you: start=<start>, done=<done> | fix: say '<KEY> is live, confirm jira:<PROJECT> start=<start> done=<done> for <KEY>' in your main session`

"confirm jira:<PROJECT> start=<X> done=<Y> [for <KEY>]" from the user: run `config.sh set` with those
names. When it names a ticket, run that ticket's waiting event: `done` when the user said it is live, else `start`
(section 4: it moves only from To Do). Say the move in one line with the URL. When you can find that ticket's
delegation (a task.md with `Ticket: jira <KEY>`), update its Tracker line; otherwise leave it.

Exit 2: the config file is broken; report config.sh's message as a failure (section 5).

## 4. The events

Read the ticket's current status category first. When the event needs no move (start on a ticket
already past To Do, done on a ticket already in a Done-category status), say where it is
(`left in <its status>`) and stop: no mapping is needed, and none is proposed.

- `start`: work begins (planning, delegating or implementing). Move to the mapped `start`, or to the one
  you pick when there is no mapping (section 3), only from a To Do-category status (category key `new`).
  Any later status: leave it.
- `done`: the change was pushed to main and seen live on the real target (the user says
  "<KEY> is live"). Move to the mapped `done` unless the ticket is already there or in a Done-category
  status. Close only what the mapping names.
- A ticket already past the target: leave it and say so.
- The repo's own docs say its Jira status follows PRs (a PR-driven flow): leave the move to that
  flow and say so.

Say each move in one line with the ticket's full URL: `CFC-3362 moved to In Progress: https://<site>/browse/CFC-3362`.
When you picked the status, say so: `CFC-3362 moved to In Progress (status picked by me, no confirmed names for CFC): https://<site>/browse/CFC-3362`.

## 5. The Tracker line (in a delegation)

One line in task.md, right under the `Ticket:` line, replaced on every update, never a second one:

```
Tracker: <KEY> <what happened> [| fix: <what the user does>]
```

- `Tracker: CFC-3362 moved to In Progress`
- `Tracker: CFC-3362 moved to In Progress (status picked by the agent, no confirmed names for CFC)`
- `Tracker: CFC-3362 left in Code Review (already past In Progress)`
- `Tracker: CFC-3362 move to done needs you: start=In Progress, done=Done | fix: say 'CFC-3362 is live, confirm jira:CFC start=In Progress done=Done for CFC-3362' in your main session`
- `Tracker: CFC-3362 move to In Progress failed: <the tool's error> | fix: <the user's action, e.g. reconnect the Atlassian MCP or run acli jira auth login>`

Single quotes only, no `$` and no backticks in the line (strip them from a tool's error): the lead's done ping carries it verbatim. A failure never pauses the
task and never sends a ping of its own. Outside a delegation, say the same one line to the user.

## 6. Comments

Post a comment (for example the prod runbook) on the task's ticket through the same integration.
Say it in one line with the ticket's full URL.
