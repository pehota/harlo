#!/bin/bash
#
# test-intake.sh — tests for intake.sh. Everything runs from a copy of this folder committed in a scratch
# git repo (pin.sh needs a checkout), with a scratch HOME and DELEGATIONS_DIR and a stub hc on PATH:
# no real lead, no real hc, nothing written under the user's ~/.harlo or ~/.claude.

set -u
cd "$(dirname "$0")" || exit 1
SRC="$PWD"

# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars 2>/dev/null)
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0 HARLO_PING HARLO_LEADS_SESSION HC_SESSION HARLO_DELEGATE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() { if [ "$2" = "$1" ]; then ok "$3"; else bad "$3: expected '$1' got '$2'"; fi; }
assert_has() { case "$2" in *"$1"*) ok "$3" ;; *) bad "$3: '$1' not in '$2'" ;; esac; }
assert_not() { case "$2" in *"$1"*) bad "$3: '$1' is in '$2'" ;; *) ok "$3" ;; esac; }

TMP="$(cd "$(mktemp -d)" && pwd -P)"
trap 'rm -rf "$TMP"' EXIT

SKILL="$TMP/checkout/skills/delegate"
mkdir -p "$SKILL" "$TMP/stub" "$TMP/home/.harlo/delegations" "$TMP/home/.claude/skills"
cp -R "$SRC"/. "$SKILL/"
git -C "$TMP/checkout" init -q -b main && git -C "$TMP/checkout" add -A && git -C "$TMP/checkout" commit -q -m skill || exit 1
export HOME="$TMP/home"
export DELEGATIONS_DIR="$TMP/home/.harlo/delegations"
D="$DELEGATIONS_DIR"
export HC_TERMINAL_ID=t42
export HC_LOG="$TMP/hc.log" HC_STATE="$TMP/hcstate"
export START_WAIT_SEC=2
export NODE_VERSION_ROOTS="$TMP/nodes"

# ---- stub hc: one line per call `<session>|<args>`; behaviour from env and $HC_STATE
cat > "$TMP/stub/hc" <<'EOS'
#!/bin/bash
mkdir -p "$HC_STATE"
s="${HC_SESSION:-default}"
printf '%s|%s\n' "$s" "$*" >> "$HC_LOG"
case "$1" in
  get)
    if [ "$2" = delegation-watch ]; then
      if [ -f "$HC_STATE/watch-$s" ]; then echo '{"state":"live"}'; else echo '{"state":"missing"}'; fi
    else
      printf '{"state":"%s","status":{"state":"%s"}}\n' "${LEAD_STATE:-live}" "${LEAD_PROG-working}"
    fi ;;
  run)
    case "$*" in
      *"--name delegation-watch"*) [ -n "${HC_FAIL_WATCH:-}" ] && { echo "hc: no daemon" >&2; exit 1; }; : > "$HC_STATE/watch-$s" ;;
      *) [ -n "${HC_FAIL_RUN:-}" ] && { echo "hc: name taken" >&2; exit 1; }
         : > "$HC_STATE/argv"; for a in "$@"; do printf '%s\0' "$a" >> "$HC_STATE/argv"; done ;;
    esac ;;
  events) echo '{}' ;;
  ls) echo '{"terminals":[]}' ;;
  read) echo "SCREEN: trust this folder?" ;;
esac
EOS
chmod +x "$TMP/stub/hc"
export PATH="$TMP/stub:$PATH"

reset() {
  rm -rf "$D" "$HC_STATE" "$HC_LOG" "$TMP/repo" "$TMP/origin.git"
  mkdir -p "$D" "$HC_STATE"
  : > "$HC_LOG"
  printf '{}\n' > "$HOME/.claude.json"
  git init -q -b main "$TMP/repo"
  printf 'x\n' > "$TMP/repo/README.md"
  git -C "$TMP/repo" add -A && git -C "$TMP/repo" commit -q -m init
}
trust_all() { printf '{"projects":{"%s":{"hasTrustDialogAccepted":true},"%s":{"hasTrustDialogAccepted":true}}}\n' "$D" "$TMP/repo" > "$HOME/.claude.json"; }

OUT=""; RC=0
# Args: <contract file or ""> <intake args>...
intake() {
  local in="$1"; shift
  [ -n "$in" ] || in=/dev/null
  OUT="$(bash "$SKILL/intake.sh" "$@" < "$in" 2>&1)"; RC=$?
}
status_of() { grep -m1 '^Status:' "$D/$1/task.md" | sed 's/ | Updated: .*//'; }
line_of() { grep -m1 "^$2" "$D/$1/task.md"; }
# body of a section of task.md, blank edges stripped
body() { awk -v h="## $2" '$0 == h { on = 1; next } on && /^## / { exit } on' "$D/$1/task.md"; }

# hostile user text: $, backtick, &, \, |, quotes, headings, no trailing newline
HOSTILE='Fix "it" & $HOME `rm -rf x` \n \\ | a|b '\''q'\'' %s ${X} $(echo no)
## A heading of mine
## Done when
  indented & \1 kept'

contract() { # <file> [open question]
  {
    printf '# My title & $x `y` \\z\n\n'
    printf '## Goal (the user'\''s words)\n%s\n\n' "$HOSTILE"
    printf '## Done when\nIt'\''s done when you can decide & $ship from the report.\n\n'
    printf '## Done means\n| Done means | Proves |\n|---|---|\n| covers a\\|b & `c` | $d |\n\n'
    printf '## Decisions I made\n- Intake: chose \\ & research\n\n'
    printf '## Findings\n- earlier: $x & `y`\n'
    if [ -n "${2:-}" ]; then printf '\n## Open questions (need you)\n%s\n' "$2"; fi
  } > "$1"
}
build_contract() { # <file> [check]
  {
    printf '# Build it\n\n## Goal (the user'\''s words)\nbuild: it\n\n## Done when\nIt'\''s done when you can use it.\n\n'
    printf '## Done means\n| Done means | Proves | Check |\n|---|---|---|\n| works | all | `%s` |\n' "${2:-bash test.sh}"
  } > "$1"
}
contract "$TMP/c.md"
build_contract "$TMP/b.md"
printf '## Findings\n' > "$TMP/none"

# ---- usage ------------------------------------------------------------------------
reset
intake "" bogus; assert_eq 2 "$RC" "usage: unknown command exits 2"
intake "" new; assert_eq 2 "$RC" "usage: new without id exits 2"
intake "" new r-0101-x; assert_eq 2 "$RC" "usage: new without --type exits 2"
intake "" new r-0101-x --type triage; assert_eq 2 "$RC" "usage: unsupported type exits 2"
assert_has "research and build" "$OUT" "usage: unsupported type says what is supported"
out="$(bash -c '. "$1"; echo sourced' _ "$SKILL/intake.sh" 2>&1)"
assert_eq sourced "$out" "sourcing only defines functions"

# ---- new research, hand run ---------------------------------------------------------
reset
intake "$TMP/c.md" new r-0101-thing --type research
assert_eq 0 "$RC" "new research: exit 0 ($OUT)"
assert_has "$D/r-0101-thing/task.md" "$OUT" "new research: prints the task.md path"
assert_eq '# r-0101-thing My title & $x `y` \z' "$(head -1 "$D/r-0101-thing/task.md")" "new research: H1 with id and title, byte for byte"
assert_eq "Status: launching" "$(status_of r-0101-thing | cut -d'|' -f1 | sed 's/ *$//')" "new research: Status launching"
type_line="$(line_of r-0101-thing Type:)"
case "$type_line" in "Type: research | Iteration: 0/8 | Lead: t-r-0101-thing | Ping: t42 | Ping-session: default | Meeting: auto | Created: "????-??-??\ ??:??) ok "new research: Type line" ;; *) bad "new research: Type line: $type_line" ;; esac
tpl_fields="$(grep '^Type:' "$SKILL/task-template.md" | tr '|' '\n' | sed 's/:.*//; s/ //g' | tr '\n' ' ')"
assert_eq "$tpl_fields" "$(printf '%s\n' "$type_line" | tr '|' '\n' | sed 's/:.*//; s/ //g' | tr '\n' ' ')" "new research: Type line has the template's fields in order"
assert_eq "Repo: - | Worktree: -" "$(line_of r-0101-thing Repo:)" "new research: Repo line"
assert_eq "status launching -" "$(cut -f2- "$D/r-0101-thing/timeline.log" | tr '\t' ' ')" "new research: the status is in timeline.log"
# the Goal section runs to the real `## Done when`, so the user's own headings stay in it
goal_of() { awk '/^## Goal/ { on = 1; next } /^## Done when$/ { if (++n == want) exit } on' want="$2" "$D/$1/task.md" | sed -e '$d'; }
assert_eq "$HOSTILE" "$(goal_of r-0101-thing 2)" "new research: user words byte for byte, headings included"
assert_eq '| Done means | Proves |
|---|---|
| covers a\|b & `c` | $d |' "$(body r-0101-thing "Done means" | grep .)" "new research: Done means is the table only, no template notes"
for h in "Scoped checks" "Full check" "Escapes"; do
  if grep -qx "## $h" "$D/r-0101-thing/task.md"; then bad "new research: has ## $h"; else ok "new research: no ## $h"; fi
done
assert_not "(build" "$(cat "$D/r-0101-thing/task.md")" "new research: no (build...) notes"
assert_not "(Ticket:" "$(cat "$D/r-0101-thing/task.md")" "new research: no Ticket note"
assert_not "(Blocked by:" "$(cat "$D/r-0101-thing/task.md")" "new research: no Blocked by note"
assert_eq "report ready (nothing published; send only the pings to me)" "$(body r-0101-thing "Stop point" | grep .)" "new research: Stop point"
assert_has '- Intake: chose \ & research' "$(body r-0101-thing "Decisions I made")" "new research: decisions copied"
assert_has "if a meeting was held" "$(body r-0101-thing "Decisions I made")" "new research: decisions note stays"
assert_eq "" "$(body r-0101-thing "Open questions (need you)" | grep .)" "new research: no open questions"
restart="$(body r-0101-thing Restart | grep -- '--agent lead')"
assert_eq 1 "$(printf '%s\n' "$restart" | grep -c .)" "new research: exactly one Restart line"
assert_eq "$(grep -- '--label type=research.*--agent lead' "$SKILL/task-template.md" | sed "s#<delegations folder>#$D#g; s#<id>#r-0101-thing#g")" "$restart" "new research: Restart line is the template's, filled"
assert_eq "$(sed -e "s#<delegations folder>#$D#g" -e "s#<id>#r-0101-thing#g" "$SKILL/goal-research.txt")" "$(cat "$D/r-0101-thing/goal.txt")" "new research: goal.txt is goal-research.txt filled"
assert_eq '# r-0101-thing findings

- earlier: $x & `y`

## Findings not used (why)
(each [cN] finding that artifacts/report.md does not cite, one line, starting with its [cN], then the reason; a research finding is one line `- [cN] <claim> source: <url> quote: "<verbatim text>"`)' "$(cat "$D/r-0101-thing/findings.md")" "new research: findings.md"
[ -d "$D/r-0101-thing/artifacts" ] && ok "new research: makes artifacts/" || bad "new research: no artifacts/"
assert_has "artifacts/report.md in that folder" "$(cat "$D/r-0101-thing/goal.txt")" "new research: goal.txt names artifacts/report.md"
assert_eq "" "$(ls "$D/r-0101-thing" | grep -e launch.sh -e '^\.')" "new research: no launch.sh, no temp files"

# no trailing newline, and a title only
printf '# T\n## Goal (the user'\''s words)\nlast $line\\' > "$TMP/nonl.md"
printf '\n## Done when\nx\n## Done means\n| a | b |' >> "$TMP/nonl.md"
intake "$TMP/nonl.md" new r-0101-nonl --type research
assert_eq 0 "$RC" "no trailing newline: exit 0 ($OUT)"
assert_eq 'last $line\' "$(body r-0101-nonl "Goal (the user's words)" | grep .)" "no trailing newline: goal kept"
assert_eq '| a | b |' "$(body r-0101-nonl "Done means" | grep .)" "no trailing newline: last line kept"

# options
intake "$TMP/c.md" new r-0101-opts --type research --meeting yes --cap 3 --ticket AIM-12
assert_has "Iteration: 0/3 |" "$(line_of r-0101-opts Type:)" "options: cap"
assert_has "| Meeting: yes |" "$(line_of r-0101-opts Type:)" "options: meeting"
assert_eq "Ticket: jira AIM-12" "$(awk '/^Repo:/{getline; print; exit}' "$D/r-0101-opts/task.md")" "options: Ticket line under Repo"
intake "$TMP/c.md" new r-0101-badkey --type research --ticket 'aim 1'
assert_eq 2 "$RC" "options: a bad ticket key exits 2"

# --send
ACTION='post a comment "x & y" on https://j/browse/A-1 with the ticket skill'
intake "$TMP/c.md" new r-0101-send --type research --send "$ACTION"
assert_eq 0 "$RC" "send: exit 0 ($OUT)"
want="report ready, then only this, once, after the refuter's PASS: $ACTION. Publish nothing else; send only the pings to me."
assert_eq "$want" "$(body r-0101-send "Stop point" | grep .)" "send: Stop point"
assert_eq "Stop at: $want" "$(grep '^Stop at:' "$D/r-0101-send/goal.txt")" "send: goal Stop at line"
dm="$(grep '^Done means:' "$D/r-0101-send/goal.txt")"
case "$dm" in *"here and in task.md; the Stop at action's link or output is quoted, or why it was not done (condition not met, or no PASS)") ok "send: goal Done means line ends with the Stop at clause" ;; *) bad "send: Done means: $dm" ;; esac
intake "$TMP/b.md" new b-0101-send --type build --repo "$TMP/repo" --send x
assert_eq 2 "$RC" "send: refused for a build"

# refusals
intake "$TMP/c.md" new r-0101-thing --type research
assert_eq 1 "$RC" "existing task.md: refused"
assert_has "r-0101-thing-2" "$OUT" "existing task.md: names the next free id"
mkdir -p "$D/r-0101-thing-2"; echo x > "$D/r-0101-thing-2/task.md"
intake "$TMP/c.md" new r-0101-thing --type research
assert_has "r-0101-thing-3" "$OUT" "existing task.md: skips taken suffixes"
mkdir -p "$D/r-0101-raw/raw"; echo page > "$D/r-0101-raw/raw/p.md"
intake "$TMP/c.md" new r-0101-raw --type research
assert_eq 0 "$RC" "a folder with only raw/ is fine"
intake "$TMP/c.md" new b-0101-x --type research
assert_eq 1 "$RC" "id prefix must match the type"
intake "$TMP/c.md" new r-0101-abcdefghij-abcdefghi --type research
assert_eq 1 "$RC" "slug over 19 characters refused"
intake "$TMP/c.md" new r-0101-abcdefghij-abcdefgh-2 --type research
assert_eq 0 "$RC" "a 19 character slug with a collision suffix is fine ($OUT)"
intake "$TMP/c.md" new 'r-0101-../x' --type research
assert_eq 1 "$RC" "a path in the id is refused"
OUT="$(HC_TERMINAL_ID='' bash "$SKILL/intake.sh" new r-0101-np --type research < "$TMP/c.md" 2>&1)"; RC=$?
assert_eq 1 "$RC" "no ping target: refused"
assert_has "inside an hc terminal" "$OUT" "no ping target: says why"
printf '# T\nstray\n## Goal (the user'\''s words)\nx\n' > "$TMP/stray.md"
intake "$TMP/stray.md" new r-0101-stray --type research
assert_eq 1 "$RC" "text outside a section refused"
printf '# T\n## Goal (the user'\''s words)\nx\n## Done when\ny\n' > "$TMP/nomeans.md"
intake "$TMP/nomeans.md" new r-0101-nomeans --type research
assert_eq 1 "$RC" "missing Done means refused"
assert_has "## Done means" "$OUT" "missing Done means: named"
[ ! -d "$D/r-0101-nomeans" ] && ok "a refused contract writes nothing" || bad "a refused contract left $D/r-0101-nomeans"
long="$(printf 'x%.0s' $(seq 1 2600))"
intake "$TMP/c.md" new r-0101-long --type research --send "$long"
assert_eq 1 "$RC" "goal over 4,000 characters refused"
assert_has "4,000" "$OUT" "goal over 4,000: says why"
[ ! -f "$D/r-0101-long/task.md" ] && ok "goal over 4,000: nothing written" || bad "goal over 4,000: task.md written"

# ---- new build -----------------------------------------------------------------------
reset
mkdir -p "$TMP/repo/sub" "$TMP/nodes/v20.1.0/bin"; : > "$TMP/nodes/v20.1.0/bin/node"; chmod +x "$TMP/nodes/v20.1.0/bin/node"
echo 20 > "$TMP/repo/.nvmrc"
OUT="$(cd "$TMP" && bash "$SKILL/intake.sh" new b-0101-thing --type build --repo repo/sub < "$TMP/b.md" 2>&1)"; RC=$?
assert_eq 0 "$RC" "new build: exit 0 ($OUT)"
assert_eq "Repo: $TMP/repo | Worktree: $D/b-0101-thing/worktree" "$(line_of b-0101-thing Repo:)" "new build: absolute git top level and worktree"
assert_eq "yes yes" "$([ -d "$D/b-0101-thing/tmp" ] && echo yes) $([ -f "$D/b-0101-thing/cleanup.list" ] && echo yes)" "new build: tmp/ and cleanup.list"
assert_eq "all changes committed on build/b-0101-thing, rebased onto local main (nothing pushed)" "$(body b-0101-thing "Stop point" | grep .)" "new build: Stop point"
assert_eq "$(sed -e "s#<delegations folder>#$D#g" -e "s#<id>#b-0101-thing#g" "$SKILL/goal-build.txt")" "$(cat "$D/b-0101-thing/goal.txt")" "new build: goal.txt"
restart="$(body b-0101-thing Restart | grep -- '--agent lead')"
assert_eq 1 "$(printf '%s\n' "$restart" | grep -c .)" "new build: exactly one Restart line"
assert_has "--label type=build" "$restart" "new build: build Restart line"
assert_has " env PATH=\"$TMP/nodes/v20.1.0/bin:\$PATH\" HARLO_DELEGATE=" "$restart" "new build: node PATH right after env"
assert_not "(build: delete" "$(body b-0101-thing Restart)" "new build: no delete note"
assert_not "(build: rows" "$(cat "$D/b-0101-thing/task.md")" "new build: no rows note"
for h in "Scoped checks" "Full check" "Escapes"; do
  if grep -qx "## $h" "$D/b-0101-thing/task.md"; then ok "new build: keeps ## $h"; else bad "new build: no ## $h"; fi
done
assert_has "(build only, delete for research: the lead fills this from the diff" "$(body b-0101-thing "Done means")" "new build: keeps the scoped-checks format note"
intake "$TMP/b.md" new b-0101-norepo --type build
assert_eq 1 "$RC" "build without repo refused in a hand run"
assert_has "which repo" "$OUT" "build without repo: says to ask"
build_contract "$TMP/bad.md" "eslint --fix"
intake "$TMP/bad.md" new b-0101-lint --type build --repo "$TMP/repo"
assert_eq 1 "$RC" "lint fail: exit 1"
assert_has "fail:" "$OUT" "lint fail: shows the fail lines"
assert_has "intake.sh update b-0101-lint" "$OUT" "lint fail: says to fix with update"
assert_has "only if the fix changes what a row proves" "$OUT" "lint fail: says when to ask"
build_contract "$TMP/fixed.md" "bash test.sh"
printf '## Done means\n| Done means | Proves | Check |\n|---|---|---|\n| works | all | `bash test.sh` |\n' > "$TMP/fix.md"
intake "$TMP/fix.md" update b-0101-lint
assert_eq 0 "$RC" "lint fix with update: exit 0 ($OUT)"
assert_has "bash test.sh" "$(body b-0101-lint "Done means")" "lint fix: table replaced"
assert_not "--fix" "$(body b-0101-lint "Done means")" "lint fix: old row gone"
assert_has "(build only" "$(body b-0101-lint "Done means")" "lint fix: note kept"
assert_has "build: it" "$(body b-0101-lint "Goal (the user's words)")" "lint fix: other sections stay"

# ---- headless -------------------------------------------------------------------------
hl() { local in="$1"; shift; [ -n "$in" ] || in=/dev/null; OUT="$(HARLO_PING=board HC_TERMINAL_ID='' bash "$SKILL/intake.sh" "$@" < "$in" 2>&1)"; RC=$?; }
reset
hl "$TMP/c.md" new 0101-given --type research
assert_eq 0 "$RC" "headless: the given id as it is ($OUT)"
assert_has "| Ping: board | Ping-session: leads |" "$(line_of 0101-given Type:)" "headless: ping target and leads session"
hl "$TMP/nonl.md" new 0101-given --type research
assert_eq 0 "$RC" "headless retry: rewrites the existing task"
assert_eq "# 0101-given T" "$(head -1 "$D/0101-given/task.md")" "headless retry: task.md rewritten"
assert_eq "" "$(ls "$D" | grep -- -2)" "headless retry: no -2"
contract "$TMP/q.md" 'Q: A or B $x? rec: A'
hl "$TMP/q.md" new 0101-q --type research
assert_eq 0 "$RC" "question: exit 0 ($OUT)"
assert_eq "Status: paused | Now: intake question | Next: answer it on the board | Blocked on: -" "$(status_of 0101-q)" "question: paused"
[ -d "$D/0101-q/artifacts" ] && ok "question: paused task has artifacts/" || bad "question: paused task has no artifacts/"
assert_eq 'Q: A or B $x? rec: A' "$(body 0101-q "Open questions (need you)" | grep .)" "question: copied"
assert_has "do not launch" "$OUT" "question: says do not launch"
printf '## Answer\nUse B & `b`\n## Done when\nnot a heading\n' > "$TMP/ans.md"
printf '## Answer\nUse B & `b`\n## Done means\n| new | row |\n' > "$TMP/ans.md"
printf '## Decisions I made\n- Intake: took B\n\n## Findings\n- more\n\n## Done when\nIt is done when B.\n\n## Answer\nUse B & `b`\n## Plan\nmine\n' > "$TMP/ans.md"
hl "$TMP/ans.md" update 0101-q
assert_eq 0 "$RC" "answer: exit 0 ($OUT)"
assert_eq "Status: launching" "$(status_of 0101-q | cut -d'|' -f1 | sed 's/ *$//')" "answer: launching"
assert_eq "" "$(body 0101-q "Open questions (need you)" | grep .)" "answer: questions cleared"
assert_has 'Use B & `b`
## Plan
mine' "$(awk '/^## Goal/{on=1;next} /^## Done when$/ && ++n == 2 {exit} on' "$D/0101-q/task.md")" "answer: appended verbatim to the Goal"
assert_has "indented & \\1 kept" "$(cat "$D/0101-q/task.md")" "answer: old words stay"
assert_eq "It is done when B." "$(awk '/^## Done when$/{ buf=""; on=1; next} on && /^## /{on=0} on && NF{buf=$0} END{print buf}' "$D/0101-q/task.md")" "answer: Done when replaced"
assert_eq '- Intake: chose \ & research
- Intake: took B' "$(body 0101-q "Decisions I made" | grep '^- ')" "answer: decision appended"
assert_eq '- earlier: $x & `y`
- more' "$(grep '^- ' "$D/0101-q/findings.md" | grep -v '\[cN\]')" "answer: finding appended above the not-used section"
[ "$(grep -n -- '- more' "$D/0101-q/findings.md" | cut -d: -f1)" -lt "$(grep -n '^## Findings not used' "$D/0101-q/findings.md" | cut -d: -f1)" ] && ok "answer: finding is above not-used" || bad "answer: finding below not-used"

# pause (a stop)
printf '# T\n## Goal (the user'\''s words)\ntriage this\n' > "$TMP/stop.md"
hl "$TMP/stop.md" new 0101-stop --type research --pause "can't launch: unsupported kind" --next "ask for research, then retry"
assert_eq 0 "$RC" "pause: exit 0 ($OUT)"
assert_eq "Status: paused | Now: can't launch: unsupported kind | Next: ask for research, then retry | Blocked on: -" "$(status_of 0101-stop)" "pause: Status line"
[ -d "$D/0101-stop/artifacts" ] && ok "pause: paused task has artifacts/" || bad "pause: no artifacts/"
assert_eq "triage this" "$(body 0101-stop "Goal (the user's words)" | grep .)" "pause: Goal"
hl "$TMP/stop.md" new 0101-repoq --type build --pause "intake question" --next "answer it on the board"
assert_eq 0 "$RC" "pause: a build without a repo is fine ($OUT)"
printf '## Done when\nd\n## Done means\n| Done means | Proves | Check |\n|---|---|---|\n| w | a | `bash t.sh` |\n' > "$TMP/resume.md"
hl "$TMP/resume.md" update 0101-repoq --repo "$TMP/repo"
assert_eq 0 "$RC" "resume with repo: exit 0 ($OUT)"
assert_eq "Repo: $TMP/repo | Worktree: $D/0101-repoq/worktree" "$(line_of 0101-repoq Repo:)" "resume with repo: Repo line"
assert_has "--cwd $D/0101-repoq/worktree" "$(body 0101-repoq Restart)" "resume with repo: Restart regenerated"

# a hand run without a known repo: the question is asked with the task written, so a decline leaves a record
printf '# T\n## Goal (the user'\''s words)\nbuild: x\n## Open questions (need you)\nQ: which repo? rec: a\n' > "$TMP/norepo.md"
intake "$TMP/norepo.md" new b-0101-nr --type build
assert_eq 0 "$RC" "hand run, no repo: written ($OUT)"
assert_eq "Status: paused | Now: intake question | Next: answer it here | Blocked on: -" "$(status_of b-0101-nr)" "hand run, no repo: paused"
{ cat "$TMP/resume.md"; printf '## Answer\nthe repo\n'; } > "$TMP/answer.md"
intake "$TMP/answer.md" update b-0101-nr --repo "$TMP/repo"
assert_eq "Status: launching" "$(status_of b-0101-nr | cut -d'|' -f1 | sed 's/ *$//')" "hand run, repo answered: launching ($OUT)"
intake "$TMP/norepo.md" new b-0101-nd --type build
intake "" decline b-0101-nd
assert_eq "Status: done | Now: declined, never launched" "$(status_of b-0101-nd | cut -d'|' -f1-2 | sed 's/ *$//')" "hand run, no repo: a decline leaves the record"

# --unblocks
reset
mkdir -p "$D/0101-wait" "$D/0101-run"
printf '# 0101-wait w\n\nStatus: paused | Now: x | Next: - | Blocked on: - | Updated: 2026-01-01 00:00\nType: build | Lead: t-0101-wait\nRepo: - | Worktree: -\nOn unblock: ask\n\n## Goal (the user'\''s words)\nBlocked by: mine\n' > "$D/0101-wait/task.md"
printf '# 0101-run w\n\nStatus: plan | Now: x\n\n## Goal (the user'\''s words)\ng\n' > "$D/0101-run/task.md"
hl "$TMP/c.md" new 0101-new --type research --unblocks 0101-wait
assert_eq 0 "$RC" "unblocks: exit 0 ($OUT)"
assert_eq "Blocked by: 0101-new" "$(awk '/^Status:/{getline; print; exit}' "$D/0101-wait/task.md")" "unblocks: Blocked by under Status"
assert_has "On unblock: ask" "$(cat "$D/0101-wait/task.md")" "unblocks: On unblock stays"
assert_has "- Intake: this task unblocks 0101-wait, wrote Blocked by: 0101-new there" "$(body 0101-new "Decisions I made")" "unblocks: decision"
before="$(cat "$D/0101-run/task.md")"
hl "$TMP/c.md" new 0101-new2 --type research --unblocks 0101-run
assert_eq "$before" "$(cat "$D/0101-run/task.md")" "unblocks: a task that is not paused is not written"
assert_has "0101-run is not paused" "$(body 0101-new2 "Decisions I made")" "unblocks: decision records it"
hl "$TMP/c.md" new 0101-new3 --type research --unblocks 0101-gone
assert_eq 0 "$RC" "unblocks: a gone task is fine"
assert_has "0101-gone is gone" "$(body 0101-new3 "Decisions I made")" "unblocks: gone recorded"

# ---- chain and queued -----------------------------------------------------------------
reset
intake "$TMP/b.md" new b-0101-one --type build --repo "$TMP/repo"
intake "$TMP/b.md" new b-0101-two --type build --repo "$TMP/repo" --after b-0101-one --setup 'pnpm i && echo "$HOME"'
assert_eq 0 "$RC" "chain: exit 0 ($OUT)"
assert_eq "Status: queued | Now: waiting for b-0101-one | Next: plan | Blocked on: b-0101-one" "$(status_of b-0101-two)" "chain: queued"
[ -d "$D/b-0101-two/artifacts" ] && ok "chain: queued task has artifacts/" || bad "chain: queued task has no artifacts/"
assert_has "| Lead: | Ping: t42 |" "$(line_of b-0101-two Type:)" "chain: Lead empty"
assert_eq "Repo: $TMP/repo | Worktree: $D/b-0101-two/worktree | After: b-0101-one" "$(line_of b-0101-two Repo:)" "chain: After on the Repo line"
assert_has "rebased onto build/b-0101-one before that review" "$(cat "$D/b-0101-two/goal.txt")" "chain: chained goal"
assert_eq "$(sed -e "s#<delegations folder>#$D#g" -e "s#<id>#b-0101-two#g" -e 's#rebased onto local main#rebased onto build/b-0101-one#' "$SKILL/goal-build.txt")" "$(cat "$D/b-0101-two/goal.txt")" "chain: nothing else changes in the goal"
assert_eq "all changes committed on build/b-0101-two, rebased onto build/b-0101-one (nothing pushed)" "$(body b-0101-two "Stop point" | grep .)" "chain: Stop point"
assert_has "--- show the user verbatim ---" "$OUT" "chain: info block marker"
assert_has "--name delegation-watch" "$(cat "$HC_LOG")" "chain: the watcher is started, it launches the task"
rm "$D/b-0101-two/findings.md"
intake "" update b-0101-two
assert_has "## Findings not used (why)" "$(cat "$D/b-0101-two/findings.md")" "update: a missing findings.md is written (split.sh writes none)"
assert_has "Starts after b-0101-one is done. Stopping b-0101-one cancels it." "$OUT" "chain: info block stop line"
LS="$D/b-0101-two/launch.sh"
assert_eq "cd \"\${DELEGATIONS_DIR:-\$HOME/.harlo/delegations}/b-0101-two/worktree\" || exit 1" "$(sed -n 1p "$LS")" "launch.sh: cd first"
assert_eq 'pnpm i && echo "$HOME"' "$(sed -n 2p "$LS")" "launch.sh: setup second, byte for byte"
assert_eq "bash \"\$HOME/.claude/skills/delegate/pin.sh\" \"\${DELEGATIONS_DIR:-\$HOME/.harlo/delegations}/b-0101-two\" || exit 1" "$(sed -n 3p "$LS")" "launch.sh: pin third"
assert_has 'HC_SESSION="$(bash "$HOME/.claude/skills/delegate/hc-session.sh")" hc run' "$(sed -n 4p "$LS")" "launch.sh: launch line fourth, live folder"
assert_has '--name t-b-0101-two ' "$(sed -n 4p "$LS")" "launch.sh: lead name"
assert_eq 4 "$(grep -c . "$LS")" "launch.sh: four lines"
assert_not "$SKILL" "$(cat "$LS")" "launch.sh: no path of this skill copy"
printf '## Decisions I made\n- Intake: more\n' > "$TMP/more.md"
intake "$TMP/more.md" update b-0101-two
assert_eq 'pnpm i && echo "$HOME"' "$(sed -n 2p "$LS")" "update: launch.sh keeps the setup line"
assert_eq "Status: queued" "$(status_of b-0101-two | cut -d'|' -f1 | sed 's/ *$//')" "update: stays queued"
# no chain: predecessor in another repo, or landed with its branch gone
git init -q -b main "$TMP/other"
intake "$TMP/b.md" new b-0101-oth --type build --repo "$TMP/other" --after b-0101-one
assert_has "rebased onto local main" "$(cat "$D/b-0101-oth/goal.txt")" "other repo: no chain"
assert_has "rebased onto local main (nothing pushed)" "$(body b-0101-oth "Stop point")" "other repo: Stop point"
sed -i.bak 's/^Status: launching/Status: landed/' "$D/b-0101-one/task.md"
intake "$TMP/b.md" new b-0101-three --type build --repo "$TMP/repo" --after b-0101-one
assert_has "rebased onto local main" "$(cat "$D/b-0101-three/goal.txt")" "landed and branch gone: no chain"
git -C "$TMP/repo" branch build/b-0101-one
intake "$TMP/b.md" new b-0101-four --type build --repo "$TMP/repo" --after b-0101-one
assert_has "rebased onto build/b-0101-one" "$(cat "$D/b-0101-four/goal.txt")" "landed with branch: chain"
intake "$TMP/b.md" new b-0101-five --type build --repo "$TMP/repo" --after b-0101-nope
assert_eq 1 "$RC" "unknown predecessor refused"
intake "$TMP/c.md" new r-0101-after --type research --after b-0101-one
assert_eq 2 "$(grep -c . "$D/r-0101-after/launch.sh")" "research queued: pin and launch only"
assert_not "cd " "$(cat "$D/r-0101-after/launch.sh")" "research queued: no cd"

# --after takes what After: takes: one id, a comma list (with or without the space) or `-`
reset
intake "$TMP/b.md" new b-0101-one --type build --repo "$TMP/repo"
intake "$TMP/b.md" new b-0101-two --type build --repo "$TMP/repo"
intake "$TMP/c.md" new r-0101-res --type research
for list in "b-0101-one, b-0101-two" "b-0101-one,b-0101-two"; do
  rm -rf "$D/b-0101-fan"
  intake "$TMP/b.md" new b-0101-fan --type build --repo "$TMP/repo" --after "$list"
  assert_eq 0 "$RC" "after '$list': exit 0 ($OUT)"
  assert_has "| After: b-0101-one, b-0101-two" "$(line_of b-0101-fan Repo:)" "after '$list': header"
  assert_eq "Status: queued | Now: waiting for b-0101-one, b-0101-two | Next: plan | Blocked on: b-0101-one, b-0101-two" "$(status_of b-0101-fan)" "after '$list': Status"
  assert_has "rebased onto local main" "$(cat "$D/b-0101-fan/goal.txt")" "after '$list': two build predecessors, no chain in the goal"
  assert_has "rebased onto local main (nothing pushed)" "$(body b-0101-fan "Stop point")" "after '$list': Stop point"
  assert_has "Starts after b-0101-one, b-0101-two is done. Stopping b-0101-one, b-0101-two cancels it." "$OUT" "after '$list': stop line"
  [ -f "$D/b-0101-fan/launch.sh" ] && ok "after '$list': launch.sh" || bad "after '$list': no launch.sh"
done
intake "$TMP/b.md" new b-0101-mix --type build --repo "$TMP/repo" --after "r-0101-res, b-0101-one"
assert_has "rebased onto build/b-0101-one" "$(cat "$D/b-0101-mix/goal.txt")" "after list: one build predecessor among research chains"
intake "$TMP/b.md" new b-0101-root --type build --repo "$TMP/repo" --after -
assert_eq 0 "$RC" "after -: exit 0 ($OUT)"
assert_has "| After: -" "$(line_of b-0101-root Repo:)" "after -: header"
assert_has "| Lead: | Ping:" "$(line_of b-0101-root Type:)" "after -: Lead empty"
assert_eq "Status: queued | Now: waiting for a lead slot | Next: plan | Blocked on: -" "$(status_of b-0101-root)" "after -: Status"
assert_has "rebased onto local main" "$(cat "$D/b-0101-root/goal.txt")" "after -: goal"
assert_has "$(bash "$SKILL/info-block.sh" "$D/b-0101-root")" "$OUT" "after -: the block is info-block.sh's, unchanged"
# the watcher's own rule decides the chain: a trailing / is the same repo
sed -i.bak "s#^Repo: $TMP/repo |#Repo: $TMP/repo/ |#" "$D/b-0101-one/task.md"
intake "$TMP/b.md" new b-0101-slash --type build --repo "$TMP/repo" --after b-0101-one
assert_has "rebased onto build/b-0101-one" "$(cat "$D/b-0101-slash/goal.txt")" "after: a trailing / in the predecessor's Repo is the same repo"
[ -f "$D/b-0101-root/launch.sh" ] && ok "after -: launch.sh" || bad "after -: no launch.sh"
intake "" start b-0101-root
assert_has "b-0101-root is queued: the watcher starts it once a lead slot is free" "$OUT" "after -: start leaves it to the watcher"
for wrong in "b-0101-one, b-0101-nope" "b-0101-one, ../x" "-, b-0101-one" "b-0101-bad"; do
  intake "$TMP/b.md" new b-0101-bad --type build --repo "$TMP/repo" --after "$wrong"
  assert_eq 1 "$RC" "after '$wrong': refused"
  [ ! -e "$D/b-0101-bad" ] && ok "after '$wrong': nothing written" || bad "after '$wrong': wrote b-0101-bad"
done

# a split unit: split.sh's header only
reset
mkdir -p "$D/0101-unit" "$D/0101-base" "$D/0101-res"
printf '# 0101-base base\n\nStatus: queued | Now: waiting for a lead slot\nType: build\nRepo: %s | Worktree: x | After: -\n' "$TMP/repo" > "$D/0101-base/task.md"
printf '# 0101-res res\n\nStatus: queued\nType: research\nRepo: %s | Worktree: - | After: -\n' "$TMP/repo" > "$D/0101-res/task.md"
printf '# 0101-unit Unit title\n\nStatus: queued | Now: waiting for 0101-base, 0101-res | Next: plan | Blocked on: 0101-base, 0101-res | Updated: 2026-01-01 00:00\nType: build | Iteration: 0/8 | Lead: | Ping: board | Ping-session: default | Meeting: auto | Created: 2026-01-01 00:00\nRepo: %s | Worktree: %s/0101-unit/worktree | After: 0101-base, 0101-res\n\n## Goal (the user'\''s words)\nwords $x\n\n## Inputs\n- 0101-base: build/0101-base\n' "$TMP/repo" "$D" > "$D/0101-unit/task.md"
printf '## Done when\nd\n## Done means\n| Done means | Proves | Check |\n|---|---|---|\n| w | a | `bash t.sh` |\n' > "$TMP/unit.md"
hl "$TMP/unit.md" update 0101-unit
assert_eq 0 "$RC" "split unit: exit 0 ($OUT)"
assert_eq "# 0101-unit Unit title" "$(head -1 "$D/0101-unit/task.md")" "split unit: title kept"
[ ! -e "$D/0101-unit/artifacts" ] && ok "update: an older task folder gets no artifacts/" || bad "update: made artifacts/ in an older task folder"
assert_has "Created: 2026-01-01 00:00" "$(line_of 0101-unit Type:)" "split unit: header kept"
assert_has "Ping-session: default" "$(line_of 0101-unit Type:)" "split unit: ping session kept"
assert_has "After: 0101-base, 0101-res" "$(line_of 0101-unit Repo:)" "split unit: After kept"
assert_eq "words \$x" "$(body 0101-unit "Goal (the user's words)" | grep .)" "split unit: Goal kept"
assert_eq "- 0101-base: build/0101-base" "$(body 0101-unit Inputs | grep .)" "split unit: Inputs kept"
for h in "Done when" "Done means" "Stop point" "Restart" "Resume goal" "Handoffs"; do
  if grep -qx "## $h" "$D/0101-unit/task.md"; then ok "split unit: gets ## $h"; else bad "split unit: no ## $h"; fi
done
assert_has "rebased onto build/0101-base" "$(cat "$D/0101-unit/goal.txt")" "split unit: one build predecessor among research: chain"
assert_has "Starts after 0101-base, 0101-res is done" "$OUT" "split unit: info block"
[ -f "$D/0101-unit/launch.sh" ] && ok "split unit: launch.sh" || bad "split unit: no launch.sh"
hl "" update 0101-none; assert_eq 1 "$RC" "update: no task.md refused"

# update refuses a task a lead runs
sed -i.bak 's/^Status: queued/Status: implement/' "$D/0101-unit/task.md"
before="$(cat "$D/0101-unit/task.md")"
hl "$TMP/unit.md" update 0101-unit
assert_eq 1 "$RC" "update: a running task is refused"
assert_eq "$before" "$(cat "$D/0101-unit/task.md")" "update: running task untouched"

# ---- small ones ---------------------------------------------------------------------
reset
intake "$TMP/c.md" new r-0101-a --type research
intake "" decline r-0101-a
assert_eq 0 "$RC" "decline: exit 0"
assert_eq "Status: done | Now: declined, never launched" "$(status_of r-0101-a | cut -d'|' -f1-2 | sed 's/ *$//')" "decline: Status"
for line in "paused | Now: need you: which db" "done | Now: report ready"; do
  mkdir -p "$D/r-0101-led"
  printf '# r-0101-led x\n\nStatus: %s | Next: -\nType: research | Lead: t-r-0101-led-2\n' "$line" > "$D/r-0101-led/task.md"
  intake "" decline r-0101-led
  assert_eq "1 Status: $line | Next: -" "$RC $(status_of r-0101-led)" "decline: a task that had a lead is refused ($line)"
done
intake "$TMP/c.md" new r-0101-f --type research
intake "$TMP/c.md" new r-0101-g --type research --after r-0101-f
intake "$TMP/c.md" new r-0101-h --type research --after r-0101-g
intake "$TMP/c.md" new r-0101-i --type research --after r-0101-a
intake "" cancel-chain r-0101-f
assert_eq 0 "$RC" "cancel-chain: exit 0"
for i in g h; do
  assert_eq "Status: done | Now: cancelled, r-0101-f never launched" "$(status_of r-0101-$i | cut -d'|' -f1-2 | sed 's/ *$//')" "cancel-chain: r-0101-$i cancelled"
done
assert_eq "Status: queued" "$(status_of r-0101-i | cut -d'|' -f1 | sed 's/ *$//')" "cancel-chain: another chain untouched"

# ---- launch-line ----------------------------------------------------------------------
reset
intake "" launch-line r-0101-l research
assert_eq 0 "$RC" "launch-line: exit 0"
want='HC_SESSION="$(bash '"$SKILL"'/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch --name t-r-0101-l --label task=r-0101-l --label role=lead --label type=research --cwd "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/r-0101-l" env HARLO_DELEGATE="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/r-0101-l/harness" HARLO_LEAD=t-r-0101-l GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/r-0101-l/harness/git-hooks" claude --agent lead --permission-mode auto --settings "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/r-0101-l/harness/lead-settings.json" "$(cat "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/r-0101-l/goal.txt")"'
assert_eq "$want" "$OUT" "launch-line: research line as the skill prescribed it"
intake "" launch-line b-0101-l build
want='HC_SESSION="$(bash '"$SKILL"'/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch --name t-b-0101-l --label task=b-0101-l --label role=lead --label type=build --cwd "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-0101-l/worktree" env HARLO_DELEGATE="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-0101-l/harness" HARLO_LEAD=t-b-0101-l GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-0101-l/harness/git-hooks" claude --agent lead --permission-mode auto --settings "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-0101-l/harness/lead-settings.json" --add-dir="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-0101-l" "$(cat "${DELEGATIONS_DIR:-$HOME/.harlo/delegations}/b-0101-l/goal.txt")"'
assert_eq "$want" "$OUT" "launch-line: build line as the skill prescribed it"

# ---- start ----------------------------------------------------------------------------
reset; trust_all
intake "$TMP/c.md" new r-0101-go --type research
intake "" start r-0101-go
assert_eq 0 "$RC" "start research: exit 0 ($OUT)"
assert_eq "Status: plan | Now: lead starting" "$(status_of r-0101-go | cut -d'|' -f1-2 | sed 's/ *$//')" "start: Status plan"
assert_has "--- show the user verbatim ---
Delegated r-0101-go:" "$OUT" "start: info block after the marker"
assert_not "warnings:" "$OUT" "start: no warnings"
assert_has 'leads|run --bg --no-parent --name delegation-watch bash '"$SKILL"'/delegation-watch.sh' "$(cat "$HC_LOG")" "start: watcher started in the leads session"
assert_has "leads|run --bg --outlive-parent --parent delegation-watch --name t-r-0101-go " "$(cat "$HC_LOG")" "start: lead launched in the leads session"
[ -f "$D/r-0101-go/harness/COMMIT" ] && ok "start: harness pinned" || bad "start: no pin"
argv="$(tr '\0' '\n' < "$HC_STATE/argv")"
assert_has "$(head -1 "$D/r-0101-go/goal.txt")" "$argv" "start: the goal is the last argument"
assert_has "$D/r-0101-go/harness/git-hooks" "$argv" "start: push fence in the pinned harness"
intake "" start r-0101-go
assert_eq 1 "$RC" "start: a launched task is refused"

# old watcher hint
: > "$HC_STATE/watch-default"
intake "$TMP/c.md" new r-0101-old --type research
intake "" start r-0101-old
assert_has "- an old delegation-watch" "$OUT" "old watcher: a warning"
assert_has "HC_SESSION=default hc kill delegation-watch" "$OUT" "old watcher: how to stop it"
assert_has "Ping-session:" "$OUT" "old watcher: when to stop it"

# trust
reset
intake "$TMP/c.md" new r-0101-t --type research
intake "" start r-0101-t
assert_eq 1 "$RC" "untrusted: exit 1"
assert_eq "Status: done | Now: delegations folder not trusted, never launched" "$(status_of r-0101-t | cut -d'|' -f1-2 | sed 's/ *$//')" "untrusted folder: Status"
assert_has "not trusted: " "$OUT" "untrusted: shows the lines"
assert_has "bash ~/.claude/skills/delegate/launch-checks.sh accept r-0101-t" "$OUT" "untrusted: the command for the user"
assert_has "Never run" "$OUT" "untrusted: never run it yourself"
assert_has ".claude.json" "$OUT" "untrusted: never edit claude.json"
assert_has ".mcp.json" "$OUT" "untrusted: mcp servers"
assert_not "run --bg" "$(cat "$HC_LOG")" "untrusted: nothing launched"
printf '{"projects":{"%s":{"hasTrustDialogAccepted":true}}}\n' "$D" > "$HOME/.claude.json"
intake "$TMP/b.md" new b-0101-t --type build --repo "$TMP/repo"
intake "" start b-0101-t
assert_eq "Status: done | Now: repo not trusted, never launched" "$(status_of b-0101-t | cut -d'|' -f1-2 | sed 's/ *$//')" "untrusted repo: Status"
hl "$TMP/b.md" new 0101-t --type build --repo "$TMP/repo"
hl "" start 0101-t
assert_eq "Status: paused | Now: can't launch: repo not trusted | Next: run: bash ~/.claude/skills/delegate/launch-checks.sh accept 0101-t, then retry" "$(status_of 0101-t | cut -d'|' -f1-3 | sed 's/ *$//')" "headless untrusted: paused"
# retry after trusting
trust_all
hl "" start 0101-t
assert_eq 0 "$RC" "retry of a can't launch task starts it ($OUT)"
assert_eq "Status: plan" "$(status_of 0101-t | cut -d'|' -f1 | sed 's/ *$//')" "retry: plan"

# worktree, setup
reset; trust_all
printf '## Worktree setup\n- setup: echo hi "$HARLO_WORKTREE" > made.txt\n' > "$TMP/repo/CLAUDE.md"
mkdir -p "$TMP/repo/.claude/agents"
printf '{"permissions":{"deny":["Bash(git:*)"]},"hooks":{"Stop":[{"x":1}]}}\n' > "$TMP/repo/.claude/settings.json"
printf -- '---\nname: reviewer\n---\n' > "$TMP/repo/.claude/agents/mine.md"
git -C "$TMP/repo" add -A && git -C "$TMP/repo" commit -q -m setup
echo 99 > "$TMP/repo/.nvmrc"
intake "$TMP/b.md" new b-0101-w --type build --repo "$TMP/repo"
intake "" start b-0101-w
assert_eq 0 "$RC" "start build: exit 0 ($OUT)"
assert_eq build/b-0101-w "$(git -C "$D/b-0101-w/worktree" rev-parse --abbrev-ref HEAD)" "start build: worktree on build/<id>"
assert_eq "hi $D/b-0101-w/worktree" "$(cat "$D/b-0101-w/worktree/made.txt")" "start build: repo setup ran in the worktree"
assert_has '- Intake: setup: ok (echo hi "$HARLO_WORKTREE" > made.txt)' "$(body b-0101-w "Decisions I made")" "start build: setup line recorded"
warn="$(printf '%s\n' "$OUT" | sed -n '/^warnings:/,/^--- show/p')"
assert_has "Bash(git:*)" "$warn" "scan: deny entries"
assert_has '"x":1' "$warn" "scan: Stop hooks"
assert_has "reviewer" "$warn" "scan: shadowing agent"
assert_has "no installed Node matches 99" "$warn" "scan: node-path warning"
assert_has "type=build" "$(cat "$HC_LOG")" "start build: build lead launched"
assert_has "--add-dir=$D/b-0101-w" "$(cat "$HC_LOG")" "start build: add-dir"

# the worktree of a retry is reused; --base; --setup when the repo declares none
reset; trust_all
git -C "$TMP/repo" branch side && git -C "$TMP/repo" commit -q --allow-empty -m later
intake "$TMP/b.md" new b-0101-b --type build --repo "$TMP/repo"
intake "" start b-0101-b --base side --setup 'echo "set up $((1+1))" > s.txt; echo logged'
assert_eq 0 "$RC" "start --base --setup: exit 0 ($OUT)"
assert_eq "$(git -C "$TMP/repo" rev-parse side)" "$(git -C "$D/b-0101-b/worktree" rev-parse HEAD)" "--base: worktree starts from it"
assert_eq "set up 2" "$(cat "$D/b-0101-b/worktree/s.txt")" "--setup: ran in the worktree"
assert_has logged "$(cat "$D/b-0101-b/setup.log")" "--setup: logged to setup.log"
assert_has "- Intake: setup: ok (" "$(body b-0101-b "Decisions I made")" "--setup: recorded"
sed -i.bak 's/^Status: plan.*/Status: done | Now: worktree setup failed, never launched/' "$D/b-0101-b/task.md"
intake "" start b-0101-b
assert_eq 0 "$RC" "retry: reuses its own worktree ($OUT)"
assert_not "setup: none" "$(body b-0101-b "Decisions I made")" "retry: a setup recorded ok is not run again"

# a setup gets a call of its own, so its time limit fits the Bash tool's
reset; trust_all
intake "$TMP/b.md" new b-0101-o --type build --repo "$TMP/repo"
intake "" start b-0101-o --only-setup --setup 'echo ran >> n.txt'
assert_eq 0 "$RC" "--only-setup: exit 0 ($OUT)"
assert_eq "Status: launching" "$(status_of b-0101-o | cut -d'|' -f1 | sed 's/ *$//')" "--only-setup: still launching"
assert_not "run --bg" "$(cat "$HC_LOG")" "--only-setup: nothing launched"
intake "" start b-0101-o
assert_eq 0 "$RC" "after --only-setup: launched ($OUT)"
assert_eq ran "$(cat "$D/b-0101-o/worktree/n.txt")" "after --only-setup: the setup ran once"
mkdir -p "$TMP/repo/.claude"; echo '{ // not json' > "$TMP/repo/.claude/settings.local.json"
: > "$HC_STATE/watch-default"
intake "$TMP/b.md" new b-0101-n --type build --repo "$TMP/repo"
intake "" start b-0101-n
assert_has "- Intake: setup: none" "$(body b-0101-n "Decisions I made")" "setup: none recorded"
assert_has "settings.local.json: not valid JSON" "$OUT" "scan: a settings file jq cannot read is named"
rm "$TMP/repo/.claude/settings.local.json"

# declined after its worktree was made: cleaned up; a retry brings the checkout back from the branch and sets it up again
reset; trust_all
intake "$TMP/b.md" new b-0101-r --type build --repo "$TMP/repo"
intake "" start b-0101-r --only-setup --setup "echo ran >> '$TMP/setups'"
rm -f "$TMP/setups.first"; mv "$TMP/setups" "$TMP/setups.first"
git -C "$D/b-0101-r/worktree" commit -q --allow-empty -m kept-work
echo x > "$D/b-0101-r/tmp/note"
intake "" decline b-0101-r
assert_eq "0 declined: b-0101-r" "$RC $OUT" "decline with a worktree: exit 0, nothing left"
assert_eq "no no" "$([ -d "$D/b-0101-r/worktree" ] || echo no) $([ -d "$D/b-0101-r/tmp" ] || echo no)" "decline: worktree and tmp/ are removed"
sed -i.bak 's/^Status: done.*/Status: launching | Now: x/' "$D/b-0101-r/task.md"
intake "" start b-0101-r --setup "echo ran >> '$TMP/setups'"
assert_eq 0 "$RC" "start after a cleanup: exit 0 ($OUT)"
assert_eq kept-work "$(git -C "$D/b-0101-r/worktree" log -1 --format=%s 2>/dev/null)" "start after a cleanup: the checkout comes back from the branch"
assert_eq ran "$(cat "$TMP/setups" 2>/dev/null)" "start after a cleanup: the new checkout is set up again"

# setup failures
reset; trust_all
intake "$TMP/b.md" new b-0101-s --type build --repo "$TMP/repo"
intake "$TMP/b.md" new b-0101-s2 --type build --repo "$TMP/repo" --after b-0101-s
intake "" start b-0101-s --setup 'echo broken-thing >&2; exit 3'
assert_eq 1 "$RC" "setup fails: exit 1"
assert_eq "Status: done | Now: worktree setup failed, never launched" "$(status_of b-0101-s | cut -d'|' -f1-2 | sed 's/ *$//')" "setup fails: Status"
assert_has "setup: failed (exit 3" "$OUT" "setup fails: the line"
assert_has "broken-thing" "$OUT" "setup fails: the output"
assert_has "$D/b-0101-s/setup.log" "$OUT" "setup fails: names the log"
assert_has "/delegate again" "$OUT" "setup fails: what to tell the user"
assert_has "intake.sh cancel-chain b-0101-s" "$OUT" "setup fails: the queued chain"
assert_not "--name t-b-0101-s " "$(cat "$HC_LOG")" "setup fails: nothing launched"
printf '## Worktree setup\n- setup: exit 4\n' > "$TMP/repo/CLAUDE.md"; git -C "$TMP/repo" add -A; git -C "$TMP/repo" commit -q -m s
hl "$TMP/b.md" new 0101-s --type build --repo "$TMP/repo"
hl "" start 0101-s
assert_eq "Status: paused | Now: can't launch: worktree setup failed | Next: fix the repo's setup, then retry" "$(status_of 0101-s | cut -d'|' -f1-3 | sed 's/ *$//')" "headless setup fails: paused"

# origin fetch fails
reset; trust_all
git -C "$TMP/repo" remote add origin "$TMP/no-such-origin.git"
intake "$TMP/b.md" new b-0101-o --type build --repo "$TMP/repo"
intake "" start b-0101-o
assert_eq 1 "$RC" "origin: exit 1"
assert_eq "Status: done | Now: origin not fetched, never launched" "$(status_of b-0101-o | cut -d'|' -f1-2 | sed 's/ *$//')" "origin: Status"
assert_has "git fetch origin main failed" "$OUT" "origin: script output"
[ ! -e "$D/b-0101-o/worktree" ] && ok "origin: no worktree" || bad "origin: worktree made"
hl "$TMP/b.md" new 0101-o --type build --repo "$TMP/repo"
hl "" start 0101-o
case "$(status_of 0101-o)" in "Status: paused | Now: can't launch: origin not fetched: "?*" | Next: "*"then retry"*) ok "headless origin: paused with git's error" ;; *) bad "headless origin: $(status_of 0101-o)" ;; esac
assert_eq 1 "$(grep -c '^Status:' "$D/0101-o/task.md")" "headless origin: one Status line"

# watcher will not start; hc run fails; lead at a dialog; lead exited
reset; trust_all
intake "$TMP/c.md" new r-0101-nw --type research
OUT="$(HC_FAIL_WATCH=1 bash "$SKILL/intake.sh" start r-0101-nw 2>&1)"; RC=$?
assert_eq 1 "$RC" "watcher down: exit 1"
assert_has "hc: no daemon" "$OUT" "watcher down: hc's error"
assert_has "delegation-watch.sh" "$OUT" "watcher down: the retry lines"
assert_has "--name t-r-0101-nw " "$OUT" "watcher down: the launch line"
assert_eq "Status: launching" "$(status_of r-0101-nw | cut -d'|' -f1 | sed 's/ *$//')" "watcher down: stays launching"
assert_not "--name t-r-0101-nw " "$(cat "$HC_LOG")" "watcher down: nothing launched"
OUT="$(HC_FAIL_RUN=1 bash "$SKILL/intake.sh" start r-0101-nw 2>&1)"; RC=$?
assert_eq 1 "$RC" "hc run fails: exit 1"
assert_has "hc: name taken" "$OUT" "hc run fails: hc's error"
assert_has "pin.sh" "$OUT" "hc run fails: the pin line"
assert_has "--name t-r-0101-nw " "$OUT" "hc run fails: the launch line"
assert_eq "Status: launching" "$(status_of r-0101-nw | cut -d'|' -f1 | sed 's/ *$//')" "hc run fails: stays launching"
OUT="$(LEAD_PROG=blocked bash "$SKILL/intake.sh" start r-0101-nw 2>&1)"; RC=$?
assert_eq 1 "$RC" "dialog: exit 1"
assert_has "SCREEN: trust this folder?" "$OUT" "dialog: the screen"
assert_has "answer there with: harlo lead attach r-0101-nw" "$OUT" "dialog: how to attach"
assert_not "hc attach" "$OUT" "dialog: no hc attach line"
assert_has "Never answer" "$OUT" "dialog: do not touch it"
assert_not "--name t-r-0101-nw " "$OUT" "dialog: no retry lines"
intake "$TMP/c.md" new r-0101-ex --type research
OUT="$(LEAD_STATE=finished LEAD_PROG= bash "$SKILL/intake.sh" start r-0101-ex 2>&1)"; RC=$?
assert_eq 1 "$RC" "exited: exit 1"
assert_has "terminal finished" "$OUT" "exited: script output"
assert_has "--name t-r-0101-ex " "$OUT" "exited: retry lines"

# several ids, a queued one among them
reset; trust_all
intake "$TMP/c.md" new r-0101-p --type research
intake "$TMP/c.md" new r-0101-q --type research
intake "$TMP/c.md" new r-0101-r --type research --after r-0101-p
intake "" start r-0101-p r-0101-q r-0101-r
assert_eq 0 "$RC" "several: exit 0 ($OUT)"
assert_has "Delegated r-0101-p:" "$OUT" "several: first block"
assert_has "Delegated r-0101-q:" "$OUT" "several: second block"
assert_has "r-0101-r is queued" "$OUT" "several: queued one is left to the watcher"
assert_not "--name t-r-0101-r " "$(cat "$HC_LOG")" "several: queued one not launched"
assert_eq 1 "$(grep -c 'run --bg --no-parent --name delegation-watch' "$HC_LOG")" "several: the watcher is started once"

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
