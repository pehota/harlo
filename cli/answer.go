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
}

const answerRows = 4 // rows of the answer field

func newAnswerForm(id string, question []string, maxW, maxH int) answerForm {
	inner := max(20, min(popupWidth, maxW-6))
	text := textarea.New()
	text.ShowLineNumbers = false
	text.Prompt = ""
	text.SetWidth(inner)
	text.SetHeight(answerRows)
	text.KeyMap.InsertNewline = key.NewBinding(key.WithKeys("ctrl+enter", "alt+enter"))
	text.Focus()
	return answerForm{id: id, question: question, text: text, width: inner, maxH: maxH}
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
	tail := []string{"", dimStyle.Render("Enter send · ctrl+enter new line · esc cancel")}
	field := strings.Split(a.text.View(), "\n")
	var wrapped []string
	for _, l := range a.question {
		wrapped = append(wrapped, wrapText(l, a.width)...)
	}
	room := max(1, a.maxH-borderRows-len(head)-len(field)-len(tail)-1)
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
