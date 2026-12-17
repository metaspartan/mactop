package app

import (
	"image"

	rw "github.com/mattn/go-runewidth"
	ui "github.com/metaspartan/gotui/v5"
	w "github.com/metaspartan/gotui/v5/widgets"
)

type stickyHeaderList struct {
	*w.List
	topRow int
}

func newStickyHeaderList() *stickyHeaderList {
	return &stickyHeaderList{
		List:   w.NewList(),
		topRow: 1,
	}
}

func (l *stickyHeaderList) Draw(buf *ui.Buffer) {
	l.Block.Draw(buf)
	if len(l.Rows) == 0 || l.Inner.Dy() <= 0 || l.Inner.Dx() <= 0 {
		return
	}

	var gradientColors []ui.Color
	if l.Gradient.Enabled && l.Gradient.Direction == 1 {
		gradientColors = ui.GenerateGradient(l.Gradient.Start, l.Gradient.End, l.Inner.Dy())
	}

	y := l.drawStickyRow(buf, 0, l.Inner.Min.Y, gradientColors)
	dataHeight := l.Inner.Max.Y - y
	if dataHeight <= 0 || len(l.Rows) <= 1 {
		return
	}

	if l.topRow < 1 {
		l.topRow = 1
	}
	if l.SelectedRow >= 1 {
		if l.SelectedRow >= l.topRow+dataHeight {
			l.topRow = l.SelectedRow - dataHeight + 1
		} else if l.SelectedRow < l.topRow {
			l.topRow = l.SelectedRow
		}
	}
	maxTop := len(l.Rows) - dataHeight
	if maxTop < 1 {
		maxTop = 1
	}
	if l.topRow > maxTop {
		l.topRow = maxTop
	}

	for row := l.topRow; row < len(l.Rows) && y < l.Inner.Max.Y; row++ {
		y = l.drawStickyRow(buf, row, y, gradientColors)
	}

	if l.topRow > 1 {
		buf.SetCell(
			ui.NewCell(ui.UP_ARROW, ui.NewStyle(ui.ColorWhite)),
			image.Pt(l.Inner.Max.X-1, l.Inner.Min.Y+1),
		)
	}
	if len(l.Rows) > l.topRow+dataHeight {
		buf.SetCell(
			ui.NewCell(ui.DOWN_ARROW, ui.NewStyle(ui.ColorWhite)),
			image.Pt(l.Inner.Max.X-1, l.Inner.Max.Y-1),
		)
	}
}

func (l *stickyHeaderList) getStickyRowCells(row int) []ui.Cell {
	if l.Gradient.Enabled && l.Gradient.Direction == 0 {
		return ui.ApplyGradientToText(l.Rows[row], l.Gradient.Start, l.Gradient.End)
	}
	cells := ui.ParseStyles(l.Rows[row], l.TextStyle)
	if row == l.SelectedRow {
		for i := range cells {
			if cells[i].Style.Fg == l.TextStyle.Fg && cells[i].Style.Bg == l.TextStyle.Bg {
				cells[i].Style = l.SelectedStyle
			}
		}
	}
	return cells
}

func (l *stickyHeaderList) drawStickyRow(buf *ui.Buffer, row int, y int, gradientColors []ui.Color) int {
	cells := l.getStickyRowCells(row)
	if l.WrapText {
		cells = ui.WrapCells(cells, uint(l.Inner.Dx()))
	}
	rows := ui.SplitCells(cells, '\n')
	for _, rowCells := range rows {
		if y >= l.Inner.Max.Y {
			break
		}
		l.drawStickyRowLine(buf, row, y, rowCells, gradientColors)
		y++
	}
	return y
}

func (l *stickyHeaderList) drawStickyRowLine(buf *ui.Buffer, row int, y int, rowCells []ui.Cell, gradientColors []ui.Color) {
	xOffset := 0
	rowWidth := 0
	for _, c := range rowCells {
		rowWidth += rw.RuneWidth(c.Rune)
	}
	switch l.TextAlignment {
	case ui.AlignCenter:
		xOffset = (l.Inner.Dx() - rowWidth) / 2
	case ui.AlignRight:
		xOffset = l.Inner.Dx() - rowWidth
	}
	if xOffset < 0 {
		xOffset = 0
	}
	x := l.Inner.Min.X + xOffset
	for _, cell := range rowCells {
		if x >= l.Inner.Max.X {
			break
		}
		if l.Gradient.Enabled && l.Gradient.Direction == 1 {
			relativeY := y - l.Inner.Min.Y
			if relativeY >= 0 && relativeY < len(gradientColors) {
				cell.Style.Fg = gradientColors[relativeY]
			}
		}
		if row == l.SelectedRow && l.Gradient.Enabled {
			cell.Style.Modifier |= l.SelectedStyle.Modifier
			if l.SelectedStyle.Bg != ui.ColorClear {
				cell.Style.Bg = l.SelectedStyle.Bg
			} else {
				cell.Style.Modifier |= ui.ModifierReverse
			}
		}
		if x >= l.Inner.Min.X {
			buf.SetCell(cell, image.Pt(x, y))
		}
		x += rw.RuneWidth(cell.Rune)
	}
}
