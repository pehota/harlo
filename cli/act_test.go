package main

// The commands that act on a task, here and on a machine of the fake world. harlo is the test binary on
// both sides and the scripts of skills/delegate are stubs that record how they were called.

import (
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
)

// stubScript records its arguments and environment in $HOME and ends as the files there say.
const stubScript = `#!/bin/bash
me=$(basename "$0")
ensure_watcher() { echo watcher >>"$HOME/watcher"; }
[ "${BASH_SOURCE[0]}" = "$0" ] || return 0
echo run >>"$HOME/$me.runs"
printf '%s\0' "$@" >"$HOME/$me.args"
printf 'elsewhere=%s prompt=%s ssh=%s\n' "${HARLO_ELSEWHERE-}" "${GIT_TERMINAL_PROMPT-}" "${GIT_SSH_COMMAND-}" >"$HOME/$me.env"
[ ! -f "$HOME/$me.out" ] || cat "$HOME/$me.out"
[ ! -f "$HOME/$me.err" ] || cat "$HOME/$me.err" >&2
[ ! -f "$HOME/$me.kill" ] || kill -KILL $$
exit "$(cat "$HOME/$me.exit" 2>/dev/null || echo 0)"
`

type actWorld struct {
	*world
	t      *testing.T
	skills string
	self   string
	vps    *fakeMachine
}

// newActWorld is this machine and one other, vps, both with harlo and logged in.
func newActWorld(t *testing.T) actWorld {
	t.Helper()
	quickly(t)
	w := newWorld(t)
	self, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	skills := filepath.Join(w.dir, "skills")
	real, _ := filepath.Abs("../skills/delegate")
	scripts, _ := filepath.Glob(filepath.Join(real, "*.sh"))
	if err := os.MkdirAll(skills, 0o755); err != nil {
		t.Fatal(err)
	}
	for _, script := range scripts {
		if err := os.Symlink(script, filepath.Join(skills, filepath.Base(script))); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"request.sh", "land.sh", "pr.sh", "drop.sh", "launch-checks.sh"} {
		path := filepath.Join(skills, name)
		os.Remove(path)
		writeExe(t, path, stubScript)
	}
	for _, name := range []string{"DELEGATIONS_DIR", "INTAKE_DIR", "HARLO_LEADS_SESSION", "HARLO_ELSEWHERE", "GIT_SSH_COMMAND", "GIT_SSH", "GIT_TERMINAL_PROMPT"} {
		t.Setenv(name, "")
	}
	t.Setenv("HARLO_TEST_SKILLS", skills)
	// What the test process runs itself must find the stubs too, never the real scripts.
	real = skillsDirOverride
	skillsDirOverride = skills
	t.Cleanup(func() { skillsDirOverride = real })
	a := actWorld{world: w, t: t, skills: skills, self: self}
	a.vps = w.addMachine("vps")
	installHarlo(t, a.vps.Home, "#!/bin/sh\nHARLO_AS_CLI=1 HARLO_TEST_SKILLS="+shellWords([]string{skills})+" exec "+shellWords([]string{self})+" \"$@\"\n")
	a.logins(a.vps.Home, filepath.Join(a.vps.Home, ".local", "bin"), true, true)
	a.logins(w.Home, filepath.Join(w.dir, "bin"), true, true)
	return a
}

// logins puts a claude and a gh into bin that report these logins.
func (a actWorld) logins(home, bin string, claude, github bool) {
	writeExe(a.t, filepath.Join(bin, "claude"), "#!/bin/sh\necho '{\"loggedIn\":"+strconv.FormatBool(claude)+",\"email\":\"someone@example.com\"}'\n")
	code := "0"
	if !github {
		code = "1"
	}
	writeExe(a.t, filepath.Join(bin, "gh"), "#!/bin/sh\nexit "+code+"\n")
}

// harlo runs one command line of this machine, piped.
func (a actWorld) harlo(args ...string) ran {
	a.t.Helper()
	cmd := exec.Command(a.self, args...)
	cmd.Env = append(os.Environ(), "HARLO_AS_CLI=1")
	cmd.Dir = a.Home
	var out, errOut strings.Builder
	cmd.Stdout, cmd.Stderr = &out, &errOut
	cmd.Run()
	return ran{cmd.ProcessState.ExitCode(), out.String(), errOut.String()}
}

// put writes a file below a home.
func put2(t *testing.T, path, content string) {
	t.Helper()
	os.MkdirAll(filepath.Dir(path), 0o755)
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

func contents(path string) string {
	b, _ := os.ReadFile(path)
	return string(b)
}

// argsOf is the arguments of the last run of a stub in home.
func argsOf(home, script string) []string {
	s := contents(filepath.Join(home, script+".args"))
	if s == "" {
		return nil
	}
	return strings.Split(strings.TrimSuffix(s, "\x00"), "\x00")
}

func runs(home, script string) int {
	return strings.Count(contents(filepath.Join(home, script+".runs")), "run")
}

func wantArgs(t *testing.T, home, script string, want ...string) {
	t.Helper()
	if got := argsOf(home, script); strings.Join(got, "\x1f") != strings.Join(want, "\x1f") {
		t.Errorf("%s ran with %q, want %q", script, got, want)
	}
}

const nasty = "- fix \"this\" and 'that'\nfor $HOME `id` \\n; rm -rf x"

func TestNewAnswerAndRetryHereAndThereCarryTheTextUnchanged(t *testing.T) {
	a := newActWorld(t)
	for _, home := range []string{a.Home, a.vps.Home} {
		put2(t, home+"/request.sh.out", "/q/20260101-000000-1.md\n")
		os.MkdirAll(home+"/code/my app", 0o755)
	}
	for _, home := range []string{a.Home, a.vps.Home} {
		putTask(t, home, "b-1", "paused", "intake question")
	}
	for _, there := range []bool{false, true} {
		home, machine := a.Home, []string{}
		if there {
			home, machine = a.vps.Home, []string{"--machine", "vps"}
		}
		run := func(args ...string) ran { return a.harlo(append(machine, args...)...) }

		r := run("task", "new", "--repo", "~/code/my app", "--", nasty)
		wants(t, r, 0, `{"request":"/q/20260101-000000-1.md"}`)
		wantArgs(t, home, "request.sh", nasty, "--repo", home+"/code/my app", "--source", "harlo")
		wants(t, run("task", "new", "plain words"), 0)
		wantArgs(t, home, "request.sh", "plain words", "--source", "harlo")
		wants(t, run("task", "answer", "b-1", "--", nasty), 0, "20260101-000000-1.md")
		wantArgs(t, home, "request.sh", nasty, "--id", "b-1", "--answer", "--source", "harlo")
		wants(t, run("task", "retry", "b-1"), 0)
		wantArgs(t, home, "request.sh", "-", "--id", "b-1", "--source", "harlo")
		if env := contents(home + "/request.sh.env"); !strings.HasPrefix(env, "elsewhere= ") {
			t.Errorf("what harlo starts believes it was asked from elsewhere: %s", env)
		}
	}
	if namesHc.MatchString(a.harlo("task", "new", "x", "--machine", "vps").said()) {
		t.Error("names what is hidden")
	}
}

func TestNewRefusals(t *testing.T) {
	a := newActWorld(t)
	for _, args := range [][]string{{"task", "new"}, {"task", "new", "-fix it"}, {"task", "new", "a", "b"}, {"task", "answer", "b-1"}, {"task", "retry"}, {"task", "new", "x", "--repo"}} {
		if r := a.harlo(args...); r.code != 2 {
			t.Errorf("%q: %d %s", args, r.code, r.said())
		}
	}
	for _, machine := range [][]string{nil, {"--machine", "vps"}} {
		run := func(args ...string) ran { return a.harlo(append(machine, args...)...) }
		wants(t, run("task", "new", "  \n "), 1, "empty")
		wants(t, run("task", "answer", "../x", "y"), 1, "not a task id")
		wants(t, run("task", "retry", "a/b"), 1, "not a task id")
		wants(t, run("task", "new", "x", "--repo", "/nowhere/at/all"), 1, "/nowhere/at/all")
	}
	wants(t, a.harlo("task", "new", "x", "--repo", "rel/path", "--machine", "vps"), 1, "full path")
	if runs(a.Home, "request.sh")+runs(a.vps.Home, "request.sh") != 0 {
		t.Error("something was sent")
	}
}

func TestAScriptsRefusalIsOneAndItsCauseShows(t *testing.T) {
	a := newActWorld(t)
	for _, home := range []string{a.Home, a.vps.Home} {
		put2(t, home+"/request.sh.err", "request: task b-1 is not paused\n")
		put2(t, home+"/request.sh.exit", "2")
	}
	wants(t, a.harlo("task", "retry", "b-1"), 1, "not paused")
	wants(t, a.harlo("task", "retry", "b-1", "--machine", "vps"), 1, "vps: request: task b-1 is not paused")
}

func TestAWarningOfAWrittenRequestShows(t *testing.T) {
	a := newActWorld(t)
	put2(t, a.Home+"/request.sh.out", "/q/1.md\n")
	put2(t, a.Home+"/request.sh.err", "request: the watcher is not live\n")
	r := a.harlo("task", "new", "x")
	wants(t, r, 0, "the watcher is not live")
	if strings.TrimSpace(r.out) != `{"request":"/q/1.md"}` {
		t.Errorf("stdout: %q", r.out)
	}
}

func TestNewMayHaveBeenSentOrNothingWas(t *testing.T) {
	a := newActWorld(t)
	for _, c := range []struct {
		name   string
		break_ func(m *fakeMachine)
		code   int
		says   string
	}{
		{"line lost", func(m *fakeMachine) { m.ErrKind, m.ErrMessage = "unavailable", "lost the line to vps during the call" }, 4, "may have been sent, check harlo task ls --machine vps"},
		{"timed out", func(m *fakeMachine) { m.Exec = "timed_out" }, 4, "may have been sent, check harlo task ls --machine vps"},
		{"signal", func(m *fakeMachine) { m.Exec = "signal" }, 4, "may have been sent"},
		{"unreachable", func(m *fakeMachine) { m.ErrKind, m.ErrMessage = "unreachable", "vps is unreachable" }, 3, "nothing was sent"},
		{"login", func(m *fakeMachine) { m.ErrKind, m.ErrMessage = "needs_login", "vps needs a login" }, 3, "nothing was sent"},
	} {
		*a.vps = fakeMachine{ID: a.vps.ID, Name: "vps", State: "connected", Target: "vps", Home: a.vps.Home}
		c.break_(a.vps)
		a.save()
		for _, args := range [][]string{{"task", "new", "x"}, {"task", "answer", "b-1", "y"}, {"task", "retry", "b-1"}} {
			r := a.harlo(append(args, "--machine", "vps")...)
			wants(t, r, c.code, c.says)
			if namesHc.MatchString(r.said()) {
				t.Errorf("%s names what is hidden: %q", c.name, r.said())
			}
		}
	}
	wants(t, a.harlo("task", "new", "x", "--machine", "nobody"), 3, "nobody")
}

func TestARequestScriptThatWasKilledMayHaveWritten(t *testing.T) {
	a := newActWorld(t)
	for _, home := range []string{a.Home, a.vps.Home} {
		put2(t, home+"/request.sh.kill", "")
	}
	wants(t, a.harlo("task", "new", "x"), 4, "may have been sent, check harlo task ls")
	wants(t, a.harlo("task", "new", "x", "--machine", "vps"), 4, "may have been sent, check harlo task ls --machine vps")
}

func TestOtherFailuresOfANewTaskThere(t *testing.T) {
	a := newActWorld(t)
	m := a.addMachine("bare")
	wants(t, a.harlo("task", "new", "x", "--machine", "bare"), 5, "not installed")
	installHarlo(t, m.Home, "#!/bin/sh\nexit 2\n")
	wants(t, a.harlo("task", "new", "x", "--machine", "bare"), 5, "harlo update --machine bare")
}

func TestNewIsRefusedWhileClaudeCannotWork(t *testing.T) {
	a := newActWorld(t)
	bin, thereBin := a.dir+"/bin", a.vps.Home+"/.local/bin"
	a.logins(a.Home, bin, false, true)
	a.logins(a.vps.Home, thereBin, false, true)
	r := a.harlo("task", "new", "x")
	wants(t, r, 1, "Claude is logged out", "claude auth login")
	there := a.harlo("task", "new", "x", "--machine", "vps")
	wants(t, there, 1, "vps: Claude is logged out", "harlo machine login vps")
	if strings.Contains(r.said()+there.said(), "example.com") {
		t.Error("shows what the status said")
	}
	os.Remove(bin + "/claude")
	os.Remove(thereBin + "/claude")
	wants(t, a.harlo("task", "new", "x"), 1, "not installed", "harlo install --check")
	wants(t, a.harlo("task", "new", "x", "--machine", "vps"), 1, "not installed", "harlo install --check --machine vps")
	if runs(a.Home, "request.sh")+runs(a.vps.Home, "request.sh") != 0 {
		t.Error("something was sent")
	}
	// A check that gives no answer does not block; answer and retry have none.
	writeExe(t, bin+"/claude", "#!/bin/sh\nexit 1\n")
	wants(t, a.harlo("task", "new", "x"), 0)
	a.logins(a.Home, bin, false, false)
	wants(t, a.harlo("task", "retry", "b-1"), 0)
}

func TestSmallerActionsHereAndThere(t *testing.T) {
	a := newActWorld(t)
	for _, there := range []bool{false, true} {
		home, machine := a.Home, []string{}
		if there {
			home, machine = a.vps.Home, []string{"--machine", "vps"}
		}
		run := func(args ...string) ran { return a.harlo(append(machine, args...)...) }
		intake := home + "/.harlo/intake"
		put2(t, intake+"/20260101-000000-1.md", "Source: cli\n\na")
		put2(t, intake+"/failed/20260101-000000-2.md", "Error: no\nSource: cli\n\nb")
		put2(t, intake+"/failed/20260101-000000-3.md", "Error: no\nSource: cli\n\nc")

		wants(t, run("request", "rm", "20260101-000000-1.md"), 0, `{"request":"20260101-000000-1.md"}`)
		// A Request that failed after the user saw it pending is the only copy of their words.
		wants(t, run("request", "rm", "20260101-000000-2.md"), 1, "--failed")
		wants(t, run("request", "rm", "--failed", "20260101-000000-2.md"), 0, `{"request":"20260101-000000-2.md"}`)
		wants(t, run("request", "requeue", "20260101-000000-3.md"), 0, `{"request":"20260101-000000-3.md"}`)
		if left, _ := filepath.Glob(intake + "/failed/*.md"); len(left) != 0 {
			t.Errorf("left: %v", left)
		}
		if queued, _ := filepath.Glob(intake + "/*.md"); len(queued) != 1 || strings.Contains(contents(queued[0]), "Error:") {
			t.Errorf("queued: %v", queued)
		}
		if contents(home+"/watcher") == "" {
			t.Error("nothing would dispatch the re-queued Request")
		}
		wants(t, run("request", "rm", "20260101-000000-9.md"), 1)
		wants(t, run("request", "rm", "--failed", "20260101-000000-9.md"), 1, "gone")
		wants(t, run("request", "rm", "../x.md"), 1, "not a Request")
		wants(t, run("request", "requeue", "x"), 1, "not a Request")
	}
}

func TestIntakeRemoveTakesFinishedIntakesOnly(t *testing.T) {
	a := newActWorld(t)
	// The harlo of the other machine has the fake of this world, so both read one list.
	writeExe(t, a.vps.Home+"/.local/bin/hc", "#!/bin/sh\nFAKE_DIR="+shellWords([]string{a.dir})+" exec "+shellWords([]string{a.dir + "/bin/hc"})+" \"$@\"\n")
	failed := 1
	a.Listed = map[string][]fakeTerm{"leads": {
		{Address: "x/intake-b-1", Name: "intake-b-1", State: "finished", ExitCode: &failed, Labels: []string{"role=intake"}},
		{Address: "x/intake-b-2", Name: "intake-b-2", State: "live", Labels: []string{"role=intake"}},
	}}
	a.Terminals = map[string][]string{"x/intake-b-1": {"x"}}
	a.save()
	for _, machine := range [][]string{nil, {"--machine", "vps"}} {
		run := func(args ...string) ran { return a.harlo(append(machine, args...)...) }
		wants(t, run("intake", "rm", "b-2"), 1, "still running")
		wants(t, run("intake", "rm", "b-3"), 1, "no finished intake")
		wants(t, run("intake", "rm", "../b"), 1, "not a task id")
	}
	wants(t, a.harlo("intake", "rm", "b-1", "--machine", "vps"), 0, `{"intake":"b-1"}`)
	a.load()
	if a.Terminals["x/intake-b-1"] != nil || !strings.Contains(a.log(), "hc rm x/intake-b-1") {
		t.Errorf("not removed: %s", a.log())
	}
}

func TestLandAndPRHere(t *testing.T) {
	a := newActWorld(t)
	put2(t, a.Home+"/land.sh.out", "Landed build/b-1.\nNot pushed.\nPush with: git -C /r push\n")
	r := a.harlo("task", "land", "b-1")
	wants(t, r, 0, `"id":"b-1"`, "Push with: git -C /r push")
	wantArgs(t, a.Home, "land.sh", "b-1")
	wants(t, a.harlo("pr", "open", "b-1"), 0)
	wantArgs(t, a.Home, "pr.sh", "open", "b-1")
	if contents(a.Home+"/watcher") == "" {
		t.Error("nothing would publish the pull request")
	}
	wants(t, a.harlo("pr", "merge", "b-1"), 0)
	wantArgs(t, a.Home, "pr.sh", "merge", "b-1")
	for _, script := range []string{"land.sh", "pr.sh"} {
		put2(t, a.Home+"/"+script+".out", "the tree is dirty\n")
		put2(t, a.Home+"/"+script+".exit", "2")
	}
	wants(t, a.harlo("task", "land", "b-1"), 1, "the tree is dirty")
	wants(t, a.harlo("pr", "merge", "b-1"), 1, "the tree is dirty")
	put2(t, a.Home+"/land.sh.kill", "")
	wants(t, a.harlo("task", "land", "b-1"), 1, "failed")
	for _, args := range [][]string{{"task", "land"}, {"pr", "b-1"}, {"pr", "open"}, {"pr", "poll", "b-1"}} {
		if r := a.harlo(args...); r.code != 2 {
			t.Errorf("%q: %d %s", args, r.code, r.said())
		}
	}
	wants(t, a.harlo("task", "land", "a/b"), 1, "not a task id")
}

func TestPRIsRefusedWhileGitHubIsLoggedOut(t *testing.T) {
	a := newActWorld(t)
	a.logins(a.Home, a.dir+"/bin", true, false)
	a.logins(a.vps.Home, a.vps.Home+"/.local/bin", true, false)
	wants(t, a.harlo("pr", "open", "b-1"), 1, "GitHub is logged out", "gh auth login")
	wants(t, a.harlo("pr", "merge", "b-1", "--machine", "vps"), 1, "GitHub is logged out", "harlo machine login vps")
	if runs(a.Home, "pr.sh")+runs(a.vps.Home, "pr.sh") != 0 {
		t.Error("pr.sh ran")
	}
	wants(t, a.harlo("task", "land", "b-1"), 0)
}

func TestLandThereRunsInATerminalAndShowsHowToPush(t *testing.T) {
	a := newActWorld(t)
	put2(t, a.vps.Home+"/land.sh.out", "Landed build/b-1.\nNot pushed.\nPush with: git -C /r push\n")
	r := a.harlo("task", "land", "b-1", "--machine", "vps")
	wants(t, r, 0, `"id":"b-1"`, "Landed build/b-1.", `Push with: harlo task push b-1 --machine vps`)
	if strings.Contains(r.said(), "git -C /r push") || namesHc.MatchString(r.said()) {
		t.Errorf("said: %q", r.said())
	}
	wantArgs(t, a.vps.Home, "land.sh", "b-1")
	env := contents(a.vps.Home + "/land.sh.env")
	if !strings.Contains(env, "elsewhere= prompt=0 ssh=ssh -o BatchMode=yes") {
		t.Errorf("env: %s", env)
	}
	if !strings.Contains(a.log(), "hc run --on vps --bg --no-parent --name land-b-1 --json -- sh -c") {
		t.Errorf("calls: %s", a.log())
	}
	a.load()
	if len(a.Runs) != 0 {
		t.Errorf("left: %v", a.Runs)
	}
}

func TestLongWorkThereThatFails(t *testing.T) {
	a := newActWorld(t)
	put2(t, a.vps.Home+"/pr.sh.out", "pr: the tree is dirty\n")
	put2(t, a.vps.Home+"/pr.sh.exit", "1")
	r := a.harlo("pr", "open", "b-1", "--machine", "vps")
	wants(t, r, 1, "the tree is dirty")
	if r.out != "" || strings.Contains(r.said(), "Push with") {
		t.Errorf("stdout: %q", r.out)
	}
	if !strings.Contains(a.log(), "--name pr-open-b-1 ") {
		t.Errorf("calls: %s", a.log())
	}
	a.Next = fakeNext{ExitNull: true}
	a.save()
	wants(t, a.harlo("task", "land", "b-1", "--machine", "vps"), 4, "signal")
	a.Next = fakeNext{RunRefused: true}
	a.save()
	wants(t, a.harlo("task", "land", "b-1", "--machine", "vps"), 3, "nothing was sent")
	a.Next = fakeNext{Drops: 1000}
	a.save()
	wants(t, a.harlo("pr", "merge", "b-1", "--machine", "vps"), 4, "may have run")
	a.Next = fakeNext{}
	m := a.addMachine("bare")
	wants(t, a.harlo("task", "land", "b-1", "--machine", "bare"), 5, "not installed")
	installHarlo(t, m.Home, "#!/bin/sh\necho usage >&2\nexit 2\n")
	wants(t, a.harlo("task", "land", "b-1", "--machine", "bare"), 5, "harlo update --machine bare")
	wants(t, a.harlo("task", "land", "b-1", "--machine", "nobody"), 3)
}

// earlierRun is a terminal of long work that another call left on vps.
func (a actWorld) earlierRun(name string, live bool, code int, text string) {
	a.Runs = map[string]*fakeRun{"vps/" + name: {Live: live, Code: &code, Output: text}}
	a.save()
}

func TestARepeatedLandFollowsTheLiveRun(t *testing.T) {
	a := newActWorld(t)
	a.earlierRun("land-b-1", true, 0, "Landed by the first call.\n")
	wants(t, a.harlo("task", "land", "b-1", "--machine", "vps"), 0, "already going", "Landed by the first call.", "harlo task push b-1 --machine vps")
	if runs(a.vps.Home, "land.sh") != 0 || strings.Contains(a.log(), "hc run ") {
		t.Errorf("started another one: %s", a.log())
	}
}

func TestARepeatedLandShowsAFinishedRunAndStartsAnew(t *testing.T) {
	a := newActWorld(t)
	put2(t, a.vps.Home+"/land.sh.out", "second run\n")
	a.earlierRun("land-b-1", false, 1, "the first one failed\n")
	wants(t, a.harlo("task", "land", "b-1", "--machine", "vps"), 0, "earlier run on vps failed", "the first one failed", "second run")
	if runs(a.vps.Home, "land.sh") != 1 {
		t.Error("land.sh did not run once")
	}
}

func TestTheOtherCallerReadAndRemovedTheRunFirst(t *testing.T) {
	a := newActWorld(t)
	a.earlierRun("land-b-1", true, 0, "text")
	a.Next = fakeNext{ReadGone: true}
	a.save()
	wants(t, a.harlo("task", "land", "b-1", "--machine", "vps"), 0, "shown to the other caller")
	a.earlierRun("land-b-1", true, 1, "text")
	wants(t, a.harlo("task", "land", "b-1", "--machine", "vps"), 1, "shown to the other caller")
	a.earlierRun("land-b-1", true, 0, "text")
	a.Next = fakeNext{WaitGone: true}
	a.save()
	wants(t, a.harlo("task", "land", "b-1", "--machine", "vps"), 4, "look at the task")
}

func TestTwoCallersStartingAtOnceEndInOneRun(t *testing.T) {
	a := newActWorld(t)
	a.Next = fakeNext{Taken: true}
	a.save()
	wants(t, a.harlo("task", "land", "b-1", "--machine", "vps"), 0, "already going", "the other caller's run", "harlo task push b-1")
	if runs(a.vps.Home, "land.sh") != 0 {
		t.Error("ran a second time")
	}
}

// pushRepo is a repo on a home with a bare origin and one commit that is not pushed, and a task landed in it.
func pushRepo(t *testing.T, home, status string) (repo string, origin func() string) {
	t.Helper()
	bare, repo := home+"/origin.git", home+"/my repo"
	g := func(dir string, args ...string) string {
		cmd := exec.Command("git", append([]string{"-C", dir, "-c", "user.name=t", "-c", "user.email=t@t"}, args...)...)
		cmd.Env = append(os.Environ(), "HOME="+home)
		out, err := cmd.CombinedOutput()
		if err != nil {
			t.Fatal(args, string(out))
		}
		return strings.TrimSpace(string(out))
	}
	os.MkdirAll(repo, 0o755)
	g(home, "init", "-q", "--bare", "-b", "main", bare)
	g(repo, "init", "-q", "-b", "main")
	g(repo, "remote", "add", "origin", bare)
	g(repo, "commit", "-q", "--allow-empty", "-m", "one")
	g(repo, "push", "-q", "-u", "origin", "main")
	g(repo, "commit", "-q", "--allow-empty", "-m", "two")
	put2(t, home+"/.harlo/delegations/b-1/task.md", "# b-1 x\n\nStatus: "+status+" | Now: x | Updated: 2026-01-01 00:00\nType: build | Lead: -\nRepo: "+repo+" | Worktree: -\n")
	return repo, func() string { return g(bare, "log", "--format=%s", "-1") }
}

func TestPush(t *testing.T) {
	a := newActWorld(t)
	for _, there := range []bool{false, true} {
		home, args := a.Home, []string{"task", "push", "b-1"}
		if there {
			home, args = a.vps.Home, append(args, "--machine", "vps")
		}
		repo, origin := pushRepo(t, home, "landed")
		if origin() != "one" {
			t.Fatal(origin())
		}
		exec.Command("git", "-C", repo, "switch", "-qc", "topic").Run()
		wants(t, a.harlo(args...), 1, "main")
		exec.Command("git", "-C", repo, "switch", "-q", "main").Run()
		if origin() != "one" {
			t.Fatal("pushed from another branch")
		}
		wants(t, a.harlo(args...), 0, `"id":"b-1"`, "main -> main")
		if origin() != "two" {
			t.Errorf("origin at %s", origin())
		}
		put2(t, home+"/.harlo/delegations/b-1/task.md", "# b-1 x\n\nStatus: done | Now: x\nType: build\nRepo: "+repo+"\n")
		wants(t, a.harlo(args...), 1, "not landed")
	}
	if !strings.Contains(a.log(), "--name push-b-1 ") {
		t.Errorf("calls: %s", a.log())
	}
	wants(t, a.harlo("task", "push", "b-none"), 1, "no task b-none")
	if r := a.harlo("task", "push", "b-1", "--force"); r.code != 2 {
		t.Error(r.code, r.said())
	}
}

// The repo's own hooks decide how long a push takes, and one that was cut off may still arrive. Pushed on
// another machine, since a lead's environment replaces the hooks of the repos here.
func TestPushWithHooks(t *testing.T) {
	a := newActWorld(t)
	repo, origin := pushRepo(t, a.vps.Home, "landed")
	push := func(hook string) ran {
		writeExe(t, repo+"/.git/hooks/pre-push", "#!/bin/sh\n"+hook+"\n")
		return a.harlo("task", "push", "b-1", "--machine", "vps")
	}
	wants(t, push("kill -9 $PPID"), 4, "may have been pushed")
	wants(t, push("echo the tests fail >&2; exit 1"), 1, "the tests fail")
	// A program that a hook leaves running holds the output open.
	wants(t, push("sleep 20 &"), 0, "main -> main")
	if origin() != "two" {
		t.Errorf("origin at %s", origin())
	}
}

func TestPushIsPlainGitAndKeepsTheUsersSSH(t *testing.T) {
	a := newActWorld(t)
	git, err := realGit()
	if err != nil {
		t.Fatal(err)
	}
	for _, c := range []struct{ config, want string }{
		{"", "ssh -o BatchMode=yes"},
		{"ssh -i ~/.ssh/other", "ssh -i ~/.ssh/other -o BatchMode=yes"},
	} {
		repo, _ := pushRepo(t, a.vps.Home, "landed")
		if c.config != "" {
			exec.Command("git", "-C", repo, "config", "core.sshCommand", c.config).Run()
		}
		writeExe(t, a.vps.Home+"/.local/bin/git", "#!/bin/sh\ncase \" $* \" in *\" push \"*|*\" push\") printf '%s|' \"$@\" >\"$HOME/git.push\"; echo \"$GIT_TERMINAL_PROMPT $GIT_SSH_COMMAND\" >\"$HOME/git.env\"; exit 0;; esac\nexec "+git+" \"$@\"\n")
		wants(t, a.harlo("task", "push", "b-1", "--machine", "vps"), 0)
		if got := contents(a.vps.Home + "/git.push"); got != "-C|"+repo+"|push|" {
			t.Errorf("git ran with %q", got)
		}
		if got := strings.TrimSpace(contents(a.vps.Home + "/git.env")); got != "0 "+c.want {
			t.Errorf("env %q, want %q", got, c.want)
		}
		os.RemoveAll(a.vps.Home + "/my repo")
		os.RemoveAll(a.vps.Home + "/origin.git")
	}
}

func TestTerminalNamesOfLongWork(t *testing.T) {
	long := "b-1229-a-very-long-task-slug-number-"
	seen := map[string]string{}
	for _, action := range []string{"task", "land", "pr-open", "pr-merge", "push", "trust"} {
		for _, id := range []string{"b-1", "B-1", "b.1", "b_1", long + "one", long + "two", long, "r-1229-ünïcode"} {
			name := workName(action, id)
			if len(name) > 32 || notInAName.MatchString(name) {
				t.Errorf("%s %s: %q", action, id, name)
			}
			if other, taken := seen[name]; taken {
				t.Errorf("%q names %s and %s %s", name, other, action, id)
			}
			seen[name] = action + " " + id
			if name != workName(action, id) {
				t.Error("not the same the next time")
			}
		}
	}
}

func TestTrustNeedsATerminal(t *testing.T) {
	a := newActWorld(t)
	for _, args := range [][]string{{"task", "trust", "b-1"}, {"task", "trust", "b-1", "--machine", "vps"}} {
		wants(t, a.harlo(args...), 1, "needs a terminal")
	}
	if runs(a.Home, "launch-checks.sh")+runs(a.vps.Home, "launch-checks.sh") != 0 {
		t.Error("ran without a terminal")
	}
}

func TestTrustOnATerminal(t *testing.T) {
	a := newActWorld(t)
	a.Pty = true // the terminal there is a real one
	a.save()
	for _, machine := range []string{"", "vps"} {
		home := a.Home
		if machine != "" {
			home = a.vps.Home
		}
		os.Remove(home + "/launch-checks.sh.exit")
		if r := onMachine(t, true, "", func(c console) int { return trust(c, "b-1", machine) }); r.code != 0 {
			t.Error(machine, r.code, r.said())
		}
		wantArgs(t, home, "launch-checks.sh", "accept", "b-1")
		put2(t, home+"/launch-checks.sh.exit", "1")
		wants(t, onMachine(t, true, "", func(c console) int { return trust(c, "b-1", machine) }), 1, "not trusted")
		wants(t, onMachine(t, true, "", func(c console) int { return trust(c, "a/b", machine) }), 1, "not a task id")
	}
	a.load()
	a.Detach = true
	a.save()
	wants(t, onMachine(t, true, "", func(c console) int { return trust(c, "b-1", "vps") }), 1, "not finished")
}

// The functions the board calls for another machine.
func TestWhatTheBoardCalls(t *testing.T) {
	a := newActWorld(t)
	putTask(t, a.vps.Home, "b-1", "paused", "intake question")
	put2(t, a.vps.Home+"/land.sh.out", "Landed.\nPush with: git -C /r push\n")
	out, err := runThere("vps", landAction, "b-1")
	if err != nil || out != "Landed.\nPush with: harlo task push b-1 --machine vps" {
		t.Errorf("%q %v", out, err)
	}
	put2(t, a.vps.Home+"/pr.sh.out", "pr: no\n")
	put2(t, a.vps.Home+"/pr.sh.exit", "1")
	out, err = runThere("vps", mergeAction, "b-1")
	var there *thereError
	if !errors.As(err, &there) || there.Code != 1 || !strings.Contains(out, "pr: no") {
		t.Errorf("%q %v", out, err)
	}
	wantArgs(t, a.vps.Home, "pr.sh", "merge", "b-1")

	if err := sendThere("vps", newRequest{Text: "do it", Cwd: "~"}); err != nil {
		t.Error(err)
	}
	wantArgs(t, a.vps.Home, "request.sh", "do it", "--repo", a.vps.Home, "--source", "harlo")
	if err := sendThere("vps", newRequest{ID: "b-1", Text: "yes", Answer: true}); err != nil {
		t.Error(err)
	}
	wantArgs(t, a.vps.Home, "request.sh", "yes", "--id", "b-1", "--answer", "--source", "harlo")
	a.vps.ErrKind, a.vps.ErrMessage = "unavailable", "lost the line"
	a.save()
	var remote *remoteError
	if err := sendThere("vps", newRequest{ID: "b-1", Text: "-"}); !errors.As(err, &remote) || remote.Kind != mayHaveRun {
		t.Error(err)
	}
	a.vps.ErrKind = "unreachable"
	a.save()
	for _, err := range []error{
		sendThere("vps", newRequest{Text: "x"}),
		removeRequestThere("vps", "1.md"), removeFailedThere("vps", "1.md"), requeueRequestThere("vps", "1.md"), removeIntakeThere("vps", "b-1"),
	} {
		if !errors.As(err, &remote) || remote.Kind != notReachable {
			t.Error(err)
		}
	}
}
