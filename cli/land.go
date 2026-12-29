package main

import (
	"bytes"
	"context"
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
type actionDoneMsg struct {
	action  action
	id, out string
	err     error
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

// start runs an action unless one is running already: L, P and M share this guard.
func (m model) start(a action, id string) (tea.Model, tea.Cmd) {
	if m.running.id != "" {
		m.actErr = m.running.action.running + " " + m.running.id + " already running"
		return m, nil
	}
	m.actErr, m.running = "", runningAction{action: a, id: id}
	return m, actionCmd(m.cfg, a, id)
}

// startLand handles L on a card: land.sh for an eligible one, else a footer hint.
func (m model) startLand(c Card) (tea.Model, tea.Cmd) {
	if !canLand(c) {
		m.actErr = "L: " + c.ID + " is not a done build"
		return m, nil
	}
	return m.start(landAction, c.ID)
}

// startOpenPR handles P on a card.
func (m model) startOpenPR(c Card) (tea.Model, tea.Cmd) {
	if !canOpenPR(c) {
		m.actErr = "P: " + c.ID + " is not a done build"
		return m, nil
	}
	return m.start(openPRAction, c.ID)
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
	if armed != c.ID && m.running.id == "" {
		m.confirmMerge = c.ID
		return m, nil
	}
	return m.start(mergeAction, c.ID)
}

// confirmText is what an armed merge says.
func confirmText(id string) string { return "press M again to merge " + id + " (this deploys)" }

// stillMergeable reports whether the card of id is on the board and ready to merge.
func (m model) stillMergeable(id string) bool {
	for _, col := range m.cols {
		for _, c := range col {
			if c.address() == id {
				return canMerge(c)
			}
		}
	}
	return false
}

// actionResult is the text popup of a finished action: its output, or the output as an error.
func actionResult(msg actionDoneMsg) *popup {
	if msg.err == nil {
		return &popup{kind: popupText, title: msg.id + " · " + msg.action.success, text: msg.out}
	}
	text := msg.action.name + " failed: " + msg.err.Error()
	if msg.out != "" {
		text += "\n\n" + msg.out
	}
	return &popup{kind: popupText, title: msg.id + " · " + msg.action.name + " failed", text: text}
}
