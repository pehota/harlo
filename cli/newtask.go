package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"charm.land/bubbles/v2/key"
	"charm.land/bubbles/v2/textarea"
	"charm.land/bubbles/v2/textinput"
	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
)

type newTaskStage int

const (
	stageType newTaskStage = iota
	stageCwd
	stageText
)

type newTaskResult int

const (
	resultNone newTaskResult = iota
	resultCancel
	resultSubmit
)

// newTask is the popup of `n`: pick research or build, pick a cwd (required for build), type the task.
type newTask struct {
	stage newTaskStage
	typ   string // research or build
	repos []string
	pick  int // index in repos; len(repos) is the typed-path row
	path  textinput.Model
	text  textarea.Model
	cwd   string
	err   string
	width int // inner width of the popup
	maxH  int // most rows the popup may take
}

const popupWidth = 64

// newNewTask builds the form for a popup of at most maxW x maxH characters.
func newNewTask(repos []string, maxW, maxH int) newTask {
	inner := max(20, min(popupWidth, maxW-6))
	path := textinput.New()
	path.Placeholder = "type a path"
	path.SetWidth(inner - 4)
	text := textarea.New()
	text.ShowLineNumbers = false
	text.Prompt = ""
	text.SetWidth(inner)
	text.SetHeight(max(1, min(6, maxH-borderRows-5)))
	text.KeyMap.InsertNewline = key.NewBinding(key.WithKeys("ctrl+enter", "alt+enter"))
	n := newTask{repos: repos, path: path, text: text, width: inner, maxH: maxH, typ: "research"}
	if len(repos) == 0 {
		n.pick = 0
	}
	return n
}

func (n newTask) onTypedRow() bool { return n.pick >= len(n.repos) }

// expandPath turns ~ into the home directory and checks the path is a directory.
func expandPath(p string) (string, error) {
	p = strings.TrimSpace(p)
	if p == "" {
		return "", fmt.Errorf("no path")
	}
	if home, err := os.UserHomeDir(); err == nil {
		if p == "~" {
			p = home
		} else if rest, ok := strings.CutPrefix(p, "~/"); ok {
			p = filepath.Join(home, rest)
		}
	}
	st, err := os.Stat(p)
	if err != nil || !st.IsDir() {
		return "", fmt.Errorf("not a directory: %s", p)
	}
	return filepath.Abs(p) // request.sh and /delegate run from another folder
}

func (n newTask) chosenPath() string {
	if n.onTypedRow() {
		return n.path.Value()
	}
	return n.repos[n.pick]
}

func (n *newTask) movePick(delta int) tea.Cmd {
	n.pick = max(0, min(len(n.repos), n.pick+delta))
	n.err = ""
	if n.onTypedRow() {
		return n.path.Focus()
	}
	n.path.Blur()
	return nil
}

// update handles one message and says whether the popup is done.
func (n newTask) update(msg tea.Msg) (newTask, tea.Cmd, newTaskResult) {
	if k, ok := msg.(tea.KeyPressMsg); ok {
		switch n.stage {
		case stageType:
			switch k.String() {
			case "esc":
				return n, nil, resultCancel
			case "tab", "shift+tab", "left", "right":
				n.typ = map[string]string{"research": "build", "build": "research"}[n.typ]
				return n, nil, resultNone
			case "enter":
				n.stage = stageCwd
				if n.onTypedRow() {
					return n, n.path.Focus(), resultNone
				}
				return n, nil, resultNone
			}
			return n, nil, resultNone
		case stageCwd:
			switch k.String() {
			case "esc":
				return n, nil, resultCancel
			case "up":
				return n, n.movePick(-1), resultNone
			case "down":
				return n, n.movePick(1), resultNone
			case "enter":
				if strings.TrimSpace(n.chosenPath()) == "" && n.typ == "research" {
					n.cwd, n.err, n.stage = "", "", stageText // research needs no repo
					return n, n.text.Focus(), resultNone
				}
				if strings.TrimSpace(n.chosenPath()) == "" {
					n.err = "a build needs a repo folder"
					return n, nil, resultNone
				}
				cwd, err := expandPath(n.chosenPath())
				if err != nil {
					n.err = err.Error()
					return n, nil, resultNone
				}
				n.cwd, n.err, n.stage = cwd, "", stageText
				return n, n.text.Focus(), resultNone
			}
		case stageText:
			switch k.String() {
			case "esc":
				return n, nil, resultCancel
			case "enter":
				if strings.TrimSpace(n.text.Value()) == "" {
					return n, nil, resultNone
				}
				return n, nil, resultSubmit
			}
		}
	}
	var cmd tea.Cmd
	switch {
	case n.stage == stageText:
		n.text, cmd = n.text.Update(msg)
	case n.onTypedRow():
		n.path, cmd = n.path.Update(msg)
	}
	return n, cmd, resultNone
}

var (
	popupBorder = lipgloss.NewStyle().Border(lipgloss.RoundedBorder()).Padding(0, 1)
	dimStyle    = lipgloss.NewStyle().Faint(true)
	errStyle    = lipgloss.NewStyle().Foreground(lipgloss.Color("1"))
)

// typeRow is the research/build toggle: the chosen one in brackets.
func (n newTask) typeRow() string {
	if n.typ == "build" {
		return "  research   [build]"
	}
	return "  [research]   build"
}

// view draws the form in at most n.maxH rows. The title, the typed-path row, the hint
// and an error stay in view; the repo list scrolls to keep the pick visible.
func (n newTask) view() string {
	var head, list, tail []string
	switch n.stage {
	case stageType:
		head = []string{"New task: what kind?", ""}
		list = []string{n.typeRow()}
		tail = []string{"", dimStyle.Render("tab switches · Enter next · esc cancel")}
	case stageCwd:
		head = []string{"New " + n.typ + " task: where does it run?", ""}
		for i, r := range n.repos {
			mark := "  "
			if i == n.pick {
				mark = "▶ "
			}
			list = append(list, mark+r)
		}
		mark := "  "
		if n.onTypedRow() {
			mark = "▶ "
		}
		hint := "↑↓ choose · Enter next · esc cancel"
		if n.typ == "research" {
			hint = "↑↓ choose · empty path: no repo · Enter next · esc cancel"
		}
		tail = []string{mark + n.path.View(), "", dimStyle.Render(hint)}
	case stageText:
		where := n.cwd
		if where == "" {
			where = "no repo"
		}
		head = []string{"New " + n.typ + " task in " + where, ""}
		list = strings.Split(n.text.View(), "\n")
		tail = []string{"", dimStyle.Render("Enter start · ctrl+enter or alt+enter new line · esc cancel")}
	}
	if n.err != "" {
		tail = append(tail, errStyle.Render(n.err))
	}
	for i := range head {
		head[i] = cutRunes(head[i], n.width)
	}
	if n.stage == stageCwd {
		for i := range list {
			list[i] = cutRunes(list[i], n.width)
		}
	}
	if n.stage == stageCwd {
		list = windowAround(list, n.pick, n.maxH-borderRows-len(head)-len(tail))
	}
	rows := append(append(head, list...), tail...)
	return popupBorder.Width(n.width + 4).Render(strings.Join(rows, "\n"))
}

// borderRows is the rows the popup border takes.
const borderRows = 2

// windowAround returns at most rows of lines, the window holding line pick (clamped).
func windowAround(lines []string, pick, rows int) []string {
	rows = max(0, rows)
	if len(lines) <= rows {
		return lines
	}
	pick = max(0, min(pick, len(lines)-1))
	off := max(0, min(pick-rows/2, len(lines)-rows))
	return lines[off : off+rows]
}
