package app

import (
	"os"
	"strings"
	"testing"
)

func TestOverlayConfigNormalization(t *testing.T) {
	if got := normalizeOverlayTheme("MATRIX"); got != "matrix" {
		t.Fatalf("theme = %q, want matrix", got)
	}
	if got := normalizeOverlayTheme("unknown"); got != "glass" {
		t.Fatalf("fallback theme = %q, want glass", got)
	}
	if got := normalizeOverlayStyle("SOLID"); got != "solid" {
		t.Fatalf("style = %q, want solid", got)
	}
	if got := normalizeOverlayStyle("bogus"); got != "glass" {
		t.Fatalf("fallback style = %q, want glass", got)
	}
	if got := normalizeOverlayScale("compact"); got != "compact" {
		t.Fatalf("scale = %q, want compact", got)
	}
	if got := normalizeOverlayScale("giant"); got != "normal" {
		t.Fatalf("fallback scale = %q, want normal", got)
	}
	if got := normalizeOverlayPosition("bottom-right"); got != "bottom-right" {
		t.Fatalf("position = %q, want bottom-right", got)
	}
	if got := normalizeOverlayPosition("center"); got != "top-left" {
		t.Fatalf("fallback position = %q, want top-left", got)
	}
}

func TestLoadOverlayConfigDefaultsAndOverrides(t *testing.T) {
	prev := currentConfig
	t.Cleanup(func() { currentConfig = prev })

	currentConfig = AppConfig{}
	cfg := loadOverlayConfig()
	if cfg.Theme != "glass" || cfg.Style != "glass" || cfg.Scale != "normal" || cfg.Position != "top-left" {
		t.Fatalf("unexpected defaults: %+v", cfg)
	}
	if cfg.ShowSparklines == nil || !*cfg.ShowSparklines || cfg.ShowHeader == nil || !*cfg.ShowHeader {
		t.Fatalf("expected sparklines and header enabled by default: %+v", cfg)
	}

	falseVal := false
	currentConfig = AppConfig{
		Overlay: &OverlayConfig{
			Theme:          "amber",
			Style:          "solid",
			Scale:          "large",
			Position:       "top-right",
			ShowSparklines: &falseVal,
			ShowHeader:     &falseVal,
		},
	}
	cfg = loadOverlayConfig()
	if cfg.Theme != "amber" || cfg.Style != "solid" || cfg.Scale != "large" || cfg.Position != "top-right" {
		t.Fatalf("unexpected overrides: %+v", cfg)
	}
	if *cfg.ShowSparklines || *cfg.ShowHeader {
		t.Fatalf("expected sparklines and header disabled: %+v", cfg)
	}
}

func TestOverlayAndMenubarUIStructParity(t *testing.T) {
	goBytes, err := os.ReadFile("overlay.go")
	if err != nil {
		t.Fatalf("read overlay.go: %v", err)
	}
	mBytes, err := os.ReadFile("overlay.m")
	if err != nil {
		t.Fatalf("read overlay.m: %v", err)
	}
	for _, field := range []string{
		"char theme[16];",
		"char style[16];",
		"char scale[16];",
		"char position[16];",
		"int show_sparklines;",
		"int show_header;",
		"int lock_position;",
	} {
		if !strings.Contains(string(goBytes), field) {
			t.Errorf("overlay.go missing %q", field)
		}
		if !strings.Contains(string(mBytes), field) {
			t.Errorf("overlay.m missing %q", field)
		}
	}
	for _, needle := range []string{
		`getenv("XDG_CONFIG_HOME")`,
		"- (NSMenu *)menuForEvent:(NSEvent *)event",
		"ctxQuitOverlay:",
		"ctxToggleLock:",
	} {
		if !strings.Contains(string(mBytes), needle) {
			t.Errorf("overlay.m missing %q", needle)
		}
	}
	mbGoBytes, err := os.ReadFile("menubar.go")
	if err != nil {
		t.Fatalf("read menubar.go: %v", err)
	}
	mbBytes, err := os.ReadFile("menubar.m")
	if err != nil {
		t.Fatalf("read menubar.m: %v", err)
	}
	for _, field := range []string{
		"char bar_order[64];",
		"char cpu_icon[48];",
		"char gpu_icon[48];",
		"char ane_icon[48];",
		"char mem_icon[48];",
		"char power_icon[48];",
	} {
		if !strings.Contains(string(mbGoBytes), field) {
			t.Errorf("menubar.go missing %q", field)
		}
		if !strings.Contains(string(mbBytes), field) {
			t.Errorf("menubar.m missing %q", field)
		}
	}
	for _, needle := range []string{
		"MactopSettingsCardView",
		"iconChanged:",
		"NSSwitch",
		"resetDefaults:",
		`@"gearshape"`,
		`@"terminal"`,
		`@"power"`,
	} {
		if !strings.Contains(string(mbBytes), needle) {
			t.Errorf("menubar.m missing %q", needle)
		}
	}
}

func TestNormalizeMenuBarOrder(t *testing.T) {
	cases := []struct {
		in   string
		want string
	}{
		{"", "cpu,gpu,ane,memory"},
		{"memory,ane,gpu,cpu", "memory,ane,gpu,cpu"},
		{"gpu,mem,gpu,invalid", "gpu,memory,cpu,ane"},
		{"RAM,ANE", "memory,ane,cpu,gpu"},
	}
	for _, tc := range cases {
		if got := normalizeMenuBarOrder(tc.in); got != tc.want {
			t.Errorf("normalizeMenuBarOrder(%q) = %q, want %q", tc.in, got, tc.want)
		}
	}
}

func TestNAXFP16TFLOPsEstimation(t *testing.T) {
	for _, name := range []string{"Apple M1", "Apple M2 Ultra", "Apple M3 Max", "Apple M4 Pro", "Unknown"} {
		if hasGPUNeuralAccelerators(name) {
			t.Errorf("hasGPUNeuralAccelerators(%q) = true, want false", name)
		}
		if got := estimateNAXFP16TFLOPs(name, 10.0); got != 0 {
			t.Errorf("estimateNAXFP16TFLOPs(%q) = %v, want 0", name, got)
		}
	}
	for _, name := range []string{"Apple M5", "Apple M5 Max", "Apple M6", "Apple M7 Ultra"} {
		if !hasGPUNeuralAccelerators(name) {
			t.Errorf("hasGPUNeuralAccelerators(%q) = false, want true", name)
		}
		if got := estimateNAXFP16TFLOPs(name, 5.33); got != 21.32 {
			t.Errorf("estimateNAXFP16TFLOPs(%q, 5.33) = %v, want 21.32", name, got)
		}
	}
}
