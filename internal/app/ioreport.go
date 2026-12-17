// Copyright (c) 2024-2026 Carsen Klock under MIT License
// ioreport.go - Go wrappers for IOReport power/thermal metrics
package app

import (
	"fmt"
)

/*
#cgo CFLAGS: -x objective-c
#cgo LDFLAGS: -framework CoreFoundation -framework CoreGraphics -framework IOKit -framework Foundation -framework CoreWLAN -lIOReport
#include <mach/mach_host.h>
#include <mach/processor_info.h>
#include <mach/mach_init.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>

typedef struct IOReportSubscriptionRef* IOReportSubscriptionRef;

extern CFDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group, CFStringRef subgroup, uint64_t a, uint64_t b, uint64_t c);
extern void IOReportMergeChannels(CFDictionaryRef a, CFDictionaryRef b, CFTypeRef unused);
extern IOReportSubscriptionRef IOReportCreateSubscription(void* a, CFMutableDictionaryRef channels, CFMutableDictionaryRef* out, uint64_t d, CFTypeRef e);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef sub, CFMutableDictionaryRef channels, CFTypeRef unused);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef a, CFDictionaryRef b, CFTypeRef unused);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef item, int32_t idx);
extern CFStringRef IOReportChannelGetGroup(CFDictionaryRef item);
extern CFStringRef IOReportChannelGetSubGroup(CFDictionaryRef item);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef item);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef item);
extern int32_t IOReportStateGetCount(CFDictionaryRef item);
extern CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef item, int32_t idx);
extern int64_t IOReportStateGetResidency(CFDictionaryRef item, int32_t idx);

typedef void* IOHIDEventSystemClientRef;
typedef void* IOHIDServiceClientRef;
typedef void* IOHIDEventRef;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef matching);
extern CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef client);
extern CFStringRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef key);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timeout);
extern double IOHIDEventGetFloatValue(IOHIDEventRef event, int64_t field);

typedef struct {
    char name[32];
    int actualRPM;
    int minRPM;
    int maxRPM;
    int targetRPM;
    int mode;
    int id;
    int tachReadable;
} fan_info_t;

typedef struct {
    char key[5];
    char name[64];
    float value;
} temp_sensor_t;

typedef struct {
    double cpuPower;
    double gpuPower;
    double anePower;
    double dramPower;
    double gpuSramPower;
    double systemPower;
    double chipPower;
    double displayPower;
    double dcsPower;
    double ssdPower;
    double keyboardPower;
    int displayOn;
    double wifiAwake;
    int gpuFreqMHz;
    double gpuActive;
    double aneActive;
    double eClusterActive;
    double pClusterActive;
    double sClusterActive;
    int eClusterFreqMHz;
    int pClusterFreqMHz;
    int sClusterFreqMHz;
    int eClusterMaxFreqMHz;
    int pClusterMaxFreqMHz;
    int sClusterMaxFreqMHz;
    float socTemp;
    float cpuTemp;
    float gpuTemp;
    int64_t dramReadBytes;
    int64_t dramWriteBytes;
    int64_t aneReadBytes;
    int64_t aneWriteBytes;
    int64_t actualDurationNs;
    int aneClusterCount;
    double aneClusterActive[4];
    int aneIsPowerState;
    int aneIsExclave;
    int fanCount;
    fan_info_t fans[8];
    int tempSensorCount;
    temp_sensor_t temps[512];
} PowerMetrics;

int initIOReport();
PowerMetrics samplePowerMetrics(int durationMs);
void cleanupIOReport();
int getThermalState();
extern void debugIOReport(void);
extern void printAllChannels(void);
extern void debugMonitorChannels(int durationMs);
extern void dumpAllSMCTemps(void);
extern void dumpSMCPowerKeys(void);
extern void dumpIOReportDebug(void);
extern void setExpectedCoreCounts(int eCores, int pCores, int sCores);
extern void setWantAllTemps(int want);
int setFanForceTest(int enabled);
int setFanMode(int fanIndex, int mode);
int setFanTarget(int fanIndex, int rpm);
int resetFansToAuto();
int getFanList(fan_info_t *fans, int maxFans);

// Wi-Fi link info structure (defined in ioreport.m)
typedef struct {
    char interface_name[32];
    char phy_mode[32];
    char wifi_generation[16];
    int tx_rate_mbps;
    int is_connected;
} wifi_link_info_t;

int get_wifi_link_info(wifi_link_info_t *info);
*/
import "C"

// FanInfo represents a single system fan's state
type FanInfo struct {
	ID        int    `json:"id"`
	Name      string `json:"name"`
	ActualRPM int    `json:"actual_rpm"`
	MinRPM    int    `json:"min_rpm"`
	MaxRPM    int    `json:"max_rpm"`
	TargetRPM int    `json:"target_rpm"`
	Mode      int    `json:"mode"` // 0=auto, 1=forced

	TachReadable bool `json:"tach_readable"`
}

// TempSensor represents a single temperature sensor reading
type TempSensor struct {
	Key   string  `json:"key"`
	Name  string  `json:"name"`
	Value float64 `json:"value"`
}

type SocMetrics struct {
	CPUPower     float64 `json:"cpu_power"`
	GPUPower     float64 `json:"gpu_power"`
	ANEPower     float64 `json:"ane_power"`
	DRAMPower    float64 `json:"dram_power"`
	GPUSRAMPower float64 `json:"gpu_sram_power"`
	SystemPower  float64 `json:"system_power"`
	// ChipPower is the whole chip by the AppleCLPC driver's account; 0 where
	// that report is not known.
	ChipPower float64 `json:"chip_power,omitempty"`
	// DisplayPower is the built-in display's backlight; 0 without one.
	DisplayPower float64 `json:"display_power,omitempty"`
	// DCSPower is the memory controller, apart from the memory itself.
	DCSPower float64 `json:"dcs_power,omitempty"`
	// SSDPower is the internal SSD and KeyboardPower the keyboard backlight,
	// both from SMC rails; 0 where the keys are absent.
	SSDPower      float64 `json:"ssd_power,omitempty"`
	KeyboardPower float64 `json:"keyboard_power,omitempty"`
	// DisplayOn is whether the built-in display is lit.
	DisplayOn bool `json:"display_on,omitempty"`
	// WiFiAwake is the share of the sample the Wi-Fi radio was out of power
	// save, 0..1; below zero when it is off or unknown.
	WiFiAwake       float64 `json:"wifi_awake"`
	TotalPower      float64 `json:"total_power"`
	GPUFreqMHz      int32   `json:"gpu_freq_mhz"`
	GPUActive       float64 `json:"gpu_active"`
	EClusterActive  float64 `json:"e_cluster_active"`
	PClusterActive  float64 `json:"p_cluster_active"`
	SClusterActive  float64 `json:"s_cluster_active,omitempty"`
	EClusterFreqMHz int32   `json:"e_cluster_freq_mhz"`
	PClusterFreqMHz int32   `json:"p_cluster_freq_mhz"`
	SClusterFreqMHz int32   `json:"s_cluster_freq_mhz,omitempty"`
	EClusterMaxMHz  int32   `json:"e_cluster_max_freq_mhz,omitempty"`
	PClusterMaxMHz  int32   `json:"p_cluster_max_freq_mhz,omitempty"`
	SClusterMaxMHz  int32   `json:"s_cluster_max_freq_mhz,omitempty"`
	SocTemp         float32 `json:"soc_temp"`
	CPUTemp         float32 `json:"cpu_temp"`
	GPUTemp         float32 `json:"gpu_temp"`
	DRAMReadBW      float64 `json:"dram_read_bw_gbs"`
	DRAMWriteBW     float64 `json:"dram_write_bw_gbs"`
	DRAMBWCombined  float64 `json:"dram_bw_combined_gbs"`
	ANEReadBW       float64 `json:"ane_read_bw_gbs"`
	ANEWriteBW      float64 `json:"ane_write_bw_gbs"`
	ANEBWCombined   float64 `json:"ane_bw_combined_gbs"`
	ANEActive       float64 `json:"ane_active"`
	// ANEPowered is true when ANEActive is the binary ANE power-domain signal
	// (M5 Max / macOS 27 non-root fallback) rather than a true utilization %.
	ANEPowered bool `json:"ane_powered,omitempty"`
	// ANEExclave is true on exclave-based ANE drivers (M5 / M5 Max), where the
	// power-state signal is binary powered/idle only — never a utilization %.
	ANEExclave bool `json:"ane_exclave,omitempty"`
	// Per-cluster ANE power-domain duty (0-100%) from each H11ANEIn node.
	ANEClusterCount  int          `json:"ane_cluster_count,omitempty"`
	ANEClusterActive []float64    `json:"ane_cluster_active,omitempty"`
	Fans             []FanInfo    `json:"-"`
	TempSensors      []TempSensor `json:"-"`
}

func initSocMetrics() error {
	// Pass expected core counts to C for HID sensor validation.
	// HID per-core sensors are only used when count >= expected physical cores.
	sysInfo := getSOCInfo()
	C.setExpectedCoreCounts(C.int(sysInfo.ECoreCount), C.int(sysInfo.PCoreCount), C.int(sysInfo.SCoreCount))

	if ret := C.initIOReport(); ret != 0 {
		return fmt.Errorf("initIOReport failed with code %d", ret)
	}
	return nil
}

// DumpIOReportDebug runs the standalone diagnostic dump (works even if initIOReport fails).
func DumpIOReportDebug() {
	C.dumpIOReportDebug()
}

// aneClusterActiveSlice converts the C per-die ANE activity array into a Go
// slice, skipping negative (absent) entries. Capped at 4 dies.
func aneClusterActiveSlice(pm C.PowerMetrics) (int, []float64) {
	count := int(pm.aneClusterCount)
	active := make([]float64, 0, count)
	for i := 0; i < count && i < 4; i++ {
		if pm.aneClusterActive[i] >= 0 {
			active = append(active, float64(pm.aneClusterActive[i]))
		}
	}
	return count, active
}

// setFullTempList tells the sampler whether the next samples read the full
// temperature sensor list (every SMC key, NVMe, NAND), see wantAllTemps.
func setFullTempList(want bool) {
	flag := C.int(0)
	if want {
		flag = 1
	}
	C.setWantAllTemps(flag)
}

func sampleSocMetrics(durationMs int) SocMetrics {
	pm := C.samplePowerMetrics(C.int(durationMs))

	// Prefer actual wall-clock interval captured in C around the two IOReport
	// snapshots — that is the true window the byte counters span. Fall back to
	// the requested durationMs only if the C timing was unavailable. Using the
	// actual interval keeps GB/s correct under scheduler jitter and under the
	// power-derived fallback, which scales bytes by sampleSec internally.
	var dramReadBW, dramWriteBW, dramBWCombined float64
	intervalSec := float64(pm.actualDurationNs) / 1e9
	if intervalSec <= 0 && durationMs > 0 {
		intervalSec = float64(durationMs) / 1000.0
	}
	if intervalSec > 0 {
		dramReadBW = float64(pm.dramReadBytes) / intervalSec / 1e9
		dramWriteBW = float64(pm.dramWriteBytes) / intervalSec / 1e9
		dramBWCombined = float64(pm.dramReadBytes+pm.dramWriteBytes) / intervalSec / 1e9
	}
	// ANE bandwidth uses the same actual-interval divisor as DRAM BW so the
	// GB/s is exact regardless of scheduler jitter (the C layer already chose
	// the best byte source: AMC counters on M1-M4, PMP AMCC histograms on
	// M4 Pro/Max and per-die AMCC0/AMCC1 on M3 Ultra, PMP/power histograms on M5+).
	var aneReadBW, aneWriteBW, aneBWCombined float64
	if intervalSec > 0 {
		aneReadBW = float64(pm.aneReadBytes) / intervalSec / 1e9
		aneWriteBW = float64(pm.aneWriteBytes) / intervalSec / 1e9
		aneBWCombined = float64(pm.aneReadBytes+pm.aneWriteBytes) / intervalSec / 1e9
	}

	// Detect dead per-block energy counters deterministically, from the very
	// first sample (including the 50 ms seed): on any working OS, CPU and DRAM
	// energy can never both be exactly zero across a sampling window — the
	// sampler itself executes on a CPU core during the window (≥25 mJ even on
	// an E-core at 50 ms) and DRAM refresh alone draws ~0.3 W (≥15 mJ), both
	// far above the 1 mJ counter resolution. macOS 27 beta zeroes every
	// per-block Energy Model counter while the aggregate "GPU Energy" channel
	// keeps flowing — so gpuPower > 0 alongside zero CPU+DRAM is positive
	// proof of the selective breakage AND that this sample's delta pipeline
	// produced data at all. Requiring it means a transient all-zero delta
	// (e.g. a startup hiccup on a healthy OS, where GPU would also read 0)
	// can never mislatch the session into bandwidth-form labels. No ANE
	// traffic required first, no OS-version sniffing; a sample with working
	// watts (ANEW > 0) still takes precedence in the display, so a future
	// fixed OS reverts automatically.
	if intervalSec >= 0.04 && pm.gpuPower > 0 && pm.cpuPower == 0 && pm.dramPower == 0 {
		aneBWModeLatched.Store(true)
	}

	// Convert fan data from C arrays to Go slices
	fans := make([]FanInfo, int(pm.fanCount))
	for i := 0; i < int(pm.fanCount) && i < 8; i++ {
		cf := pm.fans[i]
		fans[i] = FanInfo{
			ID:           int(cf.id),
			Name:         C.GoString(&cf.name[0]),
			ActualRPM:    int(cf.actualRPM),
			MinRPM:       int(cf.minRPM),
			MaxRPM:       int(cf.maxRPM),
			TargetRPM:    int(cf.targetRPM),
			Mode:         int(cf.mode),
			TachReadable: cf.tachReadable != 0,
		}
	}

	// Convert temp sensor data from C arrays to Go slices
	tempSensors := make([]TempSensor, int(pm.tempSensorCount))
	for i := 0; i < int(pm.tempSensorCount) && i < 512; i++ {
		ct := pm.temps[i]
		tempSensors[i] = TempSensor{
			Key:   C.GoString(&ct.key[0]),
			Name:  C.GoString(&ct.name[0]),
			Value: float64(ct.value),
		}
	}

	aneClusterCount, aneClusterActive := aneClusterActiveSlice(pm)

	return SocMetrics{
		CPUPower:         float64(pm.cpuPower),
		GPUPower:         float64(pm.gpuPower),
		ANEPower:         float64(pm.anePower),
		DRAMPower:        float64(pm.dramPower),
		GPUSRAMPower:     float64(pm.gpuSramPower),
		SystemPower:      float64(pm.systemPower),
		ChipPower:        float64(pm.chipPower),
		DisplayPower:     float64(pm.displayPower),
		DCSPower:         float64(pm.dcsPower),
		SSDPower:         float64(pm.ssdPower),
		KeyboardPower:    float64(pm.keyboardPower),
		DisplayOn:        pm.displayOn != 0,
		WiFiAwake:        float64(pm.wifiAwake),
		TotalPower:       float64(pm.cpuPower) + float64(pm.gpuPower) + float64(pm.anePower) + float64(pm.dramPower) + float64(pm.gpuSramPower),
		GPUFreqMHz:       int32(pm.gpuFreqMHz),
		GPUActive:        float64(pm.gpuActive),
		EClusterActive:   float64(pm.eClusterActive),
		PClusterActive:   float64(pm.pClusterActive),
		SClusterActive:   float64(pm.sClusterActive),
		EClusterFreqMHz:  int32(pm.eClusterFreqMHz),
		PClusterFreqMHz:  int32(pm.pClusterFreqMHz),
		SClusterFreqMHz:  int32(pm.sClusterFreqMHz),
		EClusterMaxMHz:   int32(pm.eClusterMaxFreqMHz),
		PClusterMaxMHz:   int32(pm.pClusterMaxFreqMHz),
		SClusterMaxMHz:   int32(pm.sClusterMaxFreqMHz),
		SocTemp:          float32(pm.socTemp),
		CPUTemp:          float32(pm.cpuTemp),
		GPUTemp:          float32(pm.gpuTemp),
		DRAMReadBW:       dramReadBW,
		DRAMWriteBW:      dramWriteBW,
		DRAMBWCombined:   dramBWCombined,
		ANEReadBW:        aneReadBW,
		ANEWriteBW:       aneWriteBW,
		ANEBWCombined:    aneBWCombined,
		ANEActive:        float64(pm.aneActive),
		ANEPowered:       pm.aneIsPowerState != 0,
		ANEExclave:       pm.aneIsExclave != 0,
		ANEClusterCount:  aneClusterCount,
		ANEClusterActive: aneClusterActive,
		Fans:             fans,
		TempSensors:      tempSensors,
	}
}

func cleanupSocMetrics() {
	C.cleanupIOReport()
}

func getSocThermalState() int {
	return int(C.getThermalState())
}

// SetFanForceTest enables/disables SMC force test mode (required on M3/M4+ for manual fan control)
func SetFanForceTest(enabled bool) error {
	val := C.int(0)
	if enabled {
		val = C.int(1)
	}
	if C.setFanForceTest(val) != 0 {
		return fmt.Errorf("failed to set fan force test mode")
	}
	return nil
}

// SetFanMode sets a fan to auto (0) or forced/manual (1) mode
func SetFanMode(fanIndex, mode int) error {
	if C.setFanMode(C.int(fanIndex), C.int(mode)) != 0 {
		return fmt.Errorf("failed to set fan %d mode to %d", fanIndex, mode)
	}
	return nil
}

// SetFanTarget sets the target RPM for a fan (clamped to min/max by C layer)
func SetFanTarget(fanIndex, rpm int) error {
	if C.setFanTarget(C.int(fanIndex), C.int(rpm)) != 0 {
		return fmt.Errorf("failed to set fan %d target to %d RPM", fanIndex, rpm)
	}
	return nil
}

// ResetFansToAuto restores all fans to automatic control
func ResetFansToAuto() error {
	if C.resetFansToAuto() != 0 {
		return fmt.Errorf("failed to reset fans to auto")
	}
	return nil
}

// GetFanList reads current fan state directly from the SMC. Unlike
// sampleSocMetrics it does not require initSocMetrics(), so the one-shot
// headless fan commands can use it without the full IOReport pipeline.
func GetFanList() []FanInfo {
	var cf [8]C.fan_info_t
	n := int(C.getFanList(&cf[0], C.int(len(cf))))
	fans := make([]FanInfo, 0, n)
	for i := 0; i < n && i < len(cf); i++ {
		fans = append(fans, FanInfo{
			ID:           int(cf[i].id),
			Name:         C.GoString(&cf[i].name[0]),
			ActualRPM:    int(cf[i].actualRPM),
			MinRPM:       int(cf[i].minRPM),
			MaxRPM:       int(cf[i].maxRPM),
			TargetRPM:    int(cf[i].targetRPM),
			Mode:         int(cf[i].mode),
			TachReadable: cf[i].tachReadable != 0,
		})
	}
	return fans
}

// DebugIOReport prints all available IOReport channels and groups to stdout
func DebugIOReport() {
	C.debugIOReport()
}

// DumpAllSMCTemps prints all SMC temperature keys with raw values for diagnostics
func DumpAllSMCTemps() {
	C.dumpAllSMCTemps()
}

// DumpSMCPowerKeys prints the SMC power keys with their declared types, plus
// any key that decodes into the kW-artifact range.
func DumpSMCPowerKeys() {
	C.dumpSMCPowerKeys()
}

// WiFiLinkInfo represents Wi-Fi interface link information
type WiFiLinkInfo struct {
	InterfaceName  string // Interface name (en0, en1, etc.)
	PHYMode        string // "802.11n", "802.11ac", "802.11ax", etc.
	WiFiGeneration string // "Wi-Fi 4", "Wi-Fi 5", "Wi-Fi 6", etc.
	TxRateMbps     int    // Current transmit rate in Mbps
	IsConnected    bool   // True if associated to a network
}

// GetWiFiLinkInfo returns Wi-Fi link information
func GetWiFiLinkInfo() *WiFiLinkInfo {
	var info C.wifi_link_info_t
	ret := C.get_wifi_link_info(&info)
	if ret != 0 {
		return nil
	}
	return &WiFiLinkInfo{
		InterfaceName:  C.GoString(&info.interface_name[0]),
		PHYMode:        C.GoString(&info.phy_mode[0]),
		WiFiGeneration: C.GoString(&info.wifi_generation[0]),
		TxRateMbps:     int(info.tx_rate_mbps),
		IsConnected:    info.is_connected != 0,
	}
}
