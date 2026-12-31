#!/bin/bash
#
# pr.sh — delivers a done build as a GitHub pull request: open, publish, poll, merge, finish.
# Design: docs/delegation/pull-requests.md.
#
# Usage: pr.sh open|round|publish|poll|merge|finish <task-id>
#
#   open     (P on the board) preflight, re-pin the harness, `Status: pr | Now: opening PR`, `PR round: 0`.
#            Pushes nothing: round 0's publish does. An open PR for build/<id> is adopted instead: no round 0,
#            its text is never touched, `Now: waiting for review`.
#   round    (watcher) starts a fresh lead for the round that is due (0 at `opening PR`, else the one the last
#            poll wrote input-<n>.json for), or sends a round publish refused back to its lead. The launch line is
#            task.md's Restart line; goal.txt becomes the goal of a PR round.
#   publish  (watcher, Status `pr | Now: publish round <n>`) validates <task dir>/pr/round-<n>.json, pushes,
#            creates or adopts the PR, posts the replies that are not on GitHub yet, reruns CI, ends the round;
#            with a held reply the task is then `paused | Now: reply held` and keeps its lead.
#            Last stdout line: {"publish": done|gone|invalid|hook|blocked|retry, "round", "reason", "poll_now"};
#            poll_now: done, a round after 0 that pushed nothing and reruns no CI.
#   poll     (watcher) reads the PR, writes pr/state.json, sets the waiting Now, prints one JSON line:
#            {"verdict": busy|round|ready|wait|diverged|merged|closed|error, ...}. Never writes to GitHub.
#   merge    (M on the board) merges what GitHub calls mergeable, then finish.
#   finish   after a merge: local main fast-forwarded, landed, worktree removed (cleanup.sh); after a close: back to done.
#
# Exit 0 success, 1 refused or not finished (the reason on stderr; publish and poll: in the JSON), 2 usage.
# Every subcommand can be rerun after a crash at any step. One pr.sh runs per task (<task dir>/pr.lock).
# Handled comments are recorded only on GitHub: a reply by the gh account ending in `<!-- harlo:<id> -->`.
# Comment bodies are untrusted: they travel in files and pipes, never through a shell word.
#
# Env: DELEGATIONS_DIR (default ~/.harlo/delegations), PR_QUIET_SEC (300: a round waits until the newest
# comment is this old), PR_LOCK_WAIT_SEC (30).

set -u

DELEGATIONS_DIR="${DELEGATIONS_DIR:-$HOME/.harlo/delegations}"
MAX_AUTO_ROUNDS=3                        # rounds in a row that no person's comment started; then the user is asked
CAPPED="PR rounds stopped"               # the Now the watcher writes then; open goes on from it
PR_QUIET_SEC="${PR_QUIET_SEC:-300}"
PR_LOCK_WAIT_SEC="${PR_LOCK_WAIT_SEC:-30}"
export GH_PROMPT_DISABLED=1 GIT_TERMINAL_PROMPT=0

PR_HERE="${BASH_SOURCE[0]%/*}"; [ "$PR_HERE" != "${BASH_SOURCE[0]}" ] || PR_HERE=.
PR_HERE="$(cd "$PR_HERE" && pwd)" || exit 1
DELIVER_CMD="pr"
. "$PR_HERE/deliver-lib.sh" || exit 1

LOCK=""
WORK=""

# one rm, the lock first
cleanup() {
  [ -z "$LOCK$WORK" ] || rm -rf ${LOCK:+"$LOCK"} ${WORK:+"$WORK"}
}

# ---- the task ----------------------------------------------------------------------------------

# Sets ID TASK_DIR TASK_MD REPO WT BRANCH PR_DIR; refuses when it is not a build task. Args: <id>
load_task() {
  local type
  ID="$1"
  TASK_DIR="$DELEGATIONS_DIR/$ID"; TASK_MD="$TASK_DIR/task.md"; PR_DIR="$TASK_DIR/pr"
  BRANCH="build/$ID"
  [ -f "$TASK_MD" ] || refuse "no task.md at $TASK_MD"
  type="$(header_field Type < "$TASK_MD")"
  [ "$type" = build ] || refuse "not a build task (Type: ${type:-none})"
  REPO="$(task_field "$TASK_MD" Repo)"
  WT="$(task_field "$TASK_MD" Worktree)"
}

# Sets PHASE and NOW from the Status line, PR_URL from the header. Read again after taking the lock.
load_status() {
  local line
  line="$(status_line < "$TASK_MD")"
  PHASE="$(status_word "$line")"
  NOW="$(status_now "$line")"
  PR_URL="$(own_line "$TASK_MD" PR)"
}

# The lock is a file with the holder's pid, linked into place so it is never seen empty. A holder that is no
# longer a pr.sh process is dead: its lock is moved away by whoever still finds that pid in it.
take_lock() {
  local lock="$TASK_DIR/pr.lock" mine="$TASK_DIR/pr.lock.$$" tries=$((PR_LOCK_WAIT_SEC * 5)) pid
  echo "$$" > "$mine" || refuse "could not write in $TASK_DIR"
  until ln "$mine" "$lock" 2>/dev/null; do
    pid="$(cat "$lock" 2>/dev/null)"
    if [ -n "$pid" ] && ! ps -p "$pid" -o command= 2>/dev/null | grep -qE '(^|[/ ])pr\.sh( |$)'; then
      if mv "$lock" "$lock.dead.$$" 2>/dev/null && [ "$(cat "$lock.dead.$$")" != "$pid" ]; then
        ln "$lock.dead.$$" "$lock" 2>/dev/null   # a live one took it over meanwhile: give it back
      fi
      rm -f "$lock.dead.$$"
      continue
    fi
    tries=$((tries - 1))
    [ "$tries" -gt 0 ] || { rm -f "$mine"; return 1; }
    sleep 0.2
  done
  rm -f "$mine"
  LOCK="$lock"
}

put_line() { bash "$DELIVER_TASK_FIELD" put-line "$TASK_MD" "$1" "$1: $2"; }
# The writes of one state change, in one swap of task.md: all or none. Args: <task-field.sh operation>...
write_fields() { bash "$DELIVER_TASK_FIELD" batch "$TASK_MD" "$@"; }
cannot_write() { refuse "could not write $TASK_MD, rerun it"; }

# The waiting state: no lead, no round. Args: <Now> [<task-field.sh operation to write with it>...]
set_waiting() {
  local now="$1"
  shift
  write_fields "$@" drop-line "PR round" set Lead "" set-line Status "$(format_status pr "$now" "$(next_for "$now")")"
}

next_for() {
  case "$1" in
    *"ready to merge") echo "M merges it" ;;
    "merged, update main") echo "fast-forward local main" ;;
    *) echo "review" ;;
  esac
}

# Sets NEXT_ROUND: the first round number without an outbox, at least 1.
next_round() {
  local f k
  NEXT_ROUND=1
  for f in "$PR_DIR"/round-*.json; do
    k="${f##*/round-}"; k="${k%.json}"
    case "$k" in ''|*[!0-9]*) continue ;; esac
    [ "$k" -lt "$NEXT_ROUND" ] || NEXT_ROUND=$((k + 1))
  done
}

# True while a round (0 included) runs, waits for its publish, or is paused on a held reply.
round_running() {
  [ -n "$(own_line "$TASK_MD" "PR round")" ] && return 0
  [ "$PHASE" = pr ] || return 0
  case "$NOW" in "opening PR"|"publish round "*|"publishing round "*) return 0 ;; esac
  return 1
}

# ---- GitHub ------------------------------------------------------------------------------------

# Every gh call: no stdin unless the caller pipes it (gh_send), errors kept for gh_error.
gh_read() { gh "$@" 2>"$WORK/gh.err" </dev/null; }
gh_send() { gh "$@" 2>"$WORK/gh.err" >/dev/null; }
gh_error() {
  local line
  line="$(grep -v -e '^hint:' -e '^ ' -e '^$' "$WORK/gh.err" 2>/dev/null | tail -n 1 | cut -c1-200)"
  echo "${line:-gh failed without a message}"
}

# Sets GH (owner/name) from origin's own URL (an ssh host alias is resolved by ssh). Returns 1 when origin
# is not on github.com.
load_github_repo() {
  local url rest host path
  url="$(git -C "$REPO" config --get remote.origin.url)" || return 1
  case "$url" in
    *://*) rest="${url#*://}"; rest="${rest#*@}"; host="${rest%%/*}"; host="${host%%:*}"; path="${rest#*/}" ;;
    *:*) rest="${url#*@}"; host="${rest%%:*}"; path="${rest#*:}" ;;
    *) return 1 ;;
  esac
  case "$host" in
    github.com|ssh.github.com) ;;
    -*) return 1 ;;
    *) case "$(ssh -G "$host" 2>/dev/null | awk '$1 == "hostname" { print $2; exit }')" in
         github.com|ssh.github.com) ;; *) return 1 ;;
       esac ;;
  esac
  path="${path%/}"; GH="${path%.git}"
  [[ "$GH" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]
}

# The PR's number, from its URL, only when it is a PR of this repo. Args: <url>
pr_number() {
  local n="${1##*/}"
  case "$n" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" = "https://github.com/$GH/pull/$n" ] || return 1
  echo "$n"
}

# Prints the open PRs of the branch as a JSON array (forks with the same branch name left out).
open_prs() {
  gh_read pr list -R "$GH" --head "$BRANCH" --state open --limit 100 \
    --json number,url,baseRefName,headRefOid,isCrossRepository | jq -c 'map(select(.isCrossRepository | not))'
  [ "${PIPESTATUS[0]}" -eq 0 ]
}

# Writes $WORK/view.json, sets PR_STATE PR_HEAD. Args: <number>
read_view() {
  gh_read pr view "$1" -R "$GH" --json number,url,state,isDraft,headRefOid,mergeCommit,mergeable,mergeStateStatus,reviewDecision,statusCheckRollup \
    > "$WORK/view.json" || return 1
  local both rc
  both="$(jq -r '.state, .headRefOid' "$WORK/view.json")"; rc=$?
  PR_STATE="${both%%$'\n'*}"; PR_HEAD="${both#"$PR_STATE"}"; PR_HEAD="${PR_HEAD#$'\n'}"
  return "$rc"
}

# Reads all comments of the PR (every page) and works out $WORK/facts.json. Args: <number> [<round being
# published>, whose outbox says nothing about what is handled yet]. Needs read_view.
read_facts() {
  fetch_facts "$1" || return 1
  work_out_facts "${2:-}"
}

# Every gh read of read_facts: sets ME, writes $WORK/inline.json, reviews.json, issue.json, threads.json and
# perms.json. Args: <number>
fetch_facts() {
  local n="$1" login perm
  ME="$(gh_read api user --jq .login)" && [ -n "$ME" ] || return 1
  gh_read api --paginate "repos/$GH/pulls/$n/comments?per_page=100" > "$WORK/inline.json" || return 1
  gh_read api --paginate "repos/$GH/pulls/$n/reviews?per_page=100" > "$WORK/reviews.json" || return 1
  gh_read api --paginate "repos/$GH/issues/$n/comments?per_page=100" > "$WORK/issue.json" || return 1
  # shellcheck disable=SC2016  # GraphQL variables
  gh_read api graphql --paginate -f owner="${GH%/*}" -f name="${GH#*/}" -F n="$n" -f query='
    query($owner: String!, $name: String!, $n: Int!, $endCursor: String) { repository(owner: $owner, name: $name) {
      pullRequest(number: $n) { reviewThreads(first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor }
        nodes { isResolved comments(first: 1) { nodes { databaseId } } } } } } }' > "$WORK/threads.json" || return 1

  # people GitHub does not call owner or member: ask for their access
  echo '{}' > "$WORK/perms.json"
  jq -n -r --arg me "$ME" '[inputs[] | select(.user != null and .user.type != "Bot" and .user.login != $me
      and (.author_association | IN("OWNER", "MEMBER") | not)) | .user.login] | unique[]' \
    "$WORK/inline.json" "$WORK/reviews.json" "$WORK/issue.json" > "$WORK/outsiders" || return 1
  while IFS= read -r login; do
    case "$login" in ''|*[!A-Za-z0-9_-]*) continue ;; esac
    if ! perm="$(gh_read api "repos/$GH/collaborators/$login/permission" --jq .permission)"; then
      grep -q 'HTTP 404' "$WORK/gh.err" || return 1
      perm=none
    fi
    jq -c --arg l "$login" --arg p "$perm" '.[$l] = $p' "$WORK/perms.json" > "$WORK/perms.new" \
      && mv "$WORK/perms.new" "$WORK/perms.json" || return 1
  done < "$WORK/outsiders"
}

# $WORK/facts.json from what fetch_facts wrote, $WORK/view.json and $PR_DIR; sets NEXT_ROUND. No gh, no git.
# Args: [<round being published>]
work_out_facts() {
  local k since resumed

  # the outboxes and inputs of the finished rounds, oldest first
  next_round; : > "$WORK/outboxes.json"; : > "$WORK/inputs.json"
  k=0
  while [ "$k" -lt "$NEXT_ROUND" ]; do
    [ "$k" = "${1:-}" ] || [ ! -f "$PR_DIR/round-$k.json" ] || jq -c --argjson k "$k" '. + {round: $k}' "$PR_DIR/round-$k.json" >> "$WORK/outboxes.json" || return 1
    [ ! -f "$PR_DIR/input-$k.json" ] || jq -c . "$PR_DIR/input-$k.json" >> "$WORK/inputs.json" || return 1
    k=$((k + 1))
  done

  # the first round the caps count from: the user looked before it
  since=""; [ ! -r "$PR_DIR/go-on" ] || since="$(< "$PR_DIR/go-on")"; [[ "$since" =~ ^[0-9]+$ ]] || since=1
  # the first round after pr.sh open went on: the leads of the rounds before it are gone, and so are their held replies
  resumed=""; [ ! -r "$PR_DIR/resumed" ] || resumed="$(< "$PR_DIR/resumed")"; [[ "$resumed" =~ ^[0-9]+$ ]] || resumed=0

  jq -n --arg me "$ME" --argjson quiet "$PR_QUIET_SEC" --argjson since "$since" --argjson resumed "$resumed" --argjson last "$((NEXT_ROUND - 1))" \
    --slurpfile view "$WORK/view.json" --slurpfile perms "$WORK/perms.json" \
    --slurpfile inline "$WORK/inline.json" --slurpfile reviews "$WORK/reviews.json" --slurpfile issue "$WORK/issue.json" --slurpfile threads "$WORK/threads.json" \
    --slurpfile outboxes "$WORK/outboxes.json" --slurpfile inputs "$WORK/inputs.json" "$FACTS_PROG" \
    > "$WORK/facts.json" || return 1
}

# jq: the PR as facts. A harlo reply is a comment of the gh account whose last line is a marker; a comment is
# handled when such a reply names it, or when its thread is resolved. Of the rest: held (its last draft is on
# hold; open again when the task was stopped or capped since and pr.sh open went on), replied or dropped (an earlier outbox dealt with it; a reply the user deleted does not come back), ignored (an outsider's,
# or a bot's in a thread that already has a harlo reply), note (a bot's plain comment such as coverage or a
# deploy: no reason for a round, but given to the next one, once), or open. A failed check or a conflict that an
# earlier round was given is not news again until it changes, and a check gets 2 fix attempts (a round that only
# reran it is none).
# shellcheck disable=SC2016
FACTS_PROG='
def comment($kind): {id, kind: $kind, thread: null, author: (.user.login // "ghost"), bot: (.user.type == "Bot"),
  assoc: .author_association, url: .html_url, at: (.submitted_at // .created_at), body: (.body // "")};
def target: ((.body | capture("(^|\n)<!-- harlo:(?<id>[0-9]+) -->\\s*$")) // null) | if . then (.id | tonumber) else null end;
def bucket:
  if has("state") then (if .state == "SUCCESS" then "pass" elif (.state | IN("ERROR", "FAILURE")) then "fail" else "pending" end)
  elif .status != "COMPLETED" then "pending"
  elif (.conclusion | IN("SUCCESS", "SKIPPED", "NEUTRAL")) then "pass"
  elif (.conclusion | IN("FAILURE", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE")) then "fail"
  else "pending" end;
$view[0] as $pr | $perms[0] as $perm
| [ ($inline | add // [] | .[] | . as $c | comment("thread") | .thread = ($c.in_reply_to_id // $c.id)),
    ($issue | add // [] | .[] | comment("comment")),
    ($reviews | add // [] | .[] | select(.state != "PENDING" and ((.body // "") | test("\\S"))) | comment("review")) ] as $all
| ($all | map(select(.author == $me) | . + {target: target} | select(.target != null))) as $replies
| ([$threads[].data.repository.pullRequest.reviewThreads.nodes[] | select(.isResolved) | .comments.nodes[0].databaseId]) as $resolved
| (($replies | map(.target)) + ($all | map(select(.thread != null and (.thread as $t | $resolved | index([$t])) != null) | .id))) as $handled
| ($replies | map(.id)) as $ours
| (reduce ($outboxes[] | .round as $n | .replies[]? | .round = $n) as $r ({}; .[$r.comment | tostring] = (if $r.hold == true then (if $r.round < $resumed then "open" else "held" end) elif $r.drop == true then "dropped" else "replied" end))) as $kept
| ($all | map(select(.id as $i | ($ours + $handled | index([$i])) == null)
    | .thread as $t | .replies = (if $t == null then 0 else ($replies | map(select(.thread == $t)) | length) end)
    | .group = (if $kept[.id | tostring] then $kept[.id | tostring]
        elif .bot and .kind == "comment" then (.id as $i | if any($inputs[].comments[]?; .id == $i) then "seen" else "note" end)
        elif .bot then (if .replies > 0 then "ignored" else "open" end)
        elif .author == $me or (.assoc | IN("OWNER", "MEMBER")) or ($perm[.author] | IN("admin", "write", "maintain")) then "open"
        else "ignored" end))) as $left
| ($pr.statusCheckRollup // [] | group_by([.workflowName, (.name // .context)])
    | map((map(select(bucket == "pending")) | first) // max_by(.startedAt // ""))) as $checks
| ($checks | map(select(bucket == "fail") | {workflow: (.workflowName // ""), name: (.name // .context), url: (.detailsUrl // .targetUrl), started: .startedAt, head: $pr.headRefOid})) as $failed
| ($pr.mergeable == "CONFLICTING") as $conflict
| ($left | map(select(.group == "open"))) as $open
| ($reviews | add // [] | map(select(.state | IN("APPROVED", "CHANGES_REQUESTED", "DISMISSED")))
    | group_by(.user.login) | map(max_by([.submitted_at, .id]))) as $votes
| ($votes | map(select(.state == "CHANGES_REQUESTED") | .user.login // "ghost")) as $changes
| ($failed - [$inputs[] | .failed_checks[]?] | map(. as $check
    | .attempts = ([$inputs[] | select(.round >= $since) | .round as $r | .failed_checks[]?
        | select(.name == $check.name and .workflow == $check.workflow)
        | ([.url // "" | capture("/actions/runs/(?<run>[0-9]+)") | .run | tonumber] | first) as $run
        | select(any($outboxes[] | select(.round == $r) | .rerun[]?; . == $run) | not)] | length))) as $news
| { checks: (if ($checks | length) == 0 then "none" elif ($failed | length) > 0 then "fail"
      elif ($checks | any(bucket == "pending")) then "pending" else "pass" end),
    review: (if ($changes | length) > 0 or $pr.reviewDecision == "CHANGES_REQUESTED" then "changes_requested"
      elif $pr.reviewDecision == "APPROVED" then "approved" elif $pr.reviewDecision == "REVIEW_REQUIRED" then "pending"
      elif any($votes[]; .state == "APPROVED") then "approved" else "none" end),
    changes: $changes,
    person: any($open[]; .bot | not),
    auto_rounds: ($last - ([$since - 1] + [range(1; $last + 1) as $r | select(any($inputs[]; .round == $r and .trigger == "auto") | not) | $r] | max)),
    open: ($open | map({id, kind, author, url, replies})),
    notes: ($left | map(select(.group == "note") | {id, kind, author, url, replies, optional: true})),
    held: ($left | map(select(.group == "held") | .id)),
    droppable: ([$outboxes[] | .replies[]? | select(.hold == true) | .comment]
      + ($all | map(select(.id as $i | $ours | index([$i]) == null)) | map(select(.author == $me)) as $own
        | ($own | map(.id)) + map(select(.thread != null and (. as $c | any($own[]; .thread == $c.thread and .id > $c.id))) | .id)) | unique),
    ignored: ($left | map(select(.group == "ignored") | {id, author, url})),
    fresh: ($open | any((.at | fromdateiso8601) > (now - $quiet))),
    comments: ($all | map({id, kind, thread})),
    handled: $handled,
    conflict: $conflict,
    new_failed: ($news | map(select(.attempts < 2) | del(.attempts))),
    given_up: ($news | map(select(.attempts >= 2) | .name)),
    new_conflict: ($conflict and ($inputs | any(.conflict == true and .head == $pr.headRefOid) | not)),
    merge_state: $pr.mergeStateStatus,
    mergeable: ($pr.state == "OPEN" and ($changes | length) == 0 and ($pr.isDraft | not) and $pr.mergeable == "MERGEABLE" and ($pr.mergeStateStatus | IN("CLEAN", "HAS_HOOKS"))) }'

fact() { jq -r "$1" "$WORK/facts.json"; }

# <task dir>/pr/state.json, the board's display cache. Nothing decides on it.
write_state() {
  { [ -d "$PR_DIR" ] || mkdir -p "$PR_DIR"; } \
    && jq -c --arg url "$PR_URL" '{url: $url, checks, review, ignored: (.ignored | map({author, url}))}' "$WORK/facts.json" > "$PR_DIR/.state.json.$$" \
    && mv "$PR_DIR/.state.json.$$" "$PR_DIR/state.json"
}

# ---- git ---------------------------------------------------------------------------------------

is_ancestor() { git -C "$REPO" merge-base --is-ancestor "$1" "$2" 2>/dev/null; }
have_commit() { git -C "$REPO" cat-file -e "$1^{commit}" 2>/dev/null; }
local_tip() { git -C "$REPO" rev-parse -q --verify "refs/heads/$BRANCH"; }
# True when the local branch once held the commit (its reflog). Args: <sha>
was_local() {
  local old
  for old in $(git -C "$REPO" reflog show --format=%H "refs/heads/$BRANCH" -- 2>/dev/null); do
    is_ancestor "$1" "$old" && return 0
  done
  return 1
}
fetch_main() { git -C "$REPO" fetch -q origin +refs/heads/main:refs/remotes/origin/main 2>"$WORK/git.err" </dev/null; }
git_error() { grep -v '^$' "$WORK/git.err" | tail -n 1 | cut -c1-200; }

# The worktree is there, on its branch (no rebase left running) and clean; refuses otherwise.
check_worktree() {
  local on
  check_dirs "$REPO" "$WT"
  on="$(git -C "$WT" symbolic-ref --short HEAD 2>/dev/null)"
  [ "$on" = "$BRANCH" ] || refuse "worktree $WT is on '${on:-no branch}', not $BRANCH"
  check_clean_worktree "$WT"
}

# The last commit of predecessor <pred> that <commit> holds; `--fork-point` finds it also when the predecessor
# was rebased since. Args: <pred> <commit>
fork_from() {
  git -C "$REPO" merge-base --fork-point "refs/heads/build/$1" "$2" 2>/dev/null \
    || git -C "$REPO" merge-base "refs/heads/build/$1" "$2" 2>/dev/null
}

# Refuses when the branch holds commits that are not its own: those of local main, or of a build it was
# chained on, that are not on origin/main. A predecessor that was merged as a pull request is on origin/main under
# new commits, so the old ones must be rebased away: refused only with <strict> (publish; at open the round-0
# lead still has to do it). Args: <strict: yes|no>
check_foreign_commits() {
  local from pred preds
  from="$(git -C "$REPO" merge-base refs/heads/main "refs/heads/$BRANCH")"
  if [ -n "$from" ] && ! is_ancestor "$from" refs/remotes/origin/main; then
    refuse "$BRANCH holds commits of local main that are not on origin/main: push main first (git -C $REPO push), or they show up in the PR"
  fi
  preds="$(task_field "$TASK_MD" After)"
  for pred in ${preds//,/ }; do
    git -C "$REPO" rev-parse -q --verify "refs/heads/build/$pred" >/dev/null || continue
    from="$(fork_from "$pred" "refs/heads/$BRANCH")"
    [ -n "$from" ] && ! is_ancestor "$from" refs/remotes/origin/main || continue
    if [ "$(status_word "$(status_line < "$DELEGATIONS_DIR/$pred/task.md" 2>/dev/null)")" != landed ]; then
      refuse "$BRANCH holds commits of $pred, which is not on origin/main: deliver $pred first"
    fi
    [ "$1" = no ] || refuse "$BRANCH still holds the old commits of $pred, which was merged under new ones: git -C $WT rebase --onto origin/main $from, and say \"rebased\": true in the outbox"
    echo "Note: $BRANCH still holds the old commits of $pred; round 0 rebases them away (git rebase --onto origin/main $from)."
  done
}

# Brings the worktree to the PR's head when someone else pushed on top of it. Returns 1 with SYNC_WHY when
# the local branch is ahead, diverged, or cannot be fast-forwarded. Args: <the PR's head sha>
sync_branch() {
  local remote="$1" tip
  tip="$(local_tip)" || { SYNC_WHY="no local branch $BRANCH"; return 1; }
  [ "$tip" != "$remote" ] || return 0
  if ! have_commit "$remote"; then
    git -C "$REPO" fetch -q origin "refs/heads/$BRANCH" 2>"$WORK/git.err" </dev/null || { SYNC_WHY="fetch of $BRANCH failed: $(git_error)"; return 1; }
  fi
  if ! is_ancestor "$tip" "$remote"; then
    if is_ancestor "$remote" "$tip"; then SYNC_WHY="local $BRANCH is ahead of the PR"; else SYNC_WHY="local $BRANCH and the PR have diverged"; fi
    SYNC_WHY="$SYNC_WHY: local $tip, PR $remote"
    return 1
  fi
  SYNC_WHY="$(check_worktree 2>&1)" || return 1
  git -C "$WT" merge -q --ff-only "$remote" 2>"$WORK/git.err" >/dev/null \
    || { SYNC_WHY="could not fast-forward $WT to the PR's head $remote: $(git_error)"; return 1; }
}

# A worktree that a cleanup removed (the task was stopped during a round) comes back from the branch, set up
# again. Returns 1 when it cannot be added.
bring_back_worktree() {
  local setup
  [ ! -d "$WT" ] || return 0
  restore_worktree "$TASK_DIR" "$REPO" "$WT" >/dev/null 2>"$WORK/git.err" || return 1
  setup="$(bash "$PR_HERE/worktree-setup.sh" "$REPO" "$WT" "$TASK_DIR/setup.log" 2>/dev/null)" || echo "pr: $setup, see $TASK_DIR/setup.log" >&2
}

# The task's cleanup where its result changes nothing here; <task dir>/cleanup.md holds it.
run_cleanup() {
  DELEGATIONS_DIR="$DELEGATIONS_DIR" bash "$DELIVER_CLEANUP" run "$ID" >/dev/null 2>&1 || true
}

# ---- open --------------------------------------------------------------------------------------

# Refuses unless the task is a done build that ran to its end, or one whose pull request goes on (RESUME=yes): it
# was stopped during a round, or paused by the caps of a poll.
check_done() {
  RESUME=no
  if [ -n "$PR_URL" ]; then
    case "$PHASE $NOW" in "done stopped"*|"paused $CAPPED") RESUME=yes; return 0 ;; esac
  fi
  case "$PHASE" in
    done) ;;
    pr) refuse "a pull request is already on its way: ${PR_URL:-not open yet} (Now: $NOW)" ;;
    *) refuse "Status is '${PHASE:-none}', not done" ;;
  esac
  case "$NOW" in stopped*|cancelled*|declined*|*"never launched"*) refuse "nothing to deliver, the Status is 'done | $NOW'" ;; esac
}

# Refuses unless the gh account can push to the repo.
check_access() {
  local login access
  load_github_repo || refuse "origin of $REPO is not a GitHub repo"
  login="$(gh_read api user --jq .login)" || refuse "gh cannot read its account, see gh auth status: $(gh_error)"
  access="$(gh_read repo view "$GH" --json viewerPermission --jq .viewerPermission)" \
    || refuse "the gh account $login cannot read $GH: $(gh_error)"
  case "$access" in
    ADMIN|MAINTAIN|WRITE) ;;
    *) refuse "the gh account $login has no write access to $GH (it has: ${access:-none})" ;;
  esac
}

# A fresh pin of the harness; the old one comes back when it fails.
refresh_pin() {
  local old="$TASK_DIR/harness.old" out
  if [ -d "$TASK_DIR/harness" ]; then
    rm -rf "$old"; mv "$TASK_DIR/harness" "$old" || refuse "could not move $TASK_DIR/harness away"
  fi
  if ! out="$(bash "$PR_HERE/pin.sh" "$TASK_DIR" 2>&1)"; then
    [ ! -d "$old" ] || { rm -rf "$TASK_DIR/harness"; mv "$old" "$TASK_DIR/harness"; }
    refuse "could not pin the harness: $out"
  fi
  rm -rf "$old"
}

# The pr folder of an earlier, closed PR is kept beside the new one.
archive_pr_dir() {
  local k=1
  if [ -d "$PR_DIR" ] && ! rmdir "$PR_DIR" 2>/dev/null; then
    while [ -e "$TASK_DIR/pr-old-$k" ]; do k=$((k + 1)); done
    mv "$PR_DIR" "$TASK_DIR/pr-old-$k" || return 1
  fi
  mkdir -p "$PR_DIR"
}

# The pr folder of a pull request that goes on: the outbox of a round that was stopped was never published, and
# the caps count from here, a reply held before has no lead left to release it (resumed), and the
# review cap starts again (handoff-gate.sh, count_review_spawn).
resume_pr_dir() {
  local round
  mkdir -p "$PR_DIR" || return 1
  round="$(own_line "$TASK_MD" "PR round")"
  if [[ "$round" =~ ^[0-9]+$ ]] && [ -f "$PR_DIR/round-$round.json" ]; then
    mv -f "$PR_DIR/round-$round.json" "$PR_DIR/stopped-round-$round.json" || return 1
  fi
  rm -f "$PR_DIR/problem.txt"
  next_round
  echo "$NEXT_ROUND" > "$PR_DIR/go-on" && echo "$NEXT_ROUND" > "$PR_DIR/resumed" \
    && echo "resumed $(date '+%Y-%m-%d %H:%M:%S')" >> "$TASK_DIR/spawn-counts.log"
}

# How the user gets the commits of a stopped round onto the PR, when that is why it cannot go on; the command comes
# last. A force-push is named only when every commit of the PR is in the local branch with the same patch: a poll
# fast-forwards other people's commits too, so that the branch once held them does not say they are still in it.
# Args: <the PR's head sha>
unpublished_advice() {
  local tip lost sha
  tip="$(local_tip)"
  if ! have_commit "$1" || is_ancestor "$tip" "$1"; then return 0
  elif is_ancestor "$1" "$tip"; then
    echo ". To publish what the stopped round committed: git -C $WT push origin $BRANCH"
  elif was_local "$1"; then
    lost="$(lost_commits "$1 ^$tip" "$tip ^$1")" || { echo ". The two could not be compared: $BRANCH may lack commits of the PR"; return 0; }
    if [ -z "$lost" ]; then
      echo ". The stopped round rewrote the branch. To publish that (it rewrites the PR branch on GitHub): git -C $WT push --force-with-lease=refs/heads/$BRANCH:$1 origin refs/heads/$BRANCH:refs/heads/$BRANCH"
      return 0
    fi
    echo ". The stopped round rewrote the branch, and these commits of the PR are not in it with the same change:"
    for sha in $lost; do git -C "$REPO" log -1 --format='  %h %an: %s' "$sha"; done
    echo "Check each one. Bring back what is missing, above all what someone else wrote: git -C $WT cherry-pick <commit>"
    echo "If the rest are only the stopped round's own commits, which it rewrote on purpose, nothing is lost: overwrite $BRANCH on GitHub yourself (a force-push with a lease on $1), then press P again."
  else
    echo ". The PR has commits this worktree never had. To put the local commits on top of them: git -C $WT rebase $1"
  fi
}

cmd_open() {
  local prs found url="" base head notes
  check_done
  [ "$RESUME" = no ] || bring_back_worktree || refuse "could not bring back the worktree $WT: $(git_error)"
  check_worktree
  check_access
  fetch_main || refuse "could not fetch origin/main: $(git_error)"
  notes="$(check_foreign_commits no)" || exit 1
  prs="$(open_prs)" || refuse "could not list the open pull requests of $BRANCH: $(gh_error)"
  # url, base and head, a line each, of the open PR against main, else of the first (its base is refused
  # below); nothing when there is none
  found="$(printf '%s' "$prs" | jq -r 'if length > 0 then (map(select(.baseRefName == "main")) + .)[0]
    | .url, .baseRefName, .headRefOid else empty end')"
  if [ -n "$found" ]; then
    url="${found%%$'\n'*}"; found="${found#"$url"}"; found="${found#$'\n'}"
    base="${found%%$'\n'*}"; head="${found#"$base"}"; head="${head#$'\n'}"
    [ "$base" = main ] || refuse "the open pull request $url is against '$base', not main"
    pr_number "$url" >/dev/null || refuse "unexpected pull request URL '$url' for $GH"
    if ! sync_branch "$head"; then
      [ "$RESUME" = no ] || SYNC_WHY="$SYNC_WHY$(unpublished_advice "$head")"
      refuse "cannot adopt $url: $SYNC_WHY"
    fi
  elif [ "$RESUME" = yes ]; then
    url="$PR_URL"   # merged or closed meanwhile: the watcher's next poll finishes it
  elif [ "$(git -C "$REPO" rev-list --count "refs/remotes/origin/main..refs/heads/$BRANCH")" -eq 0 ]; then
    refuse "$BRANCH has no commits that are not on origin/main"
  fi
  refresh_pin
  if [ "$RESUME" = yes ] && [ "$url" = "$PR_URL" ]; then
    resume_pr_dir || refuse "could not write in $PR_DIR"
  else
    archive_pr_dir || refuse "could not move the old $PR_DIR away"
  fi
  # task.md comes last, in one swap: until then the task is done and open can run again
  if [ -n "$url" ]; then
    set_waiting "waiting for review" put-line PR "PR: $url" || cannot_write
    if [ "$RESUME" = yes ]; then echo "Going on with the pull request $url."; else echo "Adopted the open pull request $url."; fi
    echo "Its title and description stay as they are, nothing was pushed."
    echo "The watcher picks up its comments and checks."
  else
    write_fields drop-line PR put-line "PR round" "PR round: 0" set Lead "" \
      set-line Status "$(format_status pr "opening PR" "a lead writes the PR text")" || cannot_write
    echo "Opening a pull request for $BRANCH on $GH."
    echo "A lead writes the title and the description, then it is pushed and opened."
  fi
  [ -z "$notes" ] || echo "$notes"
}

# ---- round -------------------------------------------------------------------------------------

# The /goal of every PR round: end states only, all from this round (agents/lead.md, "PR rounds").
round_goal() {
  cat <<GOAL
/goal Deliver the current PR round of the build task in $TASK_MD.
Start or continue from task.md: read it first; it is the only memory. Its line "PR round: <n>" names the round, $PR_DIR holds the round's files.
Done means: for round 0 $PR_DIR/body.md, for a later round $PR_DIR/round-<n>.json is written for this round and its content is quoted here; every code change of the round is committed on $BRANCH and git status in the worktree is clean; a round that changed code or rebased has these quoted here at the same diff hash <h>: a "checks:" line with every command row passed, a "full:" line, a --hash line, and a reviewer verdict PASS; a round that changed nothing says so here; for every held reply a "need you" ping was sent (or refused, refusal quoted) and its text is quoted here and in task.md; and this conversation quotes the line "Status: pr | Now: publish round <n>" that ends this round in task.md.
Paused exit (also counts as met): a "need you" ping was sent (or refused, refusal quoted) and its text is quoted in this conversation and in task.md, and task.md says Status: paused.
Handed-off exit (also counts as met): task.md Lead: names another lead and this conversation quotes either a \`started:\` line for that lead from launch-checks.sh (after this lead's own handoff) or that lead's hc state live (when it found the task already owned).
Stopped exit (also counts as met): the user sent "stop"; task.md says Status: done | Now: stopped, and that line is quoted in this conversation.
Status until then: a normal phase (plan, implement, check, verify, commit, review), never pr.
Stop at: Status: pr | Now: publish round <n>. Never push, never write to GitHub, never touch the main checkout.
Ping: bash "\$HARLO_DELEGATE/ping.sh" $ID "<text>".
GOAL
}

# Puts a lead's name into a launch line. Args: <line> <name>
name_lead() {
  printf '%s\n' "$1" | sed -E "s/--name t-$ID(-[0-9]+)? /--name $2 /; s/HARLO_LEAD=t-$ID(-[0-9]+)? /HARLO_LEAD=$2 /"
}

# In task.md: the Restart line replaced, and a `PR round <n>` row under Handoffs, which restarts the
# no-progress count of handoff-gate.sh. Args: <new Restart line> <n>
write_round_body() {
  local tmp="$TASK_MD.tmp.$$"
  cp -p "$TASK_MD" "$tmp" || return 1
  # shellcheck disable=SC2016
  RESTART="$1" ROW="| - | $(date '+%Y-%m-%d %H:%M') | PR round $2 | - | - | - |" awk '
    held && !/^\|/ { print ENVIRON["ROW"]; held = 0 }
    /^## / { sec = $0 }
    sec ~ /^## Handoffs/ && /^\|/ { held = 1 }
    sec ~ /^## Restart/ && !done && NF && !/^\(/ && !/^## / { print ENVIRON["RESTART"]; done = 1; next }
    { print }
    END { if (held) print ENVIRON["ROW"]; if (!done) exit 3 }' "$TASK_MD" > "$tmp" && mv "$tmp" "$TASK_MD" && return 0
  rm -f "$tmp"
  return 1
}

lead_live() { [ -n "$1" ] && [ "$(hc_for_task "$TASK_MD" get "$1" --json 2>/dev/null | jq -r '.state // empty' 2>/dev/null)" = live ]; }

cmd_round() {
  local n back="" lead line iter m original round_was out undo
  [ "$PHASE" = pr ] || refuse "Status is '${PHASE:-none}', not pr"
  case "$NOW" in
    "opening PR") n=0 ;;
    "publish round "*) n="${NOW##* }"; back=yes ;;
    "publishing round "*|"merged, update main") refuse "no round to start (Now: $NOW)" ;;
    *) next_round; n="$NEXT_ROUND"
       [ -f "$PR_DIR/input-$n.json" ] || refuse "no round to start: no $PR_DIR/input-$n.json" ;;
  esac
  [[ "$n" =~ ^[0-9]+$ ]] || refuse "no round number in 'Now: $NOW'"
  original="$(awk '/^Status:/ { print; exit }' "$TASK_MD")"
  lead="$(header_field Lead < "$TASK_MD")"

  if [ -n "$back" ] && lead_live "$lead"; then
    write_fields put-line "PR round" "PR round: $n" \
      set-line Status "$(format_status implement "fix publish of round $n" "publish round $n")" || cannot_write
    # the /goal was met at the end of the round, so it is set again
    if ! out="$(hc_for_task "$TASK_MD" send "$lead" "$(cat "$TASK_DIR/goal.txt")
Publish sent this round back: $PR_DIR/problem.txt says why. What was quoted here before this message does not count." 2>&1)"; then
      set_status_line "$TASK_MD" "$original"
      refuse "could not reach the lead $lead: $out"
    fi
    echo "Sent PR round $n back to $lead."
    return 0
  fi

  line="$(restart_line < "$TASK_MD")"
  case "$line" in
    HC_SESSION=*" run --bg "*" --label task=$ID "*"--label role=lead "*"core.hooksPath"*"/harness/git-hooks "*"/harness/lead-settings.json "*"/goal.txt"*) ;;
    *) refuse "the Restart line in $TASK_MD is not a lead's launch line" ;;
  esac
  iter="$(header_field Iteration < "$TASK_MD")"
  m="${iter%%/*}"; case "$m" in ''|*[!0-9]*) m=0 ;; esac
  m=$((m + 1))
  while lead_live "t-$ID-$m"; do m=$((m + 1)); done
  line="$(name_lead "$line" "t-$ID-$m")"
  case "$line" in *"--name t-$ID-$m "*"HARLO_LEAD=t-$ID-$m "*) ;; *) refuse "the Restart line in $TASK_MD names no lead of $ID" ;; esac

  round_was="$(own_line "$TASK_MD" "PR round")"
  [ -n "$back" ] || rm -f "$PR_DIR/problem.txt"
  round_goal > "$TASK_DIR/goal.txt" || refuse "could not write $TASK_DIR/goal.txt"
  # the cap counts from here: each round has its own handoffs. Lead and Status before the launch, as in a handoff
  { write_round_body "$(name_lead "$line" "t-$ID-$((m + 1))")" "$n" \
    && write_fields put-line "PR round" "PR round: $n" set Iteration "$m/$((m + DEFAULT_CAP))" set Lead "t-$ID-$m" \
      set-line Status "$(format_status plan "lead starting" "round $n")"; } || cannot_write
  if ! out="$(bash -c "$line" 2>&1 </dev/null)"; then
    if [ -n "$round_was" ]; then undo=(put-line "PR round" "PR round: $round_was"); else undo=(drop-line "PR round"); fi
    write_fields set Lead "$lead" "${undo[@]}" set-line Status "$original" || cannot_write
    refuse "the launch failed: $(printf '%s' "$out" | tail -n 1 | cut -c1-200)"
  fi
  echo "Started t-$ID-$m for PR round $n."
}

# ---- publish -----------------------------------------------------------------------------------

# Ends publish with its verdict line. Only done and gone end the round; after anything else the Status is
# back at `publish round <n>` and pr/problem.txt says why. A held reply pauses the task. Args: <verdict> [<reason>]
published() {
  local rc=1 question
  case "$1" in
    done|gone)
      rc=0; [ ! -e "$PR_DIR/problem.txt" ] || rm -f "$PR_DIR/problem.txt"
      question=""
      [ "$1" = gone ] || question="$(jq -r 'first(.replies[] | select(.hold == true) | .question) // empty' "$PR_DIR/round-$ROUND.json")"
      if [ -n "$question" ]; then
        # the lead stays and goes on as the next round once the user has answered
        write_fields put-line "PR round" "PR round: $((ROUND + 1))" \
          set-line Status "$(format_status paused "reply held" "$question" "your call")" || cannot_write
      else
        set_waiting "waiting for review" || cannot_write
        run_cleanup
      fi ;;
    *)
      printf 'Publish of round %s stopped (%s): %s\n' "$ROUND" "$1" "${2:-}" > "$PR_DIR/problem.txt"
      # the round line too: an older pr.sh may have died after it moved it
      write_fields put-line "PR round" "PR round: $ROUND" \
        set-line Status "$(format_status pr "publish round $ROUND" "publish")" || cannot_write ;;
  esac
  jq -nc --arg v "$1" --argjson n "$ROUND" --arg r "${2:-}" --argjson p "$POLL_NOW" '{publish: $v, round: $n, reason: $r, poll_now: ($v == "done" and $p)}'
  exit "$rc"
}

# Prints what is wrong with the outbox's shape, one line per error; nothing when it is fine. Args: <file>
outbox_errors() {
  # shellcheck disable=SC2016
  jq -r -s '
    def posint: type == "number" and . == floor and . > 0;
    if length != 1 or (.[0] | type) != "object" then "it is not one JSON object" else .[0] | (
      (if (.replies | type) != "array" then "replies is not an array" else
        (.replies | to_entries[] | .key as $i | .value
          | if type != "object" then "replies[\($i)] is not an object" else
              (if (.comment | posint) then empty else "replies[\($i)].comment is not a comment id" end),
              (if (.class | type) == "string" and (.class | IN("fixed", "nit", "answered", "disagreed", "asked", "held")) then empty
                else "replies[\($i)].class is not fixed, nit, answered, disagreed, asked or held" end),
              (if (.hold | IN(true, false, null)) then empty else "replies[\($i)].hold is not true or false" end),
              (if (.drop | IN(true, false, null)) and ((.drop == true and .hold == true) | not) then empty else "replies[\($i)].drop is not true or false, or set on a held reply" end),
              (if .hold != true or ((.question | type) == "string" and (.question | test("^[^|\n]*[^|\\s][^|\n]*$")) and (.question | length) <= 100) then empty
                else "replies[\($i)].question: a held reply needs its question for the user on one line, at most 100 characters, without |" end),
              (if (.body | type) != "string" or (.body | test("\\S") | not) then "replies[\($i)].body is empty"
                elif (.body | length) > 60000 then "replies[\($i)].body is over 60000 characters"
                elif (.body | contains("<!-- harlo:")) then "replies[\($i)].body holds a harlo marker, pr.sh adds it" else empty end)
            end),
        (.replies | map(select(type == "object") | .comment) | group_by(.)[] | select(length > 1) | "comment \(.[0]) has \(length) replies")
      end),
      (if (.rerun // [] | type == "array" and all(posint)) then empty else "rerun is not an array of run ids" end),
      (if (.rebased | IN(true, false, null)) then empty else "rebased is not true or false" end)
    ) end' "$1" 2>/dev/null || echo "it is not valid JSON"
}

# Prints what is wrong with the replies against the PR: a comment that is not on it, one that is not acted
# on, one the round was given or that is still held and has no reply. A comment that was deleted meanwhile is fine. Args: <outbox> <input>
reply_errors() {
  local input="$2"
  [ -f "$input" ] || { echo '{}' > "$WORK/no-input.json"; input="$WORK/no-input.json"; }
  # shellcheck disable=SC2016
  jq -n -r --slurpfile out "$1" --slurpfile given "$input" --slurpfile f "$WORK/facts.json" '
    ($given[0].comments // [] | map(select(.optional != true) | .id)) as $given | ($out[0].replies | map(.comment)) as $answered
    | ($f[0].comments | map(.id)) as $there
    | ($answered - $there - $given | .[] | "comment \(.) is not on the pull request"),
      ($answered - ($answered - ($f[0].ignored | map(.id))) - $given | .[] | "comment \(.) is not acted on (an outsider, or a bot that has its one reply)"),
      ([$out[0].replies[] | select(.drop == true) | .comment] - $f[0].droppable | .[] | "comment \(.) needs a reply: drop is for a reply that was held, the user\u0027s own comment, or a thread the user answered after it"),
      ($f[0].held - $answered | .[] | "the held comment \(.) is not in it"),
      ($given - $answered - $f[0].handled - ($given - $there) | .[] | "comment \(.) has no reply")'
}

# "<patch id> <commit>" per commit; a merge or an empty commit has none. --verbatim: whitespace counts too.
# Args: <git rev-list args>
patch_ids() {
  git -C "$REPO" rev-list "$@" | git -C "$REPO" diff-tree --stdin -p --full-index --no-renames --no-ext-diff --no-textconv \
    | git -C "$REPO" patch-id --verbatim
}

# Prints the commits of <origin's range> that have no commit with the same patch in <local range>, counted: a patch
# that is there twice needs two. A merge or an empty commit is always printed. Args: <origin's range> <local range>,
# each the git rev-list args in one string
lost_commits() {
  local own
  # shellcheck disable=SC2086
  own="$(git -C "$REPO" rev-list $1)" || return 1
  # shellcheck disable=SC2086
  { patch_ids $2 | sed 's/^/local /'
    patch_ids $1 | sed 's/^/origin /'
    printf '%s\n' "$own" | sed 's/^/own /'
  } | awk '$1 == "local" { n[$2]++ } $1 == "origin" && n[$2] > 0 { n[$2]--; kept[$3] = 1 } $1 == "own" && $2 != "" && !($2 in kept) { print $2 }'
}

# True when a rebase took nothing from origin's branch but the commits of predecessors that a pull request merged
# (Status landed with a PR: line, which only `finish` leaves): every other commit of origin's branch must be in the
# local one with the same patch, as often as before. Else sets LOST, a line per commit that has no such match
# (empty: there was no merged predecessor to drop). Args: <origin's head> <local tip>
only_merged_dropped() {
  local pred preds from sha lost
  local -a merged=()
  LOST=""
  preds="$(task_field "$TASK_MD" After)"
  for pred in ${preds//,/ }; do
    [ "$(status_word "$(status_line < "$DELEGATIONS_DIR/$pred/task.md" 2>/dev/null)")" = landed ] \
      && [ -n "$(own_line "$DELEGATIONS_DIR/$pred/task.md" PR)" ] || continue
    from="$(fork_from "$pred" "$1")"
    [ -z "$from" ] || is_ancestor "$from" refs/remotes/origin/main || merged+=("^$from")
  done
  [ "${#merged[@]}" -gt 0 ] || return 1
  lost="$(lost_commits "$1 ^refs/remotes/origin/main ${merged[*]}" "$2 ^refs/remotes/origin/main")" || return 1
  [ -n "$lost" ] || return 0
  LOST="$(for sha in $lost; do git -C "$REPO" log -1 --format='%h %s' "$sha"; done)"
  return 1
}

# Pushes build/<id>. Sets PUSH (verdict) and PUSH_WHY and returns 1 when it did not go out. A plain push,
# except after a rebase that the outbox declares and that was for a conflict with main (the round was given one, or
# GitHub reports one now) or dropped only a merged predecessor's commits: then --force-with-lease pinned to the sha the remote has now, and
# only when the local branch once held that commit (its reflog), so nobody's push is overwritten. Args: <outbox>
push_branch() {
  local remote tip lease="" held="" hook out="$PR_DIR/push.log"
  PUSH=retry
  tip="$(local_tip)" || { PUSH=blocked; PUSH_WHY="no local branch $BRANCH"; return 1; }
  remote="$(git -C "$REPO" ls-remote origin "refs/heads/$BRANCH" 2>"$WORK/git.err" </dev/null)" \
    || { PUSH_WHY="cannot reach origin: $(git_error)"; return 1; }
  remote="${remote%%[!0-9a-f]*}"
  [ "$remote" != "$tip" ] || return 0
  if [ -n "$remote" ]; then
    have_commit "$remote" || git -C "$REPO" fetch -q origin "refs/heads/$BRANCH" 2>"$WORK/git.err" </dev/null \
      || { PUSH_WHY="cannot fetch $BRANCH: $(git_error)"; return 1; }
    is_ancestor "$tip" "$remote" && return 0   # someone pushed on top: the next poll fast-forwards
    if ! is_ancestor "$remote" "$tip"; then
      ! was_local "$remote" || held=yes
      if [ -z "$held" ] || [ "$(jq -r '.rebased == true' "$1" 2>/dev/null)" != true ]; then
        PUSH=blocked
        PUSH_WHY="$BRANCH and origin have diverged: local $tip, origin $remote"
        [ -z "$held" ] || { PUSH=invalid; PUSH_WHY="$BRANCH was rewritten (local $tip, origin $remote) but the outbox does not say \"rebased\": true"; }
        return 1
      fi
      if [ "$(jq -s 'any(.[]; .conflict == true)' "$PR_DIR/input-$ROUND.json" "$WORK/facts.json" 2>/dev/null)" != true ] \
        && ! only_merged_dropped "$remote" "$tip"; then
        PUSH=invalid
        PUSH_WHY="$BRANCH was rebased, but there is no conflict with main${LOST:+ and these commits of origin are not in it with the same change: $(printf '%s' "$LOST" | tr '\n' ',')}, so origin is not overwritten: go back to $remote (git reflog $BRANCH has it) and add plain commits on top"
        return 1
      fi
      lease="--force-with-lease=refs/heads/$BRANCH:$remote"
    fi
  fi
  # from the worktree: the repo's pre-push hook checks the tree it runs in
  LC_ALL=C git -C "$WT" push ${lease:+"$lease"} origin "refs/heads/$BRANCH:refs/heads/$BRANCH" > "$out" 2>&1 </dev/null && return 0
  hook="$(git -C "$WT" rev-parse --git-path hooks/pre-push)"
  case "$hook" in /*) ;; *) hook="$WT/$hook" ;; esac
  PUSH_WHY="$(grep -v '^$' "$out" | tail -n 1 | cut -c1-200)"
  if grep -q '^ *! ' "$out"; then
    PUSH=blocked; PUSH_WHY="GitHub rejected the push: $(grep '^ *! ' "$out" | head -n 1 | cut -c1-200)"
  elif [ -x "$hook" ] && LC_ALL=C git -C "$WT" push --dry-run --no-verify ${lease:+"$lease"} origin "refs/heads/$BRANCH:refs/heads/$BRANCH" >/dev/null 2>&1 </dev/null; then
    PUSH=hook; PUSH_WHY="the repo's pre-push hook failed, see $out"
  fi
  return 1
}

# Finds or creates the PR of round 0 and writes its header line. Needs body.md.
open_pr() {
  local prs title url
  prs="$(open_prs)" || published retry "could not list the open pull requests: $(gh_error)"
  url="$(printf '%s' "$prs" | jq -r 'map(select(.baseRefName == "main"))[0].url // empty')"
  if [ -z "$url" ]; then
    title="$(sed -n 1p "$PR_DIR/body.md")"; title="${title//$'\r'/}"
    sed 1d "$PR_DIR/body.md" | awk 'NF { seen = 1 } seen' > "$WORK/body.md"
    url="$(gh_read pr create -R "$GH" --base main --head "$BRANCH" --title "$title" --body-file "$WORK/body.md")" \
      || published retry "could not open the pull request: $(gh_error)"
    url="$(printf '%s\n' "$url" | grep '^https://' | tail -n 1)"
  fi
  pr_number "$url" >/dev/null || published retry "unexpected pull request URL '$url'"
  put_line PR "$url" || cannot_write
  PR_URL="$url"
}

# Posts every reply that is not held and has no marker on the PR yet. Args: <outbox> <number>
post_replies() {
  local id kind thread path
  # shellcheck disable=SC2016
  jq -n -r --slurpfile out "$1" --slurpfile f "$WORK/facts.json" '
    $f[0] as $f | $out[0].replies[] | select(.hold != true and .drop != true) | .comment as $id
    | select(($f.handled | index([$id])) == null) | first($f.comments[] | select(.id == $id)) | [.id, .kind, .thread // "-"] | @tsv' \
    > "$WORK/to-post" || published retry "could not work out the replies"
  while IFS="$(printf '\t')" read -r id kind thread; do
    path="repos/$GH/issues/$2/comments"
    [ "$kind" != thread ] || path="repos/$GH/pulls/$2/comments/$thread/replies"
    # shellcheck disable=SC2016
    jq -c --argjson id "$id" 'first(.replies[] | select(.comment == $id)) | {body: "\(.body)\n\n<!-- harlo:\($id) -->"}' "$1" \
      | gh_send api -X POST "$path" --input - || published retry "could not post the reply to comment $id: $(gh_error)"
  done < "$WORK/to-post"
}

# Reruns the failed jobs of the listed runs: only a finished first attempt of this branch's current commit,
# so a rerun happens once and never touches another branch's workflow. Args: <outbox>
rerun_ci() {
  local run facts
  for run in $(jq -r '.rerun // [] | .[]' "$1"); do
    facts="$(gh_read api "repos/$GH/actions/runs/$run" --jq '[.head_branch, .head_sha, .status, .run_attempt] | join(" ")')" || {
      grep -q 'HTTP 404' "$WORK/gh.err" || published retry "could not read CI run $run: $(gh_error)"
      facts=gone
    }
    if [ "$facts" = "$BRANCH $(local_tip) completed 1" ]; then
      gh_send api -X POST "repos/$GH/actions/runs/$run/rerun-failed-jobs" </dev/null || published retry "could not rerun CI run $run: $(gh_error)"
    else
      echo "pr: CI run $run not rerun (branch, commit, status, attempt: $facts)" >&2
    fi
  done
}

cmd_publish() {
  local outbox why number=""
  POLL_NOW=false   # true: GitHub has nothing new to catch up on but replies
  case "$NOW" in
    "publish round "*|"publishing round "*) ROUND="${NOW##* }" ;;
    *) ROUND="" ;;
  esac
  [ "$PHASE" = pr ] && [[ "$ROUND" =~ ^[0-9]+$ ]] || refuse "nothing to publish, the Status is '$PHASE | $NOW'"
  outbox="$PR_DIR/round-$ROUND.json"
  [ -d "$PR_DIR" ] || mkdir -p "$PR_DIR"
  if [ "$ROUND" = 0 ]; then
    [ -f "$outbox" ] || echo '{"replies": [], "rerun": []}' > "$outbox"
    { sed -n 1p "$PR_DIR/body.md" | grep -q '[^[:space:]]' && sed 1d "$PR_DIR/body.md" | grep -q '[^[:space:]]'; } 2>/dev/null \
      || published invalid "$PR_DIR/body.md needs a title line and a description"
  fi
  [ -f "$outbox" ] || published invalid "no outbox at $outbox"
  why="$(outbox_errors "$outbox")"
  [ -z "$why" ] || published invalid "$outbox: $why"
  [ "$ROUND" != 0 ] || [ "$(jq '.replies | length' "$outbox")" -eq 0 ] || published invalid "$outbox: round 0 has no comments to reply to"

  set_status "$TASK_MD" pr "publishing round $ROUND" "review" || cannot_write
  load_github_repo || published blocked "origin of $REPO is not a GitHub repo"
  fetch_main || published retry "could not fetch origin/main: $(git_error)"

  if [ -n "$PR_URL" ]; then
    number="$(pr_number "$PR_URL")" || published blocked "PR: $PR_URL is not a pull request of $GH"
    read_view "$number" || published retry "could not read $PR_URL: $(gh_error)"
    if [ "$PR_STATE" != OPEN ]; then
      [ "$ROUND" = 0 ] || published gone "$PR_URL is $PR_STATE"
      number=""
    fi
  elif [ "$ROUND" != 0 ]; then
    published blocked "round $ROUND, but task.md has no PR: line"
  fi
  why="$( (check_worktree && check_foreign_commits yes) 2>&1)" || published invalid "${why#pr: refused: }"
  if [ "$ROUND" != 0 ]; then
    read_facts "$number" "$ROUND" || published retry "could not read the comments of $PR_URL: $(gh_error)"
    why="$(reply_errors "$outbox" "$PR_DIR/input-$ROUND.json")" || published retry "could not check the replies"
    [ -z "$why" ] || published invalid "$outbox: $why"
  fi

  # the PR's head was read before the push: equal to the local tip, nothing gets pushed
  [ "$ROUND" = 0 ] || [ "$PR_HEAD" != "$(local_tip)" ] || [ "$(jq '.rerun // [] | length' "$outbox")" -ne 0 ] || POLL_NOW=true
  push_branch "$outbox" || published "$PUSH" "$PUSH_WHY"
  [ -n "$number" ] || open_pr
  if [ "$ROUND" != 0 ]; then
    post_replies "$outbox" "$number"
  fi
  rerun_ci "$outbox"
  published "done"
}

# ---- poll --------------------------------------------------------------------------------------

# Args: <verdict> <reason> [<facts file>]: the one stdout line.
verdict() {
  local facts="$WORK/no-facts.json"
  echo '{}' > "$facts"
  # shellcheck disable=SC2016
  jq -c --arg v "$1" --arg r "$2" --arg url "$PR_URL" --arg head "${PR_HEAD:-}" --argjson n "${NEXT_ROUND:-null}" '
    {verdict: $v, reason: $r, url: $url, head: $head, round: (if $v == "round" then $n else null end),
     trigger: (if $v != "round" then null elif .person then "person" else "auto" end),
     comments: ((.open // []) + (if $v == "round" then .notes else [] end)), failed_checks: (.new_failed // []), conflict: (.new_conflict // false), held: (.held // [])}' "${3:-$facts}"
}

poll_error() { verdict error "$1"; exit 1; }

# A lead that ends its round writes `publish round <n>`. Any other Now in Status pr with a `PR round:` line is a
# round that ended without saying so: it becomes `publish round <n>` again, and the watcher sends it back.
round_lost() {
  local round
  [ "$PHASE" = pr ] || return 1
  round="$(own_line "$TASK_MD" "PR round")"
  [[ "$round" =~ ^[0-9]+$ ]] || return 1
  case "$NOW" in "opening PR"|"publish round "*|"publishing round "*) return 1 ;; esac
  LOST_WHY="round $round ended with 'Status: pr | Now: $NOW' instead of 'publish round $round'"
  mkdir -p "$PR_DIR" && printf '%s\n' "$LOST_WHY" > "$PR_DIR/problem.txt"
  set_status "$TASK_MD" pr "publish round $round" "back to its lead" || cannot_write
}

# What poll says about $WORK/facts.json: sets POLL_WORD (round|capped|ready|wait), POLL_WHY and POLL_TEXT, the
# waiting Now. No gh, no git, no task.md write.
decide_poll() {
  local found
  found="$(jq -r --argjson max "$MAX_AUTO_ROUNDS" '
    if (.open | length > 0) or (.new_failed | length > 0) or .new_conflict then
      if .fresh then "fresh" elif .person or .auto_rounds < $max then "round" else "capped" end
    elif .given_up | length > 0 then "given_up " + (.given_up | join(", "))
    elif .mergeable and (.held | length == 0) then (if .review == "approved" then "approved" else "mergeable" end)
    else "wait" end' "$WORK/facts.json")"
  POLL_WORD=wait; POLL_WHY=""; POLL_TEXT="waiting for review"
  case "$found" in
    fresh) POLL_WHY="a comment is under $PR_QUIET_SEC seconds old" ;;
    round) POLL_WORD=round ;;
    capped) POLL_WORD=capped; POLL_WHY="$MAX_AUTO_ROUNDS rounds in a row were started by bots, CI or conflicts only, and there is more" ;;
    "given_up "*) POLL_WORD=capped; POLL_WHY="${found#given_up } still fails after 2 fix attempts" ;;
    mergeable) POLL_WORD=ready; POLL_TEXT="mergeable, ready to merge" ;;
    approved) POLL_WORD=ready; POLL_TEXT="approved, ready to merge" ;;
  esac
}

cmd_poll() {
  local number line
  if round_lost; then verdict lost "$LOST_WHY"; return 0; fi
  [ -n "$PR_URL" ] || refuse "no pull request yet (no PR: line in $TASK_MD)"
  if round_running; then verdict busy "a round is running"; return 0; fi
  load_github_repo || poll_error "origin of $REPO is not a GitHub repo"
  number="$(pr_number "$PR_URL")" || poll_error "PR: $PR_URL is not a pull request of $GH"
  read_view "$number" || poll_error "$(gh_error)"
  case "$PR_STATE" in
    MERGED) verdict merged "merged on GitHub"; return 0 ;;
    CLOSED) verdict closed "closed without a merge"; return 0 ;;
  esac
  read_facts "$number" || poll_error "$(gh_error)"
  write_state || poll_error "could not write $PR_DIR/state.json"

  if sync_branch "$PR_HEAD"; then
    decide_poll
  else
    POLL_WORD=diverged; POLL_WHY="$SYNC_WHY"; POLL_TEXT="waiting for review"
  fi
  [ "$NOW" = "$POLL_TEXT" ] || set_waiting "$POLL_TEXT" || poll_error "could not write $TASK_MD"
  line="$(verdict "$POLL_WORD" "$POLL_WHY" "$WORK/facts.json")"
  if [ "$POLL_WORD" = round ]; then
    # what the round is given; publish checks its outbox against it, later polls do not report it again
    printf '%s\n' "$line" > "$PR_DIR/.input.$$" && mv "$PR_DIR/.input.$$" "$PR_DIR/input-$NEXT_ROUND.json" \
      || poll_error "could not write $PR_DIR/input-$NEXT_ROUND.json"
  fi
  printf '%s\n' "$line"
}

# ---- merge and finish --------------------------------------------------------------------------

# Fast-forwards local main to origin/main. Returns 1 with MAIN_WHY when it cannot.
update_main() {
  local merged files
  # untracked files stay: the fast-forward itself refuses to overwrite one
  MAIN_WHY="$(check_main_checkout "$REPO" no 2>&1)" || { MAIN_WHY="${MAIN_WHY#pr: refused: }"; return 1; }
  fetch_main || { MAIN_WHY="could not fetch origin/main: $(git_error)"; return 1; }
  git -C "$REPO" merge -q --ff-only --no-overwrite-ignore refs/remotes/origin/main >/dev/null 2>"$WORK/git.err" \
    || {
      # git lists the local files in the way on tab-indented lines, and ends in just "Aborting"
      files="$(awk -F'\t' '/^\t/ { printf "%s%s", sep, $2; sep = ", " }' "$WORK/git.err")"
      MAIN_WHY="local main cannot be fast-forwarded to origin/main: ${files:+would overwrite $files}"
      [ -n "$files" ] || MAIN_WHY="$MAIN_WHY$(git_error)"
      MAIN_WHY="$(printf '%s' "$MAIN_WHY" | cut -c1-200)"
      return 1
    }
  merged="$(jq -r '.mergeCommit.oid // empty' "$WORK/view.json")"
  [ -z "$merged" ] || is_ancestor "$merged" refs/heads/main || { MAIN_WHY="the merge commit $merged is not on main yet"; return 1; }
}

# True when everything committed on build/<id> went into the merge: the merged head is the local tip, or has
# it as an ancestor (someone pushed on top, for example with GitHub's Update branch button).
tip_was_merged() {
  local tip number
  tip="$(local_tip)" || return 1
  [ "$tip" != "$PR_HEAD" ] || return 0
  number="$(jq -r .number "$WORK/view.json")"
  have_commit "$PR_HEAD" || git -C "$REPO" fetch -q origin "refs/pull/$number/head" 2>/dev/null </dev/null || return 1
  is_ancestor "$tip" "$PR_HEAD"
}

# After a merge: the task's cleanup, which removes the worktree. Prints what it left; returns 1 while the
# worktree is still there.
remove_merged_worktree() {
  local out left
  out="$(DELEGATIONS_DIR="$DELEGATIONS_DIR" bash "$DELIVER_CLEANUP" run "$ID" 2>&1)"
  left="$(printf '%s\n' "$out" | grep -e '^left: ' -e '^cleanup: refused')"
  if [ -d "$WT" ] || worktree_registered "$REPO" "$WT"; then
    echo "pr: kept the worktree $WT (local $(local_tip), merged $PR_HEAD)." >&2
    [ -z "$left" ] || printf '%s\n' "$left" >&2
    return 1
  fi
  [ -z "$left" ] || printf '%s\n' "$left"
}

# After a merge; needs read_view. Returns 1 while something is left: main not updated (Status stays pr) or
# the worktree still there (Status landed).
finish_merged() {
  local tip landed
  if [ "$PHASE" != landed ]; then
    if ! update_main; then
      [ "$NOW" = "merged, update main" ] || set_waiting "merged, update main" || cannot_write
      echo "Merged: $PR_URL"
      echo "Local main in $REPO is not updated yet: $MAIN_WHY"
      return 1
    fi
    rm -f "$TASK_DIR/scorecard.md" "$TASK_DIR/scorecard.log"   # the one of the build: the sweep scores it again, rounds included
    tip="$(local_tip)"
    landed=()
    ! tip_was_merged || landed=(put-line Landed "Landed: $tip")   # unmerged commits: no line, the branch stays
    write_fields ${landed[@]+"${landed[@]}"} set-line Status "$(format_status landed "PR merged, local main updated" "-")" || cannot_write
  elif [ -z "$(own_line "$TASK_MD" Landed)" ] && tip_was_merged; then
    record_landed "$TASK_MD" "$(local_tip)" || cannot_write
  fi
  echo "Merged: $PR_URL"
  echo "Local main in $REPO is up to date."
  if ! remove_merged_worktree; then
    echo "pr: rerun pr.sh finish $ID once that is sorted out." >&2
    return 1
  fi
  echo "Removed the worktree $WT."
  branch_line "$REPO" "$TASK_MD" "$ID"
}

cmd_finish() {
  local number
  case "$PHASE" in
    pr) if round_running; then refuse "a round is running (Now: $NOW)"; fi ;;
    done|landed|paused) ;;   # paused: only a closed pull request, checked below
    *) refuse "Status is '${PHASE:-none}', a round is running or there is no pull request" ;;
  esac
  [ -n "$PR_URL" ] || refuse "no pull request (no PR: line in $TASK_MD)"
  load_github_repo || refuse "origin of $REPO is not a GitHub repo"
  number="$(pr_number "$PR_URL")" || refuse "PR: $PR_URL is not a pull request of $GH"
  read_view "$number" || refuse "could not read $PR_URL: $(gh_error)"
  [ "$PHASE" != paused ] || [ "$PR_STATE" = CLOSED ] || refuse "a round is paused (Now: $NOW)"
  case "$PR_STATE" in
    MERGED) finish_merged ;;
    CLOSED)
      [ "$PHASE" != landed ] || refuse "Status is landed, but $PR_URL was closed without a merge"
      rm -f "$TASK_DIR/scorecard.md" "$TASK_DIR/scorecard.log"
      # one swap: a rerun finds the task still in pr, or done without its PR
      write_fields set-line Status "$(format_status "done" "PR closed without a merge" "land it or open a PR")" \
        drop-line "PR round" drop-line PR || cannot_write
      bring_back_worktree || echo "pr: could not bring back the worktree $WT" >&2
      run_cleanup
      echo "$PR_URL was closed without a merge."
      echo "The task is done again: L lands it, P opens a new pull request." ;;
    *) refuse "$PR_URL is still open" ;;
  esac
}

# Why GitHub does not let it merge, for the refusal.
merge_state_text() {
  case "$(fact .merge_state)" in
    BLOCKED) echo "a required approval or check is missing" ;;
    BEHIND) echo "the repo wants the branch up to date with main: press Update branch on GitHub" ;;
    DIRTY) echo "it conflicts with main" ;;
    DRAFT) echo "it is a draft" ;;
    UNSTABLE) echo "a check is failing or still running" ;;
    *) echo "GitHub says $(fact .merge_state)" ;;
  esac
}

cmd_merge() {
  local number open methods method tip
  [ "$PHASE" = pr ] || refuse "Status is '${PHASE:-none}', not pr"
  if round_running; then refuse "a round is running (Now: $NOW)"; fi
  [ -n "$PR_URL" ] || refuse "no pull request (no PR: line in $TASK_MD)"
  load_github_repo || refuse "origin of $REPO is not a GitHub repo"
  number="$(pr_number "$PR_URL")" || refuse "PR: $PR_URL is not a pull request of $GH"
  read_view "$number" || refuse "could not read $PR_URL: $(gh_error)"
  [ "$PR_STATE" != CLOSED ] || refuse "$PR_URL is closed"
  if [ "$PR_STATE" = OPEN ]; then
    read_facts "$number" || refuse "could not read the comments of $PR_URL: $(gh_error)"
    open="$(fact '[.open[].url, (.held[] | "held reply to comment \(.)")] | join(", ")')"
    [ -z "$open" ] || refuse "comments are not handled yet: $open"
    open="$(fact '.changes | join(", ")')"
    [ -z "$open" ] || refuse "$open requested changes: a new review by them clears it, or dismissing theirs on GitHub"
    [ "$(fact .mergeable)" = true ] || refuse "$PR_URL is not mergeable: $(merge_state_text)"
    tip="$(local_tip)"
    [ "$tip" = "$PR_HEAD" ] || refuse "the PR's head is not the local $BRANCH: local ${tip:-none}, PR $PR_HEAD (the next poll fast-forwards it when it can)"
    methods="$(gh_read repo view "$GH" --json rebaseMergeAllowed,squashMergeAllowed --jq '"\(.rebaseMergeAllowed) \(.squashMergeAllowed)"')" \
      || refuse "could not read the merge settings of $GH: $(gh_error)"
    case "$methods" in
      true*) method=--rebase ;;
      *" true") method=--squash ;;
      *) refuse "$GH allows neither rebase nor squash merges" ;;
    esac
    if ! gh_send pr merge "$number" -R "$GH" "$method" --match-head-commit "$PR_HEAD" </dev/null; then
      cp "$WORK/gh.err" "$WORK/merge.err"
      # a lost answer is not a failed merge
      { read_view "$number" && [ "$PR_STATE" = MERGED ]; } || { cp "$WORK/merge.err" "$WORK/gh.err"; refuse "GitHub did not merge it: $(gh_error)"; }
    else
      read_view "$number" || refuse "GitHub took the merge, but $PR_URL cannot be read: $(gh_error). The watcher finishes it"
    fi
    if [ "$PR_STATE" != MERGED ]; then
      echo "GitHub took the merge of $PR_URL but has not merged it yet (a merge queue)."
      echo "The watcher cleans up once it is merged."
      return 0
    fi
  fi
  finish_merged || true   # it is merged; what is left is in the output and the watcher goes on with it
}

usage() { echo "usage: pr.sh open|round|publish|poll|merge|finish <task-id>" >&2; exit 2; }

main() {
  [ "$#" -eq 2 ] || usage
  case "$1" in open|round|publish|poll|merge|finish) ;; *) usage ;; esac
  case "$2" in ''|*/*|.*) usage ;; esac
  load_task "$2"
  trap cleanup EXIT
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/harlo-pr.XXXXXX")" || exit 1
  PR_URL=""; PR_HEAD=""
  if ! take_lock; then
    [ "$1" != poll ] || { verdict busy "another pr.sh is running for this task"; return 0; }
    refuse "another pr.sh is running for $ID (pid $(cat "$TASK_DIR/pr.lock" 2>/dev/null)), try again when it is done"
  fi
  load_status
  "cmd_$1"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
