package main

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	tea "charm.land/bubbletea/v2"
)

func watchedDirs(t *testing.T) (Config, *watcher) {
	t.Helper()
	root := t.TempDir()
	cfg := Config{DelegationsDir: filepath.Join(root, "delegations"), IntakeDir: filepath.Join(root, "intake")}
	for _, d := range []string{cfg.DelegationsDir, filepath.Join(cfg.DelegationsDir, "t1"), cfg.IntakeDir, filepath.Join(cfg.IntakeDir, "failed"), filepath.Join(cfg.IntakeDir, "sent")} {
		if err := os.MkdirAll(d, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(cfg.DelegationsDir, "t1", "task.md"), []byte("a"), 0o644); err != nil {
		t.Fatal(err)
	}
	w, err := startWatch(cfg)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(w.Close)
	return cfg, w
}

func write(t *testing.T, path, content string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(content), 0o644); err != nil {
		t.Fatal(err)
	}
}

// signalled reports whether the channel gets a signal within 10 seconds.
func signalled(w *watcher) bool {
	select {
	case <-w.events:
		return true
	case <-time.After(10 * time.Second):
		return false
	}
}

// quiet drains what is pending, then reports that nothing more comes.
func quiet(w *watcher) bool {
	time.Sleep(100 * time.Millisecond)
	for {
		select {
		case <-w.events:
		default:
			select {
			case <-w.events:
				return false
			case <-time.After(100 * time.Millisecond):
				return true
			}
		}
	}
}

func TestWatchSignals(t *testing.T) {
	cases := map[string]func(t *testing.T, cfg Config){
		"task.md replaced by rename": func(t *testing.T, cfg Config) {
			tmp := filepath.Join(cfg.DelegationsDir, "t1", "task.md.tmp.1")
			write(t, tmp, "b")
			if err := os.Rename(tmp, filepath.Join(cfg.DelegationsDir, "t1", "task.md")); err != nil {
				t.Fatal(err)
			}
		},
		"task.md written in place": func(t *testing.T, cfg Config) {
			write(t, filepath.Join(cfg.DelegationsDir, "t1", "task.md"), "c")
		},
		"new task folder": func(t *testing.T, cfg Config) {
			if err := os.Mkdir(filepath.Join(cfg.DelegationsDir, "t2"), 0o755); err != nil {
				t.Fatal(err)
			}
		},
		"new Request": func(t *testing.T, cfg Config) {
			write(t, filepath.Join(cfg.IntakeDir, "20261221-1.md"), "x")
		},
		"file into failed": func(t *testing.T, cfg Config) {
			write(t, filepath.Join(cfg.IntakeDir, "failed", "20261221-1.md"), "x")
		},
		"file into sent": func(t *testing.T, cfg Config) {
			write(t, filepath.Join(cfg.IntakeDir, "sent", "20261221-1.md"), "x")
		},
		"new ping": func(t *testing.T, cfg Config) {
			write(t, filepath.Join(cfg.DelegationsDir, ".pings"), "p\n")
		},
	}
	for name, act := range cases {
		t.Run(name, func(t *testing.T) {
			cfg, w := watchedDirs(t)
			act(t, cfg)
			if !signalled(w) {
				t.Fatal("no signal")
			}
		})
	}
}

func TestWatchPingAppendSignals(t *testing.T) {
	cfg, w := watchedDirs(t)
	write(t, filepath.Join(cfg.DelegationsDir, ".pings"), "p\n")
	if !signalled(w) || !quiet(w) {
		t.Fatal("first ping")
	}
	f, err := os.OpenFile(filepath.Join(cfg.DelegationsDir, ".pings"), os.O_APPEND|os.O_WRONLY, 0o644)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	f.WriteString("q\n")
	if !signalled(w) {
		t.Fatal("append gave no signal")
	}
}

func TestWatchFollowsFoldersThatAppearLater(t *testing.T) {
	cfg, w := watchedDirs(t)
	if err := os.Mkdir(filepath.Join(cfg.DelegationsDir, "t2"), 0o755); err != nil {
		t.Fatal(err)
	}
	if !signalled(w) || !quiet(w) {
		t.Fatal("new folder")
	}
	write(t, filepath.Join(cfg.DelegationsDir, "t2", "task.md"), "z")
	if !signalled(w) {
		t.Fatal("task.md in the new folder gave no signal")
	}
}

func TestWatchFollowsFailedCreatedLater(t *testing.T) {
	cfg, w := watchedDirs(t)
	if err := os.Remove(filepath.Join(cfg.IntakeDir, "failed")); err != nil {
		t.Fatal(err)
	}
	if !signalled(w) || !quiet(w) {
		t.Fatal("remove failed")
	}
	if err := os.Mkdir(filepath.Join(cfg.IntakeDir, "failed"), 0o755); err != nil {
		t.Fatal(err)
	}
	if !signalled(w) || !quiet(w) {
		t.Fatal("create failed")
	}
	write(t, filepath.Join(cfg.IntakeDir, "failed", "r.md"), "x")
	if !signalled(w) {
		t.Fatal("file in the new failed/ gave no signal")
	}
}

func TestWatchIgnoresSeenAndTempNames(t *testing.T) {
	cfg, w := watchedDirs(t)
	if !quiet(w) {
		t.Fatal("not quiet at start")
	}
	write(t, filepath.Join(cfg.DelegationsDir, ".pings.seen"), "1")
	write(t, filepath.Join(cfg.DelegationsDir, "t1", "task.md.tmp.9"), "x")
	write(t, filepath.Join(cfg.DelegationsDir, "t1", "goal.txt"), "x")
	write(t, filepath.Join(cfg.IntakeDir, "20261221-1.md.tmp.9"), "x")
	write(t, filepath.Join(cfg.IntakeDir, ".tmp.20261221-1"), "x")
	if !quiet(w) {
		t.Fatal("an ignored name gave a signal")
	}
}

func TestWatchMissingIntakeDirIsLeftToTheTick(t *testing.T) {
	root := t.TempDir()
	cfg := Config{DelegationsDir: root, IntakeDir: filepath.Join(root, "none")}
	w, err := startWatch(cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer w.Close()
}

func TestEventArmsOneDebounceAndRearmsTheWait(t *testing.T) {
	m := newModel(testCfg, "mbp")
	m.events = make(chan struct{}, 1)
	m.loading = false
	next, cmd := m.Update(eventMsg{})
	m = next.(model)
	if !m.debouncing || cmd == nil {
		t.Fatal("first event must arm the debounce")
	}
	next, _ = m.Update(eventMsg{})
	m = next.(model)
	if !m.debouncing {
		t.Fatal("burst keeps one debounce")
	}
	next, cmd = m.Update(debounceMsg{})
	m = next.(model)
	if m.debouncing || !m.loading || cmd == nil {
		t.Fatalf("debounce must start one load: debouncing=%v loading=%v", m.debouncing, m.loading)
	}
}

func TestDebounceDuringLoadQueuesOneReload(t *testing.T) {
	m := newModel(testCfg, "mbp") // loading: true
	next, _ := m.Update(debounceMsg{})
	if !next.(model).reload {
		t.Fatal("a signal during a load must queue a reload")
	}
}

func TestWaitForEventReturnsEventMsg(t *testing.T) {
	ch := make(chan struct{}, 1)
	ch <- struct{}{}
	var msg tea.Msg = waitForEvent(ch)()
	if _, ok := msg.(eventMsg); !ok {
		t.Fatalf("got %T", msg)
	}
}
