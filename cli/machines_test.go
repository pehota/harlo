package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// session is one command line's output.
type session struct {
	out, err strings.Builder
}

func (s *session) io(tty bool, input string) console {
	return console{In: strings.NewReader(input), Out: &s.out, Err: &s.err, TTY: tty, JSON: !tty}
}

func (w *world) list() string {
	b, err := os.ReadFile(filepath.Join(w.Home, ".harlo", "machines.json"))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func TestMachineListIsOnlyIDsAndABrokenOneIsNeverOverwritten(t *testing.T) {
	w := newWorld(t)
	w.addMachine("vps")
	var s session
	if code := machineAdd(s.io(false, ""), "vps"); code != 0 || !strings.Contains(s.out.String(), `"added":true`) {
		t.Fatal(code, s.out.String(), s.err.String())
	}
	var again session
	if code := machineAdd(again.io(true, ""), "vps"); code != 0 || !strings.Contains(again.out.String(), "already") {
		t.Fatal(code, again.out.String())
	}
	if w.list() != `["id-vps"]` {
		t.Errorf("list %q", w.list())
	}
	if entries, _ := os.ReadDir(filepath.Join(w.Home, ".harlo")); len(entries) != 1 {
		t.Errorf("left behind: %v", entries)
	}
	if log := w.log(); strings.Contains(log, "machine add") || !strings.HasPrefix(log, "[default] hc machine ls") || strings.Contains(log, "the-callers") {
		t.Errorf("calls: %s", log)
	}

	writeExe(t, filepath.Join(w.Home, ".harlo", "machines.json"), "{broken")
	for name, run := range map[string]func(console) int{
		"add": func(c console) int { return machineAdd(c, "vps") },
		"ls":  machineList,
		"rm":  func(c console) int { return machineRemove(c, "vps") },
	} {
		var s session
		if code := run(s.io(false, "")); code != 1 || !strings.Contains(s.err.String(), "machines.json") {
			t.Errorf("%s: %d %q", name, code, s.err.String())
		}
	}
	if w.list() != "{broken" {
		t.Errorf("overwritten: %q", w.list())
	}
}

func TestMachineAddRegistersAnUnknownTarget(t *testing.T) {
	w := newWorld(t)
	t.Setenv("HARLO_MACHINES_SESSION", "scratch")
	var s session
	if code := machineAdd(s.io(false, ""), "me@newbox"); code != 0 || w.list() != `["id-newbox"]` {
		t.Fatal(code, s.err.String(), w.list())
	}
	if !strings.Contains(w.log(), "[scratch] hc machine add --json -- me@newbox") || strings.Contains(w.log(), "--install") {
		t.Errorf("calls: %s", w.log())
	}
	// Known by its target now.
	var again session
	if code := machineAdd(again.io(false, ""), "me@newbox"); code != 0 || !strings.Contains(again.out.String(), `"added":false`) {
		t.Fatal(code, again.out.String())
	}
}

func TestMachineAddAsksOnlyAUserAtATerminal(t *testing.T) {
	for _, c := range []struct {
		kind, input string
		tty, asks   bool
		added       bool
		says        string
	}{
		{kind: "hc_missing", tty: true, input: "y\n", asks: true, added: true},
		{kind: "needs_login", tty: true, input: "y\n", asks: true, added: true},
		{kind: "unreachable", tty: true, input: "n\n", asks: true, says: "harlo machine add"},
		{kind: "hc_missing", says: "on a terminal"},
		{kind: "needs_login", says: "on a terminal"},
		{kind: "unreachable", says: "on a terminal"},
		{kind: "incompatible", tty: true, input: "y\n", says: "does not match"},
		{kind: "incompatible", says: "does not match"},
	} {
		w := newWorld(t)
		w.AddErr = map[string]string{"me@box": c.kind}
		w.addBox("me@box")
		var s session
		code := machineAdd(s.io(c.tty, c.input), "me@box")
		said := s.out.String() + s.err.String()
		asked := strings.Contains(said, "[y/N]")
		installed := strings.Contains(w.log(), "--install")
		// Only a needed login hands the terminal to hc; putting it there is quiet.
		if c.kind == "hc_missing" && c.added && strings.Count(w.log(), "--install") != 1 {
			t.Errorf("calls: %s", w.log())
		}
		if asked != c.asks || installed != c.added || (w.list() != "") != c.added || (code == 0) != c.added || !strings.Contains(said, c.says) {
			t.Errorf("%+v: code %d list %q said %q", c, code, w.list(), said)
		}
		// What the connection says on the terminal is passed on, but not what names what is hidden.
		if c.kind == "needs_login" && c.added && !strings.Contains(said, "open the link to go on") {
			t.Errorf("the login's own text is lost: %q", said)
		}
		if namesHc.MatchString(said) || strings.Contains(said, "0.1.23") || strings.Contains(said, `"error"`) {
			t.Errorf("%s names what is hidden: %q", c.kind, said)
		}
	}
}

func TestMachineRemoveTakesItFromTheListOnly(t *testing.T) {
	w := newWorld(t)
	w.addMachine("vps")
	w.addMachine("box")
	for _, name := range []string{"vps", "box"} {
		var s session
		machineAdd(s.io(false, ""), name)
	}
	var s session
	if code := machineRemove(s.io(true, ""), "vps"); code != 0 || w.list() != `["id-box"]` || !strings.Contains(s.out.String(), "connection itself stays") {
		t.Fatal(code, w.list(), s.out.String())
	}
	var byID session
	if code := machineRemove(byID.io(false, ""), "id-box"); code != 0 || w.list() != `[]` {
		t.Fatal(code, w.list())
	}
	var missing session
	if code := machineRemove(missing.io(false, ""), "vps"); code != 1 {
		t.Fatal(code)
	}
	w.load()
	if len(w.Machines) != 2 {
		t.Errorf("machines: %d", len(w.Machines))
	}
}

func TestCompareVersions(t *testing.T) {
	for _, c := range []struct {
		there, here string
		compat      int
		want        versionOrder
	}{
		{"1.2.0", "1.2.0", 1, orderSame},
		{"1.2.0", "1.2.0-4-g1481a49", 1, orderSame},
		{"1.2.0-4-g1481a49", "1.2.0", 1, orderSame},
		{"1.2.0-40-g1481a49", "1.3.0", 1, orderThereOlder},
		{"1.9.0", "1.10.0", 1, orderThereOlder},
		{"1.3.0", "1.2.9-40-gaaaaaaa", 1, orderThereNewer},
		{"1.3.0-2-gd2bae16", "1.3.0-2-g1481a49", 1, orderSame},
		{"dev", "1.3.0", 1, orderUnknown},
		{"1.3.0", "dev", 1, orderUnknown},
		{"dev", "dev", 1, orderUnknown},
		{"0.0.0-12-g1481a49", "1.3.0", 1, orderUnknown},
		{"nonsense", "1.3.0", 1, orderUnknown},
		{"dev", "1.3.0", 0, orderThereOlder},
		{"0.9.0", "2.0.0", 3, orderThereNewer},
		{"9.0.0", "1.0.0", 0, orderThereOlder},
	} {
		got := compareVersions(versionInfo{Version: c.there, Compatibility: c.compat}, versionInfo{Version: c.here, Compatibility: 1})
		if got != c.want {
			t.Errorf("there %s here %s compat %d: %v", c.there, c.here, c.compat, got)
		}
	}
}

// harloThere answers version and install --check as a harlo of that version would.
func harloThere(v string, compat int, hcState string) string {
	return `#!/bin/sh
case $1 in
version) echo '{"version":"` + v + `","commit":"abc","compatibility":` + itoa(compat) + `}' ;;
install) echo '{"ok":false,"items":[{"part":"tool","name":"gh","state":"missing"},{"part":"harlo setup","name":"harlo setup","state":"` + hcState + `"}]}'; exit 1 ;;
*) exit 2 ;;
esac
`
}

func hereVersion(t *testing.T, v string) {
	version = v
	t.Cleanup(func() { version = "" })
}

func TestUpdateVerdict(t *testing.T) {
	hereVersion(t, "1.2.0")
	for _, c := range []struct {
		name, script string
		want         updateVerdict
		behind       string
	}{
		{"same", harloThere("1.2.0", compatibility, "ok"), verdictUpToDate, ""},
		{"newer hc only warns", harloThere("1.2.0", compatibility, "newer"), verdictUpToDate, ""},
		{"setup behind", harloThere("1.2.0", compatibility, "different"), updateNeeded, ""},
		{"older", harloThere("1.1.0", compatibility, "ok"), updateNeeded, ""},
		{"newer", harloThere("1.3.0", compatibility, "ok"), thisMachineOlder, ""},
		{"commits after the release", harloThere("1.2.0-4-g1481a49", compatibility, "ok"), verdictUpToDate, ""},
		{"no release", harloThere("dev", compatibility, "ok"), notCompared, ""},
		{"no release, setup behind", harloThere("dev", compatibility, "different"), updateNeeded, ""},
		{"incompatible there behind", harloThere("0.1.0", compatibility-1, "ok"), incompatible, behindThere},
		{"incompatible here behind", harloThere("2.0.0", compatibility+1, "ok"), incompatible, behindHere},
		{"no version command", "#!/bin/sh\nexit 2\n", incompatible, behindThere},
		{"none", "", harloMissing, ""},
	} {
		w := newWorld(t)
		m := w.addMachine("vps")
		if c.script != "" {
			installHarlo(t, m.Home, c.script)
		}
		got, err := checkUpdate(w.hcMachine("vps"))
		if err != nil || got.Verdict != c.want || got.Behind != c.behind {
			t.Errorf("%s: %+v %v", c.name, got, err)
		}
	}
}

func TestUpdateVerdictWhenTheTwoCannotTalk(t *testing.T) {
	hereVersion(t, "1.2.0")
	for _, c := range []struct{ version, hcState, behind string }{
		{"1.1.0", "ok", behindThere},
		{"1.3.0", "ok", behindHere},
		{"1.2.0", "different", behindThere},
		{"1.2.0", "ok", behindHere},
	} {
		w := newWorld(t)
		m := w.addMachine("vps")
		installHarlo(t, m.Home, harloThere(c.version, compatibility, c.hcState))
		m.State, m.ErrKind, m.ErrMessage = "needs_update", "needs_update", "vps's hc speaks another protocol generation"
		w.save()
		got, err := checkUpdate(w.hcMachine("vps"))
		if err != nil || got.Verdict != incompatible || got.Behind != c.behind || got.Version != c.version {
			t.Errorf("%+v: %+v %v", c, got, err)
		}
	}
}

func TestMachineList(t *testing.T) {
	hereVersion(t, "1.2.0")
	w := newWorld(t)
	ok := w.addMachine("ok")
	installHarlo(t, ok.Home, harloThere("1.1.0", compatibility, "ok"))
	logins(t, ok.Home, `{"loggedIn":true,"email":"secret@example.com"}`, true)
	w.addMachine("bare")
	down := w.addMachine("down")
	down.State = "unreachable"
	slow := w.addMachine("slow")
	slow.Exec = "hang"
	w.save()
	for _, name := range []string{"ok", "bare", "down", "slow"} {
		var s session
		machineAdd(s.io(false, ""), name)
	}
	writeExe(t, filepath.Join(w.Home, ".harlo", "machines.json"), `["id-ok","id-bare","id-down","id-slow","gone"]`)
	short(t, &readTimeout, time.Second)
	short(t, &execSlack, time.Second)
	start := time.Now()
	var s session
	if code := machineList(s.io(false, "")); code != 0 {
		t.Fatal(code, s.err.String())
	}
	if d := time.Since(start); d > 7*time.Second {
		t.Errorf("took %s", d)
	}
	var got struct {
		Machines []machineRow `json:"machines"`
	}
	if err := json.Unmarshal([]byte(s.out.String()), &got); err != nil || len(got.Machines) != 5 {
		t.Fatal(err, s.out.String())
	}
	rows := got.Machines
	want := machineRow{ID: "id-ok", Name: "ok", State: "connected", Version: "1.1.0", Update: updateNeeded, Claude: loggedIn, GitHub: loggedIn}
	if rows[0] != want {
		t.Errorf("ok: %+v", rows[0])
	}
	if rows[1].Update != harloMissing || rows[1].Claude != toolMissing || rows[1].GitHub != toolMissing || rows[1].Version != "" {
		t.Errorf("bare: %+v", rows[1])
	}
	if (rows[2] != machineRow{ID: "id-down", Name: "down", State: "unreachable"}) {
		t.Errorf("down: %+v", rows[2])
	}
	if rows[3].Version != "" || rows[3].Update != "" || rows[3].Claude != "" || rows[3].Cause == "" {
		t.Errorf("slow: %+v", rows[3])
	}
	if rows[4].State != "unknown" || rows[4].Fix != "harlo machine rm gone" {
		t.Errorf("gone: %+v", rows[4])
	}
	if strings.Contains(s.out.String(), "secret@") {
		t.Error("an email was printed")
	}
	if line := (machineRow{Name: "ok", State: "connected", Version: "dev", Update: notCompared}).line(); !strings.HasSuffix(line, "harlo dev  not compared") {
		t.Errorf("not compared: %q", line)
	}
	var plain session
	machineList(plain.io(true, ""))
	for _, part := range []string{"ok", "1.1.0", "needs update", "unreachable", "harlo not installed", "harlo machine rm gone"} {
		if !strings.Contains(plain.out.String(), part) {
			t.Errorf("plain lacks %q: %s", part, plain.out.String())
		}
	}
}

func TestVersionOfAnotherMachine(t *testing.T) {
	hereVersion(t, "1.2.0")
	w := newWorld(t)
	m := w.addMachine("vps")
	installHarlo(t, m.Home, harloThere("1.1.0", compatibility, "ok"))
	var s session
	if code := remoteVersion(s.io(false, ""), "vps"); code != 0 || s.out.String() != `{"version":"1.1.0","commit":"abc","compatibility":`+itoa(compatibility)+`}`+"\n" {
		t.Fatal(code, s.out.String(), s.err.String())
	}
	var plain session
	if code := remoteVersion(plain.io(true, ""), "vps"); code != 0 || plain.out.String() != "harlo 1.1.0 (commit abc, compatibility "+itoa(compatibility)+")\n" {
		t.Fatal(code, plain.out.String())
	}

	m.State, m.ErrKind, m.ErrMessage = "needs_update", "needs_update", "vps's hc speaks another protocol generation"
	w.save()
	var old session
	if code := remoteVersion(old.io(true, ""), "vps"); code != 0 {
		t.Fatal(code, old.err.String())
	}
	if lines := strings.Split(strings.TrimSpace(old.out.String()), "\n"); len(lines) != 2 || !strings.HasPrefix(lines[1], "vps is behind") {
		t.Errorf("plain: %q", old.out.String())
	}
	var asJSON session
	remoteVersion(asJSON.io(false, ""), "vps")
	var got map[string]any
	if err := json.Unmarshal([]byte(asJSON.out.String()), &got); err != nil || got["version"] != "1.1.0" || got["behind"] != "vps" {
		t.Errorf("json: %v %q", err, asJSON.out.String())
	}
}

func TestExitCodesForAnotherMachine(t *testing.T) {
	for _, c := range []struct {
		name  string
		setup func(t *testing.T, m *fakeMachine)
		code  int
		says  string
	}{
		{"unreachable", func(t *testing.T, m *fakeMachine) {
			m.ErrKind, m.ErrMessage = "unavailable", "vps is unreachable: no route"
		}, 3, "nothing was sent"},
		{"may have run", func(t *testing.T, m *fakeMachine) {
			m.ErrKind, m.ErrMessage = "unavailable", "lost the line to vps during the call"
		}, 4, "may have run"},
		{"not installed", func(t *testing.T, m *fakeMachine) {}, 5, "not installed"},
		{"not built", func(t *testing.T, m *fakeMachine) {
			os.Remove(filepath.Join(installHarlo(t, m.Home, "x"), "cli", "harlo"))
		}, 5, "not built"},
		{"failed", func(t *testing.T, m *fakeMachine) {
			installHarlo(t, m.Home, "#!/bin/sh\necho broke >&2\nexit 7\n")
		}, 7, "broke"},
	} {
		w := newWorld(t)
		m := w.addMachine("vps")
		c.setup(t, m)
		w.save()
		var s session
		code := remoteVersion(s.io(false, ""), "vps")
		if code != c.code || !strings.Contains(s.err.String(), c.says) || c.code != 7 && !strings.Contains(s.err.String(), "vps") {
			t.Errorf("%s: %d %q", c.name, code, s.err.String())
		}
	}
	newWorld(t)
	var s session
	if code := remoteVersion(s.io(false, ""), "nobody"); code != 3 || !strings.Contains(s.err.String(), "nobody") {
		t.Error(code, s.err.String())
	}
}

func TestCommandLine(t *testing.T) {
	for _, c := range []struct {
		args    string
		command string
		want    []string
		machine string
		bad     bool
	}{
		{args: "version --json --machine vps", command: "version", want: []string{"--json"}, machine: "vps"},
		{args: "version --machine vps --json", command: "version", want: []string{"--json"}, machine: "vps"},
		{args: "machine --json add me@vps", command: "machine add", want: []string{"--json"}},
		{args: "machine ls --json", command: "machine ls", want: []string{"--json"}},
		{args: "install --yes --check", command: "install", want: []string{"--yes", "--check"}},
		{args: "update --json --yes", command: "update", want: []string{"--json", "--yes"}},
		{args: "install --machine vps --yes", command: "install", want: []string{"--yes"}, machine: "vps"},
		{args: "update --machine vps", command: "update", machine: "vps"},
		{args: "board --machine vps", bad: true},
		{args: "version --machine", bad: true},
		{args: `version --machine ""`, bad: true},
		{args: `install --machine "" --yes`, bad: true},
		{args: `install --check --machine ""`, bad: true},
		{args: `update --yes --machine ""`, bad: true},
		{args: "version --machine=", bad: true},
		{args: "version --yes", bad: true},
		{args: "machine add", bad: true},
		{args: "machine ls extra", bad: true},
		{args: "machine nope", bad: true},
		{args: "board --json", bad: true},
	} {
		args := strings.Fields(c.args)
		for i := range args {
			if args[i] == `""` { // an empty argument, as an unset shell variable gives
				args[i] = ""
			}
		}
		got, err := parseArgs(args)
		if (err != nil) != c.bad {
			t.Errorf("%q: %v", c.args, err)
			continue
		}
		if c.bad {
			continue
		}
		var flags []string
		for _, f := range strings.Fields(c.args) {
			if got.Flags[f] {
				flags = append(flags, f)
			}
		}
		if got.Command != c.command || !slices.Equal(flags, c.want) || got.Machine != c.machine {
			t.Errorf("%q: %+v", c.args, got)
		}
	}
}

func TestMachineAddPutsWhatIsMissingThereWithoutTheTerminal(t *testing.T) {
	for _, c := range []struct {
		installErr string
		terminal   bool
	}{{"", false}, {"needs_login", true}} {
		w := newWorld(t)
		w.AddErr, w.InstallErr = map[string]string{"me@box": "hc_missing"}, c.installErr
		w.addBox("me@box")
		var s session
		code := machineAdd(s.io(true, "y\n"), "me@box")
		if code != 0 || strings.Contains(s.err.String(), "open the link") != c.terminal {
			t.Errorf("%+v: code %d, said %q", c, code, s.err.String())
		}
	}
}

// Where harlo is, its own install puts there what is missing; only a machine with neither gets ours.
func TestMachineAddLeavesTheSetupToTheHarloThere(t *testing.T) {
	const installs = `echo "hc 0.1.23 installed"; echo "$*" >> "$HOME/ran"; mkdir -p "$HOME/.local/bin"; printf x > "$HOME/.local/bin/hc"; chmod +x "$HOME/.local/bin/hc"; exit 1`
	for name, c := range map[string]struct {
		kind     string
		harlo    string // what its install.sh does; "" when harlo is not there
		hc       bool
		noSSH    bool
		unusable bool // hc offers to put itself there, unseen
		foreign  bool // a harlo outside a checkout
		code     int
		ran      bool
		copied   bool
		says     string
	}{
		"harlo there":                                {kind: "hc_missing", harlo: installs, ran: true},
		"harlo there, needs a login":                 {kind: "needs_login", harlo: installs, ran: true, says: "open the link"},
		"harlo and its setup, a login":               {kind: "needs_login", harlo: installs, hc: true, says: "open the link"},
		"only the setup there, a login":              {kind: "needs_login", hc: true, says: "open the link"},
		"neither, a login":                           {kind: "needs_login", copied: true, says: "open the link"},
		"a setup there that cannot be used, a login": {kind: "needs_login", hc: true, unusable: true, code: 1, says: "the connection was not made"},
		"the install there fails":                    {kind: "hc_missing", harlo: "echo no space left; exit 1", code: 1, says: "no space left"},
		"the look fails":                             {kind: "hc_missing", harlo: installs, noSSH: true, code: 3, says: "not reachable"},
		"harlo there is not in a checkout":           {kind: "hc_missing", foreign: true, code: 1, says: "not in a harlo checkout"},
	} {
		w := newWorld(t)
		w.AddErr = map[string]string{"me@box": c.kind}
		w.Unusable = c.unusable
		home := w.addBox("me@box")
		if c.harlo != "" {
			root := installHarlo(t, home, "#!/bin/sh\n")
			writeExe(t, filepath.Join(root, "cli", "main.go"), "usage: [--yes]")
			writeExe(t, filepath.Join(root, "install.sh"), "#!/bin/sh\n"+c.harlo+"\n")
		}
		if c.hc {
			writeExe(t, filepath.Join(home, ".local", "bin", "hc"), "x")
		}
		if c.foreign {
			writeExe(t, filepath.Join(home, ".local", "bin", "harlo"), "x")
		}
		if c.noSSH {
			w.Boxes = nil
			w.save()
		}
		var s session
		code := machineAdd(s.io(true, "y\n"), "me@box")
		said := s.out.String() + s.err.String()
		ran, _ := os.ReadFile(filepath.Join(home, "ran"))
		if code != c.code || (w.list() != "") != (c.code == 0) || !strings.Contains(said, c.says) || strings.Count(said, "[y/N]") != 1 {
			t.Errorf("%s: code %d, list %q, said %q", name, code, w.list(), said)
		}
		if (string(ran) == "--yes\n") != c.ran || strings.Contains(w.log(), "--install") != c.copied {
			t.Errorf("%s: its install ran with %q, calls: %s", name, ran, w.log())
		}
		if namesHc.MatchString(said) || strings.Contains(said, "copied") {
			t.Errorf("%s names what is hidden: %q", name, said)
		}
	}
}

func TestAFailedAddOrLoginOnTheTerminalShowsNoRawError(t *testing.T) {
	w := newWorld(t)
	w.AddErr, w.InstallErr = map[string]string{"me@box": "needs_login"}, "needs_login"
	w.addMachine("vps").State = "unreachable"
	w.LoginErr = "unreachable"
	short(t, &connectWait, time.Millisecond)
	w.addBox("me@box")
	for name, run := range map[string]func(console) int{
		"add":   func(c console) int { return machineAdd(c, "me@box") },
		"login": func(c console) int { return machineLogin(c, "vps") },
	} {
		var s session
		code := run(s.io(true, "y\n"))
		said := s.out.String() + s.err.String()
		if code != 1 || strings.Contains(said, `"error"`) || namesHc.MatchString(said) {
			t.Errorf("%s: %d %q", name, code, said)
		}
	}
	if !strings.Contains(w.log(), "machine login") {
		t.Errorf("calls: %s", w.log())
	}
}
