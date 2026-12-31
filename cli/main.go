// Command harlo is the delegation harness CLI: `harlo board`, the interactive kanban board of the
// delegated tasks (docs/delegation/board.md), and the commands of docs/delegation/machines.md, `harlo <thing> <action>`: `task`,
// `lead attach`, `pr`, `request`, `intake`, `machine`, `pings seen` and `watcher start`; `version`, `install` and
// `update` stay at the top.
package main

import (
	"errors"
	"fmt"
	"os"
	"os/exec"
	"slices"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"golang.org/x/term"
)

const usage = `usage: harlo board
       harlo task ls [--machine <name>] [--json]
       harlo task new [--repo <path>] [--machine <name>] [--json] [--] "<text>"
       harlo task show <id> [--machine <name>] [--json]
       harlo task artifacts <id> [<path>] [--machine <name>] [--json]
       harlo task answer <id> [--machine <name>] [--json] [--] "<text>"
       harlo task retry <id> [--machine <name>] [--json]
       harlo task trust <id> [--machine <name>]
       harlo task land <id> [--machine <name>] [--json]
       harlo task push <id> [--machine <name>] [--json]
       harlo task drop <id> [--machine <name>] [--json]
       harlo lead attach <id> [--machine <name>]
       harlo pr open|merge <id> [--machine <name>] [--json]
       harlo request rm [--failed] <name> [--machine <name>] [--json]
       harlo request requeue <name> [--machine <name>] [--json]
       harlo intake rm <id> [--machine <name>] [--json]
       harlo pings seen <count> [--machine <name>] [--json]
       harlo watcher start [--machine <name>] [--json]
       harlo version [--machine <name>] [--json]
       harlo install [--check] [--yes] [--machine <name>] [--json]
       harlo update [--yes] [--machine <name>] [--json]
       harlo machine add <name|target> [--json]
       harlo machine ls [--json]
       harlo machine login <name> [--json]
       harlo machine rm <name|id> [--json]`

func main() {
	os.Exit(run(os.Args[1:]))
}

// commandLine is a parsed command line.
type commandLine struct {
	Command string // "machine add" and the like are one command
	Flags   map[string]bool
	Machine string // --machine
	Repo    string // --repo
	Operand string // what the command is about: a machine, a task id, a Request or a count
	Path    string // artifacts: the one to read, "" for the list
	Text    string // the user's words
}

// commands is what each command takes: its flags, what its operand is, "" when it has none, whether a path
// may follow it, and whether the user's words follow.
var commands = map[string]struct {
	flags   []string
	operand string
	path    bool
	text    bool
}{
	"board":           {},
	"task ls":         {flags: []string{"--json", "--machine"}},
	"task new":        {flags: []string{"--repo", "--json", "--machine"}, text: true},
	"task show":       {flags: []string{"--json", "--machine"}, operand: "a task id"},
	"task artifacts":  {flags: []string{"--json", "--machine"}, operand: "a task id", path: true},
	"task answer":     {flags: []string{"--json", "--machine"}, operand: "a task id", text: true},
	"task retry":      {flags: []string{"--json", "--machine"}, operand: "a task id"},
	"task trust":      {flags: []string{"--machine"}, operand: "a task id"},
	"task land":       {flags: []string{"--json", "--machine"}, operand: "a task id"},
	"task push":       {flags: []string{"--json", "--machine"}, operand: "a task id"},
	"task drop":       {flags: []string{"--json", "--machine"}, operand: "a task id"},
	"lead attach":     {flags: []string{"--machine"}, operand: "a task id"},
	"pr open":         {flags: []string{"--json", "--machine"}, operand: "a task id"},
	"pr merge":        {flags: []string{"--json", "--machine"}, operand: "a task id"},
	"request rm":      {flags: []string{"--failed", "--json", "--machine"}, operand: "a Request"},
	"request requeue": {flags: []string{"--json", "--machine"}, operand: "a Request"},
	"intake rm":       {flags: []string{"--json", "--machine"}, operand: "a task id"},
	"pings seen":      {flags: []string{"--json", "--machine"}, operand: "a count"},
	"watcher start":   {flags: []string{"--json", "--machine"}},
	"version":         {flags: []string{"--json", "--machine"}},
	"install":         {flags: []string{"--check", "--yes", "--json", "--machine"}},
	"update":          {flags: []string{"--yes", "--json", "--machine"}},
	"machine add":     {flags: []string{"--json"}, operand: "a machine"},
	"machine ls":      {flags: []string{"--json"}},
	"machine login":   {flags: []string{"--json"}, operand: "a machine"},
	"machine rm":      {flags: []string{"--json"}, operand: "a machine"},
}

// parseArgs reads a command line; flags may come in any order, up to a `--`.
func parseArgs(args []string) (commandLine, error) {
	line := commandLine{Flags: map[string]bool{}}
	var words, flags []string
	for i := 0; i < len(args); i++ {
		switch a := args[i]; {
		case a == "--":
			words = append(words, args[i+1:]...)
			i = len(args)
		case a == "--repo":
			if i++; i == len(args) || args[i] == "" {
				return line, errors.New("--repo needs a path")
			}
			line.Repo = args[i]
			flags = append(flags, a)
		case a == "--machine":
			if i++; i == len(args) || args[i] == "" {
				return line, errors.New("--machine needs a name")
			}
			line.Machine = args[i]
			flags = append(flags, a)
		case strings.HasPrefix(a, "-"):
			line.Flags[a] = true
			flags = append(flags, a)
		default:
			words = append(words, a)
		}
	}
	if len(words) == 0 {
		return line, errors.New("no command")
	}
	line.Command, words = words[0], words[1:]
	if slices.Contains([]string{"task", "lead", "machine", "pings", "watcher", "request", "intake", "pr"}, line.Command) && len(words) > 0 {
		line.Command, words = line.Command+" "+words[0], words[1:]
	}
	takes, known := commands[line.Command]
	if !known {
		return line, fmt.Errorf("unknown command %q", line.Command)
	}
	for _, f := range flags {
		if !slices.Contains(takes.flags, f) {
			return line, fmt.Errorf("unknown argument %q", f)
		}
	}
	if takes.operand != "" {
		if len(words) == 0 || words[0] == "" {
			return line, fmt.Errorf("%s needs %s", line.Command, takes.operand)
		}
		line.Operand, words = words[0], words[1:]
	}
	if takes.path && len(words) > 0 && words[0] != "" {
		line.Path, words = words[0], words[1:]
	}
	if takes.text {
		if len(words) == 0 || words[0] == "" {
			return line, fmt.Errorf("%s needs a text", line.Command)
		}
		line.Text, words = words[0], words[1:]
	}
	if len(words) > 0 {
		return line, fmt.Errorf("unknown argument %q", words[0])
	}
	return line, nil
}

func isTerminal(f *os.File) bool { return term.IsTerminal(int(f.Fd())) }

// run is one command line. Its exit code is 2 for a usage error.
func run(args []string) int {
	line, err := parseArgs(args)
	if err != nil {
		return badUsage(err.Error())
	}
	// Piped output is JSON: its reader is a program.
	asJSON := line.Flags["--json"] || !isTerminal(os.Stdout)
	// hc asks its questions when stdin and stderr are a terminal; a terminal to attach to needs stdout too.
	tty := isTerminal(os.Stdin) && isTerminal(os.Stderr) &&
		(line.Command != "machine login" || isTerminal(os.Stdout))
	c := console{In: os.Stdin, Out: os.Stdout, Err: os.Stderr, TTY: tty, JSON: asJSON}
	switch line.Command {
	case "lead attach":
		if !isTerminal(os.Stdin) || !isTerminal(os.Stdout) {
			return c.fail(errors.New("lead attach needs a terminal"))
		}
		return see(c, line)
	case "task ls", "task show", "task artifacts", "pings seen", "watcher start":
		return see(c, line)
	case "task trust":
		if !isTerminal(os.Stdin) || !isTerminal(os.Stdout) {
			return c.fail(errors.New("task trust needs a terminal"))
		}
		return act(c, line)
	case "task new", "task answer", "task retry", "request rm", "request requeue", "intake rm", "task land", "task drop", "pr open", "pr merge", "task push":
		// What another machine runs in a terminal for its user is shown to them there.
		c.JSON = installReportsJSON(line.Flags["--json"], !isTerminal(os.Stdout))
		return act(c, line)
	case "version":
		if line.Machine != "" {
			return remoteVersion(c, line.Machine)
		}
		printVersion(os.Stdout, asJSON)
		return 0
	case "install":
		switch {
		case line.Machine != "" && line.Flags["--check"]:
			return installCheckOn(c, line.Machine)
		case line.Machine != "":
			return installOn(c, line.Machine, line.Flags["--yes"])
		}
		asJSON = installReportsJSON(line.Flags["--json"], !isTerminal(os.Stdout))
		return runInstall(installArgs{Check: line.Flags["--check"], Yes: line.Flags["--yes"], JSON: asJSON})
	case "update":
		if line.Machine != "" {
			return updateOn(c, line.Machine, line.Flags["--yes"])
		}
		return runUpdate(updateArgs{Yes: line.Flags["--yes"], JSON: asJSON})
	case "machine add":
		return machineAdd(c, line.Operand)
	case "machine ls":
		return machineList(c)
	case "machine login":
		return machineLogin(c, line.Operand)
	case "machine rm":
		return machineRemove(c, line.Operand)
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

// installReportsJSON is the output rule of `harlo install`: what a harlo on another machine started is
// shown to its user, so a pipe there does not make it JSON.
func installReportsJSON(asked, piped bool) bool {
	return asked || piped && os.Getenv("HARLO_ELSEWHERE") != "1"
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
	s, err := readSnapshot(cfg, now)
	if err != nil {
		return err
	}
	fmt.Print(plainBoard(buildBoard(s.buildInput(now, hostName()), cfg), termWidth()))
	for _, e := range s.Errors {
		fmt.Fprintf(os.Stderr, "%q\n", e)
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
