package main

import (
	"bufio"
	"context"
	"encoding/json"
	"strings"
	"sync"
	"time"
)

// Timing of the hc events streams; vars so tests can shorten them.
var (
	eventsLiveness   = 45 * time.Second // no line for this long (three missed heartbeats): restart the stream
	eventsBackoffMin = time.Second      // wait before a restart, doubled after each one without a snapshot
	eventsBackoffMax = 30 * time.Second
)

// changingEvents are the hc event types that change which cards and leads exist or how they show.
// heartbeat only proves the stream is alive.
var changingEvents = map[string]bool{
	"created": true, "finished": true, "removed": true, "lost": true,
	"restarted": true, "labels": true, "status": true, "missed": true,
}

// startHCEvents follows `hc events --json` in each session and calls signal for every change.
// The returned func stops the streams.
func startHCEvents(sessions []string, signal func()) (stop func()) {
	ctx, cancel := context.WithCancel(context.Background())
	var wg sync.WaitGroup
	for _, session := range sessions {
		wg.Add(1)
		go func() {
			defer wg.Done()
			followEvents(ctx, session, signal)
		}()
	}
	return func() {
		cancel()
		wg.Wait()
	}
}

// followEvents keeps one stream running until ctx ends. Every restart signals one reload,
// since changes during the gap were not seen.
func followEvents(ctx context.Context, session string, signal func()) {
	backoff := eventsBackoffMin
	for ctx.Err() == nil {
		if streamEvents(ctx, session, signal) {
			backoff = eventsBackoffMin
		}
		if ctx.Err() != nil {
			return
		}
		signal()
		select {
		case <-ctx.Done():
			return
		case <-time.After(backoff):
		}
		backoff = min(backoff*2, eventsBackoffMax)
	}
}

// streamEvents runs one `hc events --json` until it ends, fails, goes quiet or ctx ends.
// It reports whether a snapshot arrived, which resets the backoff.
func streamEvents(ctx context.Context, session string, signal func()) (gotSnapshot bool) {
	runCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	cmd := hcCommandContext(runCtx, session, "events", "--json")
	out, err := cmd.StdoutPipe()
	if err != nil || cmd.Start() != nil {
		return false
	}
	defer cmd.Wait()
	defer cancel() // kills the process before Wait

	lines := make(chan string)
	go func() {
		defer close(lines)
		sc := bufio.NewScanner(out)
		sc.Buffer(make([]byte, 64*1024), 16*1024*1024)
		for sc.Scan() {
			select {
			case lines <- sc.Text():
			case <-runCtx.Done():
				return
			}
		}
	}()

	timer := time.NewTimer(eventsLiveness)
	defer timer.Stop()
	first := true
	for {
		select {
		case line, ok := <-lines:
			if !ok {
				return gotSnapshot
			}
			if !timer.Stop() {
				select {
				case <-timer.C:
				default:
				}
			}
			timer.Reset(eventsLiveness)
			if first {
				first = false
				gotSnapshot = true
				signal()
				continue
			}
			if eventChanges(line) {
				signal()
			}
		case <-timer.C:
			return gotSnapshot
		case <-ctx.Done():
			return gotSnapshot
		}
	}
}

// eventChanges says whether a stream line is an event the board shows: a notification of a
// changing type, not about a terminal on another machine (`machine/t7`). A snapshot line
// (the one after `missed`) counts too.
func eventChanges(line string) bool {
	var msg struct {
		Method string `json:"method"`
		Params struct {
			Type     string          `json:"type"`
			Terminal json.RawMessage `json:"terminal"`
		} `json:"params"`
		Terminals json.RawMessage `json:"terminals"`
	}
	if json.Unmarshal([]byte(line), &msg) != nil {
		return false
	}
	if msg.Terminals != nil {
		return true
	}
	if msg.Method != "event" || !changingEvents[msg.Params.Type] {
		return false
	}
	var terminal string
	if json.Unmarshal(msg.Params.Terminal, &terminal) == nil && strings.Contains(terminal, "/") {
		return false
	}
	return true
}
