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
  its left and a tinted background, both in the card's urgency colour (red broken,
  magenta needs you, yellow check, green working, dim queued or done): the bar in
  that colour, the background a dark shade of it.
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
| `c` | attach to the Coordinator (start it if not live) | | |
| `x` | | | Request popup: delete the Request |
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
| Verdict | the last `Verdict:` line of `## Verdict` |
| Checks (build only) | the summary line of `checks.md` |

Sections are split on `## ` headings by Go. An empty or template-only section is
hidden. Left out on purpose: Done means, Plan, Decisions, Handoffs, Restart (`o`
shows them).

## New task (`n`) and the Coordinator (`c`)

The board starts no task itself: it writes a Request into the intake queue, and the
watcher hands it to the Coordinator, which runs `/delegate`. Queue, dispatch and the
Coordinator are specified in [`intake-queue.md`](intake-queue.md).

1. `n` opens the new task popup. Pick a cwd: the distinct `Repo:` values of the tasks
   on the board, or type a path.
2. Type the task in a multi-line input: `Enter` submits, `ctrl+enter` adds a line,
   `esc` cancels. `alt+enter` also adds a line, for terminals that cannot tell
   `ctrl+enter` from `Enter` (no kitty keyboard protocol).
3. Submit runs `skills/delegate/request.sh "<text>" --repo <cwd> --source board`; the
   popup closes and you stay on the board. A failure shows on the bottom line and the
   popup keeps the text.
4. Plan shows each pending Request (a file in `INTAKE_DIR`, default `~/.harlo/intake/`)
   as a card: row 1 `· requested`, row 2 the user's first words, row 3 `request`, row 4
   the repo folder name. Requests sort after tasks of the same urgency, oldest first.
   Enter or `i` on it opens its text in a text popup; `x` in that popup deletes the
   Request (`rm` of its file, only while it is still in `INTAKE_DIR`).
5. Once dispatched the Request leaves `INTAKE_DIR` and its card goes; the task's own
   card appears in Plan as `launching` when `/delegate` writes its task.md.

`c` attaches to the Coordinator (`HC_SESSION=<leads session> hc attach coordinator`,
`ctrl+\` back), starting it first when it is not live (the start line in
`intake-queue.md`). The footer shows its state from `hc get coordinator --json` on each
refresh: `coordinator: idle` (dim), `working` (green), `blocked → c` (magenta: an intake
question or a permission prompt waits, and the queue waits with it), `not running`
(dim), `starting` (dim: live, no status yet), `error` (red). `dispatch.sh` sends only while it is `idle`.

`/delegate` itself is unchanged and knows nothing about the board.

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
