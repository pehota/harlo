package main

// D on the board (docs/delegation/board.md).

import (
	"path/filepath"
	"strings"
	"testing"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

// fakeDropScripts points the skills folder at a temp one whose drop.sh and pr.sh say what they got.
func fakeDropScripts(t *testing.T) {
	t.Helper()
	dir := t.TempDir()
	for name, content := range map[string]string{"delegation-watch.sh": "", "drop.sh": `echo "args: $*"`, "pr.sh": `echo "args: $*"`} {
		writeExe(t, filepath.Join(dir, name), content)
	}
	old := skillsDirOverride
	skillsDirOverride = dir
	t.Cleanup(func() { skillsDirOverride = old })
}

// dropTasks is one task of each kind D meets; `run` alone has a live lead.
func dropTasks() []TaskInfo {
	at := "2026-12-12 14:59"
	finished := task("done", "done", at)
	finished.Row.Now = "committed"
	research := task("research", "done", at)
	research.Row.Type = "research"
	return []TaskInfo{task("run", "implement", at), task("paused", "paused", at), task("queued", "queued", at),
		task("dead", "implement", at), finished, research,
		task("landed", "landed", at), task("landing", "landing", at),
		prTask("pr", "pr", "waiting for review", ""), prTask("stopped-pr", "done", "stopped", "1"),
		prTask("ready", "pr", prApproved, "")}
}

var droppable = []string{"run", "paused", "queued", "dead", "done", "research"}

func dropBoard(t *testing.T, id string) model {
	t.Helper()
	m := boardModel()
	m.tasks = dropTasks()
	live := []LiveLead{{Name: "t-run", HCStatus: "working"}}
	m.cols = buildBoard(BuildInput{Tasks: m.tasks, Live: live, Now: testNow, Host: "mbp"}, testCfg)
	if !m.follow(id) {
		t.Fatalf("no card %s", id)
	}
	return m
}

func TestDropKeyTwiceRunsDropShOnEachKindOfTask(t *testing.T) {
	fakeDropScripts(t)
	for _, id := range droppable {
		m, cmd := press(dropBoard(t, id), "D")
		if cmd != nil || m.running.id != "" {
			t.Fatalf("%s: the first D only arms: %q", id, m.actErr)
		}
		want := "press D again to drop " + id + " (stops it, keeps the branch)"
		if !strings.Contains(ansi.Strip(m.footer()), want) {
			t.Errorf("%s: footer %q", id, m.footer())
		}
		m, cmd = press(m, "D")
		if cmd == nil || m.running.id != id || m.armed != (armed{}) {
			t.Fatalf("%s: the second D drops: running=%q err=%q", id, m.running.id, m.actErr)
		}
		if !strings.Contains(ansi.Strip(m.footer()), "dropping "+id+"…") {
			t.Errorf("%s: footer %q", id, m.footer())
		}
		done := cmd().(actionDoneMsg)
		if done.err != nil || done.out != "args: "+id {
			t.Errorf("%s: drop.sh: %+v", id, done)
		}
		next, _ := m.Update(done)
		if p := next.(model).popup; p == nil || p.title != id+" · dropped" {
			t.Errorf("%s: popup %+v", id, p)
		}
	}
}

func TestDropKeyIsDisarmedByAnyOtherKey(t *testing.T) {
	fakeDropScripts(t)
	for _, k := range []string{"j", "h", "esc", "x", "M", "P", "d"} {
		m, _ := press(dropBoard(t, "paused"), "D", k)
		if m.armed.key == "D" {
			t.Errorf("%s did not disarm", k)
		}
		if m.running.id != "" {
			continue
		}
		m.popup = nil
		m.follow("paused")
		m, cmd := press(m, "D")
		if cmd != nil || m.running.id != "" || m.armed != (armed{"D", "paused"}) {
			t.Errorf("after %s the next D arms again: armed=%+v", k, m.armed)
		}
	}
}

func TestDropKeyAndMergeKeyNeverConfirmEachOther(t *testing.T) {
	fakeDropScripts(t)
	m, cmd := press(dropBoard(t, "ready"), "M", "D")
	if cmd != nil || m.armed != (armed{}) || m.actErr == "" {
		t.Errorf("D on a ready PR disarms M and hints: armed=%+v err=%q", m.armed, m.actErr)
	}
	m, cmd = press(m, "M")
	if cmd != nil || m.armed != (armed{"M", "ready"}) {
		t.Errorf("M arms as before: %+v", m.armed)
	}
	if m, cmd = press(m, "M"); cmd == nil || m.running.id != "ready" || cmd().(actionDoneMsg).out != "args: merge ready" {
		t.Errorf("M merges as before: %q %q", m.running.id, m.actErr)
	}
}

func TestDropKeyOnAChangedSelectionArmsThatCard(t *testing.T) {
	fakeDropScripts(t)
	m, _ := press(dropBoard(t, "paused"), "D")
	m.follow("dead") // the selection changed with no key press
	m, cmd := press(m, "D")
	if cmd != nil || m.armed != (armed{"D", "dead"}) || m.running.id != "" {
		t.Errorf("armed=%+v running=%q", m.armed, m.running.id)
	}
}

func TestDropKeyRefusesWithAHint(t *testing.T) {
	fakeDropScripts(t)
	for id, want := range map[string]string{
		"landed":     "D: landed is on main already: revert it there",
		"landing":    "D: landing is on main already: revert it there",
		"pr":         "D: close the pull request of pr first",
		"stopped-pr": "D: close the pull request of stopped-pr first",
	} {
		m := dropBoard(t, "run")
		if !m.follow(id) {
			m.openDate = "2026-12-12"
			m.setCards(m.cols)
		}
		if !m.follow(id) {
			t.Fatalf("no card %s", id)
		}
		m, cmd := press(m, "D", "D")
		if cmd != nil || m.running.id != "" || m.armed != (armed{}) || m.actErr != want {
			t.Errorf("%s: running=%q armed=%+v err=%q", id, m.running.id, m.armed, m.actErr)
		}
	}
	if canDrop(Card{Kind: cardRequest, ID: "x.md"}) {
		t.Error("a Request card is no task")
	}
}

func TestDropIsDisarmedWhenARefreshEndsIt(t *testing.T) {
	fakeDropScripts(t)
	m, _ := press(dropBoard(t, "done"), "D")
	tasks := []TaskInfo{task("done", "landing", "2026-12-12 14:59")}
	next, _ := m.Update(loadedMsg{cols: buildBoard(BuildInput{Tasks: tasks, Now: testNow}, testCfg), tasks: tasks, at: testNow})
	if got := next.(model).armed; got != (armed{}) {
		t.Errorf("still armed: %+v", got)
	}
}

func TestDropKeyInTheSummaryPopup(t *testing.T) {
	fakeDropScripts(t)
	footerOf := func(m model) string { return ansi.Strip(strings.Join(m.popupBox(m.popup).all(), "\n")) }
	open := func(id string) model {
		m := dropBoard(t, id)
		c, ok := m.selected()
		if !ok || c.ID != id {
			t.Fatalf("no card %s", id)
		}
		m.popup = &popup{kind: popupSummary, card: c, summary: Summary{Title: "t"}}
		return m
	}
	if box := footerOf(open("ready")); strings.Contains(box, "D drop") {
		t.Errorf("a pull request offers no drop:\n%s", box)
	}
	m := open("paused")
	if box := footerOf(m); !strings.Contains(box, "D drop") {
		t.Errorf("no D drop:\n%s", box)
	}
	m, cmd := press(m, "D")
	if cmd != nil || !strings.Contains(footerOf(m), "press D again to drop paused") {
		t.Fatalf("the first D asks in the popup footer:\n%s", footerOf(m))
	}
	if m, cmd = press(m, "D"); cmd == nil || m.running.id != "paused" {
		t.Errorf("the second D drops from the popup: %q", m.actErr)
	}
}

func TestDropHintOfTheBoardFooter(t *testing.T) {
	if hint := ansi.Strip(dropBoard(t, "run").footer()); !strings.Contains(hint, "M merge · D drop · b blocker") {
		t.Errorf("footer %q", hint)
	}
}

func TestADroppedCardIsDoneAndAsksForNothing(t *testing.T) {
	dropped := task("a", "done", "2026-12-12 14:59")
	dropped.Row.Now = "stopped, dropped"
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{dropped}, Now: testNow}, testCfg)
	for col, cards := range cols {
		for _, c := range cards {
			if c.ID == "a" && (col != int(ColDone) || canOpenPR(c)) {
				t.Errorf("column %d, open PR %v", col, canOpenPR(c))
			}
		}
	}
}

func TestDropKeyActsOnTheMachineOfTheCard(t *testing.T) {
	w := newFleetWorld(t)
	m := on(t, w.board(doneBuild()), "id-vps/a")
	m, cmd := press(m, "D")
	if cmd != nil || m.armed != (armed{"D", "id-vps/a"}) {
		t.Fatalf("first D arms: %+v %q", m.armed, m.actErr)
	}
	wantShows(t, m.footer(), "press D again to drop vps/a")
	m.follow("id-mac/a")
	m, cmd = press(m, "D")
	if cmd != nil || m.armed != (armed{"D", "id-mac/a"}) {
		t.Fatalf("the same id elsewhere is another card: %+v", m.armed)
	}
	m, cmd = press(m, "D")
	m = finish(t, m, cmd)
	if got := w.ran("drop.sh"); got != [3]int{0, 0, 1} {
		t.Fatalf("drop.sh ran %v", got)
	}
	wantArgs(t, w.mac.Home, "drop.sh", "a")
	wantShows(t, popupText_(m), "a · dropped · mac")

	m = on(t, m, "id-vps/a")
	m, _ = send(m, remoteShowMsg{card: cardAt(t, m, "id-vps/a"), report: showReport{ID: "a"}})
	wantShows(t, popupText_(m), "D drop")
	m, _ = press(m, "D")
	m, cmd = press(m, "D")
	finish(t, m, cmd)
	if got := w.ran("drop.sh"); got != [3]int{0, 1, 1} {
		t.Fatalf("drop.sh from the popup ran %v", got)
	}
}

func TestDropKeyOnAMachineThatCannot(t *testing.T) {
	w := newFleetWorld(t)
	writeExe(t, filepath.Join(w.vps.Home, ".local", "bin", "harlo"), "#!/bin/sh\necho 'usage: harlo board' >&2\nexit 2\n") // an older harlo, through the link
	m := on(t, w.board(doneBuild()), "id-vps/a")
	m, _ = press(m, "D")
	var cmd tea.Cmd
	m, cmd = press(m, "D")
	m = finish(t, m, cmd)
	wantShows(t, popupText_(m), "a · drop not started · vps", "run `harlo update --machine vps`")

	m, _ = send(m, readFailed("mac", &remoteError{Kind: needsUpdate, Machine: "mac"}))
	m = on(t, m, "id-mac/a")
	m, cmd = press(m, "D")
	if cmd != nil || m.armed != (armed{}) || m.actErr == "" {
		t.Errorf("a machine that cannot be read arms nothing: %+v %q", m.armed, m.actErr)
	}
}
