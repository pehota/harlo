package main

// A scratch world for the machine commands: the test binary plays `hc` and `ssh` on PATH, and every
// machine is a scratch HOME where the sh scripts harlo sends really run.

import (
	"cmp"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"

	"golang.org/x/term"
)

type fakeMachine struct {
	ID, Name, State, Target, Home string
	Via                           bool
	ErrKind, ErrMessage           string // every exec fails with this hc error
	Exec                          string // timed_out, signal, garbage, hang
	SSHDown                       bool
	Stall                         time.Duration // `get`, `kill` and `rm` of a terminal there answer this late
}

type fakeHc struct {
	Machines []*fakeMachine
	Boxes    map[string]string // target -> HOME of a machine that is not registered yet
	Unusable bool              // hc finds none it can use there, whatever the box holds
	AddErr   map[string]string // target -> error kind of a quiet add
	// InstallErr is the error kind of the first add with --install, as a quiet one gets it.
	InstallErr string
	LoginErr   string // the error kind of a login on the terminal
	Terminals  map[string][]string
	Runs       map[string]*fakeRun   // address -> a long run
	Next       fakeNext              // how the next long runs behave
	Listed     map[string][]fakeTerm // hc session -> what `ls` shows there
	Broken     string                // `ls` fails with this on stderr
	Version    string                // what `--version` says; the pin when empty
	Detach     bool                  // the user detaches from an attached terminal: its program runs on
	Ending     int                   // `rm` calls that find the program not ended yet
	Removed    bool                  // a connection was removed, so the next one gets another id
	Pty        bool                  // an attached terminal is a real one for its program
	SendErr    string                // typing into a terminal fails with this error
	SendHang   bool                  // and here it does not return
}

// fakeSent is one text typed into a terminal.
type fakeSent struct {
	Session, If string
	Argv        []string // the terminal and the text
}

// fakeTerm is one terminal of `hc ls`.
type fakeTerm struct {
	Address  string   `json:"address,omitempty"`
	Name     string   `json:"name"`
	State    string   `json:"state"`
	Status   string   `json:"status,omitempty"`
	ExitCode *int     `json:"exit_code,omitempty"`
	Labels   []string `json:"labels,omitempty"`
}

// fakeRun is one terminal of long work. Its program has run already; wait tells when it "ends".
type fakeRun struct {
	Live     bool
	CheckIns int // waits that still say running
	Drops    int // waits that fail because the line is down
	Code     *int
	Output   string
}

type fakeNext struct {
	CheckIns, Drops int
	ExitNull        bool // ended by a signal
	RunLost         bool // run fails although it started
	RunRefused      bool // run fails and nothing started
	Taken           bool // another caller's run took the name just before this one
	WaitGone        bool // another caller removed the run before the wait
	ReadGone        bool // another caller removed it between the wait and the read
}

type world struct {
	t    *testing.T
	dir  string
	Home string // this machine's HOME
	fakeHc
}

func newWorld(t *testing.T) *world {
	t.Helper()
	dir := t.TempDir()
	w := &world{t: t, dir: dir, Home: filepath.Join(dir, "here")}
	bin := filepath.Join(dir, "bin")
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	for _, d := range []string{w.Home, bin} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"hc", "ssh"} {
		if err := os.Symlink(self, filepath.Join(bin, name)); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("HOME", w.Home)
	t.Setenv("PATH", bin+":"+usrBin()+":/bin")
	t.Setenv("FAKE_DIR", dir)
	t.Setenv("HC_SESSION", "the-callers")
	t.Setenv("HARLO_MACHINES_SESSION", "")
	w.save()
	return w
}

func (w *world) addMachine(name string) *fakeMachine {
	m := &fakeMachine{ID: "id-" + name, Name: name, State: "connected", Target: name,
		Home: filepath.Join(w.dir, "m-"+name)}
	if err := os.MkdirAll(m.Home, 0o755); err != nil {
		w.t.Fatal(err)
	}
	w.Machines = append(w.Machines, m)
	w.save()
	return m
}

// addBox makes a machine that ssh reaches and hc does not know, and returns its HOME.
func (w *world) addBox(target string) string {
	home := filepath.Join(w.dir, "box-"+target)
	if err := os.MkdirAll(home, 0o755); err != nil {
		w.t.Fatal(err)
	}
	if w.Boxes == nil {
		w.Boxes = map[string]string{}
	}
	w.Boxes[target] = home
	w.save()
	return home
}

func (w *world) save() { saveFake(w.dir, &w.fakeHc) }

func (w *world) load() {
	w.t.Helper()
	b, err := os.ReadFile(filepath.Join(w.dir, "hc.json"))
	if err != nil {
		w.t.Fatal(err)
	}
	w.fakeHc = fakeHc{}
	if err := json.Unmarshal(b, &w.fakeHc); err != nil {
		w.t.Fatal(err)
	}
}

func saveFake(dir string, f *fakeHc) {
	b, _ := json.Marshal(f)
	os.WriteFile(filepath.Join(dir, "hc.json"), b, 0o644)
}

func (w *world) log() string {
	b, _ := os.ReadFile(filepath.Join(w.dir, "log"))
	return string(b)
}

func (w *world) hcMachine(name string) hcMachine {
	w.t.Helper()
	m, err := findMachine(name)
	if err != nil {
		w.t.Fatal(err)
	}
	return m
}

func writeExe(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
		t.Fatal(err)
	}
}

// usrBin is /usr/bin for a PATH a test sets itself, behind the folder of the real git when `git --exec-path`
// holds one: macOS's /usr/bin/git only looks that one up, on every start. Kept in the environment, so one test
// run and the processes it starts ask git once.
func usrBin() string {
	if path := os.Getenv("HARLO_TEST_USRBIN"); path != "" {
		return path
	}
	path := "/usr/bin"
	out, _ := exec.Command("git", "--exec-path").Output()
	dir := strings.TrimSpace(string(out))
	if info, err := os.Stat(filepath.Join(dir, "git")); dir != "" && err == nil && info.Mode().IsRegular() && info.Mode()&0o111 != 0 {
		path = dir + string(os.PathListSeparator) + path
	}
	os.Setenv("HARLO_TEST_USRBIN", path)
	return path
}

// realGit is the git that usrBin puts first, else the one on PATH.
func realGit() (string, error) {
	if dir, _, found := strings.Cut(usrBin(), string(os.PathListSeparator)); found {
		return filepath.Join(dir, "git"), nil
	}
	return exec.LookPath("git")
}

// installHarlo puts a checkout with the given harlo script into home, linked as install links it.
func installHarlo(t *testing.T, home, script string) string {
	t.Helper()
	root := filepath.Join(home, "src", "my harlo")
	writeExe(t, filepath.Join(root, "cli", "harlo"), script)
	writeExe(t, filepath.Join(root, "skills", "delegate", "SKILL.md"), "x")
	for link, to := range map[string]string{
		filepath.Join(home, ".local", "bin", "harlo"):        filepath.Join(root, "cli", "harlo"),
		filepath.Join(home, ".claude", "skills", "delegate"): filepath.Join(root, "skills", "delegate"),
	} {
		if err := os.MkdirAll(filepath.Dir(link), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(to, link); err != nil {
			t.Fatal(err)
		}
	}
	return root
}

func realPath(t *testing.T, path string) string {
	t.Helper()
	real, err := filepath.EvalSymlinks(path)
	if err != nil {
		t.Fatal(err)
	}
	return real
}

func short(t *testing.T, v *time.Duration, to time.Duration) {
	old := *v
	*v = to
	t.Cleanup(func() { *v = old })
}

func itoa(n int) string { return strconv.Itoa(n) }

// runFake is what the test binary does when it is called as hc or ssh.
func runFake(name string, args []string) int {
	dir := os.Getenv("FAKE_DIR")
	log, _ := os.OpenFile(filepath.Join(dir, "log"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
	session := ""
	if name == "hc" {
		session = "[" + os.Getenv("HC_SESSION") + "] "
	}
	fmt.Fprintf(log, "%s%s %s\n", session, name, strings.ReplaceAll(strings.Join(args, " "), "\n", "\\n"))
	log.Close()
	var f fakeHc
	b, _ := os.ReadFile(filepath.Join(dir, "hc.json"))
	json.Unmarshal(b, &f)
	if name == "ssh" {
		return fakeSSH(&f, args)
	}
	return fakeHcRun(dir, &f, args)
}

func there(home string, argv []string) *exec.Cmd {
	cmd := exec.Command(argv[0], argv[1:]...)
	cmd.Env = []string{"HOME=" + home, "PATH=" + usrBin() + ":/bin"}
	cmd.Dir = home
	return cmd
}

func exitCode(cmd *exec.Cmd) int {
	cmd.Run()
	return cmd.ProcessState.ExitCode()
}

// exitCodeOnTerminal runs cmd with a terminal of its own and keeps what it shows.
func exitCodeOnTerminal(cmd *exec.Cmd, said *strings.Builder) int {
	master, slave, err := openPty()
	if err != nil {
		return 1
	}
	defer master.Close()
	cmd.Stdin, cmd.Stdout, cmd.Stderr = slave, slave, slave
	shown := make(chan struct{})
	go func() {
		defer close(shown)
		buf := make([]byte, 4096)
		for {
			n, err := master.Read(buf)
			said.WriteString(strings.ReplaceAll(string(buf[:n]), "\r", ""))
			if err != nil {
				return
			}
		}
	}()
	code := exitCode(cmd)
	slave.Close()
	select {
	case <-shown:
	case <-time.After(time.Second):
	}
	return code
}

// fakeSSH runs the last argument as the remote shell would; `via` commands end with `me@vps <line>`.
func fakeSSH(f *fakeHc, args []string) int {
	line, target := args[len(args)-1], args[len(args)-2]
	machines := f.Machines
	if home := f.Boxes[target]; home != "" {
		machines = append(machines, &fakeMachine{Target: target, Home: home})
	}
	for _, m := range machines {
		if strings.HasSuffix(m.Target, target) || strings.HasSuffix(target, m.Target) {
			if m.SSHDown {
				fmt.Fprintln(os.Stderr, "ssh: connect to host vps port 22: Connection refused")
				return 255
			}
			cmd := there(m.Home, []string{"/bin/sh", "-c", line})
			cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, os.Stdout, os.Stderr
			return exitCode(cmd)
		}
	}
	fmt.Fprintln(os.Stderr, "ssh: no such host")
	return 255
}

func hcFail(kind, message string) int {
	b, _ := json.Marshal(map[string]any{"error": map[string]string{"kind": kind, "message": message, "hint": "run hc machine ls"}})
	fmt.Fprintln(os.Stderr, string(b))
	return 1
}

func printJSON(v any) int {
	json.NewEncoder(os.Stdout).Encode(v)
	return 0
}

func (f *fakeHc) find(name string) *fakeMachine {
	for _, m := range f.Machines {
		if m.Name == name {
			return m
		}
	}
	return nil
}

func view(m *fakeMachine) map[string]any {
	return map[string]any{"id": m.ID, "name": m.Name, "state": m.State, "target": m.Target, "via": m.Via}
}

// flagValue removes `name value` from args.
func flagValue(args []string, name string) (string, []string) {
	if i := slices.Index(args, name); i >= 0 && i+1 < len(args) {
		return args[i+1], slices.Delete(slices.Clone(args), i, i+2)
	}
	return "", args
}

func fakeHcRun(dir string, f *fakeHc, args []string) int {
	var argv []string
	if i := slices.Index(args, "--"); i >= 0 {
		args, argv = args[:i], args[i+1:]
	}
	args = slices.DeleteFunc(args, func(a string) bool { return a == "--json" || a == "--bg" || a == "--no-parent" })
	install := slices.Contains(args, "--install")
	args = slices.DeleteFunc(args, func(a string) bool { return a == "--install" })
	on, args := flagValue(args, "--on")
	name, args := flagValue(args, "--name")
	_, args = flagValue(args, "--timeout")
	_, args = flagValue(args, "--lines")
	label, args := flagValue(args, "--label")
	ifStatus, args := flagValue(args, "--if")
	switch args[0] {
	case "send":
		b, _ := json.Marshal(fakeSent{os.Getenv("HC_SESSION"), ifStatus, argv})
		sent, _ := os.OpenFile(filepath.Join(dir, "sent"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o644)
		fmt.Fprintf(sent, "%s\n", b)
		sent.Close()
		if f.SendHang {
			time.Sleep(5 * time.Second)
		}
		if f.SendErr != "" {
			return hcFail(f.SendErr, "t1 is "+f.SendErr)
		}
		return printJSON(map[string]any{"started": true})
	case "--version":
		fmt.Println(cmp.Or(f.Version, "hc "+hcPin))
		return 0
	case "ls":
		if f.Broken != "" {
			fmt.Fprintln(os.Stderr, f.Broken)
			return 1
		}
		list := []fakeTerm{}
		for _, t := range f.Listed[os.Getenv("HC_SESSION")] {
			if label == "" || slices.Contains(t.Labels, label) {
				list = append(list, t)
			}
		}
		return printJSON(map[string]any{"terminals": list})
	case "get", "wait", "read":
		return fakeFollow(dir, f, args)
	case "rm", "kill":
		machine, _, _ := strings.Cut(args[1], "/")
		if m := f.find(machine); m != nil {
			time.Sleep(m.Stall)
			if m.ErrKind != "" {
				return hcFail(m.ErrKind, m.ErrMessage)
			}
		}
		if args[0] == "rm" && f.Ending > 0 {
			f.Ending--
			saveFake(dir, f)
			return hcFail("still_running", "the terminal is still running")
		}
		if run := f.Runs[args[1]]; run != nil {
			if args[0] == "rm" {
				delete(f.Runs, args[1])
				delete(f.Terminals, args[1])
				saveFake(dir, f)
			}
			return 0
		}
	case "run":
		if isLongWork(name) {
			return fakeLongRun(dir, f, f.find(on), name, argv)
		}
	}
	switch args[0] {
	case "machine":
		switch args[1] {
		case "ls":
			list := []any{}
			for _, m := range f.Machines {
				list = append(list, view(m))
			}
			return printJSON(map[string]any{"machines": list})
		case "add":
			target := argv[0]
			kind := f.AddErr[target]
			_, noHc := os.Stat(filepath.Join(f.Boxes[target], ".local", "bin", "hc"))
			switch {
			case install:
			case kind != "hc_missing" && term.IsTerminal(2):
				if !term.IsTerminal(0) {
					return hcFail("needs_login", "cannot add "+target)
				}
				if noHc != nil || f.Unusable {
					fmt.Fprint(os.Stderr, "Copy this hc there? [Y/n]")
					var answer string
					if fmt.Scanln(&answer); answer != "n" {
						fmt.Fprintln(os.Stderr, "copied")
					}
					return hcFail("hc_missing", "cannot add "+target)
				}
				fmt.Fprint(os.Stderr, "open the link to go on")
			case kind != "" && (kind != "hc_missing" || noHc != nil):
				return hcFail(kind, "cannot add "+target+" with this hc 0.1.23")
			}
			if install {
				fmt.Fprintln(os.Stderr, "noise of hc 0.1.23")
				if kind := f.InstallErr; kind != "" {
					f.InstallErr = ""
					saveFake(dir, f)
					return hcFail(kind, "cannot add "+target)
				}
				// The real one asks for a login only with a terminal to report on.
				switch {
				case term.IsTerminal(2):
					fmt.Fprint(os.Stderr, "open the link to go on")
				case f.AddErr[target] == "needs_login":
					return hcFail("needs_login", "cannot add "+target)
				}
			}
			_, host, _ := strings.Cut("@"+target, "@")
			host = host[strings.LastIndex(host, "@")+1:]
			id := "id-" + host
			if f.Removed {
				id += "-new"
			}
			m := &fakeMachine{ID: id, Name: host, State: "connected", Target: target, Home: f.Boxes[target]}
			f.Machines = append(f.Machines, m)
			saveFake(dir, f)
			return printJSON(view(m))
		case "rm":
			f.Machines = slices.DeleteFunc(f.Machines, func(m *fakeMachine) bool { return m.Name == argv[0] })
			f.Removed = true
			saveFake(dir, f)
			return printJSON(map[string]any{"removed": argv[0]})
		case "login":
			if kind := f.LoginErr; kind != "" {
				if m := f.find(argv[0]); m != nil && m.State == "needs_login" {
					m.State = kind
					saveFake(dir, f)
				}
				return hcFail(kind, argv[0]+" is unreachable: no route")
			}
			m := f.find(argv[0])
			m.State = "connected"
			saveFake(dir, f)
			return printJSON(view(m))
		}
	case "exec":
		m := f.find(on)
		switch {
		case m == nil:
			return hcFail("machine_unknown", "unknown machine "+on)
		case m.ErrKind != "":
			return hcFail(m.ErrKind, m.ErrMessage)
		case m.Exec == "timed_out":
			return printJSON(map[string]any{"code": 124, "timed_out": true})
		case m.Exec == "signal":
			return printJSON(map[string]any{"code": nil, "signal": 15})
		case m.Exec == "garbage":
			fmt.Println("not json")
			return 0
		case m.Exec == "hang":
			time.Sleep(20 * time.Second)
			return 0
		}
		cmd := there(m.Home, argv)
		var out, errOut strings.Builder
		cmd.Stdout, cmd.Stderr = &out, &errOut
		code := exitCode(cmd)
		enc := base64.StdEncoding.EncodeToString
		return printJSON(map[string]any{"code": code, "stdout": enc([]byte(out.String())), "stderr": enc([]byte(errOut.String()))})
	case "run":
		if f.Terminals == nil {
			f.Terminals = map[string][]string{}
		}
		address := on + "/" + name
		if f.Next.RunRefused {
			return hcFail("unavailable", on+" is unreachable: no route")
		}
		if f.Terminals[address] != nil {
			return hcFail("name_taken", "a live terminal is already named "+name)
		}
		f.Terminals[address] = argv
		saveFake(dir, f)
		if f.Next.RunLost {
			return hcFail("unavailable", "lost the line to "+on+" during the call")
		}
		return printJSON(map[string]any{"address": address})
	case "attach":
		address := args[1]
		machine, _, _ := strings.Cut(address, "/")
		m := f.find(machine)
		if m == nil {
			return 0 // a terminal of this machine, attached by name
		}
		run := &fakeRun{Live: f.Detach}
		if !f.Detach {
			cmd := there(m.Home, f.Terminals[address])
			var said strings.Builder
			cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, &said, &said
			var code int
			if f.Pty {
				code = exitCodeOnTerminal(cmd, &said)
			} else {
				code = exitCode(cmd)
			}
			run.Code, run.Output = &code, said.String()
		}
		if f.Runs == nil {
			f.Runs = map[string]*fakeRun{}
		}
		f.Runs[address] = run
		saveFake(dir, f)
		return 0
	case "kill", "rm":
		address := args[1]
		if t := f.listed(address); t != nil && args[0] == "kill" {
			t.State = "finished"
			saveFake(dir, f)
			return 0
		}
		if f.Terminals[address] == nil {
			return hcFail("not_found", "no terminal")
		}
		if args[0] == "rm" {
			delete(f.Terminals, address)
			saveFake(dir, f)
		}
		return 0
	}
	return hcFail("usage", "fake hc does not know "+strings.Join(args, " "))
}

func isLongWork(name string) bool {
	return slices.ContainsFunc([]string{"harlo-install", "harlo-update", "land-", "land_", "pr-", "drop-", "drop_", "push-", "push_"}, func(prefix string) bool {
		return strings.HasPrefix(name, prefix)
	})
}

func fakeLongRun(dir string, f *fakeHc, m *fakeMachine, name string, argv []string) int {
	address := m.Name + "/" + name
	switch {
	case f.Next.RunRefused:
		return hcFail("unavailable", m.Name+" is unreachable: no route")
	case f.Runs[address] != nil && f.Runs[address].Live:
		return hcFail("name_taken", "a live terminal is already named "+name)
	case f.Next.Taken:
		code := 0
		f.Runs = map[string]*fakeRun{address: {Live: true, Code: &code, Output: "the other caller's run\n"}}
		saveFake(dir, f)
		return hcFail("name_taken", "a live terminal is already named "+name)
	}
	cmd := there(m.Home, argv)
	var out strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &out
	code := exitCode(cmd)
	run := &fakeRun{Live: true, CheckIns: f.Next.CheckIns, Drops: f.Next.Drops, Code: &code, Output: out.String()}
	if f.Next.ExitNull {
		run.Code = nil
	}
	if f.Runs == nil {
		f.Runs = map[string]*fakeRun{}
	}
	f.Runs[address] = run
	saveFake(dir, f)
	if f.Next.RunLost {
		return hcFail("unavailable", "lost the line to "+m.Name+" during the call")
	}
	return printJSON(map[string]any{"address": address})
}

// listed is the terminal of this name that `ls` shows in the caller's session.
func (f *fakeHc) listed(name string) *fakeTerm {
	list := f.Listed[os.Getenv("HC_SESSION")]
	if i := slices.IndexFunc(list, func(t fakeTerm) bool { return t.Name == name }); i >= 0 {
		return &list[i]
	}
	return nil
}

// fakeFollow is `hc get`, `wait` and `read` of a long run.
func fakeFollow(dir string, f *fakeHc, args []string) int {
	address := args[1]
	machine, _, _ := strings.Cut(address, "/")
	if m := f.find(machine); m != nil {
		time.Sleep(m.Stall)
		if m.ErrKind != "" {
			return hcFail(m.ErrKind, m.ErrMessage)
		}
	}
	run := f.Runs[address]
	if t := f.listed(address); run == nil && t != nil && args[0] == "get" {
		return printJSON(t)
	}
	if run == nil {
		return hcFail("not_found", "no terminal "+address)
	}
	switch args[0] {
	case "get":
		state := "finished"
		if run.Live {
			state = "live"
		}
		return printJSON(map[string]any{"address": address, "state": state, "exit_code": run.Code})
	case "read":
		if f.Next.ReadGone {
			return hcFail("not_found", "no terminal "+address)
		}
		fmt.Print(run.Output)
		return 0
	}
	switch {
	case f.Next.WaitGone:
		return hcFail("not_found", "no terminal "+address)
	case run.Drops > 0:
		run.Drops--
		saveFake(dir, f)
		return hcFail("unavailable", "lost the line to "+machine+" during the call")
	case run.CheckIns > 0:
		run.CheckIns--
		saveFake(dir, f)
		return printJSON(map[string]any{"ended": false, "reason": "timeout", "exit_code": nil})
	}
	run.Live = false
	saveFake(dir, f)
	return printJSON(map[string]any{"ended": true, "reason": "exit", "exit_code": run.Code})
}
