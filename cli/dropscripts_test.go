package main

// The real scripts of skills/delegate behind `harlo task drop`, on a scratch delegations folder with the
// package's fake hc.

import (
	"bytes"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestDropRealScriptDropsAndRefuses(t *testing.T) {
	real, err := filepath.Abs("../skills/delegate")
	if err != nil {
		t.Fatal(err)
	}
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	w := newWorld(t)
	root := realPath(t, w.dir)
	delegations := filepath.Join(root, "delegations")
	for name, value := range map[string]string{
		"DELEGATIONS_DIR": delegations, "INTAKE_DIR": filepath.Join(root, "intake"),
		"HARLO_LEADS_SESSION": "scratch-leads", "HARLO_TEST_SKILLS": real, "CLEANUP_WAIT_SEC": "1",
		"HARLO_LEAD": "", "HARLO_DELEGATE": "", "HARLO_ELSEWHERE": "",
	} {
		t.Setenv(name, value)
	}
	w.Listed = map[string][]fakeTerm{"scratch-leads": {{Name: "t-run", State: "live",
		Labels: []string{"task=run", "role=lead"}}}}
	w.save()

	repo := artifactRepo{t: t, dir: filepath.Join(root, "repo")}
	seed(t, filepath.Join(repo.dir, "a.txt"), "a\n")
	repo.git("init", "-q", "-b", "main")
	repo.git("add", "-A")
	repo.git("commit", "-q", "-m", "base")
	repo.base = repo.git("rev-parse", "HEAD")

	statuses := map[string]string{
		"run": "implement | Now: working", "paused": "paused | Now: need you", "queued": "queued | Now: queued",
		"dead": "implement | Now: working", "finished": "done | Now: committed",
		"landed": "landed | Now: on main", "pr": "pr | Now: waiting for review",
	}
	taskMD := func(id string) string { return filepath.Join(delegations, id, "task.md") }
	for id, status := range statuses {
		worktree := filepath.Join(delegations, id, "worktree")
		text := "# " + id + " A task\n\nStatus: " + status + " | Next: - | Blocked on: - | Updated: 2026-12-12 10:00\n" +
			"Type: build | Lead: t-" + id + " | Ping: x | Ping-session: default | Created: 2026-12-12 09:00\n" +
			"Repo: " + repo.dir + " | Worktree: " + worktree + "\n"
		if id == "pr" {
			text += "PR: https://example.test/pr/1\n"
		}
		seed(t, taskMD(id), text+"\n## Goal\nx\n")
		seed(t, filepath.Join(delegations, id, "artifacts", "report.md"), "found\n")
		seed(t, filepath.Join(delegations, id, "tmp", "scrap"), "x\n")
		seed(t, filepath.Join(delegations, id, "cleanup.list"), "")
	}
	checkout := filepath.Join(delegations, "finished", "worktree")
	repo.git("worktree", "add", "-q", "-b", "build/finished", checkout)

	drop := func(id string) ran {
		cmd := exec.Command(self, "task", "drop", id)
		cmd.Env = append(os.Environ(), "HARLO_AS_CLI=1")
		cmd.Dir = w.Home
		var out, errOut strings.Builder
		cmd.Stdout, cmd.Stderr = &out, &errOut
		cmd.Run()
		return ran{cmd.ProcessState.ExitCode(), out.String(), errOut.String()}
	}
	for _, id := range []string{"run", "paused", "queued", "dead", "finished"} {
		wants(t, drop(id), 0, "cleanup: "+id)
		if md := contents(taskMD(id)); !strings.Contains(md, "Status: done | Now: stopped, dropped | Next: - | Blocked on: -") {
			t.Errorf("%s: %s", id, md)
		}
		if _, err := os.Stat(filepath.Join(delegations, id, "tmp", "scrap")); !os.IsNotExist(err) {
			t.Errorf("%s: tmp/ was not emptied: %v", id, err)
		}
		if contents(filepath.Join(delegations, id, "artifacts", "report.md")) != "found\n" {
			t.Errorf("%s: the artifacts are gone", id)
		}
	}
	w.load()
	if lead := w.Listed["scratch-leads"]; len(lead) != 1 || lead[0].State == "live" {
		t.Errorf("the lead of the running task still runs: %+v", lead)
	}
	if _, err := os.Stat(checkout); !os.IsNotExist(err) {
		t.Errorf("the checkout of the finished task stayed: %v", err)
	}
	repo.git("rev-parse", "--verify", "refs/heads/build/finished")
	wants(t, drop("finished"), 0) // a second run is harmless

	for _, id := range []string{"landed", "pr"} {
		before := contents(taskMD(id))
		wants(t, drop(id), 1, "drop: refused")
		if contents(taskMD(id)) != before || contents(filepath.Join(delegations, id, "tmp", "scrap")) == "" {
			t.Errorf("%s was changed by a refused drop", id)
		}
	}
}

func TestDropIsDeniedToALeadByTheRealHook(t *testing.T) {
	gate, err := filepath.Abs("../skills/delegate/handoff-gate.sh")
	if err != nil {
		t.Fatal(err)
	}
	dir := t.TempDir()
	for _, command := range []string{"harlo task drop b-1", "harlo task drop b-1 --machine box", "harlo --machine box task drop b-1",
		"harlo drop b-1", "harlo drop b-1 --machine box", "harlo --machine box drop b-1"} {
		input, err := json.Marshal(map[string]any{"tool_name": "Bash", "tool_input": map[string]string{"command": command}})
		if err != nil {
			t.Fatal(err)
		}
		cmd := exec.Command("bash", gate)
		cmd.Env = append(os.Environ(), "HOME="+dir, "DELEGATIONS_DIR="+dir, "HC_SESSION=scratch-leads",
			"HARLO_LEADS_SESSION=scratch-leads")
		cmd.Stdin = bytes.NewReader(input)
		var said strings.Builder
		cmd.Stderr = &said
		cmd.Run()
		if cmd.ProcessState.ExitCode() != 2 || !strings.Contains(said.String(), "drop") {
			t.Errorf("%q: exit %d %s", command, cmd.ProcessState.ExitCode(), said.String())
		}
	}
}
