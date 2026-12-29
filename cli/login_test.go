package main

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"testing"
)

const fakeClaude = `#!/bin/sh
case "$1 $2" in
"auth status") cat "$HOME/claude.json" 2>/dev/null || { echo '{"loggedIn":false}'; exit 1; } ;;
"auth login") echo code-1234; echo '{"loggedIn":true,"email":"secret@example.com"}' > "$HOME/claude.json" ;;
esac
`

const fakeGh = `#!/bin/sh
case "$1 $2" in
"auth status") [ -f "$HOME/gh-in" ] && { echo "secret@example.com"; exit 0; }; exit 1 ;;
"auth login") : > "$HOME/gh-in" ;;
esac
`

// logins gives a machine claude and gh in the given login states.
func logins(t *testing.T, home, claude string, gh bool) {
	t.Helper()
	writeExe(t, filepath.Join(home, ".local", "bin", "claude"), fakeClaude)
	writeExe(t, filepath.Join(home, ".local", "bin", "gh"), fakeGh)
	if claude != "" {
		writeExe(t, filepath.Join(home, "claude.json"), claude)
	}
	if gh {
		writeExe(t, filepath.Join(home, "gh-in"), "")
	}
}

func TestLoginOpensOnlyWhatIsNeeded(t *testing.T) {
	const in = `{"loggedIn":true}`
	for _, c := range []struct {
		name, state, claude   string
		gh                    bool
		ssh, claudeOpen, open bool
	}{
		{name: "all in", state: "connected", claude: in, gh: true},
		{name: "claude out", state: "connected", gh: true, claudeOpen: true},
		{name: "claude past its date", state: "connected", claude: `{"loggedIn":true,"loginExpiresAt":"2001-01-01T00:00:00Z"}`, gh: true, claudeOpen: true},
		{name: "gh out", state: "connected", claude: in, open: true},
		{name: "needs login", state: "needs_login", claude: in, gh: true, ssh: true},
		{name: "unreachable, both out", state: "unreachable", ssh: true, claudeOpen: true, open: true},
	} {
		t.Run(c.name, func(t *testing.T) {
			w := newWorld(t)
			m := w.addMachine("vps")
			m.State = c.state
			w.save()
			logins(t, m.Home, c.claude, c.gh)
			var s session
			code := machineLogin(s.io(true, ""), "vps")
			log := w.log()
			opened := [3]bool{
				strings.Contains(log, "hc machine login -- vps"),
				strings.Contains(log, "--name harlo-login-claude"),
				strings.Contains(log, "--name harlo-login-github"),
			}
			if code != 0 || opened != [3]bool{c.ssh, c.claudeOpen, c.open} {
				t.Fatalf("code %d opened %v: %s %s\n%s", code, opened, s.out.String(), s.err.String(), log)
			}
			w.load()
			if len(w.Terminals) != 0 {
				t.Errorf("terminals left: %v", w.Terminals)
			}
			said := s.out.String() + s.err.String()
			if strings.Contains(said, "secret@") || strings.Contains(said, "code-1234") {
				t.Errorf("printed: %q", said)
			}
		})
	}
}

func TestLoginWithoutATerminalOpensNothing(t *testing.T) {
	for _, state := range []string{"connected", "needs_login", "unreachable"} {
		w := newWorld(t)
		m := w.addMachine("vps")
		m.State = state
		w.save()
		logins(t, m.Home, "", false)
		var s session
		code := machineLogin(s.io(false, ""), "vps")
		var got loginReport
		if err := json.Unmarshal([]byte(s.out.String()), &got); err != nil {
			t.Fatal(err, s.out.String())
		}
		if code != 1 || got.OK || strings.Contains(w.log(), "hc run") || strings.Contains(w.log(), "hc machine login") {
			t.Errorf("%s: %d %+v", state, code, got)
		}
		if state == "connected" && (got.Claude != loggedOut || got.GitHub != loggedOut) {
			t.Errorf("%+v", got)
		}
	}
}

func TestLoginNamesAToolThatIsNotThere(t *testing.T) {
	w := newWorld(t)
	w.addMachine("vps")
	var s session
	code := machineLogin(s.io(true, ""), "vps")
	said := s.out.String() + s.err.String()
	if code != 1 || !strings.Contains(said, "claude is not installed") || !strings.Contains(said, "gh is not installed") || strings.Contains(w.log(), "hc run") {
		t.Errorf("%d %q", code, said)
	}
}

func TestLoginRemovesAStaleLoginTerminal(t *testing.T) {
	w := newWorld(t)
	m := w.addMachine("vps")
	logins(t, m.Home, "", true)
	w.Terminals = map[string][]string{"vps/harlo-login-claude": {"true"}}
	w.save()
	var s session
	if code := machineLogin(s.io(true, ""), "vps"); code != 0 {
		t.Fatal(code, s.err.String())
	}
	w.load()
	if len(w.Terminals) != 0 {
		t.Errorf("left: %v", w.Terminals)
	}
}
