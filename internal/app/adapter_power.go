package app

/*
#cgo LDFLAGS: -framework CoreFoundation -framework IOKit
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>

static int mactop_adapter_number(CFDictionaryRef d, CFStringRef key, long long *out) {
    CFTypeRef v = CFDictionaryGetValue(d, key);
    if (!v || CFGetTypeID(v) != CFNumberGetTypeID())
        return 0;
    return CFNumberGetValue((CFNumberRef)v, kCFNumberLongLongType, out) ? 1 : 0;
}

// Reads what the battery controller reports about the adapter: whether one is
// connected, its rating in watts, and the power coming in from it and going
// to the system, both in milliwatts. Returns 0 when there is no controller
// or it has no telemetry.
static int mactop_read_adapter_power(int *connected, long long *rated_w,
                                     long long *in_mw, long long *load_mw) {
    *connected = 0;
    *rated_w = *in_mw = *load_mw = 0;
    io_service_t bat = IOServiceGetMatchingService(kIOMainPortDefault,
                         IOServiceNameMatching("AppleSmartBattery"));
    if (!bat)
        return 0;
    CFMutableDictionaryRef props = NULL;
    if (IORegistryEntryCreateCFProperties(bat, &props, kCFAllocatorDefault, 0) != KERN_SUCCESS || !props) {
        IOObjectRelease(bat);
        return 0;
    }
    IOObjectRelease(bat);

    CFTypeRef ext = CFDictionaryGetValue(props, CFSTR("ExternalConnected"));
    if (ext && CFGetTypeID(ext) == CFBooleanGetTypeID())
        *connected = CFBooleanGetValue((CFBooleanRef)ext) ? 1 : 0;

    CFTypeRef details = CFDictionaryGetValue(props, CFSTR("AdapterDetails"));
    if (details && CFGetTypeID(details) == CFDictionaryGetTypeID())
        mactop_adapter_number((CFDictionaryRef)details, CFSTR("Watts"), rated_w);

    int ok = 0;
    CFTypeRef telemetry = CFDictionaryGetValue(props, CFSTR("PowerTelemetryData"));
    if (telemetry && CFGetTypeID(telemetry) == CFDictionaryGetTypeID()) {
        ok = mactop_adapter_number((CFDictionaryRef)telemetry, CFSTR("SystemPowerIn"), in_mw);
        mactop_adapter_number((CFDictionaryRef)telemetry, CFSTR("SystemLoad"), load_mw);
    }
    CFRelease(props);
    return ok;
}
*/
import "C"

// AdapterPower is what the battery controller says about the power adapter.
type AdapterPower struct {
	Connected  bool
	RatedWatts int
	// InWatts is the power coming in from the adapter; LoadWatts is what the
	// system draws. They are the same figure while the battery neither
	// charges nor helps out.
	InWatts   float64
	LoadWatts float64
}

// GetAdapterPower reads the adapter's telemetry; ok is false on a machine
// that has none, a desktop for one.
func GetAdapterPower() (AdapterPower, bool) {
	var connected C.int
	var rated, inMW, loadMW C.longlong
	if C.mactop_read_adapter_power(&connected, &rated, &inMW, &loadMW) == 0 {
		return AdapterPower{}, false
	}
	return AdapterPower{
		Connected:  connected != 0,
		RatedWatts: int(rated),
		InWatts:    float64(inMW) / 1000.0,
		LoadWatts:  float64(loadMW) / 1000.0,
	}, true
}
