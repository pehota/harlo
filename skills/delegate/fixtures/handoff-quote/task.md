# b-1209-quote Quote fixture

Status: implement | Now: x | Updated: 2026-12-09 10:00
Type: build | Iteration: 1/8 | Lead: t-b-1209-quote | Ping: t2

## Done when
It's done when the gate   denies a handoff
that skips the quote.

## Done means
| Done means | Proves | Check |
|---|---|---|
| Gate denies an unquoted handoff | the quote check | `bash test-handoff-gate.sh` |
| Gate allows a quoted handoff | no false deny | `bash test-handoff-gate.sh` |

## Plan
1. x
