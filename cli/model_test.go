package main

import (
	"fmt"
	"strings"
	"testing"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

func keyMsg(s string) tea.KeyPressMsg {
	switch s {
	case "esc":
		return tea.KeyPressMsg{Code: tea.KeyEscape}
	case "enter":
		return tea.KeyPressMsg{Code: tea.KeyEnter}
	}
	return tea.KeyPressMsg{Code: rune(s[0]), Text: s}
}

func press(m model, keys ...string) (model, tea.Cmd) {
	var cmd tea.Cmd
	for _, k := range keys {
		var next tea.Model
		next, cmd = m.Update(keyMsg(k))
		m = next.(model)
	}
	return m, cmd
}

func boardModel() model {
	m := newModel(testCfg, "mbp")
	m.width, m.height = 160, 40
	tasks := []TaskInfo{task("a", "implement", "2026-12-12 14:59"), task("b", "verify", "2026-12-12 14:58")}
	live := []LiveLead{{Name: "t-a", HCStatus: "working"}}
	m.cols = buildBoard(BuildInput{Tasks: tasks, Live: live, Now: testNow, Host: "mbp"}, testCfg)
	m.tasks = tasks
	return m
}

func summaryPopup(m model, lines int) model {
	s := Summary{HeaderLeft: "a · build · ▶ x", Title: "Title of a"}
	for i := 0; i < lines; i++ {
		s.Items = append(s.Items, SummaryItem{Label: fmt.Sprintf("Row%d", i), Value: "v"})
	}
	m.popup = &popup{kind: popupSummary, card: m.cols[ColDoing][0], summary: s}
	return m
}

func TestFrameWithPopupStillShowsTheBoardAroundIt(t *testing.T) {
	m := summaryPopup(boardModel(), 3)
	frame := ansi.Strip(m.View().Content)
	rows := strings.Split(frame, "\n")
	for _, want := range []string{"Plan", "Doing", "Checking", "Needs you", "Done"} {
		if !strings.Contains(rows[0], want) {
			t.Errorf("header row lacks %q with a popup open: %q", want, rows[0])
		}
	}
	if !strings.Contains(frame, "Title of a title") && !strings.Contains(frame, "a title") {
		t.Errorf("board card content must show around the popup:\n%s", frame)
	}
	if !strings.Contains(frame, "┌ a · build") || !strings.Contains(frame, "Row0") {
		t.Errorf("popup missing from the frame:\n%s", frame)
	}
	if len(rows) != m.height {
		t.Errorf("frame must fill the terminal: %d rows, want %d", len(rows), m.height)
	}
	// The popup is centred and no larger than 80 % of the terminal.
	maxW, maxH := m.popupMax()
	if maxW != 128 || maxH != 32 {
		t.Errorf("popupMax = %d x %d, want 128 x 32", maxW, maxH)
	}
	// Board columns left of and below the popup are untouched: the footer is still there.
	if !strings.Contains(rows[len(rows)-1], "q quit") {
		t.Errorf("board footer must remain visible: %q", rows[len(rows)-1])
	}
}

func TestPopupNeverExceedsEightyPercent(t *testing.T) {
	m := summaryPopup(boardModel(), 200)
	m.width, m.height = 100, 30
	view := m.popupView(m.popup)
	rows := strings.Split(view, "\n")
	if len(rows) > 24 {
		t.Errorf("popup is %d rows, max 24", len(rows))
	}
	for _, r := range rows {
		if runeLen(r) > 80 {
			t.Errorf("popup row wider than 80: %d", runeLen(r))
		}
	}
}

func TestPopupScrollsAndClamps(t *testing.T) {
	m := summaryPopup(boardModel(), 60)
	m.width, m.height = 100, 30
	first := m.popupView(m.popup)
	m, _ = press(m, "j", "j", "j")
	if m.popup.scroll != 3 {
		t.Fatalf("scroll = %d, want 3", m.popup.scroll)
	}
	if m.popupView(m.popup) == first {
		t.Error("scrolling must change the rows")
	}
	m, _ = press(m, "k", "k", "k", "k")
	if m.popup.scroll != 0 {
		t.Errorf("scroll must clamp at 0, got %d", m.popup.scroll)
	}
	for i := 0; i < 200; i++ {
		m, _ = press(m, "j")
	}
	_, h := m.popupMax()
	if want := m.popupBox(m.popup).maxScroll(h); m.popup.scroll != want {
		t.Errorf("scroll must clamp at the end: %d, want %d", m.popup.scroll, want)
	}
	last := strings.Split(m.popupView(m.popup), "\n")
	if !strings.HasPrefix(last[len(last)-1], "└") {
		t.Errorf("the bottom border stays in view: %q", last[len(last)-1])
	}
}

func TestOpensTheTaskMDPopupAndEscGoesBack(t *testing.T) {
	m := summaryPopup(boardModel(), 2)
	m.cfg = testCfg // DelegationsDir testdata/delegations holds b-1212-fix-login/task.md
	m.popup.card.ID = "b-1212-fix-login"
	m, _ = press(m, "o")
	if m.popup == nil || m.popup.kind != popupText || m.popup.from == nil || m.popup.from.kind != popupSummary {
		t.Fatalf("o must open the task.md popup over the Summary, got %+v (error %q)", m.popup, m.actErr)
	}
	if !strings.Contains(m.popup.text, "# b-1212-fix-login Fix the login redirect loop") || !strings.HasSuffix(m.popup.title, "task.md") {
		t.Errorf("the popup shows the task.md: title %q text %.60q", m.popup.title, m.popup.text)
	}
	if !strings.Contains(ansi.Strip(m.View().Content), "Fix the login redirect loop") {
		t.Error("the task.md text is drawn in the frame")
	}
	m, _ = press(m, "esc")
	if m.popup == nil || m.popup.kind != popupSummary {
		t.Fatal("esc in the task.md popup goes back to the Summary")
	}
	m, _ = press(m, "o", "q")
	if m.popup != nil {
		t.Error("q in the task.md popup closes everything")
	}
}

func TestOWithoutATaskMDKeepsTheSummaryAndShowsTheError(t *testing.T) {
	m := summaryPopup(boardModel(), 2)
	m.cfg = testCfg
	m.popup.card.ID = "b-0000-missing"
	m, _ = press(m, "o")
	if m.popup == nil || m.popup.kind != popupSummary || m.actErr == "" {
		t.Errorf("the Summary stays and the error shows, got %+v err %q", m.popup, m.actErr)
	}
}

func TestEscAndQ(t *testing.T) {
	m := summaryPopup(boardModel(), 2)
	m, _ = press(m, "esc")
	if m.popup != nil {
		t.Fatal("esc in the Summary closes it")
	}
	m = summaryPopup(boardModel(), 2)
	m, _ = press(m, "q")
	if m.popup != nil {
		t.Error("q inside a popup closes it")
	}
	_, cmd := press(m, "q")
	if cmd == nil {
		t.Error("q on the board quits")
	}
}

func TestCtrlCQuitsFromEveryPopupIncludingTheForm(t *testing.T) {
	m := boardModel()
	form := newNewTask([]string{"/a"}, 100, 30)
	m.popup = &popup{kind: popupNewTask, form: form}
	_, cmd := m.Update(tea.KeyPressMsg{Code: 'c', Mod: tea.ModCtrl})
	if cmd == nil {
		t.Fatal("ctrl+c in the new task form must quit")
	}
	if _, ok := cmd().(tea.QuitMsg); !ok {
		t.Errorf("ctrl+c must produce a quit, got %T", cmd())
	}
	m = summaryPopup(boardModel(), 2)
	_, cmd = m.Update(tea.KeyPressMsg{Code: 'c', Mod: tea.ModCtrl})
	if cmd == nil {
		t.Error("ctrl+c in a Summary popup quits")
	}
}

func TestResultsNeverReplaceTheOpenForm(t *testing.T) {
	m := boardModel()
	form := newNewTask([]string{"/a"}, 100, 30)
	form.stage = stageText
	form.text.SetValue("typed text that must survive")
	m.popup = &popup{kind: popupNewTask, form: form}
	msgs := []tea.Msg{
		summaryMsg{input: SummaryInput{Card: m.cols[ColDoing][0]}},
		textMsg{title: "x", text: "y"},
		leadMsg{card: m.cols[ColDoing][0], lead: LiveLead{Name: "t-a", Session: "leads"}, found: true},
	}
	for _, msg := range msgs {
		next, cmd := m.Update(msg)
		got := next.(model)
		if got.popup == nil || got.popup.kind != popupNewTask || got.popup.form.text.Value() != "typed text that must survive" {
			t.Errorf("%T replaced the form: %+v", msg, got.popup)
		}
		if cmd != nil {
			t.Errorf("%T must be dropped, not acted on (an attach under the form)", msg)
		}
	}
}

func TestFailedIntakePopupRemovesTheTerminalOnClose(t *testing.T) {
	m := boardModel()
	m.popup = &popup{kind: popupText, title: "intake-1", text: "boom", removeIntake: "t7"}
	_, cmd := press(m, "esc")
	if cmd == nil {
		t.Error("closing the intake output popup must remove the terminal")
	}
	m.popup = &popup{kind: popupText, title: "intake-1", text: "live output"}
	if _, cmd := press(m, "esc"); cmd != nil {
		t.Error("closing the output of a live intake removes nothing")
	}
}

func TestBoardRefreshesUnderAPopup(t *testing.T) {
	m := summaryPopup(boardModel(), 2)
	next, _ := m.Update(loadedMsg{cols: [5][]Card{}, at: testNow})
	m = next.(model)
	if m.popup == nil {
		t.Error("a refresh must not close the popup")
	}
	if len(m.cols[ColDoing]) != 0 {
		t.Error("the board data must refresh under the popup")
	}
}

func TestTextBoxKeepsSpacesAndWraps(t *testing.T) {
	b := textBox("a  b\n\n"+strings.Repeat("x", 100), boxSpec{Left: "t", Footer: "f", Width: 40})
	joined := strings.Join(b.Body, "\n")
	if !strings.Contains(joined, "a  b") {
		t.Errorf("spaces must be kept: %q", joined)
	}
	for _, l := range b.all() {
		if runeLen(l) != 40 {
			t.Errorf("row is %d wide, want 40: %q", runeLen(l), l)
		}
	}
	if len(b.Body) != 5 {
		t.Errorf("body rows = %d, want 5 (a  b, blank, 3 wrapped)", len(b.Body))
	}
}

func TestOnlyOneLoadAtATime(t *testing.T) {
	m := boardModel()
	m.loading = false
	m, cmd := m.startLoad(false)
	if cmd == nil || !m.loading {
		t.Fatal("the first load must start")
	}
	m, cmd = m.startLoad(false)
	if cmd != nil || m.reload {
		t.Error("a tick while a load runs is skipped")
	}
	m, cmd = m.startLoad(true)
	if cmd != nil || !m.reload {
		t.Error("an action while a load runs queues one reload")
	}
	next, cmd := m.Update(loadedMsg{at: testNow})
	m = next.(model)
	if cmd == nil || !m.loading || m.reload {
		t.Error("the queued reload starts when the load returns")
	}
	next, cmd = m.Update(loadedMsg{at: testNow})
	m = next.(model)
	if cmd != nil || m.loading {
		t.Error("with nothing queued the load ends")
	}
}

func TestFrameDividersReachTheFooter(t *testing.T) {
	m := boardModel()
	rows := strings.Split(ansi.Strip(m.View().Content), "\n")
	if len(rows) != m.height {
		t.Fatalf("%d rows, want %d", len(rows), m.height)
	}
	for i := 2; i < len(rows)-1; i++ {
		if n := strings.Count(rows[i], "│"); n != 4 {
			t.Errorf("row %d has %d dividers, want 4 (columns run to the footer): %q", i, n, rows[i])
		}
	}
	if !strings.Contains(rows[len(rows)-1], "q quit") {
		t.Errorf("the footer is the last row: %q", rows[len(rows)-1])
	}
}
