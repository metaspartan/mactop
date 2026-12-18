package app

import (
	"math"
	"testing"
	"time"
)

func TestComputeProcessCPUPercent(t *testing.T) {
	t0 := time.Date(2026, 12, 18, 0, 0, 0, 0, time.UTC)
	t1 := t0.Add(time.Second)

	prev := ProcessTimeState{
		Time:      5_000_000_000,
		Timestamp: t0,
		StartUsec: 1700000000123456,
	}

	got := computeProcessCPUPercent(5_250_000_000, t1, prev, true, prev.StartUsec)
	if math.Abs(got-25.0) > 1e-6 {
		t.Fatalf("normal delta = %v, want 25.0", got)
	}

	gotMulti := computeProcessCPUPercent(7_000_000_000, t1, prev, true, prev.StartUsec)
	if math.Abs(gotMulti-200.0) > 1e-6 {
		t.Fatalf("multi-core delta = %v, want 200.0", gotMulti)
	}

	if got := computeProcessCPUPercent(5_250_000_000, t1, prev, false, prev.StartUsec); got != 0 {
		t.Fatalf("no prev = %v, want 0", got)
	}

	if got := computeProcessCPUPercent(10_000_000, t1, prev, true, prev.StartUsec+1); got != 0 {
		t.Fatalf("same-second PID reuse with smaller time = %v, want 0", got)
	}

	if got := computeProcessCPUPercent(6_000_000_000, t1, prev, true, prev.StartUsec+1_000_000); got != 0 {
		t.Fatalf("PID reuse with larger time = %v, want 0", got)
	}

	if got := computeProcessCPUPercent(1_000_000, t1, prev, true, prev.StartUsec); got != 0 {
		t.Fatalf("counter reset / underflow = %v, want 0", got)
	}

	if got := computeProcessCPUPercent(0, t1, prev, true, prev.StartUsec); got != 0 {
		t.Fatalf("proc_pidinfo failure (0 time) = %v, want 0", got)
	}

	if got := computeProcessCPUPercent(prev.Time, t1, prev, true, prev.StartUsec); got != 0 {
		t.Fatalf("equal time = %v, want 0", got)
	}

	if got := computeProcessCPUPercent(5_500_000_000, t0, prev, true, prev.StartUsec); got != 0 {
		t.Fatalf("zero wall delta = %v, want 0", got)
	}

	if got := computeProcessCPUPercent(5_500_000_000, t0.Add(-time.Second), prev, true, prev.StartUsec); got != 0 {
		t.Fatalf("negative wall delta = %v, want 0", got)
	}
}
