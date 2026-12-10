#!/bin/bash
#
# test-gate-candidates.sh — tests for gate-candidates.sh. Fixture repos are built at
# runtime under a scratch dir (never a .git inside this repo). No model call, no
# write to ~/.harlo/gate-proposals.

set -u
cd "$(dirname "$0")" || exit 1
CANDIDATES="$PWD/gate-candidates.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# mk_repo <name>: an empty git repo at $TMP/<name> with an installed root (node_modules is never
# tracked); the caller writes files, then tracks <name>. uninstall <name> removes the root install.
mk_repo() { mkdir -p "$TMP/$1/node_modules"; git -C "$TMP/$1" init -q --template= 2>/dev/null; }
uninstall() { rmdir "$TMP/$1/node_modules"; }
track() { git -C "$TMP/$1" add -A; }
tab="$(printf '\t')"

# has <output> <ws> <source> <command> <rule>: one exact candidate line is present.
has() {
  if grep -qxF -- "$2${tab}$3${tab}$4${tab}$5" <<<"$1"; then ok "candidate $2 | $3 | $4 | $5"
  else bad "missing candidate: $2 | $3 | $4 | $5"; fi
}
lacks() {
  if grep -qF -- "$2" <<<"$1"; then bad "unexpected: $2"; else ok "absent: $2"; fi
}

# ---- single package: npm default, build/test/e2e rules, CI run lines ------------
mk_repo single
cat > "$TMP/single/package.json" <<'JSON'
{ "name": "single", "scripts": { "build": "tsc", "start": "node .", "dev": "vite", "serve": "s", "watch": "w", "build:watch": "tsc -w", "start:dev": "a", "frontend:start": "b", "dev:local": "c", "mockoon:start:All": "d", "restart": "r", "build:server": "bs", "lint:devtools": "ld", "test": "vitest run", "lint": "eslint .", "e2e": "playwright test" } }
JSON
mkdir -p "$TMP/single/.github/workflows"
cat > "$TMP/single/.github/workflows/ci.yml" <<'YML'
name: ci
jobs:
  verify:
    steps:
      - uses: actions/checkout@v4
      - run: npm ci
      - run: |
          npm run lint
          npm test
YML
printf '{ "scripts": { "test": "ignored" } }\n' > "$TMP/single/untracked.json"
mkdir -p "$TMP/single/ignored" && printf '{ "scripts": { "zzz": "x" } }\n' > "$TMP/single/ignored/package.json"
git -C "$TMP/single" add package.json .github
out="$(bash "$CANDIDATES" "$TMP/single")"
has "$out" . package.json "npm run build" "script,build-prereq"
lacks "$out" "npm run start"
lacks "$out" "npm run dev"
lacks "$out" "npm run serve"
lacks "$out" "npm run watch"
lacks "$out" "build:watch"
lacks "$out" "start:dev"
lacks "$out" "frontend:start"
lacks "$out" "dev:local"
lacks "$out" "mockoon:start:All"
has "$out" . package.json "npm run restart" "script"
has "$out" . package.json "npm run build:server" "script"
has "$out" . package.json "npm run lint:devtools" "script"
has "$out" . package.json "npm run test" "script,test-fallback"
has "$out" . package.json "npm run lint" "script"
has "$out" . package.json "npm run e2e" "script,e2e"
lacks "$out" "ci.yml"
lacks "$out" "zzz"

# ---- CI run lines: GitHub-only expressions dropped, workspace from the step, job or a cd, manifest wins --
mk_repo ciws
mkdir -p "$TMP/ciws/.github/workflows" "$TMP/ciws/api" "$TMP/ciws/web" "$TMP/ciws/tools" "$TMP/ciws/jobwd"
printf '{ "scripts": { "test": "t" } }\n' > "$TMP/ciws/api/package.json"
printf '{ "scripts": { "test": "t" } }\n' > "$TMP/ciws/package.json"
cat > "$TMP/ciws/.github/workflows/ci.yml" <<'YML'
jobs:
  verify:
    steps:
      - run: npm run shard -- ${{ matrix.shard }}
      - run: echo "x=1" >> $GITHUB_ENV
      - run: npm run plain
      - name: api step
        working-directory: api
        run: npm run api-covered
      - working-directory: web
        run: npm run web-step
      - run: cd tools && make tools-step
  scoped:
    defaults:
      run:
        working-directory: jobwd
    steps:
      - run: make job-step
      - run: make step-wins
        working-directory: web
YML
track ciws
out="$(bash "$CANDIDATES" "$TMP/ciws")"
lacks "$out" '${{'
lacks "$out" 'GITHUB_'
lacks "$out" "api-covered"
lacks "$out" "npm run plain"
has "$out" web .github/workflows/ci.yml "cd web && npm run web-step" ci
has "$out" tools .github/workflows/ci.yml "cd tools && make tools-step" ci
has "$out" jobwd .github/workflows/ci.yml "cd jobwd && make job-step" ci
has "$out" web .github/workflows/ci.yml "cd web && make step-wins" ci
has "$out" . package.json "npm run test" "script,test-fallback"

# ---- lockfile picks the package manager ----------------------------------------
for pair in "yarn.lock:yarn" "bun.lockb:bun" "bun.lock:bun" "pnpm-lock.yaml:pnpm"; do
  lock="${pair%%:*}"; pm="${pair##*:}"
  mk_repo "pm-$lock"
  printf '{ "scripts": { "test": "t" } }\n' > "$TMP/pm-$lock/package.json"
  : > "$TMP/pm-$lock/$lock"
  track "pm-$lock"
  has "$(bash "$CANDIDATES" "$TMP/pm-$lock")" . package.json "$pm run test" "script,test-fallback"
done

# ---- pnpm monorepo: workspaces, cd prefix, root lockfile -----------------------
mk_repo mono
mkdir -p "$TMP/mono/packages/web" "$TMP/mono/packages/api"
cat > "$TMP/mono/package.json" <<'JSON'
{ "name": "mono", "scripts": { "check": "pnpm -r lint", "build": "pnpm -r build" } }
JSON
printf '{ "scripts": { "lint": "eslint .", "test": "vitest", "build": "vite build" } }\n' > "$TMP/mono/packages/web/package.json"
printf '{ "scripts": { "typecheck": "tsc --noEmit" } }\n' > "$TMP/mono/packages/api/package.json"
printf 'lockfileVersion: 9\n' > "$TMP/mono/pnpm-lock.yaml"
track mono
out="$(bash "$CANDIDATES" "$TMP/mono")"
has "$out" . package.json "pnpm run check" "script"
has "$out" . package.json "pnpm run build" "script,build-prereq"
has "$out" packages/web packages/web/package.json "cd packages/web && pnpm run lint" "script"
has "$out" packages/web packages/web/package.json "cd packages/web && pnpm run test" "script,test-fallback"
has "$out" packages/web packages/web/package.json "cd packages/web && pnpm run build" "script,build-prereq"
has "$out" packages/api packages/api/package.json "cd packages/api && pnpm run typecheck" "script"
lacks "$out" "cd packages/api && pnpm run test"

# ---- Makefile-only: targets, no assignments or dot targets; test fallback -------
mk_repo make
cat > "$TMP/make/Makefile" <<'MK'
CC := gcc
.PHONY: build test lint
start: build
	./app
dev:
	./app --dev
build: deps
	$(CC) -o app main.c
test:
	./run-tests
lint:
	shellcheck *.sh
MK
printf 'default: build\nbuild:\n  make\nserve:\n  run\nwatch:\n  w\n' > "$TMP/make/justfile"
track make
out="$(bash "$CANDIDATES" "$TMP/make")"
has "$out" . Makefile "make build" "target,build-prereq"
has "$out" . Makefile "make test" "target,test-fallback"
has "$out" . Makefile "make lint" "target"
has "$out" . justfile "just build" "target,build-prereq"
lacks "$out" "make start"
lacks "$out" "make dev"
lacks "$out" "just serve"
lacks "$out" "just watch"
lacks "$out" "make CC"
lacks "$out" "PHONY"

# ---- test fallback order: package.json test beats Makefile test -----------------
mk_repo order
printf '{ "scripts": { "test": "t" } }\n' > "$TMP/order/package.json"
printf 'test:\n\ttrue\n' > "$TMP/order/Makefile"
track order
out="$(bash "$CANDIDATES" "$TMP/order")"
has "$out" . package.json "npm run test" "script,test-fallback"
has "$out" . Makefile "make test" "target"

# ---- cargo, pytest, pyproject scripts, playwright -------------------------------
mk_repo poly
mkdir -p "$TMP/poly/svc"
printf '[package]\nname = "x"\n' > "$TMP/poly/Cargo.toml"
cat > "$TMP/poly/svc/pyproject.toml" <<'TOML'
[tool.pdm.scripts]
lint = "ruff check ."
test = { cmd = "pytest" }
start = "python -m app"
dev = "python -m app --dev"

[tool.poe.tasks]
fmt = "ruff format ."
watch = "ptw"

[tool.hatch.envs.default.scripts]
typecheck = "mypy ."
serve = "python -m http.server"

[tool.other]
nope = "x"
TOML
printf 'export default {}\n' > "$TMP/poly/playwright.config.ts"
track poly
out="$(bash "$CANDIDATES" "$TMP/poly")"
has "$out" . Cargo.toml "cargo build" "manifest,build-prereq"
has "$out" . Cargo.toml "cargo test" "manifest,test-fallback"
has "$out" svc svc/pyproject.toml "cd svc && pdm run lint" "script"
has "$out" svc svc/pyproject.toml "cd svc && pdm run test" "script"
has "$out" svc svc/pyproject.toml "cd svc && poe fmt" "script"
has "$out" svc svc/pyproject.toml "cd svc && hatch run default:typecheck" "script"
has "$out" svc svc/pyproject.toml "cd svc && pytest" "test-fallback"
has "$out" . playwright.config.ts "playwright test" "e2e"
lacks "$out" "nope"
lacks "$out" "pdm run start"
lacks "$out" "pdm run dev"
lacks "$out" "poe watch"
lacks "$out" "hatch run default:serve"

# ---- nothing detected: a single none line, never a guessed command --------------
mk_repo empty
printf '# hello\n' > "$TMP/empty/README.md"
track empty
assert_eq "none" "$(bash "$CANDIDATES" "$TMP/empty")" "nothing detected prints a single none line"

# ---- usage and non-repo fail loud -----------------------------------------------
bash "$CANDIDATES" >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then ok "no argument fails"; else bad "no argument exited 0"; fi
mkdir -p "$TMP/notgit"
bash "$CANDIDATES" "$TMP/notgit" >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then ok "a non-git dir fails"; else bad "non-git dir exited 0"; fi

# ---- --validate: manifest-only, umbrella wins, one gate per workspace ------------
FIX="$PWD/fixtures"
mk_repo parts
mkdir -p "$TMP/parts/packages/web"
printf '{ "scripts": { "build": "b", "lint": "l", "format": "f", "typecheck": "t", "test": "x", "e2e": "e", "test:db": "d", "deploy": "p" } }\n' > "$TMP/parts/package.json"
printf '{ "scripts": { "lint": "l", "test": "x" } }\n' > "$TMP/parts/packages/web/package.json"
track parts
out="$(bash "$CANDIDATES" --validate "$TMP/parts" "$FIX/gate-haiku-parts.json")"
verify="$(awk '/^## Verify/ { v = 1; next } /^## / { v = 0 } v && /^- /' <<<"$out")"
notin="$(awk '/^## Not in the gate/ { v = 1; next } /^## / { v = 0 } v && /^- /' <<<"$out")"
assert_eq "- .: npm run build && npm run lint && npm run format && npm run typecheck && npm run test
- packages/web: cd packages/web && npm run lint && npm run test" "$verify" "one gate per workspace, parts in build lint format typecheck test order"
lacks "$verify" invented
lacks "$verify" "rm -rf"
lacks "$out" invented
lacks "$out" "rm -rf"
lacks "$verify" "npm run e2e"
lacks "$verify" "test:db"
lacks "$verify" deploy
has_line() { if grep -qxF -- "$2" <<<"$1"; then ok "line: $2"; else bad "missing line: $2"; fi; }
has_line "$notin" "- .: npm run e2e (e2e)"
has_line "$notin" "- .: npm run test:db (needs services)"
has_line "$notin" "- .: npm run deploy (other)"

mk_repo umbrella
mkdir -p "$TMP/umbrella/web"
printf '{ "scripts": { "check": "c", "lint": "l", "test": "x", "web:check": "w" } }\n' > "$TMP/umbrella/package.json"
printf '{ "scripts": { "lint": "l", "test": "x" } }\n' > "$TMP/umbrella/web/package.json"
track umbrella
out="$(bash "$CANDIDATES" --validate "$TMP/umbrella" "$FIX/gate-haiku-umbrella.json")"
verify="$(awk '/^## Verify/ { v = 1; next } /^## / { v = 0 } v && /^- /' <<<"$out")"
assert_eq "- .: npm run check
- web: npm run web:check" "$verify" "an umbrella alone wins over its parts, <x>:check names the workspace x"

# a root umbrella that chains aliases of workspace umbrellas: the covered parts are dropped, the rest stays
# mk_chain <name> <umbrella body> <frontend alias body> <service alias body>
mk_chain() {
  mk_repo "$1"
  mkdir -p "$TMP/$1/projects/frontend" "$TMP/$1/projects/service"
  : > "$TMP/$1/pnpm-lock.yaml"
  jq -n --arg u "$2" --arg f "$3" --arg s "$4" \
    '{ scripts: { "complete-check": $u, "test": "x", "frontend:complete-check": $f, "service:complete-check": $s } }' > "$TMP/$1/package.json"
  printf '{ "scripts": { "complete-check": "c" } }\n' > "$TMP/$1/projects/frontend/package.json"
  printf '{ "scripts": { "complete-check": "c" } }\n' > "$TMP/$1/projects/service/package.json"
  track "$1"
}
chain_out() { bash "$CANDIDATES" --validate "$TMP/$1" "$FIX/gate-haiku-chain.json"; }
section() { awk -v h="$1" '$0 == "## " h { v = 1; next } /^## / { v = 0 } v && /^- /' <<<"$2"; }
UMB="pnpm run frontend:complete-check && pnpm run service:complete-check"

mk_chain chain "$UMB" "pnpm run test:a && pnpm run --filter frontend complete-check" "pnpm run --filter service complete-check"
out="$(chain_out chain)"
verify="$(section Verify "$out")"
notin="$(section "Not in the gate" "$out")"
assert_eq "- .: pnpm run test:a
- projects/frontend: cd projects/frontend && pnpm run complete-check
- projects/service: cd projects/service && pnpm run complete-check" "$verify" "the root keeps only the segments the workspace gates do not cover"
assert_eq "- .: pnpm run complete-check (chains workspace gates)" "$notin" "the replaced root umbrella is listed as not in the gate"

mk_chain pure "$UMB" "pnpm --filter frontend run complete-check" "pnpm run --filter service complete-check"
out="$(chain_out pure)"
verify="$(section Verify "$out")"
assert_eq "- projects/frontend: cd projects/frontend && pnpm run complete-check
- projects/service: cd projects/service && pnpm run complete-check" "$verify" "a root umbrella that only delegates to workspace gates gets no gate line"

mk_chain nochain "pnpm run lint && pnpm run frontend:complete-check" "pnpm run --filter frontend complete-check" "pnpm run --filter service complete-check"
out="$(chain_out nochain)"
verify="$(section Verify "$out")"
if grep -qxF -- "- .: pnpm run complete-check" <<<"$verify"; then ok "a root umbrella with a non-alias segment keeps its gate line"
else bad "root umbrella with a non-alias segment lost its gate line: $verify"; fi

# the cp-hub shape: three kept segments are joined with && under every bash (bash >= 5.2 treats & in a
# ${x//pat/repl} replacement as the matched text) and awk gets no newline in a string
mk_chain cphub "$UMB" "pnpm run test:a && pnpm run test:b && pnpm run test:c && pnpm run --filter frontend complete-check" "pnpm run --filter service complete-check"
bashes=(/bin/bash)
for b in $(type -ap bash) /opt/homebrew/bin/bash /usr/local/bin/bash; do
  [ -x "$b" ] && [[ " ${bashes[*]} " != *" $b "* ]] && bashes+=("$b")
done
new_bash=0
for b in "${bashes[@]}"; do
  v="$("$b" -c 'echo "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}"')"
  if [ "${v%%.*}" -gt 5 ] || { [ "${v%%.*}" -eq 5 ] && [ "${v#*.}" -ge 2 ]; }; then new_bash=1; fi
  out="$("$b" "$CANDIDATES" --validate "$TMP/cphub" "$FIX/gate-haiku-chain.json" 2>"$TMP/cphub.err")"
  verify="$(section Verify "$out")"
  assert_eq "- .: pnpm run test:a && pnpm run test:b && pnpm run test:c
- projects/frontend: cd projects/frontend && pnpm run complete-check
- projects/service: cd projects/service && pnpm run complete-check" "$verify" "cp-hub chain under bash $v ($b): root joins the kept segments with &&"
  assert_eq "" "$(grep 'awk' "$TMP/cphub.err")" "cp-hub chain under bash $v: no awk error on stderr"
done
if [ "$new_bash" = 0 ]; then echo "skip - no bash >= 5.2 installed: the patsub_replacement variant did not run"; fi

bash "$CANDIDATES" --validate "$TMP/empty" "$FIX/gate-haiku-parts.json" >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then ok "--validate with no gate left fails"; else bad "--validate with no gate exited 0"; fi

# ---- --gate: CLAUDE.md Verify, proposal reuse, discovery, noclobber ---------------
PROPS="$TMP/proposals"; mkdir -p "$PROPS"
export GATE_PROPOSALS_DIR="$PROPS"
# prop <name>: the proposal file of the repo at $TMP/<name>, named after its full physical path
prop() { local real; real="$(cd "$TMP/$1" && pwd -P)"; echo "$PROPS/$(basename "$real")-$(printf '%s\n' "$real" | shasum | cut -c1-12).md"; }
LOUD="$TMP/classifier-called"
export GATE_CLASSIFY_CMD="touch $LOUD; exit 1"
wired() { if grep -qxF -- "$1" <<<"$out"; then ok "gate line: $1"; else bad "missing gate line: $1 in: $out"; fi; }

mk_repo claudemd
printf '{ "scripts": { "test": "x" } }\n' > "$TMP/claudemd/package.json"
# shellcheck disable=SC2016
printf '# Repo\n\n## Verify\n\n- .: `npm test`\n- web: cd web && npm run lint\n\n## Other\n- x: y\n' > "$TMP/claudemd/CLAUDE.md"
track claudemd
out="$(bash "$CANDIDATES" --gate "$TMP/claudemd")"
wired "- .: npm test"
wired "- web: cd web && npm run lint"
lacks "$out" "x: y"
if grep -q '^source: CLAUDE.md' <<<"$out"; then ok "source says CLAUDE.md"; else bad "source line: $out"; fi
if [ ! -e "$LOUD" ]; then ok "Verify found: classifier not called"; else bad "classifier called despite Verify"; fi
if [ -z "$(ls "$PROPS")" ]; then ok "Verify found: no proposal written"; else bad "proposal written despite Verify"; fi

# a proposal records what it was made from: the harlo (this script) and the manifests hash
mk_repo reuse
printf '{ "scripts": { "build": "b", "lint": "l", "format": "f", "typecheck": "t", "test": "x" } }\n' > "$TMP/reuse/package.json"
track reuse
export GATE_CLASSIFY_CMD="cat $FIX/gate-haiku-parts.json"
bash "$CANDIDATES" --gate "$TMP/reuse" >/dev/null 2>&1
if grep -qE '^harlo: [0-9a-f]{12}$' "$(prop reuse)" && grep -qE '^manifests: [0-9a-f]{12}$' "$(prop reuse)"; then ok "fresh proposal has harlo and manifests lines"; else bad "proposal headers: $(cat "$(prop reuse)" 2>&1)"; fi
if [ "$(grep -n '^harlo:' "$(prop reuse)" | cut -d: -f1)" -lt "$(grep -n '^## Verify' "$(prop reuse)" | cut -d: -f1)" ]; then ok "header lines sit before ## Verify"; else bad "header lines not before ## Verify"; fi
export GATE_CLASSIFY_CMD="touch $LOUD; exit 1"
rm -f "$LOUD"
before="$(cat "$(prop reuse)")"
out="$(bash "$CANDIDATES" --gate "$TMP/reuse")"
wired "- .: npm run build && npm run lint && npm run format && npm run typecheck && npm run test"
if grep -q '^source: proposal' <<<"$out"; then ok "source says proposal"; else bad "source line: $out"; fi
if [ ! -e "$LOUD" ]; then ok "unchanged inputs: proposal reused, classifier not called"; else bad "classifier called despite unchanged inputs"; fi
assert_eq "$before" "$(cat "$(prop reuse)")" "proposal reused unchanged"

# a changed manifest regenerates the proposal
printf '{ "scripts": { "build": "b", "lint": "l", "format": "f", "typecheck": "t", "test": "x", "e2e": "e" } }\n' > "$TMP/reuse/package.json"
export GATE_CLASSIFY_CMD="touch $LOUD; cat $FIX/gate-haiku-parts.json"
out="$(bash "$CANDIDATES" --gate "$TMP/reuse")"
if [ -e "$LOUD" ]; then ok "changed manifest: classifier called"; else bad "changed manifest reused the proposal"; fi
if grep -q '^source: proposal .*stale: manifests changed, rediscovered' <<<"$out"; then ok "source names the stale manifests"; else bad "source line: $out"; fi
if [ "$before" != "$(cat "$(prop reuse)")" ]; then ok "changed manifest: proposal replaced"; else bad "proposal not replaced"; fi
rm -f "$LOUD"; export GATE_CLASSIFY_CMD="touch $LOUD; exit 1"
bash "$CANDIDATES" --gate "$TMP/reuse" >/dev/null 2>&1
if [ ! -e "$LOUD" ]; then ok "regenerated proposal is reused"; else bad "regenerated proposal not reused"; fi

# an edited harlo value regenerates
sed -i.bak -E 's/^harlo: .*/harlo: 000000000000/' "$(prop reuse)"; rm -f "$(prop reuse).bak"
export GATE_CLASSIFY_CMD="touch $LOUD; cat $FIX/gate-haiku-parts.json"
out="$(bash "$CANDIDATES" --gate "$TMP/reuse")"
if [ -e "$LOUD" ] && grep -q 'stale: harlo changed, rediscovered' <<<"$out" && ! grep -q '^harlo: 000000000000' "$(prop reuse)"; then ok "edited harlo value regenerates"; else bad "edited harlo: $out"; fi

# a header-less (hand-written) proposal regenerates
printf '## Verify\n- .: make check\n\n## Not in the gate\n- .: npm run e2e (e2e)\n' > "$(prop reuse)"
rm -f "$LOUD"
out="$(bash "$CANDIDATES" --gate "$TMP/reuse")"
if [ -e "$LOUD" ] && grep -q 'stale' <<<"$out" && grep -q '^manifests: ' "$(prop reuse)"; then ok "header-less proposal regenerates"; else bad "header-less: $out"; fi

# a failed rediscovery keeps the old proposal file, fails, and prints no gate (GATE_KEEP_PROPOSAL unset)
printf '## Verify\n- .: make check\n' > "$(prop reuse)"
export GATE_CLASSIFY_CMD="exit 1"
bash "$CANDIDATES" --gate "$TMP/reuse" >"$TMP/f.out" 2>"$TMP/f.err"; rc=$?
assert_eq "## Verify
- .: make check" "$(cat "$(prop reuse)")" "failed rediscovery keeps the old proposal"
if [ "$rc" -ne 0 ]; then ok "failed rediscovery exits non-zero"; else bad "failed rediscovery exited 0"; fi
assert_eq "" "$(cat "$TMP/f.out")" "failed rediscovery: empty stdout (no gate line, no source line, old proposal not printed)"
if grep -q '^discovery failed: classifier failed' "$TMP/f.err"; then ok "failed rediscovery: stderr says discovery failed and why"; else bad "stderr: $(cat "$TMP/f.err")"; fi
if grep -qF "old proposal at $(prop reuse) was not used" "$TMP/f.err"; then ok "failed rediscovery: stderr says the old proposal was not used"; else bad "stderr: $(cat "$TMP/f.err")"; fi
lacks "$(cat "$TMP/f.out" "$TMP/f.err")" "make check"

# the same with a wrong harlo hash (stale, not header-less)
printf 'harlo: 000000000000\nmanifests: 000000000000\n\n## Verify\n- .: make check\n' > "$(prop reuse)"
bash "$CANDIDATES" --gate "$TMP/reuse" >"$TMP/f.out" 2>"$TMP/f.err"; rc=$?
if [ "$rc" -ne 0 ] && [ ! -s "$TMP/f.out" ] && grep -q '^discovery failed: ' "$TMP/f.err"; then ok "stale proposal + failed rediscovery: fails, empty stdout, discovery failed on stderr"; else bad "stale: rc=$rc out=$(cat "$TMP/f.out") err=$(cat "$TMP/f.err")"; fi

# GATE_KEEP_PROPOSAL=1 (run-checks.sh, a running legacy task) still prints the old proposal's gate
out="$(GATE_KEEP_PROPOSAL=1 bash "$CANDIDATES" --gate "$TMP/reuse" 2>/dev/null)"; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'kept for a running task' <<<"$out" && grep -qxF -- "- .: make check" <<<"$out"; then ok "GATE_KEEP_PROPOSAL=1 keeps the old proposal's gate"; else bad "keep: rc=$rc out=$out"; fi

export GATE_CLASSIFY_CMD="cat $FIX/gate-haiku-parts.json"
out="$(bash "$CANDIDATES" --gate "$TMP/parts")"
wired "- .: npm run build && npm run lint && npm run format && npm run typecheck && npm run test"
if grep -q '^source: discovered' <<<"$out"; then ok "source says discovered"; else bad "source line: $out"; fi
if grep -q '^## Verify' "$(prop parts)" && grep -q '^## Not in the gate' "$(prop parts)"; then ok "proposal file written with Verify and Not in the gate"; else bad "proposal file: $(cat "$(prop parts)" 2>&1)"; fi
rm -f "$LOUD"; export GATE_CLASSIFY_CMD="touch $LOUD; exit 1"
out2="$(bash "$CANDIDATES" --gate "$TMP/parts")"
assert_eq "$(tail -n +2 <<<"$out")" "$(tail -n +2 <<<"$out2")" "second run reuses the written proposal"
if [ ! -e "$LOUD" ]; then ok "second run skipped discovery"; else bad "discovery ran again"; fi

# a proposal that appears while the classifier runs is never overwritten
RACED="$(prop umbrella)"
export GATE_CLASSIFY_CMD="printf '## Verify\n- .: raced\n' > $RACED; cat $FIX/gate-haiku-umbrella.json"
out="$(bash "$CANDIDATES" --gate "$TMP/umbrella")"
assert_eq "## Verify
- .: raced" "$(cat "$(prop umbrella)")" "noclobber: a racing proposal is not overwritten"
wired "- .: raced"

# two repos with the same directory name never share a proposal
mk_repo one/same; mk_repo two/same
for r in one/same two/same; do printf '{ "scripts": { "test": "x" } }\n' > "$TMP/$r/package.json"; track "$r"; done
export GATE_CLASSIFY_CMD="cat $FIX/gate-haiku-parts.json"
bash "$CANDIDATES" --gate "$TMP/one/same" >/dev/null 2>&1
if [ -f "$(prop one/same)" ]; then ok "proposal named after the full path"; else bad "no proposal at $(prop one/same): $(ls "$PROPS")"; fi
rm -f "$LOUD"; export GATE_CLASSIFY_CMD="touch $LOUD; exit 1"
bash "$CANDIDATES" --gate "$TMP/two/same" >/dev/null 2>&1
if [ -e "$LOUD" ]; then ok "same dir name: discovery runs for the second repo"; else bad "second repo reused the first repo's proposal"; fi
# names that only flattening would tell apart: mine-api vs mine/api
mk_repo mine-api; mk_repo mine/api
for r in mine-api mine/api; do printf '{ "scripts": { "test": "x" } }\n' > "$TMP/$r/package.json"; track "$r"; done
export GATE_CLASSIFY_CMD="cat $FIX/gate-haiku-parts.json"
bash "$CANDIDATES" --gate "$TMP/mine-api" >/dev/null 2>&1
rm -f "$LOUD"; export GATE_CLASSIFY_CMD="touch $LOUD; exit 1"
bash "$CANDIDATES" --gate "$TMP/mine/api" >/dev/null 2>&1
if [ -e "$LOUD" ]; then ok "mine-api and mine/api do not share a proposal"; else bad "mine/api reused mine-api's proposal"; fi
# a symlinked path to a repo reuses that repo's proposal
ln -s "$TMP/one/same" "$TMP/link"
rm -f "$LOUD"
out="$(bash "$CANDIDATES" --gate "$TMP/link" 2>/dev/null)"
if [ ! -e "$LOUD" ] && grep -q '^source: proposal' <<<"$out"; then ok "symlinked path reuses the proposal"; else bad "symlinked path: $out"; fi

# classifier failure and bad JSON fail loud and write nothing
mk_repo broken
printf '{ "scripts": { "test": "x" } }\n' > "$TMP/broken/package.json"
track broken
for cmd in "exit 1" "echo not-json"; do
  export GATE_CLASSIFY_CMD="$cmd"
  bash "$CANDIDATES" --gate "$TMP/broken" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 0 ] && [ ! -e "$(prop broken)" ]; then ok "classifier '$cmd' fails loud, no proposal"; else bad "classifier '$cmd': rc=$rc"; fi
done

# no proposal at all + failed discovery: non-zero, empty stdout, 'discovery failed: <why>' on stderr
export GATE_CLASSIFY_CMD="exit 1"
bash "$CANDIDATES" --gate "$TMP/broken" >"$TMP/f.out" 2>"$TMP/f.err"; rc=$?
if [ "$rc" -ne 0 ]; then ok "no proposal + classifier fails: non-zero"; else bad "exited 0"; fi
assert_eq "" "$(cat "$TMP/f.out")" "no proposal + classifier fails: empty stdout"
if grep -q '^discovery failed: classifier failed' "$TMP/f.err"; then ok "no proposal + classifier fails: stderr reason"; else bad "stderr: $(cat "$TMP/f.err")"; fi
lacks "$(cat "$TMP/f.err")" "was not used"
export GATE_CLASSIFY_CMD="echo '{\"commands\": []}'"
bash "$CANDIDATES" --gate "$TMP/broken" >"$TMP/f.out" 2>"$TMP/f.err"
assert_eq "" "$(cat "$TMP/f.out")" "no gate after validation: empty stdout"
if grep -q '^discovery failed: no gate left after validation' "$TMP/f.err"; then ok "no gate after validation: stderr reason"; else bad "stderr: $(cat "$TMP/f.err")"; fi
mk_repo nocands
printf '# nothing\n' > "$TMP/nocands/README.md"; track nocands
bash "$CANDIDATES" --gate "$TMP/nocands" >"$TMP/f.out" 2>"$TMP/f.err"; rc=$?
if [ "$rc" -ne 0 ] && [ ! -s "$TMP/f.out" ] && grep -q '^discovery failed: no gate candidates in ' "$TMP/f.err"; then ok "no candidates: fails with the reason, empty stdout"; else bad "nocands: rc=$rc err=$(cat "$TMP/f.err")"; fi

# ---- installed workspaces only: nearest lockfile dir needs node_modules ----------
# a non-installed root drops its package.json, Makefile, playwright and CI candidates
mk_repo noinst; uninstall noinst
printf '{ "scripts": { "test": "t" } }\n' > "$TMP/noinst/package.json"
printf 'lint:\n\ttrue\n' > "$TMP/noinst/Makefile"
printf 'export default {}\n' > "$TMP/noinst/playwright.config.ts"
mkdir -p "$TMP/noinst/.github/workflows"
printf 'jobs:\n  v:\n    steps:\n      - run: npm test\n' > "$TMP/noinst/.github/workflows/ci.yml"
track noinst
assert_eq "none" "$(bash "$CANDIDATES" "$TMP/noinst" 2>/dev/null)" "root without node_modules, with package.json: no candidate, CI lines included"

# root CI lines follow the root's install state only when the root has a package.json
mk_repo noroot-pkg; uninstall noroot-pkg
mkdir -p "$TMP/noroot-pkg/.github/workflows"
printf 'jobs:\n  v:\n    steps:\n      - run: make check\n' > "$TMP/noroot-pkg/.github/workflows/ci.yml"
track noroot-pkg
has "$(bash "$CANDIDATES" "$TMP/noroot-pkg" 2>/dev/null)" . .github/workflows/ci.yml "make check" "ci"

# nested npm package with its own lockfile and no node_modules, under an installed root
mk_repo nested
mkdir -p "$TMP/nested/tools/gen" "$TMP/nested/apps/web"
printf '{ "scripts": { "lint": "l" } }\n' > "$TMP/nested/package.json"
printf '{}\n' > "$TMP/nested/package-lock.json"
printf '{ "scripts": { "lint": "l" } }\n' > "$TMP/nested/tools/gen/package.json"
printf '{}\n' > "$TMP/nested/tools/gen/package-lock.json"
printf 'build:\n\ttrue\n' > "$TMP/nested/tools/gen/Makefile"
printf 'export default {}\n' > "$TMP/nested/tools/gen/playwright.config.ts"
printf '{ "scripts": { "lint": "l" } }\n' > "$TMP/nested/apps/web/package.json"
track nested
out="$(bash "$CANDIDATES" "$TMP/nested" 2>/dev/null)"
has "$out" . package.json "npm run lint" "script"
has "$out" apps/web apps/web/package.json "cd apps/web && npm run lint" "script"
lacks "$out" "tools/gen"
lacks "$out" "cd tools/gen"

# the nearest lockfile dir decides: a root lockfile without root node_modules beats the workspace's own
mk_repo lockroot; uninstall lockroot
mkdir -p "$TMP/lockroot/web/node_modules"
printf '{}\n' > "$TMP/lockroot/pnpm-lock.yaml"
printf '{ "scripts": { "lint": "l" } }\n' > "$TMP/lockroot/web/package.json"
track lockroot
assert_eq "none" "$(bash "$CANDIDATES" "$TMP/lockroot" 2>/dev/null)" "lockfile at the root, no root node_modules: the workspace's own node_modules does not count"

# no lockfile anywhere: the workspace's own or the root's node_modules decides
mk_repo nolock; uninstall nolock
mkdir -p "$TMP/nolock/web/node_modules" "$TMP/nolock/api"
printf '{ "scripts": { "lint": "l" } }\n' > "$TMP/nolock/web/package.json"
printf '{ "scripts": { "lint": "l" } }\n' > "$TMP/nolock/api/package.json"
track nolock
out="$(bash "$CANDIDATES" "$TMP/nolock" 2>/dev/null)"
has "$out" web web/package.json "cd web && npm run lint" "script"
lacks "$out" "cd api"

# non-JS workspaces stay unchanged without node_modules
mk_repo pyonly; uninstall pyonly
printf '[package]\nname = "x"\n' > "$TMP/pyonly/Cargo.toml"
track pyonly
has "$(bash "$CANDIDATES" "$TMP/pyonly" 2>/dev/null)" . Cargo.toml "cargo build" "manifest,build-prereq"

# ---- time box and progress: stdout unchanged, progress and timeout on stderr ------
bash "$CANDIDATES" "$TMP/single" >"$TMP/o.out" 2>"$TMP/o.err"
if [ -s "$TMP/o.err" ] && ! grep -qv '^gate-candidates: ' "$TMP/o.err"; then ok "progress lines on stderr, all prefixed"; else bad "stderr: $(cat "$TMP/o.err")"; fi
if grep -q 'scanned' "$TMP/o.err"; then ok "progress names the scan"; else bad "no scan progress: $(cat "$TMP/o.err")"; fi
lacks "$(cat "$TMP/o.out")" "gate-candidates:"
assert_eq "$(bash "$CANDIDATES" "$TMP/single" 2>/dev/null)" "$(cat "$TMP/o.out")" "stdout is the same with stderr dropped"

GATE_DISCOVERY_TIMEOUT=0 bash "$CANDIDATES" "$TMP/single" >"$TMP/t.out" 2>"$TMP/t.err"; rc=$?
if [ "$rc" -ne 0 ]; then ok "scan time box: non-zero exit"; else bad "scan time box exited 0"; fi
assert_eq "" "$(cat "$TMP/t.out")" "scan time box: nothing on stdout"
if grep -q '^gate-candidates: .*GATE_DISCOVERY_TIMEOUT=0s.*scan' "$TMP/t.err"; then ok "scan time box: stderr names the box and the phase"; else bad "stderr: $(cat "$TMP/t.err")"; fi
GATE_DISCOVERY_TIMEOUT=abc bash "$CANDIDATES" "$TMP/single" >/dev/null 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then ok "a non-numeric time box fails"; else bad "non-numeric time box exited 0"; fi

# --gate: a scan timeout and a classifier timeout write no proposal, return fast, leave no process
mk_repo tbox
printf '{ "scripts": { "test": "x" } }\n' > "$TMP/tbox/package.json"
track tbox
GATE_DISCOVERY_TIMEOUT=0 GATE_CLASSIFY_CMD="cat $FIX/gate-haiku-parts.json" bash "$CANDIDATES" --gate "$TMP/tbox" >/dev/null 2>"$TMP/g.err"; rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$(prop tbox)" ]; then ok "--gate scan timeout: non-zero, no proposal"; else bad "--gate scan timeout: rc=$rc"; fi
if grep -q '^discovery failed: time box hit' "$TMP/g.err"; then ok "--gate scan timeout: stderr has the discovery failed line"; else bad "stderr: $(cat "$TMP/g.err")"; fi
start=$(date +%s)
GATE_DISCOVERY_TIMEOUT=1 GATE_CLASSIFY_CMD="sleep 5.25" bash "$CANDIDATES" --gate "$TMP/tbox" >"$TMP/g.out" 2>"$TMP/g.err"; rc=$?
elapsed=$(( $(date +%s) - start ))
if [ "$rc" -ne 0 ]; then ok "classifier time box: non-zero exit"; else bad "classifier time box exited 0"; fi
if [ ! -e "$(prop tbox)" ]; then ok "classifier time box: no proposal written"; else bad "proposal written after a timeout"; fi
if [ "$elapsed" -lt 4 ]; then ok "classifier time box: returned in ${elapsed}s, well before the 5 s stub"; else bad "took ${elapsed}s"; fi
if grep -q 'GATE_DISCOVERY_TIMEOUT=1s.*classifier' "$TMP/g.err"; then ok "classifier time box: stderr names the box and the phase"; else bad "stderr: $(cat "$TMP/g.err")"; fi
if grep -q '^discovery failed: time box hit' "$TMP/g.err"; then ok "classifier time box: stderr has the discovery failed line"; else bad "stderr: $(cat "$TMP/g.err")"; fi
if grep -q 'classifier call starts' "$TMP/g.err"; then ok "progress before the classifier call"; else bad "stderr: $(cat "$TMP/g.err")"; fi
assert_eq "" "$(cat "$TMP/g.out")" "classifier time box: nothing on stdout"
if command -v pgrep >/dev/null; then
  sleep 0.3
  assert_eq "" "$(pgrep -fl 'sleep 5.25' || true)" "no orphan classifier process after the time box"
fi
GATE_CLASSIFY_CMD="cat $FIX/gate-haiku-parts.json" bash "$CANDIDATES" --gate "$TMP/tbox" >/dev/null 2>"$TMP/g.err"
if grep -q 'classifier call done' "$TMP/g.err"; then ok "progress after the classifier call"; else bad "stderr: $(cat "$TMP/g.err")"; fi
rm -f "$(prop tbox)"

# ---- watch bodies: a script body or CI line that watches or runs a never-exiting script is no candidate
mk_repo watchbody
cat > "$TMP/watchbody/package.json" <<'JSON'
{ "scripts": {
  "unit": "vitest --watch",
  "chain": "pnpm run build && pnpm run test:watch",
  "filtered": "pnpm run --filter x test:watch",
  "serving": "npm run dev",
  "okall": "jest --watchAll=false",
  "okno": "vitest --no-watch",
  "okfalse": "vitest --watch=false",
  "okrun": "pnpm run --filter x build && pnpm run lint" } }
JSON
mkdir -p "$TMP/watchbody/.github/workflows"
cat > "$TMP/watchbody/.github/workflows/ci.yml" <<'YML'
jobs:
  v:
    steps:
      - run: npx vitest --watch
      - run: pnpm run test:watch
      - run: npx vitest --no-watch
YML
track watchbody
out="$(bash "$CANDIDATES" "$TMP/watchbody")"
for s in unit chain filtered serving; do lacks "$out" "run $s"; done
lacks "$out" "vitest --watch$tab"
lacks "$out" "pnpm run test:watch"
for s in okall okno okfalse okrun; do has "$out" . package.json "npm run $s" script; done
lacks "$out" "ci.yml"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
