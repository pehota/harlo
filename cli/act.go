// The commands that act on a task: `harlo task new|answer|retry|land|drop|push|trust`,
// `request rm|requeue`, `intake rm` and `pr`, here and with --machine (docs/delegation/machines.md §2), and what the
// board calls for another machine.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"strings"
	"syscall"
	"time"
)

var (
	// requestTimeout is what request.sh gets; with the login check it stays under writeTimeout.
	requestTimeout = 40 * time.Second
	loginTimeout   = 8 * time.Second
)

// act runs one of these commands.
func act(c console, line commandLine) int {
	// Set when another machine asked for this run. What it starts must not believe the same of itself.
	elsewhere := os.Getenv("HARLO_ELSEWHERE") == "1"
	os.Unsetenv("HARLO_ELSEWHERE")
	switch line.Command {
	case "task new":
		return sendCommand(c, newRequest{Cwd: line.Repo, Text: line.Text}, sending{line.Machine, elsewhere})
	case "task answer":
		return answerCommand(c, newRequest{ID: line.Operand, Answer: true, Text: line.Text}, sending{line.Machine, elsewhere})
	case "task retry":
		return sendCommand(c, newRequest{ID: line.Operand, Text: "-"}, sending{line.Machine, elsewhere})
	case "request rm":
		if line.Flags["--failed"] {
			return smallCommand(c, smallAction{line, "request", "removed the failed Request", removeFailed})
		}
		return smallCommand(c, smallAction{line, "request", "removed the Request", removeRequest})
	case "request requeue":
		return smallCommand(c, smallAction{line, "request", "queued the Request again:", requeueFailed})
	case "intake rm":
		return smallCommand(c, smallAction{line, "intake", "removed the intake of", removeIntake})
	}
	if !validID(line.Operand) {
		return c.fail(fmt.Errorf("%q is not a task id", line.Operand))
	}
	switch line.Command {
	case "task trust":
		return trust(c, line.Operand, line.Machine)
	case "task push":
		if line.Machine != "" {
			return workCommand(c, remoteWork{line.Machine, []string{"task", "push"}, line.Operand})
		}
		return push(c, line.Operand, elsewhere)
	}
	a := map[string]action{"task land": landAction, "task drop": dropAction, "pr open": openPRAction, "pr merge": mergeAction}[line.Command]
	if line.Machine != "" {
		return workCommand(c, remoteWork{line.Machine, a.words, line.Operand})
	}
	return deliver(c, a, line.Operand, elsewhere)
}

// --- task new, answer, retry ---

// sending is where a Request goes from here: to another machine, or into this one's queue, which
// another machine may have asked for.
type sending struct {
	machine   string
	elsewhere bool
}

// check is what is refused before anything is sent or written.
func (r newRequest) check() error {
	switch {
	case strings.TrimSpace(r.Text) == "":
		return errors.New("the text is empty")
	case r.ID != "" && !validID(r.ID):
		return fmt.Errorf("%q is not a task id", r.ID)
	}
	return nil
}

// words is the harlo command that sends r on another machine. The operands stand after `--`.
func (r newRequest) words() ([]string, error) {
	switch {
	case r.ID == "" && r.Cwd == "":
		return []string{"task", "new", "--", r.Text}, nil
	case r.ID == "":
		if !filepath.IsAbs(r.Cwd) && r.Cwd != "~" && !strings.HasPrefix(r.Cwd, "~/") {
			return nil, fmt.Errorf("--repo %s: give the full path as it is on that machine, or one from ~/", r.Cwd)
		}
		return []string{"task", "new", "--repo", r.Cwd, "--", r.Text}, nil
	case r.Answer:
		return []string{"task", "answer", "--", r.ID, r.Text}, nil
	}
	return []string{"task", "retry", "--", r.ID}, nil
}

// requestOn sends r to a machine and returns what `harlo` there printed.
func requestOn(machine string, r newRequest) ([]byte, error) {
	if err := r.check(); err != nil {
		return nil, err
	}
	words, err := r.words()
	if err != nil {
		return nil, err
	}
	if r.Answer {
		return writeWithin(machine, answerTimeout, words...)
	}
	return writeThere(machine, words...)
}

// sendThere sends a new task, an answer or a retry to another machine. A *remoteError of kind
// mayHaveRun says that it may have arrived; after any other error nothing was sent.
func sendThere(machine string, r newRequest) error {
	_, err := requestOn(machine, r)
	return err
}

// sentReply says where a text went: into the queue as a Request, or to a waiting lead.
type sentReply struct {
	Request string `json:"request,omitempty"`
	Lead    string `json:"lead,omitempty"`
}

// mayHaveBeenSent is the end of a send whose outcome is not known, so it is not simply repeated.
func (c console) mayHaveBeenSent(check, cause string) int {
	fmt.Fprintf(c.Err, "harlo: may have been sent, check %s: %s\n", check, cause)
	return mayHaveRunExit
}

func sendCommand(c console, r newRequest, to sending) int {
	words := func(path string) string { return "sent: " + path }
	if to.machine != "" {
		out, err := requestOn(to.machine, r)
		var remote *remoteError
		switch {
		case errors.As(err, &remote) && remote.Kind == mayHaveRun:
			// Typed to a lead there: the harlo there says it already, and names the lead to check.
			if said, ok := strings.CutPrefix(remote.Cause, "may have been sent, check harlo lead attach "); ok {
				lead, cause, _ := strings.Cut(said, ": ")
				return c.mayHaveBeenSent("harlo lead attach "+lead, cause)
			}
			return c.mayHaveBeenSent("harlo task ls --machine "+to.machine, remote.Cause)
		case err != nil:
			return c.fail(err)
		case c.JSON:
			c.Out.Write(out)
			return 0
		}
		var sent sentReply
		if err := json.Unmarshal(out, &sent); err != nil {
			return c.mayHaveBeenSent("harlo task ls --machine "+to.machine, "the answer could not be read")
		}
		if sent.Lead != "" {
			fmt.Fprintln(c.Out, "sent to the lead of "+r.ID)
			return 0
		}
		fmt.Fprintln(c.Out, words(sent.Request))
		return 0
	}
	if err := r.check(); err != nil {
		return c.fail(err)
	}
	r.Source = "harlo"
	if r.ID == "" {
		if r.Cwd != "" {
			dir, err := expandPath(r.Cwd)
			if err != nil {
				return c.fail(err)
			}
			r.Cwd = dir
		}
		if err := claudeLogin.require(to.elsewhere); err != nil {
			return c.fail(err)
		}
	}
	cfg, err := loadConfig()
	if err != nil {
		return c.fail(errors.New(causeOf(err)))
	}
	res, err := commandScript(cfg, requestArgs(r))
	switch {
	case err != nil:
		return c.fail(err)
	case res.Code < 0:
		return c.mayHaveBeenSent("harlo task ls", "request.sh was stopped before it ended")
	case res.Code != 0:
		return c.fail(errors.New(res.Said))
	}
	if res.Said != "" {
		fmt.Fprintln(c.Err, res.Said) // the Request is written; what is left to say about it
	}
	c.print(sentReply{Request: res.Out}, words(res.Out))
	return 0
}

type scriptEnd struct {
	Out, Said string // trimmed stdout and stderr
	Code      int    // -1 when it was killed, so it may have done its work
}

// commandScript runs request.sh for a command and keeps how it ended.
func commandScript(cfg Config, args []string) (scriptEnd, error) {
	dir, err := skillsDir()
	if err != nil {
		return scriptEnd{}, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), requestTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", append([]string{filepath.Join(dir, "request.sh")}, args...)...)
	cmd.Env = skillEnv(cfg)
	cmd.WaitDelay = cmdWaitDelay
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	err = cmd.Run()
	if cmd.ProcessState == nil {
		return scriptEnd{}, err
	}
	return scriptEnd{strings.TrimSpace(stdout.String()), strings.TrimSpace(stderr.String()), cmd.ProcessState.ExitCode()}, nil
}

// --- the login checks ---

// loginCheck is a tool that must be there and logged in before harlo starts something that needs it.
type loginCheck struct {
	tool             string
	missing, out     string // the causes, which a caller on another machine knows again
	login            string // how to log in on this machine
	saysItIsLoggedIn func(status []byte, code int) bool
}

var claudeLogin = loginCheck{
	tool: "claude", missing: "Claude Code is not installed", out: "Claude is logged out", login: "claude auth login",
	// No output is no answer.
	saysItIsLoggedIn: func(status []byte, code int) bool {
		return len(bytes.TrimSpace(status)) == 0 || claudeLoggedIn(status, time.Now())
	},
}

var githubLogin = loginCheck{
	tool: "gh", missing: "GitHub CLI (gh) is not installed", out: "GitHub is logged out", login: "gh auth login",
	saysItIsLoggedIn: func(_ []byte, code int) bool { return code <= 0 },
}

// require refuses when the tool of this machine is missing or logged out; a check that gives no answer
// does not. elsewhere: the caller on another machine adds the fix. What the tool says is never shown.
func (l loginCheck) require(elsewhere bool) error {
	refuse := func(cause, fix string) error {
		if elsewhere {
			return errors.New(cause)
		}
		return fmt.Errorf("%s: run `%s`", cause, fix)
	}
	ctx, cancel := context.WithTimeout(context.Background(), loginTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, l.tool, "auth", "status")
	cmd.WaitDelay = cmdWaitDelay
	status, err := cmd.Output()
	var exit *exec.ExitError
	switch {
	case errors.Is(err, exec.ErrNotFound):
		return refuse(l.missing, "harlo install --check")
	case ctx.Err() != nil, err != nil && !errors.As(err, &exit):
		return nil
	case l.saysItIsLoggedIn(status, cmd.ProcessState.ExitCode()):
		return nil
	}
	return refuse(l.out, l.login)
}

// namedFixes are the commands a refusal names, which from here take --machine.
var namedFixes = regexp.MustCompile("harlo (lead attach|task retry|pr open) [^\\s`:]+")

// fromHere words a refusal of the harlo on a machine so that the command it names works from here, and
// adds that command to a login refusal.
func fromHere(cause, machine string) string {
	for _, l := range []loginCheck{claudeLogin, githubLogin} {
		switch cause {
		case l.out:
			return cause + ": run `harlo machine login " + machine + "`"
		case l.missing:
			return cause + ": run `harlo install --check --machine " + machine + "`"
		}
	}
	return namedFixes.ReplaceAllString(cause, "$0 --machine "+machine)
}

// --- the smaller board actions ---

type smallAction struct {
	line      commandLine
	key, done string // the JSON key and the words for a person
	here      func(Config, string) error
}

func smallCommand(c console, a smallAction) int {
	name, machine := a.line.Operand, a.line.Machine
	words := a.done + " " + name
	if machine != "" {
		args := strings.Fields(a.line.Command)
		if a.line.Flags["--failed"] {
			args = append(args, "--failed")
		}
		out, err := writeThere(machine, append(args, "--", name)...)
		switch {
		case err != nil:
			return c.fail(err)
		case c.JSON:
			c.Out.Write(out)
		default:
			fmt.Fprintln(c.Out, words)
		}
		return 0
	}
	cfg, err := loadConfig()
	if err != nil {
		return c.fail(errors.New(causeOf(err)))
	}
	if err := a.here(cfg, name); err != nil {
		return c.fail(err)
	}
	c.print(map[string]string{a.key: name}, words)
	return 0
}

// The smaller board actions on another machine; the errors are those of sendThere.
func removeRequestThere(machine, name string) error {
	_, err := writeThere(machine, "request", "rm", "--", name)
	return err
}

func removeFailedThere(machine, name string) error {
	_, err := writeThere(machine, "request", "rm", "--failed", "--", name)
	return err
}

func requeueRequestThere(machine, name string) error {
	_, err := writeThere(machine, "request", "requeue", "--", name)
	return err
}

func removeIntakeThere(machine, id string) error {
	_, err := writeThere(machine, "intake", "rm", "--", id)
	return err
}

// checkRequestName: a Request is one file of the queue.
func checkRequestName(name string) error {
	if name != filepath.Base(name) || !strings.HasSuffix(name, ".md") {
		return fmt.Errorf("%q is not a Request", name)
	}
	return nil
}

// removeRequest deletes a pending Request. One that failed meanwhile stays: it is the only copy of the
// user's words, and only --failed deletes it.
func removeRequest(cfg Config, name string) error {
	if err := checkRequestName(name); err != nil {
		return err
	}
	err := deleteRequest(cfg.IntakeDir, filepath.Join(cfg.IntakeDir, name))
	if err != nil {
		if _, failed := os.Stat(filepath.Join(cfg.IntakeDir, "failed", name)); failed == nil {
			return fmt.Errorf("%s failed to start and is no longer pending: --failed deletes it", name)
		}
	}
	return err
}

func removeFailed(cfg Config, name string) error {
	if err := checkRequestName(name); err != nil {
		return err
	}
	dir := filepath.Join(cfg.IntakeDir, "failed")
	return deleteRequest(dir, filepath.Join(dir, name))
}

func requeueFailed(cfg Config, name string) error {
	if err := checkRequestName(name); err != nil {
		return err
	}
	err := requeueRequest(cfg.IntakeDir, filepath.Join(cfg.IntakeDir, "failed", name))
	if errors.Is(err, fs.ErrNotExist) {
		return fmt.Errorf("no failed Request %s", name)
	}
	if err == nil {
		warnWithoutWatcher(cfg) // only the watcher dispatches it
	}
	return err
}

// warnWithoutWatcher starts the watcher when it is not live; what was written stays whatever comes of it.
func warnWithoutWatcher(cfg Config) {
	if err := ensureWatcher(cfg); err != nil {
		fmt.Fprintln(os.Stderr, "harlo: the watcher is not live and could not be started:", causeOf(err))
	}
}

// removeIntake removes the finished intake terminals of a task; a live one stays.
func removeIntake(cfg Config, id string) error {
	if !validID(id) {
		return fmt.Errorf("%q is not a task id", id)
	}
	intakes, err := listIntakes(cfg)
	if err != nil {
		return errors.New(causeOf(err))
	}
	var finished []string
	for _, t := range intakes {
		switch {
		case t.ID != id:
		case t.Live:
			return fmt.Errorf("the intake of %s is still running", id)
		default:
			finished = append(finished, t.Address)
		}
	}
	if len(finished) == 0 {
		return fmt.Errorf("no finished intake of %s", id)
	}
	for _, address := range finished {
		if err := removeTerminal(cfg, address); err != nil {
			return errors.New(causeOf(err))
		}
	}
	return nil
}

// --- land, pr, push ---

type workDone struct {
	ID     string `json:"id"`
	Output string `json:"output"`
}

// quietGitEnv makes git and ssh fail instead of asking, where no keyboard can answer. The user's own ssh
// command for the repo stays.
func quietGitEnv(repo string) []string {
	ssh := os.Getenv("GIT_SSH_COMMAND")
	if ssh == "" && repo != "" {
		configured, _ := git(repo, "config", "--get", "core.sshCommand") // exit 1: none is set
		ssh = strings.TrimSpace(string(configured))
	}
	if program := os.Getenv("GIT_SSH"); ssh == "" && program != "" {
		ssh = shellWords([]string{program})
	}
	if ssh == "" {
		ssh = "ssh"
	}
	return []string{"GIT_TERMINAL_PROMPT=0", "GIT_SSH_COMMAND=" + ssh + " -o BatchMode=yes"}
}

// unattended: no keyboard of this run's user is there for git or ssh to read from.
func (c console) unattended(elsewhere bool) bool { return elsewhere || !c.TTY }

// deliver is `harlo task land` and `harlo pr` on this machine.
func deliver(c console, a action, id string, elsewhere bool) int {
	if a.script == "pr.sh" {
		if err := githubLogin.require(elsewhere); err != nil {
			return c.fail(err)
		}
	}
	cfg, err := loadConfig()
	if err != nil {
		return c.fail(errors.New(causeOf(err)))
	}
	var env []string
	if c.unattended(elsewhere) {
		fields, _ := readHeaderFields(cfg, []string{id}, []string{"Repo"}) // without it the usual ssh
		env = quietGitEnv(fields[id]["Repo"])
	}
	out, err := runAction(cfg, a, id, env...)
	// Another machine's user pushes with harlo, which the caller there says.
	if elsewhere && a.script == "land.sh" {
		out = withoutPushLine(out)
	}
	if err != nil {
		if out != "" {
			fmt.Fprintln(c.Err, out)
		}
		return c.fail(fmt.Errorf("%s of %s failed: %w", a.name, id, err))
	}
	if a.script == "pr.sh" && a.command[0] == "open" {
		warnWithoutWatcher(cfg) // only the watcher takes the pull request on
	}
	c.print(workDone{id, out}, out)
	return 0
}

func withoutPushLine(out string) string {
	var kept []string
	for line := range strings.SplitSeq(out, "\n") {
		if !strings.HasPrefix(line, "Push with: ") {
			kept = append(kept, line)
		}
	}
	return strings.Join(kept, "\n")
}

// push is `harlo task push` on this machine: plain `git push` of the main of a landed task's repo.
func push(c console, id string, elsewhere bool) int {
	cfg, err := loadConfig()
	if err != nil {
		return c.fail(errors.New(causeOf(err)))
	}
	repo, err := landedRepo(cfg, id)
	if err != nil {
		return c.fail(err)
	}
	cmd := exec.Command("git", "-C", repo, "push") // no time limit: the repo's hooks run in it
	cmd.Env = os.Environ()
	if c.unattended(elsewhere) {
		cmd.Env = append(cmd.Env, quietGitEnv(repo)...)
	}
	cmd.WaitDelay = cmdWaitDelay
	said, err := cmd.CombinedOutput()
	out := strings.TrimSpace(string(said))
	if errors.Is(err, exec.ErrWaitDelay) {
		err = nil // git succeeded; something a hook started still holds the output open
	}
	if err != nil {
		fmt.Fprintln(c.Err, out)
		if cmd.ProcessState != nil && !cmd.ProcessState.Exited() {
			fmt.Fprintf(c.Err, "harlo: may have been pushed, check the origin of %s: git was stopped before it ended (%v)\n", repo, err)
			return mayHaveRunExit
		}
		return c.fail(fmt.Errorf("push of %s failed: %w", repo, err))
	}
	c.print(workDone{id, out}, out)
	return 0
}

// landedRepo is the repo that `harlo task push <id>` may push: the task is a landed build and the repo has
// main checked out, which is what a plain `git push` pushes.
func landedRepo(cfg Config, id string) (string, error) {
	if _, err := os.Stat(filepath.Join(cfg.DelegationsDir, id, "task.md")); err != nil {
		return "", fmt.Errorf("no task %s on this machine", id)
	}
	fields, err := readHeaderFields(cfg, []string{id}, []string{"Type", "Status", "Repo"})
	if err != nil {
		return "", errors.New(causeOf(err))
	}
	task := fields[id]
	if task["Type"] != "build" || task["Status"] != "landed" {
		return "", fmt.Errorf("nothing pushed: %s is not landed (Type: %s, Status: %s)", id, task["Type"], task["Status"])
	}
	branch, err := git(task["Repo"], "symbolic-ref", "--short", "-q", "HEAD")
	if err != nil || strings.TrimSpace(string(branch)) != "main" {
		return "", fmt.Errorf("nothing pushed: %s does not have main checked out", task["Repo"])
	}
	return task["Repo"], nil
}

// workCommand is long work on another machine, watched until it ends or the user interrupts.
func workCommand(c console, w remoteWork) int {
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	var text bytes.Buffer
	out := c.Out
	if c.JSON {
		out = io.Writer(&text)
	}
	if err := w.follow(ctx, out); err != nil {
		io.WriteString(c.Err, text.String())
		return c.fail(err)
	}
	if c.JSON {
		c.print(workDone{w.ID, strings.TrimSpace(text.String())}, "")
	}
	return 0
}

// runThere runs a land or a pull request step on another machine for the board, or follows the run of
// it that is there already, and returns what it said. It blocks until the run ends; closing the board
// leaves the run going.
func runThere(machine string, a action, id string) (string, error) {
	if !validID(id) {
		return "", fmt.Errorf("%q is not a task id", id)
	}
	var out bytes.Buffer
	err := remoteWork{machine, a.words, id}.follow(context.Background(), &out)
	return strings.TrimSpace(out.String()), err
}

// --- trust ---

// trust is `harlo task trust <id>`: the user accepts, in a terminal, the trust a paused task waits for.
func trust(c console, id, machine string) int {
	if !validID(id) {
		return c.fail(fmt.Errorf("%q is not a task id", id))
	}
	if machine != "" {
		if err := trustOn(c, machine, id); err != nil {
			return c.fail(err)
		}
		return 0
	}
	cfg, err := loadConfig()
	var dir string
	if err == nil {
		dir, err = skillsDir()
	}
	if err != nil {
		return c.fail(errors.New(causeOf(err)))
	}
	cmd := exec.Command("bash", filepath.Join(dir, "launch-checks.sh"), "accept", id)
	cmd.Env = skillEnv(cfg)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = c.In, c.Out, c.Err
	if err := cmd.Run(); err != nil {
		return c.fail(fmt.Errorf("the folders of %s are not trusted: %w", id, err))
	}
	return 0
}
