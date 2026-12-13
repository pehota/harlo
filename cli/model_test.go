package main

import (
	"fmt"
	"os"
	"path/filepath"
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
		coordMsg{},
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

// fakeRequestEnv points INTAKE_DIR at a temp folder and puts a stub hc first on PATH (live
// watcher and coordinator, logging every call), so request.sh and dispatch.sh run for real
// without a real hc session. Returns the config and the hc call log path.
func fakeRequestEnv(t *testing.T, coordLive bool) (Config, string) {
	t.Helper()
	cfg := testCfg
	cfg.IntakeDir = filepath.Join(t.TempDir(), "q")
	log := filepath.Join(t.TempDir(), "hc.log")
	started := filepath.Join(t.TempDir(), "coordinator.started")
	if coordLive {
		os.WriteFile(started, nil, 0o644)
	}
	// the stub Coordinator is live once it is live from the start or `hc run` started it
	fakeHC(t, `echo "$HC_SESSION $*" >> `+log+`
case "$1 $2" in
  "get delegation-watch") echo '{"state":"live"}' ;;
  "get coordinator") if [ -f `+started+` ]; then echo '{"state":"live","status":{"state":"idle"}}'; else echo '{"error":"unknown"}'; fi ;;
  "run --bg") touch `+started+` ;;
esac`)
	t.Setenv("INTAKE_DIR", cfg.IntakeDir)
	return cfg, log
}

func TestSubmitKeepsThePopupUntilRequestShSaysOK(t *testing.T) {
	cfg, _ := fakeRequestEnv(t, true)
	repo := t.TempDir()
	m := boardModel()
	m.cfg = cfg
	form := newNewTask([]string{repo}, 100, 30)
	form.stage, form.cwd = stageText, repo
	form.text.SetValue("fix the login")
	m.popup = &popup{kind: popupNewTask, form: form}

	next, cmd := m.Update(keyMsg("enter"))
	m = next.(model)
	if cmd == nil || !m.sending || m.popup == nil || m.popup.form.text.Value() != "fix the login" {
		t.Fatalf("submit starts request.sh and keeps the popup: cmd=%v sending=%v popup=%+v", cmd != nil, m.sending, m.popup)
	}
	if again, cmd2 := m.Update(keyMsg("enter")); cmd2 != nil || !again.(model).sending {
		t.Error("a second Enter while request.sh runs must not start another one")
	}
	done := cmd().(requestDoneMsg)
	if done.err != nil {
		t.Fatalf("request.sh failed: %v", done.err)
	}
	files, _ := os.ReadDir(cfg.IntakeDir)
	if len(files) != 1 {
		t.Fatalf("one Request file expected, got %d", len(files))
	}
	body, _ := os.ReadFile(filepath.Join(cfg.IntakeDir, files[0].Name()))
	resolved, _ := filepath.EvalSymlinks(repo) // request.sh stores the absolute, symlink-free path (pwd -P)
	if !strings.Contains(string(body), "Repo: "+resolved) || !strings.Contains(string(body), "Source: board") || !strings.HasSuffix(string(body), "fix the login\n") {
		t.Errorf("Request file:\n%s", body)
	}
	next, _ = m.Update(done)
	m = next.(model)
	if m.popup != nil || m.sending || m.actErr != "" {
		t.Errorf("success closes the popup: popup=%v sending=%v err=%q", m.popup, m.sending, m.actErr)
	}
}

func TestFailedSubmitShowsTheCauseAndKeepsTheText(t *testing.T) {
	cfg, _ := fakeRequestEnv(t, true)
	m := boardModel()
	m.cfg = cfg
	form := newNewTask([]string{"/nope"}, 100, 30)
	form.stage, form.cwd = stageText, "/does/not/exist"
	form.text.SetValue("keep this text")
	m.popup = &popup{kind: popupNewTask, form: form}
	next, cmd := m.Update(keyMsg("enter"))
	m = next.(model)
	next, _ = m.Update(cmd())
	m = next.(model)
	if m.popup == nil || m.popup.kind != popupNewTask || m.popup.form.text.Value() != "keep this text" {
		t.Fatalf("a failed request.sh keeps the popup and its text: %+v", m.popup)
	}
	if m.sending {
		t.Error("the popup can be submitted again")
	}
	if !strings.HasPrefix(m.actErr, "request: --repo is not a directory") || !strings.Contains(m.actErr, "(request.sh)") {
		t.Errorf("the cause comes first on the bottom line: %q", m.actErr)
	}
	if foot := ansi.Strip(m.footer()); !strings.Contains(foot, "--repo is not a directory") {
		t.Errorf("footer = %q", foot)
	}
}

func requestModel(t *testing.T) (model, Request) {
	t.Helper()
	cfg, _ := fakeRequestEnv(t, true)
	os.MkdirAll(cfg.IntakeDir, 0o755)
	path := filepath.Join(cfg.IntakeDir, "20261213-171500-1.md")
	os.WriteFile(path, []byte("Repo: /w/app\nSource: board\nCreated: x\n\nfix the login\n"), 0o644)
	reqs, _ := readRequests(cfg.IntakeDir)
	m := boardModel()
	m.cfg = cfg
	m.cols = buildBoard(BuildInput{Requests: reqs, Now: testNow, Host: "mbp"}, cfg)
	m.col = int(ColPlan)
	return m, reqs[0]
}

func TestRequestCardOpensItsTextAndXDeletesIt(t *testing.T) {
	m, r := requestModel(t)
	for _, k := range []string{"enter", "i"} {
		next, _ := m.Update(keyMsg(k))
		got := next.(model)
		if got.popup == nil || got.popup.kind != popupText || got.popup.request != r.Path || !strings.Contains(got.popup.text, "fix the login") {
			t.Fatalf("%s on a Request card opens its text popup: %+v", k, got.popup)
		}
	}
	next, _ := m.Update(keyMsg("enter"))
	m = next.(model)
	if !strings.Contains(m.popupBox(m.popup).all()[len(m.popupBox(m.popup).all())-2], "x delete") {
		t.Error("the popup footer names x")
	}
	m.loading = false
	next, cmd := m.Update(keyMsg("x"))
	m = next.(model)
	if m.popup != nil || cmd == nil {
		t.Errorf("x closes the popup and reloads: popup=%v cmd=%v", m.popup, cmd != nil)
	}
	if _, err := os.Stat(r.Path); err == nil {
		t.Error("x deletes the Request file")
	}
}

func TestXIsIgnoredOutsideARequestPopupAndForADispatchedRequest(t *testing.T) {
	m, r := requestModel(t)
	m.popup = &popup{kind: popupText, title: "task.md", text: "x"}
	next, _ := m.Update(keyMsg("x"))
	if next.(model).popup == nil {
		t.Error("x in a task.md popup does nothing")
	}
	os.MkdirAll(filepath.Join(m.cfg.IntakeDir, "sent"), 0o755)
	sent := filepath.Join(m.cfg.IntakeDir, "sent", "20261213-171500-1.md")
	os.Rename(r.Path, sent)
	m.popup = &popup{kind: popupText, title: "r", text: "x", request: r.Path}
	next, _ = m.Update(keyMsg("x"))
	got := next.(model)
	if !strings.Contains(got.actErr, "gone") || got.popup != nil {
		t.Errorf("a Request dispatched meanwhile: popup closes, error says gone: %q", got.actErr)
	}
	if _, err := os.Stat(sent); err != nil {
		t.Error("the dispatched copy in sent/ must survive")
	}
}

func TestCStartsTheCoordinatorWhenNotLiveThenAttaches(t *testing.T) {
	cfg, log := fakeRequestEnv(t, false)
	m := boardModel()
	m.cfg = cfg
	next, cmd := m.Update(keyMsg("c"))
	if cmd == nil {
		t.Fatal("c must act")
	}
	msg := cmd()
	if cm, ok := msg.(coordMsg); !ok || cm.err != nil {
		t.Fatalf("coordMsg expected, got %#v", msg)
	}
	calls := readFile(t, log)
	if !strings.Contains(calls, " run --bg --no-parent --name coordinator --label role=coordinator") {
		t.Errorf("the not-live Coordinator is started with the shared start line:\n%s", calls)
	}
	_, attach := next.(model).Update(msg)
	if attach == nil {
		t.Error("then it attaches (tea.ExecProcess)")
	}

	cfg2, log2 := fakeRequestEnv(t, true)
	m.cfg = cfg2
	_, cmd = m.Update(keyMsg("c"))
	cmd()
	if strings.Contains(readFile(t, log2), " run ") {
		t.Error("a live Coordinator is not started again")
	}
}

func TestFooterShowsTheCoordinatorStateInItsColour(t *testing.T) {
	m := boardModel()
	m.width = 140
	for state, want := range map[string]string{"idle": "coordinator: idle", "working": "coordinator: working", "blocked": "coordinator: blocked → c", "not running": "coordinator: not running"} {
		m.coord = state
		if got := ansi.Strip(m.footer()); !strings.HasPrefix(got, want) {
			t.Errorf("%s: footer = %q", state, got)
		}
	}
	m.coord = "working"
	if !strings.Contains(m.footer(), "\x1b[32m") {
		t.Errorf("working is green: %q", m.footer())
	}
	m.coord = "blocked"
	if !strings.Contains(m.footer(), "\x1b[35m") {
		t.Errorf("blocked is magenta: %q", m.footer())
	}
	m.coord = "idle"
	if strings.Contains(m.footer(), "\x1b[32m") || strings.Contains(m.footer(), "\x1b[35m") {
		t.Error("idle is dim, not green or magenta")
	}
	for _, dimState := range []string{"not running", "starting"} {
		m.coord = dimState
		if !strings.Contains(m.footer(), "\x1b[2m") || strings.Contains(m.footer(), "\x1b[31m") {
			t.Errorf("%s is dim", dimState)
		}
	}
	m.coord = "error"
	if got := ansi.Strip(m.footer()); !strings.HasPrefix(got, "coordinator: error") || !strings.Contains(m.footer(), "\x1b[31m") {
		t.Errorf("error is red: %q", m.footer())
	}
}
