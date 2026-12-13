# Checks 2026-12-12 13:57 @ diff 3f2a9c1d77ab

| Done means | Check | Result | Exit |
|---|---|---|---|
| no loop | `bash run-tests.sh` | pass | 0 |
| docs | `grep x | wc -l` | pass | 0 |
| visual | `verifier: look` | verifier |  |
| lint | `bash lint.sh` | fail | 1 |
| unit | `bash unit.sh` | pass | 0 |
