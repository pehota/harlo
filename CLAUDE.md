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
  `handoff-gate.sh` (lead PreToolUse: cap, no-progress and quote gate on the handoff
  launch, a deny for an Agent call that sets `model` on a harlo role; also holds the task.md parsers), `lead-hooks.sh` (lead SessionStart
  leftover kill, Notification blocked ping), `close-done-leads.sh` (his
  UserPromptSubmit hook, wired in SKILL.md frontmatter: sweeps and closes done
  tasks' leads; nothing to install),
  `lead-settings.json` (the lead's `--settings`: auto-compact, outputStyle default, plus the lead
  hooks, incl. the Agent role-model deny and the deny of any spawn made inside a role; leads' scratch `claude -p` probes run on haiku, see agents/lead.md), `gate-candidates.sh` (`<repo>`: the repo's gate candidates from tracked files, one `<ws>\t<source>\t<command>\t<rule>` line each; `--validate <repo> <json>`: the Haiku classification as a `## Verify` proposal, one gate per workspace (a root umbrella that chains workspace gates keeps only the segments they do not cover); `--gate <repo>`: the gate from CLAUDE.md `## Verify`, else the proposal file in `~/.harlo/gate-proposals/` (its header records `harlo:` and `manifests:` hashes; a missing or mismatched one is stale and regenerated atomically), else discovery; a candidate holding `${{` or `$GITHUB_` is dropped, and a workflow `run:` line counts only for a workspace no manifest script covers; never-exiting scripts (a name with a colon segment start, dev, serve or watch, or a package.json script body or CI line with a watch flag or a chained run of one) and not-installed workspaces are dropped; `GATE_DISCOVERY_TIMEOUT` (default 180 s) boxes the scan and the classifier call, on timeout exit 1 and no proposal; progress on stderr; a failed `--gate` (any cause) exits 1 with empty stdout and `discovery failed: <reason>` on stderr, and the intake stops instead of reading a proposal itself; see build-tasks.md §5.1), `report-coverage.sh` (`<task dir>`: reads findings.md (not task.md) and prints the `[cN]` findings that report.md neither cites nor lists under its `## Findings not used (why)` (one line per unused finding, starting with its `[cN]`; only that leading id counts) and every finding without a non-empty `quote: "<verbatim text>"`, exit 1; 0 when covered; 2 on a missing findings.md or report.md; the lead runs it before the refuter), `run-checks.sh` (runs a build task's Done means
  checks, the one `repo gate` row, read from task.md `## Gate` (written at intake; a legacy task.md without it is resolved once and written there, so the proposal file never changes a running task) into a `gate <ws>: <cmd>` run per workspace the diff touches (an untouched one gets no run and no row; a path outside every workspace runs all gates; an unresolvable `repo gate` fails); each distinct command runs once; `--lint <task dir>` statically lints the Check column (a table without a `repo gate` row fails when the repo has a gate), prints `fail:`/`warn:` lines, exit 2 on a fail; `--git-rows <task dir> <worktree>` re-runs only the rows that read git, after a commit that changed nothing; `--rebased <task dir> <worktree>` after `git rebase main` re-runs only the gates the diff or the main commits the rebase brought in touch (same base: git rows only; exit 2: run the full checks); a failing gate is re-run on the base in a temporary worktree and labelled `failing on main` or `broken by the change` (cached in base.md); a failing-on-main gate stays a fail until task.md `## Gate` holds `accepted failing on main: <ws> @ <sha12>`, then it is skipped while it still fails), `launch-checks.sh` (`/delegate`'s trust check before the launch, `main <repo>` (updates the repo's local main with `git pull --rebase origin main` before the worktree is made; exit 1 on a conflict (aborted, files named), a dirty checkout or not on main; no origin: skipped) and
  its did-the-lead-start check after it), `context-used.sh` (handoff trigger), `info-block.sh` (`<task dir>`: prints the step 9 info block from task.md: title, Done when, the Done means table verbatim, for a build with a verifier row the `cp -n` lines for the repo's gitignored `.env` files in the folders its verifier rows name (none named: one hint line listing the folders), the stop line), `node-path.sh` (`<repo>`: prints the `PATH="..."` env assignment for the Node the repo's `.nvmrc` or `.node-version` asks for; nothing when there is none, one warning on stderr when no installed Node matches), `land.sh` (`<id>`: lands a done build on the repo's local main with `git rebase build/<id>`: sets `Status: landing` before the rebase, `landed` after it, removes the worktree last, prints the push command, never pushes; a conflict restores `done`; a rerun on a `landing` or `landed` task resumes the remaining steps, or reports what is left and changes nothing it cannot finish safely; refuses and changes nothing on a dirty main or worktree, a conflict, a non-build task or a task not in `done`, `landing` or `landed`; the user asks his main session "land <id>"), `migrate-landed.sh` (`[--apply] <dir>`: one-time, sets `landed` on done builds whose worktree is gone; dry run by default), `board.sh` (kanban board of the tasks in the terminal: `bash skills/delegate/board.sh`,
  `q` quits; columns, card rows, signs and keys are described in its comments and docs/delegation/tool-mapping.md); `git-hooks/` (the push fence: `pre-push` refuses every push) and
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
