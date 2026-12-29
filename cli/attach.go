// `harlo attach`: the chat of a task's lead, here or on another machine (docs/delegation/machines.md §3).
package main

import (
	"bytes"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"regexp"
	"strings"
	"time"
)

// chat opens a task's lead chat; machine is "" for this one. It is a tea.ExecCommand, so the board runs it
// with tea.Exec and gets the cause of a failure as its error.
type chat struct {
	cfg         Config
	machine, id string
	console
	// patience is how long the clean-up after the chat may keep the user; 0 waits for its end.
	patience time.Duration
	late     <-chan error // the result of a clean-up that took longer
}

func (c *chat) SetStdin(r io.Reader)  { c.In = r }
func (c *chat) SetStdout(w io.Writer) { c.Out = w }
func (c *chat) SetStderr(w io.Writer) { c.Err = w }

func (c *chat) Run() error {
	if c.machine == "" {
		return c.here()
	}
	return c.there()
}

func (c *chat) here() error {
	lead, found, err := currentLead(c.cfg, c.id)
	switch {
	case !found && err != nil:
		return fmt.Errorf("cannot look for the lead of %s: %s", c.id, causeOf(err))
	case !found:
		return fmt.Errorf("%s has no live lead", c.id)
	}
	cmd := hcCommand(lead.Session, "attach", lead.Name)
	var said bytes.Buffer
	cmd.Stdin, cmd.Stdout, cmd.Stderr = c.In, c.Out, &said
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("cannot open the chat of %s: %s", c.id, plain(readHcError(said.Bytes()).Message))
	}
	return nil
}

// there opens a terminal on the machine that runs `harlo attach` there, and attaches the user to it. The
// terminal is removed when the user is back; the lead keeps running.
func (c *chat) there() error {
	m, err := findMachine(c.machine)
	if err != nil {
		return err
	}
	quiet := c.console
	quiet.Err = io.Discard // what is written there is not harlo's to show
	t := remoteTerminal{
		m:     m,
		name:  chatName(c.id),
		argv:  []string{"sh", "-c", harloRun + `harlo_run "$@"`, "harlo", "attach", c.id},
		ended: func(address string) error { return whyChatFailed(m, address) },
		left:  "its end of the chat",
	}
	if c.patience > 0 {
		t.after = c.within
	}
	err = terminalOn(quiet, t)
	var refused *connectError
	if errors.As(err, &refused) {
		kind := notReachable
		if refused.Kind == "needs_update" {
			kind = needsUpdate
		}
		return &remoteError{Kind: kind, Machine: m.Name, Cause: refused.Text}
	}
	return err
}

// within runs the clean-up and waits for it no longer than the patience; what takes longer goes on, and
// its result comes on late.
func (c *chat) within(cleanUp func() error) error {
	done := make(chan error, 1)
	go func() { done <- cleanUp() }()
	select {
	case err := <-done:
		return err
	case <-time.After(c.patience):
		c.late = done
		return nil
	}
}

var notInAName = regexp.MustCompile(`[^a-z0-9_-]`)

// chatName names one attach: the task, and a random end so that two boards can look at the same lead. At
// most 32 characters.
func chatName(id string) string {
	var random [3]byte
	rand.Read(random[:])
	task := notInAName.ReplaceAllString(strings.ToLower(id), "-")
	return fmt.Sprintf("chat-%s-%x", task[:min(len(task), 20)], random)
}

// whyChatFailed is the failure of `harlo attach` in the terminal at address: nil when it still runs, as
// after the user detached, or ended well.
func whyChatFailed(m hcMachine, address string) error {
	out, err := hcLocal(cmdTimeout+execSlack, "get", "--json", address)
	var t struct {
		State    string `json:"state"`
		ExitCode *int   `json:"exit_code"`
	}
	if err != nil || json.Unmarshal(out, &t) != nil || t.State == "live" || t.ExitCode == nil || *t.ExitCode == 0 {
		return nil
	}
	said, _ := hcLocal(cmdTimeout+execSlack, "read", "--lines", "50", address) // without it the code still counts
	switch *t.ExitCode {
	case scriptExit:
		_, err = harloOutcome(m, remoteResult{Code: scriptExit, Stdout: []byte(strings.TrimSpace(string(said)) + "\n")}, nil)
		if err != nil {
			return err
		}
	case usageExit:
		return &remoteError{Kind: tooOld, Machine: m.Name}
	}
	cause := "the chat could not be opened"
	for line := range strings.Lines(string(said)) {
		if text, ok := strings.CutPrefix(line, "harlo: "); ok {
			cause = plain(text)
		}
	}
	return &thereError{Machine: m.Name, Code: *t.ExitCode, Cause: cause}
}
