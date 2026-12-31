package app

import (
	"errors"
	"maps"
	"testing"

	"github.com/prometheus/client_golang/prometheus"
)

func gatherHostMetrics(t *testing.T, collector hostCollector) map[string]float64 {
	t.Helper()
	registry := prometheus.NewPedanticRegistry()
	registry.MustRegister(collector)
	families, err := registry.Gather()
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]float64{}
	for _, family := range families {
		for _, metric := range family.Metric {
			key := family.GetName()
			for _, label := range metric.Label {
				key += "|" + label.GetValue()
			}
			got[key] = metric.GetGauge().GetValue()
		}
	}
	return got
}

func TestHostCollector(t *testing.T) {
	t.Parallel()
	system := VolumeInfo{Name: "Mac HD", Mountpoint: "/", Total: 500, Used: 120, Available: 380}
	systemSeries := map[string]float64{
		"mactop_volume_gb|/|total":     500,
		"mactop_volume_gb|/|used":      120,
		"mactop_volume_gb|/|available": 380,
	}
	withSystem := func(extra map[string]float64) map[string]float64 {
		series := maps.Clone(systemSeries)
		maps.Copy(series, extra)
		return series
	}

	tests := []struct {
		name      string
		uptimeErr error
		volumes   []VolumeInfo
		want      map[string]float64
	}{
		{"system volume", nil, []VolumeInfo{system}, withSystem(map[string]float64{"mactop_uptime_seconds": 90})},
		{"uptime unavailable", errors.New("sysctl failed"), []VolumeInfo{system}, systemSeries},
		{"no volumes", nil, nil, map[string]float64{"mactop_uptime_seconds": 90}},
		{
			"same truncated name", errors.New("sysctl failed"),
			[]VolumeInfo{
				{Name: "Time Machine", Mountpoint: "/Volumes/Time Machine A", Total: 1, Used: 1},
				{Name: "Time Machine", Mountpoint: "/Volumes/Time Machine B", Total: 2, Used: 2},
			},
			map[string]float64{
				"mactop_volume_gb|/Volumes/Time Machine A|total":     1,
				"mactop_volume_gb|/Volumes/Time Machine A|used":      1,
				"mactop_volume_gb|/Volumes/Time Machine A|available": 0,
				"mactop_volume_gb|/Volumes/Time Machine B|total":     2,
				"mactop_volume_gb|/Volumes/Time Machine B|used":      2,
				"mactop_volume_gb|/Volumes/Time Machine B|available": 0,
			},
		},
		{"repeated mount point", errors.New("sysctl failed"), []VolumeInfo{system, system}, systemSeries},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			got := gatherHostMetrics(t, hostCollector{
				uptime:  func() (uint64, error) { return 90, test.uptimeErr },
				volumes: func() []VolumeInfo { return test.volumes },
			})
			if !maps.Equal(got, test.want) {
				t.Errorf("got %v, want %v", got, test.want)
			}
		})
	}
}

func TestHostCollectorDropsUnmountedVolumes(t *testing.T) {
	t.Parallel()
	mounted := []VolumeInfo{{Mountpoint: "/Volumes/USB", Total: 64}}
	collector := hostCollector{
		uptime:  func() (uint64, error) { return 1, nil },
		volumes: func() []VolumeInfo { return mounted },
	}
	if _, found := gatherHostMetrics(t, collector)["mactop_volume_gb|/Volumes/USB|total"]; !found {
		t.Fatal("mounted volume is missing")
	}
	mounted = nil
	if _, found := gatherHostMetrics(t, collector)["mactop_volume_gb|/Volumes/USB|total"]; found {
		t.Fatal("unmounted volume is still exported")
	}
}

func TestHostCollectorReadsThisMac(t *testing.T) {
	t.Parallel()
	got := gatherHostMetrics(t, newHostCollector())
	for _, series := range []string{"mactop_uptime_seconds", "mactop_volume_gb|/|total", "mactop_volume_gb|/|available"} {
		if got[series] <= 0 {
			t.Errorf("%s = %v, want a positive value", series, got[series])
		}
	}
}
