package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestParseRequest(t *testing.T) {
	r := parseRequest("20261213-171500-1.md", readFixture(t, "testdata/intake/20261213-171500-1.md"))
	if r.Repo != "/home/fixture/Work/mine/app" || r.Source != "board" || r.Created != "2026-12-13 17:15" {
		t.Errorf("header: %+v", r)
	}
	if want := "Fix the login redirect loop on Safari after SSO.\n\nSecond paragraph."; r.Body != want {
		t.Errorf("body = %q, want %q", r.Body, want)
	}
	if r := parseRequest("x.md", "Source: cli\n\nonly a body"); r.Repo != "" || r.Body != "only a body" {
		t.Errorf("no Repo: %+v", r)
	}
	if r := parseRequest("x.md", "Source: cli\n\nBody: with a colon\nRepo: not a header"); r.Repo != "" || !strings.Contains(r.Body, "Repo: not a header") {
		t.Errorf("the body is never read as a header: %+v", r)
	}
}

func TestReadRequestsOldestFirstAndNotSent(t *testing.T) {
	reqs, err := readRequests("testdata/intake")
	if err != nil {
		t.Fatal(err)
	}
	var names []string
	for _, r := range reqs {
		names = append(names, r.Name)
	}
	if got := strings.Join(names, " "); got != "20261213-171500-1.md 20261213-171500-2.md" {
		t.Errorf("requests = %q, want the two pending ones oldest first (sent/ is history)", got)
	}
	if reqs[0].Path != filepath.Join("testdata/intake", "20261213-171500-1.md") {
		t.Errorf("path = %q", reqs[0].Path)
	}
	if none, err := readRequests("testdata/does-not-exist"); err != nil || len(none) != 0 {
		t.Errorf("a missing INTAKE_DIR is an empty queue, got %v %v", none, err)
	}
}

func TestRequestCard(t *testing.T) {
	reqs, _ := readRequests("testdata/intake")
	c := requestCard(reqs[0])
	rows := texts(cardLines(c.View, 40, false))
	want := []string{"· requested", "  Fix the login redirect loop on Safari…", "  request", "  app"}
	if strings.Join(rows, "|") != strings.Join(want, "|") {
		t.Errorf("rows = %q, want %q", rows, want)
	}
	if c.Kind != cardRequest || c.Col != ColPlan || c.Request.Name != reqs[0].Name || c.ID != reqs[0].Name {
		t.Errorf("card = %+v", c)
	}
	if rows := texts(cardLines(requestCard(reqs[1]).View, 40, false)); rows[3] != "  –" {
		t.Errorf("no repo: row 4 = %q", rows[3])
	}
	multi := requestCard(Request{Name: "n.md", Body: "first\n\n   second   line"})
	if multi.View.Title != "first second line" {
		t.Errorf("the first words are on one line: %q", multi.View.Title)
	}
}

func TestRequestsSitInPlanAfterTasksOfTheSameUrgencyOldestFirst(t *testing.T) {
	reqs, _ := readRequests("testdata/intake")
	tasks := []TaskInfo{task("queued-a", "queued", "2026-12-12 14:00"), task("dead-a", "plan", "2026-12-12 14:00")}
	cols := buildBoard(BuildInput{Tasks: tasks, Requests: []Request{reqs[1], reqs[0]}, Now: testNow, Host: "mbp"}, testCfg)
	// plan phase without a live lead is red (rank 0), queued is dim (rank 4); requests are dim
	if got, want := ids(cols[ColPlan]), "queued-a 20261213-171500-1.md 20261213-171500-2.md"; !strings.Contains(got, want) {
		t.Errorf("Plan = %q, want it to end with %q", got, want)
	}
}

func TestDeleteRequestOnlyInsideIntakeDir(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "20261213-100000-1.md")
	os.WriteFile(path, []byte("Source: cli\n\nhi\n"), 0o644)
	other := filepath.Join(t.TempDir(), "20261213-100000-1.md")
	os.WriteFile(other, []byte("x"), 0o644)
	if err := deleteRequest(dir, other); err == nil {
		t.Error("a file outside INTAKE_DIR must not be deleted")
	}
	if _, err := os.Stat(other); err != nil {
		t.Error("the outside file must still exist")
	}
	if err := deleteRequest(dir, filepath.Join(dir, "..", filepath.Base(dir), "20261213-100000-1.md")); err != nil {
		t.Errorf("a path that cleans to a file in INTAKE_DIR is fine: %v", err)
	}
	if _, err := os.Stat(path); err == nil {
		t.Error("the Request file must be gone")
	}
	if err := deleteRequest(dir, path); err == nil || !strings.Contains(err.Error(), "gone") {
		t.Errorf("a dispatched (missing) Request says it is gone: %v", err)
	}
	sent := filepath.Join(dir, "sent", "a.md")
	os.MkdirAll(filepath.Dir(sent), 0o755)
	os.WriteFile(sent, []byte("x"), 0o644)
	if err := deleteRequest(dir, sent); err == nil {
		t.Error("a Request already in sent/ is history, not deletable")
	}
}

func TestRequestArgs(t *testing.T) {
	tests := []struct {
		name string
		in   newRequest
		want string
	}{
		{"a task without a repo", newRequest{Text: "who owns it"}, "who owns it|--source|board"},
		{"a task with a repo", newRequest{Cwd: "/w/app", Text: "fix it"}, "fix it|--repo|/w/app|--source|board"},
		{"an answer", newRequest{ID: "1213-x", Answer: true, Text: "drop it"}, "drop it|--id|1213-x|--answer|--source|board"},
		{"a retry", newRequest{ID: "b-1213-x", Text: "-"}, "-|--id|b-1213-x|--source|board"},
	}
	for _, tt := range tests {
		got := strings.Join(requestArgs(tt.in), "|")
		if got != tt.want {
			t.Errorf("%s: %q, want %q", tt.name, got, tt.want)
		}
		if strings.Contains(got, "--type") {
			t.Errorf("%s: no --type", tt.name)
		}
	}
}

func TestParseRequestReadsIdAndAnswer(t *testing.T) {
	r := parseRequest("x.md", "Id: 1214-q\nRepo: /w\nAnswer: yes\nSource: board\n\nthe answer")
	if r.ID != "1214-q" || r.Answer != "yes" || r.Body != "the answer" {
		t.Errorf("%+v", r)
	}
	if r := parseRequest("x.md", "Source: cli\n\nnew"); r.ID != "" || r.Answer != "" {
		t.Errorf("a new Request has no Id: %+v", r)
	}
}

func TestLastSentAnswer(t *testing.T) {
	dir := t.TempDir()
	os.MkdirAll(filepath.Join(dir, "sent"), 0o755)
	w := func(name, content string) { os.WriteFile(filepath.Join(dir, "sent", name), []byte(content), 0o644) }
	w("20261214-090000-1.md", "Id: 1214-q\nAnswer: yes\n\nfirst answer")
	w("20261214-100000-1.md", "Id: 1214-q\nAnswer: yes\n\nsecond answer")
	w("20261214-110000-1.md", "Id: other\nAnswer: yes\n\nnot mine")
	w("20261214-120000-1.md", "Id: 1214-q\n\n-")
	if got := lastSentAnswer(dir, "1214-q"); got != "second answer" {
		t.Errorf("the newest answer for the task, not a retry or another task's: %q", got)
	}
	if got := lastSentAnswer(dir, "nope"); got != "" {
		t.Errorf("none: %q", got)
	}
}
