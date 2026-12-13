package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"strings"
	"time"
)

// hcTerminal is one entry of `hc ls --json`.
type hcTerminal struct {
	Name    string          `json:"name"`
	State   string          `json:"state"`
	Status  json.RawMessage `json:"status"`
	Machine string          `json:"machine"`
}

type hcList struct {
	Terminals []hcTerminal `json:"terminals"`
}

// cmdTimeout bounds every hc and bash call the board makes; a var so tests can shorten it.
var cmdTimeout = 20 * time.Second

// cmdWaitDelay is how long after a kill a call waits for its output pipes to close.
const cmdWaitDelay = 2 * time.Second

// hcCommand builds an hc call in one hc session.
func hcCommand(session string, args ...string) *exec.Cmd {
	return hcCommandContext(context.Background(), session, args...)
}

func hcCommandContext(ctx context.Context, session string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, "hc", args...)
	cmd.Env = append(os.Environ(), "HC_SESSION="+session)
	cmd.WaitDelay = cmdWaitDelay
	return cmd
}

// failedCall is what a failed command left behind.
type failedCall struct {
	Err     error
	Stderr  string
	Command string
}

// failure words a failed call: the cause first, then the command in brackets.
func failure(ctx context.Context, f failedCall) error {
	msg := strings.Join(strings.Fields(f.Stderr), " ")
	switch {
	case errors.Is(ctx.Err(), context.DeadlineExceeded):
		msg = fmt.Sprintf("timed out after %s", cmdTimeout)
	case msg == "":
		msg = f.Err.Error()
	}
	return fmt.Errorf("%s (%s)", msg, f.Command)
}

// runHC runs an hc call and returns its stdout. A failure's error says the cause first.
func runHC(session string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	var stdout, stderr bytes.Buffer
	cmd := hcCommandContext(ctx, session, args...)
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		return "", failure(ctx, failedCall{Err: err, Stderr: stderr.String(), Command: "hc " + strings.Join(args, " ")})
	}
	return stdout.String(), nil
}

// statusText is the hc status of a listed terminal ("" when hc gives none or not a string).
func statusText(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return ""
	}
	return s
}

func parseHCList(out string) ([]hcTerminal, error) {
	var l hcList
	if err := json.Unmarshal([]byte(out), &l); err != nil {
		return nil, fmt.Errorf("hc ls: bad JSON: %v", err)
	}
	return l.Terminals, nil
}

// listLive returns the live named terminals of one hc session, one `hc ls --json`.
func listLive(session string) ([]LiveLead, error) {
	out, err := runHC(session, "ls", "--json")
	if err != nil {
		return nil, err
	}
	terms, err := parseHCList(out)
	if err != nil {
		return nil, err
	}
	var live []LiveLead
	for _, t := range terms {
		if t.State == "live" && t.Name != "" {
			live = append(live, LiveLead{Name: t.Name, Session: session, HCStatus: statusText(t.Status), Machine: t.Machine})
		}
	}
	return live, nil
}

// listAllLive returns the live leads of the leads session, then of the default session
// (legacy leads). A failing session adds its error and the other session still counts.
func listAllLive(cfg Config) ([]LiveLead, []error) {
	var live []LiveLead
	var errs []error
	for _, session := range []string{cfg.LeadsSession, "default"} {
		l, err := listLive(session)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		live = append(live, l...)
	}
	return live, errs
}

// currentLead finds the live lead of a task by its task=<id> label, in the leads session,
// then in the default session. ok is false when no session has one.
func currentLead(cfg Config, id string) (LiveLead, bool, error) {
	var firstErr error
	for _, session := range []string{cfg.LeadsSession, "default"} {
		out, err := runHC(session, "ls", "--json", "--label", "task="+id)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		terms, err := parseHCList(out)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		for _, t := range terms {
			if t.State == "live" && t.Name != "" {
				return LiveLead{Name: t.Name, Session: session, HCStatus: statusText(t.Status), Machine: t.Machine}, true, nil
			}
		}
	}
	return LiveLead{}, false, firstErr
}

// parseCoordinator maps `hc get coordinator --json` to the footer state, the way dispatch.sh reads it:
// idle (also done) is the only state it sends to; working, blocked and error are shown as they are;
// starting is a live terminal with no status yet; not running is not live, an error object or not JSON.
func parseCoordinator(out string) string {
	var t struct {
		State  string `json:"state"`
		Status *struct {
			State string `json:"state"`
		} `json:"status"`
	}
	if json.Unmarshal([]byte(out), &t) != nil || t.State != "live" {
		return "not running"
	}
	if t.Status == nil {
		return "starting"
	}
	switch t.Status.State {
	case "idle", "done":
		return "idle"
	case "working", "blocked", "error":
		return t.Status.State
	}
	return "starting"
}

// coordinatorState reads the Coordinator's state. A failing hc reads as not running: hc failures
// already show on the bottom line through the other calls of the same refresh.
func coordinatorState(cfg Config) string {
	out, err := runHC(cfg.LeadsSession, "get", coordinatorName, "--json")
	if err != nil {
		return "not running"
	}
	return parseCoordinator(out)
}

// coordinatorName is the hc name of the one Coordinator terminal.
const coordinatorName = "coordinator"

// coordinatorText is the footer words of a Coordinator state.
func coordinatorText(state string) string {
	if state == "blocked" {
		return "coordinator: blocked → c"
	}
	return "coordinator: " + state
}
