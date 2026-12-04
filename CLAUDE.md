# CLAUDE.md

The delegation harness: `/delegate` hands one task to a background lead agent
that works alone and pings the user only when done or when it needs him.
Research tasks only for now.

## Layout

- `skills/delegate/` — the `/delegate` skill, the task file template, the
  `delegation-watch` watcher and its tests. Symlinked as
  `~/.claude/skills/delegate`.
- `agents/{lead,researcher,refuter}.md` — the roles. Each symlinked into
  `~/.claude/agents/`.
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
