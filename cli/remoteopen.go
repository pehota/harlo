// A card of another machine opened: its chat, its Summary and texts from `harlo show` and the read, and
// the keys that do not work there yet (docs/delegation/machines.md §3, §8).
package main

import (
	"slices"
	"strings"

	tea "charm.land/bubbletea/v2"
)

// remoteShowMsg is `harlo show` of a task, or of a failed intake, on another machine. intent is that of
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
		out, err := askThere(m, "show", id)
		if err == nil {
			msg.report, err = decodeShow(out)
		}
		msg.err = err
		return msg
	}
}

// notYet refuses a key that does not work on another machine yet.
func (m model) notYet(key string, c Card) model {
	name := c.Machine
	if r := m.remote(c.Machine); r != nil {
		name = r.hc.Name
	}
	m.actErr = key + " does not work on another machine yet (" + name + ")"
	return m
}

// reachable is the machine of a card when something can be done there, else the message that says why not.
func (m model) reachable(c Card) (*remoteMachine, string) {
	r := m.remote(c.Machine)
	switch {
	case r == nil || !r.known:
		return nil, "the machine of " + c.ID + " is not known any more"
	case r.conn == connReconnecting:
		return nil, r.hc.Name + " is reconnecting"
	case r.conn == connOffline:
		return nil, r.hc.Name + " is not reachable"
	case r.failure != "":
		return nil, r.hc.Name + ": harlo ls fails there"
	}
	return r, ""
}

// chatThere attaches to the lead of a task on another machine.
func (m model) chatThere(r *remoteMachine, id string) tea.Cmd {
	c := &chat{cfg: m.cfg, machine: r.hc.Name, id: id, console: console{TTY: true}}
	return tea.Exec(c, func(err error) tea.Msg { return chatDoneMsg{machine: r.id, err: err} })
}

type chatDoneMsg struct {
	machine string
	err     error
}

// openRemote acts on a card of another machine, as openSelected does on one of this machine.
func (m model) openRemote(c Card, attach bool) (tea.Model, tea.Cmd) {
	switch c.Kind {
	case cardRequest, cardFailedRequest:
		title, refused := " · request · ", []string{"x"}
		if c.Kind == cardFailedRequest {
			title, refused = " · dispatch failed · ", []string{"r", "x"}
		}
		m.popup = &popup{kind: popupText, card: c, title: c.Request.Name + title + c.View.Machine, text: c.Request.Content, refused: refused}
		return m, nil
	case cardIntake:
		if c.Intake.Live {
			return m, nil // running: nothing to read yet
		}
	}
	r, why := m.reachable(c)
	if r == nil {
		m.actErr = why
		return m, nil
	}
	switch {
	case c.Kind == cardIntake:
		return m, showThereCmd(r.hc, c, "intake")
	case attach && c.Answered != "":
		return m, showThereCmd(r.hc, c, "answered")
	case attach && c.Pause != "":
		return m, showThereCmd(r.hc, c, c.Pause)
	case attach && c.LeadLive:
		m.popup = nil
		return m, m.chatThere(r, c.ID)
	}
	return m, showThereCmd(r.hc, c, "")
}

// openShown opens the popup what `harlo show` sent was read for.
func (m model) openShown(msg remoteShowMsg) model {
	c := msg.card
	in := msg.report.SummaryInput
	if msg.err != nil {
		m.actErr = c.View.Machine + ": " + causeThere(msg.err)
		return m
	}
	in.Card = c
	in.Next = fixThere(in.Next, c.View.Machine)
	switch msg.intent {
	case "intake":
		text := withoutHiddenNames(msg.report.Intake)
		if text == "" {
			text = "(no output)"
		}
		m.popup = &popup{kind: popupText, card: c, title: "intake-" + c.Intake.ID + " · output · " + c.View.Machine, text: text, refused: []string{"x"}}
	case "question":
		body, _ := sectionByPrefix(splitSections(in.TaskMD), "Open questions")
		question := strings.Join(contentLines(body, false), "\n")
		if question == "" {
			question = "(no question found in task.md)"
		}
		m.popup = &popup{kind: popupText, card: c, title: c.ID + " · intake question · " + c.View.Machine,
			text: question + "\n\nAnswering does not work on another machine yet."}
	case "cantlaunch":
		reason := strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(c.Task.Row.Now, cantLaunch), ":"))
		m.popup = &popup{kind: popupText, card: c, title: c.ID + " · can't launch · " + c.View.Machine,
			text:    "Can't launch: " + reason + "\n\nFix: " + in.Next + "\n\nRetrying does not work on another machine yet.",
			refused: []string{"r"}}
	default:
		m = m.openFromSummary(summaryMsg{input: in, intent: msg.intent})
		p := *m.popup
		p.card, p.taskMD = c, in.TaskMD
		m.popup = &p
	}
	return m
}

// remoteKey handles the keys of a popup over a card of another machine that differ from this one's. done is
// false for a key that works as on this machine.
func (m model) remoteKey(k string) (tea.Model, tea.Cmd, bool) {
	p := m.popup
	if slices.Contains(p.refused, k) {
		return m.notYet(k, p.card), nil, true
	}
	if p.kind != popupSummary {
		return m, nil, false
	}
	switch k {
	case "L", "P", "M":
		return m.notYet(k, p.card), nil, true
	case "o":
		m.popup = &popup{kind: popupText, card: p.card, title: p.card.ID + " · task.md · " + p.card.View.Machine, text: p.taskMD, from: p}
		return m, nil, true
	case "enter":
		if !p.card.LeadLive {
			return m, nil, true
		}
		r, why := m.reachable(p.card)
		if r == nil {
			m.actErr = why
			return m, nil, true
		}
		m.popup = nil
		return m, m.chatThere(r, p.card.ID), true
	}
	return m, nil, false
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
