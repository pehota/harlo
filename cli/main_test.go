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
