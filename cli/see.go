// The commands that show one machine and the smaller actions on it: `harlo task ls|show|artifacts`,
// `lead attach`, `pings seen` and `watcher start`, here and with --machine (docs/delegation/machines.md §2).
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"strconv"
	"strings"
	"time"
)

// see runs one of these commands.
func see(c console, line commandLine) int {
	// Set when this run was asked for by another machine. What it starts (the watcher, and so the leads)
	// must not believe the same of itself.
	os.Unsetenv("HARLO_ELSEWHERE")
	switch line.Command {
	case "task show", "lead attach", "task artifacts":
		if !validID(line.Operand) {
			return c.fail(fmt.Errorf("%q is not a task id", line.Operand))
		}
	case "pings seen":
		if n, err := strconv.Atoi(line.Operand); err != nil || n < 0 {
			return badUsage(fmt.Sprintf("%q is not a count", line.Operand))
		}
	}
	cfg, err := loadConfig()
	if err != nil {
		return c.fail(errors.New(causeOf(err)))
	}
	switch line.Command {
	case "task ls":
		return listTasks(c, cfg, line.Machine)
	case "task show":
		return showTask(c, cfg, line)
	case "task artifacts":
		return showArtifacts(c, cfg, line)
	case "lead attach":
		if err := (&chat{cfg: cfg, machine: line.Machine, id: line.Operand, console: c}).Run(); err != nil {
			return c.fail(err)
		}
		return 0
	case "pings seen":
		n, _ := strconv.Atoi(line.Operand)
		return pingsSeen(c, cfg, n, line.Machine)
	}
	return watcherStart(c, cfg, line.Machine)
}

// validID: a task id names one folder.
func validID(id string) bool {
	return id != "" && id != "." && id != ".." && !strings.ContainsAny(id, `/\`)
}

func listTasks(c console, cfg Config, machine string) int {
	now := time.Now()
	if machine != "" {
		return c.fromThere(machine, []string{"task", "ls"}, func(out []byte) error {
			_, s, err := decodeLs(out)
			if err == nil {
				writeList(c, s, cfg, s.buildInput(now, machine))
			}
			return err
		})
	}
	s := localSnapshot(cfg, now)
	if why := s.unusable(); why != "" {
		return c.fail(errors.New(why))
	}
	if c.JSON {
		c.print(s.report(), "")
		return 0
	}
	writeList(c, s, cfg, s.buildInput(now, hostName()))
	return 0
}

// localSnapshot is the read of this machine that `harlo task ls` reports.
func localSnapshot(cfg Config, now time.Time) snapshot {
	s, _ := readSnapshot(cfg, now) // the error is among its Errors
	s.NeedsUpdate = setupIsBehind()
	return s
}

// writeList is `harlo task ls` for a person: the cards by column.
func writeList(c console, s snapshot, cfg Config, in BuildInput) {
	watcher := "unknown"
	switch {
	case s.WatcherLive == nil:
	case *s.WatcherLive:
		watcher = "live"
	default:
		watcher = "not running"
	}
	fmt.Fprintln(c.Out, "watcher:", watcher)
	if s.NeedsUpdate {
		fmt.Fprintln(c.Out, "harlo needs an update: run `harlo update` on that machine")
	}
	cards := 0
	for col, list := range buildBoard(in, cfg) {
		named := false
		for _, card := range list {
			if card.Kind == cardDateHeader {
				continue
			}
			if !named {
				fmt.Fprintln(c.Out, columnNames[col])
				named = true
			}
			kind := card.Task.Row.Phase
			if card.Kind != cardTask {
				kind = card.View.Type
			}
			parts := []string{card.ID, kind, card.View.AgeText, card.View.Title, strings.TrimSpace(card.View.State.Sign + " " + rowOneText(card.View))}
			if card.View.AgeText == "" {
				parts = append(parts[:2], parts[3:]...)
			}
			fmt.Fprintln(c.Out, "  "+strings.Join(parts, "  "))
			cards++
		}
	}
	if cards == 0 {
		fmt.Fprintln(c.Out, "no tasks")
	}
	for _, e := range s.worded() {
		fmt.Fprintln(c.Err, "harlo:", e)
	}
}

func showTask(c console, cfg Config, line commandLine) int {
	if line.Machine != "" {
		return c.fromThere(line.Machine, []string{"task", "show", line.Operand}, func(out []byte) error {
			r, err := decodeShow(out)
			if err == nil {
				writeShow(c.Out, r)
			}
			return err
		})
	}
	r, err := readShow(cfg, line.Operand)
	if err != nil {
		return c.fail(err)
	}
	if c.JSON {
		c.print(r, "")
		return 0
	}
	writeShow(c.Out, r)
	return 0
}

// readShow reads one task for `harlo task show`.
func readShow(cfg Config, id string) (showReport, error) {
	intake := intakeOutput(cfg, id)
	in, err := loadSummaryInput(cfg, Card{ID: id})
	if errors.Is(err, fs.ErrNotExist) {
		if intake != "" { // an intake that made no task
			return showReport{versionInfo: buildVersion(), ID: id, Intake: intake}, nil
		}
		return showReport{}, fmt.Errorf("no task %s on this machine", id)
	}
	if err != nil {
		return showReport{}, errors.New(causeOf(err))
	}
	r := showReport{versionInfo: buildVersion(), ID: id, SummaryInput: in, Intake: intake}
	if in.ReportPath != "" {
		if text, err := os.ReadFile(in.ReportPath); err == nil {
			r.Report = string(text)
		}
	}
	return r, nil
}

// intakeOutput is what a finished intake of the task left in its terminal, "" when there is none to read.
func intakeOutput(cfg Config, id string) string {
	intakes, _ := listIntakes(cfg) // without the list there is no output to send; the task still shows
	for _, t := range intakes {
		if t.ID == id && !t.Live {
			out, _ := readTerminal(cfg, t.Address)
			return out
		}
	}
	return ""
}

// writeShow is `harlo task show` for a person: the files as they are.
func writeShow(w io.Writer, r showReport) {
	io.WriteString(w, r.TaskMD)
	if r.Report != "" {
		fmt.Fprintf(w, "\n---- report.md ----\n\n%s", r.Report)
	}
	if r.Intake != "" {
		fmt.Fprintf(w, "\n---- intake output ----\n\n%s", r.Intake)
	}
}

type seenReport struct {
	Seen int `json:"seen"`
}

func pingsSeen(c console, cfg Config, count int, machine string) int {
	words := func(r seenReport) string { return fmt.Sprintf("pings seen: %d", r.Seen) }
	if machine != "" {
		return c.fromThere(machine, []string{"pings", "seen", strconv.Itoa(count)}, func(out []byte) error {
			var r seenReport
			err := json.Unmarshal(out, &r)
			if err == nil {
				fmt.Fprintln(c.Out, words(r))
			}
			return err
		})
	}
	err := markPingsSeen(cfg.DelegationsDir, count)
	var r seenReport
	if err == nil {
		_, r.Seen, err = readPings(cfg.DelegationsDir)
	}
	if err != nil {
		return c.fail(err)
	}
	c.print(r, words(r))
	return 0
}

func watcherStart(c console, cfg Config, machine string) int {
	const live = "the watcher is live"
	if machine != "" {
		return c.fromThere(machine, []string{"watcher", "start"}, func([]byte) error {
			fmt.Fprintln(c.Out, live)
			return nil
		})
	}
	if err := ensureWatcher(cfg); err != nil {
		return c.fail(errors.New("cannot start the watcher: " + causeOf(err)))
	}
	c.print(map[string]bool{"watcher_live": true}, live)
	return 0
}
