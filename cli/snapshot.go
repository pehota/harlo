// The one read of a machine's tasks, and the report `harlo task ls --json` makes of it for the board of another
// machine (docs/delegation/machines.md §2, §3). It carries what was read, not cards: the board that reads
// it computes those with its own rules.
//
// The json names of the types in a snapshot are the contract between machines: a change that breaks a
// reader raises `compatibility` (version.go). testdata/ls.json holds a sample.
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"path/filepath"
	"slices"
	"time"
)

// snapshot is one read of this machine or, decoded, of another one.
type snapshot struct {
	// NeedsUpdate: what harlo there needs is older than pinned. Only `harlo task ls` sets it.
	NeedsUpdate bool `json:"needs_update"`
	// WatcherLive is nil when the live leads could not be read, so nobody knows.
	WatcherLive *bool        `json:"watcher_live"`
	Tasks       []TaskInfo   `json:"tasks"`
	Leads       []LiveLead   `json:"leads"`
	Requests    []Request    `json:"requests"`
	Failed      []Request    `json:"failed_requests"`
	Intakes     []IntakeTerm `json:"intakes"`
	Pings       []Ping       `json:"pings"`
	Seen        int          `json:"pings_seen"` // how many lines of Pings were seen
	Errors      []string     `json:"errors"`     // what could not be read, as text

	failures []readFailure // the same with their causes, to word them for another machine
}

// What a machine's cards cannot be made without.
const (
	readTasks = "tasks"
	readLeads = "live leads"
)

type readFailure struct {
	what string
	err  error
}

// readSnapshot reads the tasks, the intake queue, the headless intakes, the ping inbox and hc once. What
// cannot be read is left out and named in Errors; the error is that of the tasks alone.
func readSnapshot(cfg Config, now time.Time) (snapshot, error) {
	var s snapshot
	fail := func(what string, errs ...error) {
		for _, err := range errs {
			if err != nil {
				s.Errors = append(s.Errors, err.Error())
				s.failures = append(s.failures, readFailure{what, err})
			}
		}
	}
	tasks, tasksErr := loadTasks(cfg, now)
	fail(readTasks, tasksErr)
	live, liveErrs := listAllLive(cfg)
	fail(readLeads, liveErrs...)
	requests, err := readRequests(cfg.IntakeDir)
	fail("Requests", err)
	failed, err := readRequests(filepath.Join(cfg.IntakeDir, "failed"))
	fail("failed Requests", err)
	intakes, err := listIntakes(cfg)
	fail("intakes", err)
	pings, seen, err := readPings(cfg.DelegationsDir)
	fail("pings", err)
	s.Tasks, s.Leads, s.Requests, s.Failed, s.Intakes, s.Pings, s.Seen = tasks, live, requests, failed, intakes, pings, seen
	if found := watcherLive(cfg, live); found || len(liveErrs) == 0 {
		s.WatcherLive = &found
	}
	return s, tasksErr
}

// buildInput is what buildBoard makes the cards of this snapshot from. host names the machine on the cards.
func (s snapshot) buildInput(now time.Time, host string) BuildInput {
	return BuildInput{Tasks: s.Tasks, Live: s.Leads, Requests: s.Requests, Failed: s.Failed, Intakes: s.Intakes, Now: now, Host: host}
}

// unwatched: a task there waits for a watcher and it is known that none is live.
func (s snapshot) unwatched() bool {
	return s.WatcherLive != nil && !*s.WatcherLive && waitsForWatcher(s.Tasks)
}

// Layouts of the stamps in the files.
const pingLayout = "2006-01-02 15:04:05"

// restamp returns a copy with every stamp rewritten by convert; its lists are never nil.
func (s snapshot) restamp(convert func(value, layout string) string) snapshot {
	s.Tasks = append([]TaskInfo{}, s.Tasks...)
	for i := range s.Tasks {
		t := &s.Tasks[i]
		t.Row.Updated, t.Created = convert(t.Row.Updated, stampLayout), convert(t.Created, stampLayout)
	}
	requests := func(in []Request) []Request {
		out := append([]Request{}, in...)
		for i := range out {
			out[i].Created = convert(out[i].Created, stampLayout)
		}
		return out
	}
	s.Requests, s.Failed = requests(s.Requests), requests(s.Failed)
	s.Pings = append([]Ping{}, s.Pings...)
	for i := range s.Pings {
		s.Pings[i].Time = convert(s.Pings[i].Time, pingLayout)
	}
	s.Leads = append([]LiveLead{}, s.Leads...)
	s.Intakes = append([]IntakeTerm{}, s.Intakes...)
	s.Errors = append([]string{}, s.Errors...)
	return s
}

// withOffset turns a stamp of this machine's clock into RFC3339; anything else stays as it is.
func withOffset(value, layout string) string {
	t, err := time.ParseInLocation(layout, value, time.Local)
	if err != nil {
		return value
	}
	return t.Format(time.RFC3339)
}

// toLocal turns an RFC3339 time into a stamp of this machine's clock; anything else stays as it is.
func toLocal(value, layout string) string {
	t, err := time.Parse(time.RFC3339, value)
	if err != nil {
		return value
	}
	return t.In(time.Local).Format(layout)
}

// lsReport is what `harlo task ls --json` prints.
type lsReport struct {
	versionInfo
	snapshot
}

// report is the snapshot as another machine reads it: times with their offset, errors that name nothing
// hidden.
func (s snapshot) report() lsReport {
	s.Errors = s.worded()
	return lsReport{buildVersion(), s.restamp(withOffset)}
}

// worded is the errors of a read, fit to show: those of this machine worded by their causes, those of a
// decoded snapshot as they came.
func (s snapshot) worded() []string {
	if len(s.failures) == 0 {
		return s.Errors
	}
	var out []string
	for _, f := range s.failures {
		out = append(out, f.worded())
	}
	return slices.Compact(out) // both sessions fail the same way
}

func (f readFailure) worded() string {
	cause := causeOf(f.err)
	if cause == hiddenCause {
		cause = setupBroken
	}
	return "cannot read the " + f.what + ": " + cause
}

// unusable is why this read cannot stand for the machine, "" when it can: without its tasks nothing is
// left, and without its live leads the card of every running one would say that it is gone.
func (s snapshot) unusable() string {
	for _, f := range s.failures {
		if f.what == readTasks || f.what == readLeads {
			return f.worded()
		}
	}
	return ""
}

// errIncompatible: the harlo there and the one here do not fit (machines.md §6).
var errIncompatible = errors.New("incompatible harlo")

// decodeReport reads the JSON of a harlo on another machine. The version fields come first, so a report
// of another shape still says that it is incompatible.
func decodeReport(stdout []byte, into any) (versionInfo, error) {
	const unreadable = "cannot read the report of harlo there"
	var v versionInfo
	if err := json.Unmarshal(stdout, &v); err != nil {
		return v, fmt.Errorf("%s: %w", unreadable, err)
	}
	if v.Version == "" {
		return v, errors.New(unreadable + ": it has no version")
	}
	if v.Compatibility != compatibility {
		return v, errIncompatible
	}
	if err := json.Unmarshal(stdout, into); err != nil {
		return v, fmt.Errorf("%s: %w", unreadable, err)
	}
	return v, nil
}

// decodeLs reads what `harlo task ls --json` printed on another machine; its stamps become this machine's.
func decodeLs(stdout []byte) (versionInfo, snapshot, error) {
	var r lsReport
	v, err := decodeReport(stdout, &r)
	if err != nil {
		return v, snapshot{}, err
	}
	s := r.snapshot.restamp(toLocal)
	for i, t := range s.Tasks {
		if !t.GoalMod.IsZero() {
			s.Tasks[i].GoalMod = t.GoalMod.Local()
		}
	}
	return v, s, nil
}

// showReport is what `harlo task show <id> --json` prints: what the Summary and task.md popups need.
type showReport struct {
	versionInfo
	ID string `json:"id"`
	SummaryInput
	Report string `json:"report"`        // report.md of a research task
	Intake string `json:"intake_output"` // what a finished intake of the task said
}

// decodeShow reads what `harlo task show --json` printed on another machine. The reader sets Card.
func decodeShow(stdout []byte) (showReport, error) {
	var r showReport
	_, err := decodeReport(stdout, &r)
	return r, err
}
