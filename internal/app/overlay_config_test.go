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
	if version != "v2.1.8" {
		t.Fatalf("version = %q, want v2.1.8", version)
	}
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
	} {
		if !strings.Contains(string(goBytes), field) {
			t.Errorf("overlay.go missing %q", field)
		}
		if !strings.Contains(string(mBytes), field) {
			t.Errorf("overlay.m missing %q", field)
		}
	}
	mbBytes, err := os.ReadFile("menubar.m")
	if err != nil {
		t.Fatalf("read menubar.m: %v", err)
	}
	for _, needle := range []string{
		"MactopSettingsCardView",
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
