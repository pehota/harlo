package main

import (
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strings"
	"syscall"
	"testing"
)

// artifactWorld is a scratch machine whose delegations folder holds what a test seeds.
func artifactWorld(t *testing.T) Config {
	t.Helper()
	w := newWorld(t)
	dir := filepath.Join(w.dir, "delegations")
	t.Setenv("DELEGATIONS_DIR", dir)
	cfg := testCfg
	cfg.DelegationsDir = dir
	return cfg
}

// artifactTaskIn seeds one task with these files and gives its folder.
func artifactTaskIn(t *testing.T, delegations, id, kind, repo string, files map[string]string) string {
	t.Helper()
	dir := filepath.Join(delegations, id)
	seed(t, filepath.Join(dir, "task.md"), "# "+id+" A task\n\nStatus: done | Updated: 2026-12-12 10:00\nType: "+kind+
		" | Lead: t-"+id+"\nRepo: "+repo+" | Worktree: -\n")
	for name, content := range files {
		seed(t, filepath.Join(dir, name), content)
	}
	return dir
}

func symlink(t *testing.T, to, path string) {
	t.Helper()
	if err := os.Symlink(to, path); err != nil {
		t.Fatal(err)
	}
}

// artifactsRun is one `harlo task artifacts` command line, at a terminal or into a pipe.
func artifactsRun(t *testing.T, tty bool, args ...string) (code int, stdout, stderr string) {
	t.Helper()
	line, err := parseArgs(append([]string{"task", "artifacts"}, args...))
	if err != nil {
		t.Fatal(err)
	}
	var s session
	c := s.io(tty, "")
	c.JSON = line.Flags["--json"] || !tty
	cfg := testCfg // not loadConfig: its three scripts a run would be most of these tests' time
	cfg.DelegationsDir = os.Getenv("DELEGATIONS_DIR")
	code = showArtifacts(c, cfg, line)
	return code, s.out.String(), s.err.String()
}

func artifactList(t *testing.T, id string) []artifact {
	t.Helper()
	code, out, errs := artifactsRun(t, false, id)
	r, err := decodeArtifacts([]byte(out))
	if code != 0 || err != nil || r.Kind != "list" {
		t.Fatal(code, out, errs, err)
	}
	return r.Artifacts
}

func artifactPaths(list []artifact) []string {
	var paths []string
	for _, a := range list {
		paths = append(paths, a.Path)
	}
	return paths
}

func TestArtifactCommandLine(t *testing.T) {
	line, err := parseArgs([]string{"task", "artifacts", "b-1", "--machine", "vps", "--", "-notes.md"})
	if err != nil || line.Operand != "b-1" || line.Path != "-notes.md" || line.Machine != "vps" {
		t.Errorf("%+v %v", line, err)
	}
	for _, args := range [][]string{{"task", "artifacts"}, {"task", "artifacts", "b-1", "a", "b"}, {"task", "show", "b-1", "a"}} {
		if _, err := parseArgs(args); err == nil {
			t.Error("accepted", args)
		}
	}
	artifactWorld(t)
	for _, id := range []string{"r-none", "..", "a/b"} {
		var s session
		line, err := parseArgs([]string{"task", "artifacts", id})
		if code := see(s.io(true, ""), line); err != nil || code != 1 || s.out.String() != "" || s.err.String() == "" {
			t.Error(id, err, code, s.out.String(), s.err.String())
		}
	}
}

func TestArtifactListShowsTheResultsMainFirst(t *testing.T) {
	cfg := artifactWorld(t)
	state := map[string]string{"findings.md": "f", "checks.md": "c", "design.md": "d", "raw/x.txt": "x"}
	with := func(files ...string) map[string]string {
		all := map[string]string{}
		for name, content := range state {
			all[name] = content
		}
		for _, name := range files {
			all[name] = "12345"
		}
		return all
	}
	current := artifactTaskIn(t, cfg.DelegationsDir, "r-new", "research", "-", with("report.md",
		"artifacts/report.md", "artifacts/a.md", "artifacts/sub/x.md", "artifacts/z.md", "artifacts/.DS_Store", "elsewhere/y.md"))
	symlink(t, "../elsewhere", filepath.Join(current, "artifacts", "folder-link"))
	artifactTaskIn(t, cfg.DelegationsDir, "r-old", "research", "-", with("report.md"))
	artifactTaskIn(t, cfg.DelegationsDir, "b-new", "build", "-", with("artifacts/report.md", "artifacts/change", "artifacts/notes.md"))
	artifactTaskIn(t, cfg.DelegationsDir, "r-empty", "research", "-", state)

	for id, want := range map[string][]string{
		"r-new":   {"report.md", "a.md", "sub/x.md", "z.md"},
		"r-old":   {"report.md"},
		"b-new":   {"change", "report.md", "./change", "notes.md"},
		"r-empty": nil,
	} {
		if got := artifactPaths(artifactList(t, id)); !slices.Equal(got, want) {
			t.Errorf("%s: %q, want %q", id, got, want)
		}
	}
	if note := artifactList(t, "b-new")[0].Note; note != "there is no change yet: no checks have run" {
		t.Error(note)
	}
	if _, out, _ := artifactsRun(t, false, "r-empty"); !strings.Contains(out, `"artifacts":[]`) {
		t.Error(out)
	}
	if _, out, _ := artifactsRun(t, true, "r-empty"); out != "no results yet\n" {
		t.Errorf("%q", out)
	}
	seed(t, filepath.Join(current, "artifacts", "b\x1b[31m\n.md"), "1")
	if _, out, _ := artifactsRun(t, true, "r-new"); out != "report.md  5 B\na.md       5 B\nb.md       1 B\nsub/x.md   5 B\nz.md       5 B\n" {
		t.Errorf("%q", out)
	}
}

func TestArtifactContentIsExactPipedAndSafeOnATerminal(t *testing.T) {
	cfg := artifactWorld(t)
	for _, c := range []struct{ name, content, kind, shown, said string }{
		{name: "text.md", content: "a\x1b[31mred\x1b[0m\r\n\ttab\x07 \x1b]0;title\x07é", kind: "text", shown: "ared\n\ttab é"},
		{name: "nul.bin", content: "a\x00b", kind: "binary", said: "nul.bin is binary, 3 B; it lies at "},
		{name: "latin1.txt", content: "caf\xe9", kind: "binary", said: "latin1.txt is binary, 4 B; it lies at "},
		{name: "big.txt", content: strings.Repeat("a", artifactLimit+1), kind: "large", said: "big.txt is too large to show, 1.0 MB; it lies at "},
		{name: "full.txt", content: strings.Repeat("a", artifactLimit), kind: "text", shown: strings.Repeat("a", artifactLimit)},
	} {
		dir := artifactTaskIn(t, cfg.DelegationsDir, "r-a", "research", "-", map[string]string{"artifacts/" + c.name: c.content})
		if code, out, errs := artifactsRun(t, false, "r-a", c.name); code != 0 || out != c.content {
			t.Errorf("%s piped: %d %d bytes %s", c.name, code, len(out), errs)
		}
		_, out, _ := artifactsRun(t, false, "r-a", c.name, "--json")
		r, err := decodeArtifacts([]byte(out))
		wantText := ""
		if c.kind == "text" {
			wantText = c.content
		}
		if err != nil || r.Kind != c.kind || r.Text != wantText || r.Size != int64(len(c.content)) || r.Location != filepath.Join(dir, "artifacts", c.name) {
			t.Errorf("%s --json: %v %s %d %q", c.name, err, r.Kind, r.Size, r.Location)
		}
		code, out, errs := artifactsRun(t, true, "r-a", c.name)
		if c.said == "" && (code != 0 || out != c.shown) {
			t.Errorf("%s on a terminal: %d %.80q %s", c.name, code, out, errs)
		}
		if c.said != "" && (code != 1 || out != "" || !strings.Contains(errs, c.said+filepath.Join(dir, "artifacts", c.name))) {
			t.Errorf("%s on a terminal: %d %.80q %s", c.name, code, out, errs)
		}
	}
}

func TestArtifactNamesAreLookedUpInArtifactsFirst(t *testing.T) {
	cfg := artifactWorld(t)
	dir := artifactTaskIn(t, cfg.DelegationsDir, "r-a", "research", "-", map[string]string{
		"artifacts/report.md": "new", "report.md": "old", "raw/x.txt": "source", "checks.md": "checks",
		"artifacts/change": "a file", "both": "top",
	})
	symlink(t, filepath.Join(t.TempDir(), "gone"), filepath.Join(dir, "artifacts", "both"))
	artifactTaskIn(t, cfg.DelegationsDir, "r-old", "research", "-", map[string]string{"report.md": "old"})
	for _, c := range []struct{ id, name, want string }{
		{"r-a", "report.md", "new"}, {"r-a", "artifacts/report.md", "new"}, {"r-a", "raw/x.txt", "source"},
		{"r-a", "checks.md", "checks"}, {"r-a", "change", "a file"}, {"r-old", "report.md", "old"},
	} {
		if code, out, errs := artifactsRun(t, false, c.id, c.name); code != 0 || out != c.want {
			t.Error(c.id, c.name, code, out, errs)
		}
	}
	// What artifacts/ refuses never falls through to the task folder.
	if code, out, _ := artifactsRun(t, false, "r-a", "both"); code != 1 || out != "" {
		t.Error(code, out)
	}
	if code, _, errs := artifactsRun(t, false, "r-old", "change"); code != 1 || !strings.Contains(errs, "a research task has no code change") {
		t.Error(code, errs)
	}
}

func TestArtifactReportPlaceInSummaryAndShow(t *testing.T) {
	cfg := artifactWorld(t)
	for id, files := range map[string]map[string]string{
		"r-new": {"artifacts/report.md": "found\n", "report.md": "stale\n"},
		"r-old": {"report.md": "found\n"},
	} {
		dir := artifactTaskIn(t, cfg.DelegationsDir, id, "research", "-", files)
		want := filepath.Join(dir, "report.md")
		if id == "r-new" {
			want = filepath.Join(dir, "artifacts", "report.md")
		}
		r, err := readShow(cfg, id)
		if err != nil || r.ReportPath != want || r.Report != "found\n" {
			t.Error(id, err, r.ReportPath, r.Report)
		}
	}
}

func TestArtifactClosedPaths(t *testing.T) {
	cfg := artifactWorld(t)
	outside := filepath.Join(t.TempDir(), "outside")
	seed(t, outside, "secret")
	// Every closed thing lies in artifacts/ too, where the list would show it.
	files := map[string]string{"artifacts/ok.md": "ok", "artifacts/.env.example": "ok"}
	for _, name := range []string{
		"worktree/a.go", "harness/pin.sh", "harness.old/pin.sh", ".git/config", "raw/x.txt",
		"artifacts/trial/.git/config", "artifacts/trial/a.txt", "artifacts/trial/deep/er/f.txt", "artifacts/linked/.git",
		"artifacts/.env", "artifacts/.envrc", "artifacts/env.d/.env.local/a", "artifacts/sub/.Env.production",
	} {
		files[name] = "secret"
	}
	dir := artifactTaskIn(t, cfg.DelegationsDir, "r-a", "research", "-", files)
	in := filepath.Join(dir, "artifacts")
	symlink(t, outside, filepath.Join(in, "link-out"))
	symlink(t, "../../r-a/../../outside", filepath.Join(in, "link-gone"))
	symlink(t, filepath.Dir(outside), filepath.Join(in, "folder-out"))
	symlink(t, "../worktree/a.go", filepath.Join(in, "to-worktree"))
	symlink(t, "../harness/pin.sh", filepath.Join(in, "to-harness"))
	symlink(t, "trial/a.txt", filepath.Join(in, "to-trial"))
	symlink(t, ".env", filepath.Join(in, "to-env"))
	symlink(t, "../ok.md", filepath.Join(in, "trial", "out-of-trial"))
	if err := syscall.Mkfifo(filepath.Join(in, "fifo"), 0o600); err != nil {
		t.Fatal(err)
	}

	if got := artifactPaths(artifactList(t, "r-a")); !slices.Equal(got, []string{".env.example", "ok.md"}) {
		t.Errorf("listed %q", got)
	}
	const outsideIt, checkout, secrets = "is outside the task folder", "checkout: not an artifact", "is a secrets file"
	for name, why := range map[string]string{
		"../r-a/task.md": outsideIt, "raw/../task.md": outsideIt, "..": outsideIt, outside: outsideIt,
		"link-out": outsideIt, "folder-out/outside": outsideIt, "link-gone": "no such artifact",
		"worktree": checkout, "worktree/a.go": checkout, "WorkTree/a.go": checkout, "to-worktree": checkout,
		"harness/pin.sh": "copy of its scripts", "HARNESS.old/pin.sh": "copy of its scripts", "to-harness": "copy of its scripts",
		".git/config": "git checkout", "trial": checkout, "trial/a.txt": checkout, "trial/deep/er/f.txt": checkout,
		"linked": checkout, "to-trial": checkout, "trial/out-of-trial": checkout,
		".env": secrets, ".ENV": secrets, ".envrc": secrets, "env.d/.env.local/a": secrets, "sub/.Env.production": secrets,
		"to-env": secrets, "no/.env": secrets,
		"fifo": "is not a regular file", "raw": "raw is a folder: name a file in it", ".": "is a folder", "nope": "no such artifact",
	} {
		if full, _, err := openable(dir, name); err == nil || !strings.Contains(err.Error(), why) {
			t.Errorf("%s: %q %v, want %q", name, full, err, why)
		}
	}
	// The command refuses them for a terminal, a pipe and JSON alike.
	for _, args := range [][]string{{"r-a", "link-out"}, {"r-a", "trial/a.txt", "--json"}, {"r-a", "worktree/a.go"}} {
		for _, tty := range []bool{true, false} {
			if code, out, errs := artifactsRun(t, tty, args...); code != 1 || out != "" || errs == "" {
				t.Error(args, tty, code, out, errs)
			}
		}
	}
}

// The secrets files are those the hook protects.
func TestArtifactSecretNamesAreTheHooks(t *testing.T) {
	hook := contents("../hooks/env-guard.sh")
	for name, expression := range map[string]string{"env_file": secretsFile, "example": secretsExample} {
		if !strings.Contains(hook, "\n"+name+"='"+expression+"'\n") {
			t.Errorf("hooks/env-guard.sh has another %s", name)
		}
	}
}

// artifactRepo is the one repo of the change cases: a base commit and one branch per task that needs one.
type artifactRepo struct {
	t    *testing.T
	dir  string
	base string
}

func (r artifactRepo) git(args ...string) string {
	r.t.Helper()
	identity := []string{"-C", r.dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"}
	out, err := exec.Command("git", append(identity, args...)...).CombinedOutput()
	if err != nil {
		r.t.Fatal(args, string(out), err)
	}
	return strings.TrimSpace(string(out))
}

// branch commits these files on build/<id>, on top of the base.
func (r artifactRepo) branch(id string, files map[string]string) string {
	r.t.Helper()
	r.git("checkout", "-q", "-B", "build/"+id, r.base)
	for name, content := range files {
		seed(r.t, filepath.Join(r.dir, name), content)
	}
	r.git("add", "-A", "-f")
	r.git("commit", "-q", "--allow-empty", "-m", id)
	sha := r.git("rev-parse", "HEAD")
	r.git("checkout", "-q", "main")
	return sha
}

func TestArtifactChange(t *testing.T) {
	cfg := artifactWorld(t)
	repo := artifactRepo{t: t, dir: t.TempDir()}
	repo.git("init", "-q", "-b", "main")
	seed(t, filepath.Join(repo.dir, "a.txt"), "one\n")
	repo.git("add", "-A")
	repo.git("commit", "-q", "-m", "base")
	repo.base = repo.git("rev-parse", "HEAD")
	// A user's setting that would run a program instead of git's own diff.
	repo.git("config", "diff.external", "false")

	repo.branch("b-open", map[string]string{"a.txt": "two\x1b[31m\n", "config/.env": "TOKEN=hidden\n", ".ENV.local": "KEY=hidden\n"})
	landed := repo.branch("b-landed", map[string]string{"a.txt": "landed\n"})
	repo.git("branch", "-q", "-D", "build/b-landed")
	repo.branch("b-empty", nil)
	repo.branch("b-nocommit", map[string]string{"a.txt": "x\n"})
	repo.branch("b-secret", map[string]string{".env": "TOKEN=hidden\n"})
	repo.branch("b-large", map[string]string{"big.txt": strings.Repeat("line\n", artifactLimit/5+1), ".env": "TOKEN=hidden\n"})
	repo.branch("b-latin", map[string]string{"a.txt": "caf\xe9\n"})

	task := func(id, base, header string) {
		files := map[string]string{}
		if base != "" {
			files["checks.md"] = "# Checks\n\nBase: " + base + "\n"
		}
		dir := artifactTaskIn(t, cfg.DelegationsDir, id, "build", repo.dir, files)
		if header != "" {
			seed(t, filepath.Join(dir, "task.md"), contents(filepath.Join(dir, "task.md"))+header+"\n")
		}
	}
	for _, id := range []string{"b-open", "b-empty", "b-secret", "b-large", "b-latin"} {
		task(id, repo.base, "")
	}
	task("b-landed", repo.base, "Landed: "+landed)
	task("b-nobase", "", "")
	task("b-hostile", "--output="+filepath.Join(repo.dir, "written"), "")
	task("b-badlanded", repo.base, "Landed: --output=x")
	task("b-nobranch", repo.base, "\n## Goal\n\nLanded: "+landed)
	task("b-nocommit", "0123456789abcdef", "")

	for _, c := range []struct{ id, has, note, fails string }{
		{id: "b-open", has: "+two\x1b[31m\n", note: "2 secrets files are left out of the change"},
		{id: "b-landed", has: "+landed\n"},
		{id: "b-empty", fails: "the change is empty"},
		{id: "b-secret", fails: "the change is empty; 1 secrets file is left out of the change"},
		{id: "b-nobase", fails: "there is no change yet: no checks have run"},
		{id: "b-hostile", fails: "the change can no longer be found: checks.md has no usable Base: commit"},
		{id: "b-badlanded", fails: "no Landed: commit"},
		{id: "b-nobranch", fails: "no Landed: commit"},
		{id: "b-nocommit", fails: "the change can no longer be found: the repo has no commit 0123456789abcdef"},
	} {
		code, out, errs := artifactsRun(t, false, c.id, "change")
		if strings.Contains(out+errs, "hidden") {
			t.Errorf("%s shows a secret: %s%s", c.id, out, errs)
		}
		switch {
		case c.has != "":
			if code != 0 || !strings.Contains(out, c.has) || !strings.HasPrefix(out, "diff --git ") || !strings.Contains(errs, c.note) {
				t.Error(c.id, code, out, errs)
			}
		case code != 1 || out != "" || !strings.Contains(errs, c.fails):
			t.Error(c.id, code, out, errs)
		}
	}
	if _, err := os.Stat(filepath.Join(repo.dir, "written")); err == nil {
		t.Error("a Base: value reached git as an option")
	}

	if _, out, errs := artifactsRun(t, true, "b-landed", "change"); !strings.Contains(out, "+landed\n") {
		t.Error(out, errs)
	}
	if code, out, errs := artifactsRun(t, true, "b-latin", "change"); code != 1 || out != "" || !strings.Contains(errs, "change is binary, ") {
		t.Error(code, out, errs)
	}
	code, out, errs := artifactsRun(t, true, "b-large", "change")
	if code != 1 || out != "" || !strings.Contains(errs, "change is too large to show, 1.") ||
		!strings.Contains(errs, "this shows it: 'git' '-C' '"+repo.dir+"'") || !strings.Contains(errs, "':(top,exclude,literal).env'") {
		t.Error(code, out, errs)
	}
	_, out, _ = artifactsRun(t, false, "b-large", "change", "--json")
	var r artifactsReport
	if err := json.Unmarshal([]byte(out), &r); err != nil || r.Kind != "large" || r.Text != "" || r.Size <= artifactLimit {
		t.Error(err, r.Kind, r.Size)
	}
	if _, out, _ := artifactsRun(t, false, "b-large", "change"); int64(len(out)) != r.Size {
		t.Error("piped", len(out), r.Size)
	}
	if note := artifactList(t, "b-landed")[0].Note; note != "1 file changed, 1 insertion(+), 1 deletion(-)" {
		t.Error(note)
	}
}

func TestArtifactsOfAnotherMachine(t *testing.T) {
	a := newActWorld(t)
	dir := filepath.Join(a.vps.Home, ".harlo", "delegations")
	text := "found\x1b[31m\n"
	artifactTaskIn(t, dir, "r-a", "research", "-", map[string]string{
		"artifacts/report.md": text, "artifacts/b.bin": "a\x00b", "raw/x.txt": "x",
	})
	for _, c := range []struct {
		tty       bool
		args      []string
		code      int
		out, said string
	}{
		{args: []string{"r-a"}, out: `"path":"report.md"`},
		{tty: true, args: []string{"r-a"}, out: "b.bin      3 B\n"},
		{args: []string{"r-a", "report.md"}, out: text},
		{tty: true, args: []string{"r-a", "report.md"}, out: "found\n"},
		{args: []string{"r-a", "report.md", "--json"}, out: `"text":"found\u001b[31m\n"`},
		{args: []string{"r-a", "raw"}, code: 1, said: "vps: raw is a folder: name a file in it"},
		{args: []string{"r-a", "b.bin"}, code: 1, said: "vps: b.bin is binary, 3 B; it lies at "},
		{args: []string{"r-a", "b.bin", "--json"}, out: `"kind":"binary"`},
	} {
		code, out, errs := artifactsRun(t, c.tty, append(c.args, "--machine", "vps")...)
		if code != c.code || !strings.Contains(out, c.out) || !strings.Contains(errs, c.said) {
			t.Error(c.args, c.tty, code, out, errs)
		}
		// A file's content arrives with nothing around it.
		if len(c.args) == 2 && c.code == 0 && out != c.out {
			t.Errorf("%q: %q, want %q", c.args, out, c.out)
		}
	}

	installHarlo(t, a.addMachine("old").Home, "#!/bin/sh\necho 'usage: harlo board' >&2\nexit 2\n")
	code, out, errs := artifactsRun(t, true, "r-a", "--machine", "old")
	if code != 5 || out != "" || !strings.Contains(errs, "harlo update --machine old") || strings.Contains(errs, "usage") {
		t.Error(code, out, errs)
	}
}
