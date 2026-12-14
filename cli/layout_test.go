package main

import (
	"fmt"
	"github.com/charmbracelet/x/ansi"
	"strings"
	"testing"
)

func numbered(n int) []Line {
	lines := make([]Line, n)
	for i := range lines {
		lines[i] = Line{Text: fmt.Sprintf("l%d", i+1)}
	}
	return lines
}

func TestWindowColumn(t *testing.T) {
	twelve := append(numbered(12), Line{}, Line{}) // 12 lines and trailing blanks
	tests := []struct {
		name        string
		lines       []Line
		maxRows     int
		off         int
		want        []string
		wantClamped int
	}{
		{"fits, trailing blanks trimmed", twelve, 20, 5, strings.Split("l1 l2 l3 l4 l5 l6 l7 l8 l9 l10 l11 l12", " "), 0},
		{"maxRows 0 shows everything", twelve, 0, 5, strings.Split("l1 l2 l3 l4 l5 l6 l7 l8 l9 l10 l11 l12", " "), 0},
		{"offset 0: blank top, 6 hidden below", twelve, 8, 0, []string{"", "l1", "l2", "l3", "l4", "l5", "l6", "↓ 6 more"}, 0},
		{"middle: counts above and below", twelve, 8, 3, []string{"↑ 3 more", "l4", "l5", "l6", "l7", "l8", "l9", "↓ 3 more"}, 3},
		{"past the end clamps, last line reachable", twelve, 8, 99, []string{"↑ 6 more", "l7", "l8", "l9", "l10", "l11", "l12", ""}, 6},
		{"negative offset clamps to 0", twelve, 8, -4, []string{"", "l1", "l2", "l3", "l4", "l5", "l6", "↓ 6 more"}, 0},
		{"empty column is empty", nil, 8, 0, []string{}, 0},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got, clamped := windowColumn(tt.lines, windowSpec{MaxRows: tt.maxRows, Offset: tt.off, Width: 40})
			assertRows(t, got, tt.want)
			if clamped != tt.wantClamped {
				t.Errorf("clamped offset = %d, want %d", clamped, tt.wantClamped)
			}
		})
	}
}

func TestWindowIndicatorsAreCutToTheColumn(t *testing.T) {
	got, _ := windowColumn(numbered(30), windowSpec{MaxRows: 6, Offset: 12, Width: 5})
	if got[0].Text != "↑ 12 " {
		t.Errorf("top indicator not cut to width 5: %q", got[0].Text)
	}
	for _, l := range got {
		if runeLen(l.Text) > 5 {
			t.Errorf("line %q wider than 5", l.Text)
		}
	}
}

func TestEnsureVisible(t *testing.T) {
	tests := []struct {
		name                          string
		off, start, end, total, maxRo int
		want                          int
	}{
		{"column fits: always 0", 5, 4, 8, 10, 20, 0},
		{"card above the window scrolls up to it", 10, 4, 8, 40, 12, 4},
		{"card below the window scrolls down to its end", 0, 20, 24, 40, 12, 14},
		{"card inside the window keeps the offset", 6, 8, 12, 40, 12, 6},
		{"card taller than the window shows its top", 0, 10, 30, 40, 12, 10},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			if got := ensureVisible(cardSpan{Off: tt.off, Start: tt.start, End: tt.end, Total: tt.total, MaxRows: tt.maxRo}); got != tt.want {
				t.Errorf("got %d, want %d", got, tt.want)
			}
		})
	}
}

func plainInput(width int) BoardInput {
	return BoardInput{Width: width, Pick: -1, Plain: true}
}

func TestLayoutBoardFrame(t *testing.T) {
	in := plainInput(80)
	in.Pick = 1
	in.Columns[0] = []Line{{Text: "▶ one"}, {Text: "  two"}}
	in.Columns[1] = []Line{{Text: "x"}}
	out := layoutBoard(in).Lines
	colw := cellWidth(80)
	if len(out) != 4 {
		t.Fatalf("want header, rule and 2 body rows, got %d lines: %q", len(out), out)
	}
	if !strings.Contains(out[0], "│ ▶ Doing") || !strings.HasPrefix(out[0], " Plan") {
		t.Errorf("header wrong or Doing not marked: %q", out[0])
	}
	if strings.Contains(out[0], "▶ Plan") {
		t.Errorf("Plan must not be marked: %q", out[0])
	}
	wantRule := strings.Join(repeat("─", 5, gutter+colw), "┼")
	if out[1] != wantRule {
		t.Errorf("rule = %q, want %q", out[1], wantRule)
	}
	blank := strings.Repeat(" ", gutter+colw)
	if want := " ▶ one" + strings.Repeat(" ", colw-5) + "│ x" + strings.Repeat(" ", colw-1) + "│" + blank + "│" + blank + "│"; out[2] != want {
		t.Errorf("row 1 = %q, want %q", out[2], want)
	}
	if want := "   two" + strings.Repeat(" ", colw-5) + "│" + blank + "│" + blank + "│" + blank + "│"; out[3] != want {
		t.Errorf("row 2 = %q, want %q", out[3], want)
	}
}

func repeat(s string, n, width int) []string {
	out := make([]string, n)
	for i := range out {
		out[i] = strings.Repeat(s, width)
	}
	return out
}

func TestLayoutBoardFitsTheWidth(t *testing.T) {
	for _, width := range []int{80, 200, 40, 24} {
		in := plainInput(width)
		colw := cellWidth(width)
		for i := range in.Columns {
			in.Columns[i] = cardLines(CardView{Title: "A rather long task title", Type: "build", AgeText: "3h", Now: "doing a very long thing", Path: "m/b-9999-some-long-identifier", State: State{3, "▶", "working"}}, colw, false)
		}
		for _, line := range layoutBoard(in).Lines {
			if runeLen(line) > width {
				t.Errorf("width %d: line is %d wide: %q", width, runeLen(line), line)
			}
		}
	}
}

func TestLayoutBoardScrollsAndReturnsClampedOffsets(t *testing.T) {
	in := plainInput(80)
	in.MaxRows = 5
	in.Pick = 0
	in.Columns[0] = numbered(10)
	in.Columns[1] = []Line{{Text: "short"}}
	in.Offsets = [5]int{2, 4, 0, 0, 0}
	out := layoutBoard(in)
	if len(out.Lines) != 7 {
		t.Errorf("want header, rule and 5 body rows, got %d", len(out.Lines))
	}
	joined := strings.Join(out.Lines, "\n")
	for _, want := range []string{"↑ 2 more", "↓ 5 more", "▶ Plan"} {
		if !strings.Contains(joined, want) {
			t.Errorf("board lacks %q:\n%s", want, joined)
		}
	}
	if strings.Contains(joined, "▶ Doing") {
		t.Errorf("only the picked column is marked:\n%s", joined)
	}
	in.Offsets = [5]int{99, 4, 0, 0, 0}
	if got := layoutBoard(in).Offsets; got != [5]int{7, 0, 0, 0, 0} {
		t.Errorf("clamped offsets = %v, want [7 0 0 0 0]", got)
	}
}

func TestLayoutBoardWithoutMaxRowsShowsEverything(t *testing.T) {
	in := plainInput(80)
	in.Columns[0] = numbered(10)
	out := layoutBoard(in).Lines
	if len(out) != 12 || strings.Contains(strings.Join(out, "\n"), "more") {
		t.Errorf("want all 10 lines plus header and rule, no indicators, got %d lines", len(out))
	}
}

func TestLayoutBoardNeedsYouMarkerFits(t *testing.T) {
	in := plainInput(80)
	in.Pick = 3
	if h := layoutBoard(in).Lines[0]; !strings.Contains(h, "▶ Needs you") {
		t.Errorf("Needs you marker cut at 80: %q", h)
	}
	in = plainInput(40)
	in.Pick = 3
	if h := layoutBoard(in).Lines[0]; !strings.Contains(h, "▶ N") || runeLen(h) > 40 {
		t.Errorf("Needs you marker at 40 must be cut cleanly and fit: %q", h)
	}
}

func TestLayoutBoardSelectionInColour(t *testing.T) {
	in := BoardInput{Width: 80, Pick: 0}
	in.Columns[0] = []Line{{Text: "▶ one", Kind: 3, Rank: 3, Selected: true}, {Text: "  two", Kind: kindTitle}}
	lines := layoutBoard(in).Lines
	if !strings.Contains(lines[2], "▌") {
		t.Errorf("selected row has no bar: %q", lines[2])
	}
	if strings.Contains(lines[3], "▌") {
		t.Errorf("unselected row has a bar: %q", lines[3])
	}
	if !strings.Contains(lines[2], "48;5;235") {
		t.Errorf("selected row has no faint grey background (SGR 48;5;235): %q", lines[2])
	}
	if strings.Contains(lines[3], "48;5;235") {
		t.Errorf("unselected row is tinted: %q", lines[3])
	}
	if !strings.Contains(lines[0], "▶ Plan") || !strings.Contains(lines[0], "│") {
		t.Errorf("header lacks the marker or the divider: %q", lines[0])
	}
}

func TestColumnLinesMarksOnlyTheSelectedCard(t *testing.T) {
	views := []CardView{
		{Title: "a", State: working},
		{Title: "b", State: working},
	}
	lines, starts, ends := columnLines(views, columnOpts{Width: 20, Selected: 1})
	if len(starts) != 2 || starts[0] != 0 {
		t.Fatalf("starts = %v", starts)
	}
	if ends[0] != starts[1]-1 {
		t.Errorf("a blank row separates cards: ends %v starts %v", ends, starts)
	}
	for i, l := range lines {
		wantSel := i >= starts[1] && i < ends[1]
		if l.Selected != wantSel {
			t.Errorf("line %d (%q) selected = %v, want %v", i, l.Text, l.Selected, wantSel)
		}
	}
	if lines[ends[0]].Text != "" {
		t.Errorf("the row after a card is blank, got %q", lines[ends[0]].Text)
	}
}

func TestColumnsRunDownToTheFooter(t *testing.T) {
	in := BoardInput{Width: 80, Pick: 0, MinRows: 12}
	in.Columns[0] = []Line{{Text: "▶ one", Kind: 3, Selected: true}}
	lines := layoutBoard(in).Lines
	if len(lines) != 2+12 {
		t.Fatalf("header, rule and 12 body rows, got %d lines", len(lines))
	}
	for i, l := range lines[2:] {
		if n := strings.Count(ansi.Strip(l), "│"); n != 4 {
			t.Errorf("body row %d has %d dividers, want 4: %q", i, n, ansi.Strip(l))
		}
	}
	plain := plainInput(80)
	if got := len(layoutBoard(plain).Lines); got != 2 {
		t.Errorf("without MinRows an empty board is header and rule, got %d", got)
	}
}

func TestSelectionIsOneFaintGreyAndOnlyTheBarFollowsTheUrgency(t *testing.T) {
	tests := []struct {
		rank   Kind
		bar    string // SGR of the bar
		textFG string // the row 1 colour: its normal urgency colour, never a bright variant
	}{
		{0, "\x1b[31m▌", "31"},
		{1, "\x1b[35m▌", "35"},
		{2, "\x1b[33m▌", "33"},
		{3, "\x1b[32m▌", "32"},
		{4, "\x1b[2m▌", ""},
	}
	for _, tt := range tests {
		in := BoardInput{Width: 80, Pick: 0}
		in.Columns[0] = []Line{
			{Text: "▶ one", Kind: tt.rank, Rank: tt.rank, Selected: true},
			{Text: "  title", Kind: kindTitle, Rank: tt.rank, Selected: true},
		}
		lines := layoutBoard(in).Lines
		for _, row := range lines[2:4] {
			if !strings.Contains(row, tt.bar) {
				t.Errorf("rank %d: bar lacks %q in %q", tt.rank, tt.bar, row)
			}
			if !strings.Contains(row, "48;5;235") {
				t.Errorf("rank %d: every urgency has the same faint grey background (48;5;235): %q", tt.rank, row)
			}
			for _, tint := range []string{"48;5;52", "48;5;53", "48;5;58", "48;5;22", "48;5;237"} {
				if strings.Contains(row, tint) {
					t.Errorf("rank %d: no per-urgency tint %s: %q", tt.rank, tint, row)
				}
			}
		}
		cell := strings.SplitN(lines[2], "│", 2)[0] // the selected cell of row 1
		if tt.textFG != "" && !strings.Contains(cell, tt.textFG+";48;5;235") && !strings.Contains(cell, "["+tt.textFG+"m") && !strings.Contains(cell, tt.textFG+"m") {
			t.Errorf("rank %d: row 1 keeps its urgency colour %s: %q", tt.rank, tt.textFG, cell)
		}
		for _, bright := range []string{"91", "95", "93", "92"} {
			if strings.Contains(cell, "["+bright+";") || strings.Contains(cell, "["+bright+"m") {
				t.Errorf("rank %d: no bright variant (%s) on the selection: %q", tt.rank, bright, cell)
			}
		}
	}
}

func TestColumnLinesGiveTheSelectedCardItsRank(t *testing.T) {
	views := []CardView{{Title: "a", State: State{0, "✖", "dead → x"}}, {Title: "b", State: working}}
	lines, starts, _ := columnLines(views, columnOpts{Width: 30, Selected: 1})
	for _, l := range lines[starts[1]:] {
		if l.Selected && l.Rank != 3 {
			t.Errorf("selected row %q has rank %d, want 3 (the card's row 1 colour)", l.Text, l.Rank)
		}
	}
}
