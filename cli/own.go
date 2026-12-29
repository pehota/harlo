// `u` and `a` run harlo's own command on the user's terminal, so its questions and logins work
// (docs/delegation/machines.md §3).
package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"strings"

	tea "charm.land/bubbletea/v2"
)

// ownBinary is the program the board runs for u and a; a var so tests can name a stand-in.
var ownBinary = os.Executable

// ownCommand runs harlo with args on the user's terminal and waits for Enter, so that what it said can
// be read before the board covers it.
type ownCommand struct {
	args   []string
	in     io.Reader
	out    io.Writer
	errOut io.Writer
	// olderSide: the two cannot talk, so it is first asked which one is older, and that one is updated.
	olderSide bool
}

func (c *ownCommand) SetStdin(r io.Reader)  { c.in = r }
func (c *ownCommand) SetStdout(w io.Writer) { c.out = w }
func (c *ownCommand) SetStderr(w io.Writer) { c.errOut = w }

func (c *ownCommand) Run() error {
	self, err := ownBinary()
	if err != nil {
		return err
	}
	if c.olderSide && c.behindHere(self) {
		fmt.Fprintln(c.out, "This machine is behind: updating it first.")
		c.args = []string{"update"}
	}
	cmd := exec.Command(self, c.args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = c.in, c.out, c.errOut
	ran := cmd.Run()
	io.WriteString(c.out, "\nPress Enter to return to the board.")
	// One byte at a time: what follows the Enter is the board's.
	for b := make([]byte, 1); ; {
		if n, err := c.in.Read(b); err != nil || n == 1 && (b[0] == '\n' || b[0] == '\r') {
			return ran
		}
	}
}

// behindHere asks over ssh, through the harlo at self, whether this machine is the older one of the
// two. Without an answer the update of the other one goes ahead and words the cause.
func (c *ownCommand) behindHere(self string) bool {
	var out bytes.Buffer
	ask := exec.Command(self, "version", "--machine", c.args[len(c.args)-1], "--json")
	ask.Stdin, ask.Stdout, ask.Stderr = c.in, &out, c.errOut
	var said struct{ Behind string }
	return ask.Run() == nil && json.Unmarshal(out.Bytes(), &said) == nil && said.Behind == "this machine"
}

// updatesHere says whether the command updated this machine.
func (c *ownCommand) updatesHere() bool { return strings.Join(c.args, " ") == "update" }

// ownDoneMsg is the end of u or a; here: it updated this machine.
type ownDoneMsg struct {
	key, id string
	here    bool
	err     error
}

// ownArgsFor is the harlo command that u or a runs for a machine's line.
func (m model) ownArgsFor(key, id string) []string {
	r := m.remote(id)
	name := r.hc.Name
	if key == "a" {
		return []string{"machine", "login", name}
	}
	line, _ := r.line()
	switch {
	case r.conn == connOffline && r.offline != string(notInstalled): // the two cannot talk
	case r.missing == notInstalled:
		return []string{"install", "--machine", name}
	case line.here:
		return []string{"update"}
	}
	return []string{"update", "--machine", name}
}

// ownCommandFor is what u or a runs for a machine's line.
func (m model) ownCommandFor(key, id string) *ownCommand {
	r := m.remote(id)
	cannotTalk := key == "u" && r.conn == connOffline && r.offline == "needs_update"
	return &ownCommand{args: m.ownArgsFor(key, id), olderSide: cannotTalk}
}

// runOwn hands the terminal to the command of u or a.
func (m model) runOwn(key, id string) tea.Cmd {
	if m.remote(id) == nil {
		return nil // it left the list while the choice was open
	}
	c := m.ownCommandFor(key, id)
	return tea.Exec(c, func(err error) tea.Msg { return ownDoneMsg{key: key, id: id, here: c.updatesHere(), err: err} })
}

// ownDone reads the machine again, so that its line goes when it worked.
func (m model) ownDone(msg ownDoneMsg) (model, tea.Cmd) {
	switch {
	case msg.err != nil:
		m.actErr = map[string]string{"u": "the update", "a": "the login"}[msg.key] + " did not finish: " + msg.err.Error()
	case msg.here:
		m.reopen = true
	}
	r := m.remote(msg.id)
	if r == nil {
		return m, nil
	}
	if msg.key == "a" {
		r.claude, r.claudeAsked = "", false
	}
	m, read := m.readNow(r)
	if m.listing {
		return m, read
	}
	m.listing = true // the connection's state is as old as the last list
	return m, tea.Batch(read, listCmd())
}
