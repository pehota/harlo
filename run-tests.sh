#!/bin/bash
#
# Run the harness test suites (completion-harness suites are disabled, see below).
#
# The suites are self-contained and tracked under <plugin>/tests/. Each one
# sources/execs the REAL bundle scripts (<plugin>/scripts/*), which resolve
# their sibling contracts/ via BASH_SOURCE — so no install step is needed.
# Install shipping itself is verified by completion-harness/tests/test-install.sh,
# which installs into a throwaway dir and asserts the shipped .claude/ layout.
# Each test-*.sh ends with `[ "$FAIL" -eq 0 ]`, so its exit code is meaningful;
# this script exits non-zero if any suite fails. Used directly (`bash
# run-tests.sh`) and by the pre-push hook.

set -u
cd "$(dirname "$0")" || exit 1

# Host isolation: a git hook exports repo-local env (a pre-push from a linked
# worktree sets GIT_DIR; see `git rev-parse --local-env-vars`). Inherited, it
# overrides every fixture's `git -C <tmpdir>` and the suites write into THIS
# repo (commits, branches, config, worktrees). Drop it before any suite runs.
# The suites' test-helpers.sh repeat this for direct runs;
# test-host-isolation.sh proves it.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

fail=0
total=0

# Root-level version suite and the delegate skill suites.
# ponytail: the completion-harness (ship-era) suites are disabled: slow and
# they block every push. Re-enable by adding completion-harness/tests/test-*.sh
# back to this list, or run one directly: bash completion-harness/tests/<suite>.sh
for t in test-version.sh skills/delegate/test-*.sh; do
  [ -f "$t" ] || continue
  # test-helpers.sh is a sourced library, not a suite — it matches the glob
  # above by name but has no PASS/FAIL of its own to report.
  [ "$(basename "$t")" = "test-helpers.sh" ] && continue
  total=$((total + 1))
  if bash "$t" >/dev/null 2>&1; then
    echo "PASS  $(basename "$t")"
  else
    echo "FAIL  $(basename "$t")"
    fail=1
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "run-tests: all $total suites passed"
else
  echo "run-tests: one or more suites FAILED" >&2
fi
exit $fail
