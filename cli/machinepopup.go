// The popups of the other machines: `m` chooses whose cards show, and `u` and `a` ask which machine when
// several lines offer them (docs/delegation/machines.md §3).
package main

import (
	"fmt"
	"slices"
	"strings"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

// filters are the rows of the machine popup: all, this machine, then the list.
func (m model) filters() []string {
	out := []string{"", thisMachine}
	for _, r := range m.fleet {
		out = append(out, r.id)
	}
	return out
}

// taskCounts are the task cards of these machines' inputs, and those of them that wait for the user.
func (m model) taskCounts(inputs ...BuildInput) (tasks, need int) {
	for col, cards := range buildFleet(inputs, m.cfg) {
		for _, c := range cards {
			if c.Kind != cardTask {
				continue
			}
			tasks++
			if Column(col) == ColNeeds {
				need++
			}
		}
	}
	return tasks, need
}

func countsText(tasks, need int) string {
	noun, verb := "tasks", "need"
	if tasks == 1 {
		noun = "task"
	}
	if need == 1 {
		verb = "needs"
	}
	return fmt.Sprintf("%d %s · %d %s you", tasks, noun, need, verb)
}

// machineRows are the rows of the machine popup: name, and counts or the state of one without cards.
func (m model) machineRows(sel int) (rows []string, names []machineLine) {
	local := m.local
	local.Now = m.now
	all := []BuildInput{local}
	type row struct {
		sign, name, colour, text string
	}
	list := []row{{name: "all"}, {name: m.host, text: countsText(m.taskCounts(local))}}
	for _, r := range m.fleet {
		x := row{sign: connSigns[r.conn], name: r.hc.Name, colour: connColours[r.conn]}
		line, attention := r.line()
		if !r.known {
			x.colour = ""
		}
		switch {
		case r.snap != nil:
			all = append(all, m.input(r))
			x.text = countsText(m.taskCounts(m.input(r)))
		case attention:
			x.text = line.state
		default:
			x.text = "loading"
		}
		list = append(list, x)
	}
	list[0].text = countsText(m.taskCounts(all...))
	width := 0
	for _, x := range list {
		width = max(width, runeLen(x.name))
	}
	for i, x := range list {
		mark := "  "
		if x.sign != "" {
			mark = x.sign
		}
		if i == sel {
			mark = "▸ " + x.sign
		}
		rows = append(rows, mark+padRunes(x.name, width)+"   "+x.text)
		names = append(names, machineLine{name: x.name, colour: x.colour})
	}
	return rows, names
}

// machinesView draws the machine popup, the names coloured by their state.
func (m model) machinesView(p *popup) string {
	rows, names := m.machineRows(p.sel)
	lines, scroll := m.listBox(rows, p.sel, boxSpec{Left: "Machines", Footer: "j/k choose · Enter show · esc close", Width: m.width})
	for i, n := range names {
		if at := i - scroll + 1; n.colour != "" && at >= 1 && at < len(lines)-3 { // 3 rows end the box
			lines[at] = strings.Replace(lines[at], n.name, lipgloss.NewStyle().Foreground(lipgloss.Color(n.colour)).Render(n.name), 1)
		}
	}
	return strings.Join(lines, "\n")
}

// listBox is a box of rows to choose from, scrolled so that the chosen one shows.
func (m model) listBox(rows []string, sel int, spec boxSpec) ([]string, int) {
	_, h := m.popupMax()
	box := newBox(rows, spec)
	return box.fit(max(0, sel-box.visibleBody(h)+1), h)
}

// targets are the machines whose line offers the key; ok is false when there is none.
func (m model) targets(key string) (ids []string, ok bool) {
	for _, l := range m.machineLines() {
		if l.key == key {
			ids = append(ids, l.machine)
		}
	}
	return ids, len(ids) > 0
}

// onLineKey handles u and a: at once on the only line that offers it, else after a choice.
func (m model) onLineKey(key string) (tea.Model, tea.Cmd) {
	ids, ok := m.targets(key)
	switch {
	case !ok:
		m.actErr = "no machine needs " + key
		return m, nil
	case len(ids) == 1:
		return m, m.runOwn(key, ids[0])
	}
	m.popup = &popup{kind: popupPick, key: key, ids: ids}
	return m, nil
}

var pickTitles = map[string]string{"u": "Update which machine?", "a": "Log in to which machine?"}

func (m model) pickView(p *popup) string {
	var rows []string
	for i, id := range p.ids {
		mark := "  "
		if i == p.sel {
			mark = "▸ "
		}
		if r := m.remote(id); r != nil {
			rows = append(rows, mark+r.hc.Name)
		}
	}
	lines, _ := m.listBox(rows, p.sel, boxSpec{Left: pickTitles[p.key], Footer: "j/k choose · Enter run · esc close", Width: m.width})
	return strings.Join(lines, "\n")
}

// listKey handles a key of the machine popup and of the machine choice.
func (m model) listKey(k string) (tea.Model, tea.Cmd) {
	p := *m.popup
	rows := m.filters()
	if p.kind == popupPick {
		rows = p.ids
	}
	switch k {
	case "j", "down":
		p.sel = min(len(rows)-1, p.sel+1)
		m.popup = &p
	case "k", "up":
		p.sel = max(0, p.sel-1)
		m.popup = &p
	case "esc", "q":
		m.popup = nil
	case "enter":
		m.popup = nil
		chosen := rows[min(p.sel, len(rows)-1)]
		if p.kind == popupPick {
			return m, m.runOwn(p.key, chosen)
		}
		m.filter = chosen
		m.rebuild()
	}
	return m, nil
}

// openMachines opens the machine popup on the chosen filter.
func (m model) openMachines() model {
	m.popup = &popup{kind: popupMachines, sel: max(0, slices.Index(m.filters(), m.filter))}
	return m
}

// filterLine is the line at the top of the board while one machine is chosen, "" while all are.
func (m model) filterLine() string {
	name := m.host
	switch {
	case m.filter == "":
		return ""
	case m.filter != thisMachine:
		if r := m.remote(m.filter); r != nil {
			name = r.hc.Name
		}
	}
	return "Showing " + name + " · m to change"
}
