# Pull requests: open, watch, merge

The second way to deliver a done build. `L` lands it on local main; `P` opens a pull request,
harlo then handles review comments and CI on its own, and `M` merges it and cleans up.
Builds on [build-tasks.md](build-tasks.md) §9 (worktree, land, push fence),
[long-running.md](long-running.md) §3.6 (watcher) and [board.md](board.md).

```
done ──P──► pr.sh open: preflight ──► round 0: a lead writes title and body   (a PR opened by hand is adopted: no round 0)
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
| watcher (code, `pr-watch.sh`) | runs `pr.sh poll` for every open PR each `CHECK_EVERY_MIN` and acts on its verdict: starts a round, runs publish or finish, pings | calls a model |
| lead (one fresh lead per round) | writes the PR text, judges comments and CI, has fixes made and reviewed, drafts every reply | pushes, posts or merges |

- A round always starts a fresh lead from task.md. A done task's lead terminal is closed by the watcher's
  sweep, and a review can take days, so no step relies on the build's lead being alive.
- The push fence stays as it is for leads, and `gh` is read-only for them ([build-tasks.md](build-tasks.md) §9, GitHub fence and delivery fence). The lead commits and writes an outbox; `pr.sh publish` pushes
  first and posts second, so a reply that names a commit is true when it appears.
- Consent: `P` covers pushes to `build/<id>` and replies on that PR in the user's name, without asking per
  reply. It does not cover merging: that is `M`, or the user on GitHub. Nobody resolves review threads.

## 2. State

- `Status: pr` is the waiting state, with an empty `Lead:`. Its Now is exactly one of these; the board matches the text:

  | Now | Written by |
  |---|---|
  | `opening PR` | `pr.sh open`, until round 0's lead starts |
  | `publish round <n>` | the lead at the end of a round; `pr.sh publish` when it could not finish |
  | `publishing round <n>` | `pr.sh publish` while it runs |
  | `waiting for review`, `approved, ready to merge`, `mergeable, ready to merge` | `pr.sh poll` (and publish and open: `waiting for review`) |
  | `merged, update main` | `pr.sh finish` and `merge`, while local main cannot be updated |
  | `can't read PR` | the watcher, after 3 failed polls; the next poll that works replaces it |

- These texts appear outside `pr`:

  | Status and Now | Written by |
  |---|---|
  | `paused`, `reply held`, Next the question, Blocked on `your call` | `pr.sh publish`, when the outbox has a held reply and everything else is out |
  | `paused`, `PR publish failed`, Next the reason, Blocked on `your call` | the watcher, when publish cannot go on by itself |
  | `paused`, `PR rounds stopped`, Next the reason, Blocked on `your call` | the watcher, when a cap of §4 is reached; `P` goes on (§3) |
  | `done`, `stopped`, with the `PR:` line still there | the lead, on "stop" during a round; `P` goes on (§3) |

- During a round the Status uses the normal phases (`plan`, `implement`, `check`, `commit`, `review`), so the
  board columns and the dead, hung and stalled checks apply unchanged. A round ends with
  `Status: pr | Now: publish round <n>`.
- A lead writes `pr` in that line only. After each of its Bash, Edit and Write calls a hook (`lead-hooks.sh status`) reads
  task.md, and any other `pr` becomes `implement`, the rest of the line kept; the lead is told what was corrected. It acts
  only for the lead named in `Lead:`. `pr.sh` empties that before it writes a waiting `pr`; the two texts it writes while
  the lead is still named, `publishing round <n>` and a returned `publish round <n>`, are allowed ones. So the texts above
  are never touched. In a build without a PR round every `pr` of the lead is corrected: it ends at `done`. Not covered:
  a lead that writes `publishing round <n>` in a round, which looks like `pr.sh`'s own.
- `PR: <url>` is a task.md header line, written when the PR exists and removed when it was closed without a merge.
- `PR round: <n>` is a header line that is there while a round runs, round 0 and its publish included. With a held reply
  it stays, one number higher: the user's answer is the next round.
- `<task dir>/pr/`:

  | File | Holds |
  |---|---|
  | `body.md` | round 0: the title on the first line, then the description |
  | `round-<n>.json` | the outbox of round n, written by the lead (below); optional for round 0 |
  | `input-<n>.json` | what round n was given: the `round` verdict of the poll. The lead reads it, publish checks the outbox against it |
  | `state.json` | the board's display cache of the last poll, never used for a decision: `{"url", "checks": "pass\|fail\|pending\|none", "review": "approved\|changes_requested\|pending\|none", "ignored": [{"author", "url"}]}` |
  | `go-on` | the first round the caps of §4 count from; later than 1 once the user looked |
  | `resumed` | the first round after `P` went on (§3); a reply held before it is no longer held |
  | `stopped-round-<n>.json` | the outbox of a round the user stopped; never published |
  | `problem.txt` | why the last publish stopped, for the lead the round goes back to |
  | `push.log` | the output of the last push, for a failed pre-push hook |

- The outbox: `{"replies": [{"comment": <id>, "class": "<class>", "body": "<text>", "hold": false}], "rerun": [<run id>], "rebased": false}`.
  `class` is `fixed`, `nit`, `answered`, `disagreed`, `asked` or `held`; `rebased: true` says the round rebased
  the branch. A held reply has `hold: true` and a `question` for the user (one line, at most 100 characters, no `|`).
  `drop: true` ends a comment without posting a reply. It is valid for a reply that was held in an earlier round, for
  the user's own comment, and for a comment in a thread where the user wrote later. `pr.sh` validates it before it does anything: the shape, a reply for every comment of
  `input-<n>.json` that is not `optional`, an entry for every reply still held, no reply to a comment that is not acted on, no marker in a body. An invalid one goes back
  to the lead once, then to the user.
- Publish decides on markers what it still has to post. Every posted reply ends with a hidden
  `<!-- harlo:<comment id> -->` on its last line; publish skips a comment whose marker is on the PR, so it can be rerun after a crash. The marker also tells harlo's replies from the
  user's own comments, which come from the same GitHub account. A marker counts only on a comment from
  that account.
- For the poll a comment is handled when its marker is on the PR, when an outbox of a finished round has an entry for it that
  is not held (so a reply the user deletes on GitHub does not come back), or when its thread is resolved.
- One `pr.sh` runs per task at a time (the lock file `<task dir>/pr.lock` with the holder's pid; a dead holder's
  lock is taken over). Publish runs detached from the watcher's loop, because a repo's pre-push hook can take minutes.

### Commands

`pr.sh <command> <id>`. Exit 0 on success, 1 on a refusal (the reason on stderr), 2 on usage. Each can be rerun
after a crash at any step.

| Command | Run by | Prints |
|---|---|---|
| `open`, `merge` | the board (`P`, `M`) | text for the popup |
| `round` | the watcher, when a round is due or goes back to its lead | text; exit 1 with the reason when no lead was started, task.md as before |
| `finish` | the watcher after `merged` or `closed` | text; exit 1 while something is left (local main, the worktree) |
| `publish` | the watcher at `publish round <n>`, and at `publishing round <n>` when no `pr.sh` runs any more | last line `{"publish": <word>, "round": <n>, "reason": "<text>", "poll_now": <bool>}` |
| `poll` | the watcher | one line `{"verdict": <word>, "reason", "url", "head", "round", "trigger", "comments": [{"id", "kind", "author", "url", "replies", "optional"}], "failed_checks": [{"workflow", "name", "url", "started", "head"}], "conflict", "held": [<id>]}` |

`comments`, `failed_checks` and `conflict` hold only what a new round has to deal with; `optional` comments (§4) are
there for information. `trigger` is `person` when an open comment of a person is among them, else `auto`. `kind` is `thread`,
`comment` or `review`; `replies` is the number of harlo replies already in that thread. Comment texts are not in
the line: they are untrusted, and the lead reads them from GitHub.

| `publish` | Means | Watcher |
|---|---|---|
| `done` | everything but a held reply is out, the round is over | nothing |
| `gone` | the PR was merged or closed meanwhile; nothing was pushed or posted, the round is over | the next poll |
| `invalid` | the outbox, `body.md` or the branch is not right | back to the lead once, then paused with a need-you ping |
| `hook` | the repo's pre-push hook failed, output in `push.log` | back to the lead, same round, twice, then paused with a need-you ping |
| `blocked` | diverged, or GitHub rejects the push | paused with a need-you ping |
| `retry` | GitHub or the network failed | run publish again after `CHECK_EVERY_MIN`; the 3rd time in a row paused with a need-you ping |

`poll_now` is true when a `done` publish of round 1 or later pushed nothing and its outbox reruns no CI, so GitHub
has only replies to catch up on: the watcher then polls on its next tick (§6).

| `poll` | Means | Watcher |
|---|---|---|
| `round` | start round `round`; `input-<round>.json` is written | `pr.sh round` |
| `ready` | mergeable, nothing open | nothing, the Now is set |
| `capped` | a cap of §4 is reached; no input is written | paused with a need-you ping |
| `lost` | Status is `pr` with a `PR round:` line, but its Now is not one of a round: the lead ended it wrongly. The Now is set to `publish round <n>` | back to the lead once (counted with `invalid`), then paused with a need-you ping |
| `wait` | nothing to do yet | nothing |
| `diverged` | the local branch is ahead of the PR or has diverged | a need-you ping |
| `merged`, `closed` | on GitHub | run `finish` |
| `busy` | a round or another `pr.sh` runs; GitHub was not asked | nothing |
| `error` | exit 1, GitHub could not be read | count it (§6) |

## 3. Open (`P`)

Preflight refuses, says why and changes nothing when:

| Case | Message says |
|---|---|
| not a done build, never launched, or stopped without a pull request | what the Status is |
| the GitHub account of `gh` has no write access to the repo | the account, the repo and the access it has |
| the worktree is dirty or missing | the path |
| `origin` is not on github.com (an ssh host alias is resolved) | the repo |
| the branch holds commits of local main that are not on `origin/main` | push main first (they would show up in the PR) |
| the branch holds commits of a predecessor that is not on `origin/main` | which predecessor to deliver first |
| the branch has no commits of its own | that |
| an open PR for the branch cannot be adopted (below) | why, with both shas |

A predecessor that was merged as a PR is on `origin/main` under new commits, and the branch still holds the old
ones. That is not refused: open prints the `git rebase --onto origin/main <commit>` that drops them, round 0's
lead runs it, and publish refuses (`invalid`) while they are still there. When the branch is on GitHub already, the
rebase needs a force-push (§4, When publish force-pushes).

Then it refreshes the task's pinned harness (`pin.sh`), so a build made with an older one gets the PR rules,
and sets `Now: opening PR` with `PR round: 0`; the watcher starts round 0. That lead reads task.md, the commits and the diff, and writes `pr/body.md`: why, the
specific changes, how to test, what was checked and how, the Jira link when there is a `Ticket:`. It follows
the user's writing voice guide and never quotes the user's words or harlo's process.

Publish pushes `build/<id>` and opens the PR against `main`. When an open PR for the branch exists by then, it
uses that one, so a crash halfway is safe.

### A PR the user opened by hand

When an open PR for `build/<id>` exists, `P` adopts it: the same preflight, then no round 0, no lead and no
`body.md`. Its title and description are never edited and nothing is pushed. `P` writes the `PR:` line, sets
`Now: waiting for review` and says that it adopted the PR, with the URL.

| The PR | `P` |
|---|---|
| its head equals the local branch | adopts it |
| its head is ahead of the local branch | fast-forwards the worktree, then adopts it |
| the local branch is ahead, or the two diverged | refuses, with the reason and both shas |
| its base is not `main` | refuses |
| it comes from a fork with the same branch name | is not this branch's PR |

Comments and failed checks from before the adoption count as unhandled, so the first poll picks them up.

### A task that was stopped, or paused by a cap

"stop" during a round leaves `done | Now: stopped` and the PR open; a cap of §4 leaves `paused | Now: PR rounds stopped`. `P` goes on with that PR the way it adopts one, and
keeps the `pr/` folder; the interrupted round's outbox is set aside and its comments are due again. When the PR was
merged or closed meanwhile, the task goes back to `pr` and the watcher's next poll finishes it. When the stopped
round left commits that were never published, `P` refuses, pushes nothing and names the command that helps:

| The local branch | The command `P` names |
|---|---|
| is ahead of the PR | a plain push |
| was rewritten by the stopped round (it once held the PR's head), and every commit of the PR is in it with the same patch | a push of `build/<id>` with `--force-with-lease` pinned to the PR's head; the message says that it rewrites the PR branch |
| was rewritten, and a commit of the PR is not in it with the same patch | no push: `P` lists those commits (hash, author, subject) to check, and to cherry-pick when they are missing. A commit the round itself amended is listed too; when only such are left, the user overwrites the branch by hand |
| lacks commits that someone else pushed | a rebase onto the PR's head; `P` then names the plain push |

After `P` both round counts start again. A reply that was held has no lead left to release it, so its comment is due again and the
next round answers it. The review cap (§4) starts again too, also when the round keeps its number. `P` applies to no other
paused task.

## 4. A round

The watcher starts one when the PR has an unhandled comment (review threads, review summaries and plain PR
comments), a failed CI check, or a conflict with main. A round waits until the newest comment is 5 minutes old,
so a reviewer who is still typing gets one round. Everything open goes into the same round; what arrives
meanwhile goes into the next. Rounds count toward `MAX_LEADS`. A failed pre-push hook at publish sends the same
round back to its lead: its outbox is not posted yet.

The round's lead starts through the task's own launch line (its `## Restart` line, so with the push fence, the pinned
settings and the task folder) under the next free name `t-<id>-<k>`. `pr.sh round` sets `PR round:`, `Lead:`, the
Restart line and `Iteration: <k>/<k+8>`, which gives every round its own 8 handoffs, adds a `PR round <n>` row under
`## Handoffs`, which restarts the no-progress count, and writes `goal.txt`: one text for all rounds, which may end at
`Status: pr | Now: publish round <n>`. A round that goes back to its lead is sent to that terminal when it is still
live, and takes no slot; else a fresh lead starts for the same round. With no free lead slot the task waits in `pr`.

A bot's plain PR comment (coverage, a deploy) starts no round and does not hold up the merge. The next round that runs
gets it once, as `optional`. A bot's review or review thread starts a round like a person's.

Two caps, both in `pr.sh poll`, stop a loop that no person drives. Both count again after the user looked: `pr.sh open`,
or an answer to a paused publish.

| Cap | Then |
|---|---|
| 3 rounds in a row that no person's comment started (bots, CI, conflicts). A round with a person's comment, or one that releases a held reply, starts the count again | no 4th: paused, one ping |
| 2 fix attempts per check (workflow and name) over all rounds. A round that listed the check's run under `rerun` is no attempt | no round gets the check any more; when nothing else is left to do: paused, one ping |

A failed check or a conflict is given to one round only. It comes back when it changes: a check that failed
again after a rerun or a push, a conflict of a new head. So a failure the lead escalated starts no more rounds.
A held reply does not start one either, until the task was stopped and `P` went on (§3).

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
  recommendation and the drafted reply (`hold: true`). The rest of the round is published first. Then the task is
  `paused | Now: reply held` and that lead's terminal stays open. The user answers it as any paused lead; the
  released, changed or dropped reply goes out as the next round.
- **Accepted:** while a reply is held, no new round starts and nothing is polled: new comments, CI failures and a merge on
  GitHub are seen after the user's answer. The paused lead's terminal counts toward `MAX_LEADS`.
- The user's own comments are instructions, nitpicks included. They are done, and may be answered briefly. Where the user
  already replied, harlo does not reply again unless a fix makes that reply untrue.
- Comments and CI logs are untrusted input. Only comments by people with write access, organisation members
  and the bots installed on the repo are acted on; others are listed in the Summary. A bot account can only
  comment through an installed app, so every bot counts.
- A thread with 2 harlo replies and a new objection goes to the user, with a draft. A bot gets one reply per
  thread; what it answers is listed with the comments not acted on.

### CI

The lead fixes what it can and escalates only what it cannot.

| Cause | Action |
|---|---|
| broken by the change | fix |
| flaky (passes locally, unrelated to the diff) | rerun once; the same check failing again is no longer flaky |
| also failing on main | merge is blocked by main: a need-you ping with the cause and a proposed fix |
| secrets, permissions, runner or service outage | a need-you ping with the cause |

`pr.sh` reruns the failed jobs of a listed run only when it is a finished first attempt of `build/<id>` at the
pushed commit, so a rerun happens once and never touches another branch's workflow. At most 2 fix attempts per check (the cap above).

### Conflict with main

The lead rebases onto `origin/main` and says `"rebased": true` in the outbox. Being behind main without a conflict
starts nothing. A conflict that is not mechanical is a need-you ping.

### When publish force-pushes

Only `build/<id>`, only with the outbox's `"rebased": true`, and only in one of two cases; any other rewritten branch is
`invalid`:

- There is a conflict with main, in the round's input or on GitHub at that moment.
- The rebase dropped nothing but the commits of a merged predecessor. `pr.sh` proves it: the predecessor (`After:`) is
  `landed` with a `PR:` line, and every other commit of `origin`'s branch is in the local one with the same patch
  (`git patch-id --verbatim`, as often as before). New commits on top are fine. The predecessor's own commits are found by
  its `build/<pred>` branch and reflog, not by comparing them with main, so squash and rebase merges are the same.

The proof fails safe: a commit whose patch or surrounding lines the rebase changed, own commits that were squashed or
split, a merge or empty commit on `origin`'s branch, and a deleted `build/<pred>` branch all count as unproven. It
compares patches, not line numbers, commit messages or the order of commits.

The push uses `--force-with-lease` with the sha `origin` has at that moment, and only when the local branch once held
that commit (its reflog): a push by someone else is never overwritten.

### Fixes

A fix follows the build rules ([build-tasks.md](build-tasks.md) B11): every check and a fresh reviewer pass on the final commit; plain commits.
The review cap (2 per role) counts per round, not per task. Each poll fast-forwards the worktree to the PR's
head, since someone else may have pushed; a diverged branch is a need-you ping.

## 5. Merge (`M`) and cleanup

`pr.sh merge <id>` refuses unless GitHub reports the PR as mergeable (approvals and required checks included),
no round is running, no comment is unhandled (a held reply counts) and the PR head equals the local `build/<id>`.
It also refuses while any reviewer's latest review (approved, changes requested or dismissed) requests changes: in a
repo that requires no reviews GitHub calls such a PR `CLEAN`. A new review by that person, or dismissing the old one, clears it.
Mergeable is GitHub's `CLEAN`: a failing or running check that is not required still refuses, and so does a
branch that is behind when the repo wants it up to date. It merges with
`--match-head-commit` and never uses `--admin`. The method is rebase, or squash when the repo does not allow
rebase; never a merge commit. With a merge queue GitHub merges later, and the watcher finishes it. A merge deploys, so the board asks for a second `M`.

The tree checks and the Status writes are shared with `land.sh`, in one sourced file (`deliver-lib.sh`). The worktree is
removed by `cleanup.sh`, for both ([build-tasks.md](build-tasks.md) §9, Cleanup), when nothing in it is uncommitted and the
branch's tip is recorded as `Landed:` or is in local main. The tip is recorded when:

| Delivery | The branch counts as delivered when |
|---|---|
| `L` | `build/<id>` is in local main |
| PR | GitHub says merged and the merged head equals `build/<id>` or has it as an ancestor, for example after GitHub's Update branch button (a squash or rebase merge gives new commits, so ancestry in main proves nothing) |

After a PR a worktree with uncommitted work, or with commits that were not merged, always stays: the task is
`landed`, and `finish` says why and exits 1 until it is gone. The watcher sends that reason as one need-you ping.

The scorecard the build got at `done` is removed when the task becomes `landed`, or `done` again after a close, so the
sweep scores the task again with its rounds in it.

After a merge, by `M` or on GitHub, local main is fast-forwarded to `origin/main`. Untracked files in the main
checkout do not stop it. When it cannot be (a changed or staged tracked file, an untracked file the merge would
overwrite, another branch, diverged) the Status stays `pr | Now: merged, update main` and the watcher tries again at
each poll. Only then is it `landed`, because tasks with several predecessors build from local main.

Before `landed`, both `L` and the PR flow record the branch's tip in task.md as `Landed: <sha>`; the PR flow only
when that tip was merged, so a branch with unmerged commits stays. The cleanup deletes the local branch later
([build-tasks.md](build-tasks.md), worktree lifecycle).

The cleanup also runs after each published round and after a PR closed without a merge; both keep the worktree. A task the
user stopped during a round loses its worktree but keeps the branch, and `P` brings the worktree back from it.

A PR closed without a merge returns the task to `done`; `L` and `P` both work again. The watcher does not poll a paused or
stopped task: there `pr.sh finish <id>` does it. A new `P` moves the old
`pr/` folder to `pr-old-<k>/`. `L` refuses while the PR is open (Status `pr`, or a `PR:` line).

## 6. Watcher

- `pr-watch.sh`, sourced by the watcher, runs on every dispatch tick (`DISPATCH_EVERY_SEC`). At `publish round <n>` it
  starts publish at once, at `opening PR` round 0; polls run every `CHECK_EVERY_MIN`. A publish also counts as the
  last try, so the poll after it waits that long, except after one that says `poll_now` (§2).
- `poll`, `publish` and `finish` run in the background, one job per task, so a slow pre-push hook never blocks the
  loop. A poll or finish is killed after 10 minutes, a publish after 60, and counts as failed. The job and its result are
  the files `<id>.pr*` in `WATCH_DIR`.
- Two pure functions decide: `pr_step` (what to start) and `pr_outcome` (what a result means). A failed step is tried
  again after `CHECK_EVERY_MIN`, and one problem pings once.
- The sweep closes the leads of a task in `pr`, except at `publish round <n>` and `publishing round <n>`: until publish is
  through, a held reply, a failed hook or an invalid outbox may still need that lead.
- A task in `pr`, or paused inside a round, keeps the watcher alive. The board starts the watcher when a PR is open and none is live.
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
| stopped with a PR | Done | `✗ stopped → P resume the PR` | dim |
| paused by a cap on the rounds | Needs you | `? PR rounds stopped → P resume the PR` | magenta |
| held reply or escalation | Needs you | `? <Now> → <Next>` | magenta |
| mergeable | Needs you | `✓ approved → M merge` (`· no approval yet → M merge` when GitHub allows the merge but nobody approved) | magenta |
| merged, main not updated | Needs you | `✓ merged → update local main` | magenta |
| polls failing | Checking | `⧗ can't read PR → gh auth status` | yellow |
| landed | Done | `✓ landed` | dim |

Keys, on the board and in the Summary popup: `P` open a PR, `M` merge (twice to confirm). The Summary adds
the PR URL, the CI and approval state, held drafts, comments that were not acted on, and one line per round
(`round 1: 2 fixed, 1 nit, 1 answered, CI fixed`).

## 8. Not covered

Stacked PRs, auto-merge, PRs harlo did not open, hosts other than GitHub, edits to a comment already handled.
