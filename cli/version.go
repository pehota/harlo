package main

import (
	"encoding/json"
	"fmt"
	"io"
	"runtime/debug"
)

// compatibility is the major version number: it is raised in the commit that breaks what one machine
// reads from another, incl. by renaming or removing a command. release.sh reads this line.
const compatibility = 2

// version and commit are set by install.sh with -ldflags -X.
var version, commit string

type versionInfo struct {
	Version       string `json:"version"`
	Commit        string `json:"commit"`
	Compatibility int    `json:"compatibility"`
}

// buildVersion is what this binary is. A plain `go build` has no version and takes the commit Go stamped.
func buildVersion() versionInfo {
	info := versionInfo{Version: version, Commit: commit, Compatibility: compatibility}
	if info.Version == "" {
		info.Version = "dev"
	}
	if info.Commit == "" {
		info.Commit = stampedCommit()
	}
	return info
}

func stampedCommit() string {
	build, ok := debug.ReadBuildInfo()
	if !ok {
		return ""
	}
	for _, s := range build.Settings {
		if s.Key == "vcs.revision" {
			return s.Value[:min(len(s.Value), 7)]
		}
	}
	return ""
}

func printVersion(w io.Writer, asJSON bool) {
	info := buildVersion()
	if asJSON {
		json.NewEncoder(w).Encode(info)
		return
	}
	writeVersion(w, info)
}

// writeVersion is the line for a person.
func writeVersion(w io.Writer, info versionInfo) {
	commit := info.Commit
	if commit == "" {
		commit = "unknown"
	}
	fmt.Fprintf(w, "harlo %s (commit %s, compatibility %d)\n", info.Version, commit, info.Compatibility)
}
