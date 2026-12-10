#!/bin/bash
#
# test-board.sh — pure unit tests for board.sh (no hc, no task files needed).
# Sources the board (main does not run when sourced) and asserts the column
# mapping, the card states, the age text, the wrapping, one card and the
# whole board at a given width. Exits non-zero on any failure.

set -u
cd "$(dirname "$0")" || exit 1
. ./board.sh || { echo "cannot source board.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }

assert_eq() {
  local expected="$1" got="$2" desc="$3"
  if [ "$got" = "$expected" ]; then ok "$desc (=$got)"; else bad "$desc: expected '$expected' got '$got'"; fi
}

# Assert no line of <text> is visibly wider than <width>. Args: <width> <text> <desc>
assert_fits() {
  local width="$1" text="$2" desc="$3" line widest=0 n
  while IFS= read -r line; do
    n="$(vis_len "$line")"
    [ "$n" -le "$widest" ] || widest="$n"
  done <<< "$text"
  if [ "$widest" -le "$width" ]; then ok "$desc (widest $widest <= $width)"; else bad "$desc: widest line $widest > $width"; fi
}

assert_match() {   # <extended regex> <text> <desc>
  if printf '%s\n' "$2" | grep -qE -- "$1"; then ok "$3"; else bad "$3: /$1/ not in output"; fi
}

assert_has() {
  local needle="$1" text="$2" desc="$3"
  case "$text" in *"$needle"*) ok "$desc" ;; *) bad "$desc: '$needle' not in output" ;; esac
}

assert_lacks() {
  local needle="$1" text="$2" desc="$3"
  case "$text" in *"$needle"*) bad "$desc: '$needle' found in output" ;; *) ok "$desc" ;; esac
}

US=$'\x1f'
# ---- vis_len: SGR codes do not count ---------------------------------------------------
assert_eq 5  "$(vis_len 'hello')"                              "vis_len: plain text"
assert_eq 0  "$(vis_len '')"                                   "vis_len: empty"
assert_eq 5  "$(vis_len $'\033[2mhello\033[0m')"               "vis_len: dim wrap"
assert_eq 3  "$(vis_len $'a\033[1;31mb\033[mc')"               "vis_len: 1;31m and bare m"
assert_eq 2  "$(vis_len '⚠ ')"                                 "vis_len: unicode counts characters"
assert_eq 4  "$(vis_len $'\033[33m⚠\033[0m ab')"               "vis_len: unicode inside colour"
assert_eq 7  "$(vis_len $'ab\033[Kcd')"                        "vis_len: non-SGR escape stays, as sed kept it"
assert_eq 3  "$(vis_len $'a\033[')"                            "vis_len: unterminated ESC [ stays"
assert_eq 4  "$(vis_len $'\033[31mab\033[0m\033[2mcd\033[0m')" "vis_len: adjacent codes"
for t in 'plain' $'\033[2mdim\033[0m x' $'a\033[1;31mb\033[mc' $'\033[7;mq\033[m' $'x\033[31' $'\033[3\033[0mz' '⚠ ✓'; do
  want="$(printf '%s' "$t" | sed "s/$(printf '\033')\[[0-9;]*m//g")"
  assert_eq "${#want}" "$(vis_len "$t")" "vis_len: same as the sed it replaced"
done
vis_len_into N $'\033[2mabc\033[0m'
assert_eq 3 "$N" "vis_len_into sets the variable"

# ---- lead lookup: one hc ls per session per frame ------------------------------------------
STUB_DIR="$(mktemp -d)"
cat > "$STUB_DIR/hc" <<'STUB'
#!/bin/bash
[ "$1" = ls ] && [ "$2" = --json ] || exit 3
# the default session holds one legacy lead; every other session is the leads session
if [ "${HC_SESSION:-}" = default ] && [ -z "${STUB_HC:-}" ]; then
  echo '{"terminals":[{"name":"t-legacy","state":"live","status":"idle"}]}'; exit 0
fi
case "${STUB_HC:-}" in
  fail)    exit 1 ;;
  invalid) echo 'not json' ;;
  partial) echo '{"terminals":[{"name":"t-a","state":"live"}'; exit 1 ;;
  *)       echo '{"terminals":[{"name":"t-live1","state":"live","status":"working","machine":"mbp"},{"name":"t-fin","state":"finished"},{"state":"live","address":"t9"},{"name":null,"state":"live"},{"name":"t-live2","state":"live"}]}' ;;
esac
STUB
chmod +x "$STUB_DIR/hc"
FS=$'\x1f'
LIVE="$(PATH="$STUB_DIR:$PATH" live_lead_info)"
assert_eq "t-live1|t-live2|t-legacy" "$(printf '%s\n' "$LIVE" | cut -d "$FS" -f1 | paste -sd'|' -)" "live_lead_info: leads session then default session (legacy leads), live named terminals only, null and missing names skipped"
assert_eq "t-live1${FS}leads${FS}working${FS}mbp" "$(printf '%s\n' "$LIVE" | sed -n 1p)" "live_lead_info: name, session, hc status and machine from the one hc ls"
assert_eq "t-live2${FS}leads${FS}${FS}" "$(printf '%s\n' "$LIVE" | sed -n 2p)" "live_lead_info: absent status and machine are empty"
assert_eq "t-legacy${FS}default${FS}idle${FS}" "$(printf '%s\n' "$LIVE" | sed -n 3p)" "live_lead_info: default session lines carry session default"
for mode in fail invalid partial; do
  assert_eq "" "$(STUB_HC=$mode PATH="$STUB_DIR:$PATH" live_lead_info)" "live_lead_info: hc $mode -> empty list"
done
lead_info_into S "$LIVE" t-live1;  assert_eq "leads${FS}working${FS}mbp" "$S" "lead lookup: live name gives session, status, machine"
lead_info_into S "$LIVE" t-live2;  assert_eq "leads${FS}${FS}" "$S" "lead lookup: a name in the middle of the list"
lead_info_into S "$LIVE" t-legacy; assert_eq "default${FS}idle${FS}" "$S" "lead lookup: last name in the list"
lead_info_into S "$LIVE" t-fin;    assert_eq "" "$S" "lead lookup: finished terminal is gone"
lead_info_into S "$LIVE" t-nope;   assert_eq "" "$S" "lead lookup: missing name is gone"
lead_info_into S "$LIVE" '';       assert_eq "" "$S" "lead lookup: empty name is gone"
lead_info_into S "$LIVE" t-live;   assert_eq "" "$S" "lead lookup: a prefix of a name is gone"
lead_info_into S "$LIVE" 't-*';    assert_eq "" "$S" "lead lookup: glob chars are literal"
lead_info_into S '' t-live1;       assert_eq "" "$S" "lead lookup: empty list is gone"
rm -rf "$STUB_DIR"

# ---- task_rows equals the single-task parsers, per fixture -------------------------------
for dir in fixtures/board/*/; do
  [ -f "$dir/task.md" ] || continue
  id="$(basename "$dir")"
  task="$(cat "$dir/task.md")"
  sline="$(printf '%s\n' "$task" | status_line)"
  paused_q="$(printf '%s\n' "$task" | open_question)"
  paused_rec="$(printf '%s\n' "$task" | open_rec)"
  want="$id$US$(printf '%s\n' "$task" | title_of)$US$(printf '%s\n' "$task" | header_field Type)$US$(printf '%s\n' "$task" | header_field Lead)$US$(status_word "$sline")$US$(printf '%s\n' "$sline" | status_value Updated)$US$(printf '%s\n' "$sline" | status_value Now)$US$paused_q$US$paused_rec"
  got="$(task_rows '0000-00-00 00:00' "$dir/task.md")"
  assert_eq "$want" "$got" "task_rows == single parsers: $id"
done

# ---- column_of: phase word, minutes since Updated, type, Now -> column --------------------
assert_eq plan     "$(column_of phase=plan age=5)"      "plan -> Plan"
for w in research meeting report implement execute commit; do
  assert_eq doing "$(column_of phase="$w" age=5)" "$w -> Doing"
done
for w in verify check review; do
  assert_eq checking "$(column_of phase="$w" age=5)" "$w -> Checking"
done
assert_eq plan     "$(column_of phase=queued age=5)"    "queued -> Plan"
assert_eq needs  "$(column_of phase=paused age=5)"       "paused -> Needs you"
assert_eq doing  "$(column_of phase=whatever age=5)"     "unknown word -> Doing"
assert_eq doing  "$(column_of phase='' age='')"          "no Status -> Doing"
assert_eq done   "$(column_of phase=done age=5 now=stopped)"         "done just now -> Done"
assert_eq done   "$(column_of phase=done age=4319 now=stopped)"      "done 3 days minus 1 min ago -> Done"
assert_eq hidden "$(column_of phase=done age=4320 now=stopped)"      "done 3 days ago -> hidden"
assert_eq hidden "$(column_of phase=done age=20000 now=stopped)"     "done older -> hidden"
assert_eq hidden "$(column_of phase=done age= now=stopped)"        "done, no Updated -> hidden"
# launching sits in Plan; a done build that was not stopped or never launched waits in Needs you, whatever its age
assert_eq plan    "$(column_of phase=launching age=5)"                           "launching -> Plan"
assert_eq plan    "$(column_of phase=launching age=500)"                         "launching, stuck -> Plan"
assert_eq needs   "$(column_of phase=done age=5 type=build now='committed abc')" "done build -> Needs you"
assert_eq needs   "$(column_of phase=done age=20000 type=build now='committed abc')" "done build 14 days old -> still Needs you"
assert_eq needs   "$(column_of phase=done age= type=build now='committed abc')" "done build, no Updated -> Needs you"
assert_eq needs   "$(column_of phase=done age=5 now='committed abc')"           "done, no type -> build, Needs you"
assert_eq done    "$(column_of phase=done age=5 type=build now='stopped by him')" "done build, Now stopped -> Done"
assert_eq done    "$(column_of phase=done age=5 type=build now='declined, never launched')" "done build, declined never launched -> Done"
assert_eq done    "$(column_of phase=done age=5 type=build now='cancelled, b-1 never launched')" "done build, never launched -> Done"
assert_eq hidden  "$(column_of phase=done age=4320 type=build now='stopped by him')" "done build, stopped, 3 days -> hidden"
assert_eq hidden  "$(column_of phase=done age=4320 type=build now='never launched')" "done build, never launched, 3 days -> hidden"
assert_eq done    "$(column_of phase=done age=5 type=research now='report ready')" "done research -> Done"
assert_eq hidden  "$(column_of phase=done age=4320 type=research now='report ready')" "done research, 3 days -> hidden"
assert_eq done    "$(column_of phase=landed age=5 type=build)"                   "landed -> Done"
assert_eq done    "$(column_of phase=landed age=4319 type=build)"                "landed 3 days minus 1 min -> Done"
assert_eq hidden  "$(column_of phase=landed age=4320 type=build)"                "landed 3 days -> hidden"
assert_eq hidden  "$(column_of phase=landed age= type=build)"                    "landed, no Updated -> hidden"
assert_eq needs   "$(column_of phase=landing age=5 type=build)"                  "landing -> Needs you"
assert_eq needs   "$(column_of phase=landing age=20000 type=build)"              "landing 14 days old -> still Needs you"
assert_eq needs   "$(column_of phase=landing age= type=build)"                   "landing, no Updated -> Needs you"

# ---- state_of: one test per state: rank, sign, text (and the colour a card gives it) ---------
CE=$'\033'
state_card() {   # print row 1 of a card in the given state (no Now text, no age), colours kept
  local st
  state_of_into st "$@"
  render_card width=60 title=T type=build state="$st" path=p | sed -n 1p
}
expect_state() {   # <name> <rank> <sign> <text> <row 1 text> <color code> key=value... (state_of args)
  local name="$1" rank="$2" sign="$3" text="$4" row="$5" color="$6"
  shift 6
  assert_eq "$rank$FS$sign$FS$text" "$(state_of "$@")" "state $name: rank, sign and text"
  assert_eq "${CE}[${color}m$sign $row${CE}[0m" "$(state_card "$@")" "state $name: row 1 shows the sign and text in colour $color"
}
expect_state dead         0 "✖" "dead → restart from task.md"           "→ restart from task.md"           31 phase=implement lead=gone age=5
expect_state crashed      0 "!" "crashed → read screen, restart"       "→ read screen, restart"           31 phase=implement lead=live hc=error age=5
expect_state needs-you    1 "?" "needs you → answer the ping"          "→ answer the ping"                35 phase=paused lead=gone age=5
expect_state prompt       1 "⊘" "prompt → attach, answer it"           "→ attach, answer it"              35 phase=implement lead=live hc=blocked age=5
expect_state stopped-idle 2 "■" "stopped → read screen, nudge"         "stopped → read screen, nudge"     33 phase=implement lead=live hc=idle age=5
expect_state stopped-done 2 "■" "stopped → read screen, nudge"         "stopped → read screen, nudge"     33 phase=verify lead=live hc=done age=5
expect_state no-progress  2 "⧗" "no progress 30m → read screen"        "no progress 30m → read screen"    33 phase=implement lead=live hc=working age=31
expect_state working      3 "▶" "working"                              "working"                          32 phase=implement lead=live hc=working age=30
expect_state queued       4 "·" "queued → starts after b-1-first"      "starts after b-1-first"           2  phase=queued lead=gone pred=b-1-first
expect_state done-research 4 "✓" "done → read the report"              "→ read the report"                2  phase=done lead=gone type=research age=5
assert_eq "0${FS}✖${FS}dead → restart from task.md" "$(state_of phase=implement lead=gone hc=working age=1)" "state: gone lead is dead whatever its hc status"
assert_eq "4${FS}✗${FS}stopped" "$(state_of phase=done lead=gone hc=error now=stopped)" "state: done wins over everything"
assert_eq "4${FS}·${FS}queued → starts after its predecessor" "$(state_of phase=queued lead=gone)" "state: queued without After: still reads"
assert_eq "2${FS}⧗${FS}no progress 45m → read screen" "$(STALE_MIN=45 state_of phase=implement lead=live hc=working age=46)" "state: STALE_MIN sets the no-progress limit and its text"
# a launching card shows its state text on row 1 even with a Now
LC="$(render_card width=40 title=T type=build age=5m now='creating the worktree' path=p state="4${FS}…${FS}setting up")"
assert_eq "${CE}[2m… setting up 5m${CE}[0m" "$(printf '%s\n' "$LC" | sed -n 1p | sed 's/  *5m/ 5m/')" "card: launching row 1 is … setting up (dim), not Now"
LC="$(render_card width=40 title=T type=build age=20m now='creating the worktree' path=p state="2${FS}⧗${FS}setup stuck → check /delegate")"
assert_eq "${CE}[33m⧗ setup stuck → check /delegate 20m${CE}[0m" "$(printf '%s\n' "$LC" | sed -n 1p | sed 's/  *20m/ 20m/')" "card: stuck launching row 1 is ⧗ setup stuck → check /delegate (yellow), not Now"
# launching, landed, done builds that wait for landing
expect_state launching       4 "…" "setting up"                          "setting up"                       2  phase=launching lead=gone age=5
expect_state launching-15m   4 "…" "setting up"                          "setting up"                       2  phase=launching lead=gone age=15
expect_state launching-stuck 2 "⧗" "setup stuck → check /delegate"       "setup stuck → check /delegate"    33 phase=launching lead=gone age=16
expect_state landed          4 "✓" "landed"                              "landed"                           2  phase=landed lead=gone type=build age=5
expect_state done-land       1 "✓" "done → land: ask your session"      "→ land: ask your session"         35 phase=done lead=gone type=build now="committed abc" age=5
expect_state landing         1 "✓" "landing → land: rerun to finish"    "→ land: rerun to finish"          35 phase=landing lead=gone type=build age=5
expect_state done-stopped    4 "✗" "stopped by him"                      "stopped by him"                       2  phase=done lead=gone type=build now="stopped by him" age=5
expect_state done-declined   4 "✗" "declined"                            "declined"                         2  phase=done lead=gone type=build now="declined, never launched" age=5
expect_state done-untrusted  4 "✗" "repo not trusted"                    "repo not trusted"                 2  phase=done lead=gone type=build now="repo not trusted, never launched" age=5
expect_state done-cancelled  4 "✗" "cancelled"                           "cancelled"                        2  phase=done lead=gone type=build now="cancelled, b-1 never launched" age=5
# row 1 of a rendered ✗ card keeps the state text whatever Now says; row 3 is still the type
card="$(render_card width=40 title=T type=build now='stopped by him' path=p state="4${FS}✗${FS}stopped")"
assert_eq "${CE}[2m✗ stopped${CE}[0m" "$(printf '%s\n' "$card" | sed -n 1p)" "card: a done build with nothing to land shows ✗ <short status>, not the full Now"
assert_eq "${CE}[38;5;244mbuild${CE}[0m" "$(printf '%s\n' "$card" | sed -n 3p)" "card: that card's row 3 is still the type"
expect_state done-research-now 4 "✓" "done → read the report"            "→ read the report"                2  phase=done lead=gone type=research now="committed abc" age=5
assert_eq "1${FS}✓${FS}done → land: ask your session" "$(state_of phase=done lead=live hc=working type=build now=x)" "state: a launching-free done build waits for landing whatever the lead"
assert_eq "1${FS}✓${FS}landing → land: rerun to finish" "$(state_of phase=landing lead=live hc=error type=build age=1)" "state: landing is never judged by its lead"
assert_eq "4${FS}…${FS}setting up" "$(state_of phase=launching lead=live hc=error age=1)" "state: launching is never judged by its lead"
assert_eq "2${FS}⧗${FS}setup stuck → check /delegate" "$(LAUNCH_STALE_MIN=5 state_of phase=launching lead=gone age=6)" "state: LAUNCH_STALE_MIN sets the stuck limit"
color_of_into C 4
assert_eq "${CE}[2m" "$C" "color: dim is SGR 2"
card="$(USE_COLOR=no render_card width=40 title=T type=build age=1m state="0${FS}✖${FS}dead → restart from task.md" path=m/l)"
assert_lacks "$CE" "$card" "render_card: USE_COLOR=no has no ANSI escape"
assert_has "✖ → restart from task.md 1m" "$card" "render_card: USE_COLOR=no keeps sign, text and age"
card="$(render_card width=9 title=T type=build age=1m state="0${FS}✖${FS}dead → restart from task.md" path=p)"
assert_fits 9 "$card" "render_card: a long status line is cut to the column"

# ---- fmt_age -----------------------------------------------------------------------
assert_eq 12m "$(fmt_age 12)"    "age 12 min"
assert_eq 59m "$(fmt_age 59)"    "age 59 min"
assert_eq 3h  "$(fmt_age 200)"   "age 200 min -> 3h"
assert_eq 2d  "$(fmt_age 3000)"  "age 3000 min -> 2d"

# ---- row 1 time: <age> (<total>) ---------------------------------------------------
fmt_time_into T 12 125;  assert_eq "12m (2h05)" "$T" "fmt_time: one-unit age, two-unit total"
fmt_time_into T 12 3000; assert_eq "12m (2d2h)" "$T" "fmt_time: total in days and hours"
fmt_time_into T 12 45;   assert_eq "12m (45m)" "$T" "fmt_time: total under an hour"
fmt_time_into T 12 120;  assert_eq "12m (2h00)" "$T" "fmt_time: full hours keep the zero-padded minutes"
fmt_time_into T 12 1620; assert_eq "12m (1d3h)" "$T" "fmt_time: one day and three hours"
fmt_time_into T 12 "";   assert_eq "12m" "$T" "fmt_time: unknown total shows the age alone"
minutes_between_into T 1000 $((1000 + 125 * 60 + 59)); assert_eq 125 "$T" "minutes_between: whole minutes"
minutes_between_into T "" 1000; assert_eq "" "$T" "minutes_between: unknown start -> empty"
minutes_between_into T 2000 1000; assert_eq "" "$T" "minutes_between: start after end -> empty"
card="$(render_card width=30 title=T type=build age='12m (2h05)' now='implement' path=p state="1${FS}▶${FS}working")"
assert_eq "▶ implement         12m (2h05)" "$(printf '%s' "$card" | head -1 | sed "s/$CE\\[[0-9;]*m//g")" "render_card: <age> (<total>) is right-aligned"
assert_eq '?' "$(fmt_age '')"    "no Updated -> ?"

# ---- wrap_text ----------------------------------------------------------------------
wrapped="$(wrap_text 10 'one two three four five six')"
assert_eq "one two" "$(printf '%s\n' "$wrapped" | sed -n 1p)" "wrap: first line"
assert_fits 10 "$wrapped" "wrap: no line wider than 10"
wrapped="$(wrap_text 5 'abcdefghijklmnop xy')"
assert_fits 5 "$wrapped" "wrap: a word longer than the width is split"
assert_eq 4 "$(printf '%s\n' "$wrapped" | wc -l | tr -d ' ')" "wrap: long word split into 3 + 1 line"
assert_eq '' "$(wrap_text 10 '')" "wrap: empty text -> nothing"

# ---- task.md parsers ----------------------------------------------------------------
TASK_FIXTURE='# b-1206-kanban-board Kanban board for delegated tasks

Status: paused | Now: waiting on his call | Next: x | Blocked on: - | Updated: 2026-12-06 14:51
Type: build | Iteration: 0/8 | Lead: t-b-1206-kanban-board | Ping: t4q

## Open questions (need you)
1. Q: Ship the board as default? rec: yes, it is small.

## Polish skipped (why)
Q: not this one rec: nope'
assert_eq "Kanban board for delegated tasks" "$(printf '%s\n' "$TASK_FIXTURE" | title_of)" "title_of drops # and the id"
assert_eq "waiting on his call" "$(printf '%s\n' "$TASK_FIXTURE" | status_line | status_value Now)" "status_value Now"
assert_eq "2026-12-06 14:51" "$(printf '%s\n' "$TASK_FIXTURE" | status_line | status_value Updated)" "status_value Updated"
assert_eq "Ship the board as default?" "$(printf '%s\n' "$TASK_FIXTURE" | open_question)" "open_question stays inside its section"
assert_eq "yes, it is small." "$(printf '%s\n' "$TASK_FIXTURE" | open_rec)" "open_rec"
assert_eq "" "$(printf '# x y\n' | open_question)" "no open questions section -> empty"
SCOPED_FIXTURE="$TASK_FIXTURE
## Scoped checks
- `echo Q: nope rec: no` — fixture line
"
assert_eq "Ship the board as default?" "$(printf '%s\n' "$SCOPED_FIXTURE" | open_question)" "open_question ignores a ## Scoped checks section"

# ---- render_card: exactly 4 rows: step, title, type, path -------------------------------------
row() { printf '%s\n' "$1" | sed -n "${2}p"; }   # <card> <row number>
WORKING="3${FS}▶${FS}working"
card="$(render_card width=30 title='Short title' type=build age=12m now='implement step 2' path=mbp/t-x state="$WORKING")"
assert_eq 4 "$(printf '%s\n' "$card" | wc -l | tr -d ' ')" "card: exactly 4 rows"
assert_eq "${CE}[32m$(pad_to '▶ implement step 2' 26) 12m${CE}[0m" "$(row "$card" 1)" "card row 1: working shows its Now in green, the age right-aligned at the width"
assert_eq "Short title" "$(row "$card" 2)" "card row 2: the title, normal text"
assert_eq "${CE}[38;5;244mbuild${CE}[0m" "$(row "$card" 3)" "card row 3: the type in 256-colour grey 244"
assert_eq "${CE}[2mmbp/t-x${CE}[0m" "$(row "$card" 4)" "card row 4: <machine>/<lead> in dim"
assert_eq 30 "$(vis_len "$(row "$card" 1)")" "card row 1: text and age fill the column width"
assert_lacks "live" "$card" "card: no live text"
assert_lacks "gone" "$card" "card: no gone text"
card="$(render_card width=20 title=T type=build age=12m now='a very long now text that cannot fit' path=p state="$WORKING")"
assert_eq "${CE}[32m▶ a very long n… 12m${CE}[0m" "$(row "$card" 1)" "card row 1: a long Now is cut and ends in …, the age stays"
assert_eq 20 "$(vis_len "$(row "$card" 1)")" "card row 1: the cut line fills the column width"
card="$(render_card width=30 title=T type=build age=1m now='' path=p state="$WORKING")"
assert_has "▶ working" "$(row "$card" 1)" "card row 1: an empty Now falls back to the state text"
card="$(render_card width=40 title=T type=build age=1m now='waiting on his call' path=p state="1${FS}?${FS}needs you → answer the ping")"
assert_has "? → answer the ping" "$(row "$card" 1)" "card row 1: paused shows → next action, not the Now text"
assert_lacks "waiting" "$card" "card row 1: paused hides the Now text"
card="$(render_card width=40 title=T type=build age=2d now='finished the work' path=p state="4${FS}✓${FS}done → land: ask your session")"
assert_has "✓ → land: ask your session" "$(row "$card" 1)" "card row 1: done shows → next action"
assert_has " 2d" "$(row "$card" 1)" "card row 1: done shows its age"
card="$(render_card width=40 title=T type=build age=1m now='x' path=p state="2${FS}■${FS}stopped → read screen, nudge")"
assert_has "■ x" "$(row "$card" 1)" "card row 1: stopped shows the Now text"
card="$(render_card width=40 title=T type=build age=1m now='x' path=p state="2${FS}⧗${FS}no progress 30m → read screen")"
assert_has "⧗ x" "$(row "$card" 1)" "card row 1: no progress shows the Now text"
card="$(render_card width=40 title='Queued one' type=build age='' now='waits' path='mbp/–' state="4${FS}·${FS}queued → starts after b-1")"
assert_eq "${CE}[2m· waits${CE}[0m" "$(row "$card" 1)" "card row 1: queued shows its Now and no age"
assert_lacks "→" "$(row "$card" 1)" "card row 1: queued has no →"
card="$(render_card width=40 title='Queued one' type=build age='' now='' path='mbp/–' state="4${FS}·${FS}queued → starts after b-1")"
assert_eq "${CE}[2m· starts after b-1${CE}[0m" "$(row "$card" 1)" "card row 1: queued with no Now shows starts after <pred>"
assert_eq "${CE}[2mmbp/–${CE}[0m" "$(row "$card" 4)" "card row 4: no lead shows –"
card="$(render_card width=14 title='Kanban board for delegated tasks' type=build age=12m now=x path=p state="$WORKING")"
assert_fits 14 "$card" "card fits the column width 14"
assert_eq "Kanban board" "$(row "$card" 2)" "card row 2: the title wraps as before"
# triage flag: row 1, yellow, yields to ranks 0 and 1
NT="⚠ no triage"
card="$(render_card width=30 title=T type=build age=5m now=x path=p state="$WORKING" notriage=yes)"
assert_eq "${CE}[33m$(pad_to "$NT" 27) 5m${CE}[0m" "$(row "$card" 1)" "card row 1: no triage replaces a working step, yellow"
assert_eq 4 "$(printf '%s\n' "$card" | wc -l | tr -d ' ')" "card: the triage flag adds no row"
card="$(render_card width=30 title=T type=build age=5m now=x path=p state="4${FS}✗${FS}stopped" notriage=yes)"
assert_has "$NT" "$(row "$card" 1)" "card row 1: no triage beats done"
card="$(render_card width=30 title=T type=build age=5m now=x path=p state="0${FS}✖${FS}dead → restart from task.md" notriage=yes)"
assert_has "✖ → restart from task.md" "$(row "$card" 1)" "card row 1: a dead task with a skipped triage still shows ✖"
assert_lacks "$NT" "$card" "card: dead wins over the triage flag"
card="$(render_card width=30 title=T type=build age=5m now=x path=p state="1${FS}?${FS}needs you → answer the ping" notriage=yes)"
assert_has "? → answer the ping" "$(row "$card" 1)" "card row 1: paused wins over the triage flag"
# no tty: no colour, nothing cut
card="$(USE_COLOR=no render_card width=60 title='Short title' type=build age=12m now='implement step 2' path=mbp/t-x state="$WORKING")"
assert_eq "▶ implement step 2 12m|Short title|build|mbp/t-x" "$(printf '%s\n' "$card" | paste -sd'|' -)" "card without colour: the 4 rows, plain"
card="$(USE_COLOR=no render_card width=100 title=T type=build age=12m now='a very long now text that is never cut because nothing is drawn to a tty' path=p state="$WORKING")"
assert_has "now text that is never cut because nothing is drawn to a tty 12m" "$card" "card without colour: a long Now is not cut"
assert_lacks "…" "$card" "card without colour: no cut mark"

# ---- layout_board -------------------------------------------------------------------
for width in 80 200 40; do
  colw="$(column_width "$width")"
  c="$(render_card width="$colw" title='A rather long task title that wraps a lot' type=build age=3h now='doing a very long thing right now' path=m/b-9999-some-long-identifier state="0${FS}✖${FS}dead → restart from task.md")"
  p="$(render_card width="$colw" title='Paused one' type=research age=1d now='waiting' path=m/r-1-x state="1${FS}?${FS}needs you → answer the ping")"
  board="$(layout_board width="$width" plan="$c" doing="$c" checking="$c" needs="$p" done="$c")"
  assert_fits "$width" "$board" "board at width $width fits"
  [ "$width" -lt 80 ] || assert_has "Needs you" "$board" "board at width $width has the Needs you header"
done
assert_has "Plan" "$(layout_board width=80)" "empty board still has headers"

# ---- window_column_into --------------------------------------------------------------
lines12="$(printf 'l%s\n' 1 2 3 4 5 6 7 8 9 10 11 12; printf '\n\n')"   # 12 lines + trailing blanks
win() { window_column_into W C "$@"; }   # args: <maxrows> <offset> <text>
win 20 5 "$lines12"
assert_eq "12" "$(printf '%s\n' "$W" | wc -l | tr -d ' ')" "window: fits, trailing blanks trimmed"
assert_lacks "more" "$W" "window: fits, no indicators"
assert_eq "0" "$C" "window: fits, offset forced to 0"
win 0 5 "$lines12"
assert_eq "12" "$(printf '%s\n' "$W" | wc -l | tr -d ' ')" "window: maxrows 0 shows everything"
win 8 0 "$lines12"
assert_eq $'\nl1\nl2\nl3\nl4\nl5\nl6\n↓ 6 more' "$W" "window: offset 0, blank top, 6 hidden below"
win 8 3 "$lines12"
assert_eq $'↑ 3 more\nl4\nl5\nl6\nl7\nl8\nl9\n↓ 3 more' "$W" "window: middle, counts above and below"
assert_eq "3" "$C" "window: middle offset kept"
win 8 99 "$lines12"
assert_eq $'↑ 6 more\nl7\nl8\nl9\nl10\nl11\nl12\n' "$W" "window: past max clamps, last line reachable"
assert_eq "6" "$C" "window: clamped offset is n - (maxrows - 2)"
win 8 -4 "$lines12"
assert_eq "0" "$C" "window: negative offset clamps to 0"
win 8 x "$lines12"
assert_eq "0" "$C" "window: junk offset clamps to 0"
win 8 3 "$lines12"
assert_eq 8 "$(printf '%s\n' "$W" | wc -l | tr -d ' ')" "window: overflow is exactly maxrows rows"
win 8 0 ""
assert_eq "" "$W" "window: empty column is empty"

# ---- layout_board scrolling ------------------------------------------------------------
tall="$(printf 'card line %s\n' 1 2 3 4 5 6 7 8 9 10)"
board="$(layout_board width=80 maxrows=5 plan="$tall" doing="short" offsets="2 0 0 0 0" pick=0)"
assert_eq 7 "$(printf '%s\n' "$board" | wc -l | tr -d ' ')" "layout: header, rule and maxrows body rows"
assert_has "↑ 2 more" "$board" "layout: top indicator"
assert_has "↓ 5 more" "$board" "layout: bottom indicator"
assert_has "▶ Plan" "$board" "layout: picked column marked"
assert_lacks "▶ Doing" "$board" "layout: other columns unmarked"
layout_board_into board width=80 maxrows=5 plan="$tall" doing="short" offsets="99 4 0 0 0" clamped=CL
assert_eq "7 0 0 0 0" "$CL" "layout: clamped offsets returned in the caller's process"
board="$(layout_board width=80 plan="$tall")"
assert_lacks "more" "$board" "layout: no maxrows shows every line, no indicators"
assert_eq 12 "$(printf '%s\n' "$board" | wc -l | tr -d ' ')" "layout: no maxrows keeps all 10 lines plus header and rule"
board="$(layout_board width=40 maxrows=5 pick=3 needs="$tall")"
assert_fits 40 "$board" "layout: marker on Needs you fits a narrow width"
assert_has "▶ N" "$board" "layout: Needs you marked (cut cleanly when narrow)"
t30="$(printf 'x\n%.0s' $(seq 1 30))"
for w in 50 24 17; do
  board="$(layout_board width=$w maxrows=6 plan="$t30" needs="$t30" done="$t30" offsets="12 0 0 12 12")"
  assert_fits "$w" "$board" "layout: scroll indicators cut to width $w"
done
board="$(layout_board width=80 pick=3)"
assert_has "▶ Needs you" "$board" "layout: Needs you marker fits at 80"

# ---- frame_diff ---------------------------------------------------------------------
ESC=$'\033'
assert_eq "" "$(frame_diff $'a\nb\nc' $'a\nb\nc')" "frame_diff: identical frames give no output"
assert_eq "${ESC}[2;1HB2${ESC}[K" "$(frame_diff $'a\nb\nc' $'a\nB2\nc')" "frame_diff: one changed middle row"
assert_eq "${ESC}[3;1H${ESC}[K${ESC}[4;1H${ESC}[K" "$(frame_diff $'a\nb\nc\nd' $'a\nb')" "frame_diff: shorter next clears only leftover rows"
assert_eq "${ESC}[3;1Hc${ESC}[K" "$(frame_diff $'a\n\nx' $'a\n\nc')" "frame_diff: blank row keeps numbering"
assert_eq "${ESC}[2;1H${ESC}[K" "$(frame_diff $'a\nb' $'a\n')" "frame_diff: row turned blank is cleared in place"
assert_eq "${ESC}[1;1Ha${ESC}[K${ESC}[2;1Hb${ESC}[K" "$(frame_diff '' $'a\nb')" "frame_diff: empty prev draws every row"
assert_eq "${ESC}[3;1Hc${ESC}[K" "$(frame_diff $'a\nb' $'a\nb\nc')" "frame_diff: longer next writes new row"
assert_lacks "${ESC}[2J" "$(frame_diff '' $'a\nb')$(frame_diff $'a\nb\nc' $'x')" "frame_diff: never clears the screen"
out="$(frame_diff $'a\nb' $'a\nc'; echo END)"
assert_eq "${ESC}[2;1Hc${ESC}[KEND" "$(printf '%s' "$out" | tr -d '\n')" "frame_diff: no newlines emitted"

# ---- paint_frame ----------------------------------------------------------------------
assert_eq "${ESC}[1;1Ha${ESC}[K${ESC}[2;1Hb${ESC}[K${ESC}[3;1H${ESC}[J" "$(paint_frame $'a\nb' $'a\nb' yes)" "paint_frame: full repaints every row, wipes below"
assert_eq "${ESC}[2;1Hc${ESC}[K" "$(paint_frame $'a\nb' $'a\nc' no)" "paint_frame: diff writes changed rows only"
assert_lacks "${ESC}[2J" "$(paint_frame $'a' $'a' yes)" "paint_frame: full never clears the screen"

# ---- date flavours: the host's own date, plus a BSD stand-in when the host date is GNU -----
# A BSD-style date: -j -f and -r like macOS, -d rejected. Wraps the real GNU date, so the
# stand-in pass runs only on a GNU host; on macOS the native pass already covers BSD.
REAL_DATE="$(command -v date)"
BSD_DIR="$(mktemp -d)"
cat > "$BSD_DIR/date" <<STUB
#!/bin/bash
real="$REAL_DATE"
case "\${1:-}" in
  -d) echo "date: illegal option -- d" >&2; exit 1 ;;
  -j) [ "\$2" = -f ] || exit 1; exec "\$real" -d "\$4" "\$5" ;;
  -r) exec "\$real" -d "@\$2" "\$3" ;;
  *)  exec "\$real" "\$@" ;;
esac
STUB
chmod +x "$BSD_DIR/date"

NOW="$(TZ=UTC "$REAL_DATE" -d '2026-12-07 12:00' +%s 2>/dev/null || TZ=UTC "$REAL_DATE" -j -f '%Y-%m-%d %H:%M' '2026-12-07 12:00' +%s)"
FLAVOUR_HC="$(mktemp -d)"
printf '#!/bin/bash\necho '"'"'{"terminals":[{"name":"t-live1","state":"live"}]}'"'"'\n' > "$FLAVOUR_HC/hc"
chmod +x "$FLAVOUR_HC/hc"
FLAVOUR_TASKS="$(mktemp -d)"

# Write a task folder: <id> <phase> <Updated stamp> <Lead>
make_task() {
  mkdir -p "$FLAVOUR_TASKS/$1"
  printf '# %s Title of %s\n\nStatus: %s | Now: now text | Next: x | Blocked on: - | Updated: %s\nType: build | Iteration: 0/8 | Lead: %s | Ping: t1\n' \
    "$1" "$1" "$2" "$3" "$4" > "$FLAVOUR_TASKS/$1/task.md"
}

check_date_flavour() {
  local flavour="$1" frame err_file err
  detect_date_flavour
  assert_eq "$flavour" "$DATE_FLAVOUR" "$flavour date: flavour detected"
  export TZ=UTC
  assert_eq 0   "$(minutes_since '2026-12-07 12:00' "$NOW")" "$flavour date: age 0 from a known stamp"
  assert_eq 19  "$(minutes_since '2026-12-07 11:41' "$NOW")" "$flavour date: age 19 min"
  assert_eq 1440 "$(minutes_since '2026-12-06 12:00' "$NOW")" "$flavour date: age 1 day"
  assert_eq ""  "$(minutes_since 'not a stamp' "$NOW")"       "$flavour date: junk stamp -> empty age"
  assert_eq ""  "$(minutes_since '' "$NOW")"                  "$flavour date: empty stamp -> empty age"
  assert_eq ""  "$(minutes_since 'tomorrow' "$NOW")"          "$flavour date: a word is not a stamp"
  assert_eq "2026-12-04 12:00" "$(stamp_of_epoch $((NOW - 3 * 86400)))" "$flavour date: cutoff stamp from an epoch"
  # A frame from tasks aged relative to now: no stray date output, ages, stale warning, done cutoff.
  rm -rf "$FLAVOUR_TASKS"; mkdir -p "$FLAVOUR_TASKS"
  make_task b-1-fresh implement "$(stamp_of_epoch $(($(date +%s) - 120)))" t-live1
  make_task b-2-stale implement "$(stamp_of_epoch $(($(date +%s) - 45 * 60)))" t-live1
  make_task b-3-done1d done "$(stamp_of_epoch $(($(date +%s) - 86400)))" t-gone
  make_task b-4-done5d done "$(stamp_of_epoch $(($(date +%s) - 5 * 86400)))" t-gone
  sed -i.bak 's/Now: now text/Now: stopped by him/' "$FLAVOUR_TASKS/b-4-done5d/task.md"; rm -f "$FLAVOUR_TASKS/b-4-done5d/task.md.bak"
  make_task b-5-land5d done "$(stamp_of_epoch $(($(date +%s) - 5 * 86400)))" t-gone
  make_task b-6-landed5d landed "$(stamp_of_epoch $(($(date +%s) - 5 * 86400)))" t-gone
  board_frame() { local f; board_frame_into f "$@"; printf '%s' "$f"; }   # print form for env-prefixed calls
  err_file="$(mktemp)"
  frame="$(DELEGATIONS_DIR="$FLAVOUR_TASKS" PATH="$FLAVOUR_HC:$PATH" board_frame 160 2>"$err_file")"
  err="$(cat "$err_file")"; rm -f "$err_file"
  assert_eq "" "$err" "$flavour date: a frame prints nothing on stderr"
  assert_has "b-1-fresh" "$frame" "$flavour date: fresh task is on the board"
  assert_match '▶ now text +2m' "$frame" "$flavour date: fresh card age 2m on row 1"
  assert_match '⧗ now text +45m' "$frame" "$flavour date: stale card age 45m on row 1"
  assert_eq 1 "$(printf '%s' "$frame" | grep -o '⧗' | wc -l | tr -d ' ')" "$flavour date: only the stale card reads no progress"
  assert_has "b-3-done1d" "$frame" "$flavour date: done 1 day ago is shown"
  assert_lacks "b-4-done5d" "$frame" "$flavour date: done 5 days ago (stopped) is hidden"
  assert_has "b-5-land5d" "$frame" "$flavour date: done build waiting to land stays after 5 days"
  assert_lacks "b-6-landed5d" "$frame" "$flavour date: landed 5 days ago is hidden"
  unset TZ
}
check_date_flavour "$DATE_FLAVOUR"
if [ "$DATE_FLAVOUR" = gnu ]; then PATH="$BSD_DIR:$PATH" check_date_flavour bsd; fi
detect_date_flavour
rm -rf "$BSD_DIR" "$FLAVOUR_HC" "$FLAVOUR_TASKS"

# ---- split shape: one task in plan, one queued behind it (empty Lead:, After:) -> both in Plan, queued is not dead
SPLIT_TASKS="$(mktemp -d)"; SPLIT_HC="$(mktemp -d)"
printf '#!/bin/bash\necho "{\\"terminals\\":[{\\"name\\":\\"t-b-1-first\\",\\"state\\":\\"live\\"}]}"\n' > "$SPLIT_HC/hc"; chmod +x "$SPLIT_HC/hc"
STAMP="$(stamp_of_epoch $(($(date +%s) - 120 * 60)))"
mkdir -p "$SPLIT_TASKS/b-1-first" "$SPLIT_TASKS/b-2-second"
printf '# b-1-first Title of first\n\nStatus: plan | Now: n | Updated: %s\nType: build | Iteration: 0/8 | Lead: t-b-1-first | Ping: t1\n' "$STAMP" > "$SPLIT_TASKS/b-1-first/task.md"
printf '# b-2-second Title of second\n\nStatus: queued | Now: waits | Updated: %s\nType: build | Iteration: 0/8 | Lead:  | Ping: t1\nRepo: /r | Worktree: /w | After: b-1-first\n' "$STAMP" > "$SPLIT_TASKS/b-2-second/task.md"
split_frame="$(DELEGATIONS_DIR="$SPLIT_TASKS" PATH="$SPLIT_HC:$PATH" board_frame 240 2>/dev/null)"
assert_has "Title of second" "$split_frame" "split shape: queued task is on the board"
assert_has "· waits" "$split_frame" "split shape: queued task shows its Now"
assert_lacks "· →" "$split_frame" "split shape: queued row 1 has no →"
split_plain="$(printf '%s' "$split_frame" | sed $'s/\033\\[[0-9;]*m//g')"
assert_match '/–' "$split_frame" "split shape: queued task has no lead, shown as –"
assert_match '· waits +\|[ |]*$' "$split_plain" "split shape: queued card shows no age"
assert_lacks "✖" "$split_frame" "split shape: queued task is not dead, though old with no lead"
assert_has "⧗ n" "$split_frame" "split shape: the plan task next to it reads no progress when old"
rm -rf "$SPLIT_TASKS" "$SPLIT_HC"

# ---- whole board: every state on one frame, urgency sort, path line, no tty ---------------------
STATE_TASKS="$(mktemp -d)"; STATE_BIN="$(mktemp -d)"
printf '#!/bin/bash\necho testhost\n' > "$STATE_BIN/hostname"
cat > "$STATE_BIN/hc" <<'STUB'
#!/bin/bash
[ "$1" = ls ] && [ "$2" = --json ] || exit 3
echo "$HC_SESSION" >> "$HC_CALLS"
if [ "${HC_SESSION:-}" = default ]; then
  echo '{"terminals":[{"name":"t-legacy","state":"live","status":"working"}]}'; exit 0
fi
echo '{"terminals":[
 {"name":"t-crash","state":"live","status":"error"},
 {"name":"t-prompt","state":"live","status":"blocked"},
 {"name":"t-stop","state":"live","status":"idle"},
 {"name":"t-stop2","state":"live","status":"done"},
 {"name":"t-hung","state":"live","status":"working"},
 {"name":"t-work","state":"live","status":"working","machine":"mbp"}]}'
STUB
chmod +x "$STATE_BIN/hostname" "$STATE_BIN/hc"
# <id> <phase> <minutes ago> <Lead> <type> [extra header text]
state_task() {
  mkdir -p "$STATE_TASKS/$1"
  printf '# %s Title of %s\n\nStatus: %s | Now: now text | Updated: %s\nType: %s | Iteration: 0/8 | Lead: %s%s\n' \
    "$1" "$1" "$2" "$(stamp_of_epoch $(($(date +%s) - $3 * 60)))" "$5" "$4" "${6:-}" > "$STATE_TASKS/$1/task.md"
}
LEADS_PING=' | Ping: t1 | Ping-session: default'
state_task b-crash  implement 3   t-crash  build "$LEADS_PING"
state_task b-dead   implement 200 t-dead   build "$LEADS_PING"
state_task b-prompt implement 10  t-prompt build "$LEADS_PING"
state_task b-stop   implement 5   t-stop   build "$LEADS_PING"
state_task b-stop2  implement 8   t-stop2  build "$LEADS_PING"
state_task b-hung   implement 45  t-hung   build "$LEADS_PING"
state_task b-work   implement 1   t-work   build "$LEADS_PING"
state_task b-legacy implement 2   t-legacy build
state_task b-need   paused    20  t-gone   build "$LEADS_PING"
state_task b-done   done      30  t-gone   build
state_task r-done   done      40  t-gone   research
state_task b-queued queued    50  ''       build ' | Ping: t1
Repo: /r | Worktree: /w | After: b-work'
# Created: <minutes ago> on the Type line (task start); unset = no Created field.
created_task() { sed -i.bak "/^Type:/ s/\$/ | Created: $(stamp_of_epoch $(($(date +%s) - $2 * 60)))/" "$STATE_TASKS/$1/task.md"; rm -f "$STATE_TASKS/$1/task.md.bak"; }   # <id> <minutes ago>
created_task b-work 125
created_task b-done 300
created_task r-done 600
created_task b-queued 500
HC_CALLS="$STATE_TASKS.calls"; : > "$HC_CALLS"; export HC_CALLS
frame_of() { local f; board_frame_into f "$@"; printf '%s' "$f"; }   # print form for env-prefixed calls
STATE_FRAME="$(DELEGATIONS_DIR="$STATE_TASKS" PATH="$STATE_BIN:$PATH" frame_of 300 2>/dev/null)"
assert_eq "leads|default" "$(paste -sd'|' "$HC_CALLS")" "whole board: one hc ls per session, none per card"
for want in "✖ → restart from task.md" "! → read screen, restart" "? → answer the ping" \
            "⊘ → attach, answer it" "■ now text" "⧗ now text" \
            "▶ now text" "· now text" "✓ → land: ask your session" "✓ → read the report"; do
  assert_has "$want" "$STATE_FRAME" "whole board: a card reads '$want'"
done
assert_lacks "⚠" "$STATE_FRAME" "whole board: no ⚠ anywhere"
assert_eq "! ✖ ⊘ ■ ■ ⧗ ▶ ▶" "$(printf '%s' "$STATE_FRAME" | grep -oE '✖|!|⊘|■|⧗|▶' | paste -sd' ' -)" \
  "whole board: Doing column sorts red, magenta, yellow, green, each newest Updated first"
assert_match '▶ now text +1m' "$STATE_FRAME" "whole board: row 1 has the age, right-aligned"
assert_match '⧗ now text +45m' "$STATE_FRAME" "whole board: a stale card shows its age"
assert_lacks "build live" "$STATE_FRAME" "whole board: no live text"
assert_lacks "build gone" "$STATE_FRAME" "whole board: no gone text"
assert_lacks "now text" "$(printf '%s\n' "$STATE_FRAME" | sed 's/· now text//' | grep -E '✖|\?|⊘|✓')" "whole board: cards I must act on show → next action, not the Now text"
assert_has "$CE[38;5;244mbuild$CE[0m" "$STATE_FRAME" "whole board: row 3 is the type in grey 244"
assert_has "$CE[38;5;244mresearch$CE[0m" "$STATE_FRAME" "whole board: a research card shows research"
assert_has "mbp/t-work" "$STATE_FRAME" "path line: live lead, machine from hc, lead name"
assert_has "testhost/t-crash" "$STATE_FRAME" "path line: live lead without an hc machine falls back to hostname -s"
assert_has "testhost/t-legacy" "$STATE_FRAME" "path line: a lead of a legacy task shows the same <machine>/<lead>"
assert_has "testhost/t-dead" "$STATE_FRAME" "path line: no live lead, Lead: from task.md"
assert_has "testhost/t-gone" "$STATE_FRAME" "path line: no live lead of a legacy task"
assert_has "testhost/–" "$STATE_FRAME" "path line: no Lead: shows –"
assert_lacks "/leads/" "$STATE_FRAME" "path line: no hc session part (leads)"
assert_lacks "/default/" "$STATE_FRAME" "path line: no hc session part (default)"
assert_has "$CE[31m✖ → restart" "$STATE_FRAME" "whole board: red is on the dead card"
assert_has "$CE[35m? → answer" "$STATE_FRAME" "whole board: magenta is on the paused card"
# no tty: every card uncut with the 4 rows, sign and text, no colour
PLAIN_FRAME="$(USE_COLOR=no DELEGATIONS_DIR="$STATE_TASKS" PATH="$STATE_BIN:$PATH" frame_of 300 2>/dev/null)"
assert_lacks "$CE" "$PLAIN_FRAME" "no tty: the frame has no ANSI escape"
assert_match '✖ → restart from task.md 3h' "$PLAIN_FRAME" "no tty: row 1 keeps sign, text and age"
assert_match '▶ now text 1m' "$PLAIN_FRAME" "no tty: a working card keeps its Now and age"
assert_match '▶ now text 1m \(2h05\)' "$PLAIN_FRAME" "no tty: row 1 shows <age> (<total>), total from Created"
assert_match '✓ → land: ask your session 4h30' "$PLAIN_FRAME" "done card: only the total, stopped at Updated (300 - 30 min)"
assert_match '✓ → read the report 9h20' "$PLAIN_FRAME" "done research card: only the total, stopped at Updated"
assert_lacks "30m (4h30)" "$PLAIN_FRAME" "done card: no age before the total"
# Legacy tasks (no Created): goal.txt's mtime is the start; a done card with no start shows no time.
LEGACY_TASKS="$STATE_TASKS.legacy"
STATE_TASKS="$LEGACY_TASKS" state_task b-oldgoal done 20 t-gone build
STATE_TASKS="$LEGACY_TASKS" state_task b-nostart done 25 t-gone build
STATE_TASKS="$LEGACY_TASKS" state_task b-olddead implement 200 t-dead build
touch -t "$(stamp_of_epoch $(($(date +%s) - 90 * 60)) | tr -d ' :-')" "$LEGACY_TASKS/b-oldgoal/goal.txt"
touch -t "$(stamp_of_epoch $(($(date +%s) - 300 * 60)) | tr -d ' :-')" "$LEGACY_TASKS/b-olddead/goal.txt"
LEGACY_FRAME="$(USE_COLOR=no DELEGATIONS_DIR="$LEGACY_TASKS" PATH="$STATE_BIN:$PATH" frame_of 300 2>/dev/null)"
assert_match '✓ → land: ask your session 1h10' "$LEGACY_FRAME" "legacy done card: total from goal.txt's mtime to Updated (90 - 20 min)"
assert_match '✓ → land: ask your session *(\||$)' "$LEGACY_FRAME" "legacy done card with no start: no time"
assert_lacks "25m" "$LEGACY_FRAME" "legacy done card with no start: never the growing age"
assert_match '✖ → restart from task.md 3h \(5h00\)' "$LEGACY_FRAME" "legacy open card: age (total from goal.txt's mtime)"
assert_match '✖ → restart from task.md 3h$|✖ → restart from task.md 3h ' "$PLAIN_FRAME" "no Created: the age shows alone"
assert_lacks "500" "$PLAIN_FRAME" "queued: no total"
assert_match '· now text *(\||$)' "$PLAIN_FRAME" "queued: no time at all"
assert_has "build" "$PLAIN_FRAME" "no tty: the type row stays"
assert_has "research" "$PLAIN_FRAME" "no tty: the research type row stays"
assert_has "mbp/t-work" "$PLAIN_FRAME" "no tty: the path line stays"
assert_lacks "…" "$PLAIN_FRAME" "no tty: nothing is cut"
PIPED="$(DELEGATIONS_DIR="$STATE_TASKS" PATH="$STATE_BIN:$PATH" bash ./board.sh </dev/null 2>/dev/null | cat)"
assert_lacks "$CE" "$PIPED" "no tty: board.sh printing into a pipe has no ANSI escape"
assert_has "✖ → restart" "$PIPED" "no tty: board.sh printing into a pipe keeps the sign and text"
rm -rf "$STATE_TASKS" "$STATE_BIN" "$STATE_TASKS.calls"

# ---- launching and landed cards on one frame -----------------------------------------------------
LL_TASKS="$(mktemp -d)"; LL_HC="$(mktemp -d)"
printf '#!/bin/bash\necho '"'"'{"terminals":[]}'"'"'\n' > "$LL_HC/hc"; chmod +x "$LL_HC/hc"
ll_task() {   # <id> <phase> <minutes ago> <type> <Now>
  mkdir -p "$LL_TASKS/$1"
  printf '# %s Title of %s\n\nStatus: %s | Now: %s | Updated: %s\nType: %s | Iteration: 0/8 | Lead: \n' \
    "$1" "$1" "$2" "$5" "$(stamp_of_epoch $(($(date +%s) - $3 * 60)))" "$4" > "$LL_TASKS/$1/task.md"
}
ll_task b-fresh  launching 5   build "creating the worktree"
ll_task b-stuck  launching 20  build "creating the worktree"
# /delegate copies task-template.md: its ## Triage block has no Verdict: line until the lead triages
for t in b-fresh b-stuck; do printf '\n' >> "$LL_TASKS/$t/task.md"; sed -n '/^## Triage$/,/^## Decisions I made$/{/^## Decisions I made$/!p;}' task-template.md >> "$LL_TASKS/$t/task.md"; done
ll_task b-landed landed    30  build "landed on main"
ll_task b-old    landed    6000 build "landed on main"
ll_task b-land   done      6000 build "committed abc"
ll_task b-landing landing  6000 build "rebasing onto main"
LL_FRAME="$(USE_COLOR=no DELEGATIONS_DIR="$LL_TASKS" PATH="$LL_HC:$PATH" frame_of 300 2>/dev/null)"
assert_match '… setting up' "$LL_FRAME" "launching card: row 1 is the state text, not Now"
assert_match '⧗ setup stuck → check /delegate +20m' "$LL_FRAME" "launching card older than 15 min: stuck text and age, not Now"
assert_lacks "creating the worktree" "$LL_FRAME" "launching cards never show their Now"
assert_lacks "no triage" "$LL_FRAME" "launching card with an empty ## Triage never shows the no-triage flag"
assert_match '✓ landed' "$LL_FRAME" "landed card: sign and text, no arrow"
assert_lacks "→ landed" "$LL_FRAME" "landed card: no next action"
assert_lacks "b-old" "$LL_FRAME" "landed card older than 3 days is hidden"
assert_has "✓ → land: ask your session" "$LL_FRAME" "done build 4 days old still shown, waiting to land"
assert_lacks "✖" "$LL_FRAME" "launching and landing cards are never dead"
assert_has "✓ → land: rerun to finish" "$LL_FRAME" "landing card 4 days old still shown, rerun to finish"
assert_lacks "no progress" "$LL_FRAME" "landing card is never no-progress"
assert_lacks "!" "$LL_FRAME" "landing card is never crashed"
rm -rf "$LL_TASKS" "$LL_HC"

# ---- triage flag: "⚠ no triage" when ## Triage has no Verdict: and the phase is past plan ---------
TRIAGE_TASKS="$(mktemp -d)"; TRIAGE_HC="$(mktemp -d)"
printf '#!/bin/bash\necho '"'"'{"terminals":[{"name":"t-tri","state":"live","status":"working"}]}'"'"'\n' > "$TRIAGE_HC/hc"; chmod +x "$TRIAGE_HC/hc"
# Print the frame of a board holding one task: <phase> <body after the header>
triage_frame() {
  rm -rf "$TRIAGE_TASKS"; mkdir -p "$TRIAGE_TASKS/b-tri"
  printf '# b-tri Title of tri\n\nStatus: %s | Now: now text | Updated: %s\nType: build | Iteration: 0/8 | Lead: t-tri | Ping: t1\n\n%s\n' \
    "$1" "$(stamp_of_epoch $(($(date +%s) - 60)))" "$2" > "$TRIAGE_TASKS/b-tri/task.md"
  USE_COLOR=no DELEGATIONS_DIR="$TRIAGE_TASKS" PATH="$TRIAGE_HC:$PATH" board_frame_into TF 300 2>/dev/null
  printf '%s' "$TF"
}
FLAG='⚠ no triage'
NO_VERDICT=$'## Plan\n\n## Triage\n(hint)\n\n## Decisions I made'
assert_has "$FLAG" "$(triage_frame implement "$NO_VERDICT")" "triage: Triage heading, no Verdict, phase implement -> flagged"
for ph in research meeting report verify check review commit execute; do
  assert_has "$FLAG" "$(triage_frame $ph "$NO_VERDICT")" "triage: phase $ph without a Verdict -> flagged"
done
assert_lacks "$FLAG" "$(triage_frame paused "$NO_VERDICT")" "triage: a paused task (my turn) shows → next action, not the flag"
assert_lacks "$FLAG" "$(triage_frame done "$NO_VERDICT")" "triage: a done build waiting to land (my turn) shows → next action, not the flag"
assert_has "✓ → land: ask your session" "$(triage_frame done "$NO_VERDICT")" "triage: a done build without a Verdict still reads land"
assert_has "? → answer the ping" "$(triage_frame paused "$NO_VERDICT")" "triage: a paused task without a Verdict still reads paused"
assert_lacks "$FLAG" "$(triage_frame implement $'## Triage\nVerdict: no meeting, small change\n\n## Decisions I made')" "triage: a Verdict under Triage -> no flag"
assert_lacks "$FLAG" "$(triage_frame implement $'## Plan\n\n## Decisions I made')" "triage: no Triage heading (legacy) -> no flag"
assert_lacks "$FLAG" "$(triage_frame plan "$NO_VERDICT")" "triage: phase plan without a Verdict -> no flag"
assert_lacks "$FLAG" "$(triage_frame queued "$NO_VERDICT")" "triage: phase queued without a Verdict -> no flag"
assert_has "$FLAG" "$(triage_frame implement $'## Triage\n\n## Verdict\nVerdict: PASS\n')" "triage: Verdict: PASS under ## Verdict does not clear the flag"
assert_has "$FLAG" "$(triage_frame implement $'## Triage\n\n## Verdict\nVerdict: PASS\n\n## Plan\n')" "triage: a Verdict in a later section does not clear the flag"
assert_lacks "$CE" "$(triage_frame implement "$NO_VERDICT")" "triage: no tty -> the flag has no colour"
TF="$(USE_COLOR=yes DELEGATIONS_DIR="$TRIAGE_TASKS" PATH="$TRIAGE_HC:$PATH" bash -c '. ./board.sh; board_frame_into f 300; printf %s "$f"' 2>/dev/null)"
assert_has "$CE[33m$FLAG" "$TF" "triage: the flag is yellow"
# a dead lead and a skipped triage: the card shows ✖, not the flag
mkdir -p "$TRIAGE_TASKS/b-tri"
printf '# b-tri Title of tri\n\nStatus: implement | Now: now text | Updated: %s\nType: build | Iteration: 0/8 | Lead: t-nobody | Ping: t1\n\n%s\n' \
  "$(stamp_of_epoch $(($(date +%s) - 60)))" "$NO_VERDICT" > "$TRIAGE_TASKS/b-tri/task.md"
USE_COLOR=no DELEGATIONS_DIR="$TRIAGE_TASKS" PATH="$TRIAGE_HC:$PATH" board_frame_into TF 300 2>/dev/null
assert_has "✖ → restart from task.md" "$TF" "triage: dead lead with a skipped triage shows ✖"
assert_lacks "$FLAG" "$TF" "triage: dead lead with a skipped triage shows no flag"
rm -rf "$TRIAGE_TASKS" "$TRIAGE_HC"

# ---- sort_rows: newest Updated first, bad stamps last, ties by id -----------------------
row() { printf '%s' "$1${US}T${US}build${US}l${US}doing${US}$2${US}n${US}${US}"; }
sorted_ids() { printf '%s\n' "$1" | sort_rows | cut -d "$US" -f1 | tr '\n' ' '; }
rows="$(row b-old '2026-12-01 09:00')"$'\n'"$(row b-new '2026-12-07 10:30')"$'\n'"$(row b-mid '2026-12-05 23:59')"
assert_eq "b-new b-mid b-old " "$(sorted_ids "$rows")" "sort_rows: newest first"
rows="$(row b-empty '')"$'\n'"$(row b-a '2026-12-01 09:00')"
assert_eq "b-a b-empty " "$(sorted_ids "$rows")" "sort_rows: empty stamp at the bottom"
rows="$(row b-junk 'garbage')"$'\n'"$(row b-a '2026-12-01 09:00')"$'\n'"$(row b-short '2026-12-01')"
assert_eq "b-a b-junk b-short " "$(sorted_ids "$rows")" "sort_rows: malformed stamps at the bottom, tie by id"
rows="$(row b-c '2026-12-01 09:00')"$'\n'"$(row b-a '2026-12-01 09:00')"$'\n'"$(row b-b '2026-12-01 09:00')"
assert_eq "b-a b-b b-c " "$(sorted_ids "$rows")" "sort_rows: equal stamps order by id"
assert_eq "$(row b-a '2026-12-01 09:00')" "$(printf '%s\n' "$(row b-a '2026-12-01 09:00')" | sort_rows)" "sort_rows: row comes back unchanged"

# ---- build_frame footer -----------------------------------------------------------------
board_frame_into() { printf -v "$1" 'board\n'; }   # stub: no hc in unit tests
footer="$(build_frame 80 24 | tail -n 1)"
if [[ "$footer" =~ ^q\ quits\.\ Updated\ at\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then ok "build_frame: footer is 'q quits. Updated at HH:MM:SS'"; else bad "build_frame: footer was '$footer'"; fi
assert_eq 7 "$(build_frame 6 24 | tail -n 1 | wc -c | tr -d ' ')" "build_frame: footer truncated to width (6 chars + newline)"
frame="$(build_frame 80 24)"
assert_eq 3 "$(printf '%s\n' "$frame" | wc -l | tr -d ' ')" "build_frame: board, blank line, footer"
board_frame_into() { layout_board_into "$1" width="$2" "${@:3}" plan="$(printf 'card line %s\n' $(seq 1 40))"; }
frame="$(build_frame 80 24)"
assert_eq 23 "$(printf '%s\n' "$frame" | wc -l | tr -d ' ')" "build_frame: never taller than height - 1 rows"
assert_has "↓ " "$frame" "build_frame: tall column shows the bottom indicator"
build_frame_into frame 80 24 offsets="99 0 0 0 0" clamped=CL
assert_eq "23 0 0 0 0" "$CL" "build_frame_into: clamped offsets come back (40 lines, 17 visible)"
frame="$(build_frame 80 0)"
assert_lacks "more" "$frame" "build_frame: height 0 shows every line"

# ---- apply_key_into ---------------------------------------------------------------------
UP=$'\033[A'; DOWN=$'\033[B'; RIGHT=$'\033[C'; LEFT=$'\033[D'
apply_key_into S "$RIGHT" pick=0 offsets="0 0 0 0 0"; assert_eq "1 0 0 0 0 0" "$S" "apply_key: right picks next column"
apply_key_into S l pick=4 offsets="0 0 0 0 0";        assert_eq "4 0 0 0 0 0" "$S" "apply_key: right clamps at the last column"
apply_key_into S "$LEFT" pick=0 offsets="0 0 0 0 0";  assert_eq "0 0 0 0 0 0" "$S" "apply_key: left clamps at the first column"
apply_key_into S h pick=3 offsets="1 2 3 4 5";        assert_eq "2 1 2 3 4 5" "$S" "apply_key: h picks the previous column, offsets untouched"
apply_key_into S "$DOWN" pick=2 offsets="1 2 3 4 5";  assert_eq "2 1 2 4 4 5" "$S" "apply_key: down scrolls only the picked column"
apply_key_into S j pick=0 offsets="0 0 0 0 0";        assert_eq "0 1 0 0 0 0" "$S" "apply_key: j scrolls down"
apply_key_into S "$UP" pick=1 offsets="1 2 3 4 5";    assert_eq "1 1 1 3 4 5" "$S" "apply_key: up scrolls only the picked column"
apply_key_into S k pick=1 offsets="0 0 0 0 0";        assert_eq "1 0 0 0 0 0" "$S" "apply_key: up stops at offset 0"
apply_key_into S x pick=2 offsets="1 2 3 4 5";        assert_eq "2 1 2 3 4 5" "$S" "apply_key: unknown key changes nothing"
apply_key_into S $'\033' pick=2 offsets="1 2 3 4 5";  assert_eq "2 1 2 3 4 5" "$S" "apply_key: bare ESC changes nothing"

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
