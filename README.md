# harlo

A delegation harness for Claude Code. `/delegate` hands one task to a lead agent
in a background hc terminal. The lead plans, runs researcher agents, gets the
report judged by an independent refuter, and pings you only when it is done or
needs you. Tasks are research (a sourced report) or build (a code change in
your repo, done in a worktree and committed on `build/<id>`, never pushed:
push stays yours).

## Parts

| Part | Path | Job |
|---|---|---|
| `/delegate` skill | `skills/delegate/SKILL.md`, `intake.sh` | Derives a Done when and Done means table from your words, launches the lead without an approval step, and shows you both |
| `/tech-lead` skill | `skills/tech-lead/SKILL.md` | Splits a large piece of work into chunks, runs each as a `/delegate` task and drives them to done and lands them on local main; pushing stays yours |
| Task file template | `skills/delegate/task-template.md` | The lead's only memory (`task.md`) |
| `delegation-watch` | `skills/delegate/delegation-watch.sh` | Watcher: nudges a stopped lead once, then pings you; closes finished lead terminals |
| `run-checks.sh` | `skills/delegate/run-checks.sh` | Build tasks: runs the command rows of the Done means table and the lead's scoped checks in the worktree, writes `checks.md` and prints one summary line with the diff hash; `--full` runs the full check (the lead's `## Full check`, or a CLAUDE.md `## Verify`), which must pass on the final code |
| `context-used.sh` | `skills/delegate/context-used.sh` | Measures the lead's context; exit 1 or 2 triggers a self-handoff |
| `cleanup.sh` | `skills/delegate/cleanup.sh` | Every task that ends, however it ends: removes its `tmp/` and what it wrote down (programs, containers, checkouts, branches, temp folders); keeps results and records |
| `git-hooks/` (push fence) | `skills/delegate/git-hooks/` | Set as `core.hooksPath` in a build lead's launch env; `pre-push` refuses every push to a non-local remote (local paths and `file://` allowed) |
| lead | `agents/lead.md` | Runs one task to its stop point; never does the research or certifies its own result; may make a small code edit |
| researcher | `agents/researcher.md` | Answers one sub-question with sourced claims (read-only) |
| refuter | `agents/refuter.md` | Judges the report independently: Verdict PASS or FAIL |
| implementor | `agents/implementor.md` | Build tasks: makes the code change for one plan step or one blocking-findings list in the task worktree; never commits |
| reviewer | `agents/reviewer.md` | Build tasks: reviews the diff independently against the Done means: Verdict PASS or FAIL (read-only) |
| verifier | `agents/verifier.md` | Build tasks: checks the `verifier:` Done means rows by using the change locally, labelled PROXY (read-only) |

Runtime state lives in `~/.harlo/delegations/<task id>/` (task.md, goal.txt,
meeting.md, and in `artifacts/` the results, such as report.md).

## Read what a task produced

```
harlo artifacts <id>              # its results, the report or the code change first
harlo artifacts <id> report.md    # that file's text; pipe it anywhere
harlo artifacts <id> change       # a build's diff, before and after landing
```

On `harlo board`, open a card's Summary and press `a`. For a task on another machine add `--machine <name>`.
See [`machines.md`](docs/delegation/machines.md) §2, Artifacts.

## Clean up and drop

A task cleans up after itself when it is done, landed, merged, stopped, dropped, declined or cancelled. Its results and
records stay, and a checkout with uncommitted work is never removed. A done build keeps its checkout until you land or
drop it.

```
harlo drop <id>     # stop a task you no longer want; its branch build/<id> stays
```

On `harlo board` press `D` twice on the card. What goes and what stays: [`build-tasks.md`](docs/delegation/build-tasks.md) §9, Cleanup.

## Install

```
git clone https://github.com/pehota/harlo.git
cd harlo
./install.sh
```

`install.sh` checks for git and Go, builds `cli/harlo` and runs `harlo install`,
which:

- links `~/.local/bin/harlo`, every folder of `skills/`, every file of `agents/`
  and every hook of `hooks/` into place,
- adds each hook's entry to `~/.claude/settings.json`, after a backup; your own
  entries stay,
- sets the checkout's `include.path` (see Tests),
- installs the pinned hc when it is missing; updates an older one after you
  confirm; only warns about a newer one,
- prints the fix for a missing jq, gh, Claude Code or login. It installs no
  system package and changes no login.

A file or link of the same name that is not harlo's stops the install, which
names it and changes nothing. Running it again repairs a broken setup; after
local commits it also rebuilds the binary. `harlo install --check` prints what is
missing or different, changes nothing and exits 1 when something is.

`harlo version` prints the version, commit and compatibility number (JSON with
`--json` and when piped).

Run `/delegate` from inside an hc terminal: the lead pings that terminal.

`harlo update` shows the missing commits, asks, pulls fast-forward only and installs.

## Other machines

```
harlo machine add me@vps               # add it; harlo's list is ~/.harlo/machines.json
harlo machine ls                       # state, harlo version, logins
harlo machine login vps                # opens only the SSH, Claude or GitHub login that is needed
harlo install --machine vps            # install there, cloning only when there is no checkout
harlo install --check --machine vps
harlo ls --machine vps                 # its tasks; also show <id> and attach <id>
harlo artifacts <id> --machine vps     # its results; add report.md or change to read one
harlo new "<task>" --repo ~/work/app --machine vps   # start a task there; also answer <id> "<text>", retry <id>
harlo land <id> --machine vps          # also pr open|merge <id> and trust <id>
harlo push <id> --machine vps          # push the main it landed on; a land pushes nothing
harlo update --machine vps             # push harlo first: machines get it from GitHub
```

`harlo board` shows the tasks of all of them on one board: `m` chooses a machine, `u` updates and `a` logs
in to one that has a line above the footer. Every key works on their cards, and `n` asks which machine. In a Claude
chat, "delegate this on vps" does the same as `harlo new --machine vps`.

Without `--machine` these commands act on this computer. Exit 3 means nothing was sent, 4 that it may have been:
look with `harlo ls --machine vps` before you send again.

See [`machines.md`](docs/delegation/machines.md).

## Release

```
./release.sh
git push --follow-tags
```

Run it right before a push: it reads the next version from the conventional
commits since the last tag, adds that version's entry to
[`CHANGELOG.md`](CHANGELOG.md), commits the file and tags the commit. It pushes
nothing. See [`machines.md`](docs/delegation/machines.md) §6.

## Tests

```
bash run-tests.sh                   # everything
bash run-tests.sh pr test-pr.sh:poll go:<regex> shellcheck
bash run-tests.sh --changed [base]  # what changed since the base (default main)
```

With names it runs those suites or parts of one. `--changed` runs the tests of what
changed and says why; `--list` only prints them. It exits 3, running nothing, when
the whole suite is needed. Each run prints the seconds per suite and warns when one
is over its budget in `test-budgets.txt`. How to write a test:
[`house-rules.md`](skills/delegate/house-rules.md).

A full run covers the root's `test-*.sh`, `skills/delegate/test-*.sh`, `skills/ticket/test-*.sh`, `hooks/test-*.sh`, `quality/test-*.sh` and `.githooks/test-*.sh`; exits non-zero if any suite fails.

**Run tests on push:** the tracked `.githooks/pre-push` runs `run-tests.sh` in a
throwaway worktree of the pushed commit and aborts the push on failure.
`harlo install` opts a clone in; by hand, once per clone:

```
git config --local include.path ../.gitconfig
```

This trusts any future content of `.githooks/`, so review changes there like
any other code. Bypass with `git push --no-verify`.

**Run tests on commit to main:** the tracked `.githooks/pre-commit` runs
`run-tests.sh` on the staged tree in a throwaway worktree and refuses the commit
on failure. It gates only commits on branch `main`; a commit that stages only
Markdown files is exempt. Commits on `build/<id>` branches and `land.sh`'s
`git rebase` run no pre-commit. Bypass with `git commit --no-verify`.

**Pinned harness:** `/delegate` copies `skills/delegate` at the checkout's HEAD
commit into each task's `harness` folder before the first lead launch, and the
lead runs from that copy, so a commit to main during a run does not change it.

## Docs

Design and rationale: [`docs/delegation/`](docs/delegation/). Start with
[`target-system.md`](docs/delegation/target-system.md), then
[`tool-mapping.md`](docs/delegation/tool-mapping.md) and
[`long-running.md`](docs/delegation/long-running.md). Build tasks:
[`build-tasks.md`](docs/delegation/build-tasks.md).

## History

The earlier projects in this repo (ship, dod and the done gate plugin) live at
tag `pre-delegation-only`.
