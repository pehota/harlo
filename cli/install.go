// `harlo install` sets harlo up on this machine and repairs it (docs/delegation/machines.md §5). It
// first works out every item without changing anything; one blocker stops it before the first write.
package main

import (
	"bufio"
	"cmp"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"strconv"
	"strings"
	"time"

	"golang.org/x/term"
)

// hcPin is the hc version harlo is tested with. Raising it is its own commit.
const hcPin = "0.1.23"

// How long a version may take to be the pin after an hc restart, and how often it is read.
var settleWait, settlePause = 30 * time.Second, time.Second

const hcInstallerURL = "https://releases.herdr.dev/core/install.sh"

// setupPart is what another machine is told in place of hc.
const setupPart = "harlo setup"

// The states of an item.
const (
	stateOK        = "ok"
	stateChanged   = "changed"   // install changed it
	stateMissing   = "missing"   // not there
	stateDifferent = "different" // there, not as it should be
	stateNewer     = "newer"     // hc newer than the pin: a warning only
	stateBlocked   = "blocked"   // stops install
)

// machine is where install works and how it talks to the user.
type machine struct {
	Home string
	Root string // the harlo checkout
	In   io.Reader
	Log  io.Writer // questions and the output of installers
	Ask  bool      // a user is there to confirm
	// Yes: the user confirmed already, maybe at another machine. hc then changes only with no live lead.
	Yes bool
	// Elsewhere: the output is shown on another machine, so it does not name hc.
	Elsewhere bool
}

type installItem struct {
	Part   string `json:"part"`
	Name   string `json:"name"`
	State  string `json:"state"`
	Path   string `json:"path"`
	Detail string `json:"detail"`
	Fix    string `json:"fix"`
	done   string // the detail once install has changed it
}

type report struct {
	OK    bool           `json:"ok"`
	Items []*installItem `json:"items"`
	errs  []error
}

// step is one change and the items it puts right.
type step struct {
	items []*installItem
	run   func() error
}

type plan struct {
	items []*installItem
	steps []step
}

func (p *plan) add(it installItem) *installItem {
	p.items = append(p.items, &it)
	return &it
}

func (p *plan) block(it installItem) {
	it.State = stateBlocked
	p.add(it)
}

func (p *plan) has(states ...string) bool {
	return slices.ContainsFunc(p.items, func(it *installItem) bool { return slices.Contains(states, it.State) })
}

// install plans and, unless it only checks or something blocks, applies the plan.
func install(m machine, checkOnly bool) report {
	p, hc := makePlan(m)
	if checkOnly {
		return report{OK: !p.has(stateMissing, stateDifferent, stateBlocked), Items: p.items}
	}
	if p.has(stateBlocked) {
		return report{Items: p.items}
	}
	r := report{}
	for _, s := range p.steps {
		if err := s.run(); err != nil {
			r.errs = append(r.errs, fmt.Errorf("%s: %w", s.items[0].Path, err))
			continue
		}
		for _, it := range s.items {
			it.State, it.Detail, it.Fix = stateChanged, it.done, ""
		}
	}
	// Last, so that a failing hc installer leaves none of harlo's own parts undone.
	if err := hc.apply(); err != nil {
		r.errs = append(r.errs, err)
	}
	r.OK, r.Items = len(r.errs) == 0, p.items
	return r
}

func makePlan(m machine) (*plan, *hcInstall) {
	p := &plan{}
	links := []link{{Part: "binary", Name: "harlo", Rel: "cli/harlo", Dest: filepath.Join(m.Home, ".local", "bin", "harlo")}}
	parts, err := claudeParts(m)
	if err != nil {
		p.block(installItem{Part: "checkout", Name: "harlo", Path: m.Root, Detail: err.Error()})
	}
	links = append(links, parts...)
	for _, l := range links {
		planLink(m, p, l)
	}
	claudeHooks(m, p, links)
	planGitHooks(m, p)
	hc := planHc(m, p)

	for _, name := range []string{"git", "go", "jq"} {
		p.tool(name, packageFix(name))
	}
	if p.tool("gh", packageFix("gh")) {
		login := installItem{Part: "login", Name: "gh", State: stateOK}
		if _, err := output("gh", "auth", "status"); err != nil {
			login.State, login.Detail, login.Fix = stateMissing, "not logged in", "gh auth login"
		}
		p.add(login)
	}
	claudeChecks(p)
	return p, hc
}

// link is one part of the checkout and where its link belongs.
type link struct {
	Part, Name string
	Rel        string // the path in the checkout
	Dest       string
}

func planLink(m machine, p *plan, l link) {
	src := filepath.Join(m.Root, l.Rel)
	it := installItem{Part: l.Part, Name: l.Name, Path: l.Dest, State: stateOK}
	block := func(reason string) {
		it.Detail, it.Fix = reason, "move it away, then run install again"
		p.block(it)
	}
	if _, err := os.Stat(src); err != nil {
		p.block(installItem{Part: l.Part, Name: l.Name, Path: src, Detail: "not in the checkout", Fix: filepath.Join(m.Root, "install.sh")})
		return
	}
	if sameFile(l.Dest, src) {
		p.add(it)
		return
	}
	if reason := unusableParent(l.Dest); reason != "" {
		block(reason)
		return
	}
	info, err := os.Lstat(l.Dest)
	var repoint bool
	switch {
	case errors.Is(err, fs.ErrNotExist):
		it.State, it.Detail, it.done = stateMissing, "not linked", "linked to "+src
	case err != nil:
		block(err.Error())
		return
	case info.Mode()&fs.ModeSymlink == 0:
		block("not harlo's: a file or folder of yours")
		return
	default:
		to, err := os.Readlink(l.Dest)
		if err != nil {
			block(err.Error())
			return
		}
		target := to
		if !filepath.IsAbs(target) {
			target = filepath.Join(filepath.Dir(l.Dest), target)
		}
		if !harlosTarget(target, l.Rel) {
			block("not harlo's: a link of yours, to " + to)
			return
		}
		repoint = true
		it.State, it.Detail, it.done = stateDifferent, "links to "+to, "repointed from "+to
	}
	it.Fix = filepath.Join(m.Root, "install.sh")
	added := p.add(it)
	p.steps = append(p.steps, step{items: []*installItem{added}, run: func() error {
		if repoint {
			return replaceLink(src, l.Dest)
		}
		if err := os.MkdirAll(filepath.Dir(l.Dest), 0o755); err != nil {
			return err
		}
		return os.Symlink(src, l.Dest)
	}})
}

// replaceLink points the link at dest to src in one step.
func replaceLink(src, dest string) error {
	tmp := fmt.Sprintf("%s.harlo-tmp-%d", dest, os.Getpid())
	if err := os.Symlink(src, tmp); err != nil {
		return err
	}
	defer os.Remove(tmp)
	return os.Rename(tmp, dest)
}

func sameFile(a, b string) bool {
	x, errX := os.Stat(a)
	y, errY := os.Stat(b)
	return errX == nil && errY == nil && os.SameFile(x, y)
}

// unusableParent is why no link can be made at dest: a folder above it is a file or a broken link.
func unusableParent(dest string) string {
	for dir := filepath.Dir(dest); dir != filepath.Dir(dir); dir = filepath.Dir(dir) {
		if _, err := os.Lstat(dir); errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if info, err := os.Stat(dir); err != nil || !info.IsDir() {
			return dir + " is not a folder"
		}
		break
	}
	return ""
}

func isCheckout(dir string) bool {
	for _, marker := range []string{"skills/delegate/SKILL.md", "agents/lead.md"} {
		if _, err := os.Stat(filepath.Join(dir, marker)); err != nil {
			return false
		}
	}
	return true
}

// harlosTarget says whether a link to target was made by harlo: the target is in a harlo checkout,
// or that checkout is gone and the path is <x>/harlo/<the part's path>.
func harlosTarget(target, rel string) bool {
	for dir := filepath.Dir(target); dir != filepath.Dir(dir); dir = filepath.Dir(dir) {
		if isCheckout(dir) {
			return true
		}
	}
	root, ok := strings.CutSuffix(target, string(filepath.Separator)+rel)
	if !ok || filepath.Base(root) != "harlo" {
		return false
	}
	_, err := os.Stat(root)
	return errors.Is(err, fs.ErrNotExist)
}

const gitConfigInclude = "../.gitconfig"

// git runs git on the checkout, whatever repository the caller's env names.
func git(root string, args ...string) ([]byte, error) {
	cmd := exec.Command("git", append([]string{"-C", root}, args...)...)
	cmd.Env = slices.DeleteFunc(os.Environ(), func(v string) bool {
		name, _, _ := strings.Cut(v, "=")
		return name == "GIT_DIR" || name == "GIT_WORK_TREE" || name == "GIT_COMMON_DIR" || name == "GIT_CONFIG"
	})
	return cmd.Output()
}

func planGitHooks(m machine, p *plan) {
	it := installItem{Part: "git hooks", Name: "include.path", Path: m.Root, State: stateOK}
	out, err := git(m.Root, "config", "--local", "--get-all", "include.path")
	var exit *exec.ExitError
	switch {
	case errors.Is(err, exec.ErrNotFound):
		it.State, it.Detail, it.Fix = stateMissing, "git is not installed", packageFix("git")
		p.add(it)
		return
	// Exit 1: the key is not set.
	case err != nil && !(errors.As(err, &exit) && exit.ExitCode() == 1):
		it.Detail = "cannot read the git config: " + commandError(err)
		p.block(it)
		return
	case slices.Contains(strings.Split(string(out), "\n"), gitConfigInclude):
		p.add(it)
		return
	}
	it.State, it.Detail, it.done = stateMissing, "include.path lacks "+gitConfigInclude, "added include.path "+gitConfigInclude
	it.Fix = filepath.Join(m.Root, "install.sh")
	added := p.add(it)
	p.steps = append(p.steps, step{items: []*installItem{added}, run: func() error {
		if _, err := git(m.Root, "config", "--local", "--add", "include.path", gitConfigInclude); err != nil {
			return errors.New(commandError(err))
		}
		return nil
	}})
}

func commandError(err error) string {
	var exit *exec.ExitError
	if errors.As(err, &exit) && len(exit.Stderr) > 0 {
		return strings.TrimSpace(string(exit.Stderr))
	}
	return err.Error()
}

// output is the stdout of a check, which gets 20 seconds.
func output(name string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.WaitDelay = time.Second
	return cmd.Output()
}

// tool reports whether an external tool is there; git and go must also run, since macOS has stubs.
func (p *plan) tool(name, fix string) bool {
	it := installItem{Part: "tool", Name: name, State: stateOK}
	path, err := exec.LookPath(name)
	if err == nil {
		it.Path = path
		switch name {
		case "git":
			_, err = output(name, "--version")
		case "go":
			_, err = output(name, "version")
		}
	}
	if err != nil {
		it.State, it.Detail, it.Fix = stateMissing, "not installed or does not run", fix
	}
	p.add(it)
	return err == nil
}

// packageFix is the command that installs a tool here. harlo never runs it.
func packageFix(name string) string {
	if runtime.GOOS == "darwin" {
		if name == "git" {
			return "xcode-select --install"
		}
		return "brew install " + name
	}
	if name == "go" {
		return "install Go from https://go.dev/doc/install"
	}
	for _, manager := range []struct{ bin, command string }{
		{"apt-get", "sudo apt-get install "},
		{"dnf", "sudo dnf install "},
		{"pacman", "sudo pacman -S "},
		{"apk", "sudo apk add "},
	} {
		if _, err := exec.LookPath(manager.bin); err != nil {
			continue
		}
		if name == "gh" && (manager.bin == "pacman" || manager.bin == "apk") {
			name = "github-cli"
		}
		return manager.command + name
	}
	return "install " + name + " with your package manager"
}

var hcVersionLine = regexp.MustCompile(`^hc (\d+)\.(\d+)\.(\d+)$`)

// compareHc places the output of `hc --version` against the pin: ok, older, newer or unreadable.
func compareHc(out, pin string) string {
	line, _, _ := strings.Cut(strings.TrimSpace(out), "\n")
	have := hcVersionLine.FindStringSubmatch(line)
	if have == nil {
		return "unreadable"
	}
	for i, part := range strings.Split(pin, ".") {
		a, _ := strconv.Atoi(have[i+1])
		b, _ := strconv.Atoi(part)
		if a < b {
			return "older"
		}
		if a > b {
			return "newer"
		}
	}
	return "ok"
}

// setupIsBehind says whether this machine's hc is older than the pin; a missing one is. It asks the
// program for its version only, so nothing is started.
func setupIsBehind() bool {
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "hc", "--version")
	cmd.WaitDelay = cmdWaitDelay
	out, err := cmd.Output()
	return errors.Is(err, exec.ErrNotFound) || compareHc(string(out), hcPin) == "older"
}

// hcInstall is what install has to do about hc: the program and the running cores, one per session.
type hcInstall struct {
	m       machine
	item    *installItem
	install bool   // run hc's installer
	dir     string // where it installs
	program string // the hc to ask, "" when there is none
	confirm bool   // it restarts hc, so the user says yes first
	// sessions are the hc sessions harlo uses here; unknown says why that list may be incomplete.
	sessions []string
	unknown  error
	cores    []string // sessions whose running core has to end up at the pin
}

// word picks the words for this machine or for another one, where hc is never named.
func (hc *hcInstall) word(here, elsewhere string) string {
	if hc.m.Elsewhere {
		return elsewhere
	}
	return here
}

const onThatMachine = "run `harlo install` on that machine itself to see the cause"

// failed is an error about hc; elsewhere it only says where to see it.
func (hc *hcInstall) failed(cause error) error {
	if hc.m.Elsewhere {
		return errors.New("the harlo setup is not done: " + onThatMachine)
	}
	return cause
}

// hcSessions are the hc sessions harlo uses on this machine: default, the leads session and the one it
// keeps its machines in.
func hcSessions(root string) ([]string, error) {
	leads, err := output("bash", filepath.Join(root, "skills", "delegate", "hc-session.sh"))
	sessions := []string{"default"}
	for _, s := range []string{strings.TrimSpace(string(leads)), machinesSession()} {
		if s != "" && !slices.Contains(sessions, s) {
			sessions = append(sessions, s)
		}
	}
	if err != nil {
		err = fmt.Errorf("no leads session name: %s", commandError(err))
	}
	return sessions, err
}

// sessionDir is where hc keeps a session's state.
func sessionDir(home, session string) string {
	state := cmp.Or(os.Getenv("XDG_STATE_HOME"), filepath.Join(home, ".local", "state"))
	return filepath.Join(state, "herdr-core", session)
}

// coreSocket is the socket of the session's core, which its lock file names; "" without one.
func coreSocket(home, session string) string {
	socket, _ := os.ReadFile(filepath.Join(sessionDir(home, session), "core.lock"))
	return strings.TrimSpace(string(socket))
}

func accepts(socket string) bool {
	conn, err := net.DialTimeout("unix", socket, time.Second)
	if err != nil {
		return false
	}
	conn.Close()
	return true
}

// coreRuns says whether the session's core takes connections. Asking a stopped core through hc would
// start it.
func coreRuns(home, session string) bool { return accepts(coreSocket(home, session)) }

// holderRuns says whether a holder of the session is alive. It keeps the programs running when the core
// dies; a clean stop ends it too.
func holderRuns(home, session string) bool {
	holders, _ := filepath.Glob(filepath.Join(filepath.Dir(coreSocket(home, session)), session+".holder.*.sock"))
	return slices.ContainsFunc(holders, accepts)
}

// hcEnv is the environment for an hc call in one session. Such a call may start a core, which hands its
// environment to every later terminal, so HARLO_ELSEWHERE stays out.
func hcEnv(session string) []string {
	env := slices.DeleteFunc(os.Environ(), func(v string) bool { return strings.HasPrefix(v, "HARLO_ELSEWHERE=") })
	return append(env, "HC_SESSION="+session)
}

// ask runs the hc program in one session, with 20 seconds to answer.
func (hc *hcInstall) ask(session string, args ...string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, hc.program, args...)
	cmd.Env = hcEnv(session)
	cmd.WaitDelay = time.Second
	return cmd.Output()
}

// coreAtPin reads the version of a session's running core.
func (hc *hcInstall) coreAtPin(session string) error {
	out, err := hc.ask(session, "server", "status", "--json")
	var status struct {
		Version string `json:"version"`
	}
	if err == nil {
		err = json.Unmarshal(out, &status)
	}
	if err != nil {
		return fmt.Errorf("cannot read the core of hc session %s: %s", session, commandError(err))
	}
	if c := compareHc("hc "+status.Version, hcPin); c != "ok" && c != "newer" {
		return fmt.Errorf("the core of hc session %s still says %q", session, status.Version)
	}
	return nil
}

// liveLeads counts the live leads in the sessions harlo uses here.
func (hc *hcInstall) liveLeads() (int, error) {
	if hc.unknown != nil {
		return 0, hc.unknown
	}
	var leads int
	for _, session := range hc.sessions {
		// Asking a stopped core starts it, so only one whose holder still has programs is asked.
		if !coreRuns(hc.m.Home, session) && !holderRuns(hc.m.Home, session) {
			continue
		}
		out, err := hc.ask(session, "ls", "--json", "--label", "role=lead")
		if err != nil {
			return 0, fmt.Errorf("hc session %s: %s", session, commandError(err))
		}
		terms, err := parseHCList(string(out))
		if err != nil {
			return 0, fmt.Errorf("hc session %s: %w", session, err)
		}
		for _, t := range terms {
			if t.State == "live" && t.Machine == "" {
				leads++
			}
		}
	}
	return leads, nil
}

func planHc(m machine, p *plan) *hcInstall {
	dir := filepath.Join(m.Home, ".local", "bin")
	own := filepath.Join(dir, "hc")
	hc := &hcInstall{m: m, dir: dir}
	hc.sessions, hc.unknown = hcSessions(m.Root)
	var running []string
	for _, s := range hc.sessions {
		if coreRuns(m.Home, s) {
			running = append(running, s)
		}
	}
	name := hc.word("hc", setupPart)
	it := installItem{Part: name, Name: name, State: stateOK}
	add := func() *hcInstall {
		if m.Elsewhere {
			it.Path, it.Fix = "", ""
		}
		hc.item = p.add(it)
		return hc
	}
	path, err := exec.LookPath("hc")
	if err != nil {
		path, err = exec.LookPath(own)
	}
	if err != nil {
		it.State, it.Path, it.Detail = stateMissing, own, hc.word("not installed", "not set up")
		it.Fix = filepath.Join(m.Root, "install.sh")
		hc.install, hc.cores = true, running
		// The installer updates an hc program it finds in the folder, and an update restarts hc.
		program := filepath.Join(dir, "herdr-core")
		if _, err := os.Stat(program); err == nil {
			hc.confirm, hc.program = true, program
		}
		return add()
	}
	it.Path, hc.program = path, path
	out, _ := output(path, "--version")
	found := strings.TrimSpace(string(out))
	tested := fmt.Sprintf("%s, harlo is tested with %s", found, hcPin)
	const behind = "behind this harlo"
	switch compareHc(found, hcPin) {
	case "ok":
		it.Detail = hc.word(found, "")
		for _, s := range running {
			if hc.coreAtPin(s) != nil {
				hc.cores = append(hc.cores, s)
			}
		}
		if len(hc.cores) > 0 {
			hc.confirm = true
			it.State = stateDifferent
			it.Detail = hc.word(fmt.Sprintf("%s, but hc still runs an older one in session %s", found, strings.Join(hc.cores, ", ")), behind)
			it.Fix = "run " + filepath.Join(m.Root, "install.sh") + " on a terminal and confirm the restart"
		}
	case "newer":
		it.State, it.Detail = stateNewer, hc.word(tested, "newer than this harlo is tested with")
	case "older":
		it.State, it.Detail = stateDifferent, hc.word(tested, behind)
		it.Fix = "run " + filepath.Join(m.Root, "install.sh") + " on a terminal and confirm the update"
		hc.install, hc.confirm, hc.dir, hc.cores = true, true, filepath.Dir(path), running
	default:
		it.State = stateDifferent
		it.Detail = hc.word(fmt.Sprintf("cannot read a version from `hc --version` (%q)", found), "cannot be checked: "+onThatMachine)
		it.Fix = "check that " + path + " is hc " + hcPin
	}
	return add()
}

// confirmed says whether hc may be restarted. With Yes the user confirmed already, so only a live lead
// stands in the way; the item then says so.
func (hc *hcInstall) confirmed() bool {
	if !hc.m.Yes {
		return confirmUpdate(hc.m)
	}
	leads, err := hc.liveLeads()
	switch {
	case err != nil:
		cause := hc.word(err.Error(), onThatMachine)
		hc.item.Detail += fmt.Sprintf("; cannot tell whether a lead is running, so %s is left as it is: %s", hc.word("hc", "this"), cause)
	case leads > 0:
		hc.item.Detail += fmt.Sprintf("; the rest waits for the %d running leads", leads)
	default:
		return true
	}
	if !hc.m.Elsewhere {
		hc.item.Fix = "run " + filepath.Join(hc.m.Root, "install.sh") + " again once no lead is running"
	}
	return false
}

// settle tries until it works or the wait is over: after a restart, hc takes a moment to answer.
func settle(try func() error) error {
	deadline := time.Now().Add(settleWait)
	for {
		err := try()
		if err == nil || time.Now().After(deadline) {
			return err
		}
		time.Sleep(settlePause)
	}
}

// apply brings the program and then every running core to the pin. Exit codes do not count, since hc
// restarts under the terminal this may run in; only the versions read afterwards do.
func (hc *hcInstall) apply() error {
	if !hc.install && len(hc.cores) == 0 || hc.confirm && !hc.confirmed() {
		return nil
	}
	path := hc.item.Path
	done := "restarted hc at " + hcPin
	if hc.install {
		done = "installed hc " + hcPin
		path = filepath.Join(hc.dir, "hc")
		if err := hc.runInstaller(path); err != nil {
			return hc.failed(err)
		}
		hc.program = path
	}
	// A core that started since the plan was made has to reach the pin too.
	for _, session := range hc.sessions {
		if !slices.Contains(hc.cores, session) && coreRuns(hc.m.Home, session) {
			hc.cores = append(hc.cores, session)
		}
	}
	for _, session := range hc.cores {
		err := settle(func() error {
			err := hc.coreAtPin(session)
			if err != nil {
				// Restarts a running core that is older than the program; it starts no stopped one.
				hc.ask(session, "update", "--version", hcPin, "--json")
			}
			return err
		})
		if err != nil {
			return hc.failed(err)
		}
	}
	hc.item.State, hc.item.Detail, hc.item.Fix = stateChanged, hc.word(done, "brought up to date"), ""
	if !hc.m.Elsewhere {
		hc.item.Path = path
	}
	return nil
}

// runInstaller runs hc's installer for the pinned version, over an older hc in that one's folder, else
// into ~/.local/bin. It is the only way to get exactly that version: `hc update --version` means at least.
func (hc *hcInstall) runInstaller(path string) error {
	log := hc.m.Log
	if hc.m.Elsewhere {
		log = io.Discard
	}
	cmd := exec.Command("sh", "-c", "curl -fsSL "+hcInstallerURL+" | sh")
	cmd.Env = append(hcEnv(hc.sessions[0]), "HC_VERSION="+hcPin, "HC_INSTALL_DIR="+hc.dir)
	cmd.Stdout, cmd.Stderr = log, log
	runErr := cmd.Run()
	// The pipe hides a failed download, so only the version counts.
	return settle(func() error {
		out, _ := output(path, "--version")
		if compareHc(string(out), hcPin) == "ok" {
			return nil
		}
		cause := fmt.Sprintf("`%s --version` says %q", path, strings.TrimSpace(string(out)))
		if runErr != nil {
			cause = runErr.Error() + "; " + cause
		}
		return fmt.Errorf("hc %s is not installed: %s (installer: %s)", hcPin, cause, hcInstallerURL)
	})
}

func confirmUpdate(m machine) bool {
	if !m.Ask {
		return false
	}
	question := fmt.Sprintf("Update hc to %s? hc restarts; its terminals keep running.", hcPin)
	if m.Elsewhere {
		question = "Finish the harlo setup? Its terminals keep running."
	}
	fmt.Fprint(m.Log, question+" [y/N] ")
	return yes(m.In)
}

// yes reads the answer to a [y/N] question.
func yes(in io.Reader) bool {
	answer, _ := bufio.NewReader(in).ReadString('\n')
	answer = strings.ToLower(strings.TrimSpace(answer))
	return answer == "y" || answer == "yes"
}

// checkoutRoot is the checkout this binary was built in: it is <root>/cli/harlo.
func checkoutRoot() (string, error) {
	exe, err := os.Executable()
	if err == nil {
		exe, err = filepath.EvalSymlinks(exe)
	}
	if err != nil {
		return "", err
	}
	root := filepath.Dir(filepath.Dir(exe))
	if !isCheckout(root) || exe != filepath.Join(root, "cli", "harlo") {
		return "", fmt.Errorf("%s is not the cli/harlo of a harlo checkout: run install.sh in the checkout", exe)
	}
	return root, nil
}

type installArgs struct{ Check, Yes, JSON bool }

// localMachine is this machine, for a command that the user or another machine runs.
func localMachine(asJSON bool) (machine, error) {
	root, err := checkoutRoot()
	home, homeErr := os.UserHomeDir()
	ask := !asJSON && term.IsTerminal(int(os.Stdin.Fd())) && term.IsTerminal(int(os.Stderr.Fd()))
	m := machine{Home: home, Root: root, In: os.Stdin, Log: os.Stderr, Ask: ask, Elsewhere: os.Getenv("HARLO_ELSEWHERE") == "1"}
	return m, errors.Join(err, homeErr)
}

func runInstall(args installArgs) int {
	m, err := localMachine(args.JSON)
	if err != nil {
		fmt.Fprintln(os.Stderr, "harlo install:", err)
		return 1
	}
	m.Yes = args.Yes
	r := install(m, args.Check)
	if args.JSON {
		enc := json.NewEncoder(os.Stdout)
		enc.SetEscapeHTML(false)
		enc.SetIndent("", "  ")
		enc.Encode(r)
	}
	printReport(os.Stdout, os.Stderr, reportView{report: r, checkOnly: args.Check, asJSON: args.JSON})
	if r.OK {
		return 0
	}
	return 1
}

type reportView struct {
	report
	checkOnly, asJSON bool
}

// printReport writes a line per item that changed or needs attention and a summary. Blockers, errors
// and the summary of a failed run go to stderr; with JSON nothing else is printed.
func printReport(stdout, stderr io.Writer, v reportView) {
	command := "harlo install"
	if v.checkOnly {
		command += " --check"
	}
	// A blocked install did nothing, so only what is in the way matters.
	stopped := !v.checkOnly && slices.ContainsFunc(v.Items, func(it *installItem) bool { return it.State == stateBlocked })
	var changed, open, blocked int
	for _, it := range v.Items {
		out := stdout
		switch it.State {
		case stateOK:
			continue
		case stateChanged:
			changed++
		case stateBlocked:
			blocked++
			out = stderr
		case stateMissing, stateDifferent:
			open++
		}
		if (v.asJSON || stopped) && it.State != stateBlocked {
			continue
		}
		line := fmt.Sprintf("%-9s %s", it.State, it.Part)
		if it.Name != it.Part {
			line += " " + it.Name
		}
		if it.Path != "" {
			line += " (" + it.Path + ")"
		}
		fmt.Fprintf(out, "%s: %s\n", line, it.Detail)
		if it.Fix != "" {
			fmt.Fprintf(out, "          fix: %s\n", it.Fix)
		}
	}
	for _, err := range v.errs {
		fmt.Fprintln(stderr, command+":", err)
	}

	var summary string
	switch {
	case blocked > 0 && !v.checkOnly:
		summary = fmt.Sprintf("%d in the way, nothing changed", blocked)
	case v.checkOnly && open+blocked > 0:
		summary = fmt.Sprintf("%d to fix", open+blocked)
	case v.checkOnly:
		summary = "all is right"
	default:
		summary = "nothing changed"
		if changed > 0 {
			summary = fmt.Sprintf("%d changed", changed)
		}
		if open > 0 {
			summary += fmt.Sprintf(", %d left for you to fix", open)
		}
	}
	switch {
	case !v.OK:
		fmt.Fprintln(stderr, command+": "+summary)
	case !v.asJSON:
		fmt.Fprintln(stdout, command+": "+summary)
	}
}
