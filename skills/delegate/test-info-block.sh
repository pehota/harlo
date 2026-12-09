#!/bin/bash
#
# test-info-block.sh — tests for info-block.sh, on task.md fixtures built in a
# temp dir and temp git repos.

set -u
cd "$(dirname "$0")" || exit 1
BLOCK="$PWD/info-block.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
has() { if printf '%s\n' "$1" | grep -Fxq -- "$2"; then ok "$3"; else bad "$3: missing line '$2' in:"$'\n'"$1"; fi; }
lacks() { if printf '%s\n' "$1" | grep -Fq -- "$2"; then bad "$3: unexpected '$2'"; else ok "$3"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Repo with ignored .env files (root + nested) and a tracked .env.example.
REPO="$TMP/repo"
git init -q "$REPO"
mkdir -p "$REPO/app/web"
printf '.env\n.env.*\n!.env.example\n' > "$REPO/.gitignore"
touch "$REPO/.env" "$REPO/app/web/.env.local" "$REPO/.env.example" "$REPO/app/web/notenv"
git -C "$REPO" add .gitignore .env.example
git -C "$REPO" -c user.email=t@t -c user.name=t commit -qm init
CLEAN="$TMP/clean"
git init -q "$CLEAN"

# task fixture: <name> <type> <repo> <check cell>
make_task() {
  local d="$TMP/$1"
  mkdir -p "$d"
  {
    echo "# b-0101-demo Demo task"
    echo
    echo "Status: plan | Now: x | Next: y | Blocked on: - | Updated: 2026-01-01 00:00"
    echo "Type: $2 | Iteration: 0/8 | Lead: t-b-0101-demo | Ping: t5q | Ping-session: default | Created: 2026-01-01 00:00"
    echo "Repo: $3 | Worktree: $TMP/wt"
    echo
    echo "## Done when"
    echo "It's done when you can ship it."
    echo
    echo "## Done means"
    if [ "$2" = "research" ]; then
      echo "| Done means | Proves |"
      echo "|---|---|"
      echo "| report names the cause | the cause is known |"
    else
      echo "| Done means | Proves | Check |"
      echo "|---|---|---|"
      echo "| output has a \| pipe | it renders | $4 |"
    fi
    echo
    echo "## Stop point"
    echo "done"
  } > "$d/task.md"
  echo "$d"
}

# A ## Gate section in task.md stays out of the block.
g="$(make_task g1 build "$CLEAN" 'bash test.sh')"
printf '\n## Gate\nsource: CLAUDE.md ## Verify\n- frontend: pnpm test\n' >> "$g/task.md"
out="$(bash "$BLOCK" "$g")"
lacks "$out" "pnpm test" "build: the ## Gate lines are not in the block"
lacks "$out" "source:" "build: the ## Gate source line is not in the block"

STOP_TAIL='"stop". I'"'"'ll ping you when it'"'"'s done or needs you.'

out="$(bash "$BLOCK" "$(make_task r research - -)")"
has "$out" "Delegated b-0101-demo: Demo task" "research: title line"
has "$out" "Done when: It's done when you can ship it." "research: done when"
has "$out" "| report names the cause | the cause is known |" "research: 2-column row verbatim"
has "$out" "Wrong? Stop it: HC_SESSION=leads hc send t-b-0101-demo $STOP_TAIL" "research: stop line"
lacks "$out" "cp -n" "research: no cp lines"

out="$(HARLO_LEADS_SESSION=scratch bash "$BLOCK" "$(make_task r2 research - -)")"
has "$out" "Wrong? Stop it: HC_SESSION=scratch hc send t-b-0101-demo $STOP_TAIL" "stop line honours HARLO_LEADS_SESSION"

out="$(bash "$BLOCK" "$(make_task b1 build "$REPO" 'verifier: open the page')")"
has "$out" '| output has a \| pipe | it renders | verifier: open the page |' "build: Check column verbatim incl. escaped pipe"
has "$out" "Before the verifier runs, copy:" "build: cp lead-in"
has "$out" "cp -n $REPO/.env $TMP/wt/.env" "build: root .env"
has "$out" "cp -n $REPO/app/web/.env.local $TMP/wt/app/web/.env.local" "build: nested .env.*"
lacks "$out" ".env.example" "build: tracked .env.example excluded"
lacks "$out" "notenv" "build: non-env file excluded"

out="$(bash "$BLOCK" "$(make_task b2 build "$REPO" 'bash test.sh')")"
lacks "$out" "cp -n" "build: no verifier row -> no cp lines"

out="$(bash "$BLOCK" "$(make_task b3 build "$CLEAN" 'verifier: open the page')")"
lacks "$out" "cp -n" "build: no .env files -> no cp lines"
lacks "$out" "Before the verifier" "build: no .env files -> no lead-in"

# queued chained task: Status queued, After: <pred> on the Repo line
q="$(make_task q research - -)"
sed -i.bak 's/^Status: plan /Status: queued /; s/^Repo: - | Worktree: \(.*\)$/Repo: - | Worktree: \1 | After: b-0100-first/' "$q/task.md"
out="$(bash "$BLOCK" "$q")"
has "$out" "Starts after b-0100-first is done. Stopping b-0100-first cancels it." "queued: stop line names the predecessor"
lacks "$out" "Wrong? Stop it" "queued: no hc stop command"

[ "$FAIL" -eq 0 ]
