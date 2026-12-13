package main

import (
	"path/filepath"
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

type cardKind int

const (
	cardTask cardKind = iota
	cardRequest
)

// Card is one card of the board.
type Card struct {
	Kind     cardKind
	ID       string // task id, or the Request file name
	Task     TaskInfo
	Request  Request
	Col      Column
	View     CardView
	AgeMin   int
	TotalMin int
	Lead     LiveLead
	LeadLive bool
}

// BuildInput is everything buildBoard needs, already read from disk and hc.
type BuildInput struct {
	Tasks    []TaskInfo
	Live     []LiveLead // leads session first, then default
	Requests []Request  // pending Requests of the intake queue, oldest first
	Now      time.Time
	Host     string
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

// firstWords is the user's words on one line, for row 2 of a Request card.
func firstWords(body string) string {
	return strings.Join(strings.Fields(body), " ")
}

// requestCard is the card of a pending Request: `· requested`, the first words, `request`, and the
// repo folder name (– when it names none).
func requestCard(r Request) Card {
	folder := "–"
	if r.Repo != "" {
		folder = filepath.Base(r.Repo)
	}
	view := CardView{Title: firstWords(r.Body), Type: "request", Path: folder, State: State{4, "·", "requested"}}
	return Card{Kind: cardRequest, ID: r.Name, Request: r, Col: ColPlan, View: view}
}

// buildBoard returns the cards of each column: red, magenta, yellow, green, dim,
// each group newest Updated first; Request cards after the tasks of their rank, oldest first.
func buildBoard(in BuildInput, cfg Config) [5][]Card {
	var buckets [5][5][]Card // column, rank
	for _, t := range sortRows(in.Tasks) {
		c := taskCard(t, in, cfg)
		if c.Col == ColHidden {
			continue
		}
		buckets[c.Col][c.View.State.Rank] = append(buckets[c.Col][c.View.State.Rank], c)
	}
	requests := append([]Request(nil), in.Requests...)
	sort.Slice(requests, func(i, j int) bool { return requests[i].Name < requests[j].Name })
	for _, r := range requests {
		c := requestCard(r)
		buckets[ColPlan][c.View.State.Rank] = append(buckets[ColPlan][c.View.State.Rank], c)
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
