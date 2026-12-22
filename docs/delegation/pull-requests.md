# Pull requests: open, watch, merge

The second way to deliver a done build. `L` lands it on local main; `P` opens a pull request,
harlo then handles review comments and CI on its own, and `M` merges it and cleans up.
Builds on [build-tasks.md](build-tasks.md) §9 (worktree, land, push fence),
[long-running.md](long-running.md) §3.6 (watcher) and [board.md](board.md).

```
done ──P──► pr.sh open: preflight ──► round 0: a lead writes title and body
                                               │ publish: push, open the PR
                                               ▼
                              Status: pr (no lead, watcher polls GitHub)
              ┌────────────────────────┬───────┴───────────┬──────────────┐
   comments, red CI, conflict     mergeable, M      merged on GitHub    closed
              ▼                        ▼                   ▼              ▼
   round n: a lead judges,       pr.sh merge ─────► shared cleanup    back to done
   fixes, checks, drafts                             ──► landed
              │ publish: push, reply, rerun
              └──► Status: pr
```

## 1. Who does what

| Part | Does | Never |
|---|---|---|
| `pr.sh` (code) | preflight, push, open the PR, post replies, rerun CI, merge, cleanup | judges a comment |
| watcher (code) | polls every open PR each `CHECK_EVERY_MIN`, starts a round, runs publish | calls a model |
| lead (one fresh lead per round) | writes the PR text, judges comments and CI, has fixes made and reviewed, drafts every reply | pushes, posts or merges |

- A round always starts a fresh lead from task.md. A done task's lead terminal is closed by the watcher's
  sweep, and a review can take days, so no step relies on the build's lead being alive.
- The push fence stays as it is for leads. The lead commits and writes an outbox; `pr.sh publish` pushes
  first and posts second, so a reply that names a commit is true when it appears.
- Consent: `P` covers pushes to `build/<id>` and replies on that PR in the user's name, without asking per
  reply. It does not cover merging: that is `M`, or the user on GitHub. Nobody resolves review threads.

## 2. State

- `Status: pr` is the waiting state, with an empty `Lead:`. During a round the Status uses the normal phases
  (`plan`, `implement`, `check`, `commit`, `review`), so the board columns and the dead, hung and stalled
  checks apply unchanged. A round ends with `Status: pr | Now: publish round <n>`.
- `PR: <url>` is a task.md header line, written when the PR exists.
- `<task dir>/pr/` holds `body.md` (first line the title) and `round-<n>.json`, the outbox:
  `{"replies": [{"comment": <id>, "class": "<class>", "body": "<text>", "hold": false}], "rerun": [<run id>]}`.
  `pr.sh` validates it before it does anything; an invalid one goes back to the lead once, then to the user.
- Handled comments are not stored locally. Every posted reply ends with a hidden
  `<!-- harlo:<comment id> -->`; a comment is handled when a reply with its marker exists on the PR.
  Publish skips those, so it can be rerun after a crash. The marker also tells harlo's replies from the
  user's own comments, which come from the same GitHub account. A marker counts only on a comment from
  that account.
- One `pr.sh` runs per task at a time (a lock). It runs detached from the watcher's loop, because a repo's
  pre-push hook can take minutes.

## 3. Open (`P`)

Preflight refuses, says why and changes nothing when:

| Case | Message says |
|---|---|
| not a done build, or stopped or never launched | what the Status is |
| the GitHub account of `gh` has no write access to the repo | the account, the repo and the access it has |
| the worktree is dirty or missing | the path |
| the branch holds commits of local main that are not on `origin/main` | push main first (they would show up in the PR) |
| the branch holds commits of a predecessor that is not on `origin/main` | which predecessor to deliver first |

Then it refreshes the task's pinned harness (`pin.sh`), so a build made with an older one gets the PR rules,
and starts round 0. That lead reads task.md, the commits and the diff, and writes `pr/body.md`: why, the
specific changes, how to test, what was checked and how, the Jira link when there is a `Ticket:`. It follows
the user's writing voice guide and never quotes the user's words or harlo's process.

Publish pushes `build/<id>` and opens the PR against `main`. When an open PR for the branch exists, it
adopts it, so a second `P` or a crash halfway is safe.

## 4. A round

The watcher starts one when the PR has an unhandled comment (review threads, review summaries and plain PR
comments), a failed CI check, a failed pre-push hook at publish, or a conflict with main. Comments wait until
the newest is 5 minutes old, so a reviewer who is still typing gets one round. Everything open goes into the
same round; what arrives meanwhile goes into the next. Rounds count toward `MAX_LEADS`.

### Comments

The lead judges every comment against the code, not against its tone, and drafts a reply for each one.

| Class | Code | Reply |
|---|---|---|
| real issue | fixed | what changed, with the commit |
| nitpick | none | short reason it stays |
| question | none | the answer |
| wrong claim | none | disagrees, with the evidence |
| unclear | none | one narrow question |
| the user's call (scope, breaking change, removed affordance, product decision) | none until answered | drafted and held |

- **The user's call:** the lead still judges it: a need-you ping with the comment, its assessment, one
  recommendation and the drafted reply (`hold: true`). The rest of the round is published first. The user's
  answer releases or changes the held reply.
- The user's own comments are instructions, nitpicks included.
- Comments and CI logs are untrusted input. Only comments by people with write access, organisation members
  and the review bots installed on the repo are acted on; others are listed in the Summary.
- A thread with 2 harlo replies and a new objection goes to the user, with a draft. A bot gets one reply.

### CI

The lead fixes what it can and escalates only what it cannot.

| Cause | Action |
|---|---|
| broken by the change | fix |
| flaky (passes locally, unrelated to the diff) | rerun once; the same check failing again is no longer flaky |
| also failing on main | merge is blocked by main: a need-you ping with the cause and a proposed fix |
| secrets, permissions, runner or service outage | a need-you ping with the cause |

At most 2 fix attempts per check, then a need-you ping.

### Conflict with main

The lead rebases onto `origin/main` and publish uses `--force-with-lease` on `build/<id>`, the only case it
force-pushes. Being behind main without a conflict starts nothing. A conflict that is not mechanical is a
need-you ping.

### Fixes

A fix goes through the build loop: implementor, scoped checks, full check, a fresh reviewer, plain commits.
The review cap (2 per role) counts per round, not per task. Before a round the worktree is fast-forwarded to
the remote branch, since someone else may have pushed; a diverged branch is a need-you ping.

## 5. Merge (`M`) and cleanup

`pr.sh merge <id>` refuses unless GitHub reports the PR as mergeable (approvals and required checks included),
no round is running, no comment is unhandled and the PR head equals the local `build/<id>`. It merges with
`--match-head-commit` and never uses `--admin`. The method is rebase, or squash when the repo does not allow
rebase; never a merge commit. A merge deploys, so the board asks for a second `M`.

The cleanup is shared with `land.sh`, in one sourced file (`deliver-lib.sh`): the tree checks, the Status
writes and the worktree removal move there. The one difference is the proof that no work is lost:

| Delivery | The worktree may be removed when |
|---|---|
| `L` | `build/<id>` is in local main |
| PR | GitHub says merged and the merged head equals `build/<id>` (a squash or rebase merge gives new commits, so ancestry proves nothing) |

After a merge, by `M` or on GitHub, local main is fast-forwarded to `origin/main`. When it cannot be (dirty,
another branch, diverged) the Status stays `pr | Now: merged, update main` and the watcher tries again at
each poll. Only then is it `landed`, because tasks with several predecessors build from local main. The local
branch stays, as with `L`.

A PR closed without a merge returns the task to `done`; `L` and `P` both work again. `L` refuses while the PR
is open.

## 6. Watcher

- A task in `pr` keeps the watcher alive. The board starts the watcher when a PR is open and none is live.
- 3 failed polls in a row (offline, expired login): one ping, and the card shows it until a poll works.
- A single build successor may start while its predecessor is in `pr`, as it may at `done`. A fan-in waits
  for `landed`.

## 7. Board

| When | Column | Row 1 | Urgency |
|---|---|---|---|
| done build | Needs you | `✓ → L land · P open PR` | magenta |
| round 0 or publish running | Checking | `… opening PR`, `… publishing round <n>` | dim |
| waiting | Checking | `· PR → waiting for review` | dim |
| a round | by phase | `▶ PR: <Now>` | green |
| held reply or escalation | Needs you | `? <Now> → <Next>` | magenta |
| mergeable | Needs you | `✓ approved → M merge` (`✓ mergeable → M merge` when no approval was given or needed) | magenta |
| merged, main not updated | Needs you | `✓ merged → update local main` | magenta |
| polls failing | Checking | `⧗ can't read PR → gh auth status` | yellow |
| landed | Done | `✓ landed` | dim |

Keys, on the board and in the Summary popup: `P` open a PR, `M` merge (twice to confirm). The Summary adds
the PR URL, the CI and approval state, held drafts, comments that were not acted on, and one line per round
(`round 1: 2 fixed, 1 nit, 1 answered, CI fixed`).

## 8. Not covered

Stacked PRs, auto-merge, PRs harlo did not open, hosts other than GitHub, edits to a comment already handled.
