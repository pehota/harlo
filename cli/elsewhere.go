// `harlo install` and `harlo update` for another machine: what is asked and shown here, and what then
// runs there (docs/delegation/machines.md §5, §6). The ways of reaching it are in remote.go.
package main

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"strings"
	"time"
)

const (
	cloneURL   = "https://github.com/pehota/harlo.git"
	cloneShown = "~/.local/share/harlo"
)

// installScript installs from the checkout in $1, or clones one first when $1 is empty. A harlo too
// old to know --yes is installed without it: with no terminal it then only reports what needs a confirm.
const installScript = longPrelude + `set -eu
GIT_TERMINAL_PROMPT=0
export GIT_TERMINAL_PROMPT
root=$1
if [ -z "$root" ]; then
	root=$HOME/.local/share/harlo
	if [ -e "$root" ] || [ -L "$root" ]; then
		echo "$root exists already, so harlo is not cloned there: move it away" >&2
		exit 1
	fi
	git clone -q ` + cloneURL + ` "$root"
fi
cd "$root"
yes=
if grep -q -e '\[--yes\]' cli/main.go 2>/dev/null; then yes=--yes; fi
exec ./install.sh $yes </dev/null
`

// findScript prints the checkout harlo has there and the program, a line each; either can be empty.
const findScript = harloFind + `harlo_find
printf '%s\n%s\n' "$harlo_root" "$harlo_bin"
`

// prepareScript has the harlo there install its own hc when that is missing. It says "not installed" only
// when neither is there. A failed install counts by what it left, since its report also covers other parts.
const prepareScript = harloFind + `harlo_find
PATH=$HOME/.local/bin:$PATH
command -v hc >/dev/null 2>&1 && exit 0
if [ -z "$harlo_root" ]; then
	[ -n "$harlo_bin" ] || { echo 'harlo-remote: not installed'; exit 97; }
	echo "$harlo_bin there is not in a harlo checkout: move it away, then try again"
	exit 1
fi
set -- "$harlo_root"
(
` + installScript + `) 2>&1
command -v hc >/dev/null 2>&1
`

// prepareThere looks over plain ssh, where the user can log in, at a machine that is not registered yet.
// bare says that it has neither harlo nor hc. Where harlo is, its own install puts there what is missing.
func prepareThere(c console, target string) (bare bool, err error) {
	r := route{m: hcMachine{Name: target, Target: target}, ssh: true, tty: true}
	res, err := r.sh(prepareScript, applyTimeout)
	res, err = harloOutcome(r.m, res, err)
	switch {
	case isKind(err, notInstalled):
		return true, nil
	case err != nil:
		return false, err
	case res.Code != 0:
		io.WriteString(c.Err, withoutHidden(string(res.Stdout), target))
		return false, fmt.Errorf("cannot add %s: harlo is there, but its install did not finish: run `harlo install` on that machine, then add it again", target)
	}
	return false, nil
}

func isKind(err error, kind failureKind) bool {
	var remote *remoteError
	return errors.As(err, &remote) && remote.Kind == kind
}

// findCheckout is the checkout harlo runs from there, "" when harlo is not installed there.
func findCheckout(r route) (string, error) {
	res, err := r.sh(findScript, readTimeout)
	if err != nil {
		return "", err
	}
	root, bin, _ := strings.Cut(strings.TrimSuffix(string(res.Stdout), "\n"), "\n")
	switch {
	case res.Code != 0:
		return "", fmt.Errorf("%s: cannot look for harlo there: %s", r.m.Name, strings.TrimSpace(string(res.Stderr)))
	case root == "" && bin != "":
		return "", fmt.Errorf("%s: %s there is not in a harlo checkout: move it away, then try again", r.m.Name, bin)
	}
	return root, nil
}

// versionThere is the version of the harlo there; zero when it is not built or too old to say.
func versionThere(r route) (versionInfo, error) {
	res, err := r.harlo("version", "--json")
	if isKind(err, notBuilt) {
		return versionInfo{}, nil
	}
	var info versionInfo
	if err == nil && res.Code == 0 && json.Unmarshal(res.Stdout, &info) != nil {
		info = versionInfo{}
	}
	return info, err
}

// behindNote says which side of two that cannot talk is behind, and what to run.
func behindNote(name, side string) string {
	if side == behindHere {
		return "this machine is behind: run `harlo update`"
	}
	return name + " is behind: run `harlo update --machine " + name + "`"
}

// sideOverSSH asks over plain ssh which side is behind, when the two hc cannot talk to each other.
func sideOverSSH(r route) (string, error) {
	res, err := r.harlo("version", "--json")
	switch {
	case isKind(err, notBuilt):
		return behindThere, nil
	case err != nil:
		return "", err
	case res.Code == 2:
		return behindThere, nil
	}
	var info versionInfo
	if res.Code != 0 || json.Unmarshal(res.Stdout, &info) != nil {
		return "", fmt.Errorf("%s: cannot read the version of harlo there", r.m.Name)
	}
	return sideBehind(compareVersions(info, buildVersion()), setupBehindThere(r.m, r.quietly))
}

// quietly is r.harlo over ssh without what it writes to stderr, which would be shown as it comes: for a
// check of ours that the user did not ask to see.
func (r route) quietly(args ...string) (remoteResult, error) {
	res, err := r.sh("exec 2>/dev/null\n"+harloRun+`harlo_run "$@" </dev/null`+"\n", 0, args...)
	return harloOutcome(r.m, res, err)
}

// installCheckOn is `harlo install --check --machine m`.
func installCheckOn(c console, name string) int {
	m, err := findMachine(name)
	if err != nil {
		return c.fail(err)
	}
	r := route{m: m, tty: c.TTY}
	res, err := r.harlo("install", "--check", "--json")
	if isKind(err, needsUpdate) {
		r.ssh = true
		side, sideErr := sideOverSSH(r)
		if sideErr != nil {
			return c.fail(sideErr)
		}
		fmt.Fprintln(c.Err, behindNote(name, side))
		res, err = r.harlo("install", "--check", "--json")
	}
	if err != nil {
		return c.fail(err)
	}
	var check report
	switch {
	case res.Code == 2:
		c.fail(fmt.Errorf("%s: harlo there is too old to check itself: run `harlo update --machine %s`", name, name))
		return res.Code
	case json.Unmarshal(res.Stdout, &check) != nil:
		io.WriteString(c.Err, withoutHidden(string(res.Stderr), name))
		c.fail(fmt.Errorf("%s: cannot read the check of harlo there", name))
		return cmp.Or(res.Code, 1)
	}
	wordSetup(check.Items, name)
	if c.JSON {
		c.print(struct {
			Machine string `json:"machine"`
			report
		}{name, check}, "")
	} else {
		fmt.Fprintln(c.Out, name+":")
		printReport(c.Out, c.Err, reportView{report: check, checkOnly: true})
	}
	if check.OK {
		return 0
	}
	return 1
}

// wordSetup words the item about hc for this machine: what an older harlo there says names it, and the
// fix is run from here.
func wordSetup(items []*installItem, name string) {
	for _, it := range items {
		if !isSetupItem(it) {
			continue
		}
		it.Part, it.Name, it.Path = setupPart, setupPart, ""
		if namesHc.MatchString(it.Detail) {
			it.Detail = ""
			if it.State != stateOK {
				it.Detail = "not as this harlo needs it"
			}
		}
		it.Fix = ""
		if it.State == stateMissing || it.State == stateDifferent {
			it.Fix = "harlo update --machine " + name
		}
	}
}

// confirm is the question asked here before anything changes there; --yes has answered it.
func confirm(c console, yesGiven bool, question string) error {
	if yesGiven {
		return nil
	}
	if !c.TTY {
		return errors.New("nothing changed: there is no terminal to confirm on, run it with --yes")
	}
	fmt.Fprint(c.Err, question+" [y/N] ")
	if !yes(c.In) {
		return errors.New("nothing changed")
	}
	return nil
}

// text is where the words for the user go, so that stdout stays free for the JSON.
func (c console) text() io.Writer {
	if c.JSON {
		return c.Err
	}
	return c.Out
}

type installedThere struct {
	Machine string `json:"machine"`
	Root    string `json:"root,omitempty"`
	OK      bool   `json:"ok"`
}

func (c console) installed(res installedThere) int {
	outcome, code := "done", 0
	if !res.OK {
		outcome, code = "failed, see above", 1
	}
	c.print(res, fmt.Sprintf("harlo install: %s on %s", outcome, res.Machine))
	return code
}

// installOn is `harlo install --machine m`.
func installOn(c console, name string, yesGiven bool) int {
	m, err := findMachine(name)
	if err != nil {
		return c.fail(err)
	}
	if m.State == "needs_update" {
		return c.fail(&remoteError{Kind: needsUpdate, Machine: name})
	}
	var earlier *longResult
	err = interruptible(c.text(), m, installRun, func(run longRun) (err error) {
		earlier, err = run.earlier()
		return err
	})
	if err != nil {
		return c.fail(err)
	}
	if earlier != nil {
		return c.installed(installedThere{Machine: name, OK: earlier.ok()})
	}
	root, err := findCheckout(route{m: m})
	if err != nil {
		return c.fail(err)
	}
	from := "from " + root
	if root == "" {
		from = fmt.Sprintf("by cloning %s to %s", cloneURL, cloneShown)
	}
	question := fmt.Sprintf("Install harlo on %s %s? The setup there may restart: its terminals keep running, and it waits for running leads.", name, from)
	if err := confirm(c, yesGiven, question); err != nil {
		return c.fail(err)
	}
	var result longResult
	err = interruptible(c.text(), m, installRun, func(run longRun) (err error) {
		result, err = run.run([]string{"sh", "-c", installScript, "harlo-install", root})
		return err
	})
	if err != nil {
		return c.fail(err)
	}
	return c.installed(installedThere{Machine: name, Root: root, OK: result.ok()})
}

// ownCheckout is the checkout of this binary; a var so tests can name one.
var ownCheckout = checkoutRoot

// unpushed refuses while this machine has harlo commits the others cannot get yet. origin/main is
// taken as last known: a push updates it.
func unpushed() error {
	root, err := ownCheckout()
	if err != nil {
		return err
	}
	out, err := git(root, "rev-list", "--count", "origin/main..HEAD")
	if err != nil {
		return fmt.Errorf("cannot tell whether %s has unpushed commits: %s", root, commandError(err))
	}
	if count := strings.TrimSpace(string(out)); count != "0" {
		return fmt.Errorf("nothing changed: the harlo checkout on this machine (%s) has unpushed commits: push harlo first", root)
	}
	return nil
}

type updatedThere struct {
	Machine string   `json:"machine"`
	OK      bool     `json:"ok"`
	Root    string   `json:"root,omitempty"`
	Before  string   `json:"before,omitempty"`
	After   string   `json:"after,omitempty"`
	Commits []string `json:"commits"`
}

// How long the fetch there and, over ssh, the whole update may take.
const (
	lookTimeout  = 3 * time.Minute
	applyTimeout = 30 * time.Minute
)

// neutralCommits keeps every missing commit, but not a subject that names what harlo hides.
func neutralCommits(commits []string) []string {
	shown := make([]string, len(commits))
	for i, commit := range commits {
		sha, subject, _ := strings.Cut(commit, " ")
		if namesHc.MatchString(subject) {
			commit = sha + " (a change to harlo's own setup)"
		}
		shown[i] = commit
	}
	return shown
}

// updateOn is `harlo update --machine m`: look there, ask here, apply there, read the version again.
func updateOn(c console, name string, yesGiven bool) int {
	m, err := findMachine(name)
	if err != nil {
		return c.fail(err)
	}
	r := route{m: m, tty: c.TTY, ssh: m.State == "needs_update"}
	res := updatedThere{Machine: name, Commits: []string{}}
	if !r.ssh {
		var earlier *longResult
		err = interruptible(c.text(), m, updateRun, func(run longRun) (err error) {
			earlier, err = run.earlier()
			return err
		})
		switch {
		case isKind(err, needsUpdate):
			r.ssh = true
		case err != nil:
			return c.fail(err)
		case earlier != nil:
			return reportUpdate(c, r, res, *earlier)
		}
	}
	if r.ssh {
		side, err := sideOverSSH(r)
		if err != nil {
			return c.fail(err)
		}
		if side == behindHere {
			return c.fail(errors.New(behindNote(name, side) + " first; nothing changed"))
		}
		fmt.Fprintln(c.Err, name+" is behind.")
	}
	if err := unpushed(); err != nil {
		return c.fail(err)
	}
	if res.Root, err = findCheckout(r); err != nil {
		return c.fail(err)
	}
	if res.Root == "" {
		return c.fail(&remoteError{Kind: notInstalled, Machine: name})
	}
	before, err := versionThere(r)
	if err != nil {
		return c.fail(err)
	}
	res.Before, res.After = before.Version, before.Version
	if !r.ssh && before.Version != "" && compareVersions(before, buildVersion()) == orderThereNewer {
		return c.fail(fmt.Errorf("this machine is older than %s: run `harlo update` here first; nothing changed", name))
	}

	looked, err := r.sh(updateScript, lookTimeout, "look", res.Root)
	if err != nil {
		return c.fail(err)
	}
	if looked.Code != 0 {
		return c.fail(fmt.Errorf("%s: %s", name, strings.TrimSpace(string(looked.Stderr))))
	}
	look, err := parseLook(string(looked.Stdout))
	if err != nil {
		return c.fail(fmt.Errorf("%s: %w", name, err))
	}
	res.Commits = append(res.Commits, neutralCommits(look.Commits)...)
	if err := refuseUpdate(look, checkoutAt{Machine: name, Root: res.Root}); err != nil {
		return c.fail(err)
	}
	if len(look.Commits) == 0 && builtFrom(before, look.Head) {
		behind, err := setupBehindThere(m, r.harlo)()
		if err != nil {
			return c.fail(err)
		}
		if upToDate(look, before, behind) {
			res.OK = true
			c.print(res, fmt.Sprintf("harlo update: %s is up to date (%s)", name, before.Version))
			return 0
		}
	}

	current := cmp.Or(before.Version, "not built")
	if len(look.Commits) == 0 {
		fmt.Fprintf(c.text(), "No commits are missing on %s (%s), but harlo is not fully installed from them.\n", name, current)
	} else {
		fmt.Fprintf(c.text(), "Missing commits on %s (now %s):\n  %s\n", name, current, strings.Join(res.Commits, "\n  "))
	}
	question := updateQuestion(checkoutAt{Machine: name, Root: res.Root})
	if err := confirm(c, yesGiven, question); err != nil {
		return c.fail(err)
	}

	result, err := apply(c, r, res.Root, look.Target)
	if err != nil {
		return c.fail(err)
	}
	return reportUpdate(c, r, res, result)
}

// apply runs the confirmed update there: in a terminal of its own, or over ssh in the user's terminal.
func apply(c console, r route, root, target string) (result longResult, err error) {
	args := []string{"apply", root, target}
	if !r.ssh {
		err = interruptible(c.text(), r.m, updateRun, func(run longRun) (err error) {
			result, err = run.run(append([]string{"sh", "-c", longPrelude + updateScript, "harlo-update"}, args...))
			return err
		})
		return result, err
	}
	fmt.Fprintf(c.text(), "Updating %s over ssh, this can take a few minutes.\n", r.m.Name)
	res, err := r.sh("exec 2>&1\n"+longPrelude+updateScript, applyTimeout, args...)
	var remote *remoteError
	if errors.As(err, &remote) {
		// The line can break after the start, so what ssh calls unreachable may have run.
		remote.Kind = mayHaveRun
	}
	if err != nil {
		return result, err
	}
	io.WriteString(c.text(), withoutHidden(string(res.Stdout), r.m.Name))
	return longResult{Code: &res.Code}, nil
}

// reportUpdate reads the version there again and says how the run ended.
func reportUpdate(c console, r route, res updatedThere, result longResult) int {
	after, err := versionThere(r)
	// The other side restarts its connections at the end of an update.
	for since := time.Now(); (isKind(err, notReachable) || isKind(err, mayHaveRun)) && time.Since(since) < lineWait; {
		time.Sleep(waitPause)
		after, err = versionThere(r)
	}
	res.OK = result.ok()
	if err == nil {
		res.After = after.Version
	}
	plain := fmt.Sprintf("harlo update: %s now runs %s", res.Machine, cmp.Or(res.After, "an unknown version"))
	switch {
	case !res.OK:
		plain = fmt.Sprintf("harlo update: failed on %s, see above", res.Machine)
	case res.Root != "":
		plain = fmt.Sprintf("harlo update: %s: %s -> %s", res.Machine, cmp.Or(res.Before, "not built"), cmp.Or(res.After, "unknown"))
	}
	c.print(res, plain)
	if err != nil {
		return c.fail(err)
	}
	if !res.OK {
		return 1
	}
	return 0
}
