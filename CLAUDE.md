# CLAUDE.md

A harness to guide Claude Code to one-shot autonomous implementation of tasks.

## Documentation

- [`docs/architecture.md`](docs/architecture.md) — the map: C4 diagrams, flows,
  the Stop-gate decision tree, edge-case matrix. Start here.
- [`docs/design.md`](docs/design.md) — full design and rationale.
- [`docs/design-brief.md`](docs/design-brief.md) — original prompt (historical).

The `completion-harness/` bundle is the source of truth; when code and docs
disagree, trust the code and re-sync the doc.

## Conventions

- use conventional commits
- dod contracts: do not run the global `run-tests.sh` for prompt- or doc-only changes (it is slow); run only the tests that cover the changed files.

## Principles

- yagni
- kiss
- dry
