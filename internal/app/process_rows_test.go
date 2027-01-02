package app

import (
	"strings"
	"testing"
)

func TestProcessRowCPUWidth(t *testing.T) {
	original := processList
	processList = newStickyHeaderList()
	defer func() { processList = original }()
	processList.SelectedRow = 1

	const width = 100
	widths := calculateMaxWidths(width)
	for _, cpu := range []float64{0, 999.96, 1200, 3200} {
		process := ProcessMetrics{CPU: cpu, Command: strings.Repeat("x", widths["CMD"])}
		row := buildProcessRows([]ProcessMetrics{process}, widths)[0]
		if len(row) != width {
			t.Errorf("CPU %.2f: got %d columns, want %d: %q", cpu, len(row), width, row)
		}
	}
}
