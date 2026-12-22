package main

import (
	"fmt"
	"regexp"
	"strings"
)

// Column is where a card sits on the board.
type Column int

const (
	ColPlan Column = iota
	ColDoing
	ColChecking
	ColNeeds
	ColDone
	ColHidden
)

var columnNames = [5]string{"Plan", "Doing", "Checking", "Needs you", "Done"}

// ageUnknown is the age or total that could not be computed. Any negative value (a future
// Updated) counts as unknown too: ageKnown tells.
const ageUnknown = -1

func ageKnown(min int) bool { return min >= 0 }

// ColumnInput is what columnOf reads. AgeMin is minutes since Status Updated.
type ColumnInput struct {
	Phase  string
	AgeMin int
	Type   string
	Now    string
}

// waitsForLanding: a done build that is not stopped and was launched.
func waitsForLanding(phase, taskType, now string) bool {
	if phase != "done" || taskType == "research" {
		return false
	}
	return !strings.HasPrefix(now, "stopped") && !strings.Contains(now, "never launched")
}

// resumesPR: a build stopped during a round of its pull request, or paused by a cap on the rounds.
func resumesPR(phase, now string, hasPR bool) bool {
	return hasPR && (phase == "done" && strings.HasPrefix(now, "stopped") || phase == "paused" && now == prCapped)
}

func columnOf(in ColumnInput, cfg Config) Column {
	if waitsForLanding(in.Phase, in.Type, in.Now) {
		return ColNeeds
	}
	switch in.Phase {
	case "pr":
		if readyToMerge(in.Now) || in.Now == prMerged {
			return ColNeeds
		}
		return ColChecking
	case "landing", "paused":
		return ColNeeds
	case "plan", "queued", "launching":
		return ColPlan
	case "verify", "check", "review":
		return ColChecking
	case "done", "landed":
		if ageKnown(in.AgeMin) && in.AgeMin < cfg.DoneDays*1440 {
			return ColDone
		}
		return ColHidden
	}
	return ColDoing
}

// State is the urgency, sign and text of a card. Rank: 0 red (broken),
// 1 magenta (my turn), 2 yellow (check), 3 green (fine), 4 dim (waiting or finished).
type State struct {
	Rank int
	Sign string
	Text string
}

// StateInput is what stateOf reads. HCStatus is the hc status of the live lead.
type StateInput struct {
	Phase     string
	LeadLive  bool
	HCStatus  string
	AgeMin    int
	Type      string
	Pred      string // After: of a queued task
	Now       string
	Next      string // Next: of the Status line
	BlockedOn string // Blocked on: of the Status line; "-" or empty when nothing blocks

	HasPR bool // a PR: line in the header

	BlockedBy    string // slug of the task a paused task waits on (Blocked by:)
	BlockerState string // running, done, landed or stopped
	OnUnblock    string // resume or ask
}

// pausedOnBlocker reports a paused task that names what blocks it (and is not a
// question of its intake or a failed launch, which have their own states).
func pausedOnBlocker(in StateInput) bool {
	return in.Phase == "paused" && in.Now != "intake question" &&
		!strings.HasPrefix(in.Now, cantLaunch) && blocked(in.BlockedOn)
}

// blockerPrefix is the `MMDD-type-` (or `b-MMDD-`) start of a task id.
var blockerPrefix = regexp.MustCompile(`^(?:[br]-)?\d{4}-(?:(?:build|research)-)?`)

// blockerSlug is a task id without its date and type prefix, so a card line fits 40 columns.
func blockerSlug(id string) string { return blockerPrefix.ReplaceAllString(id, "") }

// asksOnUnblock: anything but `resume ...` in On unblock: (unset too) is ask, as the watcher reads it.
func asksOnUnblock(v string) bool {
	f := strings.Fields(v)
	return len(f) == 0 || f[0] != "resume"
}

// blockedState is the card of a paused task waiting on another task. handled is false when the
// task is not blocked, or its blocker landed and the lead resumes by itself: its own card then shows.
func blockedState(in StateInput) (st State, handled bool) {
	if in.Phase != "paused" || in.BlockedBy == "" || in.Now == "intake question" || strings.HasPrefix(in.Now, cantLaunch) {
		return State{}, false
	}
	next := strings.TrimSpace(in.Next)
	if next == "" || next == "-" {
		next = "answer the ping"
	}
	asks := asksOnUnblock(in.OnUnblock)
	switch {
	case in.BlockerState == "stopped":
		return State{1, "✖", "blocker " + in.BlockedBy + " stopped → " + next}, true
	case in.BlockerState == "landed" && asks:
		return State{1, "?", in.BlockedBy + " landed → " + next}, true
	case in.BlockerState == "landed":
		return State{}, false
	case in.BlockerState == "done" && !asks:
		return State{4, "·", "resumes when " + in.BlockedBy + " lands"}, true
	case asks:
		return State{4, "·", "blocked by " + in.BlockedBy + " → your call"}, true
	}
	return State{4, "·", "blocked by " + in.BlockedBy + " → auto"}, true
}

func stateOf(in StateInput, cfg Config) State {
	if st, ok := blockedState(in); ok {
		return st
	}
	if in.BlockedBy != "" && in.Phase == "paused" && in.BlockerState == "landed" && !asksOnUnblock(in.OnUnblock) {
		in.Phase = "implement" // the lead is about to resume: show the normal working card
	}
	switch {
	case waitsForLanding(in.Phase, in.Type, in.Now):
		return State{1, "✓", "done → L land · P open PR"}
	case in.Phase == "landing":
		return State{1, "✓", "landing → land: rerun to finish"}
	case in.Phase == "done":
		if in.Type == "research" {
			return State{4, "✓", "done → read the report"}
		}
		short, _, _ := strings.Cut(in.Now, ",")
		if resumesPR(in.Phase, in.Now, in.HasPR) {
			short += resumeHint
		}
		return State{4, "✗", short}
	case in.Phase == "pr":
		return prState(in.Now)
	case in.Phase == "landed":
		return State{4, "✓", "landed"}
	case in.Phase == "launching":
		if ageKnown(in.AgeMin) && in.AgeMin > cfg.LaunchStaleMin {
			return State{2, "⧗", "setup stuck → check /delegate"}
		}
		return State{4, "…", "setting up"}
	case in.Phase == "paused" && in.Now == "intake question":
		return State{1, "?", "intake question → answer the intake question"}
	case in.Phase == "paused" && strings.HasPrefix(in.Now, cantLaunch):
		reason := strings.TrimSpace(strings.TrimPrefix(strings.TrimPrefix(in.Now, cantLaunch), ":"))
		return State{1, "✖", cantLaunch + " → " + reason}
	case in.Phase == "paused" && resumesPR(in.Phase, in.Now, in.HasPR):
		return State{1, "?", prCapped + resumeHint}
	case pausedOnBlocker(in):
		if in.Next == "" {
			return State{1, "?", in.Now}
		}
		return State{1, "?", in.Now + " → " + in.Next}
	case in.Phase == "paused":
		return State{1, "?", "needs you → answer the ping"}
	case in.Phase == "queued" && queuedReason(in.Now):
		return State{4, "·", "queued → " + in.Now}
	case in.Phase == "queued":
		pred := in.Pred
		if pred == "" {
			pred = "its predecessor"
		}
		return State{4, "·", "queued → starts after " + pred}
	case !in.LeadLive:
		return State{0, "✖", "dead → restart from task.md"}
	}
	switch in.HCStatus {
	case "error":
		return State{0, "!", "crashed → read screen, restart"}
	case "blocked":
		return State{1, "⊘", "prompt → attach, answer it"}
	case "idle", "done":
		return State{2, "■", "stopped → read screen, nudge"}
	}
	if ageKnown(in.AgeMin) && in.AgeMin > cfg.StaleMin {
		return State{2, "⧗", fmt.Sprintf("no progress %dm → read screen", cfg.StaleMin)}
	}
	return State{3, "▶", "working"}
}

// The Now: texts of a task waiting in Status pr (docs/delegation/pull-requests.md).
const (
	prOpening    = "opening PR"
	prWaiting    = "waiting for review"
	prApproved   = "approved, ready to merge"
	prMergeable  = "mergeable, ready to merge"
	prMerged     = "merged, update main"
	prUnreadable = "can't read PR"
)

// prCapped is the Now: text of a task the watcher paused at a cap on its rounds.
const prCapped = "PR rounds stopped"

const resumeHint = " → P resume the PR"

// readyToMerge: the two Now texts on which M applies.
func readyToMerge(now string) bool { return now == prApproved || now == prMergeable }

// prState is the card of a task in Status pr. No lead runs there, so it is never judged by one.
func prState(now string) State {
	switch now {
	case prOpening:
		return State{4, "…", prOpening}
	case prWaiting:
		return State{4, "·", "PR → " + prWaiting}
	case prApproved:
		return State{1, "✓", "approved → M merge"}
	case prMergeable:
		return State{1, "·", "no approval yet → M merge"}
	case prMerged:
		return State{1, "✓", "merged → update local main"}
	case prUnreadable:
		return State{2, "⧗", prUnreadable + " → gh auth status"}
	}
	// the lead writes `publish round <n>`, publish itself `publishing round <n>`
	for _, p := range []string{"publish round ", "publishing round "} {
		if n, ok := strings.CutPrefix(now, p); ok {
			return State{4, "…", "publishing round " + n}
		}
	}
	return State{4, "·", "PR → " + now}
}

// queuedReason: the Now: texts the watcher writes on a queued task that is not waiting for a
// predecessor to finish (lead cap, fan-in land wait, intake still writing).
func queuedReason(now string) bool {
	return now == "waiting for a lead slot" || now == "waiting for its intake" || strings.HasPrefix(now, "waits for you to land ")
}

// blocked reports whether a Blocked on value names something (not "-", not empty).
func blocked(v string) bool {
	v = strings.TrimSpace(v)
	return v != "" && v != "-"
}

// cantLaunch starts the Now of a task its intake could not launch: `can't launch: <reason>`.
const cantLaunch = "can't launch"

// pauseOf says why an intake paused a task: "question" (Now: intake question), "cantlaunch"
// (Now: can't launch: ...), "" otherwise.
func pauseOf(phase, now string) string {
	switch {
	case phase != "paused":
		return ""
	case now == "intake question":
		return "question"
	case strings.HasPrefix(now, cantLaunch):
		return "cantlaunch"
	}
	return ""
}

// fmtAge prints minutes as 12m, 3h or 2d ("?" when unknown).
func fmtAge(min int) string {
	switch {
	case !ageKnown(min):
		return "?"
	case min < 60:
		return fmt.Sprintf("%dm", min)
	case min < 1440:
		return fmt.Sprintf("%dh", min/60)
	}
	return fmt.Sprintf("%dd", min/1440)
}

// fmtTotal prints minutes in two units: 45m, 2h05 or 1d3h ("?" when unknown).
func fmtTotal(min int) string {
	switch {
	case !ageKnown(min):
		return "?"
	case min < 60:
		return fmt.Sprintf("%dm", min)
	case min < 1440:
		return fmt.Sprintf("%dh%02d", min/60, min%60)
	}
	return fmt.Sprintf("%dd%dh", min/1440, min%1440/60)
}

// fmtTime prints "<age> (<total>)", or the age alone when the total is unknown.
func fmtTime(age, total int) string {
	if !ageKnown(total) {
		return fmtAge(age)
	}
	return fmt.Sprintf("%s (%s)", fmtAge(age), fmtTotal(total))
}
