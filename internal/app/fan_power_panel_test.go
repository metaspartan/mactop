package app

import (
	"strings"
	"testing"

	w "github.com/metaspartan/gotui/v5/widgets"
)

func TestFormatFanSummaryLine(t *testing.T) {
	if got := formatFanSummaryLine(nil, false); got != "" {
		t.Fatalf("expected empty string for fanless machine, got %q", got)
	}
	single := []FanInfo{{ID: 0, Name: "Fan 0", ActualRPM: 1200, TachReadable: true}}
	if got := formatFanSummaryLine(single, false); got != "Fan: 1200 RPM" {
		t.Fatalf("single fan: got %q, want %q", got, "Fan: 1200 RPM")
	}
	unreadable := []FanInfo{{ID: 0, Name: "Fan 0", ActualRPM: 0, TachReadable: false}}
	if got := formatFanSummaryLine(unreadable, false); got != "" {
		t.Fatalf("unreadable single fan: got %q, want empty string", got)
	}
	allUnreadable := []FanInfo{
		{ID: 0, Name: "Fan 0", ActualRPM: 0, TachReadable: false},
		{ID: 1, Name: "Fan 1", ActualRPM: 0, TachReadable: false},
	}
	if got := formatFanSummaryLine(allUnreadable, false); got != "" {
		t.Fatalf("all unreadable fans: got %q, want empty string", got)
	}
	dual := []FanInfo{
		{ID: 0, Name: "Fan 0", ActualRPM: 1350, TachReadable: true},
		{ID: 1, Name: "Fan 1", ActualRPM: 1460, TachReadable: true},
	}
	if got := formatFanSummaryLine(dual, false); got != "Fans: 1350 / 1460 RPM" {
		t.Fatalf("dual fans: got %q, want %q", got, "Fans: 1350 / 1460 RPM")
	}
	if got := formatFanSummaryLine(dual, true); got != "Fans: 1350/1460 RPM" {
		t.Fatalf("dual fans compact: got %q, want %q", got, "Fans: 1350/1460 RPM")
	}
}

func TestPowerChartIncludesFanLine(t *testing.T) {
	savedChart := PowerChart
	savedLayout := currentConfig.DefaultLayout
	t.Cleanup(func() {
		PowerChart = savedChart
		currentConfig.DefaultLayout = savedLayout
	})
	PowerChart = w.NewParagraph()
	currentConfig.DefaultLayout = LayoutDefault
	updatePowerChartText(CPUMetrics{
		CPUW:     5.0,
		PackageW: 10.0,
		Fans:     []FanInfo{{ID: 0, Name: "Fan 0", ActualRPM: 1000, TachReadable: true}},
	}, "Nominal")
	if !strings.Contains(PowerChart.Text, "Fan: 1000 RPM") {
		t.Fatalf("PowerChart missing fan line: %q", PowerChart.Text)
	}
}

func TestWantAllTempsIncludesMenubar(t *testing.T) {
	savedLayout := currentConfig.DefaultLayout
	savedProm := prometheusPort
	savedMenubar := menubar
	t.Cleanup(func() {
		currentConfig.DefaultLayout = savedLayout
		prometheusPort = savedProm
		menubar = savedMenubar
	})
	currentConfig.DefaultLayout = LayoutDefault
	prometheusPort = ""
	menubar = false
	if wantAllTemps() {
		t.Fatal("expected wantAllTemps false for default layout without prometheus or menubar")
	}
	menubar = true
	if !wantAllTemps() {
		t.Fatal("expected wantAllTemps true when menubar is enabled")
	}
}
