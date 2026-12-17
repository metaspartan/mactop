package app

// No sensor reports what the built-in display draws beyond its backlight
// (SMC "PDBR" is the backlight alone), and no rail follows the display
// only: the candidates (P3F2, PPSC, PPMC) move with the chip's load too.
// What is left is the system total. On an M5 Max MacBook Pro on battery,
// putting the display to sleep and waking it, four times 14 s each way
// with no application running, the total fell by more than the backlight,
// the keyboard's backlight, the chip, the memory and the SSD together
// explain:
//
//	1.11 W  Wi-Fi on
//	1.08 W  Wi-Fi off
//	1.02 W  Wi-Fi and Bluetooth off
//
// Earlier runs with applications open gave 1.5 W to 1.8 W, at any
// brightness, at 60 and 120 Hz and with video playing, but part of that
// was not the display's: the Wi-Fi radio, for one, sleeps longer while the
// display does.
const displayOtherWatts = 1.05

// estimateDisplayOtherPower returns what the built-in display draws beyond
// its backlight while it is lit, in watts. It is everything that goes away
// with the display and has no reading of its own: the panel's electronics
// for the most part, but not provably them alone. Good to about 0.2 W, on
// the one machine it was measured on.
func estimateDisplayOtherPower(displayOn bool) float64 {
	if !displayOn {
		return 0
	}
	return displayOtherWatts
}
