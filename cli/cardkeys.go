// What the keys do on the selected card, and the footer line that says so: each key and its hint ask the
// same rule (docs/delegation/board.md).
package main

import (
	"fmt"
	"slices"
	"strings"
)

// usable: something can be done on the machine that holds the card.
func (m model) usable(c Card) bool {
	if c.Machine == "" {
		return true
	}
	r, _ := m.reachable(c)
	return r != nil
}

// fits reports whether the key of rule (canLand, canOpenPR, canMerge, canDrop) does something on the card.
func (m model) fits(c Card, rule func(Card) bool) bool { return rule(c) && m.usable(c) }

// canChat: the chat of the card's lead can be opened.
func (m model) canChat(c Card) bool { return c.LeadLive && m.usable(c) }

// opening is what Enter or i opens on a card.
type opening int

const (
	opensNothing opening = iota
	opensDate            // open or fold the date of a Done header
	opensRequest
	opensFailedRequest
	opensIntakeOutput
	opensKeptAnswer // the answer form as it was closed, not sent yet
	opensAnswered   // the follow-up that was sent
	opensQuestion
	opensCantLaunch
	opensChat
	opensSummary
)

// opens says what Enter (attach) or i opens on the card.
func (m model) opens(c Card, attach bool) opening {
	switch {
	case c.Kind == cardDateHeader:
		if attach {
			return opensDate
		}
		return opensNothing
	case c.Kind == cardIntake && c.Intake.Live:
		return opensNothing // running: nothing to read yet
	// A kept answer and the text of a Request need no read of the machine.
	case c.Machine != "" && attach && c.Answered == "" && c.Pause == "question" && m.followUp(c, false) != nil:
		return opensKeptAnswer
	case c.Kind == cardRequest:
		return opensRequest
	case c.Kind == cardFailedRequest:
		return opensFailedRequest
	case !m.usable(c):
		return opensNothing
	case c.Kind == cardIntake:
		return opensIntakeOutput
	case attach && c.Answered != "":
		return opensAnswered
	case attach && c.Pause == "question":
		return opensQuestion
	case attach && c.Pause == "cantlaunch":
		return opensCantLaunch
	case attach && m.canChat(c):
		return opensChat
	}
	return opensSummary
}

// blocker is the address b goes to from the card, and whether that card is on the board, also on a
// folded Done date.
func (m model) blocker(c Card) (string, bool) {
	if c.Kind != cardTask {
		return "", false
	}
	id := c.Task.BlockedBy
	if preds := unfinishedPreds(c.Task.After, m.cardTasks(c.Machine)); c.Task.Row.Phase == "queued" && len(preds) > 0 {
		id = preds[0]
	}
	if id == "" {
		return "", false
	}
	to := address(c.Machine, id)
	there := func(other Card) bool { return other.address() == to }
	return to, slices.ContainsFunc(m.done, there) ||
		slices.ContainsFunc(m.cols[:], func(cards []Card) bool { return slices.ContainsFunc(cards, there) })
}

// deliveryHints name those of L, M and P that fit the card.
func (m model) deliveryHints(c Card) []string {
	var out []string
	if m.fits(c, canLand) {
		out = append(out, "L land")
	}
	if m.fits(c, canMerge) {
		out = append(out, "M merge")
	}
	if m.fits(c, canOpenPR) {
		if t := c.Task; resumesPR(t.Row.Phase, t.Row.Now, t.PR != "") {
			out = append(out, "P resume the PR")
		} else {
			out = append(out, "P open PR")
		}
	}
	return out
}

// enterWords is what the footer says Enter opens.
func enterWords(o opening, c Card) string {
	switch o {
	case opensDate:
		if c.View.Open {
			return "fold this date"
		}
		return "open this date"
	case opensRequest:
		return "open the request"
	case opensFailedRequest, opensIntakeOutput:
		return "see why it failed"
	case opensKeptAnswer, opensQuestion:
		return "answer"
	case opensAnswered:
		return "see the " + c.Answered + " sent"
	case opensCantLaunch:
		return "why it can't launch"
	case opensChat:
		return "open chat"
	}
	return "summary"
}

// cardActions are the hints of the keys that do something on the card, as the footer lists them.
func (m model) cardActions(c Card) []string {
	var out []string
	enter := m.opens(c, true)
	if enter != opensNothing {
		out = append(out, "Enter "+enterWords(enter, c))
	}
	if i := m.opens(c, false); i != opensNothing && i != enter {
		out = append(out, "i summary")
	}
	out = append(out, m.deliveryHints(c)...)
	if _, ok := m.blocker(c); ok {
		out = append(out, "b go to blocker")
	}
	if m.fits(c, canDrop) {
		out = append(out, "D drop")
	}
	return out
}

// stateWords is the state of a card as the footer says it: that of its row 1, without the keys the
// arrow there points to.
func stateWords(c Card) string {
	row := c.Task.Row
	switch {
	case c.Kind == cardIntake && c.Intake.Live:
		return "running"
	case canLand(c) && row.Phase == "done":
		return "ready to land"
	case canMerge(c) && row.Now == prMergeable:
		return "no approval yet, ready to merge"
	case canMerge(c):
		return "ready to merge"
	}
	text := c.View.State.Text
	for _, kept := range []string{"queued", "PR"} {
		if what, ok := strings.CutPrefix(text, kept+" → "); ok {
			return kept + ": " + what
		}
	}
	words, _, _ := strings.Cut(text, " → ")
	return words
}

// footerPart is a piece of the footer line, in the terminal's normal colour or dim.
type footerPart struct {
	text   string
	normal bool
}

// footerLine joins the parts and cuts the end at width runes.
func footerLine(width int, parts ...footerPart) string {
	var line strings.Builder
	for _, p := range parts {
		text := cutRunes(p.text, width)
		width -= runeLen(text)
		switch {
		case text == "":
		case p.normal:
			line.WriteString(text)
		default:
			line.WriteString(dimStyle.Render(text))
		}
	}
	return line.String()
}

// hintFooter is the footer when nothing took it over: the selected card and what its keys do, else the
// general keys.
func (m model) hintFooter() string {
	pings := ""
	switch unseen := len(m.unseenAll()); {
	case unseen == 1:
		pings = "1 unseen ping"
	case unseen > 1:
		pings = fmt.Sprintf("%d unseen pings", unseen)
	}
	c, ok := m.selected()
	if !ok {
		return m.generalFooter(pings)
	}
	return m.cardFooter(c, pings)
}

// generalFooter is the footer of an empty column.
func (m model) generalFooter(pings string) string {
	keys := "h/l column · j/k card · n new task"
	if len(m.fleet) > 0 {
		keys += " · m machines"
	}
	parts := []footerPart{{text: keys + " · q quit"}}
	if pings != "" {
		parts = append(parts, footerPart{text: " · "}, footerPart{text: pings, normal: true})
	}
	if !m.updated.IsZero() {
		parts = append(parts, footerPart{text: " · updated " + m.updated.Format("15:04:05")})
	}
	return footerLine(m.width, parts...)
}

// cardFooter is `<id> · <state> · <actions> │ <pings> · n new task · q quit`. On a narrow terminal the
// general keys go first, then the end of the id and state.
func (m model) cardFooter(c Card, pings string) string {
	head := c.View.Header
	if c.Kind != cardDateHeader {
		head = m.label(c.address()) + " · " + stateWords(c)
	}
	actions := strings.Join(m.cardActions(c), " · ")
	tail := func(general string) []footerPart {
		if pings == "" && general == "" {
			return nil
		}
		parts := []footerPart{{text: " │ "}, {text: pings, normal: true}}
		if pings != "" && general != "" {
			general = " · " + general
		}
		return append(parts, footerPart{text: general})
	}
	line := func(head string, end []footerPart) []footerPart {
		sep := " · "
		if head == "" || actions == "" {
			sep = ""
		}
		return append([]footerPart{{text: head + sep}, {text: actions, normal: true}}, end...)
	}
	width := func(parts []footerPart) (n int) {
		for _, p := range parts {
			n += runeLen(p.text)
		}
		return n
	}
	parts := line(head, tail("n new task · q quit"))
	if width(parts) > m.width {
		end := tail("")
		if room := m.width - width(line(head, end)) + runeLen(head); room < 1 {
			head = ""
		} else {
			head = cutEllipsis(head, room)
		}
		parts = line(head, end)
	}
	return footerLine(m.width, parts...)
}
