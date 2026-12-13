package main

import (
	"fmt"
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
	for i := 0; i < 30; i++ {
		n, _, _ = n.update(tea.KeyPressMsg{Code: tea.KeyDown})
	}
	if !strings.Contains(plainView(n), "▶ /work/repo-30") {
		t.Errorf("after 30 downs the window shows repo-30:\n%s", n.view())
	}
}
