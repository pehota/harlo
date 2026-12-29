#!/bin/bash
#
# Tag HEAD of this repo with harlo's next version, annotated; run it right before a push. Pushes nothing:
# it prints the tag and the push command.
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

# bump_since <tag>: minor, patch or nothing, from the conventional commits after <tag>.
bump_since() {
  local subjects bodies
  subjects=$(git log --format=%s "$1..HEAD") || fail "cannot read the commits since $1"
  bodies=$(git log --format=%b "$1..HEAD") || fail "cannot read the commits since $1"
  if grep -qE '^(feat(\([^)]*\))?!?|[a-z]+(\([^)]*\))?!):' <<<"$subjects" ||
    grep -qE '^BREAKING[ -]CHANGE: ' <<<"$bodies"; then
    echo minor
  elif grep -qE '^fix(\([^)]*\))?:' <<<"$subjects"; then
    echo patch
  fi
}

compatibility=$(committed_compatibility)
[ -n "$compatibility" ] || fail "no 'const compatibility = N' in cli/version.go at HEAD"

last=$(release_tags --merged HEAD | head -n 1)
if [ -z "$last" ]; then
  next="v$compatibility.0.0"
else
  tagged=$(release_tags --points-at HEAD | head -n 1)
  [ -z "$tagged" ] || nothing_to_release "HEAD is already tagged $tagged"
  IFS=. read -r major minor patch <<<"${last#v}"
  if [ "$compatibility" -lt "$major" ]; then
    fail "compatibility $compatibility is below the major of the last release $last"
  elif [ "$compatibility" -gt "$major" ]; then
    next="v$compatibility.0.0"
  else
    bump=$(bump_since "$last") || exit 1
    case "$bump" in
      minor) next="v$major.$((minor + 1)).0" ;;
      patch) next="v$major.$minor.$((patch + 1))" ;;
      *) nothing_to_release "no feat, fix or breaking commit since $last" ;;
    esac
  fi
fi

git tag -a "$next" -m "harlo $next" || fail "could not create the tag $next"
echo "tagged $next"
echo "push it with the commits: git push --follow-tags"
