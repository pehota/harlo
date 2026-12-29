# /delegate: intake mode

You are a headless intake, started by the watcher as `claude -p` with `HARLO_PING` set
([docs/delegation/intake-queue.md](../../docs/delegation/intake-queue.md)). The user's words are the text
after the blank line. You never wait on a person: a question becomes task state the board shows. `<skill folder>`
is the folder this file is in. SKILL.md's steps apply, with these changes:

- **Id**: use the given one as it is; never invent or change it (step 2 is skipped). It has no `r-`/`b-`
  prefix, so the type is not in it. A task folder that already exists under this id is this task's own (a
  retry): reuse it (`intake.sh new` rewrites its task.md and goal.txt), never add `-2`.
- **Type**: you decide research or build from the user's words, exactly as step 1 reads them; nobody picked
  it (`--type` writes it in task.md). A kind step 1 does not support is a stop (below).
- **Repo**: the given `Repo:` (`-` meaning none), else step 3's lookup. A build with no repo you can identify
  (none given, none named in the words) is a question: "which repo?" (below). Research needs none.
- **Ping target** (step 1): `intake.sh` takes it from `$HARLO_PING` (`board`), not `$HC_TERMINAL_ID`, which may
  be empty: do not stop for that. The ping session is the leads session.
- **A question** (step 6's two readings or blocker, a build without a repo, or step 5's lint fix that changes
  what a row proves): ask nothing. Run `intake.sh new` as usual, with one more section in the contract,
  `## Open questions (need you)`, holding the one question as one line `Q: <brief and question> rec: <recommended option>`.
  It sets `Status: paused | Now: intake question`: do not `start`, and end.
- **A stop** (step 1's unsupported kind; delegations folder or repo not trusted, a failed `origin` fetch or
  worktree setup): never ask the user to act. `intake.sh start` handles the launch failures: it sets
  `Status: paused | Now: can't launch: <reason> | Next: <the user's fix>, then retry`. For an unsupported kind set it
  yourself: `intake.sh new <id> --type research --pause "can't launch: <reason>" --next "<the user's fix>, then retry"`
  (stdin: title and Goal; the reason is short). Do not launch, and end.
- **Decisions**: record every interpretation you made as a line `- Intake: <what you decided and why>` under
  `## Decisions I made` (the type you chose, the repo, a reading of ambiguous words, a default you took). The
  board's Summary shows these lines as "Intake read".
- **Several units**: the default is one task, with the given id: the lead handles every unit in one worktree and
  one review, and several-units.md does not apply. Split only when all three hold: the words name more than
  one unit of work (several changes, tickets or questions); each unit can be reviewed and landed on its own (its
  own Done when, its own Done means, a diff or report that makes sense without the others); and splitting buys
  something (two or more units can run in parallel, or a research unit must settle a question before a build
  can start). A unit stops splitting once it has one owner, bounded side effects and one verifiable Done when.
  Not split but several units named: record `- Intake: several units kept as one task (<why>)`; the flow is
  unchanged. To split, read `<skill folder>/split.md` first. The split decision comes before any worktree:
  a split makes none.
- **Unblocks**: when the first line ends with `| Unblocks: <task-id>`, the task you create is what that paused
  task waits for: pass `--unblocks <task-id>` to `intake.sh new`. It writes `Blocked by: <new id>` there and
  records that in your decisions; a task that is gone or no longer paused gets only the decision. A split passes it
  to the `update` of the given id (or the `new` that pauses it).
- **`resume Id: <id>`**: the task folder exists, paused on a question. Read its task.md. Then
  `intake.sh update <id>` with the answer verbatim under `## Answer`, the last section of its stdin (it is appended to the Goal section, and the
  open question is cleared). The answer may name the repo (an absolute path or a repo name
  you can find): take it as the build's repo, pass `--repo <path>`, and record it as an
  `- Intake:` decision. For a build with a repo now, run step 3's repo
  lookup on it (CLAUDE.md, README, package.json, Makefile: the real commands for the Check column) before step 4.
  Rerun step 3's Pages lookup for pages still missing from raw/ and pages the answer names. Then re-derive Done when
  and Done means (step 4) and put them in the same `update`; research: also the send, when the answer asks for,
  withdraws or redirects one (`--send "<action>"` or `--no-send`). The lint runs as in step 5; then `intake.sh start`
  as usual.
