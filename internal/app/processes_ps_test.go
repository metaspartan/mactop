package app

import (
	"os"
	"testing"
	"time"
)

func TestParsePSTime(t *testing.T) {
	cases := []struct {
		in   string
		want time.Duration
		ok   bool
	}{
		{"0:00.00", 0, true},
		{"0:01.50", 1500 * time.Millisecond, true},
		{"124:57.36", 124*time.Minute + 57*time.Second + 360*time.Millisecond, true},
		{"1:02:03", time.Hour + 2*time.Minute + 3*time.Second, true},
		{"2-01:02:03", 49*time.Hour + 2*time.Minute + 3*time.Second, true},
		{"", 0, false},
		{"12", 0, false},
		{"a:b", 0, false},
	}
	for _, tc := range cases {
		got, ok := parsePSTime(tc.in)
		if ok != tc.ok || (ok && time.Duration(got).Round(time.Millisecond) != tc.want) {
			t.Errorf("parsePSTime(%q) = %v, %v; want %v, %v", tc.in, time.Duration(got), ok, tc.want, tc.ok)
		}
	}
}

func TestParsePSProcessStats(t *testing.T) {
	stats := parsePSProcessStats([]byte("    1  16624 124:57.36\n  552  17680  80:57.68\nbad line\n  x 1 0:00.00\n"))
	if len(stats) != 2 {
		t.Fatalf("got %d entries, want 2: %v", len(stats), stats)
	}
	if got := stats[1].rssBytes; got != 16624*1024 {
		t.Errorf("pid 1 rss = %d", got)
	}
	if got := time.Duration(stats[552].cpuTimeNs).Round(time.Millisecond); got != 80*time.Minute+57*time.Second+680*time.Millisecond {
		t.Errorf("pid 552 cpu time = %v", got)
	}
}

// With the option on, launchd - another user's process unless the test runs
// as root - gets the memory the kernel alone would not give.
func TestProcessesViaPSFillsOtherUsers(t *testing.T) {
	if _, err := os.Stat(psPath); err != nil {
		t.Skipf("%s not available: %v", psPath, err)
	}
	processesViaPS.Store(true)
	defer processesViaPS.Store(false)
	procs, err := getAllProcesses(0)
	if err != nil {
		t.Fatalf("getAllProcesses: %v", err)
	}
	for _, p := range procs {
		if p.PID == 1 {
			if p.RSS <= 0 {
				t.Fatalf("launchd has no memory reading with ps on: %+v", p)
			}
			return
		}
	}
	t.Skip("pid 1 not listed")
}
