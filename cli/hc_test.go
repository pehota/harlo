package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// fakeHC puts an `hc` script first on PATH. The script body gets $@.
func fakeHC(t *testing.T, body string) {
	t.Helper()
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "hc"), []byte("#!/bin/bash\n"+body+"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))
}

func TestRunHCTimesOut(t *testing.T) {
	fakeHC(t, "sleep 30")
	oldTimeout, oldWaitDelay := cmdTimeout, cmdWaitDelay
	cmdTimeout = 300 * time.Millisecond
	cmdWaitDelay = 100 * time.Millisecond
	defer func() { cmdTimeout, cmdWaitDelay = oldTimeout, oldWaitDelay }()
	start := time.Now()
	_, err := runHC("leads", "ls")
	if err == nil || !strings.Contains(err.Error(), "timed out") {
		t.Fatalf("want a timeout error, got %v", err)
	}
	if time.Since(start) > 10*time.Second {
		t.Error("the hung hc must be killed")
	}
}

func TestRunHCErrorShowsTheCauseFirst(t *testing.T) {
	fakeHC(t, "echo 'no such terminal' >&2; exit 3")
	_, err := runHC("leads", "rm", "t7")
	if err == nil || !strings.HasPrefix(err.Error(), "no such terminal") || !strings.Contains(err.Error(), "hc rm t7") {
		t.Errorf("cause first, then the command: %v", err)
	}
}

func TestQuoteLineKeepsTheCauseWhenCut(t *testing.T) {
	long := "boom: no server (hc ls --json)"
	got := quoteLine(long, 20)
	if runeLen(got) != 20 || !strings.HasPrefix(got, `"boom: no server`) || !strings.HasSuffix(got, "…") {
		t.Errorf("got %q", got)
	}
	if got := quoteLine("short", 40); got != `"short"` {
		t.Errorf("got %q", got)
	}
}

func readFile(t *testing.T, path string) string {
	t.Helper()
	b, _ := os.ReadFile(path)
	return string(b)
}

// countCalls counts the lines of a call log that start with prefix.
func countCalls(log, prefix string) int {
	n := 0
	for _, l := range strings.Split(log, "\n") {
		if strings.HasPrefix(l, prefix) {
			n++
		}
	}
	return n
}
