package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

var testNow = time.Date(2026, 12, 12, 15, 0, 0, 0, time.Local)

func ids(cards []Card) string {
	out := make([]string, len(cards))
	for i, c := range cards {
		out[i] = c.ID
	}
	return strings.Join(out, " ")
}

func task(id, phase, updated string) TaskInfo {
	return TaskInfo{Row: TaskRow{ID: id, Title: id + " title", Type: "build", Lead: "t-" + id, Phase: phase, Updated: updated, Now: "doing"}, Created: "2026-12-12 10:00"}
}

func TestBuildBoardColumnsRankAndOrder(t *testing.T) {
	live := []LiveLead{
		{Name: "t-new", HCStatus: "working"},
		{Name: "t-old", HCStatus: "working"},
		{Name: "t-prompt", HCStatus: "blocked"},
		{Name: "t-check", HCStatus: "working"},
	}
	tasks := []TaskInfo{
		task("old", "implement", "2026-12-12 14:50"),
		task("new", "implement", "2026-12-12 14:55"),
		task("dead", "implement", "2026-12-12 14:58"),
		task("prompt", "implement", "2026-12-12 14:59"),
		task("check", "verify", "2026-12-12 14:59"),
		task("q", "queued", "2026-12-12 14:00"),
		task("same-b", "implement", "2026-12-12 14:00"),
		task("same-a", "implement", "2026-12-12 14:00"),
		task("ancient", "landed", "2026-12-01 10:00"),
		task("nostamp", "implement", ""),
	}
	cols := buildBoard(BuildInput{Tasks: tasks, Live: live, Now: testNow, Host: "mbp"}, testCfg)
	// Doing: red first (newest first, ties by id, no stamp last), then magenta, then green.
	if got, want := ids(cols[ColDoing]), "dead same-a same-b nostamp prompt new old"; got != want {
		t.Errorf("Doing = %q, want %q", got, want)
	}
	if got, want := ids(cols[ColChecking]), "check"; got != want {
		t.Errorf("Checking = %q, want %q", got, want)
	}
	if got, want := ids(cols[ColPlan]), "q"; got != want {
		t.Errorf("Plan = %q, want %q", got, want)
	}
	if len(cols[ColDone]) != 0 || len(cols[ColNeeds]) != 0 {
		t.Errorf("an old landed task is hidden: Done=%s Needs=%s", ids(cols[ColDone]), ids(cols[ColNeeds]))
	}
}

func TestBuildBoardCardContents(t *testing.T) {
	live := []LiveLead{{Name: "t-a", HCStatus: "working", Machine: "big-mac"}}
	a := task("a", "implement", "2026-12-12 14:48")
	a.Created = "2026-12-12 12:55"
	queued := task("q", "queued", "2026-12-12 14:00")
	queued.After = "a"
	done := task("d", "done", "2026-12-12 14:00")
	done.Row.Now = "committed abc"
	done.Created = "2026-12-12 12:00"
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{a, queued, done}, Live: live, Now: testNow, Host: "mbp"}, testCfg)

	doing := cols[ColDoing][0]
	if doing.View.AgeText != "12m (2h05)" {
		t.Errorf("working card time = %q, want 12m (2h05)", doing.View.AgeText)
	}
	if doing.View.Path != "big-mac/t-a" {
		t.Errorf("a live lead's machine leads the path: %q", doing.View.Path)
	}
	if !doing.LeadLive {
		t.Error("lead with a live terminal must be live")
	}
	q := cols[ColPlan][0]
	if q.View.AgeText != "" || q.View.State.Text != "queued → starts after a" {
		t.Errorf("queued card shows no time and its predecessor: %+v", q.View)
	}
	if q.View.Path != "mbp/t-q" {
		t.Errorf("no live lead: host/lead, got %q", q.View.Path)
	}
	d := cols[ColNeeds][0]
	if d.View.AgeText != "2h00" {
		t.Errorf("done card shows the total alone, from Created to Updated: %q", d.View.AgeText)
	}
}

func TestBuildBoardLegacyStartAndNoTime(t *testing.T) {
	legacy := task("legacy", "implement", "2026-12-12 14:48")
	legacy.Created = ""
	legacy.GoalMod = time.Date(2026, 12, 12, 13, 0, 0, 0, time.Local)
	nostart := task("nostart", "done", "2026-12-12 14:00")
	nostart.Created = ""
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{legacy, nostart}, Now: testNow, Host: "mbp"}, testCfg)
	if got := cols[ColDoing][0].View.AgeText; got != "12m (2h00)" {
		t.Errorf("a task with no Created starts at goal.txt's mtime: %q", got)
	}
	if got := cols[ColNeeds][0].View.AgeText; got != "" {
		t.Errorf("a done card with an unknown start shows no time: %q", got)
	}
}

func TestBuildBoardNoTriageFlag(t *testing.T) {
	flagged := task("flagged", "implement", "2026-12-12 14:59")
	flagged.NoTriage = true
	early := task("early", "plan", "2026-12-12 14:59")
	early.NoTriage = true
	live := []LiveLead{{Name: "t-flagged", HCStatus: "working"}}
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{flagged, early}, Live: live, Now: testNow, Host: "mbp"}, testCfg)
	if !cols[ColDoing][0].View.NoTriage {
		t.Error("a task past plan with a skipped triage is flagged")
	}
	if cols[ColPlan][0].View.NoTriage {
		t.Error("a plan task is never flagged")
	}
}

func TestIntakeCards(t *testing.T) {
	intakes := []IntakeTerm{
		{Name: "intake-2", Address: "t7", Ask: "fix the login", Live: true, ExitCode: -1},
		{Name: "intake-1", Address: "t1", Ask: "settled", Live: false, ExitCode: 0},
		{Name: "intake-3", Address: "t3", Ask: "broken one", Live: false, ExitCode: 1},
		{Name: "intake-4", Address: "t4", Ask: "no task came out", Live: false, ExitCode: 0, NoTask: true},
		{Name: "intake-5", Address: "t5", Ask: "asked a question", Live: false, ExitCode: 0, TaskLaunching: true},
	}
	cols := buildBoard(BuildInput{Intakes: intakes, Now: testNow, Host: "mbp"}, testCfg)
	if got, want := ids(cols[ColPlan]), "intake-3 intake-4 intake-5 intake-2"; got != want {
		t.Fatalf("Plan = %q, want %q (failed first, then the done ones that still need a look; a settled one has no card)", got, want)
	}
	rows := func(c Card) string { return cardLines(c.View, 40, true)[0].Text }
	if r := rows(cols[ColPlan][3]); r != "◌ starting: fix the login" {
		t.Errorf("starting row 1 = %q", r)
	}
	if r := rows(cols[ColPlan][0]); r != "✖ intake failed → Enter" {
		t.Errorf("failed row 1 = %q", r)
	}
	if r := rows(cols[ColPlan][1]); r != "◌ intake done, no task → Enter" {
		t.Errorf("done-without-task row 1 = %q", r)
	}
	if r := rows(cols[ColPlan][2]); r != "◌ intake done, task launching → Enter" {
		t.Errorf("done-task-launching row 1 = %q", r)
	}
	for _, i := range []int{0, 1, 2, 3} { // every intake card shows the user's first words on row 2
		c := cols[ColPlan][i]
		if row2 := cardLines(c.View, 40, false)[1].Text; strings.TrimSpace(row2) != c.Intake.Ask || c.Intake.Ask == "" {
			t.Errorf("%s row 2 = %q, want the ask %q", c.ID, row2, c.Intake.Ask)
		}
	}
	if c := cols[ColPlan][3]; c.Kind != cardIntake || c.Intake.Address != "t7" {
		t.Errorf("intake card must carry its terminal: %+v", c)
	}
}

func TestTaskIDInOutput(t *testing.T) {
	exists := func(id string) bool { return id == "b-1212-fix-login" || id == "r-0101-x" }
	tests := []struct {
		name, out, want string
	}{
		{"a launched task", "Delegated: b-1212-fix-login (build)\nstop point: x", "b-1212-fix-login"},
		{"id at the start of the output", "r-0101-x started", "r-0101-x"},
		{"trailing punctuation is not the id", "see b-1212-fix-login.", "b-1212-fix-login"},
		{"an id with no folder does not count", "b-1212-nope is not here", ""},
		{"the first existing id wins over a missing one", "b-9999-gone then r-0101-x", "r-0101-x"},
		{"an id inside a longer word does not count", "orb-1212-fix-login", ""},
		{"no id", "I could not decide, which repo?", ""},
		{"a task id needs four digits", "b-12-fix-login", ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := taskIDInOutput(tt.out, exists); got != tt.want {
				t.Errorf("got %q, want %q", got, tt.want)
			}
		})
	}
}

func TestSettleIntakesRemovesOnlyThoseWhoseTaskHasLeftLaunching(t *testing.T) {
	log := filepath.Join(t.TempDir(), "calls")
	fakeHC(t, `echo "$@" >> `+log+`
case "$1 $2" in
  "read t1") echo "Delegated b-1212-fix-login" ;;
  "read t2") echo "I need to know which repo" ;;
  "read t5") echo "Delegated b-1213-launching, one question first" ;;
esac`)
	cfg := testCfg // testdata/delegations: b-1212-fix-login is in check, b-1213-launching is launching
	intakes := []IntakeTerm{
		{Name: "intake-1", Address: "t1", ExitCode: 0},
		{Name: "intake-2", Address: "t2", ExitCode: 0},
		{Name: "intake-3", Address: "t3", ExitCode: 1},
		{Name: "intake-4", Address: "t4", Live: true, ExitCode: -1},
		{Name: "intake-5", Address: "t5", ExitCode: 0},
	}
	phases := map[string]string{"b-1212-fix-login": "check", "b-1213-launching": "launching"}
	kept, errs := settleIntakes(cfg, intakes, phases)
	if len(errs) != 0 {
		t.Fatalf("errors: %v", errs)
	}
	var names []string
	for _, k := range kept {
		names = append(names, fmt.Sprintf("%s:no-task=%v,launching=%v", k.Name, k.NoTask, k.TaskLaunching))
	}
	want := "intake-2:no-task=true,launching=false intake-3:no-task=false,launching=false intake-4:no-task=false,launching=false intake-5:no-task=false,launching=true"
	if got := strings.Join(names, " "); got != want {
		t.Errorf("kept = %q\nwant   %q", got, want)
	}
	b, _ := os.ReadFile(log)
	calls := string(b)
	if !strings.Contains(calls, "rm t1") {
		t.Errorf("t1 (its task left launching) is removed:\n%s", calls)
	}
	for _, addr := range []string{"t2", "t3", "t4", "t5"} {
		if strings.Contains(calls, "rm "+addr) {
			t.Errorf("%s must not be removed:\n%s", addr, calls)
		}
	}
	if strings.Contains(calls, "intake-") {
		t.Errorf("address-based calls only:\n%s", calls)
	}
}

func TestNextIntakeName(t *testing.T) {
	tests := []struct {
		have []string
		want string
	}{
		{nil, "intake-1"},
		{[]string{"intake-1", "intake-2"}, "intake-3"},
		{[]string{"intake-2"}, "intake-1"},
		{[]string{"intake-1", "intake-3"}, "intake-2"},
		{[]string{"t-b-1", "intake-1"}, "intake-2"},
	}
	for _, tt := range tests {
		if got := nextIntakeName(tt.have); got != tt.want {
			t.Errorf("have %v: got %s, want %s", tt.have, got, tt.want)
		}
	}
}

func TestIntakeArgs(t *testing.T) {
	cfg := testCfg
	long := strings.Repeat("word ", 20) + "\nsecond line"
	args := intakeArgs(cfg, intakeRequest{Name: "intake-4", Cwd: "/work/app", Text: long})
	head := strings.Join(args[:7], " ")
	if want := "run --bg --no-parent --name intake-4 --label role=intake"; !strings.HasPrefix(head, want) {
		t.Errorf("head = %q, want prefix %q", head, want)
	}
	ask := strings.TrimPrefix(args[8], "ask=")
	if runeLen(ask) != askLabelMax || strings.Contains(ask, "\n") {
		t.Errorf("ask label must be the first 40 characters on one line, got %q", ask)
	}
	tail := args[9:]
	if got := strings.Join(tail[:4], " "); got != "--cwd /work/app claude -p" {
		t.Errorf("cwd and the intake command = %q", got)
	}
	if last := tail[len(tail)-1]; last != "/delegate "+long {
		t.Errorf("the prompt is /delegate plus the text verbatim, got %q", last)
	}
}

func TestIntakeArgsUseHarloIntakeCmd(t *testing.T) {
	cfg := testCfg
	cfg.IntakeCmd = "stub-intake --flag"
	args := intakeArgs(cfg, intakeRequest{Name: "intake-1", Cwd: "/w", Text: "hi"})
	if got := strings.Join(args[9:], "|"); got != "--cwd|/w|stub-intake|--flag|/delegate hi" {
		t.Errorf("args tail = %q", got)
	}
}

func TestDistinctRepos(t *testing.T) {
	mk := func(id, repo, updated string) TaskInfo {
		return TaskInfo{Row: TaskRow{ID: id, Updated: updated}, Repo: repo}
	}
	tasks := []TaskInfo{
		mk("a", "/w/app", "2026-12-10 10:00"),
		mk("b", "-", "2026-12-12 10:00"),
		mk("c", "/w/other", "2026-12-12 09:00"),
		mk("d", "/w/app", "2026-12-12 08:00"),
		mk("e", "", "2026-12-12 07:00"),
	}
	if got := strings.Join(distinctRepos(tasks), " "); got != "/w/other /w/app" {
		t.Errorf("repos = %q, want newest first, distinct, no - or empty", got)
	}
}

func TestNoTriage(t *testing.T) {
	tests := []struct {
		name string
		md   string
		want bool
	}{
		{"heading without a Verdict line", "# x\n\n## Triage\nComplexity: low\n\n## Plan\n", true},
		{"Verdict line under it", "## Triage\nVerdict: proceed\n", false},
		{"the ## Verdict section does not count", "## Triage\nx\n\n## Verdict\nVerdict: PASS round 1\n", true},
		{"no Triage heading", "## Plan\nVerdict: x\n", false},
	}
	for _, tt := range tests {
		if got := noTriage(tt.md); got != tt.want {
			t.Errorf("%s: got %v, want %v", tt.name, got, tt.want)
		}
	}
}

func TestParseHCList(t *testing.T) {
	out := `{"hidden_finished":0,"terminals":[
	 {"name":"t-live1","state":"live","status":"working","machine":"mbp"},
	 {"state":"live","status":"idle"},
	 {"name":"t-live2","state":"live","status":{"app":"x"}},
	 {"address":"t9","name":"t-fin","state":"finished","exit_code":0}]}`
	terms, err := parseHCList(out)
	if err != nil || len(terms) != 4 {
		t.Fatalf("parse: %v, %d terminals", err, len(terms))
	}
	if statusText(terms[0].Status) != "working" || terms[0].Machine != "mbp" {
		t.Errorf("first terminal: %+v", terms[0])
	}
	if statusText(terms[2].Status) != "" {
		t.Error("a status that is not a string reads as none")
	}
	if terms[3].Address != "t9" {
		t.Errorf("address must parse, got %q", terms[3].Address)
	}
	if terms[3].ExitCode == nil || *terms[3].ExitCode != 0 {
		t.Error("exit_code 0 must parse")
	}
	if _, err := parseHCList("not json"); err == nil {
		t.Error("bad JSON must be an error")
	}
}

func TestParseTaskRows(t *testing.T) {
	fs := fieldSep
	out := "b-1" + fs + "Title" + fs + "build" + fs + "t-b-1" + fs + "check" + fs + "2026-12-12 14:00" + fs + "now" + fs + "q?" + fs + "rec\n" +
		"b-2" + fs + "T2" + fs + "research" + fs + "" + fs + "plan" + fs + "" + fs + "" + fs + "" + fs + "\n"
	rows := parseTaskRows(out)
	if len(rows) != 2 {
		t.Fatalf("rows = %d", len(rows))
	}
	if rows[0] != (TaskRow{"b-1", "Title", "build", "t-b-1", "check", "2026-12-12 14:00", "now", "q?", "rec"}) {
		t.Errorf("row 0 = %+v", rows[0])
	}
	if rows[1].ID != "b-2" || rows[1].Lead != "" || rows[1].Phase != "plan" {
		t.Errorf("empty fields must survive: %+v", rows[1])
	}
}

func TestLoadTasksReadsTheFixtureDirThroughTheSharedParser(t *testing.T) {
	if _, err := skillsDir(); err != nil {
		t.Skip("skills/delegate not found: " + err.Error())
	}
	cfg := testCfg
	tasks, err := loadTasks(cfg, testNow)
	if err != nil {
		t.Fatal(err)
	}
	byID := map[string]TaskInfo{}
	for _, ti := range tasks {
		byID[ti.Row.ID] = ti
	}
	if _, ok := byID["r-1211-old-done"]; ok {
		t.Error("a done task older than DONE_DAYS is dropped")
	}
	login, ok := byID["b-1212-fix-login"]
	if !ok {
		t.Fatalf("fixture task missing, got %v", tasks)
	}
	if login.Row.Phase != "check" || login.Row.Type != "build" || login.Row.Lead != "t-b-1212-fix-login-2" || login.Row.Title != "Fix the login redirect loop" {
		t.Errorf("row fields: %+v", login.Row)
	}
	if login.Created != "2026-12-12 11:55" || login.Repo != "/home/fixture/Work/mine/app" {
		t.Errorf("header fields via task_field: created %q repo %q", login.Created, login.Repo)
	}
	if login.NoTriage {
		t.Error("the fixture has a Verdict under Triage")
	}
	q := byID["b-1210-queued"]
	if q.After != "b-1212-fix-login" {
		t.Errorf("After: = %q", q.After)
	}
	if !q.NoTriage {
		t.Error("the queued fixture has a Triage heading and no Verdict: flagged in the data, shown only past plan")
	}
	if os.Getenv("DELEGATIONS_DIR") != "" {
		t.Log("DELEGATIONS_DIR is set in the environment; the test passes the fixture dir explicitly")
	}
}

func TestSettleKeepsTheIntakeWhenThePhaseIsUnknown(t *testing.T) {
	fakeHC(t, `[ "$1" = read ] && echo "Delegated b-1212-fix-login"; exit 0`)
	intakes := []IntakeTerm{{Name: "intake-1", Address: "t1", ExitCode: 0}}
	for name, phases := range map[string]map[string]string{"task missing from the map": {"other": "check"}, "loadTasks failed (nil map)": nil} {
		kept, _ := settleIntakes(testCfg, intakes, phases)
		if len(kept) != 1 || !kept[0].TaskLaunching {
			t.Errorf("%s: the intake must stay as task launching, got %+v", name, kept)
		}
	}
}
