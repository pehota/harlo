package main

import (
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"testing"
	"time"
)

func put(t *testing.T, path, content string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(content), 0o755); err != nil {
		t.Fatal(err)
	}
}

func read(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func fakeCheckout(t *testing.T, root string) {
	t.Helper()
	put(t, root+"/skills/delegate/SKILL.md", "skill")
	put(t, root+"/skills/delegate/hc-session.sh", `echo "${HARLO_LEADS_SESSION:-leads}"`+"\n")
	put(t, root+"/skills/ticket/SKILL.md", "skill")
	put(t, root+"/agents/lead.md", "lead")
	put(t, root+"/hooks/env-guard.sh", "#!/bin/bash\n# harlo-hook: PreToolUse Bash\n")
	put(t, root+"/hooks/test-env-guard.sh", "#!/bin/bash\n")
	put(t, root+"/cli/harlo", "binary")
	put(t, root+"/.gitconfig", "")
}

// scratch is a fake checkout and HOME; PATH holds only stubs (and the real git), so no test
// can reach the real hc, claude, gh or curl.
func scratch(t *testing.T) machine {
	t.Helper()
	gitPath, err := exec.LookPath("git")
	if err != nil {
		t.Skip("git is not installed")
	}
	tmp, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	wait, pause := settleWait, settlePause
	settleWait, settlePause = 100*time.Millisecond, 10*time.Millisecond
	t.Cleanup(func() { settleWait, settlePause = wait, pause })
	m := machine{Home: tmp + "/home", Root: tmp + "/harlo", In: strings.NewReader(""), Log: io.Discard}
	fakeCheckout(t, m.Root)
	bin := tmp + "/bin"
	for name, body := range map[string]string{
		"hc":     "echo 'hc " + hcPin + "'",
		"claude": `echo '{"loggedIn": true}'`,
		"gh":     "exit 0",
		"jq":     "exit 0",
		"go":     "exit 0",
		"curl":   "exit 22",
	} {
		put(t, bin+"/"+name, "#!/bin/sh\n"+body+"\n")
	}
	if err := os.Symlink(gitPath, bin+"/git"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(m.Home, 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", m.Home)
	for _, name := range []string{"XDG_STATE_HOME", "HARLO_LEADS_SESSION", "HARLO_MACHINES_SESSION", "HARLO_ELSEWHERE"} {
		t.Setenv(name, "")
	}
	t.Setenv("PATH", bin+":/bin")
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	if out, err := exec.Command("git", "init", "-q", m.Root).CombinedOutput(); err != nil {
		t.Fatal(string(out))
	}
	return m
}

// tree lists every file and link under dir with its content or target.
func tree(t *testing.T, dir string) string {
	t.Helper()
	var lines []string
	filepath.WalkDir(dir, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			t.Fatal(err)
		}
		switch {
		case d.Type()&fs.ModeSymlink != 0:
			to, _ := os.Readlink(p)
			lines = append(lines, p+" -> "+to)
		case d.IsDir():
			lines = append(lines, p+"/")
		default:
			info, _ := d.Info()
			lines = append(lines, p+" "+info.ModTime().String()+" "+read(t, p))
		}
		return nil
	})
	sort.Strings(lines)
	return strings.Join(lines, "\n")
}

func states(r report) map[string]string {
	out := map[string]string{}
	for _, it := range r.Items {
		out[it.Part+" "+it.Name] = it.State
	}
	return out
}

func wantState(t *testing.T, r report, key, state string) {
	t.Helper()
	if got := states(r)[key]; got != state {
		t.Errorf("%s: state %q, want %q (%+v)", key, got, state, r.Items)
	}
}

func TestInstallLinksEveryPartAndASecondRunChangesNothing(t *testing.T) {
	m := scratch(t)
	r := install(m, false)
	if !r.OK {
		t.Fatalf("first run failed: %+v", r.Items)
	}
	for dest, src := range map[string]string{
		"/.local/bin/harlo":           "/cli/harlo",
		"/.claude/skills/delegate":    "/skills/delegate",
		"/.claude/skills/ticket":      "/skills/ticket",
		"/.claude/agents/lead.md":     "/agents/lead.md",
		"/.claude/hooks/env-guard.sh": "/hooks/env-guard.sh",
	} {
		if got, _ := os.Readlink(m.Home + dest); got != m.Root+src {
			t.Errorf("%s -> %q, want %q", dest, got, m.Root+src)
		}
	}
	if _, err := os.Lstat(m.Home + "/.claude/hooks/test-env-guard.sh"); err == nil {
		t.Error("a hook's test was linked")
	}
	if s := read(t, m.Home+"/.claude/settings.json"); !strings.Contains(s, `"command": "bash \"$HOME/.claude/hooks/env-guard.sh\""`) || !strings.Contains(s, `"matcher": "Bash"`) {
		t.Errorf("settings.json: %s", s)
	}
	if out, _ := exec.Command("git", "-C", m.Root, "config", "--local", "--get-all", "include.path").Output(); string(out) != "../.gitconfig\n" {
		t.Errorf("include.path = %q", out)
	}
	before := tree(t, filepath.Dir(m.Home))
	second := install(m, false)
	for _, it := range second.Items {
		if it.State != "ok" {
			t.Errorf("second run: %+v", it)
		}
	}
	if after := tree(t, filepath.Dir(m.Home)); after != before {
		t.Errorf("second run wrote:\n%s\nwas:\n%s", after, before)
	}
}

func TestCheckWritesNothingAndNamesWhatDiffers(t *testing.T) {
	m := scratch(t)
	before := tree(t, filepath.Dir(m.Home))
	r := install(m, true)
	if r.OK {
		t.Error("check of an empty HOME is ok")
	}
	wantState(t, r, "skill delegate", "missing")
	wantState(t, r, "settings env-guard.sh", "missing")
	wantState(t, r, "git hooks include.path", "missing")
	if after := tree(t, filepath.Dir(m.Home)); after != before {
		t.Errorf("check wrote:\n%s", after)
	}
	install(m, false)
	if r := install(m, true); !r.OK {
		t.Errorf("check after install: %+v", r.Items)
	}
}

func TestBlockedPlanChangesNothingAndNamesEveryBlocker(t *testing.T) {
	m := scratch(t)
	put(t, m.Home+"/.claude/agents/lead.md", "mine")
	put(t, m.Home+"/elsewhere/ticket/SKILL.md", "mine")
	put(t, m.Home+"/.claude/settings.json", "{not json")
	put(t, m.Root+"/hooks/other.sh", "#!/bin/bash\n")
	if err := os.MkdirAll(m.Home+"/.claude/skills", 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(m.Home+"/elsewhere/ticket", m.Home+"/.claude/skills/ticket"); err != nil {
		t.Fatal(err)
	}
	before := tree(t, filepath.Dir(m.Home))
	r := install(m, false)
	if r.OK {
		t.Error("blocked install is ok")
	}
	for _, key := range []string{"agent lead.md", "skill ticket", "settings settings.json", "hook other.sh"} {
		wantState(t, r, key, "blocked")
	}
	if after := tree(t, filepath.Dir(m.Home)); after != before {
		t.Errorf("blocked install wrote:\n%s", after)
	}
}

func TestLinkOwnership(t *testing.T) {
	for name, c := range map[string]struct {
		target func(t *testing.T, tmp string) string
		want   string
	}{
		"into another checkout": {func(t *testing.T, tmp string) string {
			fakeCheckout(t, tmp+"/old")
			return tmp + "/old/skills/delegate"
		}, "changed"},
		"broken, into a checkout": {func(t *testing.T, tmp string) string {
			fakeCheckout(t, tmp+"/old")
			return tmp + "/old/skills/gone"
		}, "changed"},
		"checkout gone, harlo's path":      {func(_ *testing.T, tmp string) string { return tmp + "/x/harlo/skills/delegate" }, "changed"},
		"checkout gone, other folder name": {func(_ *testing.T, tmp string) string { return tmp + "/x/mine/skills/delegate" }, "blocked"},
		"checkout gone, other part":        {func(_ *testing.T, tmp string) string { return tmp + "/x/harlo/skills/ticket" }, "blocked"},
		"a harlo folder that is no checkout": {func(t *testing.T, tmp string) string {
			put(t, tmp+"/x/harlo/README.md", "")
			return tmp + "/x/harlo/skills/delegate"
		}, "blocked"},
	} {
		t.Run(name, func(t *testing.T) {
			m := scratch(t)
			target := c.target(t, filepath.Dir(m.Home))
			dest := m.Home + "/.claude/skills/delegate"
			os.MkdirAll(filepath.Dir(dest), 0o755)
			if err := os.Symlink(target, dest); err != nil {
				t.Fatal(err)
			}
			r := install(m, false)
			wantState(t, r, "skill delegate", c.want)
			want := target
			if c.want == "changed" {
				want = m.Root + "/skills/delegate"
			}
			if got, _ := os.Readlink(dest); got != want {
				t.Errorf("link -> %q, want %q", got, want)
			}
		})
	}
}

func TestSymlinkedSettingsAreWrittenThroughWithModeAndBackup(t *testing.T) {
	m := scratch(t)
	real := m.Home + "/dotfiles/settings.json"
	put(t, real, "{\"model\": \"opus\"}\n")
	os.Chmod(real, 0o640)
	link := m.Home + "/.claude/settings.json"
	os.MkdirAll(filepath.Dir(link), 0o755)
	if err := os.Symlink(real, link); err != nil {
		t.Fatal(err)
	}
	install(m, false)
	if got, _ := os.Readlink(link); got != real {
		t.Errorf("settings.json is no longer the link: %q", got)
	}
	if info, _ := os.Stat(real); info.Mode().Perm() != 0o640 {
		t.Errorf("mode %v", info.Mode())
	}
	if !strings.Contains(read(t, real), "env-guard.sh") {
		t.Error("target not written")
	}
	backups, _ := filepath.Glob(link + ".harlo-backup-*")
	if len(backups) != 1 || read(t, backups[0]) != "{\"model\": \"opus\"}\n" {
		t.Errorf("backups %v", backups)
	}
}

func TestASettingsChangeWhileInstallRunsIsKept(t *testing.T) {
	for name, before := range map[string]string{"changed": "{\"model\": \"opus\"}\n", "created": ""} {
		t.Run(name, func(t *testing.T) {
			m := scratch(t)
			settings := m.Home + "/.claude/settings.json"
			os.MkdirAll(filepath.Dir(settings), 0o755)
			if before != "" {
				put(t, settings, before)
			}
			// gh is checked after settings.json is read and before it is written.
			put(t, filepath.Dir(m.Home)+"/bin/gh", "#!/bin/sh\necho '{\"added\": 1}' >\"$HOME/.claude/settings.json\"\n")
			if r := install(m, false); r.OK || len(r.errs) != 1 {
				t.Errorf("ok %v, errors %v", r.OK, r.errs)
			}
			if got := read(t, settings); got != "{\"added\": 1}\n" {
				t.Errorf("settings.json is %q", got)
			}
			r := install(m, false)
			if got := read(t, settings); !r.OK || !strings.Contains(got, "added") || !strings.Contains(got, "env-guard.sh") {
				t.Errorf("second run: errors %v, settings.json %q", r.errs, got)
			}
		})
	}
}

func TestUnexpectedSettingsShapeBlocks(t *testing.T) {
	for _, content := range []string{`[]`, `{"hooks": []}`, `{"hooks": {"Stop": {}}}`, `{"hooks": {"Stop": [{"hooks": "x"}]}}`, ``} {
		m := scratch(t)
		put(t, m.Home+"/.claude/settings.json", content)
		r := install(m, false)
		wantState(t, r, "settings settings.json", "blocked")
		if got := read(t, m.Home+"/.claude/settings.json"); got != content {
			t.Errorf("%q became %q", content, got)
		}
	}
}

func TestHookHeader(t *testing.T) {
	for body, want := range map[string]*hookAt{
		"#!/bin/bash\n# harlo-hook: PreToolUse Bash\n":        {"PreToolUse", "Bash"},
		"# harlo-hook: PreToolUse Edit|Write\n":               {"PreToolUse", "Edit|Write"},
		"# harlo-hook: Stop\n":                                {"Stop", ""},
		"#!/bin/bash\n":                                       nil,
		"# harlo-hook:\n":                                     nil,
		"# harlo-hook: PreToolUse Bash and more\n":            nil,
		"# harlo-hook PreToolUse\n":                           nil,
		"# harlo-hook: Stop\n# harlo-hook: PreToolUse Bash\n": nil,
	} {
		got, err := hookHeader(body)
		if want == nil && err == nil {
			t.Errorf("%q: accepted as %+v", body, got)
		}
		if want != nil && (err != nil || got != *want) {
			t.Errorf("%q: %+v %v, want %+v", body, got, err, *want)
		}
	}
}

func merged(t *testing.T, in string) (string, string) {
	t.Helper()
	doc, err := parseJSON([]byte(in))
	if err != nil {
		t.Fatal(err)
	}
	states, err := mergeHooks(doc, "/h", []hook{{"env-guard.sh", hookAt{"PreToolUse", "Bash"}}})
	if err != nil {
		t.Fatal(err)
	}
	return string(formatJSON(doc, []byte(in))), states["env-guard.sh"]
}

const ours = `"command": "bash \"$HOME/.claude/hooks/env-guard.sh\""`

func TestMergeKeepsKeysOrderAndValues(t *testing.T) {
	in := `{
  "zeta": 12345678901234567890,
  "alpha": "a & <b>",
  "hooks": {
    "Stop": [],
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "mine.sh"
          }
        ]
      }
    ]
  },
  "beta": 1.50
}
`
	out, state := merged(t, in)
	want := strings.Replace(in, `            "command": "mine.sh"
          }
        ]
      }
`, `            "command": "mine.sh"
          }
        ]
      },
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            `+ours+`
          }
        ]
      }
`, 1)
	if state != "missing" || out != want {
		t.Errorf("state %q\n%s\nwant\n%s", state, out, want)
	}
}

func TestMergeLeavesARightEntryInASharedGroup(t *testing.T) {
	for _, command := range []string{
		`bash \"$HOME/.claude/hooks/env-guard.sh\"`,
		`~/.claude/hooks/env-guard.sh`,
		`bash /h/.claude/hooks/env-guard.sh`,
		`/bin/bash '/h/.claude/hooks/env-guard.sh'`,
	} {
		in := `{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"command":"mine.sh"},{"command":"` + command + `"}]}]}}`
		if _, state := merged(t, in); state != "ok" {
			t.Errorf("%s: state %q", command, state)
		}
	}
}

func TestMergeMovesOnlyHarlosEntry(t *testing.T) {
	in := `{"hooks":{"PreToolUse":[{"matcher":"Edit","hooks":[{"command":"mine.sh"},{"command":"~/.claude/hooks/env-guard.sh","timeout":5}]}],"Stop":[{"hooks":[{"command":"~/.claude/hooks/env-guard.sh"}]}],"PostToolUse":[{"matcher":"x","hooks":[]}]}}`
	out, state := merged(t, in)
	doc, err := parseJSON([]byte(out))
	if err != nil {
		t.Fatal(err)
	}
	got := strings.Join(strings.Fields(string(formatJSON(doc, nil))), "")
	want := `{"hooks":{"PreToolUse":[{"matcher":"Edit","hooks":[{"command":"mine.sh"}]},{"matcher":"Bash","hooks":[{"command":"~/.claude/hooks/env-guard.sh","timeout":5}]}],"Stop":[],"PostToolUse":[{"matcher":"x","hooks":[]}]}}`
	if state != "different" || got != want {
		t.Errorf("state %q\n%s\nwant\n%s", state, got, want)
	}
}

func TestHcVersion(t *testing.T) {
	for _, c := range []struct{ out, want string }{
		{"hc 0.1.23\n", "ok"},
		{"hc 0.1.9\n", "older"},
		{"hc 0.1.24\n", "newer"},
		{"hc 0.2.0\n", "newer"},
		{"hc 1.0.0\n", "newer"},
		{"hc 0.0.99\n", "older"},
		{"hc 0.1.23-dev\n", "unreadable"},
		{"garbage\n", "unreadable"},
		{"", "unreadable"},
	} {
		if got := compareHc(c.out, "0.1.23"); got != c.want {
			t.Errorf("%q: %q, want %q", c.out, got, c.want)
		}
	}
	if got := compareHc("hc 0.1.9", "0.1.10"); got != "older" {
		t.Errorf("0.1.9 against 0.1.10: %q", got)
	}
}

// installer makes the curl stub serve an installer script that writes an hc of the given version.
func installer(t *testing.T, m machine, version string) {
	t.Helper()
	bin := filepath.Dir(m.Home) + "/bin"
	put(t, bin+"/curl", `#!/bin/sh
cat <<'END'
mkdir -p "$HC_INSTALL_DIR"
printf '#!/bin/sh\necho "hc `+version+`"\n' >"$HC_INSTALL_DIR/hc"
chmod +x "$HC_INSTALL_DIR/hc"
echo "asked for $HC_VERSION"
END
`)
	t.Setenv("PATH", bin+":/bin:/usr/bin")
}

// noHc takes the hc stub away.
func noHc(t *testing.T, m machine) {
	t.Helper()
	if err := os.Remove(filepath.Dir(m.Home) + "/bin/hc"); err != nil {
		t.Fatal(err)
	}
}

func TestMissingHcIsInstalledAtThePin(t *testing.T) {
	m := scratch(t)
	noHc(t, m)
	installer(t, m, hcPin)
	var log strings.Builder
	m.Log = &log
	r := install(m, false)
	if !r.OK {
		t.Fatalf("%+v", r.Items)
	}
	wantState(t, r, "hc hc", "changed")
	if !strings.Contains(log.String(), "asked for "+hcPin) {
		t.Errorf("installer output %q", log.String())
	}
}

func TestAnInstallerThatGivesNotThePinFailsAfterHarlosParts(t *testing.T) {
	for _, served := range []string{"9.9.9", ""} {
		m := scratch(t)
		noHc(t, m)
		if served != "" {
			installer(t, m, served)
		}
		r := install(m, false)
		if r.OK {
			t.Errorf("served %q: ok", served)
		}
		wantState(t, r, "hc hc", "missing")
		wantState(t, r, "skill delegate", "changed")
	}
}

func TestOlderHc(t *testing.T) {
	for name, c := range map[string]struct {
		inLocalBin bool
		ask        bool
		answer     string
		want       string
	}{
		"confirmed":           {true, true, "y\n", "changed"},
		"declined":            {true, true, "\n", "different"},
		"no terminal":         {true, false, "y\n", "different"},
		"installed elsewhere": {false, true, "y\n", "changed"},
	} {
		t.Run(name, func(t *testing.T) {
			m := scratch(t)
			installer(t, m, hcPin)
			old := "#!/bin/sh\necho 'hc 0.1.9'\n"
			if c.inLocalBin {
				noHc(t, m)
				put(t, m.Home+"/.local/bin/hc", old)
			} else {
				put(t, filepath.Dir(m.Home)+"/bin/hc", old)
			}
			m.Ask, m.In = c.ask, strings.NewReader(c.answer)
			r := install(m, false)
			if !r.OK {
				t.Errorf("install must exit 0: %+v", r.Items)
			}
			wantState(t, r, "hc hc", c.want)
			if check := install(m, true); check.OK != (c.want == "changed") {
				t.Errorf("check ok = %v", check.OK)
			}
		})
	}
}

func TestNewerHcOnlyWarns(t *testing.T) {
	m := scratch(t)
	put(t, filepath.Dir(m.Home)+"/bin/hc", "#!/bin/sh\necho 'hc 9.0.0'\n")
	install(m, false)
	r := install(m, true)
	wantState(t, r, "hc hc", "newer")
	if !r.OK {
		t.Errorf("a newer hc fails the check: %+v", r.Items)
	}
}

func TestMissingToolsAndLoginsAreOnlyReported(t *testing.T) {
	m := scratch(t)
	bin := filepath.Dir(m.Home) + "/bin"
	os.Remove(bin + "/jq")
	put(t, bin+"/gh", "#!/bin/sh\nexit 1\n")
	put(t, bin+"/claude", "#!/bin/sh\necho '{\"loggedIn\": false}'\nexit 1\n")
	t.Setenv("PATH", bin+":/bin")
	r := install(m, false)
	if !r.OK {
		t.Errorf("install fails on missing tools: %+v", r.Items)
	}
	for _, key := range []string{"tool jq", "login gh", "login claude"} {
		wantState(t, r, key, "missing")
	}
	for _, it := range r.Items {
		if it.State == "missing" && it.Fix == "" {
			t.Errorf("no fix: %+v", it)
		}
	}
	if install(m, true).OK {
		t.Error("check is ok with jq missing")
	}
}
