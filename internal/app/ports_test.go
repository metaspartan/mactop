package app

import (
	"testing"
)

// formatParsedBind renders a listener's bind address. ports_parse_socket
// memsets the struct and, when INI_IPV4 is set, copies only the 4 IPv4 bytes —
// so laddr[4:16] stay zero. These cases pin that contract, especially the
// dual-stack wildcard, which must read "[::]" and not a half-zeroed address.
func TestFormatParsedBind(t *testing.T) {
	t.Parallel()
	allZero := func() []byte { return make([]byte, 16) }
	withAddr := func(addrs ...byte) []byte {
		b := allZero()
		copy(b, addrs)
		return b
	}
	tests := []struct {
		name  string
		vflag int
		laddr []byte
		want  string
	}{
		{"ipv4 wildcard", iniIPv4, allZero(), "*"},
		{"ipv4 loopback", iniIPv4, withAddr(127, 0, 0, 1), "127.0.0.1"},
		{"ipv4 explicit", iniIPv4, withAddr(192, 168, 1, 10), "192.168.1.10"},
		{"ipv6 loopback", iniIPv6, withAddr(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1), "[::1]"},
		{"ipv6 wildcard", iniIPv6, allZero(), "[::]"},
		{"ipv6 explicit", iniIPv6, withAddr(0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x01), "[2001:db8::1]"},
		// Dual-stack wildcard: the 4 IPv4 bytes are zero and the rest are never
		// copied, so the IPv6 view is a clean all-zero address, not garbage.
		{"dual wildcard", iniDualStack, allZero(), "[::]"},
		{"dual ipv4 loopback", iniDualStack, withAddr(127, 0, 0, 1), "127.0.0.1"},
		// No flags at all still means IPv4 on Darwin.
		{"no flags wildcard", 0, allZero(), "*"},
		{"no flags loopback", 0, withAddr(127, 0, 0, 1), "127.0.0.1"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			if got := formatParsedBindBytes(tt.vflag, tt.laddr); got != tt.want {
				t.Fatalf("formatParsedBindBytes(%#x, %v) = %q, want %q",
					tt.vflag, tt.laddr, got, tt.want)
			}
		})
	}
}

func TestIsExternalBind(t *testing.T) {
	t.Parallel()
	tests := []struct {
		bind string
		want bool
	}{
		{"127.0.0.1", false},
		{"[::1]", false},
		{"::1", false},
		{"localhost", false},
		{"*", true},
		{"0.0.0.0", true},
		{"[::]", true},
		{"192.168.1.10", true},
		{"10.0.0.5", true},
	}
	for _, tt := range tests {
		t.Run(tt.bind, func(t *testing.T) {
			if got := isExternalBind(tt.bind); got != tt.want {
				t.Fatalf("isExternalBind(%q) = %v, want %v", tt.bind, got, tt.want)
			}
		})
	}
}

func TestPortMatchesSearch(t *testing.T) {
	t.Parallel()
	p := PortMetrics{
		Port:     8080,
		Protocol: "TCP",
		Bind:     "127.0.0.1",
		PID:      1234,
		User:     "cj",
		Command:  "node",
	}
	if !portMatchesSearch(p, "8080") {
		t.Fatal("expected port match")
	}
	if !portMatchesSearch(p, "node") {
		t.Fatal("expected command match")
	}
	if !portMatchesSearch(p, "tcp") {
		t.Fatal("expected protocol match")
	}
	if portMatchesSearch(p, "nginx") {
		t.Fatal("expected no match")
	}
}

func TestPortsSummary(t *testing.T) {
	t.Parallel()
	ports := []PortMetrics{
		{Port: 22, Protocol: "TCP", Bind: "*", External: true},
		{Port: 80, Protocol: "TCP", Bind: "127.0.0.1", External: false},
		{Port: 53, Protocol: "UDP", Bind: "0.0.0.0", External: true},
	}
	total, external, tcp, udp := portsSummary(ports)
	if total != 3 || external != 2 || tcp != 2 || udp != 1 {
		t.Fatalf("portsSummary = (%d,%d,%d,%d), want (3,2,2,1)", total, external, tcp, udp)
	}
}

func TestSortPortsByPort(t *testing.T) {
	origCol := portSelectedColumn
	origRev := portSortReverse
	defer func() {
		portSelectedColumn = origCol
		portSortReverse = origRev
	}()

	portSelectedColumn = 0
	portSortReverse = false
	ports := []PortMetrics{
		{Port: 8080, Protocol: "TCP", PID: 2},
		{Port: 80, Protocol: "TCP", PID: 1},
		{Port: 443, Protocol: "TCP", PID: 3},
	}
	sortPorts(ports)
	if ports[0].Port != 80 || ports[1].Port != 443 || ports[2].Port != 8080 {
		t.Fatalf("unexpected sort order: %+v", ports)
	}
}

func TestFilterPortsExternalAndSearch(t *testing.T) {
	origExt := portsExternalOnly
	origSearch := searchText
	defer func() {
		portsExternalOnly = origExt
		searchText = origSearch
	}()

	ports := []PortMetrics{
		{Port: 22, Protocol: "TCP", Bind: "*", Command: "sshd", External: true},
		{Port: 3000, Protocol: "TCP", Bind: "127.0.0.1", Command: "node", External: false},
		{Port: 8080, Protocol: "TCP", Bind: "0.0.0.0", Command: "python", External: true},
	}

	portsExternalOnly = true
	searchText = ""
	got := filterPorts(ports)
	if len(got) != 2 {
		t.Fatalf("external filter len = %d, want 2", len(got))
	}

	searchText = "python"
	got = filterPorts(ports)
	if len(got) != 1 || got[0].Command != "python" {
		t.Fatalf("external+search filter = %+v, want python only", got)
	}

	portsExternalOnly = false
	searchText = "node"
	got = filterPorts(ports)
	if len(got) != 1 || got[0].Command != "node" {
		t.Fatalf("search filter = %+v, want node only", got)
	}
}

func TestLayoutPortsInOrder(t *testing.T) {
	found := false
	for _, layout := range layoutOrder {
		if layout == LayoutPorts {
			found = true
			break
		}
	}
	if !found {
		t.Fatal("LayoutPorts missing from layoutOrder")
	}
}

func TestShouldCollectPorts(t *testing.T) {
	origLayout := currentConfig.DefaultLayout
	origProm := prometheusPort
	t.Cleanup(func() {
		currentConfig.DefaultLayout = origLayout
		prometheusPort = origProm
	})

	currentConfig.DefaultLayout = LayoutDefault
	prometheusPort = ""
	if shouldCollectPorts() {
		t.Fatal("default layout without prometheus should not collect ports")
	}

	currentConfig.DefaultLayout = LayoutPorts
	if !shouldCollectPorts() {
		t.Fatal("ports layout should collect ports")
	}

	currentConfig.DefaultLayout = LayoutDefault
	prometheusPort = "9101"
	if !shouldCollectPorts() {
		t.Fatal("prometheus enabled should collect ports")
	}
}

func TestShouldCollectProcesses(t *testing.T) {
	origLayout := currentConfig.DefaultLayout
	origPID := filterPID
	t.Cleanup(func() {
		currentConfig.DefaultLayout = origLayout
		filterPID = origPID
	})

	filterPID = 0
	for _, layout := range []string{LayoutDefault, LayoutAlternative, LayoutMemory, LayoutHistory, LayoutTiny, LayoutNano} {
		currentConfig.DefaultLayout = layout
		if !shouldCollectProcesses() {
			t.Fatalf("layout %q should collect processes", layout)
		}
	}
	for _, layout := range []string{LayoutHistorySoC, LayoutHistorySoCMem, LayoutFan, LayoutInfo, LayoutPorts, LayoutGaugesOnly, LayoutSmall, LayoutMicro, LayoutPico} {
		currentConfig.DefaultLayout = layout
		if shouldCollectProcesses() {
			t.Fatalf("layout %q should skip process collection", layout)
		}
	}
	currentConfig.DefaultLayout = LayoutHistorySoC
	filterPID = 42
	if !shouldCollectProcesses() {
		t.Fatal("explicit filterPID should always collect processes")
	}
}

func TestCollectListeningPortsSmoke(t *testing.T) {
	ports, err := collectListeningPorts()
	if err != nil {
		t.Fatalf("collectListeningPorts error: %v", err)
	}
	// Smoke only: the machine may have zero visible listeners for this user.
	for _, p := range ports {
		if p.Port <= 0 || p.Port > 65535 {
			t.Fatalf("invalid port: %+v", p)
		}
		if p.Protocol != "TCP" && p.Protocol != "UDP" {
			t.Fatalf("invalid protocol: %+v", p)
		}
		if p.PID <= 0 {
			t.Fatalf("invalid pid: %+v", p)
		}
		if p.Bind == "" {
			t.Fatalf("empty bind: %+v", p)
		}
	}
}
