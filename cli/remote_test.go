package main

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

const hostileArg = "a b  'c' \"d\" $HOME `id` \\n;|&\nnext line"

// echoHarlo prints each argument followed by a NUL, then fails as HARLO_EXIT says.
const echoHarlo = `#!/bin/sh
for a; do printf '%s\000' "$a"; done
[ -f "$HOME/exit" ] && { echo "boom" >&2; exit "$(cat "$HOME/exit")"; }
exit 0
`

func splitNUL(b []byte) []string {
	return strings.Split(strings.TrimSuffix(string(b), "\x00"), "\x00")
}

func TestRunHarloKeepsArgumentsAndFindsHarlo(t *testing.T) {
	args := []string{"answer", "x", hostileArg, "", "-n"}
	for name, layout := range map[string]func(t *testing.T, home string){
		"the link in .local/bin": func(t *testing.T, home string) { installHarlo(t, home, echoHarlo) },
		"only the skill link": func(t *testing.T, home string) {
			installHarlo(t, home, echoHarlo)
			os.Remove(filepath.Join(home, ".local", "bin", "harlo"))
		},
	} {
		t.Run(name, func(t *testing.T) {
			w := newWorld(t)
			m := w.addMachine("big mac")
			layout(t, m.Home)
			res, err := runHarlo(w.hcMachine("big mac"), args, time.Minute)
			if err != nil || res.Code != 0 || !slices.Equal(splitNUL(res.Stdout), args) {
				t.Fatalf("res %d %q %q err %v", res.Code, res.Stdout, res.Stderr, err)
			}
		})
	}
}

func TestFailedCommandKeepsItsCodeAlsoWhenItLooksLikeAFailureKind(t *testing.T) {
	for _, code := range []string{"1", "3", "5", "97", "127", "255"} {
		w := newWorld(t)
		m := w.addMachine("vps")
		installHarlo(t, m.Home, echoHarlo)
		writeExe(t, filepath.Join(m.Home, "exit"), code)
		res, err := runHarlo(w.hcMachine("vps"), []string{"version"}, time.Minute)
		if err != nil || code != itoa(res.Code) || string(res.Stderr) != "boom\n" {
			t.Errorf("code %s: res %d %q err %v", code, res.Code, res.Stderr, err)
		}
	}
}

func failureOf(t *testing.T, err error) *remoteError {
	t.Helper()
	var f *remoteError
	if !errors.As(err, &f) {
		t.Fatalf("not a remote failure: %v", err)
	}
	return f
}

func TestNoUsableHarloThere(t *testing.T) {
	w := newWorld(t)
	m := w.addMachine("vps")
	_, err := runHarlo(w.hcMachine("vps"), []string{"version"}, time.Minute)
	if f := failureOf(t, err); f.Kind != notInstalled {
		t.Errorf("empty home: %v", f)
	}

	root := installHarlo(t, m.Home, echoHarlo)
	os.Remove(filepath.Join(root, "cli", "harlo"))
	// The link in .local/bin now dangles, and the skill link is gone.
	os.Remove(filepath.Join(m.Home, ".claude", "skills", "delegate"))
	_, err = runHarlo(w.hcMachine("vps"), []string{"version"}, time.Minute)
	if f := failureOf(t, err); f.Kind != notBuilt || f.Root != realPath(t, root) {
		t.Errorf("dangling link: %+v", f)
	}

	os.Remove(filepath.Join(m.Home, ".local", "bin", "harlo"))
	if err := os.Symlink(filepath.Join(root, "skills", "delegate"), filepath.Join(m.Home, ".claude", "skills", "delegate")); err != nil {
		t.Fatal(err)
	}
	_, err = runHarlo(w.hcMachine("vps"), []string{"version"}, time.Minute)
	if f := failureOf(t, err); f.Kind != notBuilt || f.Root != realPath(t, root) {
		t.Errorf("skill link only: %+v", f)
	}
}

func TestKindsOfFailureFromHc(t *testing.T) {
	for _, c := range []struct {
		kind, message string
		want          failureKind
		says          string
	}{
		{"unavailable", "vps is unreachable: cannot reach me@vps: timed out", notReachable, "cannot reach me@vps"},
		{"unavailable", "still connecting to vps", notReachable, "still connecting"},
		{"unavailable", "vps needs a login typed by a person", notReachable, "harlo machine login vps"},
		{"machine_unknown", `unknown machine "vps"`, notReachable, "vps"},
		{"unavailable", "lost the line to vps during the call", mayHaveRun, "lost"},
		{"unavailable", "vps didn't answer within 30 s", mayHaveRun, "answer"},
		{"unavailable", "the core restarted while this ran (an update?)", mayHaveRun, "restarted"},
		{"surprise", "something new about hc 0.1.23", mayHaveRun, "the connection to vps failed"},
		{"surprise", "herdr said no", mayHaveRun, "the connection to vps failed"},
		{"surprise", "disk on fire", mayHaveRun, "disk on fire"},
		{"needs_update", "vps's hc speaks another protocol generation", needsUpdate, "vps"},
	} {
		w := newWorld(t)
		m := w.addMachine("vps")
		installHarlo(t, m.Home, echoHarlo)
		m.ErrKind, m.ErrMessage = c.kind, c.message
		w.save()
		_, err := runHarlo(w.hcMachine("vps"), []string{"version"}, time.Minute)
		f := failureOf(t, err)
		text := f.Error()
		if f.Kind != c.want || !strings.Contains(text, c.says) || !strings.Contains(text, "vps") {
			t.Errorf("%q: kind %s, %q", c.message, f.Kind, text)
		}
		if namesHc.MatchString(text) {
			t.Errorf("names what is hidden: %q", text)
		}
	}
}

func TestTimeoutSignalAndHungHcMayHaveRun(t *testing.T) {
	for _, mode := range []string{"timed_out", "signal", "garbage", "hang"} {
		w := newWorld(t)
		m := w.addMachine("vps")
		m.Exec = mode
		w.save()
		short(t, &execSlack, 200*time.Millisecond)
		timeout := time.Second
		if mode == "hang" {
			timeout = 100 * time.Millisecond // no answer ever comes, so the deadline is all it waits for
		}
		_, err := runHarlo(w.hcMachine("vps"), []string{"version"}, timeout)
		if f := failureOf(t, err); f.Kind != mayHaveRun {
			t.Errorf("%s: %v", mode, f)
		}
	}
}

func TestSSHRunsTheSameHarloWithArgumentsIntact(t *testing.T) {
	args := []string{"version", hostileArg, ""}
	for _, via := range []bool{false, true} {
		w := newWorld(t)
		m := w.addMachine("vps")
		installHarlo(t, m.Home, echoHarlo)
		m.Target = "me@vps:2222"
		if via {
			m.Via, m.Target = true, "ssh -q me@vps"
		}
		w.save()
		res, err := runHarloSSH(w.hcMachine("vps"), args, false)
		if err != nil || res.Code != 0 || !slices.Equal(splitNUL(res.Stdout), args) {
			t.Fatalf("via %v: res %d %q %q err %v", via, res.Code, res.Stdout, res.Stderr, err)
		}
		log := w.log()
		if !via && !strings.Contains(log, "ssh -T -o BatchMode=yes -o ConnectTimeout=10 ssh://me@vps:2222 sh -s") {
			t.Errorf("call: %s", log)
		}
		if via && !strings.Contains(log, "ssh -q me@vps sh -s") {
			t.Errorf("call: %s", log)
		}
	}
}

func TestSSHFailures(t *testing.T) {
	w := newWorld(t)
	m := w.addMachine("vps")
	m.Target = "me@vps"
	w.save()
	_, err := runHarloSSH(w.hcMachine("vps"), []string{"version"}, false)
	if f := failureOf(t, err); f.Kind != notInstalled {
		t.Errorf("empty: %v", f)
	}
	m.SSHDown = true
	w.save()
	_, err = runHarloSSH(w.hcMachine("vps"), []string{"version"}, false)
	if f := failureOf(t, err); f.Kind != notReachable || !strings.Contains(f.Error(), "Connection refused") {
		t.Errorf("down: %v", f)
	}
}

func TestHarloRunForAnotherMachineIsToldItIsShownElsewhere(t *testing.T) {
	for _, overPlainSSH := range []bool{false, true} {
		w := newWorld(t)
		m := w.addMachine("vps")
		installHarlo(t, m.Home, "#!/bin/sh\nprintf %s \"$HARLO_ELSEWHERE\"\n")
		var res remoteResult
		var err error
		if overPlainSSH {
			res, err = runHarloSSH(w.hcMachine("vps"), []string{"version"}, false)
		} else {
			res, err = runHarlo(w.hcMachine("vps"), []string{"version"}, time.Minute)
		}
		if err != nil || string(res.Stdout) != "1" {
			t.Errorf("ssh %v: %q %v", overPlainSSH, res.Stdout, err)
		}
	}
}

type heard chan string

func (h heard) Write(b []byte) (int, error) {
	h <- string(b)
	return len(b), nil
}

func TestAPromptWithoutNewlineIsShownWhileTheProgramWaits(t *testing.T) {
	cmd := exec.Command("sh", "-c", `[ -t 2 ] || exit 9; printf 'open https://x.test ' >&2; read answer`)
	input, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	said, ended := make(heard, 8), make(chan error, 1)
	go func() { ended <- runShowing(cmd, said, nil) }()
	select {
	case text := <-said:
		if text != "open https://x.test " {
			t.Errorf("shown %q", text)
		}
	case err := <-ended:
		t.Fatalf("ended without showing it: %v", err)
	case <-time.After(10 * time.Second):
		t.Error("held back")
	}
	input.Close()
	<-ended
}

func TestACauseThatArrivesAsJSONIsShownAsWords(t *testing.T) {
	for message, says := range map[string]string{
		`{"error":{"kind":"no_holder","message":"no holder answers"}}`: "no holder answers",
		`remote: {"error":{"kind":"x","message":"disk on fire"}}`:      "remote: disk on fire",
		`{"error":{"kind":"x","message":"{\"message\":\"deep\"}"}}`:    "deep",
		`{"weird":{"thing":1}}`: "the connection to vps failed",
		`{"error":{"kind":"x"`:  "the connection to vps failed",
	} {
		w := newWorld(t)
		m := w.addMachine("vps")
		m.ErrKind, m.ErrMessage = "surprise", message
		w.save()
		_, err := runHarlo(w.hcMachine("vps"), []string{"version"}, time.Minute)
		if f := failureOf(t, err); !strings.HasPrefix(f.Cause, says) || strings.Contains(f.Cause, `{`) {
			t.Errorf("%q: %q, want %q", message, f.Cause, says)
		}
	}
}
