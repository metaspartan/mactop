package app

import (
	"math"
	"testing"
)

func TestClusterFreqRatio(t *testing.T) {
	cases := []struct {
		name      string
		freq, max int
		want      float64
	}{
		{"half clock", 1000, 2000, 0.5},
		{"top state", 2000, 2000, 1},
		{"above table is clamped", 2100, 2000, 1},
		{"unknown max leaves usage alone", 1000, 0, 1},
		{"idle cluster leaves usage alone", 0, 2000, 1},
	}
	for _, tc := range cases {
		if got := clusterFreqRatio(tc.freq, tc.max); got != tc.want {
			t.Errorf("%s: clusterFreqRatio(%d, %d) = %v, want %v", tc.name, tc.freq, tc.max, got, tc.want)
		}
	}
}

func TestEffectiveCPUUsage(t *testing.T) {
	sysInfo := SystemInfo{ECoreCount: 2, PCoreCount: 2}
	c := CPUMetrics{
		// two E cores at 100%, two P cores at 50%
		CoreUsages:      []float64{100, 100, 50, 50},
		AvgUsage:        75,
		EClusterFreqMHz: 1000,
		EClusterMaxMHz:  2000,
		PClusterFreqMHz: 1000,
		PClusterMaxMHz:  4000,
	}
	// (100*0.5 + 100*0.5 + 50*0.25 + 50*0.25) / 4
	if got, want := effectiveCPUUsage(c, sysInfo), 31.25; math.Abs(got-want) > 1e-9 {
		t.Fatalf("effectiveCPUUsage = %v, want %v", got, want)
	}

	// At top frequency effective usage equals plain usage.
	c.EClusterFreqMHz, c.PClusterFreqMHz = 2000, 4000
	if got := effectiveCPUUsage(c, sysInfo); math.Abs(got-c.AvgUsage) > 1e-9 {
		t.Fatalf("at top clock effectiveCPUUsage = %v, want plain usage %v", got, c.AvgUsage)
	}

	// Without frequency tables nothing is scaled.
	c.EClusterMaxMHz, c.PClusterMaxMHz = 0, 0
	if got := effectiveCPUUsage(c, sysInfo); math.Abs(got-c.AvgUsage) > 1e-9 {
		t.Fatalf("without tables effectiveCPUUsage = %v, want plain usage %v", got, c.AvgUsage)
	}

	// No per-core data falls back to the average.
	if got := effectiveCPUUsage(CPUMetrics{AvgUsage: 42}, sysInfo); got != 42 {
		t.Fatalf("without core data effectiveCPUUsage = %v, want 42", got)
	}
}
