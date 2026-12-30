// `harlo machine`: harlo's list of the machines it uses, and what each of them needs
// (docs/delegation/machines.md §4, §6).
package main

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
)

// console is how one command talks to its caller.
type console struct {
	In       io.Reader
	Out, Err io.Writer
	TTY      bool // a user is at the terminal and can answer
	JSON     bool
}

// print writes v as JSON, or the plain line for a person.
func (c console) print(v any, plain string) {
	if c.JSON {
		enc := json.NewEncoder(c.Out)
		enc.SetEscapeHTML(false)
		enc.Encode(v)
		return
	}
	fmt.Fprintln(c.Out, plain)
}

// fail writes the cause of a failed command and returns its exit code.
func (c console) fail(err error) int {
	fmt.Fprintln(c.Err, "harlo:", err)
	var remote *remoteError
	var there *thereError
	var left *leftOpenError
	switch {
	case errors.As(err, &remote):
		return remote.exitCode()
	case errors.As(err, &left):
		return 4 // it may have run
	case errors.As(err, &there):
		return there.Code
	case errors.Is(err, errIncompatible):
		return 5
	}
	return 1
}

// machineListFile is harlo's list: the hc ids of the machines it uses, nothing else.
func machineListFile() (string, error) {
	home, err := os.UserHomeDir()
	return filepath.Join(home, ".harlo", "machines.json"), err
}

func readMachineList() ([]string, error) {
	path, err := machineListFile()
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(path)
	if errors.Is(err, fs.ErrNotExist) {
		return []string{}, nil
	}
	if err != nil {
		return nil, err
	}
	var ids []string
	if err := json.Unmarshal(data, &ids); err != nil {
		return nil, fmt.Errorf("%s is broken, repair or remove it: %w", path, err)
	}
	return ids, nil
}

func writeMachineList(ids []string) error {
	path, err := machineListFile()
	if err != nil {
		return err
	}
	data, err := json.Marshal(ids)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".machines-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, writeErr := tmp.Write(append(data, '\n'))
	if err := errors.Join(writeErr, tmp.Close()); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// machineAdd adds a machine to the list, registering its connection first when there is none.
func machineAdd(c console, nameOrTarget string) int {
	ids, err := readMachineList()
	if err != nil {
		return c.fail(err)
	}
	known, err := listMachines()
	if err != nil {
		return c.fail(err)
	}
	var m hcMachine
	i := slices.IndexFunc(known, func(k hcMachine) bool {
		return k.Name == nameOrTarget || k.Target == nameOrTarget || k.Target == sshTarget(nameOrTarget)
	})
	if i >= 0 {
		m = known[i]
		// A reinstalled computer keeps its old connection, which stays unreachable: one more try to
		// connect tells it from a computer that is only back, or waits for a login.
		if (m.State == "unreachable" || m.State == "needs_login") && answersSSH(c, m) {
			if _, err = connect(c, m); err != nil {
				return c.fail(err)
			}
			if m, err = findMachine(m.Name); err != nil {
				return c.fail(err)
			}
			if m.State == "unreachable" || !c.TTY {
				return replaceMachine(c, m, nameOrTarget)
			}
		}
	} else if m, err = register(c, registration{target: nameOrTarget}); err != nil {
		return c.fail(err)
	}
	added := !slices.Contains(ids, m.ID)
	plain := m.Name + " is already in harlo's list"
	if added {
		if err := writeMachineList(append(ids, m.ID)); err != nil {
			return c.fail(err)
		}
		plain = "added " + m.Name
	}
	c.print(map[string]any{"id": m.ID, "name": m.Name, "added": added}, plain)
	return 0
}

// replaceMachine puts a new connection in place of one that no longer works, after the user agreed.
func replaceMachine(c console, old hcMachine, asked string) int {
	ids, err := readMachineList()
	if err != nil {
		return c.fail(err)
	}
	found := fmt.Sprintf("%s cannot be reached, but %s answers over ssh: it was probably reinstalled.", old.Name, old.Target)
	if !c.TTY {
		return c.fail(fmt.Errorf("%s Run `harlo machine add %s` on a terminal to replace its entry; nothing changed", found, asked))
	}
	fmt.Fprint(c.Err, found+" Replace its entry? [y/N] ")
	if !yes(c.In) {
		return c.fail(errors.New("nothing changed"))
	}
	if err := removeConnection(old.Name); err != nil {
		return c.fail(fmt.Errorf("cannot remove the old entry of %s, nothing changed: %w", old.Name, err))
	}
	i := slices.Index(ids, old.ID)
	if i >= 0 {
		ids = slices.Delete(ids, i, i+1)
	} else {
		i = len(ids)
	}
	m, err := register(c, registration{target: old.Target, agreed: true})
	if err != nil {
		if listErr := writeMachineList(ids); listErr != nil {
			err = errors.Join(err, listErr)
		}
		return c.fail(fmt.Errorf("%w; the old entry of %s is removed: run `harlo machine add %s` to try again", err, old.Name, old.Target))
	}
	if !slices.Contains(ids, m.ID) {
		ids = slices.Insert(ids, i, m.ID)
	}
	if err := writeMachineList(ids); err != nil {
		return c.fail(err)
	}
	c.print(map[string]any{"id": m.ID, "name": m.Name, "added": true}, "added "+m.Name)
	return 0
}

// registration is a connection to make; agreed says that the user has said yes to it already.
type registration struct {
	target string
	agreed bool
}

// register makes the connection to a new machine: quietly first, else with the user's consent on the
// terminal.
func register(c console, r registration) (hcMachine, error) {
	target := r.target
	m, err := registerQuietly(target, false)
	var failed *connectError
	if !errors.As(err, &failed) {
		return m, err
	}
	var why string
	switch failed.Kind {
	case "needs_login":
		why = "it needs a login typed by a person"
	case "unreachable":
		why = "it cannot be reached"
		if !namesHc.MatchString(failed.Text) {
			why = failed.Text
		}
	case "hc_missing":
		why = "what harlo needs to reach it is not there"
	default:
		return m, cannotAdd(target, err)
	}
	again := "run `harlo machine add " + target + "` on a terminal"
	if !c.TTY {
		return m, fmt.Errorf("cannot add %s: %s; %s", target, why, again)
	}
	if !r.agreed {
		fmt.Fprintf(c.Err, "Connect to %s now? It may ask you to log in, and what harlo needs to reach it is put there if missing. [y/N] ", target)
		if !yes(c.In) {
			return m, fmt.Errorf("%s was not added: %s; %s", target, why, again)
		}
	}
	bare, err := prepareThere(c, target)
	if err != nil {
		return m, err
	}
	// Only a login needs the user's terminal.
	if failed.Kind == "hc_missing" {
		m, err = registerQuietly(target, bare)
		var next *connectError
		if err == nil || !errors.As(err, &next) || next.Kind != "needs_login" {
			return m, cannotAdd(target, err)
		}
	}
	if m, err = registerOnTerminal(c, target, bare); err != nil {
		return m, fmt.Errorf("cannot add %s: the connection was not made", target)
	}
	return m, nil
}

// cannotAdd words why a connection was not made; nil when it was.
func cannotAdd(target string, err error) error {
	var failed *connectError
	switch {
	case err == nil:
		return nil
	case errors.As(err, &failed) && failed.Kind == "incompatible":
		return fmt.Errorf("%s: the setup there does not match the one here; update harlo on that machine, then add it again", target)
	}
	return fmt.Errorf("cannot add %s: %w", target, err)
}

// machineRemove takes a machine off harlo's list. The connection is not harlo's alone, so it stays.
func machineRemove(c console, nameOrID string) int {
	ids, err := readMachineList()
	if err != nil {
		return c.fail(err)
	}
	id, name := nameOrID, nameOrID
	known, err := listMachines()
	if i := slices.IndexFunc(known, func(m hcMachine) bool { return m.Name == nameOrID }); i >= 0 {
		id = known[i].ID
	}
	i := slices.Index(ids, id)
	if i < 0 {
		if err != nil {
			return c.fail(err)
		}
		return c.fail(fmt.Errorf("%s is not in harlo's list", nameOrID))
	}
	if err := writeMachineList(slices.Delete(ids, i, i+1)); err != nil {
		return c.fail(err)
	}
	c.print(map[string]any{"id": id, "removed": true}, "removed "+name+" from harlo's list; the connection itself stays")
	return 0
}

type versionOrder int

const (
	orderSame versionOrder = iota
	orderThereOlder
	orderThereNewer
	orderUnknown // a side has no released version, so nothing is compared
)

var describeVersion = regexp.MustCompile(`^v?(\d+)\.(\d+)\.(\d+)(?:-\d+-g[0-9a-f]+)?$`)

// releasedVersion is the X, Y and Z of the release a version is built on, whatever the commits after it;
// nil when there is none: a plain `go build`, or a checkout without a v* tag (0.0.0).
func releasedVersion(version string) []int {
	parts := describeVersion.FindStringSubmatch(version)
	if parts == nil {
		return nil
	}
	numbers := make([]int, 3)
	for i := range numbers {
		numbers[i], _ = strconv.Atoi(parts[i+1])
	}
	if slices.Max(numbers) == 0 {
		return nil
	}
	return numbers
}

// compareVersions places the harlo there against the one here: the compatibility number, then the
// released version (machines.md §6).
func compareVersions(there, here versionInfo) versionOrder {
	order := cmp.Compare(there.Compatibility, here.Compatibility)
	if order == 0 {
		a, b := releasedVersion(there.Version), releasedVersion(here.Version)
		if a == nil || b == nil {
			return orderUnknown
		}
		order = slices.Compare(a, b)
	}
	switch {
	case order < 0:
		return orderThereOlder
	case order > 0:
		return orderThereNewer
	}
	return orderSame
}

type updateVerdict string

const (
	verdictUpToDate  updateVerdict = "up_to_date"
	updateNeeded     updateVerdict = "needs_update"
	thisMachineOlder updateVerdict = "this_machine_older"
	incompatible     updateVerdict = "incompatible"
	harloMissing     updateVerdict = "not_installed"
	notCompared      updateVerdict = "unknown" // a side has no released version
)

// Which side of an incompatible pair is behind.
const (
	behindThere = "there"
	behindHere  = "here"
)

// machineHarlo is the harlo of another machine and what it needs.
type machineHarlo struct {
	versionInfo
	Verdict updateVerdict
	Behind  string // incompatible: behindThere or behindHere
}

// checkUpdate asks a machine for its harlo's version and says whether it needs an update. When the two
// hc cannot talk to each other it asks over plain ssh, without prompts.
func checkUpdate(m hcMachine) (machineHarlo, error) {
	ask := func(args ...string) (remoteResult, error) { return runHarlo(m, args, readTimeout) }
	res, err := ask("version", "--json")
	var remote *remoteError
	cannotTalk := errors.As(err, &remote) && remote.Kind == needsUpdate
	if cannotTalk {
		ask = func(args ...string) (remoteResult, error) { return runHarloSSH(m, args, false) }
		res, err = ask("version", "--json")
	}
	if errors.As(err, &remote) {
		switch remote.Kind {
		case notInstalled:
			return machineHarlo{Verdict: harloMissing}, nil
		case notBuilt:
			return machineHarlo{Verdict: incompatible, Behind: behindThere}, nil
		}
	}
	if err != nil {
		return machineHarlo{}, err
	}
	// A harlo too old to know `version` calls it a usage error.
	if res.Code == 2 {
		return machineHarlo{Verdict: incompatible, Behind: behindThere}, nil
	}
	var h machineHarlo
	if res.Code != 0 || json.Unmarshal(res.Stdout, &h.versionInfo) != nil || h.Version == "" {
		return machineHarlo{}, fmt.Errorf("%s: cannot read the version of harlo there", m.Name)
	}
	order := compareVersions(h.versionInfo, buildVersion())
	switch {
	case cannotTalk || h.Compatibility != compatibility:
		h.Verdict = incompatible
		h.Behind, err = sideBehind(order, setupBehindThere(m, ask))
	case order == orderThereOlder:
		h.Verdict = updateNeeded
	case order == orderThereNewer:
		h.Verdict = thisMachineOlder
	default:
		var behind bool
		behind, err = setupBehindThere(m, ask)()
		switch {
		case behind:
			h.Verdict = updateNeeded
		case order == orderUnknown:
			h.Verdict = notCompared
		default:
			h.Verdict = verdictUpToDate
		}
	}
	if err != nil {
		return machineHarlo{}, err
	}
	return h, nil
}

// askHarlo runs harlo with these arguments on one machine, by one way of reaching it.
type askHarlo func(args ...string) (remoteResult, error)

// setupBehindThere says whether the setup there is behind its harlo: what harlo needs there is older
// than it is pinned.
func setupBehindThere(m hcMachine, ask askHarlo) func() (bool, error) {
	return func() (bool, error) {
		res, err := ask("install", "--check", "--json")
		if err != nil {
			return false, err
		}
		var check report
		if json.Unmarshal(res.Stdout, &check) != nil {
			return false, fmt.Errorf("%s: cannot read the check of harlo there", m.Name)
		}
		return slices.ContainsFunc(check.Items, func(it *installItem) bool {
			return isSetupItem(it) && it.State == stateDifferent
		}), nil
	}
}

// isSetupItem says whether a check item is about hc. A harlo there words it for another machine; an
// older one does not.
func isSetupItem(it *installItem) bool { return it.Part == setupPart || it.Part == "hc" }

// sideBehind is the older side of two machines that do not fit together. With no order between the
// versions it is the one whose setup is behind.
func sideBehind(order versionOrder, setupBehind func() (bool, error)) (string, error) {
	switch order {
	case orderThereOlder:
		return behindThere, nil
	case orderThereNewer:
		return behindHere, nil
	}
	behind, err := setupBehind()
	if behind {
		return behindThere, err
	}
	return behindHere, err
}

// machineRow is one machine of `harlo machine ls`. What could not be read stays empty.
type machineRow struct {
	ID      string        `json:"id"`
	Name    string        `json:"name,omitempty"`
	State   string        `json:"state"`
	Version string        `json:"version,omitempty"`
	Update  updateVerdict `json:"update,omitempty"`
	Behind  string        `json:"behind,omitempty"`
	Claude  loginState    `json:"claude,omitempty"`
	GitHub  loginState    `json:"github,omitempty"`
	Cause   string        `json:"cause,omitempty"`
	Fix     string        `json:"fix,omitempty"`
}

// readRow reads one machine. It asks nothing of a machine that would refuse every call.
func readRow(m hcMachine) machineRow {
	row := machineRow{ID: m.ID, Name: m.Name, State: m.State}
	if m.State == "unreachable" || m.State == "needs_login" {
		return row
	}
	var wg sync.WaitGroup
	var harlo machineHarlo
	var errs [3]error
	wg.Go(func() { harlo, errs[0] = checkUpdate(m) })
	// The logins are asked through hc, which refuses a machine it cannot talk to.
	if m.State != "needs_update" {
		wg.Go(func() { row.Claude, errs[1] = claudeState(m) })
		wg.Go(func() { row.GitHub, errs[2] = githubState(m) })
	}
	wg.Wait()
	row.Version, row.Update, row.Behind = harlo.Version, harlo.Verdict, harlo.Behind
	for _, err := range errs {
		if err != nil {
			row.Cause = err.Error()
			break
		}
	}
	return row
}

func machineList(c console) int {
	ids, err := readMachineList()
	if err != nil {
		return c.fail(err)
	}
	var known []hcMachine
	if len(ids) > 0 {
		if known, err = listMachines(); err != nil {
			return c.fail(err)
		}
	}
	rows := make([]machineRow, len(ids))
	var wg sync.WaitGroup
	for i, id := range ids {
		j := slices.IndexFunc(known, func(m hcMachine) bool { return m.ID == id })
		if j < 0 {
			rows[i] = machineRow{ID: id, State: "unknown", Cause: "this machine is not known any more", Fix: "harlo machine rm " + id}
			continue
		}
		wg.Go(func() { rows[i] = readRow(known[j]) })
	}
	wg.Wait()
	lines := make([]string, len(rows))
	for i, r := range rows {
		lines[i] = r.line()
	}
	if len(rows) == 0 {
		lines = []string{"no machines: harlo machine add <name|target>"}
	}
	c.print(map[string]any{"machines": rows}, strings.Join(lines, "\n"))
	return 0
}

func words(s string) string { return strings.ReplaceAll(s, "_", " ") }

func (r machineRow) line() string {
	name := r.Name
	if name == "" {
		name = r.ID
	}
	parts := []string{fmt.Sprintf("%-16s %s", name, words(r.State))}
	if r.Version != "" {
		parts = append(parts, "harlo "+r.Version)
	}
	switch {
	case r.Update == harloMissing:
		parts = append(parts, "harlo not installed")
	case r.Behind == behindThere:
		parts = append(parts, "incompatible, "+name+" is behind")
	case r.Behind == behindHere:
		parts = append(parts, "incompatible, this machine is behind")
	case r.Update == thisMachineOlder:
		parts = append(parts, "this machine is older")
	case r.Update == notCompared:
		parts = append(parts, "not compared")
	case r.Update != "":
		parts = append(parts, words(string(r.Update)))
	}
	if r.Claude != "" {
		parts = append(parts, "Claude: "+words(string(r.Claude)))
	}
	if r.GitHub != "" {
		parts = append(parts, "GitHub: "+words(string(r.GitHub)))
	}
	if r.Cause != "" {
		parts = append(parts, r.Cause)
	}
	if r.Fix != "" {
		parts = append(parts, "fix: "+r.Fix)
	}
	return strings.Join(parts, "  ")
}

// remoteVersion is `harlo version --machine m`: what the harlo there prints. When the two hc cannot
// talk, it asks over ssh and names the machine that is behind.
func remoteVersion(c console, name string) int {
	m, err := findMachine(name)
	if err != nil {
		return c.fail(err)
	}
	res, err := runHarlo(m, []string{"version", "--json"}, readTimeout)
	cannotTalk := isKind(err, needsUpdate)
	overSSH := route{m: m, ssh: true, tty: c.TTY}
	if cannotTalk {
		res, err = overSSH.harlo("version", "--json")
	}
	if err != nil {
		return c.fail(err)
	}
	c.Err.Write(res.Stderr)
	var info versionInfo
	if res.Code != 0 || json.Unmarshal(res.Stdout, &info) != nil {
		c.Out.Write(res.Stdout)
		return res.Code
	}
	var behind, note string
	if cannotTalk {
		side, err := sideBehind(compareVersions(info, buildVersion()), setupBehindThere(m, overSSH.quietly))
		if err != nil {
			return c.fail(err)
		}
		behind, note = name, behindNote(name, side)
		if side == behindHere {
			behind = "this machine"
		}
	}
	switch {
	case !c.JSON:
		writeVersion(c.Out, info)
		if note != "" {
			fmt.Fprintln(c.Out, note)
		}
	case cannotTalk:
		c.print(struct {
			versionInfo
			Behind string `json:"behind"`
		}{info, behind}, "")
	default:
		c.Out.Write(res.Stdout)
	}
	return 0
}
