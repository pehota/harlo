package main

import (
	"bytes"
	"context"
	"errors"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
)

// The actions the board starts run longer than an hc call: a land is a rebase and a worktree
// removal, open PR adds GitHub calls, a merge adds the merge itself, a fetch and the cleanup, a drop
// stops the lead and runs the cleanup.
var (
	landTimeout   = 2 * time.Minute
	openPRTimeout = 5 * time.Minute
	mergeTimeout  = 10 * time.Minute
	dropTimeout   = 5 * time.Minute
)

// action is one script of skills/delegate run for a task.
type action struct {
	script  string
	command []string // arguments before the task id
	words   []string // the harlo command that runs it
	name    string   // in errors and titles of a failure
	running string   // the footer while it runs
	success string   // the title of its result
	timeout *time.Duration
}

var (
	landAction   = action{script: "land.sh", words: []string{"task", "land"}, name: "land", running: "landing", success: "landed", timeout: &landTimeout}
	openPRAction = action{script: "pr.sh", command: []string{"open"}, words: []string{"pr", "open"}, name: "open PR", running: "opening PR for", success: "opening PR", timeout: &openPRTimeout}
	mergeAction  = action{script: "pr.sh", command: []string{"merge"}, words: []string{"pr", "merge"}, name: "merge", running: "merging", success: "merged", timeout: &mergeTimeout}
	dropAction   = action{script: "drop.sh", words: []string{"task", "drop"}, name: "drop", running: "dropping", success: "dropped", timeout: &dropTimeout}
)

// runningAction is the action in flight; a zero id means none.
type runningAction struct {
	action action
	id     string
}

// actionDoneMsg is the end of an action for one task: its stdout and stderr together, and the exit error.
// machine and name are those of the other machine it ran on, "" for this one.
type actionDoneMsg struct {
	action        action
	id, out       string
	machine, name string
	err           error
}

// canLand reports whether L applies to a card: a build task land.sh can start or resume. land.sh
// itself still decides (dirty main, conflict, open PR) and sets the Status.
func canLand(c Card) bool {
	if c.Kind != cardTask || c.Task.Row.Type != "build" {
		return false
	}
	switch c.Task.Row.Phase {
	case "done", "landing", "landed":
		return true
	}
	return false
}

// canOpenPR reports whether P applies: a done build that waits for delivery, or one that was stopped
// or paused by a round cap while its pull request was open, which P resumes.
func canOpenPR(c Card) bool {
	row := c.Task.Row
	return c.Kind == cardTask && row.Type == "build" && (waitsForLanding(row.Phase, row.Type, row.Now) || resumesPR(row.Phase, row.Now, c.Task.PR != ""))
}

// canMerge reports whether M applies: the watcher found the PR ready. pr.sh merge checks again.
func canMerge(c Card) bool {
	return c.Kind == cardTask && c.Task.Row.Phase == "pr" && readyToMerge(c.Task.Row.Now)
}

// canDrop reports whether D applies: a task that is not on main already and has no pull request.
// drop.sh checks again.
func canDrop(c Card) bool {
	return c.Kind == cardTask && dropRefusal(c) == ""
}

// dropRefusal says why D does not apply to a task card, "" when it does.
func dropRefusal(c Card) string {
	switch c.Task.Row.Phase {
	case "landing", "landed":
		return c.ID + " is on main already: revert it there"
	}
	if c.Task.Row.Phase == "pr" || c.Task.PR != "" || c.Task.PRRound != "" {
		return "close the pull request of " + c.ID + " first"
	}
	return ""
}

// runAction runs the action's script for a task, with env on top of the usual one, and returns its
// combined output.
func runAction(cfg Config, a action, id string, env ...string) (string, error) {
	dir, err := skillsDir()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), *a.timeout)
	defer cancel()
	args := append([]string{filepath.Join(dir, a.script)}, a.command...)
	cmd := exec.CommandContext(ctx, "bash", append(args, id)...)
	cmd.Env = append(skillEnv(cfg), env...)
	cmd.WaitDelay = cmdWaitDelay
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	err = cmd.Run()
	return strings.TrimSpace(out.String()), err
}

// actionCmd runs an action in the background; its actionDoneMsg opens the result popup.
func actionCmd(cfg Config, a action, id string) tea.Cmd {
	return func() tea.Msg {
		out, err := runAction(cfg, a, id)
		return actionDoneMsg{action: a, id: id, out: out, err: err}
	}
}

// actionThereCmd runs an action on another machine, or follows the run of it that is there already. The
// board never takes the terminal for it, and closing the board leaves the run going.
func actionThereCmd(m hcMachine, a action, id string) tea.Cmd {
	return func() tea.Msg {
		out, err := runThere(m.Name, a, id)
		return actionDoneMsg{action: a, id: id, machine: m.ID, name: m.Name, out: out, err: err}
	}
}

// runningOn is the action in flight on the machine of a card: one at a time on each machine.
func (m model) runningOn(c Card) runningAction {
	if c.Machine == "" {
		return m.running
	}
	if r := m.remote(c.Machine); r != nil {
		return r.running
	}
	return runningAction{}
}

// label is how the board names the task of an address to the user: a task of another machine by its
// machine's name.
func (m model) label(address string) string {
	for _, r := range m.fleet {
		if id, ok := strings.CutPrefix(address, r.id+"/"); ok {
			return r.hc.Name + "/" + id
		}
	}
	return address
}

// start runs an action unless one is running on the card's machine already: L, P, M and D share this guard.
func (m model) start(a action, c Card) (tea.Model, tea.Cmd) {
	var there *remoteMachine
	if c.Machine != "" {
		r, why := m.reachable(c)
		if r == nil {
			m.actErr = why
			return m, nil
		}
		there = r
	}
	if running := m.runningOn(c); running.id != "" {
		m.actErr = running.action.running + " " + m.label(address(c.Machine, running.id)) + " already running"
		return m, nil
	}
	m.actErr = ""
	if there != nil {
		there.running = runningAction{action: a, id: c.ID}
		return m, actionThereCmd(there.hc, a, c.ID)
	}
	m.running = runningAction{action: a, id: c.ID}
	return m, actionCmd(m.cfg, a, c.ID)
}

// startOpenPR handles P on a card.
func (m model) startOpenPR(c Card) (tea.Model, tea.Cmd) {
	if !canOpenPR(c) {
		m.actErr = "P: " + c.ID + " is not a done build"
		return m, nil
	}
	return m.start(openPRAction, c)
}

// confirmKey is a key whose first press only arms it on a card; the second press on the same card
// runs its action.
type confirmKey struct {
	action  action
	applies func(Card) bool
	refusal func(Card) string // the footer hint on a card it does not apply to
	ask     func(task string) string
	pause   time.Duration // a press that comes sooner after the last one is the same held key
}

// landPause is longer than a held key waits before it repeats (up to about half a second by default).
// Most terminals do not tell a repeat from a press, so time has to.
const landPause = time.Second

// confirmKeys: a land changes local main, a merge deploys, and a drop removes a checkout. L is what l, a key
// one holds to move, sends with Caps Lock on, so only L has a pause.
var confirmKeys = map[string]confirmKey{
	"L": {
		action:  landAction,
		applies: canLand,
		refusal: func(c Card) string { return c.ID + " is not a done build" },
		ask: func(task string) string {
			return "wait 1s, then press L again to land " + task + " (local main, no push)"
		},
		pause: landPause,
	},
	"M": {
		action:  mergeAction,
		applies: canMerge,
		refusal: func(c Card) string { return c.ID + " is not ready to merge" },
		ask:     func(task string) string { return "press M again to merge " + task + " (this deploys)" },
	},
	"D": {
		action:  dropAction,
		applies: canDrop,
		refusal: func(c Card) string {
			if c.Kind != cardTask {
				return c.ID + " is not a task"
			}
			return dropRefusal(c)
		},
		ask: func(task string) string {
			return "press D again to drop " + task + " (stops it, keeps the branch)"
		},
	},
}

// armed is the key a first press armed and the address of its card; the next key decides.
type armed struct{ key, address string }

// startConfirmed handles L, M and D on a card.
func (m model) startConfirmed(key string, c Card) (tea.Model, tea.Cmd) {
	k := confirmKeys[key]
	before, sinceLast := m.armed, time.Since(m.pressed)
	m.armed, m.pressed = armed{}, time.Now()
	if !k.applies(c) {
		m.actErr = key + ": " + k.refusal(c)
		return m, nil
	}
	if c.Machine != "" {
		if r, why := m.reachable(c); r == nil {
			m.actErr = why
			return m, nil
		}
	}
	now := armed{key, c.address()}
	if (before != now || sinceLast < k.pause) && m.runningOn(c).id == "" {
		m.armed = now
		return m, nil
	}
	return m.start(k.action, c)
}

// confirmText is what an armed key says.
func (m model) confirmText() string {
	return confirmKeys[m.armed.key].ask(m.label(m.armed.address))
}

// stillArmed reports whether the armed card is on the board, its key still applies to it, and
// something can be done on its machine.
func (m model) stillArmed() bool {
	applies := confirmKeys[m.armed.key].applies
	for _, col := range m.cols {
		for _, c := range col {
			if c.address() == m.armed.address {
				if c.Machine == "" {
					return applies(c)
				}
				r, _ := m.reachable(c)
				return r != nil && applies(c)
			}
		}
	}
	return false
}

// actionResult is the text popup of a finished action: its output, or the output as an error. For another
// machine it says whether the action ran there, may have, or did not start.
func actionResult(msg actionDoneMsg) *popup {
	on := ""
	if msg.machine != "" {
		on = " · " + msg.name
	}
	if msg.err == nil {
		return &popup{kind: popupText, result: true, title: msg.id + " · " + msg.action.success + on, text: msg.out}
	}
	end, text := " failed", msg.action.name+" failed: "+msg.err.Error()
	var remote *remoteError
	var there *thereError
	switch {
	case msg.machine == "":
	case errors.As(msg.err, &there):
		text = msg.action.name + " failed: " + causeThere(msg.err)
	case errors.As(msg.err, &remote) && remote.Kind == mayHaveRun:
		end, text = " not confirmed", msg.action.name+" may have run on "+msg.name+": "+causeThere(msg.err)
	default:
		end, text = " not started", "nothing was sent: "+causeThere(msg.err)
	}
	if msg.out != "" {
		text += "\n\n" + msg.out
	}
	return &popup{kind: popupText, result: true, title: msg.id + " · " + msg.action.name + end + on, text: text}
}
