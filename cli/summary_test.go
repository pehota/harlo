package main

import (
	"os"
	"strings"
	"testing"
)

func readFixture(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func loginCard() Card {
	return Card{
		ID:       "b-1212-fix-login",
		Task:     TaskInfo{Row: TaskRow{ID: "b-1212-fix-login", Type: "build", Phase: "check", Now: "running full check"}},
		LeadLive: true,
		Lead:     LiveLead{Name: "t-b-1212-fix-login-2", Session: "leads"},
		View: CardView{
			Title: "Fix the login redirect loop", AgeText: "12m (2h05)",
			State: State{1, "⊘", "prompt → attach, answer it"},
		},
	}
}

func loginInput(t *testing.T) SummaryInput {
	return SummaryInput{
		Card:     loginCard(),
		TaskMD:   readFixture(t, "testdata/delegations/b-1212-fix-login/task.md"),
		ChecksMD: readFixture(t, "testdata/delegations/b-1212-fix-login/checks.md"),
		Next:     "review", Blocked: "-", Iter: "2/8", Lead: "t-b-1212-fix-login-1",
		Repo: "/home/fixture/Work/mine/app", Home: "/home/fixture",
	}
}

func item(s Summary, label string) (SummaryItem, bool) {
	for _, it := range s.Items {
		if it.Label == label {
			return it, true
		}
	}
	return SummaryItem{}, false
}

func TestProjectSummaryBuild(t *testing.T) {
	s := projectSummary(loginInput(t))
	if s.HeaderLeft != "b-1212-fix-login · build · ⊘ prompt → attach, answer it" || s.HeaderTime != "12m (2h05)" || s.Title != "Fix the login redirect loop" {
		t.Errorf("header: %q | %q | %q", s.HeaderLeft, s.HeaderTime, s.Title)
	}
	fields := map[string]string{
		"Status":  "check · Now: running full check · Next: review",
		"Blocked": "-",
		"Lead":    "t-b-1212-fix-login-2 · live · iteration 2/8",
		"Repo":    "~/Work/mine/app · build/b-1212-fix-login",
		"Verdict": "FAIL round 1 (verdict-1.md)",
		"Checks":  "3/4 pass, 1 verifier @ diff 3f2a9c1d77ab",
	}
	for label, want := range fields {
		it, ok := item(s, label)
		if !ok || it.Value != want {
			t.Errorf("%s = %q (present %v), want %q", label, it.Value, ok, want)
		}
	}
	words, _ := item(s, "Your words")
	want := []string{"login redirects back to /login after SSO on Safari, fix it", "and keep the legacy cookie working", "for the old clients too…"}
	if strings.Join(words.Lines, "|") != strings.Join(want, "|") {
		t.Errorf("Your words = %q, want the first 3 lines with … on the last", words.Lines)
	}
	done, _ := item(s, "Done when")
	if strings.Join(done.Lines, "|") != "It's done when you can log in via SSO on Safari without a loop." {
		t.Errorf("Done when = %q", done.Lines)
	}
	q, _ := item(s, "Open questions (need you)")
	if strings.Join(q.Lines, "|") != "1. Keep the legacy cookie fallback? (rec: drop)" {
		t.Errorf("Open questions = %q", q.Lines)
	}
	for _, left := range []string{"Done means", "Plan", "Decisions", "Handoffs", "Restart"} {
		if _, ok := item(s, left); ok {
			t.Errorf("%s is left out of the Summary on purpose", left)
		}
	}
}

func TestProjectSummaryLeadGoneAndResearch(t *testing.T) {
	in := loginInput(t)
	in.Card.LeadLive = false
	in.Card.Task.Row.Type = "research"
	in.Repo = "-"
	s := projectSummary(in)
	if it, _ := item(s, "Lead"); it.Value != "t-b-1212-fix-login-1 · gone · iteration 2/8" {
		t.Errorf("Lead = %q", it.Value)
	}
	if _, ok := item(s, "Repo"); ok {
		t.Error("a research task with Repo - has no Repo row")
	}
	if _, ok := item(s, "Checks"); ok {
		t.Error("Checks are for builds only")
	}
	in.Repo = "/home/fixture/Work/mine/app"
	if it, _ := item(projectSummary(in), "Repo"); it.Value != "~/Work/mine/app" {
		t.Errorf("research Repo has no branch: %q", it.Value)
	}
}

func TestProjectSummaryHidesEmptyAndTemplateOnlySections(t *testing.T) {
	in := SummaryInput{
		Card:   Card{ID: "b-1210-queued", Task: TaskInfo{Row: TaskRow{Type: "build", Phase: "queued"}}},
		TaskMD: readFixture(t, "testdata/delegations/b-1210-queued/task.md"),
	}
	s := projectSummary(in)
	if _, ok := item(s, "Done when"); ok {
		t.Error("a Done when that still holds the template placeholder is hidden")
	}
	if _, ok := item(s, "Open questions (need you)"); ok {
		t.Error("an empty Open questions section is hidden")
	}
	if _, ok := item(s, "Verdict"); ok {
		t.Error("no ## Verdict section: no Verdict row")
	}
	if it, ok := item(s, "Your words"); !ok || it.Lines[0] != "do the other thing" {
		t.Errorf("Your words = %+v", it)
	}

	tmpl := projectSummary(SummaryInput{Card: Card{ID: "r-x", Task: TaskInfo{Row: TaskRow{Type: "research"}}}, TaskMD: readFixture(t, "testdata/task-template.md")})
	for _, label := range []string{"Done when", "Open questions (need you)", "Verdict"} {
		if _, ok := item(tmpl, label); ok {
			t.Errorf("template-only %q must be hidden", label)
		}
	}
	if _, ok := item(tmpl, "Your words"); ok {
		t.Error("a Goal that is still the template placeholder is hidden")
	}
}

func TestLastVerdictIsTheLastRound(t *testing.T) {
	lines := []string{"Round 1 (reviewer): Verdict: FAIL. blocked on x", "Round 2 (reviewer): Verdict: PASS. all good"}
	if got := lastVerdict(lines); got != "PASS. all good" {
		t.Errorf("got %q", got)
	}
	if got := lastVerdict([]string{"nothing here"}); got != "" {
		t.Errorf("no verdict: got %q", got)
	}
}

func TestChecksSummary(t *testing.T) {
	if got := checksSummary(readFixture(t, "testdata/delegations/b-1212-fix-login/checks.md")); got != "3/4 pass, 1 verifier @ diff 3f2a9c1d77ab" {
		t.Errorf("got %q", got)
	}
	onlyVerifiers := "# Checks 2026-12-07 19:57 @ diff c4d3\n\n| Done means | Check | Result | Exit |\n|---|---|---|---|\n| a | `verifier: x` | verifier |  |\n"
	if got := checksSummary(onlyVerifiers); got != "0/0 pass, 1 verifier @ diff c4d3" {
		t.Errorf("verifier rows are not in the denominator: got %q", got)
	}
	reused := "# Checks 2026-12-07 19:57 @ diff c4d3\n\n| Done means | Check | Result | Exit |\n|---|---|---|---|\n| a | `x` | pass (reused from checks @ diff 3f2a) | 0 |\n"
	if got := checksSummary(reused); got != "1/1 pass, 0 verifier @ diff c4d3" {
		t.Errorf("a reused row counts as a pass: got %q", got)
	}
	if got := checksSummary(""); got != "" {
		t.Errorf("no checks.md: got %q", got)
	}
	if got := checksSummary("# Checks 2026-12-07 19:57 @ diff c4d3\n\n| Done means | Check | Result | Exit |\n|---|---|---|---|\n"); got != "" {
		t.Errorf("a table with no rows: got %q", got)
	}
}

func TestSplitSections(t *testing.T) {
	s := splitSections("# h\nintro\n## A\na1\n## B (x)\nb1\nb2\n## A\nsecond\n")
	if len(s) != 3 || s[0].Heading != "A" || strings.Join(s[0].Body, "|") != "a1" || s[1].Heading != "B (x)" || strings.Join(s[1].Body, "|") != "b1|b2" {
		t.Errorf("sections = %+v", s)
	}
	// the first heading wins, whatever the map order of an implementation
	for i := 0; i < 20; i++ {
		body, ok := sectionByPrefix(s, "A")
		if !ok || strings.Join(body, "|") != "a1" {
			t.Fatalf("first heading must win, got %q", body)
		}
	}
	if body, _ := sectionByPrefix(splitSections("## Done means\nx\n## Done when\ny\n"), "Done"); strings.Join(body, "") != "x" {
		t.Errorf("a shared prefix takes the first section in document order, got %q", body)
	}
}

func TestRenderSummaryBox(t *testing.T) {
	s := projectSummary(loginInput(t))
	lines := renderSummary(s, "Enter attach · o open task.md · esc back", 72)
	for i, l := range lines {
		if runeLen(l) != 70 {
			t.Errorf("line %d is %d wide, want 70 (the header, the longest row): %q", i, runeLen(l), l)
		}
	}
	if !strings.HasPrefix(lines[0], "┌ b-1212-fix-login · build · ⊘ prompt → attach, answer it") || !strings.HasSuffix(lines[0], "12m (2h05) ┐") {
		t.Errorf("top border = %q", lines[0])
	}
	if !strings.HasPrefix(lines[1], "│ Fix the login redirect loop") {
		t.Errorf("title row = %q", lines[1])
	}
	if !strings.HasPrefix(lines[len(lines)-1], "└") || !strings.HasSuffix(lines[len(lines)-1], "┘") {
		t.Errorf("bottom border = %q", lines[len(lines)-1])
	}
	joined := strings.Join(lines, "\n")
	for _, want := range []string{
		"│ Status    check · Now: running full check · Next: review",
		"│ Lead      t-b-1212-fix-login-2 · live · iteration 2/8",
		"│ Your words",
		"│   login redirects back to /login after SSO on Safari, fix it",
		"│ Open questions (need you)",
		"│ Checks    3/4 pass, 1 verifier @ diff 3f2a9c1d77ab",
		"│ Verdict   FAIL round 1 (verdict-1.md)",
		"Enter attach · o open task.md · esc back",
	} {
		if !strings.Contains(joined, want) {
			t.Errorf("summary lacks %q:\n%s", want, joined)
		}
	}
}

func TestSummaryShowsWhatTheIntakeRead(t *testing.T) {
	s := projectSummary(loginInput(t))
	it, ok := item(s, "Intake read")
	if !ok {
		t.Fatal("the Summary has an Intake read row")
	}
	want := []string{"build, because the words ask to fix a redirect loop in a repo", "repo taken from the words, /home/fixture/Work/mine/app"}
	if strings.Join(it.Lines, "|") != strings.Join(want, "|") {
		t.Errorf("Intake read = %q, want the - Intake: lines only, without the prefix: %q", it.Lines, want)
	}
	// placed after the questions and before the verdict
	pos := map[string]int{}
	for i, x := range s.Items {
		pos[x.Label] = i
	}
	if !(pos["Open questions (need you)"] < pos["Intake read"] && pos["Intake read"] < pos["Verdict"]) {
		t.Errorf("order: %v", pos)
	}
	box := strings.Join(renderSummary(s, "f", 90), "\n")
	if !strings.Contains(box, "│ Intake read") || !strings.Contains(box, "│   build, because the words ask") {
		t.Errorf("rendered:\n%s", box)
	}
	// hidden when there are none
	in := loginInput(t)
	in.TaskMD = strings.ReplaceAll(in.TaskMD, "- Intake:", "- Other:")
	if _, ok := item(projectSummary(in), "Intake read"); ok {
		t.Error("no - Intake: lines: the row is hidden")
	}
	in.TaskMD = strings.Split(in.TaskMD, "## Decisions I made")[0]
	if _, ok := item(projectSummary(in), "Intake read"); ok {
		t.Error("no Decisions section: the row is hidden")
	}
}

const deliveryTaskMD = `# b-1221-x Per-customer metrics

## Polish skipped (why)
- rename the helper
- drop the extra log

## Follow-ups
- ticket for the dashboard alert
`

const deliveryFullMD = `# Full check 2026-12-21 12:32 @ diff 630f5a3bc2f1
Base: 2d7a
Source: ## Full check in task.md
Result: passed
`

func deliveryInput(t *testing.T, phase string) SummaryInput {
	in := loginInput(t)
	in.Card.Task.Row.Phase = phase
	in.TaskMD += "\n" + deliveryTaskMD
	in.FullMD = deliveryFullMD
	in.DonePing = "Per-customer metrics. Land: bash land.sh b-1212-fix-login"
	return in
}

func TestSummaryShowsDeliveryForFinishedBuild(t *testing.T) {
	for _, phase := range []string{"done", "landing", "landed"} {
		s := projectSummary(deliveryInput(t, phase))
		fields := map[string]string{
			"Lead said": "Per-customer metrics. Land: bash land.sh b-1212-fix-login",
			"Full":      "passed @ diff 630f5a3bc2f1",
		}
		for label, want := range fields {
			if it, ok := item(s, label); !ok || it.Value != want {
				t.Errorf("%s %s: %q (%v), want %q", phase, label, it.Value, ok, want)
			}
		}
		if _, ok := item(s, "Report"); ok {
			t.Errorf("%s: Report shown without a report", phase)
		}
		if it, _ := item(s, "Polish skipped"); strings.Join(it.Lines, "|") != "- rename the helper|- drop the extra log" {
			t.Errorf("%s Polish skipped: %v", phase, it.Lines)
		}
		if it, _ := item(s, "Follow-ups"); strings.Join(it.Lines, "|") != "- ticket for the dashboard alert" {
			t.Errorf("%s Follow-ups: %v", phase, it.Lines)
		}
	}
}

func TestSummaryShowsReportForResearchNotFull(t *testing.T) {
	in := deliveryInput(t, "done")
	in.Card.Task.Row.Type = "research"
	in.ReportPath = "/d/r-1/report.md"
	s := projectSummary(in)
	if it, ok := item(s, "Report"); !ok || it.Value != "/d/r-1/report.md" {
		t.Errorf("Report: %q (%v)", it.Value, ok)
	}
	if _, ok := item(s, "Full"); ok {
		t.Error("Full shown for research")
	}
}

func TestSummaryHidesDeliveryBeforeDone(t *testing.T) {
	in := deliveryInput(t, "check")
	in.ReportPath = "/d/x/report.md"
	s := projectSummary(in)
	for _, label := range []string{"Lead said", "Full", "Report", "Polish skipped", "Follow-ups"} {
		if _, ok := item(s, label); ok {
			t.Errorf("%s shown in phase check", label)
		}
	}
}

func TestDonePing(t *testing.T) {
	pings := []Ping{
		{ID: "t-1", Text: "done: t-1 first"},
		{ID: "t-2", Text: "done: t-2 other"},
		{ID: "t-1", Text: "done: t-1 second. Land: x"},
		{ID: "t-1", Text: "need you: t-1 question"},
	}
	if got := donePing(pings, "t-1"); got != "second. Land: x" {
		t.Errorf("got %q", got)
	}
	if got := donePing(pings, "t-9"); got != "" {
		t.Errorf("got %q", got)
	}
}

func TestFullSummary(t *testing.T) {
	if got := fullSummary(deliveryFullMD); got != "passed @ diff 630f5a3bc2f1" {
		t.Errorf("got %q", got)
	}
	if got := fullSummary("# Full check 2026-12-21 12:32 @ diff abc\nBase: x\n"); got != "" {
		t.Errorf("no Result: got %q", got)
	}
}

func TestProjectSummaryShowsTheInputsLines(t *testing.T) {
	md := "# b-1\n\nType: build\n\n## Goal (the user's words)\n\nx\n\n## Inputs\n\n- report: ~/.harlo/delegations/r-1/report.md\n- contract: b-0 (the API)\n\n## Done when\n\ndone\n"
	s := projectSummary(SummaryInput{Card: Card{ID: "b-1", Task: TaskInfo{Row: TaskRow{Type: "build", Phase: "queued"}}}, TaskMD: md})
	it, ok := item(s, "Inputs")
	if !ok || strings.Join(it.Lines, "|") != "- report: ~/.harlo/delegations/r-1/report.md|- contract: b-0 (the API)" {
		t.Errorf("Inputs = %q (present %v)", it.Lines, ok)
	}
	if _, ok := item(projectSummary(SummaryInput{Card: Card{ID: "b-1"}, TaskMD: "# b-1\n\n## Goal (the user's words)\n\nx\n"}), "Inputs"); ok {
		t.Error("no ## Inputs section: no Inputs row")
	}
}

func TestSummaryListsThePlanSteps(t *testing.T) {
	in := loginInput(t)
	without := projectSummary(in)
	in.TaskMD = strings.Replace(in.TaskMD, "1. fix it\n", "- [x] one\n  a note\n- [ ] two\n- [~] three\n", 1)
	s := projectSummary(in)
	at := -1
	for i, it := range s.Items {
		if it.Label == "Plan 1/3" {
			at = i
		}
	}
	if at < 1 || s.Items[at-1].Label != "" || at+1 >= len(s.Items) || s.Items[at+1].Label != "Your words" {
		t.Fatalf("Plan 1/3 goes between the blank row and Your words: %+v", s.Items)
	}
	if got := strings.Join(s.Items[at].Lines, "|"); got != "[x] one|[ ] two|[~] three" {
		t.Errorf("steps = %q", got)
	}
	if len(s.Items) != len(without.Items)+1 {
		t.Errorf("one section more than without steps: %d, %d", len(s.Items), len(without.Items))
	}
	for _, it := range without.Items {
		if strings.HasPrefix(it.Label, "Plan") {
			t.Errorf("no steps, no section: %+v", it)
		}
	}
}

func TestProjectSummaryNamesEachKnownTime(t *testing.T) {
	for want, c := range map[string]Card{
		"lead 2h05 · cycle 1h50 · agents 45m · last update 12m ago": {Times: taskTimes{Status: 3, Lead: 125, Cycle: 110, Agent: 45}, AgeMin: 12},
		"lead 2h05 · last update 3h ago":                            {Times: taskTimes{Status: ageUnknown, Lead: 125, Cycle: ageUnknown, Agent: ageUnknown}, AgeMin: 200},
		"":                                                          {Times: taskTimes{ageUnknown, ageUnknown, ageUnknown, ageUnknown}, AgeMin: ageUnknown},
	} {
		c.ID, c.Task = "b-x", TaskInfo{Row: TaskRow{Type: "build", Phase: "queued"}}
		it, ok := item(projectSummary(SummaryInput{Card: c}), "Time")
		if it.Value != want || ok != (want != "") {
			t.Errorf("Time = %q (present %v), want %q", it.Value, ok, want)
		}
	}
}
