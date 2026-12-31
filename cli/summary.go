package main

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// SummaryItem is a field (Label and Value), a section (Label and Lines) or, with
// everything empty, a blank row.
type SummaryItem struct {
	Label string
	Value string
	Lines []string
}

// Summary is the projection of one task.md (and checks.md) for display.
type Summary struct {
	HeaderLeft string // id, type, card sign and text
	HeaderTime string // the card's time
	Title      string
	Items      []SummaryItem
}

// SummaryInput is what projectSummary reads. `harlo task show` sends it, all but the Card, which the reading
// board has: its json names are part of the contract between machines.
type SummaryInput struct {
	Card       Card   `json:"-"`
	TaskMD     string `json:"task_md"`
	ChecksMD   string `json:"checks_md"`
	FullMD     string `json:"full_md"`     // full.md, the last full check
	DonePing   string `json:"done_ping"`   // text of the last `done:` ping of the task, without `done: <id> `
	ReportPath string `json:"report_path"` // the report of the task when it exists
	Next       string `json:"next"`        // Next: of the Status line
	Blocked    string `json:"blocked_on"`  // Blocked on:
	Iter       string `json:"iteration"`   // Iteration:
	Lead       string `json:"lead"`        // Lead:
	Repo       string `json:"repo"`        // Repo:
	Home       string `json:"home"`        // replaced by ~ in the Repo

	PRStateJSON string    `json:"pr_state"`  // <task dir>/pr/state.json
	Rounds      []PRRound `json:"pr_rounds"` // <task dir>/pr/round-<n>.json, oldest first
}

// section is one `## ` section of a task.md: its heading (after "## ") and body lines.
type section struct {
	Heading string
	Body    []string
}

// splitSections splits a task.md on `## ` headings, in document order. Lines before the
// first heading are dropped.
func splitSections(md string) []section {
	var sections []section
	for _, line := range strings.Split(md, "\n") {
		if heading, ok := strings.CutPrefix(line, "## "); ok {
			sections = append(sections, section{Heading: strings.TrimSpace(heading)})
			continue
		}
		if n := len(sections); n > 0 {
			sections[n-1].Body = append(sections[n-1].Body, line)
		}
	}
	return sections
}

// sectionByPrefix returns the body of the first section whose heading starts with prefix.
func sectionByPrefix(sections []section, prefix string) ([]string, bool) {
	for _, s := range sections {
		if strings.HasPrefix(s.Heading, prefix) {
			return s.Body, true
		}
	}
	return nil, false
}

var (
	placeholder      = regexp.MustCompile(`<[^<>]+>`)
	placeholderAlone = regexp.MustCompile(`^<[^<>]+>$`)
)

// contentLines drops blank lines, the template's parenthesised hint lines and lines
// that are only a `<placeholder>`. With dropPlaceholders it also drops lines that
// hold a `<placeholder>` among other words.
func contentLines(body []string, dropPlaceholders bool) []string {
	var out []string
	for _, l := range body {
		t := strings.TrimSpace(l)
		switch {
		case t == "":
		case strings.HasPrefix(t, "(") && strings.HasSuffix(t, ")"):
		case placeholderAlone.MatchString(t):
		case dropPlaceholders && placeholder.MatchString(t):
		default:
			out = append(out, t)
		}
	}
	return out
}

// intakeDecisions are the lines of a Decisions section that the intake wrote, `- Intake: <text>`, without
// the prefix: what it read from the user's words (the type, the repo, a default it took).
func intakeDecisions(body []string) []string {
	var out []string
	for _, l := range body {
		if text, ok := strings.CutPrefix(strings.TrimSpace(l), "- Intake:"); ok && strings.TrimSpace(text) != "" {
			out = append(out, strings.TrimSpace(text))
		}
	}
	return out
}

// goalLines is the user's words cut to 3 lines, with … when longer.
func goalLines(lines []string) []string {
	const keep = 3
	if len(lines) <= keep {
		return lines
	}
	cut := append([]string(nil), lines[:keep]...)
	cut[keep-1] += "…"
	return cut
}

// lastVerdict is the text after `Verdict:` on the last line holding it ("" when none).
func lastVerdict(lines []string) string {
	for i := len(lines) - 1; i >= 0; i-- {
		if _, rest, ok := strings.Cut(lines[i], "Verdict:"); ok {
			return strings.TrimSpace(rest)
		}
	}
	return ""
}

var checksHeader = regexp.MustCompile(`^# Checks .*@ diff (\S+)`)

// checksSummary is "<passed>/<command rows> pass, <v> verifier @ diff <hash>" from checks.md,
// as run-checks.sh words it: verifier rows are not in the denominator. The Result column is
// the second from last (the last is Exit). "" when there are no rows.
func checksSummary(md string) string {
	diff, commands, pass, verifiers := "", 0, 0, 0
	inTable := false
	for _, line := range strings.Split(md, "\n") {
		if m := checksHeader.FindStringSubmatch(line); m != nil {
			diff = m[1]
		}
		t := strings.TrimSpace(line)
		if !strings.HasPrefix(t, "|") {
			continue
		}
		if strings.Contains(t, "---") {
			inTable = true
			continue
		}
		cells := strings.Split(strings.Trim(t, "|"), "|")
		if !inTable || len(cells) < 2 {
			continue
		}
		result := strings.TrimSpace(cells[len(cells)-2])
		switch {
		case result == "verifier":
			verifiers++
		case strings.HasPrefix(result, "pass") && (len(result) == 4 || result[4] == ' '):
			commands++
			pass++
		default:
			commands++
		}
	}
	if commands+verifiers == 0 {
		return ""
	}
	s := fmt.Sprintf("%d/%d pass, %d verifier", pass, commands, verifiers)
	if diff != "" {
		s += " @ diff " + diff
	}
	return s
}

var fullHeader = regexp.MustCompile(`^# Full check .*@ diff (\S+)`)

// fullSummary is "<Result> @ diff <hash>" from full.md: the Result: line and the diff of its first
// line. "" when there is no Result: line.
func fullSummary(md string) string {
	diff, result := "", ""
	for _, line := range strings.Split(md, "\n") {
		if m := fullHeader.FindStringSubmatch(line); m != nil && diff == "" {
			diff = m[1]
		}
		if r, ok := strings.CutPrefix(line, "Result:"); ok && result == "" {
			result = strings.TrimSpace(r)
		}
	}
	if result != "" && diff != "" {
		result += " @ diff " + diff
	}
	return result
}

// donePing is the text of the last `done: ` ping of the task, without `done: <id> `. "" when none.
func donePing(pings []Ping, id string) string {
	for i := len(pings) - 1; i >= 0; i-- {
		if text, ok := strings.CutPrefix(pings[i].Text, "done: "); ok && pings[i].ID == id {
			return strings.TrimPrefix(text, id+" ")
		}
	}
	return ""
}

// finished is whether the task's delivery is there to judge: its phase is done, pr, landing or landed.
func finished(phase string) bool {
	return phase == "done" || phase == "pr" || phase == "landing" || phase == "landed"
}

func tildeHome(path, home string) string {
	if home != "" && (path == home || strings.HasPrefix(path, home+"/")) {
		return "~" + strings.TrimPrefix(path, home)
	}
	return path
}

// headerText is the card text of the Summary header: for a sign that says what the user
// must do it is the whole state text (⊘ prompt → attach, answer it), else the card's row 1 text.
func headerText(v CardView) string {
	switch v.State.Sign {
	case "?", "!", "⊘", "✖", "✓":
		return v.State.Text
	}
	return rowOneText(v)
}

// timesLine names each known time of a task and the age of its last update.
func timesLine(c Card) string {
	var parts []string
	for _, t := range []struct {
		name    string
		minutes int
	}{{"lead", c.Times.Lead}, {"cycle", c.Times.Cycle}, {"agents", c.Times.Agent}} {
		if ageKnown(t.minutes) {
			parts = append(parts, t.name+" "+fmtTotal(t.minutes))
		}
	}
	if ageKnown(c.AgeMin) {
		parts = append(parts, "last update "+fmtAge(c.AgeMin)+" ago")
	}
	return strings.Join(parts, " · ")
}

// projectSummary computes the Summary of one task. Empty or template-only sections are hidden.
func projectSummary(in SummaryInput) Summary {
	c := in.Card
	isBuild := c.Task.Row.Type != "research"
	sections := splitSections(in.TaskMD)
	s := Summary{
		HeaderLeft: fmt.Sprintf("%s · %s · %s %s", c.ID, c.Task.Row.Type, c.View.State.Sign, headerText(c.View)),
		HeaderTime: c.View.AgeText,
		Title:      c.View.Title,
	}
	field := func(label, value string) {
		if value != "" {
			s.Items = append(s.Items, SummaryItem{Label: label, Value: value})
		}
	}
	section := func(label, prefix string, lines func([]string) []string) {
		body, ok := sectionByPrefix(sections, prefix)
		if !ok {
			return
		}
		if l := lines(body); len(l) > 0 {
			s.Items = append(s.Items, SummaryItem{Label: label, Lines: l})
		}
	}

	status := c.Task.Row.Phase
	if c.Task.Row.Now != "" {
		status += " · Now: " + c.Task.Row.Now
	}
	if in.Next != "" {
		status += " · Next: " + in.Next
	}
	field("Status", status)
	field("Time", timesLine(c))
	field("Blocked", in.Blocked)

	leadName, leadState := in.Lead, "gone"
	if c.LeadLive {
		leadName, leadState = c.Lead.Name, "live"
	}
	if leadName != "" {
		lead := leadName + " · " + leadState
		if in.Iter != "" {
			lead += " · iteration " + in.Iter
		}
		field("Lead", lead)
	}
	if in.Repo != "" && in.Repo != "-" {
		repo := tildeHome(in.Repo, in.Home)
		if isBuild {
			repo += " · build/" + c.ID
		}
		field("Repo", repo)
	}

	// The delivery leads for a finished task: what to judge before landing, without scrolling.
	if finished(c.Task.Row.Phase) {
		field("Lead said", in.DonePing)
		if isBuild {
			field("Full", fullSummary(in.FullMD))
		}
		field("Report", in.ReportPath)
		section("Polish skipped", "Polish skipped", func(b []string) []string { return contentLines(b, false) })
		section("Follow-ups", "Follow-ups", func(b []string) []string { return contentLines(b, false) })
	}
	s.Items = append(s.Items, prItems(in)...)
	s.Items = append(s.Items, SummaryItem{})
	if steps := planSteps(in.TaskMD); len(steps) > 0 {
		p := progressOf(steps)
		item := SummaryItem{Label: fmt.Sprintf("Plan %d/%d", p.Done, p.Total)}
		for _, step := range steps {
			mark := "[ ] "
			switch {
			case step.Done:
				mark = "[x] "
			case step.Started:
				mark = "[~] "
			}
			item.Lines = append(item.Lines, mark+step.Text)
		}
		s.Items = append(s.Items, item)
	}
	section("Your words", "Goal (the user's words)", func(b []string) []string { return goalLines(contentLines(b, false)) })
	section("Inputs", "Inputs", func(b []string) []string { return contentLines(b, false) })
	section("Done when", "Done when", func(b []string) []string { return contentLines(b, true) })
	section("Open questions (need you)", "Open questions", func(b []string) []string { return contentLines(b, false) })
	section("Intake read", "Decisions I made", intakeDecisions)
	if body, ok := sectionByPrefix(sections, "Verdict"); ok {
		field("Verdict", lastVerdict(contentLines(body, false)))
	}
	if isBuild {
		field("Checks", checksSummary(in.ChecksMD))
	}
	return s
}

// box is a bordered popup: a top border with a header, scrollable body rows, and a
// tail (blank row, footer, bottom border) that stays in view.
type box struct {
	Top  string
	Body []string
	Tail []string
}

// all returns every row of the box.
func (b box) all() []string {
	return append(append([]string{b.Top}, b.Body...), b.Tail...)
}

// visibleBody is how many body rows fit in maxH rows.
func (b box) visibleBody(maxH int) int {
	return max(1, maxH-1-len(b.Tail))
}

// maxScroll is the largest scroll offset for maxH rows.
func (b box) maxScroll(maxH int) int {
	return max(0, len(b.Body)-b.visibleBody(maxH))
}

// fit returns the rows to draw in at most maxH rows, scrolled by scroll (clamped), and the clamped scroll.
func (b box) fit(scroll, maxH int) ([]string, int) {
	scroll = max(0, min(scroll, b.maxScroll(maxH)))
	body := b.Body[scroll:min(len(b.Body), scroll+b.visibleBody(maxH))]
	return append(append([]string{b.Top}, body...), b.Tail...), scroll
}

// boxSpec is the frame of a box: Left and Right fill the top border, Footer is the key
// hint row, Width the widest the box may be, in characters: it is drawn as wide as its
// longest row needs, up to that.
type boxSpec struct {
	Left, Right, Footer string
	Width               int
}

// newBox builds a box around the body rows. Its width is the longest of the body rows (all
// of them, so scrolling never resizes it), the header and the footer, plus the 4 frame
// characters, capped at spec.Width.
func newBox(body []string, spec boxSpec) box {
	left, right, footer := spec.Left, spec.Right, spec.Footer
	header := runeLen(left)
	if right != "" {
		header += 1 + runeLen(right)
	}
	content := max(header, runeLen(footer))
	for _, t := range body {
		content = max(content, runeLen(t))
	}
	width := min(max(spec.Width, 30), content+4)
	inner := width - 4
	line := func(text string) string { return "│ " + padRunes(cutRunes(text, inner), inner) + " │" }
	room := inner
	if right != "" {
		room = inner - runeLen(right) - 1
	}
	if runeLen(left) > room {
		left = cutRunes(left, room-1) + "…"
	}
	head := padRunes(left, room)
	if right != "" {
		head += " " + right
	}
	b := box{Top: "┌ " + head + " ┐"}
	for _, t := range body {
		b.Body = append(b.Body, line(t))
	}
	b.Tail = []string{line(""), line(footer), "└" + strings.Repeat("─", width-2) + "┘"}
	return b
}

// hardWrap breaks a line into pieces of at most width runes, keeping its spaces.
func hardWrap(line string, width int) []string {
	line = strings.ReplaceAll(line, "\t", "    ")
	r := []rune(line)
	if len(r) == 0 {
		return []string{""}
	}
	var out []string
	for len(r) > width {
		out = append(out, string(r[:width]))
		r = r[width:]
	}
	return append(out, string(r))
}

// textBox is a popup showing text as it is (task.md, hc read output), wrapped at the
// widest the box may be.
func textBox(text string, spec boxSpec) box {
	inner := max(spec.Width, 30) - 4
	var body []string
	for _, l := range strings.Split(strings.TrimRight(text, "\n"), "\n") {
		body = append(body, hardWrap(l, inner)...)
	}
	return newBox(body, spec)
}

const summaryLabelWidth = 10

// summaryBox draws a Summary as a popup box of at most width characters, wrapped at width.
func summaryBox(s Summary, footer string, width int) box {
	inner := max(width, 30) - 4
	body := []string{s.Title, ""}
	for _, it := range s.Items {
		switch {
		case it.Label == "":
			body = append(body, "")
		case len(it.Lines) > 0:
			body = append(body, it.Label)
			for _, l := range it.Lines {
				if l == "" { // a paragraph break of a held draft
					body = append(body, "")
				}
				for _, w := range wrapText(l, inner-2) {
					body = append(body, "  "+w)
				}
			}
		default:
			for i, w := range wrapText(it.Value, inner-summaryLabelWidth) {
				label := ""
				if i == 0 {
					label = it.Label
				}
				body = append(body, padRunes(label, summaryLabelWidth)+w)
			}
		}
	}
	return newBox(body, boxSpec{Left: s.HeaderLeft, Right: s.HeaderTime, Footer: footer, Width: width})
}

// renderSummary draws a whole Summary box, unscrolled.
func renderSummary(s Summary, footer string, width int) []string {
	return summaryBox(s, footer, width).all()
}

// loadSummaryInput reads task.md and checks.md of a card, and its header fields.
func loadSummaryInput(cfg Config, c Card) (SummaryInput, error) {
	in := SummaryInput{Card: c}
	dir := filepath.Join(cfg.DelegationsDir, c.ID)
	body, err := os.ReadFile(filepath.Join(dir, "task.md"))
	if err != nil {
		return in, err
	}
	in.TaskMD = string(body)
	if checks, err := os.ReadFile(filepath.Join(dir, "checks.md")); err == nil {
		in.ChecksMD = string(checks)
	}
	if full, err := os.ReadFile(filepath.Join(dir, "full.md")); err == nil {
		in.FullMD = string(full)
	}
	if report := reportFile(dir); fileExists(report) {
		in.ReportPath = report
	}
	if state, err := os.ReadFile(filepath.Join(dir, "pr", "state.json")); err == nil {
		in.PRStateJSON = string(state)
	}
	in.Rounds = readRounds(filepath.Join(dir, "pr"))
	pings, _, err := readPings(cfg.DelegationsDir)
	if err != nil {
		return in, err
	}
	in.DonePing = donePing(pings, c.ID)
	fields, err := readHeaderFields(cfg, []string{c.ID}, []string{"Next", "Blocked on", "Iteration", "Lead", "Repo"})
	if err != nil {
		return in, err
	}
	f := fields[c.ID]
	in.Next, in.Blocked, in.Iter, in.Lead, in.Repo = f["Next"], f["Blocked on"], f["Iteration"], f["Lead"], f["Repo"]
	in.Home, _ = os.UserHomeDir()
	return in, nil
}

func fileExists(path string) bool {
	_, err := os.Stat(path)
	return err == nil
}
