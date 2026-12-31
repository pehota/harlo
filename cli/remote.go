// Everything harlo does with another machine goes through here: hc, and plain ssh when the two hc
// cannot talk to each other (docs/delegation/machines.md §1, §5). No message from here names hc.
package main

import (
	"bytes"
	"cmp"
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"golang.org/x/sys/unix"
)

var (
	// readTimeout is the time a read gets on the other machine; a var so tests can shorten it.
	readTimeout = 20 * time.Second
	// execSlack is what hc itself may add to it: waiting for the connection and ending the program.
	execSlack = 40 * time.Second
)

// hcMachine is one entry of `hc machine ls`.
type hcMachine struct {
	ID     string `json:"id"`
	Name   string `json:"name"`
	State  string `json:"state"`
	Target string `json:"target"`
	Via    bool   `json:"via"`
}

type failureKind string

const (
	notReachable failureKind = "not_reachable" // nothing was sent
	mayHaveRun   failureKind = "may_have_run"
	notInstalled failureKind = "not_installed"
	notBuilt     failureKind = "not_built"
	needsUpdate  failureKind = "needs_update" // the two hc cannot talk; nothing was sent
	tooOld       failureKind = "too_old"      // harlo there does not know the command
)

// remoteError is why a call to another machine gave no result of the command.
type remoteError struct {
	Kind    failureKind
	Machine string
	Cause   string
	Root    string // notBuilt: the checkout there
	Code    string // the connection's own error kind, "" when the failure is not one of it
	Said    string // everything plain ssh wrote, when it did not get through
}

func (e *remoteError) Error() string {
	switch e.Kind {
	case notReachable:
		return fmt.Sprintf("%s: not reachable, nothing was sent: %s", e.Machine, e.Cause)
	case mayHaveRun:
		return fmt.Sprintf("%s: the command may have run, check before you repeat it: %s", e.Machine, e.Cause)
	case notInstalled:
		return e.Machine + ": harlo is not installed there"
	case notBuilt:
		return fmt.Sprintf("%s: harlo there is not built (checkout %s)", e.Machine, e.Root)
	case tooOld:
		return fmt.Sprintf("%s: harlo there is older and cannot do this: run `harlo update --machine %s`", e.Machine, e.Machine)
	}
	return fmt.Sprintf("%s: harlo there and harlo here cannot talk to each other: run `harlo version --machine %s`", e.Machine, e.Machine)
}

// exitCode is what a command for another machine exits with when it failed this way.
func (e *remoteError) exitCode() int {
	switch e.Kind {
	case mayHaveRun:
		return 4
	case notInstalled, notBuilt, tooOld:
		return 5
	}
	return 3
}

// Is: a harlo too old for a command of the board is an incompatible one (machines.md §6).
func (e *remoteError) Is(target error) bool { return target == errIncompatible && e.Kind == tooOld }

// thereError is a command that ran on another machine and failed.
type thereError struct {
	Machine string
	Code    int
	Cause   string
}

func (e *thereError) Error() string { return e.Machine + ": " + e.Cause }

// usageExit is what harlo exits with when it does not know the command line.
const usageExit = 2

// askThere runs `harlo <args> --json` on m and returns what it printed. A failure is a *remoteError when
// the command gave no result, else a *thereError with its code and cause.
func askThere(m hcMachine, args ...string) ([]byte, error) { return askWithin(m, readTimeout, args...) }

// askWithin is askThere with the time the command gets there. --json goes before a `--`, after which
// nothing is a flag any more.
func askWithin(m hcMachine, timeout time.Duration, args ...string) ([]byte, error) {
	flagsEnd := slices.Index(args, "--")
	if flagsEnd < 0 {
		flagsEnd = len(args)
	}
	res, err := runHarlo(m, slices.Insert(slices.Clone(args), flagsEnd, "--json"), timeout)
	switch {
	case err != nil:
		return nil, err
	case res.Code == usageExit:
		return nil, &remoteError{Kind: tooOld, Machine: m.Name}
	case res.Code != 0:
		cause := strings.TrimPrefix(strings.TrimSpace(string(res.Stderr)), "harlo: ")
		return nil, &thereError{Machine: m.Name, Code: res.Code, Cause: plain(cause)}
	}
	return res.Stdout, nil
}

// fromThere is a command for another machine. Piped, what the command printed there passes through;
// for a person, text words it.
func (c console) fromThere(machine string, args []string, text func(stdout []byte) error) int {
	m, err := findMachine(machine)
	if err != nil {
		return c.fail(err)
	}
	out, err := askThere(m, args...)
	switch {
	case err != nil:
		return c.fail(err)
	case c.JSON:
		c.Out.Write(out)
		return 0
	}
	if err := text(out); err != nil {
		return c.fail(fmt.Errorf("%s: %w", machine, err))
	}
	return 0
}

// remoteResult is a command that ran there and ended by itself.
type remoteResult struct {
	Code   int
	Stdout []byte
	Stderr []byte
}

// harloFind is the sh function that looks for harlo on the machine it runs on (machines.md §1). It sets
// harlo_bin to the program and harlo_root to the checkout; either can stay empty.
const harloFind = `harlo_checkout() {
	[ -f "$1/skills/delegate/SKILL.md" ] && harlo_root=$(cd "$1" && pwd -P)
}
harlo_find() {
	harlo_bin= harlo_root=
	harlo_link=$HOME/.local/bin/harlo
	if [ -L "$harlo_link" ]; then
		harlo_to=$(readlink "$harlo_link")
		case $harlo_to in /*) ;; *) harlo_to=$HOME/.local/bin/$harlo_to ;; esac
		case $harlo_to in */cli/harlo) harlo_checkout "${harlo_to%/cli/harlo}" ;; esac
	fi
	if [ -f "$harlo_link" ] && [ -x "$harlo_link" ]; then
		harlo_bin=$harlo_link
	fi
	[ -n "$harlo_root" ] && return
	harlo_skill=$(cd "$HOME/.claude/skills/delegate" 2>/dev/null && pwd -P) || return 0
	harlo_checkout "${harlo_skill%/skills/delegate}"
	if [ -z "$harlo_bin" ] && [ -n "$harlo_root" ] && [ -x "$harlo_root/cli/harlo" ]; then
		harlo_bin=$harlo_root/cli/harlo
	fi
}
`

// What a script of ours says on stdout, with scriptExit, when it could not start the program.
const (
	scriptExit      = 97
	saysNoHarlo     = "harlo-remote: not installed\n"
	saysNotBuilt    = "harlo-remote: not built "
	saysToolMissing = "harlo-remote: no such program\n"
)

const harloRun = harloFind + `harlo_run() {
	harlo_find
	if [ -n "$harlo_bin" ]; then
		PATH=$HOME/.local/bin:$PATH
		HARLO_ELSEWHERE=1
		export PATH HARLO_ELSEWHERE
		exec "$harlo_bin" "$@"
	fi
	if [ -n "$harlo_root" ]; then
		printf 'harlo-remote: not built %s\n' "$harlo_root"
	else
		echo 'harlo-remote: not installed'
	fi
	exit 97
}
`

// harloOutcome turns what harloRun said instead of running harlo into its failure.
func harloOutcome(m hcMachine, res remoteResult, err error) (remoteResult, error) {
	if err != nil || res.Code != scriptExit {
		return res, err
	}
	said := string(res.Stdout)
	if said == saysNoHarlo {
		return remoteResult{}, &remoteError{Kind: notInstalled, Machine: m.Name}
	}
	if root, ok := strings.CutPrefix(said, saysNotBuilt); ok {
		return remoteResult{}, &remoteError{Kind: notBuilt, Machine: m.Name, Root: strings.TrimSuffix(root, "\n")}
	}
	return res, nil
}

// runHarlo runs `harlo <args>` on m. A command that ran and failed is a result with its code and no error.
func runHarlo(m hcMachine, args []string, timeout time.Duration) (remoteResult, error) {
	res, err := execOn(m, append([]string{"sh", "-c", harloRun + `harlo_run "$@"`, "harlo"}, args...), timeout)
	return harloOutcome(m, res, err)
}

// toolOn is the argument list that runs a program there with ~/.local/bin in front of PATH, or says
// that there is no such program.
func toolOn(argv ...string) []string {
	const script = `PATH=$HOME/.local/bin:$PATH
export PATH
command -v "$1" >/dev/null 2>&1 || { echo 'harlo-remote: no such program'; exit 97; }
exec "$@"`
	return append([]string{"sh", "-c", script, "harlo"}, argv...)
}

// execOn runs argv on m without a terminal. hc ends it after timeout, at most 600 s.
func execOn(m hcMachine, argv []string, timeout time.Duration) (remoteResult, error) {
	seconds := max(1, int(timeout.Seconds()))
	args := append([]string{"exec", "--on", m.Name, "--json", "--timeout", strconv.Itoa(seconds), "--"}, argv...)
	ctx, cancel := context.WithTimeout(context.Background(), timeout+execSlack)
	defer cancel()
	var stdout, stderr bytes.Buffer
	cmd := hcCommandContext(ctx, machinesSession(), args...)
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err := cmd.Run()
	lost := func(cause string) (remoteResult, error) {
		return remoteResult{}, &remoteError{Kind: mayHaveRun, Machine: m.Name, Cause: cause}
	}
	switch {
	case ctx.Err() != nil:
		return lost("no answer in time")
	case errors.Is(err, exec.ErrNotFound):
		return remoteResult{}, &remoteError{Kind: notReachable, Machine: m.Name, Cause: setupIncomplete}
	case err != nil:
		return remoteResult{}, hcFailure(m.Name, stderr.Bytes())
	}
	var out struct {
		Code           *int
		Stdout, Stderr []byte // base64 in the JSON
		TimedOut       bool   `json:"timed_out"`
	}
	switch {
	case json.Unmarshal(stdout.Bytes(), &out) != nil:
		return lost("the answer could not be read")
	case out.TimedOut:
		return lost(fmt.Sprintf("it did not finish within %d s", seconds))
	case out.Code == nil:
		return lost("it was stopped by a signal")
	}
	return remoteResult{Code: *out.Code, Stdout: out.Stdout, Stderr: out.Stderr}, nil
}

// setupBroken stands for a cause that names what harlo hides.
const setupBroken = "harlo's setup on this machine does not work: run `harlo install --check`"

const setupIncomplete = "harlo's setup on this machine is incomplete: run `harlo install`"

// namesHc finds text that would show the user what harlo hides.
var namesHc = regexp.MustCompile(`(?i)(^|[^a-z])hc([^a-z]|$)|herdr|protocol generation`)

// hcError is what hc writes to stderr when it fails.
type hcError struct{ Kind, Message string }

func readHcError(stderr []byte) hcError {
	text := bytes.TrimSpace(stderr)
	// The error is the last line; progress may stand before it.
	last := text[bytes.LastIndexByte(text, '\n')+1:]
	for _, candidate := range [][]byte{text, last} {
		var out struct{ Error hcError }
		if json.Unmarshal(candidate, &out) == nil && out.Error != (hcError{}) {
			return out.Error
		}
	}
	return hcError{Message: strings.Join(strings.Fields(string(stderr)), " ")}
}

// readable is a cause in words: a part that arrives as an error in JSON gives its message, and the
// whole is "" when there is none to give.
func readable(cause string) string {
	i := strings.Index(cause, `{"`)
	if i < 0 {
		return cause
	}
	var out struct {
		Message string
		Error   struct{ Message string }
	}
	if json.NewDecoder(strings.NewReader(cause[i:])).Decode(&out) != nil {
		return ""
	}
	message := readable(cmp.Or(out.Error.Message, out.Message))
	if message == "" {
		return ""
	}
	return cause[:i] + message
}

// plain is the cause of a failed command, fit to show: in words, on one line and naming nothing hidden.
func plain(cause string) string {
	cause = strings.Join(strings.Fields(readable(cause)), " ")
	if cause == "" || namesHc.MatchString(cause) {
		return hiddenCause
	}
	return cause
}

// hiddenCause is a cause that is missing or names what harlo hides.
const hiddenCause = "it failed"

// neutral passes a cause on when it names nothing hidden, else says only that the connection failed.
func neutral(name, kind, cause string) string {
	if cause = readable(cause); cause != "" && !namesHc.MatchString(cause) {
		return cause
	}
	text := "the connection to " + name + " failed"
	if kind != "" && !namesHc.MatchString(strings.ReplaceAll(kind, "_", " ")) {
		text += " (" + kind + ")"
	}
	return text
}

// hcFailure words hc's own error. Only what hc says was not sent counts as not sent.
func hcFailure(name string, stderr []byte) *remoteError {
	e := readHcError(stderr)
	f := &remoteError{Kind: mayHaveRun, Machine: name, Cause: neutral(name, e.Kind, e.Message), Code: e.Kind}
	why, unreachable := strings.CutPrefix(e.Message, name+" is unreachable")
	switch {
	case e.Kind == "needs_update":
		f.Kind, f.Cause = needsUpdate, ""
	case e.Kind == "machine_unknown":
		f.Kind, f.Cause = notReachable, "no machine is known as "+name
	case e.Kind == "unreachable":
		f.Kind = notReachable
	case e.Kind == "needs_login" || e.Kind == "unavailable" && strings.HasPrefix(e.Message, name+" needs a login"):
		f.Kind, f.Cause = notReachable, "it needs a login: run `harlo machine login "+name+"`"
	case e.Kind == "unavailable" && unreachable:
		f.Kind, f.Cause = notReachable, neutral(name, "unreachable", strings.TrimPrefix(why, ": "))
	case e.Kind == "unavailable" && strings.HasPrefix(e.Message, "still connecting to "):
		f.Kind, f.Cause = notReachable, "still connecting; try again in a moment"
	}
	return f
}

// sshTarget is a target with a port in the form ssh takes it, as hc does it.
func sshTarget(target string) string {
	_, host, found := strings.Cut(target, "@")
	if !found {
		host = target
	}
	name, port, found := strings.Cut(host, ":")
	if _, err := strconv.ParseUint(port, 10, 16); !found || name == "" || err != nil || strings.HasPrefix(target, "ssh://") {
		return target
	}
	return "ssh://" + target
}

// shellWords quotes arguments for a script that a shell reads.
func shellWords(args []string) string {
	quoted := make([]string, len(args))
	for i, a := range args {
		quoted[i] = "'" + strings.ReplaceAll(a, "'", `'\''`) + "'"
	}
	return strings.Join(quoted, " ")
}

// runHarloSSH runs `harlo <args>` on m over plain ssh, to the address hc has for it. With tty, ssh may
// ask the user for a password or show a link, and what comes on stderr is shown as it comes. The script
// goes on stdin, so nothing is quoted for the shell the user logs in with there.
func runHarloSSH(m hcMachine, args []string, tty bool) (remoteResult, error) {
	script := harloRun + "harlo_run " + shellWords(args) + " </dev/null\n"
	res, err := overSSH(m, sshScript{Script: script, TTY: tty})
	return harloOutcome(m, res, err)
}

type sshScript struct {
	Script  string
	TTY     bool
	Timeout time.Duration // 0: the usual one for a read, or for a user who types
}

func overSSH(m hcMachine, s sshScript) (remoteResult, error) {
	timeout := readTimeout
	options := []string{"-T"}
	if s.TTY {
		timeout = 5 * time.Minute
	} else {
		options = append(options, "-o", "BatchMode=yes", "-o", "ConnectTimeout=10")
	}
	timeout = cmp.Or(s.Timeout, timeout)
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	var cmd *exec.Cmd
	if m.Via {
		cmd = exec.CommandContext(ctx, "sh", "-c", m.Target+` "$1"`, "via", "sh -s")
	} else {
		cmd = exec.CommandContext(ctx, "ssh", append(options, sshTarget(m.Target), "sh -s")...)
	}
	cmd.WaitDelay = cmdWaitDelay
	cmd.Stdin = strings.NewReader(s.Script)
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if s.TTY {
		cmd.Stderr = io.MultiWriter(os.Stderr, &stderr)
	}
	err := cmd.Run()
	var exit *exec.ExitError
	switch {
	case ctx.Err() != nil:
		return remoteResult{}, &remoteError{Kind: mayHaveRun, Machine: m.Name, Cause: "no answer in time"}
	case err != nil && !errors.As(err, &exit):
		return remoteResult{}, &remoteError{Kind: notReachable, Machine: m.Name, Cause: neutral(m.Name, "", err.Error())}
	case cmd.ProcessState.ExitCode() == 255:
		lines := strings.Split(strings.TrimSpace(stderr.String()), "\n")
		return remoteResult{}, &remoteError{Kind: notReachable, Machine: m.Name, Cause: neutral(m.Name, "ssh", lines[len(lines)-1]), Said: stderr.String()}
	case cmd.ProcessState.ExitCode() < 0:
		return remoteResult{}, &remoteError{Kind: mayHaveRun, Machine: m.Name, Cause: "the connection was stopped by a signal"}
	}
	res := remoteResult{Code: cmd.ProcessState.ExitCode(), Stdout: stdout.Bytes(), Stderr: stderr.Bytes()}
	if s.TTY {
		res.Stderr = nil // already shown
	}
	return res, nil
}

// route is the way to one machine: through hc, or over plain ssh when the two hc cannot talk.
type route struct {
	m        hcMachine
	ssh, tty bool
}

// harlo runs `harlo <args>` there.
func (r route) harlo(args ...string) (remoteResult, error) {
	if r.ssh {
		return runHarloSSH(r.m, args, r.tty)
	}
	return runHarlo(r.m, args, readTimeout)
}

// sh runs a sh script there with these arguments.
func (r route) sh(script string, timeout time.Duration, args ...string) (remoteResult, error) {
	if r.ssh {
		// sh reads the script from stdin, so the arguments are set in the script.
		return overSSH(r.m, sshScript{Script: "set -- " + shellWords(args) + "\n" + script, TTY: r.tty, Timeout: timeout})
	}
	return execOn(r.m, append([]string{"sh", "-c", script, "harlo"}, args...), timeout)
}

// Long work runs in a terminal there with a fixed name per action, so a second caller finds it.
const (
	installRun = "harlo-install"
	updateRun  = "harlo-update"
)

var (
	// waitCheckIn is how long one wait lasts before it reports that the program still runs.
	waitCheckIn = time.Minute
	// waitPause stands between two waits, or two tries while the line is down.
	waitPause = time.Second
	// lineWait is how long the line may stay down: the other side restarts its connections in a run.
	lineWait = 2 * time.Minute
)

// longPrelude is what a script of long work starts with.
const longPrelude = `PATH=$HOME/.local/bin:$PATH
HARLO_ELSEWHERE=1
export PATH HARLO_ELSEWHERE
cd "$HOME"
`

// longRun is one run of long work on a machine. Its text goes to out. ctx ends when the user
// interrupts, which leaves the run there going.
type longRun struct {
	ctx  context.Context
	out  io.Writer
	m    hcMachine
	name string
}

// longResult is how a long run ended: Code is nil when a signal ended it.
type longResult struct {
	Code *int
	Text string // what it wrote, "" when another caller read it first
	Gone bool   // another caller read and removed it first
}

func (r longResult) ok() bool { return r.Code != nil && *r.Code == 0 }

// interruptible runs long work that ctrl+c stops watching, not running.
func interruptible(out io.Writer, m hcMachine, name string, do func(longRun) error) error {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	return do(longRun{ctx: ctx, out: out, m: m, name: name})
}

func (r longRun) address() string { return r.m.Name + "/" + r.name }

// call runs one hc command about a run.
func (r longRun) call(timeout time.Duration, args ...string) ([]byte, *hcError) {
	ctx, cancel := context.WithTimeout(r.ctx, timeout)
	defer cancel()
	var stdout, stderr bytes.Buffer
	cmd := hcCommandContext(ctx, machinesSession(), args...)
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err := cmd.Run()
	switch {
	case ctx.Err() != nil:
		return nil, &hcError{Message: "no answer in time"}
	case errors.Is(err, exec.ErrNotFound):
		return nil, &hcError{Kind: "setup", Message: setupIncomplete}
	case err != nil:
		e := readHcError(stderr.Bytes())
		return nil, &e
	}
	return stdout.Bytes(), nil
}

// pause waits before the next try; false when the user interrupted.
func (r longRun) pause() bool {
	select {
	case <-r.ctx.Done():
		return false
	case <-time.After(waitPause):
		return true
	}
}

// patiently repeats a call while the line to the machine may only be down for a while.
func (r longRun) patiently(timeout time.Duration, args ...string) ([]byte, *hcError) {
	var downSince time.Time
	for {
		out, e := r.call(timeout, args...)
		if e == nil || !slices.Contains([]string{"", "unavailable", "unreachable"}, e.Kind) {
			return out, e
		}
		if downSince.IsZero() {
			downSince = time.Now()
		}
		if time.Since(downSince) > lineWait || !r.pause() {
			return nil, e
		}
	}
}

// lost is the failure when a run that started cannot be followed.
func (r longRun) lost() error {
	cause := "it may still be running, run the same command again to see its result"
	if r.ctx.Err() != nil {
		cause = "stopped watching; the run there keeps going, run the same command again to see its result"
	}
	return &remoteError{Kind: mayHaveRun, Machine: r.m.Name, Cause: cause}
}

// refused is hc's own error for a call that started nothing.
func (r longRun) refused(e hcError) error {
	text, _ := json.Marshal(map[string]hcError{"error": e})
	f := hcFailure(r.m.Name, text)
	if f.Kind == mayHaveRun {
		f.Kind = notReachable
	}
	return f
}

// there looks the run up by its name; found is false when there is no terminal of that name.
func (r longRun) there() (found, live bool, code *int, e *hcError) {
	out, e := r.call(cmdTimeout+execSlack, "get", "--json", r.address())
	if e != nil {
		if e.Kind == "not_found" {
			e = nil
		}
		return false, false, nil, e
	}
	var t struct {
		State    string `json:"state"`
		ExitCode *int   `json:"exit_code"`
	}
	if json.Unmarshal(out, &t) != nil {
		return false, false, nil, &hcError{Message: "the answer could not be read"}
	}
	return true, t.State == "live", t.ExitCode, nil
}

// earlier deals with a run of this name that is there already: a live one is waited on and is the
// result, a finished one is shown and removed. A nil result means: start one.
func (r longRun) earlier() (*longResult, error) {
	found, live, code, e := r.there()
	switch {
	case e != nil:
		return nil, r.refused(*e)
	case !found:
		return nil, nil
	case live:
		fmt.Fprintf(r.out, "A run is already going on %s, waiting for it.\n", r.m.Name)
		res, err := r.follow()
		return &res, err
	}
	res := longResult{Code: code}
	fmt.Fprintf(r.out, "An earlier run on %s %s:\n", r.m.Name, outcome(res))
	return nil, r.collect(&res)
}

func outcome(r longResult) string {
	if r.ok() {
		return "succeeded"
	}
	return "failed"
}

// run starts argv there and follows it to its end.
func (r longRun) run(argv []string) (longResult, error) {
	args := append([]string{"run", "--on", r.m.Name, "--bg", "--no-parent", "--name", r.name, "--json", "--"}, argv...)
	if _, e := r.call(cmdTimeout+execSlack, args...); e != nil {
		// It may have started all the same; the name finds it.
		var found bool
		var lookup *hcError
		for since := time.Now(); ; {
			if found, _, _, lookup = r.there(); lookup == nil || time.Since(since) > lineWait || !r.pause() {
				break
			}
		}
		switch {
		case lookup != nil:
			return longResult{}, r.lost()
		case !found && e.Kind == "name_taken":
			return longResult{}, &remoteError{Kind: mayHaveRun, Machine: r.m.Name, Cause: "another caller ran it just now: look at the task"}
		case !found:
			return longResult{}, r.refused(*e)
		case e.Kind == "name_taken":
			fmt.Fprintf(r.out, "A run is already going on %s, waiting for it.\n", r.m.Name)
		}
	}
	return r.follow()
}

// follow waits for the run to end, then shows its text and removes the terminal.
func (r longRun) follow() (longResult, error) {
	seconds := strconv.Itoa(max(1, int(waitCheckIn.Seconds())))
	for {
		out, e := r.patiently(waitCheckIn+execSlack, "wait", "--json", "--timeout", seconds, r.address())
		var wait struct {
			Ended    bool `json:"ended"`
			ExitCode *int `json:"exit_code"`
		}
		if e != nil && e.Kind == "not_found" {
			return longResult{}, &remoteError{Kind: mayHaveRun, Machine: r.m.Name, Cause: "another caller saw it end before its result came here: look at the task"}
		}
		if e != nil || json.Unmarshal(out, &wait) != nil {
			return longResult{}, r.lost()
		}
		if wait.Ended {
			res := longResult{Code: wait.ExitCode}
			err := r.collect(&res)
			return res, err
		}
		if !r.pause() {
			return longResult{}, r.lost()
		}
	}
}

// collect shows the text of a finished run, keeps it in res and removes its terminal. Text that cannot
// be read stays there for the next time.
func (r longRun) collect(res *longResult) error {
	out, e := r.patiently(cmdTimeout+execSlack, "read", "--lines", "2000", r.address())
	if e != nil && e.Kind == "not_found" {
		res.Gone = true
		fmt.Fprintln(r.out, "The text of this run was shown to the other caller that waited for it.")
		return nil
	}
	if e != nil {
		return &remoteError{Kind: mayHaveRun, Machine: r.m.Name, Cause: "it ended, but what it said cannot be read; run the same command again to see it"}
	}
	res.Text = string(out)
	var shown strings.Builder
	for line := range strings.Lines(res.Text) {
		if !strings.HasPrefix(line, "harlo-remote: ") {
			shown.WriteString(line)
		}
	}
	io.WriteString(r.out, withoutHidden(shown.String(), r.m.Name))
	if _, e := r.patiently(cmdTimeout+execSlack, "rm", r.address()); e != nil && e.Kind != "not_found" {
		fmt.Fprintf(r.out, "The finished run is still listed on %s.\n", r.m.Name)
	}
	return nil
}

// withoutHidden leaves out the lines that name what harlo hides, which an older harlo there still prints.
func withoutHidden(text, machine string) string {
	var kept strings.Builder
	var left bool
	for line := range strings.Lines(text) {
		if namesHc.MatchString(line) {
			left = true
			continue
		}
		kept.WriteString(line)
	}
	if left {
		fmt.Fprintf(&kept, "(some lines are left out: run `harlo install` on %s itself to see them)\n", machine)
	}
	return kept.String()
}

// machinesSession is the hc session the machines are registered in: never the caller's.
func machinesSession() string {
	if s := os.Getenv("HARLO_MACHINES_SESSION"); s != "" {
		return s
	}
	return "default"
}

// connectError is a failed change to the connections, with the kind for the caller to act on.
type connectError struct {
	Kind, Text string
	stderr     []byte // what a failed call wrote
}

func (e *connectError) Error() string { return e.Text }

// hcLocal runs an hc call about the machines themselves and returns its JSON.
func hcLocal(timeout time.Duration, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	var stdout, stderr bytes.Buffer
	cmd := hcCommandContext(ctx, machinesSession(), args...)
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err := cmd.Run()
	switch {
	case ctx.Err() != nil:
		return nil, &connectError{Kind: "timeout", Text: "no answer in time"}
	case errors.Is(err, exec.ErrNotFound):
		return nil, &connectError{Kind: "setup", Text: setupIncomplete}
	case err != nil:
		e := readHcError(stderr.Bytes())
		text := readable(e.Message)
		if text == "" || namesHc.MatchString(text) {
			text = "it failed"
			if kind := strings.ReplaceAll(e.Kind, "_", " "); e.Kind != "" && !namesHc.MatchString(kind) {
				text += " (" + e.Kind + ")"
			}
		}
		return nil, &connectError{e.Kind, text, stderr.Bytes()}
	}
	return stdout.Bytes(), nil
}

func listMachines() ([]hcMachine, error) {
	out, err := hcLocal(cmdTimeout, "machine", "ls", "--json")
	var list struct{ Machines []hcMachine }
	if err == nil {
		err = json.Unmarshal(out, &list)
	}
	if err != nil {
		return nil, fmt.Errorf("cannot read the machines: %w", err)
	}
	return list.Machines, nil
}

// findMachine is the machine of that name; one that is not known is not reachable.
func findMachine(name string) (hcMachine, error) {
	machines, err := listMachines()
	if err != nil {
		return hcMachine{}, &remoteError{Kind: notReachable, Machine: name, Cause: err.Error()}
	}
	for _, m := range machines {
		if m.Name == name {
			return m, nil
		}
	}
	return hcMachine{}, &remoteError{Kind: notReachable, Machine: name, Cause: "no machine is known as " + name}
}

// registerQuietly adds a connection without a terminal, so nothing is asked. With install it also puts
// there what is needed to reach the machine.
func registerQuietly(target string, install bool) (hcMachine, error) {
	args, timeout := []string{"machine", "add", "--json"}, 2*time.Minute
	if install {
		args, timeout = append(args, "--install"), 10*time.Minute
	}
	out, err := hcLocal(timeout, append(args, "--", target)...)
	var m hcMachine
	if err == nil {
		err = json.Unmarshal(out, &m)
	}
	return m, err
}

// onTerminal runs hc on the user's terminal. Its result text goes to the returned bytes, not the screen.
// asked is called for a question that is not shown; nil when there is none to expect.
func onTerminal(c console, asked func(), args ...string) ([]byte, error) {
	var stdout bytes.Buffer
	cmd := hcCommand(machinesSession(), args...)
	cmd.Stdin, cmd.Stdout = c.In, &stdout
	err := runShowing(cmd, c.Err, asked)
	return stdout.Bytes(), err
}

// shownWait is how long text without a newline, such as a prompt or a link, waits for the rest.
const shownWait = 100 * time.Millisecond

// runShowing runs cmd and passes what it writes to stderr on to out, without what harlo hides. Its
// stderr is a terminal of our own: without one hc does not ask for a login. asked is called when text
// that is left out waits without a newline: a question the user cannot see.
func runShowing(cmd *exec.Cmd, out io.Writer, asked func()) error {
	master, slave, err := openPty()
	if err != nil {
		return err
	}
	defer master.Close()
	// Held open to the end, so that nothing of what was written is lost.
	defer slave.Close()
	cmd.Stderr = slave
	if err := cmd.Start(); err != nil {
		return err
	}
	ended := make(chan error, 1)
	go func() { ended <- cmd.Wait() }()

	show := func(line []byte) {
		if !namesHc.Match(line) && !isHcError(line) {
			out.Write(line)
		}
	}
	var pending []byte
	var over bool
	buf := make([]byte, 4096)
	fd := int(master.Fd())
	for {
		ready, _ := unix.Poll([]unix.PollFd{{Fd: int32(fd), Events: unix.POLLIN}}, int(shownWait.Milliseconds()))
		if ready > 0 {
			if n, _ := unix.Read(fd, buf); n > 0 {
				pending = append(pending, buf[:n]...)
				for end := bytes.IndexByte(pending, '\n'); end >= 0; end = bytes.IndexByte(pending, '\n') {
					show(pending[:end+1])
					pending = pending[end+1:]
				}
				continue
			}
		}
		if len(pending) > 0 {
			show(pending)
			if asked != nil && namesHc.Match(pending) {
				asked()
			}
			pending = nil
		}
		if over {
			return err
		}
		select {
		case err = <-ended:
			over = true // one more round takes what is still there
		default:
		}
	}
}

// isHcError says whether a line is hc's own error, which the caller words itself.
func isHcError(line []byte) bool {
	var out struct{ Error hcError }
	return json.Unmarshal(bytes.TrimSpace(line), &out) == nil && out.Error != (hcError{})
}

// registerOnTerminal adds a connection with the user there to log in. With install it also puts there
// what is needed to reach the machine.
func registerOnTerminal(c console, target string, install bool) (hcMachine, error) {
	args := []string{"machine", "add", "--json"}
	var asked func()
	if install {
		args = append(args, "--install")
	} else {
		// hc offers to put itself there when it finds none it can use, in words the user would not see.
		// This terminal answers no, and only once asked: hc drops what was typed before its question.
		// ssh reads a password from the user's own terminal.
		master, slave, err := openPty()
		if err != nil {
			return hcMachine{}, err
		}
		defer master.Close()
		defer slave.Close()
		c.In, asked = slave, func() { master.WriteString("n\n") }
	}
	out, err := onTerminal(c, asked, append(args, "--", target)...)
	var m hcMachine
	if err == nil {
		err = json.Unmarshal(out, &m)
	}
	return m, err
}

// sshLogin logs in to a machine's connection on the user's terminal.
func sshLogin(c console, name string) error {
	_, err := onTerminal(c, nil, "machine", "login", "--", name)
	return err
}

// remoteTerminal is a terminal on another machine that the user is attached to.
type remoteTerminal struct {
	m    hcMachine
	name string
	argv []string
	// ended, when set, says after the user is back why the program failed; the terminal is still there.
	ended func(address string) error
	// left is what a terminal that could not be removed leaves open there, in the user's words.
	left string
	// after runs what is left to do once the user is back; nil runs it at once.
	after func(cleanUp func() error) error
}

// leftOpenError is a terminal that was opened there and could not be removed, as when the line was lost.
type leftOpenError struct{ Machine, Name, What string }

func (e *leftOpenError) Error() string {
	return fmt.Sprintf("the line to %s was lost: %s may still be open there", e.Machine, e.What)
}

// lineDown says whether a call about a terminal failed on the way there.
func lineDown(err error) bool {
	var failed *connectError
	return errors.As(err, &failed) && slices.Contains(
		[]string{"", "timeout", "unavailable", "unreachable", "needs_login", "needs_update", "setup"}, failed.Kind)
}

// removeThere ends the program of a terminal there and removes it; one that is not there any more counts
// as removed. The repeats are for a program that is still ending, so a lost line ends them at once.
func removeThere(address string) error {
	_, err := hcLocal(cmdTimeout, "kill", address) // fails when it has finished already
	if lineDown(err) {
		return err
	}
	for range 10 {
		_, err = hcLocal(cmdTimeout, "rm", address)
		var failed *connectError
		if err == nil || errors.As(err, &failed) && failed.Kind == "not_found" {
			return nil
		}
		if lineDown(err) {
			break
		}
		time.Sleep(endingPause)
	}
	return err
}

// mayHaveStarted says whether a failed run of a terminal may have started it all the same.
func mayHaveStarted(machine string, err error) bool {
	var failed *connectError
	return errors.As(err, &failed) && failed.Kind != "setup" && hcFailure(machine, failed.stderr).Kind == mayHaveRun
}

// terminalOn runs t's program in a terminal on its machine, attaches the user to it and removes the
// terminal afterwards, so nothing it showed is kept. An interrupt ends the attach, not harlo, so that the
// terminal is still removed.
func terminalOn(c console, t remoteTerminal) error {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	m, name := t.m, t.name
	address := m.Name + "/" + name
	run := append([]string{"run", "--on", m.Name, "--bg", "--no-parent", "--name", name, "--json", "--"}, t.argv...)
	out, err := hcLocal(cmdTimeout+execSlack, run...)
	// A terminal a broken run left behind holds the name.
	var held *connectError
	if errors.As(err, &held) && held.Kind == "name_taken" {
		removeThere(address)
		out, err = hcLocal(cmdTimeout+execSlack, run...)
	}
	if err != nil {
		removed := removeThere(address) // it may have started all the same
		if mayHaveStarted(m.Name, err) {
			if removed != nil {
				return &leftOpenError{Machine: m.Name, Name: name, What: t.left}
			}
			return &remoteError{Kind: mayHaveRun, Machine: m.Name, Cause: err.Error()}
		}
		return fmt.Errorf("cannot open a terminal on %s: %w", m.Name, err)
	}
	var started struct{ Address string }
	if json.Unmarshal(out, &started) == nil && started.Address != "" {
		address = started.Address
	}
	attach := hcCommandContext(ctx, machinesSession(), "attach", address)
	attach.Cancel = func() error { return attach.Process.Signal(syscall.SIGTERM) } // it restores the screen
	attach.Stdin, attach.Stdout, attach.Stderr = c.In, c.Out, c.Err
	attachErr := attach.Run()
	cleanUp := func() error {
		var failed error
		if t.ended != nil {
			failed = t.ended(address)
		}
		if removeThere(address) != nil {
			return &leftOpenError{Machine: m.Name, Name: name, What: t.left}
		}
		if failed != nil {
			return failed
		}
		if attachErr != nil {
			return fmt.Errorf("cannot attach to the terminal on %s", m.Name)
		}
		return nil
	}
	if t.after != nil {
		return t.after(cleanUp)
	}
	return cleanUp()
}

// refusedTerminal words the connection's refusal to open a terminal.
func refusedTerminal(m hcMachine, err error) error {
	var refused *connectError
	if !errors.As(err, &refused) {
		return err
	}
	kind := notReachable
	if refused.Kind == "needs_update" {
		kind = needsUpdate
	}
	return &remoteError{Kind: kind, Machine: m.Name, Cause: refused.Text}
}

type terminalEnd struct {
	State    string `json:"state"`
	ExitCode *int   `json:"exit_code"`
}

func terminalState(address string) (t terminalEnd, err error) {
	out, err := hcLocal(cmdTimeout+execSlack, "get", "--json", address)
	if err == nil {
		err = json.Unmarshal(out, &t)
	}
	return t, err
}

// thereEnd is how harlo ended in a terminal there: its exit code and what it wrote.
type thereEnd struct {
	Code      int
	Text      string
	Otherwise string // the cause when it gave none
}

// failedThere is the failure of a harlo that ran in a terminal there and did not exit 0.
func failedThere(m hcMachine, end thereEnd) error {
	switch end.Code {
	case scriptExit:
		if _, err := harloOutcome(m, remoteResult{Code: scriptExit, Stdout: []byte(strings.TrimSpace(end.Text) + "\n")}, nil); err != nil {
			return err
		}
	case usageExit:
		return &remoteError{Kind: tooOld, Machine: m.Name}
	}
	cause := end.Otherwise
	for line := range strings.Lines(end.Text) {
		if text, ok := strings.CutPrefix(line, "harlo: "); ok {
			cause = plain(text)
		}
	}
	if end.Code == mayHaveRunExit {
		return &remoteError{Kind: mayHaveRun, Machine: m.Name, Cause: cause}
	}
	return &thereError{Machine: m.Name, Code: end.Code, Cause: fromHere(cause, m.Name)}
}

// mayHaveRunExit is what harlo exits with when what it was to do may have happened.
const mayHaveRunExit = 4

// writeTimeout is the time a short write gets there: the login check and the script behind it.
var writeTimeout = 50 * time.Second

// writeThere runs a short write on a machine. A *remoteError of kind mayHaveRun says that it may have
// happened; after any other failure nothing was changed.
func writeThere(machine string, args ...string) ([]byte, error) {
	return writeWithin(machine, writeTimeout, args...)
}

// writeWithin is writeThere with the time the command gets there.
func writeWithin(machine string, timeout time.Duration, args ...string) ([]byte, error) {
	m, err := findMachine(machine)
	if err != nil {
		return nil, err
	}
	out, err := askWithin(m, timeout, args...)
	var there *thereError
	if errors.As(err, &there) {
		there.Cause = fromHere(there.Cause, m.Name)
		if there.Code == mayHaveRunExit {
			return nil, &remoteError{Kind: mayHaveRun, Machine: m.Name, Cause: there.Cause}
		}
	}
	return out, err
}

// remoteWork is long work for a task on another machine: the harlo command there and its task.
type remoteWork struct {
	Machine string
	Words   []string // the command, without its operand
	ID      string
}

// shortHash is the number of hash bytes that end a shortened id.
const shortHash = 4

// workName is the terminal name of one action on one task: the same for every caller, at most 32
// characters of a-z0-9-_, and never that of another action or task. A shortened id is set off with _.
func workName(action, id string) string {
	if name := action + "-" + id; len(name) <= 32 && !notInAName.MatchString(id) {
		return name
	}
	sum := sha256.Sum256([]byte(id))
	hash := fmt.Sprintf("_%x", sum[:shortHash])
	task := notInAName.ReplaceAllString(strings.ToLower(id), "-")
	room := 32 - len(action) - 1 - len(hash)
	return action + "_" + task[:min(len(task), room)] + hash
}

// follow runs the work there as `harlo <words> -- <id>` in a terminal, or follows the run of it that is
// there already, and writes its text to out. Ending ctx stops the watching, not the run.
func (w remoteWork) follow(ctx context.Context, out io.Writer) error {
	m, err := findMachine(w.Machine)
	if err != nil {
		return err
	}
	// The terminal is named after the action alone: `task` in it would cut the id short.
	action := strings.TrimPrefix(strings.Join(w.Words, "-"), "task-")
	run := longRun{ctx: ctx, out: out, m: m, name: workName(action, w.ID)}
	result, err := run.earlier()
	if err == nil && result == nil {
		argv := append([]string{"sh", "-c", longPrelude + harloRun + `harlo_run "$@"`, "harlo"}, w.Words...)
		var started longResult
		started, err = run.run(append(argv, "--", w.ID))
		result = &started
	}
	switch {
	case err != nil:
		return err
	case result.Code == nil:
		return &remoteError{Kind: mayHaveRun, Machine: m.Name, Cause: "it was stopped by a signal there: look at the task"}
	case *result.Code != 0:
		otherwise := "it failed"
		if result.Gone {
			otherwise = "it failed, its text was shown to the other caller"
		}
		return failedThere(m, thereEnd{Code: *result.Code, Text: result.Text, Otherwise: otherwise})
	case slices.Equal(w.Words, landAction.words):
		fmt.Fprintf(out, "Push with: harlo task push %s --machine %s\n", w.ID, m.Name)
	}
	return nil
}

// trustOn runs `harlo task trust <id>` there in a terminal the user is attached to.
func trustOn(c console, machine, id string) error {
	m, err := findMachine(machine)
	if err != nil {
		return err
	}
	return refusedTerminal(m, terminalOn(c, remoteTerminal{
		m:    m,
		name: workName("trust", id),
		argv: []string{"sh", "-c", harloRun + `harlo_run "$@"`, "harlo", "task", "trust", "--", id},
		left: "the trust question",
		ended: func(address string) error {
			state, err := terminalState(address)
			switch {
			case err != nil:
				return &remoteError{Kind: mayHaveRun, Machine: m.Name, Cause: "cannot tell how it ended: " + err.Error()}
			case state.State == "live":
				return &thereError{Machine: m.Name, Code: 1, Cause: "the trust question was not finished"}
			case state.ExitCode == nil:
				return &thereError{Machine: m.Name, Code: 1, Cause: "the trust question was stopped by a signal"}
			case *state.ExitCode == 0:
				return nil
			}
			said, _ := hcLocal(cmdTimeout+execSlack, "read", "--lines", "50", address)
			return failedThere(m, thereEnd{Code: *state.ExitCode, Text: string(said), Otherwise: "the trust was not accepted"})
		},
	}))
}

// answersSSH says whether plain ssh gets through to a machine. With a user there, ssh may ask. What
// ssh says when it does not get through is shown as it is: a changed host key is the user's to deal with.
func answersSSH(c console, m hcMachine) bool {
	res, err := overSSH(m, sshScript{Script: "true\n", TTY: c.TTY})
	var remote *remoteError
	if errors.As(err, &remote) && !c.TTY { // with one, it was shown as it came
		io.WriteString(c.Err, remote.Said)
	}
	return err == nil && res.Code == 0
}

// removeConnection forgets a machine's connection.
func removeConnection(name string) error {
	_, err := hcLocal(cmdTimeout, "machine", "rm", "--json", "--", name)
	return err
}
