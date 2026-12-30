#!/bin/bash
#
# Run the delegation test suites: skills/delegate/ and skills/ticket/ test-*.sh, hooks/, .githooks/, quality/
# and the repo root's test-*.sh, the Go suite of cli/, and `shellcheck -S error` over the tracked shell
# scripts (errors only, no warnings).
#
#   run-tests.sh                              everything (the git hooks call this)
#   run-tests.sh <name>...                    only these: a suite (`test-pr.sh` or `pr`), a part of one
#                                             (`test-pr.sh:poll`, the suite gets `poll`; only test-pr.sh
#                                             has parts), `go`, `go:<regex>` (go test -run), `shellcheck`
#   run-tests.sh --changed [<base>] [--list]  the tests of what changed since the merge-base with <base>
#                                             (default main): commits, staged, unstaged, untracked. It
#                                             prints `<file> -> <tests> (<why>)` per changed file and runs
#                                             them; --list only prints.
# Exit: 0 passed, 1 a suite failed, 2 unknown name or base, 3 `whole suite needed` (nothing ran).
#
# What --changed chooses is read from the code, see the awk program in choose(); no map is kept. Chosen Go
# tests can miss the tests that cover a change, so after them unrun_line() looks for a changed line of cli/*.go
# they did not run, and then all Go tests run. Focused Go tests can still miss a failure (coverage shows that a
# line ran, not that a test checks it); a run that stays focused prints that.
#
# The suites run in parallel, 4 at a time, through the built-in `xargs -P 4` (no other dependency; bash 3.2
# safe). Each suite is one job and writes its output to its own log in a mktemp dir (removed on exit); when all
# jobs have finished, one PASS/FAIL line per suite is printed with its seconds, sorted by name, then the
# slowest suites, a WARN line per suite over its budget in test-budgets.txt (never a failure), and the log
# of every FAILED suite. A suite is skipped, visibly, where its tool (go, shellcheck) is not installed.
#
# Each suite sources the real script it tests, so no install step is needed.
# Each test-*.sh ends with `[ "$FAIL" -eq 0 ]`, so its exit code is meaningful;
# this script exits non-zero if any suite fails.
#
# Internal: `run-tests.sh --job <id>` is the worker xargs starts; it reads the job's files in $RUN_TESTS_TMP.

# Worker: run job <id> (files <id>.kind, <id>.arg, <id>.part in $RUN_TESTS_TMP), write <id>.log, <id>.rc
# and <id>.secs. Always exits 0: xargs stops early on 255 and reports 123 for any other failing job.
run_job() {
  local id="$1" kind arg part log start
  kind=$(cat "$RUN_TESTS_TMP/$id.kind")
  arg=$(cat "$RUN_TESTS_TMP/$id.arg")
  part=$(cat "$RUN_TESTS_TMP/$id.part")
  log="$RUN_TESTS_TMP/$id.log"
  start=$SECONDS
  case "$kind" in
    suite) bash "$arg" ${part:+"$part"} >"$log" 2>&1 ;;
    # The scripts run under /bin/bash (their shebang), bash 3.2 on macOS. The quality suites and
    # test-worktree-setup.sh (it times out and kills process groups, which differ by bash) also run under
    # /bin/bash, with /bin first on PATH so the scripts' own `bash` is the system one too (only the real
    # git's folder stays ahead of it, it holds no bash); of the quality suites only test-run-lead.sh also
    # runs under the bash on PATH.
    sysbash) PATH="${RUN_TESTS_GIT_DIR:+$RUN_TESTS_GIT_DIR:}/bin:/usr/bin:$PATH" /bin/bash "$arg" >"$log" 2>&1 ;;
    # $arg: - , or the file holding what run_go checks.
    go) run_go "$id" "$arg" "$part" >"$log" 2>&1 ;;
    # $arg is the file holding the shell script list (one per line).
    shellcheck) xargs shellcheck -S error <"$arg" >"$log" 2>&1 ;;
  esac
  echo $? >"$RUN_TESTS_TMP/$id.rc"
  echo $((SECONDS - start)) >"$RUN_TESTS_TMP/$id.secs"
}

# run_go <job id> <check file, or -> [<regex>]: go test. With a check file (the merge-base, then the changed
# Go files) the chosen tests must also have run every changed line, else all Go tests run too and <id>.note
# says why.
run_go() {
  local check="$2" part="$3" profile="$RUN_TESTS_TMP/$1.cover" line
  if [ "$check" = - ]; then
    (cd cli && go test -count=1 ${part:+-run "$part"} ./...)
    return
  fi
  (cd cli && go test -count=1 -run "$part" -coverprofile="$profile" ./...) || return 1
  local IFS=$'\n'
  set -f
  # shellcheck disable=SC2046
  line=$(unrun_line "$profile" $(cat "$check"))
  set +f
  [ -n "$line" ] || return 0
  echo "$line: no chosen test runs it, running all Go tests" | tee "$RUN_TESTS_TMP/$1.note"
  (cd cli && go test -count=1 ./...)
}

# unrun_line <coverage profile> <base commit> <cli/file.go>...: `<file>:<line>` of the first changed line that
# the profile does not show as run; nothing when all of them ran. Blank, comment, package,
# import and lone closing bracket lines do not count. A changed line that no statement block covers (a
# top-level const, var or type, a file with build tags or not in the profile) counts as not run. Code that
# is only taken away is judged at the lines where it was.
unrun_line() {
  local profile="$1" mb="$2" module f
  shift 2
  module=$(awk '$1 == "module" { print $2; exit }' cli/go.mod)
  for f in "$@"; do
    {
      if git ls-files --error-unmatch -- "$f" >/dev/null 2>&1; then
        git diff -U0 --no-color --no-renames --no-ext-diff --no-textconv "$mb" -- "$f"
      else
        echo "@@ -0,0 +1,$(awk 'END { print NR }' "$f") @@"
        sed 's/^/+/' "$f"
      fi
    } | LC_ALL=C awk -v file="$f" -v name="$module/${f#cli/}" '
      function counts(s) { return s !~ /^[ \t]*$/ && (s !~ /^[ \t]*\/\// || s ~ /^\/\/(go:| [+]build)/) }
      function fail(l) { if (!bad) bad = l < 1 ? 1 : l }
      # 1 when a block holds one of the lines and every such block ran.
      function ran(first, last,    i, hit) {
        for (i = 1; i <= blocks; i++) if (from[i] <= last && to[i] >= first) { if (!runs[i]) return 0; hit = 1 }
        return hit
      }
      # The end of a hunk that took code away and put none there.
      function flush(    first, last) {
        if (gone && !new && !header[start]) {
          first = start; last = count ? start + count - 1 : start + 1
          if (decl || func_gone || tagged || !ran(first, last)) fail(start)
        } else if (decl && !header[start]) fail(start)
        gone = new = decl = func_gone = 0
      }
      FILENAME == ARGV[1] {
        source[FNR] = $0
        if ($0 ~ /^\/\/(go:build| [+]build)/) tagged = 1
        if ($0 ~ /^import *[(]/) imports = 1
        if (imports || $0 ~ /^(import|package) /) header[FNR] = 1
        if ($0 ~ /^[)]/) imports = 0
        next
      }
      # <name>:<line>.<column>,<line>.<column> <statements> <times run>
      FILENAME == ARGV[2] {
        if (index($0, name ":") == 1) {
          split(substr($0, length(name) + 2), part, /[., ]/)
          blocks++; from[blocks] = part[1] + 0; to[blocks] = part[3] + 0; runs[blocks] = part[6] + 0
        }
        next
      }
      /^@@/ { flush(); split($3, part, /[+,]/); start = part[2] + 0; count = part[3] == "" ? 1 : part[3] + 0; at = start; hunk = 1; next }
      !hunk { next }
      /^[+]/ {
        l = at++; s = substr($0, 2)
        if (!counts(s)) next
        new = 1
        if (header[l] || source[l] ~ /^[ \t]*[]})]+,?[ \t]*$/) next
        if (tagged || s ~ /^(const|var|type)[ (]/ || !ran(l, l)) fail(l)
        next
      }
      /^-/ {
        s = substr($0, 2)
        if (!counts(s)) next
        gone = 1
        if (s ~ /^(const|var|type)[ (]/) decl = 1
        if (s ~ /^func[ (]/) func_gone = 1
      }
      END { flush(); if (bad) print file ":" bad }
    ' "$f" "$profile" - || echo "$f:1"
  done | head -n 1
}

# add_job <kind> <arg> <label> [<part>]: queue one job.
add_job() {
  n=$((n + 1))
  printf '%s\n' "$1" >"$tmp/$n.kind"
  printf '%s\n' "$2" >"$tmp/$n.arg"
  printf '%s\n' "$3" >"$tmp/$n.label"
  printf '%s\n' "${4:-}" >"$tmp/$n.part"
}

suite_files() {
  local t
  for t in test-*.sh skills/delegate/test-*.sh skills/ticket/test-*.sh hooks/test-*.sh .githooks/test-*.sh quality/test-*.sh; do
    if [ -f "$t" ]; then echo "$t"; fi
  done
}

# queue_suite <path> [<part>]: its job, under each bash it runs under.
queue_suite() {
  local t="$1" part="${2:-}" label
  label="${t##*/}${part:+:$part}"
  # test-run-role.sh and test-run-intake.sh run only under /bin/bash: their runners start with
  # #!/bin/bash, so that is the bash they run under, and a second pass would only repeat it.
  case "${t##*/}" in
    test-run-role.sh|test-run-intake.sh) [ -x /bin/bash ] || add_job suite "$t" "$label" "$part" ;;
    *) add_job suite "$t" "$label" "$part" ;;
  esac
  [ -x /bin/bash ] || return 0
  case "$t" in
    quality/*|skills/delegate/test-worktree-setup.sh) add_job sysbash "$t" "$label (/bin/bash)" ;;
  esac
}

# queue_go [<regex> [<label> [<check file>]]]: skipped, visibly, where Go is not installed.
queue_go() {
  local label="cli (go test)"
  [ -z "${1:-}" ] || label="${2:-cli (go test -run $1)}"
  if command -v go >/dev/null 2>&1; then
    add_job go "${3:--}" "$label" "${1:-}"
  else
    echo "SKIP  $label: go is not installed"
  fi
}

# queue_shellcheck <file>: lint the shell scripts among the files listed there (*.sh and extensionless ones
# with a sh/bash shebang, outside cli/). Errors fail the run, warnings do not.
queue_shellcheck() {
  local f count
  if ! command -v shellcheck >/dev/null 2>&1; then
    echo "SKIP  shellcheck -S error: shellcheck is not installed"
    return 0
  fi
  : >"$tmp/shell-scripts"
  while IFS= read -r f; do
    case "$f" in
      cli/*) continue ;;
      *.sh) [ -f "$f" ] && echo "$f" >>"$tmp/shell-scripts" ;;
      *) [ -f "$f" ] && head -n 1 "$f" | grep -qE '^#!.*(ba)?sh' && echo "$f" >>"$tmp/shell-scripts" ;;
    esac
  done <"$1"
  count=$(wc -l <"$tmp/shell-scripts" | tr -d ' ')
  [ "$count" -eq 0 ] || add_job shellcheck "$tmp/shell-scripts" "shellcheck -S error ($count scripts)"
}

queue_all() {
  local t
  queue_go # first: the longest job
  while IFS= read -r t; do queue_suite "$t"; done < <(suite_files)
  git ls-files >"$tmp/tracked"
  queue_shellcheck "$tmp/tracked"
}

# queue_named <name>...: exit 2 on a name that is none of the known ones.
queue_named() {
  local name suite part t path suites
  suites=$(suite_files)
  for name in "$@"; do
    case "$name" in
      go) queue_go; continue ;;
      go:?*) queue_go "${name#go:}"; continue ;;
      shellcheck) git ls-files >"$tmp/tracked"; queue_shellcheck "$tmp/tracked"; continue ;;
    esac
    suite="${name%%:*}"
    part=""
    case "$name" in *:*) part="${name#*:}" ;; esac
    path=""
    for t in $suites; do
      case "${t##*/}" in "$suite"|"test-$suite.sh") path="$t" ;; esac
    done
    if [ -z "$path" ] || { [ -n "$part" ] && [ "${path##*/}" != test-pr.sh ]; }; then
      echo "run-tests: unknown name '$name'. Known: $(for t in $suites; do printf '%s ' "${t##*/}"; done)test-pr.sh:<part> go go:<regex> shellcheck" >&2
      exit 2
    fi
    queue_suite "$path" "$part"
  done
}

# choose <changed file>...: one line per file, `<file>|<suites>|<Go tests, or ALL>|<why the whole suite is
# needed>|<why these>`. One awk over every script and Go file; comments do not count as a mention.
# A file is named by its file name (by folder/name when several files share it). The tests of a changed
# script or text file: the suites naming it, the suite of each script that runs or sources it (of that
# script's callers when it has none), the Go tests naming it and the Go areas of the Go files naming it.
# Whole suite: run-tests.sh, a file 4 other scripts use or 8 suites name, a script nothing tests, a file
# no rule covers.
choose() {
  local IFS=$'\n' files f code="" suites
  suites=$(suite_files)
  set -f
  files=$(git -c core.quotepath=off ls-files -co --exclude-standard)
  for f in $files; do
    case "$f" in
      */fixtures/*.sh|*.sh|*/git-hooks/*|.githooks/*|cli/*.go) [ -f "$f" ] && code="$code$f"$'\n' ;;
    esac
  done
  # shellcheck disable=SC2086
  CHANGED="$(printf '%s\n' "$@")" FILES="$files" SUITES="$suites" LC_ALL=C awk '
    function leaf(p) { sub(/.*\//, "", p); return p }
    function folder(p) { if (!sub(/\/[^\/]*$/, "", p)) return ""; return p }
    function esc(s) { gsub(/[.+*?()|{}$^]/, "[&]", s); return s }
    function mentions(text, name) { return text ~ ("(^|[^A-Za-z0-9_-])" esc(name) "($|[^A-Za-z0-9_-])") }
    function add(set, item) { if (index(" " set " ", " " item " ")) return set; return set == "" ? item : set " " item }
    function join(a, b,    i, k, part) { k = split(b, part, " "); for (i = 1; i <= k; i++) a = add(a, part[i]); return a }
    function size(set,    part) { return split(set, part, " ") }
    function named(f, file) {
      if (mention_as[f] == "") return 0
      if (mentions(body[file], mention_as[f])) return 1
      return mention_as[f] != leaf(f) && folder(file) == folder(f) && mentions(body[file], leaf(f))
    }
    function own_suite(script,    s) { s = "test-" leaf(script); return (s in suite_of) ? s : "" }
    # The users of f are the scripts that run or source it: a path to it, outside plain messages.
    function uses(script, f) { return mentions(calls[script], "/" leaf(f)) || index(calls[script], "/" leaf(f) "\"") }
    function users(f,    s, set) { for (s in script) if (s != f && uses(s, f)) set = add(set, s); return set }
    function user_suites(f,    i, k, u, set, j, m, v) {
      k = split(users(f), u, " ")
      for (i = 1; i <= k; i++) {
        if (own_suite(u[i]) != "") set = add(set, own_suite(u[i]))
        else { m = split(users(u[i]), v, " "); for (j = 1; j <= m; j++) if (own_suite(v[j]) != "") set = add(set, own_suite(v[j])) }
      }
      return set
    }
    function word_in(text, names) {
      gsub(/^ +| +$/, "", names); gsub(/ +/, "|", names)
      return names != "" && text ~ ("(^|[^A-Za-z0-9_.])(" names ")($|[^A-Za-z0-9_])")
    }
    function word_in_call(text, names) {
      gsub(/^ +| +$/, "", names); gsub(/ +/, "|", names)
      return names != "" && text ~ ("[.](" names ")[(]")
    }
    function twin(g,    t) { t = g; sub(/[.]go$/, "_test.go", t); return tests_in[t] }
    # The tests of Go file g: its own test file and the test functions calling what g declares, directly or
    # through a helper of their own file (not of a shared one).
    function area(g,    t, i, k, set, names, grew, done) {
      set = twin(g)
      for (t in test_file) {
        names = decls[g]
        do {
          grew = 0
          for (i = 1; i <= blocks[t]; i++) {
            k = t SUBSEP i
            if ((k in done) || !(word_in(block[k], names) || word_in_call(block[k], methods[g]))) continue
            done[k] = 1
            if (owner[k] ~ /^Test/) set = add(set, owner[k])
            else if (!shared[t] && owner[k] != "") { names = names " " owner[k]; grew = 1 }
          }
        } while (grew)
      }
      return set
    }
    # The tests for a name in Go code: the test files naming it, the own test file of a Go file naming it.
    function go_tests(f,    g, set) {
      for (g in go_code) if (named(f, g)) set = join(set, twin(g))
      for (g in test_file) if (named(f, g)) set = join(set, tests_in[g])
      return set
    }
    # A changed test file: its tests and those of the files using its helpers; ALL for a shared helper file.
    function test_area(t,    o, k, set) {
      set = tests_in[t]
      for (o in test_file) if (o != t && word_in(body[o], helpers[t])) { k++; set = join(set, tests_in[o]) }
      return (t in has_main) || k >= 3 ? "ALL" : set
    }

    BEGIN {
      k = split(ENVIRON["SUITES"], line, "\n")
      for (i = 1; i <= k; i++) { suite_path[line[i]] = 1; suite_of[leaf(line[i])] = line[i] }
      k = split(ENVIRON["FILES"], line, "\n")
      for (i = 1; i <= k; i++) same_leaf[leaf(line[i])]++
    }
    FNR == 1 { go = FILENAME ~ /[.]go$/; skip = !go && FILENAME !~ /[.]sh$/ && $0 !~ /^#!.*sh/; group = 0; open = 0 }
    skip { next }
    {
      code = $0
      if (go) { if (code ~ /^[ \t]*\/\//) code = ""; sub(/[ \t]\/\/ [^"`]*$/, "", code) }
      else { if (code ~ /^[ \t]*#/) code = ""; sub(/[ \t]#[ \t][^"\047`]*$/, "", code) }
      body[FILENAME] = body[FILENAME] code "\n"
      if (!go) {
        if (!(code ~ /^[ \t]*echo ["\047]/ && code !~ /[|]|[$][(]/)) calls[FILENAME] = calls[FILENAME] code "\n"
        next
      }
      # A test file is cut into its top-level functions (owner: the name, "" for anything else).
      istest = FILENAME ~ /_test[.]go$/
      if (istest && code ~ /^(func|type|var|const)[ (]/) {
        open = ++blocks[FILENAME]
        if (code ~ /^func [A-Za-z_]/) { split(code, part, /[ ([]+/); owner[FILENAME, open] = part[2] }
      }
      if (open) block[FILENAME, open] = block[FILENAME, open] code "\n"
      if (!istest && code ~ /^func \(/) { split(code, part, /[)] */); split(part[2], word, /[([]/); methods[FILENAME] = methods[FILENAME] " " word[1] }
      # Top-level names: func, type, var, const, also those in a `var (` block.
      name = ""
      if (code ~ /^(var|const|type) *\($/) group = 1
      else if (code ~ /^\)/) group = 0
      else if (code ~ /^(func|type|var|const) +[A-Za-z_]/ || (group && code ~ /^\t[A-Za-z_]/)) {
        name = code; sub(/^((func|type|var|const) +|\t)/, "", name); match(name, /^[A-Za-z_0-9]+/); name = substr(name, 1, RLENGTH)
      }
      if (name == "" || name == "_" || name == "main" || name == "init") next
      if (!istest) decls[FILENAME] = decls[FILENAME] " " name
      else if (name == "TestMain") has_main[FILENAME] = 1
      else if (name ~ /^Test/) { tests_in[FILENAME] = add(tests_in[FILENAME], name); all_tests++ }
      else helpers[FILENAME] = helpers[FILENAME] " " name
    }
    END {
      for (p in body) {
        if (p in suite_path) continue
        if (p ~ /_test[.]go$/) test_file[p] = 1
        else if (p ~ /^cli\/.*[.]go$/) go_code[p] = 1
        else if (p ~ /[.]go$/ || p == "run-tests.sh" || leaf(p) ~ /^test-.*[.]sh$/) continue
        else if (p ~ /\/fixtures\//) stub[p] = 1
        else script[p] = 1
      }
      for (t in test_file) shared[t] = test_area(t) == "ALL"

      n = split(ENVIRON["CHANGED"], changed, "\n")
      for (c = 1; c <= n; c++) {
        f = changed[c]; if (f == "") continue
        name = leaf(f); suites = ""; tests = ""; whole = ""; why = ""
        doc = f ~ /[.]md$/ && (folder(f) == "" || f ~ /^docs\//)
        fixture = f ~ /\/fixtures\// || f ~ /^quality\/cases\//
        mention_as[f] = same_leaf[name] > 1 ? leaf(folder(f)) "/" name : name
        for (p in stub) mention_as[p] = leaf(p)

        if (f == "run-tests.sh") whole = "the test runner itself"
        else if (name ~ /^test-.*[.]sh$/) {
          if (f in suite_path) { suites = name; why = "the suite itself" } else why = "no suite there any more"
        } else if (f ~ /^cli\//) {
          why = "Go area"
          if (f ~ /_test[.]go$/) tests = (f in test_file) ? test_area(f) : "ALL"
          else if (f ~ /[.]go$/) tests = (f in go_code) ? area(f) : "ALL"
          else if (f ~ /\/testdata\// || name ~ /^go[.](mod|sum)$/) tests = "ALL"
          else tests = go_tests(f)
          if (tests == "") { tests = "ALL"; why = "no Go test found for it" }
          if (f !~ /[.](go|mod|sum)$/) for (s in suite_path) if (named(f, s)) suites = add(suites, leaf(s))
          # A script or suite may read a file of cli/ (release.sh reads cli/version.go).
          for (s in suite_path) if (index(body[s], f)) suites = add(suites, leaf(s))
          for (s in script) if (index(body[s], f) && own_suite(s) != "") suites = add(suites, leaf(own_suite(s)))
        } else if (doc) {
          root = "([.][.]|ROOT[}]?|[.][.]\"?)/" esc(f)
          for (s in suite_path) if (body[s] ~ root || (f ~ /^docs\// && index(body[s], f))) suites = add(suites, leaf(s))
          for (g in body) if (g ~ /^cli\// && body[g] ~ root) tests = "ALL"
          why = suites tests == "" ? "no test reads it" : "a test reads that path"
        } else if (f ~ /^(skills|agents|hooks|quality|[.]githooks)\// || folder(f) == "") {
          for (s in suite_path) if (named(f, s)) suites = add(suites, leaf(s))
          tests = go_tests(f)
          why = "named in code"
          if ((fixture || f ~ /\/git-hooks\//) && (f ~ /\/git-hooks\// || suites tests == "")) {
            dir = folder(f)
            while (dir != "" && dir !~ /(^|\/)(fixtures|cases|delegate|quality|skills)$/) {
              key = dir; if (!sub(/.*\/fixtures\//, "fixtures/", key) && !sub(/^quality\/cases/, "cases", key)) key = leaf(dir)
              mention_as[f] = key
              for (s in suite_path) if (named(f, s)) suites = add(suites, leaf(s))
              tests = join(tests, go_tests(f))
              if (suites tests != "") { why = "its folder " key " is named"; break }
              dir = folder(dir)
            }
          }
          by_name = size(suites)
          # A suite may reach a script through a fixture script naming it.
          for (p in stub) if (p != f && named(f, p)) for (s in suite_path) if (named(p, s)) suites = add(suites, leaf(s))
          if (!fixture) {
            callers = users(f); count = size(callers)
            suites = join(suites, user_suites(f))
            # A script without a suite of its own: also the suites that run or source one of its users.
            if (f ~ /[.]sh$/ && own_suite(f) == "") {
              k = split(callers, part, " ")
              for (i = 1; i <= k; i++) {
                for (s in suite_path) if (uses(s, part[i])) suites = add(suites, leaf(s))
                for (p in stub) if (uses(p, part[i])) for (s in suite_path) if (named(p, s)) suites = add(suites, leaf(s))
              }
            }
            if (count) { gsub(/[^ ]*\//, "", callers); why = why ", used by " callers }
            if (count >= 4) whole = "used by " count " scripts: " callers
          }
          if (whole == "" && by_name >= 8) whole = "named by " by_name " suites"
          if (whole == "" && suites tests == "") {
            if (f ~ /[.](md|txt|json)$/ && !fixture) why = "no test reads it"
            else whole = "no test names it"
          }
        } else whole = "no rule covers it"

        if (tests != "ALL" && size(tests) * 2 > all_tests) tests = "ALL"
        print f "|" suites "|" tests "|" whole "|" why
      }
    }
  ' $code
  set +f
}

# changed_files <base>: every file that differs from the merge-base with <base>, one per line; a renamed
# file under both names.
changed_files() {
  local mb
  mb=$(git merge-base "$1" HEAD) || return 1
  {
    git -c core.quotepath=off diff --name-only --no-renames "$mb"
    git -c core.quotepath=off diff --name-only --no-renames --cached "$mb"
    git -c core.quotepath=off ls-files --others --exclude-standard
  } | LC_ALL=C sort -u
}

# queue_changed <base>: print what each changed file needs and queue it; exit 3, queueing nothing, when a
# file needs the whole suite.
queue_changed() {
  local IFS=$'\n' base="$1" check changed file suites tests whole why line all_go="" go_names="" picked="" t wholes="" shell
  changed=$(changed_files "$1") || { echo "run-tests: no merge-base with '$1'" >&2; exit 2; }
  set -f
  # shellcheck disable=SC2086
  set -- $changed
  set +f
  : >"$tmp/changed"
  : >"$tmp/choice"
  [ $# -eq 0 ] || { printf '%s\n' "$@" >"$tmp/changed"; choose "$@" >"$tmp/choice"; }
  while IFS='|' read -r file suites tests whole why; do
    line="$suites"
    case "$tests" in
      "") ;;
      ALL) all_go=1; line="$line${line:+ }go" ;;
      *) go_names="$go_names ${tests}"; t="${tests//[! ]/}"; line="$line${line:+ }go($((${#t} + 1)) tests)" ;;
    esac
    shell=""
    case "$file" in cli/*) ;; *.sh|*/git-hooks/*|.githooks/*) [ ! -f "$file" ] || shell=shellcheck ;; esac
    line="$line${shell:+${line:+ }$shell}"
    echo "$file -> ${line:-none} (${why:-$whole})"
    picked="$picked $suites"
    [ -z "$whole" ] || wholes="${wholes}whole suite needed: $file: $whole"$'\n'
  done <"$tmp/choice"
  if [ -n "$wholes" ]; then
    printf '%s' "$wholes"
    exit 3
  fi
  if [ -z "${picked// /}$all_go$go_names" ] && ! grep -qE '[.]sh$|git-hooks/|^[.]githooks/' "$tmp/changed"; then
    echo "run-tests: no changed file needs a test"
  fi
  # Chosen Go tests are checked against the changed lines of these files.
  : >"$tmp/go-check"
  if [ -z "$all_go" ] && [ -n "${go_names// /}" ]; then
    for file in "$@"; do
      case "$file" in *_test.go) ;; cli/*.go) echo "$file" >>"$tmp/go-check" ;; esac
    done
  fi
  [ ! -s "$tmp/go-check" ] ||
    echo "then: all Go tests when the chosen ones do not run a changed line of cli/*.go (checked by coverage after them)"
  [ -z "$list_only" ] || exit 0
  if [ -n "$all_go" ]; then
    queue_go
  elif [ -n "${go_names// /}" ]; then
    check=-
    if [ -s "$tmp/go-check" ]; then
      check="$tmp/go-check"
      { git merge-base "$base" HEAD; cat "$tmp/go-check"; } >"$check.job" && mv "$check.job" "$check"
    fi
    go_names=$(printf '%s' "$go_names" | tr ' ' '\n' | grep . | LC_ALL=C sort -u)
    queue_go "^($(printf '%s' "$go_names" | paste -sd '|' -))\$" "cli (go test, $(printf '%s\n' "$go_names" | wc -l | tr -d ' ') tests)" "$check"
  fi
  while IFS= read -r t; do
    case " $picked " in *" ${t##*/} "*) queue_suite "$t" ;; esac
  done < <(suite_files)
  queue_shellcheck "$tmp/changed"
}

# budget_of <label>: its seconds in test-budgets.txt, else the `default` there; nothing without the file.
budget_of() {
  local name value fallback=""
  [ -f test-budgets.txt ] || return 0
  while read -r name; do
    case "$name" in ""|"#"*) continue ;; esac
    value="${name##* }"
    name="${name% *}"
    case "$name" in
      "$1"|"${1% (/bin/bash)}") echo "$value"; return 0 ;;
      default) fallback="$value" ;;
    esac
  done <test-budgets.txt
  echo "$fallback"
}

# report: run the queued jobs, print the result, return 1 when one failed.
report() {
  local i=1 fail=0 label id secs budget key some_go="" every_go=""
  [ "$n" -gt 0 ] || return 0
  # 4 at a time; each worker exits 0, its result is in <id>.rc.
  while [ "$i" -le "$n" ]; do echo "$i"; i=$((i + 1)); done | xargs -n 1 -P 4 bash "$self" --job

  # Report in name order, after every job has finished.
  i=1
  while [ "$i" -le "$n" ]; do
    printf '%s\t%s\n' "$(cat "$tmp/$i.label")" "$i"
    i=$((i + 1))
  done | LC_ALL=C sort -t "$(printf '\t')" -k1,1 >"$tmp/order"

  : >"$tmp/times"
  : >"$tmp/warnings"
  while IFS="$(printf '\t')" read -r label id; do
    secs=$(cat "$tmp/$id.secs" 2>/dev/null)
    key="${label%% ([0-9]* scripts)}"
    case "$key" in "shellcheck -S error") key=shellcheck ;; esac
    if [ "$(cat "$tmp/$id.rc" 2>/dev/null)" = "0" ]; then
      echo "PASS  $label  ${secs:-?} s"
    else
      echo "FAIL  $label  ${secs:-?} s"
      fail=1
    fi
    [ ! -f "$tmp/$id.note" ] || cat "$tmp/$id.note"
    if [ "$(cat "$tmp/$id.kind")" = go ]; then
      if [ -z "$(cat "$tmp/$id.part")" ] || [ -f "$tmp/$id.note" ]; then every_go=1; else some_go=1; fi
    fi
    echo "${secs:-0} $label" >>"$tmp/times"
    # A budget is for a whole run of a suite, not for a part of it or a `go test -run`.
    [ -z "$(cat "$tmp/$id.part")" ] || continue
    budget=$(budget_of "$key")
    [ -n "$budget" ] && [ "${secs:-0}" -gt "$budget" ] &&
      echo "WARN  $key took $secs s, its budget is $budget s (test-budgets.txt)" >>"$tmp/warnings"
  done <"$tmp/order"
  [ -z "$some_go" ] || [ -n "$every_go" ] ||
    echo "note: focused Go tests can miss a failure; \`bash run-tests.sh go\` runs all of them"
  echo "slowest: $(LC_ALL=C sort -rn "$tmp/times" | head -n 5 | sed 's/^\([0-9]*\) \(.*\)$/\2 \1 s/' | paste -sd ',' - | sed 's/,/, /g')"
  cat "$tmp/warnings"

  while IFS="$(printf '\t')" read -r label id; do
    if [ "$(cat "$tmp/$id.rc" 2>/dev/null)" != "0" ]; then
      echo
      echo "----- FAILED: $label -----"
      cat "$tmp/$id.log" 2>/dev/null
    fi
  done <"$tmp/order"

  if [ "$fail" -eq 0 ]; then
    echo "run-tests: all $n suites passed"
  else
    echo "run-tests: one or more suites FAILED" >&2
  fi
  return $fail
}

main() {
  set -u
  self="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
  cd "$(dirname "$0")" || exit 1

  # Drop repo-local git env a hook may export (GIT_DIR, ...), so no suite writes into this repo.
  # shellcheck disable=SC2046
  unset $(git rev-parse --local-env-vars)

  if [ "${1:-}" = "--job" ]; then
    run_job "$2"
    exit 0
  fi

  # The real git first on PATH: on macOS /usr/bin/git is a wrapper that looks it up on every call.
  RUN_TESTS_GIT_DIR=$(git --exec-path)
  if [ -x "$RUN_TESTS_GIT_DIR/git" ]; then PATH="$RUN_TESTS_GIT_DIR:$PATH"; else RUN_TESTS_GIT_DIR=""; fi
  export PATH RUN_TESTS_GIT_DIR

  tmp=$(mktemp -d "${TMPDIR:-/tmp}/run-tests.XXXXXX") || exit 1
  trap 'rm -rf "$tmp"' EXIT
  export RUN_TESTS_TMP="$tmp"
  n=0

  if [ "${1:-}" = "--changed" ]; then
    shift
    base=main
    list_only=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --list) list_only=1 ;;
        -*) echo "run-tests: unknown option '$1'" >&2; exit 2 ;;
        *) base="$1" ;;
      esac
      shift
    done
    queue_changed "$base"
  elif [ $# -gt 0 ]; then
    queue_named "$@"
  else
    queue_all
  fi
  report
  exit $?
}

# Sourced (test-run-tests.sh), it only defines the functions.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
