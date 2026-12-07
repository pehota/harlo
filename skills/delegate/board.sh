#!/bin/bash
#
# board.sh — kanban board of delegated tasks, in the terminal.
#
#   bash <skill dir>/board.sh        (q quits)
#
# Draws one card per task folder under DELEGATIONS_DIR that holds a task.md, in
# the column of its Status phase word: Plan | Doing | Checking | Needs you |
# Done (last DONE_DAYS days). Redraws itself every REFRESH_SEC seconds until q.
# The status and header parsers live in handoff-gate.sh (sourced through
# delegation-watch.sh). A frame costs a fixed number of process starts, however
# many task folders pile up: one awk pass over every task.md (task_rows, which
# also drops done tasks older than DONE_DAYS), one `hc ls --json` for every
# lead's liveness, and per visible card one date call. The layout itself runs
# in the shell, no forks.
#
# Shape: read tasks (impure) -> pure layout (column_of, warn_of, wrap_text,
# render_card, layout_board) -> draw. Sourcing this file only defines the
# functions; the loop runs only when executed, so test-board.sh can drive the
# pure functions with fixture values. Written for bash 3.2 (macOS).

set -u
. "$(dirname "${BASH_SOURCE[0]}")/delegation-watch.sh" || { echo "cannot source delegation-watch.sh" >&2; exit 1; }

# ---- config (override any of these with an env var of the same name) --------
# DELEGATIONS_DIR comes from delegation-watch.sh (same env override).
REFRESH_SEC="${REFRESH_SEC:-10}"   # redraw interval
DONE_DAYS="${DONE_DAYS:-3}"        # done tasks stay on the board this long
STALE_MIN="${STALE_MIN:-30}"       # not done or paused and Status not updated this long => warning
COLUMN_SEP=" | "                   # plain width, 3 chars; column_width and layout_board agree on it

# The ⚠ sign and the width maths need a UTF-8 locale (${#s} counts characters).
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in *UTF-8*|*utf8*) ;; *) export LC_ALL=en_US.UTF-8 ;; esac

# ---- date: GNU (Linux) and BSD (macOS) flavours -----------------------------------
# Detected once per run, not per card: GNU date takes -d, BSD date rejects it.
# Re-run it after PATH changes (the tests swap in a BSD stand-in).
detect_date_flavour() {
  if date -d @0 +%s >/dev/null 2>&1; then DATE_FLAVOUR=gnu; else DATE_FLAVOUR=bsd; fi
}
detect_date_flavour

# Print an epoch as a local `YYYY-MM-DD HH:MM` stamp. Args: <epoch>
stamp_of_epoch() {
  if [ "$DATE_FLAVOUR" = gnu ]; then date -d "@$1" '+%Y-%m-%d %H:%M'; else date -r "$1" '+%Y-%m-%d %H:%M'; fi
}

# Print the epoch of a local `YYYY-MM-DD HH:MM` stamp, "" if it does not parse.
# The shape is checked here because GNU date also takes "tomorrow" and "".
epoch_of_stamp() {
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}$ ]] || { echo ""; return; }
  if [ "$DATE_FLAVOUR" = gnu ]; then date -d "$1" +%s 2>/dev/null; else date -j -f '%Y-%m-%d %H:%M:%S' "$1:00" +%s 2>/dev/null; fi
}

# ---- pure: phase -> column, warning, age text -----------------------------------

# Set the variable named <var> to the column key of a task:
# plan|doing|checking|needs|done|hidden. No fork.
# Args: <var> <phase word> <minutes since Status Updated or "">
# Done shows only while Updated is within DONE_DAYS; an unknown word is Doing.
column_of_into() {
  local phase="$2" age="$3"
  case "$phase" in
    plan)                                         printf -v "$1" plan ;;
    verify|check|review)                          printf -v "$1" checking ;;
    paused)                                       printf -v "$1" needs ;;
    done)
      case "$age" in ''|*[!0-9]*) printf -v "$1" hidden; return ;; esac
      if [ "$age" -lt $((DONE_DAYS * 1440)) ]; then printf -v "$1" done; else printf -v "$1" hidden; fi ;;
    *)                                            printf -v "$1" doing ;;
  esac
}

# Print the column key of a task (see column_of_into). Args: <phase word> <minutes or "">
column_of() {
  local col
  column_of_into col "$1" "$2"
  echo "$col"
}

# Set the variable named <var> to yes when a card gets the ⚠ sign: the task is
# neither done nor paused (a paused lead always exits after its need-you ping)
# and either its lead is gone or Status Updated is older than STALE_MIN. No fork.
# Args: <var> <phase word> <lead live|gone> <minutes since Status Updated or "">
warn_of_into() {
  local phase="$2" lead="$3" age="$4"
  case "$phase" in done|paused) printf -v "$1" no; return ;; esac
  [ "$lead" = live ] || { printf -v "$1" yes; return; }
  case "$age" in ''|*[!0-9]*) printf -v "$1" no; return ;; esac
  if [ "$age" -gt "$STALE_MIN" ]; then printf -v "$1" yes; else printf -v "$1" no; fi
}

# Print yes or no (see warn_of_into). Args: <phase word> <lead live|gone> <minutes or "">
warn_of() {
  local warn
  warn_of_into warn "$1" "$2" "$3"
  echo "$warn"
}

# Set the variable named <var> to minutes as 12m, 3h or 2d ("?" when unknown). No fork.
# Args: <var> <minutes or "">
fmt_age_into() {
  case "$2" in ''|*[!0-9]*) printf -v "$1" '?'; return ;; esac
  if [ "$2" -lt 60 ]; then printf -v "$1" '%sm' "$2"
  elif [ "$2" -lt 1440 ]; then printf -v "$1" '%sh' $(($2 / 60))
  else printf -v "$1" '%sd' $(($2 / 1440)); fi
}

# Print minutes as 12m, 3h or 2d ("?" when unknown). Args: <minutes or "">
fmt_age() {
  local text
  fmt_age_into text "$1"
  echo "$text"
}

# ---- pure: text helpers ------------------------------------------------------------

# Set the variable named <var> to the number of visible characters of <text>:
# every SGR colour code (ESC [ digits and ; m) is stripped, the rest is counted.
# No fork, so layout code can call it per cell. Args: <var> <text>
vis_len_into() {
  local __rest="$2" __plain="" __esc=$'\033' __run __pre
  while [[ "$__rest" == *"$__esc["* ]]; do
    __pre="${__rest%%"$__esc["*}"
    __rest="${__rest#*"$__esc["}"
    __run="${__rest%%[!0-9;]*}"                     # the digits and ; after ESC [
    if [ "${__rest:${#__run}:1}" = m ]; then
      __plain="$__plain$__pre"
      __rest="${__rest:$((${#__run} + 1))}"
    else
      __plain="$__plain$__pre$__esc["
    fi
  done
  printf -v "$1" '%s' "$((${#__plain} + ${#__rest}))"
}

# Print the number of visible characters of a line (SGR colour codes do not count).
vis_len() {
  local n
  vis_len_into n "$1"
  echo "$n"
}

# Set the variable named <var> to <text> padded with spaces to <width> visible
# characters. No fork. Args: <var> <text> <width>
pad_into() {
  local n
  vis_len_into n "$2"
  printf -v "$1" '%s%*s' "$2" $(($3 > n ? $3 - n : 0)) ''
}

# Print <text> padded with spaces to <width> visible characters.
pad_to() {
  local padded
  pad_into padded "$1" "$2"
  printf '%s' "$padded"
}

# Append <text> wrapped to <width> characters to the variable named <var>, one
# line per row, each ending in a newline; a word longer than the width is split.
# No fork. Args: <var> <width> <text>
wrap_text_into() {
  local __out="${!1}" width="$2" line="" w
  [ "$width" -ge 1 ] || width=1
  set -f
  for w in $3; do
    while [ "${#w}" -gt "$width" ]; do
      [ -z "$line" ] || { __out="$__out$line"$'\n'; line=""; }
      __out="$__out${w:0:$width}"$'\n'
      w="${w:$width}"
    done
    if [ -z "$line" ]; then line="$w"
    elif [ $((${#line} + 1 + ${#w})) -le "$width" ]; then line="$line $w"
    else __out="$__out$line"$'\n'; line="$w"; fi
  done
  set +f
  [ -z "$line" ] || __out="$__out$line"$'\n'
  printf -v "$1" '%s' "$__out"
}

# Print <text> wrapped to <width> characters, one line per row; a word longer
# than the width is split. Args: <width> <text>
wrap_text() {
  local out=""
  wrap_text_into out "$1" "$2"
  printf '%s' "$out"
}

# ---- pure: task.md parsers (stdin = task.md or its Status line) ---------------------

# Print the human title: the first line `# <id> <title>` without `# <id> `.
title_of() {
  sed -n '1{s/^# *[^ ]* *//;p;q;}'
}

# Print the value of `<name>: <value>` from a Status line on stdin (| separated).
# Args: <name>, e.g. Now, Updated.
status_value() {
  awk -v k="$1" '
    {
      n = split($0, part, / *\| */)
      for (i = 1; i <= n; i++)
        if (index(part[i], k ": ") == 1) { print substr(part[i], length(k) + 3); break }
      exit
    }'
}

# Print the first open question (Q:) / its recommendation (rec:) from the
# `## Open questions (need you)` section. Args: q|rec
open_field() {
  awk -v want="$1" '
    /^## / { sec = ($0 ~ /^## Open questions/); next }
    sec {
      if (want == "q" && (i = index($0, "Q:"))) {
        s = substr($0, i + 2); j = index(s, "rec:"); if (j) s = substr(s, 1, j - 1)
      } else if (want == "rec" && (i = index($0, "rec:"))) {
        s = substr($0, i + 4)
      } else next
      gsub(/^ +| +$/, "", s); print s; exit
    }'
}
open_question() { open_field q; }
open_rec()      { open_field rec; }

# ---- pure: card and board layout -----------------------------------------------------

# Set the variable named <var> to one card, wrapped to a column width, one line
# per row. No fork. Args: <var> then key=value:
#   width title type lead(live|gone) age(12m) now id warn(yes|no)
#   paused(yes|no) q rec   (q and rec show only on paused cards)
# Order: title (⚠ prefix on warn), type/lead/age, Now, Q and rec, id last in dim.
render_card_into() {
  local __var="$1" __card="" __ids="" line
  local width=20 title="" type="" lead="" age="" now="" id="" warn=no paused=no q="" rec="" kv
  shift
  for kv in "$@"; do
    case "$kv" in
      width=*) width="${kv#*=}" ;;   title=*)  title="${kv#*=}" ;;
      type=*)  type="${kv#*=}" ;;    lead=*)   lead="${kv#*=}" ;;
      age=*)   age="${kv#*=}" ;;     now=*)    now="${kv#*=}" ;;
      id=*)    id="${kv#*=}" ;;      warn=*)   warn="${kv#*=}" ;;
      paused=*) paused="${kv#*=}" ;; q=*)      q="${kv#*=}" ;;
      rec=*)   rec="${kv#*=}" ;;
    esac
  done
  [ "$warn" = yes ] && title="⚠ $title"
  wrap_text_into __card "$width" "$title"
  wrap_text_into __card "$width" "$type $lead $age"
  [ -z "$now" ] || wrap_text_into __card "$width" "$now"
  if [ "$paused" = yes ]; then
    [ -z "$q" ] || wrap_text_into __card "$width" "Q: $q"
    [ -z "$rec" ] || wrap_text_into __card "$width" "rec: $rec"
  fi
  wrap_text_into __ids "$width" "$id"
  if [ -n "$__ids" ]; then
    while IFS= read -r line; do __card="$__card"$'\033[2m'"$line"$'\033[0m\n'; done <<< "${__ids%$'\n'}"
  fi
  printf -v "$__var" '%s' "$__card"
}

# Print one card (see render_card_into). Args key=value.
render_card() {
  local card
  render_card_into card "$@"
  printf '%s' "$card"
}

# Print the width of one column on a board of <total> characters (5 columns,
# 4 separators; never below 1).
column_width() {
  local w=$((($1 - 4 * ${#COLUMN_SEP}) / 5))
  [ "$w" -ge 1 ] || w=1
  echo "$w"
}

# Print the board: header, rule, then the five columns side by side. Args
# key=value: width plan doing checking needs done (each the cards of that
# column, already rendered to column_width, one line per row). No line is
# wider than width (down to 5 + 4 separators; narrower is not supported).
layout_board() {
  local width=80 kv i r rows=0 n colw total line text sep names
  local -a cell
  local -a body=("" "" "" "" "")
  names=(Plan Doing Checking "Needs you" Done)
  for kv in "$@"; do
    case "$kv" in
      width=*)    width="${kv#*=}" ;;    plan=*)  body[0]="${kv#*=}" ;;
      doing=*)    body[1]="${kv#*=}" ;;  checking=*) body[2]="${kv#*=}" ;;
      needs=*)    body[3]="${kv#*=}" ;;  done=*)  body[4]="${kv#*=}" ;;
    esac
  done
  colw="$(column_width "$width")"
  total=$((5 * colw + 4 * ${#COLUMN_SEP}))
  for i in 0 1 2 3 4; do
    r=0
    if [ -n "${body[$i]}" ]; then
      while IFS= read -r line; do cell[$((i * 10000 + r))]="$line"; r=$((r + 1)); done <<< "${body[$i]}"
    fi
    [ "$r" -le "$rows" ] || rows="$r"
  done
  line=""; sep=""
  for i in 0 1 2 3 4; do
    text="${names[$i]}"; text="${text:0:$colw}"
    pad_into text "$text" "$colw"
    line="$line${sep}$text"; sep="$COLUMN_SEP"
  done
  printf '%s\n' "${line%"${line##*[! ]}"}"
  printf '%*s\n' "$total" '' | tr ' ' '-'
  for ((r = 0; r < rows; r++)); do
    line=""; sep=""
    for i in 0 1 2 3 4; do
      text="${cell[$((i * 10000 + r))]:-}"
      if [ "$i" -lt 4 ]; then pad_into text "$text" "$colw"; fi
      line="$line${sep}${text}"; sep="$COLUMN_SEP"
    done
    printf '%s\n' "${line%"${line##*[! ]}"}"
  done
}

# Print <text> cut to <max> lines. Headers and rule (the first 2 lines) always
# stay; when lines are cut, the last kept line says how many are hidden.
# Trailing blank lines do not count. Args: <max lines> <width> <text>
fit_height() {
  local max="$1" width="$2" text="$3" line n i hidden marker
  local -a lines=()
  [ "$max" -ge 3 ] || max=3
  while IFS= read -r line; do lines[${#lines[@]}]="$line"; done <<< "$text"
  n=${#lines[@]}
  while [ "$n" -gt 0 ] && [ -z "${lines[$((n - 1))]}" ]; do n=$((n - 1)); done
  if [ "$n" -le "$max" ]; then
    for ((i = 0; i < n; i++)); do printf '%s\n' "${lines[$i]}"; done
    return
  fi
  for ((i = 0; i < max - 1; i++)); do printf '%s\n' "${lines[$i]}"; done
  hidden=$((n - (max - 1)))
  marker="… $hidden more lines, enlarge the terminal"
  printf '%s\n' "${marker:0:$width}"
}

# ---- impure: read the tasks, draw ---------------------------------------------------------

# Print the names of the live hc terminals, one per line: one `hc ls --json`
# for the whole frame. hc or jq failing, or bad JSON, prints nothing (every
# lead then reads as gone).
live_lead_names() {
  local names
  names="$(set -o pipefail; hc ls --json 2>/dev/null \
    | jq -r '.terminals[] | select(.state=="live") | .name // empty' 2>/dev/null)" || return 0
  [ -z "$names" ] || printf '%s\n' "$names"
}

# Set the variable named <var> to live when <lead name> is a line of <live
# names> (live_lead_names' output), else gone; an empty name is gone. Pure, no
# fork. Args: <var> <live names> <lead name>
lead_state_into() {
  local nl=$'\n'
  if [ -n "$3" ] && [[ "$nl$2$nl" == *"$nl$3$nl"* ]]; then printf -v "$1" live; else printf -v "$1" gone; fi
}

# Print minutes between a `YYYY-MM-DD HH:MM` stamp and <now epoch>, "" if it
# does not parse.
minutes_since() {
  local at
  at="$(epoch_of_stamp "$1")"
  [ -n "$at" ] || { echo ""; return; }
  echo $(((${2} - at) / 60))
}

# Print only the escape bytes that turn the screen showing <prev> into <next>
# (each a newline-separated frame). Cursor addressing only: no screen clear and
# no newline, so the last row cannot scroll the pane. Empty <prev> = full draw.
# Args: <prev> <next>
frame_diff() {
  local line n=0 m=0 r
  local -a old=() new=()
  if [ -n "$1" ]; then
    while IFS= read -r line || [ -n "$line" ]; do old[n]="$line"; n=$((n + 1)); done <<< "$1"
  fi
  if [ -n "$2" ]; then
    while IFS= read -r line || [ -n "$line" ]; do new[m]="$line"; m=$((m + 1)); done <<< "$2"
  fi
  for ((r = 0; r < m; r++)); do
    if [ "$r" -ge "$n" ] || [ "${old[r]}" != "${new[r]}" ]; then
      printf '\033[%d;1H%s\033[K' $((r + 1)) "${new[r]}"
    fi
  done
  for ((r = m; r < n; r++)); do
    printf '\033[%d;1H\033[K' $((r + 1))
  done
}

# Print the whole board for a terminal of <width> characters: one card per
# task.md under DELEGATIONS_DIR, in its column. Args: <width>
board_frame() {
  local width="$1" colw now_epoch cutoff live_names rows
  local id title type lead_name phase updated now_text q rec
  local age lead warn col card age_text paused
  local c_plan="" c_doing="" c_checking="" c_needs="" c_done=""
  colw="$(column_width "$width")"
  now_epoch="$(date +%s)"
  # Epoch maths, not `date -v-3d`: -v keeps the wall clock across a DST change,
  # while the card age below counts real minutes.
  cutoff="$(stamp_of_epoch $((now_epoch - DONE_DAYS * 86400)))"
  live_names="$(live_lead_names)"
  rows="$(task_rows "$cutoff" "$DELEGATIONS_DIR"/*/task.md)"
  [ -n "$rows" ] || { layout_board width="$width"; return; }
  while IFS=$'\x1f' read -r id title type lead_name phase updated now_text q rec; do
    age="$(minutes_since "$updated" "$now_epoch")"
    column_of_into col "$phase" "$age"
    [ "$col" != hidden ] || continue
    lead_state_into lead "$live_names" "$lead_name"
    warn_of_into warn "$phase" "$lead" "$age"
    paused=no
    if [ "$phase" = paused ]; then paused=yes; else q=""; rec=""; fi
    fmt_age_into age_text "$age"
    render_card_into card width="$colw" title="${title:-$id}" type="$type" \
      lead="$lead" age="$age_text" now="$now_text" id="$id" \
      warn="$warn" paused="$paused" q="$q" rec="$rec"
    card="${card%$'\n'}"$'\n'    # a card ends in one newline; add the blank line between cards
    case "$col" in
      plan)     c_plan="$c_plan$card"$'\n' ;;
      doing)    c_doing="$c_doing$card"$'\n' ;;
      checking) c_checking="$c_checking$card"$'\n' ;;
      needs)    c_needs="$c_needs$card"$'\n' ;;
      done)     c_done="$c_done$card"$'\n' ;;
    esac
  done <<< "$rows"
  layout_board width="$width" plan="$c_plan" doing="$c_doing" checking="$c_checking" needs="$c_needs" done="$c_done"
}

# Print the terminal width, read from the real terminal (80 when it cannot tell).
# tput inside $(...) with stderr redirected has no tty and answers 80, so ask /dev/tty.
term_width() {
  local w
  w="$(stty size </dev/tty 2>/dev/null)"
  w="${w##* }"
  case "$w" in ''|0|*[!0-9]*) w="$(tput cols </dev/tty 2>/dev/null)" ;; esac
  case "$w" in ''|*[!0-9]*) echo 80 ;; *) echo "$w" ;; esac
}

# Print the terminal height, read like term_width (24 when it cannot tell).
term_height() {
  local h
  h="$(stty size </dev/tty 2>/dev/null)"
  h="${h%% *}"
  case "$h" in ''|0|*[!0-9]*) h="$(tput lines </dev/tty 2>/dev/null)" ;; esac
  case "$h" in ''|*[!0-9]*) echo 24 ;; *) echo "$h" ;; esac
}

# Print the whole frame (board, blank line, footer) for a terminal of <width>
# x <height>, without writing to the terminal. One awk pass and one hc ls, so callers
# build it first and only then paint. Never taller than height - 1 rows.
# Args: <width> <height>
build_frame() {
  local width="$1" height="$2" footer
  # Reserve 3 lines: blank, footer, and one spare row so the last row never scrolls the pane.
  fit_height $((height - 3)) "$width" "$(board_frame "$width")"
  footer="q quits. Updated at $(date +%T)"
  printf '\n%s\n' "${footer:0:$width}"
}

# Print the bytes that put <next> on a screen showing <prev>. <full> = yes (first
# frame or a resized terminal) repaints every row, then wipes everything below
# the frame; no => only the changed rows. Never clears the whole screen.
# Args: <prev> <next> <full yes|no>
paint_frame() {
  local prev="$1" next="$2" full="$3" rows
  if [ "$full" = yes ]; then
    rows="$(printf '%s\n' "$next" | wc -l | tr -d ' ')"
    frame_diff "" "$next"
    printf '\033[%d;1H\033[J' $((rows + 1))
  else
    frame_diff "$prev" "$next"
  fi
}

# Draw once, to stdout (not a terminal on stdin).
draw_board() {
  local width height
  width="$(term_width)"
  height="$(term_height)"
  printf '%s\n' "$(build_frame "$width" "$height")"
}

# ---- main loop ------------------------------------------------------------------------------
# Not a terminal on stdin (a pipe, a test): draw once and exit.
board_main() {
  local key width height next prev="" prev_w="" prev_h="" full
  command -v hc >/dev/null && command -v jq >/dev/null \
    || { echo "board needs hc and jq on PATH" >&2; exit 1; }
  if [ ! -t 0 ]; then draw_board; return 0; fi
  SAVED_STTY="$(stty -g)"   # globals: the EXIT trap runs after this function returns
  LAST_ROW=""
  # Park the cursor on the last row and step below it, so the prompt lands under the board.
  trap 'tput cnorm; stty "$SAVED_STTY"; [ -z "$LAST_ROW" ] || printf "\033[%d;1H\n" "$LAST_ROW"' EXIT
  trap 'exit 0' INT TERM
  tput civis
  stty -echo
  while true; do
    width="$(term_width)"
    height="$(term_height)"
    # One column spare: a full-width row leaves the cursor at the edge, where \033[K would erase its last character.
    next="$(build_frame $((width - 1)) "$height")"
    full=no
    if [ "$width" != "$prev_w" ] || [ "$height" != "$prev_h" ]; then full=yes; fi
    paint_frame "$prev" "$next" "$full"
    prev="$next"; prev_w="$width"; prev_h="$height"; LAST_ROW="$height"
    if read -rsn1 -t "$REFRESH_SEC" key; then
      case "$key" in q|Q) break ;; esac
    fi
  done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  board_main "$@"
fi
