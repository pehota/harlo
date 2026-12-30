#!/bin/bash
#
# test-hc-session.sh — tests for hc-session.sh: session selection, the
# executed-prints-name behaviour, and the guard that no script calls hc
# without going through hc_leads / hc_for_task / ping.sh. Stubs hc; no real hc.

set -u
cd "$(dirname "$0")" || exit 1
. ./hc-session.sh || { echo "cannot source hc-session.sh" >&2; exit 1; }

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); echo "ok   - $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; }
assert_eq() {
  if [ "$2" = "$1" ]; then ok "$3 (=$2)"; else bad "$3: expected '$1' got '$2'"; fi
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# hc stub on PATH: prints the session and its args.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/hc" <<'STUB'
#!/bin/bash
echo "session=${HC_SESSION:-unset} args=$*"
STUB
chmod +x "$TMP/bin/hc"
PATH="$TMP/bin:$PATH"

new="$TMP/new.md"
legacy="$TMP/legacy.md"
printf 'Status: x\nType: build | Iteration: 0/8 | Lead: t-x | Ping: t5q | Ping-session: mine\n' > "$new"
printf 'Status: x\nType: build | Iteration: 0/8 | Lead: t-x | Ping: t5q\n' > "$legacy"

assert_eq "t5q" "$(task_field "$new" Ping)" "task_field Ping is not confused by Ping-session"
assert_eq "mine" "$(task_field "$new" Ping-session)" "task_field Ping-session"
assert_eq "" "$(task_field "$legacy" Ping-session)" "task_field missing field is empty"

assert_eq "session=leads args=ls" "$(HC_SESSION=other hc_leads ls)" "hc_leads uses the leads session"
assert_eq "session=scratch args=ls" "$(HARLO_LEADS_SESSION=scratch hc_leads ls)" "hc_leads honours HARLO_LEADS_SESSION"
assert_eq "session=leads args=get t1" "$(hc_for_task "$new" get t1)" "hc_for_task: Ping-session task -> leads session"
assert_eq "session=default args=get t1" "$(HC_SESSION=leads hc_for_task "$legacy" get t1)" "hc_for_task: legacy task -> default session"

assert_eq "leads" "$(bash ./hc-session.sh)" "executed prints the leads session name"
assert_eq "scratch" "$(HARLO_LEADS_SESSION=scratch bash ./hc-session.sh)" "executed prints the overridden name"

# report_path: artifacts/report.md, else the older report.md, else (neither) artifacts/report.md
rp="$TMP/rp"
mkdir -p "$rp/none" "$rp/new/artifacts" "$rp/old" "$rp/both/artifacts"
: > "$rp/new/artifacts/report.md"; : > "$rp/old/report.md"
: > "$rp/both/artifacts/report.md"; : > "$rp/both/report.md"
assert_eq "$rp/new/artifacts/report.md" "$(report_path "$rp/new")" "report_path: new place"
assert_eq "$rp/old/report.md" "$(report_path "$rp/old")" "report_path: older place"
assert_eq "$rp/both/artifacts/report.md" "$(report_path "$rp/both")" "report_path: both -> new place"
assert_eq "$rp/none/artifacts/report.md" "$(report_path "$rp/none")" "report_path: neither -> new place"

# ---- guard: no bare hc call outside hc-session.sh, ping.sh and tests ---------
offenders=""
for f in ./*.sh; do
  case "$(basename "$f")" in hc-session.sh | ping.sh | handoff-gate.sh | test-*.sh) continue ;; esac
  hits="$(grep -nE '(^|[^A-Za-z0-9_./-])hc +(ls|get|kill|run|read|label|rm|send)\b' "$f" | grep -vE '^[0-9]+:[[:space:]]*#' || true)"
  [ -n "$hits" ] && offenders="$offenders$(printf '%s\n' "$hits" | sed "s|^|$(basename "$f"):|")"$'\n'
done
if [ -z "$offenders" ]; then ok "no bare hc call outside hc-session.sh, ping.sh, handoff-gate.sh, tests"; else bad "bare hc calls (use hc_leads / hc_for_task / ping.sh):"$'\n'"$offenders"; fi

[ "$FAIL" -eq 0 ]
