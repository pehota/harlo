package main

import (
	"github.com/charmbracelet/x/ansi"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

func TestParsePings(t *testing.T) {
	content := "2026-12-13 17:15:01\tb-1213-x\tdone: ready to land\n2026-12-13 17:20:00\tr-1213-y\tneed you: which doc?\nmalformed line\n"
	got := parsePings(content)
	if len(got) != 3 {
		t.Fatalf("every line is one ping, got %d: %+v", len(got), got)
	}
	if got[0] != (Ping{"2026-12-13 17:15:01", "b-1213-x", "done: ready to land"}) {
		t.Errorf("ping 0 = %+v", got[0])
	}
	if got[2].Text != "malformed line" || got[2].ID != "" {
		t.Errorf("a malformed line is still a ping (it counts as a line): %+v", got[2])
	}
	if got := parsePings(""); len(got) != 0 {
		t.Errorf("an empty inbox has no pings: %+v", got)
	}
	if got := parsePings("a\tb\ttext with\ttabs\n"); got[0].Text != "text with\ttabs" {
		t.Errorf("only the first two tabs separate: %+v", got[0])
	}
}

func TestReadPingsAndSeen(t *testing.T) {
	dir := t.TempDir()
	if p, seen, err := readPings(dir); err != nil || len(p) != 0 || seen != 0 {
		t.Errorf("no files: %v %d %v", p, seen, err)
	}
	os.WriteFile(filepath.Join(dir, ".pings"), []byte("t1\ta\tone\nt2\tb\ttwo\nt3\tc\tthree\n"), 0o644)
	p, seen, _ := readPings(dir)
	if len(p) != 3 || seen != 0 {
		t.Fatalf("unseen: %d pings, seen %d", len(p), seen)
	}
	if err := markPingsSeen(dir, len(p)); err != nil {
		t.Fatal(err)
	}
	if _, seen, _ = readPings(dir); seen != 3 {
		t.Errorf("seen = %d, want 3 (the line count)", seen)
	}
	if b, _ := os.ReadFile(filepath.Join(dir, ".pings.seen")); strings.TrimSpace(string(b)) != "3" {
		t.Errorf(".pings.seen holds the line count: %q", b)
	}
	os.WriteFile(filepath.Join(dir, ".pings.seen"), []byte("junk"), 0o644)
	if _, seen, _ = readPings(dir); seen != 0 {
		t.Errorf("a junk seen file counts as 0, got %d", seen)
	}
	os.WriteFile(filepath.Join(dir, ".pings.seen"), []byte("99"), 0o644)
	if _, seen, _ = readPings(dir); seen != 0 {
		t.Errorf("a seen count past the end means the inbox was truncated: all its lines are new, got seen %d", seen)
	}
}

func TestNewestFirstAndRing(t *testing.T) {
	p := []Ping{{ID: "a"}, {ID: "b"}, {ID: "c"}}
	nf := newestFirst(p)
	if nf[0].ID != "c" || nf[2].ID != "a" || p[0].ID != "a" {
		t.Errorf("newest first, input untouched: %+v %+v", nf, p)
	}
	tests := []struct {
		total, seen, rung int
		want              bool
	}{
		{3, 3, 0, false}, // all seen
		{3, 1, 0, true},  // unseen, not rung yet (also at start)
		{3, 1, 3, false}, // rung once for these
		{4, 1, 3, true},  // a new line: ring again
		{0, 0, 0, false},
	}
	for _, tt := range tests {
		if got := shouldRing(tt.total, tt.seen, tt.rung); got != tt.want {
			t.Errorf("shouldRing(total %d, seen %d, rung %d) = %v, want %v", tt.total, tt.seen, tt.rung, got, tt.want)
		}
	}
}

func TestPingLine(t *testing.T) {
	if got := pingLine(Ping{ID: "b-1-x", Text: "done: ready"}); got != "b-1-x · done: ready" {
		t.Errorf("pingLine = %q", got)
	}
	if got := pingLine(Ping{Text: "malformed"}); got != "malformed" {
		t.Errorf("pingLine without id = %q", got)
	}
}

func TestTruncatedInboxRingsAgainAndShowsOnlyUnseen(t *testing.T) {
	dir := t.TempDir()
	m := boardModel()
	m.cfg.DelegationsDir = dir
	three := []Ping{{"t1", "a", "one"}, {"t2", "b", "two"}, {"t3", "a", "three"}}
	m, _ = m.applyLoad(loadedMsg{cols: m.cols, pings: three, seen: 3, at: testNow})
	m.rung = 3
	// the inbox was truncated to one new line while seen says 3: readPings gives seen 0, the line is unseen
	m, ring := m.applyLoad(loadedMsg{cols: m.cols, pings: []Ping{{"t9", "b", "fresh"}}, seen: 0, at: testNow})
	if ring == nil {
		t.Error("a truncated inbox must ring again: rung is reset with it")
	}
	if m.rung != 1 || m.popup == nil || m.popup.kind != popupPings {
		t.Errorf("rung %d popup %+v", m.rung, m.popup)
	}
	// only unseen lines, newest first
	m.pings, m.seen = three, 1
	v := ansi.Strip(m.popupView(&popup{kind: popupPings}))
	if strings.Contains(v, "a · one") || !strings.Contains(v, "b · two") || !strings.Contains(v, "a · three") {
		t.Errorf("the popup lists only the unseen lines:\n%s", v)
	}
	if i1, i2 := strings.Index(v, "a · three"), strings.Index(v, "b · two"); i1 > i2 {
		t.Errorf("newest first:\n%s", v)
	}
}

func TestMarkingPingsSeenNeverLowersTheCountNorPassesTheInbox(t *testing.T) {
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, ".pings"), []byte("t\ta\t1\nt\ta\t2\nt\ta\t3\n"), 0o644)
	for _, c := range []struct {
		stored      string
		count, want int
	}{
		{"", 2, 2},
		{"2", 1, 2},  // never lowered
		{"2", 9, 3},  // never more than the lines
		{"99", 1, 1}, // the inbox was truncated, so the stored count does not hold
	} {
		os.WriteFile(filepath.Join(dir, ".pings.seen"), []byte(c.stored), 0o644)
		if err := markPingsSeen(dir, c.count); err != nil {
			t.Fatal(err)
		}
		if b, _ := os.ReadFile(filepath.Join(dir, ".pings.seen")); strings.TrimSpace(string(b)) != strconv.Itoa(c.want) {
			t.Errorf("stored %q, marked %d: %q, want %d", c.stored, c.count, b, c.want)
		}
	}
}
