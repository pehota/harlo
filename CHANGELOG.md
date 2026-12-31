# Changelog

What changed in each released version of harlo, newest first. `release.sh` adds an entry with every release: its
breaking changes, features and fixes. Documentation and internal changes are left out.

## v2.0.0 - 2026-12-31

Works only with harlo 2.x on your other machines: update them too.

### Breaking changes

- **cli:** every command is harlo <thing> <action> <id>

### Features

- **board:** the footer shows what fits the selected card, other action keys do nothing
- **delegate:** a lead with a full context is told to hand off at a phase change
- **delegate:** one more review round for a small fix, without the user
- **delegate:** every follow-up gets a decision when the done ping arrives
- **delegate:** the full check keeps the output of every part in full.log
- **cli:** harlo task answer also reaches a lead that asked and waits
- **board:** L lands a build only on the second press
- **delegate:** every build passes one full test run before it is done

### Fixes

- **cli:** opening a task's lead opens the one its task file names
- **delegate:** the not-started ping and the failed launch name harlo lead attach, not hc
- **delegate:** the publish-failed ping names harlo lead attach, not hc
- **delegate:** a failed full run is not repeated on the same code

## v1.2.0 - 2026-12-30

### Features

- **board:** cards show time in status, cycle time and lead time
- **delegate:** keep when each status of a task began and what it waited for
- **board:** the plan blocks of the steps in progress blink while the lead works

### Fixes

- **scorecard:** lead and cycle time replace the wrong total time
- **delegate:** a task whose blocker is over is logged as waiting for you
- **delegate:** landing leaves a build that is already on main as it is
- **delegate:** landing a build never rewrites commits you already pushed
- **cli:** ask for an update only when the released version differs

## v1.1.0 - 2026-12-30

### Features

- **delegate:** agents test only what they changed, the whole suite only for a big change
- **delegate:** wake a lead when one of its helpers is stuck or forgot to report
- **delegate:** have leads mark the plan steps they are working on
- **cli:** show the plan steps being worked on as half-lit blocks on the board
- **cli:** drop a task with harlo drop or D on the board
- **delegate:** clean up everything a task created, however it ends
- **cli:** read everything a task produced with harlo artifacts
- **delegate:** keep a task's results in its artifacts folder
- keep a changelog that every release updates

### Fixes

- **delegate:** never lose a task field when several writers wait for the same task
- **delegate:** also report a helper that waits on a command begun after the lead's turn
- **delegate:** also report a helper that waits on a Monitor without a report
- **delegate:** also report a stuck helper that went on after its own background command
- **delegate:** never clean up another task's things or unpushed submodule work
- **cli:** drop the login line of a machine as soon as harlo there answers

## v1.0.1 - 2026-12-30

### Fixes

- **delegate:** start every harlo session in auto mode
- **cli:** let harlo update pick up a release tag added after the build

## v1.0.0 - 2026-12-30

First release. It contains:

- **`/delegate`:** hands one task to a lead agent that works alone in the background and pings you only when it is
  done or needs you. A task is research (a sourced report, checked by an independent refuter) or a build (a code
  change in its own worktree, checked and reviewed, never pushed). A request can be split into several tasks that
  wait for each other.
- **`/tech-lead`:** splits a large piece of work into chunks, runs each as a `/delegate` task and lands the finished
  ones on your local main.
- **`/project-partner`:** runs a multi-week project with you: plan, boards, gates and rhythm.
- **`ticket`:** keeps a Jira ticket's status in step with the work and posts comments on it.
- **`harlo board`:** an interactive board of all tasks, where you start, answer, land and deliver them.
- **Delivery:** a finished build lands on your local main, or goes out as a GitHub pull request whose review comments
  and failed checks harlo works through.
- **Other machines:** `harlo machine` adds other computers; the board and the `harlo` commands work on their tasks too.
- **Install and update:** `install.sh`, `harlo install`, `harlo update` and `harlo version`.
- **Safety hooks:** they stop agents from reading secrets files or pushing a build by accident.
