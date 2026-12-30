package main

import (
	"errors"
	"strings"
	"testing"

	tea "charm.land/bubbletea/v2"
)

// startedTask is a task with one step of three done and one started.
func startedTask(id, phase string) TaskInfo {
	t := task(id, phase, "2026-12-12 14:59")
	t.Plan = planProgress{Done: 1, Started: 1, Total: 3}
	return t
}

func leads(status string, ids ...string) []LiveLead {
	var live []LiveLead
	for _, id := range ids {
		live = append(live, LiveLead{Name: "t-" + id, HCStatus: status})
	}
	return live
}

// load is a read of this machine.
func load(tasks []TaskInfo, live []LiveLead) loadedMsg {
	in := BuildInput{Tasks: tasks, Live: live, Now: testNow, Host: "mbp"}
	return loadedMsg{cols: buildBoard(in, testCfg), input: in, tasks: tasks, at: testNow}
}

func blinkBoard() model {
	m := newModel(testCfg, "mbp")
	m.width, m.height = 160, 40
	return m
}

func TestOnlyATaskWithARunningLeadBlinks(t *testing.T) {
	tests := []struct {
		name string
		edit func(t *TaskInfo, in *BuildInput)
		want bool
	}{
		{"working", func(*TaskInfo, *BuildInput) {}, true},
		{"working, no progress", func(t *TaskInfo, _ *BuildInput) { t.Row.Updated = "2026-12-12 12:00" }, true},
		{"working, no triage", func(t *TaskInfo, _ *BuildInput) { t.NoTriage = true }, true},
		{"another machine, working", func(_ *TaskInfo, in *BuildInput) { in.Machine = "id-vps" }, true},
		{"no started step", func(t *TaskInfo, _ *BuildInput) { t.Plan.Started = 0 }, false},
		{"paused", func(t *TaskInfo, _ *BuildInput) { t.Row.Phase = "paused" }, false},
		{"done", func(t *TaskInfo, _ *BuildInput) { t.Row.Phase = "done" }, false},
		{"in pr", func(t *TaskInfo, _ *BuildInput) { t.Row.Phase = "pr" }, false},
		{"no lead", func(_ *TaskInfo, in *BuildInput) { in.Live = nil }, false},
		{"at a prompt", func(_ *TaskInfo, in *BuildInput) { in.Live = leads("blocked", "a") }, false},
		{"stopped", func(_ *TaskInfo, in *BuildInput) { in.Live = leads("idle", "a") }, false},
		{"crashed", func(_ *TaskInfo, in *BuildInput) { in.Live = leads("error", "a") }, false},
		{"no status", func(_ *TaskInfo, in *BuildInput) { in.Live = leads("", "a") }, false},
		{"another machine, not read", func(_ *TaskInfo, in *BuildInput) { in.Machine, in.Outdated = "id-vps", true }, false},
	}
	for _, tt := range tests {
		info, in := startedTask("a", "implement"), BuildInput{Live: leads("working", "a"), Now: testNow, Host: "mbp"}
		tt.edit(&info, &in)
		in.Tasks = []TaskInfo{info}
		if got := taskCard(info, in, testCfg).View.Blinks; got != tt.want {
			t.Errorf("%s: blinks %v, want %v", tt.name, got, tt.want)
		}
	}
}

// All blinking blocks switch together; the finished and open blocks and the cards that do not blink stay.
func TestABlinkSwitchesOnlyTheStartedBlocks(t *testing.T) {
	const half, bright = "\x1b[32m  ▰\x1b[m\x1b[2;32m▰\x1b[m\x1b[32m▱ 1/3", "\x1b[32m  ▰▰▱ 1/3"
	const still = "\x1b[35m  ▰\x1b[m\x1b[2;35m▰\x1b[m\x1b[35m▱ 1/3" // the paused card
	tasks := []TaskInfo{startedTask("a", "implement"), startedTask("b", "verify"), startedTask("c", "paused")}
	m, _ := send(blinkBoard(), load(tasks, leads("working", "a", "b", "c")))
	for i, want := range []string{half, bright, half, bright} {
		content := m.View().Content
		if got := strings.Count(content, want); got != 2 {
			t.Errorf("after %d blinks: %d of 2 running cards show %q:\n%q", i, got, want, content)
		}
		if !strings.Contains(content, still) {
			t.Errorf("after %d blinks: the paused card changed:\n%q", i, content)
		}
		m, _ = send(m, blinkMsg{})
	}
}

func TestTheBlinkTimerRunsOnlyWhileACardBlinks(t *testing.T) {
	running := load([]TaskInfo{startedTask("a", "implement")}, leads("working", "a"))
	paused := load([]TaskInfo{startedTask("a", "paused")}, leads("working", "a"))
	steps := []struct {
		name    string
		msg     tea.Msg
		started bool // this message scheduled a tick
		running bool
	}{
		{"nothing blinks", paused, false, false},
		{"a key", keyMsg("j"), false, false},
		{"a card blinks", running, true, true},
		{"another load: still the one tick", running, false, true},
		{"a key: still the one tick", keyMsg("j"), false, true},
		{"the tick starts the next one", blinkMsg{}, true, true},
		{"nothing blinks any more, the last tick is on its way", paused, false, true},
		{"the last tick", blinkMsg{}, false, false},
		{"a card blinks again", running, true, true},
	}
	m := blinkBoard()
	for _, s := range steps {
		var cmd tea.Cmd
		m, cmd = send(m, s.msg)
		if (cmd != nil) != s.started || m.blinking != s.running {
			t.Errorf("%s: scheduled %v, running %v, want %v, %v", s.name, cmd != nil, m.blinking, s.started, s.running)
		}
		if !s.running && m.bright {
			t.Errorf("%s: the next blinking card would start bright", s.name)
		}
	}
}

func TestABlinkGoesOnUnderAPopupAndKeepsIt(t *testing.T) {
	m, _ := send(blinkBoard(), load([]TaskInfo{startedTask("a", "implement")}, leads("working", "a")))
	m, _ = press(m, "n")
	m, _ = press(m, "x")
	m, cmd := send(m, blinkMsg{})
	if !m.bright || cmd == nil || !m.formOpen() || m.popup.form.path.Value() != "x" {
		t.Errorf("bright %v, next tick %v, popup %+v", m.bright, cmd != nil, m.popup)
	}
}

func TestACardOfAnotherMachineBlinksOnlyWhileItsReadsWork(t *testing.T) {
	there := tasksThere(startedTask("c", "implement"))
	there.Leads = leads("working", "c")
	m := fleetModel(t, onList("vps", "connected"))
	for _, step := range []struct {
		name string
		msg  tea.Msg
		want bool
	}{
		{"read", answered("vps", there), true},
		{"a read fails", readFailed("vps", errors.New("bad JSON")), false},
		{"read again", answered("vps", there), true},
		{"reconnecting", listed(testNow, onList("vps", "connecting")), false},
	} {
		m, _ = send(m, step.msg)
		if got := cardAt(t, m, "id-vps/c").View.Blinks; got != step.want {
			t.Errorf("%s: blinks %v, want %v", step.name, got, step.want)
		}
	}
}
