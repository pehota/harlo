package main

import (
	"testing"
	"time"
)

func TestReadTimeline(t *testing.T) {
	zone(t, 2)
	clock := func(hhmm string) time.Time {
		if hhmm == "" {
			return time.Time{}
		}
		at, err := time.ParseInLocation(stampLayout, "2026-12-12 "+hhmm, time.Local)
		if err != nil {
			panic(err)
		}
		return at
	}
	line := func(hhmm, rest string) string { return "2026-12-12T" + hhmm + ":00+0200\t" + rest + "\n" }
	begun := line("10:00", "status\tlaunching\t-") + line("10:01", "started\tt-b-x") + line("10:05", "status\tplan\t-")
	tests := []struct {
		name, log, phase string
		started, since   string
	}{
		{"no log", "", "implement", "", ""},
		{"the last status line", begun + line("11:00", "status\timplement\t-"), "implement", "10:01", "11:00"},
		{"the same word with other waits is the same status", begun + line("11:00", "status\tpaused\ttask b-y") +
			line("11:10", "wait\tpermission dialog") + line("11:20", "status\tpaused\tuser"), "paused", "10:01", "11:00"},
		{"a word that comes back begins again", begun + line("11:00", "status\timplement\t-") + line("12:00", "status\tcheck\t-") +
			line("13:00", "status\timplement\t-"), "implement", "10:01", "13:00"},
		{"the log is behind the row", begun, "implement", "10:01", ""},
		{"a late line counts from its Updated", begun + line("11:00", "status\timplement\t-\t2026-12-12 10:40"), "implement", "10:01", "10:40"},
		{"a late line never before the status before it", begun + line("11:00", "status\timplement\t-\t2026-12-12 09:00"), "implement", "10:01", "10:05"},
		{"a late line without a stamp", begun + line("11:00", "status\timplement\t-\t-"), "implement", "10:01", ""},
		{"a log begun late on a task under way", line("11:00", "status\timplement\t-\t2026-12-12 10:40") + line("11:30", "status\timplement\tuser"), "implement", "", ""},
		{"after a late first status the next is known", line("11:00", "status\tplan\t-\t2026-12-12 10:40") + line("11:30", "status\timplement\t-"), "implement", "", "11:30"},
		{"a log begun on time", line("10:00", "status\tlaunching\t-"), "launching", "", "10:00"},
		{"what cannot be read is left out", "junk\n\nyesterday\tstatus\tcheck\t-\n" + begun + line("10:30", "status") +
			line("10:40", "rumour\tcheck") + line("10:50", "answer\tuser"), "plan", "10:01", "10:05"},
	}
	for _, tt := range tests {
		started, since := readTimeline(tt.log, tt.phase)
		if !started.Equal(clock(tt.started)) || !since.Equal(clock(tt.since)) {
			t.Errorf("%s: started %v since %v, want %q %q", tt.name, started, since, tt.started, tt.since)
		}
	}
}
