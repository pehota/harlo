// `harlo update` pulls, rebuilds and installs (docs/delegation/machines.md §6). The git steps are
// update.sh, which runs here or on another machine; what to do with its answer is decided here.
package main

import (
	"bytes"
	"cmp"
	_ "embed"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

//go:embed update.sh
var updateScript string

// updateScriptArgs is the command line that runs update.sh with these arguments.
func updateScriptArgs(args ...string) []string {
	return append([]string{"sh", "-c", updateScript, "harlo-update"}, args...)
}

// lookResult is what `update.sh look` says about a checkout.
type lookResult struct {
	Branch       string
	Edits, Own   int // files with edits, commits that are not in origin/main
	Head, Target string
	Version      string   // what a build of Head is called now
	Commits      []string // the missing ones, newest first: short sha and subject
}

func parseLook(out string) (lookResult, error) {
	var l lookResult
	seen := map[string]bool{}
	for line := range strings.Lines(out) {
		key, value, _ := strings.Cut(strings.TrimSuffix(line, "\n"), " ")
		var err error
		switch key {
		case "branch":
			l.Branch = value
		case "edits":
			l.Edits, err = strconv.Atoi(value)
		case "own":
			l.Own, err = strconv.Atoi(value)
		case "head":
			l.Head = value
		case "target":
			l.Target = value
		case "version":
			l.Version = value
		case "commit":
			l.Commits = append(l.Commits, value)
		default:
			err = errors.New("unknown line")
		}
		if err != nil {
			return l, fmt.Errorf("bad answer from the update script: %q", line)
		}
		seen[key] = true
	}
	for _, key := range []string{"branch", "edits", "own", "head", "target", "version"} {
		if !seen[key] {
			return l, fmt.Errorf("the update script did not say %s", key)
		}
	}
	return l, nil
}

// checkoutAt names a harlo checkout in a text: Machine is "" for this machine.
type checkoutAt struct{ Machine, Root string }

func (c checkoutAt) String() string {
	machine := c.Machine
	if machine == "" {
		machine = "this machine"
	}
	return fmt.Sprintf("the harlo checkout on %s (%s)", machine, c.Root)
}

// refuseUpdate is why this checkout is not updated, nil when it can be.
func refuseUpdate(l lookResult, at checkoutAt) error {
	switch {
	case l.Branch != "main":
		return fmt.Errorf("%s is on %s, not on main: nothing changed", at, l.Branch)
	case l.Edits > 0:
		return fmt.Errorf("%s has local edits: nothing changed", at)
	case l.Own > 0:
		commits := "commits"
		if l.Own == 1 {
			commits = "commit"
		}
		return fmt.Errorf("%s has %d %s of its own: nothing changed; push harlo first (install.sh alone rebuilds after local commits)", at, l.Own, commits)
	}
	return nil
}

// updateQuestion asks for the confirm. The board shows it too, so it never names hc.
func updateQuestion(at checkoutAt) string {
	if at.Machine != "" {
		return "Update harlo? Its setup is finished only when no lead is running there; terminals keep running."
	}
	return "Update harlo? If its setup needs an update too, it restarts (terminals keep running), or waits for running leads."
}

// builtFrom says whether the binary is what a build of the checkout would give now. A release tag that was
// added after the build changes the version, not the commit.
func builtFrom(built versionInfo, l lookResult) bool {
	return built.Commit != "" && strings.HasPrefix(l.Head, built.Commit) && built.Version == l.Version
}

// upToDate says whether an update would change nothing.
func upToDate(l lookResult, built versionInfo, setupBehind bool) bool {
	return len(l.Commits) == 0 && builtFrom(built, l) && !setupBehind
}

// builtVersion is what the checkout's binary says it is; zero when there is none that says.
func builtVersion(root string) versionInfo {
	var info versionInfo
	out, err := output(filepath.Join(root, "cli", "harlo"), "version", "--json")
	if err != nil || json.Unmarshal(out, &info) != nil {
		return versionInfo{}
	}
	return info
}

// lookHere runs `update.sh look` on this machine.
func lookHere(root string) (lookResult, error) {
	args := updateScriptArgs("look", root)
	var stderr bytes.Buffer
	cmd := exec.Command(args[0], args[1:]...)
	cmd.Stderr = &stderr
	out, err := cmd.Output()
	if err != nil {
		return lookResult{}, errors.New(strings.TrimSpace(stderr.String() + " (" + err.Error() + ")"))
	}
	return parseLook(string(out))
}

// setupBehind says whether install would have to touch hc.
func setupBehind(m machine) bool {
	state := planHc(m, &plan{}).item.State
	return state == stateMissing || state == stateDifferent
}

type updateArgs struct{ Yes, JSON bool }

type updateResult struct {
	OK      bool     `json:"ok"`
	Root    string   `json:"root"`
	Before  string   `json:"before"` // the version of the binary
	After   string   `json:"after"`
	Commits []string `json:"commits"`
}

// update looks, refuses or shows what is missing, asks, applies and reads the version again. Text for
// the user goes to m.Log, so that stdout stays free for the JSON.
func update(m machine, args updateArgs, stdout io.Writer) (updateResult, int) {
	text := stdout
	if args.JSON {
		text = m.Log
	}
	at := checkoutAt{Root: m.Root}
	if m.Elsewhere {
		at.Machine = "that machine"
	}
	built := builtVersion(m.Root)
	res := updateResult{Root: m.Root, Before: built.Version, After: built.Version, Commits: []string{}}
	fail := func(cause any) (updateResult, int) {
		fmt.Fprintln(m.Log, "harlo update:", cause)
		return res, 1
	}
	look, err := lookHere(m.Root)
	if err != nil {
		return fail(err)
	}
	res.Commits = append(res.Commits, look.Commits...)
	if err := refuseUpdate(look, at); err != nil {
		return fail(err)
	}
	if upToDate(look, built, setupBehind(m)) {
		res.OK = true
		fmt.Fprintf(text, "harlo update: up to date (%s)\n", built.Version)
		return res, 0
	}

	current := cmp.Or(built.Version, "not built")
	if len(look.Commits) == 0 {
		fmt.Fprintf(text, "No commits are missing (%s), but harlo is not fully installed from them.\n", current)
	} else {
		fmt.Fprintf(text, "Missing commits (now %s):\n  %s\n", current, strings.Join(look.Commits, "\n  "))
	}
	if !args.Yes {
		if !m.Ask {
			return fail("there is no terminal to confirm on: run it with --yes")
		}
		fmt.Fprint(m.Log, updateQuestion(at)+" [y/N] ")
		if !yes(m.In) {
			return fail("nothing changed")
		}
	}

	command := updateScriptArgs("apply", m.Root, look.Target)
	cmd := exec.Command(command[0], command[1:]...)
	cmd.Stdout, cmd.Stderr = text, m.Log
	err = cmd.Run()
	after := builtVersion(m.Root).Version
	res.After = after
	var exit *exec.ExitError
	switch {
	case errors.As(err, &exit):
		fmt.Fprintln(m.Log, "harlo update: failed, see above")
		return res, exit.ExitCode()
	case err != nil:
		return fail(err)
	}
	res.OK = true
	fmt.Fprintf(text, "harlo update: %s -> %s\n", current, after)
	return res, 0
}

func runUpdate(args updateArgs) int {
	m, err := localMachine(args.JSON)
	if err != nil {
		fmt.Fprintln(os.Stderr, "harlo update:", err)
		return 1
	}
	res, code := update(m, args, os.Stdout)
	if args.JSON {
		enc := json.NewEncoder(os.Stdout)
		enc.SetEscapeHTML(false)
		enc.SetIndent("", "  ")
		enc.Encode(res)
	}
	return code
}
