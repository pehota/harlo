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
