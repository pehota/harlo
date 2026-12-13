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
		{"a research task without a repo", newRequest{Type: "research", Text: "who owns it"}, "who owns it|--type|research|--source|board"},
		{"a build task", newRequest{Type: "build", Cwd: "/w/app", Text: "fix it"}, "fix it|--type|build|--repo|/w/app|--source|board"},
		{"an answer", newRequest{ID: "b-1213-x", Answer: true, Text: "drop it"}, "drop it|--id|b-1213-x|--answer|--source|board"},
		{"a retry", newRequest{ID: "b-1213-x", Text: "-"}, "-|--id|b-1213-x|--source|board"},
	}
	for _, tt := range tests {
		if got := strings.Join(requestArgs(tt.in), "|"); got != tt.want {
			t.Errorf("%s: %q, want %q", tt.name, got, tt.want)
		}
	}
}

func TestParseRequestReadsTheErrorHeader(t *testing.T) {
	r := parseRequest("x.md", "Type: research\nError: hc: name taken\nSource: cli\n\nbody")
	if r.Error != "hc: name taken" || r.Body != "body" {
		t.Errorf("%+v", r)
	}
}

func TestFailedRequestCardsAreRedAndFirst(t *testing.T) {
	failed := []Request{{Name: "20261213-100000-1.md", Path: "/q/failed/20261213-100000-1.md", Body: "fix the thing", Error: "missing Type", Repo: "/w/app"}}
	cols := buildBoard(BuildInput{Failed: failed, Requests: []Request{{Name: "20261213-100001-1.md", Body: "pending"}}, Now: testNow, Host: "mbp"}, testCfg)
	first := cols[ColPlan][0]
	if first.Kind != cardFailedRequest || first.View.State.Rank != 0 {
		t.Fatalf("a failed Request is a red card in front: %+v", first)
	}
	rows := texts(cardLines(first.View, 40, false))
	if want := "✖ dispatch failed → Enter|  fix the thing|  request|  app"; strings.Join(rows, "|") != want {
		t.Errorf("rows = %q, want %q", strings.Join(rows, "|"), want)
	}
	if first.ID == cols[ColPlan][1].ID {
		t.Error("card ids must differ between a failed and a pending Request of the same name")
	}
}

func TestRequeueMovesAFailedRequestBackUnderAFreeName(t *testing.T) {
	dir := t.TempDir()
	failedDir := filepath.Join(dir, "failed")
	os.MkdirAll(failedDir, 0o755)
	os.MkdirAll(filepath.Join(dir, "sent"), 0o755)
	path := filepath.Join(failedDir, "20261213-100000-1.md")
	os.WriteFile(path, []byte("Type: research\nError: hc: name taken\nSource: cli\n\nthe words\n"), 0o644)
	os.WriteFile(filepath.Join(dir, "20261213-100000-1.md"), []byte("a new pending one"), 0o644)
	os.WriteFile(filepath.Join(dir, "sent", "20261213-100000-2.md"), []byte("history"), 0o644)
	if err := requeueRequest(dir, path); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(path); err == nil {
		t.Error("the failed copy is gone")
	}
	if b, _ := os.ReadFile(filepath.Join(dir, "20261213-100000-1.md")); string(b) != "a new pending one" {
		t.Error("a pending Request is never replaced")
	}
	b, err := os.ReadFile(filepath.Join(dir, "20261213-100000-3.md"))
	if err != nil {
		t.Fatalf("free name skips the pending and the sent ones: %v", err)
	}
	if strings.Contains(string(b), "Error:") || !strings.HasSuffix(string(b), "\n\nthe words\n") || !strings.HasPrefix(string(b), "Type: research\nSource: cli") {
		t.Errorf("re-queued without the Error line, words intact:\n%s", b)
	}
	if err := requeueRequest(dir, filepath.Join(dir, "20261213-100000-1.md")); err == nil {
		t.Error("only a file in failed/ can be re-queued")
	}
}

func TestDeleteAFailedRequest(t *testing.T) {
	dir := t.TempDir()
	failedDir := filepath.Join(dir, "failed")
	os.MkdirAll(failedDir, 0o755)
	p := filepath.Join(failedDir, "a.md")
	os.WriteFile(p, []byte("x"), 0o644)
	if err := deleteRequest(failedDir, p); err != nil {
		t.Fatal(err)
	}
	if err := deleteRequest(failedDir, filepath.Join(dir, "b.md")); err == nil {
		t.Error("only files of failed/ are deleted by x there")
	}
}
