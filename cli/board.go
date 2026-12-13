package main

import (
	"sort"
	"strings"
	"time"
)

// TaskRow is one line of the shared task_rows parser (see taskio.go).
type TaskRow struct {
	ID, Title, Type, Lead, Phase, Updated, Now, Question, Rec string
}

// TaskInfo is a task row plus what the card needs beyond it.
type TaskInfo struct {
	Row      TaskRow
	After    string    // After: of a queued task
	Created  string    // Created: stamp
	Repo     string    // Repo:
	GoalMod  time.Time // goal.txt mtime, the start of a legacy task with no Created; zero when unknown
	NoTriage bool
}

// LiveLead is one live named hc terminal.
type LiveLead struct {
	Name, Session, HCStatus, Machine string
}

// IntakeTerm is one intake terminal started by the board.
type IntakeTerm struct {
	Name          string
	Address       string // hc address in the leads session; rm, read and get use it
	Ask           string
	Live          bool
	ExitCode      int  // meaningful when not Live; -1 when hc gave none
	NoTask        bool // exited 0 but its output names no task of the board
	TaskLaunching bool // exited 0 and named a task still `launching`: it may hold an intake question
}

type cardKind int

const (
	cardTask cardKind = iota
	cardIntake
)

// Card is one card of the board.
type Card struct {
	Kind     cardKind
	ID       string // task id, or the intake terminal's name
	Task     TaskInfo
	Intake   IntakeTerm
	Col      Column
	View     CardView
	AgeMin   int
	TotalMin int
	Lead     LiveLead
	LeadLive bool
}

// BuildInput is everything buildBoard needs, already read from disk and hc.
type BuildInput struct {
	Tasks   []TaskInfo
	Live    []LiveLead // leads session first, then default
	Intakes []IntakeTerm
	Now     time.Time
	Host    string
}

const stampLayout = "2006-01-02 15:04"

func stampOf(t time.Time) string { return t.Format(stampLayout) }

func parseStamp(s string) (time.Time, bool) {
	t, err := time.ParseInLocation(stampLayout, s, time.Local)
	return t, err == nil
}

// minutesBetween is whole minutes from start to end, ageUnknown when the start is
// unknown or after the end.
func minutesBetween(start, end time.Time) int {
	if start.IsZero() || end.IsZero() || end.Before(start) {
		return ageUnknown
	}
	return int(end.Sub(start) / time.Minute)
}

func minutesSince(stamp string, now time.Time) int {
	t, ok := parseStamp(stamp)
	if !ok {
		return ageUnknown
	}
	min := int(now.Sub(t) / time.Minute) // truncates toward zero, as board.sh does
	if !ageKnown(min) {                  // a future Updated: unknown
		return ageUnknown
	}
	return min
}

// sortRows orders tasks newest Updated first; ties by id, A to Z. A missing or
// malformed Updated sorts last.
func sortRows(tasks []TaskInfo) []TaskInfo {
	key := func(t TaskInfo) string {
		if _, ok := parseStamp(t.Row.Updated); ok {
			return t.Row.Updated
		}
		return "0"
	}
	sorted := append([]TaskInfo(nil), tasks...)
	sort.SliceStable(sorted, func(i, j int) bool {
		ki, kj := key(sorted[i]), key(sorted[j])
		if ki != kj {
			return ki > kj
		}
		return sorted[i].Row.ID < sorted[j].Row.ID
	})
	return sorted
}

// findLead returns the first live lead named name; the leads session comes first in live.
func findLead(live []LiveLead, name string) (LiveLead, bool) {
	if name == "" {
		return LiveLead{}, false
	}
	for _, l := range live {
		if l.Name == name {
			return l, true
		}
	}
	return LiveLead{}, false
}

func isClosedPhase(phase string) bool {
	return phase == "done" || phase == "landed" || phase == "landing"
}

// timeText is the right-aligned time of a card: none when queued, the total alone when
// the task is closed, else "<age> (<total>)".
func timeText(t TaskInfo, now time.Time, ageMin int) (text string, total int) {
	phase := t.Row.Phase
	if phase == "queued" {
		return "", ageUnknown
	}
	end := now
	if isClosedPhase(phase) {
		end, _ = parseStamp(t.Row.Updated)
	}
	start, ok := parseStamp(t.Created)
	if !ok {
		start = t.GoalMod
	}
	total = minutesBetween(start, end)
	if isClosedPhase(phase) {
		if !ageKnown(total) {
			return "", total
		}
		return fmtTotal(total), total
	}
	return fmtTime(ageMin, total), total
}

func taskCard(t TaskInfo, in BuildInput, cfg Config) Card {
	row := t.Row
	age := minutesSince(row.Updated, in.Now)
	lead, live := findLead(in.Live, row.Lead)
	st := stateOf(StateInput{
		Phase: row.Phase, LeadLive: live, HCStatus: lead.HCStatus,
		AgeMin: age, Type: row.Type, Pred: t.After, Now: row.Now,
	}, cfg)
	// The flag shows once the task is past plan (plan, queued, launching and no Status never flag).
	noTriage := t.NoTriage
	switch row.Phase {
	case "", "plan", "queued", "launching":
		noTriage = false
	}
	ageText, total := timeText(t, in.Now, age)
	machine := lead.Machine
	if machine == "" {
		machine = in.Host
	}
	leadName := row.Lead
	if leadName == "" {
		leadName = "–"
	}
	title := row.Title
	if title == "" {
		title = row.ID
	}
	return Card{
		Kind: cardTask, ID: row.ID, Task: t, AgeMin: age, TotalMin: total, Lead: lead, LeadLive: live,
		Col: columnOf(ColumnInput{Phase: row.Phase, AgeMin: age, Type: row.Type, Now: row.Now}, cfg),
		View: CardView{
			Title: title, Type: row.Type, AgeText: ageText, Now: row.Now,
			Path: machine + "/" + leadName, State: st, NoTriage: noTriage,
		},
	}
}

// intakeCard is the starting card of an intake terminal: live while it runs, failed when it
// exited non-zero, done without a task when it exited 0 but named no task, done with its task
// launching when that task may still hold a question. An intake that exited 0 and named a task
// that left launching has no card. Every card shows the user's first words (the ask) on row 2.
func intakeCard(t IntakeTerm, host string) (Card, bool) {
	view := CardView{Type: "intake", Path: host + "/" + t.Name, Title: t.Ask}
	if view.Title == "" {
		view.Title = t.Name // asks are not fetched for the one-shot print
	}
	switch {
	case t.Live:
		view.State = State{4, "◌", "starting"}
		view.Row1 = "starting: " + t.Ask
	case t.ExitCode == 0 && t.TaskLaunching:
		view.State = State{2, "◌", "intake done, task launching → Enter"}
		view.Row1 = "intake done, task launching → Enter"
	case t.ExitCode == 0 && !t.NoTask:
		return Card{}, false // settled: its task left launching and has its own card
	case t.ExitCode == 0:
		view.State = State{2, "◌", "intake done, no task → Enter"}
		view.Row1 = "intake done, no task → Enter"
	default:
		view.State = State{0, "✖", "intake failed → Enter"}
		view.Row1 = "intake failed → Enter"
	}
	return Card{Kind: cardIntake, ID: t.Name, Intake: t, Col: ColPlan, View: view}, true
}

// buildBoard returns the cards of each column: red, magenta, yellow, green, dim,
// each group newest Updated first; intake cards after the tasks of their rank.
func buildBoard(in BuildInput, cfg Config) [5][]Card {
	var buckets [5][5][]Card // column, rank
	for _, t := range sortRows(in.Tasks) {
		c := taskCard(t, in, cfg)
		if c.Col == ColHidden {
			continue
		}
		buckets[c.Col][c.View.State.Rank] = append(buckets[c.Col][c.View.State.Rank], c)
	}
	intakes := append([]IntakeTerm(nil), in.Intakes...)
	sort.Slice(intakes, func(i, j int) bool { return intakes[i].Name < intakes[j].Name })
	for _, t := range intakes {
		if c, ok := intakeCard(t, in.Host); ok {
			buckets[ColPlan][c.View.State.Rank] = append(buckets[ColPlan][c.View.State.Rank], c)
		}
	}
	var cols [5][]Card
	for col := range cols {
		for rank := range buckets[col] {
			cols[col] = append(cols[col], buckets[col][rank]...)
		}
	}
	return cols
}

// cardViews returns the views of a column's cards.
func cardViews(cards []Card) []CardView {
	views := make([]CardView, len(cards))
	for i, c := range cards {
		views[i] = c.View
	}
	return views
}

// distinctRepos returns the distinct Repo: values of the tasks, in the order they first appear.
func distinctRepos(tasks []TaskInfo) []string {
	var repos []string
	seen := map[string]bool{}
	for _, t := range sortRows(tasks) {
		r := strings.TrimSpace(t.Repo)
		if r == "" || r == "-" || seen[r] {
			continue
		}
		seen[r] = true
		repos = append(repos, r)
	}
	return repos
}
