# /delegate: several units

Applies only when the user's words name several units of work (several tickets, or tasks listed
separately). One unit stays one task: the steps of SKILL.md as written. Not in intake mode: a headless intake makes
one task per Request, unless the intake splits it (intake-mode.md). `<skill folder>` is the folder this file is in.

Make one task per unit, each with its own id (step 2), task.md, goal.txt, Done when, Done means and
lead. Decide how they run; never ask:

- **"one lead"** in the user's words: keep everything in one task (the single-task flow).
  **"parallel"**: parallel, whatever the lookup says.
- Otherwise decide from the words and a repo lookup (the files each unit touches; does one build on
  another). **Independent**: parallel. Each task gets its own worktree and branch from origin/main
  and its own launch. **Dependent or overlapping**: chained, in the order they
  build on each other.

Run `bash <skill folder>/intake.sh new` once per task (step 5; each build's table is linted), then one
`bash <skill folder>/intake.sh start <id> <id>...` with every task that launches now: one call updates
origin/main once, before the first worktree. Builds whose repo has a setup: SKILL.md's `--only-setup` calls first.

**Chained.** The first task launches as today. Each later task is set up without a lead or a worktree:
`intake.sh new <id> ... --after <previous id>`, never `start`. It is written as `queued` with `Lead:` empty, plus
its `launch.sh`; for a build, the worktree is made by the watcher from `build/<previous id>` (a previous task in
another repo: `origin/main`) once the previous task is done, and the goal and stop point say
`rebased onto build/<previous id>` when the predecessor is a build of the same repo with its branch still there.
`--after "<id>, <id>"` waits for several tasks (two or more builds of the repo: they must be landed, and the goal
says `rebased onto local main`); `--after -` waits for none, only for a lead slot.
A repo setup the repo docs name (its CLAUDE.md declares none) goes in with `--setup "<cmd>"`.

The watcher runs `launch.sh` once the previous task is done and its lead has stopped working, so
each later lead starts with a fresh context. If the first launch fails, run
`intake.sh cancel-chain <first id>`, so nothing starts later.

**Info blocks:** print one per task (`new --after` prints a queued task's),
with one line above them: `Parallel: <why>` or `Chained: <id1> -> <id2>: <why>`. A queued task's
stop line is `Starts after <previous id> is done. Stopping <previous id> cancels it.`
