# CLAUDE.md

The delegation harness: `/delegate` hands one task to a background lead agent
that works alone and pings the user only when done or when it needs him.
Tasks are research (a sourced report, id `r-<MMDD>-<slug>`) or build (a code
change in his repo, id `b-<MMDD>-<slug>`: done in a worktree, committed on
`build/<id>`, never pushed).

## Layout

- `skills/delegate/` — the `/delegate` skill, the task file template, the
  `delegation-watch.sh` watcher, `run-checks.sh` (runs a build task's Done means
  checks), `context-used.sh` (handoff trigger), `git-hooks/` (the push fence:
  `pre-push` refuses every push) and their tests. Symlinked as
  `~/.claude/skills/delegate`.
- `agents/{lead,researcher,refuter,implementor,verifier,reviewer}.md` — the
  roles. Each symlinked into `~/.claude/agents/`.
- Edit them here; the symlinks make the change live. Do not move or rename
  these paths, or the symlinks break.
- Runtime state (task files, reports, watcher state) lives outside the repo in
  `~/.harlo/delegations/`.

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
