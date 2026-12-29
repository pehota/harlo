package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
)

// prStateFile is <task dir>/pr/state.json, the watcher's display cache.
type prStateFile struct {
	URL     string `json:"url"`
	Checks  string `json:"checks"`
	Review  string `json:"review"`
	Ignored []struct {
		Author string `json:"author"`
		URL    string `json:"url"`
	} `json:"ignored"`
}

// prReply is one drafted reply of a round's outbox.
type prReply struct {
	Comment json.RawMessage `json:"comment"`
	Class   string          `json:"class"`
	Body    string          `json:"body"`
	Hold    bool            `json:"hold"`
}

// PRRound is one <task dir>/pr/round-<n>.json. Broken: the file is there and cannot be read.
type PRRound struct {
	N       int               `json:"n"`
	Replies []prReply         `json:"replies"`
	Rerun   []json.RawMessage `json:"rerun"`
	Broken  bool              `json:"broken,omitempty"`
}

// replyClasses is the order of the classes on a round's line.
var replyClasses = []string{"fixed", "nit", "answered", "disagreed", "asked", "held"}

// readRounds reads the round files of a task's pr folder, by round number. A missing folder has none.
func readRounds(dir string) []PRRound {
	paths, _ := filepath.Glob(filepath.Join(dir, "round-*.json"))
	var rounds []PRRound
	for _, p := range paths {
		n, err := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(filepath.Base(p), "round-"), ".json"))
		if err != nil {
			continue
		}
		var r PRRound
		b, err := os.ReadFile(p)
		if err != nil || json.Unmarshal(b, &r) != nil {
			r = PRRound{Broken: true}
		}
		r.N = n
		rounds = append(rounds, r)
	}
	sort.Slice(rounds, func(i, j int) bool { return rounds[i].N < rounds[j].N })
	return rounds
}

// roundLine is `round 1: 2 fixed, 1 nit, 1 answered`.
func roundLine(r PRRound) string {
	count := map[string]int{}
	classes := slices.Clone(replyClasses)
	for _, reply := range r.Replies {
		if !slices.Contains(classes, reply.Class) {
			classes = append(classes, reply.Class)
		}
		count[reply.Class]++
	}
	var parts []string
	for _, c := range classes {
		if count[c] > 0 {
			parts = append(parts, strings.TrimSpace(fmt.Sprintf("%d %s", count[c], c)))
		}
	}
	if n := len(r.Rerun); n > 0 {
		parts = append(parts, fmt.Sprintf("%d CI rerun", n))
	}
	if len(parts) == 0 {
		parts = []string{"no replies"}
	}
	return fmt.Sprintf("round %d: %s", r.N, strings.Join(parts, ", "))
}

// heldDrafts are the held replies of the latest round, in full. An older round's hold is not shown:
// what was still open then is drafted again in the latest one.
func heldDrafts(rounds []PRRound) []string {
	if len(rounds) == 0 {
		return nil
	}
	var out []string
	for _, r := range rounds[len(rounds)-1].Replies {
		if !r.Hold {
			continue
		}
		if len(out) > 0 {
			out = append(out, "")
		}
		out = append(out, "comment "+strings.Trim(string(r.Comment), `"`)+":")
		out = append(out, strings.Split(strings.TrimSpace(r.Body), "\n")...)
	}
	return out
}

// prItems are the Summary rows of a task's pull request. A missing or broken file hides its rows.
func prItems(in SummaryInput) []SummaryItem {
	var state prStateFile
	if json.Unmarshal([]byte(in.PRStateJSON), &state) != nil {
		state = prStateFile{}
	}
	var items []SummaryItem
	field := func(label, value string) {
		if value != "" {
			items = append(items, SummaryItem{Label: label, Value: value})
		}
	}
	section := func(label string, lines []string) {
		if len(lines) > 0 {
			items = append(items, SummaryItem{Label: label, Lines: lines})
		}
	}
	url := in.Card.Task.PR
	if url == "" {
		url = state.URL
	}
	field("PR", url)
	field("CI", state.Checks)
	field("Review", strings.ReplaceAll(state.Review, "_", " "))
	section("Held replies", heldDrafts(in.Rounds))
	var ignored []string
	for _, c := range state.Ignored {
		ignored = append(ignored, strings.TrimSpace(c.Author+" "+c.URL))
	}
	section("Comments not acted on", ignored)
	var rounds []string
	for _, r := range in.Rounds {
		if !r.Broken {
			rounds = append(rounds, roundLine(r))
		}
	}
	section("Rounds", rounds)
	return items
}
