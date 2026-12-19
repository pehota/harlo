#!/bin/bash
#
# Run the delegation test suites: skills/delegate/ and skills/ticket/ test-*.sh, hooks/ and quality/,
# the Go suite of cli/, and `shellcheck -S error` over the tracked shell scripts (errors only, no warnings).
#
# Each suite sources the real script it tests, so no install step is needed.
# Each test-*.sh ends with `[ "$FAIL" -eq 0 ]`, so its exit code is meaningful;
# this script exits non-zero if any suite fails. Used directly (`bash
# run-tests.sh`) and by the pre-push hook.

set -u
cd "$(dirname "$0")" || exit 1

# Drop repo-local git env a hook may export (GIT_DIR, ...), so no suite writes into this repo.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

fail=0
total=0

for t in skills/delegate/test-*.sh skills/ticket/test-*.sh hooks/test-*.sh .githooks/test-*.sh quality/test-*.sh; do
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

# The scripts run under /bin/bash (their shebang), bash 3.2 on macOS; the loop above uses the bash on PATH.
# The quality suites and test-worktree-setup.sh (it times out and kills process groups, which differ by bash)
# also run under /bin/bash, with /bin first on PATH so the scripts' own `bash` is the system one too.
if [ -x /bin/bash ]; then
  for t in quality/test-*.sh skills/delegate/test-worktree-setup.sh; do
    [ -f "$t" ] || continue
    total=$((total + 1))
    if PATH="/bin:/usr/bin:$PATH" /bin/bash "$t" >/dev/null 2>&1; then
      echo "PASS  $(basename "$t") (/bin/bash)"
    else
      echo "FAIL  $(basename "$t") (/bin/bash)"
      fail=1
    fi
  done
fi

# The Go suite of the harlo CLI (cli/). Skipped, visibly, where Go is not installed.
if command -v go >/dev/null 2>&1; then
  total=$((total + 1))
  if (cd cli && go test -count=1 ./... >/dev/null 2>&1); then
    echo "PASS  cli (go test)"
  else
    echo "FAIL  cli (go test)"
    fail=1
  fi
else
  echo "SKIP  cli (go test): go is not installed"
fi

# Lint: run shellcheck -S error over the tracked shell scripts (*.sh and extensionless ones with a sh/bash shebang,
# outside cli/). Errors fail the run, warnings do not. Skipped, visibly, where shellcheck is not installed.
if command -v shellcheck >/dev/null 2>&1; then
  total=$((total + 1))
  shell_scripts=()
  while IFS= read -r f; do
    case "$f" in
      cli/*) continue ;;
      *.sh) shell_scripts+=("$f") ;;
      *) [ -f "$f" ] && head -n 1 "$f" | grep -qE '^#!.*(ba)?sh' && shell_scripts+=("$f") ;;
    esac
  done < <(git ls-files)
  if shellcheck -S error "${shell_scripts[@]}" >/dev/null 2>&1; then
    echo "PASS  shellcheck -S error (${#shell_scripts[@]} scripts)"
  else
    echo "FAIL  shellcheck -S error"
    fail=1
  fi
else
  echo "SKIP  shellcheck -S error: shellcheck is not installed"
fi

if [ "$fail" -eq 0 ]; then
  echo "run-tests: all $total suites passed"
else
  echo "run-tests: one or more suites FAILED" >&2
fi
exit $fail
