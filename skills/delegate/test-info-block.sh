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

# The full-check line: a build whose repo CLAUDE.md (task.md Worktree, else Repo) declares none says so.
NONE_LINE="full check: the repo declares none (no ## Verify in CLAUDE.md); at the end the lead picks each touched project's own composite check, or the repo's focused run (task.md ## Full check, one-line reason each)"
out="$(bash "$BLOCK" "$(make_task v1 build "$CLEAN" 'bash test.sh')")"
has "$out" "$NONE_LINE" "build: no CLAUDE.md -> says no full check"
out="$(bash "$BLOCK" "$(make_task v2 research - -)")"
lacks "$out" "full check:" "research: no full check line"

mkdir -p "$TMP/wt"
printf '# Demo\n\n## Verify\n- tests: bash run-tests.sh\n' > "$TMP/wt/CLAUDE.md"
out="$(bash "$BLOCK" "$(make_task v3 build "$CLEAN" 'bash test.sh')")"
lacks "$out" "full check:" "build: Worktree CLAUDE.md declares one -> no line"
printf '# Demo\n\n## Verify\nrun the tests by hand\n' > "$TMP/wt/CLAUDE.md"
out="$(bash "$BLOCK" "$(make_task v4 build "$CLEAN" 'bash test.sh')")"
has "$out" "$NONE_LINE" "build: ## Verify without a '- name: cmd' line -> says none"
rm -rf "$TMP/wt"

printf '## Verify\n- tests: bash run-tests.sh\n' > "$CLEAN/CLAUDE.md"
v5="$(make_task v5 build "$CLEAN" 'bash test.sh')"
sed -i.bak 's#| Worktree: .*#| Worktree: -#' "$v5/task.md"
out="$(bash "$BLOCK" "$v5")"
lacks "$out" "full check:" "build: no Worktree -> Repo CLAUDE.md is read"
rm -f "$CLEAN/CLAUDE.md"

STOP_TAIL='"stop". I'"'"'ll ping you when it'"'"'s done or needs you.'

out="$(bash "$BLOCK" "$(make_task r research - -)")"
has "$out" "Delegated b-0101-demo: Demo task" "research: title line"
has "$out" "Done when: It's done when you can ship it." "research: done when"
has "$out" "| report names the cause | the cause is known |" "research: 2-column row verbatim"
has "$out" "Wrong? Stop it: HC_SESSION=leads hc send t-b-0101-demo $STOP_TAIL" "research: stop line"
lacks "$out" "cp -n" "research: no cp lines"

out="$(HARLO_LEADS_SESSION=scratch bash "$BLOCK" "$(make_task r2 research - -)")"
has "$out" "Wrong? Stop it: HC_SESSION=scratch hc send t-b-0101-demo $STOP_TAIL" "stop line honours HARLO_LEADS_SESSION"

out="$(bash "$BLOCK" "$(make_task b1 build "$REPO" 'verifier: open the page in app/web and check')")"
has "$out" '| output has a \| pipe | it renders | verifier: open the page in app/web and check |' "build: Check column verbatim incl. escaped pipe"
has "$out" "Before the verifier runs, copy:" "build: cp lead-in"
has "$out" "cp -n $REPO/app/web/.env.local $TMP/wt/app/web/.env.local" "build: .env.* of the named folder"
lacks "$out" "cp -n $REPO/.env " "build: root .env not selected by another folder"
lacks "$out" ".env.example" "build: tracked .env.example excluded"
lacks "$out" "notenv" "build: non-env file excluded"
lacks "$out" "No cp -n lines" "build: folder named -> no hint"

# root .env: only a token that is exactly . or ./ selects it
out="$(bash "$BLOCK" "$(make_task b1r build "$REPO" 'verifier: run from ./ and look')")"
has "$out" "cp -n $REPO/.env $TMP/wt/.env" "build: ./ token selects root .env"
out="$(bash "$BLOCK" "$(make_task b1d build "$REPO" 'verifier: run from . then look')")"
has "$out" "cp -n $REPO/.env $TMP/wt/.env" "build: . token selects root .env"
out="$(bash "$BLOCK" "$(make_task b1s build "$REPO" 'verifier: run ./run.sh now')")"
lacks "$out" "cp -n $REPO" "build: ./run.sh does not select root .env"
has "$out" "No cp -n lines: name the app folder in the verifier row, one of: ., app/web" "build: hint lists the folders"

out="$(bash "$BLOCK" "$(make_task b2 build "$REPO" 'bash test.sh')")"
lacks "$out" "cp -n" "build: no verifier row -> no cp lines"
lacks "$out" "No cp -n lines" "build: no verifier row -> no hint"

out="$(bash "$BLOCK" "$(make_task b3 build "$CLEAN" 'verifier: open the page')")"
lacks "$out" "cp -n" "build: no .env files -> no cp lines"
lacks "$out" "Before the verifier" "build: no .env files -> no lead-in"
lacks "$out" "No cp -n lines" "build: no .env files -> no hint"

# cp-hub shape: several apps, a nested .env.test.local
HUB="$TMP/hub"
git init -q "$HUB"
printf '.env\n.env.*\n' > "$HUB/.gitignore"
for f in analytics-service/.env frontend/.env mcp-server/.env service/.env service/load-tests/.env.test.local; do
  mkdir -p "$HUB/projects/$(dirname "$f")"
  touch "$HUB/projects/$f"
done
git -C "$HUB" add .gitignore
git -C "$HUB" -c user.email=t@t -c user.name=t commit -qm init
out="$(bash "$BLOCK" "$(make_task h1 build "$HUB" 'verifier: start `projects/service/` and projects/frontend, then click.')")"
has "$out" "cp -n $HUB/projects/service/.env $TMP/wt/projects/service/.env" "hub: named service"
has "$out" "cp -n $HUB/projects/frontend/.env $TMP/wt/projects/frontend/.env" "hub: named frontend"
[ "$(printf '%s\n' "$out" | grep -c '^cp -n ')" = 2 ] && ok "hub: exactly 2 cp lines" || bad "hub: exactly 2 cp lines in:"$'\n'"$out"
lacks "$out" "load-tests" "hub: nested folder not selected by its parent"
lacks "$out" "mcp-server" "hub: unnamed app not selected"
lacks "$out" "analytics-service" "hub: unnamed app not selected (2)"
out="$(bash "$BLOCK" "$(make_task h2 build "$HUB" 'verifier: run projects/frontend/browser-tests')")"
lacks "$out" "cp -n $HUB" "hub: browser-tests folder does not select projects/frontend/.env"
out="$(bash "$BLOCK" "$(make_task h3 build "$HUB" 'verifier: open the page')")"
lacks "$out" "cp -n $HUB" "hub: no folder named -> no cp lines"
has "$out" "No cp -n lines: name the app folder in the verifier row, one of: projects/analytics-service, projects/frontend, projects/mcp-server, projects/service, projects/service/load-tests" "hub: one hint line listing folders"
[ "$(printf '%s\n' "$out" | grep -c 'No cp -n lines')" = 1 ] && ok "hub: exactly one hint line" || bad "hub: exactly one hint line"

# union over all verifier rows
u="$(make_task h4 build "$HUB" 'verifier: start projects/service')"
sed -i.bak 's#^| output has.*#&\n| second | proves | verifier: start projects/mcp-server |#' "$u/task.md"
out="$(bash "$BLOCK" "$u")"
has "$out" "cp -n $HUB/projects/service/.env $TMP/wt/projects/service/.env" "union: first row folder"
has "$out" "cp -n $HUB/projects/mcp-server/.env $TMP/wt/projects/mcp-server/.env" "union: second row folder"

# queued chained task: Status queued, After: <pred> on the Repo line
q="$(make_task q research - -)"
sed -i.bak 's/^Status: plan /Status: queued /; s/^Repo: - | Worktree: \(.*\)$/Repo: - | Worktree: \1 | After: b-0100-first/' "$q/task.md"
out="$(bash "$BLOCK" "$q")"
has "$out" "Starts after b-0100-first is done. Stopping b-0100-first cancels it." "queued: stop line names the predecessor"
lacks "$out" "Wrong? Stop it" "queued: no hc stop command"

# repo declares a worktree setup: one line instead of the cp -n lines and their hint
N=0
mkdir -p "$TMP/wt-setup"
printf '# Demo\n\n## Worktree setup\n- setup: bash scripts/worktree-setup.sh\n' > "$TMP/wt-setup/CLAUDE.md"
for variant in "verifier: start ." "verifier: open the page"; do
  s="$(make_task "ws$((++N))" build "$REPO" "$variant")"
  sed -i.bak "s#Worktree: $TMP/wt#Worktree: $TMP/wt-setup#" "$s/task.md"
  out="$(bash "$BLOCK" "$s")"
  has "$out" "Worktree setup: bash scripts/worktree-setup.sh (run by the intake)" "setup declared ($variant): one setup line"
  lacks "$out" "cp -n" "setup declared ($variant): no cp -n lines"
  lacks "$out" "Before the verifier runs, copy" "setup declared ($variant): no copy header"
done
# chained task: no worktree yet, the Repo's CLAUDE.md is read, the watcher runs the setup
printf '# Demo\n\n## Worktree setup\n- setup: bash scripts/worktree-setup.sh\n' > "$REPO/CLAUDE.md"
s="$(make_task ws-chain build "$REPO" 'verifier: start .')"
sed -i.bak "s#Worktree: $TMP/wt#Worktree: $TMP/not-made-yet | After: b-0100-first#" "$s/task.md"
out="$(bash "$BLOCK" "$s")"
has "$out" "Worktree setup: bash scripts/worktree-setup.sh (runs when the watcher makes the worktree)" "chained: setup line says the watcher runs it"
lacks "$out" "cp -n" "chained: no cp -n lines"
# a retried chained task: its worktree exists, the intake runs the setup
s="$(make_task ws-retry build "$REPO" 'verifier: start .')"
sed -i.bak "s#Worktree: $TMP/wt#Worktree: $TMP/wt-setup | After: b-0100-first#" "$s/task.md"
out="$(bash "$BLOCK" "$s")"
has "$out" "Worktree setup: bash scripts/worktree-setup.sh (run by the intake)" "chained, worktree exists: run by the intake"
rm "$REPO/CLAUDE.md"
out="$(bash "$BLOCK" "$(make_task ws-none build "$REPO" 'verifier: start .')")"
lacks "$out" "Worktree setup:" "no setup declared: no setup line"
has "$out" "Before the verifier runs, copy:" "no setup declared: copy lines unchanged"

[ "$FAIL" -eq 0 ]
