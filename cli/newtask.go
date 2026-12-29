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
	stageCwd newTaskStage = iota
	stageText
)

type newTaskResult int

const (
	resultNone newTaskResult = iota
	resultCancel
	resultSubmit
)

// newTask is the popup of `n`: pick a cwd (an empty path means no repo), type the task. The intake decides
// research or build from the words.
type newTask struct {
	stage newTaskStage
	repos []string
	pick  int // index in repos; len(repos) is the typed-path row
	path  textinput.Model
	text  textarea.Model
	cwd   string
	err   string
	width int // inner width of the popup
	maxH  int // most rows the popup may take

	machines []formMachine // to choose from: this one first; none when it is the only one
	at       int           // the chosen one
	status   []string      // what came of sending it to another machine
	held     bool          // closing keeps the text: it is on its way, or may have arrived
}

// formMachine is a machine a new task can go to, with the repos of its tasks.
type formMachine struct {
	id, name string // id "" is this one
	repos    []string
}

// target is the chosen machine; zero when this one is the only one.
func (n newTask) target() formMachine {
	if len(n.machines) == 0 {
		return formMachine{}
	}
	return n.machines[n.at]
}

// setMachines gives the form its machine field, with the chosen machine's repos.
func (n *newTask) setMachines(machines []formMachine, at int) tea.Cmd {
	n.machines = machines
	n.resize(n.width+6, n.maxH)
	return n.choose(at)
}

func (n *newTask) choose(at int) tea.Cmd {
	n.at = at
	n.repos, n.pick = n.machines[at].repos, 0
	return n.movePick(0)
}

// resize fits the form to a popup of at most maxW x maxH characters.
func (n *newTask) resize(maxW, maxH int) {
	n.width, n.maxH = max(20, min(popupWidth, maxW-6)), maxH
	n.path.SetWidth(n.width - 4)
	n.text.SetWidth(n.width)
	rows := maxH - borderRows - 5
	if len(n.machines) > 0 { // a hint of two rows and what came of sending it need room too
		rows = maxH - borderRows - 7
	}
	n.text.SetHeight(max(1, min(6, rows)))
}

const popupWidth = 64

// newNewTask builds the form for a popup of at most maxW x maxH characters.
func newNewTask(repos []string, maxW, maxH int) newTask {
	path := textinput.New()
	path.Placeholder = "type a path"
	text := textarea.New()
	text.ShowLineNumbers = false
	text.Prompt = ""
	text.KeyMap.InsertNewline = key.NewBinding(key.WithKeys("ctrl+enter", "alt+enter"))
	n := newTask{repos: repos, path: path, text: text}
	n.resize(maxW, maxH)
	if len(repos) == 0 {
		n.path.Focus()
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

// checkedPath is the chosen path when it can be used. One of another machine is checked there; here only
// that it means the same from anywhere.
func (n newTask) checkedPath() (string, error) {
	to := n.target()
	if to.id == "" {
		return expandPath(n.chosenPath())
	}
	p := strings.TrimSpace(n.chosenPath())
	if !filepath.IsAbs(p) && p != "~" && !strings.HasPrefix(p, "~/") {
		return "", fmt.Errorf("give the full path as it is on %s, or one from ~/", to.name)
	}
	return p, nil
}

// update handles one message and says whether the popup is done.
func (n newTask) update(msg tea.Msg) (newTask, tea.Cmd, newTaskResult) {
	if k, ok := msg.(tea.KeyPressMsg); ok {
		switch n.stage {
		case stageCwd:
			switch k.String() {
			case "esc":
				return n, nil, resultCancel
			case "up":
				return n, n.movePick(-1), resultNone
			case "down":
				return n, n.movePick(1), resultNone
			case "tab", "shift+tab":
				if count := len(n.machines); count > 0 && !n.held {
					by := 1
					if k.String() == "shift+tab" {
						by = count - 1
					}
					n.err = ""
					return n, n.choose((n.at + by) % count), resultNone
				}
			case "enter":
				if strings.TrimSpace(n.chosenPath()) == "" {
					n.cwd, n.err, n.stage = "", "", stageText // no repo: the intake asks if it needs one
					return n, n.text.Focus(), resultNone
				}
				cwd, err := n.checkedPath()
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
			case "shift+tab": // back to the repo and the machine, the text stays
				if len(n.machines) > 0 && !n.held {
					n.stage, n.err = stageCwd, ""
					n.text.Blur()
					return n, n.movePick(0), resultNone
				}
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

// view draws the form in at most n.maxH rows. The title, the typed-path row, the hint
// and an error stay in view; the repo list scrolls to keep the pick visible.
func (n newTask) view() string {
	var head, list, tail []string
	fleet := len(n.machines) > 0
	hint := ""
	switch n.stage {
	case stageCwd:
		head = []string{"New task: which repo?", ""}
		if fleet {
			head = []string{"New task: which repo?", "Machine: " + n.target().name, ""}
		}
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
		hint = "↑↓ choose · empty path: no repo · Enter next · esc cancel"
		if fleet {
			hint = "↑↓ repo · tab machine · empty: no repo · Enter next · esc cancel"
		}
		tail = []string{mark + n.path.View(), ""}
	case stageText:
		where := n.cwd
		if where == "" {
			where = "no repo"
		}
		if fleet {
			where += " on " + n.target().name
		}
		head = []string{"New task in " + where, ""}
		list = strings.Split(n.text.View(), "\n")
		tail = []string{""}
		hint = "Enter start · ctrl+enter or alt+enter new line · esc cancel"
		if fleet {
			hint = "Enter start · alt+enter new line · shift+tab back · esc cancel"
		}
	}
	switch {
	case !fleet:
		tail = append(tail, dimStyle.Render(hint))
		if n.err != "" {
			tail = append(tail, errStyle.Render(n.err))
		}
	default:
		if n.held {
			hint = "ctrl+n new task · esc close, the text is kept"
		}
		for _, row := range wrapText(hint, n.width) {
			tail = append(tail, dimStyle.Render(row))
		}
		taken := borderRows + len(head) + len(tail)
		if n.stage == stageText {
			taken += len(list)
		}
		tail = append(tail, statusRows(n.err, n.status, size{n.width, max(1, n.maxH-taken)})...)
	}
	for i := range head {
		head[i] = cutRunes(head[i], n.width)
	}
	if n.stage == stageCwd {
		for i := range list {
			list[i] = cutRunes(list[i], n.width)
		}
		list = windowAround(list, n.pick, n.maxH-borderRows-len(head)-len(tail))
	}
	rows := append(append(head, list...), tail...)
	return popupBorder.Width(n.width + 4).Render(strings.Join(rows, "\n"))
}

// statusRows are why a form was refused and what came of sending it, wrapped into at most room.H rows of
// room.W; the rest is counted.
func statusRows(refused string, status []string, room size) []string {
	var rows []string
	for _, line := range append([]string{refused}, status...) {
		rows = append(rows, wrapText(line, room.W)...)
	}
	if len(rows) > room.H {
		more := len(rows) - room.H + 1
		rows = append(rows[:room.H-1], fmt.Sprintf("… %d more", more))
		if room.H == 1 {
			rows = []string{cutEllipsis(strings.TrimSpace(refused+" "+strings.Join(status, " ")), room.W)}
		}
	}
	for i := range rows {
		rows[i] = errStyle.Render(rows[i])
	}
	return rows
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
