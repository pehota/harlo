package main

// install and update of another machine, on the fake world of fake_test.go.

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// ran is what one command for another machine gave.
type ran struct {
	code     int
	out, err string
}

func (r ran) said() string { return r.out + r.err }

// onMachine runs one command for another machine. No output for another machine may name what harlo
// hides, so every call is checked here.
func onMachine(t *testing.T, tty bool, input string, run func(c console) int) ran {
	t.Helper()
	var s session
	c := s.io(tty, input)
	c.JSON = false
	code := run(c)
	r := ran{code, s.out.String(), s.err.String()}
	if namesHc.MatchString(r.said()) || strings.Contains(r.said(), "0.1.23") || strings.Contains(r.said(), "0.1.9") {
		t.Errorf("names what is hidden: %q", r.said())
	}
	return r
}

func wants(t *testing.T, r ran, code int, texts ...string) {
	t.Helper()
	if r.code != code {
		t.Errorf("code %d, want %d: %s", r.code, code, r.said())
	}
	for _, want := range texts {
		if !strings.Contains(r.said(), want) {
			t.Errorf("no %q in: %s", want, r.said())
		}
	}
}

// quickly shortens the pauses of a long run. A line that comes back ends its wait at once, however slow
// the machine is; only a test of a line that stays down shortens lineWait.
func quickly(t *testing.T) {
	short(t, &waitPause, time.Millisecond)
	short(t, &lineWait, 30*time.Second)
}

// --- install --check ---

func TestCheckOfAnotherMachineNamesItAndTheFixFromHere(t *testing.T) {
	for _, part := range []string{"hc", "harlo setup"} { // an older and a current harlo there
		w := newWorld(t)
		m := w.addMachine("vps")
		installHarlo(t, m.Home, "#!/bin/sh\necho '{\"ok\":false,\"items\":[{\"part\":\""+part+"\",\"name\":\""+part+
			"\",\"state\":\"different\",\"path\":\"/x/hc\",\"detail\":\"hc 0.1.9, harlo is tested with 0.1.23\",\"fix\":\"run install.sh and restart hc\"}]}'\nexit 1\n")
		r := onMachine(t, false, "", func(c console) int { return installCheckOn(c, "vps") })
		wants(t, r, 1, "vps:", "different harlo setup", "harlo update --machine vps", "1 to fix")
		asJSON := onMachine(t, false, "", func(c console) int { c.JSON = true; return installCheckOn(c, "vps") })
		wants(t, asJSON, 1, `"machine":"vps"`, `"part":"harlo setup"`, `"fix":"harlo update --machine vps"`)
	}
}

func TestCheckOfAnotherMachineThatIsRightOrWithoutHarlo(t *testing.T) {
	w := newWorld(t)
	m := w.addMachine("vps")
	wants(t, onMachine(t, false, "", func(c console) int { return installCheckOn(c, "vps") }), 5, "not installed")
	installHarlo(t, m.Home, "#!/bin/sh\necho '{\"ok\":true,\"items\":[]}'\n")
	wants(t, onMachine(t, false, "", func(c console) int { return installCheckOn(c, "vps") }), 0, "vps:", "all is right")
	wants(t, onMachine(t, false, "", func(c console) int { return installCheckOn(c, "nobody") }), 3, "nobody")
}

// --- install ---

// remoteCheckout is a checkout on a fake machine whose install.sh records how and where it ran.
func remoteCheckout(t *testing.T, root, mainGo string) {
	t.Helper()
	writeExe(t, root+"/skills/delegate/SKILL.md", "x")
	writeExe(t, root+"/cli/main.go", mainGo)
	writeExe(t, root+"/install.sh", "#!/bin/sh\necho \"$(pwd -P) $* elsewhere=$HARLO_ELSEWHERE\" >>\"$HOME/installs\"\necho 'installed it'\necho 'hc 0.1.9 is older'\n[ ! -e \"$HOME/fails\" ] || exit 7\n")
}

const knowsYes = "// harlo install [--check] [--yes] [--json]\n"

func symlinkAt(t *testing.T, to, at string) {
	t.Helper()
	if err := os.MkdirAll(filepath.Dir(at), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(to, at); err != nil {
		t.Fatal(err)
	}
}

func installs(m *fakeMachine) string {
	b, _ := os.ReadFile(m.Home + "/installs")
	return string(b)
}

func installVps(t *testing.T, tty bool, input string, yes bool) ran {
	t.Helper()
	return onMachine(t, tty, input, func(c console) int { return installOn(c, "vps", yes) })
}

// installWorld is a machine with a checkout that is known by the binary link.
func installWorld(t *testing.T) (*world, *fakeMachine, string) {
	t.Helper()
	quickly(t)
	w := newWorld(t)
	m := w.addMachine("vps")
	root := m.Home + "/dev/harlo"
	remoteCheckout(t, root, knowsYes)
	symlinkAt(t, root+"/cli/harlo", m.Home+"/.local/bin/harlo")
	return w, m, root
}

func TestInstallUsesTheCheckoutThere(t *testing.T) {
	for name, known := range map[string]func(m *fakeMachine, root string){
		"binary": func(m *fakeMachine, root string) {
			writeExe(t, root+"/cli/harlo", "#!/bin/sh\n")
			symlinkAt(t, root+"/cli/harlo", m.Home+"/.local/bin/harlo")
		},
		"binary not built": func(m *fakeMachine, root string) { symlinkAt(t, root+"/cli/harlo", m.Home+"/.local/bin/harlo") },
		"skill link": func(m *fakeMachine, root string) {
			symlinkAt(t, root+"/skills/delegate", m.Home+"/.claude/skills/delegate")
		},
	} {
		t.Run(name, func(t *testing.T) {
			quickly(t)
			w := newWorld(t)
			m := w.addMachine("vps")
			root := m.Home + "/dev/harlo"
			remoteCheckout(t, root, knowsYes)
			known(m, root)
			r := installVps(t, true, "y\n", false)
			wants(t, r, 0, "[y/N]", root, "installed it")
			if want := realPath(t, root) + " --yes elsewhere=1\n"; installs(m) != want {
				t.Errorf("installs %q, want %q", installs(m), want)
			}
			w.load()
			if len(w.Runs) != 0 || !strings.Contains(w.log(), "run --on vps --bg --no-parent --name harlo-install") {
				t.Errorf("terminals %v, log %s", w.Runs, w.log())
			}
		})
	}
}

func TestInstallClonesOnlyWhenThereIsNoCheckout(t *testing.T) {
	quickly(t)
	w := newWorld(t)
	m := w.addMachine("vps")
	source := filepath.Join(w.dir, "source")
	remoteCheckout(t, source, knowsYes)
	for _, args := range [][]string{{"init", "-q"}, {"add", "-A"},
		{"-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "start"}} {
		if out, err := exec.Command("git", append([]string{"-C", source}, args...)...).CombinedOutput(); err != nil {
			t.Fatal(string(out))
		}
	}
	writeExe(t, m.Home+"/.gitconfig", "[url \""+source+"\"]\n\tinsteadOf = https://github.com/pehota/harlo.git\n")
	r := installVps(t, false, "", true)
	wants(t, r, 0, "installed it")
	if want := realPath(t, m.Home) + "/.local/share/harlo --yes elsewhere=1\n"; installs(m) != want {
		t.Errorf("installs %q, want %q", installs(m), want)
	}
}

func TestInstallAsksWithTheSourceAndNamesAFolderInTheWay(t *testing.T) {
	quickly(t)
	w := newWorld(t)
	m := w.addMachine("vps")
	if err := os.MkdirAll(m.Home+"/.local/share/harlo", 0o755); err != nil {
		t.Fatal(err)
	}
	r := installVps(t, true, "y\n", false)
	wants(t, r, 1, "https://github.com/pehota/harlo.git", "~/.local/share/harlo", "restart", "leads", m.Home+"/.local/share/harlo")
}

func TestInstallRunsNothingWithoutAYes(t *testing.T) {
	for name, c := range map[string]struct {
		tty   bool
		input string
		says  string
	}{"no terminal": {false, "y\n", "--yes"}, "declined": {true, "n\n", "nothing changed"}} {
		t.Run(name, func(t *testing.T) {
			w, m, _ := installWorld(t)
			wants(t, installVps(t, c.tty, c.input, false), 1, c.says)
			if installs(m) != "" || strings.Contains(w.log(), "hc run") {
				t.Errorf("ran: %s", w.log())
			}
		})
	}
}

func TestInstallIntoACheckoutTooOldForYes(t *testing.T) {
	_, m, root := installWorld(t)
	writeExe(t, root+"/cli/main.go", "// harlo install [--check]\n")
	wants(t, installVps(t, false, "", true), 0, "installed it")
	if !strings.Contains(installs(m), "harlo  elsewhere=1") {
		t.Errorf("installs %q", installs(m))
	}
}

// --- long work ---

func TestLongRunAcrossCheckInsAndADroppedLine(t *testing.T) {
	w, m, _ := installWorld(t)
	w.Next = fakeNext{CheckIns: 3, Drops: 3}
	w.save()
	wants(t, installVps(t, false, "", true), 0, "installed it", "done")
	if strings.Count(installs(m), "\n") != 1 {
		t.Errorf("installs %q", installs(m))
	}
}

func TestLongRunThatFailedOrWasStoppedBySignal(t *testing.T) {
	w, m, _ := installWorld(t)
	put(t, m.Home+"/fails", "")
	wants(t, installVps(t, false, "", true), 1, "installed it", "failed")
	os.Remove(m.Home + "/fails")
	w.load()
	w.Next = fakeNext{ExitNull: true}
	w.save()
	wants(t, installVps(t, false, "", true), 1, "failed")
}

func TestLongRunWhoseLineStaysDownMayStillRun(t *testing.T) {
	w, _, _ := installWorld(t)
	short(t, &lineWait, 500*time.Millisecond)
	w.Next = fakeNext{Drops: 1 << 20}
	w.save()
	wants(t, installVps(t, false, "", true), 4, "may still be running", "same command again")
}

func TestLongRunFoundAgainAfterALostStart(t *testing.T) {
	w, m, _ := installWorld(t)
	w.Next = fakeNext{RunLost: true}
	w.save()
	wants(t, installVps(t, false, "", true), 0, "installed it")
	if strings.Count(installs(m), "\n") != 1 {
		t.Errorf("installs %q", installs(m))
	}
	w.load()
	w.Next = fakeNext{RunRefused: true}
	w.save()
	wants(t, installVps(t, false, "", true), 3, "nothing was sent")
}

func TestAnEarlierFinishedRunIsShownAndRemoved(t *testing.T) {
	w, m, _ := installWorld(t)
	zero := 0
	w.Runs = map[string]*fakeRun{"vps/harlo-install": {Code: &zero, Output: "from last time\n"}}
	w.save()
	r := installVps(t, false, "", true)
	wants(t, r, 0, "earlier run", "from last time", "installed it")
	w.load()
	if len(w.Runs) != 0 || installs(m) == "" {
		t.Errorf("runs %v installs %q", w.Runs, installs(m))
	}
}

func TestALiveRunIsWaitedOnAndNotStartedAgain(t *testing.T) {
	w, m, _ := installWorld(t)
	zero := 0
	w.Runs = map[string]*fakeRun{"vps/harlo-install": {Live: true, CheckIns: 2, Code: &zero, Output: "the live one\n"}}
	w.save()
	r := installVps(t, false, "", false)
	wants(t, r, 0, "already", "the live one")
	if installs(m) != "" || strings.Contains(w.log(), "hc run") || strings.Contains(r.said(), "[y/N]") {
		t.Errorf("started again: %s", w.log())
	}
}

func TestInterruptingLeavesTheRunGoing(t *testing.T) {
	w, _, _ := installWorld(t)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	short(t, &waitPause, time.Hour)
	zero := 0
	w.Runs = map[string]*fakeRun{"vps/harlo-install": {Live: true, CheckIns: 1, Code: &zero}}
	w.save()
	m := w.hcMachine("vps")
	_, err := longRun{ctx: ctx, m: m, name: installRun}.follow()
	if err == nil || !strings.Contains(err.Error(), "keeps going") || strings.Contains(w.log(), "hc kill") {
		t.Errorf("%v", err)
	}
}

// --- update ---

// updateWorld is a machine with an installed checkout behind an origin, and this machine's checkout.
type updateWorld struct {
	*world
	m    *fakeMachine
	repo updateRepo // the checkout there
}

func newUpdateWorld(t *testing.T) updateWorld {
	t.Helper()
	quickly(t)
	w := newWorld(t)
	m := w.addMachine("vps")
	u := updateWorld{world: w, m: m, repo: copyRepo(t, m.Home+"/dev")}
	symlinkAt(t, u.repo.m.Root+"/cli/harlo", m.Home+"/.local/bin/harlo")
	mine := copyRepo(t, filepath.Join(w.dir, "mine"))
	old := ownCheckout
	ownCheckout = func() (string, error) { return mine.m.Root, nil }
	t.Cleanup(func() { ownCheckout = old })
	return u
}

func (u updateWorld) run(t *testing.T, tty bool, input string, yes bool) ran {
	t.Helper()
	return onMachine(t, tty, input, func(c console) int { return updateOn(c, "vps", yes) })
}

func (u updateWorld) untouched(t *testing.T, head string) {
	t.Helper()
	if u.repo.head() != head || u.repo.installs() != "" || strings.Contains(u.log(), "hc run") {
		t.Errorf("changed: head %s, installs %q", u.repo.head(), u.repo.installs())
	}
}

func TestUpdateOfAnotherMachineShowsAsksAppliesAndReadsAgain(t *testing.T) {
	u := newUpdateWorld(t)
	before := u.repo.head()
	u.repo.publish("feat: one")
	r := u.run(t, true, "y\n", false)
	after := u.repo.head()
	wants(t, r, 0, "feat: one", "[y/N]", untagged(1, before)+" -> "+untagged(2, after))
	if after == before || u.repo.installs() != "--yes elsewhere=1\n" {
		t.Errorf("head %s, installs %q", after, u.repo.installs())
	}
}

func TestUpdateOfAnotherMachineNeedsAYes(t *testing.T) {
	u := newUpdateWorld(t)
	u.repo.publish("feat: one")
	head := u.repo.head()
	wants(t, u.run(t, false, "", false), 1, "feat: one", "--yes")
	wants(t, u.run(t, true, "\n", false), 1, "feat: one", "nothing changed")
	u.untouched(t, head)
}

func TestMissingCommitsOfAnotherMachineNeverNameHc(t *testing.T) {
	u := newUpdateWorld(t)
	u.repo.publish("docs: a harlo can update the hc it runs in")
	r := u.run(t, false, "", false)
	wants(t, r, 1, "(a change to harlo's own setup)")
	if namesHc.MatchString(r.said()) {
		t.Errorf("names hc: %s", r.said())
	}
}

func TestUpdateOfAnotherMachineRefuses(t *testing.T) {
	for name, c := range map[string]struct {
		change func(u updateWorld)
		want   string
	}{
		"edits":       {func(u updateWorld) { put(t, u.repo.m.Root+"/install.sh", fakeInstallSh+"# mine\n") }, "local edits"},
		"own commits": {func(u updateWorld) { u.repo.commit(u.repo.m.Root, "mine", "mine") }, "commit of its own"},
		"branch":      {func(u updateWorld) { u.repo.git(u.repo.m.Root, "switch", "-qc", "topic") }, "not on main"},
		"push first": {func(u updateWorld) {
			root, _ := ownCheckout()
			u.repo.commit(root, "unpushed", "unpushed")
		}, "push harlo first"},
		"this machine older": {func(u updateWorld) {
			put(t, u.repo.m.Root+"/cli/harlo", "#!/bin/sh\necho '{\"version\": \"9.0.0\", \"commit\": \"0000000\", \"compatibility\": "+itoa(compatibility)+"}'\n")
		}, "run `harlo update` here first"},
	} {
		t.Run(name, func(t *testing.T) {
			if name == "this machine older" {
				old := version
				version = "1.0.0"
				t.Cleanup(func() { version = old })
			}
			u := newUpdateWorld(t)
			u.repo.publish("feat: new")
			c.change(u)
			head := u.repo.head()
			wants(t, u.run(t, false, "", true), 1, c.want)
			u.untouched(t, head)
		})
	}
}

func TestUpdateOfAnUpToDateMachineChangesNothing(t *testing.T) {
	u := newUpdateWorld(t)
	head := u.repo.head()
	wants(t, u.run(t, false, "", false), 0, "up to date")
	u.untouched(t, head)
}

func TestUpdateOfAnotherMachineToAReleaseTaggedAfterTheBuild(t *testing.T) {
	u := newUpdateWorld(t)
	head := u.repo.head()
	u.repo.release("v1.0.0")
	hereVersion(t, "1.0.0")
	wants(t, u.run(t, false, "", true), 0, untagged(1, head)+" -> 1.0.0")
	if u.repo.head() != head || u.repo.installs() != "--yes elsewhere=1\n" {
		t.Errorf("head %s, installs %q", u.repo.head(), u.repo.installs())
	}
	wants(t, u.run(t, false, "", true), 0, "up to date (1.0.0)")
	if u.repo.installs() != "--yes elsewhere=1\n" {
		t.Errorf("second run installed: %q", u.repo.installs())
	}
}

func TestUpdateFinishesASetupThatIsBehind(t *testing.T) {
	u := newUpdateWorld(t)
	head := u.repo.head()
	put(t, u.repo.m.Root+"/cli/harlo", "#!/bin/sh\n[ \"$1\" != install ] || { echo '{\"ok\":false,\"items\":[{\"part\":\"harlo setup\",\"state\":\"different\"}]}'; exit 1; }\n"+
		"echo '{\"version\": \""+untagged(1, head)+"\", \"commit\": \""+head[:7]+"\", \"compatibility\": "+itoa(compatibility)+"}'\n")
	wants(t, u.run(t, false, "", true), 0)
	if u.repo.installs() == "" {
		t.Error("not installed")
	}
}

func TestUpdateOfAHarloThatIsNotBuiltOrTooOld(t *testing.T) {
	for name, binary := range map[string]string{"not built": "", "too old": "#!/bin/sh\nexit 2\n"} {
		t.Run(name, func(t *testing.T) {
			u := newUpdateWorld(t)
			if binary == "" {
				os.Remove(u.repo.m.Root + "/cli/harlo")
			} else {
				put(t, u.repo.m.Root+"/cli/harlo", binary)
			}
			wants(t, u.run(t, false, "", true), 0, "-> "+untagged(1, u.repo.head()))
			if u.repo.installs() == "" {
				t.Error("not installed")
			}
		})
	}
}

func TestUpdateWaitsOnALiveRunAndThenReadsTheVersion(t *testing.T) {
	u := newUpdateWorld(t)
	zero := 0
	u.load()
	u.Runs = map[string]*fakeRun{"vps/harlo-update": {Live: true, Code: &zero, Output: "the live one\n"}}
	u.save()
	wants(t, u.run(t, false, "", false), 0, "already", "the live one", untagged(1, u.repo.head()))
	if u.repo.installs() != "" {
		t.Error("started again")
	}
}

// --- the two cannot talk ---

func TestInstallCheckAndUpdateGoOverSSHWhenTheTwoCannotTalk(t *testing.T) {
	u := newUpdateWorld(t)
	u.load()
	u.Machines[0].State, u.Machines[0].ErrKind = "needs_update", "needs_update"
	u.save()
	before := u.repo.head()
	u.repo.publish("feat: one")
	put(t, u.repo.m.Root+"/cli/harlo", "#!/bin/sh\n[ \"$1\" != install ] || { echo '{\"ok\":true,\"items\":[]}'; exit 0; }\n"+
		"echo '{\"version\": \"0.1.0\", \"commit\": \""+before[:7]+"\", \"compatibility\": "+itoa(compatibility)+"}'\n")
	old := version
	version = "1.0.0"
	t.Cleanup(func() { version = old })
	check := onMachine(t, false, "", func(c console) int { return installCheckOn(c, "vps") })
	wants(t, check, 0, "vps is behind", "all is right")
	r := u.run(t, false, "", true)
	wants(t, r, 0, "vps is behind", "feat: one", "->")
	if u.repo.head() == before || u.repo.installs() != "--yes elsewhere=1\n" || !strings.Contains(u.log(), "ssh ") || strings.Contains(u.log(), "hc run") {
		t.Errorf("installs %q, log %s", u.repo.installs(), u.log())
	}
}

func TestUpdateWhenThisMachineIsBehindSaysToUpdateHere(t *testing.T) {
	u := newUpdateWorld(t)
	u.load()
	u.Machines[0].State, u.Machines[0].ErrKind = "needs_update", "needs_update"
	u.save()
	u.repo.publish("feat: one")
	head := u.repo.head()
	put(t, u.repo.m.Root+"/cli/harlo", "#!/bin/sh\necho '{\"version\": \"9.0.0\", \"commit\": \"0000000\", \"compatibility\": "+itoa(compatibility)+"}'\n")
	old := version
	version = "1.0.0"
	t.Cleanup(func() { version = old })
	wants(t, u.run(t, false, "", true), 1, "this machine is behind", "run `harlo update`")
	u.untouched(t, head)
}

// shownLive is what a call over ssh shows on this process's own stderr while it runs.
func shownLive(t *testing.T, run func()) string {
	t.Helper()
	f, err := os.CreateTemp(t.TempDir(), "stderr")
	if err != nil {
		t.Fatal(err)
	}
	old := os.Stderr
	os.Stderr = f
	defer func() { os.Stderr = old }()
	run()
	b, err := os.ReadFile(f.Name())
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func TestVersionOverSSHShowsNothingOfItsOwnCheck(t *testing.T) {
	hereVersion(t, "1.2.0")
	w := newWorld(t)
	m := w.addMachine("vps")
	m.ErrKind = "needs_update"
	installHarlo(t, m.Home, `#!/bin/sh
case $1 in
version) echo '{"version":"1.2.0","commit":"abc","compatibility":`+itoa(compatibility)+`}' ;;
install) echo '{"ok":false,"items":[]}'; echo 'harlo install --check: 1 to fix' >&2; exit 1 ;;
esac
`)
	w.save()
	var r ran
	live := shownLive(t, func() { r = onMachine(t, true, "", func(c console) int { return remoteVersion(c, "vps") }) })
	wants(t, r, 0, "behind")
	if live != "" {
		t.Errorf("shown: %q", live)
	}
}

func TestCheckOfAnotherMachineThatFailedKeepsItsWordsAndCode(t *testing.T) {
	for name, c := range map[string]struct {
		script string
		code   int
		says   []string
	}{
		"failed":  {"echo 'harlo install: no home' >&2; echo 'hc 0.1.9 broke' >&2; exit 7", 7, []string{"harlo install: no home", "cannot read the check"}},
		"too old": {"echo usage >&2; exit 2", 2, []string{"too old to check itself", "harlo update --machine vps"}},
		"garbage": {"echo nonsense", 1, []string{"cannot read the check"}},
	} {
		t.Run(name, func(t *testing.T) {
			w := newWorld(t)
			m := w.addMachine("vps")
			installHarlo(t, m.Home, "#!/bin/sh\n"+c.script+"\n")
			wants(t, onMachine(t, false, "", func(c console) int { return installCheckOn(c, "vps") }), c.code, c.says...)
		})
	}
}
