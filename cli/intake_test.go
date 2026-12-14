package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestIdWords(t *testing.T) {
	tests := []struct{ id, want string }{
		{"b-1213-fix-login-redirect", "fix login redirect"},
		{"r-0101-who-owns-the-doc", "who owns the doc"},
		{"b-1213-fix-login-2", "fix login 2"},
		{"custom-id", "custom id"},
		{"1213-invites-work-cp-hub", "invites work cp hub"},
		{"1213-fix-login-2", "fix login 2"},
		{"0101-x", "x"},
	}
	for _, tt := range tests {
		if got := idWords(tt.id); got != tt.want {
			t.Errorf("idWords(%q) = %q, want %q", tt.id, got, tt.want)
		}
	}
}

func TestListIntakesFromHC(t *testing.T) {
	log := t.TempDir() + "/calls"
	fakeHC(t, `echo "$HC_SESSION $*" >> `+log+`
echo '{"terminals":[
 {"name":"intake-b-1213-live","address":"t1","state":"live"},
 {"name":"intake-b-1213-bad","address":"t2","state":"finished","exit_code":3},
 {"name":"intake-b-1213-killed","address":"t3","state":"finished"},
 {"name":"intake-b-1213-ok","address":"t4","state":"finished","exit_code":0},
 {"name":"intake-b-1213-notask","address":"t7","state":"finished","exit_code":0},
 {"name":"other","address":"t5","state":"live"},
 {"address":"t6","state":"live"}]}'`)
	cfg := testCfg
	cfg.LeadsSession = "scratch-leads"
	cfg.DelegationsDir = t.TempDir()
	os.MkdirAll(filepath.Join(cfg.DelegationsDir, "b-1213-ok"), 0o755)
	os.WriteFile(filepath.Join(cfg.DelegationsDir, "b-1213-ok", "task.md"), []byte("# x"), 0o644)
	terms, err := listIntakes(cfg)
	if err != nil {
		t.Fatal(err)
	}
	var got []string
	for _, x := range terms {
		got = append(got, x.ID+":"+x.Address+":"+map[bool]string{true: "live", false: "done"}[x.Live])
	}
	if want := "b-1213-live:t1:live b-1213-bad:t2:done b-1213-killed:t3:done b-1213-notask:t7:done"; strings.Join(got, " ") != want {
		t.Errorf("intakes = %q, want %q (names intake-<id> only; one that exited 0 and left a task.md is the watcher's to remove, one that left none stays)", strings.Join(got, " "), want)
	}
	if calls := readFile(t, log); !strings.Contains(calls, "scratch-leads ls --json --all --label role=intake") {
		t.Errorf("one hc ls, all terminals of role=intake, in the leads session:\n%s", calls)
	}
	if !terms[3].NoTask || terms[0].NoTask || terms[1].NoTask {
		t.Errorf("an exit 0 with no task.md is NoTask: %+v", terms)
	}
	if terms[1].ExitCode != 3 || terms[2].ExitCode != -1 {
		t.Errorf("exit codes: %d, %d (-1 when hc gives none)", terms[1].ExitCode, terms[2].ExitCode)
	}
}

func TestIntakeCards(t *testing.T) {
	terms := []IntakeTerm{
		{ID: "b-1213-live", Address: "t1", Live: true, ExitCode: -1},
		{ID: "b-1213-has-task", Address: "t2", Live: true, ExitCode: -1},
		{ID: "b-1213-bad", Address: "t3", ExitCode: 3},
		{ID: "b-1213-killed", Address: "t4", ExitCode: -1},
		{ID: "b-1213-has-task", Address: "t5", ExitCode: 1},
	}
	cols := buildBoard(BuildInput{Intakes: terms, Tasks: []TaskInfo{task("b-1213-has-task", "launching", "2026-12-12 14:00")}, Now: testNow, Host: "mbp"}, testCfg)
	byID := map[string]Card{}
	for _, c := range cols[ColPlan] {
		if c.Kind == cardIntake {
			byID[c.Intake.Address] = c
		}
	}
	if _, ok := byID["t2"]; ok {
		t.Error("a live intake whose task has its own card is not shown twice")
	}
	live := byID["t1"]
	rows := texts(cardLines(live.View, 40, false))
	if want := "◌ intake|  live|  intake|  –"; strings.Join(rows, "|") != want {
		t.Errorf("live intake rows = %q, want %q", strings.Join(rows, "|"), want)
	}
	for _, addr := range []string{"t3", "t4", "t5"} {
		c, ok := byID[addr]
		if !ok {
			t.Errorf("failed intake %s needs a card", addr)
			continue
		}
		if r := texts(cardLines(c.View, 40, false))[0]; r != "✖ intake failed → Enter" || c.View.State.Rank != 0 {
			t.Errorf("failed intake row 1 = %q rank %d", r, c.View.State.Rank)
		}
	}
	if c := byID["t1"]; c.ID != "intake-b-1213-live" || c.Col != ColPlan {
		t.Errorf("card id %q col %d", c.ID, c.Col)
	}
}

func TestPausedTasksGetTheirKind(t *testing.T) {
	q := task("b-1-q", "paused", "2026-12-12 14:00")
	q.Row.Now = "intake question"
	l := task("b-2-l", "paused", "2026-12-12 14:00")
	l.Row.Now = "can't launch: repo not trusted"
	p := task("b-3-p", "paused", "2026-12-12 14:00")
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{q, l, p}, Now: testNow, Host: "mbp"}, testCfg)
	got := map[string]string{}
	for _, c := range cols[ColNeeds] {
		got[c.ID] = c.Pause
	}
	if got["b-1-q"] != "question" || got["b-2-l"] != "cantlaunch" || got["b-3-p"] != "" {
		t.Errorf("pause kinds = %v", got)
	}
	for _, c := range cols[ColNeeds] {
		if c.ID == "b-2-l" {
			if r := texts(cardLines(c.View, 60, false))[0]; !strings.HasPrefix(r, "✖ can't launch → repo not trusted") {
				t.Errorf("can't launch row 1 = %q", r)
			}
		}
	}
}

func TestNoTaskIntakeCard(t *testing.T) {
	cols := buildBoard(BuildInput{Intakes: []IntakeTerm{{ID: "b-1213-notask", Address: "t7", NoTask: true}}, Now: testNow, Host: "mbp"}, testCfg)
	c := cols[ColPlan][0]
	if r := texts(cardLines(c.View, 40, false))[0]; r != "✖ intake made no task → Enter" || c.View.State.Rank != 0 {
		t.Errorf("row 1 = %q rank %d", r, c.View.State.Rank)
	}
}

func pausedTask(id, now string) TaskInfo {
	t := task(id, "paused", "2026-12-12 14:00")
	t.Row.Now = now
	return t
}

func TestAnsweredQuestionMovesToPlanWhileTheAnswerIsPendingOrResuming(t *testing.T) {
	pending := Request{Name: "20261214-100000-1.md", ID: "1214-q", Answer: "yes", Body: "the legacy cookie, please\nand more"}
	tests := []struct {
		name      string
		requests  []Request
		intakes   []IntakeTerm
		wantCol   Column
		wantRow1  string
		wantTitle string
	}{
		{"no answer yet", nil, nil, ColNeeds, "? → answer the intake question", ""},
		{"a pending answer", []Request{pending}, nil, ColPlan, "◌ answered → resuming", "the legacy cookie, please and more"},
		{"a live intake of the task", nil, []IntakeTerm{{ID: "1214-q", Address: "t1", Live: true, ExitCode: -1}}, ColPlan, "◌ answered → resuming", ""},
		{"a request for another task", []Request{{Name: "x.md", ID: "other", Answer: "yes", Body: "x"}}, nil, ColNeeds, "? → answer the intake question", ""},
		{"a finished intake is not live", nil, []IntakeTerm{{ID: "1214-q", Address: "t1", ExitCode: 3}}, ColNeeds, "? → answer the intake question", ""},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			tk := pausedTask("1214-q", "intake question")
			cols := buildBoard(BuildInput{Tasks: []TaskInfo{tk}, Requests: tt.requests, Intakes: tt.intakes, Now: testNow, Host: "mbp"}, testCfg)
			var card Card
			for _, col := range cols {
				for _, c := range col {
					if c.ID == "1214-q" {
						card = c
					}
				}
			}
			if card.ID == "" || card.Col != tt.wantCol {
				t.Fatalf("task card in column %d, want %d (cols: %v)", card.Col, tt.wantCol, cols)
			}
			if row1 := texts(cardLines(card.View, 60, false))[0]; !strings.HasPrefix(row1, tt.wantRow1) {
				t.Errorf("row 1 = %q, want it to start with %q", row1, tt.wantRow1)
			}
			if tt.wantTitle != "" && !strings.Contains(strings.Join(texts(cardLines(card.View, 60, false)), "|"), tt.wantTitle) {
				t.Errorf("row 2 = %q, want the answer's words %q", texts(cardLines(card.View, 60, false))[1], tt.wantTitle)
			}
			if tt.wantCol == ColPlan && (card.View.State.Rank != 4 || card.Answered != "answer") {
				t.Errorf("answered cards are dim: rank %d answered %q", card.View.State.Rank, card.Answered)
			}
		})
	}
}

func TestRetryingCantLaunchTaskMovesToPlan(t *testing.T) {
	tk := pausedTask("1214-l", "can't launch: repo not trusted")
	retry := Request{Name: "20261214-100000-1.md", ID: "1214-l", Body: "-"}
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{tk}, Requests: []Request{retry}, Now: testNow, Host: "mbp"}, testCfg)
	var card Card
	for _, c := range cols[ColPlan] {
		if c.ID == "1214-l" {
			card = c
		}
	}
	if card.ID == "" {
		t.Fatalf("a pending retry puts the task in Plan: %v", cols)
	}
	rows := texts(cardLines(card.View, 60, false))
	if !strings.HasPrefix(rows[0], "◌ retrying") || card.Answered != "retry" {
		t.Errorf("row 1 = %q answered %q", rows[0], card.Answered)
	}
	if !strings.Contains(rows[1], "1214-l title") {
		t.Errorf("a retry's body is -: row 2 keeps the task title, got %q", rows[1])
	}
	cols = buildBoard(BuildInput{Tasks: []TaskInfo{tk}, Intakes: []IntakeTerm{{ID: "1214-l", Live: true, ExitCode: -1}}, Now: testNow, Host: "mbp"}, testCfg)
	if len(cols[ColNeeds]) != 0 || len(cols[ColPlan]) != 1 || !strings.HasPrefix(texts(cardLines(cols[ColPlan][0].View, 60, false))[0], "◌ retrying") {
		t.Errorf("a live intake of the task: retrying in Plan, not Needs you: %v", cols)
	}
}

func TestFollowUpRequestsAndIntakesOfATaskAreNotCardsOfTheirOwn(t *testing.T) {
	tk := pausedTask("1214-q", "intake question")
	cols := buildBoard(BuildInput{
		Tasks:    []TaskInfo{tk},
		Requests: []Request{{Name: "a.md", ID: "1214-q", Answer: "yes", Body: "x"}, {Name: "b.md", Body: "a new task"}},
		Now:      testNow, Host: "mbp",
	}, testCfg)
	var kinds []string
	for _, c := range cols[ColPlan] {
		kinds = append(kinds, map[cardKind]string{cardTask: "task", cardRequest: "request"}[c.Kind]+":"+c.ID)
	}
	if got := strings.Join(kinds, " "); got != "task:1214-q request:b.md" {
		t.Errorf("Plan = %q: the follow-up Request of a task with a card is hidden, a new one stays", got)
	}
}

func TestAfterTheResumeTheTasksOwnStatusTakesOver(t *testing.T) {
	tk := task("1214-q", "implement", "2026-12-12 14:00") // the intake relaunched it
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{tk}, Intakes: []IntakeTerm{{ID: "1214-q", Live: true, ExitCode: -1}}, Live: []LiveLead{{Name: "t-1214-q", HCStatus: "working"}}, Now: testNow, Host: "mbp"}, testCfg)
	if len(cols[ColDoing]) != 1 || cols[ColDoing][0].Answered != "" {
		t.Errorf("not paused any more: the normal card in Doing: %v", cols)
	}
}
