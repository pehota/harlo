// Command harlo is the delegation harness CLI: `harlo board`, the interactive kanban board of the
// delegated tasks (docs/delegation/board.md), `harlo version` and `harlo install`
// (docs/delegation/machines.md).
package main

import (
	"fmt"
	"os"
	"os/exec"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"golang.org/x/term"
)

const usage = `usage: harlo board
       harlo version [--json]
       harlo install [--check] [--json]`

func main() {
	os.Exit(run(os.Args[1:]))
}

// run is one command line. Its exit code is 2 for a usage error.
func run(args []string) int {
	var command string
	if len(args) > 0 {
		command, args = args[0], args[1:]
	}
	if command != "board" && command != "version" && command != "install" {
		return badUsage(fmt.Sprintf("unknown command %q", command))
	}
	flags := map[string]bool{}
	for _, a := range args {
		if a == "--json" && command != "board" || a == "--check" && command == "install" {
			flags[a] = true
			continue
		}
		return badUsage(fmt.Sprintf("unknown argument %q", a))
	}
	// Piped output is JSON: its reader is a program.
	asJSON := flags["--json"] || !term.IsTerminal(int(os.Stdout.Fd()))
	switch command {
	case "version":
		printVersion(os.Stdout, asJSON)
		return 0
	case "install":
		return runInstall(flags["--check"], asJSON)
	}
	cfg, err := loadConfig()
	if err == nil {
		err = runBoard(cfg)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "harlo board:", err)
		return 1
	}
	return 0
}

func badUsage(cause string) int {
	fmt.Fprintf(os.Stderr, "harlo: %s\n%s\n", cause, usage)
	return 2
}

// hostName is the short host name, the machine part of a card's path.
func hostName() string {
	h, _ := os.Hostname()
	short, _, _ := strings.Cut(h, ".")
	return short
}

func runBoard(cfg Config) error {
	if _, err := exec.LookPath("hc"); err != nil {
		return fmt.Errorf("needs hc on PATH")
	}
	if !term.IsTerminal(int(os.Stdin.Fd())) || !term.IsTerminal(int(os.Stdout.Fd())) {
		return printBoard(cfg)
	}
	model := newModel(cfg, hostName())
	if w, err := startWatch(cfg); err == nil {
		defer w.Close()
		model.events = w.events
		sessions := []string{cfg.LeadsSession}
		if cfg.LeadsSession != "default" {
			sessions = append(sessions, "default")
		}
		defer startHCEvents(sessions, w.signal)()
	}
	_, err := tea.NewProgram(model).Run()
	return err
}

// termWidth is the terminal width: stdout, else /dev/tty, else COLUMNS, else 80.
func termWidth() int {
	if w, _, err := term.GetSize(int(os.Stdout.Fd())); err == nil && w > 0 {
		return w
	}
	if tty, err := os.Open("/dev/tty"); err == nil {
		defer tty.Close()
		if w, _, err := term.GetSize(int(tty.Fd())); err == nil && w > 0 {
			return w
		}
	}
	var w int
	if _, err := fmt.Sscan(os.Getenv("COLUMNS"), &w); err == nil && w > 0 {
		return w
	}
	return 80
}

// printBoard draws the board once, every card uncut and without colour (no tty).
func printBoard(cfg Config) error {
	now := time.Now()
	tasks, err := loadTasks(cfg, now)
	if err != nil {
		return err
	}
	live, errs := listAllLive(cfg)
	requests, err := readRequests(cfg.IntakeDir)
	if err != nil {
		errs = append(errs, err)
	}
	cols := buildBoard(BuildInput{Tasks: tasks, Live: live, Requests: requests, Now: now, Host: hostName()}, cfg)
	fmt.Print(plainBoard(cols, termWidth()))
	for _, e := range errs {
		fmt.Fprintf(os.Stderr, "%q\n", e.Error())
	}
	return nil
}

// plainBoard is the whole board as text: every line, no colour, no selection.
func plainBoard(cols [5][]Card, width int) string {
	in := BoardInput{Width: width, Pick: -1, Plain: true}
	colw := cellWidth(width)
	for i := range cols {
		in.Columns[i], _, _ = columnLines(cardViews(cols[i]), columnOpts{Width: colw, Plain: true, Selected: -1})
	}
	return strings.Join(layoutBoard(in).Lines, "\n") + "\n"
}
