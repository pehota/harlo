#!/bin/bash
#
# board.sh — kanban board of delegated tasks, in the terminal.
#
#   bash <skill dir>/board.sh        (q quits)
#
# Draws one card per task folder under DELEGATIONS_DIR that holds a task.md, in
# the column of its Status phase word: Plan | Doing | Checking | Needs you |
# Done (last DONE_DAYS days). Redraws itself every REFRESH_SEC seconds until q.
# A launching task (phase launching: /delegate is setting it up) is in Plan, dim, and
# turns yellow after LAUNCH_STALE_MIN. A done build that is not stopped or never
# launched waits for landing: Needs you, magenta, and never ages off the board; one
# that was is in Done, dim, as ✗ and its Now up to the first comma (✗ stopped by him, ✗ declined). A
# landed task is in Done, dim, and ages off like any done task. A landing task (land.sh was
# interrupted; the user reruns it) is in Needs you, magenta, ✓ → land: rerun to finish, never ages off.
# A card has 4 rows: step (sign and Now, or → next action, age right-aligned), title,
# type, <machine>/<lead> (render_card_into).
# The status and header parsers live in handoff-gate.sh (sourced through
# delegation-watch.sh). A frame costs a fixed number of process starts, however
# many task folders pile up: one awk pass over every task.md (task_rows, which
# also drops done and landed tasks older than DONE_DAYS), one `hc ls --json` per hc session
# (leads, plus default for legacy leads) for every lead's liveness, hc status and
# machine, and per visible card one date call (plus one task_field call for a
# queued card's After:). The layout itself runs in the shell, no forks.
#
# Shape: read tasks (impure) -> pure layout (column_of, state_of, wrap_text,
# render_card, layout_board) -> draw. Sourcing this file only defines the
# functions; the loop runs only when executed, so test-board.sh can drive the
# pure functions with fixture values. Written for bash 3.2 (macOS).

set -u
. "$(dirname "${BASH_SOURCE[0]}")/delegation-watch.sh" || { echo "cannot source delegation-watch.sh" >&2; exit 1; }

# ---- config (override any of these with an env var of the same name) --------
# DELEGATIONS_DIR comes from delegation-watch.sh (same env override).
REFRESH_SEC="${REFRESH_SEC:-10}"   # redraw interval
DONE_DAYS="${DONE_DAYS:-3}"        # done tasks stay on the board this long
STALE_MIN="${STALE_MIN:-30}"       # hc working and Status not updated this long => "no progress"
LAUNCH_STALE_MIN="${LAUNCH_STALE_MIN:-15}"   # launching and Status not updated this long => "setup stuck"
USE_COLOR="${USE_COLOR:-yes}"      # no = plain text, no ANSI (set to no when stdout is not a terminal)
FIELD_SEP=$'\x1f'                  # separates the fields of a live-lead line
COLUMN_SEP=" | "                   # plain width, 3 chars; column_width and layout_board agree on it

# The status signs and the width maths need a UTF-8 locale (${#s} counts characters).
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

# ---- pure: phase -> column, state, age text -----------------------------------

# Succeed when a task is a done build that waits for landing: phase done, type not
# research, Now not `stopped*` and not `*never launched*` (the match delegation-watch.sh
# makes at chain-cancel). Args: <phase word> <type> <Now>
waits_for_landing() {
  [ "$1" = done ] && [ "$2" != research ] || return 1
  case "$3" in stopped*|*"never launched"*) return 1 ;; esac
  return 0
}

# Set the variable named <var> to the column key of a task:
# plan|doing|checking|needs|done|hidden. No fork. A queued or launching task (not
# launched yet) is in Plan. A done build that waits for landing is in Needs you,
# whatever its age.
# Args: <var> then key=value: phase (Status phase word), age (minutes since Status
# Updated or ""), type (build|research), now (Status Now text)
# Done and landed show only while Updated is within DONE_DAYS; an unknown word is Doing.
column_of_into() {
  local __var="$1" phase="" age="" type="" now="" kv
  shift
  for kv in "$@"; do
    case "$kv" in
      phase=*) phase="${kv#*=}" ;; age=*) age="${kv#*=}" ;; type=*) type="${kv#*=}" ;; now=*) now="${kv#*=}" ;;
    esac
  done
  if waits_for_landing "$phase" "$type" "$now"; then printf -v "$__var" needs; return; fi
  case "$phase" in
    landing)                                      printf -v "$__var" needs ;;
    plan|queued|launching)                        printf -v "$__var" plan ;;
    verify|check|review)                          printf -v "$__var" checking ;;
    paused)                                       printf -v "$__var" needs ;;
    done|landed)
      case "$age" in ''|*[!0-9]*) printf -v "$__var" hidden; return ;; esac
      if [ "$age" -lt $((DONE_DAYS * 1440)) ]; then printf -v "$__var" done; else printf -v "$__var" hidden; fi ;;
    *)                                            printf -v "$__var" doing ;;
  esac
}

# Print the column key of a task (see column_of_into). Args key=value.
column_of() {
  local col
  column_of_into col "$@"
  echo "$col"
}

# Set the variable named <var> to the state of a card: "<rank><US><sign><US><text>".
# rank is the urgency: 0 red (broken), 1 magenta (my turn), 2 yellow (check),
# 3 green (fine), 4 dim (waiting or finished). Signs are single-width. No fork.
# Args: <var> then key=value:
#   phase  Status phase word        lead  live|gone       hc  hc status of the live lead
#   age    minutes since Updated    type  build|research  pred  After: of a queued task
#   now    Status Now text (a done build waits for landing unless it was stopped or never launched; then the card says why: the Now up to its first comma, e.g. declined)
# done, landed, landing, launching, paused and queued come from the phase (launching is yellow
# once age passes LAUNCH_STALE_MIN); a task in any other phase is
# judged by its lead: gone = dead, hc error = crashed, blocked = prompt, idle or
# done = stopped, working (or no status) = working, or no progress when Updated
# is older than STALE_MIN.
state_of_into() {
  local __var="$1" phase="" lead=gone hc="" age="" type="" pred="" now="" kv rank sign text
  shift
  for kv in "$@"; do
    case "$kv" in
      phase=*) phase="${kv#*=}" ;; lead=*) lead="${kv#*=}" ;; hc=*)   hc="${kv#*=}" ;;
      age=*)   age="${kv#*=}" ;;   type=*) type="${kv#*=}" ;; pred=*) pred="${kv#*=}" ;;
      now=*)   now="${kv#*=}" ;;
    esac
  done
  if waits_for_landing "$phase" "$type" "$now"; then rank=1; sign="✓"; text="done → land: ask your session"
  elif [ "$phase" = landing ]; then rank=1; sign="✓"; text="landing → land: rerun to finish"
  elif [ "$phase" = done ]; then
    rank=4; sign="✓"; text="done → read the report"
    [ "$type" = research ] || { sign="✗"; text="${now%%,*}"; }   # a build with nothing to land: its Now up to the first comma
  elif [ "$phase" = landed ]; then rank=4; sign="✓"; text="landed"
  elif [ "$phase" = launching ]; then
    rank=4; sign="…"; text="setting up"
    case "$age" in ''|*[!0-9]*) ;; *)
      if [ "$age" -gt "$LAUNCH_STALE_MIN" ]; then rank=2; sign="⧗"; text="setup stuck → check /delegate"; fi ;;
    esac
  elif [ "$phase" = paused ]; then rank=1; sign="?"; text="needs you → answer the ping"
  elif [ "$phase" = queued ]; then rank=4; sign="·"; text="queued → starts after ${pred:-its predecessor}"
  elif [ "$lead" != live ]; then rank=0; sign="✖"; text="dead → restart from task.md"
  else
    case "$hc" in
      error)     rank=0; sign="!"; text="crashed → read screen, restart" ;;
      blocked)   rank=1; sign="⊘"; text="prompt → attach, answer it" ;;
      idle|done) rank=2; sign="■"; text="stopped → read screen, nudge" ;;
      *)
        rank=3; sign="▶"; text="working"
        case "$age" in ''|*[!0-9]*) ;; *)
          if [ "$age" -gt "$STALE_MIN" ]; then rank=2; sign="⧗"; text="no progress ${STALE_MIN}m → read screen"; fi ;;
        esac ;;
    esac
  fi
  printf -v "$__var" '%s' "$rank$FIELD_SEP$sign$FIELD_SEP$text"
}

# Print the state of a card (see state_of_into). Args key=value.
state_of() {
  local state
  state_of_into state "$@"
  echo "$state"
}

# Set the variable named <var> to the ANSI colour code of an urgency rank:
# 0 red, 1 magenta, 2 yellow, 3 green, 4 dim. Args: <var> <rank>
color_of_into() {
  case "$2" in
    0) printf -v "$1" '%s' $'\033[31m' ;;
    1) printf -v "$1" '%s' $'\033[35m' ;;
    2) printf -v "$1" '%s' $'\033[33m' ;;
    3) printf -v "$1" '%s' $'\033[32m' ;;
    *) printf -v "$1" '%s' $'\033[2m' ;;
  esac
}

# Set the variable named <var> to minutes as 12m, 3h or 2d ("?" when unknown). No fork.
# Args: <var> <minutes or "">
fmt_age_into() {
  case "$2" in ''|*[!0-9]*) printf -v "$1" '?'; return ;; esac
  if [ "$2" -lt 60 ]; then printf -v "$1" '%sm' "$2"
  elif [ "$2" -lt 1440 ]; then printf -v "$1" '%sh' $(($2 / 60))
  else printf -v "$1" '%sd' $(($2 / 1440)); fi
}

# Set the variable named <var> to minutes in two units: 45m, 2h05 or 1d3h ("?" when unknown). No fork.
# Args: <var> <minutes or "">
fmt_total_into() {
  case "$2" in ''|*[!0-9]*) printf -v "$1" '?'; return ;; esac
  if [ "$2" -lt 60 ]; then printf -v "$1" '%sm' "$2"
  elif [ "$2" -lt 1440 ]; then printf -v "$1" '%sh%02d' $(($2 / 60)) $(($2 % 60))
  else printf -v "$1" '%sd%sh' $(($2 / 1440)) $(($2 % 1440 / 60)); fi
}

# Set the variable named <var> to the row 1 time "<age> (<total>)": the age in
# fmt_age_into's format, the total in fmt_total_into's, e.g. "12m (2h05)"; just the age when
# <total> is unknown. No fork.
# Args: <var> <age minutes> <total minutes or "">
fmt_time_into() {
  local __age __total
  fmt_age_into __age "$2"
  case "$3" in ''|*[!0-9]*) printf -v "$1" '%s' "$__age"; return ;; esac
  fmt_total_into __total "$3"
  printf -v "$1" '%s (%s)' "$__age" "$__total"
}

# Set the variable named <var> to whole minutes from <start epoch> to <end epoch>,
# "" when the start is unknown or after the end. No fork. Args: <var> <start> <end>
minutes_between_into() {
  case "$2$3" in *[!0-9]*|'') printf -v "$1" '%s' ''; return ;; esac
  if [ -z "$2" ] || [ "$3" -lt "$2" ]; then printf -v "$1" '%s' ''; else printf -v "$1" '%s' $((($3 - $2) / 60)); fi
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

# Print the path of every task.md among the args that has a `## Triage` heading
# and no `Verdict:` line between that heading and the next `## ` heading (the
# `## Verdict` section's `Verdict: PASS` lines do not count). One awk for any
# number of files. Args: task.md paths
triage_missing_files() {
  awk '
    function flush() { if (has && !got) print file }
    FNR == 1 { flush(); file = FILENAME; has = 0; got = 0; sec = 0 }
    /^## / { sec = ($0 ~ /^## Triage( |$)/); if (sec) has = 1; next }
    sec && /^Verdict:/ { got = 1 }
    END { flush() }' "$@"
}

# ---- pure: card and board layout -----------------------------------------------------

# Set the variable named <var> to one card of exactly 4 rows (a long title or path
# wraps onto more), wrapped to a column width, one line per row. No fork.
# Args: <var> then key=value:
#   width title type(build|research) age(12m, empty = none) now path(<machine>/<lead>) state notriage
#   state is state_of's "<rank>US<sign>US<text>"
#   notriage=yes shows "⚠ no triage" (yellow) in row 1 unless the state is rank 0 or 1
# Rows: 1 "<sign> <text>" in the urgency colour with the time (age text, e.g. "12m (2h05)"; a done card the total only, e.g. "2h05") right-aligned (text is the
# Now text for working, stopped, no-progress and queued cards, the state text (the Now up to its first comma) for a done build with nothing to land (✗), "→ <next action>" for dead,
# crashed, paused, prompt and done cards; an empty Now falls back to the state text
# (queued: "starts after <pred>", no →); a text too long for the line is cut and ends in …), 2 title, 3 type in grey 244,
# 4 path in dim. USE_COLOR=no drops every colour code and cuts nothing: row 1 wraps
# instead, the age after the text.
render_card_into() {
  local __var="$1" __card="" __paths="" __wrapped="" line rank="" sign="" text="" color="" end="" gap avail
  local width=20 title="" type="" age="" now="" path="" state="" notriage=no kv
  shift
  for kv in "$@"; do
    case "$kv" in
      width=*) width="${kv#*=}" ;;   title=*)  title="${kv#*=}" ;;
      type=*)  type="${kv#*=}" ;;    age=*)    age="${kv#*=}" ;;
      now=*)   now="${kv#*=}" ;;     path=*)   path="${kv#*=}" ;;
      state=*) state="${kv#*=}" ;;   notriage=*) notriage="${kv#*=}" ;;
    esac
  done
  [ -z "$state" ] || IFS="$FIELD_SEP" read -r rank sign text <<< "$state"
  # Row 1: the text. Signs ? ! ⊘ ✖ ✓ say what I must do (the part from → on); ▶ ■ ⧗ say what the lead is doing.
  case "$sign" in
    '?'|'!'|⊘|✖) text="${text#*→ }"; text="→ $text" ;;
    ✓) case "$text" in *"→ "*) text="→ ${text#*→ }" ;; esac ;;   # landed has no next action
    ✗) ;;                                                       # a done build with nothing to land: always the state text (stopped, declined), whatever Now says
    ·) if [ -n "$now" ]; then text="$now"; else text="${text#*→ }"; fi ;;   # queued: its Now, else "starts after <pred>"
    …) ;;                                                       # launching: always the state text, whatever Now says
    ⧗) case "$text" in "setup stuck"*) ;; *) [ -z "$now" ] || text="$now" ;; esac ;;
    *) [ -z "$now" ] || text="$now" ;;
  esac
  if [ "$notriage" = yes ] && { [ -z "$rank" ] || [ "$rank" -ge 2 ]; }; then rank=2; sign="⚠"; text="no triage"; fi
  if [ -n "$sign" ]; then
    if [ "$USE_COLOR" != no ]; then
      color_of_into color "$rank"; end=$'\033[0m'
      avail=$width; gap=""
      if [ -n "$age" ]; then
        avail=$((width - ${#age} - 1)); gap=" "
        if [ "$avail" -lt 2 ]; then avail=$width; age=""; gap=""; fi   # too narrow for the age
      fi
      line="$sign $text"
      [ "${#line}" -le "$avail" ] || line="${line:0:$((avail - 1))}…"
      [ -z "$age" ] || pad_into line "$line" "$avail"
      __card="$color$line$gap$age$end"$'\n'
    else
      wrap_text_into __card "$width" "$sign $text $age"
    fi
  fi
  wrap_text_into __card "$width" "$title"
  if [ -n "$type" ]; then
    color=""; end=""
    if [ "$USE_COLOR" != no ]; then color=$'\033[38;5;244m'; end=$'\033[0m'; fi
    __card="$__card$color${type:0:$width}$end"$'\n'
  fi
  wrap_text_into __paths "$width" "$path"
  if [ -n "$__paths" ]; then
    color=""; end=""
    if [ "$USE_COLOR" != no ]; then color=$'\033[2m'; end=$'\033[0m'; fi
    while IFS= read -r line; do __card="$__card$color$line$end"$'\n'; done <<< "${__paths%$'\n'}"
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

# Set the variable named <var> to the visible lines of one column (joined by
# newlines, no trailing newline), and the variable named <clamped> to the offset
# actually used. No fork. Args: <var> <clamped> <maxrows> <offset> <text> [colw]
# (colw, when given, cuts the indicator rows to that many characters)
# Window rule: trailing blank lines are dropped first. When the n lines fit in
# <maxrows> (or <maxrows> is 0, unlimited) all show, no indicators, offset 0.
# Otherwise the window is exactly <maxrows> rows: the top row is "↑ N more" (N
# lines hidden above, blank when N is 0), then maxrows - 2 lines from the
# offset, then the bottom row "↓ N more" (blank when N is 0). The offset is
# clamped to 0..n - (maxrows - 2), so the last line is reachable.
window_column_into() {
  local __var="$1" __clamp="$2" maxrows="$3" off="$4" n=0 i line out="" vis max below colw="${6:-0}" top="" bot=""
  local -a ln=()
  while IFS= read -r line; do ln[n]="$line"; n=$((n + 1)); done <<< "$5"
  while [ "$n" -gt 0 ] && [ -z "${ln[$((n - 1))]}" ]; do n=$((n - 1)); done
  if [ "$maxrows" -le 0 ] || [ "$n" -le "$maxrows" ]; then
    [ "$n" -eq 0 ] || out="${ln[0]}"
    for ((i = 1; i < n; i++)); do out="$out"$'\n'"${ln[$i]}"; done
    printf -v "$__var" '%s' "$out"; printf -v "$__clamp" 0
    return
  fi
  [ "$maxrows" -ge 3 ] || maxrows=3
  vis=$((maxrows - 2)); max=$((n - vis))
  case "$off" in ''|*[!0-9]*) off=0 ;; esac
  [ "$off" -le "$max" ] || off="$max"
  below=$((n - off - vis))
  if [ "$off" -gt 0 ]; then top="↑ ${off} more"; fi
  if [ "$below" -gt 0 ]; then bot="↓ ${below} more"; fi
  if [ "$colw" -gt 0 ]; then top="${top:0:$colw}"; bot="${bot:0:$colw}"; fi
  out="$top"
  for ((i = off; i < off + vis; i++)); do out="$out"$'\n'"${ln[$i]}"; done
  out="$out"$'\n'"$bot"
  printf -v "$__var" '%s' "$out"; printf -v "$__clamp" '%s' "$off"
}

# Set the variable named <var> to the board: header, rule, then the five
# columns side by side, each line ending in a newline. Args: <var> then
# key=value: width plan doing checking needs done (each the cards of that
# column, already rendered to column_width, one line per row), and optional
#   maxrows=<n>      body rows per column under header and rule (default 0 =
#                    show every line); a longer column scrolls (window_column_into)
#   offsets="a b c d e"  first visible line per column, in column order
#   pick=<0-4>       column whose header gets the "▶ " marker (default none)
#   clamped=<name>   variable set to the offsets actually used, "a b c d e"
# No line is wider than width (down to 5 + 4 separators; narrower is not supported).
layout_board_into() {
  local __var="$1" __clamp="" width=80 kv i r rows=0 colw total line text sep names out="" maxrows=0 pick=-1 used="" win cu
  local -a cell offs=(0 0 0 0 0)
  local -a body=("" "" "" "" "")
  shift
  names=(Plan Doing Checking "Needs you" Done)
  for kv in "$@"; do
    case "$kv" in
      width=*)    width="${kv#*=}" ;;    plan=*)  body[0]="${kv#*=}" ;;
      doing=*)    body[1]="${kv#*=}" ;;  checking=*) body[2]="${kv#*=}" ;;
      needs=*)    body[3]="${kv#*=}" ;;  done=*)  body[4]="${kv#*=}" ;;
      maxrows=*)  maxrows="${kv#*=}" ;;  pick=*)  pick="${kv#*=}" ;;
      offsets=*)  read -r -a offs <<< "${kv#*=}" ;;
      clamped=*)  __clamp="${kv#*=}" ;;
    esac
  done
  colw="$(column_width "$width")"
  total=$((5 * colw + 4 * ${#COLUMN_SEP}))
  for i in 0 1 2 3 4; do
    window_column_into win cu "$maxrows" "${offs[$i]:-0}" "${body[$i]}" "$colw"
    used="$used${used:+ }$cu"
    r=0
    if [ -n "$win" ]; then
      while IFS= read -r line; do cell[$((i * 10000 + r))]="$line"; r=$((r + 1)); done <<< "$win"
    fi
    [ "$r" -le "$rows" ] || rows="$r"
  done
  [ -z "$__clamp" ] || printf -v "$__clamp" '%s' "$used"
  line=""; sep=""
  for i in 0 1 2 3 4; do
    text="${names[$i]}"
    [ "$i" != "$pick" ] || text="▶ $text"
    text="${text:0:$colw}"
    pad_into text "$text" "$colw"
    line="$line${sep}$text"; sep="$COLUMN_SEP"
  done
  out="${line%"${line##*[! ]}"}"$'\n'
  out="$out$(printf '%*s' "$total" '' | tr ' ' '-')"$'\n'
  for ((r = 0; r < rows; r++)); do
    line=""; sep=""
    for i in 0 1 2 3 4; do
      text="${cell[$((i * 10000 + r))]:-}"
      if [ "$i" -lt 4 ]; then pad_into text "$text" "$colw"; fi
      line="$line${sep}${text}"; sep="$COLUMN_SEP"
    done
    out="$out${line%"${line##*[! ]}"}"$'\n'
  done
  printf -v "$__var" '%s' "$out"
}

# Print the board (see layout_board_into). Args key=value.
layout_board() {
  local board
  layout_board_into board "$@"
  printf '%s' "$board"
}

# ---- impure: read the tasks, draw ---------------------------------------------------------

# Print one line per live named hc terminal of one hc session:
# <name>US<session>US<hc status>US<machine> (status and machine empty when hc
# gives none). hc or jq failing, or bad JSON, prints nothing. Args: <hc session>
live_info_in() {
  local lines
  lines="$(set -o pipefail; HARLO_LEADS_SESSION="$1" hc_leads ls --json 2>/dev/null \
    | jq -r --arg s "$1" --arg u "$FIELD_SEP" \
      '.terminals[] | select(.state=="live" and (.name // "") != "") | [.name, $s, (.status // ""), (.machine // "")] | join($u)' 2>/dev/null)" || return 0
  [ -z "$lines" ] || printf '%s\n' "$lines"
}

# Print the live hc terminals, one line each (see live_info_in): one `hc ls
# --json` per session for the whole frame, the leads session plus the default
# session (leads launched before the leads session existed still live there).
# hc or jq failing, or bad JSON, prints nothing for that session (its leads then
# read as gone). A name in both sessions is found in the leads session first.
live_lead_info() {
  live_info_in "$HARLO_LEADS_SESSION"
  live_info_in default
}

# Set the variable named <var> to "<session>US<hc status>US<machine>" of the
# first line of <live info> (live_lead_info's output) whose name is <lead name>,
# else empty (the lead is gone); an empty name is gone. Pure, no fork.
# Args: <var> <live info> <lead name>
lead_info_into() {
  local nl=$'\n' all hit
  all="$nl$2"
  if [ -n "$3" ] && [[ "$all" == *"$nl$3$FIELD_SEP"* ]]; then
    hit="${all#*"$nl$3$FIELD_SEP"}"
    printf -v "$1" '%s' "${hit%%"$nl"*}"
  else
    printf -v "$1" '%s' ''
  fi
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

# Print task_rows output (stdin) newest Status Updated first. Ties break by id,
# A to Z. An empty or malformed Updated (not `YYYY-MM-DD HH:MM`) sorts last: its
# key is "0", which a plain reverse sort would otherwise put above digits when
# the text is a word. One awk and one sort per call, however many rows.
sort_rows() {
  local us=$'\x1f' d='[0-9]'
  awk -F"$us" -v us="$us" -v d="$d" '
    { s = $6; if (s !~ "^" d d d d "-" d d "-" d d " " d d ":" d d "$") s = "0"; print s us $0 }' \
    | sort -t "$us" -k1,1r -k2,2 \
    | cut -d "$us" -f2-
}

# Set the variable named <var> to the whole board for a terminal of <width>
# characters: one card per task.md under DELEGATIONS_DIR, in its column; inside a
# column the cards sit red, magenta, yellow, green, dim, each group newest Updated
# first. Extra key=value args go to layout_board_into (maxrows, offsets, pick,
# clamped). Args: <var> <width> [key=value...]
board_frame_into() {
  local __frame_var="$1" width="$2" colw now_epoch cutoff live_info rows host nl=$'\n'
  local id title type lead_name phase updated now_text q rec   # q and rec are read, not shown
  local age lead col card age_text end_epoch start_epoch total info session hc_status machine pred state rank ci i notriage no_triage_tasks
  local -a bucket=()
  shift 2
  local c_plan="" c_doing="" c_checking="" c_needs="" c_done=""
  colw="$(column_width "$width")"
  now_epoch="$(date +%s)"
  # Epoch maths, not `date -v-3d`: -v keeps the wall clock across a DST change,
  # while the card age below counts real minutes.
  cutoff="$(stamp_of_epoch $((now_epoch - DONE_DAYS * 86400)))"
  live_info="$(live_lead_info)"
  host="$(hostname -s)"
  # Task files with a Triage heading and no Verdict under it; one awk names them all.
  no_triage_tasks="$nl$(triage_missing_files "$DELEGATIONS_DIR"/*/task.md 2>/dev/null)$nl"
  rows="$(task_rows "$cutoff" "$DELEGATIONS_DIR"/*/task.md | sort_rows)"
  [ -n "$rows" ] || { layout_board_into "$__frame_var" width="$width" "$@"; return; }
  while IFS=$'\x1f' read -r id title type lead_name phase updated now_text q rec; do
    age="$(minutes_since "$updated" "$now_epoch")"
    column_of_into col phase="$phase" age="$age" type="$type" now="$now_text"
    [ "$col" != hidden ] || continue
    lead_info_into info "$live_info" "$lead_name"
    if [ -n "$info" ]; then
      IFS=$'\x1f' read -r session hc_status machine <<< "$info"   # session unused: the card drops it
      lead=live
    else
      lead=gone; hc_status=""; machine=""
    fi
    pred=""
    [ "$phase" != queued ] || pred="$(task_field "$DELEGATIONS_DIR/$id/task.md" After)"
    state_of_into state phase="$phase" lead="$lead" hc="$hc_status" age="$age" type="$type" pred="$pred" now="$now_text"
    rank="${state%%"$FIELD_SEP"*}"
    # The flag shows once the task is past plan (plan, queued, launching and no Status never flag).
    notriage=no
    case "$phase" in
      ''|plan|queued|launching) ;;
      *) case "$no_triage_tasks" in *"$nl$DELEGATIONS_DIR/$id/task.md$nl"*) notriage=yes ;; esac ;;
    esac
    # A queued task shows no time; a card with no lead shows – for it. The total runs from
    # the task start to now, or to Updated once the task is done. The start is the Created
    # field, else goal.txt's mtime (/delegate writes it once, at the start; legacy tasks).
    # A done card shows only the total, and no time when the start is unknown: its age
    # would keep growing after the task ended.
    age_text=""
    if [ "$phase" != queued ]; then
      end_epoch="$now_epoch"
      [ "$phase" != done ] && [ "$phase" != landed ] && [ "$phase" != landing ] || end_epoch="$(epoch_of_stamp "$updated")"
      start_epoch="$(epoch_of_stamp "$(task_field "$DELEGATIONS_DIR/$id/task.md" Created)")"
      # ponytail: one date fork per legacy card (no Created) per frame; done ones leave the board after 3 days, open ones keep the cost until they end
      [ -n "$start_epoch" ] || start_epoch="$(date -r "$DELEGATIONS_DIR/$id/goal.txt" +%s 2>/dev/null)"
      minutes_between_into total "$start_epoch" "$end_epoch"
      if [ "$phase" = done ] || [ "$phase" = landed ] || [ "$phase" = landing ]; then
        [ -z "$total" ] || fmt_total_into age_text "$total"
      else
        fmt_time_into age_text "$age" "$total"
      fi
    fi
    render_card_into card width="$colw" title="${title:-$id}" type="$type" \
      age="$age_text" now="$now_text" path="${machine:-$host}/${lead_name:-–}" \
      state="$state" notriage="$notriage"
    card="${card%$'\n'}"$'\n'    # a card ends in one newline; add the blank line between cards
    case "$col" in plan) ci=0 ;; doing) ci=1 ;; checking) ci=2 ;; needs) ci=3 ;; *) ci=4 ;; esac
    bucket[ci * 5 + rank]="${bucket[ci * 5 + rank]:-}$card"$'\n'
  done <<< "$rows"
  # rows came newest first, so each rank bucket is already newest first.
  for ((ci = 0; ci < 5; ci++)); do
    card=""
    for ((i = 0; i < 5; i++)); do card="$card${bucket[ci * 5 + i]:-}"; done
    case "$ci" in 0) c_plan="$card" ;; 1) c_doing="$card" ;; 2) c_checking="$card" ;; 3) c_needs="$card" ;; *) c_done="$card" ;; esac
  done
  layout_board_into "$__frame_var" width="$width" plan="$c_plan" doing="$c_doing" checking="$c_checking" needs="$c_needs" done="$c_done" "$@"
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

# Set the variable named <var> to the whole frame (board, blank line, footer) for
# a terminal of <width> x <height>, without writing to the terminal. One awk pass
# and one hc ls, so callers build it first and only then paint. Never taller than
# height - 1 rows (height 0: no limit): columns scroll inside the body (window_column_into). Extra
# key=value args (offsets, pick, clamped) go to layout_board_into.
# Args: <var> <width> <height> [key=value...]
build_frame_into() {
  local __var="$1" width="$2" height="$3" maxrows board footer
  shift 3
  # Reserve 3 lines: blank, footer, and one spare row so the last row never scrolls the pane.
  # Header and rule take 2 of the rest; a column body never gets under 3 rows.
  # Height 0 = no limit: every line shows, no indicators.
  if [ "$height" -le 0 ]; then maxrows=0; else maxrows=$((height - 5)); [ "$maxrows" -ge 3 ] || maxrows=3; fi
  board_frame_into board "$width" maxrows="$maxrows" "$@"
  footer="q quits. Updated at $(date +%T)"
  printf -v "$__var" '%s\n%s\n' "$board" "${footer:0:$width}"
}

# Print the whole frame (see build_frame_into). Args: <width> <height> [key=value...]
build_frame() {
  local frame
  build_frame_into frame "$@"
  printf '%s' "$frame"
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

# Draw once, to stdout (not a terminal on stdin): every card, uncut.
draw_board() {
  local width
  width="$(term_width)"
  printf '%s\n' "$(build_frame "$width" 0)"
}

# Apply one key to the picked column and the per-column scroll offsets.
# Left/right (or h/l) pick a column, clamped to 0..4 (no wrap); up/down (or k/j) move the
# picked column's offset by one line (the layout clamps the top end). Unknown keys change nothing.
# Result in <var>: "pick o0 o1 o2 o3 o4". Args: <var> <key> pick=<0..4> offsets="<o0..o4>"
apply_key_into() {
  local __var="$1" key="$2" pick=0 offsets="0 0 0 0 0" kv
  shift 2
  for kv in "$@"; do
    case "$kv" in pick=*) pick="${kv#pick=}" ;; offsets=*) offsets="${kv#offsets=}" ;; esac
  done
  local -a offs=($offsets)
  case "$key" in
    $'\033[D'|h) [ "$pick" -le 0 ] || pick=$((pick - 1)) ;;
    $'\033[C'|l) [ "$pick" -ge 4 ] || pick=$((pick + 1)) ;;
    $'\033[A'|k) [ "${offs[pick]}" -le 0 ] || offs[pick]=$((offs[pick] - 1)) ;;
    $'\033[B'|j) offs[pick]=$((offs[pick] + 1)) ;;
  esac
  printf -v "$__var" '%s %s' "$pick" "${offs[*]}"
}

# ---- main loop ------------------------------------------------------------------------------
# Not a terminal on stdin (a pipe, a test): draw once and exit.
board_main() {
  local key rest width height next prev="" prev_w="" prev_h="" full
  local pick=0 offs="0 0 0 0 0" clamped_offs state
  [ -t 1 ] || USE_COLOR=no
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
    # Not $(...): the clamped offsets must come back into this shell.
    build_frame_into next $((width - 1)) "$height" offsets="$offs" pick="$pick" clamped=clamped_offs
    offs="$clamped_offs"
    full=no
    if [ "$width" != "$prev_w" ] || [ "$height" != "$prev_h" ]; then full=yes; fi
    paint_frame "$prev" "$next" "$full"
    prev="$next"; prev_w="$width"; prev_h="$height"; LAST_ROW="$height"
    # Every key redraws at once, and every redraw re-reads the tasks, so steady key presses
    # cannot postpone the refresh. Arrows arrive as ESC [ A..D: read the other 2 bytes (whole seconds on bash 3.2).
    if read -rsn1 -t "$REFRESH_SEC" key; then
      if [ "$key" = $'\033' ]; then
        rest=""; read -rsn2 -t 1 rest || true
        key="$key$rest"
      fi
      case "$key" in q|Q) break ;; esac
      apply_key_into state "$key" pick="$pick" offsets="$offs"
      pick="${state%% *}"; offs="${state#* }"
    fi
  done
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  board_main "$@"
fi
