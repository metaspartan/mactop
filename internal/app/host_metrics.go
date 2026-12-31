package app

import "github.com/prometheus/client_golang/prometheus"

var (
	uptimeDesc = prometheus.NewDesc(
		"mactop_uptime_seconds",
		"Time since the system booted in seconds",
		nil, nil,
	)
	volumeDesc = prometheus.NewDesc(
		"mactop_volume_gb",
		"Mounted volume capacity in decimal GB (1 GB = 1e9 bytes)",
		[]string{"mountpoint", "type"}, nil,
	)
)

type hostCollector struct {
	uptime  func() (uint64, error)
	volumes func() []VolumeInfo
}

func newHostCollector() hostCollector {
	return hostCollector{uptime: GetNativeUptime, volumes: getVolumes}
}

func (collector hostCollector) Describe(descs chan<- *prometheus.Desc) {
	descs <- uptimeDesc
	descs <- volumeDesc
}

func (collector hostCollector) Collect(metrics chan<- prometheus.Metric) {
	if seconds, err := collector.uptime(); err == nil {
		metrics <- prometheus.MustNewConstMetric(uptimeDesc, prometheus.GaugeValue, float64(seconds))
	}

	seen := make(map[string]bool)
	for _, volume := range collector.volumes() {
		if seen[volume.Mountpoint] {
			continue
		}
		seen[volume.Mountpoint] = true
		collectVolume(metrics, volume)
	}
}

func collectVolume(metrics chan<- prometheus.Metric, volume VolumeInfo) {
	capacities := map[string]float64{
		"total":     volume.Total,
		"used":      volume.Used,
		"available": volume.Available,
	}
	for capacityType, gigabytes := range capacities {
		metrics <- prometheus.MustNewConstMetric(
			volumeDesc, prometheus.GaugeValue, gigabytes, volume.Mountpoint, capacityType,
		)
	}
}
