package app

import "math"

// No sensor reports what the fans draw; the system total moves with them and
// nothing else does. On an M5 Max MacBook Pro, with the fans pinned and the
// load unchanged, the total stood at 7.4 W with both stopped, 9.2 W with
// both at about 62 % of their top speed and 12.4 W at the top: 1.8 W and
// 5.1 W for the pair. A power law through those two points has an exponent
// of 2.2, a little under the cube an ideal fan follows.
const (
	// fanPowerAtMaxWatts is one fan at its top speed.
	fanPowerAtMaxWatts = 2.53
	fanPowerExponent   = 2.2
)

// estimateFanPower returns what the fans draw at their present speeds, in
// watts, by the curve above. It is an estimate from one machine's two
// measurements: good for telling a fraction of a watt from several, not for
// the second digit.
func estimateFanPower(fans []FanInfo) float64 {
	total := 0.0
	for _, fan := range fans {
		if fan.ActualRPM <= 0 || fan.MaxRPM <= 0 {
			continue
		}
		share := math.Min(1, float64(fan.ActualRPM)/float64(fan.MaxRPM))
		total += fanPowerAtMaxWatts * math.Pow(share, fanPowerExponent)
	}
	return total
}
