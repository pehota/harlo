package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/charmbracelet/x/ansi"
)

// prTask is a build task waiting in pr (round: "" none running).
func prTask(id, phase, now, round string) TaskInfo {
	t := task(id, phase, "2026-12-12 14:59")
	t.Row.Now, t.PRRound = now, round
	t.PR = "https://example.test/pr/1"
	return t
}

func TestPRCardsColumnRowOneAndUrgency(t *testing.T) {
	tests := []struct {
		name  string
		task  TaskInfo
		col   Column
		rank  int
		row   string
		alive bool
	}{
		{name: "done build", task: prTask("a", "done", "committed", ""), col: ColNeeds, rank: 1, row: "✓ → L land · P open PR"},
		{name: "stopped in a round", task: prTask("a", "done", "stopped", "1"), col: ColDone, rank: 4, row: "✗ stopped → P resume the PR"},
		{name: "opening", task: prTask("a", "pr", "opening PR", ""), col: ColChecking, rank: 4, row: "… opening PR"},
		{name: "publish asked", task: prTask("a", "pr", "publish round 2", ""), col: ColChecking, rank: 4, row: "… publishing round 2"},
		{name: "publishing", task: prTask("a", "pr", "publishing round 1", ""), col: ColChecking, rank: 4, row: "… publishing round 1"},
		{name: "waiting", task: prTask("a", "pr", "waiting for review", ""), col: ColChecking, rank: 4, row: "· PR → waiting for review"},
		{name: "approved", task: prTask("a", "pr", "approved, ready to merge", ""), col: ColNeeds, rank: 1, row: "✓ approved → M merge"},
		{name: "mergeable", task: prTask("a", "pr", "mergeable, ready to merge", ""), col: ColNeeds, rank: 1, row: "· no approval yet → M merge"},
		{name: "merged", task: prTask("a", "pr", "merged, update main", ""), col: ColNeeds, rank: 1, row: "✓ merged → update local main"},
		{name: "unreadable", task: prTask("a", "pr", "can't read PR", ""), col: ColChecking, rank: 2, row: "⧗ can't read PR → gh auth status"},
		{name: "round implementing", task: prTask("a", "implement", "fixing a comment", "1"), col: ColDoing, rank: 3, row: "▶ PR: fixing a comment", alive: true},
		{name: "round 0 planning", task: prTask("a", "plan", "writing the body", "0"), col: ColPlan, rank: 3, row: "▶ PR: writing the body", alive: true},
		{name: "round review", task: prTask("a", "review", "reviewing", "2"), col: ColChecking, rank: 3, row: "▶ PR: reviewing", alive: true},
		{name: "dead round", task: prTask("a", "implement", "x", "1"), col: ColDoing, rank: 0, row: "✖ → restart from task.md"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			tt.task.NoTriage = tt.task.Row.Phase == "pr"
			in := BuildInput{Tasks: []TaskInfo{tt.task}, Now: testNow, Host: "mbp"}
			if tt.alive {
				in.Tasks[0].Row.Lead = "t-a"
				in.Live = []LiveLead{{Name: "t-a", HCStatus: "working"}}
			}
			c := taskCard(in.Tasks[0], in, testCfg)
			if c.Col != tt.col || c.View.State.Rank != tt.rank {
				t.Errorf("column %d rank %d, want %d and %d", c.Col, c.View.State.Rank, tt.col, tt.rank)
			}
			c.View.AgeText = ""
			rows, _ := cardRowOne(c.View, 60, false)
			if rows[0] != tt.row {
				t.Errorf("row 1 = %q, want %q", rows[0], tt.row)
			}
		})
	}
}

func TestPRRoundHeldReplyShowsNowAndNext(t *testing.T) {
	held := prTask("a", "paused", "reply held", "1")
	held.Row.Next, held.Row.BlockedOn = "answer the ping", "your call"
	in := BuildInput{Tasks: []TaskInfo{held}, Now: testNow}
	c := taskCard(held, in, testCfg)
	c.View.AgeText = ""
	rows, _ := cardRowOne(c.View, 60, false)
	if c.Col != ColNeeds || rows[0] != "? reply held → answer the ping" {
		t.Errorf("col %d row %q", c.Col, rows[0])
	}
}

func TestAPredecessorInPRIsNotStoppedOrUnfinished(t *testing.T) {
	tasks := []TaskInfo{prTask("p", "pr", "waiting for review", "")}
	if got := unfinishedPreds("p", tasks); len(got) != 0 {
		t.Errorf("unfinished = %v", got)
	}
	got := blockerStateOf(TaskInfo{BlockedBy: "p"}, BuildInput{Tasks: tasks})
	if got != "done" {
		t.Errorf("blocker state = %q, want done", got)
	}
}

// fakePRScript stands in for pr.sh, which echoes what it was called with.
func fakePRScript(t *testing.T, body string) {
	t.Helper()
	dir := t.TempDir()
	for name, content := range map[string]string{"delegation-watch.sh": "", "pr.sh": body} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(content), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	old := skillsDirOverride
	skillsDirOverride = dir
	t.Cleanup(func() { skillsDirOverride = old })
}

func prBoard(selected string) model {
	m := boardModel()
	tasks := []TaskInfo{
		prTask("d", "done", "committed", ""),
		prTask("r", "pr", "approved, ready to merge", ""),
		prTask("s", "pr", "mergeable, ready to merge", ""),
		prTask("w", "pr", "waiting for review", ""),
	}
	m.tasks = tasks
	m.cols = buildBoard(BuildInput{Tasks: tasks, Now: testNow, Host: "mbp"}, testCfg)
	m.follow(selected)
	return m
}

func TestPOpensAPRForADoneBuildOnly(t *testing.T) {
	fakePRScript(t, `echo "args: $*"; echo "why" >&2`)
	m, cmd := press(prBoard("d"), "P")
	if cmd == nil || m.running.id != "d" {
		t.Fatalf("P starts pr.sh: cmd=%v running=%q", cmd != nil, m.running.id)
	}
	done := cmd().(actionDoneMsg)
	if done.err != nil || done.out != "args: open d\nwhy" {
		t.Errorf("pr.sh output: %+v", done)
	}
	next, _ := m.Update(done)
	if p := next.(model).popup; p == nil || p.title != "d · opening PR" || next.(model).running.id != "" {
		t.Errorf("result popup: %+v", p)
	}
	other, cmd := press(prBoard("w"), "P")
	if cmd != nil || other.actErr != "" || other.running.id != "" {
		t.Errorf("P elsewhere does nothing: cmd=%v err=%q", cmd != nil, other.actErr)
	}
}

// cappedTask is a task the watcher paused at a cap of its pull request rounds.
func cappedTask(id string) TaskInfo {
	t := prTask(id, "paused", "PR rounds stopped", "3")
	t.Row.Next, t.Row.BlockedOn = "3 rounds in a row", "your call"
	return t
}

func TestPResumesARoundCapAndTheWatcherIsStarted(t *testing.T) {
	tasks := []TaskInfo{cappedTask("c")}
	m := boardModel()
	m.tasks, m.cols = tasks, buildBoard(BuildInput{Tasks: tasks, Now: testNow, Host: "mbp"}, testCfg)
	m.follow("c")
	c, _ := cardByID(m, "c")
	rows, _ := cardRowOne(c.View, 60, false)
	if c.Col != ColNeeds || !strings.HasPrefix(rows[0], "? PR rounds stopped → P resume the PR") {
		t.Errorf("col %d row 1 = %q", c.Col, rows[0])
	}
	summary := &popup{kind: popupSummary, card: c, summary: projectSummary(SummaryInput{Card: c, Next: c.Task.Row.Next})}
	if view := ansi.Strip(strings.Join(m.popupBox(summary).all(), "\n")); !strings.Contains(view, "P resume the PR ·") || !strings.Contains(view, "3 rounds in a row") {
		t.Errorf("the Summary shows the key and the reason:\n%s", view)
	}

	cfg := testCfg
	cfg.DelegationsDir, cfg.IntakeDir = t.TempDir(), t.TempDir()
	m.cfg = cfg
	taskMD := filepath.Join(cfg.DelegationsDir, "c", "task.md")
	scripts := skillsDirOverride
	fakePRScript(t, `[ "$*" = "open c" ] && printf '# c t\n\nStatus: pr | Now: waiting for review | Next: x | Blocked on: - | Updated: 2026-12-12 14:59\nType: build\nPR: https://x/pr/3\n' > `+taskMD)
	fakeHC(t, `[ "$1" = ls ] && echo '{}'`)
	writeFile(t, taskMD, "")
	m, cmd := press(m, "P")
	if cmd == nil {
		t.Fatalf("P resumes: %q", m.actErr)
	}
	if done := cmd().(actionDoneMsg); done.err != nil {
		t.Fatalf("pr.sh open: %+v", done)
	}
	skillsDirOverride = scripts // the load reads the task with the real scripts
	loaded := loadBoard(cfg, "mbp")
	if !loaded.unwatched {
		t.Fatalf("the load after P finds no watcher: %+v", loaded.errs)
	}
	next, _ := m.Update(loaded)
	if !next.(model).watching {
		t.Error("and the board starts it")
	}
}

func TestOneActionAtATimeForLPAndM(t *testing.T) {
	fakePRScript(t, `exit 0`)
	m, _ := press(prBoard("d"), "P")
	if !strings.Contains(ansi.Strip(m.footer()), "opening PR for d…") {
		t.Errorf("footer %q", m.footer())
	}
	if again, cmd := press(m, "P"); cmd != nil || again.actErr != "opening PR for d already running" {
		t.Errorf("P while running: cmd=%v err=%q", cmd != nil, again.actErr)
	}
	if again, cmd := press(m, "L"); cmd != nil || again.actErr != "" { // d has a PR: L does not fit it
		t.Errorf("L while running: cmd=%v err=%q", cmd != nil, again.actErr)
	}
	m.follow("r")
	again, cmd := press(m, "M")
	if cmd != nil || again.armed != (armed{}) || again.actErr != "opening PR for d already running" {
		t.Errorf("M while running: cmd=%v armed=%q err=%q", cmd != nil, again.armed, again.actErr)
	}
}

func TestMergeNeedsASecondMOnTheSameCard(t *testing.T) {
	fakePRScript(t, `echo "args: $*"; exit 3`)
	m, cmd := press(prBoard("r"), "M")
	if cmd != nil || m.armed != (armed{"M", "r"}) || m.running.id != "" {
		t.Fatalf("first M only arms: cmd=%v armed=%q", cmd != nil, m.armed)
	}
	if !strings.Contains(ansi.Strip(m.footer()), "press M again to merge r (this deploys)") {
		t.Errorf("footer %q", m.footer())
	}
	m, cmd = press(m, "M")
	if cmd == nil || m.running.id != "r" || m.armed != (armed{}) {
		t.Fatalf("second M merges: cmd=%v running=%q", cmd != nil, m.running.id)
	}
	done := cmd().(actionDoneMsg)
	if done.out != "args: merge r" || done.err == nil {
		t.Errorf("pr.sh: %+v", done)
	}
	next, _ := m.Update(done)
	if p := next.(model).popup; p == nil || p.title != "r · merge failed" || !strings.Contains(p.text, "args: merge r") {
		t.Errorf("refusal popup: %+v", p)
	}
}

func TestAnyOtherKeyCancelsTheMerge(t *testing.T) {
	for _, k := range []string{"j", "esc", "h", "x"} {
		m, _ := press(prBoard("r"), "M", k)
		if m.armed != (armed{}) {
			t.Errorf("%s did not cancel", k)
		}
		m.follow("r")
		m, cmd := press(m, "M")
		if cmd != nil || m.armed != (armed{"M", "r"}) {
			t.Errorf("after %s the next M arms again: cmd=%v armed=%q", k, cmd != nil, m.armed)
		}
	}
}

func TestMergeOnAChangedSelectionArmsThatCard(t *testing.T) {
	m, _ := press(prBoard("r"), "M")
	m.follow("s") // the selection changed with no key press
	m, cmd := press(m, "M")
	if cmd != nil || m.armed != (armed{"M", "s"}) || m.running.id != "" {
		t.Errorf("cmd=%v armed=%q", cmd != nil, m.armed)
	}
}

func TestARefreshThatEndsReadinessDisarms(t *testing.T) {
	m, _ := press(prBoard("r"), "M")
	tasks := []TaskInfo{prTask("r", "pr", "waiting for review", "")}
	next, _ := m.Update(loadedMsg{cols: buildBoard(BuildInput{Tasks: tasks, Now: testNow}, testCfg), tasks: tasks, at: testNow})
	if got := next.(model).armed; got != (armed{}) {
		t.Errorf("still armed: %q", got)
	}
}

func TestMOnACardThatIsNotReadyDoesNothing(t *testing.T) {
	for _, id := range []string{"d", "w"} {
		m, cmd := press(prBoard(id), "M")
		if cmd != nil || m.armed != (armed{}) || m.actErr != "" || m.running.id != "" {
			t.Errorf("%s: cmd=%v err=%q", id, cmd != nil, m.actErr)
		}
	}
}

func TestSummaryPopupKeysAndFooterForPR(t *testing.T) {
	fakePRScript(t, `exit 0`)
	for id, want := range map[string]string{"d": "P open PR", "r": "M merge", "w": ""} {
		m := prBoard(id)
		c, _ := m.selected()
		p := &popup{kind: popupSummary, card: c, summary: Summary{Title: "t"}}
		box := strings.Join(m.popupBox(p).all(), "\n")
		for _, key := range []string{"P open PR", "M merge"} {
			if strings.Contains(box, key) != (key == want) {
				t.Errorf("popup of %s: %q shown wrongly:\n%s", id, key, box)
			}
		}
	}
	m := prBoard("r")
	c, _ := m.selected()
	m.popup = &popup{kind: popupSummary, card: c, summary: Summary{Title: "t"}}
	m, cmd := press(m, "M")
	if cmd != nil || !strings.Contains(strings.Join(m.popupBox(m.popup).all(), "\n"), "press M again to merge r") {
		t.Fatalf("first M in the popup asks in its footer")
	}
	if m, cmd = press(m, "M"); cmd == nil || m.running.id != "r" {
		t.Errorf("second M merges from the popup")
	}
}

func writeFile(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func TestSummaryShowsThePR(t *testing.T) {
	dir := t.TempDir()
	writeFile(t, filepath.Join(dir, "state.json"), `{"url":"u","checks":"fail","review":"changes_requested","ignored":[{"author":"eve","url":"https://x/1"}]}`)
	writeFile(t, filepath.Join(dir, "round-2.json"), `{"replies":[{"comment":7,"class":"held","body":"first paragraph\n\nsecond","hold":true},{"comment":8,"class":"nit","body":"n","hold":false}],"rerun":[5]}`)
	writeFile(t, filepath.Join(dir, "round-1.json"), `{"replies":[{"comment":1,"class":"held","body":"old draft","hold":true},{"comment":2,"class":"fixed"},{"comment":3,"class":"fixed"},{"comment":4,"class":"nit"},{"comment":5,"class":"answered"}],"rerun":[]}`)
	writeFile(t, filepath.Join(dir, "round-10.json"), `{broken`)
	card := Card{ID: "a", Task: prTask("a", "pr", "waiting for review", "")}
	state, _ := os.ReadFile(filepath.Join(dir, "state.json"))
	rounds := readRounds(dir)
	s := projectSummary(SummaryInput{Card: card, PRStateJSON: string(state), Rounds: rounds[:2]})
	for label, want := range map[string]string{"PR": "https://example.test/pr/1", "CI": "fail", "Review": "changes requested"} {
		if it, _ := item(s, label); it.Value != want {
			t.Errorf("%s = %q, want %q", label, it.Value, want)
		}
	}
	for label, want := range map[string]string{
		"Held replies":          "comment 7:|first paragraph||second",
		"Comments not acted on": "eve https://x/1",
		"Rounds":                "round 1: 2 fixed, 1 nit, 1 answered, 1 held|round 2: 1 nit, 1 held, 1 CI rerun",
	} {
		if it, _ := item(s, label); strings.Join(it.Lines, "|") != want {
			t.Errorf("%s = %q, want %q", label, strings.Join(it.Lines, "|"), want)
		}
	}
	if box := strings.Join(renderSummary(s, "f", 100), "\n"); !strings.Contains(box, "second") {
		t.Errorf("the draft is shown in full:\n%s", box)
	}
	// the broken latest round hides the held drafts and its own line, nothing else
	s = projectSummary(SummaryInput{Card: card, Rounds: rounds})
	if _, ok := item(s, "Held replies"); ok {
		t.Error("held drafts of a broken latest round must be hidden")
	}
	if it, _ := item(s, "Rounds"); len(it.Lines) != 2 {
		t.Errorf("rounds = %q", it.Lines)
	}
}

func TestSummaryHidesMissingOrBrokenPRFiles(t *testing.T) {
	card := Card{ID: "a", Task: TaskInfo{Row: TaskRow{ID: "a", Type: "build", Phase: "done"}}}
	for _, state := range []string{"", "{broken", "[]"} {
		s := projectSummary(SummaryInput{Card: card, PRStateJSON: state, Rounds: readRounds(t.TempDir())})
		for _, label := range []string{"PR", "CI", "Review", "Held replies", "Comments not acted on", "Rounds"} {
			if _, ok := item(s, label); ok {
				t.Errorf("state %q shows %s", state, label)
			}
		}
	}
}

func TestLoadSummaryInputReadsThePRFolder(t *testing.T) {
	cfg := testCfg
	cfg.DelegationsDir = t.TempDir()
	writeFile(t, filepath.Join(cfg.DelegationsDir, "a", "task.md"), "# a t\n\nType: build\nPR: https://x/pr/3\nPR round: 1\n")
	writeFile(t, filepath.Join(cfg.DelegationsDir, "a", "pr", "state.json"), `{"checks":"pass"}`)
	writeFile(t, filepath.Join(cfg.DelegationsDir, "a", "pr", "round-1.json"), `{"replies":[],"rerun":[]}`)
	in, err := loadSummaryInput(cfg, Card{ID: "a"})
	if err != nil || in.PRStateJSON == "" || len(in.Rounds) != 1 {
		t.Errorf("err=%v input=%+v", err, in)
	}
	fields, err := readHeaderFields(cfg, []string{"a"}, []string{"PR", "PR round"})
	if err != nil || fields["a"]["PR"] != "https://x/pr/3" || fields["a"]["PR round"] != "1" {
		t.Errorf("header fields: %v %v", fields, err)
	}
}

func TestWatcherIsStartedForATaskInPRWhenNoneIsLive(t *testing.T) {
	cfg := testCfg
	inPR := []TaskInfo{prTask("a", "pr", "waiting for review", "")}
	watcher := []LiveLead{{Name: watcherName, Session: cfg.LeadsSession}}
	starts := func(tasks []TaskInfo, live []LiveLead) bool {
		found := watcherLive(cfg, live)
		return snapshot{Tasks: tasks, WatcherLive: &found}.unwatched()
	}
	if !starts(inPR, nil) || starts(inPR, watcher) || starts(nil, nil) || (snapshot{Tasks: inPR}).unwatched() {
		t.Error("unwatched")
	}
	m := boardModel()
	next, cmd := m.Update(loadedMsg{unwatched: true, at: testNow})
	m = next.(model)
	if cmd == nil || !m.watching {
		t.Fatal("an unwatched PR starts the watcher")
	}
	next, _ = m.Update(watcherDoneMsg{err: os.ErrPermission})
	if m = next.(model); m.watching || m.actErr == "" {
		t.Errorf("a failed start shows on the footer: %q", m.actErr)
	}
}

func TestEnsureWatcherRunsRequestShsStartLine(t *testing.T) {
	cfg := testCfg
	cfg.IntakeDir = t.TempDir()
	log, live := filepath.Join(t.TempDir(), "hc.log"), filepath.Join(t.TempDir(), "live")
	fakeHC(t, `echo "$HC_SESSION $*" >> `+log+`
case "$1" in
  get) [ -f `+live+` ] && echo '{"state":"live"}' || echo '{"state":"missing"}' ;;
  run) touch `+live+` ;;
esac`)
	if err := ensureWatcher(cfg); err != nil {
		t.Fatal(err)
	}
	calls := readFixture(t, log)
	if !strings.Contains(calls, "leads run --bg --no-parent --name delegation-watch env ") || !strings.Contains(calls, "DELEGATIONS_DIR="+cfg.DelegationsDir) {
		t.Errorf("hc calls:\n%s", calls)
	}
}
