// `harlo task answer`: the text goes to whoever asked and waits, the intake of a paused task (a Request)
// or its lead (typed into its terminal). Anything else is refused, so that a stray answer cannot interrupt
// a working lead (docs/delegation/machines.md §2).
package main

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"
	"unicode"
)

var (
	// sendTimeout is what typing into the lead's terminal gets: it waits up to 60 s for a person's unsent
	// draft there, then for a moment of quiet.
	sendTimeout = 75 * time.Second
	// answerTimeout is what an answer gets on another machine: the reads and then the send.
	answerTimeout = sendTimeout + 35*time.Second
)

func answerCommand(c console, r newRequest, to sending) int {
	if to.machine != "" {
		return sendCommand(c, r, to)
	}
	if err := r.check(); err != nil {
		return c.fail(err)
	}
	cfg, err := loadConfig()
	if err != nil {
		return c.fail(errors.New(causeOf(err)))
	}
	task, err := taskHeader(cfg, r.ID)
	if err != nil {
		return c.fail(err)
	}
	if pauseOf(task["Status"], task["Now"]) == "question" {
		return sendCommand(c, r, to)
	}
	lead, err := waitingLead(cfg, r.ID, task)
	if err != nil {
		return c.fail(err)
	}
	if err := plainWords(r.Text); err != nil {
		return c.fail(err)
	}
	unsure, err := typeInto(lead, r)
	switch {
	case unsure:
		return c.mayHaveBeenSent("harlo lead attach "+r.ID, err.Error())
	case err != nil:
		return c.fail(err)
	}
	c.print(sentReply{Lead: lead.Name}, "sent to the lead of "+r.ID)
	return 0
}

// taskHeader is what an answer reads of a task's task.md.
func taskHeader(cfg Config, id string) (map[string]string, error) {
	if _, err := os.Stat(filepath.Join(cfg.DelegationsDir, id, "task.md")); err != nil {
		return nil, fmt.Errorf("no task %s on this machine", id)
	}
	fields, err := readHeaderFields(cfg, []string{id}, []string{"Status", "Now", "Lead", "PR", "Blocked by", "On unblock"})
	if err != nil {
		return nil, errors.New(causeOf(err))
	}
	return fields[id], nil
}

// refusal is why nothing was typed to the lead of a task. It names the command that shows that lead.
func refusal(id, why string, args ...any) error {
	return fmt.Errorf("nothing sent: "+why+". See its lead: `harlo lead attach %s`", append(args, id)...)
}

const (
	noLiveLead  = "%s has no live lead"
	leadPrompts = "the lead of %s is at a prompt on its screen, which a text would answer"
)

// waitingLead is the live lead of a task that asked and waits for the user's answer.
func waitingLead(cfg Config, id string, task map[string]string) (LiveLead, error) {
	no := func(why string, args ...any) (LiveLead, error) { return LiveLead{}, refusal(id, why, args...) }
	status, now := task["Status"], task["Now"]
	switch {
	case status != "paused":
		return no("%s waits for no answer (Status: %s)", id, status)
	case strings.HasPrefix(now, cantLaunch):
		return LiveLead{}, fmt.Errorf("nothing sent: %s could not be launched: `harlo task retry %s`", id, id)
	case strings.HasPrefix(now, "stuck start"):
		return no("the new lead of %s did not start, a dialog on its screen waits", id)
	case now == prCapped:
		return no("the pull request rounds of %s are stopped, `harlo pr open %s` resumes them", id, id)
	}
	live, errs := listAllLive(cfg)
	if blocker := task["Blocked by"]; blocker != "" {
		waits, err := waitsForUser(cfg, task, live)
		switch {
		case err != nil:
			return LiveLead{}, err
		case !waits:
			return no("%s waits for the task %s, not for you", id, blocker)
		}
	}
	lead, found := findLead(live, task["Lead"])
	switch {
	case !found && len(errs) > 0:
		return no("the leads could not be listed: %s", causeOf(errs[0]))
	case !found:
		return no(noLiveLead, id)
	}
	switch lead.HCStatus {
	case "idle", "done":
		return lead, nil
	case "working":
		return no("the lead of %s is working again, it waits for no answer", id)
	case "blocked":
		return no(leadPrompts, id)
	case "":
		return no("the lead of %s shows no status, as at a startup or trust dialog", id)
	}
	return no("the lead of %s is not waiting (%s)", id, lead.HCStatus)
}

// waitsForUser says whether the board shows a paused task that names a blocker as the user's turn.
func waitsForUser(cfg Config, task map[string]string, live []LiveLead) (bool, error) {
	blocker := task["Blocked by"]
	fields, err := readHeaderFields(cfg, []string{blocker}, []string{"Status", "Now", "Type", "Lead"})
	if err != nil {
		return false, errors.New("nothing sent: " + causeOf(err))
	}
	b := fields[blocker]
	row := TaskRow{ID: blocker, Phase: b["Status"], Now: b["Now"], Type: b["Type"], Lead: b["Lead"]}
	info := TaskInfo{BlockedBy: blocker}
	onUnblock, _, _ := strings.Cut(task["On unblock"], " ")
	state, shown := blockedState(StateInput{
		Phase: task["Status"], Now: task["Now"], BlockedBy: blockerSlug(blocker), OnUnblock: onUnblock,
		BlockerState: blockerStateOf(info, BuildInput{Tasks: []TaskInfo{{Row: row}}, Live: live}),
	})
	// Rank 1 is the user's turn; not shown: the lead resumes by itself.
	return shown && state.Rank == 1, nil
}

// plainWords refuses a text that the lead's chat would run instead of read: `!` starts a shell command there and
// `/` a command of the chat, some words alone end it, and a control character could end the paste. The text is never changed.
func plainWords(text string) error {
	said := strings.TrimSpace(text)
	if slices.Contains([]string{"exit", "quit", ":q", ":q!", ":wq", ":wq!"}, said) {
		return fmt.Errorf("nothing sent: %s alone would end the lead's chat: write a sentence", said)
	}
	if first := said[0]; first == '!' || first == '/' {
		return fmt.Errorf("nothing sent: an answer that starts with %c would run as a command: start it with a word", first)
	}
	control := func(r rune) bool { return unicode.IsControl(r) && r != '\n' && r != '\t' }
	if strings.ContainsFunc(text, control) {
		return errors.New("nothing sent: the answer holds a control character")
	}
	return nil
}

// typeInto types the answer into the lead's terminal and submits it. unsure: the text may have arrived;
// after any other error nothing was typed.
func typeInto(lead LiveLead, r newRequest) (unsure bool, err error) {
	args := []string{"send", "--json"}
	// Typed only if the lead still waits. There is no such condition for "done"; a lead at a dialog is
	// refused either way.
	if lead.HCStatus == "idle" {
		args = append(args, "--if", "idle")
	}
	ctx, cancel := context.WithTimeout(context.Background(), sendTimeout)
	defer cancel()
	cmd := hcCommandContext(ctx, lead.Session, append(args, "--", lead.Name, r.Text)...)
	var stderr bytes.Buffer
	cmd.Stderr = &stderr
	err = cmd.Run()
	switch {
	case err == nil:
		return false, nil
	case ctx.Err() != nil:
		return true, errors.New("no answer in time")
	case cmd.ProcessState == nil:
		return false, refusal(r.ID, "%s", causeOf(err))
	}
	said := readHcError(stderr.Bytes())
	switch said.Kind {
	case "status_mismatch":
		return false, refusal(r.ID, "the lead of %s is not idle any more", r.ID)
	case "blocked":
		return false, refusal(r.ID, leadPrompts, r.ID)
	case "not_found", "finished":
		return false, refusal(r.ID, noLiveLead, r.ID)
	case "cancelled", "invalid_params", "config", "machine_unknown":
		return false, refusal(r.ID, "%s", plain(said.Message))
	}
	return true, errors.New(plain(said.Message))
}
