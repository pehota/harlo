// Command harlo is the delegation harness CLI. Its one command, `harlo board`, is the
// interactive kanban board of the delegated tasks (docs/delegation/board.md).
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

func main() {
	if len(os.Args) != 2 || os.Args[1] != "board" {
		fmt.Fprintln(os.Stderr, "usage: harlo board")
		os.Exit(2)
	}
	cfg, err := loadConfig()
	if err == nil {
		err = runBoard(cfg)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "harlo board:", err)
		os.Exit(1)
	}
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
