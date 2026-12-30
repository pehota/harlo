package main

import (
	"cmp"
	"fmt"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"
)

// TaskRow is one line of the shared task_rows parser (see taskio.go).
type TaskRow struct {
	ID        string `json:"id"`
	Title     string `json:"title"`
	Type      string `json:"type"`
	Lead      string `json:"lead"`
	Phase     string `json:"phase"`
	Updated   string `json:"updated"`
	Now       string `json:"now"`
	Question  string `json:"question"`
	Rec       string `json:"rec"`
	Next      string `json:"next"`
	BlockedOn string `json:"blocked_on"`
}

// TaskInfo is a task row plus what the card needs beyond it.
type TaskInfo struct {
	Row      TaskRow      `json:"row"`
	After    string       `json:"after"`             // After: of a queued task
	Created  string       `json:"created"`           // Created: stamp
	Repo     string       `json:"repo"`              // Repo:
	GoalMod  time.Time    `json:"goal_mod,omitzero"` // goal.txt mtime, the start of a legacy task with no Created; zero when unknown
	NoTriage bool         `json:"no_triage"`
	Plan     planProgress `json:"plan"`

	AgentSeconds *int `json:"agent_seconds"` // agent_seconds of a closed task's scorecard.md; nil when unknown

	// From timeline.log; zero when unknown, and from an older harlo on another machine.
	Started     time.Time `json:"started,omitzero"`      // the first lead's session start
	StatusSince time.Time `json:"status_since,omitzero"` // when the current status word began

	PR      string `json:"pr"`       // PR: the pull request's URL
	PRRound string `json:"pr_round"` // PR round: set while a round of the pull request runs

	BlockedBy    string `json:"blocked_by"`    // Blocked by: the task a paused task waits on
	OnUnblock    string `json:"on_unblock"`    // On unblock: `resume "<message>"` or `ask`
	BlockerPhase string `json:"blocker_phase"` // Status and Now of the blocker, read from its task.md when its row is not on the board
	BlockerNow   string `json:"blocker_now"`
}

// LiveLead is one live named hc terminal.
type LiveLead struct {
	Name     string `json:"name"`
	Session  string `json:"session"`
	HCStatus string `json:"status"`
	Machine  string `json:"machine"`
}

type cardKind int

const (
	cardTask cardKind = iota
	cardRequest
	cardIntake
	cardFailedRequest // a Request dispatch could not start, kept in INTAKE_DIR/failed/
	cardDateHeader    // a group header of the Done column: one local date
)

// Card is one card of the board.
type Card struct {
	Kind     cardKind
	Machine  string // the id of the other machine that holds it, "" for this one
	ID       string // task id, or the Request file name
	Task     TaskInfo
	Request  Request
	Intake   IntakeTerm
	Pause    string // why an intake paused the task: question, cantlaunch, or ""
	Answered string // "answer" or "retry": the follow-up was sent and is pending or being processed
	Col      Column
	View     CardView
	AgeMin   int
	Times    taskTimes
	Lead     LiveLead
	LeadLive bool
}

// BuildInput is everything buildBoard needs, already read from disk and hc.
type BuildInput struct {
	Tasks    []TaskInfo
	Live     []LiveLead // leads session first, then default
	Requests []Request  // pending Requests of the intake queue, oldest first
	Intakes  []IntakeTerm
	Failed   []Request // Requests in INTAKE_DIR/failed/, with their Error
	Now      time.Time
	Host     string    // this machine's host name, or hc's name of another one
	Machine  string    // the id of another machine, "" for this one
	Conn     connState // of another machine
	Outdated bool      // of another machine: its last read failed, so what runs there now is not known
}

// address is what a card is known by: two machines can hold the same id.
func address(machine, id string) string {
	if machine == "" {
		return id
	}
	return machine + "/" + id
}

func (c Card) address() string { return address(c.Machine, c.ID) }

const stampLayout = "2006-01-02 15:04"

func stampOf(t time.Time) string { return t.Format(stampLayout) }

func parseStamp(s string) (time.Time, bool) {
	t, err := time.ParseInLocation(stampLayout, s, time.Local)
	return t, err == nil
}

// minutesBetween is whole minutes from start to end, ageUnknown when one of them is unknown or the
// start is a minute or more after the end: a stamp has no seconds.
func minutesBetween(start, end time.Time) int {
	if start.IsZero() || end.IsZero() {
		return ageUnknown
	}
	minutes := int(end.Sub(start) / time.Minute) // truncates toward zero
	if !ageKnown(minutes) {
		return ageUnknown
	}
	return minutes
}

func minutesSince(stamp string, now time.Time) int {
	t, _ := parseStamp(stamp)
	return minutesBetween(t, now) // a future Updated: unknown
}

// updatedKey sorts by Updated; a missing or malformed one is the oldest.
func updatedKey(t TaskInfo) string {
	if _, ok := parseStamp(t.Row.Updated); ok {
		return t.Row.Updated
	}
	return "0"
}

// sortRows orders tasks newest Updated first; ties by id, A to Z. A missing or
// malformed Updated sorts last.
func sortRows(tasks []TaskInfo) []TaskInfo {
	sorted := append([]TaskInfo(nil), tasks...)
	sort.SliceStable(sorted, func(i, j int) bool {
		ki, kj := updatedKey(sorted[i]), updatedKey(sorted[j])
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

// taskTimes are the times of a task in minutes, ageUnknown where not known.
type taskTimes struct {
	Status int // in the current status
	Lead   int // from Created to the end
	Cycle  int // from the first lead's start to the end
	Agent  int // with agents at work
}

// isOver: the task sits in the Done column, so its lead and cycle time end at Updated.
func isOver(row TaskRow) bool {
	return row.Phase == "landed" || row.Phase == "done" && !waitsForLanding(row.Phase, row.Type, row.Now)
}

func timesOf(t TaskInfo, now time.Time) taskTimes {
	end := now
	if isOver(t.Row) {
		end, _ = parseStamp(t.Row.Updated) // zero, so unknown, when it cannot be read
	}
	created, ok := parseStamp(t.Created)
	if !ok {
		created = t.GoalMod
	}
	times := taskTimes{
		Status: minutesBetween(t.StatusSince, now),
		Lead:   minutesBetween(created, end),
		Cycle:  minutesBetween(t.Started, end),
		Agent:  ageUnknown,
	}
	if t.AgentSeconds != nil {
		times.Agent = *t.AgentSeconds / 60
		if ageKnown(times.Lead) {
			times.Agent = min(times.Agent, times.Lead)
		}
	}
	return times
}

// timeText is the right-aligned time of a card: none when queued, "<lead> (<cycle>)" when the task is
// over, else "<time in status> (<cycle>)". An unknown time is left out, the cycle time keeps its brackets.
// first is the first of the two alone, "" when the text shows one or none.
func timeText(row TaskRow, times taskTimes) (text, first string) {
	if row.Phase == "queued" {
		return "", ""
	}
	head := ""
	switch {
	case isOver(row):
		if ageKnown(times.Lead) {
			head = fmtTotal(times.Lead)
		}
	case ageKnown(times.Status):
		head = fmtAge(times.Status)
	}
	if !ageKnown(times.Cycle) {
		return head, ""
	}
	cycle := "(" + fmtTotal(times.Cycle) + ")"
	if head == "" {
		return cycle, ""
	}
	return head + " " + cycle, head
}

// blockerStateOf is where the task a paused task waits on stands: running, done (waits to land),
// landed or stopped. A blocker that is missing, stopped, cancelled, never launched or whose lead is
// dead is stopped: the cases the watcher's chain-cancel treats as a dead predecessor.
func blockerStateOf(t TaskInfo, in BuildInput) string {
	phase, now, typ, lead := t.BlockerPhase, t.BlockerNow, "build", ""
	for _, o := range in.Tasks {
		if o.Row.ID == t.BlockedBy {
			phase, now, typ, lead = o.Row.Phase, o.Row.Now, o.Row.Type, o.Row.Lead
		}
	}
	stoppedNow := strings.HasPrefix(now, "stopped") || strings.HasPrefix(now, "cancelled") || strings.Contains(now, "never launched")
	switch phase {
	case "":
		return "stopped"
	case "landed":
		return "landed"
	case "done":
		switch {
		case stoppedNow:
			return "stopped"
		case typ == "research":
			return "landed"
		}
		return "done"
	case "landing", "pr":
		return "done"
	case "queued", "paused", "launching":
		return "running"
	}
	if _, live := findLead(in.Live, lead); !live {
		return "stopped"
	}
	return "running"
}

// unfinishedPreds are the ids of the After: list (comma separated, `-` is a root) whose task is
// still to finish, in list order. One board rule for every predecessor type: a task is finished
// when its row is done, pr, landing or landed, or has no row (hidden: done or landed long ago). A
// fan-in whose build predecessors are done but not landed shows the watcher's `Now:` instead.
func unfinishedPreds(after string, tasks []TaskInfo) []string {
	phase := map[string]string{}
	for _, t := range tasks {
		phase[t.Row.ID] = t.Row.Phase
	}
	var out []string
	for _, id := range strings.Split(after, ",") {
		id = strings.TrimSpace(id)
		p, onBoard := phase[id]
		if id == "" || id == "-" || !onBoard || p == "done" || p == "pr" || p == "landing" || p == "landed" {
			continue
		}
		out = append(out, id)
	}
	return out
}

func taskCard(t TaskInfo, in BuildInput, cfg Config) Card {
	row := t.Row
	age := minutesSince(row.Updated, in.Now)
	lead, live := findLead(in.Live, row.Lead)
	si := StateInput{
		Phase: row.Phase, LeadLive: live, HCStatus: lead.HCStatus,
		AgeMin: age, Type: row.Type, Pred: strings.Join(unfinishedPreds(t.After, in.Tasks), ", "), Now: row.Now, Next: row.Next, BlockedOn: row.BlockedOn, HasPR: t.PR != "",
	}
	if t.BlockedBy != "" {
		si.BlockedBy, si.BlockerState = blockerSlug(t.BlockedBy), blockerStateOf(t, in)
		si.OnUnblock, _, _ = strings.Cut(t.OnUnblock, " ")
	}
	st := stateOf(si, cfg)
	// The flag shows once the task is past plan (plan, queued, launching and no Status never flag, nor does pr).
	noTriage := t.NoTriage
	switch row.Phase {
	case "", "plan", "queued", "launching", "pr":
		noTriage = false
	}
	times := timesOf(t, in.Now)
	ageText, firstTime := timeText(row, times)
	machine := lead.Machine
	if machine == "" || in.Machine != "" {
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
	// Row 4 counts the plan only while the task is under way.
	plan := t.Plan
	switch row.Phase {
	case "queued", "launching", "pr", "landing", "landed", "done":
		plan = planProgress{}
	}
	c := Card{
		Kind: cardTask, ID: row.ID, Task: t, Pause: pauseOf(row.Phase, row.Now), AgeMin: age, Times: times, Lead: lead, LeadLive: live,
		Col: columnOf(ColumnInput{Phase: row.Phase, AgeMin: age, Type: row.Type, Now: row.Now}, cfg),
		View: CardView{
			Title: title, Type: row.Type, AgeText: ageText, FirstTime: firstTime, Now: row.Now,
			Path: machine + "/" + leadName, State: st, NoTriage: noTriage,
			FullState: pausedOnBlocker(si) || row.Phase == "pr", PRRound: t.PRRound != "",
			Plan: plan, Blinks: plan.Started > 0 && row.Phase != "paused" && live && lead.HCStatus == "working" && !in.Outdated,
		},
	}
	return markFollowUp(c, in)
}

// markFollowUp moves a task paused by its intake to Plan while the follow-up is on its way: a pending
// Request with its Id (the answer, or the retry) or a live intake-<id> terminal. The card reads
// `◌ answered → resuming` (question) or `◌ retrying` (can't launch), dim, with the first words of the answer
// on row 2 when a pending Request holds it. Once the intake has changed the Status the task is not paused
// any more and its own card takes over.
func markFollowUp(c Card, in BuildInput) Card {
	if c.Pause == "" {
		return c
	}
	var pending Request
	found := false
	for _, r := range in.Requests {
		if r.ID == c.ID {
			pending, found = r, true
			break
		}
	}
	live := false
	for _, t := range in.Intakes {
		if t.Live && t.ID == c.ID {
			live = true
		}
	}
	if !found && !live {
		return c
	}
	c.Col, c.Request = ColPlan, pending
	c.View.Now = ""
	if c.Pause == "question" {
		c.Answered = "answer"
		c.View.State = State{4, "◌", "answered → resuming"}
		if found && pending.Answer == "yes" && firstWords(pending.Body) != "" {
			c.View.Title = firstWords(pending.Body)
		}
	} else {
		c.Answered = "retry"
		c.View.State = State{4, "◌", "retrying"}
	}
	return c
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

// idWords is a task id read as words, for the card of an intake whose Request is not a task yet: the id
// without its date prefix, dashes as spaces. Both id shapes: `<MMDD>-<slug>` (an intake's) and
// `<r|b>-<MMDD>-<slug>` (a hand-run /delegate's).
func idWords(id string) string {
	rest := id
	if i := strings.Index(rest, "-"); i == 1 && (rest[0] == 'r' || rest[0] == 'b') {
		rest = rest[2:]
	}
	if len(rest) > 5 && rest[4] == '-' && strings.Trim(rest[:4], "0123456789") == "" {
		rest = rest[5:]
	}
	return strings.ReplaceAll(rest, "-", " ")
}

// intakeCard is the card of a headless intake: `◌ intake` while it runs, red `✖ intake failed → Enter`
// when it exited non-zero (Enter shows its output).
func intakeCard(t IntakeTerm) Card {
	view := CardView{Title: idWords(t.ID), Type: "intake", Path: "–", State: State{4, "◌", "intake"}}
	switch {
	case t.NoTask:
		view.State = State{0, "✖", "intake made no task → Enter"}
	case !t.Live:
		view.State = State{0, "✖", "intake failed → Enter"}
	}
	return Card{Kind: cardIntake, ID: "intake-" + t.ID, Intake: t, Col: ColPlan, View: view}
}

// failedRequestCard is the red card of a Request that dispatch could not start.
func failedRequestCard(r Request) Card {
	c := requestCard(r)
	c.Kind = cardFailedRequest
	c.ID = "failed/" + r.Name
	c.View.State = State{0, "✖", "dispatch failed → Enter"}
	return c
}

// buildBoard returns the cards of each column of one machine.
func buildBoard(in BuildInput, cfg Config) [5][]Card { return buildFleet([]BuildInput{in}, cfg) }

// buildFleet returns the cards of each column over all these machines: red, magenta, yellow, green, dim,
// each group newest Updated first; intake cards, then Request cards (oldest first), after the tasks of their rank.
func buildFleet(inputs []BuildInput, cfg Config) [5][]Card {
	var buckets [5][5][]Card // column, rank
	add := func(cards ...Card) {
		for _, c := range cards {
			if c.Col != ColHidden {
				buckets[c.Col][c.View.State.Rank] = append(buckets[c.Col][c.View.State.Rank], c)
			}
		}
	}
	var tasks, intakes, failed, requests []Card
	for _, in := range inputs {
		of := func(c Card) Card {
			if in.Machine != "" {
				c.Machine, c.View.Machine, c.View.Conn = in.Machine, in.Host, in.Conn
			}
			return c
		}
		hasTask := map[string]bool{}
		for _, t := range sortRows(in.Tasks) {
			hasTask[t.Row.ID] = true
			tasks = append(tasks, of(taskCard(t, in, cfg)))
		}
		for _, t := range in.Intakes {
			if t.Live && hasTask[t.ID] {
				continue // once task.md exists the task's own card takes its place
			}
			intakes = append(intakes, of(intakeCard(t)))
		}
		for _, r := range in.Failed {
			failed = append(failed, of(failedRequestCard(r)))
		}
		for _, r := range in.Requests {
			if r.ID == "" || !hasTask[r.ID] { // a follow-up shows on its task card
				requests = append(requests, of(requestCard(r)))
			}
		}
	}
	// A Request's name is its machine's local time, so those of several machines go by the converted one.
	byAge := func(a, b Card) int {
		if len(inputs) > 1 {
			if c := cmp.Compare(a.Request.Created, b.Request.Created); c != 0 {
				return c
			}
		}
		return cmp.Compare(a.Request.Name, b.Request.Name)
	}
	if len(inputs) > 1 {
		slices.SortStableFunc(tasks, func(a, b Card) int {
			return cmp.Or(cmp.Compare(updatedKey(b.Task), updatedKey(a.Task)), cmp.Compare(a.ID, b.ID), cmp.Compare(a.Machine, b.Machine))
		})
	}
	slices.SortStableFunc(failed, byAge)
	slices.SortStableFunc(requests, byAge)
	add(tasks...)
	add(intakes...)
	add(failed...)
	add(requests...)
	var cols [5][]Card
	for col := range cols {
		for rank := range buckets[col] {
			cols[col] = append(cols[col], buckets[col][rank]...)
		}
	}
	cols[ColDone] = groupDone(cols[ColDone])
	return cols
}

const (
	dateHeaderPrefix = "date:"
	noOpenDate       = "none" // the open date after the user folded it: every date stays folded
)

// doneDate is the local calendar date (YYYY-MM-DD) of a Done card's Updated stamp.
func doneDate(c Card) string {
	t, _ := parseStamp(c.Task.Row.Updated)
	return t.Format("2006-01-02")
}

// groupDone puts a date header before the cards of each date, newest date first; the
// cards keep their order within a date.
func groupDone(cards []Card) []Card {
	byDate := map[string][]Card{}
	var dates []string
	for _, c := range cards {
		d := doneDate(c)
		if byDate[d] == nil {
			dates = append(dates, d)
		}
		byDate[d] = append(byDate[d], c)
	}
	sort.Sort(sort.Reverse(sort.StringSlice(dates)))
	var out []Card
	for _, d := range dates {
		header := fmt.Sprintf("%s (%d)", d, len(byDate[d]))
		out = append(out, Card{Kind: cardDateHeader, ID: dateHeaderPrefix + d, Col: ColDone, View: CardView{Header: header}})
		out = append(out, byDate[d]...)
	}
	return out
}

// foldDone shows the cards of the open date only, every header stays. An open date
// that is not in the column falls back to the newest, unless it is noOpenDate. It returns the date it opened.
func foldDone(full []Card, open string) ([]Card, string) {
	has := false
	for _, c := range full {
		has = has || c.ID == dateHeaderPrefix+open
	}
	if !has && open != noOpenDate && len(full) > 0 {
		open = strings.TrimPrefix(full[0].ID, dateHeaderPrefix)
	}
	var out []Card
	shown := false
	for _, c := range full {
		if c.Kind == cardDateHeader {
			shown = c.ID == dateHeaderPrefix+open
			c.View.Open = shown
		} else if !shown {
			continue
		}
		out = append(out, c)
	}
	return out, open
}

// foldedDoneDate returns the date of the card with this address when it is in full but not in shown.
func foldedDoneDate(full, shown []Card, address string) (string, bool) {
	for _, c := range shown {
		if c.address() == address {
			return "", false
		}
	}
	date := ""
	for _, c := range full {
		if c.Kind == cardDateHeader {
			date = strings.TrimPrefix(c.ID, dateHeaderPrefix)
		} else if c.address() == address {
			return date, true
		}
	}
	return "", false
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
