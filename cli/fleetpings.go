// The pings of every machine: one popup, one bell rule, and a seen count that lives on the machine of the
// ping (docs/delegation/machines.md §3, Pings).
package main

import (
	"slices"
	"strings"

	tea "charm.land/bubbletea/v2"
)

// machinePing is a ping and the machine it came from; machine and name are "" for this one.
type machinePing struct {
	machine, name string
	Ping
}

// line is how the popup reads it; a ping of another machine names it by the task's address.
func (p machinePing) line() string {
	if p.machine == "" {
		return pingLine(p.Ping)
	}
	return p.name + "/" + pingLine(p.Ping)
}

// unseenOf are the pings of a machine past the last one seen there.
func (r *remoteMachine) unseenOf() []Ping {
	if r.snap == nil || r.snap.Seen >= len(r.snap.Pings) {
		return nil
	}
	return r.snap.Pings[max(0, r.snap.Seen):]
}

// unseenAll are the unseen pings of every machine, newest first.
func (m model) unseenAll() []machinePing {
	var all []machinePing
	for _, p := range newestFirst(m.unseenPings()) {
		all = append(all, machinePing{Ping: p})
	}
	remote := false
	for _, r := range m.fleet {
		for _, p := range newestFirst(r.unseenOf()) {
			all, remote = append(all, machinePing{machine: r.id, name: r.hc.Name, Ping: p}), true
		}
	}
	if remote {
		slices.SortStableFunc(all, func(a, b machinePing) int { return strings.Compare(b.Time, a.Time) })
	}
	return all
}

// openPings opens the popup on unseen pings, unless a popup is open (typed text is never replaced); a
// later read tries again. Pings the popup was closed on do not open it again.
func (m *model) openPings() {
	if m.popup != nil && m.popup.kind == popupPings && len(m.unseenAll()) == 0 {
		m.popup = nil // they were marked seen on another board
	}
	if m.popup != nil {
		return
	}
	fresh := len(m.pings) > m.seen
	for _, r := range m.fleet {
		fresh = fresh || len(r.unseenOf()) > 0 && len(r.snap.Pings) > r.dismissed
	}
	if fresh {
		m.popup = &popup{kind: popupPings}
	}
}

// ringFor rings the bell for new pings of a machine, by the rule of this one.
func (m model) ringFor(r *remoteMachine) tea.Cmd {
	if r.snap == nil {
		return nil
	}
	total := len(r.snap.Pings)
	if total < r.rung || total < r.dismissed { // the inbox was truncated: start counting again
		r.rung, r.dismissed = 0, 0
	}
	if !shouldRing(total, r.snap.Seen, r.rung) {
		return nil
	}
	r.rung = total
	return tea.Raw("\a")
}

// closePings marks every ping shown as seen, on the machine that holds it.
func (m model) closePings() (model, tea.Cmd) {
	m.popup = nil
	if len(m.pings) > m.seen {
		m = m.markSeen()
	}
	var cmds []tea.Cmd
	for _, r := range m.fleet {
		if len(r.unseenOf()) > 0 {
			r.dismissed = len(r.snap.Pings)
			cmds = append(cmds, markRemoteCmd(r.hc, r.dismissed))
		}
	}
	return m, tea.Batch(cmds...)
}

// pingsKey handles a key in the pings popup: j/k choose, Enter jumps to the task of the ping, esc or q
// close. Closing marks every ping seen.
func (m model) pingsKey(k string) (tea.Model, tea.Cmd) {
	list := m.unseenAll()
	p := *m.popup
	switch k {
	case "j", "down":
		p.sel = min(max(0, len(list)-1), p.sel+1)
		m.popup = &p
	case "k", "up":
		p.sel = max(0, p.sel-1)
		m.popup = &p
	case "esc", "q":
		return m.closePings()
	case "enter":
		m, mark := m.closePings()
		if len(list) == 0 {
			return m, mark
		}
		chosen := list[min(p.sel, len(list)-1)]
		next, jump := m.jumpTo(chosen.machine, chosen.ID)
		return next, tea.Batch(mark, jump)
	}
	return m, nil
}

// jumpTo selects the card of a task and opens it: attach when its lead is live, else its Summary. A
// machine that the filter hides brings back all.
func (m model) jumpTo(machine, id string) (tea.Model, tea.Cmd) {
	if !m.shows(machine) {
		m.filter = ""
		m.rebuild()
	}
	if !m.follow(address(machine, id)) {
		m.actErr = "no card for " + id + " on the board"
		return m, nil
	}
	m.syncScroll()
	c, _ := m.selected()
	if c.Machine != "" {
		attach := c.Kind == cardTask && c.LeadLive
		if m.opens(c, attach) == opensNothing {
			_, m.actErr = m.reachable(c) // the user chose a ping: say why nothing opens
		}
		return m.openRemote(c, attach)
	}
	if c.Kind == cardTask && c.LeadLive {
		return m, leadCmd(m.cfg, c)
	}
	return m, summaryCmd(m.cfg, c, "")
}
