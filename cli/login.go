// `harlo machine login`: the three logins of another machine, opening only those that are needed
// (docs/delegation/machines.md §4). What the status commands say is never printed or stored.
package main

import (
	"errors"
	"fmt"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"
)

type loginState string

const (
	loggedIn    loginState = "logged_in"
	loggedOut   loginState = "logged_out"
	toolMissing loginState = "not_installed"
)

// statusOn runs a login status command there and returns what it said, or that the tool is missing.
func statusOn(m hcMachine, argv ...string) (res remoteResult, missing bool, err error) {
	res, err = execOn(m, toolOn(argv...), readTimeout)
	missing = err == nil && res.Code == scriptExit && string(res.Stdout) == saysToolMissing
	return res, missing, err
}

func claudeState(m hcMachine) (loginState, error) {
	res, missing, err := statusOn(m, "claude", "auth", "status")
	switch {
	case err != nil:
		return "", err
	case missing:
		return toolMissing, nil
	case claudeLoggedIn(res.Stdout, time.Now()):
		return loggedIn, nil
	}
	return loggedOut, nil
}

func githubState(m hcMachine) (loginState, error) {
	res, missing, err := statusOn(m, "gh", "auth", "status")
	switch {
	case err != nil:
		return "", err
	case missing:
		return toolMissing, nil
	case res.Code == 0:
		return loggedIn, nil
	}
	return loggedOut, nil
}

// connectWait is how long a machine gets to come up after its SSH login.
var connectWait = 15 * time.Second

type loginReport struct {
	Machine string     `json:"machine"`
	SSH     string     `json:"ssh"`
	Claude  loginState `json:"claude,omitempty"`
	GitHub  loginState `json:"github,omitempty"`
	OK      bool       `json:"ok"`
}

// connect brings the machine's connection up, with the SSH login when it needs one and a user is there.
func connect(c console, m hcMachine) (hcMachine, error) {
	if c.TTY && (m.State == "needs_login" || m.State == "unreachable") {
		if err := sshLogin(c, m.Name); err != nil {
			return m, nil // what is left is the state it was in
		}
		m.State = "connecting"
	}
	for end := time.Now().Add(connectWait); m.State == "connecting" && time.Now().Before(end); {
		time.Sleep(500 * time.Millisecond)
		next, err := findMachine(m.Name)
		if err != nil {
			return m, err
		}
		m = next
	}
	return m, nil
}

func machineLogin(c console, name string) int {
	m, err := findMachine(name)
	if err != nil {
		return c.fail(err)
	}
	if m, err = connect(c, m); err != nil {
		return c.fail(err)
	}
	r := loginReport{Machine: name, SSH: m.State}
	switch m.State {
	case "connected":
		r.SSH = string(loggedIn)
	case "needs_update":
		return c.fail(&remoteError{Kind: needsUpdate, Machine: name})
	default:
		why := words(m.State)
		if !c.TTY {
			why += "; run `harlo machine login " + name + "` on a terminal"
		}
		c.print(r, name+": SSH: "+why)
		return 1
	}
	logins := []struct {
		tool, terminal string
		state          func(hcMachine) (loginState, error)
		found          *loginState
	}{
		{"claude", "harlo-login-claude", claudeState, &r.Claude},
		{"gh", "harlo-login-github", githubState, &r.GitHub},
	}
	var failed []error
	for _, l := range logins {
		if *l.found, err = l.state(m); err != nil {
			return c.fail(err)
		}
		if *l.found == toolMissing {
			fmt.Fprintf(c.Err, "harlo: %s: %s is not installed there\n", name, l.tool)
		}
		if *l.found != loggedOut || !c.TTY {
			continue
		}
		if err := openLogin(c, m, l.terminal, l.tool); err != nil {
			failed = append(failed, err)
		}
		if *l.found, err = l.state(m); err != nil {
			return c.fail(errors.Join(append(failed, err)...))
		}
	}
	r.OK = r.Claude == loggedIn && r.GitHub == loggedIn && len(failed) == 0
	lines := []string{name + ": SSH: logged in", "Claude: " + words(string(r.Claude)), "GitHub: " + words(string(r.GitHub))}
	c.print(r, strings.Join(lines, "  "))
	for _, err := range failed {
		fmt.Fprintln(c.Err, "harlo:", err)
	}
	if r.OK {
		return 0
	}
	return 1
}

// openLogin runs `<tool> auth login` there in a terminal of the user. An interrupt ends the login, not
// harlo, so that the terminal is still removed.
func openLogin(c console, m hcMachine, terminal, tool string) error {
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	defer signal.Stop(signals)
	return terminalOn(c, m, terminal, toolOn(tool, "auth", "login"))
}
