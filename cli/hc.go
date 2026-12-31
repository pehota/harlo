package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// hcTerminal is one entry of `hc ls --json`.
type hcTerminal struct {
	Address  string          `json:"address"`
	ExitCode *int            `json:"exit_code"`
	Name     string          `json:"name"`
	State    string          `json:"state"`
	Status   json.RawMessage `json:"status"`
	Machine  string          `json:"machine"`
}

type hcList struct {
	Terminals []hcTerminal `json:"terminals"`
}

// cmdTimeout bounds every hc and bash call the board makes; a var so tests can shorten it.
var cmdTimeout = 20 * time.Second

// cmdWaitDelay is how long after a kill a call waits for its output pipes to close; a var so tests can shorten it.
var cmdWaitDelay = 2 * time.Second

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

// callError is a failed command: its text is the cause first, then the command in brackets.
type callError struct {
	Cause, Command string
	Err            error
}

func (e *callError) Error() string { return fmt.Sprintf("%s (%s)", e.Cause, e.Command) }

func (e *callError) Unwrap() error { return e.Err }

// causeOf is why a call on this machine failed, fit for the reader on another one: no command, no hc.
func causeOf(err error) string {
	if errors.Is(err, exec.ErrNotFound) {
		return setupIncomplete
	}
	var call *callError
	if errors.As(err, &call) {
		return plain(readHcError([]byte(call.Cause)).Message)
	}
	return plain(err.Error())
}

// failure words a failed call.
func failure(ctx context.Context, f failedCall) error {
	msg := strings.Join(strings.Fields(f.Stderr), " ")
	switch {
	case errors.Is(ctx.Err(), context.DeadlineExceeded):
		msg = fmt.Sprintf("timed out after %s", cmdTimeout)
	case msg == "":
		msg = f.Err.Error()
	}
	return &callError{Cause: msg, Command: f.Command, Err: f.Err}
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

// statusText is the hc status of a listed terminal: a JSON string, or an object
// {app, state, msg} whose state counts ("" when hc gives none).
func statusText(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) == nil {
		return s
	}
	var obj struct {
		State string `json:"state"`
	}
	if json.Unmarshal(raw, &obj) != nil {
		return ""
	}
	return obj.State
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

// currentLead finds the live lead of a task: the one its task file names in `Lead:`, since right after a
// handoff the old lead can be live too; else the first with the label task=<id>, in the leads session, then
// in the default session. ok is false when no session has one.
func currentLead(cfg Config, id string) (LiveLead, bool, error) {
	if fields, err := readHeaderFields(cfg, []string{id}, []string{"Lead"}); err == nil {
		live, _ := listAllLive(cfg) // a session that cannot be listed fails again below, with its error
		if lead, ok := findLead(live, fields[id]["Lead"]); ok {
			return lead, true, nil
		}
	}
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

// IntakeTerm is one headless intake terminal (`intake-<id>`, role=intake) of the leads session.
type IntakeTerm struct {
	ID       string `json:"id"`      // the task id: the terminal name without `intake-`
	Address  string `json:"address"` // by address: rm and read never go by name
	Live     bool   `json:"live"`
	ExitCode int    `json:"exit_code"` // -1 when hc gives none (a killed terminal)
	NoTask   bool   `json:"no_task"`   // exited 0 but left no task.md: nothing took its place on the board
}

// listIntakes returns the live and finished intake terminals of the leads session in one hc call. One
// that exited 0 and left its task.md is the watcher's to remove and is not listed; one that exited 0
// with no task.md is NoTask; ls --json carries no labels, so the id
// is the terminal name without its `intake-` prefix.
func listIntakes(cfg Config) ([]IntakeTerm, error) {
	out, err := runHC(cfg.LeadsSession, "ls", "--json", "--all", "--label", "role=intake")
	if err != nil {
		return nil, err
	}
	terms, err := parseHCList(out)
	if err != nil {
		return nil, err
	}
	var intakes []IntakeTerm
	for _, t := range terms {
		id, ok := strings.CutPrefix(t.Name, "intake-")
		if !ok || id == "" || t.Address == "" {
			continue
		}
		it := IntakeTerm{ID: id, Address: t.Address, Live: t.State == "live", ExitCode: -1}
		if t.ExitCode != nil {
			it.ExitCode = *t.ExitCode
		}
		if !it.Live && it.ExitCode == 0 {
			if _, err := os.Stat(filepath.Join(cfg.DelegationsDir, id, "task.md")); err == nil {
				continue
			}
			it.NoTask = true
		}
		intakes = append(intakes, it)
	}
	return intakes, nil
}

// removeTerminal removes a finished terminal by address.
func removeTerminal(cfg Config, address string) error {
	_, err := runHC(cfg.LeadsSession, "rm", address)
	return err
}

// readTerminal returns a terminal's screen and history by address (hc read).
func readTerminal(cfg Config, address string) (string, error) {
	return runHC(cfg.LeadsSession, "read", address)
}
