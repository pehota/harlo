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
	Path, Name, Repo, Source, Created, Body string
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
		r.Path = path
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
