package main

import (
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"charm.land/lipgloss/v2"
	"github.com/charmbracelet/x/ansi"
)

// ---- messages ---------------------------------------------------------------

type tickMsg time.Time

// blinkMsg switches the started blocks of the cards that blink between half-lit and bright.
type blinkMsg struct{}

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
	input     BuildInput // what cols were made from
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
	popupAnswer    // the answer to a task's intake question
	popupPings     // the board's inbox
	popupMachines  // whose cards show
	popupPick      // which machine u or a acts on
	popupArtifacts // what a task produced
)

// popup is the view drawn over the board. A popup opened from another one keeps
// that in from, and esc goes back to it.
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
	from    *popup  // text, artifacts: the popup it was opened from
	form    newTask // new task
	answer  answerForm
	sel     int // pings, machine and artifact lists: the selected line

	artifacts []artifact // artifacts: the rows
	asked     int        // the load this popup waits for: only its answer opens over it

	taskMD string   // summary of a card of another machine: its task.md, for o
	key    string   // pick: u or a
	ids    []string // pick: the machines to choose from
	draft  *draft   // new task, answer, can't launch: what of it was sent to another machine
	result bool     // text: what came of an action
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
	asks     int // artifact loads started: each has its own number

	loading  bool          // a load is running: only one at a time
	reload   bool          // an action asked for a load while one was running
	sending  bool          // request.sh is running for the open popup
	running  runningAction // the land, open PR or merge in flight: one at a time
	armed    armed         // M or D pressed once
	watching bool          // the watcher is being started

	events     <-chan struct{} // change signals from the watchers; nil: the tick is the only refresh
	debouncing bool            // a debounce wait is running: more events join its reload

	local    BuildInput       // the last load of this machine
	fleet    []*remoteMachine // the other machines, in the order of harlo's list
	listing  bool             // harlo's list is being read
	fleetErr string           // why the list cannot be read
	filter   string           // the machine whose cards show: "" all, thisMachine, or an id
	now      time.Time        // the time of the last load or read: cards age by it
	reopen   bool             // harlo on this machine was updated from here
	drafts   []*draft         // sends to other machines that did not succeed (yet), oldest first

	blinking bool // a blink tick is on its way: never more than one
	bright   bool // the blinking blocks are bright now, else half-lit
}

// newModel starts with its first load in flight (Init starts it).
func newModel(cfg Config, host string) model {
	return model{cfg: cfg, host: host, width: 80, height: 24, loading: true, listing: true}
}

func (m model) Init() tea.Cmd {
	cmds := []tea.Cmd{loadCmd(m.cfg, m.host), tickCmd(m.cfg), listCmd(), fleetTickCmd()}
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

// blinkEvery is how long the blinking blocks stay half-lit, and then bright.
const blinkEvery = time.Second

func blinkCmd() tea.Cmd {
	return tea.Tick(blinkEvery, func(time.Time) tea.Msg { return blinkMsg{} })
}

// blinks reports whether a card of the board blinks.
func (m model) blinks() bool {
	return slices.ContainsFunc(m.cols[:], func(cards []Card) bool {
		return slices.ContainsFunc(cards, func(c Card) bool { return c.View.Blinks })
	})
}

// loadCmd runs loadBoard in the background.
func loadCmd(cfg Config, host string) tea.Cmd {
	return func() tea.Msg { return loadBoard(cfg, host) }
}

// loadBoard reads this machine once and makes its cards.
func loadBoard(cfg Config, host string) loadedMsg {
	now := time.Now()
	s, _ := readSnapshot(cfg, now) // the error is among its Errors
	in := s.buildInput(now, host)
	return loadedMsg{input: in, cols: buildBoard(in, cfg), tasks: s.Tasks, pings: s.Pings, seen: s.Seen,
		errs: s.Errors, at: now, unwatched: s.unwatched()}
}

func watcherLive(cfg Config, live []LiveLead) bool {
	return slices.ContainsFunc(live, func(l LiveLead) bool { return l.Name == watcherName && l.Session == cfg.LeadsSession })
}

// waitsForWatcher: a task waits in pr, which only the watcher polls.
func waitsForWatcher(tasks []TaskInfo) bool {
	return slices.ContainsFunc(tasks, func(t TaskInfo) bool { return t.Row.Phase == "pr" })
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

// follow moves the selection to the card with this address, wherever it is now. A Done
// task on a folded date opens that date first (the open one folds).
func (m *model) follow(id string) bool {
	if date, ok := foldedDoneDate(m.done, m.cols[ColDone], id); ok {
		m.cols[ColDone], m.openDate = foldDone(m.done, date)
	}
	for col, cards := range m.cols {
		for i, c := range cards {
			if c.address() == id {
				m.col, m.sel[col] = col, i
				return true
			}
		}
	}
	return false
}

// bodyRows are the rows of the columns: all but the header, the rule, the footer and the machines' lines.
func (m model) bodyRows() int {
	rows := m.height - 3 - len(m.machineLines())
	if m.filterLine() != "" {
		rows--
	}
	return max(3, rows)
}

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
		for i, ping := range m.unseenAll() {
			mark := "  "
			if i == p.sel {
				mark = "▶ "
			}
			body = append(body, mark+ping.line())
		}
		return newBox(body, boxSpec{Left: "pings", Footer: "j/k choose · Enter jump to the task · esc close, all seen", Width: min(w, 100)})
	case popupSummary:
		footer := "o task.md · a artifacts · j/k scroll · esc close"
		if canDrop(p.card) {
			footer = "o task.md · a artifacts · D drop · j/k scroll · esc close"
		}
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
		if m.armed.address == p.card.address() {
			footer = m.confirmText()
		}
		return summaryBox(p.summary, footer, min(w, 100))
	case popupArtifacts:
		return artifactsBox(p, w)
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
		text := p.text
		if p.draft != nil {
			text += "\n\n" + strings.Join(p.draft.status(), "\n")
		}
		return textBox(text, boxSpec{Left: p.title, Footer: footer, Width: w})
	}
}

// popupView draws the open popup, scrolled.
func (m model) popupView(p *popup) string {
	switch p.kind {
	case popupNewTask:
		form := p.form
		if p.draft != nil {
			form.status, form.held = p.draft.status(), m.held(p.draft)
		}
		return form.view()
	case popupAnswer:
		form := p.answer
		if p.draft != nil {
			form.status, form.held = p.draft.status(), m.held(p.draft)
		}
		return form.view()
	case popupMachines:
		return m.machinesView(p)
	case popupPick:
		return m.pickView(p)
	}
	_, h := m.popupMax()
	box := m.popupBox(p)
	scroll := p.scroll
	if p.kind == popupPings || p.kind == popupArtifacts { // keep the selected line in view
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

// Update handles a message and keeps the blink timer running while a card blinks, whatever changed the
// cards. A blink only redraws: it reads nothing and starts nothing.
func (m model) Update(msg tea.Msg) (tea.Model, tea.Cmd) {
	var next tea.Model = m
	var cmd tea.Cmd
	if _, ok := msg.(blinkMsg); ok {
		m.blinking, m.bright = false, !m.bright && m.blinks()
		next = m
	} else {
		next, cmd = m.handle(msg)
	}
	after, ok := next.(model)
	if !ok || after.blinking || !after.blinks() {
		return next, cmd
	}
	after.blinking = true
	return after, tea.Batch(cmd, blinkCmd())
}

func (m model) handle(msg tea.Msg) (tea.Model, tea.Cmd) {
	if next, cmd, handled := m.updateFleet(msg); handled {
		return next, cmd
	}
	switch msg := msg.(type) {
	case remoteShowMsg:
		if m.formOpen() {
			return m, nil
		}
		return m.openShown(msg), nil
	case artifactsMsg:
		return m.openArtifacts(msg), nil
	case chatDoneMsg:
		return m.chatDone(msg)
	case ownDoneMsg:
		return m.ownDone(msg)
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
		return m.actionDone(msg)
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
		// A late success never closes a form for another machine, whose text it does not stand for.
		if p := m.popup; p != nil && p.draft == nil && p.form.target().id == "" && p.answer.machine == "" {
			m.popup = nil
		}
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
		if k.String() != m.armed.key { // any other key cancels an armed one
			m.armed = armed{}
		}
		if m.popup != nil {
			return m.popupKey(k.String())
		}
		return m.boardKey(k.String())
	}
	return m, nil
}

// actionDone shows what came of an action: in a popup, over an earlier result that esc goes back to, or on
// the footer while a form is open, whose typed text is never replaced.
func (m model) actionDone(msg actionDoneMsg) (model, tea.Cmd) {
	r := m.remote(msg.machine)
	if msg.machine == "" {
		m.running = runningAction{}
	} else if r != nil {
		r.running = runningAction{}
	}
	result := actionResult(msg)
	if m.formOpen() {
		said := msg.out
		if msg.machine != "" && msg.err != nil {
			said = result.text
		}
		task := msg.id
		if msg.machine != "" {
			task = msg.name + "/" + task
		}
		m.actErr = msg.action.name + " " + task + ": " + strings.Join(strings.Fields(said), " ")
	} else {
		if m.popup != nil && m.popup.result {
			result.from = m.popup
		}
		m.popup = result
	}
	switch {
	case msg.machine == "":
		return m.startLoad(true)
	case r == nil:
		return m, nil
	}
	return m.readNow(r)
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
	if sent == "" && c.Machine == "" {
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
	m.tasks, m.updated, m.local = msg.tasks, msg.at, msg.input
	m.tick(msg.at)
	m.pings, m.seen = msg.pings, msg.seen
	m.loadErr = strings.Join(msg.errs, "; ")
	if len(m.fleet) > 0 {
		m.rebuild()
	} else {
		m.setCards(msg.cols)
	}
	var ring tea.Cmd
	if len(m.pings) < m.rung { // the inbox was truncated: start counting again
		m.rung = 0
	}
	if shouldRing(len(m.pings), m.seen, m.rung) {
		m.rung = len(m.pings)
		ring = tea.Raw("\a")
	}
	m.openPings()
	return m, ring
}

// setCards shows these columns; the selection stays on its card.
func (m *model) setCards(cols [5][]Card) {
	selected := ""
	if c, ok := m.selected(); ok {
		selected = c.address()
	}
	m.cols = cols
	m.done = m.cols[ColDone]
	m.cols[ColDone], m.openDate = foldDone(m.done, m.openDate)
	m.clampSelection()
	if selected != "" {
		m.follow(selected)
	}
	if m.armed != (armed{}) && !m.stillArmed() {
		m.armed = armed{}
	}
	m.syncScroll()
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

// newTaskForm opens an empty new task form. With another machine on the list it has the machine field, on
// the machine chosen with m, else this one.
func (m model) newTaskForm() (model, tea.Cmd) {
	w, h := m.popupMax()
	var machines []formMachine
	at := 0
	if len(m.fleet) > 0 {
		machines = []formMachine{{name: m.host, repos: distinctRepos(m.tasks)}}
		for _, r := range m.fleet {
			if r.id == m.filter {
				at = len(machines)
			}
			machines = append(machines, formMachine{id: r.id, name: r.hc.Name, repos: distinctRepos(m.cardTasks(r.id))})
		}
	}
	form := newNewTask(distinctRepos(m.tasks), w, h)
	if machines == nil {
		m.popup = &popup{kind: popupNewTask, form: form}
		return m, form.path.Focus()
	}
	cmd := form.setMachines(machines, at)
	m.popup = &popup{kind: popupNewTask, form: form}
	return m, cmd
}

func (m model) updateForm(msg tea.Msg) (tea.Model, tea.Cmd) {
	p := *m.popup
	var cmd tea.Cmd
	var result newTaskResult
	if p.kind == popupAnswer {
		p.answer, cmd, result = p.answer.update(msg)
	} else {
		// A form that keeps its text makes room for another task.
		if k, ok := msg.(tea.KeyPressMsg); ok && k.String() == "ctrl+n" && p.draft != nil && m.held(p.draft) {
			m.closeDraft(p)
			return m.newTaskForm()
		}
		p.form.held = p.draft != nil && m.held(p.draft)
		p.form, cmd, result = p.form.update(msg)
	}
	switch result {
	case resultCancel:
		m.popup = nil
		m.closeDraft(p)
		return m, cmd
	case resultSubmit:
		m.popup = &p // stays open until it is known that it was sent
		return m.submit()
	}
	m.popup = &p
	return m, cmd
}

// submit sends what the open form holds, to this machine or to another one.
func (m model) submit() (tea.Model, tea.Cmd) {
	p := *m.popup
	to, req := p.form.target(), newRequest{Cwd: p.form.cwd, Text: p.form.text.Value()}
	if p.kind == popupAnswer {
		to = formMachine{id: p.answer.machine, name: p.answer.name}
		req = newRequest{ID: p.answer.id, Answer: true, Text: p.answer.text.Value()}
	}
	if to.id != "" {
		next, cmd, refused := m.sendRemote(to, req)
		if refused != "" {
			p.form.err, p.answer.err = refused, refused
			next.popup = &p
		} else {
			p = *next.popup
			p.form.err, p.answer.err = "", ""
			next.popup = &p
		}
		return next, cmd
	}
	if m.sending {
		return m, nil
	}
	if p.draft != nil { // it goes to this machine after all
		m.dropDraft(p.draft)
		p.draft = nil
		m.popup = &p
	}
	m.sending, m.actErr = true, ""
	return m, writeRequestCmd(m.cfg, req)
}

// closePopup closes the open popup. back: a popup opened from another one returns to it
// instead of the board.
func (m model) closePopup(back bool) model {
	p := m.popup
	m.popup = nil
	m.closeDraft(*p)
	if (p.kind == popupText || p.kind == popupArtifacts) && back {
		m.popup = p.from
	}
	return m
}

func (m model) popupKey(k string) (tea.Model, tea.Cmd) {
	switch m.popup.kind {
	case popupPings:
		return m.pingsKey(k)
	case popupMachines, popupPick:
		return m.listKey(k)
	case popupArtifacts:
		return m.artifactsKey(k)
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
	if p.card.Machine != "" {
		return m.remoteKey(k) // nothing below touches a file or a lead of this machine for it
	}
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
	case "M", "D":
		return m.startConfirmed(k, p.card)
	case "a":
		return m.askArtifacts(p.card, "")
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
	case "m", "u", "a":
		switch {
		case len(m.fleet) == 0: // with this machine alone there is nothing to choose or to fix
		case k == "m":
			return m.openMachines(), nil
		default:
			return m.onLineKey(k)
		}
	case "h", "left":
		m.col = max(0, m.col-1)
	case "l", "right":
		m.col = min(4, m.col+1)
	case "k", "up":
		m.sel[m.col] = max(0, m.sel[m.col]-1)
	case "j", "down":
		m.sel[m.col] = max(0, min(len(m.cols[m.col])-1, m.sel[m.col]+1))
	case "n":
		if d := m.findDraft(func(d *draft) bool { return d.task == "" }); d != nil {
			return m.restore(d), nil
		}
		return m.newTaskForm()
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
	case "M", "D":
		if c, ok := m.selected(); ok {
			return m.startConfirmed(k, c)
		}
	case "b":
		if c, ok := m.selected(); ok && c.Kind == cardTask {
			if preds := unfinishedPreds(c.Task.After, m.cardTasks(c.Machine)); c.Task.Row.Phase == "queued" && len(preds) > 0 {
				m.follow(address(c.Machine, preds[0]))
			} else if c.Task.BlockedBy != "" {
				m.follow(address(c.Machine, c.Task.BlockedBy))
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
	case c.Machine != "":
		return m.openRemote(c, attach)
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
		in.Columns[i], _, _ = columnLines(cardViews(m.cols[i]), columnOpts{Width: colw, Selected: sel, Bright: m.bright})
	}
	lines := layoutBoard(in).Lines
	if top := m.filterLine(); top != "" {
		lines = append([]string{cutEllipsis(top, m.width)}, lines...)
	}
	machines := m.machineLines()
	for len(lines) < m.height-1-len(machines) { // the footer sits on the last row
		lines = append(lines, "")
	}
	for _, l := range machines {
		lines = append(lines, l.view(m.width))
	}
	return strings.Join(append(lines, m.footer()), "\n")
}

func (m model) footer() string {
	switch {
	case m.armed != (armed{}):
		return errStyle.Render(cutRunes(m.confirmText(), m.width))
	case m.actErr != "":
		return errStyle.Render(quoteLine(m.actErr, m.width))
	case len(m.runningLines()) > 0:
		return dimStyle.Render(cutRunes(strings.Join(m.runningLines(), " · "), m.width))
	case m.loadErr != "":
		return errStyle.Render(quoteLine(m.loadErr, m.width))
	case m.fleetErr != "":
		return errStyle.Render(quoteLine(m.fleetErr, m.width))
	case m.reopen:
		return errStyle.Render(cutRunes("harlo on this machine was updated: press q and open the board again", m.width))
	}
	hint := "h/l column · j/k card · Enter open · i summary · n new task · L land · P open PR · M merge · D drop · b blocker · q quit"
	if len(m.fleet) > 0 {
		// early in the line, which a narrow terminal cuts
		hint = strings.Replace(hint, "n new task", "n new task · m machines", 1)
	}
	if unseen := len(m.unseenAll()); unseen > 0 {
		hint += fmt.Sprintf(" · %d unseen pings", unseen)
	}
	if !m.updated.IsZero() {
		hint += " · updated " + m.updated.Format("15:04:05")
	}
	return dimStyle.Render(cutRunes(hint, m.width))
}

// runningLines say what runs, on this machine first.
func (m model) runningLines() []string {
	var out []string
	if m.running.id != "" {
		out = append(out, m.running.action.running+" "+m.running.id+"…")
	}
	for _, r := range m.fleet {
		if r.running.id != "" {
			out = append(out, r.running.action.running+" "+r.hc.Name+"/"+r.running.id+"…")
		}
	}
	return out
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
