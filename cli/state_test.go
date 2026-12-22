package main

import (
	"os"
	"path/filepath"
	"testing"
)

var testCfg = Config{DelegationsDir: "testdata/delegations", LeadsSession: "leads", IntakeDir: "testdata/intake", RefreshSec: 10, DoneDays: 3, StaleMin: 30, LaunchStaleMin: 15}

func TestColumnOf(t *testing.T) {
	tests := []struct {
		name string
		in   ColumnInput
		want Column
	}{
		{"plan", ColumnInput{Phase: "plan", AgeMin: 5}, ColPlan},
		{"implement is Doing", ColumnInput{Phase: "implement", AgeMin: 5}, ColDoing},
		{"verify is Checking", ColumnInput{Phase: "verify", AgeMin: 5}, ColChecking},
		{"check is Checking", ColumnInput{Phase: "check", AgeMin: 5}, ColChecking},
		{"review is Checking", ColumnInput{Phase: "review", AgeMin: 5}, ColChecking},
		{"queued is Plan", ColumnInput{Phase: "queued", AgeMin: 5}, ColPlan},
		{"paused is Needs you", ColumnInput{Phase: "paused", AgeMin: 5}, ColNeeds},
		{"unknown word is Doing", ColumnInput{Phase: "whatever", AgeMin: 5}, ColDoing},
		{"no Status is Doing", ColumnInput{Phase: "", AgeMin: ageUnknown}, ColDoing},
		{"done research just now", ColumnInput{Phase: "done", Type: "research", AgeMin: 5, Now: "stopped"}, ColDone},
		{"done research 3 days minus 1 min", ColumnInput{Phase: "done", Type: "research", AgeMin: 4319}, ColDone},
		{"done research 3 days is hidden", ColumnInput{Phase: "done", Type: "research", AgeMin: 4320}, ColHidden},
		{"done research without Updated is hidden", ColumnInput{Phase: "done", Type: "research", AgeMin: ageUnknown}, ColHidden},
		{"launching is Plan", ColumnInput{Phase: "launching", AgeMin: 5}, ColPlan},
		{"launching, stuck, is Plan", ColumnInput{Phase: "launching", AgeMin: 500}, ColPlan},
		{"done build waits for landing", ColumnInput{Phase: "done", Type: "build", AgeMin: 5, Now: "committed abc"}, ColNeeds},
		{"done build 14 days old is still Needs you", ColumnInput{Phase: "done", Type: "build", AgeMin: 20000, Now: "committed abc"}, ColNeeds},
		{"done build without Updated is Needs you", ColumnInput{Phase: "done", Type: "build", AgeMin: ageUnknown, Now: "committed abc"}, ColNeeds},
		{"done, no type, is a build", ColumnInput{Phase: "done", AgeMin: 5, Now: "committed abc"}, ColNeeds},
		{"done build, Now stopped", ColumnInput{Phase: "done", Type: "build", AgeMin: 5, Now: "stopped by him"}, ColDone},
		{"done build, declined never launched", ColumnInput{Phase: "done", Type: "build", AgeMin: 5, Now: "declined, never launched"}, ColDone},
		{"done build, never launched", ColumnInput{Phase: "done", Type: "build", AgeMin: 5, Now: "cancelled, b-1 never launched"}, ColDone},
		{"done build stopped 3 days is hidden", ColumnInput{Phase: "done", Type: "build", AgeMin: 4320, Now: "stopped by him"}, ColHidden},
		{"done build never launched 3 days is hidden", ColumnInput{Phase: "done", Type: "build", AgeMin: 4320, Now: "never launched"}, ColHidden},
		{"landed", ColumnInput{Phase: "landed", Type: "build", AgeMin: 5}, ColDone},
		{"landed 3 days minus 1 min", ColumnInput{Phase: "landed", Type: "build", AgeMin: 4319}, ColDone},
		{"landed 3 days is hidden", ColumnInput{Phase: "landed", Type: "build", AgeMin: 4320}, ColHidden},
		{"landed without Updated is hidden", ColumnInput{Phase: "landed", Type: "build", AgeMin: ageUnknown}, ColHidden},
		{"landing is Needs you", ColumnInput{Phase: "landing", Type: "build", AgeMin: 5}, ColNeeds},
		{"landing 14 days old is still Needs you", ColumnInput{Phase: "landing", Type: "build", AgeMin: 20000}, ColNeeds},
		{"landing without Updated is Needs you", ColumnInput{Phase: "landing", Type: "build", AgeMin: ageUnknown}, ColNeeds},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := columnOf(tt.in, testCfg); got != tt.want {
				t.Errorf("columnOf(%+v) = %d, want %d", tt.in, got, tt.want)
			}
		})
	}
}

func TestColumnOfDoneDaysOverride(t *testing.T) {
	cfg := testCfg
	cfg.DoneDays = 1
	if got := columnOf(ColumnInput{Phase: "landed", AgeMin: 1440}, cfg); got != ColHidden {
		t.Errorf("DONE_DAYS=1, landed 1 day old: got %d, want hidden", got)
	}
}

func TestStateOf(t *testing.T) {
	tests := []struct {
		name string
		in   StateInput
		want State
	}{
		{"dead", StateInput{Phase: "implement", AgeMin: 5}, State{0, "✖", "dead → restart from task.md"}},
		{"crashed", StateInput{Phase: "implement", LeadLive: true, HCStatus: "error", AgeMin: 5}, State{0, "!", "crashed → read screen, restart"}},
		{"needs you", StateInput{Phase: "paused", AgeMin: 5}, State{1, "?", "needs you → answer the ping"}},
		{"paused by an intake question", StateInput{Phase: "paused", Now: "intake question", AgeMin: 5}, State{1, "?", "intake question → answer the intake question"}},
		{"paused with Blocked on shows Now and Next", StateInput{Phase: "paused", Now: "waiting for his call", Next: "answer the question", BlockedOn: "his decision", AgeMin: 5}, State{1, "?", "waiting for his call → answer the question"}},
		{"paused with Blocked on and no Next shows the Now", StateInput{Phase: "paused", Now: "waiting for his call", BlockedOn: "his decision", AgeMin: 5}, State{1, "?", "waiting for his call"}},
		{"paused with Blocked on - keeps needs you", StateInput{Phase: "paused", Now: "waiting", Next: "x", BlockedOn: "-", AgeMin: 5}, State{1, "?", "needs you → answer the ping"}},
		{"paused with a blank Blocked on keeps needs you", StateInput{Phase: "paused", Now: "waiting", Next: "x", BlockedOn: "  ", AgeMin: 5}, State{1, "?", "needs you → answer the ping"}},
		{"intake question wins over Blocked on", StateInput{Phase: "paused", Now: "intake question", Next: "n", BlockedOn: "him", AgeMin: 5}, State{1, "?", "intake question → answer the intake question"}},
		{"can't launch wins over Blocked on", StateInput{Phase: "paused", Now: "can't launch: repo not trusted", Next: "n", BlockedOn: "him", AgeMin: 5}, State{1, "✖", "can't launch → repo not trusted"}},
		{"paused: can't launch", StateInput{Phase: "paused", Now: "can't launch: repo not trusted", AgeMin: 5}, State{1, "✖", "can't launch → repo not trusted"}},
		{"paused: can't launch without a reason", StateInput{Phase: "paused", Now: "can't launch", AgeMin: 5}, State{1, "✖", "can't launch → "}},
		{"prompt", StateInput{Phase: "implement", LeadLive: true, HCStatus: "blocked", AgeMin: 5}, State{1, "⊘", "prompt → attach, answer it"}},
		{"stopped idle", StateInput{Phase: "implement", LeadLive: true, HCStatus: "idle", AgeMin: 5}, State{2, "■", "stopped → read screen, nudge"}},
		{"stopped done", StateInput{Phase: "verify", LeadLive: true, HCStatus: "done", AgeMin: 5}, State{2, "■", "stopped → read screen, nudge"}},
		{"no progress", StateInput{Phase: "implement", LeadLive: true, HCStatus: "working", AgeMin: 31}, State{2, "⧗", "no progress 30m → read screen"}},
		{"working", StateInput{Phase: "implement", LeadLive: true, HCStatus: "working", AgeMin: 30}, State{3, "▶", "working"}},
		{"working without hc status", StateInput{Phase: "implement", LeadLive: true, AgeMin: ageUnknown}, State{3, "▶", "working"}},
		{"queued", StateInput{Phase: "queued", Pred: "b-1-first"}, State{4, "·", "queued → starts after b-1-first"}},
		{"queued without After", StateInput{Phase: "queued"}, State{4, "·", "queued → starts after its predecessor"}},
		{"done research", StateInput{Phase: "done", Type: "research", AgeMin: 5}, State{4, "✓", "done → read the report"}},
		{"done research ignores Now", StateInput{Phase: "done", Type: "research", Now: "committed abc"}, State{4, "✓", "done → read the report"}},
		{"gone lead is dead whatever its hc status", StateInput{Phase: "implement", HCStatus: "working", AgeMin: 1}, State{0, "✖", "dead → restart from task.md"}},
		{"done wins over everything", StateInput{Phase: "done", HCStatus: "error", Now: "stopped"}, State{4, "✗", "stopped"}},
		{"launching", StateInput{Phase: "launching", AgeMin: 5}, State{4, "…", "setting up"}},
		{"launching at the limit", StateInput{Phase: "launching", AgeMin: 15}, State{4, "…", "setting up"}},
		{"launching stuck", StateInput{Phase: "launching", AgeMin: 16}, State{2, "⧗", "setup stuck → check /delegate"}},
		{"launching is never judged by its lead", StateInput{Phase: "launching", LeadLive: true, HCStatus: "error", AgeMin: 1}, State{4, "…", "setting up"}},
		{"landed", StateInput{Phase: "landed", Type: "build", AgeMin: 5}, State{4, "✓", "landed"}},
		{"done build waits for landing", StateInput{Phase: "done", Type: "build", Now: "committed abc"}, State{1, "✓", "done → L land · P open PR"}},
		{"done build waits whatever the lead", StateInput{Phase: "done", Type: "build", LeadLive: true, HCStatus: "working", Now: "x"}, State{1, "✓", "done → L land · P open PR"}},
		{"landing", StateInput{Phase: "landing", Type: "build", AgeMin: 5}, State{1, "✓", "landing → land: rerun to finish"}},
		{"landing is never judged by its lead", StateInput{Phase: "landing", Type: "build", LeadLive: true, HCStatus: "error", AgeMin: 1}, State{1, "✓", "landing → land: rerun to finish"}},
		{"done stopped", StateInput{Phase: "done", Type: "build", Now: "stopped by him"}, State{4, "✗", "stopped by him"}},
		{"done declined", StateInput{Phase: "done", Type: "build", Now: "declined, never launched"}, State{4, "✗", "declined"}},
		{"done repo not trusted", StateInput{Phase: "done", Type: "build", Now: "repo not trusted, never launched"}, State{4, "✗", "repo not trusted"}},
		{"done cancelled", StateInput{Phase: "done", Type: "build", Now: "cancelled, b-1 never launched"}, State{4, "✗", "cancelled"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := stateOf(tt.in, testCfg); got != tt.want {
				t.Errorf("stateOf(%+v) = %+v, want %+v", tt.in, got, tt.want)
			}
		})
	}
}

func TestStateOfThresholdOverrides(t *testing.T) {
	cfg := testCfg
	cfg.StaleMin, cfg.LaunchStaleMin = 45, 5
	got := stateOf(StateInput{Phase: "implement", LeadLive: true, HCStatus: "working", AgeMin: 46}, cfg)
	if want := (State{2, "⧗", "no progress 45m → read screen"}); got != want {
		t.Errorf("STALE_MIN=45: got %+v, want %+v", got, want)
	}
	got = stateOf(StateInput{Phase: "launching", AgeMin: 6}, cfg)
	if want := (State{2, "⧗", "setup stuck → check /delegate"}); got != want {
		t.Errorf("LAUNCH_STALE_MIN=5: got %+v, want %+v", got, want)
	}
}

func TestFmtAgeAndTotal(t *testing.T) {
	tests := []struct {
		got, want string
	}{
		{fmtAge(12), "12m"}, {fmtAge(59), "59m"}, {fmtAge(200), "3h"}, {fmtAge(3000), "2d"}, {fmtAge(ageUnknown), "?"},
		{fmtTotal(45), "45m"}, {fmtTotal(125), "2h05"}, {fmtTotal(120), "2h00"}, {fmtTotal(1620), "1d3h"}, {fmtTotal(3000), "2d2h"},
		{fmtTime(12, 125), "12m (2h05)"}, {fmtTime(12, 3000), "12m (2d2h)"}, {fmtTime(12, 45), "12m (45m)"}, {fmtTime(12, ageUnknown), "12m"},
	}
	for _, tt := range tests {
		if tt.got != tt.want {
			t.Errorf("got %q, want %q", tt.got, tt.want)
		}
	}
}

func mustConfig(t *testing.T) Config {
	t.Helper()
	cfg, err := loadConfig()
	if err != nil {
		t.Fatal(err)
	}
	return cfg
}

func TestEnvOverrides(t *testing.T) {
	t.Setenv("DELEGATIONS_DIR", "/x/d")
	t.Setenv("HARLO_LEADS_SESSION", "scratch")
	t.Setenv("INTAKE_DIR", "/x/intake")
	t.Setenv("REFRESH_SEC", "3")
	t.Setenv("DONE_DAYS", "junk")
	cfg := mustConfig(t)
	if cfg.DelegationsDir != "/x/d" || cfg.LeadsSession != "scratch" || cfg.IntakeDir != "/x/intake" || cfg.RefreshSec != 3 {
		t.Errorf("env overrides not applied: %+v", cfg)
	}
	if cfg.DoneDays != 3 {
		t.Errorf("junk DONE_DAYS must fall back to 3, got %d", cfg.DoneDays)
	}
}

func TestRefreshSecBelowOneIsRejected(t *testing.T) {
	for _, v := range []string{"0", "-3", "junk"} {
		t.Setenv("REFRESH_SEC", v)
		if got := mustConfig(t).RefreshSec; got != 60 {
			t.Errorf("REFRESH_SEC=%s: got %d, want the default 60", v, got)
		}
	}
}

func TestFutureUpdatedIsAnUnknownAge(t *testing.T) {
	// A future Updated gives a negative age, and any negative age is unknown.
	for _, phase := range []string{"done", "landed"} {
		if got := columnOf(ColumnInput{Phase: phase, Type: "research", AgeMin: -5}, testCfg); got != ColHidden {
			t.Errorf("%s with a future Updated: got %d, want hidden", phase, got)
		}
	}
	if got := stateOf(StateInput{Phase: "launching", AgeMin: -500}, testCfg); got.Sign != "…" {
		t.Errorf("launching with a future Updated is not stuck: %+v", got)
	}
	if got := stateOf(StateInput{Phase: "implement", LeadLive: true, HCStatus: "working", AgeMin: -500}, testCfg); got.Sign != "▶" {
		t.Errorf("a future Updated is never no-progress: %+v", got)
	}
	if got := minutesSince("2026-12-12 15:30", testNow); got != ageUnknown {
		t.Errorf("minutesSince a future stamp = %d, want unknown", got)
	}
	if got := fmtAge(-5); got != "?" {
		t.Errorf("fmtAge(-5) = %q", got)
	}
}

func TestDefaultsComeFromTheScripts(t *testing.T) {
	dir := t.TempDir()
	write := func(name, body string) {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o755); err != nil {
			t.Fatal(err)
		}
	}
	write("delegation-watch.sh", `DELEGATIONS_DIR="${DELEGATIONS_DIR:-/from/the/script}"; INTAKE_DIR="${INTAKE_DIR:-/intake/from/the/script}"`)
	write("hc-session.sh", `echo "${HARLO_LEADS_SESSION:-scripted-session}"`)
	old := skillsDirOverride
	skillsDirOverride = dir
	defer func() { skillsDirOverride = old }()

	t.Setenv("DELEGATIONS_DIR", "")
	t.Setenv("HARLO_LEADS_SESSION", "")
	t.Setenv("INTAKE_DIR", "")
	cfg := mustConfig(t)
	if cfg.IntakeDir != "/intake/from/the/script" {
		t.Errorf("INTAKE_DIR default must come from the scripts, got %q", cfg.IntakeDir)
	}
	if cfg.DelegationsDir != "/from/the/script" || cfg.LeadsSession != "scripted-session" {
		t.Errorf("defaults must come from the scripts, got %+v", cfg)
	}
	t.Setenv("HARLO_LEADS_SESSION", "scratch")
	t.Setenv("DELEGATIONS_DIR", "/override")
	cfg = mustConfig(t)
	if cfg.DelegationsDir != "/override" || cfg.LeadsSession != "scratch" {
		t.Errorf("env overrides still win, got %+v", cfg)
	}
}

func TestStateOfBlockedTask(t *testing.T) {
	blocked := func(state, mode string) StateInput {
		return StateInput{Phase: "paused", Type: "build", Now: "waits", Next: "rebase, re-run checks", BlockedBy: "harlo-board", BlockerState: state, OnUnblock: mode, LeadLive: true, HCStatus: "idle", AgeMin: 5}
	}
	tests := []struct {
		name string
		in   StateInput
		want State
	}{
		{"running, resume", blocked("running", "resume"), State{4, "·", "blocked by harlo-board → auto"}},
		{"running, ask", blocked("running", "ask"), State{4, "·", "blocked by harlo-board → your call"}},
		{"done not landed, resume", blocked("done", "resume"), State{4, "·", "resumes when harlo-board lands"}},
		{"done not landed, ask", blocked("done", "ask"), State{4, "·", "blocked by harlo-board → your call"}},
		{"landed, resume: the normal working lead card", func() StateInput { in := blocked("landed", "resume"); in.HCStatus = "working"; return in }(), State{3, "▶", "working"}},
		{"landed, resume, lead gone: dead", func() StateInput { in := blocked("landed", "resume"); in.LeadLive = false; return in }(), State{0, "✖", "dead → restart from task.md"}},
		{"landed, ask", blocked("landed", "ask"), State{1, "?", "harlo-board landed → rebase, re-run checks"}},
		{"stopped, resume", blocked("stopped", "resume"), State{1, "✖", "blocker harlo-board stopped → rebase, re-run checks"}},
		{"stopped, ask", blocked("stopped", "ask"), State{1, "✖", "blocker harlo-board stopped → rebase, re-run checks"}},
		{"landed, ask, no Next", func() StateInput { in := blocked("landed", "ask"); in.Next = "-"; return in }(), State{1, "?", "harlo-board landed → answer the ping"}},
		{"running, unset counts as ask", blocked("running", ""), State{4, "·", "blocked by harlo-board → your call"}},
		{"done not landed, unset counts as ask", blocked("done", ""), State{4, "·", "blocked by harlo-board → your call"}},
		{"landed, unset counts as ask", blocked("landed", ""), State{1, "?", "harlo-board landed → rebase, re-run checks"}},
		{"stopped, unset", blocked("stopped", ""), State{1, "✖", "blocker harlo-board stopped → rebase, re-run checks"}},
		{"resume with a message", blocked("running", `resume "go"`), State{4, "·", "blocked by harlo-board → auto"}},
		{"no Blocked by: the plain paused card", StateInput{Phase: "paused", Now: "waits"}, State{1, "?", "needs you → answer the ping"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := stateOf(tt.in, testCfg); got != tt.want {
				t.Errorf("stateOf(%+v) = %+v, want %+v", tt.in, got, tt.want)
			}
		})
	}
}

func TestBlockerSlugDropsTheDatePrefixAndType(t *testing.T) {
	for id, want := range map[string]string{
		"1218-build-harlo-board": "harlo-board",
		"1218-research-x-y":      "x-y",
		"b-1212-fix-login":       "fix-login",
		"r-1211-old-done":        "old-done",
		"plain":                  "plain",
	} {
		if got := blockerSlug(id); got != want {
			t.Errorf("blockerSlug(%q) = %q, want %q", id, got, want)
		}
	}
}

func TestStateOfQueuedShowsWhyItWaits(t *testing.T) {
	tests := []struct {
		name string
		in   StateInput
		want string
	}{
		{"predecessors", StateInput{Phase: "queued", Pred: "a, b"}, "queued → starts after a, b"},
		{"lead slot", StateInput{Phase: "queued", Now: "waiting for a lead slot"}, "queued → waiting for a lead slot"},
		{"land wait", StateInput{Phase: "queued", Now: "waits for you to land a, b"}, "queued → waits for you to land a, b"},
		{"intake", StateInput{Phase: "queued", Now: "waiting for its intake", Pred: "a"}, "queued → waiting for its intake"},
		{"other Now with predecessors", StateInput{Phase: "queued", Now: "queued", Pred: "a"}, "queued → starts after a"},
	}
	for _, tt := range tests {
		if got := stateOf(tt.in, testCfg); got.Text != tt.want || got.Sign != "·" {
			t.Errorf("%s: got %+v, want %q", tt.name, got, tt.want)
		}
	}
}
