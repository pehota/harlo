package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// fakeEventsHC puts an `hc` on PATH that logs each start (with its session and args), prints the
// lines of script, then stays open for hold seconds.
func fakeEventsHC(t *testing.T, script string, hold int) (startsLog string) {
	t.Helper()
	dir := t.TempDir()
	startsLog = filepath.Join(dir, "starts")
	write(t, filepath.Join(dir, "out"), script)
	sh := fmt.Sprintf("#!/bin/sh\necho \"$HC_SESSION $*\" >> %q\ncat %q\nexec sleep %d\n", startsLog, filepath.Join(dir, "out"), hold)
	write(t, filepath.Join(dir, "hc"), sh)
	if err := os.Chmod(filepath.Join(dir, "hc"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
	return startsLog
}

func fastTiming(t *testing.T, liveness, backoff time.Duration) {
	t.Helper()
	l, b, m := eventsLiveness, eventsBackoffMin, eventsBackoffMax
	eventsLiveness, eventsBackoffMin, eventsBackoffMax = liveness, backoff, backoff*4
	t.Cleanup(func() { eventsLiveness, eventsBackoffMin, eventsBackoffMax = l, b, m })
}

// countStarts counts the lines of the starts log.
func countStarts(log string) (starts int) {
	data, _ := os.ReadFile(log)
	for _, c := range data {
		if c == '\n' {
			starts++
		}
	}
	return starts
}

// waitFor polls cond every 10 ms until it holds or 10 s pass.
func waitFor(cond func() bool) bool {
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		if cond() {
			return true
		}
		time.Sleep(10 * time.Millisecond)
	}
	return cond()
}

// countSignals runs the stream until at least minSignals and minStarts arrived (or 10 s pass),
// then settles, so a signal that must not come has had time to.
func countSignals(t *testing.T, script string, hold int, minSignals int32, minStarts int) (signals int32, starts int) {
	t.Helper()
	log := fakeEventsHC(t, script, hold)
	var n atomic.Int32
	stop := startHCEvents([]string{"leads"}, func() { n.Add(1) })
	waitFor(func() bool { return n.Load() >= minSignals && countStarts(log) >= minStarts })
	time.Sleep(300 * time.Millisecond)
	stop()
	return n.Load(), countStarts(log)
}

const hcSnapshot = `{"channel":"c","seq":1,"terminals":[]}` + "\n"

func event(typ, terminal string) string {
	return fmt.Sprintf(`{"jsonrpc":"2.0","method":"event","params":{"type":%q,"terminal":%q,"seq":2}}`+"\n", typ, terminal)
}

func TestHCEventsSignals(t *testing.T) {
	fastTiming(t, time.Minute, time.Minute)
	cases := []struct {
		name   string
		script string
		want   int32
	}{
		{"snapshot only", hcSnapshot, 1},
		{"status event", hcSnapshot + event("status", "t1"), 2},
		{"created event", hcSnapshot + event("created", "t1"), 2},
		{"machine-prefixed terminal ignored", hcSnapshot + event("status", "mbp/t7"), 1},
		{"heartbeat does not signal", hcSnapshot + `{"jsonrpc":"2.0","method":"event","params":{"type":"heartbeat"}}` + "\n", 1},
		{"turn does not signal", hcSnapshot + event("turn", "t1"), 1},
		{"missed then snapshot", hcSnapshot + event("missed", "") + hcSnapshot, 3},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			got, starts := countSignals(t, c.script, 5, c.want, 1)
			if got != c.want {
				t.Errorf("signals = %d, want %d", got, c.want)
			}
			if starts != 1 {
				t.Errorf("starts = %d, want 1", starts)
			}
		})
	}
}

func TestHCEventsRestartOnEOF(t *testing.T) {
	fastTiming(t, time.Minute, 50*time.Millisecond)
	got, starts := countSignals(t, hcSnapshot, 0, 3, 2)
	if starts < 2 {
		t.Errorf("starts = %d, want a restart after EOF", starts)
	}
	// each run: one hcSnapshot signal and one restart signal
	if got < 3 {
		t.Errorf("signals = %d, want the restart to signal a reload", got)
	}
}

func TestHCEventsRestartOnSilence(t *testing.T) {
	fastTiming(t, 150*time.Millisecond, 50*time.Millisecond)
	got, starts := countSignals(t, hcSnapshot, 30, 3, 2)
	if starts < 2 {
		t.Errorf("starts = %d, want a restart after the liveness timeout", starts)
	}
	if got < 3 {
		t.Errorf("signals = %d, want the restart to signal a reload", got)
	}
}

func TestHCEventsSessionAndArgs(t *testing.T) {
	fastTiming(t, time.Minute, time.Minute)
	log := fakeEventsHC(t, hcSnapshot, 5)
	stop := startHCEvents([]string{"leads", "default"}, func() {})
	waitFor(func() bool { return countStarts(log) >= 2 })
	stop()
	data, _ := os.ReadFile(log)
	s := string(data)
	if !(strings.Contains(s, "leads events --json\n") && strings.Contains(s, "default events --json\n")) {
		t.Errorf("starts = %q, want one stream per session", s)
	}
}

func TestHCEventsMissingHC(t *testing.T) {
	fastTiming(t, time.Minute, 20*time.Millisecond)
	t.Setenv("PATH", t.TempDir())
	var n atomic.Int32
	stop := startHCEvents([]string{"leads"}, func() { n.Add(1) })
	time.Sleep(100 * time.Millisecond)
	stop() // returns: the retries do not hang
}

func TestStatusTextObject(t *testing.T) {
	cases := map[string]string{
		`"working"`:                            "working",
		`{"app":"claude","state":"blocked"}`:   "blocked",
		`{"app":"x","state":"idle","msg":"m"}`: "idle",
		`null`:                                 "",
		`7`:                                    "",
		``:                                     "",
	}
	for raw, want := range cases {
		if got := statusText([]byte(raw)); got != want {
			t.Errorf("statusText(%s) = %q, want %q", raw, got, want)
		}
	}
}
