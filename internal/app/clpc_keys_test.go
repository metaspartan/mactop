package app

import "testing"

func TestClpcCPUEnergyReportID(t *testing.T) {
	// Full IDs as macmon's static catalog lists them for macOS 27:
	// M1 Ultra, M2, M5, and the M5 Pro/Max driver checked on hardware.
	known := map[string][2]uint64{
		"com.apple.driver.AppleT6002CLPC": {0x00000010_b501816b, 0x00000018_14d5a574},
		"com.apple.driver.AppleT8112CLPC": {0x00000010_b5435137, 0x00000018_ea089c36},
		"com.apple.driver.AppleT8142CLPC": {0x00000010_43708744, 0x00000018_bc5efdf0},
		"com.apple.driver.AppleT6050CLPC": {0x00000010_d3ab60bb, 0x00000018_8c0f1c59},
	}
	for bundle, want := range known {
		if got := clpcCPUEnergyReportID(bundle, 27); got != want[0] {
			t.Errorf("CPU report ID of %q = %#x, want %#x", bundle, got, want[0])
		}
		if got := clpcANEEnergyReportID(bundle, 27); got != want[1] {
			t.Errorf("ANE report ID of %q = %#x, want %#x", bundle, got, want[1])
		}
	}
}

func TestClpcCPUEnergyReportIDUnknown(t *testing.T) {
	// The table index moves between major releases, so an ID is only good
	// for the release it was extracted from.
	for _, major := range []int{0, 15, 26, 28, 127} {
		if got := clpcCPUEnergyReportID("com.apple.driver.AppleT8112CLPC", major); got != 0 {
			t.Errorf("macOS %d: got %#x, want 0", major, got)
		}
		if got := clpcANEEnergyReportID("com.apple.driver.AppleT8112CLPC", major); got != 0 {
			t.Errorf("macOS %d, ANE: got %#x, want 0", major, got)
		}
	}
	for _, bundle := range []string{"", "AppleT8112CLPC", "com.apple.driver.AppleUnknownCLPC", "com.apple.driver.AppleT6050CLPC "} {
		if got := clpcCPUEnergyReportID(bundle, 27); got != 0 {
			t.Errorf("bundle %q: got %#x, want 0", bundle, got)
		}
		if got := clpcANEEnergyReportID(bundle, 27); got != 0 {
			t.Errorf("bundle %q, ANE: got %#x, want 0", bundle, got)
		}
	}
}

func TestClpcChipEnergyReportID(t *testing.T) {
	// As macmon's catalog lists them for macOS 27; the M5 Max one was read
	// on hardware.
	known := map[string]uint64{
		"com.apple.driver.AppleT6002CLPC": 0x00000009_e16c1380,
		"com.apple.driver.AppleT6050CLPC": 0x00000009_958cfda5,
	}
	for bundle, want := range known {
		if got := clpcChipEnergyReportID(bundle, 27); got != want {
			t.Errorf("chip report ID of %q = %#x, want %#x", bundle, got, want)
		}
	}
	if got := clpcChipEnergyReportID("com.apple.driver.AppleT6050CLPC", 26); got != 0 {
		t.Errorf("macOS 26: got %#x, want 0", got)
	}
}

func TestClpcDCSEnergyReportID(t *testing.T) {
	known := map[string]uint64{
		"com.apple.driver.AppleT6002CLPC": 0x0000001b_2d7b7fb2,
		"com.apple.driver.AppleT6050CLPC": 0x0000001b_3d89affa,
	}
	for bundle, want := range known {
		if got := clpcDCSEnergyReportID(bundle, 27); got != want {
			t.Errorf("DCS report ID of %q = %#x, want %#x", bundle, got, want)
		}
	}
	if got := clpcDCSEnergyReportID("com.apple.driver.AppleT6050CLPC", 26); got != 0 {
		t.Errorf("macOS 26: got %#x, want 0", got)
	}
}
