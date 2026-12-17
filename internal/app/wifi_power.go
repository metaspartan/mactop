package app

import "math"

// No sensor reports what the Wi-Fi radio draws, but its driver reports how
// long it sleeps, and the system total follows that. On an M5 Max MacBook
// Pro (Apple N1 radio) on battery, with the chip, the memory, the SSD and
// both backlights taken off the total:
//
//   - switching Wi-Fi off, four times with nothing else running, took
//     0.12 W to 0.24 W off an idle connection that slept 40 % to 90 % of
//     the time;
//   - traffic of 2 to 15 MB/s either way, which keeps the radio awake all
//     the time, added 0.4 W to an idle connection, the same within the
//     noise whatever the rate or the direction.
//
// Both fit a radio that draws about 0.65 W while awake and next to nothing
// asleep. Bluetooth, on the same chip, could not be told from nothing with
// no device connected.
const wifiAwakeWatts = 0.65

// estimateWiFiPower returns what the Wi-Fi radio draws, in watts, from the
// share of the time it was out of power save (0..1; below zero when it is
// off). An estimate from one machine, good for telling tenths of a watt
// apart: it does not know a transmitting radio from a listening one.
func estimateWiFiPower(awakeShare float64) float64 {
	if math.IsNaN(awakeShare) || awakeShare <= 0 {
		return 0
	}
	return wifiAwakeWatts * math.Min(1, awakeShare)
}
