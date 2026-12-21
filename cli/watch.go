package main

import (
	"os"
	"path/filepath"
	"strings"
	"time"

	tea "charm.land/bubbletea/v2"
	"github.com/fsnotify/fsnotify"
)

// debounceWait is how long a burst of events is gathered into one reload. One task.md replace is
// five events within about 50 ms.
const debounceWait = 100 * time.Millisecond

// eventMsg says something changed; debounceMsg ends the wait that gathers a burst.
type (
	eventMsg    struct{}
	debounceMsg struct{}
)

// watcher turns file changes under the delegations and intake folders into signals on events.
// Any source (the folder watches here, hc events) feeds the same channel with signal.
type watcher struct {
	cfg    Config
	fs     *fsnotify.Watcher
	events chan struct{}
	done   chan struct{}
}

// startWatch watches DELEGATIONS_DIR and each task folder in it, INTAKE_DIR and its failed/ and sent/.
// A folder that is missing is left to the fallback tick.
func startWatch(cfg Config) (*watcher, error) {
	fs, err := fsnotify.NewWatcher()
	if err != nil {
		return nil, err
	}
	w := &watcher{cfg: cfg, fs: fs, events: make(chan struct{}, 1), done: make(chan struct{})}
	w.addTree(cfg.DelegationsDir)
	w.addTree(cfg.IntakeDir)
	go w.run()
	return w, nil
}

// signal asks for a reload; signals that arrive while one is pending merge into it.
func (w *watcher) signal() {
	select {
	case w.events <- struct{}{}:
	default:
	}
}

// Close stops the watch.
func (w *watcher) Close() {
	w.fs.Close()
	<-w.done
}

// addTree watches dir and the folders directly in it. The watches are not recursive, so a folder
// that appears later is added on its create event.
func (w *watcher) addTree(dir string) {
	if w.fs.Add(dir) != nil {
		return
	}
	entries, _ := os.ReadDir(dir)
	for _, e := range entries {
		if e.IsDir() {
			w.fs.Add(filepath.Join(dir, e.Name()))
		}
	}
}

func (w *watcher) run() {
	defer close(w.done)
	for {
		select {
		case ev, ok := <-w.fs.Events:
			if !ok {
				return
			}
			if w.relevant(ev) {
				w.signal()
			}
		case _, ok := <-w.fs.Errors:
			if !ok {
				return
			}
			w.signal() // an overflow may have dropped events: reload once
		}
	}
}

// relevant says whether a change is one the board shows. A new folder is added to the watch
// before the signal, so the reload that follows sees what was written into it.
func (w *watcher) relevant(ev fsnotify.Event) bool {
	if ev.Op == fsnotify.Chmod {
		return false
	}
	dir, name := filepath.Dir(ev.Name), filepath.Base(ev.Name)
	if strings.Contains(name, ".tmp.") || strings.HasPrefix(name, ".tmp") {
		return false
	}
	delegations, intake := filepath.Clean(w.cfg.DelegationsDir), filepath.Clean(w.cfg.IntakeDir)
	switch {
	case dir == delegations:
		if name == ".pings" {
			return true
		}
		return w.folderChange(ev, name != ".pings.seen")
	case dir == intake:
		if name == "failed" || name == "sent" {
			return w.folderChange(ev, true)
		}
		return strings.HasSuffix(name, ".md")
	case dir == filepath.Join(intake, "failed"), dir == filepath.Join(intake, "sent"):
		return strings.HasSuffix(name, ".md")
	case filepath.Dir(dir) == delegations:
		return name == "task.md"
	}
	return false
}

// folderChange handles a create or remove of a folder: a created one is watched.
func (w *watcher) folderChange(ev fsnotify.Event, wanted bool) bool {
	if !wanted || !ev.Has(fsnotify.Create) && !ev.Has(fsnotify.Remove) {
		return false
	}
	if ev.Has(fsnotify.Create) {
		if info, err := os.Stat(ev.Name); err != nil || !info.IsDir() {
			return false
		}
		w.fs.Add(ev.Name)
	}
	return true
}

// waitForEvent blocks until a source signals, then returns one eventMsg. Update issues it again.
func waitForEvent(events <-chan struct{}) tea.Cmd {
	return func() tea.Msg {
		<-events
		return eventMsg{}
	}
}

func debounceCmd() tea.Cmd {
	return tea.Tick(debounceWait, func(time.Time) tea.Msg { return debounceMsg{} })
}
