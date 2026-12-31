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
# no background upkeep after a commit, fetch or push: one more git process each time, for throwaway repos
export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1
printf '[maintenance]\n\tauto = false\n[gc]\n\tauto = 0\n[receive]\n\tautogc = false\n' > "$GIT_CONFIG_GLOBAL"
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
# the branch on the remote, read from its ref file; git only when there is none
head_sha() {
  local sha
  if [ -f "$REMOTE/refs/heads/$BRANCH" ]; then read -r sha < "$REMOTE/refs/heads/$BRANCH"; echo "$sha"
  else git --git-dir="$REMOTE" rev-parse -q --verify "refs/heads/$BRANCH"; fi
}
# an open PR's head is the branch on the remote; the later key wins when pr.sh reads it
view() {
  local pr
  pr="$(<"$GHS/view.json")"
  if [[ $pr =~ \"state\":\ ?\"OPEN\" ]]; then printf '%s, "headRefOid": "%s"}\n' "${pr%\}}" "$(head_sha)"; else printf '%s\n' "$pr"; fi
}
# <file> [<field>=<json>]: append the comment on stdin
append() {
  local id=$((9000 + $(wc -l < "$GHS/log")))
  jq -s --argjson id "$id" --argjson t "${2:-null}" '.[0] + [{id: $id, in_reply_to_id: $t, user: {login: "me", type: "User"},
    author_association: "OWNER", html_url: "u/\($id)", created_at: "2026-01-01T00:00:00Z", body: .[1].body}]' "$GHS/$1" - > "$GHS/new" && mv "$GHS/new" "$GHS/$1"
}
case "$1 $2" in
  "api user") if [ "$jqx" = .login ]; then echo me; else echo '{"login": "me"}' | out; fi ;;
  "repo view")
    if [ "$jqx" = .viewerPermission ]; then echo "$(<"$GHS/access")"
    else jq -n --arg a "$(<"$GHS/access")" --argjson m "$(<"$GHS/methods")" '$m + {viewerPermission: $a}' | out; fi ;;
  "pr list")
    if [ "$(<"$GHS/prs.json")" = "[]" ]; then echo "[]"
    else jq -c --arg h "$(head_sha)" 'map(.headRefOid = $h)' "$GHS/prs.json"; fi ;;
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
    [ -s "$GHS/resolved" ] || { echo '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[]}}}}}'; exit 0; }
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
        if [ "$(<"$GHS/$f.json")" = "[]" ]; then [ -n "$paginate" ] || echo "[]"
        elif [ -n "$paginate" ]; then jq -c '. as $a | if length == 0 then [] else range(0; length; 2) as $i | $a[$i:$i + 2] end' "$GHS/$f.json"
        else jq -c '.[0:2]' "$GHS/$f.json"; fi ;;
      :*/collaborators/*) l="${path%/permission}"; l="${l##*/}"
        [ -f "$GHS/perm-$l" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
        if [ "$jqx" = .permission ]; then echo "$(<"$GHS/perm-$l")"
        else jq -n --arg p "$(<"$GHS/perm-$l")" '{permission: $p}' | out; fi ;;
      :*/actions/runs/*) out < "$GHS/run-${path##*/}" ;;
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
  # the remote gets the commit's objects but no branch: setup_waiting then only writes the two refs
  git -C "$SET/repo" push -q origin build/set 2>/dev/null
  git --git-dir="$SET/remote.git" update-ref -d refs/heads/build/set
  git -C "$SET/repo" update-ref -d refs/remotes/origin/build/set
  mkdir -p "$SET/remote.git/refs/heads/build" "$SET/repo/.git/refs/remotes/origin/build"
  rm -f "$SET"/repo/.git/hooks/*.sample "$SET"/remote.git/hooks/*.sample   # half of the files each case would copy
  SET_TIP="$(git -C "$SET/wt" rev-parse HEAD)"
}

# The names of case <id>: ID REPO WT TASK DIR, exports GHS REMOTE BRANCH. Args: <id>
case_vars() {
  ID="$1"; REPO="$TMP/$1/repo"; WT="$TMP/$1/wt"; DIR="$DELEGATIONS_DIR/$1"; TASK="$DIR/task.md"
  export GHS="$TMP/$1/gh" REMOTE="$TMP/$1/remote.git" BRANCH="build/$1"
}

# task.md and the stub's GitHub of the case, no program start. Args: <id> <After>
case_files() {
  local task
  IFS= read -r -d '' task <<TASKMD
# $1 t

Status: done | Now: ready | Next: land | Blocked on: - | Updated: 2026-01-01 00:00
Type: build | Iteration: 0/8 | Lead: t-$1 | Ping: board | Ping-session: leads
Repo: $REPO | Worktree: $WT | After: $2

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
  printf '%s' "$task" > "$TASK"
  echo "/goal the build" > "$DIR/goal.txt"
  echo WRITE > "$GHS/access"
  echo '{"rebaseMergeAllowed": true, "squashMergeAllowed": true}' > "$GHS/methods"
  echo '[]' > "$GHS/prs.json"; echo '[]' > "$GHS/inline.json"; echo '[]' > "$GHS/reviews.json"; echo '[]' > "$GHS/issue.json"
  echo '{"number": 7, "url": "https://github.com/o/r/pull/7", "state": "OPEN", "isDraft": false, "mergeCommit": null, "mergeable": "MERGEABLE",
    "mergeStateStatus": "CLEAN", "reviewDecision": "", "statusCheckRollup": []}' > "$GHS/view.json"
  : > "$GHS/log"
}

# A done build <id> with one commit. Args: <id> [<After>]
setup() {
  local config old
  case_vars "$1"
  mkdir -p "$GHS" "$DIR"
  [ -d "$SET" ] || build_set
  cp -R "$SET/repo" "$SET/remote.git" "$SET/wt" "$TMP/$1/"
  # the copy points at the set's paths and branch: move both to this case
  printf 'gitdir: %s\n' "$REPO/.git/worktrees/wt" > "$WT/.git"
  printf '%s\n' "$WT/.git" > "$REPO/.git/worktrees/wt/gitdir"
  config="$(<"$REPO/.git/config")"; old="$SET/remote.git"   # a variable: bash 3.2 mangles "$SET/..." as a pattern
  printf '%s\n' "${config//"$old"/$REMOTE}" > "$REPO/.git/config"
  git -C "$WT" branch -m "$BRANCH"
  case_files "$1" "${2:--}"
}
# The last line of OUT through a jq filter. A plain `.key` whose value needs no unescaping is read in bash.
field() {
  local line="${OUT##*$'\n'}" plain
  if [[ $1 =~ ^\.([a-z_]+)$ ]]; then
    plain="\"${BASH_REMATCH[1]}\":(\"([^\"\\]*)\"|true|false|null|[0-9]+)[,}]"
    if [[ $line =~ $plain ]]; then
      case "${BASH_REMATCH[1]}" in \"*) echo "${BASH_REMATCH[2]}" ;; *) echo "${BASH_REMATCH[1]}" ;; esac
      return
    fi
  fi
  jq -r "$1" <<< "$line"
}
edit() {
  local out
  out="$(jq "$2" "$GHS/$1")" && printf '%s\n' "$out" > "$GHS/$1"
}
# The branch in the repo and on the remote, read from the ref file; git only for a packed ref.
ref_sha() {
  local sha
  if [ -f "$1/refs/heads/$BRANCH" ]; then read -r sha < "$1/refs/heads/$BRANCH"; echo "$sha"
  elif [ -f "$1/packed-refs" ]; then git --git-dir="$1" rev-parse -q --verify "refs/heads/$BRANCH"
  else return 1; fi
}
tip() { ref_sha "$REPO/.git"; }
remote_tip() { ref_sha "$REMOTE"; }
calls() { grep -c -- "$1" "$GHS/log"; }
# A comment. Args: <file> <id> <login> <association> <body> [<extra JSON object, its keys win>]
comment() {
  local all body="$5" extra="${6:-}"
  body="${body//\\/\\\\}"; body="${body//\"/\\\"}"; body="${body//$'\n'/\\n}"
  extra="${extra#\{}"; extra="${extra%\}}"
  all="$(<"$GHS/$1")"; all="${all%]}"; all="${all%$'\n'}"
  [ "$all" = "[" ] || all="$all,"
  printf '%s{"id": %s, "in_reply_to_id": null, "user": {"login": "%s", "type": "User"}, "author_association": "%s", "body": "%s", "html_url": "u/%s", "created_at": "2026-01-01T00:00:00Z"%s}]\n' \
    "$all" "$2" "$3" "$4" "$body" "$2" "${extra:+, $extra}" > "$GHS/$1"
}
status_of() {
  local l
  while IFS= read -r l; do
    [[ $l == "Status: "* ]] || continue
    l="${l#Status: }"; echo "${l%% | Next:*}"; return
  done < "$TASK"
}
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
# A task whose pull request is open and waits for review: task.md's header and GitHub's list.
waiting_header() {
  echo '[{"number": 7, "url": "https://github.com/o/r/pull/7", "baseRefName": "main", "isCrossRepository": false}]' > "$GHS/prs.json"
  put_header PR: "PR: https://github.com/o/r/pull/7"
  put_header Type: "Type: build | Iteration: 0/8 | Lead:  | Ping: board | Ping-session: leads"
  set_task_status "pr | Now: waiting for review"
}
# An open PR in `waiting for review`, the branch pushed. Args: as setup
setup_waiting() {
  setup "$@"
  echo "$SET_TIP" > "$REMOTE/refs/heads/$BRANCH"
  echo "$SET_TIP" > "$REPO/.git/refs/remotes/origin/$BRANCH"
  waiting_header
}
