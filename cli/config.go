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
	IntakeCmd      string // HARLO_INTAKE_CMD, the command that gets "/delegate <text>" appended
	RefreshSec     int    // REFRESH_SEC
	DoneDays       int    // DONE_DAYS
	StaleMin       int    // STALE_MIN
	LaunchStaleMin int    // LAUNCH_STALE_MIN
}

func envOr(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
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

// loadConfig reads the thresholds from the env and the two defaults that have one home in
// the scripts: the leads session (`bash hc-session.sh` prints it) and DELEGATIONS_DIR
// (set by delegation-watch.sh). Both scripts honour their env var, so overrides still win.
func loadConfig() (Config, error) {
	dir, err := skillsDir()
	if err != nil {
		return Config{}, err
	}
	session, err := scriptOut(dir + "/hc-session.sh")
	if err != nil {
		return Config{}, err
	}
	delegations, err := scriptOut("-c", `. "$1/delegation-watch.sh" && printf %s "$DELEGATIONS_DIR"`, "board", dir)
	if err != nil {
		return Config{}, err
	}
	return Config{
		DelegationsDir: delegations,
		LeadsSession:   session,
		IntakeCmd:      envOr("HARLO_INTAKE_CMD", "claude -p"),
		RefreshSec:     envInt("REFRESH_SEC", 10, 1),
		DoneDays:       envInt("DONE_DAYS", 3, 0),
		StaleMin:       envInt("STALE_MIN", 30, 0),
		LaunchStaleMin: envInt("LAUNCH_STALE_MIN", 15, 0),
	}, nil
}
