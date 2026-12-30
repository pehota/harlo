package main

import (
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"strconv"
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

// at is a time of testNow's day.
func at(hour, min int) time.Time { return time.Date(2026, 12, 12, hour, min, 0, 0, time.Local) }

func TestBuildBoardCardContents(t *testing.T) {
	live := []LiveLead{{Name: "t-a", HCStatus: "working", Machine: "big-mac"}}
	a := task("a", "implement", "2026-12-12 14:48")
	a.Started, a.StatusSince = at(13, 10), at(14, 40)
	queued := task("q", "queued", "2026-12-12 14:00")
	queued.After, queued.StatusSince = "a", at(14, 0)
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{a, queued}, Live: live, Now: testNow, Host: "mbp"}, testCfg)

	doing := cols[ColDoing][0]
	if doing.View.AgeText != "20m (1h50)" {
		t.Errorf("working card time = %q, want the time in status (cycle time)", doing.View.AgeText)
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
}

// Every task here: created 10:00, started 11:00, its status since 14:00, last update 14:30, 45m of agents.
func TestTheTimesOfEachColumn(t *testing.T) {
	agent := 2700
	started, since := at(11, 0), at(14, 0)
	going := taskTimes{Status: 60, Lead: 300, Cycle: 240, Agent: 45}
	over := taskTimes{Status: 60, Lead: 270, Cycle: 210, Agent: 45}
	unknown := ageUnknown
	tests := []struct {
		name  string
		phase string
		edit  func(*TaskInfo)
		col   Column
		want  string
		times taskTimes
	}{
		{name: "plan", phase: "plan", col: ColPlan, want: "1h (4h00)", times: going},
		{name: "doing", phase: "implement", col: ColDoing, want: "1h (4h00)", times: going},
		{name: "checking", phase: "verify", col: ColChecking, want: "1h (4h00)", times: going},
		{name: "paused", phase: "paused", col: ColNeeds, want: "1h (4h00)", times: going},
		{name: "done build waits to land", phase: "done", col: ColNeeds, want: "1h (4h00)", times: going},
		{name: "landing", phase: "landing", col: ColNeeds, want: "1h (4h00)", times: going},
		{name: "pr", phase: "pr", col: ColChecking, want: "1h (4h00)", times: going},
		{name: "landed", phase: "landed", col: ColDone, want: "4h30 (3h30)", times: over},
		{name: "research done", phase: "done", edit: func(t *TaskInfo) { t.Row.Type = "research" }, col: ColDone, want: "4h30 (3h30)", times: over},
		{name: "stopped build", phase: "done", edit: func(t *TaskInfo) { t.Row.Now = "stopped by him" }, col: ColDone, want: "4h30 (3h30)", times: over},
		{name: "queued", phase: "queued", edit: func(t *TaskInfo) { t.Started = time.Time{} }, col: ColPlan, want: "",
			times: taskTimes{Status: 60, Lead: 300, Cycle: unknown, Agent: 45}},
		{name: "no saved start", phase: "implement", edit: func(t *TaskInfo) { t.Started = time.Time{} }, col: ColDoing, want: "1h",
			times: taskTimes{Status: 60, Lead: 300, Cycle: unknown, Agent: 45}},
		{name: "no saved status time", phase: "implement", edit: func(t *TaskInfo) { t.StatusSince = time.Time{} }, col: ColDoing, want: "(4h00)",
			times: taskTimes{Status: unknown, Lead: 300, Cycle: 240, Agent: 45}},
		{name: "no log: never the lead time", phase: "implement", edit: func(t *TaskInfo) { t.Started, t.StatusSince = time.Time{}, time.Time{} }, col: ColDoing, want: "",
			times: taskTimes{Status: unknown, Lead: 300, Cycle: unknown, Agent: 45}},
		{name: "done without a log", phase: "landed", edit: func(t *TaskInfo) { t.Started, t.StatusSince = time.Time{}, time.Time{} }, col: ColDone, want: "4h30",
			times: taskTimes{Status: unknown, Lead: 270, Cycle: unknown, Agent: 45}},
		{name: "done with a start and no Created", phase: "landed", edit: func(t *TaskInfo) { t.Created = "" }, col: ColDone, want: "(3h30)",
			times: taskTimes{Status: 60, Lead: unknown, Cycle: 210, Agent: 45}},
		{name: "no Created starts at goal.txt's mtime", phase: "landed", edit: func(t *TaskInfo) { t.Created, t.GoalMod = "", at(12, 30) }, col: ColDone, want: "2h00 (3h30)",
			times: taskTimes{Status: 60, Lead: 120, Cycle: 210, Agent: 45}},
		{name: "a start within the minute of the end is 0", phase: "landed", edit: func(t *TaskInfo) { t.Started = at(14, 30).Add(30 * time.Second) }, col: ColDone, want: "4h30 (0m)",
			times: taskTimes{Status: 60, Lead: 270, Cycle: 0, Agent: 45}},
		{name: "agents never above the lead time", phase: "landed", edit: func(t *TaskInfo) { t.Created = "2026-12-12 14:00" }, col: ColDone, want: "30m (3h30)",
			times: taskTimes{Status: 60, Lead: 30, Cycle: 210, Agent: 30}},
		{name: "unknown agent time", phase: "landed", edit: func(t *TaskInfo) { t.AgentSeconds = nil }, col: ColDone, want: "4h30 (3h30)",
			times: taskTimes{Status: 60, Lead: 270, Cycle: 210, Agent: unknown}},
	}
	for _, tt := range tests {
		ti := task("a", tt.phase, "2026-12-12 14:30")
		ti.Started, ti.StatusSince, ti.AgentSeconds = started, since, &agent
		if tt.edit != nil {
			tt.edit(&ti)
		}
		c := taskCard(ti, BuildInput{Tasks: []TaskInfo{ti}, Now: testNow, Host: "mbp"}, testCfg)
		if c.Col != tt.col || c.View.AgeText != tt.want || c.Times != tt.times {
			t.Errorf("%s: column %d time %q %+v, want %d %q %+v", tt.name, c.Col, c.View.AgeText, c.Times, tt.col, tt.want, tt.times)
		}
	}
}

func TestANarrowColumnKeepsTheTimeAt80Columns(t *testing.T) {
	tests := []struct {
		name        string
		phase       string
		lead, since time.Duration // before the end of a done task (12:00) and before now
		cycle       time.Duration
		want        string
	}{
		{"the pair takes the state word's room", "landed", 990 * time.Minute, 0, 77 * time.Minute, "✓ 16h30 (1h17)"},
		{"a pair that fits beside the ellipsis", "landed", 2 * time.Hour, 0, 45 * time.Minute, "✓ … 2h00 (45m)"},
		{"a pair too wide leaves the first time", "landed", 243 * time.Hour, 0, 725 * time.Hour, "✓ landed 10d3h"},
		{"an open card's pair takes the state word's room", "implement", 0, 12 * time.Minute, 2399 * time.Hour, "▶ 12m (99d23h)"},
		{"an open card's pair too wide leaves the time in status", "implement", 0, 123 * 24 * time.Hour, 2399 * time.Hour, "▶ doing   123d"},
	}
	for _, tt := range tests {
		ti := task("a", tt.phase, "2026-12-12 12:00")
		end := at(12, 0)
		if tt.phase != "landed" {
			ti.Row.Updated, end = "2026-12-12 14:59", testNow
			ti.StatusSince = testNow.Add(-tt.since)
		}
		ti.Created, ti.Started = stampOf(end.Add(-tt.lead)), end.Add(-tt.cycle)
		live := []LiveLead{{Name: "t-a", HCStatus: "working"}}
		c := taskCard(ti, BuildInput{Tasks: []TaskInfo{ti}, Live: live, Now: testNow, Host: "mbp"}, testCfg)
		rows, _ := cardRowOne(c.View, cellWidth(80), false)
		if rows[0] != tt.want {
			t.Errorf("%s: row 1 = %q, want %q", tt.name, rows[0], tt.want)
		}
	}
}

func TestLoadTasksReadsAgentSecondsOfClosedTasks(t *testing.T) {
	if _, err := skillsDir(); err != nil {
		t.Skip("skills/delegate not found: " + err.Error())
	}
	dir := t.TempDir()
	write := func(path, body string) {
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	add := func(id, phase, scorecard string) {
		write(filepath.Join(dir, id, "task.md"), "# "+id+" T\n\nStatus: "+phase+" | Now: x | Next: - | Blocked on: - | Updated: 2026-12-12 14:00\nType: build | Lead: t-"+id+"\nRepo: /r | Worktree: -\n")
		if scorecard != "" {
			write(filepath.Join(dir, id, "scorecard.md"), "| key | value |\n|---|---|\n| total_seconds | 7200 |\n"+scorecard)
		}
	}
	add("b-done", "done", "| agent_seconds | 2707 |\n")
	add("b-landed", "landed", "| agent_seconds | 60 |\n")
	add("b-na", "done", "| agent_seconds | n/a (no lead transcript) |\n")
	add("b-norow", "done", "| lead_sessions | 1 |\n")
	add("b-nofile", "done", "")
	add("b-open", "implement", "| agent_seconds | 2707 |\n")
	cfg := testCfg
	cfg.DelegationsDir = dir
	tasks, err := loadTasks(cfg, testNow)
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]string{}
	for _, ti := range tasks {
		got[ti.Row.ID] = "unknown"
		if ti.AgentSeconds != nil {
			got[ti.Row.ID] = strconv.Itoa(*ti.AgentSeconds)
		}
	}
	want := map[string]string{"b-done": "2707", "b-landed": "60", "b-na": "unknown", "b-norow": "unknown", "b-nofile": "unknown", "b-open": "unknown"}
	if !maps.Equal(got, want) {
		t.Errorf("agent seconds = %v, want %v", got, want)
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
	 {"name":"t-fin","state":"finished"}]}`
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
	if _, err := parseHCList("not json"); err == nil {
		t.Error("bad JSON must be an error")
	}
}

func TestParseTaskRows(t *testing.T) {
	fs := fieldSep
	out := "b-1" + fs + "Title" + fs + "build" + fs + "t-b-1" + fs + "check" + fs + "2026-12-12 14:00" + fs + "now" + fs + "q?" + fs + "rec" + fs + "nxt" + fs + "him\n" +
		"b-2" + fs + "T2" + fs + "research" + fs + "" + fs + "plan" + fs + "" + fs + "" + fs + "" + fs + "" + fs + "" + fs + "\n"
	rows := parseTaskRows(out)
	if len(rows) != 2 {
		t.Fatalf("rows = %d", len(rows))
	}
	if rows[0] != (TaskRow{"b-1", "Title", "build", "t-b-1", "check", "2026-12-12 14:00", "now", "q?", "rec", "nxt", "him"}) {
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

func blockedTask(blocker, mode string) TaskInfo {
	b := task("blk", "paused", "2026-12-12 14:50")
	b.Row.Now = "waits for the fix"
	b.Row.Next = "rebase, re-run checks"
	b.BlockedBy, b.OnUnblock = blocker, mode
	return b
}

func TestBlockedCardShowsWhatItWaitsOnFromTheBlockersRow(t *testing.T) {
	live := []LiveLead{{Name: "t-1218-build-fix", HCStatus: "working"}}
	fix := func(phase, now string, lead string) TaskInfo {
		f := task("1218-build-fix", phase, "2026-12-12 14:55")
		f.Row.Now, f.Row.Lead = now, lead
		return f
	}
	tests := []struct {
		name    string
		blocker []TaskInfo
		mode    string
		want    State
	}{
		{"blocker working", []TaskInfo{fix("implement", "doing", "t-1218-build-fix")}, "resume", State{4, "·", "blocked by fix → auto"}},
		{"blocker working, ask", []TaskInfo{fix("implement", "doing", "t-1218-build-fix")}, "ask", State{4, "·", "blocked by fix → your call"}},
		{"blocker done waits for landing", []TaskInfo{fix("done", "committed abc", "t-1218-build-fix")}, "resume", State{4, "·", "resumes when fix lands"}},
		{"blocker landing", []TaskInfo{fix("landing", "landing", "t-1218-build-fix")}, "resume", State{4, "·", "resumes when fix lands"}},
		{"blocker landed, ask", []TaskInfo{fix("landed", "landed", "t-1218-build-fix")}, "ask", State{1, "?", "fix landed → rebase, re-run checks"}},
		{"blocker stopped", []TaskInfo{fix("done", "stopped by him", "t-1218-build-fix")}, "resume", State{1, "✖", "blocker fix stopped → rebase, re-run checks"}},
		{"blocker cancelled", []TaskInfo{fix("done", "cancelled, b-1 never launched", "")}, "ask", State{1, "✖", "blocker fix stopped → rebase, re-run checks"}},
		{"blocker lead dead", []TaskInfo{fix("implement", "doing", "t-gone")}, "resume", State{1, "✖", "blocker fix stopped → rebase, re-run checks"}},
		{"blocker missing", nil, "resume", State{1, "✖", "blocker fix stopped → rebase, re-run checks"}},
		{"blocker landed long ago (only its phase is known)", func() []TaskInfo { return nil }(), "ask", State{1, "?", "fix landed → rebase, re-run checks"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			b := blockedTask("1218-build-fix", tt.mode)
			if tt.name == "blocker landed long ago (only its phase is known)" {
				b.BlockerPhase = "landed"
			}
			cols := buildBoard(BuildInput{Tasks: append([]TaskInfo{b}, tt.blocker...), Live: live, Now: testNow, Host: "mbp"}, testCfg)
			for _, c := range cols[ColNeeds] {
				if c.ID == "blk" {
					if c.View.State != tt.want {
						t.Errorf("state = %+v, want %+v", c.View.State, tt.want)
					}
					return
				}
			}
			t.Fatalf("blk not in Needs you")
		})
	}
}

func TestLoadTasksReadsBlockedByOnUnblockAndNext(t *testing.T) {
	if _, err := skillsDir(); err != nil {
		t.Skip("skills/delegate not found: " + err.Error())
	}
	dir := t.TempDir()
	write := func(id, body string) {
		if err := os.MkdirAll(dir+"/"+id, 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(dir+"/"+id+"/task.md", []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write("b-1-blocked", "# b-1-blocked Blocked\n\nStatus: paused | Now: waits | Next: rebase | Blocked on: - | Updated: 2026-12-12 14:00\nType: build | Lead: t-b-1\nRepo: /r | Worktree: -\nBlocked by: b-0-old\nOn unblock: resume \"rebase and re-run\"\n")
	write("b-0-old", "# b-0-old Old\n\nStatus: landed | Now: landed | Next: - | Updated: 2020-01-01 10:00\nType: build | Lead: t-b-0\nRepo: /r | Worktree: -\n")
	cfg := testCfg
	cfg.DelegationsDir = dir
	tasks, err := loadTasks(cfg, testNow)
	if err != nil {
		t.Fatal(err)
	}
	var got TaskInfo
	for _, ti := range tasks {
		if ti.Row.ID == "b-1-blocked" {
			got = ti
		}
	}
	if got.BlockedBy != "b-0-old" || got.OnUnblock != `resume "rebase and re-run"` || got.Row.Next != "rebase" {
		t.Errorf("fields: %+v", got)
	}
	if got.BlockerPhase != "landed" {
		t.Errorf("an old landed blocker is not a visible row; its phase is read from its task.md: %q", got.BlockerPhase)
	}
}

func doneTasks() []TaskInfo {
	return []TaskInfo{
		task("a", "landed", "2026-12-12 14:00"),
		task("b", "landed", "2026-12-12 09:00"),
		task("c", "landed", "2026-12-11 20:00"),
		task("d", "landed", "2026-12-10 16:00"),
	}
}

func TestDoneGroupsByDateNewestFirst(t *testing.T) {
	cols := buildBoard(BuildInput{Tasks: doneTasks(), Now: testNow, Host: "mbp"}, testCfg)
	if got, want := ids(cols[ColDone]), "date:2026-12-12 a b date:2026-12-11 c date:2026-12-10 d"; got != want {
		t.Fatalf("Done = %q, want %q", got, want)
	}
	if h := cols[ColDone][0].View.Header; h != "2026-12-12 (2)" {
		t.Errorf("header shows the date and the card count: %q", h)
	}
	if h := cols[ColDone][3].View.Header; h != "2026-12-11 (1)" {
		t.Errorf("header of the second date: %q", h)
	}
}

func TestFoldDoneOpensNewestByDefault(t *testing.T) {
	full := buildBoard(BuildInput{Tasks: doneTasks(), Now: testNow, Host: "mbp"}, testCfg)[ColDone]
	folded, open := foldDone(full, "")
	if want := "date:2026-12-12 a b date:2026-12-11 date:2026-12-10"; ids(folded) != want || open != "2026-12-12" {
		t.Fatalf("default: %q open %q, want %q", ids(folded), open, want)
	}
	if !folded[0].View.Open || folded[3].View.Open {
		t.Errorf("only the open header is marked open")
	}
	folded, open = foldDone(full, "2026-12-11")
	if want := "date:2026-12-12 date:2026-12-11 c date:2026-12-10"; ids(folded) != want || open != "2026-12-11" {
		t.Fatalf("open 12-11: %q open %q, want %q", ids(folded), open, want)
	}
	if _, open = foldDone(full, "2026-12-01"); open != "2026-12-12" {
		t.Errorf("a vanished open date falls back to the newest: %q", open)
	}
	if folded, _ = foldDone(nil, ""); len(folded) != 0 {
		t.Errorf("an empty Done stays empty")
	}
}

func TestQueuedCardListsOnlyUnfinishedPredecessors(t *testing.T) {
	done := task("d", "done", "2026-12-12 14:00")
	landed := task("l", "landed", "2026-12-12 14:00")
	run := task("r", "implement", "2026-12-12 14:50")
	q := task("q", "queued", "2026-12-12 14:00")
	q.Row.Now = "queued"
	q.After = "d, l, r, gone"
	cols := buildBoard(BuildInput{Tasks: []TaskInfo{done, landed, run, q}, Now: testNow, Host: "mbp"}, testCfg)
	var got string
	for _, c := range cols[ColPlan] {
		if c.ID == "q" {
			got = c.View.State.Text
		}
	}
	if got != "queued → starts after r" {
		t.Errorf("state = %q, want only the unfinished predecessor (done, landed and one without a row are finished)", got)
	}
}

func TestPlanSteps(t *testing.T) {
	tests := []struct {
		name string
		md   string
		want []planStep
	}{
		{"open and done steps, notes between them are not counted",
			"## Plan\n- [x] one\n  details\nfree note\n- [ ] two\n\n- plain bullet\n",
			[]planStep{{"one", true, false}, {"two", false, false}}},
		{"a started step", "## Plan\n- [x] one\n- [~] two\n  - [~] a\n- [~]b\n- [ ] three\n",
			[]planStep{{"one", true, false}, {"two", false, true}, {"three", false, false}}},
		{"a heading with more words", "## Plan (rev 2)\n- [ ] one\n", []planStep{{"one", false, false}}},
		{"indented, star and unknown marks are notes", "## Plan\n  - [ ] a\n\t- [x] b\n* [ ] c\n- [X] d\n- [-] e\n- [] f\n", nil},
		{"steps of other sections", "## Planning\n- [ ] a\n## Done when\n- [x] b\n", nil},
		{"the section ends at the next heading", "## Plan\n- [ ] a\n## Triage\n- [ ] b\n", []planStep{{"a", false, false}}},
		{"no Plan", "# t\n\n## Goal\nx\n", nil},
		{"a free-text plan", "## Plan\n1. read\n2. write\n", nil},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := planSteps(tt.md); fmt.Sprint(got) != fmt.Sprint(tt.want) {
				t.Errorf("got %v, want %v", got, tt.want)
			}
		})
	}
}

func TestLoadTasksCountsPlanSteps(t *testing.T) {
	cfg := Config{DelegationsDir: t.TempDir(), DoneDays: 7}
	dir := filepath.Join(cfg.DelegationsDir, "b-1212-x")
	if err := os.Mkdir(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	write(t, filepath.Join(dir, "task.md"), "# b-1212-x T\n\nStatus: implement | Now: n | Updated: 2026-12-12 14:00\nType: build\n\n## Plan\n- [x] a\n- [~] b\n- [ ] c\n")
	tasks, err := loadTasks(cfg, testNow)
	if err != nil {
		t.Fatal(err)
	}
	if len(tasks) != 1 || tasks[0].Plan != (planProgress{Done: 1, Total: 3, Started: 1}) {
		t.Errorf("tasks = %+v", tasks)
	}
}

func TestOnlyATaskUnderWayShowsItsPlan(t *testing.T) {
	progress := planProgress{Done: 2, Total: 5}
	phases := map[string]bool{
		"": true, "plan": true, "implement": true, "verify": true, "check": true, "review": true, "paused": true,
		"queued": false, "launching": false, "pr": false, "landing": false, "landed": false, "done": false,
	}
	for phase, underWay := range phases {
		info := task("x", phase, "2026-12-12 14:59")
		info.Plan = progress
		c := taskCard(info, BuildInput{Tasks: []TaskInfo{info}, Now: testNow, Host: "mbp"}, testCfg)
		want := planProgress{}
		if underWay {
			want = progress
		}
		if c.View.Plan != want {
			t.Errorf("phase %q: plan %+v, want %+v", phase, c.View.Plan, want)
		}
	}
}
