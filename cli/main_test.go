package main

import (
	"os"
	"path/filepath"
	"testing"
)

// TestMain points the skills directory at this repo's skills/delegate, so the tests do not
// depend on an installed ~/.claude/skills/delegate.
func TestMain(m *testing.M) {
	if name := filepath.Base(os.Args[0]); name == "hc" || name == "ssh" {
		os.Exit(runFake(name, os.Args[1:]))
	}
	if dir, err := filepath.Abs("../skills/delegate"); err == nil {
		skillsDirOverride = dir
	}
	code := m.Run()
	if repoTemplate.dir != "" {
		os.RemoveAll(repoTemplate.dir)
	}
	os.Exit(code)
}

func TestInstallForAnotherMachinesTerminalReportsInText(t *testing.T) {
	for _, c := range []struct {
		asked, piped bool
		elsewhere    string
		json         bool
	}{
		{piped: true, json: true},
		{piped: true, elsewhere: "1"},
		{asked: true, piped: true, elsewhere: "1", json: true},
		{elsewhere: "1"},
	} {
		t.Setenv("HARLO_ELSEWHERE", c.elsewhere)
		if got := installReportsJSON(c.asked, c.piped); got != c.json {
			t.Errorf("%+v: %v", c, got)
		}
	}
}
