package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
	"github.com/charmbracelet/x/ansi"
)

// ---- messages ---------------------------------------------------------------

type tickMsg time.Time

// loadedMsg is one read of the tasks and of hc.
type loadedMsg struct {
	cols  [5][]Card
	tasks []TaskInfo
	coord string // the Coordinator's state, see parseCoordinator
	errs  []string
	at    time.Time
}

type summaryMsg struct {
	input SummaryInput
	err   error
}

// leadMsg is the answer to "which live lead does this card's task have now".
type leadMsg struct {
	card  Card
	lead  LiveLead
	found bool
	err   error
}

// execDoneMsg arrives when attach exits or an hc call made for a popup is done.
type execDoneMsg struct{ err error }

// requestDoneMsg is the answer of request.sh to a submitted new task.
type requestDoneMsg struct{ err error }

// coordMsg says the Coordinator is live (started when it was not) and can be attached, or why not.
type coordMsg struct{ err error }

// ---- model ----------------------------------------------------------------------

type popupKind int

const (
	popupSummary popupKind = iota
	popupText
	popupNewTask
)

// popup is the view drawn over the board. A text popup opened from a Summary keeps
// it in from, and esc goes back to it.
type popup struct {
	kind    popupKind
	scroll  int
	card    Card    // summary
	summary Summary // summary
	title   string  // text
	text    string  // text
	request string  // text: path of the pending Request shown (x deletes it)
	from    *popup  // text: the Summary it was opened from
	form    newTask // new task
}

type model struct {
	cfg    Config
	host   string
	width  int
	height int

	cols    [5][]Card
	tasks   []TaskInfo
	coord   string // the Coordinator's state in the footer
	col     int
	sel     [5]int
	offs    [5]int
	loadErr string
	actErr  string
	updated time.Time
	popup   *popup

	loading bool // a load is running: only one at a time
	reload  bool // an action asked for a load while one was running
	sending bool // request.sh is running for the open new task popup
}

// newModel starts with its first load in flight (Init starts it).
func newModel(cfg Config, host string) model {
	return model{cfg: cfg, host: host, width: 80, height: 24, loading: true}
}

func (m model) Init() tea.Cmd {
	return tea.Batch(loadCmd(m.cfg, m.host), tickCmd(m.cfg))
}

// startLoad starts a load unless one is running. An action (queue) leaves one reload
// for when the running load returns; a tick is just skipped.
func (m model) startLoad(queue bool) (model, tea.Cmd) {
	if m.loading {
		m.reload = m.reload || queue
		return m, nil
	}
	m.loading = true
	return m, loadCmd(m.cfg, m.host)
}

func tickCmd(cfg Config) tea.Cmd {
	return tea.Tick(time.Duration(cfg.RefreshSec)*time.Second, func(t time.Time) tea.Msg { return tickMsg(t) })
}

// loadCmd runs loadBoard in the background.
func loadCmd(cfg Config, host string) tea.Cmd {
	return func() tea.Msg { return loadBoard(cfg, host) }
}

// loadBoard reads the tasks, the intake queue and hc once.
func loadBoard(cfg Config, host string) loadedMsg {
	now := time.Now()
	var errs []string
	tasks, err := loadTasks(cfg, now)
	if err != nil {
		errs = append(errs, err.Error())
	}
	live, liveErrs := listAllLive(cfg)
	for _, e := range liveErrs {
		errs = append(errs, e.Error())
	}
	requests, err := readRequests(cfg.IntakeDir)
	if err != nil {
		errs = append(errs, err.Error())
	}
	cols := buildBoard(BuildInput{Tasks: tasks, Live: live, Requests: requests, Now: now, Host: host}, cfg)
	return loadedMsg{cols: cols, tasks: tasks, coord: coordinatorState(cfg), errs: errs, at: now}
}

func summaryCmd(cfg Config, c Card) tea.Cmd {
	return func() tea.Msg {
		in, err := loadSummaryInput(cfg, c)
		return summaryMsg{input: in, err: err}
	}
}

func leadCmd(cfg Config, c Card) tea.Cmd {
	return func() tea.Msg {
		lead, found, err := currentLead(cfg, c.ID)
		if !found && err == nil && c.LeadLive {
			lead, found = c.Lead, true
		}
		return leadMsg{card: c, lead: lead, found: found, err: err}
	}
}

// writeRequestCmd queues the new task through request.sh.
func writeRequestCmd(cfg Config, r newRequest) tea.Cmd {
	return func() tea.Msg { return requestDoneMsg{err: writeRequest(cfg, r)} }
}

// coordinatorCmd starts the Coordinator when it is not live, then says it can be attached.
func coordinatorCmd(cfg Config) tea.Cmd {
	return func() tea.Msg {
		if coordinatorState(cfg) == "not running" {
			return coordMsg{err: startCoordinator(cfg)}
		}
		return coordMsg{}
	}
}

// attachCmd hands the whole terminal to hc attach, the one full-screen handoff.
func attachCmd(lead LiveLead) tea.Cmd {
	return tea.ExecProcess(hcCommand(lead.Session, "attach", lead.Name), func(err error) tea.Msg { return execDoneMsg{err: err} })
}

// ---- selection ----------------------------------------------------------------

func (m model) selected() (Card, bool) {
	cards := m.cols[m.col]
	if m.sel[m.col] < 0 || m.sel[m.col] >= len(cards) {
		return Card{}, false
	}
	return cards[m.sel[m.col]], true
}

func (m *model) clampSelection() {
	for i := range m.sel {
		m.sel[i] = max(0, min(m.sel[i], len(m.cols[i])-1))
	}
}

// follow moves the selection to the card with this id, wherever it is now.
func (m *model) follow(id string) bool {
	for col, cards := range m.cols {
		for i, c := range cards {
			if c.ID == id {
				m.col, m.sel[col] = col, i
				return true
			}
		}
	}
	return false
}

func (m model) bodyRows() int { return max(3, m.height-3) }

// syncScroll moves the selected column's offset so the selected card shows.
func (m *model) syncScroll() {
	colw := cellWidth(m.width)
	lines, starts, ends := columnLines(cardViews(m.cols[m.col]), columnOpts{Width: colw, Selected: m.sel[m.col]})
	if len(starts) == 0 {
		m.offs[m.col] = 0
		return
	}
	i := m.sel[m.col]
	total := len(lines) - 1 // without the trailing blank row
	m.offs[m.col] = ensureVisible(cardSpan{Off: m.offs[m.col], Start: starts[i], End: ends[i], Total: total, MaxRows: m.bodyRows()})
}

// ---- popup size and content -----------------------------------------------------

// popupMax is the most a popup may take: 80 % of the terminal's width and height.
func (m model) popupMax() (w, h int) {
	return max(30, m.width*8/10), max(8, m.height*8/10)
}

// popupBox is the bordered box of a Summary or text popup, sized for the terminal.
func (m model) popupBox(p *popup) box {
	w, _ := m.popupMax()
	switch p.kind {
	case popupSummary:
		footer := "o task.md · j/k scroll · esc close"
		if p.card.LeadLive {
			footer = "Enter attach · " + footer
		}
		return summaryBox(p.summary, footer, min(w, 100))
	default:
		footer := "j/k scroll · esc back · q close"
		if p.request != "" {
			footer = "j/k scroll · x delete the request · esc back · q close"
		}
		return textBox(p.text, boxSpec{Left: p.title, Footer: footer, Width: w})
	}
}

// popupView draws the open popup, scrolled.
func (m model) popupView(p *popup) string {
	if p.kind == popupNewTask {
		return p.form.view()
	}
	_, h := m.popupMax()
	lines, _ := m.popupBox(p).fit(p.scroll, h)
	return strings.Join(lines, "\n")
}

// scrollPopup moves a Summary or text popup by delta rows, within its content.
func (m model) scrollPopup(delta int) model {
	_, h := m.popupMax()
	p := *m.popup
	p.scroll = max(0, min(p.scroll+delta, m.popupBox(&p).maxScroll(h)))
	m.popup = &p
	return m
}

// ---- update ---------------------------------------------------------------------

func (m model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	switch msg := msg.(type) {
	case tea.WindowSizeMsg:
		m.width, m.height = msg.Width, msg.Height
		m.syncScroll()
		return m, nil
	case tickMsg:
		m, load := m.startLoad(false)
		return m, tea.Batch(load, tickCmd(m.cfg))
	case loadedMsg:
		m = m.applyLoad(msg)
		m.loading = false
		if m.reload {
			m.reload = false
			return m.startLoad(false)
		}
		return m, nil
	case summaryMsg:
		if m.formOpen() {
			return m, nil // a late result never replaces the form or its typed text
		}
		if msg.err != nil {
			m.actErr = msg.err.Error()
			return m, nil
		}
		m.popup = &popup{kind: popupSummary, card: msg.input.Card, summary: projectSummary(msg.input)}
		return m, nil
	case leadMsg:
		if m.formOpen() {
			return m, nil
		}
		return m.onLead(msg)
	case execDoneMsg:
		if msg.err != nil {
			m.actErr = msg.err.Error()
		}
		return m.startLoad(true)
	case requestDoneMsg:
		m.sending = false
		if msg.err != nil { // the popup stays open with the typed text
			m.actErr = msg.err.Error()
			return m, nil
		}
		m.popup = nil
		return m.startLoad(true)
	case coordMsg:
		if m.formOpen() {
			return m, nil
		}
		if msg.err != nil {
			m.actErr = msg.err.Error()
			return m, nil
		}
		return m, attachCmd(LiveLead{Name: coordinatorName, Session: m.cfg.LeadsSession})
	}
	if k, ok := msg.(tea.KeyPressMsg); ok && k.String() == "ctrl+c" {
		return m, tea.Quit
	}
	if m.formOpen() {
		return m.updateForm(msg)
	}
	if k, ok := msg.(tea.KeyPressMsg); ok {
		m.actErr = ""
		if m.popup != nil {
			return m.popupKey(k.String())
		}
		return m.boardKey(k.String())
	}
	return m, nil
}

// formOpen reports whether the new task form is open.
func (m model) formOpen() bool { return m.popup != nil && m.popup.kind == popupNewTask }

func (m model) applyLoad(msg loadedMsg) model {
	selID := ""
	if c, ok := m.selected(); ok {
		selID = c.ID
	}
	m.cols, m.tasks, m.coord, m.updated = msg.cols, msg.tasks, msg.coord, msg.at
	m.loadErr = strings.Join(msg.errs, "; ")
	m.clampSelection()
	if selID != "" {
		m.follow(selID)
	}
	m.syncScroll()
	return m
}

func (m model) onLead(msg leadMsg) (tea.Model, tea.Cmd) {
	if msg.err != nil {
		m.actErr = msg.err.Error()
	}
	if msg.found {
		m.popup = nil
		return m, attachCmd(msg.lead)
	}
	return m, summaryCmd(m.cfg, msg.card)
}

func (m model) updateForm(msg tea.Msg) (tea.Model, tea.Cmd) {
	form, cmd, result := m.popup.form.update(msg)
	switch result {
	case resultCancel:
		m.popup = nil
	case resultSubmit:
		m.popup = &popup{kind: popupNewTask, form: form} // stays open until request.sh says it worked
		if m.sending {
			return m, nil
		}
		m.sending, m.actErr = true, ""
		return m, writeRequestCmd(m.cfg, newRequest{Cwd: form.cwd, Text: form.text.Value()})
	default:
		m.popup = &popup{kind: popupNewTask, form: form}
	}
	return m, cmd
}

// closePopup closes the open popup. back: a text popup opened from a Summary returns to it
// instead of the board.
func (m model) closePopup(back bool) model {
	p := m.popup
	m.popup = nil
	if p.kind == popupText && back {
		m.popup = p.from
	}
	return m
}

func (m model) popupKey(k string) (tea.Model, tea.Cmd) {
	switch k {
	case "esc":
		return m.closePopup(true), nil
	case "q":
		return m.closePopup(false), nil
	case "j", "down":
		return m.scrollPopup(1), nil
	case "k", "up":
		return m.scrollPopup(-1), nil
	}
	p := m.popup
	if p.kind == popupText && p.request != "" && k == "x" {
		if err := deleteRequest(m.cfg.IntakeDir, p.request); err != nil {
			m.actErr = err.Error()
		}
		m = m.closePopup(false)
		return m.startLoad(true)
	}
	if p.kind != popupSummary {
		return m, nil
	}
	switch k {
	case "o":
		body, err := os.ReadFile(filepath.Join(m.cfg.DelegationsDir, p.card.ID, "task.md"))
		if err != nil {
			m.actErr = err.Error()
			return m, nil
		}
		m.popup = &popup{kind: popupText, title: p.card.ID + " · task.md", text: string(body), from: p}
	case "enter":
		if p.card.LeadLive {
			return m, leadCmd(m.cfg, p.card)
		}
	}
	return m, nil
}

func (m model) boardKey(k string) (tea.Model, tea.Cmd) {
	switch k {
	case "q":
		return m, tea.Quit
	case "h", "left":
		m.col = max(0, m.col-1)
	case "l", "right":
		m.col = min(4, m.col+1)
	case "k", "up":
		m.sel[m.col] = max(0, m.sel[m.col]-1)
	case "j", "down":
		m.sel[m.col] = max(0, min(len(m.cols[m.col])-1, m.sel[m.col]+1))
	case "n":
		w, h := m.popupMax()
		form := newNewTask(distinctRepos(m.tasks), w, h)
		m.popup = &popup{kind: popupNewTask, form: form}
		return m, form.path.Focus()
	case "c":
		return m, coordinatorCmd(m.cfg)
	case "enter":
		return m.openSelected(true)
	case "i":
		return m.openSelected(false)
	}
	m.syncScroll()
	return m, nil
}

// openSelected acts on the selected card. Enter on a task with a live lead attaches
// to it; otherwise (and for i) a task opens its Summary popup. A Request card opens its text.
func (m model) openSelected(attach bool) (tea.Model, tea.Cmd) {
	c, ok := m.selected()
	if !ok {
		return m, nil
	}
	switch {
	case c.Kind == cardRequest:
		return m.openRequest(c.Request)
	case attach && c.LeadLive:
		return m, leadCmd(m.cfg, c)
	}
	return m, summaryCmd(m.cfg, c)
}

// openRequest shows a pending Request's file in a text popup; x in it deletes the Request.
func (m model) openRequest(r Request) (tea.Model, tea.Cmd) {
	content, err := os.ReadFile(r.Path)
	if err != nil { // dispatched since the last refresh
		m.actErr = "the Request is gone: " + r.Name
		return m.startLoad(true)
	}
	m.popup = &popup{kind: popupText, title: r.Name + " · request", text: string(content), request: r.Path}
	return m, nil
}

// ---- view -----------------------------------------------------------------------

func (m model) View() tea.View {
	content := m.boardView()
	if m.popup != nil {
		content = overlay(dim(content), m.popupView(m.popup), size{m.width, m.height})
	}
	v := tea.NewView(content)
	v.AltScreen = true
	return v
}

// dim strips the colours of a frame and draws it faint, the board behind a popup.
func dim(content string) string {
	lines := strings.Split(ansi.Strip(content), "\n")
	for i, l := range lines {
		lines[i] = dimStyle.Render(l)
	}
	return strings.Join(lines, "\n")
}

func (m model) boardView() string {
	colw := cellWidth(m.width)
	in := BoardInput{Width: m.width, MaxRows: m.bodyRows(), MinRows: m.bodyRows(), Offsets: m.offs, Pick: m.col}
	for i := range m.cols {
		sel := -1
		if i == m.col {
			sel = m.sel[i]
		}
		in.Columns[i], _, _ = columnLines(cardViews(m.cols[i]), columnOpts{Width: colw, Selected: sel})
	}
	lines := layoutBoard(in).Lines
	for len(lines) < m.height-1 { // the footer sits on the last row
		lines = append(lines, "")
	}
	return strings.Join(append(lines, m.footer()), "\n")
}

func (m model) footer() string {
	switch {
	case m.actErr != "":
		return errStyle.Render(quoteLine(m.actErr, m.width))
	case m.loadErr != "":
		return errStyle.Render(quoteLine(m.loadErr, m.width))
	}
	state := coordinatorText(m.coord)
	hint := " · h/l column · j/k card · Enter open · i summary · n new task · c coordinator · q quit"
	if !m.updated.IsZero() {
		hint += " · updated " + m.updated.Format("15:04:05")
	}
	return coordinatorStyle(m.coord).Render(state) + dimStyle.Render(cutRunes(hint, max(0, m.width-runeLen(state))))
}

// coordinatorStyle colours the Coordinator in the footer: idle and not running dim, working
// green, blocked magenta (an intake question or a prompt waits for the user), error red, starting dim.
func coordinatorStyle(state string) lipgloss.Style {
	switch state {
	case "working":
		return lipgloss.NewStyle().Foreground(lipgloss.Color("2"))
	case "blocked":
		return lipgloss.NewStyle().Foreground(lipgloss.Color("5"))
	case "error":
		return lipgloss.NewStyle().Foreground(lipgloss.Color("1"))
	}
	return dimStyle
}

// quoteLine quotes a message to fit width runes; a longer one ends in … so the
// cause, which comes first, stays.
func quoteLine(msg string, width int) string {
	q := fmt.Sprintf("%q", msg)
	if runeLen(q) <= width {
		return q
	}
	return cutRunes(q, width-1) + "…"
}

// size is a width and a height in characters.
type size struct{ W, H int }

// overlay draws popup centred over the content.
func overlay(content, popup string, term size) string {
	x := max(0, (term.W-lipgloss.Width(popup))/2)
	y := max(0, (term.H-lipgloss.Height(popup))/2)
	layers := lipgloss.NewCompositor(lipgloss.NewLayer(content), lipgloss.NewLayer(popup).X(x).Y(y).Z(1))
	return lipgloss.NewCanvas(term.W, term.H).Compose(layers).Render()
}
