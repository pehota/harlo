package main

// The footer and the keys of the selected card (docs/delegation/board.md): what the footer offers is what
// the key does there, and every other action key changes nothing.

import (
	"fmt"
	"slices"
	"strings"
	"testing"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

// kinds are one card of each kind and state: its address on this machine, and the keys that do something on
// it while its machine can be used, and while it cannot.
var kinds = []struct {
	name, id string
	offers   string
	cut      string // on a machine that cannot be used
}{
	{name: "working, live lead", id: "run", offers: "enter i D"},
	{name: "dead", id: "dead", offers: "enter D"},
	{name: "queued, unfinished predecessor", id: "queued-after", offers: "enter b D", cut: "b"},
	{name: "queued", id: "queued", offers: "enter D"},
	{name: "paused", id: "paused", offers: "enter D"},
	{name: "blocked, blocker on the board", id: "blocked", offers: "enter b D", cut: "b"},
	{name: "blocked, blocker missing", id: "blocked-gone", offers: "enter D"},
	{name: "blocked, blocker on a folded date", id: "blocked-folded", offers: "enter b D", cut: "b"},
	{name: "intake question", id: "question", offers: "enter i D"},
	{name: "question answered", id: "answered", offers: "enter i D"},
	{name: "can't launch", id: "stuck", offers: "enter i D"},
	{name: "retrying", id: "retrying", offers: "enter i D"},
	{name: "done build", id: "done", offers: "enter L P D"},
	{name: "done build, live lead", id: "done-live", offers: "enter i L P D"},
	{name: "stopped", id: "stopped", offers: "enter D"},
	{name: "dropped", id: "dropped", offers: "enter D"},
	{name: "stopped with a PR", id: "stopped-pr", offers: "enter P"},
	{name: "research done", id: "research", offers: "enter D"},
	{name: "landing", id: "landing", offers: "enter L"},
	{name: "landed", id: "landed", offers: "enter"},
	{name: "PR waiting", id: "pr-waiting", offers: "enter"},
	{name: "PR ready", id: "pr-ready", offers: "enter M"},
	{name: "PR rounds capped", id: "capped", offers: "enter P"},
	{name: "launching", id: "launching", offers: "enter D"},
	// A Request's text is in its card, and a date header holds no machine.
	{name: "date header, open", id: "date:2026-12-12", offers: "enter", cut: "enter"},
	{name: "date header, folded", id: "date:2026-12-11", offers: "enter", cut: "enter"},
	{name: "Request", id: "20261212-145000-1.md", offers: "enter", cut: "enter"},
	{name: "failed Request", id: "failed/20261212-145000-2.md", offers: "enter", cut: "enter"},
	{name: "live intake", id: "intake-1212-live"},
	{name: "failed intake", id: "intake-1212-broke", offers: "enter"},
}

// kindsInput is one machine that holds every kind of card.
func kindsInput(t *testing.T) BuildInput {
	t.Helper()
	const at, before = "2026-12-12 14:59", "2026-12-11 10:00"
	with := func(id, phase string, change func(*TaskInfo)) TaskInfo {
		x := task(id, phase, at)
		change(&x)
		return x
	}
	now := func(id, phase, now string) TaskInfo {
		return with(id, phase, func(x *TaskInfo) { x.Row.Now = now })
	}
	blockedBy := func(id, blocker string) TaskInfo {
		return with(id, "paused", func(x *TaskInfo) { x.BlockedBy, x.OnUnblock = blocker, "ask" })
	}
	pr := func(id, phase, now string) TaskInfo { return prTask(id, phase, now, "") }
	tasks := []TaskInfo{
		task("run", "implement", at), task("dead", "implement", at),
		with("queued-after", "queued", func(x *TaskInfo) { x.After = "run" }), task("queued", "queued", at),
		task("paused", "paused", at), blockedBy("blocked", "run"), blockedBy("blocked-gone", "gone"), blockedBy("blocked-folded", "old"),
		now("question", "paused", "intake question"), now("answered", "paused", "intake question"),
		now("stuck", "paused", "can't launch: not trusted"), now("retrying", "paused", "can't launch: not trusted"),
		now("done", "done", "committed"), now("done-live", "done", "committed"),
		now("stopped", "done", "stopped by him"), now("dropped", "done", "stopped, dropped"), pr("stopped-pr", "done", "stopped"),
		with("research", "done", func(x *TaskInfo) { x.Row.Type = "research" }),
		task("landing", "landing", at), task("landed", "landed", at),
		pr("pr-waiting", "pr", prWaiting), pr("pr-ready", "pr", prApproved), pr("capped", "paused", prCapped),
		task("launching", "launching", at), task("old", "landed", before),
	}
	request := func(name, id string) Request {
		return Request{Name: name, ID: id, Body: "words", Content: "words\n", Path: t.TempDir() + "/" + name}
	}
	pending, failed := request("20261212-145000-1.md", ""), request("20261212-145000-2.md", "")
	for _, r := range []Request{pending, failed} {
		writeFile(t, r.Path, r.Content)
	}
	return BuildInput{
		Tasks:    tasks,
		Live:     []LiveLead{{Name: "t-run", HCStatus: "working"}, {Name: "t-done-live", HCStatus: "working"}},
		Requests: []Request{pending, request("20261212-145000-3.md", "answered"), request("20261212-145000-4.md", "retrying")},
		Failed:   []Request{failed},
		Intakes:  []IntakeTerm{{ID: "1212-live", Live: true}, {ID: "1212-broke", ExitCode: 1, Address: "x"}},
		Now:      testNow, Host: "laptop",
	}
}

// kindsBoard is a board at 200 columns with these cards on this machine. blinking is set, so that no key
// gets the blink timer as its command.
func kindsBoard(t *testing.T) model {
	t.Helper()
	m := fleetModel(t)
	in := kindsInput(t)
	m, _ = send(m, loadedMsg{cols: buildBoard(in, testCfg), input: in, tasks: in.Tasks, at: testNow})
	m.popup, m.blinking = nil, true
	return m
}

// thereBoard has the same cards on the machine vps, which is then what state says.
func thereBoard(t *testing.T, state string) model {
	t.Helper()
	m := fleetModel(t, onList("vps", "connected"))
	m, _ = send(m, localTasks())
	in := kindsInput(t)
	m, _ = send(m, answered("vps", snapshot{Tasks: in.Tasks, WatcherLive: boolp(true), Requests: in.Requests,
		Failed: in.Failed, Intakes: in.Intakes, Leads: in.Live}))
	switch state {
	case "incompatible":
		m.remote("id-vps").other = true
		m.rebuild()
	case "unreachable", "connecting":
		m, _ = send(m, listed(testNow, onList("vps", state)))
	}
	m.popup, m.blinking = nil, true
	return m
}

// at selects the card of a kind, on the machine where it is.
func cardOn(t *testing.T, m model, machine, id string) model {
	t.Helper()
	if !strings.HasPrefix(id, "date:") {
		id = address(machine, id)
	}
	if !m.follow(id) {
		t.Fatalf("no card %s", id)
	}
	return m
}

// footerKeys are the card's actions on the footer, as the keys they name.
func footerKeys(t *testing.T, m model) []string {
	t.Helper()
	line := ansi.Strip(m.footer())
	about, _, found := strings.Cut(line, " │ ")
	if !found || strings.Count(line, "│") != 1 {
		t.Fatalf("one separator with a card selected: %q", line)
	}
	var keys []string
	for _, part := range strings.Split(about, " · ") {
		key, _, _ := strings.Cut(part, " ")
		if key == "Enter" {
			key = "enter"
		}
		if slices.Contains([]string{"enter", "i", "L", "M", "P", "b", "D"}, key) {
			keys = append(keys, key)
		}
	}
	return keys
}

// state is what a key can change on the board.
func state(m model) string {
	popup := ""
	if m.popup != nil {
		popup = fmt.Sprint(m.popup.kind, m.popup.title, m.popup.asked)
	}
	running := []runningAction{m.running}
	for _, r := range m.fleet {
		running = append(running, r.running)
	}
	return fmt.Sprintf("popup %q armed %v err %q col %d sel %v date %q running %v asks %d",
		popup, m.armed, m.actErr, m.col, m.sel, m.openDate, running, m.asks)
}

// try presses a key on a board where nothing runs and says whether it did anything. A key that starts an
// action marks the machine, which every copy of the board shares, so that is cleared again.
func try(m model, key string) (next model, cmd tea.Cmd, did bool) {
	before := state(m)
	next, cmd = press(m, key)
	did = cmd != nil || state(next) != before
	for _, r := range m.fleet {
		r.running = runningAction{}
	}
	return next, cmd, did
}

func checkBoardKeys(t *testing.T, m model, offers []string) {
	t.Helper()
	entered, enterCmd, _ := try(m, "enter")
	for _, key := range []string{"enter", "i", "L", "P", "M", "D", "b"} {
		next, cmd, did := try(m, key)
		switch {
		case slices.Contains(offers, key):
			if !did {
				t.Errorf("%s is offered and does nothing", key)
			}
		case !did:
		// i may open what Enter opens: it is then not named twice. The commands are not run, so the
		// footer's words say what Enter opens.
		case key == "i" && slices.Contains(offers, "enter") && state(next) == state(entered) && (cmd == nil) == (enterCmd == nil) &&
			slices.ContainsFunc([]string{"Enter summary", "Enter open the request", "Enter see why it failed"},
				func(same string) bool { return strings.Contains(ansi.Strip(m.footer()), same) }):
		default:
			t.Errorf("%s is not offered and did: cmd %v, %s", key, cmd != nil, state(next))
		}
	}
}

// checkPopupKeys: the key line of the card's Summary names what its keys do, and the other keys do nothing.
func checkPopupKeys(t *testing.T, m model, c Card, offers []string) {
	t.Helper()
	m.popup = &popup{kind: popupSummary, card: c, summary: Summary{Title: "t"}}
	lines := m.popupBox(m.popup).all()
	line := lines[len(lines)-2]
	for key, hints := range map[string][]string{"enter": {"Enter attach"}, "L": {"L land"}, "M": {"M merge"},
		"P": {"P open PR", "P resume the PR"}, "D": {"D drop"}, "a": {"a artifacts"}} {
		named := slices.ContainsFunc(hints, func(h string) bool { return strings.Contains(line, h) })
		_, _, did := try(m, key)
		if want := slices.Contains(offers, key); named != want || did != want {
			t.Errorf("popup %s: offered %v, named %v, did %v: %s", key, want, named, did, line)
		}
	}
}

func TestTheFooterOffersWhatTheKeysDo(t *testing.T) {
	boards := []struct {
		name, machine, state string
		usable               bool
		own                  string // the key the line of the machine offers
	}{
		{name: "here", usable: true},
		{name: "there", machine: "id-vps", usable: true},
		{name: "offline", machine: "id-vps", state: "unreachable", own: "a"},
		{name: "reconnecting", machine: "id-vps", state: "connecting"},
		{name: "incompatible", machine: "id-vps", state: "incompatible", own: "u"},
	}
	for _, b := range boards {
		t.Run(b.name, func(t *testing.T) {
			var m model
			if b.machine == "" {
				m = kindsBoard(t)
			} else {
				m = thereBoard(t, b.state)
			}
			for _, k := range kinds {
				t.Run(k.name, func(t *testing.T) {
					m := cardOn(t, m, b.machine, k.id)
					offers := strings.Fields(k.offers)
					if !b.usable {
						offers = strings.Fields(k.cut)
					}
					if got := footerKeys(t, m); !slices.Equal(got, offers) {
						t.Errorf("the footer offers %v, want %v: %q", got, offers, ansi.Strip(m.footer()))
					}
					checkBoardKeys(t, m, offers)
					c, _ := m.selected()
					if c.Kind != cardTask {
						return
					}
					var popupOffers []string
					for _, key := range offers {
						if strings.Contains("LPMD", key) {
							popupOffers = append(popupOffers, key)
						}
					}
					if b.usable {
						popupOffers = append(popupOffers, "a")
						if k.id == "run" || k.id == "done-live" {
							popupOffers = append(popupOffers, "enter")
						}
					}
					checkPopupKeys(t, m, c, popupOffers)
				})
			}
			t.Run("empty column", func(t *testing.T) {
				m := m
				m.col = int(ColChecking)
				m.cols[ColChecking] = nil
				if line := ansi.Strip(m.footer()); strings.Contains(line, "│") || !strings.HasPrefix(line, "h/l column · j/k card · n new task") {
					t.Errorf("%q", line)
				}
				checkBoardKeys(t, m, nil)
			})
			for _, key := range []string{"u", "a"} {
				next, _, got := try(m, key)
				if want := key == b.own; got != want {
					t.Errorf("%s: did %v, want %v: %s", key, got, want, state(next))
				}
			}
		})
	}
}

// A kept answer comes back without the machine, so Enter is offered while it cannot be used.
func TestAKeptAnswerIsOfferedOnAMachineThatCannotBeUsed(t *testing.T) {
	m := thereBoard(t, "unreachable")
	m.drafts = []*draft{{machine: "id-vps", name: "vps", task: "question", req: newRequest{ID: "question", Answer: true},
		popup: popup{kind: popupAnswer, answer: newAnswerForm("question", []string{"q"}, 80, 20)}}}
	m = cardOn(t, m, "id-vps", "question")
	if got := footerKeys(t, m); !slices.Equal(got, []string{"enter"}) || !strings.Contains(ansi.Strip(m.footer()), "Enter answer") {
		t.Errorf("%v %q", got, ansi.Strip(m.footer()))
	}
	checkBoardKeys(t, m, []string{"enter"})
}

func TestTheFooterLine(t *testing.T) {
	m := kindsBoard(t)
	const general = " │ n new task · q quit"
	for id, want := range map[string]string{
		"run":                         "run · working · Enter open chat · i summary · D drop",
		"done":                        "done · ready to land · Enter summary · L land · P open PR · D drop",
		"queued-after":                "queued-after · queued: starts after run · Enter summary · b go to blocker · D drop",
		"question":                    "question · intake question · Enter answer · i summary · D drop",
		"answered":                    "answered · answered · Enter see the answer sent · i summary · D drop",
		"retrying":                    "retrying · retrying · Enter see the retry sent · i summary · D drop",
		"stuck":                       "stuck · can't launch · Enter why it can't launch · i summary · D drop",
		"stopped-pr":                  "stopped-pr · stopped · Enter summary · P resume the PR",
		"pr-waiting":                  "pr-waiting · PR: waiting for review · Enter summary",
		"pr-ready":                    "pr-ready · ready to merge · Enter summary · M merge",
		"landed":                      "landed · landed · Enter summary",
		"date:2026-12-12":             "2026-12-12 (5) · Enter fold this date",
		"date:2026-12-11":             "2026-12-11 (1) · Enter open this date",
		"20261212-145000-1.md":        "20261212-145000-1.md · requested · Enter open the request",
		"failed/20261212-145000-2.md": "failed/20261212-145000-2.md · dispatch failed · Enter see why it failed",
		"intake-1212-live":            "intake-1212-live · running",
		"intake-1212-broke":           "intake-1212-broke · intake failed · Enter see why it failed",
	} {
		if got := ansi.Strip(cardOn(t, m, "", id).footer()); got != want+general {
			t.Errorf("%q\nwant %q", got, want+general)
		}
	}

	m.col, m.cols[ColChecking] = int(ColChecking), nil
	if got, want := ansi.Strip(m.footer()), "h/l column · j/k card · n new task · q quit · updated 15:00:00"; got != want {
		t.Errorf("%q\nwant %q", got, want)
	}

	there := thereBoard(t, "connected")
	there.pings = []Ping{{ID: "x", Text: "x"}}
	got := ansi.Strip(cardOn(t, there, "id-vps", "landed").footer())
	if want := "vps/landed · landed · Enter summary │ 1 unseen ping · n new task · q quit"; got != want {
		t.Errorf("%q\nwant %q", got, want)
	}
	there.col, there.cols[ColChecking] = int(ColChecking), nil
	got = ansi.Strip(there.footer())
	if want := "h/l column · j/k card · n new task · m machines · q quit · 1 unseen ping · updated 15:00:00"; got != want {
		t.Errorf("%q\nwant %q", got, want)
	}
}

func TestANarrowFooterCutsTheGeneralKeysFirst(t *testing.T) {
	const id = "b-1231-footer-actions-xyz" // 25 characters
	done := task(id, "done", "2026-12-12 14:59")
	done.Row.Now = "committed"
	in := BuildInput{Tasks: []TaskInfo{done}, Live: []LiveLead{{Name: "t-" + id, HCStatus: "working"}}, Now: testNow, Host: "laptop"}
	m := boardModel()
	m.cols, m.tasks, m.col, m.blinking = buildBoard(in, testCfg), in.Tasks, int(ColNeeds), true
	m.sel[ColNeeds] = 0
	const actions = "Enter open chat · i summary · L land · P open PR · D drop"
	for _, c := range []struct {
		width, pings int
		want         string
	}{
		{200, 0, id + " · ready to land · " + actions + " │ n new task · q quit"},
		{110, 0, id + " · ready to land · " + actions},
		{80, 0, id[:19] + "… · " + actions},
		{80, 12, id[:1] + "… · " + actions + " │ 12 unseen pings"},
		{122, 12, id + " · ready to land · " + actions + " │ 12 unseen pings"},
		{75, 12, actions + " │ 12 unseen pings"},
		{40, 0, cutRunes(actions, 40)},
	} {
		m.width, m.pings = c.width, make([]Ping, c.pings)
		got := ansi.Strip(m.footer())
		if got != c.want || runeLen(got) > c.width {
			t.Errorf("%d columns, %d pings: %q (%d)\nwant %q", c.width, c.pings, got, runeLen(got), c.want)
		}
	}
	// The card's actions and the pings are in the normal colour, the rest dim.
	m.width, m.pings = 200, make([]Ping, 12)
	want := dimStyle.Render(id+" · ready to land · ") + actions + dimStyle.Render(" │ ") + "12 unseen pings" +
		dimStyle.Render(" · n new task · q quit")
	if got := m.footer(); got != want {
		t.Errorf("%q\nwant %q", got, want)
	}
}

func TestTheFooterTakeoversStayOverASelectedCard(t *testing.T) {
	m := cardOn(t, kindsBoard(t), "", "done")
	m.loadErr = "cannot read"
	m.running = runningAction{action: landAction, id: "x"}
	m.actErr = "broke"
	m.armed = armed{"D", "done"}
	for _, step := range []struct {
		want string
		drop func()
	}{
		{"press D again to drop done", func() { m.armed = armed{} }},
		{`"broke"`, func() { m.actErr = "" }},
		{"landing x…", func() { m.running = runningAction{} }},
		{`"cannot read"`, func() { m.loadErr = "" }},
		{"done · ready to land", func() {}},
	} {
		if got := ansi.Strip(m.footer()); !strings.HasPrefix(got, step.want) {
			t.Errorf("%q, want %q first", got, step.want)
		}
		step.drop()
	}
}
