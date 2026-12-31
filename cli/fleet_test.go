package main

import (
	"errors"
	"slices"
	"strings"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

func builtAs(t *testing.T, v, c string) {
	t.Helper()
	oldV, oldC := version, commit
	version, commit = v, c
	t.Cleanup(func() { version, commit = oldV, oldC })
}

func send(m model, msg tea.Msg) (model, tea.Cmd) {
	next, cmd := m.Update(msg)
	return next.(model), cmd
}

func onList(name, state string) hcMachine {
	return hcMachine{ID: "id-" + name, Name: name, State: state}
}

// listed is one read of the list: every machine given is on it, in this order.
func listed(at time.Time, machines ...hcMachine) fleetMsg {
	msg := fleetMsg{machines: machines, at: at}
	for _, m := range machines {
		msg.ids = append(msg.ids, m.ID)
	}
	return msg
}

func boolp(b bool) *bool { return &b }

func tasksThere(tasks ...TaskInfo) snapshot {
	return snapshot{Tasks: tasks, WatcherLive: boolp(true)}
}

// answered is a successful read of a machine running the same harlo.
func answered(name string, s snapshot) remoteReadMsg {
	return remoteReadMsg{id: "id-" + name, version: buildVersion(), snap: s, at: testNow}
}

func readFailed(name string, err error) remoteReadMsg {
	return remoteReadMsg{id: "id-" + name, err: err, at: testNow}
}

// localTasks is a read of this machine that has these tasks.
func localTasks(tasks ...TaskInfo) loadedMsg {
	in := BuildInput{Tasks: tasks, Now: testNow, Host: "laptop"}
	return loadedMsg{cols: buildBoard(in, testCfg), input: in, tasks: tasks, at: testNow}
}

func TestAPingOfARemoteTaskOnAFoldedDateOpensIt(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	s := tasksThere(task("c", "landed", "2026-12-11 14:00"), task("d", "landed", "2026-12-12 14:00"))
	s.Pings = []Ping{{Time: "2026-12-12 13:00:00", ID: "c", Text: "done: c"}}
	m, _ = send(m, answered("big-mac", s))
	m, _ = press(m, "enter")
	if c, _ := m.selected(); c.address() != "id-big-mac/c" || m.actErr != "" {
		t.Errorf("card %q, %q", c.address(), m.actErr)
	}
}

func TestAFoldedTaskIsFoundBesideItsIdOnAnotherMachine(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	m, _ = send(m, answered("big-mac", tasksThere(task("c", "landed", "2026-12-12 14:00"))))
	m, _ = send(m, localTasks(task("c", "landed", "2026-12-11 14:00")))
	if got := addresses(m.cols[ColDone]); !slices.Equal(got, []string{"id-big-mac/c"}) {
		t.Fatalf("open date: %v", got)
	}
	found := m.follow("c")
	if c, _ := m.selected(); !found || c.address() != "c" {
		t.Errorf("found %v, card %q", found, c.address())
	}
}

// fleetModel is the board with these machines listed and this machine's two tasks.
func fleetModel(t *testing.T, machines ...hcMachine) model {
	t.Helper()
	builtAs(t, "1.3.0", "1481a49")
	m := newModel(testCfg, "laptop")
	m.width, m.height = 200, 40
	tasks := []TaskInfo{task("a", "implement", "2026-12-12 14:59"), task("b", "verify", "2026-12-12 14:58")}
	in := BuildInput{Tasks: tasks, Live: []LiveLead{{Name: "t-a", HCStatus: "working"}}, Now: testNow, Host: "laptop"}
	m, _ = send(m, loadedMsg{cols: buildBoard(in, testCfg), input: in, tasks: tasks, at: testNow})
	m, _ = send(m, listed(testNow, machines...))
	return m
}

func frame(m model) string { return ansi.Strip(m.View().Content) }

func addresses(cards []Card) []string {
	var out []string
	for _, c := range cards {
		if c.Kind != cardDateHeader {
			out = append(out, c.address())
		}
	}
	return out
}

func cardAt(t *testing.T, m model, address string) Card {
	t.Helper()
	for _, col := range m.cols {
		for _, c := range col {
			if c.address() == address {
				return c
			}
		}
	}
	t.Fatalf("no card %s on the board:\n%s", address, frame(m))
	return Card{}
}

func TestCardsOfAllMachinesShareColumnsSortAndDates(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"), onList("vps", "connected"))
	m, _ = send(m, answered("big-mac", tasksThere(task("a", "implement", "2026-12-12 14:59"), task("c", "implement", "2026-12-12 14:00"),
		task("d", "landed", "2026-12-12 12:00"))))
	m, _ = send(m, answered("vps", tasksThere(task("e", "implement", "2026-12-12 15:00"), task("f", "landed", "2026-12-12 13:00"))))
	// dead leads there are red and come first, then by Updated, ties by id then machine
	if got, want := addresses(m.cols[ColDoing]), []string{"id-vps/e", "id-big-mac/a", "id-big-mac/c", "a"}; !slices.Equal(got, want) {
		t.Errorf("doing = %v, want %v", got, want)
	}
	if got, want := addresses(m.cols[ColDone]), []string{"id-vps/f", "id-big-mac/d"}; !slices.Equal(got, want) {
		t.Errorf("done = %v, want %v", got, want)
	}
	if m.cols[ColDone][0].View.Header != "2026-12-12 (2)" {
		t.Errorf("one date group over all machines: %q", m.cols[ColDone][0].View.Header)
	}
}

func TestRequestsOfAllMachinesAreOrderedByTime(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	in := m.local
	in.Requests = []Request{{Name: "20261212-100000-1.md", Created: "2026-12-12 14:00", Body: "local"}}
	m, _ = send(m, loadedMsg{input: in, at: testNow})
	m, _ = send(m, answered("big-mac", snapshot{Requests: []Request{{Name: "20261212-200000-1.md", Created: "2026-12-12 13:00", Body: "there"}}}))
	want := []string{"id-big-mac/20261212-200000-1.md", "20261212-100000-1.md"}
	if got := addresses(m.cols[ColPlan]); !slices.Equal(got, want) {
		t.Errorf("plan = %v, want %v", got, want)
	}
}

func TestSameIDOnTwoMachinesStaysApart(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	m, _ = send(m, answered("big-mac", tasksThere(task("a", "implement", "2026-12-12 14:00"))))
	if !m.follow("id-big-mac/a") {
		t.Fatal("no card")
	}
	m.syncScroll()
	m, _ = send(m, answered("big-mac", tasksThere(task("a", "verify", "2026-12-12 14:59"))))
	c, _ := m.selected()
	if c.address() != "id-big-mac/a" || c.Col != ColChecking {
		t.Errorf("the selection follows the address: %s in %d", c.address(), c.Col)
	}
	if !m.follow("a") {
		t.Fatal("no local card")
	}
	if c, _ := m.selected(); c.Machine != "" {
		t.Errorf("the local a is another card: %s", c.address())
	}
}

func TestBlockerAndPredecessorStayWithinTheMachine(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	queued := task("q", "queued", "2026-12-12 14:00")
	queued.After, queued.Row.Now = "a", ""
	m, _ = send(m, answered("big-mac", tasksThere(queued, task("a", "verify", "2026-12-12 14:00"))))
	m.follow("id-big-mac/q")
	m, _ = press(m, "b")
	if c, _ := m.selected(); c.address() != "id-big-mac/a" {
		t.Errorf("b jumped to %s", c.address())
	}
}

func TestRowThreeNamesTheMachine(t *testing.T) {
	for _, c := range []struct {
		conn         connState
		width        int
		typ, text    string
		mark, colour string
	}{
		{connOK, 30, "build", "  build · ", "big-mac", "6"},
		{connReconnecting, 30, "build", "  build · ", "↻ big-mac", "3"},
		{connOffline, 30, "build", "  build · ", "○ big-mac", "1"},
		{connOffline, 14, "build", "  build · ", "○ b…", "1"},
		{connOffline, 12, "research", "  res… · ", "○ …", "1"},
	} {
		view := CardView{Title: "T", Type: c.typ, Path: "big-mac/t-x", State: State{3, "▶", "x"}, Machine: "big-mac", Conn: c.conn, Plan: planProgress{Done: 1, Total: 2}}
		lines := cardLines(view, c.width, false)
		row := lines[2]
		if row.Text != c.text || row.Mark != c.mark || row.MarkColour != c.colour {
			t.Errorf("%+v: %q + %q colour %s", c, row.Text, row.Mark, row.MarkColour)
		}
		if runeLen(row.Text+row.Mark) > c.width {
			t.Errorf("%+v: too wide", c)
		}
		for i, l := range lines {
			if (l.Kind == kindDim) != (c.conn == connOffline) && i < 2 {
				t.Errorf("%+v: only an offline card is dim: row %d %+v", c, i+1, l)
			}
		}
		if !strings.Contains(lines[3].Text, "1/2") {
			t.Errorf("row 4 is the plan: %q", lines[3].Text)
		}
		styled := ansi.Strip(styleLine(Line{Text: row.Text, Mark: row.Mark, MarkColour: row.MarkColour, Kind: row.Kind, Selected: true}, c.width))
		if styled != "▌"+padRunes(c.text+c.mark, c.width) {
			t.Errorf("selected: %q", styled)
		}
	}
}

func TestRemoteCardRows(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	s := tasksThere(task("c", "implement", "2026-12-12 14:00"))
	s.Leads = []LiveLead{{Name: "t-c", HCStatus: "working", Machine: "some-host"}}
	m, _ = send(m, answered("big-mac", s))
	c := cardAt(t, m, "id-big-mac/c")
	if c.View.Path != "big-mac/t-c" || c.View.Machine != "big-mac" || c.View.Type != "build" {
		t.Errorf("%+v", c.View)
	}
	if local := cardAt(t, m, "a"); local.View.Machine != "" || local.View.Path != "laptop/t-a" {
		t.Errorf("%+v", local.View)
	}
}

func TestRemoteCardsAgeBetweenReads(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	m, _ = send(m, answered("big-mac", tasksThere(task("c", "implement", "2026-12-12 14:50"))))
	before := cardAt(t, m, "id-big-mac/c").AgeMin
	m, _ = send(m, listed(testNow.Add(5*time.Minute), onList("big-mac", "connected")))
	if got := cardAt(t, m, "id-big-mac/c").AgeMin; got != before+5 {
		t.Errorf("age %d, was %d", got, before)
	}
}

func TestFixRunsOnTheCardsMachine(t *testing.T) {
	for in, want := range map[string]string{
		"run: bash x.sh accept b":    "on big-mac: bash x.sh accept b",
		"go on, or finish with x.sh": "go on, or finish on big-mac with x.sh",
		"answer the ping":            "answer the ping",
	} {
		if got := fixThere(in, "b", "big-mac"); got != want {
			t.Errorf("%q: %q", in, got)
		}
	}
}

func unreachableErr(kind string, k failureKind, cause string) error {
	return &remoteError{Kind: k, Machine: "big-mac", Cause: cause, Code: kind}
}

func TestEveryMachineLine(t *testing.T) {
	builtAs(t, "1.3.0", "1481a49")
	older := versionInfo{Version: "1.2.0", Commit: "d2bae16", Compatibility: compatibility}
	read := func(v versionInfo) remoteReadMsg {
		return remoteReadMsg{id: "id-big-mac", version: v, snap: tasksThere(task("c", "implement", "2026-12-12 14:00")), at: testNow}
	}
	lost := readFailed("big-mac", unreachableErr("unavailable", mayHaveRun, "lost the line"))
	good := answered("big-mac", tasksThere(task("c", "implement", "2026-12-12 14:00")))
	setup := tasksThere(task("c", "implement", "2026-12-12 14:00"))
	setup.NeedsUpdate = true
	for _, c := range []struct {
		name  string
		state string // what hc reports
		here  string
		msgs  []tea.Msg
		line  string
		cards bool
		conn  connState
		off   bool
	}{
		{name: "healthy", state: "connected", msgs: []tea.Msg{good}, cards: true},
		{name: "connecting", state: "connecting", msgs: []tea.Msg{good, listed(testNow, onList("big-mac", "connecting"))},
			line: "↻ big-mac", cards: true, conn: connReconnecting, off: true},
		{name: "lost the line", state: "connected", msgs: []tea.Msg{good, lost}, line: "↻ big-mac", cards: true, conn: connReconnecting, off: true},
		{name: "unreachable", state: "connected", msgs: []tea.Msg{good, listed(testNow, onList("big-mac", "unreachable"))},
			line: "○ big-mac: unreachable · a log in", cards: true, conn: connOffline, off: true},
		{name: "needs login", state: "connected", msgs: []tea.Msg{good, listed(testNow, onList("big-mac", "needs_login"))},
			line: "○ big-mac: needs login · a log in", cards: true, conn: connOffline, off: true},
		{name: "not installed", state: "connected", msgs: []tea.Msg{good, readFailed("big-mac", &remoteError{Kind: notInstalled})},
			line: "○ big-mac: harlo not installed · u install", conn: connOffline, off: true},
		{name: "ls failed", state: "connected", msgs: []tea.Msg{good, readFailed("big-mac", &thereError{Machine: "big-mac", Code: 1, Cause: "disk full"})},
			line: "big-mac: harlo task ls failed: disk full", cards: true, off: true},
		{name: "ls timed out", state: "connected", msgs: []tea.Msg{good, readFailed("big-mac", unreachableErr("", mayHaveRun, "no answer in time"))},
			line: "big-mac: harlo task ls failed: no answer in time", cards: true, off: true},
		{name: "older", state: "connected", msgs: []tea.Msg{read(older)},
			line: "big-mac: harlo runs an older version (1.2.0 d2bae16 → 1.3.0 1481a49) · u update", cards: true},
		{name: "newer", state: "connected", msgs: []tea.Msg{read(versionInfo{Version: "1.4.0", Commit: "aaaaaaa", Compatibility: compatibility})},
			line: "big-mac: harlo runs a newer version (1.4.0 aaaaaaa ← 1.3.0 1481a49) · u update this machine", cards: true},
		{name: "same release, other commits", state: "connected", here: "1.3.0-2-g1481a49", msgs: []tea.Msg{read(versionInfo{Version: "1.3.0-5-gd2bae16", Commit: "d2bae16", Compatibility: compatibility})}, cards: true},
		{name: "no release there", state: "connected", msgs: []tea.Msg{read(versionInfo{Version: "dev", Commit: "d2bae16", Compatibility: compatibility})}, cards: true},
		{name: "no release here", state: "connected", here: "dev", msgs: []tea.Msg{read(older)}, cards: true},
		{name: "incompatible there behind", state: "connected", here: "2.0.0", msgs: []tea.Msg{good,
			remoteReadMsg{id: "id-big-mac", version: versionInfo{Version: "1.3.0", Compatibility: compatibility - 1}, err: errIncompatible, at: testNow}},
			line: "big-mac: incompatible harlo (1.3.0 → 2.0.0) · u update"},
		{name: "incompatible here behind", state: "connected", msgs: []tea.Msg{
			remoteReadMsg{id: "id-big-mac", version: versionInfo{Version: "2.0.0", Compatibility: compatibility + 1}, err: errIncompatible, at: testNow}},
			line: "big-mac: incompatible harlo (2.0.0 ← 1.3.0) · u update this machine"},
		{name: "too old, no version", state: "connected", msgs: []tea.Msg{readFailed("big-mac", &remoteError{Kind: tooOld})},
			line: "big-mac: incompatible harlo · u update"},
		{name: "not built", state: "connected", msgs: []tea.Msg{readFailed("big-mac", &remoteError{Kind: notBuilt})},
			line: "big-mac: incompatible harlo · u update"},
		{name: "Claude logged out", state: "connected", msgs: []tea.Msg{read(older), claudeMsg{id: "id-big-mac", state: loggedOut}},
			line: "big-mac: Claude is logged out · a log in", cards: true},
		{name: "setup behind", state: "connected", msgs: []tea.Msg{answered("big-mac", setup)},
			line: "big-mac: harlo needs an update · u update", cards: true},
		{name: "the two cannot talk", state: "connected", msgs: []tea.Msg{good, listed(testNow, onList("big-mac", "needs_update"))},
			line: "○ big-mac: incompatible harlo · u update", cards: true, conn: connOffline, off: true},
		{name: "refused as cannot talk", state: "connected", msgs: []tea.Msg{good, readFailed("big-mac", unreachableErr("needs_update", needsUpdate, ""))},
			line: "○ big-mac: incompatible harlo · u update", cards: true, conn: connOffline, off: true},
	} {
		t.Run(c.name, func(t *testing.T) {
			m := fleetModel(t, onList("big-mac", c.state))
			if c.here != "" {
				version = c.here
			}
			for _, msg := range c.msgs {
				m, _ = send(m, msg)
			}
			var lines []string
			for _, l := range m.machineLines() {
				lines = append(lines, l.plain())
			}
			want := []string{}
			if c.line != "" {
				want = []string{c.line}
			}
			if strings.Join(lines, "\n") != strings.Join(want, "\n") {
				t.Errorf("lines %q, want %q", lines, want)
			}
			if got := slices.Contains(addresses(m.cols[ColDoing]), "id-big-mac/c"); got != c.cards {
				t.Errorf("cards shown %v:\n%s", got, frame(m))
			}
			r := m.remote("id-big-mac")
			if r.conn != c.conn || r.actionsOff() != c.off && c.cards {
				t.Errorf("conn %d off %v", r.conn, r.actionsOff())
			}
			rows := strings.Split(frame(m), "\n")
			if len(rows) != m.height {
				t.Errorf("%d rows, want %d", len(rows), m.height)
			}
			if c.line != "" && rows[len(rows)-2] != c.line {
				t.Errorf("above the footer: %q", rows[len(rows)-2])
			}
		})
	}
}

func TestAnUnknownMachineShowsItsID(t *testing.T) {
	m := fleetModel(t)
	m, _ = send(m, fleetMsg{ids: []string{"id-gone"}, at: testNow})
	lines := m.machineLines()
	if len(lines) != 1 || lines[0].plain() != "id-gone: unknown · harlo machine rm id-gone" {
		t.Errorf("%+v", lines)
	}
}

func TestLineColoursAndCut(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "unreachable"))
	l := m.machineLines()[0]
	if l.colour != "1" || l.name != "○ big-mac" {
		t.Errorf("%+v", l)
	}
	m.width = 20
	if got := ansi.Strip(l.view(m.width)); got != "○ big-mac: unreacha…" {
		t.Errorf("%q", got)
	}
}

func TestAnOfflineMachineStaysOfflineUntilHarloThereAnswers(t *testing.T) {
	builtAs(t, "1.3.0", "1481a49") // the version the answers carry
	lines := func(m model) string {
		var out []string
		for _, l := range m.machineLines() {
			out = append(out, l.plain())
		}
		return strings.Join(out, "\n")
	}
	noAnswer := map[string]error{
		"no answer in time":  unreachableErr("", mayHaveRun, "no answer in time"),
		"failed here":        unreachableErr("", notReachable, setupIncomplete),
		"dropped on the way": unreachableErr("unavailable", mayHaveRun, "lost the line"),
		"another hc error":   unreachableErr("internal", mayHaveRun, "it failed"),
	}
	answers := map[string]struct {
		read remoteReadMsg
		line string
	}{
		"with its tasks":     {answered("big-mac", tasksThere()), ""},
		"with a failure":     {readFailed("big-mac", &thereError{Machine: "big-mac", Code: 1, Cause: "disk full"}), "big-mac: harlo task ls failed: disk full"},
		"with a broken text": {readFailed("big-mac", errors.New("cannot read the report of harlo there")), "big-mac: harlo task ls failed: cannot read the report of harlo there"},
	}
	for offline, line := range map[string]string{
		"needs_login": "○ big-mac: needs login · a log in",
		"unreachable": "○ big-mac: unreachable · a log in",
	} {
		for name, answer := range answers {
			t.Run(offline+" "+name, func(t *testing.T) {
				m := fleetModel(t, onList("big-mac", offline))
				for _, state := range []string{"connecting", "connected"} {
					m, _ = send(m, listed(testNow, onList("big-mac", state)))
					if got := lines(m); got != line {
						t.Errorf("%s alone: %q, want %q", state, got, line)
					}
					for cause, err := range noAnswer {
						m, _ = send(m, readFailed("big-mac", err))
						if got := lines(m); got != line || m.remote("id-big-mac").conn != connOffline {
							t.Errorf("%s, %s: %q, want %q", state, cause, got, line)
						}
					}
				}
				m, _ = send(m, answer.read)
				if got := lines(m); got != answer.line || m.remote("id-big-mac").conn != connOK {
					t.Errorf("after the answer: %q, want %q", got, answer.line)
				}
			})
		}
	}
}

func TestRefreshEveryFifteenSecondsOneCallPerMachine(t *testing.T) {
	if fleetEvery != 15*time.Second {
		t.Errorf("fleetEvery = %v", fleetEvery)
	}
	m := fleetModel(t, onList("big-mac", "connected"), onList("vps", "connected"))
	big, vps := m.remote("id-big-mac"), m.remote("id-vps")
	if !big.loading || !vps.loading {
		t.Fatal("each listed machine is read at once")
	}
	m, _ = send(m, answered("vps", tasksThere()))
	if !big.loading || vps.loading {
		t.Fatal("a slow machine does not hold another")
	}
	m, cmd := send(m, fleetTickMsg(testNow))
	if cmd == nil || !m.listing {
		t.Fatal("the tick lists the machines")
	}
	m, _ = send(m, listed(testNow, onList("big-mac", "connected"), onList("vps", "connected")))
	if !big.loading || big.again || !vps.loading {
		t.Fatal("a tick starts no second read and queues none")
	}
	m, cmd = m.readNow(big)
	if cmd != nil || !big.again {
		t.Fatal("an action during a read queues one more")
	}
	m, cmd = send(m, answered("big-mac", tasksThere()))
	if cmd == nil || !big.loading || big.again {
		t.Fatal("the queued read starts")
	}
}

func TestLateAnswerOfARemovedMachineIsDropped(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	m, _ = send(m, listed(testNow))
	m, _ = send(m, answered("big-mac", tasksThere(task("c", "implement", "2026-12-12 14:00"))))
	if len(m.fleet) != 0 || slices.Contains(addresses(m.cols[ColDoing]), "id-big-mac/c") {
		t.Error(frame(m))
	}
}

func TestAnEmptyListChangesNothing(t *testing.T) {
	m := fleetModel(t)
	before := frame(m)
	m, cmd := press(m, "m", "u", "a")
	if cmd != nil || m.popup != nil || frame(m) != before {
		t.Errorf("m, u and a do nothing:\n%s", frame(m))
	}
	for _, not := range []string{"machines", "laptop ·"} {
		if strings.Contains(before, not) {
			t.Errorf("%q in:\n%s", not, before)
		}
	}
	w := newWorld(t)
	msg := listCmd()().(fleetMsg)
	if len(msg.ids) != 0 || w.log() != "" {
		t.Errorf("no hc call for an empty list: %+v %q", msg, w.log())
	}
}

func TestTheListIsReadFromTheFileAndHc(t *testing.T) {
	w := newWorld(t)
	w.addMachine("vps")
	if err := writeMachineList([]string{"id-vps", "id-gone"}); err != nil {
		t.Fatal(err)
	}
	msg := listCmd()().(fleetMsg)
	if len(msg.ids) != 2 || len(msg.machines) != 1 || msg.machines[0].Name != "vps" || msg.err != nil {
		t.Errorf("%+v", msg)
	}
}

func TestAFailedListingSaysWhyOnEveryMachine(t *testing.T) {
	m := fleetModel(t, onList("big-mac", "connected"))
	m, _ = send(m, fleetMsg{ids: []string{"id-big-mac"}, err: errors.New("cannot read the machines: no answer in time"), at: testNow})
	if got := m.machineLines()[0].plain(); got != "big-mac: harlo task ls failed: cannot read the machines: no answer in time" {
		t.Errorf("%q", got)
	}
}

func TestTheFooterNamesTheNewKeyOnlyWithMachines(t *testing.T) {
	if f := fleetModel(t).footer(); strings.Contains(f, "m machines") {
		t.Error(f)
	}
	if f := fleetModel(t, onList("vps", "connected")).footer(); !strings.Contains(f, "m machines") {
		t.Error(f)
	}
}
