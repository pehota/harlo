package main

import (
	"os"
	"path/filepath"
	"testing"
)

// TestMain points the skills directory at this repo's skills/delegate, so the tests do not
// depend on an installed ~/.claude/skills/delegate.
func TestMain(m *testing.M) {
	if dir, err := filepath.Abs("../skills/delegate"); err == nil {
		skillsDirOverride = dir
	}
	os.Exit(m.Run())
}
