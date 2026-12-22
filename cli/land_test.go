package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// fakeLandScript points the skills folder at a temp one whose land.sh is the given body, so the
// real land.sh never runs. The fake's stdout and stderr are what the board must show.
func fakeLandScript(t *testing.T, body string) {
	t.Helper()
	dir := t.TempDir()
	for name, content := range map[string]string{"delegation-watch.sh": "", "land.sh": body} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	old := skillsDirOverride
	skillsDirOverride = dir
	t.Cleanup(func() { skillsDirOverride = old })
}

// landBoard is a board with one build task per phase, the card of `id` selected.
func landBoard(id string) model {
	m := boardModel()
	tasks := []TaskInfo{task("d", "done", "2026-12-12 14:59"), task("g", "landing", "2026-12-12 14:59"),
		task("l", "landed", "2026-12-12 14:59"), task("w", "implement", "2026-12-12 14:59")}
	research := task("r", "done", "2026-12-12 14:59")
	research.Row.Type = "research"
	tasks = append(tasks, research)
	m.tasks = tasks
	m.cols = buildBoard(BuildInput{Tasks: tasks, Now: testNow, Host: "mbp"}, testCfg)
	m.follow(id)
	return m
}

func TestCanLandOnlyForDoneLandingLandedBuilds(t *testing.T) {
	m := landBoard("d")
	for id, want := range map[string]bool{"d": true, "g": true, "l": true, "w": false, "r": false} {
		c, ok := cardByID(m, id)
		if !ok {
			t.Fatalf("no card %s", id)
		}
		if got := canLand(c); got != want {
			t.Errorf("canLand(%s, %s %s) = %v, want %v", id, c.Task.Row.Type, c.Task.Row.Phase, got, want)
		}
	}
	if canLand(Card{Kind: cardRequest, ID: "x.md"}) {
		t.Error("a Request card never lands")
	}
}

func TestCanOpenPR(t *testing.T) {
	withPR := func(phase, now string) TaskInfo { return prTask("a", phase, now, "") }
	noPR := withPR("done", "stopped")
	noPR.PR = ""
	cappedNoPR := withPR("paused", "PR rounds stopped")
	cappedNoPR.PR = ""
	tests := []struct {
		name string
		task TaskInfo
		want bool
	}{
		{"done build", withPR("done", "committed"), true},
		{"stopped with a pull request", withPR("done", "stopped by him"), true},
		{"stopped without one", noPR, false},
		{"never launched", withPR("done", "cancelled, b-1 never launched"), false},
		{"waiting", withPR("pr", "waiting for review"), false},
		{"paused by a round cap", withPR("paused", "PR rounds stopped"), true},
		{"paused by a round cap without one", cappedNoPR, false},
		{"paused on a held reply", withPR("paused", "reply held"), false},
		{"paused on a failed publish", withPR("paused", "PR publish failed"), false},
		{"paused on an intake question", withPR("paused", "intake question"), false},
		{"paused, can't launch", withPR("paused", "can't launch: x"), false},
	}
	for _, tt := range tests {
		if got := canOpenPR(Card{Kind: cardTask, ID: "a", Task: tt.task}); got != tt.want {
			t.Errorf("%s: canOpenPR = %v, want %v", tt.name, got, tt.want)
		}
	}
}

func cardByID(m model, id string) (Card, bool) {
	for _, col := range m.cols {
		for _, c := range col {
			if c.ID == id {
				return c, true
			}
		}
	}
	return Card{}, false
}

func TestLandKeyOnTheBoardRunsLandShForTheSelectedID(t *testing.T) {
	fakeLandScript(t, `echo "landed $1 in $DELEGATIONS_DIR"
echo "push with: git push"`)
	start := landBoard("d")
	start.actErr = "an old error"
	m, cmd := press(start, "L")
	if m.actErr != "" {
		t.Errorf("an eligible land clears the old error, got %q", m.actErr)
	}
	if cmd == nil || m.running.id != "d" {
		t.Fatalf("L on a done build starts land.sh: cmd=%v running=%q", cmd != nil, m.running.id)
	}
	done := cmd().(actionDoneMsg)
	if done.err != nil || done.id != "d" || !strings.Contains(done.out, "landed d in "+testCfg.DelegationsDir) {
		t.Errorf("land.sh runs with the task id and the board's DELEGATIONS_DIR: %+v", done)
	}
	if !strings.Contains(ansi.Strip(m.footer()), "landing d…") {
		t.Errorf("the footer says land.sh is running: %q", m.footer())
	}
	again, cmd2 := press(m, "L")
	if cmd2 != nil {
		t.Error("a second L while land.sh runs must not start another one")
	}
	if !strings.Contains(again.actErr, "landing d already running") {
		t.Errorf("a second L says so on the footer, got %q", again.actErr)
	}
}

func TestLandKeyRefusesWithAHintOnAnyOtherCard(t *testing.T) {
	for _, id := range []string{"w", "r"} {
		m, cmd := press(landBoard(id), "L")
		if cmd != nil || m.running.id != "" || m.popup != nil {
			t.Errorf("L on %s must do nothing: cmd=%v running=%q popup=%v", id, cmd != nil, m.running.id, m.popup)
		}
		if !strings.Contains(m.actErr, "not a done build") {
			t.Errorf("L on %s leaves a footer hint, got %q", id, m.actErr)
		}
	}
}

func TestLandKeyInTheSummaryPopupRunsLandShForItsTask(t *testing.T) {
	m := landBoard("g")
	c, _ := m.selected()
	m.popup = &popup{kind: popupSummary, card: c, summary: Summary{Title: "t"}}
	m, cmd := press(m, "L")
	if cmd == nil || m.running.id != "g" {
		t.Fatalf("L in the Summary popup of a landing build starts land.sh: cmd=%v running=%q", cmd != nil, m.running.id)
	}
	if done := cmd().(actionDoneMsg); done.id != "g" {
		t.Errorf("land.sh runs for the popup's task, got %q", done.id)
	}

	w := landBoard("w")
	cw, _ := w.selected()
	w.popup = &popup{kind: popupSummary, card: cw, summary: Summary{Title: "t"}}
	if w, cmd = press(w, "L"); cmd != nil || w.actErr == "" {
		t.Errorf("L in the Summary popup of a build in progress does nothing but hint: cmd=%v err=%q", cmd != nil, w.actErr)
	}
}

func TestSummaryPopupOffersLandOnlyForAnEligibleCard(t *testing.T) {
	for id, want := range map[string]bool{"d": true, "w": false} {
		m := landBoard(id)
		c, _ := m.selected()
		got := strings.Contains(strings.Join(m.popupBox(&popup{kind: popupSummary, card: c, summary: Summary{Title: "t"}}).all(), "\n"), "L land")
		if got != want {
			t.Errorf("popup of %s shows `L land` = %v, want %v", id, got, want)
		}
	}
}

func TestLandResultPopupShowsTheOutputOrTheError(t *testing.T) {
	ok, _ := landBoard("d").Update(actionDoneMsg{action: landAction, id: "d", out: "landed d\npush with: git push"})
	m := ok.(model)
	if m.popup == nil || m.popup.kind != popupText || !strings.Contains(m.popup.title, "landed") ||
		!strings.Contains(m.popup.text, "push with: git push") {
		t.Errorf("exit 0 shows land.sh's output with the push command: %+v", m.popup)
	}
	if m.running.id != "" || strings.Contains(m.footer(), "landing") {
		t.Error("land is over: the footer line is cleared")
	}

	bad, _ := landBoard("d").Update(actionDoneMsg{action: landAction, id: "d", out: "land: refused: main is dirty", err: os.ErrInvalid})
	m = bad.(model)
	if m.popup == nil || !strings.Contains(m.popup.title, "failed") || !strings.Contains(m.popup.text, "land: refused: main is dirty") {
		t.Errorf("a non-zero exit shows the output as an error: %+v", m.popup)
	}
}

func TestLandCombinesStdoutAndStderrAndKeepsTheExitError(t *testing.T) {
	fakeLandScript(t, `echo "out line"
echo "land: refused: dirty" >&2
exit 1`)
	done := actionCmd(testCfg, landAction, "d")().(actionDoneMsg)
	if done.err == nil || !strings.Contains(done.out, "out line") || !strings.Contains(done.out, "land: refused: dirty") {
		t.Errorf("a failing land.sh gives both streams and an error: %+v", done)
	}
}
