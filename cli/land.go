package main

import (
	"bytes"
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
)

// landTimeout bounds one land.sh run: a rebase and a worktree removal take longer than an hc call.
var landTimeout = 2 * time.Minute

// landDoneMsg is the end of land.sh for one task: its stdout and stderr together, and the exit error.
type landDoneMsg struct {
	id, out string
	err     error
}

// canLand reports whether L applies to a card: a build task land.sh can start or resume. land.sh
// itself still decides (dirty main, conflict) and sets the Status.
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

// runLand runs land.sh <id> with the board's directories and returns its combined output.
func runLand(cfg Config, id string) (string, error) {
	dir, err := skillsDir()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), landTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", filepath.Join(dir, "land.sh"), id)
	cmd.Env = append(os.Environ(), "DELEGATIONS_DIR="+cfg.DelegationsDir)
	cmd.WaitDelay = cmdWaitDelay
	var out bytes.Buffer
	cmd.Stdout, cmd.Stderr = &out, &out
	err = cmd.Run()
	return strings.TrimSpace(out.String()), err
}

// landCmd runs land.sh in the background; its landDoneMsg opens the result popup.
func landCmd(cfg Config, id string) tea.Cmd {
	return func() tea.Msg {
		out, err := runLand(cfg, id)
		return landDoneMsg{id: id, out: out, err: err}
	}
}

// startLand handles L on a card: land.sh for an eligible one, else a footer hint.
func (m model) startLand(c Card) (tea.Model, tea.Cmd) {
	if !canLand(c) {
		m.actErr = "L: " + c.ID + " is not a done build"
		return m, nil
	}
	if m.landing != "" {
		m.actErr = "landing " + m.landing + " already running"
		return m, nil
	}
	m.actErr, m.landing = "", c.ID
	return m, landCmd(m.cfg, c.ID)
}

// landResult is the text popup of a finished land.sh: its output, or the output as an error.
func landResult(msg landDoneMsg) *popup {
	if msg.err == nil {
		return &popup{kind: popupText, title: msg.id + " · landed", text: msg.out}
	}
	text := "land failed: " + msg.err.Error()
	if msg.out != "" {
		text += "\n\n" + msg.out
	}
	return &popup{kind: popupText, title: msg.id + " · land failed", text: text}
}
