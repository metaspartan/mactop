package app

import (
	"bytes"
	"context"
	"os/exec"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
)

// Memory and CPU time of a process come from proc_pidinfo, which answers an
// unprivileged caller only for processes of the same user: everyone else's
// read as zero and sink to the bottom of any list sorted by them. /bin/ps is
// setuid root and reports both for every process, so with processesViaPS set
// it is run once per reading and fills in the ones the kernel refused.

// processesViaPS is set from the menu bar config; it costs one run of ps per
// reading of the process list.
var processesViaPS atomic.Bool

type psProcessStat struct {
	rssBytes  int64
	cpuTimeNs uint64
}

// psProcessStats is the last reading of ps, guarded by prevProcessTimesMutex;
// nil when the option is off or ps failed.
var psProcessStats map[int]psProcessStat

const psPath = "/bin/ps"

func readPSProcessStats() map[int]psProcessStat {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, psPath, "-Axo", "pid=,rss=,time=")
	cmd.Env = []string{"LC_ALL=C"}
	out, err := cmd.Output()
	if err != nil {
		return nil
	}
	return parsePSProcessStats(out)
}

// parsePSProcessStats reads lines of "pid rss time": rss in kilobytes, time
// as ps prints accumulated CPU time.
func parsePSProcessStats(out []byte) map[int]psProcessStat {
	stats := make(map[int]psProcessStat, bytes.Count(out, []byte{'\n'}))
	for line := range strings.SplitSeq(string(out), "\n") {
		fields := strings.Fields(line)
		if len(fields) != 3 {
			continue
		}
		pid, err := strconv.Atoi(fields[0])
		if err != nil || pid <= 0 {
			continue
		}
		rssKB, err := strconv.ParseInt(fields[1], 10, 64)
		if err != nil || rssKB < 0 {
			continue
		}
		cpuNs, ok := parsePSTime(fields[2])
		if !ok {
			continue
		}
		stats[pid] = psProcessStat{rssBytes: rssKB * 1024, cpuTimeNs: cpuNs}
	}
	return stats
}

// parsePSTime turns "[[dd-]hh:]mm:ss[.cc]" into nanoseconds. macOS prints
// minutes and seconds with hundredths, the minutes growing past 59; the
// longer forms are accepted so a change of format does not zero the list.
func parsePSTime(s string) (uint64, bool) {
	var days uint64
	if day, rest, found := strings.Cut(s, "-"); found {
		d, err := strconv.ParseUint(day, 10, 64)
		if err != nil {
			return 0, false
		}
		days, s = d, rest
	}
	parts := strings.Split(s, ":")
	if len(parts) < 2 || len(parts) > 3 {
		return 0, false
	}
	seconds, err := strconv.ParseFloat(parts[len(parts)-1], 64)
	if err != nil || seconds < 0 {
		return 0, false
	}
	// Hours, when given, then minutes.
	hours := days * 24
	units := parts[:len(parts)-1]
	if len(units) == 2 {
		h, err := strconv.ParseUint(units[0], 10, 64)
		if err != nil {
			return 0, false
		}
		hours += h
	}
	minutes, err := strconv.ParseUint(units[len(units)-1], 10, 64)
	if err != nil {
		return 0, false
	}
	minutes += hours * 60
	return minutes*60*uint64(time.Second) + uint64(seconds*float64(time.Second)), true
}
