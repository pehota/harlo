// The command names, `harlo <thing> <action>`: what parses here, what another machine is asked, and that a
// name harlo no longer has does nothing.
package main

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestEveryNameParses(t *testing.T) {
	for _, c := range []struct {
		args string
		want commandLine
	}{
		{"task ls", commandLine{Command: "task ls"}},
		{"task new words", commandLine{Command: "task new", Text: "words"}},
		{"task show b-1", commandLine{Command: "task show", Operand: "b-1"}},
		{"task artifacts b-1 report.md", commandLine{Command: "task artifacts", Operand: "b-1", Path: "report.md"}},
		{"task answer b-1 words", commandLine{Command: "task answer", Operand: "b-1", Text: "words"}},
		{"task retry b-1", commandLine{Command: "task retry", Operand: "b-1"}},
		{"task trust b-1", commandLine{Command: "task trust", Operand: "b-1"}},
		{"task land b-1", commandLine{Command: "task land", Operand: "b-1"}},
		{"task push b-1", commandLine{Command: "task push", Operand: "b-1"}},
		{"task drop b-1", commandLine{Command: "task drop", Operand: "b-1"}},
		{"lead attach b-1", commandLine{Command: "lead attach", Operand: "b-1"}},
		{"pr open b-1", commandLine{Command: "pr open", Operand: "b-1"}},
		{"pr merge b-1", commandLine{Command: "pr merge", Operand: "b-1"}},
		{"request rm a.md", commandLine{Command: "request rm", Operand: "a.md"}},
		{"request requeue a.md", commandLine{Command: "request requeue", Operand: "a.md"}},
		{"intake rm b-1", commandLine{Command: "intake rm", Operand: "b-1"}},
		{"pings seen 4", commandLine{Command: "pings seen", Operand: "4"}},
		{"watcher start", commandLine{Command: "watcher start"}},
	} {
		c.want.Flags = map[string]bool{}
		got, err := parseArgs(strings.Fields(c.args))
		if err != nil || !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s: %+v %v", c.args, got, err)
		}
	}
}

func TestEveryCommandAsksTheOtherMachineByItsName(t *testing.T) {
	a := newActWorld(t)
	m := a.addMachine("rec")
	installHarlo(t, m.Home, standIn)
	asked := filepath.Join(m.Home, "asked")
	for args, want := range map[string]string{
		"task ls":                  "task ls --json",
		"task new words":           "task new --json -- words",
		"task show b-1":            "task show b-1 --json",
		"task artifacts b-1":       "task artifacts b-1 --json",
		"task artifacts b-1 a.md":  "task artifacts b-1 --json -- a.md",
		"task answer b-1 words":    "task answer --json -- b-1 words",
		"task retry b-1":           "task retry --json -- b-1",
		"task land b-1":            "task land -- b-1",
		"task push b-1":            "task push -- b-1",
		"task drop b-1":            "task drop -- b-1",
		"pr open b-1":              "pr open -- b-1",
		"pr merge b-1":             "pr merge -- b-1",
		"request rm a.md":          "request rm --json -- a.md",
		"request rm --failed a.md": "request rm --failed --json -- a.md",
		"request requeue a.md":     "request requeue --json -- a.md",
		"intake rm b-1":            "intake rm --json -- b-1",
		"pings seen 4":             "pings seen 4 --json",
		"watcher start":            "watcher start --json",
	} {
		os.Remove(asked)
		r := a.harlo(append(strings.Fields(args), "--machine", "rec")...)
		if got := contents(asked); got != want+"\n" {
			t.Errorf("%s: asked %q, want %q: %s", args, got, want, r.said())
		}
	}
}

// The two that need a terminal are asked directly.
func TestTheTerminalCommandsAskTheOtherMachineByTheirName(t *testing.T) {
	for want, run := range map[string]func(c console) error{
		"lead attach b-1":   func(c console) error { return (&chat{machine: "rec", id: "b-1", console: c}).Run() },
		"task trust -- b-1": func(c console) error { return trustOn(c, "rec", "b-1") },
	} {
		w := newWorld(t)
		m := w.addMachine("rec")
		installHarlo(t, m.Home, standIn)
		var s session
		if err := run(s.io(true, "")); err != nil {
			t.Error(want, err)
		}
		if got := contents(filepath.Join(m.Home, "asked")); got != want+"\n" {
			t.Errorf("asked %q, want %q", got, want)
		}
	}
}

func TestANameHarloNoLongerHasDoesNothing(t *testing.T) {
	a := newActWorld(t)
	m := a.addMachine("rec")
	installHarlo(t, m.Home, standIn)
	for _, args := range []string{"ls", "new words", "show b-1", "artifacts b-1", "answer b-1 words", "retry b-1",
		"trust b-1", "land b-1", "push b-1", "drop b-1", "attach b-1", "task", "lead b-1", "task b-1 land"} {
		for _, there := range [][]string{nil, {"--machine", "rec"}} {
			r := a.harlo(append(strings.Fields(args), there...)...)
			if r.code != 2 || !strings.Contains(r.err, "unknown command") {
				t.Errorf("%s %v: %d %s", args, there, r.code, r.said())
			}
		}
	}
	for _, script := range []string{"request.sh", "land.sh", "drop.sh", "launch-checks.sh"} {
		if runs(a.Home, script) != 0 {
			t.Errorf("%s ran", script)
		}
	}
	if said := contents(filepath.Join(m.Home, "asked")); said != "" || a.log() != "" {
		t.Errorf("asked %q, log %s", said, a.log())
	}
}

// A harlo with another compatibility number does not know a renamed command, so only its version tells
// which side is behind.
func TestAHarloThatDoesNotKnowTheNamesShowsWhichSideToUpdate(t *testing.T) {
	for _, c := range []struct{ version, number, line string }{
		{"1.2.0", "1", "vps: incompatible harlo (1.2.0 → 2.0.0) · u update"},
		{"3.0.0", "3", "vps: incompatible harlo (3.0.0 ← 2.0.0) · u update this machine"},
	} {
		w := newWorld(t)
		installHarlo(t, w.addMachine("vps").Home, `#!/bin/sh
[ "$1" = version ] || exit 2
echo '{"version":"`+c.version+`","commit":"abc","compatibility":`+c.number+`}'
`)
		m := fleetModel(t, onList("vps", "connected"))
		builtAs(t, "2.0.0", "1481a49")
		m, _ = send(m, readRemoteCmd(w.hcMachine("vps"))())
		if lines := m.machineLines(); len(lines) != 1 || lines[0].plain() != c.line {
			t.Errorf("%s: %+v", c.version, lines)
		}
	}
}
