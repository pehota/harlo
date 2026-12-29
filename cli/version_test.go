package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestVersionOutput(t *testing.T) {
	version, commit = "1.2.0-4-g1481a49", "1481a49"
	defer func() { version, commit = "", "" }()
	var plain, asJSON strings.Builder
	printVersion(&plain, false)
	printVersion(&asJSON, true)
	if want := "harlo 1.2.0-4-g1481a49 (commit 1481a49, compatibility 1)\n"; plain.String() != want {
		t.Errorf("plain %q", plain.String())
	}
	var got map[string]any
	if err := json.Unmarshal([]byte(asJSON.String()), &got); err != nil {
		t.Fatal(err)
	}
	if got["version"] != "1.2.0-4-g1481a49" || got["commit"] != "1481a49" || got["compatibility"] != float64(1) || len(got) != 3 {
		t.Errorf("json %v", got)
	}
}

func TestVersionUnsetIsDev(t *testing.T) {
	if got := buildVersion().Version; got != "dev" {
		t.Errorf("version %q", got)
	}
}
