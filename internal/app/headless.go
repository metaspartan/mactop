package app

import (
	"encoding/csv"
	"encoding/json"
	"encoding/xml"
	"fmt"
	"math"
	"os"
	"os/signal"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/metaspartan/mactop/v2/internal/i18n"
	"github.com/toon-format/toon-go"
	"gopkg.in/yaml.v3"
)

func safeFloat64At(slice []float64, index int) float64 {
	if index >= 0 && index < len(slice) {
		return slice[index]
	}
	return 0.0
}

// HeadlessProcess represents a single process in headless output
type HeadlessProcess struct {
	PID     int     `json:"pid" yaml:"pid" xml:"PID" toon:"pid"`
	Command string  `json:"command" yaml:"command" xml:"Command" toon:"command"`
	CPU     float64 `json:"cpu_percent" yaml:"cpu_percent" xml:"CPUPercent" toon:"cpu_percent"`
	GPU     float64 `json:"gpu_ms_per_sec" yaml:"gpu_ms_per_sec" xml:"GPUMsPerSec" toon:"gpu_ms_per_sec"`
	Memory  float64 `json:"memory_percent" yaml:"memory_percent" xml:"MemoryPercent" toon:"memory_percent"`
	RSS     int64   `json:"rss_kb" yaml:"rss_kb" xml:"RSSKB" toon:"rss_kb"`
}

// HeadlessPort represents a listening TCP/UDP port in headless output
type HeadlessPort struct {
	Port        int    `json:"port" yaml:"port" xml:"Port" toon:"port"`
	Protocol    string `json:"protocol" yaml:"protocol" xml:"Protocol" toon:"protocol"`
	Bind        string `json:"bind" yaml:"bind" xml:"Bind" toon:"bind"`
	PID         int    `json:"pid" yaml:"pid" xml:"PID" toon:"pid"`
	User        string `json:"user" yaml:"user" xml:"User" toon:"user"`
	Command     string `json:"command" yaml:"command" xml:"Command" toon:"command"`
	Established int    `json:"established" yaml:"established" xml:"Established" toon:"established"`
	External    bool   `json:"external" yaml:"external" xml:"External" toon:"external"`
}

// HeadlessPortsSummary is a compact ports overview for headless/Prometheus consumers
type HeadlessPortsSummary struct {
	Total    int `json:"total" yaml:"total" xml:"Total" toon:"total"`
	External int `json:"external" yaml:"external" xml:"External" toon:"external"`
	TCP      int `json:"tcp" yaml:"tcp" xml:"TCP" toon:"tcp"`
	UDP      int `json:"udp" yaml:"udp" xml:"UDP" toon:"udp"`
}

// HeadlessNetworkLinks holds link speed info for all network interfaces
type HeadlessNetworkLinks struct {
	Ethernet []HeadlessEthernetLink `json:"ethernet,omitempty" yaml:"ethernet,omitempty" xml:"Ethernet" toon:"ethernet"`
	WiFi     *HeadlessWiFiLink      `json:"wifi,omitempty" yaml:"wifi,omitempty" xml:"WiFi" toon:"wifi"`
}

// HeadlessEthernetLink represents a single Ethernet interface's link info
type HeadlessEthernetLink struct {
	Name           string `json:"name" yaml:"name" xml:"Name" toon:"name"`
	LinkUp         bool   `json:"link_up" yaml:"link_up" xml:"LinkUp" toon:"link_up"`
	SpeedMbps      uint64 `json:"speed_mbps" yaml:"speed_mbps" xml:"SpeedMbps" toon:"speed_mbps"`
	SpeedFormatted string `json:"speed_formatted" yaml:"speed_formatted" xml:"SpeedFormatted" toon:"speed_formatted"`
}

// HeadlessWiFiLink represents Wi-Fi interface link info
type HeadlessWiFiLink struct {
	Interface  string `json:"interface" yaml:"interface" xml:"Interface" toon:"interface"`
	PHYMode    string `json:"phy_mode" yaml:"phy_mode" xml:"PHYMode" toon:"phy_mode"`
	Generation string `json:"generation" yaml:"generation" xml:"Generation" toon:"generation"`
	TxRateMbps int    `json:"tx_rate_mbps" yaml:"tx_rate_mbps" xml:"TxRateMbps" toon:"tx_rate_mbps"`
	Connected  bool   `json:"connected" yaml:"connected" xml:"Connected" toon:"connected"`
}

// HeadlessGPUMetrics holds GPU frequency and utilization
type HeadlessGPUMetrics struct {
	FreqMHz       int     `json:"freq_mhz" yaml:"freq_mhz" xml:"FreqMHz" toon:"freq_mhz"`
	ActivePercent float64 `json:"active_percent" yaml:"active_percent" xml:"ActivePercent" toon:"active_percent"`
}

// HeadlessVolume represents a disk volume's usage
type HeadlessVolume struct {
	Name    string  `json:"name" yaml:"name" xml:"Name" toon:"name"`
	TotalGB float64 `json:"total_gb" yaml:"total_gb" xml:"TotalGB" toon:"total_gb"`
	UsedGB  float64 `json:"used_gb" yaml:"used_gb" xml:"UsedGB" toon:"used_gb"`
	UsedPct float64 `json:"used_percent" yaml:"used_percent" xml:"UsedPercent" toon:"used_percent"`
}

// HeadlessTempGroup shows averaged temperature data per sensor category
type HeadlessTempGroup struct {
	Group   string  `json:"group" yaml:"group" xml:"Group" toon:"group"`
	Avg     float64 `json:"avg_celsius" yaml:"avg_celsius" xml:"AvgCelsius" toon:"avg_celsius"`
	Min     float64 `json:"min_celsius" yaml:"min_celsius" xml:"MinCelsius" toon:"min_celsius"`
	Max     float64 `json:"max_celsius" yaml:"max_celsius" xml:"MaxCelsius" toon:"max_celsius"`
	Sensors int     `json:"sensor_count" yaml:"sensor_count" xml:"SensorCount" toon:"sensor_count"`
}

// HeadlessFan shows fan data with human-readable mode
type HeadlessFan struct {
	ID        int    `json:"id" yaml:"id" xml:"ID" toon:"id"`
	Name      string `json:"name" yaml:"name" xml:"Name" toon:"name"`
	RPM       int    `json:"rpm" yaml:"rpm" xml:"RPM" toon:"rpm"`
	TargetRPM int    `json:"target_rpm" yaml:"target_rpm" xml:"TargetRPM" toon:"target_rpm"`
	MinRPM    int    `json:"min_rpm" yaml:"min_rpm" xml:"MinRPM" toon:"min_rpm"`
	MaxRPM    int    `json:"max_rpm" yaml:"max_rpm" xml:"MaxRPM" toon:"max_rpm"`
	Mode      string `json:"mode" yaml:"mode" xml:"Mode" toon:"mode"`
	// TachReadable is false when the SMC reports a non-zero minimum for the fan
	// but the actual-RPM key returned 0, so the 0 in RPM is an absent tach value
	// rather than a stopped fan. Issue #78.
	TachReadable bool `json:"tach_readable" yaml:"tach_readable" xml:"TachReadable" toon:"tach_readable"`
}

type HeadlessOutput struct {
	Timestamp             string                `json:"timestamp" yaml:"timestamp" xml:"Timestamp" toon:"timestamp"`
	SocMetrics            SocMetrics            `json:"soc_metrics" yaml:"soc_metrics" xml:"SocMetrics" toon:"soc_metrics"`
	Memory                MemoryMetrics         `json:"memory" yaml:"memory" xml:"Memory" toon:"memory"`
	NetDisk               NetDiskMetrics        `json:"net_disk" yaml:"net_disk" xml:"NetDisk" toon:"net_disk"`
	CPUUsage              float64               `json:"cpu_usage" yaml:"cpu_usage" xml:"CPUUsage" toon:"cpu_usage"`
	ECPUUsage             []float64             `json:"ecpu_usage,omitempty" yaml:"ecpu_usage,omitempty" xml:"ECPUUsage" toon:"ecpu_usage"`
	PCPUUsage             []float64             `json:"pcpu_usage" yaml:"pcpu_usage" xml:"PCPUUsage" toon:"pcpu_usage"`
	SCPUUsage             []float64             `json:"scpu_usage,omitempty" yaml:"scpu_usage,omitempty" xml:"SCPUUsage" toon:"scpu_usage"`
	GPUUsage              float64               `json:"gpu_usage" yaml:"gpu_usage" xml:"GPUUsage" toon:"gpu_usage"`
	GPUMetrics            HeadlessGPUMetrics    `json:"gpu_metrics" yaml:"gpu_metrics" xml:"GPUMetrics" toon:"gpu_metrics"`
	TFLOPsFP32            float64               `json:"tflops_fp32" yaml:"tflops_fp32" xml:"TFLOPsFP32" toon:"tflops_fp32"`
	TFLOPsFP16            float64               `json:"tflops_fp16" yaml:"tflops_fp16" xml:"TFLOPsFP16" toon:"tflops_fp16"`
	TFLOPsNAXFP16         float64               `json:"tflops_nax_fp16,omitempty" yaml:"tflops_nax_fp16,omitempty" xml:"TFLOPsNAXFP16,omitempty" toon:"tflops_nax_fp16"`
	DisplayFPS            uint32                `json:"display_fps,omitempty" yaml:"display_fps,omitempty" xml:"DisplayFPS,omitempty" toon:"display_fps"`
	FrameIntervalMs       float64               `json:"frame_interval_ms,omitempty" yaml:"frame_interval_ms,omitempty" xml:"FrameIntervalMs,omitempty" toon:"frame_interval_ms"`
	CoreUsages            []float64             `json:"core_usages" yaml:"core_usages" xml:"CoreUsages" toon:"core_usages"`
	SystemInfo            SystemInfo            `json:"system_info" yaml:"system_info" xml:"SystemInfo" toon:"system_info"`
	ThermalState          string                `json:"thermal_state" yaml:"thermal_state" xml:"ThermalState" toon:"thermal_state"`
	Processes             []HeadlessProcess     `json:"processes,omitempty" yaml:"processes,omitempty" xml:"Processes" toon:"processes"`
	Ports                 []HeadlessPort        `json:"ports,omitempty" yaml:"ports,omitempty" xml:"Ports" toon:"ports"`
	PortsSummary          *HeadlessPortsSummary `json:"ports_summary,omitempty" yaml:"ports_summary,omitempty" xml:"PortsSummary,omitempty" toon:"ports_summary"`
	NetworkLinks          HeadlessNetworkLinks  `json:"network_links" yaml:"network_links" xml:"NetworkLinks" toon:"network_links"`
	Volumes               []HeadlessVolume      `json:"volumes,omitempty" yaml:"volumes,omitempty" xml:"Volumes" toon:"volumes"`
	ThunderboltInfo       *ThunderboltOutput    `json:"thunderbolt_info" yaml:"thunderbolt_info" xml:"ThunderboltInfo" toon:"thunderbolt_info"`
	TBNetTotalBytesInSec  float64               `json:"tb_net_total_bytes_in_per_sec" yaml:"tb_net_total_bytes_in_per_sec" xml:"TBNetTotalBytesInSec" toon:"tb_net_total_bytes_in_per_sec"`
	TBNetTotalBytesOutSec float64               `json:"tb_net_total_bytes_out_per_sec" yaml:"tb_net_total_bytes_out_per_sec" xml:"TBNetTotalBytesOutSec" toon:"tb_net_total_bytes_out_per_sec"`
	RDMAStatus            RDMAStatus            `json:"rdma_status" yaml:"rdma_status" xml:"RDMAStatus" toon:"rdma_status"`
	Fans                  []HeadlessFan         `json:"fans,omitempty" yaml:"fans,omitempty" xml:"Fans" toon:"fans"`
	Temperatures          []HeadlessTempGroup   `json:"temperatures,omitempty" yaml:"temperatures,omitempty" xml:"Temperatures" toon:"temperatures"`
	Battery               *BatteryInfo          `json:"battery,omitempty" yaml:"battery,omitempty" xml:"Battery,omitempty" toon:"battery"`
	PowerSupply           *PowerSupply          `json:"power_supply,omitempty" yaml:"power_supply,omitempty" xml:"PowerSupply,omitempty" toon:"power_supply"`
}

func runHeadless(count int) {
	if err := initSocMetrics(); err != nil {
		fmt.Fprintf(os.Stderr, i18n.T("Headless_ErrorInitMetrics")+"\n", err)
		os.Exit(1)
	}
	defer cleanupSocMetrics()

	// Headless mode never engages screen capture. Display FPS comes from a
	// CGDisplayStream, which requires Screen Recording — creating it prompts
	// when the grant is missing and, when already granted (e.g. from prior
	// overlay use), lights up the "<app> is recording your screen" indicator.
	// Neither is acceptable for a cron/SSH/script tool, so the FPS counter is
	// started only by the overlay and stays 0 here.
	// display_fps/frame_interval_ms carry `omitempty` for json/yaml/xml, so
	// those formats drop the fields entirely. toon has no omitempty and the
	// csv formatter writes a fixed column list, so both still emit the keys
	// with a 0 value. Treat 0 as "not collected", not "0 FPS measured".

	startHeadlessPrometheus()

	// Validate format
	format := strings.ToLower(headlessFormat)
	switch format {
	case "json", "yaml", "xml", "toon", "csv":
	default:
		fmt.Fprintf(os.Stderr, i18n.T("Headless_ErrorUnknownFormat")+"\n", format)
		format = "json"
	}

	tbInfo := performHeadlessWarmup()

	printHeadlessStart(format, count)

	// Setup signal handling for graceful shutdown (to close XML tags)
	sigChan := make(chan os.Signal, 1)
	signal.Notify(sigChan, os.Interrupt, syscall.SIGTERM)

	samplesCollected := 0

	// Cache SystemInfo since it doesn't change
	cachedHeadlessSysInfo := getSOCInfo()

	// First manual collection
	if err := processHeadlessSample(format, tbInfo, cachedHeadlessSysInfo); err != nil {
		fmt.Fprintf(os.Stderr, i18n.T("Headless_ErrorFormattingOutput")+"\n", err)
	}
	samplesCollected++

	if count > 0 && samplesCollected >= count {
		printHeadlessEnd(format, count)
		return
	}

	ticker := time.NewTicker(time.Duration(updateInterval) * time.Millisecond)
	defer ticker.Stop()

	for {
		select {
		case <-sigChan:
			printHeadlessEnd(format, count)
			return
		case <-ticker.C:
			printHeadlessSeparator(format, count, samplesCollected)

			if err := processHeadlessSample(format, tbInfo, cachedHeadlessSysInfo); err != nil {
				fmt.Fprintf(os.Stderr, i18n.T("Headless_ErrorFormattingOutput")+"\n", err)
			}

			samplesCollected++
			if count > 0 && samplesCollected >= count {
				printHeadlessEnd(format, count)
				return
			}
		}
	}
}

func printHeadlessStart(format string, count int) {
	if count > 0 {
		switch format {
		case "json":
			fmt.Print("[")
		case "xml":
			fmt.Print("<MactopOutputList>")
		case "csv":
			printCSVHeader()
		}
	} else {
		switch format {
		case "xml":
			// XML always needs a root element, even in infinite mode
			fmt.Print("<MactopOutputList>")
		case "csv":
			printCSVHeader()
		}
	}
}

func printCSVHeader() {
	headers := []string{
		"Timestamp",
		"System_Name", "Core_Count", "E_Core_Count", "P_Core_Count", "S_Core_Count", "GPU_Core_Count",
		"CPU_Usage", "ECPU_Freq_MHz", "ECPU_Active", "PCPU_Freq_MHz", "PCPU_Active",
		"SCPU_Freq_MHz", "SCPU_Active",
		"GPU_Usage",
		"GPU_Freq_MHz", "GPU_Active_Percent",
		"Display_FPS", "Frame_Interval_Ms",
		"Mem_Used", "Mem_Total", "Swap_Used",
		"Disk_Read_KB", "Disk_Write_KB",
		"Net_In_Bytes", "Net_Out_Bytes",
		"TB_Net_In_Bytes", "TB_Net_Out_Bytes",
		"Total_Power", "System_Power",
		"CPU_Temp", "GPU_Temp", "Thermal_State",
		"DRAM_Read_BW_GBs", "DRAM_Write_BW_GBs", "DRAM_BW_Combined_GBs",
		"RDMA_Available", "RDMA_Status", "RDMA_Device_Count",
	}

	// Add dynamic core headers
	sysInfo := getSOCInfo()
	for i := 0; i < sysInfo.CoreCount; i++ {
		headers = append(headers, fmt.Sprintf("Core_%d", i))
	}

	// Add JSON blob headers for complex nested data
	headers = append(headers, "Battery_Present", "Battery_Percent", "Battery_Charging", "Battery_State")
	headers = append(headers, "PowerSupply_OnACPower", "PowerSupply_AdapterConnected", "PowerSupply_AdapterWatts", "PowerSupply_AdapterDescription", "PowerSupply_Source")
	headers = append(headers, "Thunderbolt_Info_JSON", "Processes_JSON", "Ports_JSON", "Ports_Total", "Ports_External", "Ports_TCP", "Ports_UDP", "Network_Links_JSON", "Volumes_JSON")

	// Print CSV header line
	fmt.Println(strings.Join(headers, ","))
}

func printHeadlessEnd(format string, count int) {
	if count > 0 {
		switch format {
		case "json":
			fmt.Println("]")
		case "xml":
			fmt.Println("</MactopOutputList>")
		}
	} else if format == "xml" {
		fmt.Println("</MactopOutputList>")
	}
}

func printHeadlessSeparator(format string, count int, samplesCollected int) {
	if samplesCollected > 0 && count > 0 {
		switch format {
		case "json":
			fmt.Print(",")
		case "yaml":
			fmt.Println("---")
		}
	} else if format == "yaml" {
		// Even for infinite stream, YAML docs are best separated by ---
		fmt.Println("---")
	}
}

func startHeadlessPrometheus() {
	if prometheusPort != "" {
		startPrometheusServer(prometheusPort)
	}
}

func performHeadlessWarmup() *ThunderboltOutput {
	GetCPUPercentages()
	getNetDiskMetrics()
	GetThunderboltNetStats()

	startInit := time.Now()
	tbInfo, _ := GetFormattedThunderboltInfo()
	initDuration := time.Since(startInit)

	initialDelay := time.Duration(updateInterval)*time.Millisecond - initDuration
	if initialDelay > 0 {
		time.Sleep(initialDelay)
	}
	return tbInfo
}

func processHeadlessSample(format string, tbInfo *ThunderboltOutput, sysInfo SystemInfo) error {
	output := collectHeadlessData(tbInfo, sysInfo)
	var data []byte
	var err error

	switch format {
	case "json":
		if headlessPretty {
			data, err = json.MarshalIndent(output, "", "  ")
		} else {
			data, err = json.Marshal(output)
		}
	case "yaml":
		data, err = yaml.Marshal(output)
	case "xml":
		if headlessPretty {
			data, err = xml.MarshalIndent(output, "", "  ")
		} else {
			data, err = xml.Marshal(output)
		}
	case "toon":
		data, err = toon.Marshal(output)
	case "csv":
		// Use encoding/csv for correct escaping
		writer := csv.NewWriter(os.Stdout)

		var record []string

		// Standard fields
		record = append(record,
			output.Timestamp,
			output.SystemInfo.Name,
			fmt.Sprintf("%d", output.SystemInfo.CoreCount),
			fmt.Sprintf("%d", output.SystemInfo.ECoreCount),
			fmt.Sprintf("%d", output.SystemInfo.PCoreCount),
			fmt.Sprintf("%d", output.SystemInfo.SCoreCount),
			fmt.Sprintf("%d", output.SystemInfo.GPUCoreCount),
			fmt.Sprintf("%.2f", output.CPUUsage),
			fmt.Sprintf("%.2f", safeFloat64At(output.ECPUUsage, 0)),
			fmt.Sprintf("%.2f", safeFloat64At(output.ECPUUsage, 1)),
			fmt.Sprintf("%.2f", safeFloat64At(output.PCPUUsage, 0)),
			fmt.Sprintf("%.2f", safeFloat64At(output.PCPUUsage, 1)),
			fmt.Sprintf("%.2f", safeFloat64At(output.SCPUUsage, 0)),
			fmt.Sprintf("%.2f", safeFloat64At(output.SCPUUsage, 1)),
			fmt.Sprintf("%.2f", output.GPUUsage),
			fmt.Sprintf("%d", output.GPUMetrics.FreqMHz),
			fmt.Sprintf("%.2f", output.GPUMetrics.ActivePercent),
			fmt.Sprintf("%d", output.DisplayFPS),
			fmt.Sprintf("%.2f", output.FrameIntervalMs),
			fmt.Sprintf("%d", output.Memory.Used),
			fmt.Sprintf("%d", output.Memory.Total),
			fmt.Sprintf("%d", output.Memory.SwapUsed),
			fmt.Sprintf("%.2f", output.NetDisk.ReadKBytesPerSec),
			fmt.Sprintf("%.2f", output.NetDisk.WriteKBytesPerSec),
			fmt.Sprintf("%.2f", output.NetDisk.InBytesPerSec),
			fmt.Sprintf("%.2f", output.NetDisk.OutBytesPerSec),
			fmt.Sprintf("%.2f", output.TBNetTotalBytesInSec),
			fmt.Sprintf("%.2f", output.TBNetTotalBytesOutSec),
			fmt.Sprintf("%.2f", output.SocMetrics.TotalPower),
			fmt.Sprintf("%.2f", output.SocMetrics.SystemPower),
			fmt.Sprintf("%.2f", output.SocMetrics.CPUTemp),
			fmt.Sprintf("%.2f", output.SocMetrics.GPUTemp),
			output.ThermalState,
			fmt.Sprintf("%.2f", output.SocMetrics.DRAMReadBW),
			fmt.Sprintf("%.2f", output.SocMetrics.DRAMWriteBW),
			fmt.Sprintf("%.2f", output.SocMetrics.DRAMBWCombined),
			fmt.Sprintf("%t", output.RDMAStatus.Available),
			output.RDMAStatus.Status,
			fmt.Sprintf("%d", len(output.RDMAStatus.Devices)),
		)

		for i := 0; i < output.SystemInfo.CoreCount; i++ {
			val := 0.0
			if i < len(output.CoreUsages) {
				val = output.CoreUsages[i]
			}
			record = append(record, fmt.Sprintf("%.2f", val))
		}

		var batPresent, batPercent, batCharging, batState string
		if output.Battery != nil {
			batPresent = "true"
			// Percent is empty (not -1) when the charge is unavailable, so a
			// present battery is never misread as 0% or as absent.
			if output.Battery.Percent != nil {
				batPercent = fmt.Sprintf("%d", *output.Battery.Percent)
			}
			batCharging = fmt.Sprintf("%t", output.Battery.Charging)
			batState = output.Battery.State
		} else {
			batPresent = "false"
			batCharging = "false"
		}
		record = append(record, batPresent, batPercent, batCharging, batState)

		var acPower, adapterConnected, adapterWatts, adapterDesc, supplySource string
		if output.PowerSupply != nil {
			acPower = fmt.Sprintf("%t", output.PowerSupply.OnACPower)
			adapterConnected = fmt.Sprintf("%t", output.PowerSupply.AdapterConnected)
			if output.PowerSupply.AdapterWatts > 0 {
				adapterWatts = fmt.Sprintf("%d", output.PowerSupply.AdapterWatts)
			}
			adapterDesc = output.PowerSupply.AdapterDescription
			supplySource = output.PowerSupply.Source
		}
		record = append(record, acPower, adapterConnected, adapterWatts, adapterDesc, supplySource)

		tbJSON, _ := json.Marshal(output.ThunderboltInfo)
		procsJSON, _ := json.Marshal(output.Processes)
		portsJSON, _ := json.Marshal(output.Ports)
		linksJSON, _ := json.Marshal(output.NetworkLinks)
		volsJSON, _ := json.Marshal(output.Volumes)
		portsTotal, portsExternal, portsTCP, portsUDP := "0", "0", "0", "0"
		if output.PortsSummary != nil {
			portsTotal = fmt.Sprintf("%d", output.PortsSummary.Total)
			portsExternal = fmt.Sprintf("%d", output.PortsSummary.External)
			portsTCP = fmt.Sprintf("%d", output.PortsSummary.TCP)
			portsUDP = fmt.Sprintf("%d", output.PortsSummary.UDP)
		}
		record = append(record, string(tbJSON), string(procsJSON), string(portsJSON), portsTotal, portsExternal, portsTCP, portsUDP, string(linksJSON), string(volsJSON))

		writer.Write(record)
		writer.Flush()
		return nil
	}

	if err != nil {
		return err
	}

	fmt.Println(string(data))
	return nil
}

// headless link info cache (refreshed every 5s like TUI)
var (
	headlessLinkInfoMutex      sync.RWMutex
	headlessEthernetLinkInfo   []EthernetLinkInfo
	headlessWiFiLinkInfo       *WiFiLinkInfo
	headlessLinkInfoLastUpdate time.Time
)

func getHeadlessNetworkLinks() HeadlessNetworkLinks {
	headlessLinkInfoMutex.RLock()
	needsRefresh := time.Since(headlessLinkInfoLastUpdate) >= 5*time.Second
	headlessLinkInfoMutex.RUnlock()

	if needsRefresh {
		headlessLinkInfoMutex.Lock()
		if time.Since(headlessLinkInfoLastUpdate) >= 5*time.Second {
			headlessEthernetLinkInfo = GetEthernetLinkInfo()
			headlessWiFiLinkInfo = GetWiFiLinkInfo()
			headlessLinkInfoLastUpdate = time.Now()
		}
		headlessLinkInfoMutex.Unlock()
	}

	headlessLinkInfoMutex.RLock()
	defer headlessLinkInfoMutex.RUnlock()

	var links HeadlessNetworkLinks
	for _, eth := range headlessEthernetLinkInfo {
		links.Ethernet = append(links.Ethernet, HeadlessEthernetLink{
			Name:           eth.Name,
			LinkUp:         eth.LinkUp,
			SpeedMbps:      eth.LinkSpeedMbps,
			SpeedFormatted: FormatLinkSpeed(eth.LinkSpeedMbps),
		})
	}
	if headlessWiFiLinkInfo != nil {
		links.WiFi = &HeadlessWiFiLink{
			Interface:  headlessWiFiLinkInfo.InterfaceName,
			PHYMode:    headlessWiFiLinkInfo.PHYMode,
			Generation: headlessWiFiLinkInfo.WiFiGeneration,
			TxRateMbps: headlessWiFiLinkInfo.TxRateMbps,
			Connected:  headlessWiFiLinkInfo.IsConnected,
		}
	}
	return links
}

func collectHeadlessData(tbInfo *ThunderboltOutput, sysInfo SystemInfo) HeadlessOutput {
	m := normalizeSocMetricsPower(sampleSocMetrics(updateInterval))
	mem := getMemoryMetrics()
	netDisk := getNetDiskMetrics()
	publishPrometheusNetDiskMetrics(netDisk)

	percentages, err := GetCPUPercentages()
	if err != nil {
		percentages = nil
	}
	cpuUsage := averageCPUUsage(percentages)

	thermalLevel := getThermalStateLevel()
	thermalStr := thermalStateString(thermalLevel)

	tbNetStats := GetThunderboltNetStats()
	var tbNetTotalIn, tbNetTotalOut float64
	for _, stat := range tbNetStats {
		tbNetTotalIn += stat.BytesInPerSec
		tbNetTotalOut += stat.BytesOutPerSec
	}

	mapTBNetStatsToBuses(tbNetStats, tbInfo)

	// Get RDMA status and map devices to TB buses
	rdmaStatus := CheckRDMAAvailable()
	mapRDMADevicesToBuses(rdmaStatus.Devices, tbInfo)

	var fp32TFLOPs, fp16TFLOPs, naxFP16TFLOPs float64
	maxGPUFreq := GetMaxGPUFrequency()
	if maxGPUFreq > 0 && sysInfo.GPUCoreCount > 0 {
		fp32TFLOPs = float64(sysInfo.GPUCoreCount) * float64(maxGPUFreq) * 0.000256
		fp16TFLOPs = fp32TFLOPs * 2
		naxFP16TFLOPs = estimateNAXFP16TFLOPs(sysInfo.Name, fp32TFLOPs)
	}

	// Collect per-process metrics (top 20 by CPU, includes GPU time)
	var headlessProcesses []HeadlessProcess
	if procs, err := getProcessList(m.GPUActive); err == nil {
		limit := min(len(procs), 20)
		for _, p := range procs[:limit] {
			headlessProcesses = append(headlessProcesses, HeadlessProcess{
				PID:     p.PID,
				Command: p.Command,
				CPU:     p.CPU,
				GPU:     p.GPU,
				Memory:  p.Memory,
				RSS:     p.RSS,
			})
		}
	}

	var headlessPorts []HeadlessPort
	var portsSummaryOut *HeadlessPortsSummary
	if ports, err := collectListeningPorts(); err == nil {
		publishPrometheusPorts(ports)
		total, external, tcp, udp := portsSummary(ports)
		portsSummaryOut = &HeadlessPortsSummary{
			Total:    total,
			External: external,
			TCP:      tcp,
			UDP:      udp,
		}
		sort.SliceStable(ports, func(i, j int) bool {
			if ports[i].Port != ports[j].Port {
				return ports[i].Port < ports[j].Port
			}
			if ports[i].Protocol != ports[j].Protocol {
				return ports[i].Protocol < ports[j].Protocol
			}
			return ports[i].PID < ports[j].PID
		})
		limit := min(len(ports), 100)
		for _, p := range ports[:limit] {
			headlessPorts = append(headlessPorts, HeadlessPort{
				Port:        p.Port,
				Protocol:    p.Protocol,
				Bind:        p.Bind,
				PID:         p.PID,
				User:        p.User,
				Command:     p.Command,
				Established: p.Established,
				External:    p.External,
			})
		}
	}

	// Collect network link speed info
	networkLinks := getHeadlessNetworkLinks()

	// Collect disk volume info
	var headlessVolumes []HeadlessVolume
	for _, v := range getVolumes() {
		headlessVolumes = append(headlessVolumes, HeadlessVolume{
			Name:    v.Name,
			TotalGB: v.Total,
			UsedGB:  v.Used,
			UsedPct: v.UsedPct,
		})
	}

	orderedTemps := buildHeadlessTempGroups(m.TempSensors, sysInfo)
	headlessFans := buildHeadlessFans(m.Fans)

	// Get display FPS metrics
	fpsMetrics := GetDisplayFPSMetrics()
	cpuMetrics := cpuMetricsFromSoc(m, percentages, cpuUsage, thermalStateThrottled(thermalLevel))
	gpuMetrics := gpuMetricsFromSoc(m)
	publishPrometheusMetrics(prometheusMetricsSnapshot{
		SystemInfo:   sysInfo,
		CPUMetrics:   cpuMetrics,
		GPUMetrics:   gpuMetrics,
		Memory:       mem,
		TBNetStats:   tbNetStats,
		RDMAStatus:   rdmaStatus,
		ThermalLevel: thermalLevel,
	})

	output := HeadlessOutput{
		Timestamp:             time.Now().Format(time.RFC3339),
		SocMetrics:            m,
		Memory:                mem,
		NetDisk:               netDisk,
		CPUUsage:              cpuUsage,
		PCPUUsage:             []float64{float64(m.PClusterFreqMHz), m.PClusterActive},
		GPUUsage:              m.GPUActive,
		GPUMetrics:            HeadlessGPUMetrics{FreqMHz: int(m.GPUFreqMHz), ActivePercent: m.GPUActive},
		TFLOPsFP32:            fp32TFLOPs,
		TFLOPsFP16:            fp16TFLOPs,
		TFLOPsNAXFP16:         naxFP16TFLOPs,
		DisplayFPS:            fpsMetrics.FPS,
		FrameIntervalMs:       fpsMetrics.FrameIntervalMs,
		CoreUsages:            percentages,
		SystemInfo:            sysInfo,
		Processes:             headlessProcesses,
		Ports:                 headlessPorts,
		PortsSummary:          portsSummaryOut,
		NetworkLinks:          networkLinks,
		Volumes:               headlessVolumes,
		ThunderboltInfo:       tbInfo,
		TBNetTotalBytesInSec:  tbNetTotalIn,
		TBNetTotalBytesOutSec: tbNetTotalOut,
		RDMAStatus:            rdmaStatus,
		ThermalState:          thermalStr,
		Fans:                  headlessFans,
		Temperatures:          orderedTemps,
	}
	// Report the battery whenever the hardware is present, so consumers can tell
	// a battery-less Mac (Studio/mini) apart from a laptop. When the charge is
	// momentarily unreadable, Percent is nil and is simply omitted (never a
	// bogus -1) — presence and charge are reported independently.
	if bat := GetBatteryInfo(); bat.Present {
		output.Battery = &bat
	}
	supply := GetPowerSupply()
	output.PowerSupply = &supply
	if sysInfo.ECoreCount > 0 {
		output.ECPUUsage = []float64{float64(m.EClusterFreqMHz), m.EClusterActive}
	}
	if sysInfo.SCoreCount > 0 {
		output.SCPUUsage = []float64{float64(m.SClusterFreqMHz), m.SClusterActive}
	}
	return output
}

func mapTBNetStatsToBuses(tbNetStats []ThunderboltNetStats, tbInfo *ThunderboltOutput) {
	// Sort and assign TB Net Stats to Buses
	var enStats []ThunderboltNetStats
	for _, stat := range tbNetStats {
		if strings.HasPrefix(stat.InterfaceName, "en") {
			enStats = append(enStats, stat)
		}
	}

	// Sort en stats by interface number (en2, en3, ...)
	sort.Slice(enStats, func(i, j int) bool {
		// Extract number from enX
		getNu := func(s string) int {
			numStr := strings.TrimPrefix(s, "en")
			n, _ := strconv.Atoi(numStr)
			return n
		}
		return getNu(enStats[i].InterfaceName) < getNu(enStats[j].InterfaceName)
	})

	// Assign to buses based on sorted order (Ordinal Mapping)
	// We sort buses by ID (0, 1, 2...) and map them to sorted interfaces (en2, en3, en4...)
	if tbInfo != nil && len(tbInfo.Buses) > 0 {
		type busIndex struct {
			originalIndex int
			id            int
		}
		var sortedBuses []busIndex

		for i, bus := range tbInfo.Buses {
			// Format is typically "TB4 Bus 5" or "TB4 @ TB3 Bus 3"
			// The bus number is always the last element
			parts := strings.Fields(bus.Name)
			if len(parts) > 0 {
				lastPart := parts[len(parts)-1]
				if busID, err := strconv.Atoi(lastPart); err == nil {
					sortedBuses = append(sortedBuses, busIndex{i, busID})
				}
			}
		}

		// Sort buses by ID
		sort.Slice(sortedBuses, func(i, j int) bool {
			return sortedBuses[i].id < sortedBuses[j].id
		})

		// Assign stats ordinally
		for i := 0; i < len(enStats) && i < len(sortedBuses); i++ {
			// Get the target bus using the original index from our sorted list
			busIdx := sortedBuses[i].originalIndex
			if busIdx >= 0 && busIdx < len(tbInfo.Buses) {
				stat := enStats[i] // Copy for safe pointer reference
				tbInfo.Buses[busIdx].NetworkStats = &stat
			}
		}
	}
}

// mapRDMADevicesToBuses associates RDMA devices with their corresponding TB buses
// by matching the RDMA device interface (e.g., "en2") with the bus NetworkStats interface
func mapRDMADevicesToBuses(rdmaDevices []RDMADevice, tbInfo *ThunderboltOutput) {
	if tbInfo == nil || len(rdmaDevices) == 0 {
		return
	}

	// Build a map of interface name to RDMA device for quick lookup
	rdmaByInterface := make(map[string]*RDMADevice)
	for i := range rdmaDevices {
		if rdmaDevices[i].Interface != "" {
			rdmaByInterface[rdmaDevices[i].Interface] = &rdmaDevices[i]
		}
	}

	// Match RDMA devices to buses based on NetworkStats interface name
	for i := range tbInfo.Buses {
		bus := &tbInfo.Buses[i]
		if bus.NetworkStats != nil && bus.NetworkStats.InterfaceName != "" {
			if rdmaDev, ok := rdmaByInterface[bus.NetworkStats.InterfaceName]; ok {
				bus.RDMADevice = rdmaDev
			}
		}
	}
}

func buildHeadlessTempGroups(sensors []TempSensor, sysInfo SystemInfo) []HeadlessTempGroup {
	classified := classifyCPUCoreSensors(sensors, sysInfo)
	groups := make(map[string]*tempGroup)
	var order []string
	for _, s := range classified {
		cat := sensorGroupName(s.Key)
		// Merge all core sensors into base category (same as TUI)
		if strings.HasPrefix(s.Name, "CPU E-Core") {
			cat = "CPU E-Core"
		} else if strings.HasPrefix(s.Name, "CPU P-Core") {
			cat = "CPU P-Core"
		} else if strings.HasPrefix(s.Name, "CPU S-Core") {
			cat = "CPU S-Core"
		}
		g, exists := groups[cat]
		if !exists {
			g = &tempGroup{min: s.Value, max: s.Value}
			groups[cat] = g
			order = append(order, cat)
		}
		g.sum += s.Value
		g.count++
		if s.Value < g.min {
			g.min = s.Value
		}
		if s.Value > g.max {
			g.max = s.Value
		}
	}

	preferred := []string{"CPU E-Core", "CPU P-Core", "CPU S-Core", "CPU Core", "CPU Die", "GPU", "SoC Package", "Memory", "SSD", "NAND", "NVMe", "Ambient", "VRM", "Board", "Thunderbolt", "Wireless", "Display"}
	var result []HeadlessTempGroup
	seen := make(map[string]bool)
	for _, name := range preferred {
		if g, ok := groups[name]; ok {
			result = append(result, newHeadlessTempGroup(name, g))
			seen[name] = true
		}
	}
	for _, name := range order {
		if !seen[name] {
			result = append(result, newHeadlessTempGroup(name, groups[name]))
		}
	}
	return result
}

func newHeadlessTempGroup(name string, g *tempGroup) HeadlessTempGroup {
	avg := math.Round(g.sum/float64(g.count)*10) / 10
	return HeadlessTempGroup{
		Group:   name,
		Avg:     avg,
		Min:     math.Round(g.min*10) / 10,
		Max:     math.Round(g.max*10) / 10,
		Sensors: g.count,
	}
}

func buildHeadlessFans(fans []FanInfo) []HeadlessFan {
	var result []HeadlessFan
	for _, f := range fans {
		mode := "auto"
		if f.Mode == 1 {
			mode = "manual"
		}
		result = append(result, HeadlessFan{
			ID:           f.ID,
			Name:         f.Name,
			RPM:          f.ActualRPM,
			TargetRPM:    f.TargetRPM,
			MinRPM:       f.MinRPM,
			MaxRPM:       f.MaxRPM,
			Mode:         mode,
			TachReadable: f.TachReadable,
		})
	}
	return result
}
