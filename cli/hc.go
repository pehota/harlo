package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
	"time"
)

// hcTerminal is one entry of `hc ls --json`.
type hcTerminal struct {
	Address  string            `json:"address"`
	Name     string            `json:"name"`
	State    string            `json:"state"`
	Status   json.RawMessage   `json:"status"`
	Machine  string            `json:"machine"`
	ExitCode *int              `json:"exit_code"`
	Labels   map[string]string `json:"labels"`
}

type hcList struct {
	Terminals []hcTerminal `json:"terminals"`
}

// cmdTimeout bounds every hc and bash call the board makes; a var so tests can shorten it.
var cmdTimeout = 20 * time.Second

// cmdWaitDelay is how long after a kill a call waits for its output pipes to close.
const cmdWaitDelay = 2 * time.Second

// hcCommand builds an hc call in one hc session.
func hcCommand(session string, args ...string) *exec.Cmd {
	return hcCommandContext(context.Background(), session, args...)
}

func hcCommandContext(ctx context.Context, session string, args ...string) *exec.Cmd {
	cmd := exec.CommandContext(ctx, "hc", args...)
	cmd.Env = append(os.Environ(), "HC_SESSION="+session)
	cmd.WaitDelay = cmdWaitDelay
	return cmd
}

// failedCall is what a failed command left behind.
type failedCall struct {
	Err     error
	Stderr  string
	Command string
}

// failure words a failed call: the cause first, then the command in brackets.
func failure(ctx context.Context, f failedCall) error {
	msg := strings.Join(strings.Fields(f.Stderr), " ")
	switch {
	case errors.Is(ctx.Err(), context.DeadlineExceeded):
		msg = fmt.Sprintf("timed out after %s", cmdTimeout)
	case msg == "":
		msg = f.Err.Error()
	}
	return fmt.Errorf("%s (%s)", msg, f.Command)
}

// runHC runs an hc call and returns its stdout. A failure's error says the cause first.
func runHC(session string, args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	var stdout, stderr bytes.Buffer
	cmd := hcCommandContext(ctx, session, args...)
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		return "", failure(ctx, failedCall{Err: err, Stderr: stderr.String(), Command: "hc " + strings.Join(args, " ")})
	}
	return stdout.String(), nil
}

// statusText is the hc status of a listed terminal ("" when hc gives none or not a string).
func statusText(raw json.RawMessage) string {
	var s string
	if json.Unmarshal(raw, &s) != nil {
		return ""
	}
	return s
}

func parseHCList(out string) ([]hcTerminal, error) {
	var l hcList
	if err := json.Unmarshal([]byte(out), &l); err != nil {
		return nil, fmt.Errorf("hc ls: bad JSON: %v", err)
	}
	return l.Terminals, nil
}

// listLive returns the live named terminals of one hc session, one `hc ls --json`.
func listLive(session string) ([]LiveLead, error) {
	out, err := runHC(session, "ls", "--json")
	if err != nil {
		return nil, err
	}
	terms, err := parseHCList(out)
	if err != nil {
		return nil, err
	}
	var live []LiveLead
	for _, t := range terms {
		if t.State == "live" && t.Name != "" {
			live = append(live, LiveLead{Name: t.Name, Session: session, HCStatus: statusText(t.Status), Machine: t.Machine})
		}
	}
	return live, nil
}

// listAllLive returns the live leads of the leads session, then of the default session
// (legacy leads). A failing session adds its error and the other session still counts.
func listAllLive(cfg Config) ([]LiveLead, []error) {
	var live []LiveLead
	var errs []error
	for _, session := range []string{cfg.LeadsSession, "default"} {
		l, err := listLive(session)
		if err != nil {
			errs = append(errs, err)
			continue
		}
		live = append(live, l...)
	}
	return live, errs
}

// askLabelMax is how many characters of the task text the ask label keeps.
const askLabelMax = 40

// listIntakes returns the intake terminals of the leads session, finished ones too.
func listIntakes(cfg Config) ([]IntakeTerm, error) {
	out, err := runHC(cfg.LeadsSession, "ls", "--json", "--all", "--label", "role=intake")
	if err != nil {
		return nil, err
	}
	terms, err := parseHCList(out)
	if err != nil {
		return nil, err
	}
	var intakes []IntakeTerm
	for _, t := range terms {
		if t.Name == "" || t.Address == "" {
			continue
		}
		it := IntakeTerm{Name: t.Name, Address: t.Address, Live: t.State == "live", ExitCode: -1}
		if t.ExitCode != nil {
			it.ExitCode = *t.ExitCode
		}
		intakes = append(intakes, it)
	}
	return intakes, nil
}

// fetchAsks returns the ask of each intake by address: from the cache, else one `hc get`
// (an ask label never changes). Only these intakes are in the result, so the entry of a
// vanished terminal drops out.
func fetchAsks(cfg Config, intakes []IntakeTerm, cache map[string]string) map[string]string {
	asks := map[string]string{}
	for _, t := range intakes {
		if ask, ok := cache[t.Address]; ok {
			asks[t.Address] = ask
			continue
		}
		asks[t.Address] = intakeAsk(cfg, t.Address, t.Name)
	}
	return asks
}

// intakeAsk reads the ask label of an intake terminal (ls --json carries no labels).
// It asks by address: a name can belong to several terminals.
func intakeAsk(cfg Config, address, name string) string {
	out, err := runHC(cfg.LeadsSession, "get", address, "--json")
	if err != nil {
		return name
	}
	var t hcTerminal
	if json.Unmarshal([]byte(out), &t) != nil {
		return name
	}
	if ask := t.Labels["ask"]; ask != "" {
		return ask
	}
	return name
}

// taskIDPattern matches a task id of the board in an intake's output; an id inside a longer word does not count.
var taskIDPattern = regexp.MustCompile(`(?:^|[^a-z0-9-])([rb]-\d{4}-[a-z0-9-]+)`)

// taskIDInOutput returns the first task id in out whose task exists ("" when none).
func taskIDInOutput(out string, exists func(string) bool) string {
	for _, m := range taskIDPattern.FindAllStringSubmatch(out, -1) {
		if id := strings.TrimRight(m[1], "-"); exists(id) {
			return id
		}
	}
	return ""
}

// settleIntakes removes the finished intakes whose output names a task of the board that is no
// longer `launching` (it has its own card and the question, if any, was asked). The other ones that
// exited 0 stay: NoTask when no task is named, TaskLaunching when its task is still launching
// (/delegate writes task.md before its one intake question). Everything goes by address.
// phases maps a task id to its Status phase, from the task rows of the same refresh; an id
// missing from it (or no map at all, when loading the tasks failed) keeps the intake.
func settleIntakes(cfg Config, intakes []IntakeTerm, phases map[string]string) (kept []IntakeTerm, errs []string) {
	exists := func(id string) bool {
		st, err := os.Stat(filepath.Join(cfg.DelegationsDir, id))
		return err == nil && st.IsDir()
	}
	for _, t := range intakes {
		if t.Live || t.ExitCode != 0 {
			kept = append(kept, t)
			continue
		}
		out, err := runHC(cfg.LeadsSession, "read", t.Address)
		if err != nil {
			errs = append(errs, err.Error())
			t.NoTask = true
			kept = append(kept, t)
			continue
		}
		id := taskIDInOutput(out, exists)
		if id == "" {
			t.NoTask = true
			kept = append(kept, t)
			continue
		}
		phase, known := phases[id]
		if !known || phase == "launching" { // cannot tell: keep it, a lost question costs more than a card
			t.TaskLaunching = true
			kept = append(kept, t)
			continue
		}
		if err := removeTerminal(cfg, t.Address); err != nil {
			errs = append(errs, err.Error())
			kept = append(kept, t)
		}
	}
	return kept, errs
}

// removeTerminal removes a finished terminal by address (a name can match a newer terminal).
func removeTerminal(cfg Config, address string) error {
	_, err := runHC(cfg.LeadsSession, "rm", address)
	return err
}

// nextIntakeName is intake-<n> for the lowest n not among the names.
func nextIntakeName(names []string) string {
	used := map[string]bool{}
	for _, n := range names {
		used[n] = true
	}
	for n := 1; ; n++ {
		if name := fmt.Sprintf("intake-%d", n); !used[name] {
			return name
		}
	}
}

// intakeRequest is one new task: the terminal name, where it runs and the user's text.
type intakeRequest struct {
	Name, Cwd, Text string
}

// intakeArgs is the hc run argument list of one headless intake. The ask label is
// the first askLabelMax characters of the text, newlines as spaces.
func intakeArgs(cfg Config, r intakeRequest) []string {
	ask := strings.Join(strings.Fields(r.Text), " ")
	ask = cutRunes(ask, askLabelMax)
	args := []string{"run", "--bg", "--no-parent", "--name", r.Name,
		"--label", "role=intake", "--label", "ask=" + ask, "--cwd", r.Cwd}
	args = append(args, strings.Fields(cfg.IntakeCmd)...)
	return append(args, "/delegate "+r.Text)
}

// freshIntakeName lists every terminal of the leads session now and picks the lowest free intake-<n>.
func freshIntakeName(cfg Config) (string, error) {
	out, err := runHC(cfg.LeadsSession, "ls", "--json", "--all")
	if err != nil {
		return "", err
	}
	terms, err := parseHCList(out)
	if err != nil {
		return "", err
	}
	names := make([]string, len(terms))
	for i, t := range terms {
		names[i] = t.Name
	}
	return nextIntakeName(names), nil
}

// startIntake runs the intake under the lowest free name (r.Name is set here).
func startIntake(cfg Config, r intakeRequest) error {
	name, err := freshIntakeName(cfg)
	if err != nil {
		return err
	}
	r.Name = name
	_, err = runHC(cfg.LeadsSession, intakeArgs(cfg, r)...)
	return err
}

// currentLead finds the live lead of a task by its task=<id> label, in the leads session,
// then in the default session. ok is false when no session has one.
func currentLead(cfg Config, id string) (LiveLead, bool, error) {
	var firstErr error
	for _, session := range []string{cfg.LeadsSession, "default"} {
		out, err := runHC(session, "ls", "--json", "--label", "task="+id)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		terms, err := parseHCList(out)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		for _, t := range terms {
			if t.State == "live" && t.Name != "" {
				return LiveLead{Name: t.Name, Session: session, HCStatus: statusText(t.Status), Machine: t.Machine}, true, nil
			}
		}
	}
	return LiveLead{}, false, firstErr
}
