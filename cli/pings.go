package main

import (
	"errors"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// Ping is one line of the board's inbox, DELEGATIONS_DIR/.pings: `<YYYY-MM-DD HH:MM:SS><TAB><id><TAB><text>`,
// appended by ping.sh for tasks whose `Ping:` is `board`.
type Ping struct {
	Time string `json:"time"`
	ID   string `json:"id"`
	Text string `json:"text"`
}

// parsePings reads the inbox: one ping per line. A line that does not split into three fields is still a
// ping (its whole text), so the line count the seen file holds stays the ping count.
func parsePings(content string) []Ping {
	var pings []Ping
	for _, line := range strings.Split(strings.TrimRight(content, "\n"), "\n") {
		if content == "" {
			break
		}
		f := strings.SplitN(line, "\t", 3)
		if len(f) < 3 {
			pings = append(pings, Ping{Text: line})
			continue
		}
		pings = append(pings, Ping{Time: f[0], ID: f[1], Text: f[2]})
	}
	return pings
}

// readPings returns the inbox and how many of its lines were seen: .pings.seen holds that count (0 when
// missing, not a number, or more than the inbox has: it was truncated, so all its lines are new).
func readPings(dir string) (pings []Ping, seen int, err error) {
	b, err := os.ReadFile(filepath.Join(dir, ".pings"))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, 0, err
	}
	pings = parsePings(string(b))
	if s, err := os.ReadFile(filepath.Join(dir, ".pings.seen")); err == nil {
		seen, _ = strconv.Atoi(strings.TrimSpace(string(s)))
	}
	if seen > len(pings) { // the inbox was truncated: every line in it is new
		seen = 0
	}
	return pings, max(0, seen), nil
}

// markPingsSeen records that the first n lines of the inbox were seen. The count never goes down (another
// board may have seen more) and never passes the lines there are.
func markPingsSeen(dir string, n int) error {
	pings, seen, err := readPings(dir) // seen is 0 when the inbox was truncated
	if err != nil {
		return err
	}
	seen = max(seen, min(n, len(pings)))
	return os.WriteFile(filepath.Join(dir, ".pings.seen"), []byte(strconv.Itoa(seen)+"\n"), 0o644)
}

// newestFirst returns the pings newest first, without changing the input.
func newestFirst(pings []Ping) []Ping {
	out := make([]Ping, len(pings))
	for i, p := range pings {
		out[len(pings)-1-i] = p
	}
	return out
}

// shouldRing says whether the bell rings: lines past the last seen one that the board has not rung for.
func shouldRing(total, seen, rung int) bool {
	return total > seen && total > rung
}

// pingLine is how a ping reads in the popup: `<id> · <text>`.
func pingLine(p Ping) string {
	if p.ID == "" {
		return p.Text
	}
	return p.ID + " · " + p.Text
}
