package app

import "testing"

func TestMenubarNetLink(t *testing.T) {
	wifi := &WiFiLinkInfo{InterfaceName: "en0", WiFiGeneration: "Wi-Fi 6", TxRateMbps: 1200, IsConnected: true}
	tests := []struct {
		name     string
		ethernet []EthernetLinkInfo
		wifi     *WiFiLinkInfo
		kind     int
		text     string
	}{
		{"nothing", nil, nil, 0, ""},
		{"wifi only", nil, wifi, 2, "Wi-Fi 6 · 1200 Mbps"},
		// The Wi-Fi interface is in the Ethernet list too; it is not a wire.
		{"wifi listed as ethernet", []EthernetLinkInfo{{Name: "en0", LinkUp: true, LinkSpeedMbps: 1200}}, wifi, 2, "Wi-Fi 6 · 1200 Mbps"},
		{"wire wins", []EthernetLinkInfo{{Name: "en7", LinkUp: true, LinkSpeedMbps: 1000}}, wifi, 1, FormatLinkSpeed(1000) + " · en7"},
		{"wire down", []EthernetLinkInfo{{Name: "en7", LinkSpeedMbps: 1000}}, wifi, 2, "Wi-Fi 6 · 1200 Mbps"},
		{"wifi off", nil, &WiFiLinkInfo{InterfaceName: "en0"}, 0, ""},
		{"generation unknown", nil, &WiFiLinkInfo{PHYMode: "802.11ax", TxRateMbps: 600, IsConnected: true}, 2, "802.11ax · 600 Mbps"},
	}
	for _, tt := range tests {
		kind, text := menubarNetLink(tt.ethernet, tt.wifi)
		if kind != tt.kind || text != tt.text {
			t.Errorf("%s: got %d %q, want %d %q", tt.name, kind, text, tt.kind, tt.text)
		}
	}
}

func TestMenubarTopProcesses(t *testing.T) {
	processes := []ProcessMetrics{
		{PID: 30, CPU: 1, RSS: 500, GPU: 0},
		{PID: 10, CPU: 9, RSS: 100, GPU: 0},
		{PID: 20, CPU: 1, RSS: 900, GPU: 40},
		{PID: 5, CPU: 0, RSS: 100, GPU: 0},
	}
	pids := func(list []ProcessMetrics) []int {
		out := make([]int, len(list))
		for i, p := range list {
			out[i] = p.PID
		}
		return out
	}
	tests := []struct {
		name         string
		order, limit int
		want         []int
	}{
		// Equal figures fall back to the PID, so idle rows keep their places.
		{"cpu", menubarProcessByCPU, 4, []int{10, 20, 30, 5}},
		{"memory", menubarProcessByMemory, 4, []int{20, 30, 5, 10}},
		{"gpu", menubarProcessByGPU, 2, []int{20, 5}},
		{"limit past the end", menubarProcessByCPU, 10, []int{10, 20, 30, 5}},
	}
	for _, tt := range tests {
		got := pids(menubarTopProcesses(processes, tt.order, tt.limit))
		if len(got) != len(tt.want) {
			t.Errorf("%s: got %v, want %v", tt.name, got, tt.want)
			continue
		}
		for i := range got {
			if got[i] != tt.want[i] {
				t.Errorf("%s: got %v, want %v", tt.name, got, tt.want)
				break
			}
		}
	}
	if processes[0].PID != 30 {
		t.Errorf("the caller's slice was reordered")
	}
}
