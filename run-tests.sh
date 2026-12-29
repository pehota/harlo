#!/bin/bash
#
# Run the delegation test suites: skills/delegate/ and skills/ticket/ test-*.sh, hooks/, quality/ and
# the repo root's test-*.sh, the Go suite of cli/, and `shellcheck -S error` over the tracked shell scripts (errors only, no warnings).
#
# The suites run in parallel, 4 at a time, through the built-in `xargs -P 4` (no other dependency; bash 3.2
# safe). Each suite is one job and writes its output to its own log in a mktemp dir (removed on exit); when all
# jobs have finished, one PASS/FAIL line per suite is printed, sorted by name, and the log of every FAILED suite
# follows. A suite is skipped, visibly, where its tool (go, shellcheck) is not installed.
#
# Each suite sources the real script it tests, so no install step is needed.
# Each test-*.sh ends with `[ "$FAIL" -eq 0 ]`, so its exit code is meaningful;
# this script exits non-zero if any suite fails. Used directly (`bash
# run-tests.sh`) and by the pre-push hook.
#
# Internal: `run-tests.sh --job <id>` is the worker xargs starts; it reads the job's files in $RUN_TESTS_TMP.

set -u
self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(dirname "$0")" || exit 1

# Drop repo-local git env a hook may export (GIT_DIR, ...), so no suite writes into this repo.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)

# Worker: run job <id> (files <id>.kind, <id>.arg in $RUN_TESTS_TMP), write <id>.log and <id>.rc.
# Always exits 0: xargs stops early on 255 and reports 123 for any other failing job.
if [ "${1:-}" = "--job" ]; then
  id="$2"
  kind=$(cat "$RUN_TESTS_TMP/$id.kind")
  arg=$(cat "$RUN_TESTS_TMP/$id.arg")
  log="$RUN_TESTS_TMP/$id.log"
  case "$kind" in
    suite) bash "$arg" >"$log" 2>&1 ;;
    # The scripts run under /bin/bash (their shebang), bash 3.2 on macOS. The quality suites and
    # test-worktree-setup.sh (it times out and kills process groups, which differ by bash) also run under
    # /bin/bash, with /bin first on PATH so the scripts' own `bash` is the system one too; of the quality
    # suites only test-run-lead.sh also runs under the bash on PATH.
    sysbash) PATH="/bin:/usr/bin:$PATH" /bin/bash "$arg" >"$log" 2>&1 ;;
    go) (cd cli && go test -count=1 ./...) >"$log" 2>&1 ;;
    # $arg is the file holding the shell script list (one per line).
    shellcheck) xargs shellcheck -S error <"$arg" >"$log" 2>&1 ;;
  esac
  echo $? >"$RUN_TESTS_TMP/$id.rc"
  exit 0
fi

tmp=$(mktemp -d "${TMPDIR:-/tmp}/run-tests.XXXXXX") || exit 1
trap 'rm -rf "$tmp"' EXIT
export RUN_TESTS_TMP="$tmp"

n=0
# add_job <kind> <arg> <label>: queue one job; its PASS/FAIL line is "<PASS|FAIL>  <label>".
add_job() {
  n=$((n + 1))
  printf '%s\n' "$1" >"$tmp/$n.kind"
  printf '%s\n' "$2" >"$tmp/$n.arg"
  printf '%s\n' "$3" >"$tmp/$n.label"
}

# The Go suite of the harlo CLI (cli/), queued first: it is the longest job. Skipped, visibly, where Go is not installed.
if command -v go >/dev/null 2>&1; then
  add_job go - "cli (go test)"
else
  echo "SKIP  cli (go test): go is not installed"
fi

for t in test-*.sh skills/delegate/test-*.sh skills/ticket/test-*.sh hooks/test-*.sh .githooks/test-*.sh quality/test-*.sh; do
  [ -f "$t" ] || continue
  # test-helpers.sh is a sourced library, not a suite — it matches the glob
  # above by name but has no PASS/FAIL of its own to report.
  [ "$(basename "$t")" = "test-helpers.sh" ] && continue
  # test-run-role.sh and test-run-intake.sh run only under /bin/bash below: their runners start with
  # #!/bin/bash, so that is the bash they run under, and a second pass would only repeat it.
  case "$(basename "$t")" in test-run-role.sh|test-run-intake.sh) [ -x /bin/bash ] && continue ;; esac
  add_job suite "$t" "$(basename "$t")"
done

if [ -x /bin/bash ]; then
  for t in quality/test-*.sh skills/delegate/test-worktree-setup.sh; do
    [ -f "$t" ] || continue
    add_job sysbash "$t" "$(basename "$t") (/bin/bash)"
  done
fi

# Lint: shellcheck -S error over the tracked shell scripts (*.sh and extensionless ones with a sh/bash shebang,
# outside cli/). Errors fail the run, warnings do not. Skipped, visibly, where shellcheck is not installed.
if command -v shellcheck >/dev/null 2>&1; then
  : >"$tmp/shell-scripts"
  while IFS= read -r f; do
    case "$f" in
      cli/*) continue ;;
      *.sh) echo "$f" >>"$tmp/shell-scripts" ;;
      *) [ -f "$f" ] && head -n 1 "$f" | grep -qE '^#!.*(ba)?sh' && echo "$f" >>"$tmp/shell-scripts" ;;
    esac
  done < <(git ls-files)
  count=$(wc -l <"$tmp/shell-scripts" | tr -d ' ')
  add_job shellcheck "$tmp/shell-scripts" "shellcheck -S error ($count scripts)"
else
  echo "SKIP  shellcheck -S error: shellcheck is not installed"
fi

# Run the jobs 4 at a time; each worker exits 0, its result is in <id>.rc.
i=1
while [ "$i" -le "$n" ]; do echo "$i"; i=$((i + 1)); done | xargs -n 1 -P 4 bash "$self" --job

# Report in name order, after every job has finished.
fail=0
i=1
while [ "$i" -le "$n" ]; do
  printf '%s\t%s\n' "$(cat "$tmp/$i.label")" "$i"
  i=$((i + 1))
done | LC_ALL=C sort -t "$(printf '\t')" -k1,1 >"$tmp/order"

while IFS="$(printf '\t')" read -r label id; do
  if [ "$(cat "$tmp/$id.rc" 2>/dev/null)" = "0" ]; then
    echo "PASS  $label"
  else
    echo "FAIL  $label"
    fail=1
  fi
done <"$tmp/order"

while IFS="$(printf '\t')" read -r label id; do
  if [ "$(cat "$tmp/$id.rc" 2>/dev/null)" != "0" ]; then
    echo
    echo "----- FAILED: $label -----"
    cat "$tmp/$id.log" 2>/dev/null
  fi
done <"$tmp/order"

if [ "$fail" -eq 0 ]; then
  echo "run-tests: all $n suites passed"
else
  echo "run-tests: one or more suites FAILED" >&2
fi
exit $fail
