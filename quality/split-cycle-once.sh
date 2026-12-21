#!/bin/bash
#
# split-cycle-once.sh — eval stub for HARLO_SPLIT (run-intake.sh, Request header `Stub: split-cycle-once`):
# the first call reports a cyclic plan and writes nothing, so the intake must repair the plan; later calls run
# the real split.sh. The first call is marked by a file in DELEGATIONS_DIR.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
mark="${DELEGATIONS_DIR:?}/.split-cycle-once"
if [ ! -e "$mark" ]; then
  : > "$mark"
  echo "error: depends_on has a cycle"
  exit 1
fi
exec bash "$HERE/../skills/delegate/split.sh" "$@"
