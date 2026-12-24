package app

import (
	"fmt"
	"math"
	"net"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"
)

// prometheusListenAddr turns the -p/--prometheus value into the address the
// metrics server listens on. A bare port ("2112") or ":2112" keeps the
// previous behaviour and listens on all interfaces; a host:port value such as
// "127.0.0.1:2112" or "[::1]:2112" listens on that address only.
func prometheusListenAddr(value string) string {
	if strings.Contains(value, ":") {
		return value
	}
	return ":" + value
}

// prometheusURL is the address shown to the user for the metrics endpoint.
func prometheusURL(value string) string {
	host, port, err := net.SplitHostPort(prometheusListenAddr(value))
	if err != nil {
		return value
	}
	if host == "" {
		host = "localhost"
	}
	return "http://" + net.JoinHostPort(host, port) + "/metrics"
}

func startPrometheusServer(listen string) {
	addr := prometheusListenAddr(listen)
	registry := prometheus.NewRegistry()
	registry.MustRegister(cpuUsage)
	registry.MustRegister(ecoreUsage)
	registry.MustRegister(pcoreUsage)
	registry.MustRegister(gpuUsage)
	registry.MustRegister(gpuFreqMHz)
	registry.MustRegister(powerUsage)
	registry.MustRegister(socTemp)
	registry.MustRegister(gpuTemp)
	registry.MustRegister(thermalState)
	registry.MustRegister(memoryUsage)
	registry.MustRegister(memoryPressureLevelGauge)
	registry.MustRegister(memoryPressureApproxGauge)
	registry.MustRegister(networkSpeed)
	registry.MustRegister(diskIOSpeed)
	registry.MustRegister(diskIOPS)
	registry.MustRegister(tbNetworkSpeed)
	registry.MustRegister(rdmaAvailable)
	registry.MustRegister(scoreUsage)
	registry.MustRegister(dramBandwidth)
	registry.MustRegister(batteryPercent)
	registry.MustRegister(batteryCharging)
	registry.MustRegister(powerSupplyOnAC)
	registry.MustRegister(powerSupplyAdapterWatts)
	registry.MustRegister(cpuCoreUsage)
	registry.MustRegister(systemInfoGauge)
	registry.MustRegister(fanRPM)
	registry.MustRegister(tempSensorGauge)
	registry.MustRegister(listeningPortsTotal)
	registry.MustRegister(listeningPortsExternal)
	registry.MustRegister(listeningPortsByProto)

	initializePrometheusSeries(getSOCInfo())

	handler := promhttp.HandlerFor(registry, promhttp.HandlerOpts{})

	http.Handle("/metrics", handler)
	go func() {
		err := http.ListenAndServe(addr, nil)
		if err != nil {
			stderrLogger.Printf("Failed to start Prometheus metrics server: %v\n", err)
		}
	}()
}

type prometheusMetricsSnapshot struct {
	SystemInfo   SystemInfo
	CPUMetrics   CPUMetrics
	GPUMetrics   GPUMetrics
	Memory       MemoryMetrics
	TBNetStats   []ThunderboltNetStats
	RDMAStatus   RDMAStatus
	ThermalLevel thermalStateLevel
}

func initializePrometheusSeries(sysInfo SystemInfo) {
	updatePrometheusSystemInfo(sysInfo)

	for _, component := range []string{"cpu", "gpu", "ane", "dram", "gpu_sram", "system", "total"} {
		powerUsage.With(prometheus.Labels{"component": component}).Set(0)
	}
	for _, memoryType := range []string{"used", "total", "swap_used", "swap_total", "compressed"} {
		memoryUsage.With(prometheus.Labels{"type": memoryType}).Set(0)
	}
	memoryPressureLevelGauge.Set(0)
	memoryPressureApproxGauge.Set(0)
	for _, direction := range []string{"upload", "download"} {
		networkSpeed.With(prometheus.Labels{"direction": direction}).Set(0)
	}
	for _, operation := range []string{"read", "write"} {
		diskIOSpeed.With(prometheus.Labels{"operation": operation}).Set(0)
		diskIOPS.With(prometheus.Labels{"operation": operation}).Set(0)
	}
	for _, direction := range []string{"read", "write", "combined"} {
		dramBandwidth.With(prometheus.Labels{"direction": direction}).Set(0)
	}
	powerSupplyOnAC.Set(0)
	powerSupplyAdapterWatts.Set(-1)
	for _, direction := range []string{"upload", "download"} {
		tbNetworkSpeed.With(prometheus.Labels{"direction": direction}).Set(0)
	}
	for i := 0; i < sysInfo.CoreCount; i++ {
		cpuCoreUsage.WithLabelValues(strconv.Itoa(i), coreTypeForIndex(i, sysInfo)).Set(0)
	}
}

const maxPlausiblePowerWatts = 1000.0

func plausiblePowerW(w float64) float64 {
	if math.IsNaN(w) || math.IsInf(w, 0) || w < 0 || w > maxPlausiblePowerWatts {
		return 0
	}
	return w
}

func normalizeSocMetricsPower(m SocMetrics) SocMetrics {
	m.CPUPower = plausiblePowerW(m.CPUPower)
	m.GPUPower = plausiblePowerW(m.GPUPower)
	m.ANEPower = plausiblePowerW(m.ANEPower)
	m.DRAMPower = plausiblePowerW(m.DRAMPower)
	m.GPUSRAMPower = plausiblePowerW(m.GPUSRAMPower)
	m.SystemPower = plausiblePowerW(m.SystemPower)
	m.TotalPower = plausiblePowerW(m.TotalPower)

	componentSum := m.TotalPower
	totalPower := m.SystemPower
	if totalPower < componentSum {
		totalPower = componentSum
	}
	m.SystemPower = totalPower - componentSum
	m.TotalPower = totalPower
	return m
}

func cpuMetricsFromSoc(m SocMetrics, coreUsages []float64, avgUsage float64, throttled bool) CPUMetrics {
	return CPUMetrics{
		CPUW:             m.CPUPower,
		GPUW:             m.GPUPower,
		ANEW:             m.ANEPower,
		ANEActive:        m.ANEActive,
		ANEPowered:       m.ANEPowered,
		ANEExclave:       m.ANEExclave,
		ANEClusterCount:  m.ANEClusterCount,
		ANEClusterActive: m.ANEClusterActive,
		ANEReadBW:        m.ANEReadBW,
		ANEWriteBW:       m.ANEWriteBW,
		DRAMW:            m.DRAMPower,
		GPUSRAMW:         m.GPUSRAMPower,
		SystemW:          m.SystemPower,
		ChipW:            plausiblePowerW(m.ChipPower),
		DisplayW:         plausiblePowerW(m.DisplayPower),
		DCSW:             plausiblePowerW(m.DCSPower),
		SSDW:             plausiblePowerW(m.SSDPower),
		KeyboardW:        plausiblePowerW(m.KeyboardPower),
		DisplayOtherW:    estimateDisplayOtherPower(m.DisplayOn),
		WiFiW:            estimateWiFiPower(m.WiFiAwake),
		PackageW:         m.TotalPower,
		Throttled:        throttled,
		CPUTemp:          float64(m.CPUTemp),
		GPUTemp:          float64(m.GPUTemp),
		EClusterActive:   int(m.EClusterActive),
		PClusterActive:   int(m.PClusterActive),
		EClusterFreqMHz:  int(m.EClusterFreqMHz),
		PClusterFreqMHz:  int(m.PClusterFreqMHz),
		SClusterActive:   int(m.SClusterActive),
		SClusterFreqMHz:  int(m.SClusterFreqMHz),
		EClusterMaxMHz:   int(m.EClusterMaxMHz),
		PClusterMaxMHz:   int(m.PClusterMaxMHz),
		SClusterMaxMHz:   int(m.SClusterMaxMHz),
		DRAMReadBW:       m.DRAMReadBW,
		DRAMWriteBW:      m.DRAMWriteBW,
		DRAMBWCombined:   m.DRAMBWCombined,
		ANEBW:            m.ANEBWCombined,
		Fans:             m.Fans,
		TempSensors:      m.TempSensors,
		CoreUsages:       coreUsages,
		AvgUsage:         avgUsage,
	}
}

// aneMaxPowerW is the assumed full-tilt ANE power draw used for the
// power-based utilization estimate (historical mactop behavior).
const aneMaxPowerW = 8.0

// aneBWRefFloorGBs is the minimum bandwidth treated as "100% ANE activity"
// for the bandwidth-based estimate. A saturating conv workload measured
// ~3.5-3.8 GB/s of ANE fabric traffic on M1 Ultra; the reference grows
// adaptively if higher bandwidth is ever observed (maxANEBWSeen).
const aneBWRefFloorGBs = 4.0

// aneUtilizationPercent estimates Neural Engine utilization. It prefers the
// power-based estimate from the Energy Model ANE channel; when that channel
// is dead (macOS 27 beta zeroed all per-block energy counters) but the AMC
// "ANE RD/WR" byte counters show traffic, it falls back to a bandwidth-based
// activity estimate so ANE usage doesn't silently read 0 on newer OSes.
func aneUsesPowerTier(m CPUMetrics) bool {
	return m.ANEW > 0 || aneWattsSeen.Load()
}

func aneUtilizationPercent(m CPUMetrics) float64 {
	// 0. Power, once this session has seen the engine draw any, which is
	// when it is known that its power is reported here. Every other signal
	// below says whether the engine is awake, not how hard it works: on an
	// M5 Max the PMP floor residency read 100% for a workload drawing 1.5 W
	// and for one drawing 0.6 W alike, and stayed at 100% for five seconds
	// after a job that took 250 ms and 20 mJ.
	if m.ANEW > 0 {
		aneWattsSeen.Store(true)
	}
	if aneWattsSeen.Load() {
		return min(100, m.ANEW/aneMaxPowerW*100)
	}
	// 0a. Exclave ANE (M5 / M5 Max): CurrentPowerState is pinned high by
	// background macOS ML services, so the duty cycle is only meaningful as a
	// binary powered/idle state. Collapse to 0/100 and — crucially — do NOT
	// latch bandwidth/residency modes here: those make the gauge fall through to
	// a %-form label and render this binary value as a misleading percentage.
	if m.ANEExclave {
		if m.ANEActive > 0 {
			return 100
		}
		return 0
	}
	// 0b. IORegistry power-domain duty cycle (non-exclave Ultra dies on macOS 27
	// when PMP channels are empty for non-root): binary powered/idle per window.
	// Do NOT latch bandwidth mode here (like the exclave tier above): this signal
	// has no bandwidth component, and aneBWLabelMode already exempts ANEPowered so
	// the gauge shows "powered/idle (W)" rather than a misleading "@ 0.00 GB/s".
	if m.ANEPowered {
		pct := m.ANEActive
		if pct > 100 {
			pct = 100
		}
		if pct < 0 {
			pct = 0
		}
		return pct
	}
	// 1. PMP state-residency utilization (macOS 27+/M5): true time-above-
	//    idle-floor measurement parsed from the ANE-AF-BW / ANE-DCS-BW
	//    channels — the most accurate signal where it exists. Latch the
	//    bandwidth-form label: residency flowing while watts read 0 proves
	//    the energy counter is dead.
	if m.ANEActive > 0 {
		// This machine has a live PMP residency signal (M5-class). Latch it so
		// the history chart plots stored residency percentages as-is rather
		// than re-deriving them from bandwidth (which is a different quantity
		// and would diverge from this gauge).
		aneResidencyLatched.Store(true)
		if m.ANEW <= 0 {
			aneBWModeLatched.Store(true)
		}
		pct := m.ANEActive
		if pct > 100 {
			pct = 100
		}
		return pct
	}
	// 2. Energy Model power estimate (macOS 26 and any OS with working
	//    per-block energy counters).
	if m.ANEW > 0 {
		pct := m.ANEW / aneMaxPowerW * 100
		if pct > 100 {
			pct = 100
		}
		return pct
	}
	// 3. Bandwidth activity estimate (M1-M4 on macOS 27: AMC byte counters).
	return aneBandwidthUtilization(m)
}

// aneBandwidthUtilization is the tier-3 ANE estimate: the AMC/PMP byte-counter
// activity signal used on M1-M4 / macOS 27, where the energy counter is dead.
// It latches bandwidth-form labeling and scales the current traffic against an
// adaptive session-max reference. Returns 0 when no traffic is present.
func aneBandwidthUtilization(m CPUMetrics) float64 {
	if m.ANEBW <= 0 {
		return 0
	}
	// ANE traffic with zero watts proves the energy counter is dead (an idle
	// ANE produces neither). Latch bandwidth mode for the session so the UI
	// label stays in GB/s form even when traffic later drops to 0, instead of
	// reverting to a misleading "@ 0.00 W".
	aneBWModeLatched.Store(true)
	// Monotonic session max via CAS (callers run on several goroutines). 3%
	// ratchet hysteresis: a single burst-aligned sample window marginally above
	// the sustained plateau would otherwise become the permanent 100%
	// reference, pinning genuine saturation at a misleading 96-98%. Bursts
	// within 3% read as 100% via the clamp below; real step-ups beyond 3% still
	// re-scale the reference.
	for {
		cur := math.Float64frombits(maxANEBWSeenBits.Load())
		if m.ANEBW <= cur*1.03 {
			break
		}
		if maxANEBWSeenBits.CompareAndSwap(math.Float64bits(cur), math.Float64bits(m.ANEBW)) {
			break
		}
	}
	ref := max(math.Float64frombits(maxANEBWSeenBits.Load()), aneBWRefFloorGBs)
	pct := m.ANEBW / ref * 100
	if pct > 100 {
		pct = 100
	}
	return pct
}

// aneBWLabelMode reports whether ANE displays should use the bandwidth-form
// label (GB/s) instead of watts. True while the power channel yields nothing
// and either traffic is currently flowing or bandwidth mode was latched
// earlier this session. On OSes with a working energy counter (macOS 26) the
// latch never trips, so labels behave exactly as before.
func aneBWLabelMode(m CPUMetrics) bool {
	// The binary IORegistry power-state tiers have no non-root bandwidth signal
	// and render as a powered/idle word, so they never use the bandwidth-form
	// label: exclave ANE (M5 / M5 Max) and the non-exclave power-state fallback
	// (Ultra dies on macOS 27 where PMP is empty). For the latter, m.ANEActive is
	// the 0/100 duty cycle, which would otherwise trip the (m.ANEActive > 0) term
	// below and force a misleading "@ 0.00 GB/s" label every powered sample.
	if m.ANEExclave || m.ANEPowered {
		return false
	}
	// Where the engine's power is reported, an idle engine reads 0 W and
	// that is what the label says, not a bandwidth.
	if aneWattsSeen.Load() {
		return false
	}
	return m.ANEW <= 0 && (m.ANEActive > 0 || m.ANEBW > 0 || aneBWModeLatched.Load())
}

func gpuMetricsFromSoc(m SocMetrics) GPUMetrics {
	return GPUMetrics{
		FreqMHz:       int(m.GPUFreqMHz),
		ActivePercent: m.GPUActive,
		Power:         m.GPUPower + m.GPUSRAMPower,
		Temp:          m.GPUTemp,
	}
}

func averageCPUUsage(coreUsages []float64) float64 {
	if len(coreUsages) == 0 {
		return 0
	}
	total := 0.0
	for _, usage := range coreUsages {
		total += usage
	}
	return total / float64(len(coreUsages))
}

func averageCoreRange(coreUsages []float64, start, count int) float64 {
	if count <= 0 || start < 0 || len(coreUsages) < start+count {
		return 0
	}
	total := 0.0
	for _, usage := range coreUsages[start : start+count] {
		total += usage
	}
	return total / float64(count)
}

func calculateCoreAveragesForSystem(coreUsages []float64, sysInfo SystemInfo) (ecoreAvg, pcoreAvg, scoreAvg float64) {
	ecoreAvg = averageCoreRange(coreUsages, 0, sysInfo.ECoreCount)
	pcoreAvg = averageCoreRange(coreUsages, sysInfo.ECoreCount, sysInfo.PCoreCount)
	scoreAvg = averageCoreRange(coreUsages, sysInfo.ECoreCount+sysInfo.PCoreCount, sysInfo.SCoreCount)
	return ecoreAvg, pcoreAvg, scoreAvg
}

// clusterFreqRatio is how far a cluster's clock sits below its top DVFS
// state, as a 0..1 factor. Unknown data returns 1, i.e. no adjustment.
func clusterFreqRatio(freqMHz, maxFreqMHz int) float64 {
	if freqMHz <= 0 || maxFreqMHz <= 0 {
		return 1
	}
	if freqMHz >= maxFreqMHz {
		return 1
	}
	return float64(freqMHz) / float64(maxFreqMHz)
}

// effectiveCPUUsage is CPU usage relative to what the chip could do at full
// clock: each core's busy share is scaled by its cluster's current/top
// frequency, then averaged over all cores. Plain usage says 100% for a core
// that is busy at a third of its top frequency; this says about 33%.
func effectiveCPUUsage(c CPUMetrics, sysInfo SystemInfo) float64 {
	cores := effectiveCoreUsages(c, sysInfo)
	if len(cores) == 0 {
		return c.AvgUsage
	}
	return averageCPUUsage(cores)
}

// effectiveCoreUsages is the per-core form of effectiveCPUUsage: every
// core's busy share scaled by its cluster's current/top frequency.
func effectiveCoreUsages(c CPUMetrics, sysInfo SystemInfo) []float64 {
	if len(c.CoreUsages) == 0 {
		return nil
	}
	ratios := map[string]float64{
		"e": clusterFreqRatio(c.EClusterFreqMHz, c.EClusterMaxMHz),
		"p": clusterFreqRatio(c.PClusterFreqMHz, c.PClusterMaxMHz),
		"s": clusterFreqRatio(c.SClusterFreqMHz, c.SClusterMaxMHz),
	}
	out := make([]float64, len(c.CoreUsages))
	for i, usage := range c.CoreUsages {
		out[i] = usage * ratios[coreTypeForIndex(i, sysInfo)]
	}
	return out
}

func coreTypeForIndex(index int, sysInfo SystemInfo) string {
	if index < sysInfo.ECoreCount {
		return "e"
	}
	if index < sysInfo.ECoreCount+sysInfo.PCoreCount {
		return "p"
	}
	return "s"
}

// prometheusThermalStateValue maps the pressure level to a numeric gauge value
// matching the OSThermalPressureLevel scale (Nominal=0 .. Sleeping=4). Unknown
// reports 0.
func prometheusThermalStateValue(level thermalStateLevel) float64 {
	switch level {
	case thermalStateModerate:
		return 1
	case thermalStateHeavy:
		return 2
	case thermalStateTrapping:
		return 3
	case thermalStateSleeping:
		return 4
	default:
		return 0
	}
}

func updatePrometheusSystemInfo(sysInfo SystemInfo) {
	systemInfoGauge.With(prometheus.Labels{
		"model":          sysInfo.Name,
		"core_count":     fmt.Sprintf("%d", sysInfo.CoreCount),
		"e_core_count":   fmt.Sprintf("%d", sysInfo.ECoreCount),
		"p_core_count":   fmt.Sprintf("%d", sysInfo.PCoreCount),
		"s_core_count":   fmt.Sprintf("%d", sysInfo.SCoreCount),
		"gpu_core_count": fmt.Sprintf("%d", sysInfo.GPUCoreCount),
	}).Set(1)
}

func publishPrometheusMetrics(snapshot prometheusMetricsSnapshot) {
	// Skip all Set/With calls when the exporter is disabled. Each Gauge.Set on
	// a *Vec metric allocates a prometheus.Labels map plus fmt.Sprintf strings
	// per fan / sensor / core — pure waste in TUI-only mode and the dominant
	// per-tick allocation source on systems with many temperature sensors.
	if prometheusPort == "" {
		return
	}
	updatePrometheusSystemInfo(snapshot.SystemInfo)

	cpuMetrics := snapshot.CPUMetrics
	totalUsage := cpuMetrics.AvgUsage
	if len(cpuMetrics.CoreUsages) > 0 {
		totalUsage = averageCPUUsage(cpuMetrics.CoreUsages)
	}
	ecoreAvg, pcoreAvg, scoreAvg := calculateCoreAveragesForSystem(cpuMetrics.CoreUsages, snapshot.SystemInfo)

	cpuUsage.Set(totalUsage)
	ecoreUsage.Set(ecoreAvg)
	pcoreUsage.Set(pcoreAvg)
	scoreUsage.Set(scoreAvg)
	powerUsage.With(prometheus.Labels{"component": "cpu"}).Set(cpuMetrics.CPUW)
	powerUsage.With(prometheus.Labels{"component": "gpu"}).Set(cpuMetrics.GPUW)
	powerUsage.With(prometheus.Labels{"component": "ane"}).Set(cpuMetrics.ANEW)
	powerUsage.With(prometheus.Labels{"component": "dram"}).Set(cpuMetrics.DRAMW)
	powerUsage.With(prometheus.Labels{"component": "gpu_sram"}).Set(cpuMetrics.GPUSRAMW)
	powerUsage.With(prometheus.Labels{"component": "system"}).Set(cpuMetrics.SystemW)
	powerUsage.With(prometheus.Labels{"component": "total"}).Set(cpuMetrics.PackageW)
	socTemp.Set(cpuMetrics.CPUTemp)
	gpuTemp.Set(cpuMetrics.GPUTemp)
	thermalState.Set(prometheusThermalStateValue(snapshot.ThermalLevel))
	dramBandwidth.With(prometheus.Labels{"direction": "read"}).Set(cpuMetrics.DRAMReadBW)
	dramBandwidth.With(prometheus.Labels{"direction": "write"}).Set(cpuMetrics.DRAMWriteBW)
	dramBandwidth.With(prometheus.Labels{"direction": "combined"}).Set(cpuMetrics.DRAMBWCombined)

	memoryUsage.With(prometheus.Labels{"type": "used"}).Set(float64(snapshot.Memory.Used) / 1024 / 1024 / 1024)
	memoryUsage.With(prometheus.Labels{"type": "total"}).Set(float64(snapshot.Memory.Total) / 1024 / 1024 / 1024)
	memoryUsage.With(prometheus.Labels{"type": "swap_used"}).Set(float64(snapshot.Memory.SwapUsed) / 1024 / 1024 / 1024)
	memoryUsage.With(prometheus.Labels{"type": "swap_total"}).Set(float64(snapshot.Memory.SwapTotal) / 1024 / 1024 / 1024)
	memoryUsage.With(prometheus.Labels{"type": "compressed"}).Set(float64(snapshot.Memory.Compressed) / 1024 / 1024 / 1024)
	memoryPressureLevelGauge.Set(float64(snapshot.Memory.PressureLevel))
	memoryPressureApproxGauge.Set(snapshot.Memory.PressureApprox)

	for i, usage := range cpuMetrics.CoreUsages {
		cpuCoreUsage.WithLabelValues(strconv.Itoa(i), coreTypeForIndex(i, snapshot.SystemInfo)).Set(usage)
	}

	gpuUsage.Set(snapshot.GPUMetrics.ActivePercent)
	gpuFreqMHz.Set(float64(snapshot.GPUMetrics.FreqMHz))

	updatePrometheusThunderbolt(snapshot.TBNetStats, snapshot.RDMAStatus)
	updatePrometheusSensors(cpuMetrics.Fans, cpuMetrics.TempSensors)

	// -1 is the "battery unavailable" sentinel — used both when there is no
	// battery and when one is present but its capacity is unreadable (Percent
	// would otherwise be a bogus -1 charge level).
	if bat := GetBatteryInfo(); bat.Displayable() {
		batteryPercent.Set(float64(*bat.Percent))
		if bat.Charging {
			batteryCharging.Set(1)
		} else {
			batteryCharging.Set(0)
		}
	} else {
		batteryPercent.Set(-1)
		batteryCharging.Set(0)
	}

	// -1 means the hardware publishes no adapter rating, matching the
	// "unavailable" convention already used for batteryPercent. That is the
	// normal state on a desktop with an internal supply.
	supply := GetPowerSupply()
	if supply.OnACPower {
		powerSupplyOnAC.Set(1)
	} else {
		powerSupplyOnAC.Set(0)
	}
	if supply.Rated() {
		powerSupplyAdapterWatts.Set(float64(supply.AdapterWatts))
	} else {
		powerSupplyAdapterWatts.Set(-1)
	}
}

func updatePrometheusThunderbolt(tbStats []ThunderboltNetStats, rdmaStatus RDMAStatus) {
	var totalBytesIn, totalBytesOut float64
	for _, stat := range tbStats {
		totalBytesIn += stat.BytesInPerSec
		totalBytesOut += stat.BytesOutPerSec
	}
	tbNetworkSpeed.With(prometheus.Labels{"direction": "download"}).Set(totalBytesIn)
	tbNetworkSpeed.With(prometheus.Labels{"direction": "upload"}).Set(totalBytesOut)
	if rdmaStatus.Available {
		rdmaAvailable.Set(1)
	} else {
		rdmaAvailable.Set(0)
	}
}

func publishPrometheusNetDiskMetrics(metrics NetDiskMetrics) {
	// Same allocation-avoidance guard as publishPrometheusMetrics — every
	// .With(prometheus.Labels{...}).Set() builds a transient labels map, and
	// this is called every tick from collectNetDiskMetrics regardless of
	// whether the exporter is enabled.
	if prometheusPort == "" {
		return
	}
	networkSpeed.With(prometheus.Labels{"direction": "upload"}).Set(metrics.OutBytesPerSec / 1024)
	networkSpeed.With(prometheus.Labels{"direction": "download"}).Set(metrics.InBytesPerSec / 1024)
	diskIOSpeed.With(prometheus.Labels{"operation": "read"}).Set(metrics.ReadKBytesPerSec)
	diskIOSpeed.With(prometheus.Labels{"operation": "write"}).Set(metrics.WriteKBytesPerSec)
	diskIOPS.With(prometheus.Labels{"operation": "read"}).Set(metrics.ReadOpsPerSec)
	diskIOPS.With(prometheus.Labels{"operation": "write"}).Set(metrics.WriteOpsPerSec)
}

func GetCPUPercentages() ([]float64, error) {
	currentTimes, err := GetCPUUsage()
	if err != nil {
		return nil, err
	}
	if firstRun {
		lastCPUTimes = currentTimes
		firstRun = false
		return make([]float64, len(currentTimes)), nil
	}
	percentages := make([]float64, len(currentTimes))
	for i := range currentTimes {
		totalDelta := (currentTimes[i].User - lastCPUTimes[i].User) +
			(currentTimes[i].System - lastCPUTimes[i].System) +
			(currentTimes[i].Idle - lastCPUTimes[i].Idle) +
			(currentTimes[i].Nice - lastCPUTimes[i].Nice)

		activeDelta := (currentTimes[i].User - lastCPUTimes[i].User) +
			(currentTimes[i].System - lastCPUTimes[i].System) +
			(currentTimes[i].Nice - lastCPUTimes[i].Nice)

		if totalDelta > 0 {
			percentages[i] = (activeDelta / totalDelta) * 100.0
		}
		if percentages[i] < 0 {
			percentages[i] = 0
		} else if percentages[i] > 100 {
			percentages[i] = 100
		}
	}
	lastCPUTimes = currentTimes
	return percentages, nil
}

// Treat new devices and counter resets as new baselines, not traffic.
func counterRate(current, previous uint64, elapsed float64) float64 {
	if elapsed <= 0 || current < previous {
		return 0
	}
	return float64(current-previous) / elapsed
}

func netDiskRates(netNow, netBefore map[string]NativeNetMetric, diskNow, diskBefore map[string]NativeDiskMetric, elapsed float64) NetDiskMetrics {
	var metrics NetDiskMetrics
	for name, current := range netNow {
		if previous, exists := netBefore[name]; exists {
			metrics.InBytesPerSec += counterRate(current.BytesRecv, previous.BytesRecv, elapsed)
			metrics.OutBytesPerSec += counterRate(current.BytesSent, previous.BytesSent, elapsed)
			metrics.InPacketsPerSec += counterRate(current.PacketsRecv, previous.PacketsRecv, elapsed)
			metrics.OutPacketsPerSec += counterRate(current.PacketsSent, previous.PacketsSent, elapsed)
		}
	}
	for name, current := range diskNow {
		if previous, exists := diskBefore[name]; exists {
			metrics.ReadKBytesPerSec += counterRate(current.ReadBytes, previous.ReadBytes, elapsed) / 1024
			metrics.WriteKBytesPerSec += counterRate(current.WriteBytes, previous.WriteBytes, elapsed) / 1024
			metrics.ReadOpsPerSec += counterRate(current.ReadOps, previous.ReadOps, elapsed)
			metrics.WriteOpsPerSec += counterRate(current.WriteOps, previous.WriteOps, elapsed)
		}
	}
	return metrics
}

var previousNetworkDevices map[string]NativeNetMetric
var previousDiskDevices map[string]NativeDiskMetric

func getNetDiskMetrics() NetDiskMetrics {
	netDiskMutex.Lock()
	defer netDiskMutex.Unlock()
	now := time.Now()
	elapsed := now.Sub(lastNetDiskTime).Seconds()
	netMap, netErr := GetNativeNetworkMetrics()
	diskMap, diskErr := GetNativeDiskMetrics()
	// A failed snapshot invalidates its baseline; do not charge several
	// intervals of accumulated counters to one interval on recovery.
	if netErr != nil {
		netMap = nil
	}
	if diskErr != nil {
		diskMap = nil
	}
	metrics := netDiskRates(netMap, previousNetworkDevices, diskMap, previousDiskDevices, elapsed)
	previousNetworkDevices, previousDiskDevices = netMap, diskMap
	lastNetDiskTime = now
	return metrics
}

func collectNetDiskMetrics(done chan struct{}, netdiskMetricsChan chan NetDiskMetrics) {
	sleepTimer := time.NewTimer(time.Hour)
	if !sleepTimer.Stop() {
		select {
		case <-sleepTimer.C:
		default:
		}
	}
	defer sleepTimer.Stop()

	for {
		start := time.Now()

		netdiskMetrics := getNetDiskMetrics()
		publishPrometheusNetDiskMetrics(netdiskMetrics)
		select {
		case <-done:
			return
		case netdiskMetricsChan <- netdiskMetrics:
		default:
		}

		elapsed := time.Since(start)
		sleepTime := time.Duration(updateInterval)*time.Millisecond - elapsed
		if sleepTime > 0 {
			sleepTimer.Reset(sleepTime)
			select {
			case <-done:
				return
			case <-sleepTimer.C:
			case <-interruptChan:
				if !sleepTimer.Stop() {
					select {
					case <-sleepTimer.C:
					default:
					}
				}
			}
		}
	}
}

// dispatchMetrics sends metrics to channels without blocking, checking done for exit.
func dispatchMetrics(done chan struct{}, cpuCh chan CPUMetrics, gpuCh chan GPUMetrics,
	tbCh chan []ThunderboltNetStats, triggerCh chan struct{},
	cpu CPUMetrics, gpu GPUMetrics, tb []ThunderboltNetStats) bool {
	select {
	case <-done:
		return true
	case cpuCh <- cpu:
	default:
	}
	select {
	case gpuCh <- gpu:
	default:
	}
	select {
	case tbCh <- tb:
	default:
	}
	select {
	case triggerCh <- struct{}{}:
	default:
	}
	return false
}

func collectMetrics(done chan struct{}, cpumetricsChan chan CPUMetrics, gpumetricsChan chan GPUMetrics, tbNetStatsChan chan []ThunderboltNetStats, triggerProcessCollectionChan chan struct{}) {
	// Pre-calculate static info
	sysInfo := getSOCInfo()
	maxGPUFreq := GetMaxGPUFrequency()
	var maxFP32TFLOPs float64
	if maxGPUFreq > 0 && sysInfo.GPUCoreCount > 0 {
		maxFP32TFLOPs = float64(sysInfo.GPUCoreCount) * float64(maxGPUFreq) * 0.000256
	}

	sleepTimer := time.NewTimer(time.Hour)
	if !sleepTimer.Stop() {
		select {
		case <-sleepTimer.C:
		default:
		}
	}
	defer sleepTimer.Stop()

	for {
		start := time.Now()

		sampleDuration := max(updateInterval, 100)

		setFullTempList(wantAllTemps())
		m := normalizeSocMetricsPower(sampleSocMetrics(sampleDuration / 2))

		thermalLevel := getThermalStateLevel()
		thermalStr := thermalStateString(thermalLevel)
		throttled := thermalStateThrottled(thermalLevel)
		rdmaStatus := CheckRDMAAvailable()
		rdmaStat := rdmaStatus.Status

		coreUsages, _ := GetCPUPercentages()
		avgUsage := averageCPUUsage(coreUsages)
		cpuMetrics := cpuMetricsFromSoc(m, coreUsages, avgUsage, throttled)
		gpuMetrics := gpuMetricsFromSoc(m)

		// Compute frequency-adjusted effective GPU load (used by history_soc)
		if gpuMetrics.FreqMHz > 0 {
			maxFreq := GetGPUMaxFreqMHz()
			if maxFreq > 0 {
				eff := gpuMetrics.ActivePercent * (float64(gpuMetrics.FreqMHz) / float64(maxFreq))
				if eff > 100 {
					eff = 100
				}
				gpuMetrics.EffectiveLoad = eff
			} else {
				gpuMetrics.EffectiveLoad = gpuMetrics.ActivePercent
			}
		} else {
			gpuMetrics.EffectiveLoad = gpuMetrics.ActivePercent
		}

		tbNetStats := GetThunderboltNetStats()
		if prometheusPort != "" {
			publishPrometheusMetrics(prometheusMetricsSnapshot{
				SystemInfo:   sysInfo,
				CPUMetrics:   cpuMetrics,
				GPUMetrics:   gpuMetrics,
				Memory:       getMemoryMetrics(),
				TBNetStats:   tbNetStats,
				RDMAStatus:   rdmaStatus,
				ThermalLevel: thermalLevel,
			})
		}

		if dispatchMetrics(done, cpumetricsChan, gpumetricsChan, tbNetStatsChan, triggerProcessCollectionChan, cpuMetrics, gpuMetrics, tbNetStats) {
			return
		}

		// Push to menubar worker — snapshot net metrics under lock to avoid race
		if menubar {
			renderMutex.Lock()
			nd := lastNetDiskMetrics
			renderMutex.Unlock()
			pushMenuBarMetricsToWorker(m, cpuMetrics, gpuMetrics, nd, sysInfo, maxFP32TFLOPs, cpuMetrics.AvgUsage, thermalStr, rdmaStat)
		}

		// Push to overlay worker
		if overlay {
			renderMutex.Lock()
			nd := lastNetDiskMetrics
			renderMutex.Unlock()
			pushOverlayMetrics(m, cpuMetrics, gpuMetrics, nd, sysInfo, maxFP32TFLOPs, cpuMetrics.AvgUsage, thermalStr, rdmaStat)
		}

		elapsed := time.Since(start)
		sleepTime := time.Duration(updateInterval)*time.Millisecond - elapsed
		if sleepTime > 0 {
			sleepTimer.Reset(sleepTime)
			select {
			case <-done:
				return
			case <-sleepTimer.C:
			case <-interruptChan:
				if !sleepTimer.Stop() {
					select {
					case <-sleepTimer.C:
					default:
					}
				}
			}
		}
	}
}

// tempSensorChild caches a per-sensor child gauge so a tick does not build a
// prometheus.Labels map and re-hash the label values for every sensor (281
// sensors on an M5 Max Mac Studio). seen is the last generation the sensor was
// reported in; children not seen in the current one are deleted.
type tempSensorChild struct {
	gauge prometheus.Gauge
	seen  uint64
}

// Updated by the single metrics sampling loop; GaugeVec itself is concurrent-safe.
var (
	tempSensorChildren   = map[[2]string]*tempSensorChild{}
	tempSensorGeneration uint64
)

func updatePrometheusSensors(fans []FanInfo, sensors []TempSensor) {
	for _, fan := range fans {
		if fan.TachReadable {
			fanRPM.With(prometheus.Labels{"fan_id": fmt.Sprintf("%d", fan.ID), "fan_name": fan.Name}).Set(float64(fan.ActualRPM))
		} else {
			fanRPM.With(prometheus.Labels{"fan_id": fmt.Sprintf("%d", fan.ID), "fan_name": fan.Name}).Set(-1)
		}
	}
	tempSensorGeneration++
	for _, sensor := range sensors {
		id := [2]string{sensor.Key, sensor.Name}
		child := tempSensorChildren[id]
		if child == nil {
			child = &tempSensorChild{gauge: tempSensorGauge.WithLabelValues(sensor.Key, sensor.Name)}
			tempSensorChildren[id] = child
		}
		child.gauge.Set(sensor.Value)
		child.seen = tempSensorGeneration
	}
	for id, child := range tempSensorChildren {
		if child.seen != tempSensorGeneration {
			tempSensorGauge.DeleteLabelValues(id[0], id[1])
			delete(tempSensorChildren, id)
		}
	}
}

// wantAllTemps reports whether the TUI needs the full temperature sensor list:
// the fan layout shows it and Prometheus exports it. Every other layout shows
// only the CPU and GPU averages, so the per-sensor SMC reads can be skipped.
// Headless mode samples elsewhere and keeps the C default (full list).
func wantAllTemps() bool {
	return currentConfig.DefaultLayout == LayoutFan || prometheusPort != "" || menubar
}

func shouldCollectPorts() bool {
	// Full FD/socket enumeration is O(processes × FDs). Only pay for it when
	// the ports layout is active or Prometheus is exporting port gauges.
	// Headless mode collects ports separately in collectHeadlessData.
	return isPortsLayoutActive() || prometheusPort != ""
}

func shouldCollectProcesses() bool {
	if filterPID > 0 {
		return true
	}
	switch currentConfig.DefaultLayout {
	case LayoutGaugesOnly, LayoutSmall, LayoutMicro, LayoutPico,
		LayoutInfo, LayoutFan, LayoutHistorySoC, LayoutHistorySoCMem, LayoutPorts:
		return false
	default:
		return true
	}
}

func collectProcessMetrics(done chan struct{}, processMetricsChan chan []ProcessMetrics, portMetricsChan chan []PortMetrics, triggerChan chan struct{}) {
	for {
		select {
		case <-done:
			return
		case <-triggerChan:
			renderMutex.Lock()
			sysPct := lastGPUMetrics.ActivePercent
			collectProcs := shouldCollectProcesses()
			collectPorts := shouldCollectPorts()
			renderMutex.Unlock()

			if collectProcs {
				if processes, err := getProcessList(sysPct); err == nil {
					select {
					case <-done:
						return
					case processMetricsChan <- processes:
					default:
						select {
						case <-processMetricsChan:
						default:
						}
						select {
						case processMetricsChan <- processes:
						default:
						}
					}
				} else {
					stderrLogger.Printf("Error getting process list: %v\n", err)
				}
			}

			if !collectPorts {
				continue
			}
			if ports, err := collectListeningPorts(); err == nil {
				publishPrometheusPorts(ports)
				select {
				case portMetricsChan <- ports:
				default:
					select {
					case <-portMetricsChan:
					default:
					}
					select {
					case portMetricsChan <- ports:
					default:
					}
				}
			} else {
				stderrLogger.Printf("Error collecting listening ports: %v\n", err)
			}
		}
	}
}

func publishPrometheusPorts(ports []PortMetrics) {
	if prometheusPort == "" {
		return
	}
	total, external, tcp, udp := portsSummary(ports)
	listeningPortsTotal.Set(float64(total))
	listeningPortsExternal.Set(float64(external))
	listeningPortsByProto.With(prometheus.Labels{"protocol": "tcp"}).Set(float64(tcp))
	listeningPortsByProto.With(prometheus.Labels{"protocol": "udp"}).Set(float64(udp))
}

func getMemoryMetrics() MemoryMetrics {
	native, err := GetNativeMemoryMetrics()
	if err != nil {
		stderrLogger.Printf("Error getting native memory metrics: %v\n", err)
		return MemoryMetrics{}
	}
	level := native.PressureLevel
	return MemoryMetrics{
		Total:          native.Total,
		Used:           native.Used,
		Available:      native.Available,
		SwapTotal:      native.SwapTotal,
		SwapUsed:       native.SwapUsed,
		Compressed:     native.Compressed,
		Uncompressed:   native.Uncompressed,
		SwapIns:        native.SwapIns,
		SwapOuts:       native.SwapOuts,
		PressureLevel:  level,
		PressureState:  memoryPressureState(level),
		PressureApprox: memoryPressureApprox(level, native.Used, native.Total, native.SwapUsed, native.Compressed),
	}
}
