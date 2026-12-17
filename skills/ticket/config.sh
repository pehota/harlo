#!/bin/bash
#
# config.sh — the only writer of harlo's config file, ${HARLO_CONFIG:-~/.harlo/config.json}.
# Holds each tracker project's start and done status, saved once the user confirmed them.
#
#   config.sh get <tracker:project>
#       prints {"start":"..","done":".."} and exits 0; no file or no entry: exit 1, nothing printed.
#   config.sh set <tracker:project> <start status> <done status>
#       writes that entry under .trackers, keeps every other key, atomic (temp file + mv),
#       creates the file and its dir when missing.
#
# Keys: jira:<PROJECT> only (v1 is Jira only). Exit 2 on bad usage, a bad key or status, or a
# config file that is not a JSON object (set changes nothing then).

set -u

CONFIG="${HARLO_CONFIG:-$HOME/.harlo/config.json}"
USAGE="usage: config.sh get <jira:PROJECT> | config.sh set <jira:PROJECT> <start status> <done status>"
NL='
'

die() { echo "config.sh: $1" >&2; exit 2; }

valid_key() { [[ "$1" =~ ^jira:[A-Z][A-Z0-9_]*$ ]]; }

valid_status() {
  [ -n "$1" ] || return 1
  case "$1" in *"$NL"*) return 1 ;; esac
}

# Exit 2 unless the config file, when present, is a JSON object.
check_file() {
  [ -f "$CONFIG" ] || return 0
  jq -e 'type == "object"' "$CONFIG" >/dev/null 2>&1 \
    || die "$CONFIG is not a JSON object; fix or remove it by hand"
}

get_entry() {
  local key="$1"
  [ -f "$CONFIG" ] || exit 1
  check_file
  jq -ce --arg k "$key" '.trackers[$k] // empty' "$CONFIG" || exit 1
}

# ponytail: no lock, two concurrent sets can lose one; add a mkdir lock if that ever happens.
set_entry() {
  local key="$1" start="$2" done="$3" dir tmp
  check_file
  dir="$(dirname "$CONFIG")"
  mkdir -p "$dir" || die "cannot create $dir"
  tmp="$(mktemp "$dir/.config.json.XXXXXX")" || die "cannot write in $dir"
  if { [ -f "$CONFIG" ] && cat "$CONFIG" || echo '{}'; } \
    | jq --arg k "$key" --arg s "$start" --arg d "$done" '.trackers[$k] = {start: $s, done: $d}' > "$tmp"; then
    mv "$tmp" "$CONFIG"
  else
    rm -f "$tmp"; die "writing $CONFIG failed"
  fi
}

main() {
  command -v jq >/dev/null || die "jq not on PATH"
  local cmd="${1:-}"
  case "$cmd" in
    get)
      [ "$#" -eq 2 ] || die "$USAGE"
      valid_key "$2" || die "bad key '$2': expected jira:<PROJECT> (v1 is Jira only)"
      get_entry "$2" ;;
    set)
      [ "$#" -eq 4 ] || die "$USAGE"
      valid_key "$2" || die "bad key '$2': expected jira:<PROJECT> (v1 is Jira only)"
      valid_status "$3" || die "bad start status: empty or more than one line"
      valid_status "$4" || die "bad done status: empty or more than one line"
      set_entry "$2" "$3" "$4" ;;
    *) die "$USAGE" ;;
  esac
}

main "$@"
