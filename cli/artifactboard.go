// The board's view of a task's artifacts: `a` in a Summary lists them and Enter opens one, for a card of
// this machine and of another (docs/delegation/board.md).
package main

import (
	"errors"

	tea "charm.land/bubbletea/v2"
)

// artifactsMsg is the list of a task, path "", or one of its artifacts.
type artifactsMsg struct {
	card   Card
	path   string
	asked  int
	report artifactsReport
	err    error
}

// askArtifacts loads for the open popup, away from the screen: git and another machine are slow.
func (m model) askArtifacts(c Card, path string) (tea.Model, tea.Cmd) {
	cfg := m.cfg
	read := func() (artifactsReport, error) { return readArtifacts(cfg, c.ID, path) }
	if c.Machine != "" {
		r, why := m.reachable(c)
		if r == nil {
			m.actErr = why
			return m, nil
		}
		hc := r.hc
		read = func() (artifactsReport, error) {
			out, err := askThere(hc, artifactArgs(c.ID, path)...)
			if err != nil {
				return artifactsReport{}, err
			}
			return decodeArtifacts(out)
		}
	}
	m.asks++
	p := *m.popup
	p.asked = m.asks
	m.popup = &p
	asked := m.asks
	return m, func() tea.Msg {
		report, err := read()
		return artifactsMsg{card: c, path: path, asked: asked, report: report, err: err}
	}
}

// openArtifacts shows what was loaded, over the popup it was asked from: an answer that comes after the
// user went elsewhere is dropped.
func (m model) openArtifacts(msg artifactsMsg) model {
	from := m.popup
	if from == nil || from.asked != msg.asked {
		return m
	}
	c := msg.card
	next := &popup{kind: popupText, card: c, title: c.ID + " · " + safeName(msg.path), from: from}
	switch {
	case msg.err != nil:
		var refused *thereError
		why := msg.err.Error()
		if c.Machine != "" {
			why = causeThere(msg.err)
		}
		// Why one artifact cannot be read is shown in its place; a machine that gave no answer is not that.
		if msg.path == "" || c.Machine != "" && !errors.As(msg.err, &refused) {
			if c.Machine != "" {
				why = c.View.Machine + ": " + why
			}
			m.actErr = why
			return m
		}
		next.text = safeText(why)
	case msg.path == "":
		next.kind, next.title, next.artifacts = popupArtifacts, c.ID+" · artifacts", msg.report.Artifacts
	case msg.report.Kind == "text":
		next.text = safeText(msg.report.Text)
		if next.text == "" {
			next.text = "(empty)"
		}
	default:
		next.text = msg.report.unprintable()
	}
	if c.Machine != "" {
		next.title += " · " + c.View.Machine
	}
	m.popup = next
	return m
}

func (m model) artifactsKey(k string) (tea.Model, tea.Cmd) {
	p := *m.popup
	switch k {
	case "esc":
		return m.closePopup(true), nil
	case "q":
		return m.closePopup(false), nil
	case "j", "down":
		p.sel = max(0, min(len(p.artifacts)-1, p.sel+1))
	case "k", "up":
		p.sel = max(0, p.sel-1)
	case "enter":
		if p.sel < len(p.artifacts) {
			return m.askArtifacts(p.card, p.artifacts[p.sel].Path)
		}
		return m, nil
	default:
		return m, nil
	}
	m.popup = &p
	return m, nil
}

func artifactsBox(p *popup, width int) box {
	var body []string
	for i, line := range artifactLines(p.artifacts) {
		mark := "  "
		if i == p.sel {
			mark = "▶ "
		}
		body = append(body, mark+line)
	}
	if len(body) == 0 {
		body = []string{noResults}
	}
	return newBox(body, boxSpec{Left: p.title, Footer: "j/k choose · Enter open · esc back · q close", Width: width})
}
