package main

import (
	"context"
	"os"
	"os/exec"
	"strconv"
	"strings"
)

// Config holds the board's thresholds and locations. Every field can be
// overridden by an env var of the same name as in board.sh.
type Config struct {
	DelegationsDir string // DELEGATIONS_DIR
	LeadsSession   string // HARLO_LEADS_SESSION
	IntakeDir      string // INTAKE_DIR: the folder of pending Requests
	RefreshSec     int    // REFRESH_SEC
	DoneDays       int    // DONE_DAYS
	StaleMin       int    // STALE_MIN
	LaunchStaleMin int    // LAUNCH_STALE_MIN
}

// envInt reads a whole number of at least min; anything else is the fallback.
func envInt(name string, fallback, min int) int {
	v, err := strconv.Atoi(os.Getenv(name))
	if err != nil || v < min {
		return fallback
	}
	return v
}

// scriptOut runs bash with args in the skills directory's scripts and returns its trimmed stdout.
func scriptOut(args ...string) (string, error) {
	ctx, cancel := context.WithTimeout(context.Background(), cmdTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "bash", args...)
	cmd.WaitDelay = cmdWaitDelay
	out, err := cmd.Output()
	if err != nil {
		return "", failure(ctx, failedCall{Err: err, Command: "bash " + strings.Join(args, " ")})
	}
	return strings.TrimSpace(string(out)), nil
}

// loadConfig reads the thresholds from the env and the defaults that have one home in the
// scripts: the leads session (`bash hc-session.sh` prints it), DELEGATIONS_DIR and INTAKE_DIR
// (set by delegation-watch.sh and hc-session.sh). The scripts honour their env vars, so overrides still win.
func loadConfig() (Config, error) {
	dir, err := skillsDir()
	if err != nil {
		return Config{}, err
	}
	session, err := scriptOut(dir + "/hc-session.sh")
	if err != nil {
		return Config{}, err
	}
	dirs, err := scriptOut("-c", `. "$1/delegation-watch.sh" && printf '%s\n%s' "$DELEGATIONS_DIR" "$INTAKE_DIR"`, "board", dir)
	if err != nil {
		return Config{}, err
	}
	delegations, intake, _ := strings.Cut(dirs, "\n")
	return Config{
		DelegationsDir: delegations,
		LeadsSession:   session,
		IntakeDir:      intake,
		RefreshSec:     envInt("REFRESH_SEC", 10, 1),
		DoneDays:       envInt("DONE_DAYS", 3, 0),
		StaleMin:       envInt("STALE_MIN", 30, 0),
		LaunchStaleMin: envInt("LAUNCH_STALE_MIN", 15, 0),
	}, nil
}
