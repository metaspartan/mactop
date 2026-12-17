// Copyright (c) 2024-2026 Carsen Klock under MIT License
// clpc_keys.go - Go access to the pure CLPC helpers in clpc_keys.h, for tests
package app

/*
#include <stdlib.h>
#include "clpc_keys.h"
*/
import "C"

import "unsafe"

func clpcReportID(bundle string, osMajor int, counter C.ClpcCounter) uint64 {
	cb := C.CString(bundle)
	defer C.free(unsafe.Pointer(cb))
	return uint64(C.clpcEnergyReportID(cb, C.int(osMajor), counter))
}

func clpcCPUEnergyReportID(bundle string, osMajor int) uint64 {
	return clpcReportID(bundle, osMajor, C.CLPC_COUNTER_CPU)
}

func clpcANEEnergyReportID(bundle string, osMajor int) uint64 {
	return clpcReportID(bundle, osMajor, C.CLPC_COUNTER_ANE)
}

func clpcChipEnergyReportID(bundle string, osMajor int) uint64 {
	return clpcReportID(bundle, osMajor, C.CLPC_COUNTER_CHIP)
}

func clpcDCSEnergyReportID(bundle string, osMajor int) uint64 {
	return clpcReportID(bundle, osMajor, C.CLPC_COUNTER_DCS)
}
