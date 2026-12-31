// The artifacts of a task: what it produced, listed and read from its own folder and nowhere else
// (`harlo task artifacts`, here and with --machine; docs/delegation/machines.md §2). Read-only.
package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"unicode"
	"unicode/utf8"

	"github.com/charmbracelet/x/ansi"
)

// artifactLimit is the most of one artifact a terminal, JSON and so the board and another machine are given.
const artifactLimit = 1 << 20

// changeArtifact is the name of a build's code change, which is no file.
const changeArtifact = "change"

// artifactsDir is the folder of a task for its results: whatever is in it is one.
const artifactsDir = "artifacts"

// The names hooks/env-guard.sh protects: its two expressions, which a test reads from the hook.
const (
	secretsFile    = `(^|[^A-Za-z0-9_.-])\.env(rc)?(\.[A-Za-z0-9_-]+)?([^A-Za-z0-9_-]|$)`
	secretsExample = `\.env\.(example|sample|template)`
)

var (
	secretsPattern = regexp.MustCompile(secretsFile)
	examplePattern = regexp.MustCompile(secretsExample)
	commitID       = regexp.MustCompile(`^[0-9a-f]{7,64}$`)
)

// artifact is one row of the list.
type artifact struct {
	Path string `json:"path"` // as it is named to read it
	Kind string `json:"kind"` // "file" or "change"
	Size int64  `json:"size"`
	Note string `json:"note"` // change: how much changed, or why there is none
}

// artifactsReport is what `harlo task artifacts --json` prints: the list, or one artifact.
type artifactsReport struct {
	versionInfo
	ID        string     `json:"id"`
	Path      string     `json:"path"`
	Location  string     `json:"location"` // where it lies on the machine of the task
	Kind      string     `json:"kind"`     // "list", "text", "binary" or "large"
	Size      int64      `json:"size"`
	Text      string     `json:"text"`
	Note      string     `json:"note"`
	Artifacts []artifact `json:"artifacts"`
}

// ---- what is closed -------------------------------------------------------------

func secretName(name string) bool {
	return secretsPattern.MatchString(examplePattern.ReplaceAllString(strings.ToLower(name), ""))
}

// closedName says why the clean path rel below the task folder dir is no artifact by its names, "" when
// they allow it. Names compare without case: macOS opens `.ENV` and `Worktree` too.
func closedName(dir, rel string) string {
	if rel == "." {
		return ""
	}
	parts := strings.Split(rel, string(filepath.Separator))
	switch {
	case strings.EqualFold(parts[0], "worktree"):
		return "is a code checkout"
	case strings.EqualFold(parts[0], "harness"), strings.EqualFold(parts[0], "harness.old"):
		return "is harlo's own copy of its scripts"
	}
	for i, part := range parts {
		switch {
		case strings.EqualFold(part, ".git"):
			return "is part of a git checkout"
		case secretName(part):
			return "is a secrets file"
		}
		if _, err := os.Lstat(filepath.Join(dir, filepath.Join(parts[:i+1]...), ".git")); err == nil {
			return "is in a code checkout"
		}
	}
	return ""
}

// errOutside and errFolder are refusals of a path that the caller words with the path.
var (
	errOutside = errors.New("is outside the task folder")
	errFolder  = errors.New("is a folder: name a file in it")
)

// leaves reports a path that a name alone takes out of the task folder.
func leaves(path string) bool {
	return filepath.IsAbs(path) || slices.Contains(strings.Split(filepath.ToSlash(path), "/"), "..")
}

// named is the path below the task folder that the name of an artifact means: in artifacts/ when it is
// there, else in the task folder, as the report of an older task and a source that a report cites.
func named(dir, name string) string {
	if !leaves(name) {
		in := artifactsDir + string(filepath.Separator) + name
		if _, err := os.Lstat(filepath.Join(dir, in)); err == nil {
			return in
		}
	}
	return name
}

// reportFile is where the report of a task lies, when it has one.
func reportFile(dir string) string { return filepath.Join(dir, named(dir, "report.md")) }

// openable is the file that path names in the task folder dir, or why it is no artifact. The list, the
// read and so the board ask only this. It checks the path as it lies and again with symlinks resolved.
func openable(dir, path string) (string, fs.FileInfo, error) {
	refuse := func(why error) (string, fs.FileInfo, error) {
		return "", nil, fmt.Errorf("%s %w", safeName(path), why)
	}
	if leaves(path) {
		return refuse(errOutside)
	}
	rel := filepath.Clean(named(dir, path))
	if why := closedName(dir, rel); why != "" {
		return refuse(fmt.Errorf("%s: not an artifact", why))
	}
	root, err := filepath.EvalSymlinks(dir)
	if err != nil {
		return "", nil, errors.New(causeOf(err))
	}
	full, err := filepath.EvalSymlinks(filepath.Join(root, rel))
	if err != nil {
		return refuse(errors.New("is not there: no such artifact"))
	}
	real, err := filepath.Rel(root, full)
	if err != nil || real == ".." || strings.HasPrefix(real, ".."+string(filepath.Separator)) {
		return refuse(errOutside)
	}
	if why := closedName(root, real); why != "" {
		return refuse(fmt.Errorf("%s: not an artifact", why))
	}
	info, err := os.Stat(full)
	switch {
	case err != nil:
		return "", nil, errors.New(causeOf(err))
	case info.IsDir():
		return refuse(errFolder)
	case !info.Mode().IsRegular(): // a fifo, a socket or a device is never opened
		return refuse(errors.New("is not a regular file: not an artifact"))
	}
	return full, info, nil
}

// ---- the task -------------------------------------------------------------------

type artifactTask struct {
	id, dir string
	kind    string // build or research
	repo    string
}

func openArtifactTask(cfg Config, id string) (artifactTask, error) {
	t := artifactTask{id: id, dir: filepath.Join(cfg.DelegationsDir, id)}
	if !fileExists(filepath.Join(t.dir, "task.md")) {
		return t, fmt.Errorf("no task %s on this machine", id)
	}
	fields, err := readHeaderFields(cfg, []string{id}, []string{"Type", "Repo"})
	if err != nil {
		return t, errors.New(causeOf(err))
	}
	t.kind, t.repo = fields[id]["Type"], fields[id]["Repo"]
	if rest, ok := strings.CutPrefix(t.repo, "~"); ok {
		home, _ := os.UserHomeDir()
		t.repo = home + rest
	}
	return t, nil
}

// list is the results of the task, the main one first: the change of a build, report.md, then what else
// lies in artifacts/.
func (t artifactTask) list() ([]artifact, error) {
	out := []artifact{}
	if t.kind == "build" {
		out = append(out, artifact{Path: changeArtifact, Kind: changeArtifact, Note: t.changeSummary()})
	}
	others, err := t.results()
	if err != nil {
		return nil, errors.New(causeOf(err))
	}
	for _, name := range append([]string{"report.md"}, others...) {
		_, info, err := openable(t.dir, name)
		if err != nil {
			continue // missing, a folder or closed
		}
		path := name
		if t.kind == "build" && name == changeArtifact {
			path = "./" + name
		}
		out = append(out, artifact{Path: path, Kind: "file", Size: info.Size()})
	}
	return out, nil
}

// results are the names of what lies in artifacts/ beside report.md, by path. A symlink to a folder is
// not followed, and a closed folder is not walked.
func (t artifactTask) results() ([]string, error) {
	root := filepath.Join(t.dir, artifactsDir)
	var names []string
	err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
		switch {
		case errors.Is(err, fs.ErrNotExist) && path == root:
			return nil // an older task
		case err != nil:
			return err
		case entry.IsDir():
			if rel, err := filepath.Rel(t.dir, path); err != nil || closedName(t.dir, rel) != "" {
				return fs.SkipDir
			}
			return nil
		}
		name, err := filepath.Rel(root, path)
		if err == nil && name != "." && name != "report.md" && entry.Name() != ".DS_Store" {
			names = append(names, name)
		}
		return err
	})
	slices.Sort(names)
	return names, err
}

// file is openable for a name the user typed: a `change` that no file answers is the code change, which
// only a build has.
func (t artifactTask) file(path string) (string, fs.FileInfo, error) {
	full, info, err := openable(t.dir, path)
	if err != nil && path == changeArtifact {
		err = errors.New("a research task has no code change")
	}
	return full, info, err
}

// isChange reports that path asks for the diff of a build.
func (t artifactTask) isChange(path string) bool {
	return path == changeArtifact && t.kind == "build"
}

// readArtifacts is the list of a task, or one artifact as far as JSON, a terminal and the board take it.
func readArtifacts(cfg Config, id, path string) (artifactsReport, error) {
	r := artifactsReport{versionInfo: buildVersion(), ID: id, Path: path}
	t, err := openArtifactTask(cfg, id)
	if err != nil {
		return r, err
	}
	switch {
	case path == "":
		r.Kind, r.Location = "list", t.dir
		r.Artifacts, err = t.list()
		return r, err
	case t.isChange(path):
		return t.readChange(r)
	}
	full, info, err := t.file(path)
	if err != nil {
		return r, err
	}
	r.Location, r.Size = filepath.Join(t.dir, named(t.dir, path)), info.Size()
	if r.Size > artifactLimit { // known before it is read
		r.Kind = "large"
		return r, nil
	}
	body, err := os.ReadFile(full)
	if err != nil {
		return r, errors.New(causeOf(err))
	}
	r.holds(body)
	return r, nil
}

// holds puts the content into the report, or says that it cannot be shown.
func (r *artifactsReport) holds(body []byte) {
	if isBinary(body) {
		r.Kind = "binary"
		return
	}
	r.Kind, r.Text = "text", string(body)
}

// isBinary: neither a terminal nor JSON can carry it as it is.
func isBinary(b []byte) bool { return bytes.IndexByte(b, 0) >= 0 || !utf8.Valid(b) }

// copyArtifact writes an artifact as it is, whatever it holds and however large: what a pipe gets.
func copyArtifact(c console, cfg Config, id, path string) error {
	t, err := openArtifactTask(cfg, id)
	if err != nil {
		return err
	}
	if t.isChange(path) {
		change, err := t.change()
		if err != nil {
			return err
		}
		if note := change.leftOut(); note != "" {
			fmt.Fprintln(c.Err, "harlo:", note)
		}
		return change.diff(context.Background(), c.Out)
	}
	full, _, err := t.file(path)
	if err != nil {
		return err
	}
	f, err := os.Open(full)
	if err != nil {
		return errors.New(causeOf(err))
	}
	defer f.Close()
	_, err = io.Copy(c.Out, f)
	return err
}

// ---- the change of a build ------------------------------------------------------

// codeChange is the diff of a build.
type codeChange struct {
	repo, span string   // span is <base>..<end>
	secrets    []string // the changed secrets files, which the diff leaves out
}

// ownLine is the value of the first line of text that starts with `<key>:`.
func ownLine(text, key string) string {
	for line := range strings.Lines(text) {
		if value, ok := strings.CutPrefix(line, key+":"); ok {
			return strings.TrimSpace(value)
		}
	}
	return ""
}

func taskFile(dir, name string) string {
	body, _ := os.ReadFile(filepath.Join(dir, name)) // a missing file holds no line
	return string(body)
}

// change finds the diff of a build by the rule of scorecard.sh: from the Base: of checks.md to build/<id>, and once
// that branch is deleted to the Landed: commit of task.md.
func (t artifactTask) change() (codeChange, error) {
	var none codeChange
	gone := func(why string) (codeChange, error) {
		return none, errors.New("the change can no longer be found: " + why)
	}
	base := ownLine(taskFile(t.dir, "checks.md"), "Base")
	if base == "" {
		return none, errors.New("there is no change yet: no checks have run")
	}
	// Both ends come from files: only a commit id may reach git, never an option.
	if !commitID.MatchString(base) {
		return gone("checks.md has no usable Base: commit")
	}
	if _, err := os.Stat(t.repo); err != nil || !filepath.IsAbs(t.repo) {
		return gone("the repo " + safeName(t.repo) + " is not there")
	}
	commit := func(rev string) bool {
		return gitTo(context.Background(), io.Discard, t.repo, "rev-parse", "-q", "--verify", rev+"^{commit}") == nil
	}
	end := "build/" + t.id
	if !commit("refs/heads/" + end) {
		header, _, _ := strings.Cut(taskFile(t.dir, "task.md"), "\n## ")
		if end = ownLine(header, "Landed"); !commitID.MatchString(end) {
			return gone("the branch build/" + t.id + " is gone and task.md names no Landed: commit")
		}
	}
	for _, rev := range []string{base, end} {
		if !commit(rev) {
			return gone("the repo has no commit " + rev)
		}
	}
	change := codeChange{repo: t.repo, span: base + ".." + end}
	var names bytes.Buffer
	if err := change.git(context.Background(), &names, "--name-only", "-z", "--no-renames"); err != nil {
		return gone(causeOf(err))
	}
	changed := strings.Split(strings.TrimSuffix(names.String(), "\x00"), "\x00")
	for _, name := range changed {
		if slices.ContainsFunc(strings.Split(name, "/"), secretName) {
			change.secrets = append(change.secrets, name)
		}
	}
	if names.Len() == 0 || len(change.secrets) == len(changed) {
		return none, errors.New(strings.TrimSuffix("the change is empty; "+change.leftOut(), "; "))
	}
	return change, nil
}

// diffArgs keeps the user's git config from starting a program or from showing the files of a submodule.
func (c codeChange) diffArgs(options ...string) []string {
	args := append([]string{"diff", "--no-ext-diff", "--no-textconv", "--no-color", "--submodule=short"}, options...)
	return append(args, c.span, "--")
}

func (c codeChange) excluded() []string {
	var out []string
	for _, path := range c.secrets {
		out = append(out, ":(top,exclude,literal)"+path)
	}
	return out
}

func (c codeChange) git(ctx context.Context, w io.Writer, options ...string) error {
	return gitTo(ctx, w, c.repo, append(c.diffArgs(options...), c.excluded()...)...)
}

// diff writes the change without its secrets files.
func (c codeChange) diff(ctx context.Context, w io.Writer) error { return c.git(ctx, w) }

func (c codeChange) leftOut() string {
	switch n := len(c.secrets); n {
	case 0:
		return ""
	case 1:
		return "1 secrets file is left out of the change"
	default:
		return fmt.Sprintf("%d secrets files are left out of the change", n)
	}
}

// command is the git command that shows the change, for one too large to print.
func (c codeChange) command() string {
	words := append([]string{"git", "-C", c.repo}, c.diffArgs()...)
	words = append(words, c.excluded()...)
	return shellWords(words)
}

func gitTo(ctx context.Context, w io.Writer, repo string, args ...string) error {
	cmd := exec.CommandContext(ctx, "git", append([]string{"-C", repo}, args...)...)
	var stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = w, &stderr
	cmd.WaitDelay = cmdWaitDelay
	if err := cmd.Run(); err != nil {
		return failure(ctx, failedCall{Err: err, Stderr: stderr.String(), Command: "git"})
	}
	return nil
}

// changeSummary is the note of the change's row.
func (t artifactTask) changeSummary() string {
	change, err := t.change()
	if err != nil {
		return err.Error()
	}
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	var stat bytes.Buffer
	if err := change.git(ctx, &stat, "--shortstat"); err != nil {
		return causeOf(err)
	}
	summary := strings.TrimSpace(stat.String())
	if note := change.leftOut(); note != "" {
		summary += "; " + note
	}
	return summary
}

// capped keeps the first artifactLimit bytes written to it and counts all of them.
type capped struct {
	kept  bytes.Buffer
	total int64
}

func (c *capped) Write(p []byte) (int, error) {
	c.total += int64(len(p))
	c.kept.Write(p[:max(0, min(len(p), artifactLimit-c.kept.Len()))])
	return len(p), nil
}

func (t artifactTask) readChange(r artifactsReport) (artifactsReport, error) {
	change, err := t.change()
	if err != nil {
		return r, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	var out capped
	if err := change.diff(ctx, &out); err != nil {
		return r, errors.New("the change can no longer be found: " + causeOf(err))
	}
	r.Location, r.Size, r.Note = change.repo, out.total, change.leftOut()
	switch {
	case out.total > artifactLimit:
		r.Kind = "large"
		r.Note = strings.TrimSuffix("this shows it: "+change.command()+"; "+r.Note, "; ")
	default:
		r.holds(out.kept.Bytes())
	}
	return r, nil
}

// ---- for a person ---------------------------------------------------------------

// safeText is text from a file without what could drive the terminal that shows it.
func safeText(s string) string {
	return strings.Map(func(r rune) rune {
		if unicode.IsControl(r) && r != '\n' && r != '\t' {
			return -1
		}
		return r
	}, ansi.Strip(s))
}

// safeName is a name from disk on one line.
func safeName(s string) string {
	return strings.NewReplacer("\n", "", "\t", "").Replace(safeText(s))
}

func humanSize(n int64) string {
	switch {
	case n < 1<<10:
		return fmt.Sprintf("%d B", n)
	case n < 1<<20:
		return fmt.Sprintf("%d KB", n>>10)
	}
	return fmt.Sprintf("%.1f MB", float64(n)/(1<<20))
}

// unprintable says what an artifact that is not shown is, how large, and where it lies.
func (r artifactsReport) unprintable() string {
	what := "binary"
	if r.Kind == "large" {
		what = "too large to show"
	}
	where := "it lies at " + safeName(r.Location)
	if r.Path == changeArtifact {
		where = safeName(r.Note)
		if r.Kind == "binary" {
			where = "it is in " + safeName(r.Location)
		}
	}
	return fmt.Sprintf("%s is %s, %s; %s", safeName(r.Path), what, humanSize(r.Size), where)
}

// artifactLines are the rows of a list: the path, then its size or what the change holds.
func artifactLines(list []artifact) []string {
	width := 0
	for _, a := range list {
		width = max(width, runeLen(safeName(a.Path)))
	}
	var lines []string
	for _, a := range list {
		about := humanSize(a.Size)
		if a.Kind == changeArtifact {
			about = safeName(a.Note)
		}
		lines = append(lines, padRunes(safeName(a.Path), width)+"  "+about)
	}
	return lines
}

const noResults = "no results yet"

// writeArtifacts is a report for a person at a terminal.
func writeArtifacts(c console, r artifactsReport) error {
	switch r.Kind {
	case "list":
		for _, line := range artifactLines(r.Artifacts) {
			fmt.Fprintln(c.Out, line)
		}
		if len(r.Artifacts) == 0 {
			fmt.Fprintln(c.Out, noResults)
		}
	case "text":
		io.WriteString(c.Out, safeText(r.Text))
		writeNote(c, r)
	default:
		return errors.New(r.unprintable())
	}
	return nil
}

func writeNote(c console, r artifactsReport) {
	if r.Note != "" {
		fmt.Fprintln(c.Err, "harlo:", safeName(r.Note))
	}
}

// ---- the command ----------------------------------------------------------------

// artifactArgs is the command line that asks another machine.
func artifactArgs(id, path string) []string {
	if path == "" {
		return []string{"task", "artifacts", id}
	}
	return []string{"task", "artifacts", id, "--", path}
}

func decodeArtifacts(stdout []byte) (artifactsReport, error) {
	var r artifactsReport
	_, err := decodeReport(stdout, &r)
	return r, err
}

// showArtifacts is `harlo task artifacts`. The list is JSON when piped, as every command's output. An
// artifact's content is not: a pipe gets it as it is, and only --json wraps it.
func showArtifacts(c console, cfg Config, line commandLine) int {
	raw := false // the content goes to a pipe as it is
	if line.Path != "" {
		asked := line.Flags["--json"]
		raw, c.JSON = c.JSON && !asked, asked
	}
	if line.Machine != "" {
		return c.fromThere(line.Machine, artifactArgs(line.Operand, line.Path), func(out []byte) error {
			r, err := decodeArtifacts(out)
			switch {
			case err != nil:
				return err
			case raw && r.Kind == "text":
				io.WriteString(c.Out, r.Text)
				writeNote(c, r)
				return nil
			}
			return writeArtifacts(c, r)
		})
	}
	var err error
	if raw {
		err = copyArtifact(c, cfg, line.Operand, line.Path)
	} else {
		var r artifactsReport
		r, err = readArtifacts(cfg, line.Operand, line.Path)
		switch {
		case err != nil:
		case c.JSON:
			c.print(r, "")
		default:
			err = writeArtifacts(c, r)
		}
	}
	if err != nil {
		return c.fail(err)
	}
	return 0
}
