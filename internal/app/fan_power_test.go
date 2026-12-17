package app

import (
	"math"
	"testing"
)

func TestEstimateFanPower(t *testing.T) {
	pair := func(a, b int) []FanInfo {
		return []FanInfo{{ActualRPM: a, MaxRPM: 5349}, {ActualRPM: b, MaxRPM: 5777}}
	}
	tests := []struct {
		name string
		fans []FanInfo
		want float64
		tol  float64
	}{
		{"none", nil, 0, 0},
		{"stopped", pair(0, 0), 0, 0},
		// The two points the curve was drawn through.
		{"top speed", pair(5347, 5772), 5.06, 0.05},
		{"about 62 %", pair(3354, 3558), 1.79, 0.1},
		{"over the top is the top", pair(6000, 6000), 5.06, 0.01},
		{"no top speed known", []FanInfo{{ActualRPM: 3000}}, 0, 0},
	}
	for _, tt := range tests {
		if got := estimateFanPower(tt.fans); math.Abs(got-tt.want) > tt.tol {
			t.Errorf("%s: got %.3f, want %.2f ± %.2f", tt.name, got, tt.want, tt.tol)
		}
	}
	if low := estimateFanPower(pair(2000, 2000)); low < 0.3 || low > 0.8 {
		t.Errorf("2000 RPM: got %.3f, want a few tenths of a watt", low)
	}
}
