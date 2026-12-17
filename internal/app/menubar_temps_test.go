package app

import "testing"

func TestMenubarTempGroups(t *testing.T) {
	// Keys as an M5 Max lists them. "Tp" is the super cluster there and
	// "Tm" the performance cluster; "Ts" and "Tg" are not shown as groups.
	sensors := []TempSensor{
		{Key: "Tp00", Value: 50}, {Key: "Tp04", Value: 60},
		{Key: "Tm00", Value: 44}, {Key: "Tm04", Value: 46},
		{Key: "Ts00", Value: 48}, {Key: "Tg08", Value: 43},
		{Key: "TN00", Value: 30}, {Key: "TH0a", Value: 32},
		{Key: "TD00", Value: 24}, {Key: "TD24", Value: 28},
		// Readings that are not temperatures.
		{Key: "Tp0C", Value: 99.9 + 20}, {Key: "Tm08", Value: 0},
		{Key: "TN01", Value: -306783232}, {Key: "TH0b", Value: 1},
	}
	m5max := SystemInfo{CoreCount: 18, PCoreCount: 12, SCoreCount: 6}
	got := menubarTempGroups(sensors, m5max)
	want := []MenuBarTempGroup{
		{ID: "p", Avg: 45, Max: 46},
		{ID: "s", Avg: 55, Max: 60},
		{ID: "ssd", Avg: 31, Max: 32},
		{ID: "display", Avg: 26, Max: 28},
	}
	if len(got) != len(want) {
		t.Fatalf("got %d groups %+v, want %d", len(got), got, len(want))
	}
	for i := range want {
		if got[i] != want[i] {
			t.Errorf("group %d = %+v, want %+v", i, got[i], want[i])
		}
	}

	// Without super cores "Tp" is the performance cluster, "Te" the
	// efficiency one, and "Tm" is left out.
	m4 := SystemInfo{CoreCount: 10, ECoreCount: 4, PCoreCount: 6}
	got = menubarTempGroups([]TempSensor{
		{Key: "Tp01", Value: 52}, {Key: "Te05", Value: 40}, {Key: "Tm00", Value: 45},
	}, m4)
	if len(got) != 2 || got[0] != (MenuBarTempGroup{ID: "e", Avg: 40, Max: 40}) ||
		got[1] != (MenuBarTempGroup{ID: "p", Avg: 52, Max: 52}) {
		t.Errorf("M4 groups = %+v", got)
	}

	if got := menubarTempGroups(nil, m5max); got != nil {
		t.Errorf("no sensors: got %+v, want nil", got)
	}
}
