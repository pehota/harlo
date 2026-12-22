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
	pings []Ping // the board's inbox
	seen  int    // how many of its lines were seen
	errs  []string
	at    time.Time
	// unwatched: a task is in pr and no watcher is live
	unwatched bool
}

// watcherDoneMsg is the end of starting the watcher.
type watcherDoneMsg struct{ err error }

// summaryMsg carries a task's task.md for a popup. intent says which: "" the Summary, "question" the
// answer popup of a task paused on an intake question, "cantlaunch" the reason-and-fix popup.
type summaryMsg struct {
	input  SummaryInput
	intent string
	err    error
}

// textMsg is the text of a failed intake's output (hc read) for a text popup.
type textMsg struct {
	title, text, intake string
	err                 error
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

// ---- model ----------------------------------------------------------------------

type popupKind int

const (
	popupSummary popupKind = iota
	popupText
	popupNewTask
	popupAnswer // the answer to a task's intake question
	popupPings  // the board's inbox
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
	intake  string  // text: address of the failed intake terminal shown (x removes it)
	retry   string  // text: id of the task that could not launch (r retries it)
	failed  string  // text: path of the failed Request shown (r re-queues it, x deletes it)
	from    *popup  // text: the Summary it was opened from
	form    newTask // new task
	answer  answerForm
	sel     int // pings: the selected line, newest first
}

type model struct {
	cfg    Config
	host   string
	width  int
	height int

	cols     [5][]Card
	done     []Card // the Done column with every date open, cols[ColDone] shows its folded form
	openDate string // the date of Done whose cards show
	tasks    []TaskInfo
	pings    []Ping // the board's inbox and how much of it was seen
	seen     int
	rung     int // lines the bell has rung for
	col      int
	sel      [5]int
	offs     [5]int
	loadErr  string
	actErr   string
	updated  time.Time
	popup    *popup

	loading      bool          // a load is running: only one at a time
	reload       bool          // an action asked for a load while one was running
	sending      bool          // request.sh is running for the open popup
	running      runningAction // the land, open PR or merge in flight: one at a time
	confirmMerge string        // id of the card a first M armed; the next key decides
	watching     bool          // the watcher is being started

	events     <-chan struct{} // change signals from the watchers; nil: the tick is the only refresh
	debouncing bool            // a debounce wait is running: more events join its reload
}

// newModel starts with its first load in flight (Init starts it).
func newModel(cfg Config, host string) model {
	return model{cfg: cfg, host: host, width: 80, height: 24, loading: true}
}

func (m model) Init() tea.Cmd {
	cmds := []tea.Cmd{loadCmd(m.cfg, m.host), tickCmd(m.cfg)}
	if m.events != nil {
		cmds = append(cmds, waitForEvent(m.events))
	}
	return tea.Batch(cmds...)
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

// loadBoard reads the tasks, the intake queue, the headless intakes, the ping inbox and hc once.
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
	failed, err := readRequests(filepath.Join(cfg.IntakeDir, "failed"))
	if err != nil {
		errs = append(errs, err.Error())
	}
	intakes, err := listIntakes(cfg)
	if err != nil {
		errs = append(errs, err.Error())
	}
	pings, seen, err := readPings(cfg.DelegationsDir)
	if err != nil {
		errs = append(errs, err.Error())
	}
	cols := buildBoard(BuildInput{Tasks: tasks, Live: live, Requests: requests, Failed: failed, Intakes: intakes, Now: now, Host: host}, cfg)
	return loadedMsg{cols: cols, tasks: tasks, pings: pings, seen: seen, errs: errs, at: now,
		unwatched: needsWatcher(cfg, tasks, live) && len(liveErrs) == 0}
}

// needsWatcher: a task waits in pr, which only the watcher polls, and no watcher is live.
func needsWatcher(cfg Config, tasks []TaskInfo, live []LiveLead) bool {
	for _, l := range live {
		if l.Name == watcherName && l.Session == cfg.LeadsSession {
			return false
		}
	}
	for _, t := range tasks {
		if t.Row.Phase == "pr" {
			return true
		}
	}
	return false
}

func watcherCmd(cfg Config) tea.Cmd {
	return func() tea.Msg { return watcherDoneMsg{err: ensureWatcher(cfg)} }
}

func summaryCmd(cfg Config, c Card, intent string) tea.Cmd {
	return func() tea.Msg {
		in, err := loadSummaryInput(cfg, c)
		return summaryMsg{input: in, intent: intent, err: err}
	}
}

// readIntakeCmd shows a failed intake's output (hc read, by address) in a text popup.
func readIntakeCmd(cfg Config, t IntakeTerm) tea.Cmd {
	return func() tea.Msg {
		out, err := readTerminal(cfg, t.Address)
		return textMsg{title: "intake-" + t.ID + " · output", text: out, intake: t.Address, err: err}
	}
}

// removeIntakeCmd removes a failed intake terminal by address; its execDoneMsg reloads the board.
func removeIntakeCmd(cfg Config, address string) tea.Cmd {
	return func() tea.Msg { return execDoneMsg{err: removeTerminal(cfg, address)} }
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

// follow moves the selection to the card with this id, wherever it is now. A Done
// task on a folded date opens that date first (the open one folds).
func (m *model) follow(id string) bool {
	if date, ok := foldedDoneDate(m.done, m.cols[ColDone], id); ok {
		m.cols[ColDone], m.openDate = foldDone(m.done, date)
	}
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
	case popupPings:
		var body []string
		for i, ping := range newestFirst(m.unseenPings()) {
			mark := "  "
			if i == p.sel {
				mark = "▶ "
			}
			body = append(body, mark+pingLine(ping))
		}
		return newBox(body, boxSpec{Left: "pings", Footer: "j/k choose · Enter jump to the task · esc close, all seen", Width: min(w, 100)})
	case popupSummary:
		footer := "o task.md · j/k scroll · esc close"
		if canMerge(p.card) {
			footer = "M merge · " + footer
		}
		if canOpenPR(p.card) {
			key := "P open PR · "
			if t := p.card.Task; resumesPR(t.Row.Phase, t.Row.Now, t.PR != "") {
				key = "P resume the PR · "
			}
			footer = key + footer
		}
		if canLand(p.card) {
			footer = "L land · " + footer
		}
		if p.card.LeadLive {
			footer = "Enter attach · " + footer
		}
		if m.confirmMerge == p.card.ID {
			footer = confirmText(p.card.ID)
		}
		return summaryBox(p.summary, footer, min(w, 100))
	default:
		footer := "j/k scroll · esc back · q close"
		switch {
		case p.request != "":
			footer = "j/k scroll · x delete the request · esc back · q close"
		case p.failed != "":
			footer = "r re-queue · x delete · j/k scroll · esc back · q close"
		case p.intake != "":
			footer = "j/k scroll · x remove the failed intake · esc back · q close"
		case p.retry != "":
			footer = "r retry the task · j/k scroll · esc back · q close"
		}
		return textBox(p.text, boxSpec{Left: p.title, Footer: footer, Width: w})
	}
}

// popupView draws the open popup, scrolled.
func (m model) popupView(p *popup) string {
	switch p.kind {
	case popupNewTask:
		return p.form.view()
	case popupAnswer:
		return p.answer.view()
	}
	_, h := m.popupMax()
	box := m.popupBox(p)
	scroll := p.scroll
	if p.kind == popupPings { // keep the selected line in view
		scroll = max(0, p.sel-box.visibleBody(h)+1)
	}
	lines, _ := box.fit(scroll, h)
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
	case eventMsg:
		if m.debouncing {
			return m, waitForEvent(m.events)
		}
		m.debouncing = true
		return m, tea.Batch(debounceCmd(), waitForEvent(m.events))
	case debounceMsg:
		m.debouncing = false
		return m.startLoad(true)
	case loadedMsg:
		m, ring := m.applyLoad(msg)
		m.loading = false
		if msg.unwatched && !m.watching {
			m.watching = true
			ring = tea.Batch(ring, watcherCmd(m.cfg))
		}
		if m.reload {
			m.reload = false
			var load tea.Cmd
			m, load = m.startLoad(false)
			return m, tea.Batch(ring, load)
		}
		return m, ring
	case summaryMsg:
		if m.formOpen() {
			return m, nil // a late result never replaces the form or its typed text
		}
		if msg.err != nil {
			m.actErr = msg.err.Error()
			return m, nil
		}
		return m.openFromSummary(msg), nil
	case textMsg:
		if m.formOpen() {
			return m, nil
		}
		if msg.err != nil {
			m.actErr = msg.err.Error()
			return m, nil
		}
		m.popup = &popup{kind: popupText, title: msg.title, text: msg.text, intake: msg.intake}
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
	case actionDoneMsg:
		m.running = runningAction{}
		if m.formOpen() { // typed text is never replaced: the result goes to the footer
			m.actErr = msg.action.name + " " + msg.id + ": " + strings.Join(strings.Fields(msg.out), " ")
		} else {
			m.popup = actionResult(msg)
		}
		return m.startLoad(true)
	case watcherDoneMsg:
		m.watching = false
		if msg.err != nil {
			m.actErr = msg.err.Error()
			return m, nil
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
	}
	if k, ok := msg.(tea.KeyPressMsg); ok && k.String() == "ctrl+c" {
		return m, tea.Quit
	}
	if m.formOpen() {
		return m.updateForm(msg)
	}
	if k, ok := msg.(tea.KeyPressMsg); ok {
		m.actErr = ""
		if k.String() != "M" { // any other key cancels an armed merge
			m.confirmMerge = ""
		}
		if m.popup != nil {
			return m.popupKey(k.String())
		}
		return m.boardKey(k.String())
	}
	return m, nil
}

// formOpen reports whether a form with typed text is open (new task or answer).
func (m model) formOpen() bool {
	return m.popup != nil && (m.popup.kind == popupNewTask || m.popup.kind == popupAnswer)
}

// answeredText is the read-only text of a task whose follow-up is on its way: the question (or the stop)
// and the answer sent, and the reminder that a second one is refused until this one is processed.
func (m model) answeredText(in SummaryInput) string {
	c := in.Card
	if c.Answered == "retry" {
		reason := strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(c.Task.Row.Now, cantLaunch), ":"))
		return "Can't launch: " + reason + "\n\nFix: " + in.Next + "\n\nretry sent: the task is being tried again.\n\n" +
			"A second retry is refused until this one is processed."
	}
	body, _ := sectionByPrefix(splitSections(in.TaskMD), "Open questions")
	question := strings.Join(contentLines(body, false), "\n")
	if question == "" {
		question = "(no question found in task.md)"
	}
	sent := c.Request.Body
	if sent == "" {
		sent = lastSentAnswer(m.cfg.IntakeDir, c.ID)
	}
	if sent == "" {
		sent = "(being processed)"
	}
	return question + "\n\nanswer sent: " + sent + "\n\nA second answer is refused until this one is processed."
}

// openFromSummary opens the popup a task's task.md was loaded for.
func (m model) openFromSummary(msg summaryMsg) model {
	c := msg.input.Card
	w, h := m.popupMax()
	switch msg.intent {
	case "question":
		sections := splitSections(msg.input.TaskMD)
		body, _ := sectionByPrefix(sections, "Open questions")
		question := contentLines(body, false)
		if len(question) == 0 {
			question = []string{"(no question found in task.md)"}
		}
		m.popup = &popup{kind: popupAnswer, answer: newAnswerForm(c.ID, question, w, h)}
	case "answered":
		m.popup = &popup{kind: popupText, title: c.ID + " · follow-up sent", text: m.answeredText(msg.input)}
	case "cantlaunch":
		reason := strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(c.Task.Row.Now, cantLaunch), ":"))
		text := "Can't launch: " + reason + "\n\nFix: " + msg.input.Next + "\n\nThen press r to retry the task."
		m.popup = &popup{kind: popupText, title: c.ID + " · can't launch", text: text, retry: c.ID}
	default:
		m.popup = &popup{kind: popupSummary, card: c, summary: projectSummary(msg.input)}
	}
	return m
}

func (m model) applyLoad(msg loadedMsg) (model, tea.Cmd) {
	selID := ""
	if c, ok := m.selected(); ok {
		selID = c.ID
	}
	m.cols, m.tasks, m.updated = msg.cols, msg.tasks, msg.at
	m.done = m.cols[ColDone]
	m.cols[ColDone], m.openDate = foldDone(m.done, m.openDate)
	m.pings, m.seen = msg.pings, msg.seen
	m.loadErr = strings.Join(msg.errs, "; ")
	m.clampSelection()
	if selID != "" {
		m.follow(selID)
	}
	if m.confirmMerge != "" && !m.stillMergeable(m.confirmMerge) {
		m.confirmMerge = ""
	}
	m.syncScroll()
	var ring tea.Cmd
	if len(m.pings) < m.rung { // the inbox was truncated: start counting again
		m.rung = 0
	}
	if shouldRing(len(m.pings), m.seen, m.rung) {
		m.rung = len(m.pings)
		ring = tea.Raw("\a")
	}
	// Unseen pings open the popup, unless a popup is open (typed text is never replaced); the next
	// refresh tries again.
	if len(m.pings) > m.seen && m.popup == nil {
		m.popup = &popup{kind: popupPings}
	}
	return m, ring
}

func (m model) onLead(msg leadMsg) (tea.Model, tea.Cmd) {
	if msg.err != nil {
		m.actErr = msg.err.Error()
	}
	if msg.found {
		m.popup = nil
		return m, attachCmd(msg.lead)
	}
	return m, summaryCmd(m.cfg, msg.card, "")
}

func (m model) updateForm(msg tea.Msg) (tea.Model, tea.Cmd) {
	if m.popup.kind == popupAnswer {
		form, cmd, result := m.popup.answer.update(msg)
		switch result {
		case resultCancel:
			m.popup = nil
		case resultSubmit:
			m.popup = &popup{kind: popupAnswer, answer: form}
			if m.sending {
				return m, nil
			}
			m.sending, m.actErr = true, ""
			return m, writeRequestCmd(m.cfg, newRequest{ID: form.id, Answer: true, Text: form.text.Value()})
		default:
			m.popup = &popup{kind: popupAnswer, answer: form}
		}
		return m, cmd
	}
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
	if m.popup.kind == popupPings {
		return m.pingsKey(k)
	}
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
	if p.kind == popupText && p.failed != "" && (k == "r" || k == "x") {
		var err error
		if k == "r" {
			err = requeueRequest(m.cfg.IntakeDir, p.failed)
		} else {
			err = deleteRequest(filepath.Join(m.cfg.IntakeDir, "failed"), p.failed)
		}
		if err != nil {
			m.actErr = err.Error()
		}
		m = m.closePopup(false)
		return m.startLoad(true)
	}
	if p.kind == popupText && p.intake != "" && k == "x" {
		m = m.closePopup(false)
		return m, removeIntakeCmd(m.cfg, p.intake)
	}
	if p.kind == popupText && p.retry != "" && k == "r" {
		if m.sending {
			return m, nil
		}
		m.sending, m.actErr = true, ""
		return m, writeRequestCmd(m.cfg, newRequest{ID: p.retry, Text: "-"})
	}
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
	case "L":
		return m.startLand(p.card)
	case "P":
		return m.startOpenPR(p.card)
	case "M":
		return m.startMerge(p.card)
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
	case "enter":
		if c, ok := m.selected(); ok && c.Kind == cardDateHeader {
			return m.toggleDate(c), nil
		}
		return m.openSelected(true)
	case "i":
		return m.openSelected(false)
	case "L":
		if c, ok := m.selected(); ok {
			return m.startLand(c)
		}
	case "P":
		if c, ok := m.selected(); ok {
			return m.startOpenPR(c)
		}
	case "M":
		if c, ok := m.selected(); ok {
			return m.startMerge(c)
		}
	case "b":
		if c, ok := m.selected(); ok && c.Kind == cardTask {
			if preds := unfinishedPreds(c.Task.After, m.tasks); c.Task.Row.Phase == "queued" && len(preds) > 0 {
				m.follow(preds[0])
			} else if c.Task.BlockedBy != "" {
				m.follow(c.Task.BlockedBy)
			}
		}
	}
	m.syncScroll()
	return m, nil
}

// toggleDate opens the date of a Done header and folds the open one; on the open
// header it folds it. At most one date is open.
func (m model) toggleDate(header Card) model {
	date := strings.TrimPrefix(header.ID, dateHeaderPrefix)
	if date == m.openDate {
		date = noOpenDate
	}
	m.cols[ColDone], m.openDate = foldDone(m.done, date)
	m.follow(header.ID)
	m.syncScroll()
	return m
}

// openSelected acts on the selected card. Enter on a task with a live lead attaches
// to it; otherwise (and for i) a task opens its Summary popup. A Request card opens its text.
func (m model) openSelected(attach bool) (tea.Model, tea.Cmd) {
	c, ok := m.selected()
	if !ok {
		return m, nil
	}
	switch {
	case c.Kind == cardDateHeader:
		return m, nil // a date header holds no task: Enter folds it, see boardKey
	case c.Kind == cardRequest:
		return m.openRequest(c.Request)
	case c.Kind == cardFailedRequest:
		return m.openFailedRequest(c.Request)
	case c.Kind == cardIntake:
		if c.Intake.Live {
			return m, nil // running: nothing to read yet
		}
		return m, readIntakeCmd(m.cfg, c.Intake)
	case attach && c.Answered != "":
		return m, summaryCmd(m.cfg, c, "answered")
	case attach && c.Pause != "":
		return m, summaryCmd(m.cfg, c, c.Pause)
	case attach && c.LeadLive:
		return m, leadCmd(m.cfg, c)
	}
	return m, summaryCmd(m.cfg, c, "")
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

// openFailedRequest shows a failed Request (its text and Error) in a text popup: r re-queues it, x deletes it.
func (m model) openFailedRequest(r Request) (tea.Model, tea.Cmd) {
	content, err := os.ReadFile(r.Path)
	if err != nil {
		m.actErr = "the failed Request is gone: " + r.Name
		return m.startLoad(true)
	}
	m.popup = &popup{kind: popupText, title: r.Name + " · dispatch failed", text: string(content), failed: r.Path}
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
	case m.confirmMerge != "":
		return errStyle.Render(cutRunes(confirmText(m.confirmMerge), m.width))
	case m.actErr != "":
		return errStyle.Render(quoteLine(m.actErr, m.width))
	case m.running.id != "":
		return dimStyle.Render(cutRunes(m.running.action.running+" "+m.running.id+"…", m.width))
	case m.loadErr != "":
		return errStyle.Render(quoteLine(m.loadErr, m.width))
	}
	hint := "h/l column · j/k card · Enter open · i summary · n new task · L land · P open PR · M merge · b blocker · q quit"
	if unseen := len(m.pings) - m.seen; unseen > 0 {
		hint += fmt.Sprintf(" · %d unseen pings", unseen)
	}
	if !m.updated.IsZero() {
		hint += " · updated " + m.updated.Format("15:04:05")
	}
	return dimStyle.Render(cutRunes(hint, m.width))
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

// unseenPings are the lines of the inbox past the last one seen.
func (m model) unseenPings() []Ping {
	if m.seen >= len(m.pings) {
		return nil
	}
	return m.pings[m.seen:]
}

// markSeen records every ping of the inbox as seen, so the popup does not open again for them.
func (m model) markSeen() model {
	if err := markPingsSeen(m.cfg.DelegationsDir, len(m.pings)); err != nil {
		m.actErr = err.Error()
	}
	m.seen = len(m.pings)
	return m
}

// pingsKey handles a key in the pings popup: j/k choose, Enter jumps to the task of the ping, esc or q
// close. Closing marks every ping seen.
func (m model) pingsKey(k string) (tea.Model, tea.Cmd) {
	list := newestFirst(m.unseenPings())
	p := *m.popup
	switch k {
	case "j", "down":
		p.sel = min(max(0, len(list)-1), p.sel+1)
		m.popup = &p
	case "k", "up":
		p.sel = max(0, p.sel-1)
		m.popup = &p
	case "esc", "q":
		m.popup = nil
		return m.markSeen(), nil
	case "enter":
		m.popup = nil
		m = m.markSeen()
		if len(list) == 0 {
			return m, nil
		}
		return m.jumpTo(list[p.sel].ID)
	}
	return m, nil
}

// jumpTo selects the card of a task and opens it: attach when its lead is live, else its Summary.
func (m model) jumpTo(id string) (tea.Model, tea.Cmd) {
	if !m.follow(id) {
		m.actErr = "no card for " + id + " on the board"
		return m, nil
	}
	m.syncScroll()
	c, _ := m.selected()
	if c.Kind == cardTask && c.LeadLive {
		return m, leadCmd(m.cfg, c)
	}
	return m, summaryCmd(m.cfg, c, "")
}
