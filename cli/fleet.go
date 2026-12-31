// The other machines of the board: harlo's list, one read of each, and what the board keeps of them in
// memory (docs/delegation/machines.md §3). With no machine on the list nothing here reaches anywhere.
package main

import (
	"encoding/json"
	"errors"
	"slices"
	"strconv"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
)

var (
	// fleetEvery is how often the list is read again, and with it each machine.
	fleetEvery = 15 * time.Second
	// watchRetry is how long a failed start of the watcher there waits before the next one.
	watchRetry = 5 * time.Minute
)

type connState int

const (
	connOK connState = iota
	connReconnecting
	connOffline
)

// remoteMachine is what the board holds of one other machine, in memory only.
type remoteMachine struct {
	id    string
	hc    hcMachine // as last listed; the id as its name while it was never listed
	known bool      // the connections still know it

	conn    connState
	offline string      // offline: why, as hc or a failed read named it
	missing failureKind // harlo there: notInstalled, notBuilt or tooOld
	failure string      // the last read failed for another cause than the connection
	other   bool        // the reports do not fit (incompatible)
	version versionInfo // of the harlo there; zero when not known
	snap    *snapshot   // the last known one; nil when there are no cards

	claude      loginState
	claudeAsked bool

	loading, again bool // a read runs; an action asked for one more
	watching       bool
	watchFailed    string
	watchAfter     time.Time

	leftOpen []string // names of chat terminals there that could not be removed
	removing bool     // a try to remove one runs

	rung, dismissed int // pings the bell rang for, and those the popup was closed on

	running runningAction           // the land, open PR or merge there that the board waits for
	sent    map[string]followUpSent // by task: answers and retries that arrived and no read shows yet
}

// actionsOff: what is shown of the machine is not current, so nothing is done there.
func (r *remoteMachine) actionsOff() bool { return !r.known || r.conn != connOK || r.failure != "" }

// ---- messages -----------------------------------------------------------------

type fleetTickMsg time.Time

// fleetMsg is one read of harlo's list, with what hc says of its machines.
type fleetMsg struct {
	ids      []string
	machines []hcMachine
	err      error
	at       time.Time
}

// remoteReadMsg is one `harlo task ls` of another machine. version is what the harlo there said, when it did.
type remoteReadMsg struct {
	id      string
	version versionInfo
	snap    snapshot
	err     error
	started time.Time // when the read began: what was sent before it is in it, if it arrived
	at      time.Time
}

type claudeMsg struct {
	id    string
	state loginState
}

type watchedMsg struct {
	id  string
	err error
	at  time.Time
}

// removedMsg is one try to remove a chat terminal that was left on a machine.
type removedMsg struct {
	id, name string
	err      error
}

// pingsMarkedMsg is the answer to marking the pings of a machine seen.
type pingsMarkedMsg struct {
	id   string
	seen int
	err  error
}

// ---- commands -------------------------------------------------------------------

func fleetTickCmd() tea.Cmd {
	return tea.Tick(fleetEvery, func(t time.Time) tea.Msg { return fleetTickMsg(t) })
}

// listCmd reads harlo's list; only a list with a machine on it asks hc.
func listCmd() tea.Cmd {
	return func() tea.Msg {
		msg := fleetMsg{at: time.Now()}
		if msg.ids, msg.err = readMachineList(); msg.err == nil && len(msg.ids) > 0 {
			msg.machines, msg.err = listMachines()
		}
		return msg
	}
}

// readRemoteCmd reads one machine. A harlo too old for `task ls` is asked for its version alone.
func readRemoteCmd(m hcMachine) tea.Cmd {
	return func() tea.Msg {
		msg := remoteReadMsg{id: m.ID, started: time.Now()}
		out, err := askThere(m, "task", "ls")
		if err == nil {
			msg.version, msg.snap, err = decodeLs(out)
		} else if isKind(err, tooOld) {
			if res, verr := runHarlo(m, []string{"version", "--json"}, readTimeout); verr == nil && res.Code == 0 {
				json.Unmarshal(res.Stdout, &msg.version) // unread: the version stays unknown
			}
		}
		msg.err, msg.at = err, time.Now()
		return msg
	}
}

func claudeCmd(m hcMachine) tea.Cmd {
	return func() tea.Msg {
		state, _ := claudeState(m) // unknown shows no line; asked again when the machine is readable again
		return claudeMsg{id: m.ID, state: state}
	}
}

func startWatcherCmd(m hcMachine) tea.Cmd {
	return func() tea.Msg {
		_, err := askThere(m, "watcher", "start")
		return watchedMsg{id: m.ID, err: err, at: time.Now()}
	}
}

func markRemoteCmd(m hcMachine, count int) tea.Cmd {
	return func() tea.Msg {
		msg := pingsMarkedMsg{id: m.ID}
		out, err := askThere(m, "pings", "seen", strconv.Itoa(count))
		if err == nil {
			var r seenReport
			err = json.Unmarshal(out, &r)
			msg.seen = r.Seen
		}
		msg.err = err
		return msg
	}
}

func removeChatCmd(m hcMachine, name string) tea.Cmd {
	return func() tea.Msg {
		return removedMsg{id: m.ID, name: name, err: removeThere(m.Name + "/" + name)}
	}
}

// causeThere is why something on another machine failed, in words that name nothing hidden.
func causeThere(err error) string {
	var remote *remoteError
	var failed *thereError
	switch {
	case errors.As(err, &remote) && remote.Cause != "":
		return plain(remote.Cause)
	case errors.As(err, &failed):
		return strings.ReplaceAll(plain(failed.Cause), "on this machine", "there")
	}
	return plain(err.Error())
}

// ---- state ----------------------------------------------------------------------

func (m model) remote(id string) *remoteMachine {
	for _, r := range m.fleet {
		if r.id == id {
			return r
		}
	}
	return nil
}

// readNow reads a machine at once; during a running read it queues one more.
func (m model) readNow(r *remoteMachine) (model, tea.Cmd) {
	if !r.known {
		return m, nil
	}
	if r.loading {
		r.again = true
		return m, nil
	}
	r.loading = true
	return m, readRemoteCmd(r.hc)
}

// applyList takes over the list: machines that left it go, each known one without a running read is read.
func (m model) applyList(msg fleetMsg) (model, tea.Cmd) {
	m.listing = false
	m.tick(msg.at)
	had := len(m.fleet) > 0
	if msg.ids == nil && msg.err != nil { // the list itself cannot be read: what is held stays
		m.fleetErr = msg.err.Error()
		return m, nil
	}
	m.fleetErr = ""
	var fleet []*remoteMachine
	var cmds []tea.Cmd
	for _, id := range msg.ids {
		r := m.remote(id)
		if r == nil {
			r = &remoteMachine{id: id, hc: hcMachine{ID: id, Name: id}, known: true}
		}
		fleet = append(fleet, r)
		if msg.err != nil {
			r.failure = plain(msg.err.Error())
			continue
		}
		i := slices.IndexFunc(msg.machines, func(k hcMachine) bool { return k.ID == id })
		if r.known = i >= 0; !r.known {
			r.snap = nil
			continue
		}
		r.hc = msg.machines[i]
		r.applyState()
		if !r.loading {
			r.loading = true
			cmds = append(cmds, readRemoteCmd(r.hc))
		}
	}
	m.fleet = fleet
	if m.filter != "" && m.filter != thisMachine && m.remote(m.filter) == nil || len(fleet) == 0 {
		m.filter = ""
	}
	if had || len(fleet) > 0 { // with this machine alone its own loads are all the board shows
		m.rebuild()
	}
	return m, tea.Batch(cmds...)
}

// applyState takes over what hc says of the connection. An offline machine stays so until harlo
// there answers.
func (r *remoteMachine) applyState() {
	switch r.hc.State {
	case "unreachable", "needs_login", "needs_update":
		r.goOffline(r.hc.State)
	case "connecting":
		if r.conn == connOK {
			r.conn = connReconnecting
		}
	}
}

func (r *remoteMachine) goOffline(why string) {
	r.conn, r.offline, r.claudeAsked = connOffline, why, false
}

// applyRead takes over one read of a machine (machines.md §3, Refresh).
func (r *remoteMachine) applyRead(msg remoteReadMsg) {
	var remote *remoteError
	errors.As(msg.err, &remote)
	kind, code := failureKind(""), ""
	if remote != nil {
		kind, code = remote.Kind, remote.Code
	}
	switch {
	case msg.err == nil:
		r.answered(msg.version)
		s := msg.snap
		r.snap = &s
	case errors.Is(msg.err, errIncompatible) || kind == notBuilt:
		r.answered(msg.version)
		r.missing, r.other, r.snap = kind, true, nil
	case kind == notInstalled:
		r.answered(versionInfo{})
		r.missing, r.snap = notInstalled, nil
		r.goOffline(string(notInstalled))
	case kind == needsUpdate:
		r.failure = ""
		r.goOffline("needs_update")
	case code == "unreachable" || code == "needs_login":
		r.failure = ""
		r.goOffline(code)
	case code == "unavailable" && (r.hc.State == "connected" || r.hc.State == "connecting"):
		r.failure = ""
		if r.conn != connOffline {
			r.conn = connReconnecting
		}
	case remote == nil: // harlo there answered, with a failure or a report that cannot be read
		r.answered(msg.version)
		r.failure = causeThere(msg.err)
	default:
		r.failure = causeThere(msg.err)
		if r.conn == connReconnecting && r.hc.State == "connected" {
			r.conn = connOK
		}
	}
}

// answered: harlo there said something, so the connection works.
func (r *remoteMachine) answered(v versionInfo) {
	r.conn, r.offline, r.failure, r.missing, r.other, r.version = connOK, "", "", "", false, v
}

// afterRead starts what a fresh read calls for: a queued read, the Claude check, the watcher there and the
// removal of a chat terminal left there.
func (m model) afterRead(r *remoteMachine, at time.Time) (model, []tea.Cmd) {
	var cmds []tea.Cmd
	readable := !r.actionsOff() && r.snap != nil
	if readable && !r.claudeAsked {
		r.claudeAsked = true
		cmds = append(cmds, claudeCmd(r.hc))
	}
	if readable && r.snap.WatcherLive != nil {
		switch {
		case *r.snap.WatcherLive || !needsWatcherThere(r.snap.Tasks):
			r.watchFailed, r.watchAfter = "", time.Time{}
		case !r.watching && !at.Before(r.watchAfter):
			r.watching = true
			cmds = append(cmds, startWatcherCmd(r.hc))
		}
	}
	if readable && len(r.leftOpen) > 0 && !r.removing {
		r.removing = true
		cmds = append(cmds, removeChatCmd(r.hc, r.leftOpen[0]))
	}
	if r.again {
		r.again = false
		var load tea.Cmd
		m, load = m.readNow(r)
		cmds = append(cmds, load)
	}
	return m, cmds
}

// needsWatcherThere: on another machine a queued task waits for the watcher too (machines.md §3).
func needsWatcherThere(tasks []TaskInfo) bool {
	return slices.ContainsFunc(tasks, func(t TaskInfo) bool { return t.Row.Phase == "pr" || t.Row.Phase == "queued" })
}

// updateFleet handles the messages of the other machines; ok is false for any other one.
func (m model) updateFleet(msg tea.Msg) (model, tea.Cmd, bool) {
	switch msg := msg.(type) {
	case fleetTickMsg:
		m.tick(time.Time(msg))
		if len(m.fleet) > 0 {
			m.rebuild()
		}
		if m.listing {
			return m, fleetTickCmd(), true
		}
		m.listing = true
		return m, tea.Batch(listCmd(), fleetTickCmd()), true
	case fleetMsg:
		m, cmd := m.applyList(msg)
		return m, cmd, true
	case remoteReadMsg:
		r := m.remote(msg.id)
		if r == nil {
			return m, nil, true // it left the list meanwhile
		}
		m.tick(msg.at)
		r.loading = false
		r.applyRead(msg)
		m, cmds := m.afterRead(r, msg.at)
		if msg.err == nil && r.snap != nil {
			m.readSince(r, msg.started)
		}
		m.rebuild()
		if ring := m.ringFor(r); ring != nil {
			cmds = append(cmds, ring)
		}
		m.openPings()
		return m, tea.Batch(cmds...), true
	case sentMsg:
		m, cmd := m.sentThere(msg)
		return m, cmd, true
	case actedMsg:
		m, cmd := m.actedThere(msg)
		return m, cmd, true
	case claudeMsg:
		if r := m.remote(msg.id); r != nil {
			r.claude = msg.state
			m.syncScroll()
		}
		return m, nil, true
	case watchedMsg:
		r := m.remote(msg.id)
		if r == nil {
			return m, nil, true
		}
		r.watching = false
		if msg.err != nil {
			r.watchFailed = strings.TrimPrefix(causeThere(msg.err), "cannot start the watcher: ")
			r.watchAfter = msg.at.Add(watchRetry)
			m.syncScroll()
			return m, nil, true
		}
		r.watchFailed = ""
		m, cmd := m.readNow(r)
		return m, cmd, true
	case removedMsg:
		r := m.remote(msg.id)
		if r == nil {
			return m, nil, true
		}
		r.removing = false
		r.leftOpen = slices.DeleteFunc(r.leftOpen, func(name string) bool { return name == msg.name })
		if msg.err != nil {
			r.leftOpen = append(r.leftOpen, msg.name) // behind the others, for a later read
		}
		return m, nil, true
	case pingsMarkedMsg:
		r := m.remote(msg.id)
		if r == nil {
			return m, nil, true
		}
		if msg.err != nil {
			m.actErr = "cannot mark the pings seen on " + r.hc.Name + ": " + causeThere(msg.err)
			return m, nil, true
		}
		if r.snap != nil {
			r.snap.Seen = msg.seen
		}
		m, cmd := m.readNow(r)
		return m, cmd, true
	}
	return m, nil, false
}

// ---- cards ----------------------------------------------------------------------

// tick moves the board's clock, by which the cards of other machines age between reads.
func (m *model) tick(at time.Time) {
	if at.After(m.now) {
		m.now = at
	}
}

// thisMachine is the filter that shows this machine's cards alone; "" shows all.
const thisMachine = "."

// shows reports whether the filter shows the cards of a machine, "" being this one.
func (m model) shows(machine string) bool {
	return m.filter == "" || m.filter == machine || m.filter == thisMachine && machine == ""
}

// input is what the cards of one other machine are made from.
func (m model) input(r *remoteMachine) BuildInput {
	in := r.snap.buildInput(m.now, r.hc.Name)
	in.Machine, in.Conn, in.Outdated = r.id, r.conn, r.actionsOff()
	in.Tasks = slices.Clone(in.Tasks)
	for i := range in.Tasks {
		in.Tasks[i].Row.Next = fixThere(in.Tasks[i].Row.Next, in.Tasks[i].Row.ID, r.hc.Name)
	}
	in.Requests = r.pending(in.Requests)
	return in
}

// fixThere words a fix the user must run for the machine that holds the task. The trust question and the
// push after a land have a harlo command that runs from here.
func fixThere(text, id, machine string) string {
	switch {
	case strings.HasPrefix(text, "run: ") && strings.Contains(text, "launch-checks.sh accept "):
		return "run: harlo task trust " + id + " --machine " + machine
	case strings.HasPrefix(text, "git -C ") && strings.HasSuffix(text, " push"):
		return "harlo task push " + id + " --machine " + machine
	}
	if command, ok := strings.CutPrefix(text, "run: "); ok {
		return "on " + machine + ": " + command
	}
	return strings.ReplaceAll(text, "finish with ", "finish on "+machine+" with ")
}

// rebuild makes the columns again from what is held of every machine that shows.
func (m *model) rebuild() {
	var inputs []BuildInput
	if m.shows("") {
		local := m.local
		local.Now = m.now
		inputs = append(inputs, local)
	}
	for _, r := range m.fleet {
		if r.snap != nil && m.shows(r.id) {
			inputs = append(inputs, m.input(r))
		}
	}
	m.setCards(buildFleet(inputs, m.cfg))
}

// cardTasks are the tasks of one machine, "" being this one.
func (m model) cardTasks(machine string) []TaskInfo {
	if machine == "" {
		return m.tasks
	}
	if r := m.remote(machine); r != nil && r.snap != nil {
		return r.snap.Tasks
	}
	return nil
}
