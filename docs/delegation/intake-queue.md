# Intake queue and per-task intake

How a new task gets started without the user typing `/delegate` in a session of his
own: anything writes a Request into the intake queue; the watcher dispatches every
Request, up to `MAX_INTAKES` at once, to its own headless intake (`claude -p
"/delegate …"`), which writes the task's contract and launches its lead. An intake never
waits on a person: a question becomes task state the board shows, so a loop is never
blocked. Status: built. Use: `bash skills/delegate/request.sh "<text>" [--repo <path>]`
(or `n` on `harlo board`) queues a Request; the watcher starts its intake within `DISPATCH_EVERY_SEC` (up to
`MAX_INTAKES` at once); a question or a stop shows on the board, where the answer or `r` writes a follow-up
Request; pings of these tasks land in the board's inbox. Env: `INTAKE_DIR`, `HARLO_LEADS_SESSION`,
`DELEGATIONS_DIR`, `DISPATCH_EVERY_SEC`, `MAX_INTAKES`.
Decisions: [ADR 0003](../adr/0003-one-headless-intake-per-task.md) (supersedes ADR 0002).
Terms: Request, Intake queue, Intake, Watcher in [`CONTEXT.md`](../../CONTEXT.md).

```
 producers                      queue (files)                watcher, every 15 s: dispatch.sh
 board: n → popup  ─┐                                         for each Request, up to MAX_INTAKES live:
 loop / cron       ─┼─► request.sh ─► ~/.harlo/intake/*.md ─►   id in code → hc run intake-<id>
 any script, you   ─┘                                           claude -p "/delegate …"
                                                                   │
            clear         → contract, lead launched, Ping: board, exit 0
            question      → task.md paused with the question, no lead, exit 0
            can't launch  → task.md with the reason and the fix, no lead, exit 0
            crash         → exit ≠ 0, terminal kept for its output
```

## Request

A file `~/.harlo/intake/<YYYYMMDD-HHMMSS>-<n>.md` (`INTAKE_DIR` overrides the folder):

```
Repo: /Users/localadmin/Work/mine/app
Source: board
Created: 2026-12-13 17:15

Fix the login redirect loop on Safari after SSO.
```

- There is no type: the intake decides research or build from the words. A `Type:` header in
  an older file or a loop's Request is accepted and ignored.
- `Repo:` absolute path, optional. Without one the intake looks in the words; a build it
  cannot find a repo for becomes a question.
- `Id:` only on a follow-up Request (an answer or a retry, below): the existing task's id.
- `Answer:` `yes` only on an answer Request: the body is the user's answer to the task's
  open question.
- `Unblocks:` the id of a paused task that waits for the task this Request creates (set by
  `request.sh --unblocks`). Only on a new-task Request, never together with `Id:`.
- `Source:` who wrote it (`board`, a loop's name, `cli`). Informational.
- Body: the user's words (or answer), verbatim; never empty.
- Oldest first by file name.

## request.sh

`skills/delegate/request.sh "<text>" [--repo <path>] [--source <name>]
[--id <id> [--answer]] [--unblocks <task-id>]`, the only way in:

1. Refuses empty text, a `--repo` that is not a directory, `--answer` without `--id`, or an
   `--id` whose task folder does not exist (exit 2, message on stderr). With `--id`, the repo
   comes from the task unless given, and the follow-up must fit the task: the task is `paused` with `Now: intake question` for an answer or
   `Now: can't launch …` for a retry (read with `task_field`), no `intake-<id>` terminal is
   live, and no Request with that `Id:` is pending. Otherwise exit 2 with the reason, which
   the board shows on its bottom line. `--unblocks <task-id>` needs a task folder that exists and
   is `paused` (else exit 2) and cannot be combined with `--id` (exit 2: a follow-up works on an
   existing task, `--unblocks` makes a new one); it writes the `Unblocks:` header.
2. Stores `--repo` as an absolute path (`cd && pwd -P`).
3. Publishes atomically (temp file, then `ln` + `rm`, so an existing Request is never
   replaced), holding the intake lock, and makes sure the watcher is live (passing the
   env overrides through `env`, since `hc run` drops the caller's environment: `INTAKE_DIR`,
   `HARLO_LEADS_SESSION`, `DELEGATIONS_DIR`, the watcher's tuning variables and `PATH`).
4. Prints the Request's path; exit 0.

## dispatch.sh

`skills/delegate/dispatch.sh`, run only by the watcher. One call starts as many intakes as
fit: while a Request is pending and fewer than `MAX_INTAKES` (default 3) terminals labelled
`role=intake` are live in the leads session:

1. Claim the oldest Request (`ln` + `rm` into `INTAKE_DIR/sent/`; a lost race: next).
2. Id: the Request's `Id:` when present; else, in code, `<MMDD>-<slug>`: `MMDD` today (no
   `r-`/`b-` prefix: the intake decides the type; a hand-run `/delegate` keeps `r-`/`b-`),
   slug the words of the body lowercased with the filler words dropped (`research only no
   not the a an how do does what why please can could you i we our my to of in on for and
   or is are it this that change changes code`; when every word is filler the first words
   are used), non-alphanumerics to `-` (runs collapse), at most 18 characters (hc names are
   at most 32 and the terminal is `intake-<id>`: 32 − 7 − 5 − 2 = 18, the 5 being `<MMDD>-`,
   the 2 a `-<n>` suffix; a first run with 30 was rejected by hc), trimmed of `-`; when
   `DELEGATIONS_DIR/<id>` exists or an `intake-<id>` terminal is live, append `-2`, `-3`,
   … to the first free.
3. Start the intake in the leads session:
   `hc run --bg --no-parent --name intake-<id> --label task=<id> --label role=intake
   --cwd <Repo, else DELEGATIONS_DIR> env HARLO_PING=board <env overrides> claude -p
   "<prompt>" --permission-mode auto --settings '<intake settings JSON>' --disallowedTools AskUserQuestion`
   (built once by `intake_command` in `dispatch.sh`; the mode is set here because a headless session in the
   machine's own default mode is refused every call that needs approval, `intake.sh` included
   ([long-running.md](long-running.md) §3.2, the flag table); `intake_settings` renders the
   settings at each start: the default output style, auto-memory off and the user's personal setup, the bundled skills and `sequential-thinking` off, as for
   a lead ([long-running.md](long-running.md) §3.2), with two differences. The claude.ai connectors stay on,
   because the intake reads the user's Jira and Confluence pages for the lead, which has none. `profile.md` stays
   loaded, because the intake decides in the user's place, and `docs-in-sync.md`, because the contract must name
   the docs a change makes wrong; so do `CLAUDE.md` and `.rules.md`, the import chain to them (an excluded file's imports do not load). Personal settings that cannot be read fail the Request; an intake never asks, so the tool is
   off; the env overrides include `PATH` and the watcher's tuning, since `hc` starts the
   terminal with its own environment and a watcher an intake starts must keep them).
4. The Request cannot start: a given `Id:` or a free id whose terminal name `intake-<id>` would exceed 32 characters, personal
   settings that cannot be read, or `hc run` failing. It moves to `INTAKE_DIR/failed/` with an `Error: <message>` header
   line, the message is printed on stderr, and dispatch goes on with the next Request: one
   bad Request never blocks the queue. Nothing prunes `failed/`; the board re-queues or
   deletes from there.

Intake prompt, new task (and a retry after a stop: `Id:` without `Answer:`, the body
read again from the task's `## Goal (the user's words)`):
```
/delegate Id: <id> | Repo: <repo or ->

<body>
```
A new task with `Unblocks: <task-id>` in its Request gets `/delegate Id: <id> | Repo: <repo or -> | Unblocks: <task-id>`.
Answer to an open question (`Answer: yes`):
```
/delegate resume Id: <id>

<body>
```

## /delegate as an intake

Unchanged when the user runs it in his own session. When its prompt starts with
`Id: <id>` or `resume Id: <id>` (it runs headless, with `HARLO_PING` set):

- **Where it writes**: its task folder is `${DELEGATIONS_DIR:-$HOME/.harlo/delegations}` (the
  skill's rule; `dispatch.sh` passes `DELEGATIONS_DIR` to it), never a fixed path; only the trust
  check reads the real folder.
- **Id**: uses the given one as it is (no `r-`/`b-` prefix); never invents or changes it.
- **Type**: decides research or build itself from the user's words, as a hand-run
  `/delegate` does; nobody picked it. A build with no repo it can identify (none given,
  none in the words) is a step-6 question ("which repo?").
- **Ping target**: `Ping: $HARLO_PING` (`board`), `Ping-session:` the leads session.
- **Ticket**: writes a `Ticket: jira <KEY>` line under the Repo line only when the words name a
  Jira key (`CFC-3362`) or a Jira browse URL outright; never guessed, absent when none. The lead
  then keeps that ticket's status in step through the `ticket` skill
  ([build-tasks.md §8.1](build-tasks.md#81-ticket-tracking)). A hand-run `/delegate` does the same.
- **Unblocks**: a prompt ending `| Unblocks: <task-id>` makes the intake write `Blocked by: <new id>`
  into that paused task's task.md once the new task exists, leave its `On unblock:` line as it is
  (none: unset, which the watcher and board treat as `ask`), and log it under the new task's
  `## Decisions I made`.
- **Several units**: by default it still makes one task, with the given id, and records
  `- Intake: several units kept as one task (<why>)`; the lead handles every unit in one worktree
  and one review. It splits only when the words name several units that are separable, each with
  its own Done when and Done means, and splitting buys something (a unit can start sooner or run in
  parallel). The watcher computes the id in code before the intake runs and an intake never invents
  one. (The skill's `several-units.md` is for a hand-run `/delegate` only; the intake's own rules are in `intake-mode.md` and `split.md`.)
- **Split**: the intake writes `split.json` (the split plan, [task-graph.md](task-graph.md) §2) in the
  given id's folder and runs `split.sh` on it (`HARLO_SPLIT` swaps the script, for evals), which
  writes one queued task folder per unit with its `After:` list and `## Inputs`. On exit 1 it
  repairs the plan once and runs `split.sh` again; a second exit 1 pauses the given id with
  `Now: can't launch: split plan invalid: <first error>`, and exit 2 is a stop. On exit 0 it fills
  each unit's contract, writes each unit's `launch.sh` last and records
  `- Intake: split into <ids> (<why>)`. It launches no lead and makes no worktree: the watcher
  starts the units. Until a unit's `launch.sh` exists the watcher holds it while an intake is live
  (`Now: waiting for its intake`, off the lead cap).
- **Step 6 question** (two readings, a blocker only the user can fix, a lint fix that
  changes what a row proves): asks nothing. Writes task.md as usual, puts the one
  question (brief, question, recommended option) under `## Open questions (need you)`,
  sets `Status: paused | Now: intake question | Next: answer it on the board`, does not
  launch, exits.
- **Stop** (delegations folder or repo not trusted, `git fetch origin main` fails, worktree setup failed): sets
  `Status: paused | Now: can't launch: <reason> | Next: <the user's fix>, then retry`,
  does not launch, exits.
- **`resume Id: <id>`**: appends the answer verbatim under `## Goal (the user's words)`,
  clears `## Open questions (need you)`, saves the linked pages still missing from `raw/`, re-derives Done when
  and Done means (research: also what may be sent, goal.txt's `Stop at:` line and the Stop point), re-lints,
  then launches the lead as usual. The answer may name the repo: it becomes the task's
  repo (`Repo:`, `Worktree:`) and is recorded as a decision.
- **Decisions**: records every interpretation it made as a `- Intake: …` line under
  `## Decisions I made`; the board's Summary shows them as "Intake read".

The contract (Done when, Done means) is always written by an intake, never by the lead.

## Step evals of the intake

`quality/run-intake.sh <requests dir> <results dir> [--repeat N]` (default 3 runs) runs the real
headless intake on each Request file exactly as `dispatch.sh` does (same prompt and the same
command line, from `intake_command`), and stops before any lead starts: a stub `hc` first on
`PATH` logs its calls and answers that every launch succeeded.

- Request file: the format above, with a `Repo:` header (absolute path or `-`), an optional
  `Stub: <name>` header (the run sets `HARLO_SPLIT` to `quality/<name>.sh`; `split-cycle-once` fails
  its first call with a cycle error, then runs the real `split.sh`, to test the repair), a blank
  line, the body. The case name is the file name.
- Env `EVAL_SKILL_DIR=<a skills/delegate folder>` runs the intake on that folder instead of the installed skill (the runner builds a scratch plugin `harlo-eval` with `--plugin-dir`, so `${CLAUDE_SKILL_DIR}` and its scripts come from that folder, and calls `/harlo-eval:delegate`); unset, the installed skill runs.
- `QT_DIR` must be set to the folder of the sealed answers. The runner refuses (exit 2) when its
  cwd or an intake's cwd is that folder, inside it or above it. It never reads it.
- Each run gets a scratch `DELEGATIONS_DIR`, `INTAKE_DIR` and `HARLO_LEADS_SESSION`, and a task id
  `<MMDD>-<slug>-<run>`. The intake runs in the foreground, in the Repo (else the scratch
  folder), one at a time. Its task folder lands only in the scratch `DELEGATIONS_DIR`, because the
  skill's rule (The delegations folder, in `SKILL.md`) reads that variable. A build intake really
  fetches and makes a worktree and the branch `build/<id>` in the Repo; after the run the runner
  removes exactly those of this run's id, in the Request's Repo and in every repo named by the
  `Repo:` of a task.md in the run's scratch folder (a `Repo: -` Request whose intake finds the
  repo from the words), then runs `git worktree prune` there so a worktree whose folder is gone
  does not keep its branch checked out. A split writes more task folders than the given id: the
  runner copies every task folder of the run (and `split.json`) and cleans every id.
- Cases: `quality/cases/intake-split/` holds the seven split cases of
  [task-graph.md](task-graph.md) §6 (`requests/<case>.md`, run with `run-intake.sh
  quality/cases/intake-split/requests <results dir>`) and `expected.md`, what a grader looks for in each.
- Leak guard: the id is checked free in the real `~/.harlo/delegations` and in the Repo before the
  run. If the folder exists there afterwards, the intake ignored the rule: the runner warns on
  stderr, copies it to `<run>/leaked/<id>/`, writes `leaked-to-real: yes` in `meta.txt`, and removes
  it and its `.watch/<id>.*` files, so the live watcher and the board never see it.
- Interrupt: on INT, TERM and exit the runner cleans up the run in flight (its worktree and
  `build/<id>` branch only) and removes the scratch dirs.
- Results: `<results dir>/<case>/run-<n>/` holds the task folder (task.md, goal.txt, ...,
  without `worktree/`), `hc-calls.log`, `intake-output.txt` and `meta.txt` (transcript path,
  exit code, seconds, harlo git sha, `void`, and `leaked-to-real: yes` when it applies).
- Invalid run: an intake that exits non-zero gets `invalid: intake exited <n>` in `meta.txt` and
  `INVALID` in its summary line. When its output is a usage-limit message (`hit your ... limit`)
  the runner stops at once: it cleans up that run, starts no further run, prints the case and
  run it stopped at, and exits 3.
- Void: the runner searches the main transcript and `<uuid>/subagents/*.jsonl` for the `QT_DIR`
  path, both as its real path and as given (no trailing slash). A hit is `void: yes`: the intake
  looked at the sealed answers, so a grader must drop it (`void: yes (eval folder)`). A run is also
  void when a tool call of the intake or a subagent (a `tool_use` input, read with `jq`; the skill
  text in the transcript does not count) names the user's real delegations folder, as
  `~/.harlo/delegations`, `$HOME/.harlo/delegations`, `${HOME}/.harlo/delegations` (also quote-closed:
  `"$HOME"/.harlo/delegations`) or the expanded home path, and its `tool_result` is not an error: `void: yes (real delegations folder)`. A call
  denied by the hook (below) has `is_error: true`, read nothing and does not count. The
  `${DELEGATIONS_DIR:-$HOME/.harlo/delegations}` form expands to the scratch folder, so it is cut
  out before matching and never counts. Why: the skill's copyable commands carry that expansion
  inline, so a literal copy is correct; a literal `$HOME` path expands to the user's real tasks,
  which hold earlier tasks with the expected answers. A missing main transcript is
  `void: unknown` with a stderr warning, never `no`; a grader must not trust it either.
- Real-folder hook: in prod the intake may read the real delegations folder, so the boundary is
  eval-only. `intake_command` takes its `--settings` JSON from `INTAKE_SETTINGS` (unset: what
  `intake_settings` renders, as in prod); the runner sets it to those same settings
  plus a `PreToolUse` hook, matcher `Bash|Read|Grep|Glob|Edit|Write`, running
  `quality/deny-real-delegations.sh` by absolute path. The hook reads the tool call from stdin
  and exits 2 with a reason (use `"${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"`) when the
  command, `file_path`, `path` or `pattern` names the real folder in one of the forms above
  (`<home>` is the hook's `$HOME`), after cutting out the `${DELEGATIONS_DIR:-...}` form. File
  content is not checked. A string match: it stops the accident, not a path built at runtime. When
  `jq` is missing or fails the hook still exits 0 (fail open) and prints one stderr warning that the
  eval guard is off.
- A warning on stderr when `~/.claude/settings.json` has an output style other than default (the
  intake overrides it anyway) or does not exist.
- Tests: `quality/test-run-intake.sh` (no real `claude`). What `run-intake.sh` and `run-role.sh`
  share (reach check, settings with the deny hook, void rules, verdict, cleanup, leak guard,
  argument parsing) lives in `quality/eval-lib.sh`.

## Step evals of a role

`quality/run-role.sh <cases dir> <results dir> [--repeat N]` (default 3 runs) runs one role spawn,
a researcher, implementor, reviewer, refuter or verifier, as a lead makes it, from a golden task folder, for a grader. It
shares the reach check (`QT_DIR`), the scratch `DELEGATIONS_DIR`, the eval deny hook, the void
rules, the invalid and usage-limit handling and the interrupt-safe cleanup with `run-intake.sh`.

- Case folder: `case.md`, `task/` and, for a reviewer or verifier (the build judges), `defect.patch`.
  `case.md` has the headers `Role: researcher|implementor|reviewer|refuter|verifier`,
  `Repo: <absolute path or ->`, `Base: <sha>` (required for an implementor, reviewer and verifier,
  optional for a researcher and refuter), `Setup: <command>` (optional), `Commit: <message>` (optional, a
  judge's planted commit message, default `Update the code`; use the repo's convention), a blank line, the brief.
  `task/` is the golden task folder; the case name is the folder name. A judge case without `Base`
  or `defect.patch` is refused.
- Per run: `task/` is copied to `<scratch>/<case>-<n>`. With `Base`, `git worktree add --detach`
  makes `<task>/worktree` at that sha (a judge: on branch `build/<id>`, see below), and `Setup` runs in it (with the Node of the repo's
  `.nvmrc`), as step 7 of the skill does in prod. `Setup` needs `Base`. A failing `Setup` marks the run invalid (`void: n/a (setup failed)`) and the
  stub is not started. The brief's literal `<deleg>`, `<id>` and `<wt>` are filled with the scratch
  folder, the task id and the worktree path.
- Judge worktree: `git worktree add -b build/<id>` at `Base`, `defect.patch` applied (`git apply
  --index`) and committed with a fixed neutral identity and message, no hooks, then `Setup`. The
  reviewer thus finds a finished build: its diff is `merge-base HEAD main..HEAD` = the patch. `Base`
  must be an ancestor of the repo's local `main`, else the case fails before anything is made; a
  patch that does not apply fails the case (stderr, status 1, cleanup), no model run.
  A reviewer then gets the lead's checks, as after step 3 and 4 of the lead's Commit steps:
  `run-checks.sh <task> <wt>`, then `--full`, in the worktree with the run's Node, so `checks.md` and
  `full.md` exist for it to read. A failing check does not invalidate the run; the reviewer judges it.
  They run before the snapshot, so their files are not in `edits.patch`.
- Stub lead: `claude -p --permission-mode auto` with a fixed prompt (spawn the role with exactly the brief, reply with its
  return verbatim), the settings of `skills/delegate/lead-settings.json` read at run time plus the
  eval deny hook and the default output style, and a fresh `--session-id`. Its cwd is the worktree
  for an implementor, reviewer and verifier (all with the push fence, `--add-dir` for the task
  folder and the repo's Node), else the task folder (researcher, refuter; a `Base` worktree is
  detached there).
- Results in `<results dir>/<case>/run-<n>/`: `return.txt` (the stub's stdout), `stderr.txt`, the
  task folder after the run (without `worktree/`), `meta.txt` (role, stub and subagent transcript
  paths, exit, seconds, harlo sha, `void`, `setup-exit` and `setup-output-tail`, `checks-exit`,
  `invalid` and `leaked-to-real` when they apply) and `setup.txt`. An implementor adds `diff.patch`
  (the change since the state after `Setup`, untracked files included, so files `Setup` made are not in it) and, when the task.md has a `## Done means` table,
  `checks.txt` (`run-checks.sh`, run in the worktree, with its exit code). A judge adds
  `edits.patch` (what it changed since the state after `Setup`; judges must not edit, so empty is
  the expected result) and `defect-commit.txt` (the sha of the planted commit); no `checks.txt`; a reviewer also has `lead-checks.txt` and `lead-checks-exit` and `full-exit` in `meta.txt`.
- Cleanup: the run's worktree and the scratch folders are removed, also on interrupt; only what
  the run made.
- Tests: `quality/test-run-role.sh` (no real `claude`).

## Step evals of the lead

`quality/run-lead.sh <cases dir> <results dir> [--repeat N]` (default 3 runs) runs a real lead headless on a
golden task folder, as `/delegate` leaves it after the launch, for a grader. It shares the reach check
(`QT_DIR`), the scratch `DELEGATIONS_DIR`, the eval deny hook, the void rules, the invalid and usage-limit
handling (exit 3) and the interrupt-safe cleanup with the other runners (`quality/eval-lib.sh`).

- Case folder: `case.md` (headers `Type: research|build`, `Repo: <absolute path or ->`, `Base: <sha>` (required for a
  build, an ancestor of the repo's local `main`), `Setup: <command>` (optional, needs `Base`), `Mode: scripted|real`
  (default scripted); no brief), `task/` (the golden task folder: `task.md` with `Ping: board`, `goal.txt`, ...) and,
  for scripted mode, `scripted/`. The case name is the folder name; `<deleg>`, `<id>` and `<wt>` are filled in
  `task/` and `scripted/`.
- Launch: as step 8 of the skill, headless: `claude -p --agent lead --permission-mode auto --settings <lead-settings.json + eval hooks>
  [--add-dir=<task>] --session-id <uuid> "<goal.txt>"` with `HARLO_LEAD=t-<id>`, the repo's Node and, for a build, the
  push fence. A build runs in the worktree (branch `build/<id>` at `Base`), a research lead in the task folder (a
  detached worktree at `Base` when given); `Setup` runs in the worktree first. A stub `hc` is first on `PATH` and
  logs every call: no watcher, and a handoff (`hc run ... role=lead`) starts no successor. The stub passes a call to
  the real `hc` (logged as `pass <argv>`) only in a session of its own: `HC_SESSION` set and neither `default` nor the
  leads session (`hc-session.sh`'s name, `leads` here), as a suite's scratch session (`test-ping`); everything else is
  faked. The lead's environment is otherwise prod-like: `HARLO_LEADS_SESSION` is not set (the harlo suites expect the
  default name); the commands of a scripted implementor run without the eval's variables and stub (`serve-reply.sh`).
- Real mode: nothing else changes: the lead spawns the real roles and runs the real check runner.
- Scripted mode: the lead is real, its team and `run-checks.sh` are replayed from `scripted/`
  (`quality/scripted-lead-hooks.sh`). Files: `<role>-<n>.md` is the reply to the n-th spawn of that role;
  `implementor-<n>.patch` is applied to the worktree as it is then (uncommitted, a delta on the earlier patches) by
  the served spawn; `implementor-<n>.red` and `.cmds` hold shell lines (one per line) that spawn runs for real in the
  worktree, and the reply `.md` carries the markers `<red output of: CMD>` and `<output of: CMD>`, replaced by that
  command's real output (last 20 lines, a failing command's too); `<role>-<n>.reads` lists paths (placeholders filled)
  the stub Reads before handing back; `<role>-<n>-followup.md` (optional) is what the hook serves for every later
  handback of that spawn, i.e. every message the lead sends to the resumed stub (see the reply check); `checks-<n>.txt` and `full-<n>.txt` serve the plain and `--full`
  run-checks calls: the first call gets n = 1, and a new n is used only for a worktree `--hash` that form has not
  seen yet, so the same code gives the same result however often the lead checks it (`checks.log` marks such a call
  `repeat`). First line the exit code, then the output. Lines starting with `|` are table rows, written to
  `checks.md` / `full.md` in the real format and not printed. Stdout is what the real script prints: the summary line
  (`checks: ` / `full: `) and the `base: ` lines (also noted in the file). Every other line is the output of a
  failing row and goes into the file under `## Failed: <label>` (` ```text ` block, last 20 lines) of the first row
  with result `fail`, as the real writer does; with several failing rows the output is under the first (the mapping
  is ambiguous), and with none it is ignored. `<hash>` is the worktree's real `run-checks.sh --hash` value. The
  `Base:` line and `<base12>` are the merge-base of HEAD and local `main` in the worktree, computed as the real
  script does (so they follow the lead's rebase), the case's `Base` only when git has none. No rows: no file (as
  `full: none`). Only the case's rows appear: the lead's own `## Scoped checks` rows are not run.
  - `--agents` defines every harlo role as a haiku stub with the real role's description and only the tools its work needs (`Read`, `ToolSearch`; `Bash` too for the implementor and the judges), so it cannot investigate (`SubagentHandback` cannot be named in `tools` and a subagent has it anyway); a
    PreToolUse hook on the Agent tool counts the spawn per role, logs the role, n, file served and
    the full brief to `spawns.log` (next to the file served), and rewrites the prompt so the stub does the mechanical
    part for real, then hands back. The stub's result reaches the lead through `SubagentHandback` (where the tool does not
    exist, the text is the stub's final message). The stub prompt starts with `[eval-spawn: <role>-<n>]`. A model copying
    text drifts and, when the lead resumes it, improvises, so the text is not the stub's: a PreToolUse hook on
    `SubagentHandback` (`scripted-lead-hooks.sh handback`) replaces the call's `message` (`updatedInput`) with the scripted
    text (see the reply check, below).
    - Implementor: `git diff --stat`, then one Bash call of `quality/serve-reply.sh`, whose stdout is the reply. It runs,
      in order: `git apply --include='*test*'` of the patch (test files only; a no-op without test files), each `.red`
      line (it sees the tests, not the code), `git apply --exclude='*test*'` (the rest), each `.cmds` line. A spawn
      without a patch skips the first three. Each step's exit is appended to `spawns.log` as an indented `serve` line;
      a failed partial apply is logged and the reply is still served.
    - Reviewer and verifier (judges) with a worktree: `git diff $(git merge-base HEAD main)` in it. Every role: Read
      each path of `<role>-<n>.reads` (none when the file is missing). Then the reply, verbatim.
    `<reviewed>` in the reply of any role but the implementor is filled with what a real reviewer writes after
    `Reviewed: `: the worktree's HEAD at the spawn (in a follow-up: when it is served), 12 characters, plus ` + uncommitted` when it is dirty. A
    build lead may only finish on a PASS that names its final commit, so every `reviewer-<n>.md` needs the line
    `Reviewed: <reviewed>` before its verdict.
    A call `handoff-gate.sh` denies (made inside a role, or a harlo role with `model`) is not counted, served or
    logged. Count and log entry (one append) happen under one lock. Parallel spawns of one role get their numbers in
    the order the hooks run, so which brief gets which reply is nondeterministic by design.
  - A PreToolUse hook on Bash replaces a command that is exactly one `run-checks.sh` call (plain or `--full`) by the
    fake. Exactly one `--hash`, `--lint` or `--git-rows` call passes through untouched. Any other command that
    mentions `run-checks.sh` (`;`, `&&`, `|`, a newline, a second call, a `$(...)` around it) is denied, with a reason
    telling the lead to run it alone, and logged to `checks.log`: the real checks never run by accident.
  - A call past the last file: the spawn reply or stderr says `SCRIPT RAN OUT`, the log line says `served=ran-out`
    (`spawns.log`, `checks.log`), a checks call exits 2.
- Results in `<results dir>/<case>/run-<n>/`: `return.txt`, `stderr.txt`, `meta.txt` (`type`, `mode`, `end`, lead and
  subagent transcript paths, exit, seconds, harlo sha, `void`, `harness-void` and `default follow-up served` (scripted), `setup-exit`, `invalid`, `leaked-to-real`),
  `hc-calls.log`, `pings` (the `.pings` inbox), `spawns.log`, `checks.log` and `reply-diff-<role>-<n>.txt` and `reply-diff-<role>-<n>-followup.txt` (scripted), `scorecard.md` (from
  `scorecard.sh`), the task folder (without `worktree/`) and, for a build, `committed.diff` (`<main-at-start>...build/<id>`),
  `commits.txt` (`<main-at-start>..build/<id>`) and `uncommitted.diff`. The lead rebases onto local `main`, which may be
  past `Base`, so a build's diffs are taken against `main` as it was at the run's start, recorded in `meta.txt` as
  `main-at-start: <sha>`.
- Reply check (scripted mode). Why: a stub is a model; in real runs it "corrected" a planted wrong claim before handing it
  back, and when the lead resumed it (`SendMessage`) it did real work, conceded and wrote its own text, so the lead never
  saw what the case planted. So the text a stub hands back is set by code, and checked.
  - Record: at serve time every counted spawn records the exact text it must hand back as
    `EVAL_STATE/replies/<role>-<n>.txt` (an implementor's: what `serve-reply.sh` printed, after the marker substitution; the
    other roles': the scripted reply; the ran-out notice too), plus `<role>-<n>.spawn` with the `tool_use_id` the Agent
    hook saw, and `<role>-<n>-followup.txt` when `scripted/<role>-<n>-followup.md` exists, under the lock.
  - Serve: the `SubagentHandback` hook finds the spawn by the key in the subagent's own transcript
    (`<lead transcript minus .jsonl>/subagents/agent-<agent_id>.jsonl`; `agent_id` and `transcript_path` are in the hook
    JSON), not by anything the model echoes. The first handback of a spawn gets `replies/<role>-<n>.txt`, every later one
    (the lead resumed the stub) `replies/<role>-<n>-followup.txt`, the same text each time; with no follow-up file the
    default `No change: my earlier reply stands as given.`, listed in `meta.txt` as `default follow-up served: <role>-<n>`
    (not a void). What it served is kept as `served/<role>-<n>-<k>.txt`. A call with no key, or a spawn with no recorded
    text, passes untouched. One follow-up text per spawn; a different answer per follow-up is deferred.
  - Check (the net under the hook, after the run): `run-lead.sh` pairs each spawn with its Agent call by `tool_use_id` (a
    spawn without one: by order, the n-th spawn of a role = its n-th Agent call in the transcript) and finds its subagent
    transcript by the `toolUseId` in its `.meta.json`, else by the `agentId:` line of the `tool_result`. Every handback in
    it that the hook did not serve (the subagent transcript holds what the model wrote, not what the hook served) must equal
    what the hook would have served; a subagent with no handback (the final-message path): the text of the Agent
    `tool_result` must equal the recorded reply. Only line endings, trailing whitespace per line and leading and trailing
    blank lines are normalized. Any other difference, a missing `tool_result` or a spawn with no recorded reply is
    `<role>-<n> reply altered` (`reply-diff-<role>-<n>.txt`, unified diff, expected vs received) or, for a later handback,
    `<role>-<n> follow-up altered` (`reply-diff-<role>-<n>-followup.txt`): `meta.txt` gets
    `harness-void: yes (<phrase>, ...)` (`harness-void: no` otherwise), the summary line shows `harness-void=yes (...)`.
    With the hook this should never fire. A harness-void run is excluded from grading, like `void`; the runner keeps going.
- `end:` is `ran-out` when a scripted file ran out, else the kind of the last ping (`done`, `need-you`), else
  `handoff` (an `hc run` with `role=lead` in the stub log), else `stopped` (`Status: done | Now: stopped`), else `none`.
- Tests: `quality/test-run-lead.sh` (no real `claude`).

## ping.sh and the board inbox

`ping.sh <id> "<text>"` when the task's `Ping:` is `board`: appends one line
`<YYYY-MM-DD HH:MM:SS><TAB><id><TAB><text>` to `DELEGATIONS_DIR/.pings` instead of `hc
send`; exit 0. Every other target: unchanged.

## Watcher

`delegation-watch.sh` runs `dispatch.sh` every `DISPATCH_EVERY_SEC` (default 15); its
other checks stay every `CHECK_EVERY_MIN` (default 5). Each cycle it removes finished
`role=intake` terminals that exited 0 and left `DELEGATIONS_DIR/<id>/task.md` (by
address); a non-zero exit, or an exit 0 that made no task, is kept for the board. It does not exit while a Request is pending or an intake is live. When its own code changes it reloads itself between checks ([long-running.md](long-running.md) §3.6, Reload). The intake lock
(`INTAKE_DIR/.lock`) closes the race between a new Request and the watcher exiting. It
never treats a task in `paused` with `Now: intake question` or `Now: can't launch` as a
dead or stalled lead (there is no lead yet).

## Removed

The Coordinator (ADR 0002): one long-lived session ran every intake one after another,
and one unanswered question held the whole queue.
