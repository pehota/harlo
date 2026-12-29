package main

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

// run executes a command and every command of the batches it gives, and returns the messages.
func runAll(cmd tea.Cmd) []tea.Msg {
	if cmd == nil {
		return nil
	}
	msg := cmd()
	if batch, ok := msg.(tea.BatchMsg); ok {
		var out []tea.Msg
		for _, c := range batch {
			out = append(out, runAll(c)...)
		}
		return out
	}
	return []tea.Msg{msg}
}

func pinged(times ...string) snapshot {
	s := tasksThere(task("c", "implement", "2026-12-12 14:00"))
	for _, at := range times {
		s.Pings = append(s.Pings, Ping{Time: "2026-12-12 " + at, ID: "c", Text: "ping " + at})
	}
	return s
}

func TestPingsOfAllMachines(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	m, ring := send(m, loadedMsg{input: m.local, pings: []Ping{{Time: "2026-12-12 14:00:00", ID: "a", Text: "here"}}, at: testNow})
	if ring == nil || m.popup == nil || m.popup.kind != popupPings {
		t.Fatal("a local ping rings and opens the popup")
	}
	m, ring = send(m, answered("big-mac", pinged("13:00:00", "14:30:00")))
	if !slices.ContainsFunc(runAll(ring), isBell) {
		t.Error("a new remote ping rings")
	}
	var lines []string
	for _, p := range m.unseenAll() {
		lines = append(lines, p.line())
	}
	want := []string{"big-mac/c · ping 14:30:00", "a · here", "big-mac/c · ping 13:00:00"}
	if !slices.Equal(lines, want) {
		t.Errorf("%q", lines)
	}
	if !strings.Contains(m.footer(), "3 unseen pings") {
		t.Error(m.footer())
	}
	m, ring = send(m, answered("big-mac", pinged("13:00:00", "14:30:00")))
	if slices.ContainsFunc(runAll(ring), isBell) {
		t.Error("the same pings ring once")
	}
}

func isBell(msg tea.Msg) bool {
	raw, ok := msg.(tea.RawMsg)
	return ok && raw.Msg == "\a"
}

// markWorld is a world with one machine whose harlo answers `pings seen`, and a board that shows its pings.
func markWorld(t *testing.T, script string) (model, *fakeMachine) {
	t.Helper()
	w := newWorld(t)
	there := w.addMachine("vps")
	installHarlo(t, there.Home, script)
	cfg := testCfg
	cfg.DelegationsDir = t.TempDir()
	m := newModel(cfg, "laptop")
	m, _ = send(m, listed(testNow, hcMachine{ID: "id-vps", Name: "vps", State: "connected"}))
	m, _ = send(m, answered("vps", pinged("13:00:00", "14:30:00")))
	return m, there
}

func TestClosingThePingsMarksTheShownCountOnItsMachine(t *testing.T) {
	m, there := markWorld(t, standIn)
	seed(t, filepath.Join(there.Home, "out"), `{"seen":2}`)
	m, cmd := press(m, "esc")
	// a ping that arrives before the mark is made is not marked with it
	m, _ = send(m, answered("vps", pinged("13:00:00", "14:30:00", "14:40:00")))
	msgs := runAll(cmd)
	asked, _ := os.ReadFile(filepath.Join(there.Home, "asked"))
	if string(asked) != "pings seen 2 --json\n" || len(msgs) != 1 {
		t.Fatalf("asked %q, %v", asked, msgs)
	}
	m, _ = send(m, msgs[0])
	if len(m.unseenAll()) != 1 {
		t.Errorf("unseen %v", m.unseenAll())
	}
}

func TestPingsSeenOnAnotherBoardCloseThePopup(t *testing.T) {
	m, _ := markWorld(t, standIn)
	s := pinged("13:00:00", "14:30:00")
	s.Seen = 2
	if m, _ = send(m, answered("vps", s)); m.popup != nil {
		t.Errorf("nothing is left to show: %+v", m.popup)
	}
}

func TestAFailedMarkShowsAnErrorAndThePingStaysUnseen(t *testing.T) {
	m, _ := markWorld(t, "#!/bin/sh\necho 'harlo: disk full' >&2\nexit 1\n")
	m, cmd := press(m, "esc")
	m, _ = send(m, runAll(cmd)[0])
	if m.actErr != "cannot mark the pings seen on vps: disk full" || len(m.unseenAll()) != 2 {
		t.Errorf("%q %v", m.actErr, m.unseenAll())
	}
	m, _ = send(m, answered("vps", pinged("13:00:00", "14:30:00")))
	if m.popup != nil {
		t.Error("the closed pings do not open the popup again by themselves")
	}
	m, _ = send(m, answered("vps", pinged("13:00:00", "14:30:00", "14:40:00")))
	if m.popup == nil {
		t.Error("a new ping does")
	}
}

func TestEnterOnAPingOfAHiddenMachineShowsAll(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	m.filter = thisMachine
	s := pinged("13:00:00")
	m, _ = send(m, answered("big-mac", s))
	if m.popup == nil {
		t.Fatal("pings of hidden machines still show")
	}
	m, cmd := press(m, "enter")
	c, _ := m.selected()
	if m.filter != "" || c.address() != "id-big-mac/c" || cmd == nil {
		t.Errorf("filter %q, card %s", m.filter, c.address())
	}
}

func TestTheMachinePopupFilters(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"), onList("small-mack", "unreachable"))
	s := tasksThere(task("c", "implement", "2026-12-12 14:00"), task("p", "paused", "2026-12-12 14:00"))
	m, _ = send(m, answered("big-mac", s))
	m, _ = press(m, "m")
	view := ansi.Strip(m.popupView(m.popup))
	for _, want := range []string{"Machines", "▸ all          4 tasks · 1 needs you", "laptop       2 tasks · 0 need you",
		"big-mac      2 tasks · 1 needs you", "○ small-mack   unreachable", "j/k choose · Enter show · esc close"} {
		if !strings.Contains(view, want) {
			t.Errorf("missing %q in\n%s", want, view)
		}
	}
	m, _ = press(m, "j", "j", "enter")
	if m.popup != nil || m.filter != "id-big-mac" {
		t.Fatalf("filter %q", m.filter)
	}
	got := append(addresses(m.cols[ColDoing]), addresses(m.cols[ColNeeds])...)
	if !slices.Equal(got, []string{"id-big-mac/c", "id-big-mac/p"}) {
		t.Errorf("%v", got)
	}
	rows := strings.Split(frame(m), "\n")
	if rows[0] != "Showing big-mac · m to change" || len(rows) != m.height {
		t.Errorf("%d rows, top %q", len(rows), rows[0])
	}
	if !strings.Contains(frame(m), "○ small-mack: unreachable") {
		t.Error("the line of a hidden machine still shows")
	}
	m, _ = press(m, "m", "k", "enter")
	if m.filter != thisMachine || len(addresses(m.cols[ColDoing])) != 1 {
		t.Errorf("filter %q: %v", m.filter, addresses(m.cols[ColDoing]))
	}
	m, _ = press(m, "m", "esc")
	if m.popup != nil || m.filter != thisMachine {
		t.Error("esc changes nothing")
	}
	// a chosen machine that leaves the list: back to all
	m.filter = "id-big-mac"
	m, _ = send(m, listed(testNow, onList("small-mack", "unreachable")))
	if m.filter != "" {
		t.Errorf("filter %q", m.filter)
	}
}

func ownArgs(c tea.ExecCommand) []string { return c.(*ownCommand).args }

func TestUpdateAndLoginActOnTheLinesMachine(t *testing.T) {
	builtAs(t, "1.3.0", "1481a49")
	for _, c := range []struct {
		name, key string
		msg       tea.Msg
		args      string
		here      bool
	}{
		{name: "older", key: "u", msg: remoteReadMsg{id: "id-vps", version: versionInfo{Version: "1.2.0", Compatibility: 1}, snap: tasksThere()}, args: "update --machine vps"},
		{name: "not installed", key: "u", msg: readFailed("vps", &remoteError{Kind: notInstalled}), args: "install --machine vps"},
		{name: "not built", key: "u", msg: readFailed("vps", &remoteError{Kind: notBuilt}), args: "update --machine vps"},
		{name: "this is older", key: "u", msg: remoteReadMsg{id: "id-vps", version: versionInfo{Version: "1.4.0", Compatibility: 1}, snap: tasksThere()}, args: "update", here: true},
		{name: "claude", key: "a", msg: claudeMsg{id: "id-vps", state: loggedOut}, args: "machine login vps"},
	} {
		t.Run(c.name, func(t *testing.T) {
			m := fleetModel(t, onList("vps", "connected"))
			m, _ = send(m, c.msg)
			target, ok := m.targets(c.key)
			if !ok || len(target) != 1 {
				t.Fatalf("targets %v", target)
			}
			if got := strings.Join(m.ownArgsFor(c.key, target[0]), " "); got != c.args {
				t.Errorf("%q", got)
			}
			m, cmd := press(m, c.key)
			if cmd == nil || m.popup != nil {
				t.Fatal("one line: it runs at once")
			}
			m.remote("id-vps").loading = false
			m, cmd = send(m, ownDoneMsg{key: c.key, id: "id-vps", here: c.here})
			if !m.remote("id-vps").loading || cmd == nil {
				t.Error("the machine is read at once")
			}
			if c.here != strings.Contains(m.footer(), "open the board again") {
				t.Errorf("footer %q", m.footer())
			}
		})
	}
}

func TestUpdateOfTwoThatCannotTalkTakesTheOlderSide(t *testing.T) {
	for _, c := range []struct {
		name, version, ran string
		here               bool
	}{
		{name: "this is older", version: `echo '{"behind":"this machine"}'`,
			ran: "This machine is behind: updating it first.\nran update\n", here: true},
		{name: "that is older", version: `echo '{"behind":"vps"}'`, ran: "ran update --machine vps\n"},
		{name: "not told", version: "exit 3", ran: "ran update --machine vps\n"},
	} {
		t.Run(c.name, func(t *testing.T) {
			dir := t.TempDir()
			writeExe(t, filepath.Join(dir, "harlo"), "#!/bin/sh\nif [ \"$*\" = 'version --machine vps --json' ]; then "+c.version+"; else echo \"ran $*\"; fi\n")
			old := ownBinary
			ownBinary = func() (string, error) { return filepath.Join(dir, "harlo"), nil }
			t.Cleanup(func() { ownBinary = old })
			m := fleetModel(t, onList("vps", "connected"))
			m, _ = send(m, readFailed("vps", &remoteError{Kind: needsUpdate}))
			own := m.ownCommandFor("u", "id-vps")
			seed(t, filepath.Join(dir, "typed"), "\n")
			in, err := os.Open(filepath.Join(dir, "typed"))
			if err != nil {
				t.Fatal(err)
			}
			defer in.Close()
			var out bytes.Buffer
			own.SetStdin(in)
			own.SetStdout(&out)
			own.SetStderr(&out)
			if err := own.Run(); err != nil {
				t.Fatal(err)
			}
			if got := out.String(); got != c.ran+"\nPress Enter to return to the board." || own.updatesHere() != c.here {
				t.Errorf("here %v: %q", own.updatesHere(), got)
			}
		})
	}
}

func TestSeveralLinesAskWhichMachine(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "unreachable"), onList("vps", "needs_login"))
	m, cmd := press(m, "a")
	if cmd != nil || m.popup == nil || m.popup.kind != popupPick {
		t.Fatal("a popup to pick")
	}
	view := ansi.Strip(m.popupView(m.popup))
	for _, want := range []string{"Log in to which machine?", "▸ big-mac", "  vps"} {
		if !strings.Contains(view, want) {
			t.Errorf("missing %q in\n%s", want, view)
		}
	}
	m, cmd = press(m, "j", "enter")
	if cmd == nil || m.popup != nil {
		t.Error("Enter runs it")
	}
	m, _ = press(m, "u")
	if m.actErr != "no machine needs u" {
		t.Errorf("%q", m.actErr)
	}
}

func TestTheOwnCommandWaitsForEnter(t *testing.T) {
	dir := t.TempDir()
	writeExe(t, filepath.Join(dir, "harlo"), "#!/bin/sh\necho \"ran $*\"\nexit 3\n")
	old := ownBinary
	ownBinary = func() (string, error) { return filepath.Join(dir, "harlo"), nil }
	t.Cleanup(func() { ownBinary = old })
	var out bytes.Buffer
	seed(t, filepath.Join(dir, "typed"), "\nrest")
	in, err := os.Open(filepath.Join(dir, "typed"))
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	c := &ownCommand{args: []string{"update", "--machine", "vps"}}
	c.SetStdin(in)
	c.SetStdout(&out)
	c.SetStderr(&out)
	err = c.Run()
	left, _ := io.ReadAll(in)
	if err == nil || out.String() != "ran update --machine vps\n\nPress Enter to return to the board." || string(left) != "rest" {
		t.Errorf("%v %q, left %q", err, out.String(), left)
	}
}

func TestAWatcherIsStartedThereOnceAndNotHammered(t *testing.T) {
	m := fleetModel(t, onList("vps", "connected"))
	for phase, wants := range map[string]bool{"pr": true, "queued": true, "implement": false} {
		s := tasksThere(task("c", phase, "2026-12-12 14:00"))
		s.WatcherLive = boolp(false)
		m.remote("id-vps").watching = false
		m, _ = send(m, answered("vps", s))
		if m.remote("id-vps").watching != wants {
			t.Errorf("%s: %v", phase, !wants)
		}
	}
	s := tasksThere(task("c", "pr", "2026-12-12 14:00"))
	s.WatcherLive = nil
	r := m.remote("id-vps")
	r.watching = false
	m, _ = send(m, answered("vps", s))
	if r.watching {
		t.Error("unknown is not dead")
	}
	s.WatcherLive = boolp(false)
	m, _ = send(m, answered("vps", s))
	m, _ = send(m, watchedMsg{id: "id-vps", err: errors.New("no disk"), at: testNow})
	if got := m.machineLines()[0].plain(); got != "vps: cannot start the watcher: no disk" {
		t.Errorf("%q", got)
	}
	m, _ = send(m, answered("vps", s))
	if r.watching {
		t.Error("not again at once")
	}
	later := answered("vps", s)
	later.at = testNow.Add(watchRetry)
	m, _ = send(m, later)
	if !r.watching {
		t.Error("again after a while")
	}
}

func TestClaudeIsAskedWhenAMachineBecomesReadable(t *testing.T) {
	m := fleetModel(t, onList("vps", "connected"))
	r := m.remote("id-vps")
	m, _ = send(m, answered("vps", tasksThere()))
	if !r.claudeAsked {
		t.Fatal("not asked")
	}
	m, _ = send(m, claudeMsg{id: "id-vps", state: loggedOut})
	m, cmd := send(m, answered("vps", tasksThere()))
	if cmd != nil {
		t.Error("not on each refresh")
	}
	m, _ = send(m, ownDoneMsg{key: "a", id: "id-vps"})
	if r.claudeAsked {
		t.Error("asked again after a")
	}
}

// onVps is a board with a selected card of another machine.
func onVps(t *testing.T, info TaskInfo, lead bool) model {
	t.Helper()
	m := fleetModel(t, onList("vps", "connected"))
	s := tasksThere(info)
	if lead {
		s.Leads = []LiveLead{{Name: info.Row.Lead, HCStatus: "working"}}
	}
	m, _ = send(m, answered("vps", s))
	if !m.follow("id-vps/" + info.Row.ID) {
		t.Fatal("no card")
	}
	return m
}

func TestStepFourKeysOnARemoteCardSayNo(t *testing.T) {
	done := task("a", "done", "2026-12-12 14:00")
	ready := task("a", "pr", "2026-12-12 14:00")
	ready.Row.Now = prApproved
	for key, info := range map[string]TaskInfo{"L": done, "P": done, "M": ready} {
		m := onVps(t, info, false)
		for _, where := range []string{"board", "summary"} {
			if where == "summary" {
				c, _ := m.selected()
				m, _ = send(m, remoteShowMsg{card: c, report: showReport{ID: "a"}})
				if rows := strings.Split(ansi.Strip(m.popupView(m.popup)), "\n"); !strings.Contains(rows[len(rows)-2], "│ o task.md · j/k scroll · esc close") {
					t.Errorf("not offered:\n%s", rows[len(rows)-2])
				}
			}
			next, cmd := press(m, key)
			if cmd != nil || next.confirmMerge != "" || next.running.id != "" || next.actErr != key+" does not work on another machine yet (vps)" {
				t.Errorf("%s on the %s: %q %v", key, where, next.actErr, next.confirmMerge)
			}
		}
	}
}

func TestRemoteRequestAndPausedPopupsOfferNothing(t *testing.T) {
	m := fleetModel(t, onList("vps", "connected"))
	question := task("q", "paused", "2026-12-12 14:00")
	question.Row.Now = "intake question"
	stuck := task("s", "paused", "2026-12-12 14:00")
	stuck.Row.Now, stuck.Row.Next = "can't launch: not trusted", "run: bash accept.sh s"
	s := tasksThere(question, stuck)
	s.Requests = []Request{{Name: "r1.md", Content: "Do it there.\n", Body: "Do it there."}}
	s.Failed = []Request{{Name: "r2.md", Content: "Error: x\n\nBroken.\n"}}
	m, _ = send(m, answered("vps", s))
	open := func(address string, msg tea.Msg) (model, string) {
		t.Helper()
		if !m.follow(address) {
			t.Fatal("no card " + address)
		}
		next, cmd := press(m, "enter")
		if msg != nil {
			if cmd == nil {
				t.Fatal("no read")
			}
			next, _ = send(next, msg)
		}
		if next.popup == nil || next.popup.kind != popupText {
			t.Fatalf("%s: %+v %q", address, next.popup, next.actErr)
		}
		return next, ansi.Strip(next.popupView(next.popup))
	}
	for _, c := range []struct {
		address, says string
		intent        string
		keys          []string
	}{
		{address: "id-vps/r1.md", says: "Do it there.", keys: []string{"x"}},
		{address: "id-vps/failed/r2.md", says: "Broken.", keys: []string{"r", "x"}},
		{address: "id-vps/q", says: "Answering does not work on another machine yet.", intent: "question"},
		{address: "id-vps/s", says: "Fix: on vps: bash accept.sh s", intent: "cantlaunch", keys: []string{"r"}},
	} {
		var msg tea.Msg
		if c.intent != "" {
			card := cardAt(t, m, c.address)
			msg = remoteShowMsg{card: card, intent: c.intent, report: showReport{SummaryInput: SummaryInput{TaskMD: "## Open questions\n\nWhich?\n", Next: card.Task.Row.Next}}}
		}
		next, view := open(c.address, msg)
		if !strings.Contains(view, c.says) {
			t.Errorf("%s: %s", c.address, view)
		}
		for _, not := range []string{"x delete", "r re-queue", "r retry", "press r", "Enter send"} {
			if strings.Contains(view, not) {
				t.Errorf("%s offers %q:\n%s", c.address, not, view)
			}
		}
		for _, k := range c.keys {
			refused, cmd := press(next, k)
			if cmd != nil || refused.actErr != k+" does not work on another machine yet (vps)" {
				t.Errorf("%s %s: %q", c.address, k, refused.actErr)
			}
		}
	}
}

func TestRemoteCardOpensItsChatSummaryAndTaskMD(t *testing.T) {
	m := onVps(t, task("c", "implement", "2026-12-12 14:00"), true)
	next, cmd := press(m, "enter")
	if cmd == nil || next.actErr != "" {
		t.Fatal("Enter opens the chat")
	}
	c, _ := m.selected()
	next, _ = send(m, remoteShowMsg{card: c, report: showReport{ID: "c", SummaryInput: SummaryInput{TaskMD: "# c there\n", Next: "run: x"}}})
	if next.popup == nil || next.popup.kind != popupSummary || !strings.Contains(ansi.Strip(next.popupView(next.popup)), "Next: on vps: x") {
		t.Fatalf("%+v", next.popup)
	}
	next, _ = press(next, "o")
	if next.popup.kind != popupText || next.popup.text != "# c there\n" {
		t.Errorf("%+v", next.popup)
	}
}

func TestActionsOffSayWhy(t *testing.T) {
	for state, says := range map[string]string{"unreachable": "vps is not reachable", "connecting": "vps is reconnecting"} {
		m := onVps(t, task("c", "implement", "2026-12-12 14:00"), true)
		m, _ = send(m, listed(testNow, onList("vps", state)))
		for _, key := range []string{"enter", "i"} {
			next, cmd := press(m, key)
			if cmd != nil || next.popup != nil || next.actErr != says {
				t.Errorf("%s %s: %q", state, key, next.actErr)
			}
		}
	}
}

func TestAFailedIntakeThereShowsItsOutputWithoutHiddenLines(t *testing.T) {
	m := fleetModel(t, onList("vps", "connected"))
	m, _ = send(m, answered("vps", snapshot{Intakes: []IntakeTerm{{ID: "x", ExitCode: 1}}}))
	m.follow("id-vps/intake-x")
	m, cmd := press(m, "enter")
	if cmd == nil {
		t.Fatal("no read")
	}
	m, _ = send(m, remoteShowMsg{card: cardAt(t, m, "id-vps/intake-x"), intent: "intake", report: showReport{Intake: "it broke\nrun hc ls\nbye\n"}})
	if m.popup == nil || m.popup.text != "it broke\nbye\n(some lines are left out)\n" {
		t.Errorf("%+v", m.popup)
	}
	next, cmd := press(m, "x")
	if cmd != nil || next.actErr != "x does not work on another machine yet (vps)" {
		t.Error(next.actErr)
	}
}

func TestShowCarriesTheOutputOfAFinishedIntake(t *testing.T) {
	w, cfg := seeWorld(t)
	w.Runs = map[string]*fakeRun{"t3": {Output: "no name fits\n"}}
	w.save()
	r, err := readShow(cfg, "1212-theme")
	if err != nil || r.Intake != "no name fits\n" || r.ID != "1212-theme" {
		t.Errorf("%+v %v", r, err)
	}
}

func TestAnAnswerSentToATaskThereIsNotTakenFromThisMachine(t *testing.T) {
	m := fleetModel(t, onList("vps", "connected"))
	m.cfg.IntakeDir = t.TempDir()
	seed(t, filepath.Join(m.cfg.IntakeDir, "sent", "20261212-100000-1.md"), "Id: q\nAnswer: yes\n\nthe local answer\n")
	c := Card{Kind: cardTask, ID: "q", Machine: "id-vps", Answered: "answer"}
	m, _ = send(m, remoteShowMsg{card: c, intent: "answered", report: showReport{SummaryInput: SummaryInput{TaskMD: "## Open questions\n\nWhich?\n"}}})
	if m.popup == nil || !strings.Contains(m.popup.text, "(being processed)") || strings.Contains(m.popup.text, "local answer") {
		t.Errorf("%+v", m.popup)
	}
}
