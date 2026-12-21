# CLAUDE.md

The delegation harness: `/delegate` hands one task to a background lead agent
that works alone and pings the user only when done or when it needs him.
Tasks are research (a sourced report, id `r-<MMDD>-<slug>`) or build (a code
change in his repo, id `b-<MMDD>-<slug>`: done in a worktree, committed on
`build/<id>`, never pushed).

## Layout

- `skills/project-partner/` — the `/project-partner` skill (manual only): how the main session runs a multi-week project as the owner's chief of staff (plan ledger, boards, gates, build loop, rhythm). Independent of the delegation harness.
- `skills/delegate/` — the `/delegate` skill, the task file template, `hc-session.sh` (the one home of the
  hc session leads and the watcher run in, `leads`, overridable via `HARLO_LEADS_SESSION`; sourced it gives
  `hc_leads`, `hc_for_task`, `task_field`, executed it prints the name), `house-rules.md` (the owner's House rules, read by the implementor and the reviewer before work; the repo's CLAUDE.md wins on a contradiction), `ping.sh` (`<task-id> <text>`: pings
  the user via `hc send`, reading `Ping` and `Ping-session` from task.md; leads never call `hc send` bare,
  the `handoff-gate.sh` hook blocks it, and a test fails on a bare `hc` call in these scripts; a task.md
  without `Ping-session` is a legacy task in the default session), the
  `delegation-watch.sh` watcher (pings dead, hung, stalled or never-started leads; starts queued chained tasks (`After:` a comma list of ids, or `-` for a root: a research predecessor must be done, a build one done or landing, a fan-in's build ones landed; the worktree starts from `origin/main`, `build/<pred>` or local main for 0, 1 or 2+ build predecessors; a research report is added to `## Inputs`; at most `MAX_LEADS` (3) live `role=lead` terminals, ready tasks start oldest `Created:` first and the rest show `Now: waiting for a lead slot`; a fan-in shows `Now: waits for you to land <ids>` with one ping per set; a stopped, never launched, cancelled or missing predecessor cancels the task, one level per pass, a paused one holds it); every `DISPATCH_EVERY_SEC` (15) runs `dispatch.sh` and removes finished `role=intake` terminals that exited 0; does not exit while a Request is pending or an intake is live; a task paused by its intake is never dead or stalled; acts once on a paused task's `Blocked by:` blocker (resume or ask)), `request.sh` (`"<text>" [--repo <path>] [--source <name>] [--id <id> [--answer]] [--unblocks <task-id>]`: the only way into the intake queue (no type: the intake decides; a `Type:` header in an old Request is ignored): validates (exit 2 on empty text, a repo that is not a directory, `--answer` without `--id`, an `--id` with no task folder, a follow-up for a task that is not paused on what it answers, a live `intake-<id>` or a pending Request of that id, an `--unblocks` task that does not exist or is not paused, `--unblocks` with `--id`; with `--id` the repo comes from the task; `--unblocks` writes an `Unblocks: <task-id>` header the intake turns into `Blocked by: <new id>` in that task), writes one Request file `<YYYYMMDD-HHMMSS>-<n>.md` into `INTAKE_DIR` (default `~/.harlo/intake`, set once in `hc-session.sh`) under a temp name, publishes it atomically under the intake lock, makes sure the watcher is live, prints the path), `dispatch.sh` (run by the watcher: while a Request is pending and fewer than `MAX_INTAKES` (3) `role=intake` terminals are live, claims the oldest Request into `INTAKE_DIR/sent/`, computes the task id in code (`<MMDD>-<slug>` without filler words, at most 18 slug characters, `-2`/`-3` on a clash) and starts `claude -p "/delegate ..."` as the terminal `intake-<id>` with `HARLO_PING=board`; a Request that cannot start (a name over 32 characters, `hc run` failing) moves to `INTAKE_DIR/failed/` with an `Error:` header line and the queue goes on; the intake runs with `--disallowedTools AskUserQuestion` and the caller's `PATH`), the hook scripts
  `handoff-gate.sh` (lead PreToolUse: cap and no-progress gate on the handoff
  launch, a deny for an Agent call that sets `model` on a harlo role, a deny of the third `reviewer` and the third `refuter` spawn of a task (the review cap, counted in `spawn-counts.log` next to task.md), a deny for any `git stash` by the lead or its roles
  (refs/stash is shared across worktrees; build-tasks.md §9 stash fence); also holds the task.md parsers), `lead-hooks.sh` (lead SessionStart
  leftover kill, Notification blocked ping), `close-done-leads.sh` (his
  UserPromptSubmit hook, wired in SKILL.md frontmatter: sweeps and closes done
  tasks' leads, then starts `scorecard.sh` detached for every done or landed task without scorecard.md or
  scorecard.log (the log is the started marker; `SCORECARD_SH` overrides the scorer in tests); nothing to install),
  `scorecard.sh` (`<task dir> [--diff <file>] [--intake <jsonl>]`: writes the task's scorecard.md, a fixed
  `| key | value |` table (files changed, test files outside their unit, `.env` reads and denials by role, info block
  verbatim/retyped/not run, intake questions, need-you pings, review and refuter rounds, blocking findings and the
  ones overruled, gate runs and seconds, intake, phase and total seconds, lead sessions, spawns and tokens by role, the lead's requests by class (bookkeeping-only, text-only, text-only after a background launch, multi-tool; `n/a` when the lead transcript is unreadable), first and peak context by role, full-check source and chosen commands, ticket (the `Tracker:` line, `none` without `Ticket:`), escapes: the hand-written `## Escapes` lines of task.md, then scorecard.sh is re-run by hand) plus
  evidence lists; mechanical, no model calls; everything resolved from task.md (H1 id, Type, Status, Repo, Worktree),
  so archived copies work; transcripts from `CLAUDE_PROJECTS_DIR` (default `~/.claude/projects`): the lead's exact
  escaped-cwd dir, its `*/subagents/agent-*.jsonl` roles, and the intake session found by its `hc run ... role=lead`
  launch; diff `git diff <Base>..build/<id>` from checks.md; `--summary [dir...]`: one row per scorecard.md with an `unusual` column (cache reads over 2x the median, gate runs over 4, peak context over 150000) plus
  recurrence, totals and `Unusual runs:` lines, default dir `DELEGATIONS_DIR`; see long-running.md §3.7),
  `lead-settings.json` (the lead's `--settings`: auto-compact, outputStyle default, auto-memory and claude.ai connectors off, `mcp__claude-artifacts` denied, plus the lead
  hooks, incl. the Agent role-model deny and the deny of any spawn made inside a role; leads' scratch `claude -p` probes run on haiku, see agents/lead.md), `report-coverage.sh` (`<task dir>`: reads findings.md (not task.md) and prints the `[cN]` findings that report.md neither cites nor lists under its `## Findings not used (why)` (one line per unused finding, starting with its `[cN]`; only that leading id counts) and every finding without a non-empty `quote: "<verbatim text>"`, exit 1; 0 when covered; 2 on a missing findings.md or report.md; the lead runs it before the refuter), `run-checks.sh` (runs a build task's Done means checks plus the lead-written `## Scoped checks` lines of task.md (`- \`<cmd>\` — <reason>`, the reason mandatory, row label `scoped: <reason>`); each distinct command runs once, and a command that passed in the task's checks.md or full.md at the current diff hash is reused, not run (`pass (reused from checks|full @ diff <h>)`; never a failed or other-hash record, a run whose tree changed, or under `--git-rows`); `--lint <task dir>` statically lints the Check column, prints `fail:`/`warn:` lines, exit 2 on a fail; `--git-rows <task dir> <worktree>` re-runs only the rows that read git, after a commit that changed nothing; `--full <task dir> <worktree>` runs the full check once after the final rebase, in parallel with the reviewer (it records its pid in `<task dir>/full.pid` while it runs; `--stop-full <task dir>` sends that run TERM, waits, prints `full: stopped` or `full: not running`, exit 0; a TERM stops the running command and everything under it at once and writes no full.md): the parts are the repo CLAUDE.md `## Verify` lines `- <name>: <cmd>` when it has any (optional override), else the lead-written `## Full check` lines of task.md (`- \`<cmd>\` — <reason>`, each touched project's composite check), else it prints `full: none (...)`; it writes full.md (with a `Source:` line and a `Result:` line, the run's own verdict that land.sh prints), prints `full: <p>/<m> pass @ diff <h>`, and re-runs a failing part alone on the base in a temporary worktree, labelled `failing on main` or `broken by the change` (cached in base.md); see build-tasks.md §5.1), `launch-checks.sh` (`/delegate`'s trust check before the launch, `main <repo>` (runs `git fetch origin main` and prints `base: origin/main`, the ref the worktree starts from, never touching the main checkout; no origin: prints `base: main`; exit 1 when the fetch fails) and
  its did-the-lead-start check after it), `context-used.sh` (handoff trigger), `info-block.sh` (`<task dir>`: prints the step 9 info block from task.md: title, Done when, the Done means table verbatim, for a build whose repo declares no `## Verify` one line saying the lead picks each touched project's composite check (`## Full check` in task.md), for a build whose repo declares a worktree setup one `Worktree setup: <command> (run by the intake)` line instead of the cp lines, else for a build with a verifier row the `cp -n` lines for the repo's gitignored `.env` files in the folders its verifier rows name (none named: one hint line listing the folders), the stop line), `worktree-setup.sh` (`<repo> <worktree> [<log file>]`: runs the repo's own worktree setup, called by `/delegate` step 7 right after `git worktree add`; the repo contract is a section in the repo's CLAUDE.md, `## Worktree setup` with one line `- setup: <command>`; the command runs with cwd = the worktree, env `HARLO_REPO` (the main checkout) and `HARLO_WORKTREE`, and the repo's Node first on PATH; full output to the log file; prints one line `setup: ok (<command>)`, `setup: failed (exit <n>, <command>)` with the output tail on stderr (exit 1), or `setup: none` when the repo declares none), `node-path.sh` (`<repo>`: prints the `PATH="..."` env assignment for the Node the repo's `.nvmrc` or `.node-version` asks for; nothing when there is none, one warning on stderr when no installed Node matches), `task-field.sh` (`set <task.md> <field> <value>` replaces one `|`-separated header field such as `Lead:` or the phase word of `Status:`; `set-line <task.md> <field> <line>` replaces a whole header line such as the Status line; the header is everything above the first `## `; the only script writer of task.md: it takes `task.md.lock` (a `mkdir` lock, a dead holder's lock is taken over, `TASK_FIELD_WAIT_SEC` (10; tenths allowed) then exit 1), copies task.md in its folder, edits the copy and `mv`s it over, so a reader never sees a half-written file; the watcher's Status and `Lead:` writes and `land.sh` all go through it; the intake and the lead write task.md with the Edit tool and are outside it; the watcher's old in-place `cat tmp > task.md` was not deliberate: nothing keeps task.md's inode, see docs/delegation/build-tasks.md), `land.sh` (`<id>`: lands a done build on the repo's local main with `git rebase build/<id>`: sets `Status: landing` before the rebase, `landed` after it, removes the worktree last, prints the push command, never pushes; a conflict restores `done`; its output includes `Full check: <Result: header of the task's full.md>.` (`none recorded` without a full.md; anything but `passed` first), a warning that never blocks; a rerun on a `landing` or `landed` task resumes the remaining steps, or reports what is left and changes nothing it cannot finish safely; refuses and changes nothing on a dirty main or worktree, a conflict, a non-build task or a task not in `done`, `landing` or `landed`; the user asks his main session "land <id>"), `pin.sh` (`<task dir>`: pins the harness for one task: copies `skills/delegate` at the live checkout's HEAD commit into `<task dir>/harness` with a `COMMIT` file and prints the path; an existing `harness` is kept, so successors and restarts reuse it; run by `/delegate` before the first lead launch; the launch line sets `HARLO_DELEGATE` to it and takes `--settings` and the push fence from it, so a commit to main mid-run does not change that run's scripts; agent definitions and skills stay live; it also renders the user's personal setup off into the pinned `lead-settings.json`: `enabledPlugins` false except the keep-list, `skillOverrides` "off" for user and synced skills and user commands except the keep-list, `claudeMdExcludes` for `~/.claude/CLAUDE.md` and its imports, names of synced skills and plugins read from their manifests; see long-running.md §3.2); `git-hooks/` (the push fence: `pre-push` refuses pushes to non-local remotes),
  `split.sh` (`<plan.json> <given id>`: checks the intake's split plan, a task graph as JSON, and writes one task folder per unit; env `DELEGATIONS_DIR` (required), `SPLIT_MMDD` (tests), `HARLO_PING` (default `board`), `HARLO_PING_SESSION` (default `default`); sources `dispatch.sh` for `slug_of`, `free_id` and `name_fits`; checks, all failures listed: the fields and repos, unique keys and known references, no `depends_on` cycle (`tsort`), inputs from an ancestor with the matching artifact, then file-overlap edges between build units of one repo (never a failure); only when all pass it writes `<id>/task.md` per unit (header with `After:`, `## Goal`, `## Inputs`; first unit in topological order takes the given id) and `split.json` with an `ids` map in the given id's folder; exit 0 prints `<key> <id> after <ids>|-` per unit then `edge:` lines, exit 1 one `error:` line per failure and writes nothing, exit 2 usage or write error on stderr; see `docs/delegation/task-graph.md` §2-3) and
  their tests. Symlinked as `~/.claude/skills/delegate`.
- `.githooks/` — the repo's own git hooks, active once per clone through the tracked `.gitconfig` (`git config --local include.path ../.gitconfig`): `pre-push` runs `run-tests.sh` on the pushed commit; `pre-commit` runs `run-tests.sh` on the staged tree in a temporary worktree, only on branch `main`, and exempts a commit that stages only Markdown files (a `build/<id>` commit in a lead's worktree and `land.sh`'s `git rebase` run no pre-commit, so neither is gated); bypass `--no-verify`; test `.githooks/test-pre-commit.sh` (see build-tasks.md §9).
- `skills/ticket/` — the `ticket` skill: keeps a Jira ticket's status in step with the work (events `start` and
  `done`) and posts comments on it, through the agent's Atlassian MCP (`acli` as the fallback); v1 Jira only. A task.md
  `Ticket: jira <KEY>` line (written by the intake only when the Request names a Jira key or browse URL) makes the lead
  run `start`; the skill writes one `Tracker: <KEY> <what happened> [| fix: <what the user does>]` line in task.md,
  carried by the done ping and the scorecard's `ticket` row (see build-tasks.md §8.1). `config.sh` (`get <jira:PROJECT>`
  prints `{"start":..,"done":..}`, exit 1 when absent; `set <jira:PROJECT> <start> <done>`: atomic, keeps every other key;
  exit 2 on bad usage or a file that is not a JSON object) is the only writer of harlo's config file
  `${HARLO_CONFIG:-~/.harlo/config.json}` (key `trackers`, entries `"jira:CFC": {"start": "In Progress", "done": "Done"}`,
  saved after the user confirms a proposed mapping); test `test-config.sh`. Symlinked as `~/.claude/skills/ticket`.
- `cli/` — the `harlo` Go CLI (Bubble Tea, Lip Gloss); one command, `harlo board`: the interactive kanban board of the
  tasks (spec: [`docs/delegation/board.md`](docs/delegation/board.md)). Build and run:
  `cd cli && go build -o harlo . && ./harlo board`; tests: `cd cli && go test ./...` (also run by `run-tests.sh`, which also runs `shellcheck -S error` over the tracked shell scripts).
  It reads task rows through the bash `task_rows` of `handoff-gate.sh` and `hc` through the `hc` binary. Env overrides:
  `DELEGATIONS_DIR`, `HARLO_LEADS_SESSION`, `INTAKE_DIR`, `REFRESH_SEC`, `DONE_DAYS`, `STALE_MIN`,
  `LAUNCH_STALE_MIN`. `L` (on a card or in its Summary popup) runs `land.sh <id>` for a done, landing or landed build and shows its output in a popup; `n` writes a Request through `request.sh` (an optional repo, no type); Request cards
  are read from `INTAKE_DIR` (failed ones from `failed/`: Enter, `r` re-queue, `x` delete); live and failed intakes come from `hc ls`; a task paused by its intake opens an answer or a
  can't-launch popup (answer and `r` retry go through `request.sh --id`); the ping inbox `DELEGATIONS_DIR/.pings` rings and opens a
  popup, `.pings.seen` holds the seen line count.
- `agents/{lead,researcher,refuter,implementor,verifier,reviewer}.md` — the
  roles. Each symlinked into `~/.claude/agents/`.
- `quality/` — step evals: `run-intake.sh <requests dir> <results dir> [--repeat N]` runs the real headless intake per Request file (same command as `dispatch.sh`, a stub `hc`, no lead) and collects what it wrote for a grader; `run-role.sh <cases dir> <results dir> [--repeat N]` runs one researcher, implementor, reviewer, refuter or verifier spawn through a stub lead from a golden task folder (a reviewer or verifier case also needs `Base:` and `defect.patch`, committed on branch `build/<id>` at Base before the run; the judge's `edits.patch` is expected empty); `run-lead.sh <cases dir> <results dir> [--repeat N]` runs a real lead headless on a golden task folder, its roles and run-checks replayed from the case's `scripted/` by `scripted-lead-hooks.sh` (Mode scripted) or all real (Mode real); `eval-lib.sh` holds what all share; all refuse to run unless `QT_DIR` is set and no cwd is inside or above it. See `docs/delegation/intake-queue.md` (Step evals of the intake, of a role, of the lead); tests `quality/test-*.sh`.
- `hooks/` — global hooks, not part of the delegation harness: they guard every Claude Code session. `env-guard.sh` (PreToolUse, Bash) denies reading `.env` content (`cat`, `grep`, `source`, dotenv, `--env-file`); the one allowed form is a bare `cp -n <src>/.env <dst>/.env`. Why: the `Read(*.env)` deny does not cover Bash, and in QT-01 runs 1-4 a verifier loaded `.env` with dotenv every time. A string match: it stops accidents, not a deliberate bypass. Install: symlink `~/.claude/hooks/env-guard.sh` to it and add a PreToolUse `Bash` entry running it to `~/.claude/settings.json`. Test: `hooks/test-env-guard.sh`.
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
- [`board.md`](docs/delegation/board.md) — `harlo board`, the interactive
  board.
- [`intake-queue.md`](docs/delegation/intake-queue.md) — Requests, `request.sh`,
  `dispatch.sh`, the headless intake per task and the ping inbox.
- [`task-graph.md`](docs/delegation/task-graph.md) — spec: the intake splits a
  Request into a task graph (split plan, `split.sh`, fan-in, the watcher's lead cap).

Decisions: [`docs/adr/`](docs/adr/). Terms: [`CONTEXT.md`](CONTEXT.md).

## Conventions

- use conventional commits
- tests: run `bash run-tests.sh` (delegation suites only: `skills/*/test-*.sh`, `hooks/`, `quality/`, `.githooks/test-*.sh`; runs them 4 at a time with `xargs -P 4`, prints one sorted PASS/FAIL line per suite and the log of each failed suite).

## Principles

- yagni
- kiss
- dry
