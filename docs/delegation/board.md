# harlo board

An interactive kanban board of the delegated tasks of all your machines, in the
terminal, where you select a task and act on it: open its lead's chat, read its
summary, or start a new task. Build and run:
`bash install.sh && harlo board` at the top of the repo (needs Go, `bash`, `hc`; `q` quits). A plain `go build`
has no version, so other machines cannot be compared with it.

Terms (Board, Summary, Lead, Task) are defined in [`CONTEXT.md`](../../CONTEXT.md).

## Scope

- The board is `harlo board`. The binary's other commands are in [machines.md](machines.md) §2.
- This machine and the other machines on harlo's list (`harlo machine add`). The other machines' part of
  the board (cards, machine lines, refresh, pings) is specified in [machines.md](machines.md) §3; this
  document says how it shows here. With no other machine on the list the board reads only this one.
- Every key works on a card of another machine and acts there. While that machine is reconnecting, offline,
  incompatible or its `harlo task ls` fails, the keys that need it do nothing (see Keys); its line above the footer
  says why.
- No herdr app calls, so no workspace or tab placement.

## Stack and layout

- Go with Bubble Tea and Lip Gloss, code in `cli/` at the repo root, binary `harlo`. One dependency beyond the UI: `fsnotify`, for the folder watch (see State).
- The board always stays on screen. Every other view (Summary, task.md, artifacts, Request
  text, new task) is a popup drawn over the board, centred, with the board dimmed
  behind it; `esc` closes the popup. The board keeps refreshing under it.
- The one exception is attach: `tea.ExecProcess` hands the whole terminal to
  `hc attach` (another program's screen) and resumes the board when it detaches.

## Screen

One card per task folder under `DELEGATIONS_DIR` (of every machine on the list) that holds a task.md, in the column of its
`Status:` phase word. This section is the whole rule set of the board's look; the code is
`cli/state.go` (columns, states), `cli/card.go` (card rows), `cli/board.go` (sort, times) and
`cli/layout.go` (frame, scroll, colours).

### Columns

| Phase word of `Status:` | Column |
|---|---|
| `plan`, `queued`, `launching` | Plan |
| `verify`, `check`, `review` | Checking |
| `paused`, `landing` | Needs you |
| `pr` with Now `approved, ready to merge`, `mergeable, ready to merge` or `merged, update main` | Needs you |
| `pr`, any other Now | Checking |
| `done` of a build that waits for landing (type not research, Now not `stopped…` and not `…never launched…`) | Needs you, whatever its age |
| `done` (research, or a build that was stopped or never launched), `landed` | Done while `Updated:` is within `DONE_DAYS` (3 days); older, or no usable `Updated:`, is not shown |
| anything else (`implement`, an unknown word, no Status) | Doing |

A task paused by its intake whose follow-up is on its way (see New task) is shown in Plan.

The Done column is grouped by date: one group per local calendar date of `Updated:`, newest date
first, the cards of a date in their usual order. Each group starts with a header row, `▾ <date> (<count>)`
when open or `▸ <date> (<count>)` when folded (`<date>` is `YYYY-MM-DD`, `<count>` the cards of that
date). At most one date is open: its cards show under its header, every other date shows only its
header. By default the newest date is open. The open date is kept across refreshes; when it is no
longer in the column (its cards aged past `DONE_DAYS` or moved) the newest date opens instead, unless
the user folded the open date, then every date stays folded. A header is selected like a card.

### Card state: sign, text, colour

A card is exactly 4 rows (see Card rows). The first rule that matches gives its sign and urgency;
colour is the urgency: red broken, magenta your turn, yellow check, green fine, dim waiting or
finished.

| When | Row 1 | Urgency |
|---|---|---|
| done build that waits for landing | `✓ → L land · P open PR` | magenta |
| `pr`, Now `opening PR` | `… opening PR` | dim |
| `pr`, Now `publish round <n>` or `publishing round <n>` | `… publishing round <n>` | dim |
| `pr`, Now `waiting for review` | `· PR → waiting for review` | dim |
| `pr`, Now `approved, ready to merge` | `✓ approved → M merge` | magenta |
| `pr`, Now `mergeable, ready to merge` | `· no approval yet → M merge` | magenta |
| `pr`, Now `merged, update main` | `✓ merged → update local main` | magenta |
| `pr`, Now `can't read PR` | `⧗ can't read PR → gh auth status` | yellow |
| `pr`, any other Now | `· PR → <Now>` | dim |
| `landing` (land.sh was interrupted) | `✓ → land: rerun to finish` | magenta |
| `done` research | `✓ → read the report` | dim |
| `done` build that was stopped and has a `PR:` line | `✗ stopped → P resume the PR` | dim |
| `done` build that was stopped, dropped (`Now: stopped, dropped`) or never launched, no `PR:` line | `✗ <Now up to its first comma>` (`✗ stopped`, `✗ declined`) | dim |
| `landed` | `✓ landed` | dim |
| `launching`, `Updated:` over `LAUNCH_STALE_MIN` (15 min) ago | `⧗ setup stuck → check /delegate` | yellow |
| `launching` | `… setting up` | dim |
| `paused`, Now `intake question` | `? → answer the intake question` | magenta |
| `paused`, Now `can't launch: <reason>` | `✖ can't launch → <reason>` | magenta |
| `paused`, `Blocked by:` a task that is running (or queued, paused), `On unblock: resume …` | `· blocked by <slug> → auto` | dim |
| `paused`, `Blocked by:` a running task, `On unblock: ask` (also when the blocker is done and waits to land) | `· blocked by <slug> → your call` | dim |
| `paused`, `Blocked by:` a task done or landing (waits to land), `On unblock: resume …` | `· resumes when <slug> lands` | dim |
| `paused`, `Blocked by:` a landed task, `On unblock: ask` | `? <slug> landed → <Next>` | magenta |
| `paused`, `Blocked by:` a landed task, `On unblock: resume …` | the card of the working lead (`▶ <Now>`, or the rows below for its hc status): the watcher is resuming it | by hc status |
| `paused`, `Blocked by:` a task that stopped or failed (either mode) | `✖ blocker <slug> stopped → <Next>` | magenta |
| `paused` build with a `PR:` line, `Now:` is `PR rounds stopped` | `? PR rounds stopped → P resume the PR` (the reason is in the Summary) | magenta |
| `paused`, Blocked on set (not `-`, not empty) | `? <Now> → <Next>` (`? <Now>` when Next is empty) | magenta |
| `paused`, Blocked on `-` or empty | `? → answer the ping` | magenta |
| `queued`, `Now:` is `waiting for a lead slot`, `waiting for its intake` or `waits for you to land <ids>` | `· <Now>` | dim |
| `queued` | `· queued → <Now>` when Now is one of the watcher's reasons (`waiting for a lead slot`, `waiting for its intake`, `waits for you to land …`); otherwise, whatever Now says, `· queued → starts after <ids>`: the `After:` ids that are not yet done, in `pr`, landing or landed (a predecessor with no card counts as finished), or `starts after its predecessor` when none are unfinished | dim |
| any other phase, no live lead | `✖ → restart from task.md` | red |
| live lead, hc status `error` | `! → read screen, restart` | red |
| live lead, hc status `blocked` | `⊘ → attach, answer it` | magenta |
| live lead, hc status `idle` or `done` | `■ <Now>` (`■ stopped → read screen, nudge` when Now is empty) | yellow |
| live lead working, `Updated:` over `STALE_MIN` (30 min) ago | `⧗ <Now>` (no progress) | yellow |
| live lead working | `▶ <Now>` (`▶ working` when Now is empty) | green |

`<slug>` is the blocker's id without its `MMDD-type-` prefix (`1218-build-harlo-board` is `harlo-board`),
so the line fits 40 columns; `<Next>` is the `Next:` of the paused task (`answer the ping` when empty or `-`).
The blocker's state comes from its own row: landed is `Status: landed` (a landed task whose row the board
no longer shows is read from its task.md); done is `Status: done`, `pr` or `landing`; stopped is a blocker whose
task.md is missing, whose `Now:` starts with `stopped` or `cancelled` or says `never launched`, or whose lead
is not live (the cases the watcher's chain-cancel treats as a dead predecessor); anything else is running.
`On unblock:` is `resume "<message>"` (the first word counts) or `ask`; unset, or any other first word, counts as `ask`.

A task in `pr` waits with no lead ([pull-requests.md](pull-requests.md)). While a round runs (header line
`PR round: <n>`, round 0 included) the task has a normal phase and the rules of that phase apply, with
`PR: ` before the Now on the `▶`, `■`, `⧗` and `·` rows (`▶ PR: <Now>`).

A done, landed or landing task, a task in `pr` and a launching task are never judged by their lead. A lead is live
when an hc terminal of that name is live in the leads session (or `default`, for legacy leads).
`⚠ no triage` (yellow) replaces row 1 when the card's urgency is yellow, green or dim, for a task past
plan (not `plan`, `queued`, `launching`, `pr`, no Status) whose `## Triage` block has no `Verdict:` line;
a task without the block is exempt, and a dead, crashed, paused or prompt card keeps its own row 1.

Row 1 of a paused card with Blocked on set shows its full `? <Now> → <Next>` text: it is the lead's
own state, and the card reads `Next:` and `Blocked on:` from the `Status:` line for it.

### Card rows

| Row | Content |
|---|---|
| 1 | `<sign> <text>` in the urgency colour, the time right-aligned; the text is cut with `…` where the time needs the room; two times win over the whole text, leaving the sign alone, and where even that does not fit the first time shows alone |
| 2 | the title (the H1 after the id; the id when empty), indented 2 |
| 3 | the type, `build` or `research`, grey 244, indented 2; a card of another machine adds ` · <machine>`, with the symbol and colour of [machines.md](machines.md) §3 (Cards), and is dim when that machine is offline |
| 4 | a task under way whose plan has steps: its progress, `▰▰▱▱▱ 2/5`, in the urgency colour with the started steps half-lit or blinking, indented 2 (see Plan progress) |
| 4, every other card | `<machine>/<lead>` dim, indented 2: the live lead's machine (this host, or the other machine's name, when no live lead), the `Lead:` name, `–` when none |

Every row is cut with `…` at the column width; nothing wraps.

Time on row 1:

| Card | Time |
|---|---|
| Done column (a landed build, finished research, a stopped build) | `<lead time> (<cycle time>)`: `2h05 (1h50)` |
| every other card but a queued one (a done build waiting to land, `landing` and `pr` too) | `<time in status> (<cycle time>)`: `12m (1h50)` |
| queued, Request, intake | none |

| Time | From | To |
|---|---|---|
| in status | when the status word last changed; a new wait under the same word does not restart it | now |
| lead | `Created:`, else `goal.txt`'s mtime | now; in the Done column `Updated:` |
| cycle | the first lead's session start | as the lead time |
| agents (Summary only) | the `agent_seconds` row of `scorecard.md` of a done, landed or landing task: how long agents worked, never above the lead time | |

The time in status and the start of the cycle come from the task's `timeline.log`
([long-running.md](long-running.md) §3.8); a change that was logged late counts from the `Updated:` of its Status
line. A time that is not known is left out, never guessed: a time in status alone reads `12m`, a cycle time alone
keeps its brackets, `(1h50)`, a lead time alone in Done reads `2h05`, and with neither the card shows no time. A
card outside Done never shows the lead time (its Summary names it). Not known are the cycle time of a task whose
log holds no start, the time in status when the log is missing or behind the Status line, or began on a task
already under way, and both on a task of another machine with an older harlo, which sends neither. `agents` is
missing without the file or the row, with `n/a`, and on a task that has just finished until the sweep has scored
it.

Time in status is one unit (`12m`, `3h`, `2d`), the others two (`45m`, `2h05`, `1d3h`).

The age of `Updated:` is not on the card: it marks a card stale, hides an old Done card and is the Summary's last
update. An age that is missing, unparsable or in the future (a negative age) is unknown: it never marks a card
stale, and hides a done or landed task.

#### Plan progress

A step is a line of task.md's `## Plan` that starts with `- [ ] ` (open), `- [~] ` (started) or `- [x] `
(done), not indented. Every other line of the section is a note and is not counted. The board counts on every read; nothing
else is stored. The lead writes and ticks the steps (`agents/lead.md`).

Under way is every phase except `launching`, `queued`, `pr`, `done`, `landing` and `landed`: a paused,
stale, blocked, crashed or lead-less task and a running pull request round count as under way.

The bar has one block per step, at most 10 and at most what the column leaves beside the count: `▰` for
done, then `▰` half-lit (the card's colour, faint) for started, then `▱` for open. The count is
`<done>/<total>`. A longer plan is scaled down: the bright blocks are the done steps' share and all lit
blocks the done and started steps' share, both rounded down, so the last block turns bright only when every
step is done; a started step keeps at least one half-lit block while the bar has one that is not bright.
In a narrow column the blocks go first, then the indent; the count is cut only where it cannot fit alone.

The half-lit blocks blink while the task's lead works: one second half-lit, one second in the card's full
colour, all blinking cards together. A lead works when it is live with hc status `working`, so a card with
`⧗` or `⚠ no triage` can blink too. On a paused task, and with a lead that is idle, at a prompt, crashed or
gone, the blocks stay half-lit and still. So do those of another machine that is reconnecting, offline or
whose last read failed: whether a lead runs there is not known then. The board switches the blocks with a
timer of its own that only redraws and runs only while a card blinks.

Without colour (a pipe) started and done blocks are the same `▰`; the count tells them apart. On a card
that is dim as a whole they look alike. An older harlo on another machine sends no started count, so its
cards show no half-lit blocks.

### Footer

The last row of the board. With a card selected it reads
`<id> · <state> · <actions> │ <n> unseen pings · n new task · q quit`:

- `<id>` is the task id (`<machine>/<id>` for a card of another machine), the Request's file name
  (`failed/<file name>` when it could not start) or `intake-<id>`. A date header shows its own text (`2026-12-12 (3)`) and no state.
- `<state>` is the state behind row 1 without what follows its `→`: `ready to land` for a build that waits for
  landing, `ready to merge` (`no approval yet, ready to merge`), `queued: …` and `PR: …` for the `queued → …` and
  `PR → …` rows, `running` for a live intake.
- `<actions>` are the keys that do something on this card now, in this order; no other action key does anything,
  but for `i` where it opens the same as `Enter`, which is not named: `Enter` with what it
  opens (`open chat`, `summary`, `answer`, `see the answer sent`, `see the retry sent`, `why it can't launch`,
  `open the request`, `see why it failed`, `open this date`, `fold this date`), `i summary` where `i` opens
  something other than `Enter`, `L land`, `M merge`, `P open PR` or `P resume the PR`, `b go to blocker`, `D drop`.
- After the one `│` come the unseen pings, when there are any, and the general keys.

With no card selected (an empty column) there is no `│`: `h/l column · j/k card · n new task · m machines · q quit`,
then the unseen pings and the time of the last load (`updated 15:04:05`); `m machines` only with other machines on
the list. The card's actions and the unseen pings are in the terminal's normal colour, the rest is dim.

On a terminal too narrow for the line of a card, `n new task · q quit` goes first (with the `│` when no pings are
left behind it), then the end of the id and state is cut with `…`; the actions and the pings are cut only when that is
not enough. The line of an empty column is cut at its end.

In place of all this the footer shows, the first of: the question of a key pressed once, an error, what is running,
that the tasks or the list of machines cannot be read, and that `harlo` on this machine was updated.

### Sort

Within a column cards group by urgency (red, magenta, yellow, green, dim), each group newest
`Updated:` first, ties by id A to Z, a missing or bad `Updated:` last. In Plan, intake cards, then
Request cards (oldest first), follow the tasks of their urgency.

### Thresholds

`STALE_MIN` 30, `LAUNCH_STALE_MIN` 15, `DONE_DAYS` 3, `REFRESH_SEC` 60 (at least 1; the fallback tick, see State), each overridable by
an env var of the same name; `DELEGATIONS_DIR`, `HARLO_LEADS_SESSION` and `INTAKE_DIR` too.

### Frame

```
 Plan          │ ▶ Doing                │ Checking        │ Needs you            │ Done
───────────────┼────────────────────────┼─────────────────┼──────────────────────┼────────────
 · starts aft… │▌▶ implementing step 2  │ ⧗ no progress   │ ⊘ prompt → attach  … │ ▾ 2026-12-1…
   Add rate l… │▌  Fix the login redir… │   Port scoreca… │   Migrate users ta…  │
   build       │▌  build                │   research      │   build              │ ✓ landed
   –           │▌  ▰▰▱▱▱ 2/5            │   t-r-1211-sc…  │   t-b-1210-mig…      │   Drop leg…
               │                        │                 │                      │   build
               │ ▶ researching sources  │                 │                      │   –
               │                        │                 │                      │
               │                        │                 │                      │ ▸ 2026-12-1…
```

- Solid `│` between columns, a `─┼─` rule under the header, one blank row between
  cards. The columns and their `│` run down to the footer, however few cards they
  hold.
- The selected column's header carries `▶`; the selected card carries a `▌` bar on
  its left and a background: the bar in the card's urgency colour (red broken,
  magenta needs you, yellow check, green working, dim queued or done); the background a
  barely visible grey, the same for every urgency. Row 1 keeps its normal urgency colour.
- A column taller than the screen scrolls on its own to keep the selected card visible: a column
  that does not fit shows `↑ N more` and `↓ N more` rows (blank when nothing is hidden).
- With other machines on the list: each one that needs attention has one line above the footer
  ([machines.md](machines.md) §3, Machine lines). While one machine is chosen,
  the top line reads `Showing <name> · m to change`. A machine has one line even with several causes, the first of:
  unknown to this machine (`<id>: unknown · harlo machine rm <id>`), offline, reconnecting, `harlo task ls` failed,
  incompatible, Claude logged out, `cannot start the watcher: <cause>`, needs an update, an older or newer version, a read that
  worked only in part.
- With no tty it prints the board of this machine once, every card uncut (rows wrap to the column width instead of
  being cut), without colour, selection or bar; `hc` errors go to stderr.

## Keys

A key that does not fit the selected card does nothing, on the board and in the Summary popup: no text, no
question, no script. The footer and the Summary popup's last line name the ones that fit; the footer leaves out `i`
where it opens the same as `Enter`. A key that needs another
machine fits only while that machine can be used; `b`, a Request's text, a date header and an answer the board kept
need no machine.

| Key | Board | Summary popup | Text popup (task.md, Request, artifact) | Artifacts popup |
|---|---|---|---|---|
| `h` `l` `←` `→` | select column | | | |
| `j` `k` `↓` `↑` | select card in the column (a Done date header counts as a card) | scroll | scroll | choose a file |
| `Enter` | what the footer says: attach to a live lead, the answer form of an intake question, why a task can't launch, the text of a Request, the output of a failed intake; otherwise the Summary popup | live lead: attach to it | | open the file in a text popup |
| `Enter` on a Done date header | open that date and fold the open one; on the open date's header: fold it (every date folded) | | | |
| `i` | open the Summary popup of a task card (a Request or failed intake card: what `Enter` opens) | | | |
| `o` | | open task.md in a text popup | | |
| `n` | open the new task popup | | | |
| `b` | on a queued card with an unfinished `After:` predecessor select that predecessor's card; else on a card with `Blocked by:` select its blocker's card (nothing otherwise, or when the card is not on the board) | | | |
| `L` | land the selected build (waiting for landing or `landing`, no pull request), on the second press | land this build (same rule) | | |
| `P` | open a pull request for the selected done build, or resume the one of a stopped or `PR rounds stopped` build | the same for this build | | |
| `M` | merge the selected PR that is ready, on the second press | the same for this PR | | |
| `D` | drop the selected task (not landing or landed, no pull request), on the second press | the same for this task | | |
| `x` | | | Request popup: delete it; failed intake: remove it; failed Request: delete it | |
| `r` | | | can't-launch popup: retry the task; failed Request: re-queue it | |
| `m` | with other machines on the list: choose whose cards show, all or one machine | | | |
| `u` | update or install harlo on the machine of a machine line (this machine when it is the older one) | | | |
| `a` | log in to the machine of a machine line | open the artifacts popup | | |
| `esc` | | close the popup | back to the previous popup, or the board | back to the Summary |
| `q` | quit | close the popup | close the popup | close the popup |

`L` runs `skills/delegate/land.sh <id>` in the background and, when it ends, opens a text popup
with its combined output: `<id> · landed` on exit 0 (the output includes the last full check's result, a first-line warning when it failed, and the push command), `<id> · land
failed` with the error and the output otherwise.
`L` fits a build with no `PR:` line that waits for landing (`done`, not stopped, not never launched) or whose
Status is `landing`. The board adds no landing logic and never pushes: `land.sh` decides, refuses safely
(dirty main, conflict, wrong state, open PR) and changes the Status, and the next refresh moves the card.
The first `L` only shows `wait 1s, then press L again to land <id> (local main, no push)` on the footer (in the
Summary popup: on its footer); `L` again on the same card lands. Any other key cancels, and so does a refresh after
which the card cannot be landed any more. An `L` less than a second after the last one does not count and starts the
second anew: with Caps Lock on a held `l` sends `L` again and again, and most terminals do not tell that from presses.

`P` runs `skills/delegate/pr.sh open <id>` for a done build that waits for landing (not stopped, not
never launched), and for one with a `PR:` line that was stopped or is paused with `PR rounds stopped`, whose pull request it resumes. `M` runs `pr.sh merge <id>` for a task in `pr` whose Now is `approved, ready to merge`
or `mergeable, ready to merge`. A merge deploys, so the first `M` only shows
`press M again to merge <id> (this deploys)` on the footer (in the Summary popup: on its footer); `M`
again on the same card merges. Any other key cancels, and so does a refresh after which the card is not
ready any more. `pr.sh` decides and refuses;
the result popup is as for `L`: `<id> · opening PR` or `<id> · merged` on exit 0, `<id> · open PR failed`
or `<id> · merge failed` otherwise. A land is cut off after 2 minutes, opening a PR after 5, a merge
after 10, a drop after 5.

`D` runs `skills/delegate/drop.sh <id>` for any task that is not landed or landing and has no pull request: running,
paused, queued, dead or done. It stops the lead, removes what the task created and its checkout, and keeps the branch,
the results and the records ([build-tasks.md](build-tasks.md) §9, Cleanup). The first `D` only shows
`press D again to drop <id> (stops it, keeps the branch)`; `D` again on the same card drops it, and any other key
cancels, as with `L` and `M`. The card moves to Done as `✗ stopped`, and nothing asks to land it.

`L`, `P`, `M` and `D` share one guard per machine: one of them runs at a time there (the footer shows `landing <id>…`,
`opening PR for <id>…`, `merging <id>…` or `dropping <id>…` meanwhile, and another press says it is already running). The
result popup replaces any popup open when the script ends; a new task or answer form keeps its text and
gets the result as a footer line.

On a card of another machine they run `harlo task land`, `harlo pr` or `harlo task drop` there. Closing the board leaves the run going, and a
second board that presses the same key waits for the same run. Its popup names the machine: `<id> · landed · <machine>`,
`… failed` (it ran and failed), `… not confirmed` (the line was lost, it may have run) or `… not started` (nothing was
sent). A land there shows `harlo task push <id> --machine <machine>`.

`u` and `a` run `harlo update`, `harlo install` or `harlo machine login` (with no machine line that offers the key
they do nothing) in the whole terminal, wait for
`Press Enter to return to the board.` and read that machine again. When several lines offer the key, a popup asks
which machine. After an update of this machine the footer asks to press `q` and open the board again.

A popup fits inside the terminal (at most 80 % of its width and height) and scrolls
when its content is longer. It is as wide as its longest row needs (the whole body, so
scrolling does not resize it, the title with its right-hand header, and the footer),
up to that maximum; the Summary and the pings popup are at most 100 columns. Long text
wraps at the maximum. The New task and Answer forms keep their fixed width.

Attach is `HC_SESSION=<leads session> hc attach <current lead>`; `ctrl+\` detaches
and returns to the board. The current lead is the live terminal that
`Lead:` in task.md names, else the first live one labelled `task=<id>`, so a handoff (`t-<id>-<n>`) needs no
action from the user, also while the old lead is still live. A task with no live lead (launching, queued, dead, done,
landed) opens its Summary popup instead. On another machine the board opens a terminal there that runs
`harlo lead attach <id>`, attaches to it, and removes it when the user is back, or once the machine can be read again when the line was lost; the lead keeps running. Summary, task.md
and the output of a failed intake there come from `harlo task show <id>`, artifacts from `harlo task artifacts <id>`. While that machine cannot be used, `Enter` and `i`
on its task and intake cards and `a` in a Summary of one of its tasks do nothing (`Enter` still brings back a kept
answer), and Enter on a ping of one of its tasks says why. A fix that must run there shows as `on <machine>: <command>`, a missing repo trust as `run: harlo task trust <id> --machine <machine>`. A Request card (see New task) opens its text in a text popup instead.

## State

A load runs when something changed (see Refresh), every `REFRESH_SEC` (60 s) as a fallback, and at
once after an attach returns or a Request is written:

1. Rows: the existing awk `task_rows` from `skills/delegate/handoff-gate.sh`, run
   through bash over `DELEGATIONS_DIR` (default `~/.harlo/delegations`). It stays the
   only parser of the task.md header, shared with the hooks and the watcher.
2. Liveness: one `hc ls --json` per hc session (the leads session from
   `hc-session.sh`, plus `default` for legacy leads).
3. Column and card state: the rules of the Screen section, in Go.

Nothing is cached on disk; every load reads the files again. `harlo task ls` prints the same read for another board,
which computes the cards from it with its own rules.

### Refresh

The board reloads on change, not on a short tick (the blink of Plan progress reloads nothing). Two sources feed one signal:

- Folders (`fsnotify`): `DELEGATIONS_DIR` and each task folder directly in it, `INTAKE_DIR` and its
  `failed/` and `sent/`. The watches are not recursive: a folder that appears later is added on its
  create event. A missing folder is left to the tick. Changes that count: a `task.md` in a task
  folder, `.pings`, a task folder created or removed, a `.md` Request file in `INTAKE_DIR`, `failed/`
  or `sent/`, and `failed/` or `sent/` created or removed. Ignored: chmod events, temp names
  (`.tmp` prefix or `.tmp.` inside: the half-written files before an atomic `mv`),
  `.pings.seen`, every other file. A watcher error (an overflow may have dropped events) counts as
  one change.
- `hc events --json`, one stream per hc session (the leads session, plus `default` when it differs).
  The first line is the snapshot and counts as a change. After it: `created`, `finished`, `removed`,
  `lost`, `restarted`, `labels`, `status` and `missed` count; `heartbeat` only proves the stream is
  alive. A line whose terminal is on another machine (name with a `/`, `machine/t7`) is dropped.
  A stream is restarted when it ends (EOF, `hc` exit) or sends no line for 45 s (three missed
  heartbeats), after a wait of 1 s that doubles with each restart that got no snapshot, up to 30 s.
  Each restart signals one change, since changes during the gap were not seen.

Signals merge, and the first one of a burst starts a 100 ms wait; when it ends, one load runs (a
`task.md` replace is about five events in 50 ms). A signal during a load joins the reload that
follows it, as any action does. Other machines are read on their own, every 15 s and after an action there
([machines.md](machines.md) §3, Refresh). If the folder watch cannot start, the board runs on the tick alone,
and without `hc events` the folder watch still works.

## Summary

The view of one task, computed from its task.md, timeline.log, scorecard.md, checks.md, full.md,
`pr/` folder and the ping inbox when opened, never stored:

```
┌ b-1212-fix-login · build · ⊘ prompt → attach, answer it       12m (2h05) ┐
│ Fix the login redirect loop                                              │
│                                                                          │
│ Status    check · Now: running full check · Next: review                 │
│ Time      lead 2h30 · cycle 2h05 · last update 4m ago                    │
│ Blocked   -                                                              │
│ Lead      t-b-1212-fix-login-2 · live · iteration 2/8                    │
│ Repo      ~/Work/mine/app · build/b-1212-fix-login                       │
│                                                                          │
│ Plan 2/5                                                                 │
│   [x] Reproduce the loop                                                 │
│   [x] Keep the session cookie on the redirect                            │
│   [ ] Checks                                                             │
│   [ ] Commit and rebase, full check                                      │
│   [ ] Review                                                             │
│ Your words                                                               │
│   login redirects back to /login after SSO on Safari, fix it…            │
│ Inputs                                                                   │
│   - b-1210-schema: build/b-1210-schema                                   │
│ Done when                                                                │
│   It's done when you can log in via SSO on Safari without a loop.        │
│ Open questions (need you)                                                │
│   1. Keep the legacy cookie fallback? (rec: drop)                        │
│ Intake read                                                              │
│   build: the words ask to fix a redirect loop in a repo                  │
│   repo taken from the words, ~/Work/mine/app                             │
│ Verdict   FAIL round 1 (verdict-1.md)                                    │
│ Checks    4/5 pass @ diff 3f2a…                                          │
│                                                                          │
│ Enter attach · o task.md · a artifacts · D drop · j/k scroll · esc close │
└──────────────────────────────────────────────────────────────────────────┘
```

| Field | Source |
|---|---|
| Header: id, type, card sign and text, the card's time | the card (see Card rows) |
| Title | task.md H1 after the id |
| Status, Now, Next, Blocked | the `Status:` line |
| Time | `lead <time> · cycle <time> · agents <time> · last update <age> ago` (see Card rows), each part left out when unknown; hidden when none is known |
| Lead, live or gone, iteration | `Lead:` and `Iteration:` fields, liveness from `hc ls` |
| Repo, branch (build only) | `Repo:`, `build/<id>` |
| Lead said (`done`, `pr`, `landing`, `landed` only) | the text of the last `done: ` ping of the task in `DELEGATIONS_DIR/.pings`, without `done: <id> ` |
| Full (build, `done`, `pr`, `landing`, `landed` only) | `Result:` of `full.md` and the diff of its first line: `<result> @ diff <hash>` |
| Report (`done`, `pr`, `landing`, `landed` only) | the absolute path of the task's `artifacts/report.md`, else its `report.md`, when it exists |
| Polish skipped (`done`, `pr`, `landing`, `landed` only) | `## Polish skipped` |
| Follow-ups (`done`, `pr`, `landing`, `landed` only) | `## Follow-ups` |
| PR | the `PR:` header line (else `url` of `pr/state.json`) |
| CI, Review | `checks` and `review` of `pr/state.json` |
| Held replies | the `hold: true` replies of the latest `pr/round-<n>.json`, in full |
| Comments not acted on | `ignored` of `pr/state.json`: author and URL |
| Rounds | one line per `pr/round-<n>.json`: replies counted by class (`fixed`, `nit`, `answered`, `disagreed`, `asked`, `held`), then the number of CI reruns: `round 1: 2 fixed, 1 nit, 1 CI rerun`; `no replies` when empty |
| Plan `<done>/<all>` | the steps of `## Plan` as `[x] <step>`, `[~] <step>` and `[ ] <step>` (see Plan progress); hidden without steps |
| Your words | `## Goal (the user's words)`, first 3 lines, `…` when longer |
| Inputs | `## Inputs`, in full (a chained task's predecessor branches and report paths) |
| Done when | `## Done when` |
| Open questions | `## Open questions (need you)`, in full |
| Intake read | the lines of `## Decisions I made` starting `- Intake:`, without the prefix (what the intake read from the user's words: the type, the repo, defaults it took); hidden when there are none |
| Verdict | the last `Verdict:` line of `## Verdict` |
| Checks (build only) | the summary line of `checks.md` |

Sections are split on `## ` headings by Go. An empty or template-only section is
hidden. A missing or broken `pr/` file hides the rows it feeds. Left out on purpose: Done means, the notes of the Plan, the other Decisions, Handoffs, Restart
(`o` shows them).

### Artifacts popup

`a` in the Summary popup, of a local or a remote card, opens the list of `harlo task artifacts <id>`
([machines.md](machines.md) §2, Artifacts: what is listed and what is closed). `Enter` opens a file in a
text popup, and `esc` there returns to the list with its selection. A binary or large file
shows what it is and where it lies instead, a `change` that is not there shows why.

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
   With other machines on the list the popup has a `Machine:` line: `tab` and `shift+tab` change it while the repo is
   chosen, the repos are those of that machine's tasks, and `shift+tab` goes back from the text. It starts with the
   machine chosen in `m`, else this one.
   Sending to another machine shows `sending to <machine>…` in the open popup. `nothing was sent: <cause>` keeps the
   text, and `Enter` tries again. `may have been sent` keeps it too and blocks sending to that machine until it was read;
   then the popup lists what is new there, and `Enter` works again. Closing the popup keeps such a text: `n` brings it back,
   `ctrl+n` in it starts another task. An answer and a retry follow the same rule.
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

Pings: every load the board reads `DELEGATIONS_DIR/.pings`. Lines past the last one
seen (`DELEGATIONS_DIR/.pings.seen` holds that line count) ring the terminal bell once and
open a pings popup listing only the unseen lines, newest first (`<id> · <text>`); a seen count
above the inbox's line count means it was truncated and counts as 0; Enter on one jumps to that task
(attach when its lead is live, else its Summary), `esc` closes it and marks all seen. On
start, unseen pings open the popup the same way. Pings of other machines join the same popup as
`<machine>/<id> · <text>`; each machine stores its own seen count, and closing marks on each the count that was shown.

A task in `pr` needs the watcher, which alone polls the PR: when a load finds one and no
`delegation-watch` terminal is live in the leads session, the board starts it through `request.sh`'s
`ensure_watcher`. On another machine it does so for a queued task too, with `harlo watcher start` there, and
tries again after 5 minutes when that failed. The print-once mode (no tty) starts nothing.

A failed `hc` or `request.sh` call shows its error quoted on the bottom line; the board
keeps running and never retries on its own.

## Tests

- Go table tests for the column and state rules, the card rows, the board layout (dividers,
  selection, scroll) and the Summary projection, with task.md fixtures in `cli/testdata/` next
  to the tests.
- `run-tests.sh` also runs `go test -count=1 ./...` in `cli/`, as one of its parallel jobs.
