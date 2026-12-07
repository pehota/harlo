#!/bin/bash
#
# test-board.sh — pure unit tests for board.sh (no hc, no task files needed).
# Sources the board (main does not run when sourced) and asserts the column
# mapping, the warning rules, the age text, the wrapping, one card and the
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

# ---- lead lookup: one hc ls per frame ----------------------------------------------------
STUB_DIR="$(mktemp -d)"
cat > "$STUB_DIR/hc" <<'STUB'
#!/bin/bash
[ "$1" = ls ] && [ "$2" = --json ] || exit 3
case "${STUB_HC:-}" in
  fail)    exit 1 ;;
  invalid) echo 'not json' ;;
  partial) echo '{"terminals":[{"name":"t-a","state":"live"}'; exit 1 ;;
  *)       echo '{"terminals":[{"name":"t-live1","state":"live"},{"name":"t-fin","state":"finished"},{"state":"live","address":"t9"},{"name":null,"state":"live"},{"name":"t-live2","state":"live"}]}' ;;
esac
STUB
chmod +x "$STUB_DIR/hc"
LIVE="$(PATH="$STUB_DIR:$PATH" live_lead_names)"
assert_eq "t-live1|t-live2" "$(printf '%s\n' "$LIVE" | paste -sd'|' -)" "live_lead_names: live named terminals only, null and missing names skipped"
for mode in fail invalid partial; do
  assert_eq "" "$(STUB_HC=$mode PATH="$STUB_DIR:$PATH" live_lead_names)" "live_lead_names: hc $mode -> empty list"
done
lead_state_into S "$LIVE" t-live1;  assert_eq live "$S" "lead lookup: live name"
lead_state_into S "$LIVE" t-live2;  assert_eq live "$S" "lead lookup: last name in the list"
lead_state_into S "$LIVE" t-fin;    assert_eq gone "$S" "lead lookup: finished terminal is gone"
lead_state_into S "$LIVE" t-nope;   assert_eq gone "$S" "lead lookup: missing name is gone"
lead_state_into S "$LIVE" '';       assert_eq gone "$S" "lead lookup: empty name is gone"
lead_state_into S "$LIVE" t-live;   assert_eq gone "$S" "lead lookup: a prefix of a name is gone"
lead_state_into S "$LIVE" 't-*';    assert_eq gone "$S" "lead lookup: glob chars are literal"
lead_state_into S '' t-live1;       assert_eq gone "$S" "lead lookup: empty list is gone"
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

# ---- column_of: phase word (+ minutes since Updated) -> column --------------------
assert_eq plan     "$(column_of plan 5)"      "plan -> Plan"
for w in research meeting report implement execute commit; do
  assert_eq doing "$(column_of "$w" 5)" "$w -> Doing"
done
for w in verify check review; do
  assert_eq checking "$(column_of "$w" 5)" "$w -> Checking"
done
assert_eq needs  "$(column_of paused 5)"       "paused -> Needs you"
assert_eq doing  "$(column_of whatever 5)"     "unknown word -> Doing"
assert_eq doing  "$(column_of '' '')"          "no Status -> Doing"
assert_eq done   "$(column_of done 5)"         "done just now -> Done"
assert_eq done   "$(column_of done 4319)"      "done 3 days minus 1 min ago -> Done"
assert_eq hidden "$(column_of done 4320)"      "done 3 days ago -> hidden"
assert_eq hidden "$(column_of done 20000)"     "done older -> hidden"
assert_eq hidden "$(column_of done '')"        "done, no Updated -> hidden"

# ---- warn_of: <phase> <lead live|gone> <age minutes or ""> -> yes|no --------------
assert_eq no  "$(warn_of implement live 5)"   "live + fresh -> no warning"
assert_eq yes "$(warn_of implement gone 5)"   "lead gone, unfinished -> warning"
assert_eq yes "$(warn_of implement live 31)"  "Updated 31 min ago, unfinished -> warning"
assert_eq no  "$(warn_of implement live 30)"  "Updated exactly 30 min ago -> no warning"
assert_eq no  "$(warn_of done gone 9000)"     "done never warns (gone, old)"
assert_eq no  "$(warn_of paused gone 9000)"   "paused never warns (gone, old)"
assert_eq yes "$(warn_of '' gone '')"         "no Status, lead gone -> warning"
assert_eq no  "$(warn_of implement live '')"  "no Updated, lead live -> no warning"

# ---- fmt_age -----------------------------------------------------------------------
assert_eq 12m "$(fmt_age 12)"    "age 12 min"
assert_eq 59m "$(fmt_age 59)"    "age 59 min"
assert_eq 3h  "$(fmt_age 200)"   "age 200 min -> 3h"
assert_eq 2d  "$(fmt_age 3000)"  "age 3000 min -> 2d"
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

# ---- render_card --------------------------------------------------------------------
card="$(render_card width=14 title='Kanban board for delegated tasks' type=build lead=live age=12m now='waiting for the reviewer' id=b-1206-kanban-board warn=no)"
assert_fits 14 "$card" "card fits the column width 14"
assert_eq "Kanban board" "$(printf '%s\n' "$card" | sed -n 1p)" "card: title first, wrapped"
assert_has "build live 12m" "$card" "card: type, lead and age"
assert_has "waiting for" "$card" "card: Now text"
assert_has $'\033[2m' "$card" "card: id line has SGR 2 (dim)"
last="$(printf '%s\n' "$card" | grep -v '^ *$' | tail -n 1)"
assert_has $'\033[2m' "$last" "card: id is the last line"
assert_lacks "⚠" "$card" "card: no warning when warn=no"
card="$(render_card width=30 title='Short' type=build lead=gone age=2d now=x id=a-1 warn=yes)"
assert_eq "⚠ Short" "$(printf '%s\n' "$card" | sed -n 1p)" "card: warning prefix on the title"
card="$(render_card width=30 title='Short' type=build lead=live age=1m now=x id=a-1 warn=no q='Which option?' rec='option A' )"
assert_lacks "Which option?" "$card" "card: Q hidden unless paused (no needs flag)"
card="$(render_card width=30 title='Short' type=build lead=gone age=1m now=x id=a-1 warn=yes q='Which option?' rec='option A' paused=yes)"
assert_has "Q: Which option?" "$card" "paused card shows the question"
assert_has "rec: option A" "$card" "paused card shows the rec"
assert_fits 30 "$card" "paused card fits"

card="$(render_card width=40 title='Short' type=build lead=gone age=2d now='finished the work' id=a-1 warn=no)"
assert_eq "build gone 2d" "$(printf '%s\n' "$card" | sed -n 2p)" "done card: type, lead gone, age"
assert_has "finished the work" "$card" "done card: Now line"

# ---- layout_board -------------------------------------------------------------------
for width in 80 200 40; do
  colw="$(column_width "$width")"
  c="$(render_card width="$colw" title='A rather long task title that wraps a lot' type=build lead=gone age=3h now='doing a very long thing right now' id=b-9999-some-long-identifier warn=yes)"
  p="$(render_card width="$colw" title='Paused one' type=research lead=gone age=1d now='waiting' id=r-1-x warn=yes q='A long question that must wrap in the column' rec='a long recommendation that must wrap too' paused=yes)"
  board="$(layout_board width="$width" plan="$c" doing="$c" checking="$c" needs="$p" done="$c")"
  assert_fits "$width" "$board" "board at width $width fits"
  [ "$width" -lt 80 ] || assert_has "Needs you" "$board" "board at width $width has the Needs you header"
done
assert_has "Plan" "$(layout_board width=80)" "empty board still has headers"

# ---- fit_height ---------------------------------------------------------------------
tall="$(layout_board width=80 plan="$(printf 'card line %s\n' 1 2 3 4 5 6 7 8 9 10)")"
cut="$(fit_height 6 80 "$tall")"
assert_eq 6 "$(printf '%s\n' "$cut" | wc -l | tr -d ' ')" "fit_height: cut to 6 lines"
assert_eq "$(printf '%s\n' "$tall" | sed -n 1,2p)" "$(printf '%s\n' "$cut" | sed -n 1,2p)" "fit_height: header and rule kept"
assert_eq "… 7 more lines, enlarge the terminal" "$(printf '%s\n' "$cut" | tail -n 1)" "fit_height: marker counts hidden lines"
assert_fits 20 "$(fit_height 6 20 "$tall" | tail -n 1)" "fit_height: marker fits a narrow width"
fits="$(fit_height 50 80 "$tall")"
assert_lacks "more lines" "$fits" "fit_height: no marker when it fits"
assert_eq "$(printf '%s\n' "$tall" | sed '/^ *$/d' | wc -l | tr -d ' ')" "$(printf '%s\n' "$fits" | wc -l | tr -d ' ')" "fit_height: nothing cut when it fits"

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
  err_file="$(mktemp)"
  frame="$(DELEGATIONS_DIR="$FLAVOUR_TASKS" PATH="$FLAVOUR_HC:$PATH" board_frame 160 2>"$err_file")"
  err="$(cat "$err_file")"; rm -f "$err_file"
  assert_eq "" "$err" "$flavour date: a frame prints nothing on stderr"
  assert_has "b-1-fresh" "$frame" "$flavour date: fresh task is on the board"
  assert_has "build live 2m" "$frame" "$flavour date: fresh card age 2m"
  assert_has "build live 45m" "$frame" "$flavour date: stale card age 45m"
  assert_has "⚠ Title of b-2-stale" "$frame" "$flavour date: Status older than 30 min gets the warning"
  assert_lacks "⚠ Title of b-1-fresh" "$frame" "$flavour date: fresh Status has no warning"
  assert_has "b-3-done1d" "$frame" "$flavour date: done 1 day ago is shown"
  assert_lacks "b-4-done5d" "$frame" "$flavour date: done 5 days ago is hidden"
  unset TZ
}
check_date_flavour "$DATE_FLAVOUR"
if [ "$DATE_FLAVOUR" = gnu ]; then PATH="$BSD_DIR:$PATH" check_date_flavour bsd; fi
detect_date_flavour
rm -rf "$BSD_DIR" "$FLAVOUR_HC" "$FLAVOUR_TASKS"

# ---- build_frame footer -----------------------------------------------------------------
board_frame() { printf 'board\n'; }   # stub: no hc in unit tests
footer="$(build_frame 80 24 | tail -n 1)"
if [[ "$footer" =~ ^q\ quits\.\ Updated\ at\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]]; then ok "build_frame: footer is 'q quits. Updated at HH:MM:SS'"; else bad "build_frame: footer was '$footer'"; fi
assert_eq 7 "$(build_frame 6 24 | tail -n 1 | wc -c | tr -d ' ')" "build_frame: footer truncated to width (6 chars + newline)"

echo "---"
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
