#!/bin/bash
#
# pr-stubs.sh — sourced by test-pr.sh and test-pr-flow.sh (from skills/delegate): a scratch folder TMP, a copy of
# the harness in its own git repo, a stub `gh` on PATH that keeps its pull request in files, and one task per
# case with its own repo and local bare remote. No network, never git on the real repo.

# Drop repo-local git env a hook may export and the lead's push fence.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0

TMP="$(cd "$(mktemp -d)" && pwd -P)" || exit 1
trap 'rm -rf "$TMP"' EXIT
export DELEGATIONS_DIR="$TMP/d" HOME="$TMP/home"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME/.claude"

HARNESS="$TMP/harlo"
mkdir -p "$HARNESS/skills/delegate"
cp -R ./*.sh lead-settings.json git-hooks "$HARNESS/skills/delegate/"
git init -q -b main "$HARNESS"; git -C "$HARNESS" add -A; git -C "$HARNESS" commit -qm harness
PR="$HARNESS/skills/delegate/pr.sh"
LAND="$HARNESS/skills/delegate/land.sh"

# ---- the gh stub -------------------------------------------------------------------------------
# State in $GHS: view.json (the PR), prs.json (open PRs), inline/reviews/issue.json, run-<id>, perm-<login>,
# access, methods; fail-<word>: a call holding that word fails with the file's text. $GHS/log has every call.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/bin/bash
all="$*"
printf '%s\n' "$all" >> "$GHS/log"
for f in "$GHS"/fail-*; do
  [ -f "$f" ] || continue
  case "$all" in *"${f##*/fail-}"*) cat "$f" >&2; exit 1 ;; esac
done
jqx=""; paginate=""; post=""; path=""; title=""; bodyfile=""; match=""; prev=""
for a in "$@"; do
  case "$prev" in
    --jq) jqx="$a" ;; --title) title="$a" ;; --body-file) bodyfile="$a" ;; --match-head-commit) match="$a" ;; -X) post="$a" ;;
  esac
  case "$a" in --paginate) paginate=yes ;; repos/*|user) path="$a" ;; esac
  prev="$a"
done
out() { if [ -n "$jqx" ]; then jq -r "$jqx"; else cat; fi; }
head_sha() { git --git-dir="$REMOTE" rev-parse -q --verify "refs/heads/$BRANCH"; }
view() {
  if [ "$(jq -r .state "$GHS/view.json")" = OPEN ]; then jq -c --arg h "$(head_sha)" '.headRefOid = $h' "$GHS/view.json"; else cat "$GHS/view.json"; fi
}
# <file> [<field>=<json>]: append the comment on stdin
append() {
  local id=$((9000 + $(wc -l < "$GHS/log")))
  jq -s --argjson id "$id" --argjson t "${2:-null}" '.[0] + [{id: $id, in_reply_to_id: $t, user: {login: "me", type: "User"},
    author_association: "OWNER", html_url: "u/\($id)", created_at: "2026-01-01T00:00:00Z", body: .[1].body}]' "$GHS/$1" - > "$GHS/new" && mv "$GHS/new" "$GHS/$1"
}
case "$1 $2" in
  "api user") echo '{"login": "me"}' | out ;;
  "repo view") jq -n --arg a "$(cat "$GHS/access")" --argjson m "$(cat "$GHS/methods")" '$m + {viewerPermission: $a}' | out ;;
  "pr list") jq -c --arg h "$(head_sha)" 'map(.headRefOid = $h)' "$GHS/prs.json" ;;
  "pr view") view ;;
  "pr create")
    [ -n "$(head_sha)" ] || { echo "no such branch" >&2; exit 1; }
    printf '%s' "$title" > "$GHS/title"; cp "$bodyfile" "$GHS/body"
    echo '[{"number": 7, "url": "https://github.com/o/r/pull/7", "baseRefName": "main", "isCrossRepository": false}]' > "$GHS/prs.json"
    jq '.state = "OPEN"' "$GHS/view.json" > "$GHS/new" && mv "$GHS/new" "$GHS/view.json"
    echo "https://github.com/o/r/pull/7" ;;
  "pr merge")
    [ "$match" = "$(head_sha)" ] || { echo "Head branch was modified" >&2; exit 1; }
    [ ! -f "$GHS/queue" ] || exit 0
    squash_merge.sh ;;
  "api graphql")   # the review threads; $GHS/resolved lists the resolved ones by their first comment
    [ -f "$GHS/resolved" ] || : > "$GHS/resolved"
    jq -c -R -s '{data: {repository: {pullRequest: {reviewThreads: {nodes: [split("\n")[] | select(. != "")
      | {isResolved: true, comments: {nodes: [{databaseId: tonumber}]}}]}}}}}' "$GHS/resolved" ;;
  "api "*)
    case "$post:$path" in
      POST:*/pulls/7/comments/*/replies) t="${path%/replies}"; append inline.json "${t##*/}" ;;
      POST:*/issues/7/comments) append issue.json ;;
      POST:*/rerun-failed-jobs) ;;
      :*/pulls/7/comments*|:*/pulls/7/reviews*|:*/issues/7/comments*)
        f=inline; case "$path" in */reviews*) f=reviews ;; */issues/*) f=issue ;; esac
        # pages of 2, the later ones only with --paginate
        if [ -n "$paginate" ]; then jq -c '. as $a | if length == 0 then [] else range(0; length; 2) as $i | $a[$i:$i + 2] end' "$GHS/$f.json"
        else jq -c '.[0:2]' "$GHS/$f.json"; fi ;;
      :*/collaborators/*) l="${path%/permission}"; l="${l##*/}"
        [ -f "$GHS/perm-$l" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
        jq -n --arg p "$(cat "$GHS/perm-$l")" '{permission: $p}' | out ;;
      :*/actions/runs/*) cat "$GHS/run-${path##*/}" | out ;;
      *) echo "stub: unknown api call $all" >&2; exit 1 ;;
    esac ;;
  *) echo "stub: unknown call $all" >&2; exit 1 ;;
esac
STUB
# A squash merge on the remote, as GitHub does it: new commit on main, the PR's head kept as refs/pull/7/head.
cat > "$TMP/bin/squash_merge.sh" <<'STUB'
#!/bin/bash
g() { git --git-dir="$REMOTE" "$@"; }
head="$(g rev-parse "refs/heads/$BRANCH")"
tree="$(g merge-tree --write-tree refs/heads/main "$head")" || exit 1
new="$(g commit-tree "$tree" -p refs/heads/main -m squashed)"
g update-ref refs/heads/main "$new"; g update-ref refs/pull/7/head "$head"; g update-ref -d "refs/heads/$BRANCH"
jq --arg h "$head" --arg m "$new" '.state = "MERGED" | .headRefOid = $h | .mergeCommit = {oid: $m}' "$GHS/view.json" > "$GHS/new" && mv "$GHS/new" "$GHS/view.json"
STUB
chmod +x "$TMP/bin/gh" "$TMP/bin/squash_merge.sh"
export PATH="$TMP/bin:$PATH"

# One template: a repo on main whose origin is github.com by name and a local bare repo by insteadOf.
TEMPLATE="$TMP/template"
git init -q -b main "$TEMPLATE"
echo base > "$TEMPLATE/f"; git -C "$TEMPLATE" add f; git -C "$TEMPLATE" commit -qm base

# The repo, remote and worktree every case starts from, built by the first one and copied by each.
SET="$TMP/.set"
build_set() {
  mkdir -p "$SET"
  cp -R "$TEMPLATE" "$SET/repo"
  git init -q --bare -b main "$SET/remote.git"
  git -C "$SET/repo" remote add origin git@github.com:o/r.git
  git -C "$SET/repo" config "url.$SET/remote.git.insteadOf" git@github.com:o/r.git
  git -C "$SET/repo" push -q origin main 2>/dev/null
  git -C "$SET/repo" worktree add -q -b build/set "$SET/wt"
  echo branch > "$SET/wt/f"; git -C "$SET/wt" commit -qam work
}

# A done build <id> with one commit. Sets ID REPO WT TASK DIR, exports GHS REMOTE BRANCH. Args: <id> [<After>]
setup() {
  ID="$1"; REPO="$TMP/$1/repo"; WT="$TMP/$1/wt"; DIR="$DELEGATIONS_DIR/$1"; TASK="$DIR/task.md"
  export GHS="$TMP/$1/gh" REMOTE="$TMP/$1/remote.git" BRANCH="build/$1"
  mkdir -p "$GHS" "$DIR"
  [ -d "$SET" ] || build_set
  cp -R "$SET/repo" "$SET/remote.git" "$SET/wt" "$TMP/$1/"
  # the copy points at the set's paths and branch: move both to this case
  printf 'gitdir: %s\n' "$REPO/.git/worktrees/wt" > "$WT/.git"
  printf '%s\n' "$WT/.git" > "$REPO/.git/worktrees/wt/gitdir"
  git -C "$REPO" config --rename-section "url.$SET/remote.git" "url.$REMOTE"
  git -C "$WT" branch -m "$BRANCH"
  cat > "$TASK" <<TASKMD
# $1 t

Status: done | Now: ready | Next: land | Blocked on: - | Updated: 2026-01-01 00:00
Type: build | Iteration: 0/8 | Lead: t-$1 | Ping: board | Ping-session: leads
Repo: $REPO | Worktree: $WT | After: ${2:--}

## Goal (the user's words)
PR: not a header line

## Handoffs
| n | time | phase | findings | report hash | meeting hash |
|---|---|---|---|---|---|

## Restart
(only if no lead of this task is live)
HC_SESSION="\$(bash $DIR/harness/hc-session.sh)" hc run --bg --outlive-parent --parent delegation-watch --name t-$1-1 --label task=$1 --label role=lead --label type=build --cwd $WT env HARLO_DELEGATE=$DIR/harness HARLO_LEAD=t-$1-1 GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=$DIR/harness/git-hooks claude --agent lead --permission-mode auto --settings $DIR/harness/lead-settings.json --add-dir=$DIR "\$(cat $DIR/goal.txt)"

## Resume goal
TASKMD
  echo "/goal the build" > "$DIR/goal.txt"
  echo WRITE > "$GHS/access"
  echo '{"rebaseMergeAllowed": true, "squashMergeAllowed": true}' > "$GHS/methods"
  echo '[]' | tee "$GHS/prs.json" "$GHS/inline.json" "$GHS/reviews.json" > "$GHS/issue.json"
  echo '{"number": 7, "url": "https://github.com/o/r/pull/7", "state": "OPEN", "isDraft": false, "mergeCommit": null, "mergeable": "MERGEABLE",
    "mergeStateStatus": "CLEAN", "reviewDecision": "", "statusCheckRollup": []}' > "$GHS/view.json"
  : > "$GHS/log"
}
# The last line of OUT through a jq filter.
field() { printf '%s' "$OUT" | tail -n 1 | jq -r "$1"; }
edit() { jq "$2" "$GHS/$1" > "$GHS/new" && mv "$GHS/new" "$GHS/$1"; }
tip() { git -C "$REPO" rev-parse "$BRANCH"; }
remote_tip() { git --git-dir="$REMOTE" rev-parse -q --verify "refs/heads/$BRANCH"; }
calls() { grep -c -- "$1" "$GHS/log"; }
# A comment. Args: <file> <id> <login> <association> <body> [<extra jq object>]
comment() {
  local extra="${6:-}"
  [ -n "$extra" ] || extra='{}'
  jq --argjson id "$2" --arg l "$3" --arg a "$4" --arg b "$5" '. + [{id: $id, in_reply_to_id: null, user: {login: $l, type: "User"},
    author_association: $a, body: $b, html_url: "u/\($id)", created_at: "2026-01-01T00:00:00Z"} + '"$extra"']' "$GHS/$1" > "$GHS/new" && mv "$GHS/new" "$GHS/$1"
}
status_of() { sed -n 's/^Status: //p' "$TASK" | head -n 1 | sed 's/ | Next:.*//'; }
# Writes a header line of TASK in bash, no program start: for a test's setup only (what pr.sh writes goes through
# task-field.sh). Replaces the first line above the first `## ` that starts <prefix>, else adds it under Status.
# Args: <prefix> <line>
put_header() {
  local l head=1 found="" past="" top="" rest=""
  while IFS= read -r l || [ -n "$l" ]; do
    [[ $l == "## "* ]] && head=""
    if [ -n "$head" ] && [ -z "$found" ] && [[ $l == "$1"* ]]; then l="$2"; found=1; fi
    if [ -n "$past" ]; then rest+="$l"$'\n'; continue; fi
    top+="$l"$'\n'
    [[ $l != Status:* ]] || past=1
  done < "$TASK"
  [ -n "$found" ] || top+="$2"$'\n'
  printf '%s%s' "$top" "$rest" > "$TASK"
}
set_task_status() { put_header Status: "Status: $1 | Next: x | Blocked on: - | Updated: 2026-01-01 00:00"; }
# An open PR in `waiting for review`, the branch pushed. Args: as setup
setup_waiting() {
  setup "$@"
  git -C "$WT" push -q origin "$BRANCH" 2>/dev/null
  echo '[{"number": 7, "url": "https://github.com/o/r/pull/7", "baseRefName": "main", "isCrossRepository": false}]' > "$GHS/prs.json"
  put_header PR: "PR: https://github.com/o/r/pull/7"
  put_header Type: "Type: build | Iteration: 0/8 | Lead:  | Ping: board | Ping-session: leads"
  set_task_status "pr | Now: waiting for review"
}
