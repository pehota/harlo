package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

// updateRepo is a harlo checkout cloned from a bare origin. Its install.sh stands for the real one: it
// records how it was called and leaves a cli/harlo that reports the version and commit it was built from.
type updateRepo struct {
	t    *testing.T
	m    machine
	out  *strings.Builder
	dir  string // the folder above the checkout
	seed string // another clone, which pushes to the origin
}

const fakeInstallSh = `#!/bin/sh
root=$(cd "$(dirname "$0")" && pwd)
echo "$* elsewhere=$HARLO_ELSEWHERE" >>"$root/../installs"
[ ! -e "$root/../install-fails" ] || { echo "the build broke" >&2; exit 7; }
mkdir -p "$root/cli"
commit=$(git -C "$root" rev-parse --short HEAD)
version=$(sh "$root/cli/update.sh" version "$root")
printf '#!/bin/sh\necho '\''{"version": "%s", "commit": "%s", "compatibility": 2}'\''\n' "$version" "$commit" >"$root/cli/harlo"
chmod +x "$root/cli/harlo"
`

func (r updateRepo) git(dir string, args ...string) string {
	r.t.Helper()
	cmd := exec.Command("git", append([]string{"-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid"}, args...)...)
	out, err := cmd.CombinedOutput()
	if err != nil {
		r.t.Fatalf("git %v: %s", args, out)
	}
	return strings.TrimSpace(string(out))
}

func (r updateRepo) commit(dir, file, subject string) {
	r.t.Helper()
	put(r.t, dir+"/"+file, subject+"\n")
	r.git(dir, "add", "-A")
	r.git(dir, "commit", "-qm", subject)
}

// publish adds a commit to the origin.
func (r updateRepo) publish(subject string) {
	r.t.Helper()
	r.commit(r.seed, subject+".txt", subject)
	r.git(r.seed, "push", "-q", "origin", "HEAD:main")
}

// release tags the newest commit of the origin, and only there.
func (r updateRepo) release(tag string) {
	r.t.Helper()
	r.git(r.seed, "tag", "-a", tag, "-m", tag)
	r.git(r.seed, "push", "-q", "origin", tag)
}

// untagged is the version of a commit of the checkout with this many commits up to it and no release.
func untagged(commits int, head string) string {
	return fmt.Sprintf("0.0.0-%d-g%s", commits, head[:7])
}

func (r updateRepo) head() string { return r.git(r.m.Root, "rev-parse", "HEAD") }

func (r updateRepo) installs() string {
	b, _ := os.ReadFile(r.dir + "/installs")
	return string(b)
}

func (r updateRepo) run(args updateArgs) (updateResult, int) {
	r.out.Reset()
	return update(r.m, args, r.out)
}

// newUpdateRepo is a checkout that is installed and level with its origin.
func newUpdateRepo(t *testing.T) updateRepo {
	t.Helper()
	m := scratch(t)
	t.Setenv("PATH", filepath.Dir(m.Home)+"/bin:/bin:"+usrBin())
	r := copyRepo(t, filepath.Dir(m.Home))
	m.Root, m.Log = r.m.Root, r.out
	r.m = m
	return r
}

// repoTemplate is made once, since the git calls take seconds; every test gets its own copy.
var repoTemplate struct {
	once sync.Once
	dir  string
}

// copyRepo puts an origin, a seed clone and an installed checkout into dir.
func copyRepo(t *testing.T, dir string) updateRepo {
	t.Helper()
	repoTemplate.once.Do(func() { repoTemplate.dir = buildRepoTemplate(t) })
	if repoTemplate.dir == "" {
		t.Fatal("no repo template")
	}
	if err := os.CopyFS(dir, os.DirFS(repoTemplate.dir)); err != nil {
		t.Fatal(err)
	}
	for _, clone := range []string{"seed", "checkout"} {
		config := filepath.Join(dir, clone, ".git", "config")
		put(t, config, strings.ReplaceAll(read(t, config), repoTemplate.dir, dir))
	}
	return updateRepo{t: t, out: &strings.Builder{}, dir: dir, seed: dir + "/seed", m: machine{Root: dir + "/checkout"}}
}

func buildRepoTemplate(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "harlo-repo-")
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	r := updateRepo{t: t, dir: dir, seed: dir + "/seed"}
	origin, checkout := dir+"/origin.git", dir+"/checkout"
	r.git(dir, "init", "-q", "--bare", "-b", "main", origin)
	r.git(dir, "init", "-q", "-b", "main", r.seed)
	put(t, r.seed+"/install.sh", fakeInstallSh)
	fakeCheckout(t, r.seed)
	put(t, r.seed+"/cli/update.sh", updateScript)
	put(t, r.seed+"/.gitignore", "cli/harlo\n")
	if err := os.Remove(r.seed + "/cli/harlo"); err != nil {
		t.Fatal(err)
	}
	r.git(r.seed, "add", "-A")
	r.git(r.seed, "commit", "-qm", "chore: start")
	r.git(r.seed, "remote", "add", "origin", origin)
	r.git(r.seed, "push", "-q", "origin", "main")
	r.git(dir, "clone", "-q", origin, checkout)
	if out, err := exec.Command(checkout + "/install.sh").CombinedOutput(); err != nil {
		t.Fatal(string(out))
	}
	os.Remove(dir + "/installs")
	return dir
}

func TestUpdatePullsTheShownCommitsAndInstalls(t *testing.T) {
	r := newUpdateRepo(t)
	before := r.head()
	r.publish("feat: one")
	r.publish("fix: two words")
	put(t, r.m.Root+"/untracked", "does not count")
	t.Setenv("GIT_DIR", r.seed+"/.git")
	res, code := r.run(updateArgs{Yes: true})
	os.Unsetenv("GIT_DIR")
	if code != 0 || !res.OK {
		t.Fatalf("code %d, %s", code, r.out)
	}
	if after := r.head(); after == before || after != r.git(r.seed, "rev-parse", "HEAD") {
		t.Errorf("head %s", after)
	}
	if r.installs() != "--yes elsewhere=\n" {
		t.Errorf("installs %q", r.installs())
	}
	if len(res.Commits) != 2 || !strings.HasSuffix(res.Commits[0], " fix: two words") {
		t.Errorf("commits %q", res.Commits)
	}
	if res.Before != untagged(1, before) || res.After != untagged(3, r.head()) {
		t.Errorf("versions %q -> %q", res.Before, res.After)
	}
	for _, want := range []string{"feat: one", "fix: two words", res.Before, res.After} {
		if !strings.Contains(r.out.String(), want) {
			t.Errorf("no %q in: %s", want, r.out)
		}
	}
}

func TestUpdateRefusesAndChangesNothing(t *testing.T) {
	for name, c := range map[string]struct {
		break_ func(r updateRepo)
		want   []string
	}{
		"edits": {func(r updateRepo) { put(r.t, r.m.Root+"/install.sh", fakeInstallSh+"# mine\n") }, []string{"local edits"}},
		"own commits": {func(r updateRepo) { r.commit(r.m.Root, "mine", "mine") },
			[]string{"1 commit of its own", "push harlo first", "install.sh"}},
		"another branch": {func(r updateRepo) { r.git(r.m.Root, "switch", "-qc", "topic") }, []string{"on topic, not on main"}},
		"detached":       {func(r updateRepo) { r.git(r.m.Root, "switch", "-q", "--detach") }, []string{"not on main"}},
	} {
		t.Run(name, func(t *testing.T) {
			r := newUpdateRepo(t)
			r.publish("feat: new")
			c.break_(r)
			before := r.head()
			res, code := r.run(updateArgs{Yes: true})
			if code != 1 || res.OK {
				t.Errorf("code %d", code)
			}
			for _, want := range append(c.want, r.m.Root) {
				if !strings.Contains(r.out.String(), want) {
					t.Errorf("no %q in: %s", want, r.out)
				}
			}
			if r.head() != before || r.installs() != "" {
				t.Errorf("changed: head %s, installs %q", r.head(), r.installs())
			}
		})
	}
}

func TestUpdateApplyChecksAgain(t *testing.T) {
	r := newUpdateRepo(t)
	r.publish("feat: new")
	look, err := lookHere(r.m.Root)
	if err != nil {
		t.Fatal(err)
	}
	for name, breakIt := range map[string]func(){
		"edits":  func() { put(t, r.m.Root+"/install.sh", fakeInstallSh+"# mine\n") },
		"branch": func() { r.git(r.m.Root, "switch", "-qfc", "topic") },
		"commit": func() { r.git(r.m.Root, "switch", "-qf", "main"); r.commit(r.m.Root, "mine", "mine") },
	} {
		r.git(r.m.Root, "checkout", "-qf", "main")
		r.git(r.m.Root, "reset", "-q", "--hard", "HEAD")
		breakIt()
		before := r.head()
		args := updateScriptArgs("apply", r.m.Root, look.Target)
		if out, err := exec.Command(args[0], args[1:]...).CombinedOutput(); err == nil {
			t.Errorf("%s: applied: %s", name, out)
		}
		if r.head() != before || r.installs() != "" {
			t.Errorf("%s: changed", name)
		}
	}
}

func TestUpdateStopsAtTheConfirmedCommitAlsoPipedToSh(t *testing.T) {
	r := newUpdateRepo(t)
	r.publish("feat: shown")
	look, err := lookHere(r.m.Root)
	if err != nil {
		t.Fatal(err)
	}
	shown := r.git(r.seed, "rev-parse", "HEAD")
	r.publish("feat: later")
	r.git(r.m.Root, "fetch", "-q")
	cmd := exec.Command("sh", "-s", "apply", r.m.Root, look.Target)
	cmd.Stdin = strings.NewReader(updateScript)
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatal(string(out))
	}
	if r.head() != shown || r.installs() != "--yes elsewhere=\n" {
		t.Errorf("head %s, installs %q", r.head(), r.installs())
	}
}

func TestUpdateWithoutAConfirm(t *testing.T) {
	for name, c := range map[string]struct {
		ask    bool
		answer string
		want   string
	}{
		"no terminal": {false, "y\n", "--yes"},
		"declined":    {true, "\n", "restarts"},
	} {
		t.Run(name, func(t *testing.T) {
			r := newUpdateRepo(t)
			r.publish("feat: new")
			before := r.head()
			r.m.Ask, r.m.In = c.ask, strings.NewReader(c.answer)
			if _, code := r.run(updateArgs{}); code != 1 {
				t.Errorf("code %d", code)
			}
			if r.head() != before || r.installs() != "" || !strings.Contains(r.out.String(), c.want) || !strings.Contains(r.out.String(), "feat: new") ||
				namesHc.MatchString(r.out.String()) {
				t.Errorf("installs %q, out: %s", r.installs(), r.out)
			}
		})
	}
	r := newUpdateRepo(t)
	r.publish("feat: new")
	r.m.Ask, r.m.In = true, strings.NewReader("y\n")
	if _, code := r.run(updateArgs{}); code != 0 || r.installs() == "" {
		t.Errorf("confirmed: code %d, %s", code, r.out)
	}
}

func TestUpdateWithNothingMissing(t *testing.T) {
	for name, c := range map[string]struct {
		change   func(r updateRepo)
		installs bool
	}{
		"all current": {func(updateRepo) {}, false},
		"binary of another commit": {func(r updateRepo) {
			put(r.t, r.m.Root+"/cli/harlo", "#!/bin/sh\necho '{\"version\": \"1.0.0\", \"commit\": \"0000000\"}'\n")
		}, true},
		"dev build": {func(r updateRepo) {
			put(r.t, r.m.Root+"/cli/harlo", "#!/bin/sh\necho '{\"version\": \"dev\", \"commit\": \""+r.head()[:7]+"\"}'\n")
		}, true},
		"no binary":    {func(r updateRepo) { os.Remove(r.m.Root + "/cli/harlo") }, true},
		"setup behind": {func(r updateRepo) { put(r.t, r.dir+"/bin/hc", "#!/bin/sh\necho 'hc 0.1.9'\n") }, true},
	} {
		t.Run(name, func(t *testing.T) {
			r := newUpdateRepo(t)
			c.change(r)
			res, code := r.run(updateArgs{Yes: true})
			if code != 0 || !res.OK {
				t.Fatalf("code %d, %s", code, r.out)
			}
			if got := r.installs() != ""; got != c.installs {
				t.Errorf("installed %v: %s", got, r.out)
			}
			if !c.installs && !strings.Contains(r.out.String(), "up to date") {
				t.Errorf("out: %s", r.out)
			}
		})
	}
}

func TestUpdateToAReleaseTaggedAfterTheBuild(t *testing.T) {
	r := newUpdateRepo(t)
	head := r.head()
	r.release("v1.0.0")
	res, code := r.run(updateArgs{Yes: true})
	if code != 0 || !res.OK || res.Before != untagged(1, head) || res.After != "1.0.0" || len(res.Commits) != 0 {
		t.Fatalf("code %d, %+v, %s", code, res, r.out)
	}
	if r.head() != head || r.installs() != "--yes elsewhere=\n" {
		t.Errorf("head %s, installs %q", r.head(), r.installs())
	}
	res, code = r.run(updateArgs{Yes: true})
	if code != 0 || !res.OK || !strings.Contains(r.out.String(), "up to date (1.0.0)") {
		t.Errorf("second run: code %d, %s", code, r.out)
	}
	if r.installs() != "--yes elsewhere=\n" {
		t.Errorf("second run installed: %q", r.installs())
	}
}

func TestUpdateFailures(t *testing.T) {
	r := newUpdateRepo(t)
	r.publish("feat: new")
	put(t, r.dir+"/install-fails", "")
	res, code := r.run(updateArgs{Yes: true})
	if code != 7 || res.OK || !strings.Contains(r.out.String(), "the build broke") {
		t.Errorf("failing install: code %d, %s", code, r.out)
	}
	r.git(r.m.Root, "remote", "set-url", "origin", r.dir+"/gone.git")
	before := r.head()
	res, code = r.run(updateArgs{Yes: true})
	if code != 1 || res.OK || !strings.Contains(r.out.String(), "gone.git") || r.head() != before {
		t.Errorf("failing fetch: code %d, %s", code, r.out)
	}
}

func TestUpdateJSONAndElsewhere(t *testing.T) {
	r := newUpdateRepo(t)
	r.publish("feat: new")
	put(t, r.dir+"/bin/hc", "#!/bin/sh\necho 'hc 0.1.9'\n")
	r.m.Elsewhere = true
	t.Setenv("HARLO_ELSEWHERE", "1")
	res, code := r.run(updateArgs{Yes: true, JSON: true})
	if code != 0 || strings.Contains(r.out.String(), "hc ") {
		t.Errorf("code %d, %s", code, r.out)
	}
	var fields map[string]any
	b, _ := json.Marshal(res)
	json.Unmarshal(b, &fields)
	for _, key := range []string{"ok", "root", "before", "after", "commits"} {
		if _, ok := fields[key]; !ok {
			t.Errorf("no %s in %s", key, b)
		}
	}
	if r.installs() != "--yes elsewhere=1\n" {
		t.Errorf("installs %q", r.installs())
	}
}
