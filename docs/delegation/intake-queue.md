# Intake queue and Coordinator

How a new task gets started without the user typing `/delegate` in a session of his
own: anything writes a Request into the intake queue, the watcher dispatches it to the
Coordinator, and the Coordinator runs `/delegate` on it. Status: spec, not built.
Decision: [ADR 0002](../adr/0002-intake-is-a-file-queue-drained-by-the-watcher.md).
Terms: Request, Intake queue, Coordinator, Watcher in [`CONTEXT.md`](../../CONTEXT.md).

```
 producers                       queue (files)                    consumer
 board: n → popup ─┐
 loop / cron      ─┼─► request.sh ─► ~/.harlo/intake/*.md ─► watcher, every 15 s:
 any script, you  ─┘   (atomic)      one file = one Request     dispatch.sh
                                                                  │ Coordinator idle?
                                                                  │ claim oldest (mv → sent/)
                                                                  ▼ hc send coordinator
                                               Coordinator: runs /delegate, may ask the user,
                                               is the ping target, its hook sweeps done leads
```

## Request

A file `~/.harlo/intake/<YYYYMMDD-HHMMSS>-<n>.md` (`INTAKE_DIR` overrides the folder;
`<n>` makes names unique within a second):

```
Repo: /Users/localadmin/Work/mine/app
Source: board
Created: 2026-12-13 17:15

Fix the login redirect loop on Safari after SSO.
```

- `Repo:` optional: the folder `/delegate` treats as the repo (it reads a repo named in
  the user's words, SKILL.md step 2). Absent: `/delegate` decides as it does today.
- `Source:` who wrote it (`board`, a loop's name, `cli`). Informational.
- Body: the user's words, verbatim; never empty.
- Oldest first by file name.

## request.sh

`skills/delegate/request.sh "<text>" [--repo <path>] [--source <name>]`, the only way
in:

1. Refuses empty text or a `--repo` that is not a directory (exit 2, message on stderr).
2. Writes the Request to a temp file in `INTAKE_DIR` and `mv`s it to its final name, so
   a reader never sees half a file.
3. Makes sure the watcher is live in the leads session, starting it as `/delegate` does
   (SKILL.md, the `delegation-watch` start line) when it is not.
4. Prints the Request's path; exit 0.

## dispatch.sh

`skills/delegate/dispatch.sh`, run only by the watcher (one dispatcher, so there is no
race on the Coordinator). One call sends at most one Request:

1. No Request in `INTAKE_DIR`: exit 0.
2. Coordinator not live (`hc get coordinator --json` in the leads session): start it,
   exit 0 (it is sent to on a later call, once idle).
3. Coordinator status not `idle` or `done` (working, blocked, or still starting): exit 0.
4. Claim the oldest Request: `mv` it into `INTAKE_DIR/sent/`. A failed `mv` (gone):
   exit 0.
5. `hc send coordinator "/delegate <body>"` followed, when the Request has a `Repo:`, by
   a blank line and `Repo: <path>`.
6. Send failed: `mv` the Request back to `INTAKE_DIR`, print the error on stderr, exit 1.

`sent/` keeps every dispatched Request as history; nothing prunes it.

## Coordinator

A plain interactive Claude session (no agent file, no skill of its own):

```
HC_SESSION=<leads session> hc run --bg --no-parent --name coordinator \
  --label role=coordinator --cwd "$HOME" claude
```

- Started by `dispatch.sh` (step 2) or by the board's `c` key; a second start fails on
  the name, which hc keeps unique among live terminals, so there is never a second one.
- `/delegate` run inside it takes it as the ping target (`$HC_TERMINAL_ID`), so pings
  land there, and its UserPromptSubmit hook (`close-done-leads.sh`) sweeps done leads on
  every ping.
- It asks the user what `/delegate` asks (its one intake question); while it waits, its
  hc status is `blocked` and the queue waits too. The user answers by attaching (`c` on
  the board, or `HC_SESSION=leads hc attach coordinator`).
- Known limit: pings go to its terminal address; a killed and restarted Coordinator gets
  a new address, so older tasks' pings are refused (and recorded in their task.md).

## Watcher

`delegation-watch.sh` runs `dispatch.sh` every `DISPATCH_EVERY_SEC` (default 15); its
other checks stay every `CHECK_EVERY_MIN` (default 5). It does not exit while a Request
is pending or the Coordinator is working or blocked.
