package main

// `harlo machine add` for a computer that was reinstalled: the old connection stays unreachable while
// ssh reaches the computer.

import (
	"strings"
	"testing"
)

// reinstalled is a machine on harlo's list, between two others, whose connection is unreachable.
func reinstalled(t *testing.T) (*world, *fakeMachine) {
	t.Helper()
	w := newWorld(t)
	m := w.addMachine("vps")
	m.State = "unreachable"
	m.Target = "me@vps"
	w.Boxes = map[string]string{"me@vps": m.Home}
	w.save()
	if err := writeMachineList([]string{"id-a", "id-vps", "id-b"}); err != nil {
		t.Fatal(err)
	}
	return w, m
}

const before = `["id-a","id-vps","id-b"]`

func addVps(t *testing.T, tty bool, input, name string) ran {
	t.Helper()
	return onMachine(t, tty, input, func(c console) int { return machineAdd(c, name) })
}

func TestAReinstalledComputerIsReplacedAfterOneQuestion(t *testing.T) {
	for _, name := range []string{"vps", "me@vps"} {
		w, _ := reinstalled(t)
		r := addVps(t, true, "y\n", name)
		wants(t, r, 0, "[y/N]", "reinstalled", "added")
		if n := strings.Count(r.said(), "[y/N]"); n != 1 {
			t.Errorf("%d questions: %s", n, r.said())
		}
		if w.list() != `["id-a","id-vps-new","id-b"]` {
			t.Errorf("list %s", w.list())
		}
		if !strings.Contains(w.log(), "hc machine rm --json -- vps") || !strings.Contains(w.log(), "hc machine add --json -- me@vps") {
			t.Errorf("calls: %s", w.log())
		}
	}
}

func TestAReinstalledComputerWithoutAnythingGetsItInTheSameGo(t *testing.T) {
	w, _ := reinstalled(t)
	w.AddErr = map[string]string{"me@vps": "hc_missing"}
	w.save()
	r := addVps(t, true, "y\n", "vps")
	wants(t, r, 0, "added")
	if n := strings.Count(r.said(), "[y/N]"); n != 1 {
		t.Errorf("%d questions: %s", n, r.said())
	}
	if !strings.Contains(w.log(), "--install") || w.list() != `["id-a","id-vps-new","id-b"]` {
		t.Errorf("%s %s", w.list(), w.log())
	}
}

func TestAReinstalledComputerIsLeftAlone(t *testing.T) {
	w, _ := reinstalled(t)
	wants(t, addVps(t, true, "n\n", "vps"), 1, "nothing changed")
	wants(t, addVps(t, false, "y\n", "vps"), 1, "on a terminal", "harlo machine add vps")
	if w.list() != before || strings.Contains(w.log(), "machine rm") || strings.Contains(w.log(), "machine add") {
		t.Errorf("changed: %s %s", w.list(), w.log())
	}
}

func TestAnOfflineOrReachableComputerIsNotReplaced(t *testing.T) {
	w, m := reinstalled(t)
	m.SSHDown = true
	w.save()
	r := addVps(t, false, "y\n", "vps")
	wants(t, r, 0, "already in harlo's list", "Connection refused")
	for _, state := range []string{"connected", "needs_login", "reconnecting"} {
		m.State, m.SSHDown = state, false
		w.save()
		r := addVps(t, true, "y\n", "vps")
		wants(t, r, 0, "already")
		if strings.Contains(r.said(), "[y/N]") {
			t.Errorf("%s: asked: %s", state, r.said())
		}
	}
	if w.list() != before || strings.Contains(w.log(), "machine rm") {
		t.Errorf("changed: %s %s", w.list(), w.log())
	}
}

func TestAFailedReplacementSaysHowToGoOn(t *testing.T) {
	w, _ := reinstalled(t)
	w.AddErr = map[string]string{"me@vps": "incompatible"}
	w.save()
	r := addVps(t, true, "y\n", "vps")
	wants(t, r, 1, "the old entry", "harlo machine add me@vps")
	if w.list() != `["id-a","id-b"]` {
		t.Errorf("list %s", w.list())
	}
}
