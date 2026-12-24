package app

/*
#include <sys/sysctl.h>
#include <pwd.h>
#include <unistd.h>
#include <libproc.h>
#include <mach/mach_host.h>
#include <mach/processor_info.h>
#include <mach/mach_init.h>
#include <mach/mach_time.h>

static inline int64_t get_proc_start_usec(struct kinfo_proc *kp) {
    struct timeval tv = kp->kp_proc.p_un.__p_starttime;
    return (int64_t)tv.tv_sec * 1000000 + tv.tv_usec;
}

extern kern_return_t vm_deallocate(vm_map_t target_task, vm_address_t address, vm_size_t size);
*/
import "C"
import (
	"fmt"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	"syscall"
	"time"
	"unsafe"

	"github.com/mattn/go-runewidth"

	ui "github.com/metaspartan/gotui/v5"
	"github.com/metaspartan/mactop/v2/internal/i18n"
)

var uidCache = make(map[uint32]string)
var uidCacheMutex sync.RWMutex

func getUsername(uid uint32) string {
	uidCacheMutex.RLock()
	name, ok := uidCache[uid]
	uidCacheMutex.RUnlock()
	if ok {
		return name
	}

	uidCacheMutex.Lock()
	defer uidCacheMutex.Unlock()

	// Double check
	if name, ok := uidCache[uid]; ok {
		return name
	}

	// Use C.getpwuid
	pwd := C.getpwuid(C.uid_t(uid))
	if pwd != nil {
		name = C.GoString(pwd.pw_name)
	} else {
		name = fmt.Sprintf("%d", uid)
	}
	uidCache[uid] = name
	return name
}

type ProcessTimeState struct {
	Time      uint64
	Timestamp time.Time
	Command   string
	TimeStr   string
	StartUsec int64
}

var prevProcessTimes = make(map[int]ProcessTimeState)
var nextProcessTimesScratch = make(map[int]ProcessTimeState)
var prevProcessTimesMutex sync.Mutex

var timebaseInfo C.mach_timebase_info_data_t
var timebaseOnce sync.Once
var procTotalMemOnce sync.Once
var procTotalMem uint64

var procSysctlBuf []byte
var procTaskInfoScratch C.struct_proc_taskinfo
var procPathBufScratch [C.PROC_PIDPATHINFO_MAXSIZE]C.char

func getProcTotalMem() uint64 {
	procTotalMemOnce.Do(func() {
		mibMem := []C.int{6, 24}
		var memSize C.uint64_t
		memLen := C.size_t(unsafe.Sizeof(memSize))
		if _, err := C.sysctl(&mibMem[0], 2, unsafe.Pointer(&memSize), &memLen, nil, 0); err == nil {
			procTotalMem = uint64(memSize)
		}
	})
	return procTotalMem
}

func cCommMatchesPrefix(full string, pcomm *C.char) bool {
	if full == "" || pcomm == nil {
		return false
	}
	raw := unsafe.Slice((*byte)(unsafe.Pointer(pcomm)), 17)
	n := 0
	for n < len(raw) && raw[n] != 0 {
		n++
	}
	if n > len(full) {
		return false
	}
	for i := 0; i < n; i++ {
		if full[i] != raw[i] {
			return false
		}
	}
	return true
}

func getTimebase() {
	C.mach_timebase_info(&timebaseInfo)
}

func computeProcessCPUPercent(totalTimeNs uint64, now time.Time, prev ProcessTimeState, hasPrev bool, startUsec int64) float64 {
	if !hasPrev || prev.StartUsec != startUsec || totalTimeNs <= prev.Time {
		return 0.0
	}
	wallDelta := now.Sub(prev.Timestamp).Nanoseconds()
	if wallDelta <= 0 {
		return 0.0
	}
	return (float64(totalTimeNs-prev.Time) / float64(wallDelta)) * 100.0
}

func processOsProc(kp *C.struct_kinfo_proc, now time.Time, prevProcessTimes map[int]ProcessTimeState, totalMem uint64, numer, denom uint64) (ProcessMetrics, int, ProcessTimeState, bool) {
	pid := int(kp.kp_proc.p_pid)
	if pid == 0 {
		return ProcessMetrics{}, 0, ProcessTimeState{}, false
	}

	startUsec := int64(C.get_proc_start_usec(kp))
	prevState, hasPrev := prevProcessTimes[pid]
	sameProcess := hasPrev && prevState.StartUsec == startUsec
	var comm string
	if sameProcess && cCommMatchesPrefix(prevState.Command, &kp.kp_proc.p_comm[0]) {
		comm = prevState.Command
	} else {
		comm = C.GoString(&kp.kp_proc.p_comm[0])
		if C.proc_pidpath(C.int(pid), unsafe.Pointer(&procPathBufScratch[0]), C.PROC_PIDPATHINFO_MAXSIZE) > 0 {
			fullPath := C.GoString(&procPathBufScratch[0])
			comm = filepath.Base(fullPath)
		}
	}

	rssBytes := int64(0)
	vszBytes := int64(0)
	totalTimeNs := uint64(0)

	taskInfo := &procTaskInfoScratch
	*taskInfo = C.struct_proc_taskinfo{}
	ret := C.proc_pidinfo(C.int(pid), C.PROC_PIDTASKINFO, 0, unsafe.Pointer(taskInfo), C.int(C.sizeof_struct_proc_taskinfo))
	if ret == C.int(C.sizeof_struct_proc_taskinfo) {
		rssBytes = int64(taskInfo.pti_resident_size)
		vszBytes = int64(taskInfo.pti_virtual_size)
		rawTime := uint64(taskInfo.pti_total_user) + uint64(taskInfo.pti_total_system)
		totalTimeNs = (rawTime * numer) / denom
	} else if stat, ok := psProcessStats[pid]; ok {
		// Another user's process: the kernel refuses, ps has the figures.
		rssBytes = stat.rssBytes
		totalTimeNs = stat.cpuTimeNs
	}

	cpuPercent := computeProcessCPUPercent(totalTimeNs, now, prevState, hasPrev, startUsec)

	var timeStr string
	if sameProcess && prevState.Time == totalTimeNs && prevState.TimeStr != "" {
		timeStr = prevState.TimeStr
	} else {
		totalSeconds := float64(totalTimeNs) / 1e9
		timeStr = formatTime(totalSeconds)
	}

	newState := ProcessTimeState{
		Time:      totalTimeNs,
		Timestamp: now,
		Command:   comm,
		TimeStr:   timeStr,
		StartUsec: startUsec,
	}

	memPercent := 0.0
	if totalMem > 0 {
		memPercent = (float64(rssBytes) / float64(totalMem)) * 100.0
	}

	state := processStateString(kp.kp_proc.p_stat)

	uid := uint32(kp.kp_eproc.e_ucred.cr_uid)
	user := getUsername(uid)

	pm := ProcessMetrics{
		PID:         pid,
		User:        user,
		CPU:         cpuPercent,
		Memory:      memPercent,
		VSZ:         vszBytes / 1024,
		RSS:         rssBytes / 1024,
		Command:     comm,
		State:       state,
		Started:     "",
		Time:        timeStr,
		LastUpdated: now,
		StartUsec:   startUsec,
	}
	return pm, pid, newState, true
}

func processStateString(stat C.char) string {
	switch stat {
	case C.SIDL:
		return "I"
	case C.SRUN:
		return "R"
	case C.SSLEEP:
		return "S"
	case C.SSTOP:
		return "T"
	case C.SZOMB:
		return "Z"
	default:
		return "?"
	}
}

// getProcessList returns the processes by CPU share, the busiest first, and
// no more than 500 of them.
func getProcessList(systemGpuPercent float64) ([]ProcessMetrics, error) {
	processes, err := getAllProcesses(systemGpuPercent)
	if err != nil || processes == nil {
		return processes, err
	}

	sort.Slice(processes, func(i, j int) bool {
		return processes[i].CPU > processes[j].CPU
	})

	if filterPID == 0 && len(processes) > 500 {
		processes = processes[:500]
	}

	return processes, nil
}

// getAllProcesses returns every process in the order the kernel lists them.
func getAllProcesses(systemGpuPercent float64) ([]ProcessMetrics, error) {
	var mib []C.int
	var mibLen C.u_int

	if filterPID > 0 {
		// Fetch only the specific process by PID
		mib = []C.int{C.CTL_KERN, C.KERN_PROC, C.KERN_PROC_PID, C.int(filterPID)}
		mibLen = 4
	} else {
		// Fetch all processes
		mib = []C.int{C.CTL_KERN, C.KERN_PROC, C.KERN_PROC_ALL}
		mibLen = 3
	}
	var size C.size_t

	// The mutex also guards procSysctlBuf, reused across ticks.
	prevProcessTimesMutex.Lock()
	defer prevProcessTimesMutex.Unlock()

	psProcessStats = nil
	if processesViaPS.Load() && filterPID <= 0 {
		psProcessStats = readPSProcessStats()
	}

	if _, err := C.sysctl(&mib[0], mibLen, nil, &size, nil, 0); err != nil {
		return nil, fmt.Errorf("sysctl size check failed: %v", err)
	}

	if size == 0 {
		// PID not found or no processes
		return nil, nil
	}

	// Over-allocate by 1/8 and hand sysctl the whole capacity: processes
	// spawned between the size query and the fetch then still fit instead of
	// failing the tick with ENOMEM.
	if uintptr(cap(procSysctlBuf)) < uintptr(size+size/8) {
		procSysctlBuf = make([]byte, size+size/8)
	}
	buf := procSysctlBuf[:cap(procSysctlBuf)]
	size = C.size_t(len(buf))
	if _, err := C.sysctl(&mib[0], mibLen, unsafe.Pointer(&buf[0]), &size, nil, 0); err != nil {
		return nil, fmt.Errorf("sysctl fetch failed: %v", err)
	}

	count := int(size) / int(C.sizeof_struct_kinfo_proc)
	kprocs := (*[1 << 30]C.struct_kinfo_proc)(unsafe.Pointer(&buf[0]))[:count:count]

	processes := make([]ProcessMetrics, 0, count)
	now := time.Now()

	clear(nextProcessTimesScratch)
	nextProcessTimes := nextProcessTimesScratch

	totalMem := getProcTotalMem()

	timebaseOnce.Do(getTimebase)
	numer := uint64(timebaseInfo.numer)
	denom := uint64(timebaseInfo.denom)
	if denom == 0 {
		denom = 1
	}

	for i := range kprocs {
		pm, pid, ns, ok := processOsProc(&kprocs[i], now, prevProcessTimes, totalMem, numer, denom)
		if ok {
			processes = append(processes, pm)
			nextProcessTimes[pid] = ns
		}
	}

	nextProcessTimesScratch = prevProcessTimes
	prevProcessTimes = nextProcessTimes

	updateProcessGPUMetrics(processes, now, systemGpuPercent)

	return processes, nil
}

// updateProcessGPUMetrics calculates per-process GPU usage and updates process metrics
var gpuMsPerSecScratch = make(map[int]float64)

func updateProcessGPUMetrics(processes []ProcessMetrics, now time.Time, systemGpuPercent float64) {
	gpuProcessStatsMutex.Lock()
	defer gpuProcessStatsMutex.Unlock()

	currentGPUStats := GetGPUProcessStats()
	gpuElapsed := now.Sub(lastGPUProcessStatsTime).Seconds()
	if gpuElapsed <= 0 {
		gpuElapsed = 1
	}

	clear(gpuMsPerSecScratch)
	var totalRawGpuMs float64
	if currentGPUStats != nil && lastGPUProcessStats != nil {
		for pid, currentTime := range currentGPUStats {
			if prevTime, ok := lastGPUProcessStats[pid]; ok && currentTime >= prevTime {
				deltaNs := currentTime - prevTime
				gpuMs := float64(deltaNs) / gpuElapsed / 1_000_000
				gpuMsPerSecScratch[pid] = gpuMs
				totalRawGpuMs += gpuMs
			}
		}
	}

	rawTotalPercent := totalRawGpuMs / 10.0

	scaleFactor := 1.0
	if rawTotalPercent > 0.01 && systemGpuPercent > 0.01 {
		scaleFactor = systemGpuPercent / rawTotalPercent
	}

	for i := range processes {
		if gpuMs, ok := gpuMsPerSecScratch[processes[i].PID]; ok {
			processes[i].GPU = gpuMs * scaleFactor
		}
	}

	lastGPUProcessStats = currentGPUStats
	lastGPUProcessStatsTime = now
}

func GetCPUUsage() ([]CPUUsage, error) {
	var numCPUs C.natural_t
	var cpuLoad *C.processor_cpu_load_info_data_t
	var cpuMsgCount C.mach_msg_type_number_t
	host := C.mach_host_self()
	kernReturn := C.host_processor_info(
		host,
		C.PROCESSOR_CPU_LOAD_INFO,
		&numCPUs,
		(*C.processor_info_array_t)(unsafe.Pointer(&cpuLoad)),
		&cpuMsgCount,
	)
	if kernReturn != C.KERN_SUCCESS {
		return nil, fmt.Errorf("error getting CPU info: %d", kernReturn)
	}
	defer C.vm_deallocate(
		C.mach_task_self_,
		(C.vm_address_t)(uintptr(unsafe.Pointer(cpuLoad))),
		C.vm_size_t(cpuMsgCount)*C.sizeof_processor_cpu_load_info_data_t,
	)
	cpuLoadInfo := (*[1 << 30]C.processor_cpu_load_info_data_t)(unsafe.Pointer(cpuLoad))[:numCPUs:numCPUs]
	cpuUsage := make([]CPUUsage, numCPUs)
	for i := 0; i < int(numCPUs); i++ {
		cpuUsage[i] = CPUUsage{
			User:   float64(cpuLoadInfo[i].cpu_ticks[C.CPU_STATE_USER]),
			System: float64(cpuLoadInfo[i].cpu_ticks[C.CPU_STATE_SYSTEM]),
			Idle:   float64(cpuLoadInfo[i].cpu_ticks[C.CPU_STATE_IDLE]),
			Nice:   float64(cpuLoadInfo[i].cpu_ticks[C.CPU_STATE_NICE]),
		}
	}
	return cpuUsage, nil
}

func getThemeColorName(themeColor ui.Color) string {
	switch themeColor {
	case ui.ColorBlack:
		return "black"
	case ui.ColorRed:
		return "red"
	case ui.ColorGreen:
		return "green"
	case ui.ColorYellow:
		return "yellow"
	case ui.ColorBlue:
		return "blue"
	case ui.ColorMagenta:
		return "magenta"
	case ui.ColorSkyBlue:
		return "skyblue"
	case ui.ColorGold:
		return "gold"
	case ui.ColorSilver:
		return "silver"
	case ui.ColorWhite:
		return "white"
	case ui.ColorLime:
		return "lime"
	case ui.ColorOrange:
		return "orange"
	case ui.ColorViolet:
		return "violet"
	case ui.ColorPink:
		return "pink"
	default:
		return "white"
	}
}

func sortProcesses(processes []ProcessMetrics) {
	sort.Slice(processes, func(i, j int) bool {
		var less bool
		var equal bool

		switch columns[selectedColumn] {
		case "PID":
			less = processes[i].PID < processes[j].PID
			equal = processes[i].PID == processes[j].PID
		case "USER":
			u1, u2 := strings.ToLower(processes[i].User), strings.ToLower(processes[j].User)
			less = u1 < u2
			equal = u1 == u2
		case "VIRT":
			less = processes[i].VSZ > processes[j].VSZ // Descending default
			equal = processes[i].VSZ == processes[j].VSZ
		case "RES":
			less = processes[i].RSS > processes[j].RSS // Descending default
			equal = processes[i].RSS == processes[j].RSS
		case "CPU":
			less = processes[i].CPU > processes[j].CPU // Descending default
			equal = processes[i].CPU == processes[j].CPU
		case "GPU":
			less = processes[i].GPU > processes[j].GPU // Descending default
			equal = processes[i].GPU == processes[j].GPU
		case "MEM":
			less = processes[i].Memory > processes[j].Memory // Descending default
			equal = processes[i].Memory == processes[j].Memory
		case "TIME":
			iTime := parseTimeString(processes[i].Time)
			jTime := parseTimeString(processes[j].Time)
			less = iTime > jTime // Descending default
			equal = iTime == jTime
		case "CMD":
			c1, c2 := strings.ToLower(processes[i].Command), strings.ToLower(processes[j].Command)
			less = c1 < c2
			equal = c1 == c2
		default:
			less = processes[i].CPU > processes[j].CPU
			equal = processes[i].CPU == processes[j].CPU
		}

		if equal {
			// Secondary sort by PID (always ascending) to ensure stability
			return processes[i].PID < processes[j].PID
		}

		if sortReverse {
			return !less
		}
		return less
	})
}

func calculateMaxWidths(availableWidth int) map[string]int {
	maxWidths := map[string]int{
		"PID":  5,
		"USER": 8,
		"VIRT": 6,
		"RES":  6,
		"CPU":  6,
		"GPU":  6,
		"MEM":  5,
		"TIME": 11,
		"CMD":  15,
	}
	usedWidth := 0
	for col, width := range maxWidths {
		if col != "CMD" {
			usedWidth += width + 1
		}
	}

	cmdWidth := availableWidth - usedWidth
	if cmdWidth < 5 {
		cmdWidth = 5
	}
	maxWidths["CMD"] = cmdWidth
	return maxWidths
}

func buildHeader(maxWidths map[string]int, themeColorStr, selectedHeaderFg string) string {
	header := ""
	for i, col := range columns {
		width := maxWidths[col]

		// Determine arrow for selected column
		arrow := ""
		if i == selectedColumn {
			arrow = "↓"
			if sortReverse {
				arrow = "↑"
			}
		}

		// Build column text with arrow included in width
		colWithArrow := i18n.T("Process_"+col) + arrow

		w := runewidth.StringWidth(colWithArrow)
		padding := width - w
		if padding < 0 {
			padding = 0
		}

		colText := ""
		switch col {
		case "USER", "CMD": // Left-align
			colText = colWithArrow + strings.Repeat(" ", padding)
		default: // Right-align
			colText = strings.Repeat(" ", padding) + colWithArrow
		}

		header += fmt.Sprintf("[%s](fg:%s,bg:%s)", colText, selectedHeaderFg, themeColorStr)

		if i < len(columns)-1 {
			header += fmt.Sprintf("[%s](fg:%s,bg:%s)", "|", selectedHeaderFg, themeColorStr)
		}
	}
	return header
}

func buildProcessRows(processes []ProcessMetrics, maxWidths map[string]int) []string {
	items := make([]string, len(processes))
	for i, p := range processes {
		seconds := parseTimeString(p.Time)
		timeStr := formatTime(seconds)
		virtStr := formatMemorySize(p.VSZ)
		resStr := formatResMemorySize(p.RSS)
		username := runewidth.Truncate(p.User, maxWidths["USER"], "...")

		cmdName := p.Command // Already simplified by ps -c

		// Convert GPU from ms/s to percentage (ms/s / 10 = %)
		// 1000 ms/s = 100% GPU utilization
		gpuPercent := p.GPU / 10.0

		line := fmt.Sprintf("%*d %-*s %*s %*s %*.1f%% %*.1f%% %*.1f%% %*s %-s",
			maxWidths["PID"], p.PID,
			maxWidths["USER"], username,
			maxWidths["VIRT"], virtStr,
			maxWidths["RES"], resStr,
			maxWidths["CPU"]-1, p.CPU,
			maxWidths["GPU"]-1, gpuPercent,
			maxWidths["MEM"]-1, p.Memory,
			maxWidths["TIME"], timeStr,
			runewidth.Truncate(cmdName, maxWidths["CMD"], "..."),
		)

		if i == processList.SelectedRow-1 {
			items[i] = line
		} else if currentUser != "" && currentUser != "root" && p.User != currentUser {
			color := GetProcessTextColor(false)
			items[i] = fmt.Sprintf("[%s](fg:%s)", line, color)
		} else {
			color := GetProcessTextColor(true)
			items[i] = fmt.Sprintf("[%s](fg:%s)", line, color)
		}
	}
	return items
}

func updateProcessList() {
	if isPortsLayoutActive() {
		updatePortsList()
		return
	}

	processes := lastProcesses
	if searchText != "" {
		if filteredProcesses == nil {
			processes = []ProcessMetrics{}
		} else {
			processes = filteredProcesses
		}
	}

	if processes == nil {
		return
	}

	themeColorStr, selectedHeaderFg := resolveProcessThemeColor()

	termWidth, _ := GetCachedTerminalDimensions()
	availableWidth := processDetailsTableWidth(termWidth)
	if availableWidth < 1 {
		availableWidth = 1
	}

	maxWidths := calculateMaxWidths(availableWidth)

	header := buildHeader(maxWidths, themeColorStr, selectedHeaderFg)
	sortProcesses(processes)
	rows := buildProcessRows(processes, maxWidths)

	items := make([]string, len(processes)+1)
	items[0] = header
	copy(items[1:], rows)

	processList.Title, processList.TitleStyle = getProcessListTitle()
	processList.Rows = items
}

func handleSearchInput(e ui.Event) {
	switch e.ID {
	case "<Escape>":
		searchMode = false
		searchText = ""
		filteredProcesses = nil
		filteredPorts = nil
		updateProcessList()
	case "<Enter>":
		searchMode = false
		updateProcessList()
	case "<F9>":
		attemptKillProcess()
	case "<Backspace>":
		if len(searchText) > 0 {
			runes := []rune(searchText)
			searchText = string(runes[:len(runes)-1])
		}
		if isPortsLayoutActive() {
			updateFilteredPorts()
		} else {
			updateFilteredProcesses()
		}
		updateProcessList()
	case "<Space>":
		searchText += " "
		if isPortsLayoutActive() {
			updateFilteredPorts()
		} else {
			updateFilteredProcesses()
		}
		updateProcessList()
	default:
		// Only append printable characters (simple check)
		if len(e.ID) == 1 {
			searchText += e.ID
			if isPortsLayoutActive() {
				updateFilteredPorts()
			} else {
				updateFilteredProcesses()
			}
			updateProcessList()
		}
	}
}

func refreshFilteredProcesses() {
	if isPortsLayoutActive() {
		refreshFilteredPorts()
		return
	}
	if searchText == "" {
		filteredProcesses = nil
		return
	}
	filteredProcesses = nil
	lowerText := strings.ToLower(searchText)
	for _, p := range lastProcesses {
		if strings.Contains(strings.ToLower(p.Command), lowerText) {
			filteredProcesses = append(filteredProcesses, p)
		}
	}
}

func updateFilteredProcesses() {
	if isPortsLayoutActive() {
		updateFilteredPorts()
		return
	}
	refreshFilteredProcesses()
	if len(filteredProcesses) > 0 {
		processList.SelectedRow = 1
	} else {
		processList.SelectedRow = 0
	}
}

func updateKillModal() {
	termWidth, termHeight := GetCachedTerminalDimensions()
	modalWidth := 50
	modalHeight := 10 // Slightly taller for the buttons provided by widget

	x := (termWidth - modalWidth) / 2
	y := (termHeight - modalHeight) / 2
	if x < 0 {
		x = 0
	}
	if y < 0 {
		y = 0
	}
	confirmModal.SetRect(x, y, x+modalWidth, y+modalHeight)

	// Theme colors
	var primaryColor ui.Color
	var bg ui.Color = CurrentBgColor
	// Ensure opacity
	if GetCurrentBgName() == "clear" {
		bg = ui.ColorBlack
	}

	if IsPaletteTheme(currentConfig.Theme) {
		primaryColor = processList.TitleStyle.Fg
	} else if IsLightMode && currentConfig.Theme == "white" {
		primaryColor = ui.ColorBlack
	} else if color, ok := colorMap[currentConfig.Theme]; ok {
		primaryColor = color
	} else {
		primaryColor = ui.ColorGreen
	}

	confirmModal.BackgroundColor = bg
	confirmModal.TextStyle = ui.NewStyle(ui.ColorWhite, bg)
	if IsLightMode {
		confirmModal.TextStyle = ui.NewStyle(ui.ColorBlack, bg)
	}
	confirmModal.BorderStyle = ui.NewStyle(primaryColor, bg)
	confirmModal.TitleStyle = ui.NewStyle(primaryColor, bg, ui.ModifierBold)
	// Style buttons
	for _, btn := range confirmModal.Buttons {
		btn.TextStyle = ui.NewStyle(primaryColor, bg)
		btn.ActiveStyle = ui.NewStyle(bg, primaryColor)
		btn.BorderStyle = ui.NewStyle(primaryColor, bg)
	}
}

// processStartUsec returns when the process now holding pid started, in µs
// since the epoch, and false if there is no such process.
func processStartUsec(pid int) (int64, bool) {
	mib := []C.int{C.CTL_KERN, C.KERN_PROC, C.KERN_PROC_PID, C.int(pid)}
	var kp C.struct_kinfo_proc
	size := C.size_t(C.sizeof_struct_kinfo_proc)
	if ret, _ := C.sysctl(&mib[0], 4, unsafe.Pointer(&kp), &size, nil, 0); ret != 0 || size == 0 {
		return 0, false
	}
	return int64(C.get_proc_start_usec(&kp)), true
}

// showKillModal asks to confirm killing the process that had pid and started
// at startUsec; executeKill signals nothing else.
func showKillModal(pid int, startUsec int64) {
	killPending = true
	killPID = pid
	killStartUsec = startUsec
	confirmModal.ActiveButtonIndex = 1

	if len(confirmModal.Buttons) >= 2 {
		confirmModal.Buttons[0].OnClick = func() {
			executeKill()
		}
		confirmModal.Buttons[1].OnClick = func() {
			hideKillModal()
			updateProcessList()
		}
	}

	confirmModal.Title = fmt.Sprintf(i18n.T("TUI_KillPIDTitle"), pid)
	updateKillModal()
}

func hideKillModal() {
	killPending = false
}

func handleKillPending(e ui.Event) {
	switch e.ID {
	case "y", "Y": // Quick confirm
		executeKill()
	case "n", "N", "<Escape>": // Quick cancel
		hideKillModal()
		updateProcessList()
	case "<Left>", "h":
		confirmModal.ActiveButtonIndex = 0
		updateKillModal()
	case "<Right>", "l":
		confirmModal.ActiveButtonIndex = 1
		updateKillModal()
	case "<Enter>", "<Space>":
		if confirmModal.ActiveButtonIndex >= 0 && confirmModal.ActiveButtonIndex < len(confirmModal.Buttons) {
			if confirmModal.Buttons[confirmModal.ActiveButtonIndex].OnClick != nil {
				confirmModal.Buttons[confirmModal.ActiveButtonIndex].OnClick()
			}
		}
	}
}

func executeKill() {
	// The list or the modal may be old by now: do not signal a process that
	// took over the PID of the one that was picked.
	if start, ok := processStartUsec(killPID); !ok || start != killStartUsec {
		stderrLogger.Printf("Not killing PID %d: the selected process has exited\n", killPID)
	} else if err := syscall.Kill(killPID, syscall.SIGTERM); err == nil {
		stderrLogger.Printf("Sent SIGTERM to PID %d\n", killPID)

		if procs, err := getProcessList(lastGPUMetrics.ActivePercent); err == nil {
			lastProcesses = procs
			if searchMode || searchText != "" {
				updateFilteredProcesses()
			}
		}
		if isPortsLayoutActive() {
			if ports, err := collectListeningPorts(); err == nil {
				lastPorts = ports
				if searchMode || searchText != "" || portsExternalOnly {
					updateFilteredPorts()
				}
			}
		}
	} else {
		stderrLogger.Printf("Failed to kill PID %d: %v\n", killPID, err)
	}
	hideKillModal()
	updateProcessList()
}

func handleNavigation(e ui.Event) {
	if searchMode {
		return
	}

	switch e.ID {
	case "/":
		handleSearchToggle()
	case "<Escape>":
		handleSearchClear()
	case "<Up>", "k", "<MouseWheelUp>", "<Down>", "j", "<MouseWheelDown>", "g", "<Home>", "G", "<End>":
		handleVerticalNavigation(e)
	case "<Left>", "<Right>":
		handleColumnNavigation(e)
	case "<Enter>", "<Space>":
		handleSortToggle()
	case "<F9>":
		attemptKillProcess()
	case "e":
		if isPortsLayoutActive() {
			togglePortsExternalFilter()
		}
	}
}

func handleProcessListEvents(e ui.Event) {
	// Don't handle process list navigation when in Info or Fan layout (allow their own scrolling)
	if currentConfig.DefaultLayout == LayoutInfo || currentConfig.DefaultLayout == LayoutFan {
		return
	}
	if killPending {
		handleKillPending(e)
		return
	}
	if searchMode {
		handleSearchInput(e)
		return
	}
	handleNavigation(e)
}
