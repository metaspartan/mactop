package app

import (
	"os"
	"strings"
	"testing"
)

func TestMenubarANEChartPresent(t *testing.T) {
	goSrcBytes, err := os.ReadFile("menubar.go")
	if err != nil {
		t.Fatalf("read menubar.go: %v", err)
	}
	mSrcBytes, err := os.ReadFile("menubar.m")
	if err != nil {
		t.Fatalf("read menubar.m: %v", err)
	}
	goSrc := string(goSrcBytes)
	mSrc := string(mSrcBytes)

	if !strings.Contains(goSrc, "double ane_bw_combined_gbs;") {
		t.Errorf("menubar.go missing ane_bw_combined_gbs in menubar_metrics_t")
	}
	if !strings.Contains(mSrc, "double ane_bw_combined_gbs;") {
		t.Errorf("menubar.m missing ane_bw_combined_gbs in menubar_metrics_t")
	}

	requiredM := []string{
		"@property(strong, nonatomic) MactopRow *aneSparkItem;",
		"g_delegate.aneSparkItem =",
		"g_delegate.gpuSparkItem, g_delegate.aneSparkItem,",
		"SeriesANEWatts,",
		"SeriesANEBW,",
		`drawHBar(@"A", ane, aneColor()`,
		"sample[SeriesANE] = MIN(100.0, MAX(0.0, metrics.ane_percent));",
	}
	for _, needle := range requiredM {
		if !strings.Contains(mSrc, needle) {
			t.Errorf("menubar.m missing expected ANE chart/bar code: %q", needle)
		}
	}

	forbiddenM := []string{
		"drawAneIndicator(",
		"extras.bandSeries = SeriesANE;",
		"sample[SeriesANE] = aneOn ? 1 : 0;",
	}
	for _, needle := range forbiddenM {
		if strings.Contains(mSrc, needle) {
			t.Errorf("menubar.m still contains removed binary-only ANE path: %q", needle)
		}
	}
}
