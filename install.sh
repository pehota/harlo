#!/bin/bash
#
# Bootstrap of harlo, for a machine that has no `harlo` yet and after local commits: checks git and Go,
# builds cli/harlo and runs `harlo install`, which does everything else (docs/delegation/machines.md §5).
# The arguments go to `harlo install`. With --check nothing is built: it changes nothing.

set -u

# The checkout is where this file really is, so a symlink to it works.
self="$0"
while [ -L "$self" ]; do
  to="$(readlink "$self")"
  case "$to" in
    /*) self="$to" ;;
    *) self="$(dirname "$self")/$to" ;;
  esac
done
root="$(cd "$(dirname "$self")" && pwd -P)" || exit 1

die() { echo "install.sh: $1" >&2; exit 1; }

# package_fix <tool>: the command that installs it here. Nothing is installed by this script.
package_fix() {
  if [ "$(uname -s)" = Darwin ]; then
    if [ "$1" = git ]; then echo "xcode-select --install"; else echo "brew install $1"; fi
    return
  fi
  if [ "$1" = go ]; then echo "install Go from https://go.dev/doc/install"; return; fi
  if command -v apt-get >/dev/null 2>&1; then echo "sudo apt-get install $1"
  elif command -v dnf >/dev/null 2>&1; then echo "sudo dnf install $1"
  elif command -v pacman >/dev/null 2>&1; then echo "sudo pacman -S $1"
  elif command -v apk >/dev/null 2>&1; then echo "sudo apk add $1"
  else echo "install $1 with your package manager"
  fi
}

# Run each tool: macOS has stubs of them that only say how to install the real one.
git --version >/dev/null 2>&1 || die "git is not installed or does not run
  fix: $(package_fix git)"
go version >/dev/null 2>&1 || die "Go is not installed or does not run
  fix: $(package_fix go)"

# A hook's env must not point git at another repository.
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE

check=
for arg in "$@"; do
  [ "$arg" = --check ] && check=1
done

if [ -n "$check" ]; then
  [ -x "$root/cli/harlo" ] || die "cli/harlo is not built, so harlo is not installed from this checkout
  fix: $root/install.sh"
else
  commit="$(git -C "$root" rev-parse --short HEAD)" || die "$root is not a git checkout with a commit"
  # Without a v* tag: 0.0.0-<commits>-g<sha>, which compares like any describe output.
  if version="$(git -C "$root" describe --match 'v*' 2>/dev/null)"; then
    version="${version#v}"
  else
    version="0.0.0-$(git -C "$root" rev-list --count HEAD)-g$commit"
  fi
  (cd "$root/cli" && go build -ldflags "-X main.version=$version -X main.commit=$commit" -o harlo .) >&2 ||
    die "the build of cli/harlo failed"
fi

exec "$root/cli/harlo" install "$@"
