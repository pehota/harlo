package main

import (
	"path/filepath"
	"strings"
	"testing"
)

// summaryOf is the board with the Summary of its selected card open.
func summaryOf(m model) model {
	c, _ := m.selected()
	m.popup = &popup{kind: popupSummary, card: c, summary: Summary{Title: "Title"}}
	return m
}

func artifactFiles() map[string]string {
	return map[string]string{
		"artifacts/report.md": "# Found\x1b]0;owned\x07\n\x1b[31mred\x1b[0m\n",
		"artifacts/b.bin":     "a\x00b",
	}
}

// walkArtifacts opens the list from a Summary and each file from the list, and goes back step by step.
func walkArtifacts(t *testing.T, m model, where string) {
	t.Helper()
	summary := m.popup
	wantShows(t, popupText_(m), "a artifacts")
	m, cmd := press(m, "a")
	m = finish(t, m, cmd)
	list := popupText_(m)
	wantShows(t, list, "a · artifacts"+where, "▶ change there is no change yet: no checks have run", "report.md", "b.bin 3 B",
		"j/k choose · Enter open · esc back · q close")

	for _, want := range []struct{ key, title, shows string }{
		{"", "a · change" + where, "there is no change yet: no checks have run"},
		{"j", "a · report.md" + where, "# Found red"},
		{"j", "a · b.bin" + where, "b.bin is binary, 3 B; it lies at "},
	} {
		if want.key != "" {
			m, _ = press(m, want.key)
		}
		m, cmd = press(m, "enter")
		m = finish(t, m, cmd)
		text := popupText_(m)
		wantShows(t, text, want.title, want.shows)
		if strings.Contains(m.popup.text, "\x1b") || strings.Contains(m.popup.text, "owned") {
			t.Errorf("escapes shown: %q", m.popup.text)
		}
		sel := m.popup.from.sel
		m, _ = press(m, "esc")
		if m.popup == nil || m.popup.kind != popupArtifacts || m.popup.sel != sel {
			t.Fatalf("not back on the list: %+v", m.popup)
		}
	}
	if m, _ = press(m, "esc"); m.popup == nil || m.popup.kind != popupSummary || m.popup.card.ID != summary.card.ID {
		t.Fatalf("not back on the Summary: %+v", m.popup)
	}
	m, cmd = press(m, "a")
	m = finish(t, m, cmd)
	if m, _ = press(m, "q"); m.popup != nil {
		t.Error("q left a popup")
	}
}

func TestArtifactKeyOpensTheListAndItsFiles(t *testing.T) {
	cfg := artifactWorld(t)
	artifactTaskIn(t, cfg.DelegationsDir, "a", "build", "-", artifactFiles())
	m := boardModel()
	m.cfg = cfg
	m.follow("a")
	walkArtifacts(t, summaryOf(m), "")
}

func TestArtifactKeyReadsTheTaskOfAnotherMachine(t *testing.T) {
	w := newFleetWorld(t)
	artifactTaskIn(t, filepath.Join(w.vps.Home, ".harlo", "delegations"), "a", "build", "-", artifactFiles())
	walkArtifacts(t, summaryOf(on(t, w.board(doneBuild()), "id-vps/a")), " · vps")

	// A machine that gives no answer says so on the footer; the Summary stays.
	m := summaryOf(on(t, w.board(doneBuild()), "id-mac/a"))
	writeExe(t, filepath.Join(w.mac.Home, "src", "my harlo", "cli", "harlo"), "#!/bin/sh\nexit 2\n")
	m, cmd := press(m, "a")
	m = finish(t, m, cmd)
	if m.popup.kind != popupSummary || !strings.Contains(m.actErr, "mac: ") {
		t.Error(m.popup.kind, m.actErr)
	}
}

func TestArtifactAnswerThatComesLateIsDropped(t *testing.T) {
	cfg := artifactWorld(t)
	artifactTaskIn(t, cfg.DelegationsDir, "a", "research", "-", artifactFiles())
	board := boardModel()
	board.cfg = cfg
	board.follow("a")
	for _, keys := range [][]string{{"esc"}, {"o"}, {"q", "n"}} {
		m, cmd := press(summaryOf(board), "a")
		m, _ = press(m, keys...)
		left := m.popup
		if m = finish(t, m, cmd); m.popup != left {
			t.Errorf("after %v the answer opened a popup", keys)
		}
	}
	// Scrolling the Summary keeps it the popup that asked.
	m, cmd := press(summaryOf(board), "a")
	m, _ = press(m, "j")
	if m = finish(t, m, cmd); m.popup.kind != popupArtifacts {
		t.Error("the list did not open")
	}
}
