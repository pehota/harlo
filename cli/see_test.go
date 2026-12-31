package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"testing"
	"time"
)

var sampleNow = time.Date(2026, 12, 12, 13, 0, 0, 0, time.UTC)

// zone sets the clock of "this machine" to a fixed offset from UTC.
func zone(t *testing.T, hours int) {
	old := time.Local
	time.Local = time.FixedZone("test", hours*3600)
	t.Cleanup(func() { time.Local = old })
}

func seed(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

// seeWorld is a world with tasks, Requests, an intake, pings, a live lead and a live watcher on this
// machine, in the zone UTC+2.
func seeWorld(t *testing.T) (*world, Config) {
	t.Helper()
	zone(t, 2)
	w := newWorld(t)
	cfg := testCfg
	cfg.DelegationsDir, cfg.IntakeDir = filepath.Join(w.dir, "delegations"), filepath.Join(w.dir, "intake")
	cfg.LeadsSession = "scratch-leads"
	t.Setenv("DELEGATIONS_DIR", cfg.DelegationsDir)
	t.Setenv("INTAKE_DIR", cfg.IntakeDir)
	t.Setenv("HARLO_LEADS_SESSION", cfg.LeadsSession)

	build := filepath.Join(cfg.DelegationsDir, "b-1212-login")
	seed(t, filepath.Join(build, "task.md"), "# b-1212-login Fix the login\n\n"+
		"Status: implement | Now: writing the test | Next: code | Blocked on: - | Updated: 2026-12-12 14:50\n"+
		"Type: build | Iteration: 1/8 | Lead: t-b-1212-login | Ping: board | Created: 2026-12-12 11:55\n"+
		"Repo: /home/fixture/app | Worktree: -\n\n## Plan\n- [x] read\n- [ ] write\n")
	seed(t, filepath.Join(build, "goal.txt"), "goal\n")
	seed(t, filepath.Join(build, "timeline.log"), "2026-12-12T11:55:30+0200\tstatus\tlaunching\t-\n"+
		"2026-12-12T11:56:00+0200\tstarted\tt-b-1212-login\n"+
		"2026-12-12T11:57:00+0200\tstatus\tplan\t-\n"+
		"2026-12-12T14:20:00+0200\tstatus\timplement\t-\n")
	mod := time.Date(2026, 12, 12, 9, 56, 0, 0, time.UTC)
	os.Chtimes(filepath.Join(build, "goal.txt"), mod, mod)
	research := filepath.Join(cfg.DelegationsDir, "r-1212-hosts")
	seed(t, filepath.Join(research, "task.md"), "# r-1212-hosts Compare hosts\n\n"+
		"Status: done | Now: report written | Next: - | Blocked on: - | Updated: 2026-12-12 10:00\n"+
		"Type: research | Iteration: 2/8 | Lead: t-r-1212-hosts | Ping: board | Created: 2026-12-12 09:00\nRepo: - | Worktree: -\n")
	seed(t, filepath.Join(research, "report.md"), "# Hosts\n\nThe second one.\n")
	seed(t, filepath.Join(research, "scorecard.md"), "| agent_seconds | 600 |\n")
	seed(t, filepath.Join(cfg.DelegationsDir, ".pings"),
		"2026-12-12 10:00:05\tr-1212-hosts\tdone: r-1212-hosts read it\n2026-12-12 14:00:00\tb-1212-login\tneed you: which one\n")
	seed(t, filepath.Join(cfg.DelegationsDir, ".pings.seen"), "1\n")
	seed(t, filepath.Join(cfg.IntakeDir, "20261212-143000-1.md"), "Source: cli\nCreated: 2026-12-12 14:30\n\nAdd a dark theme.\n")
	seed(t, filepath.Join(cfg.IntakeDir, "failed", "20261212-120000-1.md"),
		"Source: board\nCreated: 2026-12-12 12:00\nError: no name fits\n\nDo it.\n")

	code := 1
	w.Listed = map[string][]fakeTerm{cfg.LeadsSession: {
		{Address: "t1", Name: "t-b-1212-login", State: "live", Status: "working", Labels: []string{"task=b-1212-login", "role=lead"}},
		{Address: "t2", Name: "delegation-watch", State: "live"},
		{Address: "t3", Name: "intake-1212-theme", State: "exited", ExitCode: &code, Labels: []string{"role=intake"}},
	}}
	w.save()
	return w, cfg
}

func reportJSON(t *testing.T, cfg Config) []byte {
	t.Helper()
	old, oldCommit := version, commit
	version, commit = "1.2.0", "abc1234"
	t.Cleanup(func() { version, commit = old, oldCommit })
	var s session
	s.io(false, "").print(localSnapshot(cfg, sampleNow).report(), "")
	return []byte(s.out.String())
}

// The saved sample notices a change of what another machine reads.
func TestLsSample(t *testing.T) {
	w, cfg := seeWorld(t)
	var got any
	if err := json.Unmarshal([]byte(strings.ReplaceAll(string(reportJSON(t, cfg)), w.dir, "$DIR")), &got); err != nil {
		t.Fatal(err)
	}
	pretty, _ := json.MarshalIndent(got, "", "  ")
	sample := filepath.Join("testdata", "ls.json")
	if os.Getenv("UPDATE_SAMPLE") != "" {
		seed(t, sample, string(pretty)+"\n")
	}
	want, err := os.ReadFile(sample)
	if err != nil {
		t.Fatal(err)
	}
	if string(pretty)+"\n" != string(want) {
		t.Errorf("`harlo task ls --json` differs from %s.\nIf a harlo on another machine could no longer read it, raise `compatibility` in version.go (machines.md §6).\nThen save the new sample: UPDATE_SAMPLE=1 go test -run TestLsSample\n\ngot:\n%s", sample, pretty)
	}
}

func TestLsIsReadInTheReadersTime(t *testing.T) {
	_, cfg := seeWorld(t)
	out := reportJSON(t, cfg)
	zone(t, 5)
	extra := strings.Replace(string(out), `{"version"`, `{"a_later_field":{"x":1},"version"`, 1)
	v, s, err := decodeLs([]byte(extra))
	if err != nil || v.Version != "1.2.0" || v.Compatibility != compatibility {
		t.Fatalf("%+v %v", v, err)
	}
	i := slices.IndexFunc(s.Tasks, func(t TaskInfo) bool { return t.Row.ID == "b-1212-login" })
	login := s.Tasks[i]
	got := []string{login.Row.Updated, login.Created, login.GoalMod.Format("15:04"), s.Pings[1].Time, s.Requests[0].Created, s.Failed[0].Created}
	want := []string{"2026-12-12 17:50", "2026-12-12 14:55", "14:56", "2026-12-12 17:00:00", "2026-12-12 17:30", "2026-12-12 15:00"}
	if !slices.Equal(got, want) {
		t.Errorf("stamps %q, want %q", got, want)
	}
	if login.Plan != (planProgress{Done: 1, Total: 2}) || s.Seen != 1 || s.WatcherLive == nil || !*s.WatcherLive ||
		len(s.Intakes) != 1 || s.Requests[0].Content == "" || len(s.Errors) != 0 {
		t.Errorf("%+v", s)
	}
	cards := buildBoard(s.buildInput(sampleNow, "big-mac"), cfg)
	if c := cards[ColDoing][0]; c.ID != "b-1212-login" || c.View.Path != "big-mac/t-b-1212-login" || !c.LeadLive || c.AgeMin != 10 || c.View.AgeText != "40m (3h04)" {
		t.Errorf("card %+v", c)
	}
}

// An older harlo sends no started and no status_since: its cards show only what is known.
func TestLsOfAnOlderHarloShowsOnlyWhatIsKnown(t *testing.T) {
	_, cfg := seeWorld(t)
	out := regexp.MustCompile(`"(started|status_since)":"[^"]*",`).ReplaceAllString(string(reportJSON(t, cfg)), "")
	_, s, err := decodeLs([]byte(out))
	if err != nil || strings.Contains(out, "status_since") {
		t.Fatal(err, out)
	}
	cards := buildBoard(s.buildInput(sampleNow, "big-mac"), cfg)
	going, done := cards[ColDoing][0], cards[ColDone][1]
	if going.View.AgeText != "" || going.Times != (taskTimes{ageUnknown, 185, ageUnknown, ageUnknown}) {
		t.Errorf("going %q %+v", going.View.AgeText, going.Times)
	}
	if done.View.AgeText != "1h00" || done.Times != (taskTimes{ageUnknown, 60, ageUnknown, 10}) {
		t.Errorf("done %q %+v", done.View.AgeText, done.Times)
	}
}

func TestAStampThatCannotBeReadStays(t *testing.T) {
	s := snapshot{Tasks: []TaskInfo{{Row: TaskRow{Updated: "yesterday"}}}, Pings: []Ping{{Text: "bare"}}}
	for _, got := range []snapshot{s.restamp(withOffset), s.restamp(toLocal)} {
		if got.Tasks[0].Row.Updated != "yesterday" || got.Tasks[0].Created != "" || got.Pings[0].Time != "" {
			t.Errorf("%+v", got)
		}
	}
}

func TestReportsThatCannotBeRead(t *testing.T) {
	for out, incompatibleOne := range map[string]bool{
		`{"version":"3.0.0","compatibility":3,"tasks":"another shape"}`: true,
		`{"version":"1.0.0","compatibility":1,"tasks":"another shape"}`: true,
		`usage: harlo`: false,
		`{}`:           false,
		`{"version":"2.0.0","compatibility":2,"tasks":"another shape"}`: false,
	} {
		_, _, err := decodeLs([]byte(out))
		if err == nil || errors.Is(err, errIncompatible) != incompatibleOne {
			t.Errorf("%s: %v", out, err)
		}
		if !incompatibleOne && !strings.Contains(err.Error(), "cannot read the report") {
			t.Errorf("%s: %v", out, err)
		}
	}
}

func TestLsNamesWhatCannotBeReadInWords(t *testing.T) {
	for stderr, says := range map[string]string{
		`{"error":{"kind":"x","message":"no holder answers"}}`: "no holder answers",
		`{"error":{"kind":"x","message":"hc core is gone"}}`:   setupBroken,
		`{"weird":{}}`: setupBroken,
	} {
		w, cfg := seeWorld(t)
		w.Broken = stderr
		w.save()
		s := localSnapshot(cfg, sampleNow).report()
		want := []string{"cannot read the live leads: " + says, "cannot read the intakes: " + says}
		if !slices.Equal(s.Errors, want) || s.WatcherLive != nil {
			t.Errorf("%s: %q watcher %v", stderr, s.Errors, s.WatcherLive)
		}
		if len(s.Tasks) != 2 {
			t.Errorf("the tasks still count: %v", s.Tasks)
		}
		// Without the leads every card would look abandoned, so the read as a whole failed.
		var piped, person session
		if code := listTasks(piped.io(false, ""), cfg, ""); code != 1 || piped.out.String() != "" ||
			piped.err.String() != "harlo: "+want[0]+"\n" {
			t.Errorf("%d %q %q", code, piped.out.String(), piped.err.String())
		}
		if code := listTasks(person.io(true, ""), cfg, ""); code != 1 || person.err.String() != "harlo: "+want[0]+"\n" {
			t.Errorf("%d %q", code, person.err.String())
		}
	}
}

func TestLsSaysWhetherTheMachineNeedsAnUpdate(t *testing.T) {
	for has, want := range map[string]bool{"": false, "hc 0.0.1": true, "hc 99.0.0": false} {
		w, cfg := seeWorld(t)
		w.Version = has
		w.save()
		if got := localSnapshot(cfg, sampleNow).NeedsUpdate; got != want {
			t.Errorf("%q: %v", has, got)
		}
		for _, line := range strings.Split(strings.TrimSpace(w.log()), "\n") {
			if f := strings.Fields(line); f[2] != "ls" && f[2] != "--version" {
				t.Errorf("a read asks only: %s", line)
			}
		}
	}
}

func TestLsForAPerson(t *testing.T) {
	_, cfg := seeWorld(t)
	var s session
	snap := localSnapshot(cfg, sampleNow)
	writeList(s.io(true, ""), snap, cfg, snap.buildInput(sampleNow, "mbp"))
	for _, want := range []string{"watcher: live", "Doing\n  b-1212-login  implement  40m (3h04)  Fix the login  ▶ writing",
		"r-1212-hosts  done", "Add a dark theme.", "intake failed"} {
		if !strings.Contains(s.out.String(), want) {
			t.Errorf("missing %q in:\n%s", want, s.out.String())
		}
	}
}

func TestShowSendsWhatTheSummaryNeeds(t *testing.T) {
	_, cfg := seeWorld(t)
	var s session
	if code := showTask(s.io(false, ""), cfg, commandLine{Operand: "r-1212-hosts"}); code != 0 {
		t.Fatal(code, s.err.String())
	}
	r, err := decodeShow([]byte(s.out.String()))
	if err != nil {
		t.Fatal(err)
	}
	local, err := loadSummaryInput(cfg, Card{ID: "r-1212-hosts"})
	if err != nil {
		t.Fatal(err)
	}
	a, _ := json.Marshal(local)
	b, _ := json.Marshal(r.SummaryInput)
	if string(a) != string(b) || r.ID != "r-1212-hosts" || r.Report != "# Hosts\n\nThe second one.\n" ||
		r.DonePing != "read it" || r.Iter != "2/8" || !strings.Contains(r.TaskMD, "Compare hosts") {
		t.Errorf("%+v", r)
	}
}

func TestShowOfNoTask(t *testing.T) {
	_, cfg := seeWorld(t)
	var s session
	if code := showTask(s.io(false, ""), cfg, commandLine{Operand: "b-none"}); code != 1 || !strings.Contains(s.err.String(), "no task b-none") {
		t.Error(code, s.err.String())
	}
	for _, id := range []string{"..", "a/b", "../x", ".", ""} {
		var s session
		if code := see(s.io(false, ""), commandLine{Command: "task show", Operand: id}); code != 1 || !strings.Contains(s.err.String(), "not a task id") {
			t.Error(id, code, s.err.String())
		}
	}
}

func TestPingsSeenCommand(t *testing.T) {
	_, cfg := seeWorld(t)
	var s session
	if code := pingsSeen(s.io(false, ""), cfg, 7, ""); code != 0 || strings.TrimSpace(s.out.String()) != `{"seen":2}` {
		t.Error(code, s.out.String(), s.err.String())
	}
}

// The watcher passes its environment on to the leads, so it must not inherit the mark of a remote call.
func TestWatcherStartedForAnotherMachineIsNotToldSo(t *testing.T) {
	dir := t.TempDir()
	writeExe(t, filepath.Join(dir, "hc"), `#!/bin/sh
case "$1" in
get) [ -f "$SEEN/mark" ] && echo '{"state":"live"}' || exit 1 ;;
run) echo "${HARLO_ELSEWHERE-not set}" > "$SEEN/mark" ;;
esac
`)
	t.Setenv("SEEN", dir)
	t.Setenv("HOME", dir)
	t.Setenv("PATH", dir+":"+os.Getenv("PATH"))
	t.Setenv("DELEGATIONS_DIR", filepath.Join(dir, "d"))
	t.Setenv("INTAKE_DIR", filepath.Join(dir, "i"))
	t.Setenv("HARLO_LEADS_SESSION", "scratch-leads")
	t.Setenv("HARLO_ELSEWHERE", "1")
	var s session
	code := see(s.io(false, ""), commandLine{Command: "watcher start"})
	if code != 0 || strings.TrimSpace(s.out.String()) != `{"watcher_live":true}` {
		t.Fatal(code, s.out.String(), s.err.String())
	}
	if mark, err := os.ReadFile(filepath.Join(dir, "mark")); err != nil || string(mark) != "not set\n" {
		t.Errorf("%v: %q", err, mark)
	}
}

// standIn is a harlo on another machine that logs its arguments and answers from files in its HOME.
const standIn = `#!/bin/sh
echo "$*" >> "$HOME/asked"
[ -f "$HOME/out" ] && cat "$HOME/out"
[ -f "$HOME/err" ] && cat "$HOME/err" >&2
[ -f "$HOME/exit" ] && exit "$(cat "$HOME/exit")"
exit 0
`

func TestCommandsForAnotherMachine(t *testing.T) {
	_, cfg := seeWorld(t)
	out := string(reportJSON(t, cfg))
	for _, c := range []struct {
		name, out, err, exit string
		json                 bool
		code                 int
		says                 string
	}{
		{name: "piped passes through", out: out, json: true, says: out},
		{name: "text", out: out, says: "b-1212-login  implement"},
		{name: "its own code", err: "harlo: cannot find the skills\n", exit: "1", code: 1, says: "vps: cannot find the skills"},
		{name: "no raw cause", err: `harlo: {"error":{"message":"disk full"}}`, exit: "1", code: 1, says: "vps: disk full"},
		{name: "older harlo", err: "usage: harlo board\n", exit: "2", code: 5, says: "older"},
		{name: "incompatible", out: `{"version":"1.0.0","compatibility":1}`, code: 5, says: "incompatible"},
	} {
		t.Run(c.name, func(t *testing.T) {
			w := newWorld(t)
			m := w.addMachine("vps")
			installHarlo(t, m.Home, standIn)
			for file, content := range map[string]string{"out": c.out, "err": c.err, "exit": c.exit} {
				if content != "" {
					seed(t, filepath.Join(m.Home, file), content)
				}
			}
			var s session
			code := listTasks(s.io(!c.json, ""), cfg, "vps")
			said := s.out.String() + s.err.String()
			if code != c.code || !strings.Contains(said, c.says) {
				t.Errorf("code %d: %s", code, said)
			}
			if asked, _ := os.ReadFile(filepath.Join(m.Home, "asked")); string(asked) != "task ls --json\n" {
				t.Errorf("asked %q", asked)
			}
		})
	}
}

func TestTheSmallerCommandsRunThere(t *testing.T) {
	_, cfg := seeWorld(t)
	for _, c := range []struct {
		asked, out, says string
		run              func(c console) int
	}{
		{"pings seen 3 --json", `{"seen":2}`, "pings seen: 2", func(c console) int { return pingsSeen(c, cfg, 3, "vps") }},
		{"watcher start --json", `{"watcher_live":true}`, "the watcher is live", func(c console) int { return watcherStart(c, cfg, "vps") }},
		{"task show b-x --json", `{"version":"1","compatibility":2,"task_md":"# b-x\n","report":"found\n"}`, "# b-x\n\n---- report.md ----\n\nfound\n",
			func(c console) int { return showTask(c, cfg, commandLine{Operand: "b-x", Machine: "vps"}) }},
	} {
		w := newWorld(t)
		m := w.addMachine("vps")
		installHarlo(t, m.Home, standIn)
		seed(t, filepath.Join(m.Home, "out"), c.out)
		var s session
		code := c.run(s.io(true, ""))
		asked, _ := os.ReadFile(filepath.Join(m.Home, "asked"))
		if code != 0 || !strings.Contains(s.out.String(), c.says) || string(asked) != c.asked+"\n" {
			t.Errorf("%s: code %d asked %q: %s %s", c.asked, code, asked, s.out.String(), s.err.String())
		}
	}
	// No harlo there, and no such machine.
	w := newWorld(t)
	w.addMachine("vps")
	for machine, code := range map[string]int{"vps": 5, "gone": 3} {
		var s session
		if got := pingsSeen(s.io(true, ""), cfg, 1, machine); got != code {
			t.Errorf("%s: %d %s", machine, got, s.err.String())
		}
	}
}

func TestAttachHere(t *testing.T) {
	w, cfg := seeWorld(t)
	var s session
	if err := (&chat{cfg: cfg, id: "b-1212-login", console: s.io(true, "")}).Run(); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(w.log(), "[scratch-leads] hc attach t-b-1212-login") {
		t.Error(w.log())
	}
	err := (&chat{cfg: cfg, id: "r-1212-hosts", console: s.io(true, "")}).Run()
	if err == nil || err.Error() != "r-1212-hosts has no live lead" {
		t.Error(err)
	}
}

// After a handoff both leads can be live: the chat that opens is the one of the lead `Lead:` names.
func TestTheLeadOfTheTaskFileIsOpened(t *testing.T) {
	const id = "b-1212-login"
	lead := func(name string) fakeTerm {
		return fakeTerm{Name: name, State: "live", Labels: []string{"task=" + id, "role=lead"}}
	}
	older, named, gone := lead("t-"+id+"-old"), lead("t-"+id), lead("t-"+id)
	gone.State = "exited"
	for _, c := range []struct {
		name            string
		leads, defaults []fakeTerm
		session, opened string
	}{
		{"the old lead first", []fakeTerm{older, named}, nil, "scratch-leads", named.Name},
		{"the new lead first", []fakeTerm{named, older}, nil, "scratch-leads", named.Name},
		{"the old lead in the other session", []fakeTerm{older}, []fakeTerm{named}, "default", named.Name},
		{"the named lead is over", []fakeTerm{gone, older}, nil, "scratch-leads", older.Name},
		{"the named lead is not there", []fakeTerm{older}, nil, "scratch-leads", older.Name},
	} {
		t.Run(c.name, func(t *testing.T) {
			w, cfg := seeWorld(t)
			w.Listed = map[string][]fakeTerm{cfg.LeadsSession: c.leads, "default": c.defaults}
			w.save()
			var s session
			if err := (&chat{cfg: cfg, id: id, console: s.io(true, "")}).Run(); err != nil {
				t.Fatal(err)
			}
			if !strings.HasSuffix(strings.TrimSpace(w.log()), "["+c.session+"] hc attach "+c.opened) {
				t.Errorf("the command: %s", w.log())
			}
			board := leadCmd(cfg, Card{ID: id})().(leadMsg)
			if !board.found || board.lead.Name != c.opened || board.lead.Session != c.session {
				t.Errorf("the board: %+v", board)
			}
		})
	}
}

func TestAttachOnAnotherMachine(t *testing.T) {
	for _, c := range []struct {
		name, script string
		detach       bool
		code         int
		says         string
	}{
		{name: "detached", script: standIn, detach: true},
		{name: "ended", script: standIn},
		{name: "no live lead", script: "#!/bin/sh\necho 'harlo: b-x has no live lead' >&2\nexit 1\n", code: 1, says: "vps: b-x has no live lead"},
		{name: "older harlo", script: "#!/bin/sh\necho usage >&2\nexit 2\n", code: 5, says: "older"},
		{name: "no harlo", code: 5, says: "not installed"},
	} {
		t.Run(c.name, func(t *testing.T) {
			w := newWorld(t)
			m := w.addMachine("vps")
			if c.script != "" {
				installHarlo(t, m.Home, c.script)
			}
			w.Detach = c.detach
			w.save()
			var s session
			cons := s.io(true, "")
			code := 0
			if err := (&chat{machine: "vps", id: "b-x", console: cons}).Run(); err != nil {
				code = cons.fail(err)
			}
			if code != c.code || !strings.Contains(s.err.String(), c.says) {
				t.Errorf("code %d: %s\n%s", code, s.err.String(), w.log())
			}
			if !strings.Contains(w.log(), "harlo lead attach b-x") {
				t.Error(w.log())
			}
			w.load()
			if len(w.Terminals) != 0 || len(w.Runs) != 0 {
				t.Errorf("left there: %v %v", w.Terminals, w.Runs)
			}
		})
	}
}

func TestEachAttachHasItsOwnName(t *testing.T) {
	valid := regexp.MustCompile(`^[a-z0-9_-]{1,32}$`)
	id := "b-1229-A.very long task id with more"
	one, two := chatName(id), chatName(id)
	if !valid.MatchString(one) || !valid.MatchString(two) || one == two {
		t.Error(one, two)
	}
}

func TestParseTheNewCommands(t *testing.T) {
	for args, want := range map[string]commandLine{
		"task ls --machine m":         {Command: "task ls", Machine: "m"},
		"task show b-1 --json":        {Command: "task show", Operand: "b-1"},
		"lead attach --machine m b-1": {Command: "lead attach", Machine: "m", Operand: "b-1"},
		"pings seen 4":                {Command: "pings seen", Operand: "4"},
		"watcher start":               {Command: "watcher start"},
	} {
		got, err := parseArgs(strings.Fields(args))
		if err != nil || got.Command != want.Command || got.Operand != want.Operand || got.Machine != want.Machine {
			t.Errorf("%s: %+v %v", args, got, err)
		}
	}
	for _, args := range []string{"task show", "lead attach b-1 --json", "pings seen", "pings", "watcher stop", "task ls extra"} {
		if _, err := parseArgs(strings.Fields(args)); err == nil {
			t.Errorf("%s: accepted", args)
		}
	}
}

// An older harlo on another machine counts no started steps: its plan bar shows the finished ones only.
func TestLsPlanOfAnOlderHarloHasNoStartedSteps(t *testing.T) {
	out := fmt.Sprintf(`{"version":"1.0.0","compatibility":%d,"tasks":[{"plan":{"done":1,"total":3}}]}`, compatibility)
	_, s, err := decodeLs([]byte(out))
	if err != nil || len(s.Tasks) != 1 {
		t.Fatalf("%+v %v", s.Tasks, err)
	}
	row := cardLines(CardView{State: working, Plan: s.Tasks[0].Plan}, 30, false)[3]
	if row.Text != "  ▰▱▱ 1/3" || row.Faint != (runeSpan{}) {
		t.Errorf("row = %q, faint %+v", row.Text, row.Faint)
	}
}
