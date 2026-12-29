// What the board sends to another machine: a new task, an answer or a retry, whose text it keeps until it
// is known what came of it, and the smaller actions on the intake queue there
// (docs/delegation/machines.md §3, New task).
package main

import (
	"errors"
	"maps"
	"slices"
	"time"

	tea "charm.land/bubbletea/v2"
)

type sendState int

const (
	sendRunning sendState = iota
	sendNothing           // nothing was sent
	sendUnsure            // may have been sent, and the machine was not read since
	sendRead              // may have been sent, and the machine was read since
)

// draft is one send to another machine that did not succeed (yet).
type draft struct {
	machine, name string // the machine: its id and its name
	task          string // the task it answers or retries, "" for a new task
	req           newRequest
	state         sendState
	failedAt      time.Time
	cause         string            // sendNothing: why
	before        map[string]string // what the machine held when it was sent
	news          []string          // sendRead: what it holds that it did not
	popup         popup             // the form or popup as it was closed, to bring it back
}

func (d *draft) retry() bool { return d.task != "" && !d.req.Answer }

// status is what the form or popup of a draft says about it.
func (d *draft) status() []string {
	switch d.state {
	case sendRunning:
		return []string{"sending to " + d.name + "…"}
	case sendNothing:
		return []string{"nothing was sent: " + d.cause}
	case sendUnsure:
		return []string{"may have been sent", "blocked until " + d.name + " was read"}
	}
	if len(d.news) == 0 {
		return []string{"may have been sent", "nothing new on " + d.name + " since then"}
	}
	return append([]string{"may have been sent", "new on " + d.name + " since then:"}, d.news...)
}

// held: closing its form keeps it. A machine that left the list is never read again, so what may have
// been sent there can be dropped.
func (m model) held(d *draft) bool {
	return d.state == sendRunning || d.state == sendUnsure && m.remote(d.machine) != nil
}

func (m model) findDraft(match func(*draft) bool) *draft {
	for _, d := range slices.Backward(m.drafts) {
		if match(d) {
			return d
		}
	}
	return nil
}

// followUp is the draft of the answer, or of the retry, of a task.
func (m model) followUp(c Card, retry bool) *draft {
	return m.findDraft(func(d *draft) bool { return d.machine == c.Machine && d.task == c.ID && d.retry() == retry })
}

func (m *model) dropDraft(d *draft) {
	m.drafts = slices.DeleteFunc(slices.Clone(m.drafts), func(other *draft) bool { return other == d })
}

// restore opens the form of a draft again, fitted to the terminal as it is now.
func (m model) restore(d *draft) model {
	p := d.popup
	p.draft = d
	w, h := m.popupMax()
	switch p.kind {
	case popupNewTask:
		p.form.resize(w, h)
	case popupAnswer:
		p.answer.resize(w, h)
	}
	m.popup = &p
	return m
}

// closeDraft is what becomes of the draft of a popup that is closed.
func (m *model) closeDraft(p popup) {
	switch d := p.draft; {
	case d == nil:
	case m.held(d):
		d.popup = p
	default:
		m.dropDraft(d)
	}
}

// --- sending ---

// sentMsg is the end of sending a draft.
type sentMsg struct {
	draft *draft
	err   error
	at    time.Time
}

func sendCmd(d *draft) tea.Cmd {
	name, req := d.name, d.req
	return func() tea.Msg {
		err := sendThere(name, req)
		return sentMsg{draft: d, err: err, at: time.Now()}
	}
}

// sendRemote sends what the open form or popup holds to a machine. refused says why it does not.
func (m model) sendRemote(to formMachine, req newRequest) (next model, cmd tea.Cmd, refused string) {
	p := *m.popup
	if d := p.draft; d != nil && (d.state == sendRunning || d.state == sendUnsure) {
		return m, nil, "" // the popup says so already
	}
	r := m.remote(to.id)
	if r == nil {
		return m, nil, to.name + " is not on the list any more, nothing was sent"
	}
	if why := r.unusable(); why != "" {
		return m, nil, why + ", nothing was sent"
	}
	switch other := m.findDraft(func(d *draft) bool { return d.machine == to.id && (d.state == sendRunning || d.state == sendUnsure) }); {
	case other == nil:
	case other.state == sendRunning:
		return m, nil, "still sending to " + r.hc.Name + ", nothing else is sent meanwhile"
	default:
		return m, nil, "the last text may have been sent: nothing is sent to " + r.hc.Name + " until it was read"
	}
	d := p.draft
	if d == nil {
		d = &draft{}
		m.drafts = append(slices.Clone(m.drafts), d)
	}
	p.draft = d
	*d = draft{machine: r.id, name: r.hc.Name, task: req.ID, req: req, before: holds(r.snap, req.ID)}
	d.popup = p
	m.popup = &p
	return m, sendCmd(d), ""
}

// sentThere takes what came of a send, and reads the machine.
func (m model) sentThere(msg sentMsg) (model, tea.Cmd) {
	d := msg.draft
	shown := m.popup != nil && m.popup.draft == d
	r := m.remote(d.machine)
	var remote *remoteError
	switch {
	case msg.err == nil:
		m.dropDraft(d)
		if shown {
			m.popup = nil
		}
		if r != nil && d.task != "" {
			r.sent = maps.Clone(r.sent)
			if r.sent == nil {
				r.sent = map[string]followUpSent{}
			}
			r.sent[d.task] = followUpSent{req: d.req, at: msg.at}
			m.rebuild()
		}
	case errors.As(msg.err, &remote) && remote.Kind == mayHaveRun:
		d.state, d.failedAt = sendUnsure, msg.at
		if !shown {
			m.actErr = d.name + ": may have been sent"
		}
	default:
		d.state, d.cause = sendNothing, causeThere(msg.err)
		if !shown {
			m.actErr = d.name + ": nothing was sent: " + d.cause
			if d.retry() { // there is no text to keep
				m.dropDraft(d)
			}
		}
	}
	if r == nil {
		return m, nil
	}
	return m.readNow(r)
}

// followUpSent is an answer or a retry that arrived on a machine whose read does not show it yet.
type followUpSent struct {
	req newRequest
	at  time.Time
}

// pending are the Requests of a machine's read with those sent since, so their cards show as answered.
func (r *remoteMachine) pending(requests []Request) []Request {
	out := slices.Clone(requests)
	for _, id := range slices.Sorted(maps.Keys(r.sent)) {
		if slices.ContainsFunc(r.snap.Tasks, func(t TaskInfo) bool { return t.Row.ID == id }) {
			req := r.sent[id].req
			follow := Request{ID: id, Body: req.Text}
			if req.Answer {
				follow.Answer = "yes"
			}
			out = append(out, follow)
		}
	}
	return out
}

// readSince takes a successful read of a machine that began at started: it shows what was sent before
// that, so it lifts the block and lists what is new there.
func (m *model) readSince(r *remoteMachine, started time.Time) {
	r.sent = maps.Clone(r.sent)
	maps.DeleteFunc(r.sent, func(_ string, s followUpSent) bool { return started.After(s.at) })
	cards := buildFleet([]BuildInput{m.input(r)}, m.cfg)
	for _, d := range m.drafts {
		if d.machine != r.id {
			continue
		}
		if d.state == sendUnsure && started.After(d.failedAt) {
			d.state, d.news = sendRead, d.newThere(r.snap)
		}
		// The task moved on: nobody gets back to this text.
		shown := m.popup != nil && m.popup.draft == d
		if d.state == sendRead && d.task != "" && !shown && !waitsFor(cards, d) {
			m.dropDraft(d)
		}
	}
}

// waitsFor reports whether the task of a draft still waits for that answer or retry.
func waitsFor(cols [5][]Card, d *draft) bool {
	pause := "question"
	if d.retry() {
		pause = "cantlaunch"
	}
	for _, col := range cols {
		for _, c := range col {
			if c.ID == d.task && c.Pause == pause && c.Answered == "" {
				return true
			}
		}
	}
	return false
}

// holds is what a machine's read shows that a send can lead to, in words, by what tells them apart. task
// is the one that was answered or retried, whose new state counts too.
func holds(s *snapshot, task string) map[string]string {
	out := map[string]string{}
	for _, r := range s.Requests {
		out["1 request "+r.Name] = "Request: " + firstWords(r.Body)
	}
	for _, r := range s.Failed {
		out["2 failed "+r.Name] = "failed Request: " + firstWords(r.Body)
	}
	for _, t := range s.Intakes {
		state := "running"
		if !t.Live {
			state = "ended"
		}
		out["3 intake "+t.ID+" "+state] = "intake " + t.ID + " (" + state + ")"
	}
	for _, t := range s.Tasks {
		out["4 task "+t.Row.ID] = "task " + t.Row.ID + ": " + t.Row.Title
		if t.Row.ID == task {
			out["5 state "+t.Row.Phase+" "+t.Row.Now] = "task " + task + " is now " + t.Row.Phase + " · " + t.Row.Now
		}
	}
	return out
}

// newThere lists what the machine holds now and did not when the draft was sent, and what it could not read.
func (d *draft) newThere(s *snapshot) []string {
	now := holds(s, d.task)
	var news []string
	for _, key := range slices.Sorted(maps.Keys(now)) {
		if _, had := d.before[key]; !had {
			news = append(news, now[key])
		}
	}
	return append(news, s.Errors...)
}

// --- the smaller actions ---

// actedMsg is the end of one of the smaller actions on a machine.
type actedMsg struct {
	machine, name string
	err           error
}

// actThere closes the popup and runs a smaller action of its card on the card's machine.
func (m model) actThere(do func(machine, operand string) error, operand string) (model, tea.Cmd) {
	r, why := m.reachable(m.popup.card)
	if r == nil {
		m.actErr = why
		return m, nil
	}
	m.popup = nil
	id, name := r.id, r.hc.Name
	return m, func() tea.Msg { return actedMsg{machine: id, name: name, err: do(name, operand)} }
}

func (m model) actedThere(msg actedMsg) (model, tea.Cmd) {
	var remote *remoteError
	var there *thereError
	switch {
	case msg.err == nil:
	case errors.As(msg.err, &remote) && remote.Kind == mayHaveRun:
		m.actErr = msg.name + ": may have been done, check the board: " + causeThere(msg.err)
	case errors.As(msg.err, &there):
		m.actErr = msg.name + ": " + causeThere(msg.err)
	default:
		m.actErr = msg.name + ": nothing was sent: " + causeThere(msg.err)
	}
	if r := m.remote(msg.machine); r != nil {
		return m.readNow(r)
	}
	return m, nil
}
