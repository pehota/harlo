// `harlo install` sets harlo up on this machine and repairs it (docs/delegation/machines.md §5). It
// first works out every item without changing anything; one blocker stops it before the first write.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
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

const hcInstallerURL = "https://releases.herdr.dev/core/install.sh"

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
	if err := hc.apply(m); err != nil {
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

// hcInstall is what install has to do about hc.
type hcInstall struct {
	item    *installItem
	install bool // run hc's installer
	confirm bool // it restarts hc, so the user says yes first
}

func planHc(m machine, p *plan) *hcInstall {
	dir := filepath.Join(m.Home, ".local", "bin")
	own := filepath.Join(dir, "hc")
	hc := &hcInstall{}
	it := installItem{Part: "hc", Name: "hc", State: stateOK}
	path, err := exec.LookPath("hc")
	if err != nil {
		path, err = exec.LookPath(own)
	}
	if err != nil {
		it.State, it.Path, it.Detail = stateMissing, own, "not installed"
		it.Fix = filepath.Join(m.Root, "install.sh")
		hc.install = true
		// The installer updates an hc program it finds in the folder, and an update restarts hc.
		_, err := os.Stat(filepath.Join(dir, "herdr-core"))
		hc.confirm = err == nil
		hc.item = p.add(it)
		return hc
	}
	it.Path = path
	out, _ := output(path, "--version")
	found := strings.TrimSpace(string(out))
	tested := fmt.Sprintf("%s, harlo is tested with %s", found, hcPin)
	switch compareHc(found, hcPin) {
	case "ok":
		it.Detail = found
	case "newer":
		it.State, it.Detail = stateNewer, tested
	case "older":
		it.State, it.Detail = stateDifferent, tested
		if sameFile(filepath.Dir(path), dir) {
			it.Fix = "run " + filepath.Join(m.Root, "install.sh") + " on a terminal and confirm the update"
			hc.install, hc.confirm = true, true
		} else {
			it.Fix = "update it the way it was installed"
		}
	default:
		it.State, it.Detail = stateDifferent, fmt.Sprintf("cannot read a version from `hc --version` (%q)", found)
		it.Fix = "check that " + path + " is hc " + hcPin
	}
	hc.item = p.add(it)
	return hc
}

// apply runs hc's installer for the pinned version into ~/.local/bin. It is the only way to get exactly
// that version: `hc update --version` means at least.
func (hc *hcInstall) apply(m machine) error {
	if !hc.install || hc.confirm && !confirmUpdate(m) {
		return nil
	}
	dir := filepath.Join(m.Home, ".local", "bin")
	cmd := exec.Command("sh", "-c", "curl -fsSL "+hcInstallerURL+" | sh")
	cmd.Env = append(os.Environ(), "HC_VERSION="+hcPin, "HC_INSTALL_DIR="+dir)
	cmd.Stdout, cmd.Stderr = m.Log, m.Log
	runErr := cmd.Run()
	// The pipe hides a failed download, so only the version counts.
	path := filepath.Join(dir, "hc")
	out, _ := output(path, "--version")
	if compareHc(string(out), hcPin) != "ok" {
		cause := fmt.Sprintf("`%s --version` says %q", path, strings.TrimSpace(string(out)))
		if runErr != nil {
			cause = runErr.Error() + "; " + cause
		}
		return fmt.Errorf("hc %s is not installed: %s (installer: %s)", hcPin, cause, hcInstallerURL)
	}
	hc.item.State, hc.item.Path, hc.item.Detail, hc.item.Fix = stateChanged, path, "installed hc "+hcPin, ""
	return nil
}

func confirmUpdate(m machine) bool {
	if !m.Ask {
		return false
	}
	fmt.Fprintf(m.Log, "Update hc to %s? hc restarts; its terminals keep running. [y/N] ", hcPin)
	answer, _ := bufio.NewReader(m.In).ReadString('\n')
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

func runInstall(checkOnly, asJSON bool) int {
	root, err := checkoutRoot()
	home, homeErr := os.UserHomeDir()
	if err := errors.Join(err, homeErr); err != nil {
		fmt.Fprintln(os.Stderr, "harlo install:", err)
		return 1
	}
	ask := !asJSON && term.IsTerminal(int(os.Stdin.Fd())) && term.IsTerminal(int(os.Stderr.Fd()))
	r := install(machine{Home: home, Root: root, In: os.Stdin, Log: os.Stderr, Ask: ask}, checkOnly)
	if asJSON {
		enc := json.NewEncoder(os.Stdout)
		enc.SetEscapeHTML(false)
		enc.SetIndent("", "  ")
		enc.Encode(r)
	}
	printReport(os.Stdout, os.Stderr, reportView{report: r, checkOnly: checkOnly, asJSON: asJSON})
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
		line := fmt.Sprintf("%-9s %s %s", it.State, it.Part, it.Name)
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
