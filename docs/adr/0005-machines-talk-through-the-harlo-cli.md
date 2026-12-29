---
Status: accepted
---

# Machines talk through the harlo CLI, over hc

The Board shows and acts on the tasks of several machines. Each machine runs its own
complete harlo (task folders, watcher, leads, scripts), and another machine reaches it
only by running a `harlo` command there through hc. The commands print JSON and
wrap the existing scripts; the Board, the user and agents use the same ones. Task state
stays where the lead runs, as [ADR 0001](0001-task-state-lives-with-its-lead.md) says.
Design: [machines.md](../delegation/machines.md).

This ends the earlier rule that `harlo board` is the only command because others "would
only wrap `hc`": a remote machine needs one entry point that knows harlo's folders,
scripts and rules.

## Considered Options

- **Open each machine's own board in a remote terminal.** Needs almost no code. Rejected:
  no single view of all tasks, and each board has to be checked separately.
- **The Board reads remote files and runs remote scripts directly.** Rejected: many small
  remote calls per refresh, and every machine's internal layout becomes a contract.
- **A daemon with a network API on each machine.** Rejected: hc already gives the
  connection, the login and the process; a daemon adds a port, auth and a lifecycle.
- **A private hc for harlo, locked to one version.** Rejected: harlo's terminals would sit
  apart from the user's. harlo names one tested hc version and warns on a difference.

## Consequences

- The CLI output is a contract between versions, so harlo has a semantic version: another
  major version is incompatible, a minor or patch difference only warns.
- Work that changes a repo or an install runs in its own terminal on the machine, not in a call from
  the laptop, so a dropped connection cannot stop it halfway.
- hc owns addresses, connections and SSH logins. harlo stores only which hc machines it uses.
- hc is hidden behind harlo: each harlo keeps the hc of its own machine at its pin, so equal harlo versions mean equal
  hc versions. Only when the two hc cannot talk to each other does harlo call the other harlo over plain ssh.
- Machines are never registered in the leads hc session. The watcher and the sweep list that session: another
  machine's leads would count towards this machine's lead cap, and one whose task id matches a finished task
  here would be closed.
- With the laptop off, tasks on other machines run on; their pings wait there until a Board reads them.
