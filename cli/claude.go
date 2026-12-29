// Everything harlo knows about Claude Code: which parts it takes and where, the hook entries of its
// settings.json, and its login. Another agent would get a file like this one.
package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"
)

const claudeInstaller = "curl -fsSL https://claude.ai/install.sh | bash"

// claudeParts is one link per skill folder, agent file and hook of the checkout.
func claudeParts(m machine) ([]link, error) {
	var links []link
	for _, kind := range []struct {
		part, dir string
		folders   bool
	}{{"skill", "skills", true}, {"agent", "agents", false}, {"hook", "hooks", false}} {
		entries, err := os.ReadDir(filepath.Join(m.Root, kind.dir))
		if err != nil {
			return nil, err
		}
		for _, e := range entries {
			name := e.Name()
			if strings.HasPrefix(name, ".") || e.IsDir() != kind.folders || kind.part == "hook" && strings.HasPrefix(name, "test-") {
				continue
			}
			links = append(links, link{
				Part: kind.part,
				Name: name,
				Rel:  filepath.Join(kind.dir, name),
				Dest: filepath.Join(m.Home, ".claude", kind.dir, name),
			})
		}
	}
	return links, nil
}

// hookAt is where a hook runs: an event and an optional matcher.
type hookAt struct{ Event, Matcher string }

type hook struct {
	Name string
	At   hookAt
}

func (a hookAt) String() string { return strings.TrimSpace(a.Event + " " + a.Matcher) }

const headerMark = "# harlo-hook"

var headerLine = regexp.MustCompile(`^# harlo-hook: ([A-Z][A-Za-z]+)(?: +(\S+))?$`)

// hookHeader reads the one `# harlo-hook: <Event> <matcher>` line of a hook file.
func hookHeader(body string) (hookAt, error) {
	var found []string
	for line := range strings.Lines(body) {
		if strings.HasPrefix(line, headerMark) {
			found = append(found, strings.TrimRight(line, " \t\r\n"))
		}
	}
	if len(found) != 1 {
		return hookAt{}, fmt.Errorf("needs exactly one header line `%s: <Event> <matcher>`, has %d", headerMark, len(found))
	}
	parts := headerLine.FindStringSubmatch(found[0])
	if parts == nil {
		return hookAt{}, fmt.Errorf("bad header line %q, want `%s: <Event> <matcher>`", found[0], headerMark)
	}
	return hookAt{Event: parts[1], Matcher: parts[2]}, nil
}

// claudeHooks plans the settings.json entries of the linked hooks: blockers, or one item per hook and
// the step that writes the file.
func claudeHooks(m machine, p *plan, links []link) {
	var hooks []hook
	for _, l := range links {
		if l.Part != "hook" {
			continue
		}
		path := filepath.Join(m.Root, l.Rel)
		body, err := os.ReadFile(path)
		if err == nil {
			var at hookAt
			if at, err = hookHeader(string(body)); err == nil {
				hooks = append(hooks, hook{l.Name, at})
				continue
			}
		}
		p.block(installItem{Part: "hook", Name: l.Name, Path: path, Detail: err.Error()})
	}

	path := filepath.Join(m.Home, ".claude", "settings.json")
	blocked := func(err error) {
		p.block(installItem{Part: "settings", Name: "settings.json", Path: path, Detail: err.Error(), Fix: "repair the file by hand"})
	}
	file, err := readSettings(path)
	if err != nil {
		blocked(err)
		return
	}
	states, err := mergeHooks(file.doc, m.Home, hooks)
	if err != nil {
		blocked(err)
		return
	}
	var changing []*installItem
	for _, h := range hooks {
		entry := h.At.String() + " entry"
		it := installItem{Part: "settings", Name: h.Name, Path: path, State: states[h.Name], Detail: entry}
		switch it.State {
		case stateMissing:
			it.Detail, it.done = "no "+entry, "added the "+entry
		case stateDifferent:
			it.Detail, it.done = "an entry outside "+h.At.String(), "moved to the "+entry
		}
		if it.State != stateOK {
			it.Fix = filepath.Join(m.Root, "install.sh")
		}
		if added := p.add(it); added.State != stateOK {
			changing = append(changing, added)
		}
	}
	if len(changing) > 0 {
		p.steps = append(p.steps, step{items: changing, run: file.write})
	}
}

type settingsFile struct {
	path     string // settings.json
	target   string // the file it is, or links to
	original []byte // nil when there is none
	mode     fs.FileMode
	doc      *node
}

func readSettings(path string) (*settingsFile, error) {
	f := &settingsFile{path: path, target: path, mode: 0o644, doc: &node{kind: '{'}}
	for range 40 {
		to, err := os.Readlink(f.target)
		if err != nil {
			break
		}
		if !filepath.IsAbs(to) {
			to = filepath.Join(filepath.Dir(f.target), to)
		}
		f.target = to
	}
	info, err := os.Stat(f.target)
	if errors.Is(err, fs.ErrNotExist) {
		return f, nil
	}
	if err != nil {
		return nil, err
	}
	if !info.Mode().IsRegular() {
		return nil, errors.New("is not a regular file")
	}
	f.mode = info.Mode().Perm()
	if f.original, err = os.ReadFile(f.target); err != nil {
		return nil, err
	}
	if f.doc, err = parseJSON(f.original); err != nil {
		return nil, fmt.Errorf("is not valid JSON: %w", err)
	}
	return f, nil
}

// write backs the file up next to settings.json, then replaces it in one step. The checks of the plan
// run between the read and this, so a file that another program changed meanwhile stays as it is.
func (f *settingsFile) write() error {
	now, err := os.ReadFile(f.target)
	if err != nil && !errors.Is(err, fs.ErrNotExist) {
		return err
	}
	if (err == nil) != (f.original != nil) || !bytes.Equal(now, f.original) {
		return errors.New("changed while install ran, left as it is: run install again")
	}
	if f.original != nil {
		if err := f.backup(); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(filepath.Dir(f.target), 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(f.target), ".settings.json.harlo-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	_, err = tmp.Write(formatJSON(f.doc, f.original))
	if err := errors.Join(err, tmp.Chmod(f.mode), tmp.Sync(), tmp.Close()); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), f.target)
}

// backup writes the file as it was to a new name; it never overwrites an earlier backup.
func (f *settingsFile) backup() error {
	base := f.path + ".harlo-backup-" + time.Now().Format("20060102-150405")
	name := base
	for n := 2; ; n++ {
		out, err := os.OpenFile(name, os.O_WRONLY|os.O_CREATE|os.O_EXCL, f.mode)
		if errors.Is(err, fs.ErrExist) {
			name = fmt.Sprintf("%s-%d", base, n)
			continue
		}
		if err != nil {
			return err
		}
		_, err = out.Write(f.original)
		return errors.Join(err, out.Close())
	}
}

// entryAt is one hook entry of settings.json and the group that holds it.
type entryAt struct {
	event        string
	group, entry *node
}

// hookEntries checks the shape of the hooks in settings.json and lists every entry.
func hookEntries(doc *node) ([]entryAt, error) {
	if doc.kind != '{' {
		return nil, errors.New("is not a JSON object")
	}
	events := doc.get("hooks")
	if events == nil {
		return nil, nil
	}
	if events.kind != '{' {
		return nil, errors.New(`"hooks" is not an object`)
	}
	var all []entryAt
	for _, event := range events.members {
		if event.val.kind != '[' {
			return nil, fmt.Errorf("hooks.%s is not a list", event.key)
		}
		for _, group := range event.val.elems {
			if group.kind != '{' {
				return nil, fmt.Errorf("hooks.%s has a group that is not an object", event.key)
			}
			if matcher := group.get("matcher"); matcher != nil {
				if _, ok := matcher.text(); !ok {
					return nil, fmt.Errorf("hooks.%s has a matcher that is not text", event.key)
				}
			}
			list := group.get("hooks")
			if list == nil {
				continue
			}
			if list.kind != '[' {
				return nil, fmt.Errorf("hooks.%s has a group whose hooks are not a list", event.key)
			}
			for _, entry := range list.elems {
				if entry.kind != '{' {
					return nil, fmt.Errorf("hooks.%s has a hook that is not an object", event.key)
				}
				all = append(all, entryAt{event.key, group, entry})
			}
		}
	}
	return all, nil
}

// runsHook says whether a settings.json command runs the installed hook of this name, however the
// path is written. A harlo entry is known by this, never by the group it is in.
func runsHook(command, home, name string) bool {
	path := strings.TrimSpace(command)
	for _, shell := range []string{"bash ", "/bin/bash "} {
		path = strings.TrimSpace(strings.TrimPrefix(path, shell))
	}
	path = strings.NewReplacer(`"`, "", `'`, "").Replace(path)
	for _, prefix := range []string{"~/", "$HOME/", "${HOME}/"} {
		if rest, ok := strings.CutPrefix(path, prefix); ok {
			path = home + "/" + rest
		}
	}
	return path == home+"/.claude/hooks/"+name
}

func sameMatcher(a, b string) bool {
	every := func(m string) bool { return m == "" || m == "*" }
	return a == b || every(a) && every(b)
}

// mergeHooks edits doc so that each hook has its entry under its event and matcher, and says per hook
// whether it was there (ok), absent (missing) or elsewhere (different). Only harlo's entries move.
func mergeHooks(doc *node, home string, hooks []hook) (map[string]string, error) {
	states := map[string]string{}
	for _, h := range hooks {
		all, err := hookEntries(doc)
		if err != nil {
			return nil, err
		}
		var right bool
		var wrong []entryAt
		for _, e := range all {
			command, _ := e.entry.get("command").text()
			if !runsHook(command, home, h.Name) {
				continue
			}
			matcher, _ := e.group.get("matcher").text()
			if e.event == h.At.Event && sameMatcher(matcher, h.At.Matcher) {
				right = true
			} else {
				wrong = append(wrong, e)
			}
		}
		for _, e := range wrong {
			removeEntry(doc, e)
		}
		switch {
		case len(wrong) > 0:
			states[h.Name] = stateDifferent
		case right:
			states[h.Name] = stateOK
		default:
			states[h.Name] = stateMissing
		}
		if right {
			continue
		}
		var entry *node
		if len(wrong) > 0 {
			entry = wrong[0].entry
		} else {
			entry = &node{kind: '{'}
			entry.set("type", stringNode("command"))
			entry.set("command", stringNode(`bash "$HOME/.claude/hooks/`+h.Name+`"`))
		}
		addGroup(doc, h.At, entry)
	}
	return states, nil
}

// removeEntry takes an entry out of its group, and the group out of its event when that left it empty.
func removeEntry(doc *node, e entryAt) {
	list := e.group.get("hooks")
	list.elems = slices.DeleteFunc(list.elems, func(n *node) bool { return n == e.entry })
	if len(list.elems) == 0 {
		event := doc.get("hooks").get(e.event)
		event.elems = slices.DeleteFunc(event.elems, func(n *node) bool { return n == e.group })
	}
}

// addGroup appends a group of harlo's own.
func addGroup(doc *node, at hookAt, entry *node) {
	events := doc.get("hooks")
	if events == nil {
		events = doc.set("hooks", &node{kind: '{'})
	}
	event := events.get(at.Event)
	if event == nil {
		event = events.set(at.Event, &node{kind: '['})
	}
	group := &node{kind: '{'}
	if at.Matcher != "" {
		group.set("matcher", stringNode(at.Matcher))
	}
	group.set("hooks", &node{kind: '[', elems: []*node{entry}})
	event.elems = append(event.elems, group)
}

// claudeLoggedIn reads the JSON of `claude auth status`. It only says that a credential is configured,
// so a login past its end date counts as logged out. The JSON holds the user's email: never print it.
func claudeLoggedIn(status []byte, now time.Time) bool {
	var login struct {
		LoggedIn       bool       `json:"loggedIn"`
		LoginExpiresAt *time.Time `json:"loginExpiresAt"`
	}
	if json.Unmarshal(status, &login) != nil || !login.LoggedIn {
		return false
	}
	return login.LoginExpiresAt == nil || login.LoginExpiresAt.After(now)
}

// claudeChecks reports whether Claude Code is there and logged in.
func claudeChecks(p *plan) {
	if !p.tool("claude", claudeInstaller) {
		return
	}
	login := installItem{Part: "login", Name: "claude", State: stateOK}
	out, err := output("claude", "auth", "status")
	if err != nil || !claudeLoggedIn(out, time.Now()) {
		login.State, login.Detail, login.Fix = stateMissing, "not logged in", "claude auth login"
	}
	p.add(login)
}
