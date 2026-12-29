package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

// Request is one pending Request of the intake queue: a file `<YYYYMMDD-HHMMSS>-<n>.md` in
// INTAKE_DIR with `Key: value` header lines, a blank line, then the user's words. It is a plain
// file written by request.sh, not a task.md, so Go reads it itself.
type Request struct {
	Path    string `json:"path"`
	Name    string `json:"name"`
	Repo    string `json:"repo"`
	Source  string `json:"source"`
	Created string `json:"created"`
	Error   string `json:"error"`
	ID      string `json:"id"`
	Answer  string `json:"answer"`
	Body    string `json:"body"`
	Content string `json:"content"` // the whole file, as the board's popup shows it
}

// parseRequest reads a Request file's content. Only lines before the first blank line are headers.
func parseRequest(name, content string) Request {
	r := Request{Name: name}
	header, body, _ := strings.Cut(content, "\n\n")
	for _, line := range strings.Split(header, "\n") {
		key, value, ok := strings.Cut(line, ": ")
		if !ok {
			continue
		}
		switch key {
		case "Repo":
			r.Repo = value
		case "Source":
			r.Source = value
		case "Created":
			r.Created = value
		case "Error":
			r.Error = value
		case "Id":
			r.ID = value
		case "Answer":
			r.Answer = value
		}
	}
	r.Body = strings.TrimRight(body, "\n")
	return r
}

// readRequests returns the pending Requests of the intake queue, oldest first (by name). The
// sent/ folder is history and a missing folder is an empty queue.
func readRequests(dir string) ([]Request, error) {
	entries, err := os.ReadDir(dir)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var requests []Request
	for _, e := range entries {
		if e.IsDir() || !strings.HasSuffix(e.Name(), ".md") {
			continue
		}
		path := filepath.Join(dir, e.Name())
		content, err := os.ReadFile(path)
		if err != nil {
			continue // dispatched or deleted since the listing
		}
		r := parseRequest(e.Name(), string(content))
		r.Path, r.Content = path, string(content)
		requests = append(requests, r)
	}
	sort.Slice(requests, func(i, j int) bool { return requests[i].Name < requests[j].Name })
	return requests, nil
}

// deleteRequest removes a pending Request file, only while it is still directly in dir
// (INTAKE_DIR): a dispatched one lives in sent/ and is history.
func deleteRequest(dir, path string) error {
	path = filepath.Clean(path)
	if filepath.Dir(path) != filepath.Clean(dir) || !strings.HasSuffix(path, ".md") {
		return fmt.Errorf("not a pending Request of %s: %s", dir, path)
	}
	if err := os.Remove(path); err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return fmt.Errorf("the Request is gone (dispatched or deleted): %s", filepath.Base(path))
		}
		return err
	}
	return nil
}

// requeueRequest moves a failed Request back into the intake queue under the lowest free name of its
// timestamp (never replacing a pending one or a name in sent/), without its Error line. Only a file
// directly in dir/failed can be re-queued.
func requeueRequest(dir, path string) error {
	path = filepath.Clean(path)
	if filepath.Dir(path) != filepath.Join(filepath.Clean(dir), "failed") || !strings.HasSuffix(path, ".md") {
		return fmt.Errorf("not a failed Request of %s: %s", dir, path)
	}
	content, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var kept []string
	header := true
	for _, line := range strings.Split(string(content), "\n") {
		if line == "" {
			header = false
		}
		if header && strings.HasPrefix(line, "Error: ") {
			continue
		}
		kept = append(kept, line)
	}
	name := filepath.Base(path)
	stamp := strings.TrimSuffix(name, ".md")
	if i := strings.LastIndex(stamp, "-"); i > 0 {
		stamp = stamp[:i]
	}
	for n := 1; ; n++ {
		target := filepath.Join(dir, fmt.Sprintf("%s-%d.md", stamp, n))
		if _, err := os.Stat(filepath.Join(dir, "sent", filepath.Base(target))); err == nil {
			continue
		}
		f, err := os.OpenFile(target, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o644)
		if errors.Is(err, os.ErrExist) {
			continue
		}
		if err != nil {
			return err
		}
		_, werr := f.WriteString(strings.Join(kept, "\n"))
		if cerr := f.Close(); werr == nil {
			werr = cerr
		}
		if werr != nil {
			os.Remove(target)
			return werr
		}
		return os.Remove(path)
	}
}

// lastSentAnswer is the text of the newest answer Request for a task in dir/sent (history of the ones
// already dispatched), "" when there is none. Only the 50 newest files are looked at.
func lastSentAnswer(dir, id string) string {
	entries, err := os.ReadDir(filepath.Join(dir, "sent"))
	if err != nil {
		return ""
	}
	for i, n := len(entries)-1, 0; i >= 0 && n < 50; i, n = i-1, n+1 {
		if entries[i].IsDir() || !strings.HasSuffix(entries[i].Name(), ".md") {
			continue
		}
		content, err := os.ReadFile(filepath.Join(dir, "sent", entries[i].Name()))
		if err != nil {
			continue
		}
		if r := parseRequest(entries[i].Name(), string(content)); r.ID == id && r.Answer == "yes" {
			return r.Body
		}
	}
	return ""
}
