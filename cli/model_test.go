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
// watcher, logging every call), so request.sh and dispatch.sh run for real
// without a real hc session. Returns the config and the hc call log path.
func fakeRequestEnv(t *testing.T) (Config, string) {
	t.Helper()
	cfg := testCfg
	cfg.IntakeDir = filepath.Join(t.TempDir(), "q")
	log := filepath.Join(t.TempDir(), "hc.log")
	fakeHC(t, `echo "$HC_SESSION $*" >> `+log+`
case "$1 $2" in
  "get delegation-watch") echo '{"state":"live"}' ;;
esac`)
	t.Setenv("INTAKE_DIR", cfg.IntakeDir)
	return cfg, log
}

func TestSubmitKeepsThePopupUntilRequestShSaysOK(t *testing.T) {
	cfg, _ := fakeRequestEnv(t)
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
	cfg, _ := fakeRequestEnv(t)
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
	cfg, _ := fakeRequestEnv(t)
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

// pausedTasksEnv writes a delegations folder with a task paused on an intake question and one that could not
// launch, and returns a model whose Needs you column shows them.
func pausedTasksEnv(t *testing.T) (model, string) {
	t.Helper()
	cfg, log := fakeRequestEnv(t)
	cfg.DelegationsDir = t.TempDir()
	t.Setenv("DELEGATIONS_DIR", cfg.DelegationsDir)
	repo := t.TempDir()
	write := func(id, now, next, extra string) {
		os.MkdirAll(filepath.Join(cfg.DelegationsDir, id), 0o755)
		body := "# " + id + " A task\n\nStatus: paused | Now: " + now + " | Next: " + next + " | Blocked on: - | Updated: 2026-12-13 10:00\n" +
			"Type: build | Iteration: 0/8 | Lead: t-" + id + " | Ping: board | Ping-session: leads | Created: 2026-12-13 09:00\nRepo: " + repo + " | Worktree: -\n\n" +
			"## Goal (the user's words)\nfix the thing\n\n" + extra
		os.WriteFile(filepath.Join(cfg.DelegationsDir, id, "task.md"), []byte(body), 0o644)
	}
	write("b-1213-q", "intake question", "answer it on the board", "## Open questions (need you)\nQ: Which cookie do you mean? rec: the session cookie\n")
	write("b-1213-l", "can't launch: repo not trusted", "open claude in the repo once, then retry", "")
	tasks, err := loadTasks(cfg, testNow)
	if err != nil {
		t.Fatal(err)
	}
	m := boardModel()
	m.cfg = cfg
	m.loading = false
	m.tasks = tasks
	m.cols = buildBoard(BuildInput{Tasks: tasks, Now: testNow, Host: "mbp"}, cfg)
	m.col = int(ColNeeds)
	return m, log
}

func selectCard(t *testing.T, m model, id string) model {
	t.Helper()
	if !m.follow(id) {
		t.Fatalf("no card %s", id)
	}
	return m
}

func TestQuestionCardOpensTheAnswerPopupAndSubmitsAnAnswerRequest(t *testing.T) {
	m, _ := pausedTasksEnv(t)
	m = selectCard(t, m, "b-1213-q")
	c, _ := m.selected()
	if c.Pause != "question" {
		t.Fatalf("pause = %q", c.Pause)
	}
	if r := texts(cardLines(c.View, 50, false))[0]; !strings.HasPrefix(r, "? → answer the intake question") {
		t.Errorf("card row 1 = %q", r)
	}
	next, cmd := m.Update(keyMsg("enter"))
	m = next.(model)
	msg := cmd()
	if sm, ok := msg.(summaryMsg); !ok || sm.intent != "question" || sm.err != nil {
		t.Fatalf("Enter loads the task for the answer popup: %#v", msg)
	}
	next, _ = m.Update(msg)
	m = next.(model)
	if m.popup == nil || m.popup.kind != popupAnswer {
		t.Fatalf("the answer popup opens: %+v", m.popup)
	}
	if v := ansi.Strip(m.popupView(m.popup)); !strings.Contains(v, "Which cookie do you mean?") || !strings.Contains(v, "b-1213-q") {
		t.Errorf("the popup shows the question:\n%s", v)
	}
	// an empty answer is not sent; a typed one is
	next, cmd = m.Update(keyMsg("enter"))
	m = next.(model)
	if cmd != nil || m.sending {
		t.Error("an empty answer sends nothing")
	}
	m.popup.answer.text.SetValue("the legacy cookie")
	next, cmd = m.Update(keyMsg("enter"))
	m = next.(model)
	if cmd == nil || !m.sending || m.popup == nil {
		t.Fatalf("a typed answer starts request.sh and keeps the popup: cmd=%v sending=%v", cmd != nil, m.sending)
	}
	done := cmd().(requestDoneMsg)
	if done.err != nil {
		t.Fatalf("request.sh: %v", done.err)
	}
	files, _ := os.ReadDir(m.cfg.IntakeDir)
	if len(files) != 1 {
		t.Fatalf("one Request file, got %d", len(files))
	}
	body, _ := os.ReadFile(filepath.Join(m.cfg.IntakeDir, files[0].Name()))
	for _, want := range []string{"Id: b-1213-q", "Answer: yes", "Source: board", "\n\nthe legacy cookie\n"} {
		if !strings.Contains(string(body), want) {
			t.Errorf("the answer Request lacks %q:\n%s", want, body)
		}
	}
	next, _ = m.Update(done)
	if got := next.(model); got.popup != nil || got.sending {
		t.Errorf("success closes the popup: %+v", got.popup)
	}
}

func TestACardWithoutAPauseKeepsEnterAsBefore(t *testing.T) {
	m, _ := pausedTasksEnv(t)
	m = selectCard(t, m, "b-1213-q")
	_, cmd := m.Update(keyMsg("i"))
	if sm, ok := cmd().(summaryMsg); !ok || sm.intent != "" {
		t.Errorf("i always opens the Summary: %#v", cmd())
	}
}

func TestCantLaunchCardShowsReasonAndFixAndRRetries(t *testing.T) {
	m, _ := pausedTasksEnv(t)
	m = selectCard(t, m, "b-1213-l")
	c, _ := m.selected()
	if r := texts(cardLines(c.View, 60, false))[0]; !strings.HasPrefix(r, "✖ can't launch → repo not trusted") {
		t.Errorf("card row 1 = %q", r)
	}
	next, cmd := m.Update(keyMsg("enter"))
	m = next.(model)
	msg := cmd()
	if sm, ok := msg.(summaryMsg); !ok || sm.intent != "cantlaunch" {
		t.Fatalf("Enter loads the task for the reason popup: %#v", msg)
	}
	next, _ = m.Update(msg)
	m = next.(model)
	if m.popup == nil || m.popup.kind != popupText || m.popup.retry != "b-1213-l" {
		t.Fatalf("the popup: %+v", m.popup)
	}
	v := ansi.Strip(m.popupView(m.popup))
	for _, want := range []string{"Can't launch: repo not trusted", "Fix: open claude in the repo once, then retry", "r retry the task"} {
		if !strings.Contains(v, want) {
			t.Errorf("the popup lacks %q:\n%s", want, v)
		}
	}
	next, cmd = m.Update(keyMsg("r"))
	m = next.(model)
	if cmd == nil || !m.sending {
		t.Fatal("r starts the retry")
	}
	if done := cmd().(requestDoneMsg); done.err != nil {
		t.Fatalf("request.sh: %v", done.err)
	}
	files, _ := os.ReadDir(m.cfg.IntakeDir)
	body, _ := os.ReadFile(filepath.Join(m.cfg.IntakeDir, files[0].Name()))
	if !strings.Contains(string(body), "Id: b-1213-l") || strings.Contains(string(body), "Answer:") || !strings.HasSuffix(string(body), "\n\n-\n") {
		t.Errorf("a retry is a follow-up with the body -:\n%s", body)
	}
}

func TestFailedIntakeCardShowsOutputAndXRemovesItByAddress(t *testing.T) {
	log := filepath.Join(t.TempDir(), "hc.log")
	fakeHC(t, `echo "$HC_SESSION $*" >> `+log+`
[ "$1" = read ] && echo "claude: boom, exit 3"
exit 0`)
	m := boardModel()
	m.cfg = testCfg
	m.cols = buildBoard(BuildInput{Intakes: []IntakeTerm{{ID: "b-1213-bad", Address: "t9", ExitCode: 3}, {ID: "b-1213-run", Address: "t8", Live: true, ExitCode: -1}}, Now: testNow, Host: "mbp"}, testCfg)
	m.col = int(ColPlan)
	m = selectCard(t, m, "intake-b-1213-run")
	if _, cmd := m.Update(keyMsg("enter")); cmd != nil {
		t.Error("Enter on a running intake does nothing")
	}
	m = selectCard(t, m, "intake-b-1213-bad")
	next, cmd := m.Update(keyMsg("enter"))
	m = next.(model)
	msg := cmd()
	next, _ = m.Update(msg)
	m = next.(model)
	if m.popup == nil || m.popup.kind != popupText || m.popup.intake != "t9" || !strings.Contains(m.popup.text, "boom, exit 3") {
		t.Fatalf("Enter shows the output in a text popup: %+v", m.popup)
	}
	if !strings.Contains(readFile(t, log), " read t9") {
		t.Errorf("hc read goes by address:\n%s", readFile(t, log))
	}
	next, cmd = m.Update(keyMsg("x"))
	m = next.(model)
	if m.popup != nil || cmd == nil {
		t.Fatal("x closes the popup and removes the terminal")
	}
	cmd()
	if !strings.Contains(readFile(t, log), " rm t9") || strings.Contains(readFile(t, log), "intake-b-1213-bad") {
		t.Errorf("hc rm goes by address, not name:\n%s", readFile(t, log))
	}
}

func TestPingsRingOnceOpenThePopupAndEscMarksSeen(t *testing.T) {
	dir := t.TempDir()
	cfg := testCfg
	cfg.DelegationsDir = dir
	m := boardModel()
	m.cfg = cfg
	pings := []Ping{{"t1", "b-1-a", "done: one"}, {"t2", "b-2-b", "need you: two"}}
	os.WriteFile(filepath.Join(dir, ".pings"), []byte("t1\tb-1-a\tdone: one\nt2\tb-2-b\tneed you: two\n"), 0o644)
	next, ring := m.applyLoad(loadedMsg{cols: m.cols, pings: pings, seen: 0, at: testNow})
	m = next
	if ring == nil {
		t.Error("new pings ring the bell")
	}
	if m.popup == nil || m.popup.kind != popupPings {
		t.Fatalf("unseen pings open the popup: %+v", m.popup)
	}
	v := ansi.Strip(m.popupView(m.popup))
	if i1, i2 := strings.Index(v, "b-2-b · need you: two"), strings.Index(v, "b-1-a · done: one"); i1 < 0 || i2 < 0 || i1 > i2 {
		t.Errorf("newest first:\n%s", v)
	}
	if _, ring := m.applyLoad(loadedMsg{cols: m.cols, pings: pings, seen: 0, at: testNow}); ring != nil {
		t.Error("the bell rings once for the same lines")
	}
	if _, ring := m.applyLoad(loadedMsg{cols: m.cols, pings: append(pings, Ping{"t3", "b-3-c", "stalled"}), seen: 0, at: testNow}); ring == nil {
		t.Error("a new line rings again")
	}
	next2, _ := m.Update(keyMsg("esc"))
	m = next2.(model)
	if m.popup != nil || m.seen != 2 {
		t.Errorf("esc closes the popup and marks all seen: popup=%v seen=%d", m.popup, m.seen)
	}
	if b, _ := os.ReadFile(filepath.Join(dir, ".pings.seen")); strings.TrimSpace(string(b)) != "2" {
		t.Errorf(".pings.seen = %q, want 2", b)
	}
	if next3, _ := m.applyLoad(loadedMsg{cols: m.cols, pings: pings, seen: 2, at: testNow}); next3.popup != nil {
		t.Error("all seen: the popup stays closed")
	}
}

func TestPingsPopupDoesNotReplaceAnOpenForm(t *testing.T) {
	m := boardModel()
	m.cfg.DelegationsDir = t.TempDir()
	form := newNewTask([]string{"/a"}, 100, 30)
	form.stage = stageText
	form.text.SetValue("typed words")
	m.popup = &popup{kind: popupNewTask, form: form}
	next, ring := m.applyLoad(loadedMsg{pings: []Ping{{"t1", "b-1-a", "done"}}, at: testNow})
	if ring == nil {
		t.Error("the bell still rings")
	}
	if next.popup.kind != popupNewTask || next.popup.form.text.Value() != "typed words" {
		t.Errorf("the form and its text survive: %+v", next.popup)
	}
}

func TestPingsEnterJumpsToTheTask(t *testing.T) {
	dir := t.TempDir()
	m := boardModel()
	m.cfg = testCfg
	m.cfg.DelegationsDir = dir
	m.pings = []Ping{{"t1", "a", "done"}, {"t2", "b", "stalled"}}
	m.popup = &popup{kind: popupPings}
	// the newest ping is b: a card without a live lead opens its Summary
	m.col = 0
	next, cmd := m.Update(keyMsg("enter"))
	got := next.(model)
	if got.popup != nil || got.seen != 2 {
		t.Errorf("Enter closes the popup and marks all seen: popup=%v seen=%d", got.popup, got.seen)
	}
	if c, ok := got.selected(); !ok || c.ID != "b" {
		t.Errorf("the task's card is selected: %+v", c)
	}
	if cmd == nil {
		t.Fatal("Enter acts on the task")
	}
	if sm, ok := cmd().(summaryMsg); !ok || sm.intent != "" {
		t.Errorf("a task without a live lead opens its Summary: %#v", cmd())
	}
	// j moves the selection to the older ping: task a has a live lead (attach, resolved by a lookup)
	m.popup = &popup{kind: popupPings}
	next, _ = m.Update(keyMsg("j"))
	m = next.(model)
	if m.popup.sel != 1 {
		t.Fatalf("j selects the next ping: %d", m.popup.sel)
	}
	_, cmd = m.Update(keyMsg("enter"))
	if _, ok := cmd().(leadMsg); !ok {
		t.Errorf("a live lead is attached: %#v", cmd())
	}
	// a ping of a task that is not on the board says so
	m.popup = &popup{kind: popupPings, sel: 0}
	m.pings = []Ping{{"t1", "ghost", "x"}}
	next, cmd = m.Update(keyMsg("enter"))
	if cmd != nil || !strings.Contains(next.(model).actErr, "no card for ghost") {
		t.Errorf("an unknown task is reported: %q", next.(model).actErr)
	}
}

func TestPingsEnterJumpsWithinTheUnseenLines(t *testing.T) {
	m := boardModel()
	m.cfg = testCfg
	m.cfg.DelegationsDir = t.TempDir()
	m.pings = []Ping{{"t0", "a", "old"}, {"t1", "b", "new"}}
	m.seen = 1
	m.popup = &popup{kind: popupPings}
	next, cmd := m.Update(keyMsg("enter"))
	got := next.(model)
	if c, _ := got.selected(); c.ID != "b" || cmd == nil || got.seen != 2 {
		t.Errorf("the first line of the list is the newest unseen one (b): %+v seen %d", c.ID, got.seen)
	}
}

func TestFailedRequestCardOpensTextAndRRequeuesXDeletes(t *testing.T) {
	cfg, _ := fakeRequestEnv(t)
	failedDir := filepath.Join(cfg.IntakeDir, "failed")
	os.MkdirAll(failedDir, 0o755)
	path := filepath.Join(failedDir, "20261213-100000-1.md")
	os.WriteFile(path, []byte("Type: research\nError: hc: name taken\nSource: cli\n\nthe words\n"), 0o644)
	build := func() model {
		reqs, _ := readRequests(failedDir)
		m := boardModel()
		m.cfg, m.loading = cfg, false
		m.cols = buildBoard(BuildInput{Failed: reqs, Now: testNow, Host: "mbp"}, cfg)
		m.col = int(ColPlan)
		return m
	}
	m := build()
	next, _ := m.Update(keyMsg("enter"))
	m = next.(model)
	if m.popup == nil || m.popup.failed != path || !strings.Contains(m.popup.text, "Error: hc: name taken") || !strings.Contains(m.popup.text, "the words") {
		t.Fatalf("Enter shows the text and the error: %+v", m.popup)
	}
	if foot := m.popupBox(m.popup).all(); !strings.Contains(strings.Join(foot, "\n"), "r re-queue") {
		t.Error("the footer names r and x")
	}
	next, cmd := m.Update(keyMsg("r"))
	m = next.(model)
	if m.popup != nil || cmd == nil {
		t.Fatalf("r closes the popup and reloads: popup=%v cmd=%v", m.popup, cmd != nil)
	}
	if _, err := os.Stat(path); err == nil {
		t.Error("the failed copy is gone")
	}
	files, _ := os.ReadDir(cfg.IntakeDir)
	var pending []string
	for _, f := range files {
		if !f.IsDir() {
			pending = append(pending, f.Name())
		}
	}
	if len(pending) != 1 {
		t.Fatalf("one pending Request after r: %v", pending)
	}
	body, _ := os.ReadFile(filepath.Join(cfg.IntakeDir, pending[0]))
	if strings.Contains(string(body), "Error:") {
		t.Errorf("the re-queued Request has no Error line:\n%s", body)
	}
	// x deletes
	os.WriteFile(path, []byte("Type: research\nError: boom\n\nagain\n"), 0o644)
	m = build()
	next, _ = m.Update(keyMsg("enter"))
	m = next.(model)
	m.loading = false
	next, cmd = m.Update(keyMsg("x"))
	if _, err := os.Stat(path); err == nil || cmd == nil {
		t.Errorf("x deletes the failed Request: err=%v cmd=%v", err, cmd != nil)
	}
}

func TestEnterOnAnAnsweredCardShowsTheQuestionAndTheAnswerSentReadOnly(t *testing.T) {
	m, _ := pausedTasksEnv(t)
	pending := Request{Name: "20261214-100000-1.md", ID: "b-1213-q", Answer: "yes", Body: "the legacy cookie"}
	m.cols = buildBoard(BuildInput{Tasks: m.tasks, Requests: []Request{pending}, Now: testNow, Host: "mbp"}, m.cfg)
	m.col = int(ColPlan)
	m = selectCard(t, m, "b-1213-q")
	c, _ := m.selected()
	if c.Answered != "answer" {
		t.Fatalf("answered = %q", c.Answered)
	}
	next, cmd := m.Update(keyMsg("enter"))
	m = next.(model)
	msg := cmd()
	if sm, ok := msg.(summaryMsg); !ok || sm.intent != "answered" {
		t.Fatalf("Enter on an answered card loads the task for the read-only popup: %#v", msg)
	}
	next, _ = m.Update(msg)
	m = next.(model)
	if m.popup == nil || m.popup.kind != popupText || m.popup.retry != "" || m.popup.failed != "" {
		t.Fatalf("a read-only text popup: %+v", m.popup)
	}
	v := ansi.Strip(m.popupView(m.popup))
	for _, want := range []string{"Which cookie do you mean?", "answer sent: the legacy cookie", "second answer is refused until this one is processed"} {
		if !strings.Contains(v, want) {
			t.Errorf("the popup lacks %q:\n%s", want, v)
		}
	}
	if m.popup.kind == popupAnswer {
		t.Error("no answer field")
	}
	// the answer was dispatched: a live intake, the text comes from sent/
	os.MkdirAll(filepath.Join(m.cfg.IntakeDir, "sent"), 0o755)
	os.WriteFile(filepath.Join(m.cfg.IntakeDir, "sent", "20261214-100000-1.md"), []byte("Id: b-1213-q\nAnswer: yes\n\nthe legacy cookie"), 0o644)
	m.popup = nil
	m.cols = buildBoard(BuildInput{Tasks: m.tasks, Intakes: []IntakeTerm{{ID: "b-1213-q", Live: true, ExitCode: -1}}, Now: testNow, Host: "mbp"}, m.cfg)
	m = selectCard(t, m, "b-1213-q")
	next, cmd = m.Update(keyMsg("enter"))
	next, _ = next.(model).Update(cmd())
	m = next.(model)
	if v := ansi.Strip(m.popupView(m.popup)); !strings.Contains(v, "answer sent: the legacy cookie") {
		t.Errorf("a resuming task shows the answer from sent/:\n%s", v)
	}
}

func TestEnterOnARetryingCardShowsTheRetryReadOnly(t *testing.T) {
	m, _ := pausedTasksEnv(t)
	m.cols = buildBoard(BuildInput{Tasks: m.tasks, Requests: []Request{{Name: "r.md", ID: "b-1213-l", Body: "-"}}, Now: testNow, Host: "mbp"}, m.cfg)
	m.col = int(ColPlan)
	m = selectCard(t, m, "b-1213-l")
	next, cmd := m.Update(keyMsg("enter"))
	next, _ = next.(model).Update(cmd())
	m = next.(model)
	v := ansi.Strip(m.popupView(m.popup))
	if m.popup == nil || m.popup.retry != "" || !strings.Contains(v, "retry sent") || !strings.Contains(v, "second retry is refused until this one is processed") {
		t.Errorf("read-only retry popup (no r key):\n%s", v)
	}
	if _, cmd := m.Update(keyMsg("r")); cmd != nil {
		t.Error("r does nothing in the read-only popup")
	}
}

func boxWidths(b box) map[int]bool {
	widths := map[int]bool{}
	for _, l := range b.all() {
		widths[runeLen(l)] = true
	}
	return widths
}

func TestBoxHugsItsContent(t *testing.T) {
	tests := []struct {
		name string
		text string
		spec boxSpec
		want int
	}{
		{"short body", "hello", boxSpec{Left: "t", Footer: "f", Width: 80}, 5 + 4},
		{"longer title", "hi", boxSpec{Left: "a long popup title", Footer: "f", Width: 80}, 18 + 4},
		{"title with right header", "hi", boxSpec{Left: "left", Right: "12m", Footer: "f", Width: 80}, 4 + 1 + 3 + 4},
		{"longer footer", "hi", boxSpec{Left: "t", Footer: "j/k scroll · esc close", Width: 80}, 22 + 4},
		{"long text caps at the maximum", strings.Repeat("x", 100), boxSpec{Left: "t", Footer: "f", Width: 40}, 40},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			widths := boxWidths(textBox(tt.text, tt.spec))
			if len(widths) != 1 || !widths[tt.want] {
				t.Errorf("row widths = %v, want every row %d wide", widths, tt.want)
			}
		})
	}
}

func TestBoxWidthIgnoresScrolling(t *testing.T) {
	text := "a\nb\nc\nd\ne\n" + strings.Repeat("y", 20)
	b := textBox(text, boxSpec{Left: "t", Footer: "f", Width: 80})
	for _, scroll := range []int{0, 5} {
		rows, _ := b.fit(scroll, 6)
		for _, l := range rows {
			if runeLen(l) != 24 {
				t.Errorf("scroll %d: row is %d wide, want 24 (the longest of the whole body): %q", scroll, runeLen(l), l)
			}
		}
	}
}

func TestSummaryBoxKeepsItsRightHeader(t *testing.T) {
	s := Summary{HeaderLeft: "b-1 · build · ✓ done", HeaderTime: "12m (2h05)", Title: "t"}
	rows := summaryBox(s, "f", 100).all()
	want := "┌ b-1 · build · ✓ done 12m (2h05) ┐"
	if rows[0] != want {
		t.Errorf("top border = %q, want %q", rows[0], want)
	}
	if runeLen(rows[1]) != runeLen(want) {
		t.Errorf("body row is %d wide, want %d", runeLen(rows[1]), runeLen(want))
	}
}

func TestSummaryBoxWrapsAtTheMaximum(t *testing.T) {
	s := Summary{HeaderLeft: "h", Title: "t", Items: []SummaryItem{{Label: "Status", Value: strings.Repeat("word ", 40)}}}
	b := summaryBox(s, "f", 50)
	widths := boxWidths(b)
	if len(widths) != 1 || !widths[48] {
		t.Errorf("row widths = %v, want every row 48 wide (the value wraps at 46, within the 50 maximum)", widths)
	}
	if len(b.Body) < 5 {
		t.Errorf("body rows = %d, the long value must wrap", len(b.Body))
	}
}

func TestBJumpsFromABlockedCardToItsBlockerAndIsANoOpElsewhere(t *testing.T) {
	m := boardModel()
	blocked := task("blk", "paused", "2026-12-12 14:57")
	blocked.BlockedBy, blocked.OnUnblock = "a", "ask"
	tasks := append(m.tasks, blocked)
	m.tasks = tasks
	m.cols = buildBoard(BuildInput{Tasks: tasks, Live: []LiveLead{{Name: "t-a", HCStatus: "working"}}, Now: testNow, Host: "mbp"}, testCfg)
	m.col = int(ColNeeds)
	m.sel = [5]int{}
	if c, _ := m.selected(); c.ID != "blk" {
		t.Fatalf("setup: selected %q", c.ID)
	}
	next, cmd := m.Update(keyMsg("b"))
	got := next.(model)
	if c, ok := got.selected(); !ok || c.ID != "a" || got.col != int(ColDoing) {
		t.Errorf("b selects the blocker's card: col %d %+v", got.col, c)
	}
	if cmd != nil || got.popup != nil {
		t.Error("b only moves the selection")
	}
	// on a card that is not blocked, b does nothing
	next, _ = got.Update(keyMsg("b"))
	if c, _ := next.(model).selected(); c.ID != "a" {
		t.Errorf("b on an unblocked card is a no-op: %q", c.ID)
	}
	// blocker with no card on the board: no-op
	m.tasks[len(m.tasks)-1].BlockedBy = "ghost"
	m.cols = buildBoard(BuildInput{Tasks: m.tasks, Now: testNow, Host: "mbp"}, testCfg)
	m.col, m.sel = int(ColNeeds), [5]int{}
	next, _ = m.Update(keyMsg("b"))
	if c, _ := next.(model).selected(); c.ID != "blk" {
		t.Errorf("a blocker without a card leaves the selection: %q", c.ID)
	}
}

func doneModel() model {
	m := newModel(testCfg, "mbp")
	m.width, m.height = 160, 40
	m.col = int(ColDone)
	m, _ = m.applyLoad(loadedMsg{cols: buildBoard(BuildInput{Tasks: doneTasks(), Now: testNow, Host: "mbp"}, testCfg), at: testNow})
	return m
}

func TestDoneAccordion(t *testing.T) {
	m := doneModel()
	if want := "date:2026-12-12 a b date:2026-12-11 date:2026-12-10"; ids(m.cols[ColDone]) != want {
		t.Fatalf("default = %q, want %q", ids(m.cols[ColDone]), want)
	}
	m, _ = press(m, "j", "j", "j") // the 12-11 header
	if c, _ := m.selected(); c.ID != "date:2026-12-11" {
		t.Fatalf("headers are selectable: %q", c.ID)
	}
	m, cmd := press(m, "enter")
	if cmd != nil {
		t.Errorf("Enter on a header opens no popup and runs nothing")
	}
	if want := "date:2026-12-12 date:2026-12-11 c date:2026-12-10"; ids(m.cols[ColDone]) != want {
		t.Fatalf("expanding 12-11 collapses 12-12: %q, want %q", ids(m.cols[ColDone]), want)
	}
	if c, _ := m.selected(); c.ID != "date:2026-12-11" {
		t.Errorf("the selection stays on the header: %q", c.ID)
	}
	m, _ = press(m, "enter")
	if want := "date:2026-12-12 date:2026-12-11 date:2026-12-10"; ids(m.cols[ColDone]) != want {
		t.Fatalf("Enter on the open header collapses it: %q, want %q", ids(m.cols[ColDone]), want)
	}
}

func TestDoneHeaderIgnoresTaskKeys(t *testing.T) {
	m := doneModel()
	if c, _ := m.selected(); c.Kind != cardDateHeader {
		t.Fatalf("setup: the first Done card is a header, got %q", c.ID)
	}
	for _, k := range []string{"i", "L", "b", "o", "x", "r"} {
		next, cmd := press(m, k)
		if cmd != nil {
			t.Errorf("%s on a date header runs a command", k)
		}
		if next.popup != nil {
			t.Errorf("%s on a date header opens a popup", k)
		}
	}
}

func TestDoneOpenDateSurvivesRefresh(t *testing.T) {
	m := doneModel()
	m, _ = press(m, "j", "j", "j", "enter")
	load := loadedMsg{cols: buildBoard(BuildInput{Tasks: doneTasks(), Now: testNow, Host: "mbp"}, testCfg), at: testNow}
	m, _ = m.applyLoad(load)
	if want := "date:2026-12-12 date:2026-12-11 c date:2026-12-10"; ids(m.cols[ColDone]) != want {
		t.Fatalf("the open date survives a refresh: %q, want %q", ids(m.cols[ColDone]), want)
	}
	load.cols = buildBoard(BuildInput{Tasks: doneTasks()[:2], Now: testNow, Host: "mbp"}, testCfg)
	m, _ = m.applyLoad(load)
	if want := "date:2026-12-12 a b"; ids(m.cols[ColDone]) != want {
		t.Fatalf("a vanished open date falls back to the newest: %q, want %q", ids(m.cols[ColDone]), want)
	}
}

func TestJumpToOpensTheFoldedDoneDateOfItsTarget(t *testing.T) {
	m := doneModel() // 12-12 open; d sits on the folded 12-10
	m.col = 0
	next, cmd := m.jumpTo("", "d")
	got := next.(model)
	if got.actErr != "" || cmd == nil {
		t.Fatalf("jumpTo a task on a folded date: actErr=%q cmd=%v", got.actErr, cmd)
	}
	if c, _ := got.selected(); c.ID != "d" || got.col != int(ColDone) {
		t.Errorf("selected %q in col %d, want d in Done", c.ID, got.col)
	}
	if want := "date:2026-12-12 date:2026-12-11 date:2026-12-10 d"; ids(got.cols[ColDone]) != want {
		t.Errorf("Done = %q, want %q (the date opens, the open one folds)", ids(got.cols[ColDone]), want)
	}
}

func TestBToABlockerOnAFoldedDoneDateOpensTheDate(t *testing.T) {
	m := newModel(testCfg, "mbp")
	m.width, m.height = 160, 40
	blocked := task("blk", "paused", "2026-12-12 14:57")
	blocked.BlockedBy, blocked.OnUnblock = "d", "ask"
	m.tasks = append(doneTasks(), blocked)
	m, _ = m.applyLoad(loadedMsg{cols: buildBoard(BuildInput{Tasks: m.tasks, Now: testNow, Host: "mbp"}, testCfg), at: testNow})
	m.col, m.sel = int(ColNeeds), [5]int{}
	if c, _ := m.selected(); c.ID != "blk" {
		t.Fatalf("setup: selected %q", c.ID)
	}
	next, _ := m.Update(keyMsg("b"))
	got := next.(model)
	if c, _ := got.selected(); c.ID != "d" || got.col != int(ColDone) {
		t.Errorf("b selects the blocker on the folded date: %q in col %d", c.ID, got.col)
	}
}

func TestBOnAQueuedCardSelectsItsFirstUnfinishedPredecessor(t *testing.T) {
	m := boardModel()
	done := task("d", "done", "2026-12-12 14:00")
	q := task("q", "queued", "2026-12-12 14:00")
	q.Row.Now = "queued"
	q.After = "d, b, a"
	tasks := append(m.tasks, done, q)
	m.tasks = tasks
	m.cols = buildBoard(BuildInput{Tasks: tasks, Live: []LiveLead{{Name: "t-a", HCStatus: "working"}}, Now: testNow, Host: "mbp"}, testCfg)
	m.col, m.sel = int(ColPlan), [5]int{}
	if c, _ := m.selected(); c.ID != "q" {
		t.Fatalf("setup: selected %q", c.ID)
	}
	next, _ := m.Update(keyMsg("b"))
	if c, ok := next.(model).selected(); !ok || c.ID != "b" {
		t.Errorf("b selects the first unfinished predecessor (d is done): %q", c.ID)
	}
}
