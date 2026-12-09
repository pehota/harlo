#!/bin/bash
#
# run-checks.sh — check runner for delegated build tasks.
# Design: docs/delegation/build-tasks.md §5 (check runner, diff-hash binding).
#
# Usage:
#   run-checks.sh <task dir> <worktree>   run the checks of <task dir>/task.md
#   run-checks.sh --git-rows <task dir> <worktree>
#                                         after a commit that changed nothing: run only the rows that read git
#   run-checks.sh --rebased <task dir> <worktree>
#                                         after `git rebase main`: re-run only what the change or the rebased-in main commits touch
#   run-checks.sh --hash <worktree>       print `diff <hash12>` for the current tree
#   run-checks.sh --lint <task dir>       lint the Check column of <task dir>/task.md
#
# Reads the Check column of the `## Done means` table in task.md. Runs every
# command row with `bash -c` in the worktree (pass = exit 0); a `verifier:` row
# is not run. Writes <task dir>/checks.md and prints one line:
#   checks: <passed>/<command rows> pass, <v> verifier @ diff <hash12>
# Exit 0 all command rows passed, 1 any failed (or the tree changed during the
# checks), 2 usage, parse or git error.
#
# Gate rows: a Check cell `gate <workspace>: <command>` runs <command> from the
# worktree root, verbatim. Changed paths = the diff against the merge-base with
# local main plus untracked files. A path under a non-root gate workspace maps
# to the deepest one; a path under none (lockfile, root config, CI, a root file)
# runs ALL gates; no finer selection inside a workspace. A gate with no mapped
# path is `skip` in checks.md and named on stdout before the summary line:
#   skip: gate <workspace> (<reason>)
# Skips count in neither p nor m of `checks: p/m pass`. --git-rows keeps a skip
# row as it is.
#
# Failing gates re-run on the base: after the checks of a run (--git-rows included, from the
# cache), each FAILING `gate <ws>: <cmd>` row re-runs the same command on the merge-base
# commit diff_hash uses, in a temporary worktree outside the repo tree (mktemp -d, `git
# worktree add --detach`; removed by a trap and `git worktree prune`, also on error or
# interrupt). Before that run, dependencies are installed frozen for each lockfile dir
# whose node_modules exists in the task worktree (pnpm-lock.yaml: `pnpm install
# --frozen-lockfile --prefer-offline`; package-lock.json: `npm ci --prefer-offline`;
# yarn.lock: `yarn install --frozen-lockfile`, `--immutable` with a .yarnrc.yml; bun.lock
# or bun.lockb: `bun install --frozen-lockfile`; no lockfile: no install). A passing gate
# never triggers a base run; no failing gate means no worktree. Each result is labelled in
# checks.md and on stdout before the summary line:
#   base: gate <ws> failing on main (also fails on base <sha12>)
#   base: gate <ws> broken by the change (passes on base <sha12>)
# and cached in <task dir>/base.md by base sha + workspace + command, so later runs (fix
# attempts) reuse it with no worktree. A failing-on-main gate counts as a FAIL (in p/m,
# exit 1) until task.md's `## Gate` holds the line `accepted failing on main: <ws> @ <sha12>`
# for the current base; then, while it still fails, it is `skip: gate <ws> (failing on main,
# accepted at <sha12>)`, outside p/m; passing it counts as a pass. checks.md's header
# records `Base: <full sha>`. Known ceiling: gitignored files (.env) are not copied into
# the base worktree, so a gate that needs one can differ there.
#
# The repo gate row: a Check cell `repo gate` (the literal text, any label) stands for the
# whole gate of the repo. Every mode expands it, with one function (gate_virtual_rows), into
# one `gate <ws>: <cmd>` row per workspace, label `Gate <ws>`, from the `- <ws>: <cmd>` lines
# of task.md's `## Gate` section (written there at the intake from `gate-candidates.sh --gate`):
# the gate of a running task lives in its task.md, so a missing, emptied or hand-edited shared
# proposal file changes nothing. Other lines of the section (`source:`, `accepted failing on
# main:`) are ignored. A legacy task.md with no `## Gate` section is resolved once with
# `GATE_CLASSIFY_CMD=false GATE_KEEP_PROPOSAL=1 gate-candidates.sh --gate <repo>` (<repo> = task.md's
# Repo:, else the worktree; checks never call the model; when no gate is found, the repo's existing
# proposal file is kept as it is for the running task) and the section is written into task.md after the
# Done means table; later runs read it from there.
# Run mode: a workspace the diff does not touch gets no row in checks.md and no `skip:`
# line; --lint resolves the commands for R6 and fails a table with no
# `repo gate` row when the task has a gate (R7). A `repo gate` row whose gate has no
# `- <ws>: <cmd>` line fails (run: a failing row, lint: a fail line), never passes. An old
# explicit `gate <ws>: <cmd>` row still works as described above.
#
# --git-rows runs only the command rows whose command contains `git ` (the
# dedupe still applies); every other row keeps its Result and Exit from
# <task dir>/checks.md. Exit 2, nothing run, when checks.md is missing, its
# `@ diff <h>` is not the current hash, or a row differs: run the full checks.
# The line ends ` (git rows only)`; passes kept from the earlier run count.
#
# --rebased, for the lead's commit phase after `git rebase main`: the old base is the `Base:`
# line of <task dir>/checks.md. Exit 2, nothing run, when checks.md is missing, has no Base
# line, or its rows differ from the task's current rows (the --git-rows rule, the diff hash
# aside): run the full checks. Same base as the current merge-base: exactly --git-rows. New
# base: the changed paths are the diff paths (as the run mode computes them) plus
# `git diff --name-only <old base> <new base>`; a gate runs when its workspace holds one of them
# (a path outside every workspace runs all gates), every non-gate command row runs again
# (task-specific), a gate with no such path gets no row (reused: it keeps the result of
# the earlier run). A failing gate is classified against the new base. checks.md gets the
# new hash and Base. The line ends ` (after rebase: <k> gates reused)`, k = gates not
# re-run; `checks: <p>/<m> pass, <v> verifier @ diff <h>` stays its prefix.
#
# --lint prints `fail:` and `warn:` lines on stdout (all problems, not the first
# only) and runs nothing. Rules: R1 two rows with the same command (warn); R2 a
# command that rewrites the tree (--fix, --write, -w with a formatter, pnpm
# install without --frozen-lockfile); R3 prose mixed into a command (a stray
# backtick, or verifier: inside it); R4 an inline script (node -e, python -c,
# a heredoc ...); R5 an empty Done means or Check cell, or no readable table;
# R6 a gate row (or resolved repo gate row) segment `[cd <dir> &&] <npm|pnpm|yarn|bun> run <s>`, `make <t>`
# or `just <t>` with no such script or target in the manifest of that dir (the
# task's Worktree:, else Repo:) (fail); R7 no `repo gate` row while the repo has a
# gate (fail).
# Exit 0 clean or warnings only, 2 any fail or usage error.
#
# Shape: table_rows, parse_checks, lint_checks, kept_rows, summary_line, escape_cell (pure) -> diff_hash,
# load_kept, run_rows, write_checks (impure). Sourcing this file only defines the functions; main
# runs only when executed, so test-run-checks.sh can drive the pure parts.

set -u

BASE_SHA=""         # merge-base of HEAD and local main, set by main
BASE_NOTES=()       # the `base: gate ...` lines of this run
BASE_WT=""          # the temporary base worktree while it exists
BASE_REPO=""        # the repo the base worktree was added to

# ---- pure (stdin = task.md, or args) --------------------------------------------

# Read the `## Done means` table of task.md (stdin) and print one line per data
# row, `row<TAB>label<TAB>check`, or `err<TAB>message` for a table that cannot
# be read (no table, no Check column, no rows), then stop. The Check column and
# the `Done means` label column are found by header name (case-insensitive;
# label falls back to column 1). `\|` in a cell is a literal `|`; surrounding
# backticks of the Check cell are stripped. Cells are not validated here:
# parse_checks and lint_checks each decide what an empty cell means.
table_rows() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    function fail(msg) { print "err\t" msg; failed = 1; exit }
    # Split a table row into cell[1..n]; returns n. \| stays a literal |.
    function cells(line,   n, i, s) {
      s = trim(line)
      gsub(/\\[|]/, "\001", s)
      sub(/^\|/, "", s); sub(/\|$/, "", s)
      n = split(s, cell, "|")
      for (i = 1; i <= n; i++) {
        gsub("\001", "|", cell[i])
        gsub("\t", " ", cell[i])   # a tab would split the label<TAB>check output line
        cell[i] = trim(cell[i])
      }
      return n
    }
    /^## / { in_sec = ($0 ~ /^## Done means[ \t]*$/); next }
    !in_sec { next }
    !/^[ \t]*\|/ { if (header_seen) in_sec = 0; next }  # only the first table counts
    /^[ \t]*\|[-| :]*$/ { next }                    # |---|---| separator
    !header_seen {
      header_seen = 1
      n = cells($0); check_col = 0; label_col = 1
      for (i = 1; i <= n; i++) {
        h = tolower(cell[i])
        if (h == "check") check_col = i
        if (h == "done means") label_col = i
      }
      if (!check_col) fail("task.md: the Done means table has no Check column")
      next
    }
    {
      cells($0)
      label = cell[label_col]; check = cell[check_col]
      if (check ~ /^`.*`$/) check = substr(check, 2, length(check) - 2)
      check = trim(check)
      rows++
      print "row\t" label "\t" check
    }
    END {
      if (failed) exit
      if (!header_seen) fail("task.md: no table under ## Done means")
      if (!rows) fail("task.md: the Done means table has no rows")
    }'
}

# Print one `label<TAB>check` line per data row of the `## Done means` table
# (see table_rows).
# Exit 2 with a message on stderr when there is no table, no Check column, no
# rows, or an empty Check or Done means cell: a build task must have checks.
parse_checks() {
  table_rows | awk -F'\t' '
    function fail(msg) { print "run-checks: " msg > "/dev/stderr"; failed = 1; exit 2 }
    $1 == "err" { fail($2) }
    {
      label = $2; check = $3
      if (check == "") fail("task.md: empty Check cell in row \"" label "\"")
      # An empty label would let read (tab is IFS whitespace) shift the command
      # into the label field: reject it here.
      if (label == "") fail("task.md: empty Done means cell in a row with Check \"" check "\"")
      out[++rows] = label "\t" check
    }
    END {
      if (failed) exit 2
      for (i = 1; i <= rows; i++) print out[i]
    }'
}

# Lint the Check column of the `## Done means` table (stdin = task.md): print
# every problem, not the first only; rows are numbered 1.. in table order.
#   fail: row <n> "<label>": <what is wrong and how to fix>   (R2-R5)
#   warn: rows <a>, <b>: same command "<cmd>" (runs once)     (R1)
# A table that cannot be read is one `fail: <message>` line. A `verifier:` row
# is never run, so only its empty cells are checked. Exit 2 on any fail, else 0.
lint_checks() {
  table_rows | awk -F'\t' '
    function bad(msg) { printf "fail: row %d \"%s\": %s\n", n, label, msg; nfail++ }
    function mutating(why) {
      bad("tree-mutating command (" why "): it rewrites files while the checks run; use the read-only form, e.g. " hint)
    }
    $1 == "err" { printf "fail: %s\n", $2; nfail++; exit }
    {
      n++; label = $2; check = $3
      if (label == "") bad("empty Done means cell: name what the row proves")
      if (check == "") { bad("empty Check cell: write the command, or verifier: and what to observe"); next }
      if (check ~ /^verifier:/) next
      cmd[n] = check
      # R2 tree-mutating
      if (check ~ /(^|[^A-Za-z0-9_-])--fix([^A-Za-z0-9_-]|$)/) { hint = "eslint without --fix"; mutating("--fix") }
      if (check ~ /(^|[^A-Za-z0-9_-])--write([^A-Za-z0-9_-]|$)/) { hint = "prettier --check"; mutating("--write") }
      if (check ~ /(^|[ \t])-w([ \t]|$)/ && check ~ /(prettier|gofmt|goimports)/) { hint = "gofmt -l"; mutating("-w with a formatter") }
      if (check ~ /pnpm[ \t]+install/ && check !~ /--frozen-lockfile/)
        bad("tree-mutating command (pnpm install without --frozen-lockfile): it can rewrite pnpm-lock.yaml; add --frozen-lockfile")
      # R3 prose mixed into a command
      if (index(check, "`") || tolower(check) ~ /verifier:/)
        bad("prose mixed into a command: bash would run the prose; make the cell one command, or a verifier: row")
      # R4 inline script
      if (check ~ /(^|[^A-Za-z0-9_.-])(node[ \t]+(-e|--eval)|python3?[ \t]+-c|perl[ \t]+-e|ruby[ \t]+-e)([^A-Za-z0-9_-]|$)/ || index(check, "<<"))
        bad("inline script in the command: untested code inside markdown; move it into a script file, or make the row a verifier:")
    }
    END {
      # R1 duplicate commands: one warn per command, in first-seen order
      for (i = 1; i <= n; i++) {
        if (cmd[i] == "") continue
        if (!(cmd[i] in count)) order[++k] = cmd[i]
        count[cmd[i]]++
        rowlist[cmd[i]] = (cmd[i] in rowlist ? rowlist[cmd[i]] ", " : "") i
      }
      for (j = 1; j <= k; j++)
        if (count[order[j]] > 1) printf "warn: rows %s: same command \"%s\" (runs once)\n", rowlist[order[j]], order[j]
      exit (nfail ? 2 : 0)
    }'
}

# Read a checks.md (stdin) and print `hash<TAB><hash12>` (its header), then one
# `row<TAB>check<TAB>result<TAB>exit` line per row of its table, in order. `\|`
# in a cell is a literal `|`, backticks of the check are stripped.
kept_rows() {
  awk '
    function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
    /^# Checks/ && !hashed { if (match($0, /@ diff [0-9a-f]+/)) print "hash\t" substr($0, RSTART + 7, RLENGTH - 7); hashed = 1; next }
    done { next }
    /^\|[-| :]*$/ { in_table = 1; next }
    !in_table { next }
    !/^\|/ { done = 1; next }
    {
      s = $0; gsub(/\\[|]/, "\001", s); sub(/^\|/, "", s); sub(/\|$/, "", s)
      n = split(s, c, "|")
      for (i = 1; i <= n; i++) { gsub("\001", "|", c[i]); c[i] = trim(c[i]) }
      if (c[2] ~ /^`.*`$/) c[2] = substr(c[2], 2, length(c[2]) - 2)
      print "row\t" c[2] "\t" c[3] "\t" c[4]
    }'
}

# Print the one-line result.
# Args: <passed> <command rows> <verifier rows> <hash12> [yes = changed during checks] [yes = git rows only] [gates reused after a rebase]
summary_line() {
  local passed="$1" total="$2" verifiers="$3" hash="$4" changed="${5:-}" gitonly="${6:-}" reused="${7:-}"
  local line="checks: $passed/$total pass, $verifiers verifier @ diff $hash"
  [ "$changed" = yes ] && line="$line (changed during checks)"
  [ "$gitonly" = yes ] && line="$line (git rows only)"
  [ -z "$reused" ] || line="$line (after rebase: $reused gates reused)"
  printf '%s\n' "$line"
}

# Split a gate row's Check cell `gate <workspace>: <command>`: sets G_WS (no
# leading ./ or trailing /, empty means `.`) and G_CMD; returns 1 for any other
# cell.
# Args: <check>
gate_split() {
  [[ "$1" =~ ^gate[[:space:]]+([^:[:space:]]+):[[:space:]]*(.+)$ ]] || return 1
  G_WS="${BASH_REMATCH[1]}"; G_CMD="${BASH_REMATCH[2]}"
  G_WS="${G_WS#./}"; G_WS="${G_WS%/}"; [ -n "$G_WS" ] || G_WS=.
}

REPO_GATE="repo gate"   # the Check cell that stands for the whole gate of the repo

# Print the lines of task.md's `## Gate` section (stdin = task.md). Returns 1
# when there is no `## Gate` heading (a legacy task.md).
gate_section() {
  awk '/^## / { sec = ($0 ~ /^## Gate[ \t]*$/); if (sec) found = 1; next } sec { print } END { exit !found }'
}

# Write a `## Gate` section holding <text> into task.md, right after the
# `## Done means` table (before the next `## ` heading, else at the end).
# Args: <task.md> <text: the `source:` line and the `- <ws>: <cmd>` lines>
write_gate_section() {
  local task_md="$1" tmp
  tmp="$(mktemp "$task_md.XXXXXX")" || return 1
  GATE_BLOCK="$2" awk '
    /^## / { if (in_dm && !done) { print "## Gate"; print ENVIRON["GATE_BLOCK"]; print ""; done = 1 } in_dm = ($0 ~ /^## Done means[ \t]*$/) }
    { print }
    END { if (in_dm && !done) { print ""; print "## Gate"; print ENVIRON["GATE_BLOCK"] } }' "$task_md" > "$tmp" \
    && mv "$tmp" "$task_md" || { rm -f "$tmp"; return 1; }
}

# The one expansion of the repo gate row: print one `label<TAB>check` line per
# workspace of the repo's gate, `Gate <ws>` and `gate <ws>: <command>` (the
# cell an explicit gate row has). The gate is read from task.md's `## Gate`
# section only (`- <ws>: <command>` lines; every other line, the `source:` and
# `accepted failing on main:` lines included, is ignored), never from the
# shared proposal file. A task.md with no `## Gate` section is legacy: the gate
# is resolved once from `gate-candidates.sh --gate <repo>` (GATE_CLASSIFY_CMD=false:
# the lookup never calls the model) and written into task.md as that section
# (not with nowrite=yes). Returns 1, message on stderr, when there is no gate
# line.
# Args: <task.md> <repo dir> [nowrite=yes]
gate_virtual_rows() {
  local task_md="$1" repo="$2" nowrite="${3:-}" lines line n=0
  if lines="$(gate_section < "$task_md")"; then
    :
  else
    local errs; errs="$(mktemp)"
    lines="$(GATE_KEEP_PROPOSAL=1 GATE_CLASSIFY_CMD=false bash "$(dirname "${BASH_SOURCE[0]}")/gate-candidates.sh" --gate "$repo" 2>"$errs")" \
      || { echo "no gate for $repo: $(cat "$errs")" >&2; rm -f "$errs"; return 1; }
    rm -f "$errs"
    [ -n "$nowrite" ] || write_gate_section "$task_md" "$lines" || { echo "run-checks: cannot write ## Gate into $task_md" >&2; return 1; }
  fi
  while IFS= read -r line; do
    [[ "$line" =~ ^-[[:space:]]+([^:[:space:]]+):[[:space:]]*(.+)$ ]] || continue
    printf 'Gate %s\tgate %s: %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    n=$((n + 1))
  done <<< "$lines"
  [ "$n" -gt 0 ] || { echo "no gate for $repo: task.md ## Gate has no '- <ws>: <command>' line: $lines" >&2; return 1; }
}

# Decide which gate workspaces run. Prints one line per distinct workspace, in
# file order: `run<TAB><ws>` or `skip<TAB><ws><TAB><reason>`.
# Args: <file: one workspace per line> <file: one changed path per line>
gate_plan() {
  awk -F'\t' '
    NR == FNR { if (!seen[$0]++) order[++n] = $0; next }
    {
      best = ""
      for (i = 1; i <= n; i++) {
        w = order[i]
        if (w == ".") continue
        if (($0 == w || index($0, w "/") == 1) && length(w) > length(best)) best = w
      }
      if (best == "") all = 1; else mapped[best] = 1
    }
    END {
      for (i = 1; i <= n; i++) {
        w = order[i]
        if (all || (w != "." && (w in mapped))) print "run\t" w
        else if (w == ".") print "skip\t" w "\tno changed file outside the workspaces"
        else print "skip\t" w "\tno changed file under " w
      }
    }' "$1" "$2"
}

# Print a value made safe for a markdown table cell (| escaped).
# Args: <text>
escape_cell() {
  printf '%s\n' "$1" | sed 's/|/\\|/g'
}

# ---- impure ----------------------------------------------------------------------

# Print the 12-char hash of the worktree's change against its merge-base with
# local main: the base commit id (a rebase onto a newer main changes the hash),
# `git diff --binary <base>` (tracked changes, committed or not), and path and
# content hash of each untracked, non-ignored file. Committing a change keeps
# the hash: the base does not move. Exit 2 when there is no merge-base.
# Args: <worktree>
diff_hash() {
  local wt="$1" base f sum hash
  base="$(git -C "$wt" merge-base HEAD refs/heads/main 2>/dev/null)" \
    || { echo "run-checks: no merge-base of HEAD and local main (refs/heads/main) in $wt" >&2; return 2; }
  hash="$( set -o pipefail
    { printf 'base %s\n' "$base" &&
      git -C "$wt" diff --binary --no-ext-diff --no-textconv --no-color "$base" &&
      git -C "$wt" ls-files --others --exclude-standard -z | LC_ALL=C sort -z |
        while IFS= read -r -d '' f; do
          # A dir (nested repo) or an unreadable file must fail, not hash as empty.
          [ -f "$wt/$f" ] && [ -r "$wt/$f" ] && sum="$(shasum < "$wt/$f")" && [ -n "$sum" ] \
            || { echo "run-checks: cannot hash untracked $f in $wt (unreadable, or a nested repo)" >&2; exit 1; }
          printf 'untracked %s %s\n' "$f" "${sum%% *}"
        done
    } | shasum | cut -c1-12
  )" || { echo "run-checks: cannot hash the diff in $wt" >&2; return 2; }
  printf '%s\n' "$hash"
}

# Print the paths changed in the worktree, one per line: the diff against the
# merge-base with local main (renames as delete plus add) and untracked,
# non-ignored files. Exit 2 when there is no merge-base.
# Args: <worktree>
changed_paths() {
  local wt="$1" base
  base="$(git -C "$wt" merge-base HEAD refs/heads/main 2>/dev/null)" \
    || { echo "run-checks: no merge-base of HEAD and local main (refs/heads/main) in $wt" >&2; return 2; }
  git -C "$wt" -c core.quotepath=off diff --name-only --no-renames --no-ext-diff "$base" &&
    git -C "$wt" -c core.quotepath=off ls-files --others --exclude-standard
}

# Succeed when <script or target> exists in the manifest of <dir>.
# Args: <dir> <runner: npm pnpm yarn bun make just> <name>
manifest_has() {
  local dir="$1" runner="$2" name="$3"
  case "$runner" in
    make) [ -f "$dir/Makefile" ] && grep -Eq "^${name}[[:space:]]*:" "$dir/Makefile" ;;
    just) [ -f "$dir/justfile" ] && grep -Eq "^${name}([[:space:]].*)?:" "$dir/justfile" ;;
    *) [ -f "$dir/package.json" ] && jq -e --arg s "$name" '(.scripts // {}) | has($s)' "$dir/package.json" >/dev/null 2>&1 ;;
  esac
}

# Fail (return 2) for each `&&` segment of a gate command that names a script
# or target missing from the manifest of its dir.
# Args: <root dir the commands run in> <row number> <label> <command>
lint_gate_command() {
  local root="$1" n="$2" label="$3" rest="$4" seg dir=. bad=0
  while [ -n "$rest" ]; do
    seg="${rest%%&&*}"
    if [ "$seg" = "$rest" ]; then rest=""; else rest="${rest#*&&}"; fi
    seg="${seg#"${seg%%[![:space:]]*}"}"; seg="${seg%"${seg##*[![:space:]]}"}"
    if [[ "$seg" =~ ^cd[[:space:]]+([^[:space:]]+)$ ]]; then dir="${BASH_REMATCH[1]}"; continue; fi
    if [[ "$seg" =~ ^(npm|pnpm|yarn|bun)[[:space:]]+run[[:space:]]+([^[:space:]]+) ]] \
      || [[ "$seg" =~ ^(make|just)[[:space:]]+([^[:space:]-][^[:space:]]*) ]]; then
      manifest_has "$root/$dir" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" || {
        printf 'fail: row %d "%s": gate command not found in a manifest: %s (in %s)\n' "$n" "$label" "$seg" "$dir"
        bad=1
      }
    fi
  done
  [ "$bad" -eq 0 ] || return 2
}

# Lint the gate rows of the `## Done means` table (stdin = task.md): print a
# `fail:` line per `&&` segment that names a script or target missing from the
# manifest of its dir (R6; a `repo gate` row is checked through its resolved
# rows), a `repo gate` row that resolves to no gate, and a table with no
# `repo gate` row while the repo has a gate (R7). Rows are numbered as in
# lint_checks. Exit 2 on any fail.
# Args: <root dir the commands run in> <repo dir the gate resolves in> <task.md>
lint_gates() {
  local root="$1" repo="$2" task_md="$3" kind label check n=0 bad=0 has_repo_gate="" vlabel vcheck vrows
  while IFS="$(printf '\t')" read -r kind label check; do
    [ "$kind" = row ] || continue
    n=$((n + 1))
    if [ "$check" = "$REPO_GATE" ]; then
      has_repo_gate=yes
      if vrows="$(gate_virtual_rows "$task_md" "$repo" 2>&1)"; then
        while IFS="$(printf '\t')" read -r vlabel vcheck; do
          gate_split "$vcheck" && { lint_gate_command "$root" "$n" "$vlabel" "$G_CMD" || bad=1; }
        done <<< "$vrows"
      else
        printf 'fail: row %d "%s": repo gate resolves to no gate: %s\n' "$n" "$label" "$vrows"; bad=1
      fi
      continue
    fi
    gate_split "$check" || continue
    lint_gate_command "$root" "$n" "$label" "$G_CMD" || bad=1
  done < <(table_rows)
  if [ -z "$has_repo_gate" ] && vrows="$(gate_virtual_rows "$task_md" "$repo" nowrite 2>/dev/null)"; then
    printf 'fail: no `%s` row: the repo has a gate, so the table needs one row with the Check cell `%s`\n' "$REPO_GATE" "$REPO_GATE"
    bad=1
  fi
  [ "$bad" -eq 0 ] || return 2
}

# Load <task dir>/checks.md for --git-rows: K_HASH (its header hash) and
# K_CHECK/K_RESULT/K_EXIT, one entry per table row, K_N rows. Returns 2 with a
# message when checks.md is missing or unreadable as a table.
# Args: <checks.md path>
load_kept() {
  local file="$1" kind check result code
  K_HASH=""; K_N=0; K_CHECK=(); K_RESULT=(); K_EXIT=()
  [ -f "$file" ] || { echo "run-checks: no checks.md in $(dirname "$file"): run the full checks" >&2; return 2; }
  while IFS="$(printf '\t')" read -r kind check result code; do
    if [ "$kind" = hash ]; then K_HASH="$check"; continue; fi
    K_N=$((K_N + 1)); K_CHECK[K_N]="$check"; K_RESULT[K_N]="$result"; K_EXIT[K_N]="$code"
  done < <(kept_rows < "$file")
  grep -q '^# Checks.*changed during checks' "$file" && { echo "run-checks: $file is from a run that changed during checks: run the full checks" >&2; return 2; }
  [ -n "$K_HASH" ] || { echo "run-checks: no diff hash in $file: run the full checks" >&2; return 2; }
}

# Run each parsed row; fills R_RESULT/R_EXIT (one entry per row) and counts.
# Output of row i goes to $RUN_TMP/out.<i>. A row whose command equals an
# earlier row's reuses that row's result and output instead of running again
# (counted and listed like any row). Returns 2 on a row without a
# command: `bash -c ""` exits 0, so it must never be run as a pass.
# With GIT_ONLY=yes (load_kept done, rows matched) a command row that does not
# read git keeps K_RESULT/K_EXIT of its row instead of running.
# A `gate <ws>:` row runs its command; when $RUN_TMP/skips (`ws<TAB>reason`)
# names its workspace the row is `skip`, not counted, and R_WHY holds the line.
# Args: <worktree> <parsed rows file>
run_rows() {
  local wt="$1" rows="$2" label check rc i=0 j first cmd why
  N_PASS=0; N_CMD=0; N_VERIFIER=0; R_RESULT=(); R_EXIT=(); R_LABEL=(); R_CHECK=(); R_CMD=(); R_WHY=()
  while IFS="$(printf '\t')" read -r label check; do
    i=$((i + 1))
    R_LABEL[i]="$label"; R_CHECK[i]="$check"
    [ -n "$check" ] || { echo "run-checks: row $i (\"$label\") has no command" >&2; return 2; }
    case "$check" in
      verifier:*) R_RESULT[i]=verifier; R_EXIT[i]=""; N_VERIFIER=$((N_VERIFIER + 1)); continue ;;
    esac
    if [ "$check" = "$REPO_GATE" ]; then   # not expanded: the repo has no gate. Fail, never pass.
      R_CMD[i]="$check"; R_RESULT[i]=fail; R_EXIT[i]=1; N_CMD=$((N_CMD + 1))
      cat "$RUN_TMP/gate_err" > "$RUN_TMP/out.$i" 2>/dev/null || echo "repo gate resolves to no gate" > "$RUN_TMP/out.$i"
      continue
    fi
    cmd="$check"
    if gate_split "$check"; then
      cmd="$G_CMD"; R_CMD[i]="$cmd"
      why=""
      [ -f "$RUN_TMP/skips" ] && why="$(awk -F'\t' -v w="$G_WS" '$1 == w { print $2; exit }' "$RUN_TMP/skips")"
      if [ -n "$why" ]; then R_RESULT[i]=skip; R_EXIT[i]=""; R_WHY[i]="gate $G_WS ($why)"; continue; fi
    fi
    R_CMD[i]="$cmd"
    N_CMD=$((N_CMD + 1))
    # ponytail: the substring `git ` marks a row that reads git history. Ceiling: a
    # command that reads git history inside a script (bash run-tests.sh) keeps its
    # old result. Upgrade path: an explicit per-row marker.
    if [ "${GIT_ONLY:-}" = yes ]; then
      case "$cmd" in *"git "*) ;; *)
        R_RESULT[i]="${K_RESULT[i]}"; R_EXIT[i]="${K_EXIT[i]}"
        if [ "${R_RESULT[i]}" = skip ]; then   # an accepted failing-on-main skip of the earlier run stays a skip
          N_CMD=$((N_CMD - 1)); R_WHY[i]="gate $G_WS (failing on main, accepted at ${BASE_SHA:0:12})"; continue
        fi
        printf 'kept from diff %s, output not kept\n' "$K_HASH" > "$RUN_TMP/out.$i"
        [ "${R_RESULT[i]}" = pass ] && N_PASS=$((N_PASS + 1))
        continue ;;
      esac
    fi
    # Dedupe: the first row with this command ran it; reuse its result.
    first=""
    for ((j = 1; j < i; j++)); do
      [ "${R_CMD[j]:-}" = "$cmd" ] && [ -n "${R_EXIT[j]:-}" ] && { first=$j; break; }
    done
    if [ -n "$first" ]; then
      R_EXIT[i]="${R_EXIT[first]}"; R_RESULT[i]="${R_RESULT[first]}"
      cp "$RUN_TMP/out.$first" "$RUN_TMP/out.$i"
      [ "${R_RESULT[i]}" = pass ] && N_PASS=$((N_PASS + 1))
      if [ "${R_RESULT[i]}" = skip ]; then N_CMD=$((N_CMD - 1)); R_WHY[i]="${R_WHY[first]}"; fi
      continue
    fi
    (cd "$wt" && bash -c "$cmd") < /dev/null > "$RUN_TMP/out.$i" 2>&1
    rc=$?
    R_EXIT[i]="$rc"
    if [ "$rc" -eq 0 ]; then R_RESULT[i]=pass; N_PASS=$((N_PASS + 1)); else R_RESULT[i]=fail; fi
  done < "$rows"
  N_ROWS=$i
}

# Fail (2, message on stderr) unless the loaded checks.md (load_kept) is the
# earlier run of this very table on the current tree: hash, row count, and the
# Check cell of each row, by row number.
# Args: <current hash12> <parsed rows file>
verify_kept() {
  local hash="$1" rows="$2" label check i=0
  [ "$K_HASH" = "$hash" ] || [ "${REBASED_NEW:-}" = yes ] || { echo "run-checks: checks.md is @ diff $K_HASH, the tree is diff $hash: run the full checks" >&2; return 2; }
  while IFS="$(printf '\t')" read -r label check; do
    i=$((i + 1))
    [ "${K_CHECK[i]-}" = "$check" ] || { echo "run-checks: row $i (\"$label\") differs from checks.md: run the full checks" >&2; return 2; }
  done < "$rows"
  [ "$i" -eq "$K_N" ] || { echo "run-checks: checks.md has $K_N rows, task.md has $i: run the full checks" >&2; return 2; }
}

# Print the results table and the failed rows' output from the run_rows results.
write_table() {
  local i
  # shellcheck disable=SC2016  # backticks are markdown, not command substitution
  {
    printf '| Done means | Check | Result | Exit |\n|---|---|---|---|\n'
    for ((i = 1; i <= N_ROWS; i++)); do
      printf '| %s | `%s` | %s | %s |\n' "$(escape_cell "${R_LABEL[$i]}")" \
        "$(escape_cell "${R_CHECK[$i]}")" "${R_RESULT[$i]}" "${R_EXIT[$i]}"
    done
    for ((i = 1; i <= N_ROWS; i++)); do
      [ "${R_RESULT[$i]}" = fail ] || continue
      printf '\n## Failed: %s\n\n`%s` exit %s, last 20 lines:\n\n```text\n' \
        "${R_LABEL[$i]}" "${R_CHECK[$i]}" "${R_EXIT[$i]}"
      tail -n 20 "$RUN_TMP/out.$i" | awk 1   # awk 1: last line always ends in a newline
      printf '```\n'
    done
  }
}

# Write checks.md from the run_rows results.
# Args: <checks.md path> <hash12 after> <hash12 before>
write_checks() {
  local file="$1" after="$2" before="$3" note=""
  [ "$after" = "$before" ] || note=" (changed during checks, was diff $before)"
  [ "${GIT_ONLY:-}" = yes ] && note="$note (git rows only, other rows kept from diff $K_HASH)"
  {
    printf '# Checks %s @ diff %s%s\n' "$(date '+%Y-%m-%d %H:%M')" "$after" "$note"
    [ -z "$BASE_SHA" ] || printf 'Base: %s\n' "$BASE_SHA"
    [ ${#BASE_NOTES[@]} -eq 0 ] || printf '%s\n' "${BASE_NOTES[@]}"
    printf '\n'
    write_table
  } > "$file"
}

# Expand the `repo gate` rows of a parsed rows file into one `gate <ws>: <cmd>`
# row each (gate_virtual_rows, from task.md's ## Gate), the repo being task.md's
# Repo:, else the worktree. Writes the expanded rows' Check cells to $RUN_TMP/expanded, and the
# message to $RUN_TMP/gate_err when the repo has no gate (the row then stays and
# run_rows fails it).
# Args: <task.md> <worktree> <parsed rows file> <out file>
expand_repo_gate() {
  local task_md="$1" wt="$2" label check repo vrows
  # shellcheck source=/dev/null
  . "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh"
  repo="$(task_field "$task_md" Repo)"; [ -d "$repo" ] || repo="$wt"
  : > "$RUN_TMP/expanded"; : > "$RUN_TMP/gate_err"; : > "$4"
  while IFS="$(printf '\t')" read -r label check; do
    if [ "$check" = "$REPO_GATE" ] && vrows="$(gate_virtual_rows "$task_md" "$repo" 2>"$RUN_TMP/gate_err")"; then
      printf '%s\n' "$vrows" >> "$4"
      printf '%s\n' "$vrows" | cut -f2 >> "$RUN_TMP/expanded"
    else
      printf '%s\t%s\n' "$label" "$check" >> "$4"
    fi
  done < "$3"
}

# Drop from a parsed rows file the expanded repo gate rows whose workspace the
# diff does not touch ($RUN_TMP/skips, after plan_gates): they get no row.
# Args: <parsed rows file>
drop_untouched_expanded() {
  local label check tmp="$RUN_TMP/kept-rows"
  [ -s "$RUN_TMP/skips" ] && [ -s "$RUN_TMP/expanded" ] || return 0
  while IFS="$(printf '\t')" read -r label check; do
    if grep -Fxq -- "$check" "$RUN_TMP/expanded" && gate_split "$check" \
      && awk -F'\t' -v w="$G_WS" '$1 == w { found = 1 } END { exit !found }' "$RUN_TMP/skips"; then continue; fi
    printf '%s\t%s\n' "$label" "$check"
  done < "$1" > "$tmp"
  cp "$tmp" "$1"
}

# Write $RUN_TMP/skips for the parsed rows: `ws<TAB>reason` per gate workspace
# no changed path maps to. Writes nothing when there is no gate row.
# Args: <worktree> <parsed rows file>
plan_gates() {
  local wt="$1" rows="$2" label check
  : > "$RUN_TMP/ws"
  while IFS="$(printf '\t')" read -r label check; do
    gate_split "$check" && printf '%s\n' "$G_WS" >> "$RUN_TMP/ws"
  done < "$rows"
  [ -s "$RUN_TMP/ws" ] || return 0
  changed_paths "$wt" > "$RUN_TMP/changed" || return 2
  [ ! -f "$RUN_TMP/main_paths" ] || cat "$RUN_TMP/main_paths" >> "$RUN_TMP/changed"
  gate_plan "$RUN_TMP/ws" "$RUN_TMP/changed" | awk -F'\t' '$1 == "skip" { print $2 "\t" $3 }' > "$RUN_TMP/skips"
}

# Print the cached result (pass or fail) of <command> in workspace <ws> on <base sha>
# from base.md, nothing when there is none. base.md lines: sha, ws, command, result,
# tab separated.
# Args: <base.md> <base sha> <ws> <command>
base_cached() {
  [ -f "$1" ] || return 0
  B_SHA="$2" B_WS="$3" B_CMD="$4" awk -F'\t' '
    $1 == ENVIRON["B_SHA"] && $2 == ENVIRON["B_WS"] && $3 == ENVIRON["B_CMD"] { r = $4 }
    END { if (r != "") print r }' "$1"
}

# Install dependencies frozen in the base worktree, for each lockfile dir whose
# node_modules exists in the task worktree. A failed install warns on stderr: the
# base result may then be wrong, which only keeps a gate counted as a fail.
# Args: <task worktree> <base worktree>
install_frozen() {
  local wt="$1" base="$2" dir
  while IFS= read -r dir; do
    [ -n "$dir" ] || dir=.
    [ -d "$wt/$dir/node_modules" ] || continue
    (
      cd "$base/$dir" || exit 1
      if [ -f pnpm-lock.yaml ]; then pnpm install --frozen-lockfile --prefer-offline
      elif [ -f package-lock.json ]; then npm ci --prefer-offline
      elif [ -f yarn.lock ]; then
        if [ -f .yarnrc.yml ] || [ -f "$base/.yarnrc.yml" ]; then yarn install --immutable; else yarn install --frozen-lockfile; fi
      else bun install --frozen-lockfile
      fi
    ) < /dev/null > "$RUN_TMP/install.log" 2>&1 \
      || echo "run-checks: frozen install failed in $dir on the base worktree (base result may be unreliable): $(tail -n 3 "$RUN_TMP/install.log" | tr '\n' ' ')" >&2
  done < <(git -C "$base" ls-files | grep -E '(^|/)(pnpm-lock\.yaml|package-lock\.json|yarn\.lock|bun\.lockb?)$' | sed 's|[^/]*$||; s|/$||' | sort -u)
}

# Remove the temporary base worktree, if there is one.
drop_base_worktree() {
  [ -n "$BASE_WT" ] || return 0
  git -C "$BASE_REPO" worktree remove --force "$BASE_WT" >/dev/null 2>&1
  rm -rf "$BASE_WT"
  git -C "$BASE_REPO" worktree prune >/dev/null 2>&1
  BASE_WT=""
}

# Run the `ws<TAB>command` lines of a file on the base commit in a temporary
# worktree and append each result to base.md. Returns 1, message on stderr, when
# the worktree cannot be made (nothing is cached then).
# Args: <task dir> <task worktree> <file>
run_on_base() {
  local cache="$1/base.md" wt="$2" ws cmd rc result
  BASE_REPO="$wt"
  BASE_WT="$(mktemp -d)" || return 1
  git -C "$wt" worktree add -q --detach "$BASE_WT" "$BASE_SHA" > "$RUN_TMP/wt.log" 2>&1 \
    || { echo "run-checks: cannot make the base worktree: $(cat "$RUN_TMP/wt.log")" >&2; drop_base_worktree; return 1; }
  install_frozen "$wt" "$BASE_WT"
  [ -f "$cache" ] || printf '# Base results: base sha, workspace, command, result (tab separated)\n' > "$cache"
  while IFS="$(printf '\t')" read -r ws cmd; do
    (cd "$BASE_WT" && bash -c "$cmd") < /dev/null > /dev/null 2>&1
    rc=$?
    result=fail; [ "$rc" -ne 0 ] || result=pass
    printf '%s\t%s\t%s\t%s\n' "$BASE_SHA" "$ws" "$cmd" "$result" >> "$cache"
  done < "$3"
  drop_base_worktree
}

# After run_rows: tell each failing gate row "failing on main" from "broken by the
# change" by its result on the base commit (cached in <task dir>/base.md, else one
# temporary worktree for all uncached ones). Fills BASE_NOTES. A failing-on-main gate
# stays a fail unless task.md's `## Gate` has `accepted failing on main: <ws> @ <sha12>`
# for this base: then it is a skip, outside p/m.
# Args: <task dir> <worktree>
classify_failing_gates() {
  local task_dir="$1" wt="$2" cache="$1/base.md" b12="${BASE_SHA:0:12}" need="$RUN_TMP/need" i res
  BASE_NOTES=()
  : > "$need"
  for ((i = 1; i <= N_ROWS; i++)); do
    [ "${R_RESULT[i]}" = fail ] && gate_split "${R_CHECK[i]}" || continue
    [ -n "$(base_cached "$cache" "$BASE_SHA" "$G_WS" "$G_CMD")" ] || printf '%s\t%s\n' "$G_WS" "$G_CMD" >> "$need"
  done
  if [ -s "$need" ]; then
    awk '!seen[$0]++' "$need" > "$need.u"
    run_on_base "$task_dir" "$wt" "$need.u"
  fi
  for ((i = 1; i <= N_ROWS; i++)); do
    [ "${R_RESULT[i]}" = fail ] && gate_split "${R_CHECK[i]}" || continue
    res="$(base_cached "$cache" "$BASE_SHA" "$G_WS" "$G_CMD")"
    case "$res" in
      pass) BASE_NOTES+=("base: gate $G_WS broken by the change (passes on base $b12)") ;;
      fail)
        BASE_NOTES+=("base: gate $G_WS failing on main (also fails on base $b12)")
        if gate_section < "$task_dir/task.md" | grep -Fxq -- "accepted failing on main: $G_WS @ $b12"; then
          R_RESULT[i]=skip; R_EXIT[i]=""; R_WHY[i]="gate $G_WS (failing on main, accepted at $b12)"; N_CMD=$((N_CMD - 1))
        fi ;;
    esac
  done
}

usage() {
  echo "usage: run-checks.sh <task dir> <worktree> | run-checks.sh --git-rows <task dir> <worktree> | run-checks.sh --rebased <task dir> <worktree> | run-checks.sh --hash <worktree> | run-checks.sh --lint <task dir>" >&2
  exit 2
}

main() {
  local task_dir wt before after changed="" gitonly="" i rebased="" reused="" old_base cur_base
  if [ "${1:-}" = --hash ]; then
    [ $# -eq 2 ] || usage
    after="$(diff_hash "$2")" || exit 2
    echo "diff $after"
    exit 0
  fi
  if [ "${1:-}" = --lint ]; then
    [ $# -eq 2 ] || usage
    [ -f "$2/task.md" ] || { echo "run-checks: no task.md in $2" >&2; exit 2; }
    local root repo rc=0
    lint_checks < "$2/task.md" || rc=2
    # shellcheck source=/dev/null
    . "$(dirname "${BASH_SOURCE[0]}")/hc-session.sh"
    root="$(task_field "$2/task.md" Worktree)"
    repo="$(task_field "$2/task.md" Repo)"
    [ -d "$root" ] || root="$repo"
    [ -d "$repo" ] || repo="$root"
    lint_gates "$root" "$repo" "$2/task.md" < "$2/task.md" || rc=2
    exit $rc
  fi
  if [ "${1:-}" = --git-rows ]; then
    [ $# -eq 3 ] || usage
    GIT_ONLY=yes; gitonly=yes; shift
  fi
  if [ "${1:-}" = --rebased ]; then
    [ $# -eq 3 ] || usage
    rebased=yes; shift
  fi
  [ $# -eq 2 ] || usage
  task_dir="$1"; wt="$2"
  [ -f "$task_dir/task.md" ] || { echo "run-checks: no task.md in $task_dir" >&2; exit 2; }
  [ -d "$wt" ] || { echo "run-checks: no worktree at $wt" >&2; exit 2; }

  RUN_TMP="$(mktemp -d)" || exit 2   # global: the EXIT trap runs after locals are gone
  trap 'drop_base_worktree; rm -rf "$RUN_TMP"' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM HUP
  parse_checks < "$task_dir/task.md" > "$RUN_TMP/parsed" || exit 2
  expand_repo_gate "$task_dir/task.md" "$wt" "$RUN_TMP/parsed" "$RUN_TMP/rows"

  if [ -n "$rebased" ]; then
    load_kept "$task_dir/checks.md" || exit 2
    old_base="$(sed -n 's/^Base: //p' "$task_dir/checks.md" | head -n 1)"
    [ -n "$old_base" ] || { echo "run-checks: no Base line in $task_dir/checks.md: run the full checks" >&2; exit 2; }
    cur_base="$(git -C "$wt" merge-base HEAD refs/heads/main)" || exit 2
    if [ "$old_base" = "$cur_base" ]; then GIT_ONLY=yes; gitonly=yes; else REBASED_NEW=yes; fi
  fi
  cp "$RUN_TMP/rows" "$RUN_TMP/rows.full"

  # Hash before and after: a check may edit files, and a pass belongs to one
  # tree only. The line carries the after hash; a difference fails the run.
  before="$(diff_hash "$wt")" || exit 2
  plan_gates "$wt" "$RUN_TMP/rows" || exit 2
  drop_untouched_expanded "$RUN_TMP/rows"
  if [ -n "$gitonly" ] && [ -z "$rebased" ]; then
    load_kept "$task_dir/checks.md" || exit 2
  fi
  if [ -n "$gitonly" ] || [ -n "${REBASED_NEW:-}" ]; then
    verify_kept "$before" "$RUN_TMP/rows" || exit 2
  fi
  if [ -n "${REBASED_NEW:-}" ]; then   # the gates the rebased-in main commits touch join the diff's
    git -C "$wt" -c core.quotepath=off diff --name-only --no-renames "$old_base" "$cur_base" > "$RUN_TMP/main_paths" \
      || { echo "run-checks: cannot diff the old base $old_base against $cur_base: run the full checks" >&2; exit 2; }
    cp "$RUN_TMP/rows.full" "$RUN_TMP/rows"
    plan_gates "$wt" "$RUN_TMP/rows" || exit 2
    drop_untouched_expanded "$RUN_TMP/rows"
    reused="$(wc -l < "$RUN_TMP/skips" | tr -d ' ')"
  fi
  BASE_SHA="$(git -C "$wt" merge-base HEAD refs/heads/main)" || exit 2
  run_rows "$wt" "$RUN_TMP/rows" || exit 2
  after="$(diff_hash "$wt")" || exit 2
  [ "$after" = "$before" ] || changed=yes
  classify_failing_gates "$task_dir" "$wt"

  write_checks "$task_dir/checks.md" "$after" "$before" || exit 2
  for ((i = 1; i <= N_ROWS; i++)); do
    [ "${R_RESULT[$i]}" = skip ] && echo "skip: ${R_WHY[$i]}"
  done
  [ ${#BASE_NOTES[@]} -eq 0 ] || printf '%s\n' "${BASE_NOTES[@]}"
  summary_line "$N_PASS" "$N_CMD" "$N_VERIFIER" "$after" "$changed" "$gitonly" "$reused"
  [ "$N_PASS" -eq "$N_CMD" ] && [ -z "$changed" ] || exit 1
  exit 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
