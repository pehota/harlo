#!/bin/bash
#
# cleanup.sh — the one script that stops and deletes what a task created. Every way a task ends calls it; no
# other script removes a task's checkout or branch. No model, and it can be rerun after a crash at any point.
# Design: docs/delegation/build-tasks.md (worktree lifecycle).
#
#   cleanup.sh add <kind> <value> [<id>]   record one thing the task made. <id> defaults to the task whose lead or role calls.
#                                          kinds: pid, container, worktree (an extra checkout), branch (<repo>:<name>),
#                                          path (a file or folder). Exit 0 `recorded: ...`, 1 refused, 2 usage.
#   cleanup.sh run <id>                    clean what the task's Status allows.
#   cleanup.sh check <id>                  exit 0 when it ran for the current state and nothing came after; else 1,
#                                          the reason on stderr. ping.sh asks before a done ping.
#   cleanup.sh sweep                       every ended task with a cleanup.list that is not cleaned for its state,
#                                          then the landed branches that nothing needs any more. Exit 0.
#
# The list, <task dir>/cleanup.list, is append-only and tab separated: `add <kind> <value> <extra>`, and
# `gone <kind> <value>` once removed. The last line of a kind and value decides, so a later run never deletes a
# same-named thing somebody made since.
#
# What `run` removes, by the state of the Status line:
#   done    (done, or pr with no round running)      what is listed, and tmp/
#   landed                                           that, the task's checkout, and build/<id> once nothing needs it
#   ended   (done: stopped, cancelled, declined or never launched)
#                                                    what is listed, tmp/ and the checkout; the branch stays
#   anything else: the task goes on, exit 1, nothing removed.
# Never removed: artifacts/, raw/, pr/ and every top-level file of the task folder (its records, which a scorecard
# written after the cleanup still reads).
# A thing that would lose work, or that cannot be checked (git, ps, the engine or hc fails), stays and is named:
#   removed: <kind> <value>
#   left: <kind> <value>: <why>
#   cleanup: <id> (<state>): <n> removed, <m> left
# Exit 0 also with things left. The same lines go to <task dir>/cleanup.md, written last.
#
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations), CLEANUP_WAIT_SEC (5: how long a process gets after TERM,
# and a lead to go), CLEANUP_LOCK_SEC (30). Both whole seconds.
#
# Sourcing this file only defines the functions; main runs only when executed.

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
CLEANUP_WAIT_SEC="${CLEANUP_WAIT_SEC:-5}"
CLEANUP_LOCK_SEC="${CLEANUP_LOCK_SEC:-30}"
CLEANUP_HERE="${BASH_SOURCE[0]%/*}"; [ "$CLEANUP_HERE" != "${BASH_SOURCE[0]}" ] || CLEANUP_HERE=.
CLEANUP_HERE="$(cd "$CLEANUP_HERE" && pwd)"

# status_line, status_word, status_now, header_field, own_line
. "$CLEANUP_HERE/handoff-gate.sh" || exit 1
# task_field, write_atomic, live_leads
. "$CLEANUP_HERE/hc-session.sh" || exit 1
# timeline_sync
. "$CLEANUP_HERE/timeline.sh" || exit 1

REMOVED="" LEFT="" N_REMOVED=0 N_LEFT=0 KEPT="" WHY="" CLEANUP_LOCKED=""
ID="" DD="" TDIR="" TASK_MD=""

refused() {
  echo "cleanup: refused: $*" >&2
  exit 1
}

# ---- the task ----------------------------------------------------------------------------------

physical_dir() { [ -n "$1" ] && (cd "$1" 2>/dev/null && pwd -P); }

# The physical path of a thing: its parent's, plus its own name (a symlink as the thing is not followed).
physical_path() {
  local p="$1" base parent
  case "$p" in /*) ;; *) p="$PWD/$p" ;; esac
  p="${p%/}"; base="${p##*/}"
  case "$base" in ''|.|..) return 1 ;; esac
  parent="$(physical_dir "${p%/*}/")" || return 1
  printf '%s\n' "${parent%/}/$base"
}

# A path as task.md holds it, `~` for the home folder.
expand_home() { printf '%s\n' "${1/#\~/$HOME}"; }

# Sets ID DD TDIR TASK_MD. Args: <id>
load_task() {
  ID="$1"
  case "$ID" in ''|*/*|.*) refused "not a task id: '$ID'" ;; esac
  DD="$(physical_dir "$DELEGATIONS_DIR")" || refused "no delegations folder $DELEGATIONS_DIR"
  TDIR="$DD/$ID"; TASK_MD="$TDIR/task.md"
  [ ! -L "$TDIR" ] && [ -f "$TASK_MD" ] || refused "no task $ID ($TASK_MD)"
}

# done, pr, landed or ended for a task that may be cleaned, nothing for one that goes on. Args: <task.md>
state_key() {
  local line phase now
  line="$(status_line < "$1")"
  phase="$(status_word "$line")"; now="$(status_now "$line")"
  case "$phase" in
    landed) echo landed ;;
    "done") case "$now" in stopped*|cancelled*|declined*|*"never launched"*) echo ended ;; *) echo "done" ;; esac ;;
    pr)
      [ -z "$(own_line "$1" "PR round")" ] || return 0
      case "$now" in "opening PR"|"publish round "*|"publishing round "*) return 0 ;; esac
      echo pr ;;
  esac
}

goes_on() {
  local line
  line="$(status_line < "$TASK_MD")"
  echo "the Status is '$(status_word "$line") | $(status_now "$line")', the task goes on, nothing removed"
}

# ---- results -----------------------------------------------------------------------------------

note_removed() {
  REMOVED="${REMOVED}removed: $1 $2"$'\n'
  N_REMOVED=$((N_REMOVED + 1))
}

note_left() {
  LEFT="${LEFT}left: $1 $2: $3"$'\n'
  N_LEFT=$((N_LEFT + 1))
}

mark_gone() { printf 'gone\t%s\t%s\n' "$1" "$2" >> "$TDIR/cleanup.list"; }

# The listed things of one kind that are not gone, `<value><TAB><extra>` each, in the order they were added.
listed() {
  [ -f "$TDIR/cleanup.list" ] || return 0
  KIND="$1" awk -F'\t' '
    $2 != ENVIRON["KIND"] { next }
    $1 == "add" { if (!($3 in seen)) { seen[$3] = 1; order[++n] = $3 } live[$3] = 1; extra[$3] = $4 }
    $1 == "gone" { delete live[$3] }
    END { for (i = 1; i <= n; i++) if (order[i] in live) print order[i] "\t" extra[order[i]] }
  ' "$TDIR/cleanup.list"
}

# Runs <function> <value> <extra> for each listed thing of <kind>. The function returns 0 removed, 2 already
# gone, 1 left (WHY says why).
each_listed() {
  local kind="$1" run="$2" value extra rc
  while IFS=$'\t' read -r value extra <&3; do
    [ -n "$value" ] || continue
    WHY=""
    "$run" "$value" "$extra"; rc=$?
    case "$rc" in
      0) note_removed "$kind" "$value${WHY:+ ($WHY)}"; mark_gone "$kind" "$value" ;;
      2) mark_gone "$kind" "$value" ;;
      *) note_left "$kind" "$value" "$WHY" ;;
    esac
  done 3<<< "$(listed "$kind")"
}

# ---- processes ---------------------------------------------------------------------------------

# When the process started, its identity: a reused pid started at another time. Returns 2 when there is no
# such process, 1 when ps cannot say.
started_at() {
  local out
  out="$(TZ=UTC LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null)"
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | sed 's/^ *//; s/ *$//'
    return 0
  fi
  ps -o pid= -p "$$" >/dev/null 2>&1 && return 2
  return 1
}

# True while <pid> is the process that started at <start>; a zombie has ended.
still_running() {
  [ "$(started_at "$1")" = "$2" ] || return 1
  case "$(ps -o state= -p "$1" 2>/dev/null)" in *Z*) return 1 ;; esac
}

# True for a container engine or hc, by command name. Also true when ps gives no name: then it is left alone.
never_stopped() {
  local field name
  for field in comm ucomm; do
    name="$(ps -o "$field=" -p "$1" 2>/dev/null | sed 's/ *$//')"
    [ -n "$name" ] || return 0
    name="${name##*/}"; name="${name#-}"
    case "$name" in
      podman*|docker*|com.docker*|containerd*|gvproxy|vfkit|krunkit|qemu*|colima|limactl|OrbStack*|hc) return 0 ;;
    esac
  done
  return 1
}

process_table() { ps -axo pid=,ppid= 2>/dev/null; }

# This process and its parents, one pid per line. Args: <process table>
own_ancestors() {
  printf '%s\n' "$1" | awk -v p="$$" '
    { parent[$1] = $2 }
    END { while (p > 1 && !(p in seen)) { seen[p] = 1; print p; p = parent[p] } }'
}

is_one_of() { case " $(printf '%s' "$2" | tr '\n' ' ') " in *" $1 "*) return 0 ;; esac; return 1; }

# Every descendant of <pid>, without engines (and what is below them) and without this process's own line.
# Args: <pid> <process table> <ancestors>
descendants_of() {
  local child
  for child in $(printf '%s\n' "$2" | awk -v p="$1" '$2 == p { print $1 }'); do
    ! is_one_of "$child" "$3" || continue
    ! never_stopped "$child" || continue
    echo "$child"
    descendants_of "$child" "$2" "$3"
  done
}

# Waits until none of the `<pid><TAB><start>` lines is running. Args: <lines> <ticks of 0.1 s>
wait_ended() {
  local lines="$1" ticks="$2" pid start alive
  while :; do
    alive=""
    while IFS=$'\t' read -r pid start; do
      [ -n "$pid" ] || continue
      ! still_running "$pid" "$start" || alive=yes
    done <<< "$lines"
    [ -n "$alive" ] || return 0
    [ "$ticks" -gt 0 ] || return 1
    ticks=$((ticks - 1))
    sleep 0.1
  done
}

# Args: <signal> <`<pid><TAB><start>` lines>
signal_running() {
  local sig="$1" pid start
  while IFS=$'\t' read -r pid start; do
    [ -n "$pid" ] || continue
    ! still_running "$pid" "$start" || kill "-$sig" "$pid" 2>/dev/null
  done <<< "$2"
}

# Stops the recorded process and what it started. Args: <pid> <start time>
remove_pid() {
  local pid="$1" start="$2" now rc table mine p lines=""
  now="$(started_at "$pid")"; rc=$?
  [ "$rc" -ne 2 ] || return 2
  [ "$rc" -eq 0 ] || { WHY="ps cannot say which program it is"; return 1; }
  [ "$now" = "$start" ] || return 2   # the id is another program's now
  still_running "$pid" "$start" || return 2
  ! never_stopped "$pid" || { WHY="a container engine or terminal server is never stopped"; return 1; }
  table="$(process_table)"
  [ -n "$table" ] || { WHY="ps cannot list the processes"; return 1; }
  mine="$(own_ancestors "$table")"
  ! is_one_of "$pid" "$mine" || { WHY="this cleanup runs below it"; return 1; }
  for p in "$pid" $(descendants_of "$pid" "$table" "$mine"); do
    now="$(started_at "$p")" || continue
    lines="$lines$p"$'\t'"$now"$'\n'
  done
  signal_running TERM "$lines"
  if ! wait_ended "$lines" $((CLEANUP_WAIT_SEC * 10)); then
    signal_running KILL "$lines"
    wait_ended "$lines" 20 || { WHY="still running after KILL"; return 1; }
  fi
}

# A running full check of the task: its own --stop-full ends it, only when the pid is still a run-checks.sh.
stop_full_check() {
  local pid cmd rc
  [ -f "$TDIR/full.pid" ] || return 0
  pid="$(cat "$TDIR/full.pid" 2>/dev/null)"
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  started_at "$pid" >/dev/null; rc=$?
  [ "$rc" -ne 2 ] || return 0
  cmd="$(ps -o command= -p "$pid" 2>/dev/null)"
  [ -n "$cmd" ] || { note_left "full check" "$pid" "ps cannot say which program it is"; return 0; }
  case "$cmd" in *run-checks.sh*) ;; *) return 0 ;; esac
  if bash "$CLEANUP_HERE/run-checks.sh" --stop-full "$TDIR" 2>/dev/null | grep -qx 'full: stopped'; then
    note_removed "full check" "$pid"
  else
    note_left "full check" "$pid" "it did not stop"
  fi
}

# ---- containers --------------------------------------------------------------------------------

# Args: <full id> <engine>. Never starts or stops an engine.
remove_container() {
  local id="$1" engine="$2" ids
  command -v "$engine" >/dev/null || { WHY="no $engine on PATH"; return 1; }
  ids="$("$engine" ps -aq --no-trunc 2>/dev/null)" || { WHY="$engine does not answer"; return 1; }
  printf '%s\n' "$ids" | grep -qxF -- "$id" || return 2
  "$engine" stop "$id" >/dev/null 2>&1
  "$engine" rm -v "$id" >/dev/null 2>&1 || { WHY="$engine could not remove it"; return 1; }
}

# ---- paths a task may create -------------------------------------------------------------------

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# True when <path> is <folder> or inside it.
within() { case "$1/" in "${2%/}/"*) return 0 ;; esac; return 1; }

# The `Repo:` main checkouts of all tasks, one per line.
task_repos() {
  local md repo
  for md in "$DD"/*/task.md; do
    [ -f "$md" ] || continue
    repo="$(task_field "$md" Repo)"
    case "$repo" in ''|-) continue ;; esac
    repo="$(expand_home "$repo")"
    physical_dir "$repo" || printf '%s\n' "$repo"
  done | sort -u
}

# The temp folders, lower case. A TMPDIR that holds the home folder or the tasks is no temp folder.
temp_roots() {
  local own root
  own="$(physical_dir "${TMPDIR:-}")" || own=""
  if [ -n "$own" ]; then
    root="$(lower "$own")"
    if [ "$root" = / ] || within "$(lower "$(physical_dir "$HOME")")" "$root" || within "$(lower "$DD")" "$root"; then own=""; fi
  fi
  for root in "$own" /tmp /private/tmp "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null)"; do
    root="$(physical_dir "$root")" || continue
    lower "$root"; echo
  done
}

# Prints why the task may not have created <physical path>; nothing when it may. Compared in lower case where
# it refuses, as macOS does not tell the cases apart. Args: <path> [<main checkout of a worktree>]
path_refusal() {
  local path="$1" p q root rel top dd intake allowed=""
  p="$(lower "$path")"
  dd="$(lower "$DD")"
  intake="$(physical_dir "$INTAKE_DIR")" || intake="$INTAKE_DIR"
  for q in "$(physical_dir "$HOME")" "$DD" "$intake" "${2:-}"; do
    [ -n "$q" ] || continue
    ! within "$(lower "$q")" "$p" || { echo "it is or holds $q"; return; }
  done
  while IFS= read -r q; do
    [ -n "$q" ] || continue
    if within "$p" "$(lower "$q")" || within "$(lower "$q")" "$p"; then echo "it is, holds or is inside the checkout $q"; return; fi
  done <<< "$(task_repos)"
  ! within "$p" "$(lower "$intake")" || { echo "it is inside the intake queue"; return; }
  if within "$p" "$dd"; then
    case "$path" in "$TDIR"/*) ;; *) echo "it is in the delegations folder, outside this task's own"; return ;; esac
    rel="${path#"$TDIR"/}"; top="$(lower "${rel%%/*}")"
    case "$top" in artifacts|raw|pr|pr-old-*|harness|harness.old|worktree) echo "$top/ holds the task's records"; return ;; esac
    [ "$(lower "$rel")" != tmp ] || { echo "tmp/ is emptied anyway"; return; }
    [ "$rel" != "${rel%%/*}" ] || [ -d "$path" ] || { echo "a file at the top of the task folder is a record"; return; }
    return
  fi
  while IFS= read -r root; do
    [ -n "$root" ] || continue
    ! within "$root" "$p" || { echo "it is or holds a temp folder"; return; }
    ! within "$p" "$root" || allowed=yes
  done <<< "$(temp_roots)"
  case "$p" in /private/var/folders/*/*/*/?*|/var/folders/*/*/*/?*) allowed=yes ;; esac
  [ -n "$allowed" ] || echo "it is outside the task folder and the temp folders"
}

# Deletes a file or folder, also through read-only folders (a Go module cache). Never follows a symlink.
delete_tree() {
  rm -rf "$1" 2>/dev/null
  if [ -e "$1" ] || [ -L "$1" ]; then
    find "$1" -type d -exec chmod u+rwx {} + 2>/dev/null
    rm -rf "$1" 2>/dev/null
  fi
  [ ! -e "$1" ] && [ ! -L "$1" ]
}

# ---- checkouts ---------------------------------------------------------------------------------

# True when git still lists the worktree. Args: <repo> <worktree>
worktree_registered() {
  local repo="$1" worktree="$2" physical
  physical="$(physical_path "$worktree")" || physical="$worktree"
  git -C "$repo" worktree list --porcelain | grep -qxF -e "worktree $worktree" -e "worktree $physical"
}

# `<HEAD> <branch ref or -> <locked or ->` of the worktree's registration in <repo>; nothing when it has none.
# Returns 1 when git cannot list them. Args: <repo> <worktree>
registration() {
  local list physical
  list="$(git -C "$1" worktree list --porcelain 2>/dev/null)" || return 1
  physical="$(physical_path "$2")" || physical="$2"
  printf '%s\n' "$list" | WT="$2" PHYSICAL="$physical" awk '
    function flush() { if (on) print head, branch, locked; on = 0 }
    /^worktree / { flush(); p = substr($0, 10); on = (p == ENVIRON["WT"] || p == ENVIRON["PHYSICAL"]); head = "-"; branch = "-"; locked = "-" }
    /^HEAD / { head = $2 }
    /^branch / { branch = $2 }
    /^locked/ { locked = "locked" }
    END { flush() }'
}

# Removes a half-deleted worktree directory that has lost its .git file (git
# refuses to remove it then). Only the exact registered worktree path, never
# the repo itself or a parent of it. Args: <repo> <worktree>
remove_gitless_dir() {
  local repo="$1" worktree="$2" physical_repo physical_wt
  [ -n "$worktree" ] || return 1
  physical_repo="$(cd "$repo" && pwd -P)" || return 1
  physical_wt="$(cd "$worktree" && pwd -P)" || return 1
  [ "$physical_wt" != / ] || return 1
  case "$physical_repo/" in "$physical_wt/"*) return 1 ;; esac
  worktree_registered "$repo" "$worktree" || return 1
  rm -rf "$worktree"
}

# The one proof for a forced removal: the worktree holds nothing but the rest of a removal that was cut off
# (its .git file is gone, or files are only missing).
only_deletions() {
  local out
  [ -e "$1/.git" ] || return 0
  out="$(git -C "$1" status --porcelain --untracked-files=normal)" || return 1
  [ -z "$(printf '%s' "$out" | grep -v '^ D ')" ]
}

# <task dir>/cleanup.removing names the checkouts a run has started to remove. Only for those, and for the
# checkout of a landed task, are missing files the rest of a removal; elsewhere the task may have deleted them.
removal_started() { grep -qxF -- "$1" "$TDIR/cleanup.removing" 2>/dev/null; }
start_removal() { removal_started "$1" || printf '%s\n' "$1" >> "$TDIR/cleanup.removing"; }
end_removal() {
  [ -f "$TDIR/cleanup.removing" ] || return 0
  grep -vxF -- "$1" "$TDIR/cleanup.removing" > "$TDIR/cleanup.removing.new"
  mv "$TDIR/cleanup.removing.new" "$TDIR/cleanup.removing"
  [ -s "$TDIR/cleanup.removing" ] || rm -f "$TDIR/cleanup.removing"
}

# Sets WHY when the commit of a checkout would be lost, or is not the task's to drop.
# Args: <repo> <HEAD> <branch ref> <own branch, "" for a recorded checkout>
check_head() {
  local repo="$1" head="$2" on="$3" own="$4" tip refs
  if [ -z "$own" ]; then
    refs="$(git -C "$repo" for-each-ref --contains "$head" --count=1 refs/heads refs/tags refs/remotes 2>/dev/null)"
    [ -n "$refs" ] || WHY="its commit $head is on no branch, tag or remote"
    return
  fi
  [ "$on" = "refs/heads/$own" ] || { WHY="its HEAD is not on $own"; return; }
  [ "$(state_key "$TASK_MD")" = landed ] || return 0
  tip="$(git -C "$repo" rev-parse -q --verify "refs/heads/$own")"
  [ -n "$tip" ] || { WHY="$own cannot be read"; return; }
  [ "$tip" = "$(own_line "$TASK_MD" Landed)" ] || git -C "$repo" merge-base --is-ancestor "$tip" refs/heads/main 2>/dev/null \
    || WHY="$own has commits that were not landed"
}

# The git folders of a checkout's submodules, one per line: git keeps them in the checkout's own admin folder, and an
# old or hand-made one lies in the submodule itself. Args: <worktree>
submodule_git_dirs() {
  local admin found path
  admin="$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null)" || return 1
  if [ -d "$admin/modules" ]; then
    found="$(find "$admin/modules" -type d -name objects -prune 2>/dev/null)" || return 1
    [ -z "$found" ] || printf '%s\n' "$found" | sed 's|/objects$||'
  fi
  found="$(git -C "$1" -c core.quotePath=false ls-files -s 2>/dev/null)" || return 1
  while IFS= read -r path; do
    [ ! -d "$1/$path/.git" ] || printf '%s\n' "$1/$path/.git"
  done <<< "$(printf '%s\n' "$found" | sed -n 's/^160000 [^\t]*'$'\t''//p')"
}

# Sets WHY when a submodule holds a commit (HEAD, a local branch, a stash) that is on no branch of its remote: the
# removal deletes its git folder too. Args: <worktree>
check_submodules() {
  local dirs dir name lost
  dirs="$(submodule_git_dirs "$1")" || { WHY="its submodules cannot be listed"; return; }
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    name="${dir##*/modules/}"; name="${name#"$1/"}"; name="${name%/.git}"
    lost="$(git --git-dir="$dir" --work-tree="$dir" rev-list --max-count=1 HEAD --branches --glob='refs/stas[h]' --not --remotes 2>/dev/null)" \
      || { WHY="git cannot read its submodule $name"; return; }
    [ -z "$lost" ] || { WHY="its submodule $name has commits that were not pushed"; return; }
  done <<< "$dirs"
}

# Removes one checkout, the task's own or a recorded one, when nothing would be lost. Returns 0 removed,
# 2 already gone, 1 kept (WHY). Args: <repo> <worktree> <own branch, "" for a recorded one>
remove_checkout() {
  local repo="$1" wt="$2" own="$3" reg head on locked status proven=""
  WHY=""
  [ ! -L "$wt" ] || { WHY="it is a symlink"; return 1; }
  if ! reg="$(registration "$repo" "$wt")"; then
    [ -e "$wt" ] || return 2
    WHY="git cannot list the checkouts of $repo"; return 1
  fi
  if [ ! -e "$wt" ]; then
    [ -z "$reg" ] || git -C "$repo" worktree remove "$wt" 2>/dev/null || { WHY="its folder is gone, but git keeps it (locked?)"; return 1; }
    end_removal "$wt"
    return 2
  fi
  [ -n "$reg" ] && [ ! -d "$wt/.git" ] || { WHY="not a linked checkout of $repo"; return 1; }
  read -r head on locked <<< "$reg"
  [ "$locked" = - ] || { WHY="it is locked"; return 1; }
  if removal_started "$wt" || { [ -n "$own" ] && [ "$(state_key "$TASK_MD")" = landed ]; }; then proven=yes; fi
  if [ -e "$wt/.git" ]; then
    status="$(git -C "$wt" status --porcelain --untracked-files=normal --ignore-submodules=none 2>/dev/null)" \
      || { WHY="git cannot read it"; return 1; }
    [ -z "$status" ] || { [ -n "$proven" ] && only_deletions "$wt"; } || { WHY="it has uncommitted work"; return 1; }
    check_submodules "$wt"
    [ -z "$WHY" ] || return 1
  else
    [ -n "$proven" ] || { WHY="its .git file is gone, so uncommitted work cannot be ruled out"; return 1; }
  fi
  check_head "$repo" "$head" "$on" "$own"
  [ -z "$WHY" ] || return 1
  start_removal "$wt"
  git -C "$repo" worktree remove "$wt" 2>/dev/null \
    || { only_deletions "$wt" && git -C "$repo" worktree remove --force "$wt" 2>/dev/null; } \
    || { [ ! -e "$wt/.git" ] && remove_gitless_dir "$repo" "$wt"; }
  [ -e "$wt" ] || ! worktree_registered "$repo" "$wt" || git -C "$repo" worktree remove "$wt" 2>/dev/null
  if [ ! -e "$wt" ] && ! worktree_registered "$repo" "$wt"; then
    end_removal "$wt"
    return 0
  fi
  WHY="git could not remove it"
  return 1
}

# The main checkout of the linked worktree whose top is <dir>; returns 1 when it is not one.
linked_main() {
  local top gitdir common
  [ -f "$1/.git" ] || return 1
  top="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" || return 1
  [ "$(physical_dir "$top")" = "$(physical_dir "$1")" ] || return 1
  gitdir="$(cd "$1" && cd "$(git rev-parse --git-dir 2>/dev/null)" && pwd -P)" || return 1
  common="$(cd "$1" && cd "$(git rev-parse --git-common-dir 2>/dev/null)" && pwd -P)" || return 1
  [ "$gitdir" != "$common" ] || return 1
  case "$common" in
    */.git) printf '%s\n' "${common%/.git}" ;;
    *) git -C "$1" worktree list --porcelain | sed -n '1s/^worktree //p' ;;
  esac
}

is_kept() { printf '%s' "$KEPT" | grep -qxF -- "$1"; }

# True when <folder> is or holds a checkout that stays.
holds_kept() {
  local wt
  while IFS= read -r wt; do
    [ -n "$wt" ] || continue
    ! within "$wt" "$1" || return 0
  done <<< "$KEPT"
  return 1
}

keep_checkout() { note_left worktree "$1" "$2"; KEPT="$KEPT$1"$'\n'; }

# A checkout below a folder that is about to go, treated like a recorded one. Args: <main checkout> <worktree>
remove_found_checkout() {
  local rc
  ! is_kept "$2" || return 0
  remove_checkout "$1" "$2" ""; rc=$?
  case "$rc" in
    0) note_removed worktree "$2" ;;
    1) keep_checkout "$2" "$WHY" ;;
  esac
}

# The checkouts of the task's Repo that are registered below <folder>. Args: <folder>
remove_registered_below() {
  local folder="$1" repo list wt
  repo="$(expand_home "$(task_field "$TASK_MD" Repo)")"
  [ -e "$repo/.git" ] || return 0
  list="$(git -C "$repo" worktree list --porcelain 2>/dev/null)" || return 1
  while IFS= read -r wt <&4; do
    case "$wt" in "$folder"/*) remove_found_checkout "$repo" "$wt" ;; esac
  done 4<<< "$(printf '%s\n' "$list" | sed -n 's/^worktree //p')"
}

# The linked checkouts of any repo that lie below <folder>, by their .git files. A submodule is none. One of a
# repo that lies below <folder> too is part of a trial that goes as a whole. Args: <folder>
remove_on_disk_below() {
  local folder="$1" found file wt main gitdir
  found="$(find "$folder" -type f -name .git 2>/dev/null)" || return 1
  while IFS= read -r file <&5; do
    [ -n "$file" ] || continue
    wt="${file%/.git}"
    if git -C "$wt" rev-parse --git-dir >/dev/null 2>&1; then
      main="$(linked_main "$wt")" || continue
      within "$main" "$folder" || remove_found_checkout "$main" "$wt"
    elif [ -e "$file" ]; then
      gitdir="$(sed -n '1s/^gitdir: //p' "$file" 2>/dev/null)"
      case "$gitdir" in ''|/*) ;; *) gitdir="$wt/$gitdir" ;; esac
      case "$gitdir/" in */../*) gitdir="" ;; esac   # may lead out of the folder
      { [ -n "$gitdir" ] && within "$gitdir" "$folder"; } || is_kept "$wt" \
        || keep_checkout "$wt" "git cannot read its .git file, so uncommitted work cannot be ruled out"
    fi
  done 5<<< "$found"
}

# Removes the checkouts below <folder> that would lose nothing; the ones that stay are added to KEPT. Returns 1,
# with WHY, when they cannot all be found: then the folder stays. Args: <folder>
remove_checkouts_below() {
  remove_registered_below "$1" || { WHY="git cannot list the checkouts below it"; return 1; }
  remove_on_disk_below "$1" || { WHY="its checkouts cannot be searched for"; return 1; }
  WHY=""
}

# ---- recorded checkouts, paths and branches ----------------------------------------------------

# Sets WHY when the recorded path cannot be removed as it is now. Args: <path> [<main checkout>]
check_recorded_path() {
  local now
  WHY=""
  [ ! -L "$1" ] || { WHY="it is a symlink"; return; }
  now="$(physical_path "$1")" || { WHY="its folder cannot be read"; return; }
  [ "$now" = "$1" ] || { WHY="it leads to another place now ($now)"; return; }
  WHY="$(path_refusal "$1" "${2:-}")"
}

# Args: <path> <main checkout>
remove_listed_worktree() {
  local wt="$1" main="$2" rc
  if [ -e "$wt" ] || [ -L "$wt" ]; then
    check_recorded_path "$wt" "$main"
    [ -z "$WHY" ] || { KEPT="$KEPT$wt"$'\n'; return 1; }
  fi
  remove_checkout "$main" "$wt" ""; rc=$?
  [ "$rc" -ne 1 ] || KEPT="$KEPT$wt"$'\n'
  return "$rc"
}

# Args: <path>
remove_listed_path() {
  local path="$1"
  [ -e "$path" ] || [ -L "$path" ] || return 2
  check_recorded_path "$path"
  [ -z "$WHY" ] || return 1
  ! linked_main "$path" >/dev/null || { WHY="it is a checkout: record it as a worktree"; return 1; }
  if [ -d "$path" ]; then
    remove_checkouts_below "$path" || return 1
    ! holds_kept "$path" || { WHY="it holds a checkout that stays"; return 1; }
  fi
  delete_tree "$path" || { WHY="could not delete all of it"; return 1; }
}

# The main checkout of a repo, the first worktree git lists.
main_checkout() {
  local top
  top="$(git -C "$1" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')"
  physical_dir "$top"
}

# Prints why the task may not delete <name> in <main checkout>; nothing when it may. The branch must be one
# the task made: its oldest reflog entry is not older than the task.
branch_refusal() {
  local main="$1" name="$2" created oldest
  case "$name" in main|master|build/*) echo "$name is never deleted this way"; return ;; esac
  [ "$(git -C "$main" symbolic-ref -q --short HEAD 2>/dev/null)" != "$name" ] || { echo "$main is on it"; return; }
  created="$(task_field "$TASK_MD" Created)"
  oldest="$(git -C "$main" log -g --date=format-local:'%Y-%m-%d %H:%M' --format='%gd' "refs/heads/$name" -- 2>/dev/null | tail -n 1)"
  oldest="${oldest##*@\{}"; oldest="${oldest%\}}"
  [ -n "$created" ] && [ -n "$oldest" ] || { echo "it cannot be told whether the task made it (no Created: or no reflog)"; return; }
  [[ ! "$oldest" < "$created" ]] || echo "it is older than the task"
}

# Args: <main checkout>:<name> <main checkout>
remove_listed_branch() {
  local name="${1##*:}" main="$2" sha rc
  [ -d "$main" ] || { WHY="no repo at $main"; return 1; }
  sha="$(git -C "$main" rev-parse -q --verify "refs/heads/$name" 2>/dev/null)"; rc=$?
  [ "$rc" -ne 1 ] || return 2
  [ "$rc" -eq 0 ] || { WHY="git cannot read $main"; return 1; }
  WHY="$(branch_refusal "$main" "$name")"
  [ -z "$WHY" ] || return 1
  git -C "$main" branch -q -D "$name" 2>/dev/null || { WHY="git could not delete it (checked out somewhere?)"; return 1; }
  WHY="was $sha"
}

# ---- tmp/ --------------------------------------------------------------------------------------

clean_tmp() {
  local tmp="$TDIR/tmp" entry any=""
  if [ -L "$tmp" ]; then note_left tmp "$tmp" "it is a symlink, not followed"; return; fi
  [ -d "$tmp" ] || return 0
  for entry in "$tmp"/* "$tmp"/.[!.]* "$tmp"/..?*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    ! holds_kept "$entry" || continue
    if delete_tree "$entry"; then any=yes; else note_left tmp "$entry" "could not delete all of it"; fi
  done
  [ -z "$any" ] || note_removed tmp "$tmp"
  rmdir "$tmp" 2>/dev/null
}

# ---- the landed branch -------------------------------------------------------------------------

# Print `repo id worktree sha` (\x1f-separated, sorted by repo) for each landed build with a `Landed:` line
# whose branch no unfinished task needs: every task naming it in After: is landed, or done and will not run
# again (stopped, never launched, cancelled, or research, which never lands). One awk over every task.md.
landed_builds() {
  local file files=()
  for file in "$DELEGATIONS_DIR"/*/task.md; do
    [ -r "$file" ] && files+=("$file")
  done
  [ ${#files[@]} -gt 0 ] || return 0
  awk '
    function value(line, k,   n, part, i) {         # header_field
      n = split(line, part, / *\| */)
      for (i = 1; i <= n; i++)
        if (index(part[i], k ": ") == 1) return substr(part[i], length(k) + 3)
      return ""
    }
    FNR == 1 { id = FILENAME; sub(/\/task\.md$/, "", id); sub(/.*\//, "", id); ids[id] = 1; header = 1 }
    /^## / { header = 0 }
    !header { next }
    /^Status:/ && !(id in phase) { s = $0; sub(/^Status: */, "", s); now[id] = value(s, "Now"); sub(/[ |].*/, "", s); phase[id] = s }
    /^Type:/ && !(id in type) { type[id] = value($0, "Type") }
    /^Repo:/ && !(id in repo) { repo[id] = value($0, "Repo"); worktree[id] = value($0, "Worktree"); after[id] = value($0, "After") }
    /^Landed:/ && !(id in sha) { sha[id] = $2 }
    END {
      for (id in ids) {
        if (phase[id] == "landed") continue
        if (phase[id] == "done" && (type[id] == "research" || now[id] ~ /^(stopped|cancelled)|never launched/)) continue
        n = split(after[id], pred, /[ ,]+/)
        for (i = 1; i <= n; i++) needed[pred[i]] = 1
      }
      for (id in sha)
        if (type[id] == "build" && phase[id] == "landed" && !(id in needed))
          printf "%s\037%s\037%s\037%s\n", repo[id], id, worktree[id], sha[id]
    }' "${files[@]}" | sort
}

# Delete build/<id> of the landed_builds that are scored, whose worktree is gone, that no worktree has
# checked out and whose tip is still the recorded one. One git call per repo lists its build branches, so a
# branch already deleted costs nothing more. update-ref deletes only while the tip is that sha.
# Args: [<the one id to look at>]
delete_landed_branches() {
  local repo id worktree sha listed="" branches=""
  while IFS=$'\037' read -r repo id worktree sha; do
    [ -z "${1:-}" ] || [ "$id" = "$1" ] || continue
    [ -f "$DELEGATIONS_DIR/$id/scorecard.md" ] || continue
    repo="$(expand_home "$repo")"; worktree="$(expand_home "$worktree")"
    [ ! -e "$worktree" ] || continue
    if [ "$repo" != "$listed" ]; then
      listed="$repo"
      branches=$'\n'"$(git -C "$repo" for-each-ref --format='%(refname) %(objectname) %(worktreepath)' refs/heads/build/ 2>/dev/null)"$'\n'
    fi
    # the whole line, ending in an empty worktree path: the tip is the recorded one and it is checked out nowhere
    case "$branches" in *$'\n'"refs/heads/build/$id $sha "$'\n'*) ;; *) continue ;; esac
    git -C "$repo" update-ref -d "refs/heads/build/$id" "$sha" 2>/dev/null || continue
    git -C "$repo" config --remove-section "branch.build/$id" >/dev/null 2>&1   # tracking of a branch from origin/main
    note_removed branch "$repo:build/$id (was $sha)"
  done <<< "$(landed_builds)"
}

# ---- run ---------------------------------------------------------------------------------------

unlock() {
  [ -n "$CLEANUP_LOCKED" ] || return 0
  rm -f "$CLEANUP_LOCKED/pid"; rmdir "$CLEANUP_LOCKED" 2>/dev/null
  CLEANUP_LOCKED=""
}

# <task dir>/cleanup.lock holds its writer's pid; a dead one's is taken over, as is an old one without a pid.
lock_task() {
  local lock="$TDIR/cleanup.lock" tries=$((CLEANUP_LOCK_SEC * 20)) holder
  while ! mkdir "$lock" 2>/dev/null; do
    holder="$(cat "$lock/pid" 2>/dev/null)"
    if { [ -n "$holder" ] && ! kill -0 "$holder" 2>/dev/null; } \
      || { [ -z "$holder" ] && [ -n "$(find "$lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; }; then
      rm -f "$lock/pid"; rmdir "$lock" 2>/dev/null
      continue
    fi
    [ "$tries" -gt 0 ] || return 1
    tries=$((tries - 1))
    sleep 0.05
  done
  echo "$$" > "$lock/pid"
  CLEANUP_LOCKED="$lock"
}

# An ended task's lead must be gone first: its checkout is about to go.
wait_leads_gone() {
  local live tries=$((CLEANUP_WAIT_SEC * 10))
  while :; do
    live="$(live_leads "$TASK_MD" "$ID")" || refused "cannot tell whether a lead of $ID still runs, nothing removed"
    [ -n "$live" ] || return 0
    [ "$tries" -gt 0 ] || refused "the lead $(printf '%s' "$live" | tr '\n' ' ') of $ID is still live, nothing removed"
    tries=$((tries - 1))
    sleep 0.1
  done
}

added_count() { [ ! -f "$TDIR/cleanup.list" ] || grep -c '^add' "$TDIR/cleanup.list" 2>/dev/null; }

remove_own_checkout() {
  local repo wt rc
  wt="$(task_field "$TASK_MD" Worktree)"
  case "$wt" in ''|-) return 0 ;; esac
  wt="$(expand_home "$wt")"
  repo="$(expand_home "$(task_field "$TASK_MD" Repo)")"
  if [ ! -d "$repo" ]; then
    [ ! -e "$wt" ] || note_left checkout "$wt" "no repo at $repo"
    return 0
  fi
  remove_checkout "$repo" "$wt" "build/$ID"; rc=$?
  case "$rc" in
    0) note_removed checkout "$wt" ;;
    1) note_left checkout "$wt" "$WHY" ;;
  esac
}

cmd_run() {
  local key added summary tmp_unknown=""
  load_task "$1"
  [ -n "$(state_key "$TASK_MD")" ] || refused "$(goes_on)"
  trap unlock EXIT
  lock_task || refused "another cleanup of $ID is running"
  key="$(state_key "$TASK_MD")"
  [ -n "$key" ] || refused "$(goes_on)"
  timeline_sync "$TASK_MD" late   # every end comes through here
  [ "$key" != ended ] || wait_leads_gone
  [ ! -e "$TDIR/cleanup.md" ] || rm -f "$TDIR/cleanup.md"
  added="$(added_count)"
  stop_full_check
  each_listed pid remove_pid
  each_listed container remove_container
  each_listed worktree remove_listed_worktree
  if [ -d "$TDIR/tmp" ] && [ ! -L "$TDIR/tmp" ] && ! remove_checkouts_below "$TDIR/tmp"; then
    note_left tmp "$TDIR/tmp" "$WHY"
    tmp_unknown=yes
  fi
  each_listed path remove_listed_path
  each_listed branch remove_listed_branch
  [ -n "$tmp_unknown" ] || clean_tmp
  case "$key" in landed|ended) remove_own_checkout ;; esac
  [ "$key" != landed ] || delete_landed_branches "$ID"
  summary="cleanup: $ID ($key): $N_REMOVED removed, $N_LEFT left"
  printf '%s%s%s\n' "$REMOVED" "$LEFT" "$summary"
  # something added meanwhile: no marker, so the next run takes it
  [ "$(added_count)" = "$added" ] || return 0
  printf '%s\n%s%sat %s\n' "$summary" "$REMOVED" "$LEFT" "$(date '+%Y-%m-%d %H:%M:%S')" | write_atomic "$TDIR/cleanup.md"
}

# ---- check -------------------------------------------------------------------------------------

# The state <task dir>/cleanup.md was written for; nothing without one.
marker_key() {
  local line="" re='^cleanup: [^ ]* \(([a-z]*)\):'
  { IFS= read -r line < "$1"; } 2>/dev/null
  if [[ "$line" =~ $re ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; fi
}

cmd_check() {
  local key
  load_task "$1"
  key="$(state_key "$TASK_MD")"
  [ -n "$key" ] || { echo "cleanup: $(goes_on)" >&2; return 1; }
  [ "$(marker_key "$TDIR/cleanup.md")" = "$key" ] || { echo "cleanup: it has not run for the current state of $ID, or something was recorded since" >&2; return 1; }
  if [ -n "$(ls -A "$TDIR/tmp" 2>/dev/null)" ] && ! grep '^left: ' "$TDIR/cleanup.md" | grep -qF -- "$TDIR/tmp"; then
    echo "cleanup: $TDIR/tmp/ holds files made after it ran" >&2
    return 1
  fi
}

# ---- add ---------------------------------------------------------------------------------------

# The task this lead or role works on: the one whose pinned harness runs, else the one $HARLO_LEAD names. t-x-2 is
# the second handoff of x or the first lead of x-2, so when both tasks exist the name alone decides nothing.
# Sets LEAD_ID.
find_lead_id() {
  local id="${HARLO_DELEGATE:-}" first
  id="${id%/harness}"; id="${id##*/}"
  if [ -n "$id" ] && [ -f "$DELEGATIONS_DIR/$id/task.md" ] && [ "$HARLO_DELEGATE" -ef "$DELEGATIONS_DIR/$id/harness" ]; then
    LEAD_ID="$id"; return
  fi
  [ -n "${HARLO_LEAD:-}" ] || refused "no task id: name it, or set HARLO_LEAD"
  id="${HARLO_LEAD#t-}"; first="${id%-*}"
  case "${id##*-}" in *[!0-9]*) first="" ;; esac
  if [ -n "$first" ] && [ -f "$DELEGATIONS_DIR/$first/task.md" ]; then
    [ ! -f "$DELEGATIONS_DIR/$id/task.md" ] || refused "$HARLO_LEAD can be a lead of $first or of $id: name the task"
    id="$first"
  fi
  LEAD_ID="$id"
}

not_allowed() { refused "$1: $2. Make it in $TDIR/tmp/ instead."; }

cmd_add() {
  local kind="$1" value="$2" id="${3:-}" extra="" path engine full="" main="" name why table
  case "$kind" in pid|container|worktree|branch|path) ;; *) usage ;; esac
  [ -n "$id" ] || { find_lead_id; id="$LEAD_ID"; }
  load_task "$id"
  case "$value" in ''|-*|*$'\t'*|*$'\n'*) refused "not a value to record: '$value'" ;; esac
  case "$kind" in
    pid)
      case "$value" in *[!0-9]*) refused "not a process id: $value" ;; esac
      [ "$value" -gt 1 ] || refused "process $value is the system's"
      extra="$(started_at "$value")" || refused "no running process $value"
      [ "$(ps -o uid= -p "$value" 2>/dev/null | tr -d ' ')" = "$(id -u)" ] || refused "process $value is not yours"
      table="$(process_table)"
      [ -n "$table" ] || refused "ps cannot list the processes"
      ! is_one_of "$value" "$(own_ancestors "$table")" || refused "process $value runs this command: a cleanup would stop the lead"
      ! never_stopped "$value" || refused "process $value is a container engine or terminal server, or has no name: never stopped" ;;
    container)
      for engine in podman docker; do
        command -v "$engine" >/dev/null || continue
        full="$("$engine" container inspect --format '{{.Id}}' "$value" 2>/dev/null)" && [ -n "$full" ] && break
        full=""
      done
      [ -n "$full" ] || refused "neither podman nor docker knows the container $value"
      value="$full"; extra="$engine" ;;
    worktree|path)
      path="$(physical_path "$value")" || refused "no folder for $value"
      value="$path"
      [ ! -L "$value" ] || not_allowed "$value" "it is a symlink"
      [ -e "$value" ] || refused "$value does not exist: record it once it is made"
      if [ "$kind" = worktree ]; then
        main="$(linked_main "$value")" || refused "$value is not a linked checkout (git worktree add)"
        main="$(physical_dir "$main")" || refused "no main checkout of $value"
        extra="$main"
      else
        ! linked_main "$value" >/dev/null || refused "$value is a checkout: record it as a worktree"
      fi
      why="$(path_refusal "$value" "$main")"
      [ -z "$why" ] || not_allowed "$value" "$why" ;;
    branch)
      case "$value" in *:?*) ;; *) refused "a branch is <repo>:<name>" ;; esac
      name="${value##*:}"
      main="$(main_checkout "$(expand_home "${value%:*}")")" || refused "no git repo at ${value%:*}"
      git -C "$main" rev-parse -q --verify "refs/heads/$name" >/dev/null || refused "no branch $name in $main"
      why="$(branch_refusal "$main" "$name")"
      [ -z "$why" ] || refused "$name: $why"
      value="$main:$name"; extra="$main" ;;
  esac
  [ ! -e "$TDIR/cleanup.md" ] || rm -f "$TDIR/cleanup.md"
  printf 'add\t%s\t%s\t%s\n' "$kind" "$value" "$extra" >> "$TDIR/cleanup.list" || refused "cannot write $TDIR/cleanup.list"
  echo "recorded: $kind $value"
}

# ---- sweep -------------------------------------------------------------------------------------

cmd_sweep() {
  local md dir key
  for md in "$DELEGATIONS_DIR"/*/task.md; do
    dir="${md%/*}"
    [ -f "$md" ] && [ -f "$dir/cleanup.list" ] || continue
    key="$(state_key "$md")"
    # a task that goes on again: what an earlier run said no longer counts
    [ -n "$key" ] || { rm -f "$dir/cleanup.md"; continue; }
    [ "$(marker_key "$dir/cleanup.md")" != "$key" ] || continue
    # its own process: one run that fails never stops the others; a busy task is skipped
    CLEANUP_LOCK_SEC=0 DELEGATIONS_DIR="$DELEGATIONS_DIR" bash "$CLEANUP_HERE/cleanup.sh" run "${dir##*/}"
  done
  delete_landed_branches
  printf '%s' "$REMOVED"
  return 0
}

usage() {
  echo "usage: cleanup.sh add <pid|container|worktree|branch|path> <value> [<id>] | run <id> | check <id> | sweep" >&2
  exit 2
}

cleanup_main() {
  case "${1:-}" in
    add) [ "$#" -eq 3 ] || [ "$#" -eq 4 ] || usage; shift; cmd_add "$@" ;;
    run) [ "$#" -eq 2 ] || usage; cmd_run "$2" ;;
    check) [ "$#" -eq 2 ] || usage; cmd_check "$2" ;;
    sweep) [ "$#" -eq 1 ] || usage; cmd_sweep ;;
    *) usage ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  cleanup_main "$@"
fi
