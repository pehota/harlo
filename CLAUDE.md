# CLAUDE.md

The delegation harness: `/delegate` hands one task to a background lead agent
that works alone and pings the user only when done or when it needs him.
Tasks are research (a sourced report, id `r-<MMDD>-<slug>`) or build (a code
change in his repo, id `b-<MMDD>-<slug>`: done in a worktree, committed on
`build/<id>`, never pushed).

## Layout

- `skills/delegate/` — the `/delegate` skill, the task file template, `hc-session.sh` (the one home of the
  hc session leads and the watcher run in, `leads`, overridable via `HARLO_LEADS_SESSION`; sourced it gives
  `hc_leads`, `hc_for_task`, `task_field`, executed it prints the name), `ping.sh` (`<task-id> <text>`: pings
  the user via `hc send`, reading `Ping` and `Ping-session` from task.md; leads never call `hc send` bare,
  the `handoff-gate.sh` hook blocks it, and a test fails on a bare `hc` call in these scripts; a task.md
  without `Ping-session` is a legacy task in the default session), the
  `delegation-watch.sh` watcher (pings dead, hung, stalled or never-started leads; starts queued chained tasks), the hook scripts
  `handoff-gate.sh` (lead PreToolUse: cap and no-progress gate on the handoff
  launch, a deny for an Agent call that sets `model` on a harlo role, and a deny for an `implementor` spawn while the build task has no `baseline.md`; also holds the task.md parsers), `lead-hooks.sh` (lead SessionStart
  leftover kill, Notification blocked ping), `close-done-leads.sh` (his
  UserPromptSubmit hook, wired in SKILL.md frontmatter: sweeps and closes done
  tasks' leads; nothing to install),
  `lead-settings.json` (the lead's `--settings`: auto-compact, outputStyle default, plus the lead
  hooks, incl. the Agent role-model and implementor-without-baseline denies; leads' scratch `claude -p` probes run on haiku, see agents/lead.md), `gate-candidates.sh` (`<repo>`: the repo's gate candidates from tracked files, one `<ws>\t<source>\t<command>\t<rule>` line each; `--validate <repo> <json>`: the Haiku classification as a `## Verify` proposal, one gate per workspace; `--gate <repo>`: the gate from CLAUDE.md `## Verify`, else the proposal file in `~/.harlo/gate-proposals/`, else discovery; never-exiting scripts (a name with a colon segment start, dev, serve or watch) and not-installed workspaces are dropped; `GATE_DISCOVERY_TIMEOUT` (default 180 s) boxes the scan and the classifier call, on timeout exit 1 and no proposal; progress on stderr; see build-tasks.md §5.1), `report-coverage.sh` (`<task dir>`: prints the `[cN]` findings that report.md neither cites nor lists under `## Findings not used (why)` (one line per unused finding, starting with its `[cN]`; only that leading id counts), exit 1; 0 when covered; the lead runs it before the refuter), `run-checks.sh` (runs a build task's Done means
  checks, the one `repo gate` row, resolved at check time from `gate-candidates.sh --gate` into a `gate <ws>: <cmd>` run per workspace the diff touches (an untouched one gets no run and no row; a path outside every workspace runs all gates; an unresolvable `repo gate` fails); each distinct command runs once; `--lint <task dir>` statically lints the Check column (a table without a `repo gate` row fails when the repo has a gate), prints `fail:`/`warn:` lines, exit 2 on a fail; `--git-rows <task dir> <worktree>` re-runs only the rows that read git, after a commit that changed nothing; `--baseline <task dir> <worktree>` runs every workspace gate on the untouched worktree and writes baseline.md, and refuses (exit 2, names the dirty paths, writes no baseline.md) on a worktree with any change; later runs skip a gate that failed there and still fails), `launch-checks.sh` (`/delegate`'s trust check before the launch, `main <repo>` (updates the repo's local main with `git pull --rebase origin main` before the worktree is made; exit 1 on a conflict (aborted, files named), a dirty checkout or not on main; no origin: skipped) and
  its did-the-lead-start check after it), `context-used.sh` (handoff trigger), `land.sh` (`<id>`: lands a done build on the repo's local main with `git rebase build/<id>`: sets `Status: landing` before the rebase, `landed` after it, removes the worktree last, prints the push command, never pushes; a conflict restores `done`; a rerun on a `landing` or `landed` task resumes the remaining steps, or reports what is left and changes nothing it cannot finish safely; refuses and changes nothing on a dirty main or worktree, a conflict, a non-build task or a task not in `done`, `landing` or `landed`; the user asks his main session "land <id>"), `migrate-landed.sh` (`[--apply] <dir>`: one-time, sets `landed` on done builds whose worktree is gone; dry run by default), `board.sh` (kanban board of
  the tasks in the terminal: `bash skills/delegate/board.sh`; redraws every 10 s in place (changed lines only; full repaint on the first frame and after a resize; no screen clear; a key redraws at once),
  `q` quits, each column scrolls on its own: `←`/`→` or `h`/`l` pick a column (header marked `▶`), `↑`/`↓` or `j`/`k` scroll it one line,
  a column that does not fit shows `↑ N more` / `↓ N more`; cards sorted by urgency (red, magenta, yellow, green, dim), then newest Updated first (no or bad Updated last); each card has 4 rows: row 1 `<sign> <Now>` (`✖` dead, `!` crashed, `?` paused, `⊘` prompt, `■` stopped, `⧗` no progress over 30 min, `▶` working, `·` queued, `…` launching, `✓` done or landed, `✗` a done build with nothing to land), or `→ <next action>` when the user must act (paused, prompt, dead, crashed, done research or a done build waiting to land; queued shows its Now, or `starts after <pred id>` when Now is empty, without `→`), coloured by urgency with the time `<age> (<total>)` right-aligned (age in one unit: `12m`, `3h`, `2d`; total in two: `45m`, `2h05`, `1d3h`) (age since Updated; total from the task start (the task.md `Created:` field, else goal.txt's mtime) to now, or to Updated for a done task; a done card shows only the total, or no time when the start is unknown; queued shows none), cut with `…`; a yellow `⚠ no triage` takes row 1 when task.md has `## Triage`, the phase is past plan and no `Verdict:` sits under it (legacy tasks without the heading are exempt), unless the task is dead, crashed, paused or prompt; row 2 the title; row 3 the type (build or research) in grey 244; row 4 `<machine>/<lead>` dim (`–` when no lead), no live/gone marker; with no tty it prints every card uncut, with sign and text but no colour, `DELEGATIONS_DIR` overrides the task folder; columns Plan (also launching and queued tasks) | Doing |
  Checking | Needs you | Done (last 3 days). A `launching` task (lead terminal not up yet) shows `… setting up`, dim, in Plan, and yellow `⧗ setup stuck → check /delegate` once Updated is over 15 min old. A done build waits in Needs you as magenta `✓ → land: ask your session`, never hidden; a `landing` task (land.sh was interrupted) waits there as magenta `✓ → land: rerun to finish`, never hidden; a done build that was stopped, declined or never launched stays in Done as dim `✗ <Now up to its first comma>` (e.g. `✗ declined`, `✗ stopped by him`), no `→`. `landed` is in Done as dim `✓ landed`, hidden after 3 days; `git-hooks/` (the push fence: `pre-push` refuses every push) and
  their tests. Symlinked as `~/.claude/skills/delegate`.
- `agents/{lead,researcher,refuter,implementor,verifier,reviewer}.md` — the
  roles. Each symlinked into `~/.claude/agents/`.
- View the leads: `HC_SESSION=leads hc` (picker), `HC_SESSION=leads hc ls`, `HC_SESSION=leads hc attach t-<id>`;
  a fish alias such as `alias hcl 'HC_SESSION=leads hc'` shortens it.
- Edit them here; the symlinks make the change live. Do not move or rename
  these paths, or the symlinks break.
- Runtime state (task files, reports, watcher state) lives outside the repo in
  `~/.harlo/delegations/`.
- A build lead's cwd is its task's worktree, `~/.harlo/delegations/<id>/worktree`
  (the repo's linked worktree on `build/<id>`, made by `/delegate`), so the
  repo's own settings, hooks, skills, agents and CLAUDE.md load natively for the
  lead and its subagents; `--add-dir=$HOME/.harlo/delegations/<id>` gives it the
  task folder. Research leads run in the task folder.

## Documentation

All in [`docs/delegation/`](docs/delegation/):

- [`target-system.md`](docs/delegation/target-system.md) — problem summary and
  target system. Start here.
- [`tool-mapping.md`](docs/delegation/tool-mapping.md) — how the target system
  maps onto Claude Code (skills, agents, hc, install).
- [`build-tasks.md`](docs/delegation/build-tasks.md) — build tasks: roles,
  flow, check runner, worktree lifecycle, push fence.
- [`long-running.md`](docs/delegation/long-running.md) — self-handoff, the
  watcher, iteration cap.
- [`problem-space.md`](docs/delegation/problem-space.md) — the mined problem
  space behind the design.

## Conventions

- use conventional commits
- tests: run `bash run-tests.sh` (delegation suites only).

## Principles

- yagni
- kiss
- dry
