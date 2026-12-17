package app

import (
	"image"
	"strings"
	"testing"

	ui "github.com/metaspartan/gotui/v5"
)

func bufferLineText(buf *ui.Buffer, x0, x1, y int) string {
	var b strings.Builder
	for x := x0; x < x1; x++ {
		cell := buf.GetCell(image.Pt(x, y))
		if cell.Rune == 0 {
			b.WriteByte(' ')
		} else {
			b.WriteRune(cell.Rune)
		}
	}
	return strings.TrimRight(b.String(), " ")
}

func TestStickyHeaderListKeepsHeaderVisibleWhenScrolled(t *testing.T) {
	l := newStickyHeaderList()
	l.Border = true
	l.Rows = []string{
		"PID | CMD",
		"100 proc-1",
		"101 proc-2",
		"102 proc-3",
		"103 proc-4",
		"104 proc-5",
		"105 proc-6",
	}
	rect := image.Rect(0, 0, 20, 6)
	l.SetRect(rect.Min.X, rect.Min.Y, rect.Max.X, rect.Max.Y)

	l.SelectedRow = 6
	buf := ui.NewBuffer(rect)
	l.Draw(buf)

	if got := bufferLineText(buf, l.Inner.Min.X, l.Inner.Max.X-1, l.Inner.Min.Y); got != "PID | CMD" {
		t.Fatalf("header scrolled offscreen: got %q, want %q", got, "PID | CMD")
	}
	if got := bufferLineText(buf, l.Inner.Min.X, l.Inner.Max.X-1, l.Inner.Max.Y-1); got != "105 proc-6" {
		t.Fatalf("selected bottom row not visible: got %q, want %q", got, "105 proc-6")
	}

	l.SelectedRow = 1
	buf = ui.NewBuffer(rect)
	l.Draw(buf)
	if got := bufferLineText(buf, l.Inner.Min.X, l.Inner.Max.X-1, l.Inner.Min.Y); got != "PID | CMD" {
		t.Fatalf("header missing after scrolling back up: got %q", got)
	}
	if got := bufferLineText(buf, l.Inner.Min.X, l.Inner.Max.X-1, l.Inner.Min.Y+1); got != "100 proc-1" {
		t.Fatalf("first data row missing after scrolling back up: got %q", got)
	}

	l.Rows = []string{"PID | CMD", "100 proc-1"}
	l.SelectedRow = 1
	buf = ui.NewBuffer(rect)
	l.Draw(buf)
	if l.topRow != 1 {
		t.Fatalf("topRow not clamped on shrink: got %d, want 1", l.topRow)
	}
}
