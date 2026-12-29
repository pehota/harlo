// The line above the footer for a machine that needs attention (docs/delegation/machines.md §3, Machine
// lines). One line per machine: its most blocking cause.
package main

import (
	"fmt"
	"strings"

	"charm.land/lipgloss/v2"
)

// The colour of a machine's name by the state of its connection, and the sign before it.
var (
	connColours = map[connState]string{connOK: "6", connReconnecting: "3", connOffline: "1"}
	connSigns   = map[connState]string{connReconnecting: "↻ ", connOffline: "○ "}
)

// machineLine is one line: name is its coloured start, rest what follows. key is the key that helps, "u"
// or "a", "" when none does.
type machineLine struct {
	machine          string
	name, colour     string
	rest, key, state string
	here             bool // u updates this machine
}

func (l machineLine) plain() string { return l.name + l.rest }

// view is the line cut to the width, its name in colour.
func (l machineLine) view(width int) string {
	text := cutEllipsis(l.plain(), width)
	rest, whole := strings.CutPrefix(text, l.name)
	if !whole {
		rest, l.name = "", text
	}
	if l.colour == "" {
		return l.name + rest
	}
	return lipgloss.NewStyle().Foreground(lipgloss.Color(l.colour)).Render(l.name) + rest
}

func (m model) machineLines() []machineLine {
	var lines []machineLine
	for _, r := range m.fleet {
		if l, ok := r.line(); ok {
			lines = append(lines, l)
		}
	}
	return lines
}

// line is the line of a machine; ok is false for a healthy one.
func (r *remoteMachine) line() (machineLine, bool) {
	l := machineLine{machine: r.id, name: connSigns[r.conn] + r.hc.Name, colour: connColours[r.conn]}
	// say words the line; state is the short word for the machine popup.
	say := func(state, key, text string) (machineLine, bool) {
		l.state, l.key, l.rest = state, key, text
		return l, true
	}
	switch {
	case !r.known:
		l.name, l.colour = r.id, ""
		return say("unknown", "", ": unknown · harlo machine rm "+r.id)
	case r.conn == connOffline:
		switch r.offline {
		case "needs_login":
			return say("needs login", "a", ": needs login · a log in")
		case string(notInstalled):
			return say("harlo not installed", "u", ": harlo not installed · u install")
		case "needs_update":
			return say("incompatible harlo", "u", ": incompatible harlo · u update")
		}
		return say("unreachable", "a", ": unreachable · a log in")
	case r.conn == connReconnecting:
		return say("reconnecting", "", "")
	case r.failure != "":
		return say("harlo ls failed", "", ": harlo ls failed: "+r.failure)
	case r.other:
		fix := "u update"
		if l.here = r.hereIsOlder(); l.here {
			fix = "u update this machine"
		}
		return say("incompatible harlo", "u", ": incompatible harlo"+r.versions()+" · "+fix)
	case r.claude == loggedOut:
		return say("Claude is logged out", "a", ": Claude is logged out · a log in")
	case r.watchFailed != "":
		return say("no watcher", "", ": cannot start the watcher: "+r.watchFailed)
	case r.snap == nil:
		return l, false
	case r.snap.NeedsUpdate:
		return say("harlo needs an update", "u", ": harlo needs an update · u update")
	}
	here := buildVersion()
	switch compareVersions(r.version, here) {
	case orderThereOlder:
		return say("older version", "u", fmt.Sprintf(": harlo runs an older version (%s → %s) · u update", release(r.version), release(here)))
	case orderThereNewer:
		l.here = true
		return say("newer version", "u", fmt.Sprintf(": harlo runs a newer version (%s ← %s) · u update this machine", release(r.version), release(here)))
	case orderOther:
		return say("another version", "u", fmt.Sprintf(": harlo runs another version (%s, here %s) · u update", r.version.Version, here.Version))
	}
	if len(r.snap.Errors) > 0 {
		return say("cannot read all", "", ": "+strings.Join(r.snap.Errors, "; "))
	}
	return l, false
}

func release(v versionInfo) string { return strings.TrimSpace(v.Version + " " + v.Commit) }

// hereIsOlder: of two harlo that do not fit together this machine's is the older one.
func (r *remoteMachine) hereIsOlder() bool {
	return r.other && r.missing == "" && r.version.Version != "" && compareVersions(r.version, buildVersion()) == orderThereNewer
}

// versions is ` (there → here)` of an incompatible pair, the arrow towards the newer one; "" when the
// version there is not known.
func (r *remoteMachine) versions() string {
	if r.version.Version == "" {
		return ""
	}
	arrow := "→"
	if r.hereIsOlder() {
		arrow = "←"
	}
	return fmt.Sprintf(" (%s %s %s)", r.version.Version, arrow, buildVersion().Version)
}
