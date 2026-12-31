# Machines: one harlo across several computers

Spec. How the user sees and works on the tasks of all their machines from one board, and
how a machine is installed, updated and logged in. Decision record:
[ADR 0005](../adr/0005-machines-talk-through-the-harlo-cli.md). Terms:
[`CONTEXT.md`](../../CONTEXT.md). Builds on [board.md](board.md) and
[intake-queue.md](intake-queue.md).

```
laptop                                   big-mac
harlo board ─┬─ local tasks              ~/.harlo/delegations, intake
             └─ hc exec --on big-mac ──► harlo task ls --json ──► its files and scripts
agent ─────────  harlo task new --machine ──► harlo task new ──► request.sh ──► its watcher, its leads
```

## 1. Rules

- A task lives only on the machine that runs its lead. Other machines read it there.
- Every machine runs its own watcher, intakes and leads. No machine depends on another being up.
- The Go code is thin. Task rules stay in the scripts of `skills/delegate/`, which the commands wrap.
- A remote command is the same command run there: `harlo X --machine m` runs `harlo X` on `m`.
  Arguments go as an argument list, never through a shell string; over plain ssh each one is quoted.
  `install` and `update` run the checkout's `install.sh` and git steps there (§5, §6), so they also work on an older harlo.
- hc is hidden behind harlo. Each harlo owns the hc of its own machine: it compares it with its own pin and updates it
  (§5). On the Board, and in every command for another machine, the user only sees harlo: no machine line, popup or
  question names hc or its version. `harlo install` on the machine itself does name it.
  In the code all use of hc and ssh to reach another machine sits in one place, which offers "run this harlo command on m".
- Errors are loud: a non-zero exit code and the cause on stderr, which the Board shows.

### How a command reaches another machine

| Kind | Commands | Way |
|---|---|---|
| reads and short writes | `task ls`, `task new`, `task show`, `task artifacts`, `task answer`, `task retry`, `request`, `intake`, `version` | `hc exec --on m` |
| long work | `task land`, `task push`, `pr`, `install`, `update` | an hc terminal there: `hc run --on m --bg --no-parent`, then `hc wait` and `hc read` |
| needs the user's keyboard | `lead attach`, logins, accepting a repo's trust | an hc terminal there that the user attaches to |
| the two hc cannot talk to each other | `version`, `update` | plain ssh in the user's terminal, to the address hc has for `m` |
| hc is not there yet | the first `machine add` | plain ssh in the user's terminal, to the target given |

- Reads and short writes use `hc exec --json`: hc exits 0 when the command was started, and success is `code` 0 in the
  output (a timeout or a signal gives `code` null). Any other exit is hc's own error.
- `hc exec` ends everything it started after 60 s, or when the caller goes away. Long work therefore never
  uses it: a land must not stop halfway because the laptop slept.
- A long-work terminal has a fixed name per action and task or machine (at most 32 characters of
  `a-z 0-9 - _`, so long ids are shortened). hc names are unique among live terminals, so a second board cannot start
  the same land while it runs. Before it starts one, the board looks the name up: a live run is waited on, a finished
  one is read and removed first. So a board that lost its link finds the run again.
- `hc wait` returning after its check-in time means still running, not failed. It exits 0 also when the program failed
  or still runs. Success is `ended` true with `exit_code` 0 in its JSON; a program ended by a signal has `exit_code`
  null and failed. The text comes from `hc read` and is only shown, never parsed. The terminal is removed after that.
  Two callers can wait on one run: the one that comes too late for the text still reports how it ended, or exits 4 when
  it did not learn even that.
- Nobody is there to type while a `task land`, `task push` or `pr` runs, so git and ssh fail in it instead of asking.

A command with `--machine` exits with the code of the command that ran there (`install` and `update`: 1 when it
failed), else with 3 (nothing was sent),
4 (it may have run) or 5 (no usable harlo there). Exit 2 is kept for a wrong command line, so a script's refusal
is 1. The machines are registered in the `default` hc session,
whatever session harlo is called from; `HARLO_MACHINES_SESSION` names another one.

### Finding harlo on a machine

`~/.local/bin/harlo`, else `~/.claude/skills/delegate`, resolved to the root of its checkout. Only when
neither exists is harlo not installed there. A checkout found without a built binary counts as an older,
incompatible harlo: `u` updates that checkout and never makes a second one.

## 2. Commands

A command is `harlo <thing> <action> <id>`; `board`, `version`, `install` and `update` stay at the top level.

All take `--machine <name>`, except `board` and `machine`. Without it they act on this machine.
All but `board`, `lead attach` and `task trust` print JSON with `--json` and when piped. A `harlo install` that another machine runs for its user
prints text also when piped. The content of an artifact (`harlo task artifacts <id> <path>`) prints as it is, also when
piped; only `--json` wraps it. Its list follows the rule.

| Command | Does | Wraps |
|---|---|---|
| `harlo task ls` | everything the board needs from one machine, in one call: the same version fields, whether that machine needs an update, whether the watcher is live, tasks, Requests (pending and failed), intakes, live leads, pings and the seen count | `task_rows`, `hc ls` |
| `harlo task new "<text>" [--repo <path>]` | writes a Request | `request.sh` |
| `harlo task show <id>` | Summary data, `task.md`, for research the report, and the output of a failed intake | |
| `harlo task artifacts <id> [<path>]` | lists a task's results; prints one file of its folder, or with `change` a build's diff | `git diff` |
| `harlo task answer <id> "<text>"` | answers a task that waits for the user: the intake's question, or a lead that asked (Answering, below) | `request.sh --id --answer`, `hc send` |
| `harlo task retry <id>` | retries a task that could not launch | `request.sh --id` |
| `harlo task trust <id>` | accepts the repo's trust for a paused task, in a terminal | `launch-checks.sh accept` |
| `harlo task land <id>` | lands a done build | `land.sh` |
| `harlo task push <id>` | pushes the local main of a landed task's repo, never forced (§3, Landing) | `git push` |
| `harlo task drop <id>` | drops a task: stops its lead, removes what it created and its checkout, keeps the branch and the results; refuses a landed task and one with a pull request | `drop.sh` |
| `harlo lead attach <id>` | opens the current lead's chat | `hc attach` |
| `harlo pr open\|merge <id>` | delivers through a pull request | `pr.sh` |
| `harlo machine add\|ls\|login\|rm` | manages machines (§4) | `hc machine` |
| `harlo pings seen <count>` | marks the first `<count>` lines of the inbox as seen | |
| `harlo watcher start` | starts the watcher when it is not live | `request.sh` |
| `harlo board` | the interactive board, all machines | |
| `harlo version` | version, commit and compatibility number | |
| `harlo install [--check]` | installs or repairs harlo (§5) | |
| `harlo update` | pulls, rebuilds, installs (§6) | |

The board's smaller actions also have commands, since the board needs them on other machines:

| Command | Does |
|---|---|
| `harlo request rm [--failed] <name>` | deletes a pending Request, with `--failed` one that could not start |
| `harlo request requeue <name>` | queues a failed Request again |
| `harlo intake rm <id>` | removes the finished intake terminals of that id; a live one is refused |

- A text goes last; `--` before it lets it start with a `-`.
- `--repo` with `--machine` is a path there: a full one, or one from `~/`.
- A lead and its roles are denied `task land`, `task push`, `task trust`, `task drop`, `task answer` and `pr`, here and with `--machine`
  ([build-tasks.md](build-tasks.md) §9, Delivery fence).

### Answering

`harlo task answer <id> "<text>"` answers whoever asked:

- **The intake** (`Now: intake question`): the text becomes a Request, as the board's answer popup writes it.
- **A lead** that asked and waits: the text is typed into its chat unchanged, quotes and several lines included,
  never as a shell command: a text that starts with `!` or `/`, which the chat would run, that is only `quit`,
  `exit` or a like word, which would end it, or that holds a control character is refused. A lead waits when the Status is `paused`, the board shows the task as the user's turn,
  and the lead named in `Lead:` is live and idle.

Anything else is refused and nothing is sent, so an answer never interrupts a working lead: a lead that is working
or sits at a permission or trust dialog, a task that waits for another task, one without a live lead, a finished one.
The reason names `harlo lead attach <id>`. Exit 4 means the text may have been sent, which is not a refusal.

### Artifacts

A task's results are what lies in `<task folder>/artifacts/`; the research report is `artifacts/report.md`. A task
made before that folder has `report.md` at the top level: every reader takes `artifacts/report.md`, else that one,
and no file is moved.

`harlo task artifacts <id>` lists the results: first `change` (build), then `report.md`, then every other file in
`artifacts/`, those of a subfolder with their path. There are no folder rows. A name means the file in
`artifacts/`, else the one in the task folder, so a cited source such as `raw/x.txt` opens too.

Never listed or printed: a path that leaves the task folder (`..`, absolute, a symlink that points out), `worktree`,
`harness` and `harness.old` (harlo's own copies of its scripts), any other git checkout in the task folder, and
secrets files (those `hooks/env-guard.sh` protects). It only reads.

`change` is the diff of the build: from the branch before landing, from the `Landed:` commit after. It leaves out
secrets files and says how many, and it says when there is no change or it can no longer be found. A file really
named `change` is reached as `./change`.

Piped, content is byte for byte, of any type and size. On a terminal, with `--json`, from another machine and on the
board, a binary file or one over 1 MiB is not printed: harlo says what it is and where it lies (a large `change`:
the `git` command that shows it). Text on a terminal and on the board has its escape sequences removed.

Times in `harlo task ls --json` carry their UTC offset, so machines in different time zones agree on ages.

## 3. Board

### Cards

- Cards of all machines share the columns and the sort. A card of another machine names it on row 3,
  after the type; a card of this machine does not. Row 4 is the same for
  every machine: the plan's progress while the task is under way, else `<machine>/<lead>`
  ([board.md](board.md), Card rows). The name is hc's name for the machine, not the host name.

  | Machine | Row 3 | Symbol and name colour | Rest of the card |
  |---|---|---|---|
  | this machine | `build` | | as today |
  | connected | `build · big-mac` | cyan | as today |
  | reconnecting | `build · ↻ big-mac` | yellow | as today, actions off |
  | offline | `build · ○ big-mac` | red | dim, actions off |

  The symbol (`↻` reconnecting, `○` offline) stands before the name, so a narrow column cuts the name
  and not the symbol. No other card sign uses them.

- A card is identified by its task address `<machine>/<id>`: two machines can hold the same id.
- `After:` and `Blocked by:` name tasks of the same machine.
- Every key works on a remote card as on a local one. One land, pull request, merge or drop runs at a time per machine.
- A fix the user must run (`Next: run: …`, a script's "finish with …") is shown in the form that runs on the
  card's machine.
- Enter on a remote card opens a terminal on that machine that runs `harlo lead attach <id>` (`hc attach` in its leads
  session), and attaches to it. When the user returns to the board, the board kills and removes that terminal; the
  lead behind it keeps running. When the line was lost meanwhile, the board removes it once the machine can be read again.

### Machine popup

`m` opens a popup to choose whose cards show: all machines or one.

```
┌ Machines ───────────────────────────────────────┐
│ ▸ all                    9 tasks · 3 need you   │
│   laptop                 4 tasks · 1 needs you  │
│   big-mac                5 tasks · 2 need you   │
│ ○ small-mack             unreachable            │
│ j/k choose · Enter show · esc close             │
└─────────────────────────────────────────────────┘
```

- The board always starts on all, so a task that needs the user is not missed. The choice is not stored.
- While one machine is chosen, its name shows at the top of the board.
- Machine lines and pings of hidden machines still show. Jumping to a ping's task on a hidden machine
  switches back to all.
- `n` starts with the chosen machine in its machine field.

### Refresh

- Local tasks refresh as in [board.md](board.md) (folder watch and `hc events`).
- Each other machine gets one `harlo task ls` every 15 s, and at once after an action on it. At most one
  call per machine runs at a time. A call's cost is one pass over that machine's task folders.
- Reconnecting: hc reports `connecting`, or it reports `connected` and a read failed with hc's error kind
  `unavailable`. Offline: hc reports `unreachable`, `needs_login` or `needs_update`, or the machine has no harlo. An
  offline machine stays offline until harlo there answers, so hc's retries do not make its colour flicker.
- Any other failed read (a missing tool, bad JSON, a timeout of the command, a hung hc on this machine) is not a
  connection problem: the machine gets a line with the cause.
- When a machine has a `pr` or queued task and no live watcher, the board starts the watcher there. On this
  machine only a `pr` task makes it do so ([board.md](board.md)).
- Machines load independently. A slow or sleeping one never delays the others or the keys.

### Machine lines

A machine that needs attention gets one line above the footer; a healthy one gets none. Its name has the
symbol and colour of the card table above, here and in the machine popup. Older and newer compare released
versions only (§6); without one on either side there is no such line.

| Case | Line | Cards |
|---|---|---|
| reconnecting | `↻ big-mac` | the last known ones of this board run, marked `↻`, actions off |
| unreachable, also when ssh waits for a browser check | `○ small-mack: unreachable · a log in` | the last known ones of this board run, marked `○`, actions off |
| SSH login expired | `○ big-mac: needs login · a log in` | same |
| harlo not installed | `○ vps: harlo not installed · u install` | none |
| `harlo task ls` failed | `big-mac: harlo task ls failed: <cause>` | the last known ones, actions off |
| older, compatible | `big-mac: harlo runs an older version (1.2.0 d2bae16 → 1.3.0 1481a49) · u update` | shown, actions work |
| newer, compatible | `big-mac: harlo runs a newer version (1.4.0 … ← 1.3.0 …) · u update this machine` | shown, actions work |
| incompatible | `big-mac: incompatible harlo (1.3.0 → 2.0.0) · u update` | none |
| Claude logged out | `big-mac: Claude is logged out · a log in` | shown |
| the setup there is behind its harlo (its hc is older than its pin) | `big-mac: harlo needs an update · u update` | shown |
| the two hc cannot talk to each other (hc reports `needs_update`) | `○ big-mac: incompatible harlo · u update` | the last known ones, actions off |

`u` and `a` act on the machine of the line; with several lines the user picks one. The last known
cards are held in memory only.

### New task

The form gets a machine field, this machine by default. Repo suggestions come from that machine's
tasks. A repo that is not on that machine is refused; nothing is cloned. With no other machine on the list the form
has no such field.

When hc's error is `unavailable` or the command timed out while a Request is sent, it may have arrived. Only when hc
says that the machine is unreachable, still connecting or needs a login was nothing sent; any text harlo does not know
counts as may have been sent. The form keeps the text, says
`may have been sent`, and blocks sending again until that machine was read successfully and the user can see
whether the Request is there: the form then lists what is new there since the send. Closing the form keeps the text
and the block. An answer to an intake question and a retry are Requests too and follow the same rule. `harlo task new --machine` reports this case with its own exit code and
`may have been sent, check harlo task ls --machine <m>`, so an agent does not simply retry.

### Pings

A ping of a remote board task rings this board on the next read. The seen count is stored on the
task's machine, so a ping seen on one board is seen on all. Marking seen sends the count shown and never
lowers the stored one, unless the inbox was truncated. With no board open nothing rings and
the ping waits.

### Landing

`L` lands on the local main of the machine that holds the task. Nothing is pushed. The result shows
the push command in a form that runs from here: `harlo task push <id> --machine big-mac`. On this machine it shows the
`git push` of `land.sh`.

`harlo task push <id>` runs a plain `git push` in the task's repo on the machine that holds it. It refuses when the task is
not landed or when main is not checked out there. It has no time limit, since the repo's hooks run in it, and exits 4
when git was stopped halfway. Only the user runs it: no board, lead, script or skill does.

## 4. Machines

- harlo's list holds only which hc machines it uses: their hc ids, in `~/.harlo/machines.json`. The name shown
  is hc's current one, so a rename in hc needs nothing here.
- `add <name|target>`: registers the machine in hc when hc does not know it, then adds it to the list.
- `add` on a computer that was reinstalled: its old entry stays unreachable although it answers over ssh. `add`
  tries to connect once more, since a computer that is only back answers too, then asks one question, then replaces the entry and keeps its place in the list. A reachable machine, and one that does not
  answer over ssh, keeps its entry.
- `ls`: each machine with its state, harlo version, whether it needs an update (§6), and Claude and GitHub logins.
- `rm <name>`: removes it from harlo's list only. hc keeps it, since the user may use it for other things.
- A machine on the list that hc no longer knows shows as `unknown` under its id, with `harlo machine rm <id>` as fix.
- `add` on a new machine asks one question on the terminal, only when the quiet try needs a login, cannot reach
  it, or finds nothing there to connect to. After the yes it first looks over plain ssh, where the user can log in.
  With harlo there and its hc missing, the harlo there installs its own hc (§5, hc on another machine). With neither
  there, the hc from here is put there. A look or an install that fails stops `add`, and nothing is copied.
  No text names hc.
- Machines are never registered in the leads hc session (see ADR 0005); §3 Cards says how a
  remote lead's chat opens instead.

### Login

`harlo machine login <name>` checks three logins and opens only those that are needed, in the user's
terminal. harlo never sees or stores a password, code or token.

| Login | Checked with | Opened with |
|---|---|---|
| SSH | the state in `hc machine ls`: `needs_login` or `unreachable` | `hc machine login <name>` |
| Claude | `claude auth status` there | `claude auth login` there |
| GitHub | `gh auth status` there | `gh auth login` there |

A login runs in a terminal there that is removed afterwards, so nothing it showed is kept. The first SSH login
of a machine shows ssh's own text.

hc reports an SSH login that waits for a browser check (Tailscale) as `unreachable`, so the login is opened for that
state too: there ssh shows the link, or the reason why the machine cannot be reached.

SSH state is read on every refresh. Claude is checked on `harlo machine ls`, when the board opens and before
`harlo task new`: a new task on a machine with Claude logged out is refused. GitHub is checked on
`harlo machine ls` and before `harlo pr`. The command that needs the login checks it on the machine it runs on;
a check that gives no answer does not block.
`claude auth status` only says that a credential is configured; it does not ask the server. Claude counts as logged out
when it reports `loggedIn: false` or a `loginExpiresAt` in the past. That time is the latest one: the login can end
earlier, and it is null when unknown. A login that the server rejects shows only when a lead fails to authenticate.

## 5. Install

`install.sh` at the repo root is the bootstrap, because a new machine has no `harlo` yet: it checks
for git and Go, builds `cli/harlo` and runs `harlo install`. Everything else is in `harlo install`,
which is safe to run again and repairs a broken setup.

| Part | What install does |
|---|---|
| hc | this machine: installs the pinned version when missing; older: updates after a confirm; newer: warns, never downgrades. Another machine: the harlo there does the same for its own hc, see hc on another machine |
| binary | links `~/.local/bin/harlo` to `cli/harlo` |
| skills | links every folder of `skills/` into `~/.claude/skills/` |
| agent roles | links every file of `agents/` into `~/.claude/agents/` |
| hooks | links every hook of `hooks/` (not its tests) into `~/.claude/hooks/` and adds its entry to `~/.claude/settings.json`; the event and matcher come from one fixed header comment line in the hook file |
| git hooks | sets the repo's `include.path` to `../.gitconfig` |
| git, Go, jq, gh, Claude Code, both logins | checks only, and prints the exact fix |

- The parts come from the repo's folders, so a new skill, role or hook needs no change to install.
- A hook file without that header line stops install.
- `settings.json`: only harlo's entries are added or changed, after a backup; all else is kept. An entry is
  recognised by its command, never by its matcher group, which can also hold the user's own hooks.
- A link is harlo's when it points into any harlo checkout. When that checkout is gone, only a link that
  pointed into a folder named `harlo` still counts.
- A file or link of the same name that is not harlo's stops install, which names it. It is never overwritten.
- `--check` prints what is missing or different, changes nothing and exits 1 when something is.
- `--machine <name>`: runs `install.sh` in the checkout found there (§1). When there is none, it first clones
  `https://github.com/pehota/harlo.git` to `~/.local/share/harlo`; the public address needs no key.
- Questions are asked on the machine the user sits at, before anything runs on the other one. `--yes` answers
  them; without a terminal and without it nothing changes.
- When the folder to clone into exists, the install fails and names it. A checkout there that does not know
  `--yes` yet is installed without it, so it changes nothing that needs a confirm.
- The run is waited on in a terminal named `harlo-install` (`harlo-update` for an update). Interrupting harlo
  leaves it going; the same command then waits for it, or shows the earlier run and removes it. Lines that name
  hc, printed by an older harlo there, are left out of its text.
- `--check --machine <name>` shows the report of the harlo there under the machine's name; what is behind
  there reads as `harlo setup`, fixed with `harlo update --machine <name>`.
- System packages are never installed and logins never changed by install.
- All steps specific to Claude Code sit in one place in the code, so another agent can be added beside them.

### Installing the pinned hc

hc's releases are published at `https://releases.herdr.dev`. One installer serves macOS and Linux
(x86_64 and aarch64), and `HC_VERSION` selects the exact version:

```
curl -fsSL https://releases.herdr.dev/core/install.sh | HC_VERSION=<pin> sh
```

It reads `core/<version>/manifest.json` (without `HC_VERSION`: `core/latest.json`), installs into
`~/.local/bin` (`HC_INSTALL_DIR`), checks the sha256 and on macOS the code signature, and needs `curl`,
`tar` and `sha256sum` or `shasum`. Over an existing hc in that folder it goes through `hc update --from`,
which restarts hc, so install asks first, and only on a terminal: a piped run just reports it, unless `--yes` was given.
An older hc is updated in the folder it is in. When the version there is not the pin afterwards, install
fails and names it. The pin is `hcPin` in `cli/install.go`.

### hc on another machine

hc is already there, since harlo reaches the machine through it. The harlo on that machine keeps it at its own pin, so
two machines with the same harlo version have the same hc.
No machine puts its hc on another, with one exception: the first `harlo machine add` of a computer that has neither
harlo nor hc. Where harlo is installed, the harlo there installs its own hc.

- `harlo update` there updates harlo first, then its hc, as the last step, because that restarts hc. The terminals keep
  running and the connection comes back.
- It updates hc only when no lead is live on that machine; otherwise it updates harlo, says that the rest waits for
  the leads, and the machine line stays. It restarts hc in every hc session harlo uses there, also the leads session.
- The confirm is asked where the user sits, before the call, and the call says that it was given.
- When the two hc cannot talk to each other, harlo makes the same call over plain ssh. `harlo version` over ssh first
  tells which machine is the older one, and `u` updates that one.

## 6. Versions

- harlo has one semantic version, tagged `vX.Y.Z` in git (annotated), starting at `v1.0.0`. The binary reports
  `git describe --match 'v*'`, so commits after a release show: `1.2.0-4-g1481a49`. Before the first
  release it is `0.0.0-<commits>-g<sha>`. The rule is in `cli/update.sh`, for `install.sh` and `harlo update`.
- The major number is also a constant in the code: the compatibility number. It is raised in the same commit
  that breaks the output of `harlo task ls --json` or renames or removes a command. `version`, `install` and
  `update` keep their names, since the version check and the way out of an incompatible pair use them.
  `harlo task ls` and `harlo version` send it as its own field, and compatibility compares only that field. Another
  number is incompatible, and so is a harlo without `harlo task ls`.
- With the same number, only the released versions `X.Y.Z` are compared, in `harlo machine ls` and on the board:
  another release is compatible and warns as older or newer. Commits after a release count as that release, so
  `1.2.0-4-g…` is the same as `1.2.0`. A side without a release (`dev` from a plain `go build`, or `0.0.0-…`) is not
  compared: `harlo machine ls` says `not compared`, in JSON `"update": "unknown"`, and the board shows no line.
- Whatever the versions, a machine whose setup is behind its own harlo needs an update.
- `harlo update` compares commits, not releases, so it also brings commits made after the release (Update, below).
- A release script, run right before a push, tags the next version from the conventional commits since the last
  tag: `fix` patch, `feat` and `!` (or a `BREAKING CHANGE:` footer) minor; a raised constant gives `X.0.0`. `!` alone never raises the major,
  since most breaking commits do not touch what machines say to each other. The tag is pushed with the commits.
- The script adds the version's entry (date, breaking changes, features, fixes) on top of `CHANGELOG.md`, commits that
  file alone as `chore(release): vX.Y.Z` and tags that commit. The lines are the subjects of those commits; other
  types (docs, refactor, chore) are left out. It refuses a `CHANGELOG.md` with uncommitted edits, and a failed release
  leaves the file, the commits and the tags as they were.
- No other commit carries a version bump or a changelog line, since parallel builds would conflict on it.
- A test compares the output of `harlo task ls --json` with a saved sample, so a breaking change is noticed.
- The hc pin is one constant in the repo. Raising it is its own commit, after the test suite and one
  real task pass on the new hc.

### Update

`harlo update`, and `u` on the board, show the missing commits, ask for a confirm, then pull
(fast-forward only), run `install.sh`, bring hc to the pin (§5, hc on another machine) and read the version again.

- It uses plain git and Go in an hc terminal on another machine, so it also updates a harlo too old to
  update itself.
- With no commit missing it still rebuilds when the binary's version is not the one a build would get now, for
  example after a `v*` tag was added to a commit that was already built. The tag is fetched from GitHub.
- It stops and changes nothing when that checkout has local edits, commits of its own or another branch.
- `--yes` answers the confirm; without a terminal and without it nothing changes.
- For another machine a missing commit whose subject names hc shows as its id and `a change to harlo's own setup`.
- When this machine has unpushed harlo commits it says `push harlo first`: machines get harlo from GitHub.
- `install.sh` alone is the rebuild after local commits: a land updates the scripts at once, but not the binary.
- When this machine is the older one, `u` updates this machine and asks the user to reopen the board.
- Running tasks keep their pinned scripts (`pin.sh`). The agent roles and skills are live, so they change
  for running tasks too.

## 7. Delegating from a chat

"Delegate this on big-mac" in a Claude session becomes one `harlo task new --machine big-mac`. The intake
runs there and pings the board, not the chat. It cannot see the chat, local files or unpushed commits,
so the session writes a self-contained text, and stops and says so when the task needs something that
exists only on this machine. The steps are in `skills/delegate/on-machine.md`, which the `/delegate` skill reads when
the user names another machine. The session sends once: after `may have been sent` the user looks first.

## 8. Build steps

Each is one build task, landed before the next starts.

1. **Install:** `install.sh`, `harlo install`, `harlo version`, the first tag and the release script, the hc pin.
2. **Machines:** `harlo machine`, logins, `harlo update`, install and update on another machine.
3. **See:** `task ls`, `task show`, `lead attach`, mark pings seen, start the watcher, the merged board, the machine lines and
   popup, `u` and `a`. Action keys on a remote card say that they do not work there yet.
4. **Act:** `task new`, `task answer`, `task retry`, `task trust`, `task land`, `pr`, the smaller board actions, delegating from a chat.

Questions a build must settle by testing on a real machine:

| Question | Step |
|---|---|
| Where hc's releases are published, and how to install exactly the pinned version on macOS and Linux (`hc update --version` means "at least"). Answered: §5, Installing the pinned hc | 1 |
| Whether a harlo can update the hc whose terminal it runs in, on macOS and Linux, and terminals and connection come back. Answered: yes, on both, also for the leads session | 2 |
| Whether `claude auth status` notices an expired login, by its state or its expiry time. Answered: §4, Login: not reliably | 2 |
| Whether the Claude and GitHub logins complete in a remote terminal | 2 |
| Whether `ctrl+\` in a remote lead's chat returns to the board and leaves no terminal behind. Answered with plain shells: yes, once the board removes the terminal; to repeat with a real lead | 3 |

Each step updates the documents it makes wrong: [board.md](board.md) (scope, refresh, card rows,
keys), [tool-mapping.md](tool-mapping.md) (install, limits), `README.md` (install) and `CLAUDE.md`.

## 9. Deferred

- `harlo --skill`: a skill that teaches agents to use harlo, like `hc --skill`.
- Other agents than Claude Code: install detects the agents on the machine and the user chooses. Running
  tasks on another agent is separate work: leads depend on `claude --agent lead`, `/goal`, hooks and subagents.
- Cloning a missing repo when a task starts on another machine.
- Pings that reach the user with no board open.
- Refreshing remote cards from events instead of a 15 s read.
