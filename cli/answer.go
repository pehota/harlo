package main

import (
	"strings"

	"charm.land/bubbles/v2/key"
	"charm.land/bubbles/v2/textarea"
	tea "charm.land/bubbletea/v2"
)

// answerForm is the popup of a task paused on an intake question: the question and a field for the
// answer. Submitting runs request.sh with --id and --answer.
type answerForm struct {
	id       string
	question []string
	text     textarea.Model
	width    int
	maxH     int

	machine, name string   // of another machine that holds the task, "" for this one
	err           string   // why it was not sent there
	status        []string // what came of sending it there
	held          bool     // closing keeps the text
}

// resize fits the form to a popup of at most maxW x maxH characters.
func (a *answerForm) resize(maxW, maxH int) {
	a.width, a.maxH = max(20, min(popupWidth, maxW-6)), maxH
	a.text.SetWidth(a.width)
	rows := answerRows
	if a.machine != "" { // on a small terminal what came of sending it needs room too
		rows = max(1, min(rows, maxH-borderRows-8))
	}
	a.text.SetHeight(rows)
}

const answerRows = 4 // rows of the answer field

func newAnswerForm(id string, question []string, maxW, maxH int) answerForm {
	text := textarea.New()
	text.ShowLineNumbers = false
	text.Prompt = ""
	text.KeyMap.InsertNewline = key.NewBinding(key.WithKeys("ctrl+enter", "alt+enter"))
	text.Focus()
	a := answerForm{id: id, question: question, text: text}
	a.resize(maxW, maxH)
	return a
}

// update handles one message and says whether the popup is done.
func (a answerForm) update(msg tea.Msg) (answerForm, tea.Cmd, newTaskResult) {
	if k, ok := msg.(tea.KeyPressMsg); ok {
		switch k.String() {
		case "esc":
			return a, nil, resultCancel
		case "enter":
			if strings.TrimSpace(a.text.Value()) == "" {
				return a, nil, resultNone
			}
			return a, nil, resultSubmit
		}
	}
	var cmd tea.Cmd
	a.text, cmd = a.text.Update(msg)
	return a, cmd, resultNone
}

// view draws the question (as many rows as fit, the last one cut with … when more follow) over the
// answer field and the key hints.
func (a answerForm) view() string {
	head := []string{"Intake question for " + a.id, ""}
	hint := "Enter send · ctrl+enter new line · esc cancel"
	if a.name != "" {
		head[0] += " · " + a.name
	}
	if a.held {
		hint = "esc close, the text is kept"
	}
	tail := []string{"", dimStyle.Render(hint)}
	field := strings.Split(a.text.View(), "\n")
	var wrapped []string
	for _, l := range a.question {
		wrapped = append(wrapped, wrapText(l, a.width)...)
	}
	room := a.maxH - borderRows - len(head) - len(field) - len(tail) - 1
	if a.machine != "" {
		status := statusRows(a.err, a.status, size{a.width, max(1, room-1)})
		tail, room = append(tail, status...), room-len(status)
	}
	room = max(1, room)
	if len(wrapped) > room {
		wrapped = append(wrapped[:room-1], cutEllipsis(wrapped[room-1]+" …", a.width))
	}
	rows := append(append(append(head, wrapped...), ""), field...)
	rows = append(rows, tail...)
	for i := range head {
		rows[i] = cutRunes(rows[i], a.width)
	}
	return popupBorder.Width(a.width + 4).Render(strings.Join(rows, "\n"))
}
