# Intake queue and per-task intake

How a new task gets started without the user typing `/delegate` in a session of his
own: anything writes a Request into the intake queue; the watcher dispatches every
Request, up to `MAX_INTAKES` at once, to its own headless intake (`claude -p
"/delegate …"`), which writes the task's contract and launches its lead. An intake never
waits on a person: a question becomes task state the board shows, so a loop is never
blocked. Status: built. Use: `bash skills/delegate/request.sh "<text>" --type research|build [--repo <path>]`
(or `n` on `harlo board`) queues a Request; the watcher starts its intake within `DISPATCH_EVERY_SEC` (up to
`MAX_INTAKES` at once); a question or a stop shows on the board, where the answer or `r` writes a follow-up
Request; pings of these tasks land in the board's inbox. Env: `INTAKE_DIR`, `HARLO_LEADS_SESSION`,
`DELEGATIONS_DIR`, `DISPATCH_EVERY_SEC`, `MAX_INTAKES`.
Decisions: [ADR 0003](../adr/0003-one-headless-intake-per-task.md) (supersedes ADR 0002).
Terms: Request, Intake queue, Intake, Watcher in [`CONTEXT.md`](../../CONTEXT.md).

```
 producers                      queue (files)                watcher, every 15 s: dispatch.sh
 board: n → popup  ─┐                                         for each Request, up to MAX_INTAKES live:
 loop / cron       ─┼─► request.sh ─► ~/.harlo/intake/*.md ─►   id in code → hc run intake-<id>
 any script, you   ─┘                                           claude -p "/delegate …"
                                                                   │
            clear         → contract, lead launched, Ping: board, exit 0
            question      → task.md paused with the question, no lead, exit 0
            can't launch  → task.md with the reason and the fix, no lead, exit 0
            crash         → exit ≠ 0, terminal kept for its output
```

## Request

A file `~/.harlo/intake/<YYYYMMDD-HHMMSS>-<n>.md` (`INTAKE_DIR` overrides the folder):

```
Type: build
Repo: /Users/localadmin/Work/mine/app
Source: board
Created: 2026-12-13 17:15

Fix the login redirect loop on Safari after SSO.
```

- `Type:` `research` or `build`, required on a new Request: it fixes the id's prefix
  before any model runs.
- `Repo:` absolute path; required for `build`, optional for `research`.
- `Id:` only on a follow-up Request (an answer or a retry, below): the existing task's id.
- `Answer:` `yes` only on an answer Request: the body is the user's answer to the task's
  open question.
- `Source:` who wrote it (`board`, a loop's name, `cli`). Informational.
- Body: the user's words (or answer), verbatim; never empty.
- Oldest first by file name.

## request.sh

`skills/delegate/request.sh "<text>" --type research|build [--repo <path>] [--source <name>]
[--id <id> [--answer]]`, the only way in:

1. Refuses empty text, a missing or unknown `--type` on a new Request, a `build` without
   `--repo`, a `--repo` that is not a directory, or an `--id` whose task folder does not
   exist (exit 2, message on stderr). With `--id`, the type comes from the task, and the
   follow-up must fit it: the task is `paused` with `Now: intake question` for an answer or
   `Now: can't launch …` for a retry (read with `task_field`), no `intake-<id>` terminal is
   live, and no Request with that `Id:` is pending. Otherwise exit 2 with the reason, which
   the board shows on its bottom line.
2. Stores `--repo` as an absolute path (`cd && pwd -P`).
3. Publishes atomically (temp file, then `ln` + `rm`, so an existing Request is never
   replaced), holding the intake lock, and makes sure the watcher is live (passing the
   env overrides through `env`, since `hc run` drops the caller's environment: `INTAKE_DIR`,
   `HARLO_LEADS_SESSION`, `DELEGATIONS_DIR`, the watcher's tuning variables and `PATH`).
4. Prints the Request's path; exit 0.

## dispatch.sh

`skills/delegate/dispatch.sh`, run only by the watcher. One call starts as many intakes as
fit: while a Request is pending and fewer than `MAX_INTAKES` (default 3) terminals labelled
`role=intake` are live in the leads session:

1. Claim the oldest Request (`ln` + `rm` into `INTAKE_DIR/sent/`; a lost race: next).
2. Id: the Request's `Id:` when present; else, in code, `<r|b>-<MMDD>-<slug>`: `r` for
   research, `b` for build, `MMDD` today, slug the first words of the body lowercased,
   non-alphanumerics to `-` (runs collapse), at most 16 characters (hc names are at most 32
   and the terminal is `intake-<id>`: 32 − 7 − 7 − 2 = 16; a first run with 30 was rejected by hc),
   trimmed of `-`; when
   `DELEGATIONS_DIR/<id>` exists or an `intake-<id>` terminal is live, append `-2`, `-3`,
   … to the first free.
3. Start the intake in the leads session:
   `hc run --bg --no-parent --name intake-<id> --label task=<id> --label role=intake
   --cwd <Repo, else DELEGATIONS_DIR> env HARLO_PING=board <env overrides> claude -p
   "<prompt>" --disallowedTools AskUserQuestion` (an intake never asks, so the tool is
   off; the env overrides include `PATH` and the watcher's tuning, since `hc` starts the
   terminal with its own environment and a watcher an intake starts must keep them).
4. The Request cannot start: no or unknown `Type:` (and no `Id:`; never defaulted), a given
   `Id:` or a free id whose terminal name `intake-<id>` would exceed 32 characters, or
   `hc run` failing. It moves to `INTAKE_DIR/failed/` with an `Error: <message>` header
   line, the message is printed on stderr, and dispatch goes on with the next Request: one
   bad Request never blocks the queue. Nothing prunes `failed/`; the board re-queues or
   deletes from there.

Intake prompt, new task (and a retry after a stop: `Id:` without `Answer:`, the body
read again from the task's `## Goal (the user's words)`):
```
/delegate Id: <id> | Type: <type> | Repo: <repo or ->

<body>
```
Answer to an open question (`Answer: yes`):
```
/delegate resume Id: <id>

<body>
```

## /delegate as an intake

Unchanged when the user runs it in his own session. When its prompt starts with
`Id: <id>` or `resume Id: <id>` (it runs headless, with `HARLO_PING` set):

- **Id and type**: uses the given ones; never invents them.
- **Ping target**: `Ping: $HARLO_PING` (`board`), `Ping-session:` the leads session.
- **Step 6 question** (two readings, a blocker only the user can fix, a lint fix that
  changes what a row proves): asks nothing. Writes task.md as usual, puts the one
  question (brief, question, recommended option) under `## Open questions (need you)`,
  sets `Status: paused | Now: intake question | Next: answer it on the board`, does not
  launch, exits.
- **Stop** (delegations folder or repo not trusted, `git fetch origin main` fails): sets
  `Status: paused | Now: can't launch: <reason> | Next: <the user's fix>, then retry`,
  does not launch, exits.
- **`resume Id: <id>`**: appends the answer verbatim under `## Goal (the user's words)`,
  clears `## Open questions (need you)`, re-derives Done when and Done means, re-lints,
  then launches the lead as usual.

The contract (Done when, Done means) is always written by an intake, never by the lead.

## ping.sh and the board inbox

`ping.sh <id> "<text>"` when the task's `Ping:` is `board`: appends one line
`<YYYY-MM-DD HH:MM:SS><TAB><id><TAB><text>` to `DELEGATIONS_DIR/.pings` instead of `hc
send`; exit 0. Every other target: unchanged.

## Watcher

`delegation-watch.sh` runs `dispatch.sh` every `DISPATCH_EVERY_SEC` (default 15); its
other checks stay every `CHECK_EVERY_MIN` (default 5). Each cycle it removes finished
`role=intake` terminals that exited 0 and left `DELEGATIONS_DIR/<id>/task.md` (by
address); a non-zero exit, or an exit 0 that made no task, is kept for the board. It does not exit while a Request is pending or an intake is live. The intake lock
(`INTAKE_DIR/.lock`) closes the race between a new Request and the watcher exiting. It
never treats a task in `paused` with `Now: intake question` or `Now: can't launch` as a
dead or stalled lead (there is no lead yet).

## Removed

The Coordinator (ADR 0002): one long-lived session ran every intake one after another,
and one unanswered question held the whole queue.
