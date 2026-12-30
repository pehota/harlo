package main

import (
	"fmt"
	"strings"

	"charm.land/lipgloss/v2"
)

// columnOpts says how columnLines draws a column.
type columnOpts struct {
	Width    int
	Plain    bool // no cut, no colour (no tty)
	Selected int  // card index to mark, -1 for none
	Bright   bool // the started blocks of the cards that blink are bright, not half-lit
}

// columnLines joins the cards of one column into lines with a blank row after
// each card. starts[i] and ends[i] are the line range of card i (blank row excluded).
func columnLines(cards []CardView, o columnOpts) (lines []Line, starts, ends []int) {
	for i, c := range cards {
		starts = append(starts, len(lines))
		card := cardLines(c, o.Width, o.Plain)
		for _, l := range card {
			l.Selected = i == o.Selected
			l.Rank = card[0].Kind
			if o.Bright && c.Blinks {
				l.Faint = runeSpan{}
			}
			lines = append(lines, l)
		}
		ends = append(ends, len(lines))
		lines = append(lines, Line{})
	}
	return lines, starts, ends
}

// windowSpec is the window of one column: its rows, scroll offset and cell width.
type windowSpec struct {
	MaxRows int
	Offset  int
	Width   int
}

// windowColumn returns the rows one column shows. Trailing blank lines are dropped
// first. When the lines fit in maxRows (or maxRows is 0, unlimited) all show.
// Otherwise the window is exactly maxRows rows: the top row is "↑ N more" (blank when
// none are above), then maxRows-2 lines from off, then the bottom row "↓ N more".
// The returned offset is off clamped so the last line is reachable.
func windowColumn(lines []Line, w windowSpec) (shown []Line, clamped int) {
	maxRows, off, width := w.MaxRows, w.Offset, w.Width
	n := len(lines)
	for n > 0 && lines[n-1].Text == "" {
		n--
	}
	lines = lines[:n]
	if maxRows <= 0 || n <= maxRows {
		return lines, 0
	}
	if maxRows < 3 {
		maxRows = 3
	}
	visible := maxRows - 2
	off = max(0, min(off, n-visible))
	top, bottom := "", ""
	if off > 0 {
		top = cutRunes(fmt.Sprintf("↑ %d more", off), width)
	}
	if below := n - off - visible; below > 0 {
		bottom = cutRunes(fmt.Sprintf("↓ %d more", below), width)
	}
	shown = append(shown, Line{Text: top, Kind: kindDim})
	shown = append(shown, lines[off:off+visible]...)
	shown = append(shown, Line{Text: bottom, Kind: kindDim})
	return shown, off
}

// cardSpan is a card's place in a scrolled column: the offset, the card's lines
// [Start, End), the column's line count without trailing blanks and the rows it may use.
type cardSpan struct {
	Off, Start, End, Total, MaxRows int
}

// ensureVisible returns the scroll offset that shows the card.
func ensureVisible(c cardSpan) int {
	if c.MaxRows <= 0 || c.Total <= c.MaxRows {
		return 0
	}
	visible := max(c.MaxRows, 3) - 2
	if c.End-c.Start > visible || c.Start < c.Off {
		return c.Start
	}
	if c.End > c.Off+visible {
		return c.End - visible
	}
	return c.Off
}

// BoardInput is what layoutBoard draws.
type BoardInput struct {
	Width   int
	MaxRows int // body rows under the header and rule; 0 shows every line
	MinRows int // body rows drawn at least, so the columns and dividers reach the footer
	Columns [5][]Line
	Offsets [5]int // first visible line per column
	Pick    int    // column whose header gets "▶ ", -1 for none
	Plain   bool   // no colour, no selection bar
}

// BoardOutput is the drawn board and the offsets actually used.
type BoardOutput struct {
	Lines   []string
	Offsets [5]int
}

const (
	divider  = "│"
	gutter   = 1 // one cell column left of each column: the selection bar
	selBar   = "▌"
	dividers = 4 // between 5 columns
)

// cellWidth is the width of one column's text on a board of width characters (never below 1).
func cellWidth(width int) int {
	return max(1, (width-dividers)/5-gutter)
}

// selectionBG is the background of a selected card: one barely visible grey (ANSI-256), the same for
// every urgency. Only the bar takes the card's urgency colour.
const selectionBG = "235"

// selectionBars are the bar colours by urgency rank: red broken, magenta needs you, yellow check, green
// working; "" for dim (a faint bar).
var selectionBars = [5]string{"1", "5", "3", "2", ""}

var (
	rankColors   = [4]string{"1", "5", "3", "2"}
	styleDivider = lipgloss.NewStyle().Faint(true)
	styleHeader  = lipgloss.NewStyle().Bold(true)
)

func lineStyle(l Line) lipgloss.Style {
	s := lipgloss.NewStyle()
	k := l.Kind
	switch {
	case k >= 0 && k <= 3:
		s = s.Foreground(lipgloss.Color(rankColors[k]))
	case k == kindDim:
		s = s.Faint(true)
	case k == kindType:
		s = s.Foreground(lipgloss.Color("244"))
	}
	if l.Selected {
		s = s.Background(lipgloss.Color(selectionBG))
	}
	return s
}

// styleLine draws one cell: the gutter (a bar on a selected card, in its urgency colour) and the padded text.
func styleLine(l Line, width int) string {
	bar := " "
	if l.Selected {
		style := lipgloss.NewStyle()
		if bar := selectionBars[max(0, min(int(l.Rank), len(selectionBars)-1))]; bar != "" {
			style = style.Foreground(lipgloss.Color(bar))
		} else {
			style = style.Faint(true)
		}
		bar = style.Render(selBar)
	}
	if l.Mark == "" {
		return bar + styleText(l, padRunes(l.Text, width))
	}
	mark := lipgloss.NewStyle().Foreground(lipgloss.Color(l.MarkColour))
	if l.Selected {
		mark = mark.Background(lipgloss.Color(selectionBG))
	}
	rest := strings.Repeat(" ", max(0, width-runeLen(l.Text+l.Mark)))
	return bar + lineStyle(l).Render(l.Text) + mark.Render(l.Mark) + lineStyle(l).Render(rest)
}

// styleText draws a line's padded text in the line's style, its faint runes dimmed as well. Each part
// carries the whole style, so a selected card's background has no gap.
func styleText(l Line, text string) string {
	style := lineStyle(l)
	if l.Faint == (runeSpan{}) {
		return style.Render(text)
	}
	runes := []rune(text)
	before, faint, after := runes[:l.Faint.From], runes[l.Faint.From:l.Faint.To], runes[l.Faint.To:]
	return style.Render(string(before)) + style.Faint(true).Render(string(faint)) + style.Render(string(after))
}

func layoutBoard(in BoardInput) BoardOutput {
	colw := cellWidth(in.Width)
	var out BoardOutput
	var cols [5][]Line
	rows := in.MinRows
	for i := range cols {
		cols[i], out.Offsets[i] = windowColumn(in.Columns[i], windowSpec{MaxRows: in.MaxRows, Offset: in.Offsets[i], Width: colw})
		rows = max(rows, len(cols[i]))
	}
	join := func(cells [5]string) string { return strings.Join(cells[:], divider) }
	if !in.Plain {
		join = func(cells [5]string) string { return strings.Join(cells[:], styleDivider.Render(divider)) }
	}

	var header, rule [5]string
	for i, name := range columnNames {
		if i == in.Pick {
			name = "▶ " + name
		}
		header[i] = " " + padRunes(cutRunes(name, colw), colw)
		if !in.Plain {
			header[i] = " " + styleHeader.Render(padRunes(cutRunes(name, colw), colw))
		}
		rule[i] = strings.Repeat("─", gutter+colw)
	}
	out.Lines = append(out.Lines, trimPlain(join(header), in.Plain))
	out.Lines = append(out.Lines, strings.Join(rule[:], "┼"))
	for r := 0; r < rows; r++ {
		var cells [5]string
		for i := range cells {
			var l Line
			if r < len(cols[i]) {
				l = cols[i][r]
			}
			if in.Plain {
				cells[i] = " " + padRunes(l.Text+l.Mark, colw)
			} else {
				cells[i] = styleLine(l, colw)
			}
		}
		out.Lines = append(out.Lines, trimPlain(join(cells), in.Plain))
	}
	return out
}

// trimPlain drops trailing spaces of a plain line.
func trimPlain(line string, plain bool) string {
	if plain {
		return strings.TrimRight(line, " ")
	}
	return line
}
