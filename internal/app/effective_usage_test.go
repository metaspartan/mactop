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

func TestEffectiveCoreUsages(t *testing.T) {
	sysInfo := SystemInfo{ECoreCount: 1, PCoreCount: 2}
	c := CPUMetrics{
		CoreUsages:      []float64{80, 100, 40},
		EClusterFreqMHz: 1000, EClusterMaxMHz: 2000,
		PClusterFreqMHz: 3000, PClusterMaxMHz: 4000,
	}
	got := effectiveCoreUsages(c, sysInfo)
	want := []float64{40, 75, 30}
	if len(got) != len(want) {
		t.Fatalf("effectiveCoreUsages returned %d cores, want %d", len(got), len(want))
	}
	for i := range want {
		if math.Abs(got[i]-want[i]) > 1e-9 {
			t.Errorf("core %d: got %v, want %v", i, got[i], want[i])
		}
	}
	if avg := effectiveCPUUsage(c, sysInfo); math.Abs(avg-(40+75+30)/3.0) > 1e-9 {
		t.Errorf("effectiveCPUUsage = %v, want the mean of the per-core values", avg)
	}
	if effectiveCoreUsages(CPUMetrics{}, sysInfo) != nil {
		t.Error("no per-core data should yield nil")
	}
}

func TestFreqPercent(t *testing.T) {
	cases := []struct {
		freq, max int
		want      float64
	}{
		{0, 4000, 0},
		{1000, 0, 0},
		{1000, 4000, 25},
		{4000, 4000, 100},
		{4500, 4000, 100},
	}
	for _, c := range cases {
		if got := freqPercent(c.freq, c.max); math.Abs(got-c.want) > 1e-9 {
			t.Errorf("freqPercent(%d, %d) = %v, want %v", c.freq, c.max, got, c.want)
		}
	}
}

func TestCPUClockWeighsClustersByCoreCount(t *testing.T) {
	sysInfo := SystemInfo{ECoreCount: 2, PCoreCount: 6}
	cpu := CPUMetrics{
		EClusterFreqMHz: 1000, EClusterMaxMHz: 2000,
		PClusterFreqMHz: 4000, PClusterMaxMHz: 4000,
	}
	// (2 cores at 1000 + 6 cores at 4000) / 8, against (2x2000 + 6x4000) / 8
	freq, max := cpuClock(cpu, sysInfo)
	if freq != 3250 || max != 3500 {
		t.Errorf("cpuClock = %d of %d MHz, want 3250 of 3500", freq, max)
	}
}

func TestCPUClockSkipsClustersWithUnknownTopFrequency(t *testing.T) {
	sysInfo := SystemInfo{ECoreCount: 4, PCoreCount: 4}
	cpu := CPUMetrics{
		EClusterFreqMHz: 1000,
		PClusterFreqMHz: 2000, PClusterMaxMHz: 4000,
	}
	if freq, max := cpuClock(cpu, sysInfo); freq != 2000 || max != 4000 {
		t.Errorf("cpuClock = %d of %d MHz, want 2000 of 4000", freq, max)
	}
	if freq, max := cpuClock(CPUMetrics{}, sysInfo); freq != 0 || max != 0 {
		t.Errorf("cpuClock with no data = %d of %d MHz, want 0 of 0", freq, max)
	}
}
