package main

import (
	"fmt"
	"strings"
	"testing"
)

func texts(lines []Line) []string {
	out := make([]string, len(lines))
	for i, l := range lines {
		out[i] = l.Text
	}
	return out
}

func assertRows(t *testing.T, got []Line, want []string) {
	t.Helper()
	if g := strings.Join(texts(got), "|"); g != strings.Join(want, "|") {
		t.Errorf("rows\n got  %q\n want %q", g, strings.Join(want, "|"))
	}
}

var working = State{3, "▶", "working"}

// aligned is a row of width runes: left, then the age at the right edge.
func aligned(left, age string, width int) string {
	return padRunes(left, width-runeLen(age)) + age
}

func TestWrapText(t *testing.T) {
	tests := []struct {
		name  string
		text  string
		width int
		want  []string
	}{
		{"wraps at a word", "one two three", 7, []string{"one two", "three"}},
		{"long word is split", "abcdefghij", 4, []string{"abcd", "efgh", "ij"}},
		{"long word after text", "ab abcdefghij", 4, []string{"ab", "abcd", "efgh", "ij"}},
		{"empty", "", 10, nil},
		{"width below 1 is 1", "ab", 0, []string{"a", "b"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := wrapText(tt.text, tt.width)
			if strings.Join(got, "|") != strings.Join(tt.want, "|") {
				t.Errorf("got %q, want %q", got, tt.want)
			}
		})
	}
}

func TestCardRows(t *testing.T) {
	tests := []struct {
		name  string
		card  CardView
		width int
		plain bool
		want  []string
		rank  Kind
	}{
		{
			name:  "working shows its Now, the age right-aligned, then title, type, path",
			card:  CardView{Title: "Short title", Type: "build", AgeText: "12m", Now: "implement step 2", Path: "mbp/t-x", State: working},
			width: 30,
			want:  []string{aligned("▶ implement step 2", "12m", 30), "  Short title", "  build", "  mbp/t-x"},
			rank:  3,
		},
		{
			name:  "a long Now is cut and ends in …, the age stays",
			card:  CardView{Title: "T", Type: "build", AgeText: "12m", Now: "a very long now text that cannot fit", Path: "p", State: working},
			width: 20,
			want:  []string{"▶ a very long n… 12m", "  T", "  build", "  p"},
			rank:  3,
		},
		{
			name:  "an empty Now falls back to the state text",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Path: "p", State: working},
			width: 30,
			want:  []string{aligned("▶ working", "1m", 30), "  T", "  build", "  p"},
			rank:  3,
		},
		{
			name:  "paused shows the next action, not the Now",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Now: "waiting on his call", Path: "p", State: State{1, "?", "needs you → answer the ping"}},
			width: 40,
			want:  []string{aligned("? → answer the ping", "1m", 40), "  T", "  build", "  p"},
			rank:  1,
		},
		{
			name:  "paused with Blocked on shows its Next",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Now: "waiting for his call", Path: "p", State: State{1, "?", "waiting for his call → answer the question"}, FullState: true},
			width: 60,
			want:  []string{aligned("? waiting for his call → answer the question", "1m", 60), "  T", "  build", "  p"},
			rank:  1,
		},
		{
			name:  "paused with Blocked on and no Next shows its Now alone",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Now: "user fixing main", Path: "p", State: State{1, "?", "user fixing main"}, FullState: true},
			width: 50,
			want:  []string{aligned("? user fixing main", "1m", 50), "  T", "  build", "  p"},
			rank:  1,
		},
		{
			name:  "done build waits for landing shows the next action",
			card:  CardView{Title: "T", Type: "build", AgeText: "2d", Now: "finished the work", Path: "p", State: State{1, "✓", "done → L land · P open PR"}},
			width: 40,
			want:  []string{aligned("✓ → L land · P open PR", "2d", 40), "  T", "  build", "  p"},
			rank:  1,
		},
		{
			name:  "stopped shows the Now",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Now: "x", Path: "p", State: State{2, "■", "stopped → read screen, nudge"}},
			width: 40,
			want:  []string{aligned("■ x", "1m", 40), "  T", "  build", "  p"},
			rank:  2,
		},
		{
			name:  "no progress shows the Now",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Now: "x", Path: "p", State: State{2, "⧗", "no progress 30m → read screen"}},
			width: 40,
			want:  []string{aligned("⧗ x", "1m", 40), "  T", "  build", "  p"},
			rank:  2,
		},
		{
			name:  "setup stuck keeps its state text, not the Now",
			card:  CardView{Title: "T", Type: "build", AgeText: "20m", Now: "creating the worktree", Path: "p", State: State{2, "⧗", "setup stuck → check /delegate"}},
			width: 40,
			want:  []string{aligned("⧗ setup stuck → check /delegate", "20m", 40), "  T", "  build", "  p"},
			rank:  2,
		},
		{
			name:  "launching always shows the state text",
			card:  CardView{Title: "T", Type: "build", AgeText: "5m", Now: "creating the worktree", Path: "p", State: State{4, "…", "setting up"}},
			width: 40,
			want:  []string{aligned("… setting up", "5m", 40), "  T", "  build", "  p"},
			rank:  4,
		},
		{
			name:  "queued shows its Now and no age",
			card:  CardView{Title: "Queued one", Type: "build", Now: "waits", Path: "mbp/–", State: State{4, "·", "queued → starts after b-1"}},
			width: 40,
			want:  []string{"· waits", "  Queued one", "  build", "  mbp/–"},
			rank:  4,
		},
		{
			name:  "queued with no Now shows starts after the predecessor, no arrow",
			card:  CardView{Title: "Queued one", Type: "build", Path: "mbp/–", State: State{4, "·", "queued → starts after b-1"}},
			width: 40,
			want:  []string{"· starts after b-1", "  Queued one", "  build", "  mbp/–"},
			rank:  4,
		},
		{
			name:  "a done build with nothing to land shows the short status whatever Now says",
			card:  CardView{Title: "T", Type: "build", Now: "stopped by him", Path: "p", State: State{4, "✗", "stopped"}},
			width: 40,
			want:  []string{"✗ stopped", "  T", "  build", "  p"},
			rank:  4,
		},
		{
			name:  "landed has no next action",
			card:  CardView{Title: "T", Type: "build", AgeText: "2h05", Path: "p", State: State{4, "✓", "landed"}},
			width: 30,
			want:  []string{"✓ landed                  2h05", "  T", "  build", "  p"},
			rank:  4,
		},
		{
			name:  "dead shows the next action",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Path: "p", State: State{0, "✖", "dead → restart from task.md"}},
			width: 40,
			want:  []string{aligned("✖ → restart from task.md", "1m", 40), "  T", "  build", "  p"},
			rank:  0,
		},
		{
			name:  "a long status is cut to the column",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Path: "p", State: State{0, "✖", "dead → restart from task.md"}},
			width: 9,
			want:  []string{"✖ → r… 1m", "  T", "  build", "  p"},
			rank:  0,
		},
		{
			name:  "an intake question shows what to do",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Now: "intake question", Path: "p", State: State{1, "?", "intake question → answer the intake question"}},
			width: 40,
			want:  []string{aligned("? → answer the intake question", "1m", 40), "  T", "  build", "  p"},
			rank:  1,
		},
		{
			name:  "can't launch keeps its words and the reason",
			card:  CardView{Title: "T", Type: "build", AgeText: "1m", Now: "can't launch: repo not trusted", Path: "p", State: State{1, "✖", "can't launch → repo not trusted"}},
			width: 40,
			want:  []string{aligned("✖ can't launch → repo not trusted", "1m", 40), "  T", "  build", "  p"},
			rank:  1,
		},
		{
			name:  "a live intake card",
			card:  CardView{Title: "fix login", Type: "intake", Path: "–", State: State{4, "◌", "intake"}},
			width: 40,
			want:  []string{"◌ intake", "  fix login", "  intake", "  –"},
			rank:  4,
		},
		{
			name:  "a failed intake card",
			card:  CardView{Title: "fix login", Type: "intake", Path: "–", State: State{0, "✖", "intake failed → Enter"}},
			width: 40,
			want:  []string{"✖ intake failed → Enter", "  fix login", "  intake", "  –"},
			rank:  0,
		},
		{
			name:  "no triage replaces a working step, yellow",
			card:  CardView{Title: "T", Type: "build", AgeText: "5m", Now: "x", Path: "p", State: working, NoTriage: true},
			width: 30,
			want:  []string{aligned("⚠ no triage", "5m", 30), "  T", "  build", "  p"},
			rank:  2,
		},
		{
			name:  "no triage beats done",
			card:  CardView{Title: "T", Type: "build", Now: "x", Path: "p", State: State{4, "✗", "stopped"}, NoTriage: true},
			width: 30,
			want:  []string{"⚠ no triage", "  T", "  build", "  p"},
			rank:  2,
		},
		{
			name:  "a dead task with a skipped triage still shows dead",
			card:  CardView{Title: "T", Type: "build", Path: "p", State: State{0, "✖", "dead → restart from task.md"}, NoTriage: true},
			width: 40,
			want:  []string{"✖ → restart from task.md", "  T", "  build", "  p"},
			rank:  0,
		},
		{
			name:  "paused wins over the triage flag",
			card:  CardView{Title: "T", Type: "build", Path: "p", State: State{1, "?", "needs you → answer the ping"}, NoTriage: true},
			width: 40,
			want:  []string{"? → answer the ping", "  T", "  build", "  p"},
			rank:  1,
		},
		{
			name:  "a long title is cut with … on its one row",
			card:  CardView{Title: "Kanban board for delegated tasks", Type: "build", AgeText: "12m", Now: "x", Path: "p", State: working},
			width: 16,
			want:  []string{aligned("▶ x", "12m", 16), "  Kanban board …", "  build", "  p"},
			rank:  3,
		},
		{
			name:  "plain: nothing is cut, row 1 wraps, age follows the text",
			card:  CardView{Title: "T", Type: "build", AgeText: "12m", Now: "a very long now text that is never cut", Path: "p", State: working},
			width: 20,
			plain: true,
			want:  []string{"▶ a very long now", "text that is never", "cut 12m", "  T", "  build", "  p"},
			rank:  3,
		},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			lines := cardLines(tt.card, tt.width, tt.plain)
			assertRows(t, lines, tt.want)
			if lines[0].Kind != tt.rank {
				t.Errorf("row 1 kind = %d, want %d", lines[0].Kind, tt.rank)
			}
			for _, l := range lines {
				if !tt.plain && runeLen(l.Text) > tt.width {
					t.Errorf("row %q is wider than %d", l.Text, tt.width)
				}
			}
		})
	}
}

func TestCardRowKinds(t *testing.T) {
	lines := cardLines(CardView{Title: "T", Type: "build", Path: "p", State: working}, 30, false)
	want := []Kind{3, kindTitle, kindType, kindDim}
	for i, w := range want {
		if lines[i].Kind != w {
			t.Errorf("row %d kind = %d, want %d", i+1, lines[i].Kind, w)
		}
	}
}

func TestACardIsExactlyFourRowsWhateverItHolds(t *testing.T) {
	long := strings.Repeat("longword ", 30)
	cards := []CardView{
		{Title: long, Type: "build", AgeText: "12m", Now: long, Path: "m/" + long, State: working},
		{Title: "", Type: "", Path: "", State: State{4, "·", "queued → starts after x"}},
		{Title: long, Type: long, Path: long, State: State{0, "✖", "dead → restart from task.md"}, NoTriage: true},
	}
	for _, width := range []int{6, 14, 30} {
		for i, c := range cards {
			lines := cardLines(c, width, false)
			if len(lines) != 4 {
				t.Errorf("card %d width %d: %d rows, want 4: %q", i, width, len(lines), texts(lines))
			}
			for _, l := range lines {
				if runeLen(l.Text) > width {
					t.Errorf("card %d width %d: row %q is wider", i, width, l.Text)
				}
			}
		}
	}
	long4 := cardLines(cards[0], 20, false)
	for _, i := range []int{1, 3} { // the title and the path are long here (row 1 ends in the age)
		if !strings.HasSuffix(long4[i].Text, "…") {
			t.Errorf("a cut row ends in …: %q", long4[i].Text)
		}
	}
}

func TestPlainCardsAreNeverCut(t *testing.T) {
	c := CardView{Title: "Kanban board for delegated tasks", Type: "build", Path: "m/b-9999-some-long-identifier", State: working}
	lines := texts(cardLines(c, 16, true))
	joined := strings.Join(lines, "|")
	if strings.Contains(joined, "…") || !strings.Contains(joined, "tasks") || len(lines) <= 4 {
		t.Errorf("plain cards wrap uncut: %q", lines)
	}
}

func TestPlanRow(t *testing.T) {
	tests := []struct {
		done, started, total, width int
		want                        string
		half                        int // the faint blocks, after the finished ones
	}{
		{2, 0, 5, 30, "  ▰▰▱▱▱ 2/5", 0},
		{0, 0, 1, 30, "  ▱ 0/1", 0},
		{7, 0, 12, 30, "  ▰▰▰▰▰▱▱▱▱▱ 7/12", 0},
		{23, 0, 24, 30, "  ▰▰▰▰▰▰▰▰▰▱ 23/24", 0},
		{24, 0, 24, 30, "  ▰▰▰▰▰▰▰▰▰▰ 24/24", 0},
		{7, 0, 12, 12, "  ▰▰▱▱▱ 7/12", 0},
		{2, 0, 5, 7, "  ▱ 2/5", 0},
		{2, 0, 5, 6, "  2/5", 0},
		{2, 0, 5, 4, " 2/5", 0},
		{2, 0, 5, 3, "2/5", 0},
		{2, 0, 5, 2, "2…", 0},
		{0, 4, 7, 30, "  ▰▰▰▰▱▱▱ 0/7", 4},
		{2, 1, 5, 30, "  ▰▰▰▱▱ 2/5", 1},
		{0, 1, 24, 30, "  ▰▱▱▱▱▱▱▱▱▱ 0/24", 1},   // less than a block still shows
		{12, 1, 24, 30, "  ▰▰▰▰▰▰▱▱▱▱ 12/24", 1}, // and so does one that rounds away
		{12, 6, 24, 30, "  ▰▰▰▰▰▰▰▱▱▱ 12/24", 2},
		{23, 1, 24, 30, "  ▰▰▰▰▰▰▰▰▰▰ 23/24", 1},
		{2, 3, 5, 7, "  ▰ 2/5", 1},
		{2, 3, 5, 6, "  2/5", 0},
	}
	for _, tt := range tests {
		plan := planProgress{Done: tt.done, Started: tt.started, Total: tt.total}
		view := CardView{Title: "T", Type: "build", Path: "mbp/t-x", State: working, Plan: plan}
		row := cardLines(view, tt.width, false)[3]
		at := fmt.Sprintf("%+v in %d", plan, tt.width)
		if row.Text != tt.want {
			t.Errorf("%s: %q, want %q", at, row.Text, tt.want)
		}
		faint := string([]rune(row.Text)[row.Faint.From:row.Faint.To])
		if faint != strings.Repeat("▰", tt.half) {
			t.Errorf("%s: faint %q, want %d blocks", at, faint, tt.half)
		}
		if tt.half > 0 && strings.Count(string([]rune(row.Text)[row.Faint.To:]), "▰") != 0 {
			t.Errorf("%s: the faint blocks end the lit ones: %+v", at, row.Faint)
		}
	}
}

func TestPlanRowFitsEveryWidth(t *testing.T) {
	for _, total := range []int{1, 5, 12, 24, 120} {
		for done := 0; done <= total; done++ {
			for _, started := range []int{0, 1, (total - done) / 2, total - done} {
				if done+started > total {
					continue
				}
				for width := 1; width <= 60; width++ {
					view := CardView{State: working, Plan: planProgress{Done: done, Started: started, Total: total}}
					count := fmt.Sprintf("%d/%d", done, total)
					row := cardLines(view, width, false)[3]
					screen := row.Text
					var plain []string
					rowOne, _ := cardRowOne(view, width, true)
					for _, l := range cardLines(view, width, true)[len(rowOne):] {
						plain = append(plain, l.Text)
					}
					at := fmt.Sprintf("%s (%d started) in %d: screen %q plain %q", count, started, width, screen, plain)
					for _, row := range append([]string{screen}, plain...) {
						if runeLen(row) > width {
							t.Fatalf("too wide: %s", at)
						}
					}
					if runeLen(count) <= width && (!strings.HasSuffix(screen, count) || len(plain) != 1 || plain[0] != screen) {
						t.Fatalf("count not whole: %s", at)
					}
					full := strings.Contains(screen, "▰") && !strings.Contains(screen, "▱") && row.Faint == (runeSpan{})
					if done < total && full {
						t.Fatalf("full bright bar before the end: %s", at)
					}
					if done == total && strings.Contains(screen, "▱") {
						t.Fatalf("open block when all is done: %s", at)
					}
					if blocks := strings.Count(screen, "▰") + strings.Count(screen, "▱"); blocks > min(total, 10) {
						t.Fatalf("too many blocks: %s", at)
					}
					cells := strings.Count(screen, "▰") + strings.Count(screen, "▱")
					half := row.Faint.To - row.Faint.From
					bright := strings.Count(screen, "▰") - half
					if bright != done*cells/total {
						t.Fatalf("%d bright blocks: %s", bright, at)
					}
					if started == 0 && row.Faint != (runeSpan{}) {
						t.Fatalf("faint without a started step: %s", at)
					}
					if started > 0 && cells > 0 && bright < cells && half < 1 {
						t.Fatalf("no half-lit block for a started step: %s", at)
					}
				}
			}
		}
	}
}

func TestPlanRowTakesTheUrgencyColour(t *testing.T) {
	tests := []struct {
		name     string
		state    State
		noTriage bool
		want     Kind
	}{
		{"red", State{0, "✖", "dead → x"}, false, 0},
		{"magenta", State{1, "?", "x"}, false, 1},
		{"yellow", State{2, "■", "x"}, false, 2},
		{"green", working, false, 3},
		{"dim", State{4, "·", "x"}, false, kindDim},
		{"no triage turns it yellow", working, true, 2},
	}
	for _, tt := range tests {
		view := CardView{State: tt.state, NoTriage: tt.noTriage, Path: "p", Plan: planProgress{Done: 1, Total: 2}}
		for _, plain := range []bool{false, true} {
			rows := cardLines(view, 30, plain)
			if last := rows[len(rows)-1]; last.Kind != tt.want || last.Text != "  ▰▱ 1/2" {
				t.Errorf("%s (plain %v): %q kind %d, want kind %d", tt.name, plain, last.Text, last.Kind, tt.want)
			}
		}
	}
}

// A plan bar on a screen: the started blocks are faint, the rest of the row and the background go on.
func TestPlanRowColours(t *testing.T) {
	half := planProgress{Done: 1, Started: 1, Total: 3}
	tests := []struct {
		name     string
		plan     planProgress
		selected bool
		want     string
	}{
		{"no started step", planProgress{Done: 1, Total: 3}, false, " \x1b[32m  ▰▱▱ 1/3   \x1b[m"},
		{"started", half, false, " \x1b[32m  ▰\x1b[m\x1b[2;32m▰\x1b[m\x1b[32m▱ 1/3   \x1b[m"},
		{"started on a selected card", half, true,
			"\x1b[32m▌\x1b[m\x1b[32;48;5;235m  ▰\x1b[m\x1b[2;32;48;5;235m▰\x1b[m\x1b[32;48;5;235m▱ 1/3   \x1b[m"},
	}
	for _, tt := range tests {
		row := cardLines(CardView{State: working, Plan: tt.plan}, 12, false)[3]
		row.Selected, row.Rank = tt.selected, row.Kind
		if got := styleLine(row, 12); got != tt.want {
			t.Errorf("%s: %q, want %q", tt.name, got, tt.want)
		}
	}
}
