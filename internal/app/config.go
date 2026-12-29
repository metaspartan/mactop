package app

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"
)

// Coalesce rapid saveConfig calls into one disk write so if you spam +/- (which I do a lot) it doesn't block the event loop on per-press file I/O.
const saveDebounceInterval = 500 * time.Millisecond

var (
	saveDebounceMu    sync.Mutex
	saveDebounceTimer *time.Timer
	pendingSaveData   []byte
	pendingSavePath   string
)

// CustomThemeConfig holds custom hex color values for theming
type CustomThemeConfig struct {
	Foreground string `json:"foreground,omitempty"` // Primary UI color (borders, titles, gauges)
	Background string `json:"background,omitempty"` // Background color

	// Per-gauge colors (override foreground if specified)
	CPU    string `json:"cpu,omitempty"`    // CPU gauge color (also affects cores, history)
	GPU    string `json:"gpu,omitempty"`    // GPU gauge color (also affects sparkline, history)
	Memory string `json:"memory,omitempty"` // Memory gauge color (also affects history)
	ANE    string `json:"ane,omitempty"`    // ANE (Apple Neural Engine) gauge color
	// Bandwidth controls DRAM bandwidth history chart color (falls back to Memory)
	Bandwidth string `json:"bandwidth,omitempty"`

	Network     string `json:"network,omitempty"`     // Network & Disk box color (also affects network sparklines)
	Power       string `json:"power,omitempty"`       // Power chart box color (also affects power sparkline, history)
	Thunderbolt string `json:"thunderbolt,omitempty"` // Thunderbolt/RDMA box color

	ProcessList         string `json:"processList,omitempty"`         // Process list color
	ProcessListDim      string `json:"processListDim,omitempty"`      // Non-current-user process text color (default: grey)
	ProcessListSelected string `json:"processListSelected,omitempty"` // Selected row foreground color (default: auto contrast)
	SystemInfo          string `json:"systemInfo,omitempty"`          // Apple Silicon system info box color
}

// MenuBarConfig controls the appearance of the --menubar status item
type MenuBarConfig struct {
	SparklineWidth  int    `json:"sparkline_width,omitempty"`  // Width of sparkline graphs in dropdown (px, default: 300)
	SparklineHeight int    `json:"sparkline_height,omitempty"` // Height of sparkline graphs in dropdown (px, default: 40)
	ShowCPU         *bool  `json:"show_cpu,omitempty"`         // Show CPU bar in status bar (default: true)
	ShowGPU         *bool  `json:"show_gpu,omitempty"`         // Show GPU bar in status bar (default: true)
	ShowANE         *bool  `json:"show_ane,omitempty"`         // Show the ANE symbol in the status bar; it is drawn filled while the engine is working (default: true)
	ShowMemory      *bool  `json:"show_memory,omitempty"`      // Show Memory bar in status bar (default: true)
	ShowPower       *bool  `json:"show_power,omitempty"`       // Show power watts text (default: true)
	ShowPercent     *bool  `json:"show_percent,omitempty"`     // Show percentage text next to bars (default: false)
	ShowCPUCores    *bool  `json:"show_cpu_cores,omitempty"`   // Split the CPU bar into one bottom-up column per core, about twice as wide (default: false)
	ShowTempFans    *bool  `json:"show_temp_fans,omitempty"`   // Show CPU temperature as a large number, a fan symbol that turns while a fan runs, and the first two fan speeds stacked next to it (default: false)
	GPUArea         *bool  `json:"gpu_area,omitempty"`         // With show_effective: draw the GPU bar as one area, width = usage and height = current/top frequency, instead of two fills (default: false)
	ShowEffective   *bool  `json:"show_effective,omitempty"`   // CPU and GPU bars, percentages and history show frequency-adjusted (effective) usage instead of plain usage (default: false)
	FontSize        int    `json:"font_size,omitempty"`        // Font size for status bars (px, default: 10)
	PowerFontSize   int    `json:"power_font_size,omitempty"`  // Font size for power watts (px, default: 11)
	HistoryMinutes  int    `json:"history_minutes,omitempty"`  // Time span of the history graphs in the dropdown, whatever the sampling interval (minutes, default: 5)
	ItemSpacing     *int   `json:"item_spacing,omitempty"`     // Gap between the bars and the wattage text in the status item (px, 0 is valid, default: 6)
	CPUColor        string `json:"cpu_color,omitempty"`        // Hex color for CPU bar (default: systemGreen)
	GPUColor        string `json:"gpu_color,omitempty"`        // Hex color for GPU bar (default: systemCyan)
	ANEColor        string `json:"ane_color,omitempty"`        // Hex color for ANE bar (default: systemPurple)
	MemColor        string `json:"mem_color,omitempty"`        // Hex color for Memory bar (default: systemOrange)
	LabelColor      string `json:"label_color,omitempty"`      // Hex color for letter labels, percent text, and wattage text (default: system labelColor)
	SystemColors    *bool  `json:"system_colors,omitempty"`    // Draw the status item and the dropdown text in black or white to suit the backdrop, as macOS does for its own items; the hex colors above are ignored. The memory bar alone keeps a color: green, yellow or red by memory pressure (default: true)
	ColorGraphs     *bool  `json:"color_graphs,omitempty"`     // Draw the history graphs of the panel in color, one hue per thing measured, each with a light and a dark variant; off, they are drawn in the label color alone. CPU, GPU, ANE and memory take the hex colors above when system_colors is off (default: true)
	BarOrder        string `json:"bar_order,omitempty"`
	PanelSections   string `json:"panel_sections,omitempty"` // Sections of the dropdown panel, top to bottom, columns separated by ";" - e.g. "cpu,gpu,memory,swap;thermal,disk,network,load;power,fans". Set by dragging a section with Command held
	PanelGraphs     string `json:"panel_graphs,omitempty"`   // History graphs of the dropdown panel in reading order, two to a row, "cpu" taking a row of its own - e.g. "cpu,gpu,ane,memory,thermal,disk,network,power,load". Set by dragging a graph with Command held
	CPUIcon         string `json:"cpu_icon,omitempty"`
	GPUIcon         string `json:"gpu_icon,omitempty"`
	ANEIcon         string `json:"ane_icon,omitempty"`
	MemIcon         string `json:"mem_icon,omitempty"`
	PowerIcon       string `json:"power_icon,omitempty"`
}

type OverlayConfig struct {
	CollapsedSections []string `json:"collapsed_sections,omitempty"`
	ExpandedOrder     []string `json:"expanded_order,omitempty"`
	Opacity           *float64 `json:"opacity,omitempty"`
	Theme             string   `json:"theme,omitempty"`
	Style             string   `json:"style,omitempty"`
	Scale             string   `json:"scale,omitempty"`
	Position          string   `json:"position,omitempty"`
	ShowSparklines    *bool    `json:"show_sparklines,omitempty"`
	ShowHeader        *bool    `json:"show_header,omitempty"`
	LockPosition      *bool    `json:"lock_position,omitempty"`
}

type AppConfig struct {
	Language      string             `json:"language,omitempty"`
	DefaultLayout string             `json:"default_layout"`
	Theme         string             `json:"theme"`
	Background    string             `json:"background,omitempty"`
	Interval      int                `json:"interval,omitempty"`
	SortColumn    *int               `json:"sort_column,omitempty"`
	SortReverse   bool               `json:"sort_reverse"`
	CustomTheme   *CustomThemeConfig `json:"custom_theme,omitempty"`
	MenuBar       *MenuBarConfig     `json:"menubar,omitempty"`
	Overlay       *OverlayConfig     `json:"overlay,omitempty"`
}

// intOrDefault returns v if > 0, otherwise def.
func intOrDefault(v, def int) int {
	if v > 0 {
		return v
	}
	return def
}

// defaultMenuBarItemSpacing is the gap between status item sections when
// the config does not set one.
const defaultMenuBarItemSpacing = 6

func normalizeMenuBarOrder(raw string) string {
	canonical := []string{"cpu", "gpu", "ane", "memory"}
	seen := map[string]bool{}
	var out []string
	for _, part := range strings.Split(raw, ",") {
		k := strings.ToLower(strings.TrimSpace(part))
		if k == "mem" || k == "ram" {
			k = "memory"
		}
		if (k == "cpu" || k == "gpu" || k == "ane" || k == "memory") && !seen[k] {
			seen[k] = true
			out = append(out, k)
		}
	}
	for _, k := range canonical {
		if !seen[k] {
			out = append(out, k)
		}
	}
	return strings.Join(out, ",")
}

func loadMenuBarConfig() MenuBarConfig {
	cfg := MenuBarConfig{
		SparklineWidth:  300,
		SparklineHeight: 80,
		FontSize:        10,
		PowerFontSize:   11,
		HistoryMinutes:  5,
	}
	if currentConfig.MenuBar == nil {
		return cfg
	}
	m := currentConfig.MenuBar
	cfg.SparklineWidth = intOrDefault(m.SparklineWidth, cfg.SparklineWidth)
	cfg.SparklineHeight = intOrDefault(m.SparklineHeight, cfg.SparklineHeight)
	cfg.FontSize = intOrDefault(m.FontSize, cfg.FontSize)
	cfg.PowerFontSize = intOrDefault(m.PowerFontSize, cfg.PowerFontSize)
	cfg.HistoryMinutes = intOrDefault(m.HistoryMinutes, cfg.HistoryMinutes)
	if m.ItemSpacing != nil {
		cfg.ItemSpacing = m.ItemSpacing
	}
	if m.ShowCPU != nil {
		cfg.ShowCPU = m.ShowCPU
	}
	if m.ShowGPU != nil {
		cfg.ShowGPU = m.ShowGPU
	}
	if m.ShowANE != nil {
		cfg.ShowANE = m.ShowANE
	}
	if m.ShowMemory != nil {
		cfg.ShowMemory = m.ShowMemory
	}
	if m.ShowPower != nil {
		cfg.ShowPower = m.ShowPower
	}
	if m.ShowPercent != nil {
		cfg.ShowPercent = m.ShowPercent
	}
	if m.ShowEffective != nil {
		cfg.ShowEffective = m.ShowEffective
	}
	if m.ShowCPUCores != nil {
		cfg.ShowCPUCores = m.ShowCPUCores
	}
	if m.ShowTempFans != nil {
		cfg.ShowTempFans = m.ShowTempFans
	}
	if m.GPUArea != nil {
		cfg.GPUArea = m.GPUArea
	}
	if m.CPUColor != "" {
		cfg.CPUColor = m.CPUColor
	}
	if m.GPUColor != "" {
		cfg.GPUColor = m.GPUColor
	}
	if m.ANEColor != "" {
		cfg.ANEColor = m.ANEColor
	}
	if m.MemColor != "" {
		cfg.MemColor = m.MemColor
	}
	if m.LabelColor != "" {
		cfg.LabelColor = m.LabelColor
	}
	if m.SystemColors != nil {
		cfg.SystemColors = m.SystemColors
	}
	if m.ColorGraphs != nil {
		cfg.ColorGraphs = m.ColorGraphs
	}
	if m.BarOrder != "" {
		cfg.BarOrder = m.BarOrder
	}
	cfg.PanelSections = m.PanelSections
	cfg.PanelGraphs = m.PanelGraphs
	return cfg
}

// Canonical overlay section names
var (
	overlayDefaultCollapsed = []string{"fps", "frame", "cpu", "gpu", "memory"}
	overlayDefaultExpanded  = []string{
		"fps", "frame", "cpu", "gpu", "ane", "memory", "swap",
		"power", "bandwidth", "gpu_freq", "temps", "thermal", "fans", "network",
	}
	overlayValidSections = map[string]bool{
		"fps": true, "frame": true, "cpu": true, "gpu": true, "ane": true,
		"memory": true, "swap": true, "power": true, "bandwidth": true,
		"gpu_freq": true, "temps": true, "thermal": true, "fans": true, "network": true,
	}
)

// filterValidSections returns only recognized section names from the input
func filterValidSections(sections []string) []string {
	var result []string
	for _, s := range sections {
		if overlayValidSections[strings.ToLower(strings.TrimSpace(s))] {
			result = append(result, strings.ToLower(strings.TrimSpace(s)))
		}
	}
	return result
}

func normalizeOverlayChoice(val string, allowed []string, fallback string) string {
	v := strings.ToLower(strings.TrimSpace(val))
	for _, a := range allowed {
		if v == a {
			return v
		}
	}
	return fallback
}

func normalizeOverlayTheme(val string) string {
	return normalizeOverlayChoice(val, []string{"glass", "matrix", "cyan", "amber", "rose", "mono"}, "glass")
}

func normalizeOverlayStyle(val string) string {
	return normalizeOverlayChoice(val, []string{"glass", "solid"}, "glass")
}

func normalizeOverlayScale(val string) string {
	return normalizeOverlayChoice(val, []string{"compact", "normal", "large"}, "normal")
}

func normalizeOverlayPosition(val string) string {
	return normalizeOverlayChoice(val, []string{"top-left", "top-right", "bottom-left", "bottom-right"}, "top-left")
}

func loadOverlayConfig() OverlayConfig {
	defaultTrue := true
	cfg := OverlayConfig{
		CollapsedSections: append([]string(nil), overlayDefaultCollapsed...),
		ExpandedOrder:     append([]string(nil), overlayDefaultExpanded...),
		Theme:             "glass",
		Style:             "glass",
		Scale:             "normal",
		Position:          "top-left",
		ShowSparklines:    &defaultTrue,
		ShowHeader:        &defaultTrue,
	}
	if currentConfig.Overlay == nil {
		return cfg
	}
	o := currentConfig.Overlay
	if len(o.CollapsedSections) > 0 {
		filtered := filterValidSections(o.CollapsedSections)
		if len(filtered) > 0 {
			cfg.CollapsedSections = filtered
		}
	}
	if len(o.ExpandedOrder) > 0 {
		filtered := filterValidSections(o.ExpandedOrder)
		if len(filtered) > 0 {
			cfg.ExpandedOrder = filtered
		}
	}
	if o.Opacity != nil {
		cfg.Opacity = o.Opacity
	}
	if o.Theme != "" {
		cfg.Theme = normalizeOverlayTheme(o.Theme)
	}
	if o.Style != "" {
		cfg.Style = normalizeOverlayStyle(o.Style)
	}
	if o.Scale != "" {
		cfg.Scale = normalizeOverlayScale(o.Scale)
	}
	if o.Position != "" {
		cfg.Position = normalizeOverlayPosition(o.Position)
	}
	if o.ShowSparklines != nil {
		cfg.ShowSparklines = o.ShowSparklines
	}
	if o.ShowHeader != nil {
		cfg.ShowHeader = o.ShowHeader
	}
	if o.LockPosition != nil {
		cfg.LockPosition = o.LockPosition
	}
	return cfg
}

var currentConfig AppConfig

const mactopAppDirName = "mactop"

func mactopLegacyDir() string {
	homeDir, err := os.UserHomeDir()
	if err != nil {
		return filepath.Join(os.TempDir(), mactopAppDirName)
	}
	return filepath.Join(homeDir, ".mactop")
}

func xdgAppDir(envName string) (string, bool) {
	baseDir := os.Getenv(envName)
	if baseDir == "" || !filepath.IsAbs(baseDir) {
		return "", false
	}
	return filepath.Join(baseDir, mactopAppDirName), true
}

func mactopConfigDir() string {
	if dir, ok := xdgAppDir("XDG_CONFIG_HOME"); ok {
		return dir
	}
	return mactopLegacyDir()
}

func mactopStateDir() string {
	if dir, ok := xdgAppDir("XDG_STATE_HOME"); ok {
		return dir
	}
	return mactopLegacyDir()
}

func mactopConfigPath(name string) string {
	return filepath.Join(mactopConfigDir(), name)
}

func mactopStatePath(name string) string {
	return filepath.Join(mactopStateDir(), name)
}

// migrateThemeName converts old 'catppuccin-*' theme names to short form
func migrateThemeName(theme string) string {
	oldToNew := map[string]string{
		"catppuccin-latte":     "coffee",
		"catppuccin-frappe":    "frappe",
		"catppuccin-macchiato": "macchiato",
		"catppuccin-mocha":     "mocha",
	}
	if newName, ok := oldToNew[theme]; ok {
		return newName
	}
	// Also handle any "catppuccin-" prefix generically
	if after, ok := strings.CutPrefix(theme, "catppuccin-"); ok {
		return after
	}
	return theme
}

func loadConfig() {
	configPath := mactopConfigPath("config.json")

	file, err := os.ReadFile(configPath)
	if err != nil {
		currentConfig = AppConfig{DefaultLayout: "default"}
		return
	}

	err = json.Unmarshal(file, &currentConfig)
	if err != nil {
		currentConfig = AppConfig{DefaultLayout: "default"}
	}

	if currentConfig.Theme != "" {
		newTheme := migrateThemeName(currentConfig.Theme)
		if newTheme != currentConfig.Theme {
			currentConfig.Theme = newTheme
			saveConfig()
		}
	}
}

func saveConfig() {
	configDir := mactopConfigDir()
	if err := os.MkdirAll(configDir, 0755); err != nil {
		return
	}
	configPath := filepath.Join(configDir, "config.json")

	data, err := json.MarshalIndent(currentConfig, "", "  ")
	if err != nil {
		return
	}

	// Marshal at schedule time so the value the user just set is the one that lands on disk, even if currentConfig keeps changing before the timer fires.
	saveDebounceMu.Lock()
	pendingSaveData = data
	pendingSavePath = configPath
	if saveDebounceTimer != nil {
		saveDebounceTimer.Stop()
	}
	saveDebounceTimer = time.AfterFunc(saveDebounceInterval, flushPendingSave)
	saveDebounceMu.Unlock()
}

func flushPendingSave() {
	saveDebounceMu.Lock()
	data := pendingSaveData
	path := pendingSavePath
	pendingSaveData = nil
	pendingSavePath = ""
	saveDebounceMu.Unlock()

	if data != nil && path != "" {
		saveConfigNow(data, path)
	}
}

// saveConfigFlush forces any pending debounced save to disk.
func saveConfigFlush() {
	saveDebounceMu.Lock()
	if saveDebounceTimer != nil {
		saveDebounceTimer.Stop()
		saveDebounceTimer = nil
	}
	data := pendingSaveData
	path := pendingSavePath
	pendingSaveData = nil
	pendingSavePath = ""
	saveDebounceMu.Unlock()

	if data != nil && path != "" {
		saveConfigNow(data, path)
	}
}

func saveConfigNow(data []byte, path string) {
	os.WriteFile(path, data, 0644)
}

// loadThemeFile loads custom theme from the mactop config directory if it exists
// Theme file format:
//
//	{
//	  "foreground": "#9580FF",
//	  "background": "#22212C"
//	}
func loadThemeFile() *CustomThemeConfig {
	themePath := mactopConfigPath("theme.json")
	file, err := os.ReadFile(themePath)
	if err != nil {
		return nil
	}

	var theme CustomThemeConfig
	if err := json.Unmarshal(file, &theme); err != nil {
		return nil
	}

	// Validate at least one color is set
	if theme.Foreground == "" && theme.Background == "" {
		return nil
	}

	return &theme
}
