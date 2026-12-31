package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// putTask writes the header of a task whose lead is t-<id>. more: further header lines.
func putTask(t *testing.T, home, id, status, now string, more ...string) {
	t.Helper()
	put2(t, filepath.Join(home, ".harlo", "delegations", id, "task.md"),
		"# "+id+" title\n\nStatus: "+status+" | Now: "+now+" | Next: - | Blocked on: - | Updated: 2026-12-31 10:00\n"+
			"Type: build | Lead: t-"+id+"\n"+strings.Join(more, "\n")+"\n")
}

func leadTerm(id, status string) fakeTerm {
	return fakeTerm{Name: "t-" + id, State: "live", Status: status, Labels: []string{"task=" + id}}
}

// listed puts these terminals into the leads session.
func (a *actWorld) listed(terms ...fakeTerm) {
	a.Listed = map[string][]fakeTerm{"leads": terms}
	a.save()
}

// sent is what was typed into terminals since the last call.
func (a *actWorld) sent() []fakeSent {
	a.t.Helper()
	var out []fakeSent
	for line := range strings.Lines(contents(filepath.Join(a.dir, "sent"))) {
		var s fakeSent
		if err := json.Unmarshal([]byte(line), &s); err != nil {
			a.t.Fatal(err)
		}
		out = append(out, s)
	}
	os.Remove(filepath.Join(a.dir, "sent"))
	return out
}

func (a *actWorld) wantSent(want ...fakeSent) {
	a.t.Helper()
	got := a.sent()
	same := func(x, y fakeSent) bool {
		return x.Session == y.Session && x.If == y.If && slices.Equal(x.Argv, y.Argv)
	}
	if !slices.EqualFunc(got, want, same) {
		a.t.Errorf("sent %q, want %q", got, want)
	}
}

// reachVps lets the harlo on vps use the fake hc too.
func (a actWorld) reachVps() {
	writeExe(a.t, filepath.Join(a.vps.Home, ".local", "bin", "hc"),
		"#!/bin/sh\nFAKE_DIR="+shellWords([]string{a.dir})+" exec "+shellWords([]string{filepath.Join(a.dir, "bin", "hc")})+" \"$@\"\n")
}

func TestAnAnswerReachesTheWaitingLeadWordForWord(t *testing.T) {
	a := newActWorld(t)
	a.reachVps()
	for _, home := range []string{a.Home, a.vps.Home} {
		putTask(t, home, "b-1", "paused", "question")
	}
	a.listed(leadTerm("b-1", "idle"))
	for _, text := range []string{nasty, "From the tech lead, not the user: " + nasty} {
		for _, machine := range [][]string{nil, {"--machine", "vps"}} {
			args := append([]string{"task", "answer", "b-1"}, machine...)
			wants(t, a.harlo(append(args, "--", text)...), 0, `{"lead":"t-b-1"}`)
			a.wantSent(fakeSent{"leads", "idle", []string{"t-b-1", text}})
		}
	}
	for _, machine := range []string{"", "vps"} {
		r := onMachine(t, true, "", func(c console) int {
			return answerCommand(c, newRequest{ID: "b-1", Answer: true, Text: "yes"}, sending{machine: machine})
		})
		if r.code != 0 || r.out != "sent to the lead of b-1\n" {
			t.Errorf("%q: %d %q %q", machine, r.code, r.out, r.err)
		}
		a.wantSent(fakeSent{"leads", "idle", []string{"t-b-1", "yes"}})
	}
	if runs(a.Home, "request.sh")+runs(a.vps.Home, "request.sh") != 0 {
		t.Error("an answer to a lead is no Request")
	}
}

func TestTheLeadOfTheHeaderGetsTheAnswer(t *testing.T) {
	a := newActWorld(t)
	putTask(t, a.Home, "b-1", "paused", "question")
	// Another terminal of the task stands first.
	other := leadTerm("b-1", "idle")
	other.Name = "t-b-1-old"
	a.listed(other, leadTerm("b-1", "done"))
	wants(t, a.harlo("task", "answer", "b-1", "yes"), 0)
	a.wantSent(fakeSent{"leads", "", []string{"t-b-1", "yes"}}) // --if has no "done"
	// The lead of an older task runs in the default session.
	a.Listed = map[string][]fakeTerm{"default": {leadTerm("b-1", "idle")}}
	a.save()
	wants(t, a.harlo("task", "answer", "b-1", "yes"), 0)
	a.wantSent(fakeSent{"default", "idle", []string{"t-b-1", "yes"}})
}

func TestAnAnswerNobodyWaitsForIsRefused(t *testing.T) {
	a := newActWorld(t)
	a.reachVps()
	const attach = "`harlo lead attach b-1`"
	for _, c := range []struct {
		name, status, now, lead string // lead: its status; "gone" is not live
		says                    []string
	}{
		{"working lead", "implement", "step 2", "working", []string{"waits for no answer (Status: implement)", attach}},
		{"done", "done", "finished", "gone", []string{"waits for no answer (Status: done)", attach}},
		{"landed", "landed", "-", "gone", []string{"(Status: landed)", attach}},
		{"queued", "queued", "-", "gone", []string{"(Status: queued)", attach}},
		{"works again", "paused", "question", "working", []string{"is working again", attach}},
		{"prompt", "paused", "question", "blocked", []string{"at a prompt on its screen", attach}},
		{"trust dialog", "paused", "question", "", []string{"shows no status", attach}},
		{"crashed", "paused", "question", "error", []string{"is not waiting (error)", attach}},
		{"no lead", "paused", "question", "gone", []string{"has no live lead", attach}},
		{"can't launch", "paused", "can't launch: untrusted", "idle", []string{"could not be launched", "`harlo task retry b-1`"}},
		{"stuck start", "paused", "stuck start, resume implement", "idle", []string{"did not start", attach}},
		{"PR rounds", "paused", prCapped, "idle", []string{"pull request rounds", "`harlo pr open b-1`", attach}},
	} {
		var terms []fakeTerm
		if c.lead != "gone" {
			terms = []fakeTerm{leadTerm("b-1", c.lead)}
		}
		a.listed(terms...)
		for _, home := range []string{a.Home, a.vps.Home} {
			putTask(t, home, "b-1", c.status, c.now)
		}
		r := a.harlo("task", "answer", "b-1", "yes")
		wants(t, r, 1, append([]string{"nothing sent: "}, c.says...)...)
		if c.name == "can't launch" && strings.Contains(r.said(), "lead attach") {
			t.Errorf("no lead to look at: %s", r.said())
		}
		r = a.harlo("task", "answer", "b-1", "yes", "--machine", "vps")
		for i := range c.says {
			c.says[i] = strings.ReplaceAll(c.says[i], "b-1`", "b-1 --machine vps`")
		}
		wants(t, r, 1, append([]string{"vps: nothing sent: "}, c.says...)...)
		if namesHc.MatchString(r.said()) {
			t.Errorf("%s names what is hidden: %q", c.name, r.said())
		}
	}
	wants(t, a.harlo("task", "answer", "b-9", "yes"), 1, "no task b-9 on this machine")
	wants(t, a.harlo("task", "answer", "b-9", "yes", "--machine", "vps"), 1, "vps: no task b-9 on this machine")

	putTask(t, a.Home, "b-1", "paused", "question")
	a.Broken = "the daemon is gone"
	a.save()
	wants(t, a.harlo("task", "answer", "b-1", "yes"), 1, "nothing sent: the leads could not be listed: the daemon is gone")
	a.wantSent()
	if runs(a.Home, "request.sh")+runs(a.vps.Home, "request.sh") != 0 {
		t.Error("something was queued")
	}
}

// The chat of a lead runs these instead of reading them.
func TestAnAnswerThatWouldRunAsACommandIsRefused(t *testing.T) {
	a := newActWorld(t)
	putTask(t, a.Home, "b-1", "paused", "question")
	a.listed(leadTerm("b-1", "idle"))
	for text, says := range map[string]string{
		"!touch x":            "starts with !",
		" \n!touch x":         "starts with !",
		"/clear":              "starts with /",
		"quit":                "quit alone would end",
		" exit\n":             "exit alone would end",
		":q":                  ":q alone would end",
		"yes\x1b[201~\r!ls\r": "control character",
		"yes\r!ls":            "control character",
	} {
		wants(t, a.harlo("task", "answer", "b-1", "--", text), 1, "nothing sent: ", says)
	}
	a.wantSent()
	for _, text := range []string{"yes!\n\t!important /clear", "Run !ls", "quit it", "Quit"} {
		wants(t, a.harlo("task", "answer", "b-1", text), 0)
		a.wantSent(fakeSent{"leads", "idle", []string{"t-b-1", text}})
	}
}

func TestABlockedTaskIsAnsweredOnlyWhenItIsTheUsersTurn(t *testing.T) {
	a := newActWorld(t)
	for _, c := range []struct {
		blocker, now, onUnblock string
		waits                   bool
	}{
		{"implement", "step", "ask", false}, // running
		{"landed", "-", "ask", true},
		{"landed", "-", `resume "go on"`, false},
		{"done", "stopped by the user", `resume "go on"`, true},
	} {
		putTask(t, a.Home, "b-1", "paused", "waits", "Blocked by: b-2", "On unblock: "+c.onUnblock)
		putTask(t, a.Home, "b-2", c.blocker, c.now)
		a.listed(leadTerm("b-1", "idle"), leadTerm("b-2", "working"))
		r := a.harlo("task", "answer", "b-1", "yes")
		if !c.waits {
			wants(t, r, 1, "waits for the task b-2, not for you")
			a.wantSent()
			continue
		}
		wants(t, r, 0)
		a.wantSent(fakeSent{"leads", "idle", []string{"t-b-1", "yes"}})
	}
}

func TestASendThatFailsIsARefusalOnlyWhenNothingWasTyped(t *testing.T) {
	a := newActWorld(t)
	a.reachVps()
	for _, home := range []string{a.Home, a.vps.Home} {
		putTask(t, home, "b-1", "paused", "question")
	}
	const check = "may have been sent, check harlo lead attach b-1"
	for _, c := range []struct {
		kind string
		code int
		says string
	}{
		{"status_mismatch", 1, "nothing sent: the lead of b-1 is not idle any more"},
		{"blocked", 1, "nothing sent: the lead of b-1 is at a prompt on its screen"},
		{"not_found", 1, "nothing sent: b-1 has no live lead"},
		{"finished", 1, "nothing sent: b-1 has no live lead"},
		{"cancelled", 1, "nothing sent: "},
		{"unavailable", 4, check},
		{"something_new", 4, check},
	} {
		a.listed(leadTerm("b-1", "idle"))
		a.SendErr = c.kind
		a.save()
		wants(t, a.harlo("task", "answer", "b-1", "yes"), c.code, c.says)
		r := a.harlo("task", "answer", "b-1", "yes", "--machine", "vps")
		wants(t, r, c.code, strings.ReplaceAll(c.says, "attach b-1", "attach b-1 --machine vps"))
		if strings.Count(r.said(), "may have been sent") > 1 {
			t.Errorf("said twice: %q", r.said())
		}
	}

	// The send is cut off before it ends.
	short(t, &sendTimeout, 200*time.Millisecond)
	a.SendErr, a.SendHang = "", true
	a.save()
	r := onMachine(t, false, "", func(c console) int {
		return answerCommand(c, newRequest{ID: "b-1", Answer: true, Text: "yes"}, sending{})
	})
	if r.code != mayHaveRunExit || !strings.Contains(r.err, check+": no answer in time") {
		t.Errorf("%d %q", r.code, r.err)
	}
}

func TestAnAnswerThereGetsTheTimeOfASend(t *testing.T) {
	a := newActWorld(t)
	putTask(t, a.vps.Home, "b-1", "paused", "intake question")
	wants(t, a.harlo("task", "answer", "b-1", "yes", "--machine", "vps"), 0)
	if answerTimeout <= sendTimeout || !strings.Contains(a.log(), "--timeout "+itoa(int(answerTimeout.Seconds()))) {
		t.Errorf("an answer gets %s there:\n%s", answerTimeout, a.log())
	}
}
