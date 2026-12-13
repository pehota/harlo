package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"

	tea "charm.land/bubbletea/v2"
	"github.com/charmbracelet/x/ansi"
)

func manyRepos(n int) []string {
	repos := make([]string, n)
	for i := range repos {
		repos[i] = fmt.Sprintf("/work/repo-%02d", i)
	}
	return repos
}

func rowsOf(s string) []string { return strings.Split(s, "\n") }

func plainView(n newTask) string { return ansi.Strip(n.view()) }

func TestNewTaskFormObeysTheHeightCap(t *testing.T) {
	for _, maxH := range []int{8, 10, 12, 20} {
		n := newNewTask(manyRepos(50), 100, maxH)
		n.stage = stageCwd
		n.err = "not a directory: /nope"
		for pick := 0; pick <= 50; pick += 7 {
			n.pick = pick
			rows := rowsOf(n.view())
			if len(rows) > maxH {
				t.Errorf("maxH %d pick %d: popup is %d rows", maxH, pick, len(rows))
			}
			v := plainView(n)
			for _, want := range []string{"type a path", "esc cancel", "not a directory"} {
				if !strings.Contains(v, want) {
					t.Errorf("maxH %d pick %d: %q must stay visible:\n%s", maxH, pick, want, v)
				}
			}
			if pick < 50 && maxH >= 12 && !strings.Contains(v, "▶ "+n.repos[pick]) {
				t.Errorf("maxH %d: the picked repo %s must be in the window:\n%s", maxH, n.repos[pick], v)
			}
		}
	}
}

func TestNewTaskTextStageObeysTheHeightCap(t *testing.T) {
	for _, maxH := range []int{8, 10, 14, 30} {
		n := newNewTask(manyRepos(2), 100, maxH)
		n.stage, n.cwd, n.err = stageText, "/work/repo-00", "some error"
		rows := rowsOf(n.view())
		if len(rows) > maxH {
			t.Errorf("maxH %d: text stage is %d rows", maxH, len(rows))
		}
		for _, want := range []string{"esc cancel", "some error"} {
			if !strings.Contains(plainView(n), want) {
				t.Errorf("maxH %d: %q must stay visible", maxH, want)
			}
		}
	}
}

func TestNewTaskPickScrollsTheWindow(t *testing.T) {
	n := newNewTask(manyRepos(50), 100, 12)
	n.stage = stageCwd
	for i := 0; i < 30; i++ {
		n, _, _ = n.update(tea.KeyPressMsg{Code: tea.KeyDown})
	}
	if !strings.Contains(plainView(n), "▶ /work/repo-30") {
		t.Errorf("after 30 downs the window shows repo-30:\n%s", n.view())
	}
}

func TestExpandPathIsAbsolute(t *testing.T) {
	dir := t.TempDir()
	sub := filepath.Join(dir, "repo")
	os.Mkdir(sub, 0o755)
	t.Chdir(dir)
	for _, in := range []string{"repo", "./repo", "repo/", "."} {
		got, err := expandPath(in)
		if err != nil || !filepath.IsAbs(got) {
			t.Errorf("expandPath(%q) = %q, %v: want an absolute path", in, got, err)
		}
	}
	if got, _ := expandPath("repo"); got != sub {
		// macOS temp dirs are symlinks: compare what the path resolves to
		a, _ := filepath.EvalSymlinks(got)
		b, _ := filepath.EvalSymlinks(sub)
		if a != b {
			t.Errorf("expandPath(repo) = %q, want %q", got, sub)
		}
	}
	if _, err := expandPath("nope"); err == nil {
		t.Error("a missing folder is an error")
	}
}

func typeKeys(n newTask, keys ...tea.KeyPressMsg) (newTask, newTaskResult) {
	var res newTaskResult
	for _, k := range keys {
		n, _, res = n.update(k)
	}
	return n, res
}

func TestNewTaskTypeToggleThenCwdThenText(t *testing.T) {
	n := newNewTask([]string{"/work/a"}, 100, 30)
	if n.stage != stageType || n.typ != "research" {
		t.Fatalf("the popup opens on the type toggle, research by default: stage %d typ %q", n.stage, n.typ)
	}
	if v := plainView(n); !strings.Contains(v, "[research]") || strings.Contains(v, "[build]") {
		t.Errorf("research is marked:\n%s", v)
	}
	n, _ = typeKeys(n, tea.KeyPressMsg{Code: tea.KeyTab})
	if n.typ != "build" || !strings.Contains(plainView(n), "[build]") {
		t.Errorf("tab switches to build: %q", n.typ)
	}
	n, _ = typeKeys(n, tea.KeyPressMsg{Code: tea.KeyTab})
	if n.typ != "research" {
		t.Errorf("tab switches back: %q", n.typ)
	}
	n, _ = typeKeys(n, tea.KeyPressMsg{Code: tea.KeyTab}, tea.KeyPressMsg{Code: tea.KeyEnter})
	if n.stage != stageCwd {
		t.Fatalf("Enter on the toggle goes to the cwd: stage %d", n.stage)
	}
	if !strings.Contains(plainView(n), "New build task") {
		t.Errorf("the cwd stage names the type:\n%s", plainView(n))
	}
	// build: the picked repo is the cwd
	dir := t.TempDir()
	n.repos = []string{dir}
	n, _ = typeKeys(n, tea.KeyPressMsg{Code: tea.KeyEnter})
	if n.stage != stageText || n.cwd == "" {
		t.Errorf("a picked repo goes on to the text: stage %d cwd %q", n.stage, n.cwd)
	}
}

func TestBuildNeedsARepoResearchDoesNot(t *testing.T) {
	build := newNewTask(nil, 100, 30)
	build.typ, build.stage = "build", stageCwd
	build, _ = typeKeys(build, tea.KeyPressMsg{Code: tea.KeyEnter})
	if build.stage != stageCwd || !strings.Contains(build.err, "build needs a repo") {
		t.Errorf("a build with no path stays on the cwd with an error: stage %d err %q", build.stage, build.err)
	}
	research := newNewTask(nil, 100, 30)
	research.stage = stageCwd
	research, _ = typeKeys(research, tea.KeyPressMsg{Code: tea.KeyEnter})
	if research.stage != stageText || research.cwd != "" || research.err != "" {
		t.Errorf("research with no path goes on without a repo: stage %d cwd %q err %q", research.stage, research.cwd, research.err)
	}
	if !strings.Contains(plainView(research), "no repo") {
		t.Errorf("the text stage says no repo:\n%s", plainView(research))
	}
}

func TestNewTaskEscCancelsEveryStage(t *testing.T) {
	for _, st := range []newTaskStage{stageType, stageCwd, stageText} {
		n := newNewTask(nil, 100, 30)
		n.stage = st
		if _, res := typeKeys(n, tea.KeyPressMsg{Code: tea.KeyEscape}); res != resultCancel {
			t.Errorf("esc at stage %d must cancel", st)
		}
	}
}
