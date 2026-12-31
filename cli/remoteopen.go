// A card of another machine opened: its chat, its Summary and texts from `harlo task show` and the read, and
// the keys of its popups, which act on that machine (docs/delegation/machines.md §3).
package main

import (
	"errors"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
)

// remoteShowMsg is `harlo task show` of a task, or of a failed intake, on another machine. intent is that of
// summaryMsg, and "intake" for the output of an intake.
type remoteShowMsg struct {
	card   Card
	intent string
	report showReport
	err    error
}

func showThereCmd(m hcMachine, c Card, intent string) tea.Cmd {
	return func() tea.Msg {
		msg := remoteShowMsg{card: c, intent: intent}
		id := c.ID
		if c.Kind == cardIntake {
			id = c.Intake.ID
		}
		out, err := askThere(m, "task", "show", id)
		if err == nil {
			msg.report, err = decodeShow(out)
		}
		msg.err = err
		return msg
	}
}

// reachable is the machine of a card when something can be done there, else the message that says why not.
func (m model) reachable(c Card) (*remoteMachine, string) {
	r := m.remote(c.Machine)
	if r == nil || !r.known {
		return nil, "the machine of " + c.ID + " is not known any more"
	}
	if why := r.unusable(); why != "" {
		return nil, why
	}
	return r, ""
}

// unusable is why nothing can be done on a machine now, "" when something can.
func (r *remoteMachine) unusable() string {
	switch {
	case !r.known:
		return r.hc.Name + " is not known any more"
	case r.conn == connReconnecting:
		return r.hc.Name + " is reconnecting"
	case r.conn == connOffline:
		return r.hc.Name + " is not reachable"
	case r.failure != "":
		return r.hc.Name + ": harlo task ls fails there"
	case r.other:
		return r.hc.Name + ": incompatible harlo"
	case r.snap == nil:
		return r.hc.Name + " was not read yet"
	}
	return ""
}

// chatPatience is how long the board stays away after a chat for the clean-up there; a var so tests can
// shorten it.
var chatPatience = 3 * time.Second

// endingPause is the wait before the removal of a still ending program is tried again; a var so tests can shorten it.
var endingPause = 200 * time.Millisecond

// chatThere attaches to the lead of a task on another machine.
func (m model) chatThere(r *remoteMachine, id string) tea.Cmd {
	c := m.boardChat(r, id)
	return tea.Exec(c, func(err error) tea.Msg { return c.done(r.id, err) })
}

func (m model) boardChat(r *remoteMachine, id string) *chat {
	return &chat{cfg: m.cfg, machine: r.hc.Name, id: id, console: console{TTY: true}, patience: chatPatience}
}

func (c *chat) done(machine string, err error) chatDoneMsg {
	return chatDoneMsg{machine: machine, err: err, late: c.late}
}

// chatDoneMsg is the user back from a chat, or what came of its clean-up later.
type chatDoneMsg struct {
	machine string
	err     error
	late    <-chan error // the clean-up still runs
}

func lateChatCmd(machine string, late <-chan error) tea.Cmd {
	if late == nil {
		return nil
	}
	return func() tea.Msg { return chatDoneMsg{machine: machine, err: <-late} }
}

// chatDone shows why a chat failed, keeps a terminal that is left there to be removed, and reads the machine.
func (m model) chatDone(msg chatDoneMsg) (model, tea.Cmd) {
	if msg.err != nil {
		m.actErr = msg.err.Error()
	}
	late := lateChatCmd(msg.machine, msg.late)
	r := m.remote(msg.machine)
	if r == nil {
		return m, late
	}
	var left *leftOpenError
	if errors.As(msg.err, &left) {
		r.leftOpen = append(r.leftOpen, left.Name)
	}
	m, read := m.readNow(r)
	return m, tea.Batch(read, late)
}

// openRemote acts on a card of another machine, as openSelected does on one of this machine.
func (m model) openRemote(c Card, attach bool) (tea.Model, tea.Cmd) {
	o := m.opens(c, attach)
	switch o {
	case opensNothing:
		return m, nil
	case opensRequest:
		m.popup = &popup{kind: popupText, card: c, title: c.Request.Name + " · request · " + c.View.Machine, text: c.Request.Content, request: c.Request.Name}
		return m, nil
	case opensFailedRequest:
		m.popup = &popup{kind: popupText, card: c, title: c.Request.Name + " · dispatch failed · " + c.View.Machine, text: c.Request.Content, failed: c.Request.Name}
		return m, nil
	case opensKeptAnswer:
		return m.restore(m.followUp(c, false)), nil
	}
	r := m.remote(c.Machine) // the rest opens on a usable machine only
	switch o {
	case opensIntakeOutput:
		return m, showThereCmd(r.hc, c, "intake")
	case opensAnswered:
		return m, showThereCmd(r.hc, c, "answered")
	case opensQuestion, opensCantLaunch:
		return m, showThereCmd(r.hc, c, c.Pause)
	case opensChat:
		m.popup = nil
		return m, m.chatThere(r, c.ID)
	}
	return m, showThereCmd(r.hc, c, "")
}

// openShown opens the popup what `harlo task show` sent was read for.
func (m model) openShown(msg remoteShowMsg) model {
	c := msg.card
	in := msg.report.SummaryInput
	if msg.err != nil {
		m.actErr = c.View.Machine + ": " + causeThere(msg.err)
		return m
	}
	in.Card = c
	in.Next = fixThere(in.Next, c.ID, c.View.Machine)
	switch msg.intent {
	case "intake":
		text := withoutHiddenNames(msg.report.Intake)
		if text == "" {
			text = "(no output)"
		}
		m.popup = &popup{kind: popupText, card: c, title: "intake-" + c.Intake.ID + " · output · " + c.View.Machine, text: text, intake: c.Intake.ID}
	case "question":
		if d := m.followUp(c, false); d != nil {
			return m.restore(d)
		}
		body, _ := sectionByPrefix(splitSections(in.TaskMD), "Open questions")
		question := contentLines(body, false)
		if len(question) == 0 {
			question = []string{"(no question found in task.md)"}
		}
		w, h := m.popupMax()
		form := newAnswerForm(c.ID, question, w, h)
		form.machine, form.name = c.Machine, c.View.Machine
		form.resize(w, h)
		m.popup = &popup{kind: popupAnswer, answer: form}
	case "cantlaunch":
		reason := strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(c.Task.Row.Now, cantLaunch), ":"))
		m.popup = &popup{kind: popupText, card: c, title: c.ID + " · can't launch · " + c.View.Machine,
			text:  "Can't launch: " + reason + "\n\nFix: " + in.Next + "\n\nThen press r to retry the task.",
			retry: c.ID, draft: m.followUp(c, true)}
	default:
		m = m.openFromSummary(summaryMsg{input: in, intent: msg.intent})
		p := *m.popup
		p.card, p.taskMD = c, in.TaskMD
		m.popup = &p
	}
	return m
}

// remoteKey handles a key of a text popup over a card of another machine, beyond closing and scrolling:
// each acts on that machine.
func (m model) remoteKey(k string) (tea.Model, tea.Cmd) {
	p := m.popup
	if p.kind == popupText {
		switch {
		case p.request != "" && k == "x":
			return m.actThere(removeRequestThere, p.card.Request.Name)
		case p.failed != "" && k == "x":
			return m.actThere(removeFailedThere, p.card.Request.Name)
		case p.failed != "" && k == "r":
			return m.actThere(requeueRequestThere, p.card.Request.Name)
		case p.intake != "" && k == "x":
			return m.actThere(removeIntakeThere, p.card.Intake.ID)
		case p.retry != "" && k == "r":
			next, cmd, refused := m.sendRemote(formMachine{id: p.card.Machine, name: p.card.View.Machine}, newRequest{ID: p.retry, Text: "-"})
			if refused != "" {
				next.actErr = refused
			}
			return next, cmd
		}
	}
	return m, nil
}

// withoutHiddenNames leaves out the lines of a program's output that name what harlo hides.
func withoutHiddenNames(text string) string {
	var kept strings.Builder
	left := false
	for line := range strings.Lines(text) {
		if namesHc.MatchString(line) {
			left = true
			continue
		}
		kept.WriteString(line)
	}
	if left {
		kept.WriteString("(some lines are left out)\n")
	}
	return kept.String()
}
