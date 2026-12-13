package main

import (
	"os"
	"os/exec"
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
	if intakes[0].Address != "t9" || intakes[1].Address != "t4" {
		t.Errorf("intakes = %+v", intakes)
	}
	if strings.Contains(readFile(t, log), "get ") {
		t.Error("listing intakes must not fetch asks")
	}
	if err := removeTerminal(cfg, "t9"); err != nil {
		t.Fatal(err)
	}
	b, _ := os.ReadFile(log)
	calls := string(b)
	if asks := fetchAsks(cfg, intakes, nil); asks["t4"] != "the ask" {
		t.Errorf("asks = %v", asks)
	}
	b, _ = os.ReadFile(log)
	calls = string(b)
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

func TestRefreshesDoNotRepeatCallsForAKeptLaunchingIntake(t *testing.T) {
	dir := t.TempDir()
	hcLog, bashLog := filepath.Join(dir, "hc.log"), filepath.Join(dir, "bash.log")
	real, _ := exec.LookPath("bash")
	// a bash wrapper that counts its calls, then runs the real one
	if err := os.WriteFile(filepath.Join(dir, "bash"), []byte("#!/bin/bash\necho call >> "+bashLog+"\nexec "+real+" \"$@\"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "hc"), []byte(`#!/bin/bash
echo "$@" >> `+hcLog+`
case "$*" in
  "ls --json --all --label role=intake") echo '{"terminals":[{"address":"t5","name":"intake-5","state":"finished","exit_code":0}]}' ;;
  "read t5") echo "Delegated b-1213-launching, one question first" ;;
  "get t5 --json") echo '{"labels":{"ask":"first words"}}' ;;
  *) echo '{"terminals":[]}' ;;
esac
`), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", dir+string(os.PathListSeparator)+os.Getenv("PATH"))

	first := loadBoard(testCfg, "mbp", nil)
	bashAfterFirst := countCalls(readFile(t, bashLog), "call")
	getsAfterFirst := countCalls(readFile(t, hcLog), "get ")
	second := loadBoard(testCfg, "mbp", first.asks)
	bashSecond := countCalls(readFile(t, bashLog), "call") - bashAfterFirst

	if getsAfterFirst != 1 {
		t.Errorf("the first refresh fetches the ask once, got %d", getsAfterFirst)
	}
	if gets := countCalls(readFile(t, hcLog), "get "); gets != 1 {
		t.Errorf("the second refresh makes no hc get, total gets = %d", gets)
	}
	if bashSecond != bashAfterFirst {
		t.Errorf("no extra bash: first refresh %d calls, second %d (a per-refresh task_field would add one)", bashAfterFirst, bashSecond)
	}
	for i, msg := range []loadedMsg{first, second} {
		if len(msg.errs) != 0 {
			t.Fatalf("refresh %d errors: %v", i+1, msg.errs)
		}
		found := false
		for _, c := range msg.cols[ColPlan] {
			if c.Kind == cardIntake {
				found = true
				if c.Intake.Ask != "first words" || !c.Intake.TaskLaunching {
					t.Errorf("refresh %d: intake card = %+v", i+1, c.Intake)
				}
			}
		}
		if !found {
			t.Errorf("refresh %d: the launching intake keeps its card", i+1)
		}
	}
	if _, ok := second.asks["t5"]; !ok {
		t.Error("the ask stays cached while the terminal exists")
	}
	// the terminal is gone: its cache entry goes too
	if err := os.WriteFile(filepath.Join(dir, "hc"), []byte("#!/bin/bash\necho '{\"terminals\":[]}'\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	if third := loadBoard(testCfg, "mbp", second.asks); len(third.asks) != 0 {
		t.Errorf("a vanished terminal drops its cache entry, got %v", third.asks)
	}
}

func TestAnIntakeAboutToBeRemovedGetsNoAskFetch(t *testing.T) {
	log := filepath.Join(t.TempDir(), "calls")
	fakeHC(t, `echo "$@" >> `+log+`
case "$1 $2" in
  "read t1") echo "Delegated b-1212-fix-login" ;;
esac
echo '{}'`)
	intakes := []IntakeTerm{{Name: "intake-1", Address: "t1", ExitCode: 0}}
	kept, _ := settleIntakes(testCfg, intakes, map[string]string{"b-1212-fix-login": "check"})
	if len(kept) != 0 {
		t.Fatalf("intake should be removed: %+v", kept)
	}
	fetchAsks(testCfg, kept, nil)
	if strings.Contains(readFile(t, log), "get ") {
		t.Error("no ask fetch for an intake removed in this refresh")
	}
}
