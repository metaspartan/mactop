package app

import (
	"math"
	"testing"
)

func TestEstimateWiFiPower(t *testing.T) {
	tests := []struct {
		name  string
		share float64
		want  float64
	}{
		{"radio off", -1, 0},
		{"asleep throughout", 0, 0},
		{"idle connection, half asleep", 0.5, 0.325},
		{"traffic", 1, 0.65},
		{"over the whole is the whole", 1.2, 0.65},
		{"not a number", math.NaN(), 0},
	}
	for _, tt := range tests {
		if got := estimateWiFiPower(tt.share); math.Abs(got-tt.want) > 1e-9 {
			t.Errorf("%s: got %.3f, want %.3f", tt.name, got, tt.want)
		}
	}
}
