package main

import (
	"fmt"
	"strings"
	"unicode/utf8"
)

// Kind says how a line is coloured: 0..4 are the urgency ranks (4 is dim).
type Kind int

const (
	kindDim   Kind = 4
	kindTitle Kind = 5
	kindType  Kind = 6
)

// Line is one row of one column cell. Text is plain, never wider than the cell.
type Line struct {
	Text     string
	Kind     Kind
	Rank     Kind // the urgency of the card the line belongs to (its row 1 colour)
	Selected bool

	Mark, MarkColour string // a coloured end of the line: the sign and name of another machine

	Faint runeSpan // the part of Text drawn faint on top of the line's colour: the started blocks of a plan bar
}

// runeSpan is the runes [From, To) of a text; the zero value is none.
type runeSpan struct{ From, To int }

// cardIndent is how far rows 2-4 of a card sit in from the sign of row 1.
const cardIndent = 2

// CardView is what a card shows.
type CardView struct {
	Title     string
	Type      string
	AgeText   string // right-aligned on row 1, e.g. "12m (2h05)" (see timeText)
	FirstTime string // the first of the two times of AgeText, "" when it shows one or none
	Now       string
	Path      string // <machine>/<lead>
	State     State
	NoTriage  bool
	Plan      planProgress
	Blinks    bool   // a lead works on the started steps of Plan now: their blocks blink
	FullState bool   // row 1 shows the whole state text: a paused task that names its blocker, a task in pr
	PRRound   bool   // a PR round runs: PR: goes before the Now
	Header    string // a Done date header: its one row, "<date> (<count>)"
	Open      bool   // a date header whose cards show

	Machine string    // another machine's name, "" for this one
	Conn    connState // of that machine
}

func runeLen(s string) int { return utf8.RuneCountInString(s) }

// cutRunes returns the first n runes of s.
func cutRunes(s string, n int) string {
	if n <= 0 {
		return ""
	}
	if runeLen(s) <= n {
		return s
	}
	return string([]rune(s)[:n])
}

func padRunes(s string, width int) string {
	if n := runeLen(s); n < width {
		return s + strings.Repeat(" ", width-n)
	}
	return s
}

// wrapText wraps text to width runes, one line per row; a word longer than the width is split.
func wrapText(text string, width int) []string {
	if width < 1 {
		width = 1
	}
	var out []string
	line := ""
	for _, w := range strings.Fields(text) {
		for runeLen(w) > width {
			if line != "" {
				out = append(out, line)
				line = ""
			}
			out = append(out, cutRunes(w, width))
			w = string([]rune(w)[width:])
		}
		switch {
		case line == "":
			line = w
		case runeLen(line)+1+runeLen(w) <= width:
			line += " " + w
		default:
			out = append(out, line)
			line = w
		}
	}
	if line != "" {
		out = append(out, line)
	}
	return out
}

// afterArrow returns the text after the first "→ ", or the text itself without one.
func afterArrow(text string) string {
	if _, after, ok := strings.Cut(text, "→ "); ok {
		return after
	}
	return text
}

// rowOneText picks what row 1 says next to the sign. Signs ? ! ⊘ ✖ say what the
// user must do (the part from → on); ▶ ■ ⧗ say what the lead is doing.
func rowOneText(c CardView) string {
	text := c.State.Text
	if c.FullState {
		return text
	}
	switch c.State.Sign {
	case "?", "!", "⊘", "✖":
		if strings.HasPrefix(text, cantLaunch) || strings.HasPrefix(text, "intake failed") ||
			strings.HasPrefix(text, "intake made no task") || strings.HasPrefix(text, "dispatch failed") {
			return text // these say what happened before the arrow
		}
		return "→ " + afterArrow(text)
	case "✓":
		if strings.Contains(text, "→ ") {
			return "→ " + afterArrow(text)
		}
	case "✗", "…":
	case "·":
		if c.Now != "" {
			return leadNow(c)
		}
		return afterArrow(text)
	case "⧗":
		if !strings.HasPrefix(text, "setup stuck") && c.Now != "" {
			return leadNow(c)
		}
	default:
		if c.Now != "" {
			return leadNow(c)
		}
	}
	return text
}

// leadNow is the card's Now, marked while a PR round runs.
func leadNow(c CardView) string {
	if c.PRRound {
		return "PR: " + c.Now
	}
	return c.Now
}

// cardRowOne builds row 1: "<sign> <text>" with the age right-aligned. In plain
// mode nothing is cut: the row wraps and the age follows the text.
func cardRowOne(c CardView, width int, plain bool) ([]string, Kind) {
	sign, text, rank := c.State.Sign, rowOneText(c), c.State.Rank
	if c.NoTriage && rank >= 2 {
		rank, sign, text = 2, "⚠", "no triage"
	}
	if sign == "" {
		return nil, Kind(rank)
	}
	if plain {
		return wrapText(strings.TrimSpace(sign+" "+text+" "+c.AgeText), width), Kind(rank)
	}
	line := sign + " " + text
	age, pair := c.AgeText, c.FirstTime != ""
	if pair && runeLen(sign+" "+age) > width {
		age, pair = c.FirstTime, false
	}
	gap, avail := "", width
	if age != "" {
		avail = width - runeLen(age) - 1
		gap = " "
		switch {
		case pair && avail == runeLen(sign): // the two times win over the state word
			line = sign
		case avail < 2:
			avail, age, gap = width, "", ""
		}
	}
	if runeLen(line) > avail {
		line = cutRunes(line, avail-1) + "…"
	}
	if age != "" {
		line = padRunes(line, avail)
	}
	return []string{line + gap + age}, Kind(rank)
}

// maxPlanBlocks is the longest plan bar; a longer plan is scaled down.
const maxPlanBlocks = 10

// planRow is row 4 of a task with a plan: "▰▰▱▱▱ 2/5", indented, and the blocks of it that are
// faint: the started ones, after the finished ones. The bar is cut to what the width leaves beside
// the count, then the indent, so the count stays whole. Scaling rounds down: the bright blocks fill
// the bar only when every step is done; a started step shows at least one faint block, room permitting.
func planRow(p planProgress, width int) (string, runeSpan) {
	count := fmt.Sprintf("%d/%d", p.Done, p.Total)
	cells := min(p.Total, maxPlanBlocks, width-cardIndent-runeLen(count)-1)
	if cells <= 0 {
		return strings.Repeat(" ", max(0, min(cardIndent, width-runeLen(count)))) + count, runeSpan{}
	}
	full := p.Done * cells / p.Total
	lit := (p.Done + p.Started) * cells / p.Total
	if p.Started > 0 {
		lit = max(lit, min(full+1, cells))
	}
	var faint runeSpan
	if lit > full {
		faint = runeSpan{cardIndent + full, cardIndent + lit}
	}
	bar := strings.Repeat("▰", lit) + strings.Repeat("▱", cells-lit)
	return strings.Repeat(" ", cardIndent) + bar + " " + count, faint
}

// cardLines renders one card to lines for a cell of width runes: row 1 (sign,
// text, age), the title, the type and the path (the plan bar, in the card's colour, when the card
// has a plan), the last three indented. Drawn on a screen a
// card is exactly 4 rows, each cut; plain (no tty) wraps everything and cuts nothing.
func cardLines(c CardView, width int, plain bool) []Line {
	if c.Header != "" {
		sign := "▸ "
		if c.Open {
			sign = "▾ "
		}
		return []Line{{Text: cutEllipsis(sign+c.Header, width), Kind: kindTitle}}
	}
	var lines []Line
	rowOne, rank := cardRowOne(c, width, plain)
	for _, t := range rowOne {
		lines = append(lines, Line{Text: t, Kind: rank})
	}
	indent := strings.Repeat(" ", cardIndent)
	inner := max(1, width-cardIndent)
	if !plain { // exactly 4 rows: row 1, then the title, the type and the path, each cut with …
		cut := func(s string) string {
			if s == "" {
				return ""
			}
			return indent + cutEllipsis(s, inner)
		}
		last := Line{Text: cut(c.Path), Kind: kindDim}
		if c.Plan.Total > 0 {
			row, faint := planRow(c.Plan, width) // only a count without a bar is ever cut
			last = Line{Text: cutEllipsis(row, width), Kind: rank, Faint: faint}
		}
		typed := Line{Text: cut(c.Type), Kind: kindType}
		if c.Machine != "" {
			typed = typeRow(c, width)
		}
		lines = append(lines, Line{Text: cut(c.Title), Kind: kindTitle}, typed, last)
		if c.Conn == connOffline { // all but the machine's name is dim
			for i := range lines {
				lines[i].Kind = kindDim
			}
		}
		return lines
	}
	for _, t := range wrapText(c.Title, inner) {
		lines = append(lines, Line{Text: indent + t, Kind: kindTitle})
	}
	if c.Type != "" {
		lines = append(lines, Line{Text: indent + cutRunes(c.Type, inner), Kind: kindType})
	}
	if c.Plan.Total > 0 {
		row, _ := planRow(c.Plan, width) // no colour: started blocks look like finished ones
		for _, t := range hardWrap(row, width) {
			lines = append(lines, Line{Text: t, Kind: rank})
		}
		return lines
	}
	for _, t := range wrapText(c.Path, inner) {
		lines = append(lines, Line{Text: indent + t, Kind: kindDim})
	}
	return lines
}

// cutEllipsis cuts s to width runes; a cut text ends in …
func cutEllipsis(s string, width int) string {
	if runeLen(s) <= width {
		return s
	}
	return cutRunes(s, width-1) + "…"
}

// typeRow is row 3 of a card of another machine: the type and the machine, its sign before the name. A
// narrow column cuts the name, then the type, never the sign.
func typeRow(c CardView, width int) Line {
	const sep = " · "
	sign := connSigns[c.Conn]
	indent := strings.Repeat(" ", cardIndent)
	kept := cardIndent + runeLen(sep+sign) + 1
	head := indent + cutEllipsis(c.Type, max(1, width-kept)) + sep
	return Line{Text: head, Kind: kindType, Mark: cutEllipsis(sign+c.Machine, width-runeLen(head)), MarkColour: connColours[c.Conn]}
}
