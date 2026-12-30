#!/bin/sh
#
# The steps of `harlo update` in a harlo checkout: `look <root>` fetches and says what is missing, and
# `apply <root> <commit>` fast-forwards to the confirmed commit and installs. `version <root>` prints the
# version a build of the checkout gets; install.sh asks for it here. One script for this machine
# and for another one, so it also updates a harlo that has no `update` command. It can be piped to
# `sh -s`, so everything is in functions and nothing runs before the last line.

set -eu

die() { echo "$1" >&2; exit 1; }

branch() { git symbolic-ref -q --short HEAD || echo "(detached)"; }

# Tracked files with edits; untracked files do not count.
edits() { git status --porcelain --untracked-files=no | wc -l | tr -d ' '; }

own_commits() { git rev-list --count origin/main..HEAD; }

fetch_main() {
  git fetch -q origin +refs/heads/main:refs/remotes/origin/main || die "git fetch origin main failed"
}

# The one rule for the version. Without a v* tag: 0.0.0-<commits>-g<sha>, which compares like any
# describe output.
version() {
  if described=$(git describe --match 'v*' 2>/dev/null); then
    echo "${described#v}"
  else
    commits=$(git rev-list --count HEAD)
    echo "0.0.0-$commits-g$(git rev-parse --short HEAD)"
  fi
}

# Plain `<key> <value>` lines, which parseLook reads.
look() {
  fetch_main
  state_branch=$(branch)
  state_edits=$(edits)
  state_own=$(own_commits)
  state_head=$(git rev-parse HEAD)
  state_target=$(git rev-parse origin/main)
  state_version=$(version)
  printf 'branch %s\nedits %s\nown %s\nhead %s\ntarget %s\nversion %s\n' \
    "$state_branch" "$state_edits" "$state_own" "$state_head" "$state_target" "$state_version"
  git log --no-decorate --no-show-signature --format='commit %h %s' HEAD..origin/main
}

# Looks again: the checkout may have changed since the confirm.
apply() {
  [ "$(branch)" = main ] || die "the checkout is no longer on main, nothing changed"
  [ "$(edits)" = 0 ] || die "the checkout has local edits now, nothing changed"
  [ "$(own_commits)" = 0 ] || die "the checkout has commits of its own now, nothing changed"
  git merge -q --ff-only "$1" || die "cannot fast-forward to $1"
  ./install.sh --yes </dev/null
}

main() {
  # shellcheck disable=SC2046
  unset $(git rev-parse --local-env-vars)
  GIT_TERMINAL_PROMPT=0
  export GIT_TERMINAL_PROMPT
  [ $# -ge 2 ] || die "usage: look <root> | apply <root> <commit> | version <root>"
  cd "$2" || die "no harlo checkout at $2"
  case "$1" in
    look) look ;;
    version) version ;;
    apply) apply "${3:?the confirmed commit}" ;;
    *) die "unknown step $1" ;;
  esac
}

main "$@"
