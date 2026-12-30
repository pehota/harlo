#!/bin/bash
#
# Release harlo's next version; run it right before a push. It adds the version's entry to CHANGELOG.md, commits
# that file alone and tags the commit, annotated. A failed release leaves the file, the commits and the tags as
# they were. Pushes nothing: it prints the tag and the push command.
#
# The last release is the highest vX.Y.Z tag reachable from HEAD; none gives v<compatibility>.0.0. The
# compatibility number is `const compatibility = N` in cli/version.go as committed at HEAD: above the last
# major gives vN.0.0. Otherwise the commits since the last release decide: a feat or a breaking mark
# (`type!:`, `type(scope)!:`, a `BREAKING CHANGE:` footer) is a minor, else a fix is a patch, else there is
# nothing to release. See docs/delegation/machines.md §6.

set -u
# Drop repo-local git env a hook may export (GIT_DIR, ...), so only this repo is tagged.
# shellcheck disable=SC2046
unset $(git rev-parse --local-env-vars)
cd "$(dirname "$0")" || exit 1

fail() {
  echo "release: $1" >&2
  exit 1
}

nothing_to_release() {
  echo "nothing to release: $1"
  exit 0
}

# release_tags <git tag selector...>: the strict vX.Y.Z tags it selects, highest first.
release_tags() {
  git tag "$@" --sort=-v:refname | grep -E '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
}

committed_compatibility() {
  git show HEAD:cli/version.go 2>/dev/null |
    sed -n 's/^const compatibility = \([1-9][0-9]*\)[[:space:]]*\(\/\/.*\)\{0,1\}$/\1/p'
}

# changes_since <tag>: one `<breaking|feat|fix> <changelog line>` per such commit after <tag>, newest first.
changes_since() {
  local log
  # \001 marks a subject; the lines up to the next one are that commit's body.
  log=$(git log --no-show-signature --format='%x01%s%n%b' "$1..HEAD") || fail "cannot read the commits since $1"
  awk '
    function flush() { if (kind != "") print kind, "- " text; kind = "" }
    /^\001/ {
      flush()
      text = substr($0, 2)
      if (text ~ /^[a-z]+(\([^)]*\))?!:/) kind = "breaking"
      else if (text ~ /^feat(\([^)]*\))?:/) kind = "feat"
      else if (text ~ /^fix(\([^)]*\))?:/) kind = "fix"
      # "fix(cli): words" reads "**cli:** words"
      if (match(text, /^[a-z]+(\([^)]*\))?!?:/)) {
        scope = substr(text, 1, RLENGTH)
        text = substr(text, RLENGTH + 1)
        sub(/^ +/, "", text)
        if (scope ~ /\(.+\)/) {
          sub(/^[^(]*\(/, "", scope)
          sub(/\).*$/, "", scope)
          text = "**" scope ":** " text
        }
      }
      next
    }
    /^BREAKING[ -]CHANGE: / { kind = "breaking" }
    END { flush() }
  ' <<<"$log"
}

# section <title> <kind>: that kind's lines of $changes under a heading; nothing when there are none.
section() {
  local lines
  lines=$(sed -n "s/^$2 //p" <<<"$changes")
  [ -z "$lines" ] || printf '\n### %s\n\n%s\n' "$1" "$lines"
}

# changelog_entry: the entry of $next, from $last, $compatibility and $changes.
changelog_entry() {
  echo "## $next - $(date +%Y-%m-%d)"
  if [ -z "$last" ]; then
    printf '\nFirst release.\n'
  elif [ "$next" = "v$compatibility.0.0" ]; then
    printf '\nWorks only with harlo %s.x on your other machines: update them too.\n' "$compatibility"
  fi
  section "Breaking changes" breaking
  section Features feat
  section Fixes fix
}

# add_entry <entry>: put it above the newest entry of CHANGELOG.md, or at the end when there is none.
add_entry() {
  local old
  old=$(cat CHANGELOG.md) || return 1
  ENTRY="$1" awk '
    /^## / && !added { print ENVIRON["ENTRY"] "\n"; added = 1 }
    { print }
    END { if (!added) print "\n" ENVIRON["ENTRY"] }
  ' <<<"$old" >CHANGELOG.md
}

# undo_release: back to the commit before the release; other staged and edited files stay as they are.
undo_release() {
  [ "$(git rev-parse HEAD)" = "$before" ] || git reset -q --soft "$before"
  git checkout -q "$before" -- CHANGELOG.md
}

compatibility=$(committed_compatibility)
[ -n "$compatibility" ] || fail "no 'const compatibility = N' in cli/version.go at HEAD"

last=$(release_tags --merged HEAD | head -n 1)
changes=""
if [ -z "$last" ]; then
  next="v$compatibility.0.0"
else
  tagged=$(release_tags --points-at HEAD | head -n 1)
  [ -z "$tagged" ] || nothing_to_release "HEAD is already tagged $tagged"
  changes=$(changes_since "$last") || exit 1
  IFS=. read -r major minor patch <<<"${last#v}"
  if [ "$compatibility" -lt "$major" ]; then
    fail "compatibility $compatibility is below the major of the last release $last"
  elif [ "$compatibility" -gt "$major" ]; then
    next="v$compatibility.0.0"
  else
    if grep -qE '^(breaking|feat) ' <<<"$changes"; then
      next="v$major.$((minor + 1)).0"
    elif [ -n "$changes" ]; then
      next="v$major.$minor.$((patch + 1))"
    else
      nothing_to_release "no feat, fix or breaking commit since $last"
    fi
  fi
fi

git cat-file -e HEAD:CHANGELOG.md 2>/dev/null || fail "no CHANGELOG.md at HEAD"
[ -z "$(git status --porcelain -- CHANGELOG.md)" ] || fail "CHANGELOG.md has uncommitted edits: commit or undo them first"

before=$(git rev-parse HEAD) || fail "cannot read HEAD"
trap undo_release EXIT
add_entry "$(changelog_entry)" || fail "could not write CHANGELOG.md"
git commit -q -m "chore(release): $next" -- CHANGELOG.md || fail "could not commit CHANGELOG.md"
git tag -a "$next" -m "harlo $next" || fail "could not create the tag $next"
trap - EXIT
echo "tagged $next"
echo "push it with the commits: git push --follow-tags"
