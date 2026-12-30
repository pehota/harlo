package main

import (
	"bytes"
	"cmp"
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const fieldSep = "\x1f"

// skillsDirOverride is a test seam: when set, skillsDir looks there first.
var skillsDirOverride string

// skillsDir finds skills/delegate: next to the binary's repo (cli/harlo -> ../skills/delegate),
// else the installed symlink ~/.claude/skills/delegate.
func skillsDir() (string, error) {
	var candidates []string
	if skillsDirOverride != "" {
		candidates = append(candidates, skillsDirOverride)
	}
	if exe, err := os.Executable(); err == nil {
		if real, err := filepath.EvalSymlinks(exe); err == nil {
			exe = real
		}
		candidates = append(candidates, filepath.Join(filepath.Dir(exe), "..", "skills", "delegate"))
	}
	if home, err := os.UserHomeDir(); err == nil {
		candidates = append(candidates, filepath.Join(home, ".claude", "skills", "delegate"))
	}
	for _, c := range candidates {
		if _, err := os.Stat(filepath.Join(c, "delegation-watch.sh")); err == nil {
			return filepath.Clean(c), nil
		}
	}
	return "", errors.New("cannot find skills/delegate (delegation-watch.sh)")
}

// runBash runs a script with the delegation scripts sourced; args become $1...
func runBash(cfg Config, script string, args ...string) (string, error) {
	dir, err := skillsDir()
	if err != nil {
		return "", err
	}
	full := `. "$HARLO_SKILLS_DIR/delegation-watch.sh" || exit 1` + "\n" + script
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", append([]string{"-c", full, "board"}, args...)...)
	cmd.Env = append(os.Environ(), "DELEGATIONS_DIR="+cfg.DelegationsDir, "HARLO_SKILLS_DIR="+dir)
	cmd.WaitDelay = cmdWaitDelay
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		return "", failure(ctx, failedCall{Err: err, Stderr: stderr.String(), Command: "bash"})
	}
	return stdout.String(), nil
}

// runSkillScript runs one script of skills/delegate (request.sh, dispatch.sh) with the board's own
// directories and session in its env, so it acts on what the board shows. A failure's error says
// the cause (the script's stderr) first.
func runSkillScript(cfg Config, script string, args ...string) (string, error) {
	dir, err := skillsDir()
	if err != nil {
		return "", err
	}
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", append([]string{filepath.Join(dir, script)}, args...)...)
	cmd.Env = skillEnv(cfg)
	cmd.WaitDelay = cmdWaitDelay
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		return "", failure(ctx, failedCall{Err: err, Stderr: stderr.String(), Command: script})
	}
	return strings.TrimSpace(stdout.String()), nil
}

// newRequest is what the board asks request.sh for: a new task (Text, maybe a repo in Cwd), an answer to a
// task's intake question (ID, Answer, Text) or a retry of a task that could not launch (ID, Text "-").
type newRequest struct {
	Cwd, Text, ID string
	Answer        bool
	Source        string // the Request's Source header, "" for the board
}

// requestArgs is the request.sh argument list of a newRequest.
func requestArgs(r newRequest) []string {
	args := []string{r.Text}
	if r.ID != "" {
		args = append(args, "--id", r.ID)
		if r.Answer {
			args = append(args, "--answer")
		}
	}
	if r.Cwd != "" {
		args = append(args, "--repo", r.Cwd)
	}
	return append(args, "--source", cmp.Or(r.Source, "board"))
}

// watcherName is the terminal name of delegation-watch.sh in the leads session.
const watcherName = "delegation-watch"

// ensureWatcher starts the watcher through request.sh's ensure_watcher, the one home of its start line.
func ensureWatcher(cfg Config) error {
	dir, err := skillsDir()
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", "-c", `. "$1/request.sh" && ensure_watcher no`, "board", dir)
	cmd.Env = skillEnv(cfg)
	cmd.WaitDelay = cmdWaitDelay
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return failure(ctx, failedCall{Err: err, Stderr: stderr.String(), Command: "start " + watcherName})
	}
	return nil
}

// skillEnv is the env of a skills script: the board's own directories and session, so it acts on
// what the board shows.
func skillEnv(cfg Config) []string {
	return append(os.Environ(), "DELEGATIONS_DIR="+cfg.DelegationsDir, "INTAKE_DIR="+cfg.IntakeDir, "HARLO_LEADS_SESSION="+cfg.LeadsSession)
}

// writeRequest hands the request to request.sh, which queues it (and starts the watcher when needed).
func writeRequest(cfg Config, r newRequest) error {
	_, err := runSkillScript(cfg, "request.sh", requestArgs(r)...)
	return err
}

// readTaskRows runs the shared task_rows awk (handoff-gate.sh) over every task.md under
// DELEGATIONS_DIR. It drops done and landed tasks older than the cutoff.
func readTaskRows(cfg Config, now time.Time) ([]TaskRow, error) {
	cutoff := stampOf(now.Add(-time.Duration(cfg.DoneDays) * 24 * time.Hour))
	out, err := runBash(cfg, `task_rows "$1" "$DELEGATIONS_DIR"/*/task.md`, cutoff)
	if err != nil {
		return nil, err
	}
	return parseTaskRows(out), nil
}

// parseTaskRows splits task_rows output: one row per line, fields joined by \x1f.
func parseTaskRows(out string) []TaskRow {
	var rows []TaskRow
	for _, line := range strings.Split(out, "\n") {
		if line == "" {
			continue
		}
		f := strings.SplitN(line, fieldSep, 11)
		for len(f) < 11 {
			f = append(f, "")
		}
		rows = append(rows, TaskRow{f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10]})
	}
	return rows
}

// readHeaderFields reads header fields of task.md files with task_field (hc-session.sh),
// the one reader of the header. Result: task id -> field name -> value.
func readHeaderFields(cfg Config, ids []string, fields []string) (map[string]map[string]string, error) {
	if len(ids) == 0 {
		return nil, nil
	}
	script := `
fields="$1"; shift
IFS=',' read -r -a names <<< "$fields"
for id in "$@"; do
  line="$id"
  for n in "${names[@]}"; do
    line="$line"$'\x1f'"$(task_field "$DELEGATIONS_DIR/$id/task.md" "$n")"
  done
  printf '%s\n' "$line"
done`
	out, err := runBash(cfg, script, append([]string{strings.Join(fields, ",")}, ids...)...)
	if err != nil {
		return nil, err
	}
	result := map[string]map[string]string{}
	for _, line := range strings.Split(out, "\n") {
		if line == "" {
			continue
		}
		parts := strings.Split(line, fieldSep)
		m := map[string]string{}
		for i, n := range fields {
			if i+1 < len(parts) {
				m[n] = parts[i+1]
			}
		}
		result[parts[0]] = m
	}
	return result, nil
}

var (
	triageHeading = regexp.MustCompile(`^## Triage( |$)`)
	anyHeading    = regexp.MustCompile(`^## `)
	verdictLine   = regexp.MustCompile(`^Verdict:`)

	agentSecondsRow = regexp.MustCompile(`(?m)^\| agent_seconds \| (\d+) \|$`)
)

// agentSeconds is the agent_seconds row of a task's scorecard.md (written by scorecard.sh), nil
// when the file or the row is missing or the value is n/a.
func agentSeconds(taskDir string) *int {
	body, err := os.ReadFile(filepath.Join(taskDir, "scorecard.md"))
	if err != nil {
		return nil
	}
	m := agentSecondsRow.FindSubmatch(body)
	if m == nil {
		return nil
	}
	n, err := strconv.Atoi(string(m[1]))
	if err != nil {
		return nil
	}
	return &n
}

const logTimeLayout = "2006-01-02T15:04:05-0700"

// statusLine is a `status` line of timeline.log.
type statusLine struct {
	at      time.Time
	phase   string
	late    bool   // the change was caught later than it was made
	updated string // of a late line: the Status line's Updated, "-" without one
}

// readTimeline reads a task's timeline.log (skills/delegate/timeline.sh): when its first lead started and
// when the status word phase, the row's, began; zero where the log does not say. A line that cannot be read
// is left out.
func readTimeline(log, phase string) (started, since time.Time) {
	var statuses []statusLine
	for _, line := range strings.Split(log, "\n") {
		f := strings.Split(line, "\t")
		if len(f) < 2 {
			continue
		}
		at, err := time.Parse(logTimeLayout, f[0])
		if err != nil {
			continue
		}
		switch {
		case f[1] == "started" && started.IsZero():
			started = at.Local()
		case f[1] == "status" && len(f) >= 4:
			s := statusLine{at: at.Local(), phase: f[2], late: len(f) > 4}
			if s.late {
				s.updated = f[4]
			}
			statuses = append(statuses, s)
		}
	}
	return started, statusSince(statuses, phase)
}

// statusSince is when the run of lines with this phase at the end of the log began: the same word waiting
// for something else is the same status.
func statusSince(statuses []statusLine, phase string) time.Time {
	i := len(statuses) - 1
	if i < 0 || statuses[i].phase != phase {
		return time.Time{}
	}
	for i > 0 && statuses[i-1].phase == phase {
		i--
	}
	first := statuses[i]
	if !first.late {
		return first.at
	}
	// A late first line: the log began on a task already under way, so nobody knows when that status began.
	updated, ok := parseStamp(first.updated)
	if i == 0 || !ok {
		return time.Time{}
	}
	if before := statuses[i-1].at; updated.Before(before) {
		return before
	}
	return updated
}

// noTriage reports a task.md with a `## Triage` heading and no `Verdict:` line between
// that heading and the next `## ` heading.
func noTriage(taskMD string) bool {
	has, got, in := false, false, false
	for _, line := range strings.Split(taskMD, "\n") {
		switch {
		case anyHeading.MatchString(line):
			in = triageHeading.MatchString(line)
			has = has || in
		case in && verdictLine.MatchString(line):
			got = true
		}
	}
	return has && !got
}

// planStep is one step of a task.md's plan.
type planStep struct {
	Text    string
	Done    bool
	Started bool // being worked on
}

// planProgress is how many of a plan's steps are done and started; the zero value is no steps.
type planProgress struct {
	Done    int `json:"done"`
	Total   int `json:"total"`
	Started int `json:"started"` // an older harlo on another machine sends none
}

// planSteps are the steps of the `## Plan` section: the lines that start `- [ ] ` (open), `- [~] `
// (started) or `- [x] ` (done), not indented. Every other line is a note.
func planSteps(taskMD string) []planStep {
	var steps []planStep
	for _, s := range splitSections(taskMD) {
		if s.Heading != "Plan" && !strings.HasPrefix(s.Heading, "Plan ") {
			continue
		}
		for _, line := range s.Body {
			if text, ok := strings.CutPrefix(line, "- [ ] "); ok {
				steps = append(steps, planStep{Text: strings.TrimSpace(text)})
			} else if text, ok := strings.CutPrefix(line, "- [~] "); ok {
				steps = append(steps, planStep{Text: strings.TrimSpace(text), Started: true})
			} else if text, ok := strings.CutPrefix(line, "- [x] "); ok {
				steps = append(steps, planStep{Text: strings.TrimSpace(text), Done: true})
			}
		}
		break
	}
	return steps
}

func progressOf(steps []planStep) planProgress {
	p := planProgress{Total: len(steps)}
	for _, s := range steps {
		if s.Done {
			p.Done++
		}
		if s.Started {
			p.Started++
		}
	}
	return p
}

// loadTasks reads every visible task: the rows, then per visible task its header
// fields, task.md body, timeline.log and goal.txt mtime, and a closed task's agent time.
func loadTasks(cfg Config, now time.Time) ([]TaskInfo, error) {
	rows, err := readTaskRows(cfg, now)
	if err != nil {
		return nil, err
	}
	var ids []string
	for _, r := range rows {
		age := minutesSince(r.Updated, now)
		if columnOf(ColumnInput{Phase: r.Phase, AgeMin: age, Type: r.Type, Now: r.Now}, cfg) != ColHidden {
			ids = append(ids, r.ID)
		}
	}
	fields, err := readHeaderFields(cfg, ids, []string{"After", "Created", "Repo", "Blocked by", "On unblock", "PR", "PR round"})
	if err != nil {
		return nil, err
	}
	visible := map[string]bool{}
	for _, id := range ids {
		visible[id] = true
	}
	// a blocker with no visible row (landed long ago) is read from its own task.md
	var missing []string
	for _, id := range ids {
		if b := fields[id]["Blocked by"]; b != "" && !visible[b] {
			missing = append(missing, b)
		}
	}
	blockers, err := readHeaderFields(cfg, missing, []string{"Status", "Now"})
	if err != nil {
		return nil, err
	}
	var tasks []TaskInfo
	for _, r := range rows {
		if !visible[r.ID] {
			continue
		}
		f := fields[r.ID]
		t := TaskInfo{Row: r, After: f["After"], Created: f["Created"], Repo: f["Repo"], BlockedBy: f["Blocked by"], OnUnblock: f["On unblock"], PR: f["PR"], PRRound: f["PR round"]}
		t.BlockerPhase, t.BlockerNow = blockers[t.BlockedBy]["Status"], blockers[t.BlockedBy]["Now"]
		dir := filepath.Join(cfg.DelegationsDir, r.ID)
		if body, err := os.ReadFile(filepath.Join(dir, "task.md")); err == nil {
			t.NoTriage = noTriage(string(body))
			t.Plan = progressOf(planSteps(string(body)))
		}
		if log, err := os.ReadFile(filepath.Join(dir, "timeline.log")); err == nil {
			t.Started, t.StatusSince = readTimeline(string(log), r.Phase)
		}
		if isClosedPhase(r.Phase) {
			t.AgentSeconds = agentSeconds(dir)
		}
		if st, err := os.Stat(filepath.Join(dir, "goal.txt")); err == nil {
			t.GoalMod = st.ModTime()
		}
		tasks = append(tasks, t)
	}
	return tasks, nil
}
