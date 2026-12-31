// A chat whose terminal there cannot be removed, as when the line drops during the chat.
package main

import (
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// chatWorld is a world with one machine whose `harlo lead attach` ends well.
func chatWorld(t *testing.T) (*world, *fakeMachine) {
	t.Helper()
	w := newWorld(t)
	there := w.addMachine("vps")
	installHarlo(t, there.Home, standIn)
	return w, there
}

// attachThere runs `harlo lead attach --machine vps` and returns its exit code and what it said.
func attachThere(t *testing.T) (int, string) {
	t.Helper()
	var s session
	cons := s.io(true, "")
	code := 0
	if err := (&chat{machine: "vps", id: "b-x", console: cons}).Run(); err != nil {
		code = cons.fail(err)
	}
	return code, s.err.String()
}

// calls counts the calls of one terminal command.
func (w *world) calls(command string) int { return strings.Count(w.log(), "hc "+command+" ") }

func TestAChatOnALostLineSaysItMayStillBeOpenThere(t *testing.T) {
	w, there := chatWorld(t)
	there.ErrKind, there.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.save()
	code, said := attachThere(t)
	if code != 4 || said != "harlo: the line to vps was lost: its end of the chat may still be open there\n" {
		t.Errorf("code %d: %q", code, said)
	}
	if w.calls("kill") != 1 || w.calls("rm") != 0 {
		t.Errorf("not repeated on a lost line:\n%s", w.log())
	}
}

func TestAChatTerminalStillEndingIsRemovedByRepeating(t *testing.T) {
	w, _ := chatWorld(t)
	w.Ending = 2
	w.save()
	code, said := attachThere(t)
	w.load()
	if code != 0 || w.calls("rm") != 3 || len(w.Terminals) != 0 {
		t.Errorf("code %d %q, left %v", code, said, w.Terminals)
	}
}

func TestAChatThatCouldNotBeOpenedSentNothing(t *testing.T) {
	w, there := chatWorld(t)
	there.ErrKind, there.ErrMessage = "unavailable", "vps is unreachable: no route"
	w.Next.RunRefused = true
	w.save()
	code, said := attachThere(t)
	if code != 3 || !strings.Contains(said, "not reachable, nothing was sent") {
		t.Errorf("code %d: %q", code, said)
	}
	if w.calls("kill") != 1 || w.calls("rm") != 0 {
		t.Errorf("not repeated on a lost line:\n%s", w.log())
	}
}

func TestAChatThatMayHaveStartedExitsFour(t *testing.T) {
	for _, c := range []struct {
		name, errKind, said string
		left                int
	}{
		{name: "removed", said: "harlo: vps: the command may have run, check before you repeat it: lost the line to vps during the call\n"},
		{name: "not removed", errKind: "unavailable", said: "harlo: the line to vps was lost: its end of the chat may still be open there\n", left: 1},
	} {
		t.Run(c.name, func(t *testing.T) {
			w, there := chatWorld(t)
			there.ErrKind, there.ErrMessage = c.errKind, "lost the line to vps during the call"
			w.Next.RunLost = true
			w.save()
			code, said := attachThere(t)
			w.load()
			if code != 4 || said != c.said || len(w.Terminals) != c.left {
				t.Errorf("code %d: %q, there %v", code, said, w.Terminals)
			}
		})
	}
}

func TestTheBoardRemovesAChatTerminalThatStartedOnALostLine(t *testing.T) {
	w, there := chatWorld(t)
	there.ErrKind, there.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.Next.RunLost = true
	w.save()
	m := fleetModel(t, onList("vps", "connected"))
	r := m.remote("id-vps")
	c := m.boardChat(r, "b-x")
	var s session
	c.console = s.io(true, "")
	m, _ = m.chatDone(c.done(r.id, c.Run()))
	if len(r.leftOpen) != 1 || !strings.HasPrefix(r.leftOpen[0], "chat-b-x-") {
		t.Fatalf("kept %q, %q", r.leftOpen, m.actErr)
	}
	r.loading = false
	there.ErrKind = ""
	w.save()
	m, tried := removal(m)
	if len(tried) != 1 {
		t.Fatalf("%+v", tried)
	}
	m, _ = send(m, tried[0])
	w.load()
	if len(r.leftOpen) != 0 || len(w.Terminals) != 0 {
		t.Errorf("kept %q, there %v", r.leftOpen, w.Terminals)
	}
}

func TestAChatWithAStalledLineGivesTheBoardBack(t *testing.T) {
	w, there := chatWorld(t)
	there.ErrKind, there.ErrMessage = "unavailable", "lost the line to vps during the call"
	there.Stall = 400 * time.Millisecond
	w.save()
	short(t, &chatPatience, 100*time.Millisecond)
	m := fleetModel(t, onList("vps", "connected"))
	r := m.remote("id-vps")
	c := m.boardChat(r, "b-x")
	var s session
	c.console = s.io(true, "")
	err := c.Run()
	if err != nil || c.late == nil {
		t.Fatalf("back before the clean-up ended: %v", err)
	}
	r.loading = false
	m, cmd := m.chatDone(c.done(r.id, err))
	if m.actErr != "" || cmd == nil {
		t.Fatalf("%q", m.actErr)
	}
	r.loading = true // the read that started at once has not ended
	m, _ = send(m, lateChatCmd(r.id, c.late)())
	if m.actErr != "the line to vps was lost: its end of the chat may still be open there" {
		t.Errorf("%q", m.actErr)
	}
	if len(r.leftOpen) != 1 || !strings.HasPrefix(r.leftOpen[0], "chat-b-x-") {
		t.Errorf("kept %q", r.leftOpen)
	}
}

func TestAChatOnAGoodLineIsCleanedUpBeforeTheBoardIsBack(t *testing.T) {
	w, there := chatWorld(t)
	writeExe(t, filepath.Join(there.Home, "src", "my harlo", "cli", "harlo"), "#!/bin/sh\necho 'harlo: b-x has no live lead' >&2\nexit 1\n")
	short(t, &chatPatience, time.Minute) // a slow test machine must not give the board back early
	m := fleetModel(t, onList("vps", "connected"))
	c := m.boardChat(m.remote("id-vps"), "b-x")
	var s session
	c.console = s.io(true, "")
	err := c.Run()
	w.load()
	if err == nil || err.Error() != "vps: b-x has no live lead" || c.late != nil || len(w.Terminals) != 0 {
		t.Errorf("%v, left %v", err, w.Terminals)
	}
}

// removal is the result of the try to remove a left chat terminal that a read starts, if it starts one.
func removal(m model) (model, []removedMsg) {
	m, cmd := send(m, answered("vps", tasksThere()))
	var tried []removedMsg
	for _, msg := range runAll(cmd) {
		if r, ok := msg.(removedMsg); ok {
			tried = append(tried, r)
		}
	}
	return m, tried
}

func TestAChatTerminalLeftThereIsRemovedAfterALaterRead(t *testing.T) {
	w, there := chatWorld(t)
	w.Terminals = map[string][]string{"vps/chat-b-x-abc": {"true"}}
	there.ErrKind, there.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.save()
	m := fleetModel(t, onList("vps", "connected"))
	r := m.remote("id-vps")
	m, _ = send(m, chatDoneMsg{machine: r.id, err: &leftOpenError{Machine: "vps", Name: "chat-b-x-abc", What: "its end of the chat"}})
	m.actErr = ""

	if m, _ = send(m, readFailed("vps", &remoteError{Kind: mayHaveRun})); r.removing {
		t.Fatal("not after a failed read")
	}
	m, tried := removal(m)
	if len(tried) != 1 || tried[0].err == nil {
		t.Fatalf("%+v", tried)
	}
	m, again := removal(m)
	if len(again) != 0 {
		t.Fatal("one try at a time")
	}
	m, _ = send(m, tried[0])
	if m.actErr != "" || len(r.leftOpen) != 1 {
		t.Fatalf("no error is shown: %q, kept %q", m.actErr, r.leftOpen)
	}

	there.ErrKind = ""
	w.save()
	m, tried = removal(m)
	if len(tried) != 1 {
		t.Fatalf("%+v", tried)
	}
	m, _ = send(m, tried[0])
	w.load()
	if len(r.leftOpen) != 0 || len(w.Terminals) != 0 {
		t.Errorf("kept %q, there %v", r.leftOpen, w.Terminals)
	}
	if _, tried = removal(m); len(tried) != 0 {
		t.Errorf("done with: %+v", tried)
	}
}

func TestAChatTerminalThatIsGoneCountsAsRemoved(t *testing.T) {
	chatWorld(t)
	if err := removeThere("vps/chat-b-x-gone"); err != nil {
		t.Error(err)
	}
}

func TestALoginTerminalOnALostLineNamesTheLogin(t *testing.T) {
	w, there := chatWorld(t)
	there.ErrKind, there.ErrMessage = "unavailable", "lost the line to vps during the call"
	w.save()
	var s session
	err := openLogin(s.io(true, ""), w.hcMachine("vps"), "harlo-login-claude", "claude")
	if err == nil || err.Error() != "the line to vps was lost: the claude login may still be open there" {
		t.Error(err)
	}
}
