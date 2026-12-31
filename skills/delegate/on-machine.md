# Delegating on another machine

The intake runs there. It sees only the text you send: not this chat, not local files, not unpushed commits. You
write no task here and need no hc terminal. `harlo machine ls` lists the machines; a name that is not on it: say
so and stop.

1. **What exists only here.** If the task needs a local file, uncommitted or unpushed work (a build's repo:
   `git status --short`, `git log --oneline @{u}..`) or a service running here, send nothing: say what is missing
   and how the user can get it there (commit and push it, copy the file), and stop.
2. **The repo**, only when the task has one, as a path on that machine: take it from the tasks' `repo` in
   `harlo task ls --machine <name> --json`, else use the same path as here.
3. **The text**: the user's words verbatim, then, under `Context from the chat (not my words):`, what the task
   needs from this chat. It must read on its own.
4. **Send once**, the text in a quoted heredoc so newlines, quotes and `$` arrive unchanged:

```
IFS= read -r -d '' text <<'HARLO_TEXT'
<the text>
HARLO_TEXT
harlo task new --machine <name> --repo <path there> -- "$text"
```

5. **Report** by exit code. Never send a second time on your own, and never reach the machine with ssh or hc.
   - 0: sent. The intake there pings the board, not this chat.
   - 3: nothing was sent.
   - 4: may have been sent. The user checks `harlo task ls --machine <name>` before anyone sends again.
   - 5: no usable harlo there.
   - 1: refused; give the cause it printed.

**Answering a task** there that waits for the user: `harlo task answer <id> "<text>" --machine <name>`, the text in
a quoted heredoc as above. It answers the intake's question or a lead that asked and waits, and refuses any other
task with nothing sent, giving the reason. The exit codes are those of step 5.

**Reading a result** of a task there: `harlo task artifacts <id> --machine <name>` lists it; add `report.md` or `change` to
print one.
