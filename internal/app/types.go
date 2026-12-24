package app

import (
	"fmt"
	"image"
	"strings"
	"sync/atomic"
	"time"

	ui "github.com/metaspartan/gotui/v5"
)

type CPUUsage struct {
	User   float64
	System float64
	Idle   float64
	Nice   float64
}

type CPUMetrics struct {
	EClusterActive, EClusterFreqMHz, PClusterActive, PClusterFreqMHz int
	SClusterActive, SClusterFreqMHz                                  int
	EClusterMaxMHz, PClusterMaxMHz, SClusterMaxMHz                   int
	ECores, PCores, SCores                                           []int
	CoreMetrics                                                      map[string]int
	ANEW, CPUW, GPUW, DRAMW, GPUSRAMW, PackageW, SystemW             float64
	// ChipW is the whole chip (CPU, GPU, ANE and the blocks that have no
	// counter of their own); 0 when unknown.
	ChipW float64
	// DisplayW is the backlight of the built-in display, a part of the total;
	// 0 without one.
	DisplayW float64
	// DCSW is the memory controller; DRAMW does not include it.
	DCSW float64
	// SSDW is the internal SSD and KeyboardW the keyboard backlight, parts of
	// the total; 0 when unknown.
	SSDW, KeyboardW float64
	// DisplayOtherW is what the lit built-in display draws beyond its
	// backlight, an estimate (see estimateDisplayOtherPower); 0 while it is off.
	DisplayOtherW float64
	// WiFiW is the Wi-Fi radio, an estimate (see estimateWiFiPower); 0 while
	// it is off.
	WiFiW            float64
	ANEActive        float64
	ANEPowered       bool // ANEActive is binary power-domain state (M5 Max non-root), not a true %
	ANEExclave       bool // exclave ANE (M5/M5 Max): show binary ON/idle, never a %
	ANEClusterCount  int
	ANEClusterActive []float64
	ANEReadBW        float64
	ANEWriteBW       float64
	CoreUsages       []float64
	AvgUsage         float64
	Throttled        bool
	CPUTemp          float64
	GPUTemp          float64
	DRAMReadBW       float64
	DRAMWriteBW      float64
	DRAMBWCombined   float64
	ANEBW            float64
	Fans             []FanInfo
	TempSensors      []TempSensor
}

type SystemInfo struct {
	Name         string `json:"name"`
	CoreCount    int    `json:"core_count"`
	ECoreCount   int    `json:"e_core_count,omitempty"`
	PCoreCount   int    `json:"p_core_count"`
	SCoreCount   int    `json:"s_core_count,omitempty"`
	GPUCoreCount int    `json:"gpu_core_count"`
}

type NetDiskMetrics struct {
	OutPacketsPerSec  float64 `json:"out_packets_per_sec"`
	OutBytesPerSec    float64 `json:"out_bytes_per_sec"`
	InPacketsPerSec   float64 `json:"in_packets_per_sec"`
	InBytesPerSec     float64 `json:"in_bytes_per_sec"`
	ReadOpsPerSec     float64 `json:"read_ops_per_sec"`
	WriteOpsPerSec    float64 `json:"write_ops_per_sec"`
	ReadKBytesPerSec  float64 `json:"read_kbytes_per_sec"`
	WriteKBytesPerSec float64 `json:"write_kbytes_per_sec"`
}

type GPUMetrics struct {
	FreqMHz       int
	ActivePercent float64
	EffectiveLoad float64 // Frequency-adjusted load: Active% * (current / max)
	Power         float64
	Temp          float32
}

type ProcessMetrics struct {
	PID                                      int
	CPU, LastTime, Memory, GPU               float64 // GPU is ms/s of GPU time
	VSZ, RSS                                 int64
	User, TTY, State, Started, Time, Command string
	LastUpdated                              time.Time
	StartUsec                                int64 // start time in µs since the epoch; with PID it identifies the process
}

type MemoryMetrics struct {
	Total      uint64 `json:"total"`
	Used       uint64 `json:"used"`
	Available  uint64 `json:"available"`
	SwapTotal  uint64 `json:"swap_total"`
	SwapUsed   uint64 `json:"swap_used"`
	Compressed uint64 `json:"compressed,omitempty"`
	// Uncompressed is the size the compressed pages had before compression.
	Uncompressed uint64 `json:"uncompressed,omitempty"`
	// SwapIns and SwapOuts are bytes read from and written to swap since boot.
	SwapIns  uint64 `json:"swap_ins,omitempty"`
	SwapOuts uint64 `json:"swap_outs,omitempty"`
	// PressureLevel is kern.memorystatus_vm_pressure_level: 1 Normal, 2 Warning, 4 Critical.
	PressureLevel  int     `json:"pressure_level"`
	PressureState  string  `json:"pressure_state"`
	PressureApprox float64 `json:"pressure_approx"`
}

type EventThrottler struct {
	pending     atomic.Bool
	gracePeriod time.Duration
	C           chan struct{}
}

type CPUCoreWidget struct {
	*ui.Block
	cores                              []float64
	labels                             []string
	eCoreCount, pCoreCount, sCoreCount int
	modelName                          string
	cpuIndexMap                        []int // maps display index -> hardware CPU index
}

func NewEventThrottler(gracePeriod time.Duration) *EventThrottler {
	return &EventThrottler{
		gracePeriod: gracePeriod,
		C:           make(chan struct{}, 1),
	}
}

func NewCPUMetrics() CPUMetrics {
	return CPUMetrics{
		CoreMetrics: make(map[string]int),
		ECores:      make([]int, 0),
		PCores:      make([]int, 0),
		SCores:      make([]int, 0),
	}
}

func (e *EventThrottler) Notify() {
	// CAS so only one grace window can be armed at a time: the previous
	// unsynchronized timer-pointer check raced with the callback goroutine
	// (caught by go test -race) and could double-arm on concurrent first
	// notifications. Clearing pending before the send preserves the old
	// ordering: a Notify arriving between the two re-arms a fresh window.
	if !e.pending.CompareAndSwap(false, true) {
		return
	}

	time.AfterFunc(e.gracePeriod, func() {
		e.pending.Store(false)
		select {
		case e.C <- struct{}{}:
		default:
		}
	})
}

func NewCPUCoreWidget(modelInfo SystemInfo) *CPUCoreWidget {
	modelName := modelInfo.Name

	// Use dynamic core topology detection from IORegistry
	labels, eCount, pCount, sCount, cpuIndexMap := BuildCoreLabels()

	if len(labels) == 0 {
		// Fallback to sysctl-based counts (old behavior)
		eCoreCount := modelInfo.ECoreCount
		pCoreCount := modelInfo.PCoreCount
		sCoreCount := modelInfo.SCoreCount
		totalCores := eCoreCount + pCoreCount + sCoreCount

		labels = make([]string, totalCores)
		cpuIndexMap = make([]int, totalCores)
		idx := 0
		for i := range eCoreCount {
			labels[idx] = fmt.Sprintf("E%d", i)
			cpuIndexMap[idx] = idx
			idx++
		}
		for i := range pCoreCount {
			labels[idx] = fmt.Sprintf("P%d", i)
			cpuIndexMap[idx] = idx
			idx++
		}
		for i := range sCoreCount {
			labels[idx] = fmt.Sprintf("S%d", i)
			cpuIndexMap[idx] = idx
			idx++
		}
		eCount = eCoreCount
		pCount = pCoreCount
		sCount = sCoreCount
	}

	totalCores := len(labels)

	return &CPUCoreWidget{
		Block:       ui.NewBlock(),
		cores:       make([]float64, totalCores),
		labels:      labels,
		eCoreCount:  eCount,
		pCoreCount:  pCount,
		sCoreCount:  sCount,
		modelName:   modelName,
		cpuIndexMap: cpuIndexMap,
	}
}

func (w *CPUCoreWidget) UpdateUsage(usage []float64) {
	// Remap usage data from hardware order to display order (E cores first, then P)
	if len(w.cpuIndexMap) > 0 {
		w.cores = make([]float64, len(w.cpuIndexMap))
		for displayIdx, cpuIdx := range w.cpuIndexMap {
			if cpuIdx < len(usage) {
				w.cores[displayIdx] = usage[cpuIdx]
			}
		}
	} else {
		// No remapping needed
		w.cores = make([]float64, len(usage))
		copy(w.cores, usage)
	}
}

func fewestCoreColumns(cols, availableHeight, totalCores int) int {
	for cols > 1 && (totalCores+cols-2)/(cols-1) <= availableHeight {
		cols--
	}
	return cols
}

func (w *CPUCoreWidget) calculateLayout(availableWidth, availableHeight, totalCores int) (int, int, []int, []int) {
	cols := 4
	if totalCores > 16 {
		cols = 8
	}
	minColWidth := 20
	if (availableWidth / cols) < minColWidth {
		cols = max(1, availableWidth/minColWidth)
	}
	if currentConfig.DefaultLayout == LayoutAlternativeCPU {
		cols = fewestCoreColumns(cols, availableHeight, totalCores)
	}
	rows := (totalCores + cols - 1) / cols
	if rows > availableHeight {
		rows = availableHeight
		if rows == 0 {
			rows = 1
		}
		cols = (totalCores + rows - 1) / rows
		rows = (totalCores + cols - 1) / cols
	}

	colWidths := make([]int, cols)
	colXs := make([]int, cols)
	baseWidth := availableWidth / cols
	remainder := availableWidth % cols
	currentX := 0
	for c := 0; c < cols; c++ {
		colXs[c] = currentX
		w := baseWidth
		if c < remainder {
			w++
		}
		colWidths[c] = w
		currentX += w
	}
	return cols, rows, colXs, colWidths
}

func (w *CPUCoreWidget) drawCore(buf *ui.Buffer, x, y, barWidth, index int, usage float64, themeColor ui.Color) {
	labelWidth := 3
	label := fmt.Sprintf("%d", index)
	if index < len(w.labels) {
		label = w.labels[index]
	}
	if len(label) < labelWidth {
		label = fmt.Sprintf("%-*s", labelWidth, label)
	}
	buf.SetString(label, ui.NewStyle(themeColor, CurrentBgColor), image.Pt(x, y))

	availWidth := barWidth - labelWidth
	if x+labelWidth+availWidth > w.Inner.Max.X {
		availWidth = w.Inner.Max.X - x - labelWidth
	}

	if availWidth < 9 {
		return
	}

	textWidth := 7
	innerBarWidth := max(availWidth-2-textWidth, 0)
	usedWidth := int((usage / 100.0) * float64(innerBarWidth))

	buf.SetString("[", ui.NewStyle(BracketColor, CurrentBgColor), image.Pt(x+labelWidth, y))

	for bx := range innerBarWidth {
		char := " "
		var color ui.Color
		if bx < usedWidth {
			char = "❚"
			switch {
			case usage >= 60:
				color = ui.ColorRed
			case usage >= 40:
				color = ui.ColorYellow
			case usage >= 30:
				color = ui.ColorSkyBlue
			default:
				color = themeColor
			}
		} else {
			color = themeColor
		}
		buf.SetString(char, ui.NewStyle(color, CurrentBgColor), image.Pt(x+labelWidth+1+bx, y))
	}

	percentage := fmt.Sprintf("%5.1f%%", usage)
	buf.SetString(percentage, ui.NewStyle(SecondaryTextColor, CurrentBgColor), image.Pt(x+labelWidth+1+innerBarWidth, y))
	buf.SetString("]", ui.NewStyle(BracketColor, CurrentBgColor), image.Pt(x+labelWidth+availWidth-1, y))
}

func (w *CPUCoreWidget) Draw(buf *ui.Buffer) {
	w.Block.Draw(buf)
	if len(w.cores) == 0 {
		return
	}
	themeColor := w.BorderStyle.Fg
	totalCores := len(w.cores)
	availableWidth := w.Inner.Dx()
	availableHeight := w.Inner.Dy()

	cols, rows, colXs, colWidths := w.calculateLayout(availableWidth, availableHeight, totalCores)
	fullCols := totalCores - (rows-1)*cols

	for i := range totalCores {
		col := i % cols
		row := i / cols
		actualIndex := col*rows + row - max(0, col-fullCols)

		if actualIndex >= totalCores || row >= rows {
			continue
		}

		x := w.Inner.Min.X + colXs[col]
		y := w.Inner.Min.Y + row

		if y >= w.Inner.Max.Y {
			continue
		}

		w.drawCore(buf, x, y, colWidths[col], actualIndex, w.cores[actualIndex], themeColor)
	}
}

// FormatCoreSummary builds a dynamic core summary string like "(6E/4P)" or "(12P/6S)"
// Only includes core types that have non-zero counts.
func FormatCoreSummary(eCount, pCount, sCount int) string {
	var parts []string
	if eCount > 0 {
		parts = append(parts, fmt.Sprintf("%dE", eCount))
	}
	if pCount > 0 {
		parts = append(parts, fmt.Sprintf("%dP", pCount))
	}
	if sCount > 0 {
		parts = append(parts, fmt.Sprintf("%dS", sCount))
	}
	if len(parts) == 0 {
		return ""
	}
	return "(" + strings.Join(parts, "/") + ")"
}
