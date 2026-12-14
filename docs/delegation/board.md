# harlo board

An interactive kanban board of the delegated tasks on this machine, in the
terminal. It replaces `skills/delegate/board.sh` (read-only) with a board where
you select a task and act on it: open its lead's chat, read its summary, or start
a new task. Status: built, next to `board.sh` until the cutover below. Build and run:
`cd cli && go build -o harlo . && ./harlo board` (needs Go, `bash`, `hc`; `q` quits).

Terms (Board, Summary, Lead, Task) are defined in [`CONTEXT.md`](../../CONTEXT.md).

## Scope

- One command: `harlo board`. No other `harlo` commands: they would only wrap `hc`.
- This machine only, through `hc` only. No herdr app calls, so no workspace or tab
  placement.
- Parked, not in v1: tasks on other machines (see
  [ADR 0001](../adr/0001-task-state-lives-with-its-lead.md)), refresh on `hc events` instead of a tick.

## Stack and layout

- Go with Bubble Tea and Lip Gloss, code in `cli/` at the repo root, binary `harlo`.
- The board always stays on screen. Every other view (Summary, task.md, Request
  text, new task) is a popup drawn over the board, centred, with the board dimmed
  behind it; `esc` closes the popup. The board keeps refreshing under it.
- The one exception is attach: `tea.ExecProcess` hands the whole terminal to
  `hc attach` (another program's screen) and resumes the board when it detaches.

## Screen

The columns, card rows, signs, colours, sort order, ages and the 10 s refresh are
ported 1:1 from `board.sh` (described in its header comments and the `board.sh` row
of [`tool-mapping.md`](tool-mapping.md)). Two things change: the frame, and every
card is exactly 4 rows, each cut with `…` where `board.sh` wraps (the full title is
in the Summary):

```
 Plan          │ ▶ Doing                │ Checking        │ Needs you            │ Done
───────────────┼────────────────────────┼─────────────────┼──────────────────────┼────────────
 · starts aft… │▌▶ implementing step 2  │ ⧗ no progress   │ ⊘ prompt → attach  … │ ✓ landed
   Add rate l… │▌  Fix the login redir… │   Port scoreca… │   Migrate users ta…  │   Drop leg…
   build       │▌  build                │   research      │   build              │   build
   –           │▌  t-b-1212-fix-logi…   │   t-r-1211-sc…  │   t-b-1210-mig…      │   –
               │                        │                 │                      │
               │ ▶ researching sources  │                 │                      │
```

- Solid `│` between columns, a `─┼─` rule under the header, one blank row between
  cards. The columns and their `│` run down to the footer, however few cards they
  hold.
- The selected column's header carries `▶`; the selected card carries a `▌` bar on
  its left and a background: the bar in the card's urgency colour (red broken,
  magenta needs you, yellow check, green working, dim queued or done); the background a
  barely visible grey, the same for every urgency. Row 1 keeps its normal urgency colour.
- A column taller than the screen scrolls to keep the selected card visible and
  shows `↑ N more` / `↓ N more`, as today.
- With no tty it prints every card uncut, without colour, as today.

## Keys

| Key | Board | Summary popup | Text popup (task.md, Request) |
|---|---|---|---|
| `h` `l` `←` `→` | select column | | |
| `j` `k` `↓` `↑` | select card in the column | scroll | scroll |
| `Enter` | live lead: attach to it; otherwise: open the Summary popup | live lead: attach to it | |
| `i` | open the Summary popup of any card | | |
| `o` | | open task.md in a text popup | |
| `n` | open the new task popup | | |
| `x` | | | Request popup: delete it; failed intake: remove it; failed Request: delete it |
| `r` | | | can't-launch popup: retry the task; failed Request: re-queue it |
| `esc` | | close the popup | back to the previous popup, or the board |
| `q` | quit | close the popup | close the popup |

A popup fits inside the terminal (at most 80 % of its width and height) and scrolls
when its content is longer.

Attach is `HC_SESSION=<leads session> hc attach <current lead>`; `ctrl+\` detaches
and returns to the board. The current lead is the live terminal labelled
`task=<id>` (`hc ls --json --label task=<id>`), so a handoff (`t-<id>-<n>`) needs no
action from the user. A task with no live lead (launching, queued, dead, done,
landed) opens its Summary popup instead. A Request card (see New task) opens its text in a text popup instead.

## State

Every 10 s, and at once after an attach returns or a Request is written:

1. Rows: the existing awk `task_rows` from `skills/delegate/handoff-gate.sh`, run
   through bash over `DELEGATIONS_DIR` (default `~/.harlo/delegations`). It stays the
   only parser of the task.md header, shared with the hooks and the watcher.
2. Liveness: one `hc ls --json` per hc session (the leads session from
   `hc-session.sh`, plus `default` for legacy leads), as `board.sh` does.
3. Column and card state: `column_of` and `state_of` move from `board.sh` to Go,
   with the same rules and thresholds (`STALE_MIN`, `LAUNCH_STALE_MIN`, `DONE_DAYS`,
   `REFRESH_SEC`, same env overrides).

Nothing is cached on disk; every frame reads the files again.

## Summary

The view of one task, computed from its task.md (and checks.md) when opened,
never stored:

```
┌ b-1212-fix-login · build · ⊘ prompt → attach, answer it      12m (2h05) ┐
│ Fix the login redirect loop                                             │
│                                                                         │
│ Status    check · Now: running full check · Next: review                │
│ Blocked   -                                                             │
│ Lead      t-b-1212-fix-login-2 · live · iteration 2/8                   │
│ Repo      ~/Work/mine/app · build/b-1212-fix-login                      │
│                                                                         │
│ Your words                                                              │
│   login redirects back to /login after SSO on Safari, fix it…           │
│ Done when                                                               │
│   It's done when you can log in via SSO on Safari without a loop.       │
│ Open questions (need you)                                               │
│   1. Keep the legacy cookie fallback? (rec: drop)                       │
│ Intake read                                                             │
│   build: the words ask to fix a redirect loop in a repo                 │
│   repo taken from the words, ~/Work/mine/app                            │
│ Verdict   FAIL round 1 (verdict-1.md)                                   │
│ Checks    4/5 pass @ diff 3f2a…                                         │
│                                                                         │
│ Enter attach · o task.md · j/k scroll · esc close                       │
└─────────────────────────────────────────────────────────────────────────┘
```

| Field | Source |
|---|---|
| Header: id, type, card sign and text, age (total) | the card |
| Title | task.md H1 after the id |
| Status, Now, Next, Blocked | the `Status:` line |
| Lead, live or gone, iteration | `Lead:` and `Iteration:` fields, liveness from `hc ls` |
| Repo, branch (build only) | `Repo:`, `build/<id>` |
| Your words | `## Goal (the user's words)`, first 3 lines, `…` when longer |
| Done when | `## Done when` |
| Open questions | `## Open questions (need you)`, in full |
| Intake read | the lines of `## Decisions I made` starting `- Intake:`, without the prefix (what the intake read from the user's words: the type, the repo, defaults it took); hidden when there are none |
| Verdict | the last `Verdict:` line of `## Verdict` |
| Checks (build only) | the summary line of `checks.md` |

Sections are split on `## ` headings by Go. An empty or template-only section is
hidden. Left out on purpose: Done means, Plan, the other Decisions, Handoffs, Restart
(`o` shows them).

## New task (`n`), intake cards and pings

The board starts no task itself: it writes a Request into the intake queue
(`request.sh`), and the watcher starts one headless intake per Request. Queue, ids,
intake and the ping inbox are specified in [`intake-queue.md`](intake-queue.md).

1. `n` opens the new task popup: the cwd (the distinct `Repo:` values of the tasks on the
   board, or a typed path; an empty path means no repo), then the task text: `Enter`
   submits, `ctrl+enter` or `alt+enter` adds a line, `esc` cancels. There is no type to pick:
   the intake decides research or build from the words, and asks "which repo?" for a
   build it cannot place.
2. Submit runs `request.sh "<text>" [--repo <abs cwd>] --source board`; the popup
   closes. A failure shows on the bottom line and the popup keeps the text.
3. A pending Request (a file in `INTAKE_DIR`) is a Plan card: `· requested`, the first
   words, `request`, the repo folder name; Enter or `i` shows its text, `x` there deletes
   it while it is still pending.
4. A live intake (terminal labelled `role=intake`, its id from its `task=` label) is a Plan
   card `◌ intake` with the first words of its Request; once task.md exists the task's
   own card takes its place. A finished intake that exited non-zero is a red card
   `✖ intake failed → Enter`: Enter shows its output (`hc read`, by address), `x` there
   removes the terminal. An intake that exited 0 but left no task.md is the same kind of
   card, `✖ intake made no task → Enter` (output, `x` removes it); one that left its task
   is removed by the watcher.
   A Request dispatch could not start (`INTAKE_DIR/failed/`, with its `Error:` line) is a
   red Plan card `✖ dispatch failed → Enter`: Enter shows its text and the error, `r`
   re-queues it (moves it back into `INTAKE_DIR` under a free name), `x` deletes it.
5. A task paused by its intake shows in Needs you:
   - `Now: intake question`: `? → answer the intake question`. Enter opens a popup with
     the question (from `## Open questions (need you)`) and an answer field; submit runs
     `request.sh "<answer>" --id <id> --answer --source board`.
   - `Now: can't launch: <reason>`: `✖ can't launch → <reason>`. Enter opens a popup with
     the reason and the fix (the Status line's `Next:`); `r` there runs
     `request.sh "-" --id <id> --source board` to retry once fixed.
   - After the follow-up (the answer, or the retry) the task stays paused until its intake
     changes the Status, so it would still look unanswered. While a pending Request with its
     `Id:` is in `INTAKE_DIR` or an `intake-<id>` terminal is live, the card moves to **Plan**,
     dim: `◌ answered → resuming` (with the first words of the answer on row 2 when a pending
     Request holds it) or `◌ retrying`. The follow-up Request and intake get no cards of
     their own. Enter opens a read-only popup (no answer field, no `r`): the question (or the
     stop and its fix), `answer sent: <text>` (or `retry sent`; the text comes from the pending
     Request, else from `sent/`), and the note that a second answer (or retry) is refused until
     this one is processed, as `request.sh` refuses it. Once the intake has changed the Status,
     the task's own card takes over as usual.

Pings: every refresh the board reads `DELEGATIONS_DIR/.pings`. Lines past the last one
seen (`DELEGATIONS_DIR/.pings.seen` holds that line count) ring the terminal bell once and
open a pings popup listing only the unseen lines, newest first (`<id> · <text>`); a seen count
above the inbox's line count means it was truncated and counts as 0; Enter on one jumps to that task
(attach when its lead is live, else its Summary), `esc` closes it and marks all seen. On
start, unseen pings open the popup the same way.

A failed `hc` or `request.sh` call shows its error quoted on the bottom line; the board
keeps running and never retries on its own.

## Tests and cutover

- Go table tests for `column_of`, `state_of`, the card layout and the Summary
  projection, with the fixture cases of `skills/delegate/test-board.sh` and task.md
  fixtures next to the tests.
- `run-tests.sh` also runs `go test ./cli/...`.
- Once the board works for the user: delete `board.sh` and `test-board.sh`, move the
  `board.sh` row of `tool-mapping.md` and the `CLAUDE.md` layout line to `harlo board`,
  and point the column and card rules here.
