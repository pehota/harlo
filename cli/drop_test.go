package main

// `harlo task drop` here and on another machine (docs/delegation/machines.md §2).

import (
	"strings"
	"testing"
)

func TestDropCommandHereRunsDropShForTheID(t *testing.T) {
	a := newActWorld(t)
	put2(t, a.Home+"/drop.sh.out", "removed: path /t\ncleanup: b-1 (ended): 1 removed, 0 left\n")
	r := a.harlo("task", "drop", "b-1")
	wants(t, r, 0, `"id":"b-1"`, "cleanup: b-1 (ended): 1 removed, 0 left")
	wantArgs(t, a.Home, "drop.sh", "b-1")
	t.Setenv("HARLO_ELSEWHERE", "1") // text, as for a user at another machine
	if r = a.harlo("task", "drop", "b-1"); r.code != 0 || r.out != "removed: path /t\ncleanup: b-1 (ended): 1 removed, 0 left\n" {
		t.Errorf("text: %d %q", r.code, r.out)
	}
	t.Setenv("HARLO_ELSEWHERE", "")
	put2(t, a.Home+"/drop.sh.out", "")
	put2(t, a.Home+"/drop.sh.err", "drop: refused: b-1 is landed\n")
	put2(t, a.Home+"/drop.sh.exit", "1")
	wants(t, a.harlo("task", "drop", "b-1"), 1, "drop: refused: b-1 is landed", "drop of b-1 failed")
}

func TestDropCommandRefusesAWrongIDAndAWrongLine(t *testing.T) {
	a := newActWorld(t)
	wants(t, a.harlo("task", "drop", "a/b"), 1, "not a task id")
	wants(t, a.harlo("task", "drop", "a/b", "--machine", "vps"), 1, "not a task id")
	for _, args := range [][]string{{"task", "drop"}, {"task", "drop", "a", "b"}, {"task", "drop", "a", "--failed"}} {
		if r := a.harlo(args...); r.code != 2 {
			t.Errorf("%q: %d %s", args, r.code, r.said())
		}
	}
	if runs(a.Home, "drop.sh")+runs(a.vps.Home, "drop.sh") != 0 {
		t.Error("drop.sh ran")
	}
	if !strings.Contains(usage, "harlo task drop <id> [--machine <name>] [--json]") {
		t.Error("usage does not name drop")
	}
}

func TestDropCommandOnAnotherMachine(t *testing.T) {
	a := newActWorld(t)
	put2(t, a.vps.Home+"/drop.sh.out", "cleanup: b-1 (ended): 0 removed, 0 left\n")
	r := a.harlo("task", "drop", "b-1", "--machine", "vps")
	wants(t, r, 0, `"id":"b-1"`, "cleanup: b-1 (ended)")
	wantArgs(t, a.vps.Home, "drop.sh", "b-1")
	if runs(a.Home, "drop.sh") != 0 || strings.Contains(r.said(), "Push with") {
		t.Errorf("ran here or said to push: %q", r.said())
	}
	if !strings.Contains(a.log(), "--name drop-b-1 ") {
		t.Errorf("calls: %s", a.log())
	}

	put2(t, a.vps.Home+"/drop.sh.out", "drop: refused: no task nope\n")
	put2(t, a.vps.Home+"/drop.sh.exit", "1")
	wants(t, a.harlo("task", "drop", "nope", "--machine", "vps"), 1, "drop: refused: no task nope")

	installHarlo(t, a.addMachine("old").Home, "#!/bin/sh\necho 'usage: harlo board' >&2\nexit 2\n")
	wants(t, a.harlo("task", "drop", "b-1", "--machine", "old"), 5,
		"old: harlo there is older and cannot do this: run `harlo update --machine old`")
}
