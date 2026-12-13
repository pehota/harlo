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
	old := cmdTimeout
	cmdTimeout = 300 * time.Millisecond
	defer func() { cmdTimeout = old }()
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
	long := "boom: no server (hc ls --json --all --label role=intake)"
	got := quoteLine(long, 20)
	if runeLen(got) != 20 || !strings.HasPrefix(got, `"boom: no server`) || !strings.HasSuffix(got, "…") {
		t.Errorf("got %q", got)
	}
	if got := quoteLine("short", 40); got != `"short"` {
		t.Errorf("got %q", got)
	}
}

func TestIntakeRemoveReadAndGetUseTheAddress(t *testing.T) {
	log := filepath.Join(t.TempDir(), "calls")
	fakeHC(t, `echo "$@" >> `+log+`
case "$1" in
  ls) echo '{"terminals":[{"address":"t9","name":"intake-1","state":"finished","exit_code":0},{"address":"t4","name":"intake-2","state":"live"}]}' ;;
  get) echo '{"labels":{"ask":"the ask"}}' ;;
esac`)
	cfg := testCfg
	intakes, err := listIntakes(cfg)
	if err != nil || len(intakes) != 2 {
		t.Fatalf("listIntakes: %v %v", intakes, err)
	}
	if intakes[0].Address != "t9" || intakes[1].Address != "t4" || intakes[1].Ask != "the ask" {
		t.Errorf("intakes = %+v", intakes)
	}
	if err := removeTerminal(cfg, "t9"); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(log)
	calls := string(b)
	for _, want := range []string{"get t4 --json", "rm t9"} {
		if !strings.Contains(calls, want) {
			t.Errorf("hc calls lack %q:\n%s", want, calls)
		}
	}
	if strings.Contains(calls, "intake-") {
		t.Errorf("no call may address a terminal by name:\n%s", calls)
	}
}

func TestFreshIntakeNameIsTheLowestFree(t *testing.T) {
	fakeHC(t, `echo '{"terminals":[{"address":"t1","name":"intake-1","state":"finished"},{"address":"t2","name":"intake-3","state":"live"},{"address":"t3","name":"t-b-1","state":"live"}]}'`)
	name, err := freshIntakeName(testCfg)
	if err != nil || name != "intake-2" {
		t.Errorf("got %q, %v, want intake-2", name, err)
	}
}
