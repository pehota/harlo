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
  [ADR 0001](../adr/0001-task-state-lives-with-its-lead.md)), the Coordinator (`c`),
  refresh on `hc events` instead of a tick.

## Stack and layout

- Go with Bubble Tea and Lip Gloss, code in `cli/` at the repo root, binary `harlo`.
- The board always stays on screen. Every other view (Summary, task.md, intake
  output, new task) is a popup drawn over the board, centred, with the board dimmed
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

| Key | Board | Summary popup | Text popup (task.md, intake output) |
|---|---|---|---|
| `h` `l` `←` `→` | select column | | |
| `j` `k` `↓` `↑` | select card in the column | scroll | scroll |
| `Enter` | live lead: attach to it; otherwise: open the Summary popup | live lead: attach to it | |
| `i` | open the Summary popup of any card | | |
| `o` | | open task.md in a text popup | |
| `n` | open the new task popup | | |
| `esc` | | close the popup | back to the previous popup, or the board |
| `q` | quit | close the popup | close the popup |

A popup fits inside the terminal (at most 80 % of its width and height) and scrolls
when its content is longer.

Attach is `HC_SESSION=<leads session> hc attach <current lead>`; `ctrl+\` detaches
and returns to the board. The current lead is the live terminal labelled
`task=<id>` (`hc ls --json --label task=<id>`), so a handoff (`t-<id>-<n>`) needs no
action from the user. A task with no live lead (launching, queued, dead, done,
landed) opens its Summary popup instead. A starting card (intake, see New task) opens
its intake output in a text popup instead.

## State

Every 10 s, and at once after an attach returns or a new task starts:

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

## New task (`n`)

1. Pick a cwd: the distinct `Repo:` values of the tasks on the board, or type a path.
2. Type the task in a multi-line input: `Enter` submits, `ctrl+enter` adds a line,
   `esc` cancels. `alt+enter` also adds a line, for terminals that cannot tell
   `ctrl+enter` from `Enter` (no kitty keyboard protocol).
3. The popup closes and the board runs intake headless, in the leads session:
   `hc run --bg --no-parent --name intake-<n> --label role=intake --label ask=<first 40
   characters of the text> --cwd <path> claude -p "/delegate <text>"` (`<n>` the
   lowest free number; `--no-parent` keeps intake alive when the board quits). You
   stay on the board.
4. While the intake terminal is live, Plan shows a starting card for it,
   `◌ starting` (the ask, the user's first words, is on row 2), found through `hc ls --json --label role=intake` (so it
   survives a board restart). Enter on it shows its output (`hc read`) in a text popup. The board reads and removes
   an intake only by the terminal address `hc ls` gives, never by name.
5. Intake exits 0. The board reads its output (`hc read`) for a task id
   (`[rb]-<MMDD>-<slug>`) whose folder exists under `DELEGATIONS_DIR`, and that task's
   Status phase (from the `task_rows` of the same refresh; an unknown task keeps the intake).
   - Task exists and is no longer `launching`: the board removes the terminal
     (`hc rm`); the task's own card has appeared by then.
   - Task is still `launching`: `/delegate` writes task.md before its one intake
     question, so the question may be unanswered. The card turns
     `◌ launching → Enter`.
   - No such id (for example it stopped to ask a question it cannot ask headless):
     the card turns `◌ intake done, no task → Enter`.

   Enter on either card shows the output in a text popup, and the board removes the
   terminal (by address) when that popup closes. Every intake card shows the ask (the
   user's first words) on row 2.
6. Intake exits non-zero: the card turns `✖ intake failed → Enter`; Enter opens its
   output (`hc read`) in a text popup, and the board removes the terminal when the popup
   closes.

Headless means intake never asks: where `/delegate` would ask its one intake question
(SKILL.md step 4), it goes with its recommendation, and the user corrects the task
afterwards through its lead. Verify first while building: `/delegate` under
`claude -p` must finish without hanging on that question; if it hangs, intake runs
interactive instead and an idle intake card gets Enter to attach and `x` to close.

`/delegate` itself is unchanged and knows nothing about the board.

A failed `hc` call (run, attach, ls) shows its error quoted on the bottom line; the
board keeps running and never retries on its own.

## Tests and cutover

- Go table tests for `column_of`, `state_of`, the card layout and the Summary
  projection, with the fixture cases of `skills/delegate/test-board.sh` and task.md
  fixtures next to the tests.
- `run-tests.sh` also runs `go test ./cli/...`.
- Once the board works for the user: delete `board.sh` and `test-board.sh`, move the
  `board.sh` row of `tool-mapping.md` and the `CLAUDE.md` layout line to `harlo board`,
  and point the column and card rules here.
