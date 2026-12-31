package main

// The keys of the board on cards of other machines: each acts on the machine of the card, in the fake
// world, where the scripts are stubs that record how they were called.

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

type fleetWorld struct {
	actWorld
	mac *fakeMachine
}

// newFleetWorld is this machine and two others, vps and mac.
func newFleetWorld(t *testing.T) fleetWorld {
	t.Helper()
	a := newActWorld(t)
	mac := a.addMachine("mac")
	installHarlo(t, mac.Home, contents(filepath.Join(a.vps.Home, ".local", "bin", "harlo")))
	a.logins(mac.Home, filepath.Join(mac.Home, ".local", "bin"), true, true)
	return fleetWorld{a, mac}
}

// board is the board with both machines read, each with these, and this machine with its own tasks.
func (w fleetWorld) board(s snapshot) model {
	w.t.Helper()
	m := fleetModel(w.t, onList("vps", "connected"), onList("mac", "connected"))
	m, _ = send(m, answered("vps", s))
	m, _ = send(m, answered("mac", s))
	m.popup = nil
	return m
}

// ran says how often a script ran here, on vps and on mac.
func (w fleetWorld) ran(script string) [3]int {
	return [3]int{runs(w.Home, script), runs(w.vps.Home, script), runs(w.mac.Home, script)}
}

func on(t *testing.T, m model, address string) model {
	t.Helper()
	m.popup = nil
	if !m.follow(address) {
		t.Fatalf("no card %s:\n%s", address, frame(m))
	}
	return m
}

// finish runs the command of a key and gives the board what came of it.
func finish(t *testing.T, m model, cmd tea.Cmd) model {
	t.Helper()
	if cmd == nil {
		t.Fatalf("nothing started: %q", m.actErr)
	}
	m, _ = send(m, cmd())
	return m
}

func popupText_(m model) string {
	if m.popup == nil {
		return ""
	}
	return ansi.Strip(m.popupView(m.popup))
}

func wantShows(t *testing.T, text string, wants ...string) {
	t.Helper()
	flat := strings.Join(strings.Fields(strings.ReplaceAll(text, "│", " ")), " ")
	for _, want := range wants {
		if !strings.Contains(flat, want) {
			t.Errorf("missing %q in\n%s", want, text)
		}
	}
}

// readAfter is a read of a machine that began now.
func readAfter(name string, s snapshot) remoteReadMsg {
	msg := answered(name, s)
	msg.started = time.Now().Add(time.Second)
	return msg
}

func doneBuild() snapshot { return tasksThere(task("a", "done", "2026-12-12 14:00")) }

func readyPR() snapshot {
	ready := task("a", "pr", "2026-12-12 14:00")
	ready.Row.Now = prApproved
	return tasksThere(ready)
}

func TestLandAndPRActOnTheMachineOfTheCard(t *testing.T) {
	w := newFleetWorld(t)
	m := on(t, w.board(doneBuild()), "id-vps/a")
	m, cmd := press(m, "L")
	if cmd != nil || m.armed != (armed{"L", "id-vps/a"}) {
		t.Fatalf("first L asks: %q %q", m.armed, m.actErr)
	}
	wantShows(t, m.footer(), "press L again to land vps/a (local main, no push)")
	m, _ = press(m, "h")
	m = on(t, m, "id-vps/a")
	m, cmd = press(pauseOver(m), "L")
	if cmd != nil || m.armed != (armed{"L", "id-vps/a"}) {
		t.Fatalf("after another key L asks again: %q %q", m.armed, m.actErr)
	}
	m, cmd = press(pauseOver(m), "L")
	wantShows(t, m.footer(), "landing vps/a…")
	m = finish(t, m, cmd)
	if got := w.ran("land.sh"); got != [3]int{0, 1, 0} {
		t.Fatalf("land.sh ran %v", got)
	}
	wantShows(t, popupText_(m), "a · landed · vps", "harlo task push a --machine vps")
	if !m.remote("id-vps").loading || strings.Contains(m.footer(), "landing") {
		t.Errorf("read at once, footer %q", m.footer())
	}

	m = on(t, m, "id-mac/a")
	m, _ = send(m, remoteShowMsg{card: cardAt(t, m, "id-mac/a"), report: showReport{ID: "a"}})
	wantShows(t, popupText_(m), "L land · P open PR · o task.md")
	m, cmd = press(m, "P")
	m = finish(t, m, cmd)
	if got := w.ran("pr.sh"); got != [3]int{0, 0, 1} {
		t.Fatalf("pr.sh ran %v", got)
	}
	wantArgs(t, w.mac.Home, "pr.sh", "open", "a")
	wantShows(t, popupText_(m), "a · opening PR · mac")
}

func TestMergeThereNeedsASecondMOnTheCardOfThatMachine(t *testing.T) {
	w := newFleetWorld(t)
	m := on(t, w.board(readyPR()), "id-vps/a")
	m, cmd := press(m, "M")
	if cmd != nil || m.armed != (armed{"M", "id-vps/a"}) {
		t.Fatalf("first M arms: %q %q", m.armed, m.actErr)
	}
	wantShows(t, m.footer(), "press M again to merge vps/a (this deploys)")
	m.follow("id-mac/a")
	m, cmd = press(m, "M")
	if cmd != nil || m.armed != (armed{"M", "id-mac/a"}) {
		t.Fatalf("the same id elsewhere is another card: %q", m.armed)
	}
	m, cmd = press(m, "M")
	m = finish(t, m, cmd)
	if got := w.ran("pr.sh"); got != [3]int{0, 0, 1} {
		t.Fatalf("pr.sh ran %v", got)
	}
	wantArgs(t, w.mac.Home, "pr.sh", "merge", "a")

	m = on(t, m, "id-vps/a")
	m, _ = press(m, "M")
	m, _ = send(m, listed(testNow, onList("vps", "unreachable"), onList("mac", "connected")))
	if m.armed != (armed{}) {
		t.Error("a machine that goes offline disarms")
	}
}

func TestOneActionAtATimeOnEachMachine(t *testing.T) {
	w := newFleetWorld(t)
	m := w.board(doneBuild())
	m, _ = send(m, localTasks(task("a", "done", "2026-12-12 14:00")))
	m = on(t, m, "id-vps/a")
	m, _ = land(m)
	m, cmd := press(m, "P")
	if cmd != nil || m.actErr != "landing vps/a already running" {
		t.Errorf("%v %q", cmd != nil, m.actErr)
	}
	m = on(t, m, "id-mac/a")
	m, cmd = land(m)
	if cmd == nil {
		t.Fatalf("mac is free: %q", m.actErr)
	}
	m = on(t, m, "a")
	m, cmd = land(m)
	if cmd == nil {
		t.Fatalf("this machine is free: %q", m.actErr)
	}
	wantShows(t, m.footer(), "landing a…", "landing vps/a…", "landing mac/a…")
	m, _ = send(m, actionDoneMsg{action: landAction, id: "a", out: "here"})
	wantShows(t, m.footer(), "landing vps/a…", "landing mac/a…")
}

func TestKeysThereAreRefusedWhileTheMachineCannotBeRead(t *testing.T) {
	w := newFleetWorld(t)
	s := readyPR()
	s.Tasks = append(s.Tasks, task("d", "done", "2026-12-12 14:00"))
	for state, says := range map[string]string{"unreachable": "vps is not reachable", "connecting": "vps is reconnecting"} {
		m := w.board(s)
		m, _ = send(m, listed(testNow, onList("vps", state), onList("mac", "connected")))
		for _, key := range []string{"L", "P"} {
			next, cmd := press(on(t, m, "id-vps/d"), key)
			if cmd != nil || next.actErr != says {
				t.Errorf("%s %s: %q", state, key, next.actErr)
			}
		}
		next, cmd := press(on(t, m, "id-vps/a"), "M")
		if cmd != nil || next.armed != (armed{}) || next.actErr != says {
			t.Errorf("%s M: %q", state, next.actErr)
		}
	}
}

func TestWhatALandThereEndsWith(t *testing.T) {
	m := fleetModel(t, onList("vps", "connected"))
	m, _ = send(m, answered("vps", doneBuild()))
	done := actionDoneMsg{action: landAction, id: "a", machine: "id-vps", name: "vps"}
	for _, c := range []struct {
		name  string
		err   error
		says  []string
		never string
	}{
		{name: "failed", err: &thereError{Machine: "vps", Code: 1, Cause: "land of a failed"}, says: []string{"a · land failed · vps", "land of a failed", "the output"}, never: "nothing was sent"},
		{name: "lost", err: &remoteError{Kind: mayHaveRun, Machine: "vps", Cause: "it may still be running"}, says: []string{"a · land not confirmed · vps", "may have run", "it may still be running"}, never: "nothing was sent"},
		{name: "unreachable", err: &remoteError{Kind: notReachable, Machine: "vps", Cause: "no route"}, says: []string{"a · land not started · vps", "nothing was sent", "no route"}, never: "may have"},
	} {
		msg := done
		msg.out, msg.err = "the output", c.err
		next, _ := send(m, msg)
		text := popupText_(next)
		wantShows(t, text, c.says...)
		if strings.Contains(text, c.never) || namesHc.MatchString(text) {
			t.Errorf("%s:\n%s", c.name, text)
		}
	}
	// A second result keeps the first one behind it; a form keeps its text.
	done.out = "first"
	m, _ = send(m, done)
	m, _ = send(m, actionDoneMsg{action: landAction, id: "z", out: "second"})
	wantShows(t, popupText_(m), "second")
	m, _ = press(m, "esc")
	wantShows(t, popupText_(m), "first")
	m, _ = press(m, "esc", "n")
	m, _ = send(m, done)
	if m.popup.kind != popupNewTask {
		t.Fatal("the form stays")
	}
	wantShows(t, m.footer(), "land vps/a: first")
}

func TestTheSmallerKeysThereReachThatMachine(t *testing.T) {
	w := newFleetWorld(t)
	name, failed := "20260101-000000-1.md", "20260101-000000-2.md"
	homes := []string{w.Home, w.vps.Home, w.mac.Home}
	for _, home := range homes {
		put2(t, home+"/.harlo/intake/"+name, "Source: cli\n\na")
		put2(t, home+"/.harlo/intake/failed/"+failed, "Error: no\nSource: cli\n\nb")
	}
	s := snapshot{WatcherLive: boolp(true), Requests: []Request{{Name: name, Content: "a\n", Body: "a"}},
		Failed: []Request{{Name: failed, Content: "Error: no\n\nb\n", Body: "b"}}}
	left := func(dir string) (n [3]int) {
		for i, home := range homes {
			found, _ := filepath.Glob(home + "/.harlo/intake/" + dir + "*.md")
			n[i] = len(found)
		}
		return n
	}
	act := func(m model, address, key, offered string) model {
		t.Helper()
		m, _ = press(on(t, m, address), "enter")
		wantShows(t, popupText_(m), offered)
		m, cmd := press(m, key)
		if m.popup != nil {
			t.Errorf("the popup closes: %q", popupText_(m))
		}
		m = finish(t, m, cmd)
		if m.actErr != "" {
			t.Errorf("%s: %q", address, m.actErr)
		}
		return m
	}
	m := w.board(s)
	m = act(m, "id-vps/"+name, "x", "x delete the request")
	if got := left(""); got != [3]int{1, 0, 1} {
		t.Errorf("pending left %v", got)
	}
	m = act(m, "id-mac/failed/"+failed, "r", "r re-queue · x delete")
	if got, pending := left("failed/"), left(""); got != [3]int{1, 1, 0} || pending != [3]int{1, 0, 2} {
		t.Errorf("failed %v pending %v", got, pending)
	}
	act(m, "id-vps/failed/"+failed, "x", "x delete")
	if got := left("failed/"); got != [3]int{1, 0, 0} {
		t.Errorf("failed left %v", got)
	}
	// What is refused there is said.
	m, _ = press(on(t, w.board(s), "id-vps/"+name), "enter")
	m, cmd := press(m, "x")
	m = finish(t, m, cmd)
	wantShows(t, m.actErr, "vps: the Request is gone", name)
}

func TestXRemovesAFailedIntakeThere(t *testing.T) {
	w := newFleetWorld(t)
	writeExe(t, w.vps.Home+"/.local/bin/hc", "#!/bin/sh\nFAKE_DIR="+shellWords([]string{w.dir})+" exec "+shellWords([]string{w.dir + "/bin/hc"})+" \"$@\"\n")
	failed := 1
	w.Listed = map[string][]fakeTerm{"leads": {{Address: "x/intake-b-1", Name: "intake-b-1", State: "finished", ExitCode: &failed, Labels: []string{"role=intake"}}}}
	w.Terminals = map[string][]string{"x/intake-b-1": {"x"}}
	w.save()
	m := w.board(snapshot{WatcherLive: boolp(true), Intakes: []IntakeTerm{{ID: "b-1", ExitCode: 1}}})
	m = on(t, m, "id-vps/intake-b-1")
	m, _ = send(m, remoteShowMsg{card: cardAt(t, m, "id-vps/intake-b-1"), intent: "intake", report: showReport{Intake: "broke\n"}})
	wantShows(t, popupText_(m), "x remove the failed intake")
	m, cmd := press(m, "x")
	m = finish(t, m, cmd)
	w.load()
	if m.actErr != "" || w.Terminals["x/intake-b-1"] != nil {
		t.Errorf("%q\n%s", m.actErr, w.log())
	}
}

func stuckTask() snapshot {
	stuck := task("s", "paused", "2026-12-12 14:00")
	stuck.Row.Now, stuck.Row.Next = "can't launch: not trusted", "run: bash ~/.claude/skills/delegate/launch-checks.sh accept s"
	return tasksThere(stuck)
}

// cantLaunchPopup is the can't-launch popup of the task s of a machine.
func cantLaunchPopup(t *testing.T, m model, machine string) model {
	t.Helper()
	m = on(t, m, "id-"+machine+"/s")
	card := cardAt(t, m, "id-"+machine+"/s")
	m, _ = send(m, remoteShowMsg{card: card, intent: "cantlaunch", report: showReport{SummaryInput: SummaryInput{Next: "run: bash ~/.claude/skills/delegate/launch-checks.sh accept s"}}})
	return m
}

func TestRRetriesATaskOnItsMachine(t *testing.T) {
	w := newFleetWorld(t)
	m := cantLaunchPopup(t, w.board(stuckTask()), "mac")
	wantShows(t, popupText_(m), "Fix: run: harlo task trust s --machine mac", "r retry the task")
	m, cmd := press(m, "r")
	if again, second := press(m, "r"); second != nil {
		t.Errorf("a second r while it is sent: %q", again.actErr)
	}
	m = finish(t, m, cmd)
	if got := w.ran("request.sh"); got != [3]int{0, 0, 1} {
		t.Fatalf("request.sh ran %v", got)
	}
	wantArgs(t, w.mac.Home, "request.sh", "-", "--id", "s", "--source", "harlo")
	if m.popup != nil || cardAt(t, m, "id-mac/s").Answered != "retry" || cardAt(t, m, "id-vps/s").Answered != "" {
		t.Errorf("popup %q, answered %q", popupText_(m), cardAt(t, m, "id-mac/s").Answered)
	}
	m, _ = send(m, readAfter("mac", stuckTask()))
	if got := cardAt(t, m, "id-mac/s").Answered; got != "" {
		t.Errorf("a later read says what holds: %q", got)
	}
}

func TestFixesThereRunFromHere(t *testing.T) {
	for _, c := range [][2]string{
		{"run: bash ~/.claude/skills/delegate/launch-checks.sh accept b-1", "run: harlo task trust b-1 --machine vps"},
		{"git -C /home/u/my repo push", "harlo task push b-1 --machine vps"},
		{"run: make it", "on vps: make it"},
		{"finish with git -C /w push", "finish on vps with git -C /w push"},
		{"review", "review"},
	} {
		if got := fixThere(c[0], "b-1", "vps"); got != c[1] {
			t.Errorf("%q: %q", c[0], got)
		}
	}
}

func TestTheFormHasNoMachineFieldWithThisMachineAlone(t *testing.T) {
	m, _ := press(boardModel(), "n")
	if text := popupText_(m); strings.Contains(text, "Machine") || strings.Contains(text, "tab") {
		t.Error(text)
	}
}

// formBoard is a board whose machines have their own repos.
func (w fleetWorld) formBoard() model {
	w.t.Helper()
	m := fleetModel(w.t, onList("vps", "connected"), onList("mac", "connected"))
	for _, name := range []string{"vps", "mac"} {
		info := task("c", "implement", "2026-12-12 14:00")
		info.Repo = "/srv/" + name + "-repo"
		m, _ = send(m, answered(name, tasksThere(info)))
	}
	local := task("a", "implement", "2026-12-12 14:59")
	local.Repo = "/w/here-repo"
	m, _ = send(m, localTasks(local))
	m.popup = nil
	return m
}

func TestTheNewTaskFormChoosesAMachine(t *testing.T) {
	w := newFleetWorld(t)
	m := w.formBoard()
	m, _ = press(m, "n")
	wantShows(t, popupText_(m), "Machine: laptop", "/w/here-repo", "tab machine")
	if strings.Contains(popupText_(m), "vps-repo") {
		t.Error("the repos of another machine")
	}
	m, _ = press(m, "tab")
	wantShows(t, popupText_(m), "Machine: vps", "▶ /srv/vps-repo")
	m, _ = press(m, "tab", "tab", "tab")
	wantShows(t, popupText_(m), "Machine: vps")

	// The machine chosen with m is the default.
	m.popup, m.filter = nil, "id-mac"
	m, _ = press(m, "n")
	wantShows(t, popupText_(m), "Machine: mac", "▶ /srv/mac-repo")
}

// typedForm is a form for a task on a machine, its text typed: repo is what was typed as the path.
func typedForm(t *testing.T, m model, machine, repo, text string) model {
	t.Helper()
	m.popup = nil
	m, _ = press(m, "n")
	for i := 0; i < 3 && m.popup.form.target().name != machine; i++ {
		m, _ = press(m, "tab")
	}
	m, _ = press(m, "down", "down", "down")
	m.popup.form.path.SetValue(repo)
	m, _ = press(m, "enter")
	if m.popup.form.stage != stageText {
		t.Fatalf("not at the text: %s", popupText_(m))
	}
	m.popup.form.text.SetValue(text)
	return m
}

func TestANewTaskGoesToTheChosenMachine(t *testing.T) {
	w := newFleetWorld(t)
	m := w.formBoard()
	m, _ = press(m, "n", "tab", "down")
	m.popup.form.path.SetValue("rel/path")
	m, _ = press(m, "enter")
	wantShows(t, popupText_(m), "give the full path as it is on vps, or one from ~/")

	// A path that is not on this machine is checked there, and ~ is that machine's home.
	m = typedForm(t, m, "vps", "~", nasty)
	wantShows(t, popupText_(m), "New task in ~ on vps")
	m, cmd := press(m, "enter")
	wantShows(t, popupText_(m), "sending to vps…")
	if again, second := press(m, "enter"); second != nil {
		t.Errorf("a second Enter: %q", popupText_(again))
	}
	m = finish(t, m, cmd)
	if m.popup != nil || w.ran("request.sh") != [3]int{0, 1, 0} {
		t.Fatalf("%v %s", w.ran("request.sh"), popupText_(m))
	}
	wantArgs(t, w.vps.Home, "request.sh", nasty, "--repo", w.vps.Home, "--source", "harlo")
	if !m.remote("id-vps").loading {
		t.Error("read at once")
	}
}

func TestANewTaskThatWasNotSentKeepsItsText(t *testing.T) {
	w := newFleetWorld(t)
	w.vps.ErrKind, w.vps.ErrMessage = "unreachable", "vps is unreachable: no route"
	w.save()
	m := typedForm(t, w.formBoard(), "vps", "", "keep me")
	m, cmd := press(m, "enter")
	m = finish(t, m, cmd)
	wantShows(t, popupText_(m), "nothing was sent: vps is unreachable: no route", "keep me")
	m, cmd = press(m, "enter")
	if cmd == nil {
		t.Fatal("Enter works again")
	}
	// Closed while it is on its way: the text is kept until it is known what came of it.
	m, _ = press(m, "esc")
	m = finish(t, m, cmd)
	wantShows(t, m.actErr, "vps: nothing was sent: vps is unreachable: no route")
	m, _ = press(m, "n")
	wantShows(t, popupText_(m), "keep me", "nothing was sent")
	// shift+tab goes back to the repo and the machine, with the text kept.
	back, _ := send(m, tea.KeyPressMsg{Code: tea.KeyTab, Mod: tea.ModShift})
	wantShows(t, popupText_(back), "which repo?", "Machine: vps")
	m, _ = press(m, "esc", "n")
	wantShows(t, popupText_(m), "which repo?")
}

func TestANewTaskThatMayHaveBeenSentIsBlockedUntilTheMachineWasRead(t *testing.T) {
	w := newFleetWorld(t)
	lose := func(message string) {
		w.vps.ErrKind, w.vps.ErrMessage = "unavailable", message
		w.save()
	}
	lose("lost the line to vps during the call")
	before := tasksThere(task("c", "implement", "2026-12-12 14:00"))
	before.Requests = []Request{{Name: "old.md", Body: "was there"}}
	m := w.formBoard()
	m, _ = send(m, answered("vps", before))
	m = typedForm(t, m, "vps", "", "the lost task")
	m, cmd := press(m, "enter")
	early := answered("vps", before)
	early.started = time.Now().Add(-time.Minute)
	m = finish(t, m, cmd)
	wantShows(t, popupText_(m), "may have been sent", "blocked until vps was read", "the lost task", "ctrl+n new task")
	if !m.remote("id-vps").loading {
		t.Error("read at once")
	}
	// A read that began before the failure says nothing about it.
	m, _ = send(m, early)
	if _, again := press(m, "enter"); again != nil {
		t.Fatal("still blocked")
	}
	// Closing keeps the block and the text; n brings it back.
	m, _ = press(m, "esc", "n")
	wantShows(t, popupText_(m), "may have been sent", "the lost task")
	// Another task for the same machine is refused, another machine is free.
	other, _ := send(m, tea.KeyPressMsg{Code: 'n', Mod: tea.ModCtrl})
	wantShows(t, popupText_(other), "which repo?", "Machine: laptop")
	other, _ = press(other, "tab", "down", "down", "enter")
	other.popup.form.text.SetValue("second")
	other, second := press(other, "enter")
	if second != nil {
		t.Fatal("sent while vps is blocked")
	}
	wantShows(t, popupText_(other), "may have been sent", "nothing is sent")

	after := before
	after.Requests = append([]Request{{Name: "new.md", Body: "the lost task"}}, before.Requests...)
	m, _ = send(m, readAfter("vps", after))
	wantShows(t, popupText_(m), "may have been sent", "new on vps since then: Request: the lost task")
	if strings.Contains(popupText_(m), "was there") {
		t.Error("lists what was there before")
	}
	w.vps.ErrKind = ""
	w.save()
	m, cmd = press(m, "enter")
	m = finish(t, m, cmd)
	if m.popup != nil || w.ran("request.sh") != [3]int{0, 1, 0} {
		t.Errorf("Enter works again: %v %s", w.ran("request.sh"), popupText_(m))
	}
	if m, _ = press(m, "n"); strings.Contains(popupText_(m), "the lost task") {
		t.Error("a sent draft is gone")
	}
}

func TestADraftThatWasReadIsDroppedWithEsc(t *testing.T) {
	w := newFleetWorld(t)
	w.vps.ErrKind, w.vps.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.save()
	m := typedForm(t, w.formBoard(), "vps", "", "the lost task")
	m, cmd := press(m, "enter")
	m, _ = press(m, "esc")
	m = finish(t, m, cmd)
	wantShows(t, m.actErr, "vps: may have been sent")
	same := tasksThere(task("c", "implement", "2026-12-12 14:00"))
	same.Tasks[0].Repo = "/srv/vps-repo"
	m, _ = send(m, readAfter("vps", same))
	m, _ = press(m, "n")
	wantShows(t, popupText_(m), "may have been sent", "nothing new on vps since then", "the lost task")
	m, _ = press(m, "esc", "n")
	wantShows(t, popupText_(m), "which repo?")
}

func TestAMachineThatLeftTheListTakesNothingAndHoldsNoDraft(t *testing.T) {
	w := newFleetWorld(t)
	m := typedForm(t, w.formBoard(), "vps", "", "text")
	m, _ = send(m, listed(testNow, onList("mac", "connected")))
	m, cmd := press(m, "enter")
	if cmd != nil {
		t.Fatal("sent")
	}
	wantShows(t, popupText_(m), "not on the list any more, nothing was sent", "text")

	w.vps.ErrKind, w.vps.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.save()
	m = typedForm(t, w.formBoard(), "vps", "", "text")
	m, cmd = press(m, "enter")
	m = finish(t, m, cmd)
	m, _ = send(m, listed(testNow, onList("mac", "connected")))
	m, _ = press(m, "esc", "n")
	wantShows(t, popupText_(m), "which repo?")
}

func askingTask() snapshot {
	q := task("q", "paused", "2026-12-12 14:00")
	q.Row.Now = "intake question"
	return tasksThere(q)
}

// questionPopup is the answer form of the task q of a machine, as Enter on its card opens it.
func questionPopup(t *testing.T, m model, machine string) model {
	t.Helper()
	m = on(t, m, "id-"+machine+"/q")
	m, cmd := press(m, "enter")
	if m.popup == nil {
		if cmd == nil {
			t.Fatalf("no read: %q", m.actErr)
		}
		card := cardAt(t, m, "id-"+machine+"/q")
		m, _ = send(m, remoteShowMsg{card: card, intent: "question", report: showReport{SummaryInput: SummaryInput{TaskMD: "## Open questions\n\nWhich one?\n"}}})
	}
	if m.popup == nil || m.popup.kind != popupAnswer {
		t.Fatalf("no answer form: %s %q", popupText_(m), m.actErr)
	}
	return m
}

func TestAnAnswerGoesToTheTasksMachine(t *testing.T) {
	w := newFleetWorld(t)
	putTask(t, w.mac.Home, "q", "paused", "intake question")
	m := questionPopup(t, w.board(askingTask()), "mac")
	wantShows(t, popupText_(m), "Intake question for q · mac", "Which one?")
	m.popup.answer.text.SetValue(nasty)
	m, cmd := press(m, "enter")
	wantShows(t, popupText_(m), "sending to mac…")
	m = finish(t, m, cmd)
	if m.popup != nil || w.ran("request.sh") != [3]int{0, 0, 1} {
		t.Fatalf("%v %s", w.ran("request.sh"), popupText_(m))
	}
	wantArgs(t, w.mac.Home, "request.sh", nasty, "--id", "q", "--answer", "--source", "harlo")
	if got := cardAt(t, m, "id-mac/q"); got.Answered != "answer" || got.Col != ColPlan {
		t.Errorf("answered right away: %q in %d", got.Answered, got.Col)
	}
	if cardAt(t, m, "id-vps/q").Answered != "" {
		t.Error("the other q is not answered")
	}
	// A read that began before the send does not undo it.
	early := answered("mac", askingTask())
	early.started = time.Now().Add(-time.Minute)
	m, _ = send(m, early)
	if cardAt(t, m, "id-mac/q").Answered != "answer" {
		t.Error("an older read undid it")
	}
}

func TestAnAnswerThatMayHaveBeenSentIsKeptAndBlocksTheMachine(t *testing.T) {
	w := newFleetWorld(t)
	w.vps.ErrKind, w.vps.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.save()
	s := askingTask()
	s.Tasks = append(s.Tasks, stuckTask().Tasks...)
	m := questionPopup(t, w.board(s), "vps")
	m.popup.answer.text.SetValue("this one")
	m, cmd := press(m, "enter")
	m = finish(t, m, cmd)
	wantShows(t, popupText_(m), "may have been sent", "blocked until vps was read", "this one")
	m, _ = press(m, "esc")
	m = questionPopup(t, m, "vps")
	wantShows(t, popupText_(m), "may have been sent", "this one")
	m, _ = press(m, "esc")

	// A retry on the same machine is blocked too.
	stuck := cantLaunchPopup(t, m, "vps")
	stuck, retry := press(stuck, "r")
	if retry != nil {
		t.Fatal("sent")
	}
	wantShows(t, stuck.actErr, "vps", "may have been sent", "nothing is sent")

	m = questionPopup(t, m, "vps")
	m, _ = send(m, readAfter("vps", s))
	wantShows(t, popupText_(m), "may have been sent", "nothing new on vps since then")
	if _, again := press(m, "enter"); again == nil {
		t.Error("Enter works again")
	}
}

func TestARetryThatMayHaveBeenSentShowsItInItsPopup(t *testing.T) {
	w := newFleetWorld(t)
	w.vps.ErrKind, w.vps.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.save()
	m := cantLaunchPopup(t, w.board(stuckTask()), "vps")
	m, cmd := press(m, "r")
	m = finish(t, m, cmd)
	wantShows(t, popupText_(m), "may have been sent", "blocked until vps was read")
	m, _ = press(m, "esc")
	m = cantLaunchPopup(t, m, "vps")
	wantShows(t, popupText_(m), "may have been sent")
	m, _ = send(m, readAfter("vps", stuckTask()))
	wantShows(t, popupText_(m), "nothing new on vps since then")

	w.vps.ErrKind = "unreachable"
	w.save()
	m, cmd = press(m, "r")
	m = finish(t, m, cmd)
	wantShows(t, popupText_(m), "nothing was sent")
}

func TestAKeptTextNeverMakesTheFormTallerThanItsPopup(t *testing.T) {
	w := newFleetWorld(t)
	w.vps.ErrKind, w.vps.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.save()
	m := typedForm(t, w.formBoard(), "vps", "", "the lost task")
	m, cmd := press(m, "enter")
	m = finish(t, m, cmd)
	after := snapshot{WatcherLive: boolp(true)}
	for i := range 30 {
		after.Requests = append(after.Requests, Request{Name: itoa(i) + ".md", Body: "a long request text that does not fit one row of a narrow popup"})
	}
	m, _ = send(m, readAfter("vps", after))
	for _, size := range [][2]int{{200, 40}, {80, 24}, {50, 16}} {
		m, _ = send(m, tea.WindowSizeMsg{Width: size[0], Height: size[1]})
		m, _ = press(m, "esc")
		m, _ = send(m, answered("vps", tasksThere()))
		m = typedForm(t, m, "vps", "", "the lost task")
		m, cmd = press(m, "enter")
		m = finish(t, m, cmd)
		m, _ = send(m, readAfter("vps", after))
		width, height := m.popupMax()
		rows := strings.Split(popupText_(m), "\n")
		if len(rows) > height || len([]rune(rows[0])) > width+4 {
			t.Errorf("%v: %d rows of %d\n%s", size, len(rows), height, popupText_(m))
		}
		wantShows(t, popupText_(m), "may have been sent", "esc cancel")
		m, _ = press(m, "esc")
	}
}

func TestNoFileOfThisMachineIsUsedForACardThere(t *testing.T) {
	w := newFleetWorld(t)
	m := w.board(doneBuild())
	m.cfg.DelegationsDir = t.TempDir()
	put2(t, filepath.Join(m.cfg.DelegationsDir, "a", "task.md"), "the local text")
	m = on(t, m, "id-vps/a")
	m, _ = send(m, remoteShowMsg{card: cardAt(t, m, "id-vps/a"), report: showReport{ID: "a", SummaryInput: SummaryInput{TaskMD: "the text there"}}})
	m, _ = press(m, "o")
	if m.popup.text != "the text there" {
		t.Errorf("%q", m.popup.text)
	}
	if _, err := os.Stat(filepath.Join(m.cfg.DelegationsDir, ".pings.seen")); err == nil {
		t.Error("wrote here")
	}
}
