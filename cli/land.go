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

// The deliveries the board starts run longer than an hc call: a land is a rebase and a worktree
// removal, open PR adds GitHub calls, a merge adds the merge itself, a fetch and the cleanup.
var (
	landTimeout   = 2 * time.Minute
	openPRTimeout = 5 * time.Minute
	mergeTimeout  = 10 * time.Minute
)

// action is one delivery script of skills/delegate run for a task.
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
	landAction   = action{script: "land.sh", words: []string{"land"}, name: "land", running: "landing", success: "landed", timeout: &landTimeout}
	openPRAction = action{script: "pr.sh", command: []string{"open"}, words: []string{"pr", "open"}, name: "open PR", running: "opening PR for", success: "opening PR", timeout: &openPRTimeout}
	mergeAction  = action{script: "pr.sh", command: []string{"merge"}, words: []string{"pr", "merge"}, name: "merge", running: "merging", success: "merged", timeout: &mergeTimeout}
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

// start runs an action unless one is running on the card's machine already: L, P and M share this guard.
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

// startLand handles L on a card: land.sh for an eligible one, else a footer hint.
func (m model) startLand(c Card) (tea.Model, tea.Cmd) {
	if !canLand(c) {
		m.actErr = "L: " + c.ID + " is not a done build"
		return m, nil
	}
	return m.start(landAction, c)
}

// startOpenPR handles P on a card.
func (m model) startOpenPR(c Card) (tea.Model, tea.Cmd) {
	if !canOpenPR(c) {
		m.actErr = "P: " + c.ID + " is not a done build"
		return m, nil
	}
	return m.start(openPRAction, c)
}

// startMerge handles M on a card. A merge deploys, so the first M only arms it and the second M on
// the same card runs it.
func (m model) startMerge(c Card) (tea.Model, tea.Cmd) {
	armed := m.confirmMerge
	m.confirmMerge = ""
	if !canMerge(c) {
		m.actErr = "M: " + c.ID + " is not ready to merge"
		return m, nil
	}
	if c.Machine != "" {
		if r, why := m.reachable(c); r == nil {
			m.actErr = why
			return m, nil
		}
	}
	if armed != c.address() && m.runningOn(c).id == "" {
		m.confirmMerge = c.address()
		return m, nil
	}
	return m.start(mergeAction, c)
}

// confirmText is what an armed merge says.
func confirmText(task string) string { return "press M again to merge " + task + " (this deploys)" }

// stillMergeable reports whether the card of an address is on the board, ready to merge, on a machine
// where something can be done.
func (m model) stillMergeable(address string) bool {
	for _, col := range m.cols {
		for _, c := range col {
			if c.address() == address {
				if c.Machine == "" {
					return canMerge(c)
				}
				r, _ := m.reachable(c)
				return r != nil && canMerge(c)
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
