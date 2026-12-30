#!/bin/bash
# Tests for release.sh: throwaway repos with the script copied in (it tags the repo it lives in),
# each with its own git identity and a local bare origin that must never receive anything.

RELEASE="$(cd "$(dirname "$0")" && pwd)/release.sh"
FAIL=0
# Isolate from the caller's git env and user config.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars) GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; FAIL=1; }
is() { [ "$2" = "$3" ] && ok "$1" || bad "$1: want '$3', got '$2'"; }

# set_compatibility <repo> <n>: write the constant release.sh reads (not committed).
set_compatibility() {
  printf 'package main\n\nconst compatibility = %s\n' "$2" >"$1/cli/version.go"
}

# commit <repo> <message>
commit() {
  git -C "$1" add -A
  git -C "$1" commit -q --allow-empty -m "$2"
}

# new_repo <name>: repo on main with release.sh, compatibility 1 and a bare origin holding the first commit.
new_repo() {
  local r="$TMP/$1"
  mkdir -p "$r/cli"
  git init -q -b main "$r"
  git init -q --bare -b main "$r.origin"
  git -C "$r" config user.name t
  git -C "$r" config user.email t@t
  cp "$RELEASE" "$r/release.sh"
  set_compatibility "$r" 1
  printf '# Changelog\n\nIntro.\n' >"$r/CHANGELOG.md"
  commit "$r" "chore: init"
  git -C "$r" remote add origin "$r.origin"
  git -C "$r" push -q origin main
  echo "$r"
}

# released <name> <tag>: a repo whose HEAD is tagged <tag>, as an earlier release left it.
released() {
  local r
  r=$(new_repo "$1")
  git -C "$r" tag -a "$2" -m "$2"
  echo "$r"
}

# release <repo>: run it from outside the repo; sets $out and $rc.
release() {
  out=$(cd "$TMP" && bash "$1/release.sh" 2>&1)
  rc=$?
}

# state <repo>: what a release that does nothing must leave alone.
state() {
  git -C "$1" rev-parse HEAD
  git -C "$1" tag -l
  git -C "$1" status --porcelain
  cat "$1/CHANGELOG.md" 2>&1
}

tags() { git -C "$1" tag -l | tr '\n' ' '; }

# expect_next <label> <repo> <tag>: release succeeds and tags HEAD, a new commit of only CHANGELOG.md, with <tag>.
expect_next() {
  local parent
  parent=$(git -C "$2" rev-parse HEAD)
  release "$2"
  is "$1: exit" "$rc" 0
  is "$1: tag on HEAD" "$(git -C "$2" tag --points-at HEAD)" "$3"
  is "$1: annotated" "$(git -C "$2" cat-file -t "$3" 2>/dev/null)" tag
  is "$1: one commit" "$(git -C "$2" rev-parse 'HEAD^')" "$parent"
  is "$1: only CHANGELOG.md in it" "$(git -C "$2" diff --name-only 'HEAD^' HEAD)" CHANGELOG.md
  is "$1: entry on top, in the tag" "$(git -C "$2" show "$3:CHANGELOG.md" | grep -m 1 '^## ')" "## $3 - $(date +%Y-%m-%d)"
}

# expect_nothing <label> <repo>: release succeeds, says so and changes nothing.
expect_nothing() {
  local before
  before=$(state "$2")
  release "$2"
  is "$1: exit" "$rc" 0
  case "$out" in *"nothing to release"*) ok "$1: says so" ;; *) bad "$1: says so: $out" ;; esac
  is "$1: nothing changed" "$(state "$2")" "$before"
}

# expect_error <label> <repo>: release fails and changes nothing.
expect_error() {
  local before
  before=$(state "$2")
  release "$2"
  [ "$rc" -ne 0 ] && ok "$1: fails" || bad "$1: fails: $out"
  is "$1: nothing changed" "$(state "$2")" "$before"
}

# first release
r=$(new_repo first)
expect_next "first tag" "$r" v1.0.0
case "$out" in *v1.0.0*"git push --follow-tags"*) ok "prints tag and push command" ;; *) bad "prints tag and push command: $out" ;; esac
is "no push: origin has no tag" "$(tags "$r.origin")" ""

r=$(released fix v1.0.0); commit "$r" "fix: a bug"
expect_next "fix is a patch" "$r" v1.0.1
is "no push: origin main unchanged" "$(git -C "$r.origin" rev-parse main)" "$(git -C "$r" rev-parse 'HEAD~2')"
is "no push: origin has no new tag" "$(tags "$r.origin")" ""

r=$(released scoped-fix v1.2.3); commit "$r" "fix(cli): a bug"
expect_next "scoped fix is a patch" "$r" v1.2.4

r=$(released feat v1.0.3); commit "$r" "feat: a thing"
expect_next "feat is a minor" "$r" v1.1.0

r=$(released scoped-feat v1.0.0); commit "$r" "feat(board): a thing"
expect_next "scoped feat is a minor" "$r" v1.1.0

r=$(released fix-feat v1.0.0); commit "$r" "fix: a bug"; commit "$r" "feat: a thing"; commit "$r" "fix: another"
expect_next "fix and feat are a minor" "$r" v1.1.0

r=$(released bang v1.0.0); commit "$r" "refactor!: drop a flag"
expect_next "! is a minor" "$r" v1.1.0

r=$(released scoped-bang v1.0.0); commit "$r" "fix(cli)!: rename a flag"
expect_next "scoped ! is a minor" "$r" v1.1.0

r=$(released footer v1.0.0); commit "$r" "$(printf 'chore: drop a flag\n\nBREAKING CHANGE: the flag is gone')"
expect_next "BREAKING CHANGE footer is a minor" "$r" v1.1.0

r=$(released two-digit v1.9.0); commit "$r" "feat: a thing"
expect_next "1.9.0 is followed by 1.10.0" "$r" v1.10.0

r=$(released highest v1.9.0); commit "$r" "feat: a thing"; git -C "$r" tag -a v1.10.0 -m v1.10.0; commit "$r" "fix: a bug"
expect_next "1.10.0 is the last tag after 1.9.0" "$r" v1.10.1

r=$(released raised v1.4.2); set_compatibility "$r" 2; commit "$r" "refactor!: new ls output"
expect_next "raised constant is a major" "$r" v2.0.0

r=$(released lowered v2.0.0); set_compatibility "$r" 1; commit "$r" "fix: a bug"
expect_error "constant below the last major" "$r"

r=$(released uncommitted v1.0.0); commit "$r" "fix: a bug"; set_compatibility "$r" 2
expect_next "uncommitted constant is not read" "$r" v1.0.1

r=$(new_repo unreadable); echo 'package main' >"$r/cli/version.go"; commit "$r" "fix: a bug"
expect_error "unreadable constant" "$r"

r=$(released docs v1.0.0); commit "$r" "docs: words"; commit "$r" "chore: tidy"; commit "$r" "refactor: move"
expect_nothing "only docs, chore, refactor" "$r"

r=$(released lookalike v1.0.0); commit "$r" "fixture: x"; commit "$r" "feature: y"; commit "$r" "docs: the fix: and feat: words"
expect_nothing "lookalike subjects" "$r"

r=$(released tagged v1.0.0)
expect_nothing "HEAD already tagged" "$r"

r=$(released other-v v1.0.0); commit "$r" "fix: a bug"
git -C "$r" tag -a v2-rc -m rc
git -C "$r" tag -a v9.9.9-beta -m beta
git -C "$r" tag -a vendor -m vendor
release "$r"
is "other v* names: exit" "$rc" 0
is "other v* names: next tag" "$(git -C "$r" tag -l v1.0.1)" v1.0.1

# the changelog entry
today=$(date +%Y-%m-%d)
r=$(released entry v1.0.0)
commit "$r" "fix(cli): a \`quoted\` & \\n bug"; commit "$r" "docs: words"; commit "$r" "feat(board): a thing"
commit "$r" "fix: an older bug"; commit "$r" "refactor(cli)!: drop a flag"
commit "$r" "$(printf 'chore: drop a file\n\nBREAKING CHANGE: the file is gone')"
release "$r"
is "entry" "$(cat "$r/CHANGELOG.md")" "# Changelog

Intro.

## v1.1.0 - $today

### Breaking changes

- drop a file
- **cli:** drop a flag

### Features

- **board:** a thing

### Fixes

- an older bug
- **cli:** a \`quoted\` & \\n bug"

first_entry=$(sed -n '/^## v1.1.0/,$p' "$r/CHANGELOG.md")
commit "$r" "fix: a later bug"
expect_next "second release" "$r" v1.1.1
is "second release: above the first, which is unchanged" "$(sed -n '/^## /,$p' "$r/CHANGELOG.md")" "## v1.1.1 - $today

### Fixes

- a later bug

$first_entry"
expect_nothing "right after a release" "$r"

r=$(new_repo first-entry); commit "$r" "feat: a thing"; release "$r"
is "first release's entry" "$(sed -n '/^## /,$p' "$r/CHANGELOG.md")" "## v1.0.0 - $today

First release."

r=$(released major-entry v1.4.2); set_compatibility "$r" 2; commit "$r" "refactor: new ls output"; release "$r"
is "major release's entry" "$(sed -n '/^## /,$p' "$r/CHANGELOG.md")" "## v2.0.0 - $today

Works only with harlo 2.x on your other machines: update them too."

# failed releases
r=$(released edited v1.0.0); commit "$r" "fix: a bug"; echo mine >>"$r/CHANGELOG.md"
expect_error "edited changelog" "$r"

r=$(released no-changelog v1.0.0); rm "$r/CHANGELOG.md"; commit "$r" "fix: a bug"
expect_error "no changelog" "$r"

r=$(released commit-fails v1.0.0); commit "$r" "fix: a bug"
printf '#!/bin/sh\nexit 1\n' >"$r/.git/hooks/pre-commit"; chmod +x "$r/.git/hooks/pre-commit"
expect_error "commit refused" "$r"

# A tag of that name on another branch makes `git tag` fail after the release commit.
r=$(released tag-fails v1.0.0)
git -C "$r" checkout -q -b other; commit "$r" "chore: elsewhere"; git -C "$r" tag -a v1.0.1 -m v1.0.1
git -C "$r" checkout -q main; commit "$r" "fix: a bug"
echo staged >"$r/staged"; git -C "$r" add staged; echo '# edited' >>"$r/cli/version.go"
expect_error "tag exists on another branch, other edits in the tree" "$r"

r=$(released other-edits v1.0.0); commit "$r" "fix: a bug"
echo staged >"$r/staged"; git -C "$r" add staged; echo '# edited' >>"$r/cli/version.go"
expect_next "other edits in the tree" "$r" v1.0.1
is "other edits stay uncommitted" "$(git -C "$r" status --porcelain)" " M cli/version.go
A  staged"

exit $FAIL
