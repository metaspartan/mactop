package app

import (
	"math"
	"testing"
)

func TestPowerBinCentreAverage(t *testing.T) {
	cluster := []float64{2, 4, 6, 8, 10}
	sram := []float64{0.25, 0.5, 0.75, 1.0}
	cases := []struct {
		name      string
		bins      []float64
		residency []int64
		want      float64
	}{
		{"power-gated cluster sits in the lowest bin", cluster, []int64{100, 0, 0, 0, 0}, 0},
		{"4W bin reads its centre", cluster, []int64{0, 10, 0, 0, 0}, 3},
		{"half idle, half in 10W", cluster, []int64{50, 0, 0, 0, 50}, 4.5},
		{"SRAM 0.500W bin", sram, []int64{0, 4, 0, 0}, 0.375},
		{"SRAM spread", sram, []int64{0, 1, 1, 2}, 0.6875},
		{"no residency", cluster, []int64{0, 0, 0, 0, 0}, 0},
		{"unequal widths use the two neighbouring labels", []float64{2, 5, 11}, []int64{0, 0, 7}, 8},
		{"single bin", []float64{2}, []int64{7}, 0},
		{"no bins", nil, nil, 0},
	}
	for _, c := range cases {
		if got := pmpPowerBinCentreAverage(c.bins, c.residency); !(math.Abs(got-c.want) <= 1e-9) {
			t.Errorf("%s: got %v, want %v", c.name, got, c.want)
		}
	}
}

// One second of the M5 Pro "PMP0" / "Energy" / "PACC" histogram under load.
// Read at labels it gives 18.04 W; read at centres 17.04 W, one half bin less.
func TestPowerBinCentreAverageM5ProPACC(t *testing.T) {
	bins := make([]float64, 32)
	for i := range bins {
		bins[i] = float64(2 * (i + 1))
	}
	residency := make([]int64, 32)
	copy(residency, []int64{0, 0, 2, 52, 108, 166, 325, 831, 1229, 986, 550, 179, 32, 2})

	labels := pmpBinWeightedAverage(bins, residency, true)
	centres := pmpPowerBinCentreAverage(bins, residency)
	if !(math.Abs(labels-centres-1) <= 1e-9) {
		t.Errorf("labels %v - centres %v = %v, want 1 (half of the 2 W bin)", labels, centres, labels-centres)
	}
	if !(math.Abs(centres-17.035) <= 0.001) {
		t.Errorf("centres = %v, want 17.035", centres)
	}
}
