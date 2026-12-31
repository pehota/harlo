package main

import (
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"
	"time"
)

func TestClaudeLoggedIn(t *testing.T) {
	now := time.Date(2026, 12, 29, 12, 0, 0, 0, time.UTC)
	for status, want := range map[string]bool{
		`{"loggedIn": true}`:                                               true,
		`{"loggedIn": true, "loginExpiresAt": null}`:                       true,
		`{"loggedIn": true, "loginExpiresAt": "2027-01-17T22:01:39.977Z"}`: true,
		`{"loggedIn": true, "loginExpiresAt": "2026-12-29T11:59:59.000Z"}`: false,
		`{"loggedIn": false, "loginExpiresAt": null}`:                      false,
		`not json`: false,
	} {
		if got := claudeLoggedIn([]byte(status), now); got != want {
			t.Errorf("%s: %v, want %v", status, got, want)
		}
	}
}

func TestAnExpiredClaudeLoginIsMissing(t *testing.T) {
	m := scratch(t)
	put(t, filepath.Dir(m.Home)+"/bin/claude", "#!/bin/sh\necho '{\"loggedIn\": true, \"loginExpiresAt\": \"2001-01-01T00:00:00.000Z\"}'\n")
	wantState(t, install(m, true), "login claude", "missing")
}

// coreFake is an hc on PATH that keeps its state in files of one folder:
// program (its version), core.<session> (what the running core says), leads.<session> (live leads),
// lag (how many `update` calls pass before the core has restarted), log (every call).
type coreFake struct {
	t   *testing.T
	m   machine
	dir string
}

const coreFakeScript = `#!/bin/sh
d=%DIR%
s=${HC_SESSION:-default}
echo "$s $*" >>"$d/log"
[ -z "$HARLO_ELSEWHERE" ] || [ "$1" = --version ] || echo "$s $*" >>"$d/elsewhere"
case "$1 $2" in
  "--version ") echo "hc $(cat "$d/program")" ;;
  "server status") printf '{"version": "%s"}\n' "$(cat "$d/core.$s")" ;;
  "ls --json")
    [ ! -e "$d/lsfails" ] || { echo "no core" >&2; exit 1; }
    n=0; [ ! -e "$d/leads.$s" ] || n=$(cat "$d/leads.$s")
    printf '{"terminals": ['
    i=0
    while [ $i -lt "$n" ]; do [ $i = 0 ] || printf ,; printf '{"name": "t%s", "state": "live"}' $i; i=$((i + 1)); done
    echo ']}' ;;
  "update --version")
    lag=0; [ ! -e "$d/lag" ] || lag=$(cat "$d/lag")
    if [ "$lag" -gt 0 ]; then echo $((lag - 1)) >"$d/lag"; else printf '%s' "$3" >"$d/core.$s"; fi
    exit 1 ;;
esac
`

// newCoreFake puts an hc of the given program version on PATH, with no session yet.
func newCoreFake(t *testing.T, m machine, program string) coreFake {
	t.Helper()
	f := coreFake{t: t, m: m, dir: filepath.Dir(m.Home) + "/hcstate"}
	put(t, f.dir+"/program", program)
	put(t, f.dir+"/log", "")
	put(t, filepath.Dir(m.Home)+"/bin/hc", strings.Replace(coreFakeScript, "%DIR%", f.dir, 1))
	t.Setenv("PATH", filepath.Dir(m.Home)+"/bin:/bin:"+usrBin())
	settleWait = 30 * time.Second // ends as soon as the condition holds; only a test of a failure shortens it
	return f
}

// session makes the session's state folder; with a core version its core runs: the socket named in
// core.lock takes connections.
func (f coreFake) session(name, core string) {
	f.t.Helper()
	dir := f.m.Home + "/.local/state/herdr-core/" + name
	sock := filepath.Join(dir, "s.sock")
	if core != "" {
		put(f.t, f.dir+"/core."+name, core)
		// A socket path is at most about 100 bytes.
		short, err := os.MkdirTemp("", "s")
		if err != nil {
			f.t.Fatal(err)
		}
		f.t.Cleanup(func() { os.RemoveAll(short) })
		sock = short + "/s"
		l, err := net.Listen("unix", sock)
		if err != nil {
			f.t.Fatal(err)
		}
		f.t.Cleanup(func() { l.Close() })
	}
	put(f.t, dir+"/core.lock", sock)
}

func (f coreFake) core(name string) string { return read(f.t, f.dir+"/core."+name) }

// calls lists the logged calls that start with one of the words after the session.
func (f coreFake) calls(word string) []string {
	var out []string
	for _, line := range strings.Split(read(f.t, f.dir+"/log"), "\n") {
		if _, call, ok := strings.Cut(line, " "); ok && strings.HasPrefix(call, word) {
			out = append(out, line)
		}
	}
	return out
}

// newInstaller makes curl serve an installer that moves the fake hc to the pin and fails, as one whose
// terminal's hc restarts under it may.
func (f coreFake) newInstaller() {
	put(f.t, filepath.Dir(f.m.Home)+"/bin/curl", `#!/bin/sh
cat <<'END'
echo "$HC_SESSION${HARLO_ELSEWHERE:+ elsewhere}" >`+f.dir+`/installed-in
[ ! -e `+f.dir+`/starts ] || sh `+f.dir+`/starts
echo "installer talks about hc"
(sleep 0.1; printf '`+hcPin+`' >`+f.dir+`/program) >/dev/null 2>&1 &
exit 1
END
`)
}

func itemOf(t *testing.T, r report, part string) installItem {
	t.Helper()
	for _, it := range r.Items {
		if it.Part == part {
			return *it
		}
	}
	t.Fatalf("no %s item: %+v", part, r.Items)
	return installItem{}
}

func TestYesUpdatesHcAndRestartsEveryRunningCore(t *testing.T) {
	m := scratch(t)
	m.Yes = true
	f := newCoreFake(t, m, "0.1.9")
	f.newInstaller()
	t.Setenv("HARLO_MACHINES_SESSION", "boxes")
	t.Setenv("HC_SESSION", "callers")
	f.session("default", "0.1.9")
	f.session("leads", "0.1.9")
	f.session("boxes", "")
	put(t, f.dir+"/lag", "3")
	r := install(m, false)
	if !r.OK {
		t.Fatalf("%v %+v", r.errs, r.Items)
	}
	wantState(t, r, "hc hc", "changed")
	for _, s := range []string{"default", "leads"} {
		if got := f.core(s); got != hcPin {
			t.Errorf("core of %s is %s", s, got)
		}
	}
	if got := read(t, f.dir+"/installed-in"); got != "default\n" {
		t.Errorf("installer ran in session %q", got)
	}
	if log := read(t, f.dir+"/log"); strings.Contains(log, "boxes ls") || strings.Contains(log, "boxes server") || strings.Contains(log, "boxes update") || strings.Contains(log, "callers ls") || strings.Contains(log, "callers server") || strings.Contains(log, "callers update") {
		t.Errorf("a stopped or foreign session was called:\n%s", log)
	}
	if got := f.calls("ls "); len(got) != 2 || got[0] != "default ls --json --label role=lead" {
		t.Errorf("lead check: %q", got)
	}
}

// A call to a session whose core is stopped starts it, on the old hc and with the caller's env.
func TestCountingLeadsStartsNoStoppedCore(t *testing.T) {
	m := scratch(t)
	t.Setenv("HARLO_ELSEWHERE", "1")
	m.Yes, m.Elsewhere = true, true
	f := newCoreFake(t, m, "0.1.9")
	f.newInstaller()
	f.session("default", "0.1.9")
	f.session("leads", "")
	r := install(m, false)
	wantState(t, r, "harlo setup harlo setup", "changed")
	for _, call := range strings.Split(read(t, f.dir+"/log"), "\n") {
		if strings.HasPrefix(call, "leads ") && call != "leads --version" {
			t.Errorf("the stopped session was called: %q", call)
		}
	}
	if _, err := os.Stat(f.dir + "/elsewhere"); err == nil {
		t.Errorf("a core can start with HARLO_ELSEWHERE: %s", read(t, f.dir+"/elsewhere"))
	}
	if got := read(t, f.dir+"/installed-in"); got != "default\n" {
		t.Errorf("installer ran with %q", got)
	}
}

// A core that died leaves its holder and the programs in it running: its leads are still live.
func TestALeadThatOutlivedItsCoreKeepsHc(t *testing.T) {
	m := scratch(t)
	m.Yes = true
	f := newCoreFake(t, m, "0.1.9")
	f.newInstaller()
	f.session("leads", "")
	short, err := os.MkdirTemp("", "s")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(short) })
	put(t, m.Home+"/.local/state/herdr-core/leads/core.lock", short+"/leads.sock")
	holder, err := net.Listen("unix", short+"/leads.holder.1.sock")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { holder.Close() })
	put(t, f.dir+"/leads.leads", "1")
	it := itemOf(t, install(m, false), "hc")
	if it.State != "different" || !strings.Contains(it.Detail, "waits for the 1 running leads") {
		t.Errorf("%+v", it)
	}
}

func TestACoreThatStartsDuringTheUpdateReachesThePin(t *testing.T) {
	m := scratch(t)
	m.Yes = true
	f := newCoreFake(t, m, "0.1.9")
	f.newInstaller()
	f.session("leads", "0.1.9")
	lock := m.Home + "/.local/state/herdr-core/leads/core.lock"
	if err := os.Rename(lock, lock+".later"); err != nil {
		t.Fatal(err)
	}
	put(t, f.dir+"/starts", "mv "+lock+".later "+lock+"\n")
	r := install(m, false)
	if !r.OK || f.core("leads") != hcPin {
		t.Errorf("ok %v %v, core %s", r.OK, r.errs, f.core("leads"))
	}
}

func TestALiveLeadKeepsHc(t *testing.T) {
	for name, c := range map[string]struct {
		program, session string
		detail           string
	}{
		"older program, lead in leads":   {"0.1.9", "leads", "waits for the 2 running leads"},
		"older program, lead in default": {"0.1.9", "default", "waits for the 2 running leads"},
		"older core only":                {hcPin, "leads", "waits for the 2 running leads"},
	} {
		t.Run(name, func(t *testing.T) {
			m := scratch(t)
			m.Yes = true
			f := newCoreFake(t, m, c.program)
			f.newInstaller()
			f.session("default", "0.1.9")
			f.session("leads", "0.1.9")
			put(t, f.dir+"/leads."+c.session, "2")
			r := install(m, false)
			if !r.OK {
				t.Errorf("must exit 0: %v", r.errs)
			}
			it := itemOf(t, r, "hc")
			if it.State != "different" || !strings.Contains(it.Detail, c.detail) {
				t.Errorf("%+v", it)
			}
			wantState(t, r, "skill delegate", "changed")
			if len(f.calls("update")) != 0 || f.core("leads") != "0.1.9" {
				t.Errorf("hc was touched: %q", f.calls(""))
			}
			if _, err := os.Stat(f.dir + "/installed-in"); err == nil {
				t.Error("the installer ran")
			}
		})
	}
}

func TestAFailingLeadCheckKeepsHc(t *testing.T) {
	m := scratch(t)
	m.Yes = true
	f := newCoreFake(t, m, "0.1.9")
	f.newInstaller()
	f.session("leads", "0.1.9")
	put(t, f.dir+"/lsfails", "")
	r := install(m, false)
	it := itemOf(t, r, "hc")
	if !r.OK || it.State != "different" || !strings.Contains(it.Detail, "cannot tell") || len(f.calls("update")) != 0 {
		t.Errorf("ok %v, %+v, calls %q", r.OK, it, f.calls(""))
	}
	if _, err := os.Stat(f.dir + "/installed-in"); err == nil {
		t.Error("the installer ran")
	}
}

func TestAnOlderCoreOfACurrentProgramHeals(t *testing.T) {
	m := scratch(t)
	f := newCoreFake(t, m, hcPin)
	f.session("default", hcPin)
	f.session("leads", "0.1.9")
	r := install(m, true)
	it := itemOf(t, r, "hc")
	if r.OK || it.State != "different" || !strings.Contains(it.Detail, "leads") {
		t.Errorf("check: ok %v, %+v", r.OK, it)
	}
	if len(f.calls("update"))+len(f.calls("ls")) != 0 {
		t.Errorf("check did more than read: %q", f.calls(""))
	}
	// No terminal and no --yes: only reported.
	if r := install(m, false); !r.OK || f.core("leads") != "0.1.9" {
		t.Errorf("unconfirmed: ok %v, core %s", r.OK, f.core("leads"))
	}
	m.Ask, m.In = true, strings.NewReader("y\n")
	r = install(m, false)
	wantState(t, r, "hc hc", "changed")
	if !r.OK || f.core("leads") != hcPin {
		t.Errorf("confirmed: %v, core %s", r.errs, f.core("leads"))
	}
	if got := f.calls("update"); len(got) != 1 || got[0] != "leads update --version "+hcPin+" --json" {
		t.Errorf("update calls %q", got)
	}
}

func TestCheckAsksNoStoppedOrAbsentSession(t *testing.T) {
	m := scratch(t)
	f := newCoreFake(t, m, hcPin)
	f.session("leads", "")
	before := tree(t, m.Home)
	install(m, true)
	if got := f.calls(""); len(got) != 1 {
		t.Errorf("calls %q", got)
	}
	if tree(t, m.Home) != before {
		t.Error("check created state")
	}
}

func TestACoreThatStaysOldFails(t *testing.T) {
	m := scratch(t)
	m.Yes = true
	f := newCoreFake(t, m, hcPin)
	f.session("leads", "0.1.9")
	put(t, f.dir+"/lag", "100000")
	settleWait = 100 * time.Millisecond
	r := install(m, false)
	if r.OK || len(r.errs) != 1 || !strings.Contains(r.errs[0].Error(), "leads") {
		t.Errorf("ok %v, errors %v", r.OK, r.errs)
	}
	wantState(t, r, "hc hc", "different")
}

// shown is everything a report says, as text and as JSON.
func shown(r report, log string) string {
	var out, errs strings.Builder
	printReport(&out, &errs, reportView{report: r})
	b, _ := json.Marshal(r)
	return out.String() + errs.String() + string(b) + log
}

func TestElsewhereNothingNamesHc(t *testing.T) {
	for name, c := range map[string]struct {
		program string
		setup   func(f coreFake)
		state   string
		ok      bool
	}{
		"updated":     {"0.1.9", func(f coreFake) { f.newInstaller() }, "changed", true},
		"waits":       {"0.1.9", func(f coreFake) { put(f.t, f.dir+"/leads.leads", "1") }, "different", true},
		"cannot tell": {"0.1.9", func(f coreFake) { put(f.t, f.dir+"/lsfails", "") }, "different", true},
		"fails":       {"0.1.9", func(f coreFake) {}, "different", false},
		"core stays":  {hcPin, func(f coreFake) { put(f.t, f.dir+"/lag", "100000") }, "different", false},
		"newer":       {"9.0.0", func(f coreFake) {}, "newer", true},
		"unreadable":  {"x", func(f coreFake) {}, "different", true},
	} {
		t.Run(name, func(t *testing.T) {
			m := scratch(t)
			t.Setenv("HARLO_ELSEWHERE", "1")
			var log strings.Builder
			m.Yes, m.Elsewhere, m.Log = true, true, &log
			f := newCoreFake(t, m, c.program)
			f.session("leads", "0.1.9")
			c.setup(f)
			if !c.ok {
				settleWait = 300 * time.Millisecond
			}
			r := install(m, false)
			it := itemOf(t, r, "harlo setup")
			if r.OK != c.ok || it.State != c.state || it.Name != "harlo setup" {
				t.Errorf("ok %v, %+v", r.OK, it)
			}
			all := strings.ReplaceAll(shown(r, log.String()), filepath.Dir(m.Home), "")
			if regexp.MustCompile(`(?i)\bhc\b|herdr|0\.1\.\d`).MatchString(all) {
				t.Errorf("names hc:\n%s", all)
			}
			if !c.ok && !strings.Contains(all, "`harlo install` on that machine") {
				t.Errorf("no way to the cause:\n%s", all)
			}
		})
	}
}
