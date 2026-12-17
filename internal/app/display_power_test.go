package app

import "testing"

func TestEstimateDisplayOtherPower(t *testing.T) {
	if got := estimateDisplayOtherPower(false); got != 0 {
		t.Errorf("display off: got %.2f, want 0", got)
	}
	if got := estimateDisplayOtherPower(true); got != displayOtherWatts {
		t.Errorf("display on: got %.2f, want %.2f", got, displayOtherWatts)
	}
}
