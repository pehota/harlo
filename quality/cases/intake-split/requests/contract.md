Repo: /Users/localadmin/Work/mine/harlo

Add a "hc-session" line to the board summary popup: the Go side in cli/ (cli/summary.go) reads a new field `Leads-session:` from task.md, and the bash side (skills/delegate/handoff-gate.sh task_rows) prints it as a new column of each row. Both sides must agree on the column name and position, and both can be built at the same time by two people.
