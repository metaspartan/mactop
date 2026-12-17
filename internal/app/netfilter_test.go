package app

import "testing"

func TestGetNativeNetworkMetricsExcludesLoopbackAndVirtualInterfaces(t *testing.T) {
	m, err := GetNativeNetworkMetrics()
	if err != nil {
		t.Fatalf("GetNativeNetworkMetrics: %v", err)
	}
	for name := range m {
		if shouldExcludeNetworkInterface(name) {
			t.Errorf("expected interface %q to be excluded, but it was present in metrics map", name)
		}
	}
	if _, ok := m["lo0"]; ok {
		t.Errorf("expected lo0 to be excluded, but it was present in metrics map")
	}
}

func TestShouldExcludeNetworkInterface(t *testing.T) {
	excluded := []string{"lo0", "utun0", "utun4", "bridge0", "bridge100", "gif0", "stf0", "ipsec0", "tun0", "tap0", "ppp0", "feth0"}
	for _, name := range excluded {
		if !shouldExcludeNetworkInterface(name) {
			t.Errorf("expected %q to be excluded", name)
		}
	}
	included := []string{"en0", "en1", "en10", "awdl0", "llw0", "pdp_ip0"}
	for _, name := range included {
		if shouldExcludeNetworkInterface(name) {
			t.Errorf("expected %q to be included", name)
		}
	}
}
