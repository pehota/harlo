#!/bin/bash
#
# node-path.sh <repo> — the Node a build's repo asks for, as one env assignment.
#
# Reads <repo>/.nvmrc, else <repo>/.node-version, and finds the highest installed
# Node whose version starts with it on a component boundary (20, v20, 20.11 and
# v20.11.0 all work). Prints `PATH="<its bin dir>:$PATH"` (quoted; $PATH stays
# literal, it expands when the launch line runs), ready to splice right after
# `env` in the lead's launch line and the task.md Restart line. No version file:
# prints nothing. A version it cannot match (lts/*, a name, nothing installed):
# prints nothing and one warning line on stderr; exit 0 either way.
#
# Installed versions are looked up under the roots in NODE_VERSION_ROOTS
# (colon-separated; default: nvm, nvm.fish, fnm and mise). A root holds one
# folder per version, `v<ver>` or `<ver>`, with the bin dir at `<ver>/bin`
# (nvm, mise) or `<ver>/installation/bin` (fnm).

set -u

repo="${1:?usage: node-path.sh <repo>}"
default_roots="${NVM_DIR:-$HOME/.nvm}/versions/node:$HOME/.local/share/nvm:$HOME/Library/Application Support/fnm/node-versions:$HOME/.local/share/fnm/node-versions:$HOME/.local/share/mise/installs/node"
roots="${NODE_VERSION_ROOTS:-$default_roots}"

# Print the first line of the first version file, trimmed, without a leading v.
requested_version() {
  local f
  for f in .nvmrc .node-version; do
    [ -f "$repo/$f" ] || continue
    head -n 1 "$repo/$f" | tr -d '[:space:]' | sed 's/^v//'
    return 0
  done
  return 1
}

# Print `<version> <bin dir>` per installed Node under the roots.
installed_nodes() {
  local root dir name bin
  local IFS=:
  for root in $roots; do
    for dir in "$root"/*/; do
      name="$(basename "$dir")"; name="${name#v}"
      [[ "$name" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || continue
      for bin in "$dir/bin" "$dir/installation/bin"; do
        [ -x "$bin/node" ] && { printf '%s %s\n' "$name" "${bin/\/\///}"; break; }
      done
    done
  done
}

# Print the bin dir of the highest installed version matching <requested>.
# Args: <requested>
matching_bin() {
  local want="$1" v bin
  installed_nodes | while read -r v bin; do
    case "$v" in "$want"|"$want".*) printf '%s %s\n' "$v" "$bin" ;; esac
  done | sort -t' ' -k1,1V | tail -n 1 | cut -d' ' -f2-
}

main() {
  local want bin
  want="$(requested_version)" || return 0
  if [[ ! "$want" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
    echo "node-path: '$want' in $repo is not a version number: Node left as is" >&2
    return 0
  fi
  bin="$(matching_bin "$want")"
  if [ -z "$bin" ]; then
    echo "node-path: no installed Node matches $want from $repo: Node left as is" >&2
    return 0
  fi
  # shellcheck disable=SC2016  # $PATH stays literal: it expands at launch
  printf 'PATH="%s:$PATH"\n' "$bin"
}

main
