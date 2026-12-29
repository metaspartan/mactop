// Copyright (c) 2024-2026 Carsen Klock under MIT License
// menubar.go - Go wrappers for native macOS menu bar status item
package app

/*
#cgo CFLAGS: -x objective-c -fobjc-arc
#cgo LDFLAGS: -framework Cocoa -framework QuartzCore

typedef struct {
    double cpu_percent;
    double gpu_percent;
    double cpu_effective_percent;
    double gpu_effective_percent;
    int gpu_freq_max_mhz;
    int ecluster_max_mhz;
    int pcluster_max_mhz;
    int scluster_max_mhz;
    int core_count;
    double core_percent[64];
    double core_effective_percent[64];
    double ane_percent;
    int gpu_freq_mhz;
    unsigned long long mem_used_bytes;
    unsigned long long mem_total_bytes;
    unsigned long long swap_used_bytes;
    unsigned long long swap_total_bytes;
    unsigned long long mem_compressed_bytes;
    unsigned long long mem_uncompressed_bytes;
    unsigned long long swap_in_bytes;
    unsigned long long swap_out_bytes;
    double load_avg[3];
    double total_watts;
    double package_watts;
    double cpu_watts;
    double gpu_watts;
    double ane_watts;
    double dram_watts;
    double soc_temp;
    double cpu_temp;
    double gpu_temp;
    char thermal_state[32];
    char model_name[128];
    int gpu_core_count;
    int e_core_count;
    int p_core_count;
    int s_core_count;
    int ecluster_freq_mhz;
    double ecluster_active;
    int pcluster_freq_mhz;
    double pcluster_active;
    int scluster_freq_mhz;
    double scluster_active;
    double net_in_bytes_per_sec;
    double net_out_bytes_per_sec;
    double disk_read_kb_per_sec;
    double disk_write_kb_per_sec;
    double tflops_fp32;
    char rdma_status[64];
    double dram_bw_combined_gbs;
    double ane_bw_combined_gbs;
    int fan_count;
    int fan_rpm[4];
    char fan_name[4][32];
    int temp_group_count;
    char temp_group_id[6][8];
    double temp_group_avg[6];
    double temp_group_max[6];
    int mem_pressure_level;
    double mem_pressure_percent;
    char mem_pressure_state[24];
    double chip_watts;
    double display_watts;
    double ssd_watts;
    double keyboard_watts;
    double display_other_watts;
    double wifi_watts;
    double fan_watts;
    int on_battery;
    int battery_present;
    double battery_watts;
    int adapter_shown;
    double adapter_in_watts;
    int adapter_rated_watts;
    char disk_name[32];
    double disk_free_gb;
    double disk_total_gb;
    int net_link_kind;
    char net_link_text[48];
} menubar_metrics_t;

typedef struct {
    int sparkline_width;
    int sparkline_height;
    int show_cpu;
    int show_gpu;
    int show_ane;
    int show_memory;
    int show_power;
    int show_percent;
    int show_effective;
    int show_cpu_cores;
    int show_temp_fans;
    int gpu_area;
    int font_size;
    int power_font_size;
    int history_minutes;
    int item_spacing;
    int system_colors;
    int color_graphs;
    char cpu_color[8];
    char gpu_color[8];
    char ane_color[8];
    char mem_color[8];
    char label_color[8];
    char bar_order[64];
    char panel_sections[160];
    char panel_graphs[96];
    char cpu_icon[48];
    char gpu_icon[48];
    char ane_icon[48];
    char mem_icon[48];
    char power_icon[48];
} menubar_config_t;

// One row of the panel's process list.
typedef struct {
    int pid;
    double cpu_percent;
    double gpu_percent;
    unsigned long long rss_bytes;
    char name[64];
    char user[24];
} menubar_proc_t;

int initMenuBar(void);
void setMenuBarConfig(menubar_config_t *cfg);
void updateMenuBarMetrics(menubar_metrics_t *m);
void runMenuBarLoop(void);
void cleanupMenuBar(void);
*/
import "C"

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"runtime"
	"sort"
	"sync"
	"time"
	"unicode/utf8"
	"unsafe"

	"github.com/metaspartan/mactop/v2/internal/i18n"
)

// MenuBarMetricsPayload is the JSON structure sent from the main process
// to the menubar worker process via stdin.
type MenuBarMetricsPayload struct {
	SysInfo        SystemInfo     `json:"sys_info"`
	CPUMetrics     CPUMetrics     `json:"cpu_metrics"`
	GPUMetrics     GPUMetrics     `json:"gpu_metrics"`
	NetDiskMetrics NetDiskMetrics `json:"net_disk_metrics"`
	MemMetrics     MemoryMetrics  `json:"mem_metrics"`
	TFLOPs         float64        `json:"tflops"`
	CPUPercent     float64        `json:"cpu_percent"`
	CPUEffective   float64        `json:"cpu_effective"`
	CoreEffective  []float64      `json:"core_effective"`
	GPUFreqMaxMHz  int            `json:"gpu_freq_max_mhz"`
	ThermalState   string         `json:"thermal_state"`
	ThermalLevel   int            `json:"thermal_level"` // 0=nominal, 1=moderate, 2=heavy, 3=trapping, 4=sleeping
	RDMAStatus     string         `json:"rdma_status"`
	TotalPower     float64        `json:"total_power"`
	// Load averages over 1, 5 and 15 minutes.
	LoadAvg [3]float64 `json:"load_avg"`
	// Present only in the samples that read the full sensor list; the worker
	// keeps showing the last ones in between.
	TempGroups []MenuBarTempGroup `json:"temp_groups,omitempty"`
	// What changes slowly; read by the sender one sample in five.
	Slow MenuBarSlowInfo `json:"slow"`
}

// MenuBarSlowInfo is what the panel shows that neither changes by the second
// nor comes with the metrics sample: each is a system call of its own.
type MenuBarSlowInfo struct {
	// Power into the battery in watts: above zero while it charges, below
	// while it runs the machine. Its charge is not sent: the system's own
	// battery item shows that right beside this one.
	BatteryPresent bool `json:"battery_present"`
	// OnBattery is set while the battery, not an adapter, runs the machine.
	OnBattery    bool    `json:"on_battery"`
	BatteryWatts float64 `json:"battery_watts"`
	// Power coming in from the adapter and its rating, shown while one is
	// connected.
	AdapterShown      bool    `json:"adapter_shown"`
	AdapterInWatts    float64 `json:"adapter_in_watts"`
	AdapterRatedWatts int     `json:"adapter_rated_watts"`
	// The startup volume.
	DiskName    string  `json:"disk_name"`
	DiskFreeGB  float64 `json:"disk_free_gb"`
	DiskTotalGB float64 `json:"disk_total_gb"`
	// The link the machine is on: 1 Ethernet, 2 Wi-Fi, 0 none found.
	NetLinkKind int    `json:"net_link_kind"`
	NetLinkText string `json:"net_link_text"`
}

var (
	menubarSlowInfo MenuBarSlowInfo
	menubarSlowTick int
)

// currentMenuBarSlowInfo returns the slow figures, reading them afresh one
// call in five.
func currentMenuBarSlowInfo() MenuBarSlowInfo {
	menubarSlowTick++
	if menubarSlowTick%5 != 1 {
		return menubarSlowInfo
	}
	info := MenuBarSlowInfo{}
	if bat := GetBatteryInfo(); bat.Present {
		info.BatteryPresent = true
		info.OnBattery = !bat.OnACPower
		info.BatteryWatts = bat.PowerWatts
	}
	if adapter, ok := GetAdapterPower(); ok && adapter.Connected {
		info.AdapterShown = true
		info.AdapterInWatts = adapter.InWatts
		info.AdapterRatedWatts = adapter.RatedWatts
	}
	if volumes := getVolumes(); len(volumes) > 0 {
		info.DiskName = volumes[0].Name
		info.DiskFreeGB = volumes[0].Available
		info.DiskTotalGB = volumes[0].Total
	}
	info.NetLinkKind, info.NetLinkText = menubarNetLink(GetEthernetLinkInfo(), GetWiFiLinkInfo())
	menubarSlowInfo = info
	return info
}

// menubarNetLink picks the link to name in the panel: a wired one that is up
// before Wi-Fi, as the system routes.
func menubarNetLink(ethernet []EthernetLinkInfo, wifi *WiFiLinkInfo) (int, string) {
	for _, eth := range ethernet {
		if eth.LinkUp && eth.LinkSpeedMbps > 0 && (wifi == nil || eth.Name != wifi.InterfaceName) {
			return 1, fmt.Sprintf("%s \u00B7 %s", FormatLinkSpeed(eth.LinkSpeedMbps), eth.Name)
		}
	}
	if wifi != nil && wifi.IsConnected {
		generation := wifi.WiFiGeneration
		if generation == "" {
			generation = wifi.PHYMode
		}
		return 2, fmt.Sprintf("%s \u00B7 %d Mbps", generation, wifi.TxRateMbps)
	}
	return 0, ""
}

// copyToCChars copies s into a C char array, cut to fit and terminated.
func copyToCChars(dst []C.char, s string) {
	if len(dst) == 0 {
		return
	}
	b := []byte(s)
	if len(b) > len(dst)-1 {
		b = b[:len(dst)-1]
		// Not through the middle of a character: the reader would reject
		// the whole string.
		for len(b) > 0 && !utf8.Valid(b) {
			b = b[:len(b)-1]
		}
	}
	for i, c := range b {
		dst[i] = C.char(c)
	}
	dst[len(b)] = 0
}

// MenuBarTempGroup is the temperature of one part of the machine: the mean
// and the highest of its sensors.
type MenuBarTempGroup struct {
	ID  string  `json:"id"` // "e", "p", "s" for the CPU clusters, "ssd", "display"
	Avg float64 `json:"avg"`
	Max float64 `json:"max"`
}

// menubarTempGroupID says which part of the machine an SMC temperature key
// belongs to, or "" when it is not one the panel shows.
//
// The TUI's table goes by the second letter of the key and was written for
// chips with efficiency and performance cores. On an M5 Max, loading one
// cluster at a time (2026-12-05) showed it does not hold there:
//   - "Tp" rises fastest under a load on the super cores alone (+27..35 C
//     against +10..13 C for everything else) and less once the performance
//     cores are loaded too, so it is the super cluster, which the TUI calls
//     P-Core;
//   - "Tm" is the only group that rises further when the performance cores
//     join in (+6 C), so it is taken for that cluster, which the TUI calls
//     Memory;
//   - "Ts", the TUI's S-Core, follows its neighbours whatever is loaded and
//     is not shown.
//
// "TN"/"TH" stay level under CPU and GPU load, as storage would; that they
// are the SSD was not checked with a load of its own. Nor was "TD" checked
// to be the display: its keys did not move by half a degree while the GPU
// heated the chip by 45 C, which puts them outside the body, and fifteen of
// them are numbered as a grid of three rows by five, like backlight zones.
func menubarTempGroupID(key string, sysInfo SystemInfo) string {
	if len(key) != 4 || key[0] != 'T' {
		return ""
	}
	super := sysInfo.SCoreCount > 0
	switch key[1] {
	case 'p':
		if super {
			return "s"
		}
		return "p"
	case 'm':
		if super && sysInfo.PCoreCount > 0 {
			return "p"
		}
	case 'e':
		if sysInfo.ECoreCount > 0 {
			return "e"
		}
	case 'N', 'H':
		return "ssd"
	case 'D':
		return "display"
	}
	return ""
}

// menubarTempGroups reduces the sensor list to the groups the panel shows,
// in the order it shows them. Readings outside 10..115 C are dropped: the
// list has keys that read 0, 1, 99.9 or -3e8 all the time.
func menubarTempGroups(sensors []TempSensor, sysInfo SystemInfo) []MenuBarTempGroup {
	order := []string{"e", "p", "s", "ssd", "display"}
	sum := map[string]float64{}
	top := map[string]float64{}
	count := map[string]int{}
	for _, sensor := range sensors {
		id := menubarTempGroupID(sensor.Key, sysInfo)
		if id == "" || sensor.Value < 10 || sensor.Value > 115 {
			continue
		}
		sum[id] += sensor.Value
		count[id]++
		if sensor.Value > top[id] {
			top[id] = sensor.Value
		}
	}
	var groups []MenuBarTempGroup
	for _, id := range order {
		if count[id] > 0 {
			groups = append(groups, MenuBarTempGroup{ID: id, Avg: sum[id] / float64(count[id]), Max: top[id]})
		}
	}
	return groups
}

// menubarTempsDue reports whether this sample should read the full sensor
// list for the panel's temperature rows. Every key is an SMC round trip, so
// it is done for one sample in five: temperatures move slowly, and reading
// them every time cost the agent about a seventh more CPU.
var menubarTempTick int

func menubarTempsDue() bool {
	if menubarMetricsEncoder == nil {
		return false
	}
	menubarTempTick++
	return menubarTempTick%5 == 1
}

// The top GPU frequency is a property of the chip, so it is read once.
var menubarGPUMaxMHz = sync.OnceValue(GetGPUMaxFreqMHz)

// Temperature groups last received by the worker.
var cachedMenuBarTempGroups []MenuBarTempGroup

// Cached values for TUI+menubar dual mode
var (
	cachedMenuBarSysInfo  SystemInfo
	cachedMenuBarTFLOPs   float64
	menubarMetricsEncoder *json.Encoder
	menubarWorkerCmd      *exec.Cmd
	menubarWorkerStdin    io.WriteCloser
	menubarMu             sync.Mutex
	menubarLastRestart    time.Time
)

func boolToInt(b *bool, defaultVal C.int) C.int {
	if b == nil {
		return defaultVal
	}
	if *b {
		return 1
	}
	return 0
}

func copyColorToCBuf(dst *[8]C.char, hex string) {
	b := []byte(hex)
	if len(b) > 7 {
		b = b[:7]
	}
	for i, c := range b {
		dst[i] = C.char(c)
	}
	dst[len(b)] = 0
}

func applyMenuBarConfig() {
	mbCfg := loadMenuBarConfig()
	var ccfg C.menubar_config_t
	ccfg.sparkline_width = C.int(mbCfg.SparklineWidth)
	ccfg.sparkline_height = C.int(mbCfg.SparklineHeight)
	ccfg.show_cpu = boolToInt(mbCfg.ShowCPU, 1)
	ccfg.show_gpu = boolToInt(mbCfg.ShowGPU, 1)
	ccfg.show_ane = boolToInt(mbCfg.ShowANE, 1)
	ccfg.show_memory = boolToInt(mbCfg.ShowMemory, 0)
	ccfg.show_power = boolToInt(mbCfg.ShowPower, 1)
	ccfg.show_percent = boolToInt(mbCfg.ShowPercent, 0)
	ccfg.show_effective = boolToInt(mbCfg.ShowEffective, 0)
	ccfg.show_cpu_cores = boolToInt(mbCfg.ShowCPUCores, 0)
	ccfg.show_temp_fans = boolToInt(mbCfg.ShowTempFans, 0)
	ccfg.gpu_area = boolToInt(mbCfg.GPUArea, 0)
	ccfg.font_size = C.int(mbCfg.FontSize)
	ccfg.power_font_size = C.int(mbCfg.PowerFontSize)
	ccfg.history_minutes = C.int(mbCfg.HistoryMinutes)
	ccfg.item_spacing = C.int(defaultMenuBarItemSpacing)
	if mbCfg.ItemSpacing != nil && *mbCfg.ItemSpacing >= 0 {
		ccfg.item_spacing = C.int(*mbCfg.ItemSpacing)
	}
	ccfg.system_colors = boolToInt(mbCfg.SystemColors, 1)
	ccfg.color_graphs = boolToInt(mbCfg.ColorGraphs, 1)
	copyColorToCBuf(&ccfg.cpu_color, mbCfg.CPUColor)
	copyColorToCBuf(&ccfg.gpu_color, mbCfg.GPUColor)
	copyColorToCBuf(&ccfg.ane_color, mbCfg.ANEColor)
	copyColorToCBuf(&ccfg.mem_color, mbCfg.MemColor)
	copyColorToCBuf(&ccfg.label_color, mbCfg.LabelColor)
	copyToCChars(ccfg.bar_order[:], normalizeMenuBarOrder(mbCfg.BarOrder))
	copyToCChars(ccfg.panel_sections[:], mbCfg.PanelSections)
	copyToCChars(ccfg.panel_graphs[:], mbCfg.PanelGraphs)
	copyToCChars(ccfg.cpu_icon[:], mbCfg.CPUIcon)
	copyToCChars(ccfg.gpu_icon[:], mbCfg.GPUIcon)
	copyToCChars(ccfg.ane_icon[:], mbCfg.ANEIcon)
	copyToCChars(ccfg.mem_icon[:], mbCfg.MemIcon)
	copyToCChars(ccfg.power_icon[:], mbCfg.PowerIcon)
	C.setMenuBarConfig(&ccfg)
}

// cBoolToPtr converts a C int (0/1) to a Go *bool
func cBoolToPtr(v C.int) *bool {
	b := v != 0
	return &b
}

// GoSaveMenuBarConfig is called from ObjC when settings change
//
//export GoSaveMenuBarConfig
func GoSaveMenuBarConfig(sparklineWidth, sparklineHeight, showCPU, showGPU, showANE, showMem, showPower, showPercent, showEffective, showCPUCores, showTempFans, gpuArea,
	fontSize, powerFontSize, historyMinutes, itemSpacing, systemColors, colorGraphs C.int,
	cpuHex, gpuHex, aneHex, memHex, labelHex, cpuIcon, gpuIcon, aneIcon, memIcon, powerIcon *C.char) {
	if currentConfig.MenuBar == nil {
		currentConfig.MenuBar = &MenuBarConfig{}
	}
	m := currentConfig.MenuBar

	if sparklineWidth > 0 {
		m.SparklineWidth = int(sparklineWidth)
	}
	if sparklineHeight > 0 {
		m.SparklineHeight = int(sparklineHeight)
	}
	m.ShowCPU = cBoolToPtr(showCPU)
	m.ShowGPU = cBoolToPtr(showGPU)
	m.ShowANE = cBoolToPtr(showANE)
	m.ShowMemory = cBoolToPtr(showMem)
	m.ShowPower = cBoolToPtr(showPower)
	m.ShowPercent = cBoolToPtr(showPercent)
	m.ShowEffective = cBoolToPtr(showEffective)
	m.ShowCPUCores = cBoolToPtr(showCPUCores)
	m.ShowTempFans = cBoolToPtr(showTempFans)
	m.GPUArea = cBoolToPtr(gpuArea)
	m.SystemColors = cBoolToPtr(systemColors)
	m.ColorGraphs = cBoolToPtr(colorGraphs)
	if itemSpacing >= 0 {
		spacing := int(itemSpacing)
		m.ItemSpacing = &spacing
	}

	if fontSize > 0 {
		m.FontSize = int(fontSize)
	}
	if powerFontSize > 0 {
		m.PowerFontSize = int(powerFontSize)
	}
	if historyMinutes > 0 {
		m.HistoryMinutes = int(historyMinutes)
	}

	if cpuHex != nil {
		m.CPUColor = C.GoString(cpuHex)
	}
	if gpuHex != nil {
		m.GPUColor = C.GoString(gpuHex)
	}
	if aneHex != nil {
		m.ANEColor = C.GoString(aneHex)
	}
	if memHex != nil {
		m.MemColor = C.GoString(memHex)
	}
	if labelHex != nil {
		m.LabelColor = C.GoString(labelHex)
	}
	if cpuIcon != nil {
		m.CPUIcon = C.GoString(cpuIcon)
	}
	if gpuIcon != nil {
		m.GPUIcon = C.GoString(gpuIcon)
	}
	if aneIcon != nil {
		m.ANEIcon = C.GoString(aneIcon)
	}
	if memIcon != nil {
		m.MemIcon = C.GoString(memIcon)
	}
	if powerIcon != nil {
		m.PowerIcon = C.GoString(powerIcon)
	}

	saveConfig()
}

// GoSaveMenuBarPanelLayout is called from ObjC when a section or a graph of
// the panel has been dragged to a new place.
//
//export GoSaveMenuBarPanelLayout
func GoSaveMenuBarPanelLayout(sections, graphs *C.char) {
	if currentConfig.MenuBar == nil {
		currentConfig.MenuBar = &MenuBarConfig{}
	}
	if sections != nil {
		currentConfig.MenuBar.PanelSections = C.GoString(sections)
	}
	if graphs != nil {
		currentConfig.MenuBar.PanelGraphs = C.GoString(graphs)
	}
	saveConfig()
}

// menubarProcessOrder is how the panel's process list is sorted.
const (
	menubarProcessByCPU = iota
	menubarProcessByMemory
	menubarProcessByGPU
)

// menubarTopProcesses returns the first limit processes in the given order.
// Ties go to the lower PID, so rows of idle processes do not trade places
// from one reading to the next.
func menubarTopProcesses(processes []ProcessMetrics, order, limit int) []ProcessMetrics {
	key := func(p *ProcessMetrics) float64 {
		switch order {
		case menubarProcessByMemory:
			return float64(p.RSS)
		case menubarProcessByGPU:
			return p.GPU
		}
		return p.CPU
	}
	sorted := append([]ProcessMetrics(nil), processes...)
	sort.SliceStable(sorted, func(i, j int) bool {
		a, b := key(&sorted[i]), key(&sorted[j])
		if a != b {
			return a > b
		}
		return sorted[i].PID < sorted[j].PID
	})
	if limit >= 0 && len(sorted) > limit {
		sorted = sorted[:limit]
	}
	return sorted
}

// GoMenuBarProcesses fills out with the top processes for the panel's list
// and returns how many it wrote. The worker calls it only while the list is
// on screen: CPU shares are measured between two calls, so the first one
// after a pause reports none.
//
//export GoMenuBarProcesses
func GoMenuBarProcesses(out *C.menubar_proc_t, limit, order C.int, systemGPUPercent C.double) C.int {
	if out == nil || limit <= 0 {
		return 0
	}
	all, err := getAllProcesses(float64(systemGPUPercent))
	if err != nil {
		return 0
	}
	top := menubarTopProcesses(all, int(order), int(limit))
	rows := unsafe.Slice(out, int(limit))
	for i := range top {
		p := &top[i]
		row := &rows[i]
		row.pid = C.int(p.PID)
		row.cpu_percent = C.double(p.CPU)
		row.gpu_percent = C.double(p.GPU / 10.0)
		row.rss_bytes = C.ulonglong(p.RSS * 1024)
		copyToCChars(row.name[:], p.Command)
		copyToCChars(row.user[:], p.User)
	}
	return C.int(len(top))
}

// GoI18nT provides direct translation lookup to Objective-C
//
//export GoI18nT
func GoI18nT(id *C.char) *C.char {
	goID := C.GoString(id)
	translated := i18n.T(goID)
	// Return malloc'd string (caller must free)
	return C.CString(translated)
}

// startMenuBarWorker is the entry point for the child process (--menubar-worker).
// It reads JSON metrics from stdin and updates the menu bar on the main thread.
func startMenuBarWorker() {
	// NOTE: runtime.LockOSThread() is called in init() to ensure goroutine 1
	// stays on the main OS thread, which AppKit requires for NSWindow creation.

	i18n.Init(os.Getenv("MACTOP_LANG"))

	// Load config in the worker process so defaults/persistence works
	loadConfig()
	applyMenuBarConfig()

	// Initialize AppKit
	if ret := C.initMenuBar(); ret != 0 {
		fmt.Fprintf(os.Stderr, "Failed to initialize menu bar worker: %d\n", int(ret))
		os.Exit(1)
	}

	// We run the JSON decoder in a goroutine to feed updates.
	go func() {
		decoder := json.NewDecoder(os.Stdin)
		gcTicker := time.NewTicker(5 * time.Minute)
		defer gcTicker.Stop()
		for {
			select {
			case <-gcTicker.C:
				runtime.GC()
			default:
			}

			var payload MenuBarMetricsPayload
			if err := decoder.Decode(&payload); err != nil {
				// If stdin closes (parent dies), exit the worker
				os.Exit(0)
				return
			}

			// Update cached values needed for logic
			cachedMenuBarSysInfo = payload.SysInfo
			cachedMenuBarTFLOPs = payload.TFLOPs

			updateMenuBarFromPayload(payload)
		}
	}()

	applyMenuBarConfig()
	// This blocks on [NSApp run]
	C.runMenuBarLoop()
	C.cleanupMenuBar()
}

// updateMenuBarFromPayload updates the C struct from the decoded JSON payload
func updateMenuBarFromPayload(p MenuBarMetricsPayload) {
	var cm C.menubar_metrics_t

	// CPU Loading
	cm.cpu_percent = C.double(p.CPUPercent)
	cm.gpu_percent = C.double(p.GPUMetrics.ActivePercent)
	cm.cpu_effective_percent = C.double(p.CPUEffective)
	cm.gpu_effective_percent = C.double(p.GPUMetrics.EffectiveLoad)
	cm.gpu_freq_max_mhz = C.int(p.GPUFreqMaxMHz)
	cm.ecluster_max_mhz = C.int(p.CPUMetrics.EClusterMaxMHz)
	cm.pcluster_max_mhz = C.int(p.CPUMetrics.PClusterMaxMHz)
	cm.scluster_max_mhz = C.int(p.CPUMetrics.SClusterMaxMHz)

	// Per-core usage for the split CPU bar
	coreCount := len(p.CPUMetrics.CoreUsages)
	if coreCount > len(cm.core_percent) {
		coreCount = len(cm.core_percent)
	}
	cm.core_count = C.int(coreCount)
	for i := 0; i < coreCount; i++ {
		cm.core_percent[i] = C.double(p.CPUMetrics.CoreUsages[i])
		eff := p.CPUMetrics.CoreUsages[i]
		if i < len(p.CoreEffective) {
			eff = p.CoreEffective[i]
		}
		cm.core_effective_percent[i] = C.double(eff)
	}

	// Power-based when available, AMC bandwidth-based fallback otherwise
	// (same logic as the TUI gauge).
	cm.ane_percent = C.double(aneUtilizationPercent(p.CPUMetrics))

	cm.mem_used_bytes = C.ulonglong(p.MemMetrics.Used)
	cm.mem_pressure_level = C.int(p.MemMetrics.PressureLevel)
	cm.mem_pressure_percent = C.double(p.MemMetrics.PressureApprox)
	copyToCChars(cm.mem_pressure_state[:], p.MemMetrics.PressureState)
	cm.battery_present = C.int(boolToInt(&p.Slow.BatteryPresent, 0))
	cm.battery_watts = C.double(p.Slow.BatteryWatts)
	cm.adapter_shown = C.int(boolToInt(&p.Slow.AdapterShown, 0))
	cm.adapter_in_watts = C.double(p.Slow.AdapterInWatts)
	cm.adapter_rated_watts = C.int(p.Slow.AdapterRatedWatts)
	copyToCChars(cm.disk_name[:], p.Slow.DiskName)
	cm.disk_free_gb = C.double(p.Slow.DiskFreeGB)
	cm.disk_total_gb = C.double(p.Slow.DiskTotalGB)
	cm.net_link_kind = C.int(p.Slow.NetLinkKind)
	copyToCChars(cm.net_link_text[:], p.Slow.NetLinkText)
	cm.mem_total_bytes = C.ulonglong(p.MemMetrics.Total)
	cm.swap_used_bytes = C.ulonglong(p.MemMetrics.SwapUsed)
	cm.swap_total_bytes = C.ulonglong(p.MemMetrics.SwapTotal)
	cm.mem_compressed_bytes = C.ulonglong(p.MemMetrics.Compressed)
	cm.mem_uncompressed_bytes = C.ulonglong(p.MemMetrics.Uncompressed)
	cm.swap_in_bytes = C.ulonglong(p.MemMetrics.SwapIns)
	cm.swap_out_bytes = C.ulonglong(p.MemMetrics.SwapOuts)
	for i, v := range p.LoadAvg {
		cm.load_avg[i] = C.double(v)
	}

	cm.cpu_watts = C.double(p.CPUMetrics.CPUW)
	cm.gpu_watts = C.double(p.GPUMetrics.Power)
	cm.ane_watts = C.double(p.CPUMetrics.ANEW)
	// Memory with its controller: the two are one thing to whoever reads the
	// row, and the controller has no other place to go.
	cm.dram_watts = C.double(p.CPUMetrics.DRAMW + p.CPUMetrics.DCSW)
	// The "System" row: what the machine draws beyond the parts listed with
	// it (CPU, GPU, ANE, memory). TotalPower is the same number as PackageW
	// below, so passing it here made the row repeat "Total".
	cm.package_watts = C.double(p.CPUMetrics.SystemW)
	cm.total_watts = C.double(p.CPUMetrics.PackageW)
	cm.chip_watts = C.double(p.CPUMetrics.ChipW)
	cm.display_watts = C.double(p.CPUMetrics.DisplayW)
	cm.ssd_watts = C.double(p.CPUMetrics.SSDW)
	cm.keyboard_watts = C.double(p.CPUMetrics.KeyboardW)
	cm.display_other_watts = C.double(p.CPUMetrics.DisplayOtherW)
	cm.wifi_watts = C.double(p.CPUMetrics.WiFiW)
	cm.fan_watts = C.double(estimateFanPower(p.CPUMetrics.Fans))
	cm.on_battery = C.int(boolToInt(&p.Slow.OnBattery, 0))

	cm.gpu_freq_mhz = C.int(p.GPUMetrics.FreqMHz)
	cm.cpu_temp = C.double(p.CPUMetrics.CPUTemp)
	cm.gpu_temp = C.double(p.GPUMetrics.Temp)

	// Clusters
	cm.ecluster_active = C.double(float64(p.CPUMetrics.EClusterActive))
	cm.ecluster_freq_mhz = C.int(p.CPUMetrics.EClusterFreqMHz)
	cm.pcluster_active = C.double(float64(p.CPUMetrics.PClusterActive))
	cm.pcluster_freq_mhz = C.int(p.CPUMetrics.PClusterFreqMHz)
	cm.scluster_active = C.double(float64(p.CPUMetrics.SClusterActive))
	cm.scluster_freq_mhz = C.int(p.CPUMetrics.SClusterFreqMHz)

	// Network/Disk
	cm.net_in_bytes_per_sec = C.double(p.NetDiskMetrics.InBytesPerSec)
	cm.net_out_bytes_per_sec = C.double(p.NetDiskMetrics.OutBytesPerSec)
	cm.disk_read_kb_per_sec = C.double(p.NetDiskMetrics.ReadKBytesPerSec)
	cm.disk_write_kb_per_sec = C.double(p.NetDiskMetrics.WriteKBytesPerSec)

	// TFLOPs
	cm.tflops_fp32 = C.double(p.TFLOPs)

	// DRAM Bandwidth
	cm.dram_bw_combined_gbs = C.double(p.CPUMetrics.DRAMBWCombined)
	cm.ane_bw_combined_gbs = C.double(p.CPUMetrics.ANEBW)

	// SysInfo Mapping
	cm.gpu_core_count = C.int(p.SysInfo.GPUCoreCount)
	cm.e_core_count = C.int(p.SysInfo.ECoreCount)
	cm.p_core_count = C.int(p.SysInfo.PCoreCount)
	cm.s_core_count = C.int(p.SysInfo.SCoreCount)

	// Model Name
	modelBytes := []byte(p.SysInfo.Name)
	if len(modelBytes) > 127 {
		modelBytes = modelBytes[:127]
	}
	for i, b := range modelBytes {
		cm.model_name[i] = C.char(b)
	}
	cm.model_name[len(modelBytes)] = 0

	// Thermal State
	thermalBytes := []byte(p.ThermalState)
	if len(thermalBytes) > 31 {
		thermalBytes = thermalBytes[:31]
	}
	for i, b := range thermalBytes {
		cm.thermal_state[i] = C.char(b)
	}
	cm.thermal_state[len(thermalBytes)] = 0

	// RDMA Status
	rdmaBytes := []byte(p.RDMAStatus)
	if len(rdmaBytes) > 63 {
		rdmaBytes = rdmaBytes[:63]
	}
	for i, b := range rdmaBytes {
		cm.rdma_status[i] = C.char(b)
	}
	cm.rdma_status[len(rdmaBytes)] = 0

	// Temperature groups: the last ones read, see MenuBarMetricsPayload.
	if len(p.TempGroups) > 0 {
		cachedMenuBarTempGroups = p.TempGroups
	}
	groupCount := len(cachedMenuBarTempGroups)
	if groupCount > 6 {
		groupCount = 6
	}
	cm.temp_group_count = C.int(groupCount)
	for i := 0; i < groupCount; i++ {
		group := cachedMenuBarTempGroups[i]
		idBytes := []byte(group.ID)
		if len(idBytes) > 7 {
			idBytes = idBytes[:7]
		}
		for j, b := range idBytes {
			cm.temp_group_id[i][j] = C.char(b)
		}
		cm.temp_group_id[i][len(idBytes)] = 0
		cm.temp_group_avg[i] = C.double(group.Avg)
		cm.temp_group_max[i] = C.double(group.Max)
	}

	// Fans
	fanCount := len(p.CPUMetrics.Fans)
	if fanCount > 4 {
		fanCount = 4
	}
	cm.fan_count = C.int(fanCount)
	for i := 0; i < fanCount; i++ {
		cm.fan_rpm[i] = C.int(p.CPUMetrics.Fans[i].ActualRPM)
		nameBytes := []byte(p.CPUMetrics.Fans[i].Name)
		if len(nameBytes) > 31 {
			nameBytes = nameBytes[:31]
		}
		for j, b := range nameBytes {
			cm.fan_name[i][j] = C.char(b)
		}
		cm.fan_name[i][len(nameBytes)] = 0
	}

	C.updateMenuBarMetrics((*C.menubar_metrics_t)(unsafe.Pointer(&cm)))
}

// startMenuBarProcess spawns the worker process and sets up the pipe.
func startMenuBarProcess() error {
	exe, err := os.Executable()
	if err != nil {
		return fmt.Errorf("failed to get executable path: %v", err)
	}

	cmd := exec.Command(exe, "--menubar-worker")
	cmd.Env = append(os.Environ(), "MACTOP_LANG="+resolvedLanguage)

	stdin, err := cmd.StdinPipe()
	if err != nil {
		return fmt.Errorf("failed to get stdin pipe: %v", err)
	}

	cmd.Stderr = os.Stderr

	if err := cmd.Start(); err != nil {
		return fmt.Errorf("failed to start worker: %v", err)
	}

	menubarWorkerCmd = cmd
	menubarWorkerStdin = stdin
	menubarMetricsEncoder = json.NewEncoder(stdin)

	// Wait for worker in background
	go func() {
		if workerQuitEndsProcess(true, cmd.Wait()) {
			exitWithoutTUI()
		}
	}()

	return nil
}

// pushMenuBarMetricsToWorker sends metrics to the child process.
// If the worker has died, it automatically restarts with a 2s cooldown.
func pushMenuBarMetricsToWorker(sm SocMetrics, cpuMetrics CPUMetrics, gpuMetrics GPUMetrics, netDisk NetDiskMetrics, sysInfo SystemInfo, maxFP32TFLOPs float64, cpuPercent float64, thermalState string, rdmaStatus string) {
	menubarMu.Lock()
	defer menubarMu.Unlock()

	if menubarMetricsEncoder == nil {
		return
	}

	payload := MenuBarMetricsPayload{
		SysInfo:        sysInfo,
		CPUMetrics:     cpuMetrics,
		GPUMetrics:     gpuMetrics,
		NetDiskMetrics: netDisk,
		MemMetrics:     getMemoryMetrics(),
		TFLOPs:         maxFP32TFLOPs,
		CPUPercent:     cpuPercent,
		CPUEffective:   effectiveCPUUsage(cpuMetrics, sysInfo),
		CoreEffective:  effectiveCoreUsages(cpuMetrics, sysInfo),
		GPUFreqMaxMHz:  menubarGPUMaxMHz(),
		ThermalState:   thermalState,
		ThermalLevel:   int(getThermalStateLevel()),
		RDMAStatus:     rdmaStatus,
		TotalPower:     sm.TotalPower,
		LoadAvg:        getLoadAverage(),
		TempGroups:     menubarTempGroups(cpuMetrics.TempSensors, sysInfo),
		Slow:           currentMenuBarSlowInfo(),
	}

	if err := menubarMetricsEncoder.Encode(payload); err != nil {
		// Worker likely died — attempt restart with cooldown
		if time.Since(menubarLastRestart) < 2*time.Second {
			return // Too soon, skip this cycle
		}
		stderrLogger.Printf("Menubar worker pipe broken, restarting: %v\n", err)
		menubarLastRestart = time.Now()

		// Clean up old resources
		if menubarWorkerStdin != nil {
			menubarWorkerStdin.Close()
		}
		if menubarWorkerCmd != nil && menubarWorkerCmd.Process != nil {
			menubarWorkerCmd.Process.Kill()
		}
		menubarMetricsEncoder = nil

		if restartErr := startMenuBarProcess(); restartErr != nil {
			stderrLogger.Printf("Failed to restart menubar worker: %v\n", restartErr)
		}
	}
}
