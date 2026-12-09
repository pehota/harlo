#!/bin/bash
#
# test-node-path.sh — tests for node-path.sh, on temp repos and a fixture root of
# installed Node versions (NODE_VERSION_ROOTS points the script at it).

set -u
cd "$(dirname "$0")" || exit 1
NODE_PATH_SH="$PWD/node-path.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
eq()  { if [ "$1" = "$2" ]; then ok "$3"; else bad "$3: expected '$1', got '$2'"; fi; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Installed versions in the three layouts: <root>/v<ver>/bin (nvm), <root>/v<ver>/installation/bin (fnm),
# <root>/<ver>/bin (mise). The root path has a space.
NVM="$TMP/nvm root"
FNM="$TMP/fnm"
mkdir -p "$NVM/v20.11.0/bin" "$NVM/v20.9.0/bin" "$NVM/v20.11.1/bin" "$NVM/v200.1.0/bin" "$NVM/v18.0.0/bin" "$NVM/latest/bin" \
  "$FNM/v22.1.0/installation/bin" "$FNM/v22.0.0/installation/bin"
for d in "$NVM"/*/bin "$FNM"/*/installation/bin; do touch "$d/node"; chmod +x "$d/node"; done
mkdir -p "$NVM/v21.0.0/bin"          # no node binary: not installed
export NODE_VERSION_ROOTS="$NVM:$FNM:$TMP/missing"

repo() { rm -rf "$TMP/r"; mkdir -p "$TMP/r"; printf '%s\n' "$2" > "$TMP/r/$1"; }
run()  { OUT="$(bash "$NODE_PATH_SH" "$TMP/r" 2>"$TMP/err")"; RC=$?; ERR="$(cat "$TMP/err")"; }

mkdir -p "$TMP/r"
run
eq "0||" "$RC|$OUT|$ERR" "no .nvmrc or .node-version: empty, silent, exit 0"

repo .nvmrc 20
run
eq "0|PATH=\"$NVM/v20.11.1/bin:\$PATH\"|" "$RC|$OUT|$ERR" "major 20: highest installed 20.x, not 200.x, path with a space quoted, \$PATH literal"

repo .nvmrc v20
run; eq "PATH=\"$NVM/v20.11.1/bin:\$PATH\"" "$OUT" "v20 matches like 20"
repo .nvmrc 20.11
run; eq "PATH=\"$NVM/v20.11.1/bin:\$PATH\"" "$OUT" "20.11 matches 20.11.x, highest"
repo .nvmrc v20.11.0
run; eq "PATH=\"$NVM/v20.11.0/bin:\$PATH\"" "$OUT" "v20.11.0 matches exactly"
repo .nvmrc 22
run; eq "PATH=\"$FNM/v22.1.0/installation/bin:\$PATH\"" "$OUT" "fnm layout (installation/bin)"
repo .node-version "20.9.0
"
run; eq "PATH=\"$NVM/v20.9.0/bin:\$PATH\"" "$OUT" ".node-version is read"
printf '22\n' > "$TMP/r/.node-version"; printf '18\n' > "$TMP/r/.nvmrc"
run; eq "PATH=\"$NVM/v18.0.0/bin:\$PATH\"" "$OUT" ".nvmrc wins over .node-version"

for v in 'lts/*' node 19 21 20.12 ''; do
  repo .nvmrc "$v"
  run
  case "$ERR" in *"node-path:"*) w=warn ;; *) w=silent ;; esac
  eq "0||warn" "$RC|$OUT|$w" "'$v': no output, stderr warning, exit 0"
  eq 1 "$(printf '%s\n' "$ERR" | wc -l | tr -d ' ')" "'$v': warning is one line"
done

[ "$FAIL" -eq 0 ]
