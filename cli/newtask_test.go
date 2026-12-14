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

func TestNewTaskHasNoTypeToggleAndAnEmptyPathMeansNoRepo(t *testing.T) {
	n := newNewTask([]string{"/work/a"}, 100, 30)
	if n.stage != stageCwd {
		t.Fatalf("the popup opens on the cwd: stage %d", n.stage)
	}
	v := plainView(n)
	if strings.Contains(v, "research") || strings.Contains(v, "build") {
		t.Errorf("no research/build toggle (the intake decides):\n%s", v)
	}
	if !strings.Contains(v, "empty path: no repo") {
		t.Errorf("the hint says an empty path means no repo:\n%s", v)
	}
	// no repos on the board: the typed row has focus, Enter on it empty goes on without a repo
	empty := newNewTask(nil, 100, 30)
	empty, _ = typeKeys(empty, tea.KeyPressMsg{Code: tea.KeyEnter})
	if empty.stage != stageText || empty.cwd != "" || empty.err != "" {
		t.Errorf("no path goes on without a repo: stage %d cwd %q err %q", empty.stage, empty.cwd, empty.err)
	}
	if !strings.Contains(plainView(empty), "New task in no repo") {
		t.Errorf("the text stage says no repo:\n%s", plainView(empty))
	}
	// a picked repo is the cwd
	dir := t.TempDir()
	picked := newNewTask([]string{dir}, 100, 30)
	picked, _ = typeKeys(picked, tea.KeyPressMsg{Code: tea.KeyEnter})
	if picked.stage != stageText || picked.cwd == "" {
		t.Errorf("a picked repo goes on to the text: stage %d cwd %q", picked.stage, picked.cwd)
	}
	// a typed bad path is still an error
	bad := newNewTask(nil, 100, 30)
	bad.path.SetValue("/does/not/exist")
	bad, _ = typeKeys(bad, tea.KeyPressMsg{Code: tea.KeyEnter})
	if bad.stage != stageCwd || !strings.Contains(bad.err, "not a directory") {
		t.Errorf("a path that is not a directory stays on the cwd: stage %d err %q", bad.stage, bad.err)
	}
}

func TestNewTaskEscCancelsEveryStage(t *testing.T) {
	for _, st := range []newTaskStage{stageCwd, stageText} {
		n := newNewTask(nil, 100, 30)
		n.stage = st
		if _, res := typeKeys(n, tea.KeyPressMsg{Code: tea.KeyEscape}); res != resultCancel {
			t.Errorf("esc at stage %d must cancel", st)
		}
	}
}
