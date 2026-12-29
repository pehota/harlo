# Machines: one harlo across several computers

Spec. How the user sees and works on the tasks of all their machines from one board, and
how a machine is installed, updated and logged in. Decision record:
[ADR 0005](../adr/0005-machines-talk-through-the-harlo-cli.md). Terms:
[`CONTEXT.md`](../../CONTEXT.md). Builds on [board.md](board.md) and
[intake-queue.md](intake-queue.md).

```
laptop                                   big-mac
harlo board ─┬─ local tasks              ~/.harlo/delegations, intake
             └─ hc exec --on big-mac ──► harlo ls --json ──► its files and scripts
agent ─────────  harlo new --machine ──► harlo new ──► request.sh ──► its watcher, its leads
```

## 1. Rules

- A task lives only on the machine that runs its lead. Other machines read it there.
- Every machine runs its own watcher, intakes and leads. No machine depends on another being up.
- The Go code is thin. Task rules stay in the scripts of `skills/delegate/`, which the commands wrap.
- A remote command is the same command run there: `harlo X --machine m` runs `harlo X` on `m`
  through `hc exec --on m`. Arguments go as an argument list, never through a shell string.
- The remote binary is found at `~/.local/bin/harlo`, whatever `PATH` the remote process has.
- Errors are loud: a non-zero exit code and the cause on stderr, which the Board shows.

## 2. Commands

All take `--machine <name>`, except `board` and `machine`. Without it they act on this machine.
All but `board` and `attach` print JSON with `--json` and when piped.

| Command | Does | Wraps |
|---|---|---|
| `harlo board` | the interactive board, all machines | |
| `harlo ls` | everything the board needs from one machine, in one call: version, hc version, tasks, Requests (pending and failed), intakes, live leads, pings and the seen count | `task_rows`, `hc ls` |
| `harlo show <id>` | Summary data, `task.md` and, for research, `report.md` | |
| `harlo attach <id>` | opens the current lead's chat | `hc attach` |
| `harlo new "<text>" [--repo <path>]` | writes a Request | `request.sh` |
| `harlo answer <id> "<text>"` | answers a paused task | `request.sh --id --answer` |
| `harlo retry <id>` | retries a task that could not launch | `request.sh --id` |
| `harlo land <id>` | lands a done build | `land.sh` |
| `harlo pr open\|merge <id>` | delivers through a pull request | `pr.sh` |
| `harlo install [--check]` | installs or repairs harlo (§5) | |
| `harlo update` | pulls, rebuilds, installs (§6) | |
| `harlo machine add\|ls\|update\|login\|rm` | manages machines (§4) | `hc machine` |

The board's smaller actions (delete or re-queue a Request, remove a failed intake, mark pings
seen) also get commands, since the board needs them on other machines.

`pr merge` can take 10 minutes, which is also the limit of `hc exec`. A cut call is safe to
repeat: every `pr.sh` command can be rerun.

## 3. Board

### Cards

- Cards of all machines share the columns and the sort. A card of another machine names it on row 3,
  after the type; a card of this machine does not. Row 4 keeps `<machine>/<lead>`. The name is the one
  in harlo's list, not the host name.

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
- Every key works on a remote card as on a local one.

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
- Each other machine gets one `harlo ls` every 15 s, and at once after an action on it. At most one
  call per machine runs at a time. A call's cost is one pass over that machine's task folders.
- Reconnecting: hc reports `connecting`, or a read failed while hc still reports the machine as
  connected. Offline: hc reports `unreachable` or `needs_login`, or the machine has no harlo. An offline
  machine stays offline until a read works, so hc's retries do not make its colour flicker.
- Machines load independently. A slow or sleeping one never delays the others or the keys.

### Machine lines

A machine that needs attention gets one line above the footer; a healthy one gets none. Its name has the
symbol and colour of the card table above, here and in the machine popup.

| Case | Line | Cards |
|---|---|---|
| reconnecting | `↻ big-mac` | the last known ones of this board run, marked `↻`, actions off |
| unreachable | `○ small-mack: unreachable` | the last known ones of this board run, marked `○`, actions off |
| SSH login expired | `○ big-mac: needs login · a log in` | same |
| harlo not installed | `○ vps: harlo not installed · u install` | none |
| older, compatible | `big-mac: harlo runs an older version (1.2.0 d2bae16 → 1.3.0 1481a49) · u update` | shown, actions work |
| newer, compatible | `big-mac: harlo runs a newer version (1.4.0 … ← 1.3.0 …) · u update this machine` | shown, actions work |
| incompatible | `big-mac: incompatible harlo (1.3.0 → 2.0.0) · u update` | none |
| Claude logged out | `big-mac: Claude is logged out · a log in` | shown |
| GitHub logged out | `big-mac: GitHub is logged out · a log in` | shown |
| hc older than the pin | `big-mac: hc 0.1.22, harlo is tested with 0.1.23 · u update` | shown |
| hc newer than the pin | `big-mac: hc 0.1.24, harlo is tested with 0.1.23` | shown |

`u` and `a` act on the machine of the line; with several lines the user picks one. The last known
cards are held in memory only.

### New task

The form gets a machine field, this machine by default. Repo suggestions come from that machine's
tasks. A repo that is not on that machine is refused; nothing is cloned.

### Pings

A ping of a remote board task rings this board on the next read. The seen count is stored on the
task's machine, so a ping seen on one board is seen on all. With no board open nothing rings and
the ping waits.

### Landing

`L` lands on the local main of the machine that holds the task. Nothing is pushed. The result shows
the push command in a form that runs from here: `hc exec --on big-mac git -C <repo> push`.

## 4. Machines

- harlo's list holds only which hc machines it uses, in `~/.harlo/config.json` under `machines`. That
  file is shared with `skills/ticket/config.sh`, so a write is atomic and keeps every other key.
- `add <name|target>`: registers the machine in hc when hc does not know it, then adds it to the list.
- `ls`: each machine with its state, harlo and hc versions, and Claude and GitHub logins.
- `update <name>`: same as `harlo update --machine <name>`.
- `rm <name>`: removes it from harlo's list only. hc keeps it, since the user may use it for other things.
- Machines are never registered in the leads hc session (see ADR 0005). Attaching to a remote lead
  must reach that machine's leads session another way.

### Login

`harlo machine login <name>` checks three logins and opens only those that are needed, in the user's
terminal. harlo never sees or stores a password, code or token.

| Login | Checked with | Opened with |
|---|---|---|
| SSH | the state in `hc machine ls` | `hc machine login <name>` |
| Claude | `claude auth status` there | `claude auth login` there |
| GitHub | `gh auth status` there | `gh auth login` there |

SSH state is read on every refresh. Claude and GitHub are checked on `harlo machine ls`, when the
board opens and before `harlo new`: a new task on a machine with Claude logged out is refused.

## 5. Install

`install.sh` at the repo root is the bootstrap, because a new machine has no `harlo` yet: it checks
for git and Go, builds `cli/harlo` and runs `harlo install`. Everything else is in `harlo install`,
which is safe to run again and repairs a broken setup.

| Part | What install does |
|---|---|
| hc | installs the pinned version when missing; older: updates after a confirm; newer: warns, never downgrades |
| binary | links `~/.local/bin/harlo` to `cli/harlo` |
| skills | links every folder of `skills/` into `~/.claude/skills/` |
| agent roles | links every file of `agents/` into `~/.claude/agents/` |
| hooks | links every hook of `hooks/` (not its tests) into `~/.claude/hooks/` and adds its entry to `~/.claude/settings.json` |
| git hooks | sets the repo's `include.path` to `../.gitconfig` |
| git, Go, jq, gh, Claude Code, both logins | checks only, and prints the exact fix |

- The parts come from the repo's folders, so a new skill, role or hook needs no change to install.
- `settings.json`: only harlo's entries are added or changed, after a backup; all else is kept.
- A file or link of the same name that is not harlo's stops install, which names it. It is never overwritten.
- `--check` prints what is missing or different, changes nothing and exits 1 when something is.
- `--machine <name>`: when that machine has no harlo, clones the repo there and runs `install.sh`.
- System packages are never installed and logins never changed by install.
- All steps specific to Claude Code sit in one place in the code, so another agent can be added beside them.

## 6. Versions

- harlo has one semantic version, tagged `vX.Y.Z` in git, starting at `v1.0.0`. The binary reports the
  version and its commit.
- Another major version is incompatible. A harlo without `harlo ls` is incompatible too. A minor or
  patch difference is compatible and warns.
- A release script, run right before a push, computes the next version from the conventional commits
  since the last tag (`fix` patch, `feat` minor, `!` major) and tags it. Commits never carry a version
  bump, since parallel builds would conflict on it. The tag is pushed with the commits.
- A test compares the output of `harlo ls --json` with a saved sample, so a breaking change is noticed.
- The hc pin is one constant in the repo. Raising it is its own commit, after the test suite and one
  real task pass on the new hc.

### Update

`harlo update`, and `u` on the board, show the missing commits, ask for a confirm, then pull
(fast-forward only), run `install.sh` and read the version again.

- It uses plain git and Go over `hc exec` on another machine, so it also updates a harlo too old to
  update itself.
- It stops and changes nothing when that checkout has local edits, commits of its own or another branch.
- When this machine has unpushed harlo commits it says `push harlo first`: machines get harlo from GitHub.
- When this machine is the older one, `u` updates this machine and asks the user to reopen the board.
- Running tasks keep their pinned scripts (`pin.sh`). The agent roles and skills are live, so they change
  for running tasks too.

## 7. Delegating from a chat

"Delegate this on big-mac" in a Claude session becomes one `harlo new --machine big-mac`. The intake
runs there and pings the board, not the chat. It cannot see the chat, local files or unpushed commits,
so the session writes a self-contained text, and stops and says so when the task needs something that
exists only on this machine.

## 8. Build steps

Each is one build task, landed before the next starts.

1. **Foundation:** `install.sh`, `harlo install`, versions and the release script, the hc pin,
   `harlo update`, `harlo machine`.
2. **See:** `ls`, `show`, `attach`, the merged board, the machine lines, `u` and `a`.
3. **Act:** `new`, `answer`, `retry`, `land`, `pr`, the smaller board actions, and delegating from a chat.

Questions a build must settle by testing on a real machine:

| Question | Step |
|---|---|
| Where hc's releases are published, and how to install exactly the pinned version on macOS and Linux | 1 |
| Whether `claude auth status` notices an expired login or only a missing one | 1 |
| Whether the Claude and GitHub logins complete in a remote terminal | 1 |
| How to attach to a remote lead so that `ctrl+\` returns to the board | 2 |

Each step updates the documents it makes wrong: [board.md](board.md) (scope, refresh, card rows,
keys), [tool-mapping.md](tool-mapping.md) (install, limits), `README.md` (install) and `CLAUDE.md`.

## 9. Deferred

- `harlo --skill`: a skill that teaches agents to use harlo, like `hc --skill`.
- Other agents than Claude Code: install detects the agents on the machine and the user chooses. Running
  tasks on another agent is separate work: leads depend on `claude --agent lead`, `/goal`, hooks and subagents.
- Cloning a missing repo when a task starts on another machine.
- Pings that reach the user with no board open.
- Refreshing remote cards from events instead of a 15 s read.
